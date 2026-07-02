# Accountability Modes Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:subagent-driven-development. Steps use checkbox syntax.

**Goal:** Ship the spec `docs/superpowers/specs/2026-06-30-accountability-modes-design.md` — a forced page-level accountability-mode choice (solo 24h-delay vs partner code) that Strict Mode and bedtime inherit, with the migration that un-traps strict-with-no-partner installs.

**Architecture:** Backend owns the account-scoped mode + pending strict-off countdown + emergency-unlock counter (new migration 039 + endpoints, X-Device-ID auth). The Mac reads/writes via BackendClient with graceful local-mirror fallback (endpoints may not be deployed yet). A new `AccountabilityMode.swift` holds the enum/store/migration. `dashboard.html`'s Accountability page becomes a 4-state machine (unset picker → solo card / partner invite → partner confirmed), **reusing the page's existing card/toggle/pill CSS — same design language** (the HTML mockup `docs/strict-mode-lock-methods-v1.html` is visual reference only). Strict-enable gates on mode-chosen; solo strict-off runs a 24h backend-persisted countdown that feeds the existing disable path.

**Tech Stack:** Swift/AppKit + dashboard.html (WKWebView) · Python/FastAPI + Supabase (sibling repo `/Users/arayan/Documents/GitHub/intentional-backend`) · standalone `swiftc` tests.

**Conventions:** clean `xcodebuild` builds (incrementals silently no-op); SourceKit noise ignored; Mac work on `puck-mac-tiein`; backend work on a new branch `feat/accountability-modes` cut from `main` (do NOT entangle with `feat/coach-period-plan`); backend is NOT deployed by the agent — deployment is a handoff item; Mac code must degrade gracefully (endpoint 404 → local mirror + log). Cross-repo log: `docs/cross-repo-accountability-modes-2026-06-30.md`. New Swift files need a `project.pbxproj` entry (collision-check UUIDs). Co-author trailer on all commits.

**Pre-req:** finish the in-flight simplification plan Tasks 4-6 first (title-leak, block delete, docs) — `docs/superpowers/plans/2026-06-30-planless-and-freetime-simplification-plan.md`.

---

## Task A1 (backend repo): migration 039 + endpoints

**Repo:** `/Users/arayan/Documents/GitHub/intentional-backend` — branch `feat/accountability-modes` from `main`.

- [ ] `migrations/039_accountability_modes.sql`:
```sql
-- Accountability modes (Mac spec 2026-06-30): solo (24h delay) vs partner (code).
ALTER TABLE accounts ADD COLUMN IF NOT EXISTS accountability_mode TEXT
  CHECK (accountability_mode IN ('solo','partner'));
-- Pending strict-mode-off countdown (solo mode key).
CREATE TABLE IF NOT EXISTS strict_mode_disable_requests (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  account_id UUID NOT NULL REFERENCES accounts(id),
  requested_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  takes_effect_at TIMESTAMPTZ NOT NULL,
  cancelled BOOLEAN NOT NULL DEFAULT false
);
CREATE INDEX IF NOT EXISTS smdr_account_idx ON strict_mode_disable_requests(account_id) WHERE NOT cancelled;
ALTER TABLE strict_mode_disable_requests ENABLE ROW LEVEL SECURITY;
-- Solo bedtime emergency unlocks: 2 per calendar month.
CREATE TABLE IF NOT EXISTS emergency_unlocks (
  account_id UUID NOT NULL REFERENCES accounts(id),
  month TEXT NOT NULL,            -- 'YYYY-MM'
  used INT NOT NULL DEFAULT 0,
  PRIMARY KEY (account_id, month)
);
ALTER TABLE emergency_unlocks ENABLE ROW LEVEL SECURITY;
```
- [ ] Endpoints in `main.py` (mirror the bedtime-config X-Device-ID auth pattern; models in `models.py`):
  - `GET /accountability/mode` → `{mode: "solo"|"partner"|null}` · `PUT /accountability/mode` `{mode}` (validate enum; **reject partner→solo unless an active partner-unlock window exists** — reuse the same verification the strict-disable path trusts; solo→partner and unset→any are free).
  - `POST /strict_mode/disable_request` → creates row `takes_effect_at = now()+24h`, returns it (409 if one active). `POST /strict_mode/disable_request/cancel` → cancels active. `GET /strict_mode/disable_request` → active row or null.
  - `POST /bedtime/emergency_unlock` → increments this month's counter, returns `{used, remaining}`; 409 when `used >= 2`.
- [ ] Tests following the repo's existing test pattern for the request lifecycle + counter cap/reset.
- [ ] Commit(s) on `feat/accountability-modes`. Do NOT push/deploy. Report the wire format precisely in the commit message (cross-repo convention).

## Task A2 (Mac): `AccountabilityMode.swift` — enum, store, migration (TDD)

- [ ] Create `Intentional/AccountabilityMode.swift` (+ `project.pbxproj` entry, UUID collision-checked):
```swift
import Foundation

/// Account-level accountability mode (spec 2026-06-30). unset = user must choose
/// before Strict Mode is available. The mode is THE key for every strict-gated
/// loosening: solo = 24h delay; partner = partner code.
enum AccountabilityMode: String {
    case solo, partner

    private static let key = "accountabilityMode"          // local mirror
    private static let migratedKey = "accountabilityModeMigratedV1"

    static func current(defaults: UserDefaults = .standard) -> AccountabilityMode? {
        migrateIfNeeded(defaults: defaults)
        return defaults.string(forKey: key).flatMap(AccountabilityMode.init)
    }
    static func set(_ mode: AccountabilityMode?, defaults: UserDefaults = .standard) {
        migrateIfNeeded(defaults: defaults)
        if let mode { defaults.set(mode.rawValue, forKey: key) }
        else { defaults.removeObject(forKey: key) }
    }

    /// D8 one-shot: confirmed partner → .partner; strict ON without partner (the
    /// trap) → .solo (un-traps by design); else unset (user picks on next visit).
    static func migrateIfNeeded(defaults: UserDefaults = .standard,
                                partnerConfirmed: Bool? = nil,
                                strictOn: Bool? = nil) {
        guard !defaults.bool(forKey: migratedKey) else { return }
        // Callers during app init pass live values; the lazy path (nil,nil)
        // defers — migration only stamps once real state is known.
        guard let partnerConfirmed, let strictOn else { return }
        if partnerConfirmed { defaults.set(AccountabilityMode.partner.rawValue, forKey: key) }
        else if strictOn { defaults.set(AccountabilityMode.solo.rawValue, forKey: key) }
        defaults.set(true, forKey: migratedKey)
    }
}
```
- [ ] Standalone test `IntentionalTests/AccountabilityModeTests.swift` (harness pattern as the repo's others): migration truth table (partner→partner; strict-no-partner→solo; neither→unset & re-runnable until real values arrive; runs once after stamping), set/current round-trip.
- [ ] `BackendClient` methods (tolerant): `getAccountabilityMode()`, `putAccountabilityMode(_:)`, `requestStrictDisable()`, `cancelStrictDisable()`, `getStrictDisable()`, `postEmergencyUnlock()` — on 404/network fail return nil + log (local mirror rules).
- [ ] AppDelegate init: after partner-status sync resolves, call `AccountabilityMode.migrateIfNeeded(partnerConfirmed: <live>, strictOn: <daemon/UserDefaults strict>)`, then reconcile with backend (`GET` wins if non-nil; else `PUT` the local value).
- [ ] Build + tests green; commit.

## Task A3 (Mac): Accountability page 4-state machine (dashboard.html)

- [ ] Read the Accountability page markup/JS first (search "Bring someone along", "Send invite", `renderLockState`). Implement, **reusing the page's existing card/section/toggle CSS classes** (same design language — no new visual system):
  - **unset:** hero = "How do you want to stay accountable?" + two selectable cards (⏳ "Just me" / sub "Loosening anything waits 24 hours." · 👥 "A partner" / sub "They hold the unlock code.") + one Choose CTA. Invite form + how-it-works hidden. Strict section greyed: "Choose your accountability mode first."
  - **solo:** "You're your own accountability" card + Strict toggle enabled + countdown row when pending ("Strict Mode turns off {time} — Keep Strict Mode on") + emergency meter ("N of 2 left this month") + quiet "Add a partner →" (free switch).
  - **partner pending/confirmed:** existing UI unchanged; add "Switch to solo" entry gated by the partner-code verify (A5).
  - Bridge: `GET_ACCOUNTABILITY_MODE`/`SET_ACCOUNTABILITY_MODE {mode}` + `_accountabilityModeResult` receiver; MainWindow handlers write via `AccountabilityMode` + backend PUT (Swift re-checks the partner→solo gate server-side rule locally too: refuse without an active unlock window).
- [ ] Build; commit.

## Task A4 (Mac): strict gating on mode + solo 24h countdown

- [ ] `handleSaveStrictMode` enable path: replace partner-confirmed requirement with `AccountabilityMode.current() != nil`.
- [ ] Solo strict-off: dashboard "Turn off Strict Mode" (solo) → `REQUEST_STRICT_DISABLE` → Swift: backend `requestStrictDisable()` (fallback local `strictOffPendingAt` mirror) → countdown UI. Cancel → `CANCEL_STRICT_DISABLE`. A 60s check (piggyback an existing timer) + on-foreground: when `takes_effect_at` passes → run the existing strict-disable path (same daemon XPC clear the partner-verify path uses) + clear pending.
- [ ] Refusal UX: where `strict_mode_locked` toasts fire, solo mode's toast becomes "Strict Mode is on — start the 24h unlock countdown in Accountability."
- [ ] Standalone test for the countdown decision math (pending set/expired/cancelled → engaged?). Build; commit.

## Task A5 (Mac): partner→solo + remove-partner require the code (D5/D7)

- [ ] `handleRemovePartner` + the new "Switch to solo": both require an active partner-unlock window (the code was verified) — reuse the existing `REQUEST_UNLOCK`/`VERIFY_UNLOCK` flow; refuse otherwise with the partner toast. On success: mode := solo (+ backend PUT), partner cleared, **strict stays as-is** (never silently disabled). Build; commit.

## Task A6 (Mac): solo bedtime emergency unlocks

- [ ] Read `BedtimeUnlockRequestView.swift` + its presenting flow. In solo mode, replace the partner-code form with: "Unlock tonight ({remaining} of 2 left this month)" → confirm sheet ("This is counted. Bedtime unlocks until your wake time.") → `postEmergencyUnlock()` (fallback local month-counter mirror) → on success apply the same unlock the partner path grants with duration = until wake; at 0 remaining show "No emergency unlocks left this month." Log to the journal. Build; commit.

## Task A7: docs + cross-repo log + final builds

- [ ] Update `docs/STRICT_MODE.md` (modes supersede partner-only), `docs/dogfood-bugs-2026-06-30.md` (B7 resolved), write `docs/cross-repo-accountability-modes-2026-06-30.md` (wire formats, deploy handoff: migration 039 via Supabase SQL editor + backend deploy, iOS follow-up), `scripts/check-docs.sh`, clean builds + all standalone harnesses. Commit.

## Task A8: VM verification (with the global pass)

- [ ] Solo pick skips invite; strict on/off countdown + cancel; refusal toast; migration un-traps a strict-no-partner state; remove-partner demands code; emergency unlock burns + caps.

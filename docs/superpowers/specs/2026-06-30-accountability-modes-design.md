# Accountability Modes — solo (24h delay) vs partner (code), chosen up front

> Status: design
> Date: 2026-06-30
> Fixes: **B7** (strict-on-with-no-partner = permanent lockout) + the remove-partner instant-unlock bypass
> Mockup: `docs/strict-mode-lock-methods-v1.html` (panel 1's key-choice moves UP to page level per this spec)
> Related: `docs/STRICT_MODE.md` (supersedes its partner-only model), per-Intention strictness cool-down (reused machinery)

## Why

Dogfood 2026-06-30: the user was trapped — `strict_mode_locked` on every rule change with **no partner configured**, so no key existed. Root cause: the strict flag lives in the **machine-wide daemon**; the production install's flag bled into the dev build via the anti-tamper reconcile (`AppDelegate.updateStrictMode`, "TAMPER DETECTED … Restoring"), arriving **without its key**. A partner-gate on the toggle alone cannot prevent this class — the flag has non-toggle entry paths. Separately, today **removing your partner instantly disables Strict Mode** (`STRICT_MODE.md` edge case) — a one-click bypass.

**Invariant:** *a lock must never exist without a working key.* The key is chosen deliberately, up front, at the account level — and the lock and key travel together.

## Locked decisions (user, 2026-06-30)

- **D1 — Accountability is a page-level MODE, chosen first.** The Accountability page opens with one question: *"How do you want to stay accountable?"* → **⏳ Solo (24-hour delay)** or **👥 Partner (they hold the code)**. Everything downstream (Strict Mode, bedtime, strictness softening) inherits the mode. Choosing Solo **skips the entire partner invite flow** (no name/email/how-it-works).
- **D2 — Forced choice, no default.** A fresh account has `accountability_mode = unset`; Strict Mode (and anything needing a key) is unavailable until the user picks. One deliberate decision, made once. (User chose "force the choice" over a solo default.)
- **D3 — Solo mode key = 24h delay.** Turning Strict Mode off (or any strict-gated loosening) starts a **visible, cancellable 24h countdown**; nothing loosens until it lands. No unlock *windows* in solo mode — one countdown concept only: strict off → change things → re-lock.
- **D4 — Partner mode key = partner code (unchanged flows).** Request → email → 6-digit verify → `temporaryUnlockUntil` window.
- **D5 — Partner → Solo switch requires the partner's code. Only.** No fallback. This is deliberate: in the parent-teen wedge the bypasser must not self-downgrade. **Accepted, documented risk:** an unreachable/unresponsive partner means you stay in partner mode (support-level escape only). Solo → Partner is free (tightening).
- **D6 — Solo bedtime = limited emergency unlocks.** A 24h delay can't help "let me stay up tonight," so solo mode gets **2 emergency unlocks per calendar month**: one tap, unlocks the rest of tonight (until wake), burns one, **visibly counted and logged**. No partner equivalent changes (partner mode keeps the once-per-night partner-code unlock).
- **D7 — Removing a partner no longer disables Strict Mode.** Since partner→solo is code-gated (D5), *removing the partner IS the mode switch* and requires the code. The remove-partner instant-unlock bypass dies.
- **D8 — Migration (one-shot, account-level):** confirmed partner → `partner` mode; strict ON without a partner (the trap state) → `solo` mode — **which un-traps the current dogfood lockout by design** (24h from unlocked, never trapped). Everyone else → `unset` (they pick on next visit).

## Non-goals

- **iOS implementation.** The backend field ships now; puck-ios adopting the mode (bedtime unlock UI) is a follow-up. Mac-first.
- **Per-change pending queues in solo mode** (e.g. "this one rule unlocks in 24h"). One countdown: strict off/on. YAGNI.
- **Partner notifications in solo mode** (content-safety emails, bypass alerts) — hidden; there's no recipient.
- **Daemon binary changes.** The countdown + mode are enforced at the app+backend layer (same layer that enforces `strict_mode_locked` today). Daemon hardening is optional later (needs an admin-installed PKG anyway).
- **No third mode** (money stakes, penance typing). Two modes, per the simplify mandate.

## Design

### State model

```
accountability_mode: unset | solo | partner        (backend, account-scoped, synced)
strict_off_pending_at: Date?                       (backend + local mirror; the 24h countdown)
emergency_unlocks_used: Int, month key             (backend; resets per calendar month, cap 2)
```

- The mode lives on the **account** (backend) so it syncs across devices with the strict flag — the lock and key travel together. Local mirror in settings JSON for the enforcement hot path.
- `strict_off_pending_at` is backend-persisted (survives restarts/reinstalls; not locally deletable-to-bypass) with a local mirror; a 60s poll + on-foreground check applies it when it lands (reuses the pending-strictness-change pattern — server cron or client-applied on expiry, cancellable).

### Accountability page (4 states)

1. **`unset`:** hero = the mode picker (two cards, no default, one "Choose" CTA). Nothing else on the page except a short "what each means" line per card. Strict Mode section shows greyed with "Choose your accountability mode first."
2. **`solo`:** card "You're your own accountability — loosening waits 24 hours." Shows: Strict Mode toggle (enableable!), the what-gets-locked list, live countdown when one is running ("Strict Mode turns off tomorrow 2:41 PM — Keep it on"), emergency-unlock meter ("2 left this month"), and a quiet "Add a partner →" upsell (free upgrade).
3. **`partner` (pending invite):** today's invite form + pending status.
4. **`partner` (confirmed):** today's partner card + code flows + "Switch to solo" (requires partner code, per D5).

### Inheritance — every keyed surface, by mode

| Surface | Partner mode | Solo mode |
|---|---|---|
| Strict Mode off | partner code (unchanged) | 24h countdown, cancellable |
| Rule / planning-gate / strictness-lock loosening under strict | partner unlock window (unchanged) | blocked while strict is on; path = strict-off countdown |
| Intention strictness Strict→softer | partner code (unchanged) | 24h delay (reuse the existing Standard→Soft server cool-down) |
| Bedtime tonight-unlock | partner code, once/night (unchanged) | emergency unlock (2/month, until wake, logged) |
| Bedtime config loosening | partner-gated as today | 24h delay |
| CS / bypass partner emails | sent (unchanged) | hidden (no recipient) |
| Enable Strict Mode | allowed (partner confirmed) | allowed (mode chosen) — the "requires partner" restriction dies |

### Enforcement points (where the code changes)

- `blockRulesLockEngaged()` / `forceMorningPlanningLockEngaged()` (MainWindow): unchanged truth table for *engaged*, but the **refusal UX** gains the key context: solo → toast offers "Start the 24h unlock countdown"; partner → today's "ask your partner" + unlock sheet.
- `handleSaveStrictMode` enable path: requires `accountability_mode != unset` (replaces "requires confirmed partner").
- Strict-off path: solo → create `strict_off_pending_at = now+24h` (backend) + countdown UI; on expiry → the existing disable path runs (daemon flag cleared via the same XPC call the partner-verify path uses today). Cancel → delete the pending row.
- `handleRemovePartner`: now requires the partner-code verify first (it IS the partner→solo switch), then sets mode=solo; **never** silently disables strict (D7).
- `updateStrictMode` daemon reconcile: unchanged (flag authority stays) — but on restore-without-key the migration/mode logic guarantees a usable key exists (D8), so the trap state is unrepresentable.

### Backend

- `accounts.accountability_mode` column + GET/PUT (X-Device-ID auth, same pattern as bedtime config).
- `strict_mode_disable_requests` (account_id, requested_at, takes_effect_at, cancelled) + endpoints request/cancel/status — clone of the pending-strictness-change shape (migration 026 family).
- `emergency_unlocks` counter (account_id, month, used) + POST /bedtime/emergency_unlock (increments, returns remaining; logged; 0 left → 409).
- Migration: backfill `accountability_mode` per D8.

### Copy (house rules: short subtitles, no paragraphs)

- Page hero: **"How do you want to stay accountable?"**
- Solo card: **"Just me"** / sub: *"Loosening anything waits 24 hours."*
- Partner card: **"A partner"** / sub: *"They hold the unlock code."*
- Countdown: **"Strict Mode turns off tomorrow at {time}"** / primary button: **"Keep Strict Mode on"**.
- Emergency unlock: **"Unlock tonight (1 of 2 left this month)"** — confirm sheet: *"This is counted. Bedtime unlocks until your wake time."*

## Test strategy

- Standalone `swiftc` tests: mode-gating truth table (unset blocks strict-enable; solo enables; partner enables), countdown math + cancel, emergency-unlock monthly reset/cap, migration mapping (partner→partner, strict-no-partner→solo, else unset).
- Backend: endpoint tests for pending-disable lifecycle + emergency counter.
- Live VM dogfood: pick-solo flow (no invite step appears), strict on→off countdown→cancel→off-for-real, refusal toast offers the countdown, remove-partner now demands the code, migration un-traps a strict-no-partner state.

## Sequencing

Lands **after** the in-flight planless/free-time simplification (title-leak fix D3 + block delete D6 remain queued there). Order: backend field+endpoints → Mac mode picker + migration (un-traps the user) → strict-off countdown → emergency unlocks → refusal-UX polish → VM verify. Cross-repo log per convention.

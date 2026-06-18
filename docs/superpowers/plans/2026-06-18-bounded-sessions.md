# Bounded Sessions — every session has a real end (Implementation Plan)

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:subagent-driven-development. Steps use checkbox (`- [ ]`) syntax.

**Goal:** Make EVERY focus session a bounded time interval `{start, end}` — never an open-ended on/off state. A manual session = `start + duration`. Hard-ends at its end; an **Extend** button pushes the end later (warned *before* the end + a short grace so there's no unprotected gap). This eliminates the phantom-session bug *class* by construction.

**The invariant this enforces:** *A session in `.focus` always has a concrete `endsAt`. "Active forever" is unrepresentable.* "Is it stale?" collapses to the exact check `endsAt < now`. A lost stop self-heals (the session dies at its end, max = its duration, not a 12h TTL).

**Architecture:** Unify on the model scheduled blocks already use (they never had this bug *because* they have an end). Add a non-optional `endsAt` to the session period; route manual/cross-device sessions through the same end-timer + count-down pill that scheduled blocks already use; make stop = `end:=now`, extend = `end:=later` (propagated to backend); launch + the 2s poller honor `endsAt vs now` and never resurrect an ended/stopped session.

**Out of scope:** auto-extend-while-active (rejected in favor of explicit Extend button). The Facebook per-site cap (separate feature). The activity ledger (already built).

---

## Lifecycle facts from the audits (verified; confirm exact signatures when editing)

- `FocusModeController.Period` fields: `id, startedAt, intention, intentionId, source, floorMinutes, dailyFocusId, label, scheduledEndAt: Date?` + computed `floorEndsAt`. `scheduledEndAt` is populated ONLY for `.schedule` sessions today (FocusModeController.swift ~31-64).
- `activate(intention:intentionId:source:floorMinutes:dailyFocusId:label:scheduledEndAt:)` (~218). `deactivate(source:)` (~323). Persistence `saveToDisk`/`loadFromDisk` (~166-210), `PersistedState` schemaVersion 4 (adds `periodScheduledEndAt`).
- **Start doors** (all call `activate`, mostly with `scheduledEndAt: nil` = open-ended today):
  - Dashboard toggle on — MainWindow.swift ~3257 (`.manual`)
  - `startIntentionSession()` — AppDelegate.swift ~1882 (`.manual`, floor 25)
  - `startDailyFocusSession()` — AppDelegate.swift ~1931 (`.manual`, floor 25)
  - Menu/hotkey `startFocusSession()` — AppDelegate.swift ~3019
  - Warm re-entry restart — FocusMonitor.swift ~3418
  - Cross-device WS start — AppDelegate.swift ~1106 (`.crossDevice`)
  - Poller engage — FocusStatePoller.swift ~166 (`.crossDevice`/`.puck`)
  - Scheduled block — AppDelegate.swift `activateScheduledFocusSession()` ~2640 (HAS `scheduledEndAt` + one-shot end-timer ~2669-2696). **This is the template.**
- **Auto-end timer** for scheduled sessions: AppDelegate ~2669-2696 (one-shot at `scheduledEndAt`, guards same block still live + still `.focus`).
- **Pill:** count-UP path (DeepWorkTimerController.swift ~446-448, ~494-496, uses `startedAt`); count-DOWN path (~455-469, ~550-555, uses `endsAt`/`remaining`, has `isApproachingEnd = remaining <= 60`). The count-down UI ALREADY EXISTS.
- **Celebration / end ritual:** block-keyed — `celebrationForBlockId`, `showCelebration`, fires via `onBlockChanged` (FocusMonitor.swift ~84-89, ~999-1003). Must generalize to "session ended."
- **Backend:** `postFocusToggle(action:intention_id:...)` BackendClient.swift ~2022; `_create_focus_session` sets `expires_at = block_end_at OR now+12h` (intentional-backend main.py ~3241-3270); `/focus/active` returns rows while `status=active AND expires_at>now` (~3452-3456); a `duration→expires_at` precedent already exists (BackendClient ~2257). **No `extend` action yet.**
- **loadFromDisk** has NO staleness check (~166-190); **boot reconcile** re-engages from disk (AppDelegate ~1032-1050); **poller** re-engages whenever backend says active, only deactivates `.crossDevice`/`.puck` on active=false (FocusStatePoller ~166-179).

---

## Task 1: Period gains a required `endsAt` + pure expiry/extend logic (TDD)

**Files:** `Intentional/FocusModeController.swift`; new pure helper if useful; Test mirrors the repo's standalone `swiftc` harness (see `IntentionalTests/ActivitySegmenterTests.swift`).

- [ ] Add `endsAt: Date?` to `Period` (keep `scheduledEndAt` as a deprecated alias mapped to `endsAt` during migration, or rename — implementer decides, but every NEW session MUST set `endsAt`). Add computed `isExpired(asOf:) -> Bool { endsAt.map { $0 <= asOf } ?? false }` and `func extending(to newEnd: Date) -> Period`.
- [ ] Bump `PersistedState` to schemaVersion 5: persist `periodEndsAt`. `loadFromDisk` decodes it; **and on load, if `endsAt != nil && endsAt <= now`, treat the persisted state as `.off`** (the session already ended while the app was closed) — this REPLACES the staleness heuristic.
- [ ] `activate(...)` gains `endsAt: Date?`. Keep back-compat: if a caller passes neither `endsAt` nor a duration, default to `now + defaultSessionMinutes` (a new constant, 50) so NO door can create an open-ended session. Log a warning if a `.manual`/`.crossDevice` activate arrives with `endsAt == nil` (catch missed doors in QA).
- [ ] Tests (standalone harness): expired when end in past; not expired when future; nil-end (legacy) handling; `extending(to:)` moves end; load-from-disk with past end → off; with future end → focus.
- [ ] Build + commit `feat(session): Period.endsAt + expiry/extend + load honors end-vs-now`.

## Task 2: Every start door sets an end; generalize the auto-end timer

**Files:** AppDelegate.swift (the start doors + `activateScheduledFocusSession`'s timer), MainWindow.swift, FocusMonitor.swift, FocusStatePoller.swift.

- [ ] Generalize the scheduled one-shot end-timer (AppDelegate ~2669) into a `armSessionEndTimer(for period:)` that arms for ANY session with `endsAt`, fires `endCurrentSession(reason:"session end")` at `endsAt` if the same period is still live + `.focus`. Call it from `activate`'s `.off→.focus` transition (or right after each start door), not just the scheduled path.
- [ ] Every manual start door passes a duration→`endsAt`: dashboard toggle, `startIntentionSession`, `startDailyFocusSession`, menu/hotkey, warm-reentry. Default `defaultSessionMinutes` (50) where the UI doesn't yet collect one (Task 5 adds the picker; until then default).
- [ ] Cross-device/poller engage: when the backend row carries an end (`expires_at`), pass it as `endsAt`; the poller already learns `expires_at` (BackendClient ~762).
- [ ] Build + commit `feat(session): all start doors set endsAt; unified auto-end timer`.

## Task 3: Stop = end:=now; Extend = end:=later; backend `extend` action

**Files:** FocusModeController.swift, AppDelegate.swift, BackendClient.swift, intentional-backend (main.py).

- [ ] **Backend:** add `action: "extend"` to `/focus/toggle` (or a new `/focus/extend`) that sets the active row's `expires_at = new_end` and re-broadcasts. (Reuse the `duration→expires_at` code at the `_create_focus_session` site.) Keep `stop` = `_end_focus_session` (status=ended).
- [ ] **Mac stop:** `endCurrentSession` already deactivates locally + POSTs stop. Add a **confirmed-stop tombstone:** record the stopped `periodId`/`session_id` in a `recentlyStoppedSessionIds` set (in-memory + brief disk persistence) so the poller won't resurrect it (Task 4). Retry the stop POST until it 200s (bounded retries).
- [ ] **Mac extend:** `FocusModeController.extendCurrentPeriod(byMinutes:)` updates `endsAt`, re-arms the end-timer, persists, and AppDelegate POSTs the backend `extend`. Cross-device picks up the new `expires_at`.
- [ ] Build + commit (Mac) + deploy (backend) `feat(session): stop=end-now (tombstoned), extend=push-end + backend extend action`.

## Task 4: Launch + poller honor end-vs-now; never resurrect ended/stopped

**Files:** AppDelegate.swift (boot reconcile), FocusStatePoller.swift.

- [ ] **Boot reconcile:** before re-engaging `.focus` from disk, check `currentPeriod.isExpired(asOf: now)` — if expired, deactivate instead of re-engaging. (Task 1 already drops expired state in `loadFromDisk`; this is the enforcement-side guard.)
- [ ] **Poller:** before calling `engage(...)`, skip if the backend session_id is in `recentlyStoppedSessionIds`, OR if the row's `expires_at <= now` (defensive — backend already filters, but don't trust a single source). Only re-engage genuinely-active, non-tombstoned sessions.
- [ ] Build + commit `fix(session): boot + poller refuse expired/just-stopped sessions`.

## Task 5: Pill — count down for manual, pre-end warning + grace + Extend button

**Files:** DeepWorkTimerController.swift, FocusMonitor.swift (nudge/transition wiring), dashboard pill bridge if needed.

- [ ] Route manual sessions through the **count-down** display (the `endsAt` path ~455-469) instead of count-up. Since every period now has `endsAt`, the pill always has a target.
- [ ] **Pre-end warning:** at `remaining <= 60s` (the existing `isApproachingEnd`), show an **Extend** affordance in the pill ("1 min left — Extend +25?") plus the implicit "let it end."
- [ ] **Grace:** when `remaining <= 0`, hold enforcement for a short grace (e.g. 20s) showing "Session ended — Extend?" before fully dropping to `.off`. If Extend tapped within grace (or within the Task-3 ~30-60s window) → continue the SAME session (extend `endsAt`); else → end + celebrate.
- [ ] Wire the Extend tap → `extendCurrentPeriod(byMinutes:)` (Task 3).
- [ ] Build + commit `feat(pill): count-down + pre-end Extend warning + end grace`.

## Task 6: Celebration fires on session end (generalize from block-keyed)

**Files:** FocusMonitor.swift, AppDelegate.swift.

- [ ] Generalize the celebration trigger so it fires on ANY `.focus → .off` that wasn't an Extend-continuation — not only scheduled-block ends. Key it on the ended `periodId` (not only `celebrationForBlockId`). Manual session auto-end and manual stop both show the end ritual/celebration.
- [ ] Guard against double-fire and against firing on an Extend (which keeps the same session live).
- [ ] Build + commit `feat(session): end-of-session celebration for all sessions, not just blocks`.

## Task 7: Migration of legacy persisted/in-flight sessions

**Files:** FocusModeController.swift (loadFromDisk), one-shot.

- [ ] A `focus_mode_state.json` written by the OLD model (schemaVersion ≤4, `.focus`, no `endsAt`): on load, assign `endsAt = startedAt + defaultSessionMinutes`; if that's already in the past → `.off`. Never rehydrate an end-less focus session. (This is the transition safety for the exact phantom we hit.)
- [ ] Build + commit `fix(session): migrate legacy end-less persisted sessions`.

## Task 8: VM verification (touches enforcement → Tart VM, per test-in-VM rule)

- [ ] In the VM: start a manual session with a short duration (QA override for, say, 2 min) → pill counts DOWN → at 1 min the Extend warning shows → let it expire → grace shows → celebration fires → state goes `.off`, enforcement drops cleanly.
- [ ] Extend path: tap Extend → end pushes out, pill keeps counting down, backend `expires_at` updated (verify via `/focus/active`).
- [ ] Phantom regression test: start a session, kill the app before stop, relaunch AFTER the end time → app comes up `.off` (session expired), NOT a resurrected phantom. Start, kill before stop, relaunch BEFORE end → resumes with correct remaining time.
- [ ] Stop tombstone: stop a session, confirm the 2s poller does NOT re-engage it.
- [ ] Screenshot evidence; write results.

---

## Self-review checklist
- **Invariant holds:** every `.focus` period has `endsAt`; no door can create `endsAt == nil` (default + QA warning log). Extend only moves a concrete end — never reopens "open-ended."
- **Phantom class killed:** lost stop → dies at end; restart-after-end → `.off`; poller won't resurrect stopped/expired.
- **No silent unprotected gap:** pre-end warning + grace (Task 5) before enforcement drops.
- **Blast radius handled:** count-down already existed (reused); celebration generalized (Task 6); legacy state migrated (Task 7); cross-device end via backend `extend` (Task 3).
- **Unaffected confirmed:** morning gate + activity tracker read `isOn` only; scheduled blocks unified not broken; bedtime ends at wake (no duration picker).

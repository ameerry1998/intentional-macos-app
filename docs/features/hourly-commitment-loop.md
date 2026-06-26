---
feature: HourlyCommitmentLoop
status: wip
owner: Intentional Mac
last_verified: 2026-06-25
files:
  - Intentional/PlanningMode.swift
  - Intentional/CommitChipsBuilder.swift
  - Intentional/PlanlessGateOverlay.swift
  - Intentional/FocusMonitor.swift
  - Intentional/FocusModeController.swift
  - Intentional/AppDelegate.swift
  - Intentional/DeepWorkTimerController.swift
  - Intentional/BlockStartPolicy.swift
  - Intentional/MainWindow.swift
  - Intentional/dashboard.html
related:
  - focus-sessions
  - rules
---

## TL;DR

Instead of one daily "plan your whole day" gate, **Plan on the Fly** throws a full-screen wall whenever you're active but haven't committed the current hour; you pick a weekly goal (or "no goal") and Start a real 60-minute focus session, or tap "I'll plan later" for a 30-minute reprieve (max 3/day). Focusing earns break minutes (the existing shared-allowance reward); the hour ends, the wall returns.

---

## Status & scope (2026-06-23)

**MVP — merged to `main`, code-verified, runtime (VM) verification still pending.** Built this session as the "MVP" slice of the Hourly Commitment Loop spec; every commit was spec- + quality-reviewed and a final integration review caught + fixed two cross-seam bugs. `status: wip` until the live GUI pass runs in the Tart VM (wall renders, pill counts down, "Keep going +30" appears, reprieve timing; plus one rare restart-after-end pill flicker to eyeball).

**Deliberately deferred (NOT in this MVP):**

- **Per-site daily time limits + the +/- earned-minute allocation cards** (spec D11). This MVP runs on the *existing single shared allowance pool*, not per-site budgets. Building per-site limits also requires fixing the activity-tracker domain-key mismatch first (`www.youtube.com` recorded vs `youtube.com` rule key).
- **Plan-Ahead gap-fill:** in Plan Ahead mode the hourly wall does NOT yet fill the gaps between scheduled blocks — that mode keeps the legacy once-a-day, whole-day (0.70 coverage) gate unchanged.
- **Anti-gaming earn grace:** the spec's ~2-min active-time grace before a commit starts earning is not implemented; earning uses the existing focus→minutes path.

Spec: `docs/superpowers/specs/2026-06-21-hourly-commitment-loop-design.md` (§8 D5–D15 authoritative). Plan: `docs/superpowers/plans/2026-06-22-hourly-commitment-loop-s4-mvp.md`.

---

## ⚠️ Known issues / open critiques (2026-06-25 dogfood) — NEXT WORK

Full context + suggested order in `docs/handoff-hourly-commitment-loop-2026-06-25.md`. Three live-dogfood critiques:

1. **Daily gate is unclickable + daily/hourly should be independently toggleable.** The legacy "Plan My Day / Quick session / Snooze" daily overlay doesn't respond to clicks / won't dismiss (likely the same keyboard/click-focus class as the C `KeyableBorderlessWindow` fix, or it's the OLD production build). The user wants to enable a daily prompt AND an hourly prompt (one or both), not a single mutually-exclusive mode.
2. **The "What's the next hour for?" picker shows EVERY weekly goal ever set — a regression from Fix B.** `CommitChipsBuilder` dropped the week filter entirely. Correct behavior: show only the **current week's** goals; **archive/delete weekly goals at week end** (lifecycle that doesn't exist); show a **clear empty state** when there are none; dedupe + hide junk/test goals. **Fix this first.**
3. **No duration selector** — the wall hardcodes 60 min. Add a 15 / 30 / 60 picker (spec D3, deferred) and thread it through `startCommittedHour → activate(scheduledEndAt:)`.

---

## User-visible behavior

- **The mode picker (Settings):** a 3-way control — **Off** / **Plan Ahead** / **Plan on the Fly** (default **Plan on the Fly**). Replaces the old binary "Force morning planning" toggle. Loosening it (toward Off, or Plan-on-the-Fly → Plan Ahead) is partner-gated under Strict Mode; tightening is free.
- **The wall fires** (Plan on the Fly) when you are active (idle < 60s), in your wake window, NOT in a focus session, NOT in a scheduled block, NOT bedtime, and have no active reprieve. It re-arms after every session gap (not once/day). It is a non-skippable full-screen overlay.
- **On the wall:** "What's the next hour for?" — a row of this-week weekly-goal chips (or just "No goal" if you have none) + **Start the hour →**, and a secondary **I'll plan later (N× left today)**.
  - **Start** → begins a real 60-minute `.manual` focus session against the chosen goal; the wall dismisses; the pill shows a **count-DOWN** to the hour's end.
  - **I'll plan later** → a 30-minute reprieve (max 3/day, resets at local midnight). The wall dismisses and stays away for 30 min; **normal blocking is unchanged** (it is a planning skip, not a scroll pass). At the daily cap the wall stays up with a "no reprieves left today" note.
- **During the committed hour:** the pill counts down. In the **last 60 seconds** a **Keep going +30** button appears — tap it to push the end 30 minutes later without ending the session (the pill slides forward; the old shut-off timer is invalidated so the session can't be killed early).
- **At the hour's end:** the session deactivates and the wall **re-fires immediately**. Focusing during the hour credits the existing shared-allowance break minutes (visible in the dashboard allowance card + pill).
- **Scheduled blocks (D6):** in Plan on the Fly, scheduled blocks no longer hard auto-start — they prompt (the app initiates the *moment*, never the *task*).
- **Off** disables the whole gate. **Plan Ahead** keeps today's once-a-day whole-day planning gate.

## Architecture

```mermaid
flowchart TD
    Mode{PlanningMode.current}
    Mode -->|off| Disabled[No gate]
    Mode -->|planAhead| DayGate[Legacy 0.70 day-coverage gate, once/day]
    Mode -->|planOnTheFly| Pure[PlanlessGateLogic.planOnTheFlyWallShouldFire]
    Pure -->|all clear| Wall[PlanlessGateOverlay — non-skippable]
    Pure -->|in session / reprieve / block / bedtime / off-window| NoWall[No wall]
    Wall -->|Start goal| Commit[AppDelegate.startCommittedHour]
    Wall -->|I'll plan later| Reprieve[PlanLaterReprieve.grantReprieve 30m x3/day]
    Commit --> Activate[FocusModeController.activate .manual, scheduledEndAt = +60m]
    Activate --> Timers[armSessionExpiryTimers: warn @-60s + expiry @end]
    Activate --> Pill[DeepWorkTimerController count-DOWN]
    Timers -->|@-60s| KeepGoing[pill 'Keep going +30' -> extendCurrentPeriod]
    Timers -->|@end| End[endCommittedSession: deactivate + fireHourlyWallNow]
    End --> Wall
    Activate --> Earn[onStateChanged .focus->.off -> postAllowanceEarn]
```

## Data flow

```mermaid
sequenceDiagram
    participant Poll as FocusMonitor 60s poll
    participant Logic as PlanlessGateLogic
    participant Wall as PlanlessGateOverlay
    participant App as AppDelegate
    participant FMC as FocusModeController
    participant Pill as DeepWorkTimerController

    Poll->>Logic: planOnTheFlyWallShouldFire(live inputs)
    Logic-->>Poll: true (uncommitted + active)
    Poll->>Wall: showPlanlessGate (chips from CommitChipsBuilder)
    Wall->>App: onCommit(goalId, title)
    App->>FMC: activate(.manual, scheduledEndAt=+60m)
    App->>App: armSessionExpiryTimers(periodId, endAt)
    App->>Pill: count-down to scheduledEndAt
    Note over App,Pill: at end-60s -> attach 'Keep going +30'
    App->>FMC: (at end) endCommittedSession -> deactivate(.manual)
    App->>Wall: fireHourlyWallNow (re-fire at expiry)
    FMC->>App: onStateChanged .focus->.off -> postAllowanceEarn
```

## Files

| File | Lines | Role |
|------|-------|------|
| `Intentional/PlanningMode.swift` | ~180 | 3-state mode enum + back-compat `current()`/`set()`; `PlanLaterReprieve` (30m × 3/day); pure `PlanlessGateLogic.planOnTheFlyWallShouldFire` |
| `Intentional/CommitChipsBuilder.swift` | ~30 | Pure this-week / non-done / non-dropped Weekly-Goal → `(id, title)` chip mapping |
| `Intentional/PlanlessGateOverlay.swift` | ~340 | The non-skippable wall; `commitMode` chip-picker layout + Start + "I'll plan later"; legacy plan-ahead layout |
| `Intentional/FocusMonitor.swift` | gate region | `morningGateEnabled`/`morningPlanUnsatisfied` (mode branch), `checkPlanlessEscalation` (re-arm each gap), `showPlanlessGate`, `fireHourlyWallNow`, committed-session pill routing |
| `Intentional/FocusModeController.swift` | +`extendCurrentPeriod` | Session state; `extendCurrentPeriod(toEnd:)` pushes the end later preserving the period id |
| `Intentional/AppDelegate.swift` | +commit/timers | `startCommittedHour`, `armSessionExpiryTimers`/`endCommittedSession`/`startKeepGoingExtension`, `planLaterReprieve` store, boot-reconcile re-arm |
| `Intentional/DeepWorkTimerController.swift` | +extend UI | Count-down pill; `TimerExtendData` + "Keep going +30" button in the `.timer` body; `updateEndsAt` |
| `Intentional/BlockStartPolicy.swift` | ~100 | D6 `AlwaysPromptBlockStartPolicy` — scheduled blocks prompt (never auto-start) in Plan on the Fly |
| `Intentional/MainWindow.swift` | bridge | `SAVE_PLANNING_MODE` handler + settings echo + strict-gated loosen |
| `Intentional/dashboard.html` | settings | The 3-way Planning Mode control + `hydratePlanningMode` receiver + JS strict gate |

## Key functions

| Function | What it does | Called by |
|----------|-------------|-----------|
| `PlanlessGateLogic.planOnTheFlyWallShouldFire(...)` | Pure: wall fires only if planOnTheFly + out-of-session + no block + not bedtime + in wake window + no reprieve | `FocusMonitor.morningPlanUnsatisfied` |
| `FocusMonitor.showPlanlessGate()` | Builds + shows the wall; wires commit chips, `onCommit`, `onPlanLater` | `checkPlanlessEscalation`, `fireHourlyWallNow` |
| `AppDelegate.startCommittedHour(goalId:goalTitle:)` | Activates a 60-min `.manual` session + arms expiry timers | overlay `onCommit` |
| `AppDelegate.armSessionExpiryTimers(periodId:endAt:)` | One-shot warning @end-60s + hard expiry @end, keyed by period id; re-arm invalidates stale timers | `startCommittedHour`, `startKeepGoingExtension`, boot reconcile |
| `AppDelegate.endCommittedSession(periodId:)` | Guarded end at expiry: deactivate(.manual) + `fireHourlyWallNow` | expiry timer |
| `FocusModeController.extendCurrentPeriod(toEnd:)` | Rebuilds the live Period with a later `scheduledEndAt`, same id; persists | `startKeepGoingExtension` |
| `PlanLaterReprieve.grantReprieve(now:)` | Opens a 30-min reprieve; false at the 3/day cap; resets per local day | overlay `onPlanLater` |
| `CommitChipsBuilder.chips(from:weekOf:)` | This-week, non-done/dropped goals → chips | `showPlanlessGate` |

## Configuration

| Key | Where | Default | Notes |
|-----|-------|---------|-------|
| `planningMode` | UserDefaults (Mac) | (absent → back-compat) | `"off"` / `"planAhead"` / `"planOnTheFly"`. If absent, maps legacy `forceMorningPlanningEnabled` (absent/true → planOnTheFly, false → off) |
| `forceMorningPlanningEnabled` | UserDefaults (Mac) | `true` | Legacy Bool; only read for back-compat when `planningMode` is absent. Intentionally NOT registered as a default that would null the mapping |
| `planLaterReprieveUntilEpoch` / `planLaterReprieveDay` / `planLaterReprieveCount` | UserDefaults (Mac) | unset / `0` | Reprieve window end, local day, count-used-today |
| `reprieveDurationMinutes` / `reprieveDailyCap` | const (`PlanningMode.swift`) | `30` / `3` | Reprieve knobs |
| committed-hour duration | const (`AppDelegate.startCommittedHour`) | `60` min | No duration picker in MVP (D3 default) |
| `morningGateTestForce` | UserDefaults (Mac) | unset | QA override — bypasses the wake-window guard so the wall can be forced in the VM |

## Edge cases & limitations

- **Count-down only for sessions with `scheduledEndAt`.** A committed hour drives the count-DOWN pill (and thus the "Keep going +30" button) *because* it carries `scheduledEndAt`. Open-ended `.manual` sessions (dashboard toggle / cross-device / puck) have no `scheduledEndAt` and still count UP — the gate is `source == .manual && scheduledEndAt != nil`. Real `.schedule` blocks are unaffected (they count down via their own block).
- **Restart mid-hour is sticky.** Boot-reconcile re-injects the synthetic block + re-arms `armSessionExpiryTimers` for a restored `.manual` + `scheduledEndAt` session, so the hour still ends on time after an app restart. A restart *after* the end ends it immediately and re-fires the wall. (Known minor: a one-run-loop-turn start-ritual pill flicker is possible in the restart-after-end edge case; it self-corrects — flagged for the VM eyeball.)
- **The session IS the commitment.** `SegmentCommitmentStore` (built in an earlier slice) is loaded at launch but stays **dormant** in this MVP — the focus session itself suppresses the wall (`isOn`) and carries the end. No redundant commitment state.
- **Reprieve is a planning skip, not a scroll pass.** "I'll plan later" never unblocks anything; normal blocking persists for the 30 minutes. Out of reprieves → the wall stays up.
- **Reward is shared-pool, not per-site (yet).** Earning credits the single shared allowance; the per-site limits + allocation cards (D11) are deferred (see Status & scope).
- **Plan Ahead does not gap-fill (yet).** Plan Ahead keeps the legacy once-a-day whole-day gate; the hourly wall only runs in Plan on the Fly.

## Decision history

- **2026-06-23** — MVP merged to `main` (fast-forward). 4 phases / 26 tasks + reprieve-reachability fix + 2 integration-bug fixes (count-up pill; restart orphan). `status: wip` pending VM verification.
- **2026-06-22** — Gate design resolved (spec D6–D15): "I'll plan later" reprieve (D10) replaces the earlier "free time = unblock" framing (D9 superseded); earned minutes raise per-site limits (D11, deferred); time-triggered wall + Keep going (D12); commit-starts-a-session (D13); 3-state mode (D14); one-screen wall, goal-chips-only v1 (D15).
- **2026-06-22** — Chosen build order: ship the MVP loop on the *existing* shared-allowance reward first; per-site limits + allocation cards as a fast-follow.
- **2026-06-21** — Spec written: shrink the daily planning tax to an hourly commitment, pay a visible earned-break carrot, keep the teeth.

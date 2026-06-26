---
feature: HourlyCommitmentLoop
status: wip
owner: Intentional Mac
last_verified: 2026-06-26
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

The **hourly** gate throws a full-screen wall whenever you're active but haven't committed the current stretch; you pick a **current-week** weekly goal (or type what you're working on) and Start a real focus session of your chosen length (**15 / 30 / 60 min**), or tap "I'll plan later" for a 30-minute reprieve (max 3/day). Focusing earns break minutes (the existing shared-allowance reward); the session ends, the wall returns. The **daily** "plan your day" gate and the **hourly** gate are now **independent on/off switches** — run either, both, or neither.

---

## Status & scope (2026-06-23)

**MVP — merged to `main`, code-verified, runtime (VM) verification still pending.** Built this session as the "MVP" slice of the Hourly Commitment Loop spec; every commit was spec- + quality-reviewed and a final integration review caught + fixed two cross-seam bugs. `status: wip` until the live GUI pass runs in the Tart VM (wall renders, pill counts down, "Keep going +30" appears, reprieve timing; plus one rare restart-after-end pill flicker to eyeball).

**Deliberately deferred (NOT in this MVP):**

- **Per-site daily time limits + the +/- earned-minute allocation cards** (spec D11). This MVP runs on the *existing single shared allowance pool*, not per-site budgets. Building per-site limits also requires fixing the activity-tracker domain-key mismatch first (`www.youtube.com` recorded vs `youtube.com` rule key).
- **Plan-Ahead gap-fill:** in Plan Ahead mode the hourly wall does NOT yet fill the gaps between scheduled blocks — that mode keeps the legacy once-a-day, whole-day (0.70 coverage) gate unchanged.
- **Anti-gaming earn grace:** the spec's ~2-min active-time grace before a commit starts earning is not implemented; earning uses the existing focus→minutes path.

Spec: `docs/superpowers/specs/2026-06-21-hourly-commitment-loop-design.md` (§8 D5–D15 authoritative). Plan: `docs/superpowers/plans/2026-06-22-hourly-commitment-loop-s4-mvp.md`.

---

## v2 — 2026-06-25 dogfood critiques RESOLVED (code-complete, pending VM verification)

The three live-dogfood critiques from `docs/handoff-hourly-commitment-loop-2026-06-25.md` were fixed this session (spec: `docs/superpowers/specs/2026-06-26-hourly-commitment-loop-v2-design.md`, plan: `docs/superpowers/plans/2026-06-26-hourly-commitment-loop-v2-plan.md`). Each slice was spec- + quality-reviewed; an integration review caught + fixed a `BlockStartPolicy` consolidation bug. Live VM verification is the one remaining step (`status: wip`).

1. **Independent daily + hourly gates (was: mutually-exclusive mode + "unclickable" daily gate).** The 3-state `PlanningMode` is replaced by two independent persisted booleans (`PlanningGates.dailyEnabled` / `.hourlyEnabled`), migrated once from the legacy mode. A pure `PlanlessGateComposition` arbitrates: the daily gate governs while the day is unplanned; once planned (or daily off), the hourly wall fills uncommitted active stretches. The "unclickable daily gate" is treated **evidence-first** — the dev build's legacy wall is fully wired (`KeyableBorderlessWindow`); the failing screenshot was the stale production build. Confirmed live in the VM step.
2. **Current-week picker (was: every goal ever, the Fix B regression).** `CommitChipsBuilder` re-scopes to `weekOf == thisMonday` ("archive" is *derived* from `weekOf` — no mutation, no cron). Within the week: dedupe by normalized title, drop blanks, sort in-progress first, cap at 8. Unscheduled goals are excluded. A real **empty state** ("No goals set for this week — just tell me what you're working on") makes the freeform field the primary path, and a freeform commit can opt-in to **save itself as a current-week goal**.
3. **Duration picker.** A **15 / 30 / 60** selector on the wall (remembered across sessions) threads through `startCommittedHour(durationMinutes:) → activate(scheduledEndAt:)`. "Keep going +30" near the end is unchanged.

---

## User-visible behavior

- **The switches (Settings):** two independent toggles — **Plan my day** (daily) and **Commit by the hour** (hourly). Run either, both, or neither. (Migrated once from the retired 3-state mode: planAhead → daily on, planOnTheFly → hourly on, off → both off.) Turning a switch **off** is loosening — partner-gated under Strict Mode (the existing `morning_planning` lock, via `forceMorningPlanningLockEngaged()`, read from the daemon flag); turning one on is free.
- **The hourly wall fires** when the hourly switch is on, you are active (idle < 60s), in your wake window, NOT in a focus session, NOT in a scheduled block, NOT bedtime, and have no active reprieve. It re-arms after every session gap (not once/day). When **both** switches are on, the daily "plan your day" wall takes precedence while the day is unplanned; once you've planned, the hourly wall fills the gaps.
- **On the hourly wall:** "What's the next hour for?" — a row of **current-week** weekly-goal chips (deduped, capped at 8, in-progress first), a freeform **"What are you working on?"** field, a **15 / 30 / 60 min** duration picker, **Start →**, and a secondary **I'll plan later (N× left today)**.
  - **Empty week:** if no goals are tagged to the current week, the chip row is replaced by "No goals set for this week — just tell me what you're working on," and the freeform field is the primary path. Ticking **"Save as a goal for this week"** on a freeform commit creates a current-week goal so it becomes a chip next time.
  - **Start** → begins a real `.manual` focus session of the chosen length against the picked goal (or the typed objective); the wall dismisses; the pill shows a **count-DOWN** to the session's end. The chosen duration is remembered.
  - **I'll plan later** → a 30-minute reprieve (max 3/day, resets at local midnight). The wall dismisses and stays away for 30 min; **normal blocking is unchanged** (it is a planning skip, not a scroll pass). At the daily cap the wall stays up with a "no reprieves left today" note.
- **During the committed session:** the pill counts down. In the **last 60 seconds** a **Keep going +30** button appears — tap it to push the end 30 minutes later without ending the session (the pill slides forward; the old shut-off timer is invalidated so the session can't be killed early).
- **At the hour's end:** the session deactivates and the wall **re-fires immediately**. Focusing during the hour credits the existing shared-allowance break minutes (visible in the dashboard allowance card + pill).
- **Scheduled blocks (D6):** when the **hourly** switch is on (`PlanningGates.hourlyEnabled`), scheduled blocks no longer hard auto-start — they prompt (the app initiates the *moment*, never the *task*).
- **Both switches off** disables the whole gate. **Plan my day** alone keeps the once-a-day whole-day (0.70 coverage) planning gate.

## Architecture

```mermaid
flowchart TD
    Gates{PlanlessGateComposition.decide<br/>dailyEnabled / hourlyEnabled}
    Gates -->|none| Disabled[No gate]
    Gates -->|daily| DayGate[Legacy 0.70 day-coverage wall, once/day]
    Gates -->|hourly| Wall[PlanlessGateOverlay commit wall — non-skippable]
    Wall -->|Start goal/objective + 15/30/60| Commit[AppDelegate.startCommittedHour durationMinutes, saveAsGoal]
    Wall -->|I'll plan later| Reprieve[PlanLaterReprieve.grantReprieve 30m x3/day]
    Commit -->|saveAsGoal + freeform| Save[IntentionStore.create weekOf = thisMonday]
    Commit --> Activate[FocusModeController.activate .manual, scheduledEndAt = +N min]
    Activate --> Timers[armSessionExpiryTimers: warn @-60s + expiry @end]
    Activate --> Pill[DeepWorkTimerController count-DOWN]
    Timers -->|@-60s| KeepGoing[pill 'Keep going +30' -> extendCurrentPeriod]
    Timers -->|@end| End[endCommittedSession: deactivate + fireHourlyWallNow]
    End --> Gates
    Activate --> Earn[onStateChanged .focus->.off -> postAllowanceEarn]
```

Chips come from `CommitChipsBuilder.chips(from:weekOf:)` — current-week, deduped, capped, sorted. The daily wall is the legacy `legacyContent`; the hourly wall is `commitContent`. `FocusMonitor.currentGateDecision()` is the single arbiter consumed by `morningGateEnabled`, `checkPlanlessEscalation` (once/day for daily, continuous for hourly), and `showPlanlessGate` (which wall).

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
| `Intentional/PlanningMode.swift` | ~265 | `PlanningGates` (two-bool daily/hourly + one-shot migration + `isLoosening`); `PlanlessGateComposition.decide` (which wall); `PlanLaterReprieve` (30m × 3/day); pure `PlanlessGateLogic.planOnTheFlyWallShouldFire`. Retired 3-state `PlanningMode` enum kept only as the migration source |
| `Intentional/CommitChipsBuilder.swift` | ~50 | Pure **current-week** / non-done / non-dropped Weekly-Goal → `(id, title)` chips; dedupe by normalized title, drop blanks, sort in-progress first, cap 8 |
| `Intentional/PlanlessGateOverlay.swift` | ~470 | The non-skippable wall; `commitContent` chip-picker / empty state / freeform "save as goal" checkbox / 15-30-60 `durationPicker` + Start + "I'll plan later"; legacy daily layout; unified `onCommit(id,title,minutes,save)` |
| `Intentional/FocusMonitor.swift` | gate region | `morningGateEnabled` (daily‖hourly), `currentGateDecision()` (single arbiter via `PlanlessGateComposition`), `morningPlanUnsatisfied`, `withinWakeWindowNow`, `checkPlanlessEscalation` (once/day daily, continuous hourly), `showPlanlessGate`, `fireHourlyWallNow` |
| `Intentional/FocusModeController.swift` | +`extendCurrentPeriod` | Session state; `extendCurrentPeriod(toEnd:)` pushes the end later preserving the period id |
| `Intentional/AppDelegate.swift` | +commit/timers | `startCommittedHour`, `armSessionExpiryTimers`/`endCommittedSession`/`startKeepGoingExtension`, `planLaterReprieve` store, boot-reconcile re-arm |
| `Intentional/DeepWorkTimerController.swift` | +extend UI | Count-down pill; `TimerExtendData` + "Keep going +30" button in the `.timer` body; `updateEndsAt` |
| `Intentional/BlockStartPolicy.swift` | ~100 | D6 `AlwaysPromptBlockStartPolicy` — scheduled blocks prompt (never auto-start) when `PlanningGates.hourlyEnabled` |
| `Intentional/MainWindow.swift` | bridge | `SAVE_DAILY_GATE` / `SAVE_HOURLY_GATE` → `applyPlanningGateChange` (strict-gated loosen via `forceMorningPlanningLockEngaged`); settings echo of both booleans + derived `planningMode` alias |
| `Intentional/dashboard.html` | settings | Two toggle switches (`daily-gate-toggle` / `hourly-gate-toggle`) + `hydratePlanningGates` receiver + per-switch JS strict gate |

## Key functions

| Function | What it does | Called by |
|----------|-------------|-----------|
| `PlanningGates.dailyEnabled` / `.hourlyEnabled` | Two independent switches; migrate-once from legacy then own the state | `FocusMonitor`, `BlockStartPolicy`, `MainWindow` |
| `PlanlessGateComposition.decide(...)` | Pure: `.daily` if daily-on & day-unplanned, else `.hourly` if hourly-on & guards pass, else `.none` | `FocusMonitor.currentGateDecision` |
| `PlanlessGateLogic.planOnTheFlyWallShouldFire(...)` | Pure hourly guards: out-of-session + no block + not bedtime + in wake window + no reprieve | `FocusMonitor.currentGateDecision` |
| `FocusMonitor.showPlanlessGate()` | Builds + shows the wall (commit vs legacy by the decision); wires chips, `onCommit`, `onPlanLater` | `checkPlanlessEscalation`, `fireHourlyWallNow` |
| `AppDelegate.startCommittedHour(goalId:goalTitle:durationMinutes:saveAsGoal:)` | Activates an N-min `.manual` session + arms expiry timers; optionally saves a freeform objective as a current-week goal | overlay `onCommit` |
| `AppDelegate.armSessionExpiryTimers(periodId:endAt:)` | One-shot warning @end-60s + hard expiry @end, keyed by period id; re-arm invalidates stale timers | `startCommittedHour`, `startKeepGoingExtension`, boot reconcile |
| `AppDelegate.endCommittedSession(periodId:)` | Guarded end at expiry: deactivate(.manual) + `fireHourlyWallNow` | expiry timer |
| `FocusModeController.extendCurrentPeriod(toEnd:)` | Rebuilds the live Period with a later `scheduledEndAt`, same id; persists | `startKeepGoingExtension` |
| `PlanLaterReprieve.grantReprieve(now:)` | Opens a 30-min reprieve; false at the 3/day cap; resets per local day | overlay `onPlanLater` |
| `CommitChipsBuilder.chips(from:weekOf:)` | Current-week, non-done/dropped goals → chips; dedupe/blank-drop/sort/cap-8 | `showPlanlessGate` |

## Configuration

| Key | Where | Default | Notes |
|-----|-------|---------|-------|
| `dailyGateEnabled` / `hourlyGateEnabled` | UserDefaults (Mac) | (seeded once from legacy) | The two independent gate switches (`PlanningGates`). Seeded once on first read from `planningMode`/`forceMorningPlanningEnabled`, then they own the state |
| `planningGatesMigratedV1` | UserDefaults (Mac) | unset → `true` after seed | One-shot migration receipt; guards `migrateIfNeeded` so user edits aren't re-seeded |
| `planningMode` | UserDefaults (Mac) | (legacy, no live writer) | Retired 3-state value. Still read once by `PlanningGates.seedFromLegacy`; emitted to the dashboard as a derived back-compat alias for one release. No code writes it anymore |
| `committedHourDurationMinutes` | UserDefaults (Mac) | `60` (when unset) | Remembered duration-picker choice (15/30/60) |
| `forceMorningPlanningEnabled` | UserDefaults (Mac) | `true` | Legacy Bool; only read for back-compat seeding when `planningMode` is absent |
| `planLaterReprieveUntilEpoch` / `planLaterReprieveDay` / `planLaterReprieveCount` | UserDefaults (Mac) | unset / `0` | Reprieve window end, local day, count-used-today |
| `reprieveDurationMinutes` / `reprieveDailyCap` | const (`PlanningMode.swift`) | `30` / `3` | Reprieve knobs |
| `morningGateTestForce` | UserDefaults (Mac) | unset | QA override — bypasses the wake-window guard so the wall can be forced in the VM |

## Edge cases & limitations

- **Count-down only for sessions with `scheduledEndAt`.** A committed hour drives the count-DOWN pill (and thus the "Keep going +30" button) *because* it carries `scheduledEndAt`. Open-ended `.manual` sessions (dashboard toggle / cross-device / puck) have no `scheduledEndAt` and still count UP — the gate is `source == .manual && scheduledEndAt != nil`. Real `.schedule` blocks are unaffected (they count down via their own block).
- **Restart mid-hour is sticky.** Boot-reconcile re-injects the synthetic block + re-arms `armSessionExpiryTimers` for a restored `.manual` + `scheduledEndAt` session, so the hour still ends on time after an app restart. A restart *after* the end ends it immediately and re-fires the wall. (Known minor: a one-run-loop-turn start-ritual pill flicker is possible in the restart-after-end edge case; it self-corrects — flagged for the VM eyeball.)
- **The session IS the commitment.** `SegmentCommitmentStore` (built in an earlier slice) is loaded at launch but stays **dormant** in this MVP — the focus session itself suppresses the wall (`isOn`) and carries the end. No redundant commitment state.
- **Reprieve is a planning skip, not a scroll pass.** "I'll plan later" never unblocks anything; normal blocking persists for the 30 minutes. Out of reprieves → the wall stays up.
- **Reward is shared-pool, not per-site (yet).** Earning credits the single shared allowance; the per-site limits + allocation cards (D11) are deferred (see Status & scope).
- **Gate composition.** With both switches on, the daily "plan your day" wall takes precedence while the day is unplanned (once/day); once the day is substantively planned (or daily is off), the hourly wall fills uncommitted active stretches. The daily branch is decided on day-coverage alone — callers gate it behind `morningGateEngaged()`; only the hourly branch self-guards (session/block/bedtime/window/reprieve).

## Decision history

- **2026-06-26** — v2 polish (the 2026-06-25 dogfood critiques). Current-week picker restored (archive *derived* from `weekOf` — "Archive with its week", no rollover/cron) + dedupe/cap/empty-state/save-as-goal; 15/30/60 duration picker (remembered); 3-state mode → two independent `PlanningGates` switches + `PlanlessGateComposition` precedence + one-shot migration; `BlockStartPolicy` migrated to `PlanningGates.hourlyEnabled` (the SAVE_PLANNING_MODE removal severed the legacy key's last writer). Spec `2026-06-26-hourly-commitment-loop-v2-design.md`, plan `2026-06-26-hourly-commitment-loop-v2-plan.md`. `status: wip` pending the live VM pass.
- **2026-06-23** — MVP merged to `main` (fast-forward). 4 phases / 26 tasks + reprieve-reachability fix + 2 integration-bug fixes (count-up pill; restart orphan). `status: wip` pending VM verification.
- **2026-06-22** — Gate design resolved (spec D6–D15): "I'll plan later" reprieve (D10) replaces the earlier "free time = unblock" framing (D9 superseded); earned minutes raise per-site limits (D11, deferred); time-triggered wall + Keep going (D12); commit-starts-a-session (D13); 3-state mode (D14); one-screen wall, goal-chips-only v1 (D15).
- **2026-06-22** — Chosen build order: ship the MVP loop on the *existing* shared-allowance reward first; per-site limits + allocation cards as a fast-follow.
- **2026-06-21** — Spec written: shrink the daily planning tax to an hourly commitment, pay a visible earned-break carrot, keep the teeth.

# Hourly Commitment Loop — v2 polish (Critiques 1–3)

> Status: design
> Date: 2026-06-26
> Author: pairing session (clean-start chat after the 2026-06-25 handoff)
> Supersedes nothing; refines `docs/superpowers/specs/2026-06-21-hourly-commitment-loop-design.md`
> Source critiques: `docs/handoff-hourly-commitment-loop-2026-06-25.md` §4

## Why this exists

The 2026-06-25 dogfood surfaced three problems with the shipped hourly-commitment
wall. In priority order:

1. **Critique 2 (priority):** the "What's the next hour for?" picker shows *every*
   weekly goal ever created (~15 chips incl. duplicates and `test`/`Aaaa` junk).
   This is a regression from "Fix B" (commit `8b4a0c0`), which deleted the
   current-week filter from `CommitChipsBuilder`.
2. **Critique 3:** the wall hardcodes a 60-minute session. The user wants a
   **15 / 30 / 60** duration picker.
3. **Critique 1:** the daily "plan your day" gate and the hourly "commit an hour"
   gate are mutually exclusive (one 3-state mode). The user wants **independent
   on/off switches** so he can run either, both, or neither. A separately-reported
   "daily gate is unclickable" is treated **evidence-first** (see §4).

All three are refinements to the same wall and ship together as one spec, but the
implementation plan sequences them **2 → 3 → 1** (the user's priority order).

## Locked decisions (from the brainstorm, 2026-06-26)

- **D1 — Picker scope = current ISO week only.** The picker shows only goals whose
  `weekOf == thisMonday`. (User chose "Archive with its week" over "carry forward"
  and "ask me each Monday".)
- **D2 — "Archive" is derived, not stored.** A goal *belongs to* its week via the
  existing `weekOf` field. "This week's goals" = `weekOf == thisMonday`; everything
  older is archived **by construction**. No status mutation, no new column, no cron,
  no migration. Past goals remain in the store for session-history rendering (which
  keys off `weekOf`) — they are simply not *active picker targets*. This is the
  structural fix per "fix the model, not the symptom."
- **D3 — Unscheduled goals (`weekOf == nil`) are excluded** from the picker. They
  do not equal `thisMonday`, so they fall out naturally. Matches the dashboard's
  existing *"stale goals shouldn't be selectable"* rule.
- **D4 — Empty state is a first-class state.** When this week has zero goals, the
  wall shows a single plain line and makes the freeform field the primary path. The
  picker being empty is **expected and acceptable** (the user explicitly accepted
  this trade-off); the freeform escape hatch means empty is never a dead end.
- **D5 — Include the "save freeform as a goal for this week" touch.** When the user
  commits via the freeform field, an opt-in checkbox lets them also save it as a
  current-week goal (so it becomes a chip next time). Default **unchecked** (agency:
  the user ticks it; the app does not auto-create goals). This directly counters the
  empty-picker decay without auto-rolling anything.
- **D6 — Dedupe + blank-drop only; no semantic junk detection.** Collapse goals with
  the same normalized title; drop blank-named goals. Do **not** try to detect
  "junk" like `test`/`Aaaa` by guessing — current-week scoping already removes last
  week's junk, and hiding the user's *own* current-week goals on a guess violates the
  agency rule.
- **D7 — Duration picker = 15 / 30 / 60 discrete buttons**, default 60, remembers
  the last choice. The "Keep going +30" extension stays +30.
- **D8 — Daily + hourly = two independent persisted booleans** (`dailyGateEnabled`,
  `hourlyGateEnabled`). The 3-state `PlanningMode` is replaced; existing settings are
  migrated. (User chose "Independent on/off switches".)
- **D9 — Clickability bug is verify-first.** The code read shows the dev build's
  daily gate is fully wired and clickable. No code fix is presumed; it is verified
  live in the VM before any change (see §4).

## Non-goals

- No "carry forward" or weekly-review rollover of unfinished goals (D1 chose archive).
- No backend cron / server-side archive (D2 derives it).
- No change to session-history accounting, allowance earn, or the reprieve mechanics.
- No redesign of the wall's visual style — only the chip row, empty state, freeform
  checkbox, and duration row change.
- No change to `SegmentCommitmentStore` (stays dormant per the MVP).

---

## Section 1 — Critique 2: current-week picker + empty state + dedupe

### Current behavior (verified)
`CommitChipsBuilder.chips(from:weekOf:now:)` (`Intentional/CommitChipsBuilder.swift:21`)
filters `deletedAt == nil && status != .done && status != .dropped` and maps to
`(id, title)` tuples in `createdAt` order. The `weekOf` param is **present but
unused** — Fix B deleted the `$0.weekOf == weekOf &&` clause. The caller
(`FocusMonitor.showPlanlessGate`, `FocusMonitor.swift:3414-3415`) **already passes
`AppDelegate.mondayOfWeek(containing: nil)`** (the current ISO Monday). So the fix is
contained to the builder — the caller needs no change for scoping.

### New behavior
`CommitChipsBuilder.chips(from:weekOf:now:)`:
1. **Scope to current week:** re-instate `$0.weekOf == weekOf` in the filter. Keep
   excluding `deletedAt != nil`, `.done`, `.dropped`. (Unscheduled `weekOf == nil`
   goals fall out — D3.)
2. **Drop blanks:** exclude goals whose `name.trimmingCharacters(in:.whitespacesAndNewlines)`
   is empty (D6).
3. **Dedupe by normalized title:** group by `name.trimmed.lowercased()`, keep the
   first occurrence (D6). Stable — preserves order of first appearance.
4. **Sort:** by status priority then `createdAt` ascending. Priority:
   `in_progress (0) < planned (1) < slipped (2)`. (in-progress goals — the ones
   you're actively on — surface first.)
5. **Cap at 8 chips** after sort+dedupe. (Rarely hit within one week; a safety cap.)

Implementation note: steps 3–4 require sorting/grouping the `Intention` objects
*before* mapping to tuples (status + createdAt are lost in the tuple). Keep the
function pure and standalone-`swiftc`-testable.

### Empty state on the wall
`PlanlessGateOverlay.swift` `commitContent`:
- Today the chip row is **always** `["No goal"] + commitChips.map { $0.title }`
  (`PlanlessGateOverlay.swift:293-298`). When `commitChips` is empty it shows a lone
  "No goal" chip — not a real empty state.
- **New:** when `viewModel.commitChips.isEmpty`, render **no chip row**; instead show
  one secondary-styled line:
  > *"No goals set for this week — just tell me what you're working on."*
  …directly above the freeform field, and keep the freeform field + Start. The
  `selectedChipIndex` stays `nil` (no-goal path), so Start commits the freeform text.
- When `commitChips` is non-empty, behavior is unchanged except the cleaner list
  (the leading "No goal" pseudo-chip stays as index 0).

### Freeform → save-as-goal touch (D5)
- Add an opt-in checkbox **below the freeform field**, shown only when there are no
  chips selected (i.e., the freeform path): *"Save as a goal for this week"*,
  default **off**.
- Extend the commit callback to carry the flag (see §3 for the unified `onCommit`
  signature, which also gains duration). On commit, when the freeform path is taken,
  the typed text is non-empty, **and** the checkbox is on, the app creates a new
  Weekly Goal: `name = typed text`, `intentText = typed text`, `weekOf = thisMonday`,
  `status = planned`, `aiScoringEnabled = true`, empty allow lists. Creation goes
  through `IntentionStore.create(...)` (which pushes to the backend + persists the
  cache). Failure is non-fatal — the committed hour still starts; we just log.
- This is additive: it never blocks the session start and never auto-creates without
  the explicit tick.

### Files
- `Intentional/CommitChipsBuilder.swift` — scoping/dedupe/sort/cap.
- `Intentional/PlanlessGateOverlay.swift` — empty-state branch, freeform checkbox,
  unified `onCommit` (see §3).
- `Intentional/FocusMonitor.swift` — `showPlanlessGate` already passes the right
  `weekOf`; wires the new `onCommit` (goalId, goalTitle, durationMinutes, saveAsGoal).
- `Intentional/AppDelegate.swift` — `startCommittedHour` gains `saveAsGoal` handling
  (creates the goal when set) in addition to duration (see §2).
- `IntentionalTests/CommitChipsBuilderTests.swift` — update assertions: week-scoping
  restored, dedupe, blank-drop, cap, sort order, unscheduled excluded.

---

## Section 2 — Critique 3: duration picker (15 / 30 / 60)

### Current behavior (verified)
`startCommittedHour(goalId:goalTitle:)` (`AppDelegate.swift:2501`) hardcodes
`let duration: TimeInterval = 60 * 60`. `commitContent` shows the literal
*"60 minutes…"* (`PlanlessGateOverlay.swift:344`). The pill countdown derives from
`endsAt`, so it already adapts to any end time. The warning timer fires at
`endAt - 60s` (`AppDelegate.swift:2863`) and `isApproachingEnd = remaining <= 60`
(`DeepWorkTimerController.swift:478`) gates the "+30" button.

### New behavior
- **Duration row** in `commitContent`: three buttons `15` / `30` / `60` (minutes),
  single-select, styled like the chips. State `@State selectedDurationMinutes: Int`,
  initialized from `UserDefaults.standard.integer(forKey: "committedHourDurationMinutes")`
  with a fallback to **60** when 0/unset. Placed between the freeform field and the
  Start button.
- **On Start:** persist `selectedDurationMinutes` to UserDefaults
  (`committedHourDurationMinutes`) so the choice is remembered, and pass it through
  the unified `onCommit`.
- **Dynamic copy:** replace the literal with
  *"{N} minutes. Your browsers unlock for this goal until it's up."*
- **Plumbing:** `startCommittedHour(goalId:goalTitle:durationMinutes:saveAsGoal:)`
  computes `duration = durationMinutes * 60`; the rest (activate `scheduledEndAt`,
  `armSessionExpiryTimers`, pill) is unchanged and already end-time-driven.
- **Warning window stays 60s before end** for all durations (a 60s heads-up on a
  15-min session is still proportionate). The "+30" extension stays +30 (D7).

### Unified `onCommit` signature
The commit callback gains duration and the save-as-goal flag:
```swift
var onCommit: ((_ goalId: UUID?, _ goalTitle: String?,
                _ durationMinutes: Int, _ saveAsGoal: Bool) -> Void)?
```
(One change to the closure type touched by both §1 and §2 — done once.)

### Files
- `Intentional/PlanlessGateOverlay.swift` — duration row, dynamic copy, unified
  `onCommit`, persist choice.
- `Intentional/AppDelegate.swift` — `startCommittedHour` duration param +
  `saveAsGoal` param.
- `Intentional/FocusMonitor.swift` — `showPlanlessGate` `onCommit` wiring.
- `IntentionalTests/` — a small standalone test asserting `duration = minutes * 60`
  end-time math via a pure helper if extracted; otherwise covered by build + live.

---

## Section 3 — Critique 1: independent daily + hourly gates

### Current behavior (verified)
`PlanningMode` (`Intentional/PlanningMode.swift:19`) is a 3-state enum
(`off / planAhead / planOnTheFly`) with a `strictnessRank` used by Strict-Mode
loosening gates. `FocusMonitor.morningGateEnabled()` returns `mode != .off`;
`morningPlanUnsatisfied()` switches on the mode: `.planAhead` → 0.70 day-coverage
check; `.planOnTheFly` → the hourly wall via `PlanlessGateLogic`. The dashboard
settings UI exposes the 3-way choice + a JS strict-loosening gate.

### New model
Replace the mutually-exclusive mode with **two independent persisted booleans**:
- `dailyGateEnabled` — the legacy 0.70 day-coverage "plan your day" gate.
- `hourlyGateEnabled` — the commit-by-the-hour wall.

`PlanningMode` is retained ONLY as a **migration shim + helper namespace** (or
replaced by a new `PlanningGates` type — implementer's call), exposing:
```swift
PlanningGates.dailyEnabled  // Bool
PlanningGates.hourlyEnabled // Bool
PlanningGates.setDaily(_:) / setHourly(_:)
```

### Migration (one-shot, idempotent)
On first read after upgrade, seed the two bools from the old state, then they own it:
- old `planningMode == "off"`        → daily=false, hourly=false
- old `planningMode == "planAhead"`  → daily=true,  hourly=false
- old `planningMode == "planOnTheFly"` → daily=false, hourly=true
- no `planningMode` set yet → honor the legacy `forceMorningPlanningEnabled` exactly
  as `PlanningMode.current()` does today: absent OR true → **hourly=true, daily=false**
  (the existing default posture); explicit false → both false.

Do NOT register UserDefaults defaults for the two bools (same reasoning as the
current `planningMode` comment — a registered default would defeat the legacy
mapping). Use a dedicated `planningGatesMigratedV1` receipt key so the seed runs once.

### Gate composition (when both enabled)
`FocusMonitor`:
- `morningGateEnabled()` → `dailyEnabled || hourlyEnabled`.
- `morningPlanUnsatisfied()` precedence:
  1. **If `dailyEnabled` and the day's plan is unsatisfied** (coverage < 0.70) →
     the **daily** gate governs: show `legacyContent` (plan-your-day) and keep
     browsers blocked via `morningGateBrowsersBlocked` until the day is planned.
     This is the once/day "plan your day" moment.
  2. **Else if `hourlyEnabled`** and the Plan-on-the-Fly guards pass (out-of-session,
     no current block, not bedtime, within wake window, no active reprieve) → the
     **hourly** commit wall governs: show `commitContent`.
  3. **Else** → no gate.
- This means: with both on, you plan your day first; once planned (or if daily is
  off), the hourly wall fills uncommitted active hours. With only one on, only that
  one runs. With both off, the gate is disabled.
- `showPlanlessGate` chooses `commitMode` from **which branch fired** (hourly →
  `commitMode = true`; daily → `commitMode = false`) rather than from
  `PlanningMode.current() == .planOnTheFly`.

### Strict-Mode loosening (asymmetric, partner-gated)
Tightening (enabling a gate) is free. **Loosening = disabling a gate that was on.**
- `isLoosening(old:(d,h), new:(d,h))` ≡ `(oldDaily && !newDaily) || (oldHourly && !newHourly)`.
- The real-store gate in `MainWindow` (the daemon strict flag, not the JS mirror)
  blocks a loosening change under Strict Mode, mirroring the existing pattern for
  the 3-state mode. The JS gate in the dashboard mirrors it for UX.

### Dashboard settings UI
- Replace the 3-way control with **two switches**: "Plan my day (daily)" and
  "Commit by the hour (hourly)". Each posts its own bridge message
  (`SET_DAILY_GATE` / `SET_HOURLY_GATE`, Bool) — or a single `SET_PLANNING_GATES`
  with both — to `MainWindow`, which writes the bool (subject to the strict gate).
- The settings payload pushed to the dashboard gains `daily_gate_enabled` /
  `hourly_gate_enabled` (replacing `planning_mode`); keep a one-cycle alias if any
  reader still expects `planning_mode`.
- Care: `dashboard.html` is large and runs in WKWebView — no `prompt()/alert()`;
  use existing toggle + `.ns-modal-overlay` patterns.

### Files
- `Intentional/PlanningMode.swift` — two-bool accessors + migration (or new
  `PlanningGates`); keep `PlanLaterReprieve` and `PlanlessGateLogic` intact.
- `Intentional/FocusMonitor.swift` — `morningGateEnabled` / `morningPlanUnsatisfied`
  / `showPlanlessGate` composition + `commitMode` selection by branch.
- `Intentional/AppDelegate.swift` / `MainWindow.swift` — bridge messages + strict
  loosening gate for the two bools.
- `Intentional/dashboard.html` — two switches, settings payload, JS strict gate.
- `IntentionalTests/` — standalone tests for the migration mapping and the
  composition precedence (pure-decision helper, mirroring `PlanlessGateLogic`).

---

## Section 4 — The "daily gate unclickable" report (verify-first)

Per the debugging protocol (evidence before fix): the code read shows
`legacyContent`'s three buttons (`PlanlessGateOverlay.swift:221/237/253`) are fully
wired through `viewModel` → controller → `FocusMonitor` handlers, hosted in the same
`KeyableBorderlessWindow` (`canBecomeKey/Main = true`, `ignoresMouseEvents = false`)
as the working `commitContent`. There is **no structural difference** that would make
legacy unclickable. The most likely explanation is that the failing screenshot is the
**old production build** (runs as user `caity`, predates the rebuild) which `arayan`
cannot toggle.

**Plan:** during verification, drive the **dev build's** daily gate live in the VM
(daily switch on, hourly off, force the gate) and click each button. 
- If all three click → the report is the stale production install; shipping the new
  build is the fix. **No code change.**
- If a button is genuinely dead in the dev build → root-cause then (suspects, in
  order: the `morningGateEngaged()`/composition predicate not firing the legacy
  branch; a strong-ref/dealloc race dismissing the window; an accessibility/focus
  issue). Only then propose a fix, with the root cause + violated invariant written
  down first.

---

## Test strategy

- **Standalone `swiftc` unit tests** (the repo's pattern, not XCTest):
  - `CommitChipsBuilder`: week-scoping restored; unscheduled excluded; dedupe;
    blank-drop; cap at 8; sort order (in_progress → planned → slipped, then
    createdAt); empty input → empty output.
  - Duration math: `minutes * 60` end-time (via a pure helper if extracted).
  - Planning-gates migration mapping (all four legacy cases) + composition
    precedence (daily-first-when-unplanned, hourly-fills, both-off-disables).
- **Build:** `xcodebuild -project Intentional.xcodeproj -scheme Intentional
  -configuration Debug build` must be clean. (SourceKit "cannot find type" noise is
  ignored per the handoff.)
- **Live dev-build dogfood in the VM** (never on the host desktop):
  - Empty week → empty-state copy + freeform commits a session.
  - Populated week → only this week's goals, deduped, capped, sorted; commit a chip.
  - Freeform + "save as goal" ticked → goal appears in the picker next time.
  - Duration 15/30/60 → pill counts down the chosen length; "+30" near end works.
  - Two switches: daily-only, hourly-only, both, neither — each fires the right wall;
    daily gate buttons click; Strict Mode blocks disabling a gate.

## Rollout / sequencing

One spec, executed in the user's priority order: **Section 1 (Critique 2) →
Section 2 (Critique 3) → Section 3 (Critique 1)**, then the §4 verification and a
full dev-build dogfood of all of it. Sections 1 and 2 share `PlanlessGateOverlay`'s
`onCommit` signature, so they land together (unified once). Section 3 is the largest
slice (model + composition + dashboard + strict-mode) and lands last.

Docs discipline: update `docs/features/hourly-commitment-loop.md` (chip scoping,
duration picker, two-gate model) in the same change, or mark it `status: wip`.

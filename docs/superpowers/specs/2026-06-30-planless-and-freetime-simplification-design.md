# Planless + Free-Time simplification (dogfood bugs B1–B5)

> Status: design
> Date: 2026-06-30
> Source: `docs/dogfood-bugs-2026-06-30.md` + the planless-surface investigation (workflow `wf_a306e42e-152`)
> Guiding principle (user, 2026-06-30): **simplify the app as much as possible** — one planless wall, one set of switches, remove leftovers + dead code.

## Why

Dogfooding the hourly-commitment v2 build surfaced that the app has a **tangle of overlapping "you're not in a session / plan something" surfaces** (the documented "tangled focus state" bug class, CLAUDE.md #11). The v2 wall was added without retiring the old ones. Concretely (all verified in the investigation):

- **Two full-screen planless walls** fire and don't cross-guard, so they stack:
  - **OLD** `FocusOverlayWindow` *noPlan* card ("Free time / You're not in a session / Plan My Day / Quick session / Snooze") — two trigger paths: A1 `handleMorningGateBlockedBrowser` (browser focused while the daily gate is engaged) and A2 `maybeShowNoPlanPill` (gated by the separate `planFirstPromptEnabled` bool, fires every app-switch tick).
  - **NEW** `PlanlessGateOverlay` (the commit-an-hour / plan-your-day wall, gated by `PlanningGates`, 60s timer + `fireHourlyWallNow`).
- **Three planning toggles** feed them: `planFirstPromptEnabled` (old) + `PlanningGates.dailyEnabled` + `PlanningGates.hourlyEnabled`.
- **"+ Free Time" is a stale regression.** Spec 2 (May 2026) deleted the `.freeTime` block type ("free time = absence of a block") but never removed the dashboard button. It creates a JS `blockType:'freeTime'` block at the current time; the Swift decoder maps `"freeTime" → .focusHours`, so it becomes a **real focus block** → block-start ritual → activates focus → the `.off→.focus` close-the-noise tab-sweep fires. Because it's created *active* (now), its editor Delete button is hidden and `deleteFocusBlock` no-ops → undeletable. `autoGenerateBlocks` makes "Lunch" `freeTime` blocks the same broken way.
- **Title-leak bug.** A title-less manual session (empty commit, or the dashboard Focus toggle) correctly starts with `intention=nil`, but the synthetic backing-block injected for it carries the display fallback title `"Focus"`, and re-activating that synthetic block via the schedule callback **overwrites the nil intention with `"Focus"`** (the idempotent-refresh branch), persisting `manual + periodIntention="Focus"`. This also breaks FIX A: `hasIntention` now sees `"Focus"` and re-applies the default blocklist to a session the user committed *nothing* to.
- **Dead code:** the pill `NoPlanData` / `showNoPlan` / `CardState{noPlan,gap,doneForDay}` + 4 FocusMonitor handlers have **zero callers**.

## Locked decisions

- **D1 — One planless wall = `PlanlessGateOverlay`.** It is the single "you're not in a session" surface, gated by `PlanningGates`. Retire the OLD `FocusOverlayWindow` *noPlan* variant entirely (both A1 and A2 paths + the `noPlanOverlay`/`quickSessionForm` SwiftUI + the snooze/quick-session handlers). The daily gate's "browsers locked until you plan" teeth are preserved by routing the browser-blocked-while-unplanned trigger to fire **the same `PlanlessGateOverlay`** (not the old card). (User: "the commit wall (mine).")
- **D2 — Remove "+ Free Time" entirely** (Spec 2: free time = absence of a block). Delete the dashboard button + `addFocusBlock('freeTime')`; stop auto-inserting `freeTime`/"Lunch" blocks in `autoGenerateBlocks`. Breaks happen via the existing **"I'll plan later" reprieve (30 min × 3/day)** already on the wall. (User: "just remove it … simplify as much as possible.")
- **D3 — Fix the title-leak (structural).** Invariant: **a title-less session persists `intention = nil`; `"Focus"` is a display-only pill label, never written back into `period.intention`.** Cut the leak at the source (synthetic backing block carries `intention = nil`; the idempotent `activate()` refresh must never overwrite a nil-origin intention with a synthetic fallback). This restores FIX A (no-intention → clear enforcement).
- **D4 — Retire `planFirstPromptEnabled`.** Remove the "Show plan-first prompt" toggle, the `SAVE_PLAN_FIRST_PROMPT` handler, the `GET_SETTINGS` field, the registered default, and the `maybeShowNoPlanPill` consumer (already removed by D1). Settings' "Planning prompt" card = just "Plan my day" + "Commit by the hour".
- **D5 — Delete the dead pill noPlan code** (`showNoPlan` + `NoPlanData` + `CardState` + the 4 dead handlers).
- **D6 — Block delete works on active blocks.** Deleting an active block ends/cancels its running session. (Lower urgency once D2 removes the main offender, but closes the gap for any active block.)

## Non-goals

- No new "break / free block" type, no per-day free-block budget UI (the user chose remove-not-reintroduce; the reprieve is the bounded-break mechanism).
- No change to the in-session surfaces (`SwitchOverlay`/`SwitchInterventionCoordinator`, distraction/tamper overlays) — they're not planless.
- No change to the coach plan-prompt card (Surface C) or warm re-entry card (Surface D) — backend/idle-driven, out of scope.
- No change to `PlanningGates` semantics (daily/hourly), the reprieve, or the commit wall's chips/duration (those are the shipped v2).

---

## Design by area

### D1 + D4 — collapse to one wall, retire the old noPlan overlay + plan-first toggle

**Files:** `FocusMonitor.swift`, `FocusOverlayWindow.swift`, `MainWindow.swift`, `AppDelegate.swift`, `dashboard.html`.

- **Remove `maybeShowNoPlanPill`** (`FocusMonitor.swift:4595-4663`) and its call site (`:2050-2055`). This kills the A2 path and the only `planFirstPromptEnabled` consumer.
- **Reroute A1:** `handleMorningGateBlockedBrowser` (`:4027-4055`) currently shows `FocusOverlayWindow` noPlan when a browser is frontmost and the daily gate is engaged. Change it to fire the unified wall: call `showPlanlessGate()` (the daily branch renders `legacyContent`; the hourly branch renders `commitContent`). The "browsers blocked until planned" derived state (`morningGateBrowsersBlocked`) is unchanged — only the *overlay it pops* changes from the old card to the new wall. Preserve the once-per-tick/de-dup behavior via the existing `planlessGateOverlay?.isShowing` guard.
- **Delete the noPlan UI** from `FocusOverlayWindow.swift`: the `noPlanOverlay` ViewBuilder (`351-433`), the `quickSessionForm` (`436-506`), the `isNoPlan` branch (`293-342`), the `isNoPlan` parameter, and the noPlan-only handlers in `FocusMonitor` (`handlePlanDay`, `handleSnooze`/`handleNoPlanSnooze`, `handleStartQuickBlock`, `onStartQuickBlock` wiring). **Keep** `FocusOverlayWindow` for the in-session distraction overlay (the non-noPlan path) — only the noPlan variant is removed.
- **Retire `planFirstPromptEnabled`:** remove the `SAVE_PLAN_FIRST_PROMPT` case (`MainWindow.swift:625-630`), the `GET_SETTINGS` echo (`:1187`), the registered default (`AppDelegate.swift:414`), and the dashboard toggle + handler + hydration (`dashboard.html:5489-5525`, `onPlanFirstPromptToggle`, the `_settingsResult` read).
- **Cross-guard cleanup:** with one wall, the A/B stacking is gone by construction. Confirm no remaining caller shows the old noPlan card.

**Verification focus:** the daily gate still blocks browsers until planned (the teeth), now via the new wall; opening a browser while unplanned pops the new wall, not the old card; the hourly wall still fires on its timer; no double-pop.

### D2 — remove "+ Free Time"

**Files:** `dashboard.html`, possibly `ScheduleManager.swift`.

- Delete the `<button … onclick="addFocusBlock('freeTime')">+ Free Time</button>` (`dashboard.html:5243`) and the `'freeTime'` branch of `addFocusBlock` (`:12849`, the immediate-save path `:12895-12898`).
- In `autoGenerateBlocks`, stop inserting `freeTime`/"Lunch" blocks (`:12013, 12034`) — leave those slots as gaps.
- **Legacy data:** keep the decoder's `"freeTime" → .focusHours` for now is WRONG (old free blocks would still enforce). Change the decode so a legacy `"freeTime"` row is **dropped / treated as no block** (absence) rather than `.focusHours` (`ScheduleManager.swift:96-98`), so any pre-existing free blocks stop enforcing. (Confirm no path relies on freeTime→focusHours.)
- The `FocusStartOverlay` "Free Time = dismiss" button (`FocusStartOverlay.swift:170-175`) just cancels the start sheet (creates no block) — leave it (it's a cancel, not a free-block creator), or relabel to "Not now" for clarity.

### D3 — fix the title-leak (highest-risk slice — debugging-protocol first)

**Files:** `AppDelegate.swift`, `FocusModeController.swift`.

- **Root cause (verified):** `injectSyntheticBlockForCurrentPeriod` sets the synthetic block title `= period?.intention ?? "Focus"` (`AppDelegate.swift:3362`); re-activating it via the schedule callback calls `activate(intention:"Focus", source:.schedule)`; the already-`.focus` idempotent branch sets `newIntention = "Focus" ?? nil = "Focus"` and persists it (`FocusModeController.swift:226,237`).
- **Invariant to enforce:** a title-less session keeps `intention = nil` end to end.
- **Fix (structural, both layers):**
  1. The synthetic backing block must carry `intention = nil` for a title-less session (don't bake `"Focus"` into the block's intention). `"Focus"` becomes a *pill display default only* (it already is, at `FocusMonitor.swift:1058` `period.label ?? period.intention ?? "Focus"`).
  2. `activate()`'s idempotent-refresh branch must **not overwrite an existing nil intention with a non-nil synthetic fallback** when the re-activation originates from the injected/synthetic block. (Either skip re-activation for synthetic blocks whose session is already live, or guard the intention overwrite.)
- **Regression guard:** add a standalone test asserting `activate(intention:nil,…)` followed by a synthetic re-activation keeps `period.intention == nil`, and that `hasIntention` stays false (FIX A path). Verify the dashboard Focus toggle (also title-less manual) keeps `intention=nil`.

### D5 — delete dead pill noPlan code

**Files:** `DeepWorkTimerController.swift`, `FocusMonitor.swift`.

- Delete `showNoPlan(data:)` (`DeepWorkTimerController.swift:737`), `NoPlanData` + `CardState{noPlan,gap,doneForDay}` (`112-131`), the `noPlanCTA`/`gapPreview`/`doneForDay` views, and the 4 dead handlers (`handleNoPlanPlanDay`, `handleScheduleNow`, `handleQuickBlockFromPill`, `handleNoPlanDismiss`). Confirm zero callers first (grep), then remove. Keep `.allowanceBalance`/`.coachCard`/`.startPrompt` pill modes (live).

### D6 — deletable active blocks

**Files:** `dashboard.html`.

- Show the editor Delete button for active blocks (`:13035-13038`) and remove the `deleteFocusBlock` active-block no-op guard (`:13219-13221`); deleting an active block must end/cancel its running session (push the schedule change so `currentBlock` clears → `FocusModeController` deactivates). Verify a deleted active block stops enforcement cleanly.

---

## Test strategy

- **Standalone `swiftc` tests:** the title-leak regression (D3) — `activate(intention:nil)` + synthetic re-activate keeps `intention==nil` and `hasIntention==false`.
- **Build:** clean `xcodebuild` (note: incremental builds were silently no-op this session — always confirm via `clean build` + grep the `Intentional.debug.dylib` for new/removed strings).
- **Live VM dogfood (not host):** one wall only (no double-pop); "+ Free Time" gone; a title-less commit shows "Focus" on the pill but persists no intention and does NOT re-apply the blocklist; Settings shows two planning toggles (not three); deleting an active block ends its session.

## Sequencing (low-risk → high-risk)

1. **D5** dead-code delete (isolated).
2. **D2** remove "+ Free Time" + Lunch + legacy decode (dashboard + schedule).
3. **D1 + D4** collapse to one wall + retire plan-first (the big one; FocusOverlayWindow noPlan removal + reroute A1).
4. **D3** title-leak fix (enforcement-sensitive; debugging-protocol; with regression test).
5. **D6** deletable active blocks.

Each slice: build-green increment, spec + quality review, commit. Then a full VM dogfood.

# Planless + Free-Time Simplification Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax.

**Goal:** Collapse the app's tangle of overlapping "you're not in a session" surfaces down to a single switch-gated wall, remove the stale "+ Free Time" button, fix the title-leak that mislabels title-less sessions "Focus" (and wrongly re-applies the blocklist), and delete dead code.

**Architecture:** Keep `PlanlessGateOverlay` as the one planless wall (gated by `PlanningGates`); retire the old `FocusOverlayWindow` *noPlan* card + the `planFirstPromptEnabled` toggle + dead pill code; remove the `freeTime` block-creation paths (Spec 2: free time = absence of block); fix the synthetic-backing-block intention leak so a title-less session keeps `intention=nil`.

**Tech Stack:** Swift / AppKit / SwiftUI, standalone `swiftc` test harnesses, `dashboard.html` (WKWebView).

**Spec:** `docs/superpowers/specs/2026-06-30-planless-and-freetime-simplification-design.md`

**Conventions (every task):**
- Build check: `xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug clean build 2>&1 | tail -3` → `BUILD SUCCEEDED`. **Use `clean build`** — incremental builds were observed to silently no-op this session. After building, confirm the code dylib reflects the change: `strings ".../Debug/Intentional.app/Contents/MacOS/Intentional.debug.dylib" | grep -c "<a string you added/removed>"`.
- SourceKit "cannot find type" diagnostics are known false noise.
- On `main` (single-branch per the user). Commit after each task. Co-author trailer:
  `Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>`
- These are LARGE files (`FocusMonitor.swift`, `dashboard.html`, `FocusOverlayWindow.swift`) — **read the named region before editing**; line anchors below are approximate and may have drifted.

Sequencing is low-risk → high-risk: **Task 1 (dead code) → Task 2 (Free Time) → Task 3 (one wall + retire plan-first) → Task 4 (title-leak) → Task 5 (deletable active blocks) → Task 6 (docs)**.

---

## Task 1: Delete dead pill noPlan code (D5)

**Files:** `Intentional/DeepWorkTimerController.swift`, `Intentional/FocusMonitor.swift`

- [ ] **Step 1: Confirm zero callers.**
```bash
grep -rn "showNoPlan(\|NoPlanData\|handleNoPlanPlanDay\|handleScheduleNow\|handleQuickBlockFromPill\|handleNoPlanDismiss\|CardState" Intentional/ --include=*.swift
```
Expected: matches only inside the definitions to be deleted (no external call sites). If any LIVE caller appears, STOP and report.

- [ ] **Step 2: Delete the dead members.** In `DeepWorkTimerController.swift`: remove `showNoPlan(data:)` (~737-792), the `NoPlanData` struct + `CardState{noPlan,gap,doneForDay}` (~112-131), and the `noPlanCTA`/`gapPreview`/`doneForDay` view builders (~2485/2630/2778). Remove the `.noPlan` case from `PillMode` (~55-60) ONLY if nothing else references it (grep `.noPlan` first; keep `.allowanceBalance`/`.coachCard`/`.startPrompt`). In `FocusMonitor.swift`: remove `handleNoPlanPlanDay` (~4727), `handleScheduleNow` (~4735), `handleQuickBlockFromPill` (~4757), `handleNoPlanDismiss` (~4769).

- [ ] **Step 3: Build.** `xcodebuild … clean build … | tail -3` → `BUILD SUCCEEDED`.

- [ ] **Step 4: Verify removed.** `grep -rn "showNoPlan\|NoPlanData" Intentional/ --include=*.swift` → no matches.

- [ ] **Step 5: Commit.**
```bash
git add Intentional/DeepWorkTimerController.swift Intentional/FocusMonitor.swift
git commit -m "refactor(D5): delete dead pill noPlan code (showNoPlan/NoPlanData/CardState + 4 handlers)

Zero callers (verified). No behavior change.

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

## Task 2: Remove "+ Free Time" (D2)

**Files:** `Intentional/dashboard.html`, `Intentional/ScheduleManager.swift`

- [ ] **Step 1: Read the Free Time paths.** Read `dashboard.html` around the schedule buttons (~5242-5243), `addFocusBlock` (~12849-12905), and `autoGenerateBlocks` (~12000-12040); read `ScheduleManager.swift:90-100` (the `freeTime` decode).

- [ ] **Step 2: Delete the button + the freeTime creation path.** In `dashboard.html`: remove the `<button … onclick="addFocusBlock('freeTime')">+ Free Time</button>` (~5243). In `addFocusBlock`, remove the `'freeTime'` branch (the title:'Break', blockType:'freeTime', isFree:true builder + the immediate-save `if (blockType === 'freeTime') {…}` at ~12895-12898). In `autoGenerateBlocks`, remove the two "Lunch" `freeTime`/`isFree:true` block insertions (~12013, ~12034) so those slots are left as gaps.

- [ ] **Step 3: Make legacy freeTime rows decode to "no block".** In `ScheduleManager.swift` (~96-98) the decoder currently maps `if raw == "freeTime" { blockType = .focusHours }`. Change it so a legacy `"freeTime"` row is **skipped/dropped** (treated as absence of a block) rather than becoming a real focus block — so any pre-existing free blocks stop enforcing. (Read the decode loop; the cleanest is to `continue`/skip the block when `raw == "freeTime"`. Verify nothing downstream requires a freeTime→focusHours block to exist.)

- [ ] **Step 4: Build + verify the button is gone.** `xcodebuild … clean build … | tail -3` → `BUILD SUCCEEDED`. Then:
```bash
grep -n "addFocusBlock('freeTime')\|>+ Free Time<\|'freeTime'" Intentional/dashboard.html | grep -v "remove\|deleted" || echo "(free-time creation paths gone)"
```
Expected: no remaining `addFocusBlock('freeTime')` or "+ Free Time" button.

- [ ] **Step 5: Commit.**
```bash
git add Intentional/dashboard.html Intentional/ScheduleManager.swift
git commit -m "feat(D2): remove '+ Free Time' button + Lunch auto-blocks (Spec 2: free time = absence of block)

Free Time no longer creates a focus block (no session, no tab-sweep). Legacy
freeTime rows now decode to absence-of-block instead of .focusHours so old free
blocks stop enforcing. Breaks use the existing 'I'll plan later' reprieve.

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

## Task 3: Collapse to one wall + retire plan-first toggle (D1 + D4)

**Files:** `Intentional/FocusMonitor.swift`, `Intentional/FocusOverlayWindow.swift`, `Intentional/MainWindow.swift`, `Intentional/AppDelegate.swift`, `Intentional/dashboard.html`

This is the largest slice. Read each region before editing.

- [ ] **Step 1: Remove the plan-first noPlan path.** In `FocusMonitor.swift`: delete `maybeShowNoPlanPill()` (~4595-4663) and its call site (~2050-2055). Delete the now-orphaned noPlan-only handlers wired only to the old card: `handlePlanDay` (~4718), `handleSnooze`/`handleNoPlanSnooze` (~4808/~4745), `handleStartQuickBlock` (~4777) and the `onStartQuickBlock`/`onPlanDay`/`onSnooze` wiring in `FocusMonitor.showOverlay` (the `isNoPlan` branch). Grep each for remaining callers before deleting.

- [ ] **Step 2: Reroute the daily-gate browser teeth to the new wall.** In `FocusMonitor.handleMorningGateBlockedBrowser` (~4027-4055): instead of calling `showOverlay(intention:"Plan your day", …, isNoPlan:true)` (the old card), call `showPlanlessGate()` (the unified wall — its `legacyContent`/`commitContent` is chosen by `currentGateDecision()`). Preserve the de-dup via the existing `planlessGateOverlay?.isShowing` guard inside `showPlanlessGate`. The `morningGateBrowsersBlocked` derived blocking is unchanged — only the popped surface changes.

- [ ] **Step 3: Delete the noPlan UI.** In `FocusOverlayWindow.swift`: remove the `isNoPlan` branch of the body (~293-342), the `noPlanOverlay` ViewBuilder (~351-433), the `quickSessionForm` (~436-506), the `isNoPlan` parameter on `showOverlay` (~45-60) and its view-model field, and the Esc-as-snooze noPlan handling (~139-142). **Keep** everything for the in-session distraction overlay (the non-noPlan path). Build incrementally to catch references.

- [ ] **Step 4: Retire `planFirstPromptEnabled`.** Remove: the `SAVE_PLAN_FIRST_PROMPT` case (`MainWindow.swift:625-630`), the `GET_SETTINGS` echo `result["planFirstPromptEnabled"]` (`MainWindow.swift:~1187`), the registered default `"planFirstPromptEnabled": false` (`AppDelegate.swift:414`), and in `dashboard.html`: the "Show plan-first prompt" toggle row (~5489-5512 — the `Show plan-first prompt` label + its `<input … onchange="onPlanFirstPromptToggle(...)">`), the `onPlanFirstPromptToggle` JS function (~6575), and the `data.planFirstPromptEnabled` read in `_settingsResult` (~6753-6756). The "Planning prompt" card now contains only "Plan my day" + "Commit by the hour".

- [ ] **Step 5: Build + verify one wall.** `xcodebuild … clean build … | tail -3` → `BUILD SUCCEEDED`. Then:
```bash
grep -rn "maybeShowNoPlanPill\|isNoPlan\|planFirstPromptEnabled\|noPlanOverlay\|quickSessionForm\|SAVE_PLAN_FIRST_PROMPT" Intentional/ --include=*.swift --include=*.html
```
Expected: no remaining references (the old noPlan card + plan-first toggle are fully gone).

- [ ] **Step 6: Commit.**
```bash
git add Intentional/FocusMonitor.swift Intentional/FocusOverlayWindow.swift Intentional/MainWindow.swift Intentional/AppDelegate.swift Intentional/dashboard.html
git commit -m "refactor(D1+D4): one planless wall — retire FocusOverlayWindow noPlan card + plan-first toggle

PlanlessGateOverlay is now the single 'not in a session' surface. The old noPlan
card (both trigger paths) + quick-session form are deleted; the daily-gate browser
teeth route to the unified wall. planFirstPromptEnabled (the redundant third toggle)
is removed; Settings now shows two planning switches.

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

## Task 4: Fix the title-leak (D3) — TDD, enforcement-sensitive

**Files:** `IntentionalTests/FocusModeTitleLeakTests.swift` (new, standalone), `Intentional/AppDelegate.swift` and/or `Intentional/FocusModeController.swift`

**Invariant:** a title-less session persists `intention == nil` end-to-end; `"Focus"` is a display-only pill label, never written into `period.intention`.

**Root cause (verified):** `injectSyntheticBlockForCurrentPeriod` sets `title: period?.intention ?? "Focus"` (`AppDelegate.swift:3362`); injecting it fires `onBlockChanged(.focus)` → `handleScheduledFocusBlockStart` → `activateScheduledFocusSession(intention: block.title="Focus", source:.schedule)`; the already-`.focus` idempotent branch in `activate()` does `newIntention = "Focus" ?? existing.intention(nil) = "Focus"` and persists it (`FocusModeController.swift:226,237,245`).

- [ ] **Step 1: Write the failing regression test.** Create `IntentionalTests/FocusModeTitleLeakTests.swift` (standalone harness, compiled with `FocusModeController.swift` + its deps). It must assert: after `activate(intention: nil, source: .manual)` on an OFF controller, then a SECOND idempotent `activate(intention: "Focus", source: .schedule)` (simulating the synthetic re-activation), `currentPeriod?.intention` is STILL `nil` (NOT "Focus"), and the original `.manual` source is preserved. Also a positive guard: a real puck-refresh — `activate(intention: nil, source: .puck)` then `activate(intention: "Real goal", source: .schedule)` — DOES refresh `intention` to "Real goal" (don't break the existing puck-refresh behavior). Use the controller in isolation (no AppDelegate); construct it the way existing `IntentionalTests/FocusModePersistenceTests.swift` does (read that file for the harness/init pattern + compile command).

- [ ] **Step 2: Run it — expect FAIL** on the first assertion (the synthetic "Focus" overwrites nil). Compile per the FocusModePersistence harness's command pattern.

- [ ] **Step 3: Implement the structural fix.** Choose the cut that satisfies BOTH the invariant AND the positive puck-refresh guard. The recommended cut is at the SYNTHETIC SOURCE (it's the only producer of a fabricated "Focus" intention): make the synthetic-backing-block re-activation NOT overwrite a nil-origin intention — e.g. (a) the synthetic block carries the period's real intention (nil) and the pill applies "Focus" purely as display, or (b) `handleScheduledFocusBlockStart` skips re-activation when the block is the injected/synthetic backing block for an already-live session. Do NOT use a blanket "never overwrite intention on idempotent activate" change — that would break the puck-refresh case the test guards. Keep `period?.intention ?? "Focus"` for the synthetic block's DISPLAY title if needed, but ensure it does not thread into `period.intention`.

- [ ] **Step 4: Run the test — expect PASS** (both the nil-stays-nil and the puck-refresh assertions).

- [ ] **Step 5: Verify FIX A is restored.** Confirm (by reading `AppDelegate.swift:942` `hasIntention`) that with the leak fixed, a title-less session has `intention=nil` → `hasIntention=false` → the no-intention enforcement branch (clear blocklist) runs instead of re-applying it. Build: `xcodebuild … clean build … | tail -3` → `BUILD SUCCEEDED`.

- [ ] **Step 6: Commit.**
```bash
git add IntentionalTests/FocusModeTitleLeakTests.swift Intentional/AppDelegate.swift Intentional/FocusModeController.swift
git commit -m "fix(D3): title-less session keeps intention=nil ('Focus' is display-only)

Root cause: the synthetic backing block's fallback title 'Focus' round-tripped into
period.intention via the idempotent activate() refresh, also tripping FIX A's
hasIntention (re-applying the blocklist to a no-goal session). Fix cuts the leak at
the synthetic source; puck-refresh behavior preserved. Standalone regression test.

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

## Task 5: Deletable active blocks (D6)

**Files:** `Intentional/dashboard.html`

- [ ] **Step 1: Read the editor delete logic** (`dashboard.html` ~12976-12977 Delete button, ~13028-13039 active-hide, ~13134-13228 `saveBlockEdit`/`deleteFocusBlock`).

- [ ] **Step 2: Show + allow delete for active blocks.** Remove the active-block hide of the delete button (~13035-13038 `delBtn.style.display = 'none'`) and the `deleteFocusBlock` early-return guard `if (block && isBlockActive(block)) return;` (~13219-13221). Deleting an active block must end its running session: after removing the block locally + `markFocusDirty()`/`SET_SCHEDULE`, the cleared `currentBlock` will drive `FocusModeController` to deactivate — confirm by reading the delete→save→push path that it re-pushes the schedule so Swift recomputes `currentBlock`.

- [ ] **Step 3: Build.** `xcodebuild … clean build … | tail -3` → `BUILD SUCCEEDED`.

- [ ] **Step 4: Commit.**
```bash
git add Intentional/dashboard.html
git commit -m "fix(D6): allow deleting an active block (ends its running session)

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

## Task 6: Docs + final clean build

**Files:** `docs/features/hourly-commitment-loop.md`, `docs/dogfood-bugs-2026-06-30.md`

- [ ] **Step 1: Update the feature doc.** In `hourly-commitment-loop.md`: note the single-wall consolidation (old `FocusOverlayWindow` noPlan retired; `PlanlessGateOverlay` is the only planless wall), the removal of `planFirstPromptEnabled` (two toggles now), and the title-less→`intention=nil` invariant. Bump `last_verified` to `2026-06-30`. Update `files:` if needed.
- [ ] **Step 2: Mark the bugs resolved.** In `dogfood-bugs-2026-06-30.md`, mark B1–B5 resolved (code-complete, pending VM verify) with the commit shas.
- [ ] **Step 3: Lint + final build.** `bash scripts/check-docs.sh` (0 errors) and `xcodebuild … clean build … | tail -3` → `BUILD SUCCEEDED`. Re-run any standalone harnesses touched (`FocusModeTitleLeakTests`).
- [ ] **Step 4: Commit.**
```bash
git add docs/features/hourly-commitment-loop.md docs/dogfood-bugs-2026-06-30.md
git commit -m "docs: planless + free-time simplification (B1-B5 resolved)

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

## Task 7: Live VM verification (manual — VM only, never the host)

Use `verifier-intentional-gui` in the **Tart VM**. Confirm: only ONE wall ever appears (no double-pop); "+ Free Time" button is gone; Settings shows exactly two planning toggles; a title-less commit shows "Focus" on the pill but persists no intention and does NOT re-apply the blocklist; deleting an active block ends its session; the daily gate still blocks browsers until planned (now via the unified wall). Remove any test overrides afterward.

---

## Self-review (against the spec)

- **D1 (one wall):** Task 3. ✅  **D2 (remove Free Time):** Task 2. ✅  **D3 (title-leak):** Task 4 (TDD + invariant + puck guard). ✅  **D4 (retire plan-first):** Task 3 Step 4. ✅  **D5 (dead code):** Task 1. ✅  **D6 (deletable active):** Task 5. ✅
- **Type/name consistency:** `maybeShowNoPlanPill`, `handleMorningGateBlockedBrowser`, `showPlanlessGate`, `currentGateDecision`, `injectSyntheticBlockForCurrentPeriod`, `planFirstPromptEnabled`, `addFocusBlock('freeTime')`, `deleteFocusBlock` — all match the investigation's verified symbols.
- **Placeholders:** none — the deletion tasks specify exact symbols + grep verification; the only non-reproduced code is in the large-file deletions, where the implementer reads the named region first (an explicit instruction, not a TODO). The D3 fix deliberately leaves the exact cut to the implementer (two analyzed options) because it's enforcement-sensitive and must satisfy the regression test + puck guard — the test, not a code literal, is the contract.

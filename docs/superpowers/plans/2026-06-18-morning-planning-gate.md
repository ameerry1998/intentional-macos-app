# Morning Planning Gate Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Re-point the existing always-on "planless gate" into a *togglable morning gate* that takes over the screen on first use after the user's wake time, blocks all web browsers (not the whole machine) until the user has committed a substantive day plan, and is partner-gated to disable under Strict Mode.

**Architecture:** We reuse the built `PlanlessGateOverlay` (full-screen, non-skippable) and the tested out-of-session app-block path (`handleStandaloneBlockedApp` → `showOverlay`). We replace the trigger (1h-accrual → first-active-use-after-wake), replace the "planned" definition (`FocusModeController.hasPlannedToday()` → a coverage calc: today's blocks must cover ≥70% of the wake→bedtime window), replace snooze (30-min free pass → browsers-blocked-until-planned), and add a `forceMorningPlanningEnabled` setting whose *disable* action is gated like other Strict-Mode loosening.

**Tech Stack:** Swift (FocusMonitor, ScheduleManager, BedtimeEnforcer, WebsiteBlocker/BrowserMonitor, MainWindow bridge), XCTest, dashboard.html (WKWebView JS bridge). No backend changes. No new files except a small test file.

---

## Key facts established by code research (do not re-derive)

- **Existing gate:** `FocusMonitor.checkPlanlessEscalation()` (FocusMonitor.swift ~3208), `showPlanlessGate()` (~3242), `startPlanlessCheckTimer()` (~3186, 60s tick), `planlessHoursOK()` (~3196, hardcoded `hour>=8 && hour<21`). State vars at ~652-670.
- **Overlay UI reused as-is:** `PlanlessGateOverlay.swift` — full-screen, non-skippable, all screens. Has `onPlanMyDay` and `onTakeRealBreak` callbacks, `.show()`, `.dismiss()`, `.isShowing`.
- **Idle/active signal:** `FocusMonitor.systemIdleSeconds()` (~3177) → `CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: ~0)`. Active = `< 60`.
- **Schedule access:** `FocusMonitor.scheduleManager` (weak ref). Today's blocks = `scheduleManager?.todaySchedule?.blocks` → `[FocusBlock]`. Each `FocusBlock` has `.startMinutes` and `.endMinutes` (computed, minutes-since-midnight). `BlockType` is only `.deepWork`/`.focusHours` (`.freeTime` removed; legacy free rows decode to `.focusHours`) — **so summing all blocks counts free-time blocks automatically.**
- **Current minute:** `ScheduleManager.currentMinuteOfDay()` → Int.
- **Wake/bedtime:** `appDelegate?.bedtimeEnforcer?.currentSettings` → `BedtimeSettings?` with `.wakeTime` / `.bedtimeStart` (`TimeOfDay`, has `.minutesSinceMidnight`). May be nil → fall back to wake 7:00 (420) / bedtime 23:00 (1380).
- **Current "planned":** `FocusModeController.hasPlannedToday()` / `stampPlannedToday()` / `lastPlannedLocalDateKey` (FocusModeController.swift ~296-305). We do NOT delete these (other code may read them) — the gate just stops using `hasPlannedToday()`.
- **App-block path (reuse for browsers):** `evaluateApp(_:)` (FocusMonitor.swift ~1851) has out-of-session pre-gates (~1905-1943) that call `handleStandaloneBlockedApp(app:bundleId:)` (~3762) which calls `showOverlay(...)`. We add a new pre-gate above these for browser bundle IDs when the morning gate has browsers blocked.
- **Browser bundle IDs:** `BrowserMonitor.knownBrowserInfo` (BrowserMonitor.swift ~44-105) / `getAllBrowsers()` (~259). `FocusMonitor` reaches BrowserMonitor via `appDelegate?.browserMonitor` (confirm exact property name during Task 3).
- **Settings plumbing (worked example = `planFirstPromptEnabled`):** default reg AppDelegate.swift ~391 `register(defaults:)`; GET payload MainWindow.swift ~1179 (`result["planFirstPromptEnabled"]=...`); JS reader dashboard.html ~6610 `window._settingsResult`; write handler `case "SAVE_PLAN_FIRST_PROMPT"` MainWindow.swift ~622; toggle HTML dashboard.html ~5412; toggle JS `onPlanFirstPromptToggle` ~6475.
- **Strict gate (worked example):** `blockRulesLockEngaged()` MainWindow.swift ~1748; `refuseLockedRuleMutation()` ~1766; dashboard disable-revert pattern `onStrictModeToggle` dashboard.html ~6483 (revert toggle + `onRequestStrictDisable()` → `OPEN_PARTNER_UNLOCK_SHEET`). Active unlock window = settings JSON `temporaryUnlockUntil` ISO date in future.

---

## Tunable constants (one place each)

- `morningPlanCoverageThreshold = 0.70` — fraction of wake→bedtime that today's blocks must cover.
- Wake/bedtime fallbacks: `defaultWakeMinutes = 420` (7:00), `defaultBedtimeMinutes = 1380` (23:00).
- Test override key (reuse existing): `planlessGateTestSeconds` is retired for trigger timing; add `morningGateTestForce` (Bool) to force-arm regardless of wake time during QA.

---

## Task 1: Substantive-plan coverage calc (pure, unit-tested)

**Files:**
- Modify: `Intentional/ScheduleManager.swift` (add a pure static helper near `FocusBlock`)
- Test: `IntentionalTests/MorningPlanCoverageTests.swift` (create)

Rationale for putting it in ScheduleManager: it's schedule math, and a pure static func is trivially unit-testable without FocusMonitor's app dependencies.

- [ ] **Step 1: Write the failing test**

Create `IntentionalTests/MorningPlanCoverageTests.swift`:

```swift
import XCTest
@testable import Intentional

final class MorningPlanCoverageTests: XCTestCase {
    // Helper: build a block spanning [startMin, endMin) minutes-since-midnight.
    private func block(_ startMin: Int, _ endMin: Int) -> ScheduleManager.FocusBlock {
        ScheduleManager.FocusBlock(
            id: UUID().uuidString, title: "t", description: "",
            startHour: startMin / 60, startMinute: startMin % 60,
            endHour: endMin / 60, endMinute: endMin % 60,
            blockType: .focusHours, ignoreProfile: false,
            intentionId: nil, intensity: .focusHours, date: nil,
            activeDays: [1,2,3,4,5,6,7]
        )
    }

    func test_emptySchedule_isZeroCoverage() {
        let frac = ScheduleManager.planCoverageFraction(blocks: [], wakeMinutes: 420, bedtimeMinutes: 1380)
        XCTAssertEqual(frac, 0.0, accuracy: 0.001)
    }

    func test_fullDayCovered_isOne() {
        let frac = ScheduleManager.planCoverageFraction(blocks: [block(420, 1380)], wakeMinutes: 420, bedtimeMinutes: 1380)
        XCTAssertEqual(frac, 1.0, accuracy: 0.001)
    }

    func test_overlappingBlocks_dedupedNotDoubleCounted() {
        // 420-600 and 540-720 overlap; union = 420-720 = 300 min of a 960-min window.
        let frac = ScheduleManager.planCoverageFraction(blocks: [block(420,600), block(540,720)], wakeMinutes: 420, bedtimeMinutes: 1380)
        XCTAssertEqual(frac, 300.0/960.0, accuracy: 0.001)
    }

    func test_blockOutsideWindow_clipped() {
        // Block 0-420 is entirely before wake; contributes nothing.
        let frac = ScheduleManager.planCoverageFraction(blocks: [block(0,420)], wakeMinutes: 420, bedtimeMinutes: 1380)
        XCTAssertEqual(frac, 0.0, accuracy: 0.001)
    }

    func test_blockPartlyOutsideWindow_clippedToWindow() {
        // Block 300-600 clipped to 420-600 = 180 of 960.
        let frac = ScheduleManager.planCoverageFraction(blocks: [block(300,600)], wakeMinutes: 420, bedtimeMinutes: 1380)
        XCTAssertEqual(frac, 180.0/960.0, accuracy: 0.001)
    }

    func test_hasSubstantivePlan_thresholdBoundary() {
        // 672 min = exactly 70% of 960. >= threshold passes.
        let blocks = [block(420, 420 + 672)]
        XCTAssertTrue(ScheduleManager.hasSubstantivePlan(blocks: blocks, wakeMinutes: 420, bedtimeMinutes: 1380, threshold: 0.70))
        let blocksJustUnder = [block(420, 420 + 671)]
        XCTAssertFalse(ScheduleManager.hasSubstantivePlan(blocks: blocksJustUnder, wakeMinutes: 420, bedtimeMinutes: 1380, threshold: 0.70))
    }

    func test_degenerateWindow_returnsZeroNotCrash() {
        // bedtime <= wake (misconfig) → treat as zero-length window, coverage 0, no div-by-zero.
        let frac = ScheduleManager.planCoverageFraction(blocks: [block(420,1380)], wakeMinutes: 1380, bedtimeMinutes: 420)
        XCTAssertEqual(frac, 0.0, accuracy: 0.001)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `xcodebuild -project Intentional.xcodeproj -scheme Intentional -destination 'platform=macOS' test -only-testing:IntentionalTests/MorningPlanCoverageTests 2>&1 | tail -20`
Expected: FAIL — `planCoverageFraction` / `hasSubstantivePlan` not found.

- [ ] **Step 3: Implement the pure calc in ScheduleManager**

Add to `Intentional/ScheduleManager.swift` (inside `class ScheduleManager`, as `static` methods so they're test-reachable and dependency-free):

```swift
// MARK: - Morning gate: substantive-plan coverage

/// Fraction (0...1) of the [wakeMinutes, bedtimeMinutes) window covered by the
/// UNION of the given blocks' time intervals (overlaps not double-counted,
/// blocks clipped to the window). All block types count (free-time blocks
/// persist as ordinary blocks since `.freeTime` was removed). Returns 0 for a
/// non-positive window (misconfigured wake>=bedtime) — never divides by zero.
static func planCoverageFraction(blocks: [FocusBlock], wakeMinutes: Int, bedtimeMinutes: Int) -> Double {
    let windowLength = bedtimeMinutes - wakeMinutes
    guard windowLength > 0 else { return 0.0 }

    // Clip each block to the window, drop empties.
    var intervals: [(Int, Int)] = blocks.compactMap { b in
        let s = max(b.startMinutes, wakeMinutes)
        let e = min(b.endMinutes, bedtimeMinutes)
        return e > s ? (s, e) : nil
    }
    guard !intervals.isEmpty else { return 0.0 }

    // Union by sweep: sort by start, merge overlaps, sum lengths.
    intervals.sort { $0.0 < $1.0 }
    var covered = 0
    var curStart = intervals[0].0
    var curEnd = intervals[0].1
    for (s, e) in intervals.dropFirst() {
        if s > curEnd {
            covered += curEnd - curStart
            curStart = s; curEnd = e
        } else {
            curEnd = max(curEnd, e)
        }
    }
    covered += curEnd - curStart
    return Double(covered) / Double(windowLength)
}

/// True when today's blocks cover at least `threshold` of the wake→bedtime window.
static func hasSubstantivePlan(blocks: [FocusBlock], wakeMinutes: Int, bedtimeMinutes: Int, threshold: Double) -> Bool {
    planCoverageFraction(blocks: blocks, wakeMinutes: wakeMinutes, bedtimeMinutes: bedtimeMinutes) >= threshold
}
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `xcodebuild -project Intentional.xcodeproj -scheme Intentional -destination 'platform=macOS' test -only-testing:IntentionalTests/MorningPlanCoverageTests 2>&1 | tail -20`
Expected: PASS (7 tests).

- [ ] **Step 5: Commit**

```bash
git add Intentional/ScheduleManager.swift IntentionalTests/MorningPlanCoverageTests.swift
git commit -m "feat(morning-gate): substantive-plan coverage calc + tests"
```

---

## Task 2: Gate trigger — fire on first active use after wake (not 1h accrual)

**Files:**
- Modify: `Intentional/FocusMonitor.swift` (state vars ~652-670; `checkPlanlessEscalation` ~3208; `planlessHoursOK` ~3196; `showPlanlessGate` ~3242)

We rename the conceptual trigger but keep the 60s timer + overlay. The gate is now driven by a single derived predicate `morningGateShouldArm()`.

- [ ] **Step 1: Add the wake/bedtime read + coverage check helpers**

Add to `FocusMonitor.swift` (near the planless state vars). Reads bedtime settings via appDelegate, falls back to 7:00/23:00:

```swift
// MARK: - Morning planning gate (replaces 1h-accrual planless gate)

private static let morningPlanCoverageThreshold = 0.70
private static let defaultWakeMinutes = 420     // 7:00
private static let defaultBedtimeMinutes = 1380 // 23:00

/// yyyy-MM-dd the full-screen gate was last shown — so the takeover appears at
/// most once per day. (Browser-blocking continues regardless; see Task 3.)
private var morningGateShownDate: String?

private func morningGateEnabled() -> Bool {
    UserDefaults.standard.bool(forKey: "forceMorningPlanningEnabled")
}

private func wakeBedtimeMinutes() -> (wake: Int, bedtime: Int) {
    if let s = appDelegate?.bedtimeEnforcer?.currentSettings {
        return (s.wakeTime.minutesSinceMidnight, s.bedtimeStart.minutesSinceMidnight)
    }
    return (Self.defaultWakeMinutes, Self.defaultBedtimeMinutes)
}

/// True when the user has NOT yet committed a substantive day plan (today's
/// blocks cover < threshold of the wake→bedtime window).
private func morningPlanUnsatisfied() -> Bool {
    let blocks = scheduleManager?.todaySchedule?.blocks ?? []
    let (wake, bed) = wakeBedtimeMinutes()
    return !ScheduleManager.hasSubstantivePlan(
        blocks: blocks, wakeMinutes: wake, bedtimeMinutes: bed,
        threshold: Self.morningPlanCoverageThreshold)
}

/// Today's local date (yyyy-MM-dd). Reuses FocusModeController's formatter.
private func morningTodayStr() -> String { FocusModeController.todayLocalDateString() }

/// The continuous "should the morning gate be engaged right now" predicate.
/// Engaged = feature on, past wake, before bedtime, not in a session/block,
/// not bedtime state, and no substantive plan yet.
private func morningGateEngaged() -> Bool {
    guard morningGateEnabled() else { return false }
    guard appDelegate?.focusModeController?.isOn != true else { return false }
    guard scheduleManager?.currentBlock == nil else { return false }
    guard appDelegate?.focusModeController?.state != .bedtime else { return false }
    let now = ScheduleManager.currentMinuteOfDay()
    let (wake, bed) = wakeBedtimeMinutes()
    guard now >= wake && now < bed else { return false }
    return morningPlanUnsatisfied()
}
```

- [ ] **Step 2: Replace `checkPlanlessEscalation()` body**

Replace the existing `checkPlanlessEscalation()` (~3208-3240) with the morning-gate version. It (a) shows the full-screen takeover once/day on first active use while engaged, and (b) leaves browser-blocking to the derived state in Task 3. Remove the `planlessActiveSeconds` accrual entirely.

```swift
/// Evaluated every 60s. When the morning gate is engaged and the user is
/// actively at the computer, show the full-screen takeover at most once/day.
private func checkPlanlessEscalation() {
    guard morningGateEngaged() else { return }
    // Need the user actually present to take over the screen.
    guard systemIdleSeconds() < 60 else { return }
    // Show the full-screen takeover once per day.
    if morningGateShownDate != morningTodayStr() {
        morningGateShownDate = morningTodayStr()
        showPlanlessGate()
    }
}
```

- [ ] **Step 3: Delete the now-dead accrual state + `planlessHoursOK`**

Remove these now-unused members (they no longer compile-reference anything after Step 2): `planlessActiveSeconds`, `planlessThresholdSeconds`, `planlessHoursOK()`. Keep `planlessSnoozeUntil`? — No: snooze is reworked in Task 4 to a derived state; remove `planlessSnoozeUntil` too. Keep `planlessGateShownToday`? — replaced by `morningGateShownDate`; remove it. Keep `planlessGateOverlay`, `planlessCheckTimer`, `planlessCheckInterval`, `startPlanlessCheckTimer()` — still used.

Grep to confirm no remaining references:
```bash
grep -n "planlessActiveSeconds\|planlessThresholdSeconds\|planlessHoursOK\|planlessSnoozeUntil\|planlessGateShownToday\|planlessGateTestSeconds" Intentional/FocusMonitor.swift
```
Expected after edits: no matches.

- [ ] **Step 4: Build**

Run: `xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | grep -E "error:|BUILD SUCCEEDED" | head`
Expected: `BUILD SUCCEEDED`, no errors.

- [ ] **Step 5: Commit**

```bash
git add Intentional/FocusMonitor.swift
git commit -m "feat(morning-gate): fire on first use after wake; window = wake->bedtime"
```

---

## Task 3: Continuous browsers-blocked state + evaluateApp pre-gate

**Files:**
- Modify: `Intentional/FocusMonitor.swift` (`evaluateApp` ~1905; add a browser-block pre-gate + helper)
- Read first: confirm the AppDelegate property for BrowserMonitor and the API returning browser bundle IDs.

- [ ] **Step 1: Confirm BrowserMonitor access + bundle-id API**

Run:
```bash
grep -n "browserMonitor\|var browserMonitor\|BrowserMonitor()" Intentional/AppDelegate.swift | head
grep -n "func getAllBrowsers\|knownBrowserInfo\|bundleId" Intentional/BrowserMonitor.swift | head
```
Note the exact property (e.g. `appDelegate?.browserMonitor`) and the method/collection returning bundle IDs. Use a Set<String> of browser bundle ids in Step 3. If `getAllBrowsers()` returns `[bundleId: (name, scriptName)]`, use its keys.

- [ ] **Step 2: Add `morningGateBrowsersBlocked` + a browser-id set helper**

Add to `FocusMonitor.swift`:

```swift
/// Continuous: while true, every web browser is treated as a blocked app
/// (overlay on focus) until the user commits a substantive plan. Identical
/// predicate to the full-screen trigger minus the once/day stamp — so browsers
/// stay blocked all day until planned, even after the takeover is dismissed.
var morningGateBrowsersBlocked: Bool { morningGateEngaged() }

/// Bundle IDs of all known/installed web browsers (Chrome, Arc, Safari, …).
private func browserBundleIds() -> Set<String> {
    // Use BrowserMonitor's discovered + known browser list.
    return appDelegate?.browserMonitor?.allBrowserBundleIds() ?? []
}
```

If BrowserMonitor has no single accessor returning a `Set<String>` of bundle ids, add one to BrowserMonitor.swift:
```swift
/// All known + discovered browser bundle identifiers.
func allBrowserBundleIds() -> Set<String> {
    Set(getAllBrowsers().keys)   // adjust to actual storage from Step 1
}
```

- [ ] **Step 3: Add the pre-gate in `evaluateApp`**

Insert ABOVE the existing standalone-blocked-app pre-gate (~1905, before the `standaloneBlockedBundleIds` branch):

```swift
// Morning planning gate: while engaged, ALL web browsers are blocked
// (the snooze contract — "everything except browsers until you plan").
if let bid = app.bundleIdentifier,
   morningGateBrowsersBlocked,
   browserBundleIds().contains(bid) {
    handleMorningGateBlockedBrowser(app: app, bundleId: bid)
    return
}
```

- [ ] **Step 4: Add `handleMorningGateBlockedBrowser`**

Mirror `handleStandaloneBlockedApp` (~3762) but with morning-gate copy and a Plan-my-day affordance. Add near it:

```swift
private func handleMorningGateBlockedBrowser(app: NSRunningApplication, bundleId bid: String) {
    let appName = app.localizedName ?? bid
    debugLog("☀️🛡 \(appName) blocked — morning plan not committed yet")
    stopBrowserPolling()
    stopWorkTickTimer()
    stopNeutralTickTimer()
    logAssessment(
        title: appName, intention: "", relevant: false, confidence: 100,
        reason: "Plan your day to use the browser", action: "overlay", isEvent: true
    )
    cancelGracePeriod()
    warnedTargets.insert(bid)
    currentTarget = appName
    currentTargetKey = bid
    isCurrentlyIrrelevant = true
    deepWorkTimerController?.update(isDistracted: true)
    showOverlay(
        intention: "Plan your day",
        reason: "Browsers are locked until you plan your day.",
        focusDurationMinutes: 0,
        isNoPlan: true,
        displayName: appName
    )
}
```

(Confirm the `showOverlay` signature during implementation; match it exactly to `handleStandaloneBlockedApp`'s call. `isNoPlan: true` routes the overlay's CTA to the plan/coach flow — verify that the overlay's no-plan CTA opens the coach; if not, wire its action to `appDelegate?.openCoachChat(seed:"",decisionId:nil)`.)

- [ ] **Step 5: Build + commit**

Run: `xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | grep -E "error:|BUILD SUCCEEDED" | head`
Expected: `BUILD SUCCEEDED`.

```bash
git add Intentional/FocusMonitor.swift Intentional/BrowserMonitor.swift
git commit -m "feat(morning-gate): block all browsers until substantive plan committed"
```

---

## Task 4: Rework snooze — browsers-blocked-until-planned

**Files:**
- Modify: `Intentional/FocusMonitor.swift` (`showPlanlessGate` ~3242 callbacks)

The full-screen overlay's two buttons stay, but their semantics change: "Plan my day" opens the coach; "Take a real break" (snooze) just dismisses the takeover — browsers remain blocked via the derived `morningGateBrowsersBlocked` state until the plan reaches threshold. No 30-min timer, no re-show of the full screen (the once/day stamp set in Task 2 already prevents re-show; there is no snooze-clears-stamp anymore).

- [ ] **Step 1: Rewrite `showPlanlessGate()` callbacks**

Replace the body's two callbacks:

```swift
private func showPlanlessGate() {
    if planlessGateOverlay?.isShowing == true { return }
    let overlay = PlanlessGateOverlayController(appDelegate: appDelegate)
    overlay.onPlanMyDay = { [weak self] in
        overlay.dismiss()
        self?.planlessGateOverlay = nil
        Task { @MainActor [weak self] in
            self?.appDelegate?.openCoachChat(seed: "", decisionId: nil)
        }
    }
    overlay.onTakeRealBreak = { [weak self] in
        // Snooze = dismiss the takeover only. Browsers stay blocked (derived
        // state) until a substantive plan is committed. No timer, no re-show.
        overlay.dismiss()
        self?.planlessGateOverlay = nil
        self?.appDelegate?.postLog("☀️ Morning gate snoozed — browsers stay blocked until planned")
    }
    planlessGateOverlay = overlay
    overlay.show()
    appDelegate?.postLog("☀️ Morning gate shown — no substantive plan yet")
}
```

- [ ] **Step 2: Update the overlay copy (optional but recommended)**

In `PlanlessGateOverlay.swift`, update the strings (~104-141) to match the morning framing and the browser-block consequence. Header → `PLAN YOUR DAY`; body → `You haven't planned today. Pick what you're working on.`; subtitle → `Until you plan, your web browsers stay locked — everything else works.`; secondary button label → `Snooze (browsers stay locked)`.

- [ ] **Step 3: Build + commit**

Run: `xcodebuild ... build 2>&1 | grep -E "error:|BUILD SUCCEEDED" | head`
Expected: `BUILD SUCCEEDED`.

```bash
git add Intentional/FocusMonitor.swift Intentional/PlanlessGateOverlay.swift
git commit -m "feat(morning-gate): snooze keeps browsers blocked until planned (no free pass)"
```

---

## Task 5: `forceMorningPlanningEnabled` toggle (default ON)

**Files:**
- Modify: `Intentional/AppDelegate.swift` (~391 `register(defaults:)`)
- Modify: `Intentional/MainWindow.swift` (GET_SETTINGS ~1179; add `SAVE_FORCE_MORNING_PLANNING` handler near ~622)
- Modify: `Intentional/dashboard.html` (toggle row near the plan-first-prompt row ~5412; JS reader ~6610; JS handler ~6475)

- [ ] **Step 1: Register the default (ON)**

In `register(defaults:)` add:
```swift
"forceMorningPlanningEnabled": true,
```

- [ ] **Step 2: Expose in GET_SETTINGS**

In MainWindow.swift GET_SETTINGS result dict (next to the `planFirstPromptEnabled` line):
```swift
result["forceMorningPlanningEnabled"] = UserDefaults.standard.bool(forKey: "forceMorningPlanningEnabled")
```

- [ ] **Step 3: Add the write handler**

Add a new message case (next to `case "SAVE_PLAN_FIRST_PROMPT":`). The strict gate is added in Task 6 — for now just persist:
```swift
case "SAVE_FORCE_MORNING_PLANNING":
    if let enabled = body["enabled"] as? Bool {
        UserDefaults.standard.set(enabled, forKey: "forceMorningPlanningEnabled")
        appDelegate?.postLog("☀️ SAVE_FORCE_MORNING_PLANNING: enabled=\(enabled)")
    }
```

- [ ] **Step 4: Add the dashboard toggle row**

In dashboard.html, copy the plan-first-prompt `setting-row` (~5412) and adapt:
```html
<div class="setting-row" style="padding:4px 16px 14px;">
  <div style="flex:1;">
    <div class="setting-label">Force morning planning</div>
    <div class="setting-desc">On = a full-screen "plan your day" appears the first time you use your Mac each morning. Until you plan most of your day, all web browsers stay locked (everything else works).</div>
  </div>
  <label class="toggle">
    <input type="checkbox" id="force-morning-planning-toggle" onchange="onForceMorningPlanningToggle(this.checked)">
    <span class="toggle-track"></span>
  </label>
</div>
```

- [ ] **Step 5: Add the JS reader + handler**

In `window._settingsResult` (~6610), next to the plan-first reader:
```javascript
var fmpToggle = document.getElementById('force-morning-planning-toggle');
if (fmpToggle && typeof data.forceMorningPlanningEnabled === 'boolean') {
    fmpToggle.checked = data.forceMorningPlanningEnabled;
}
```
Add the handler near `onPlanFirstPromptToggle` (~6475) — strict-gate UI added in Task 6:
```javascript
function onForceMorningPlanningToggle(enabled) {
  sendMessage({ type: 'SAVE_FORCE_MORNING_PLANNING', enabled: !!enabled });
  if (typeof showToast === 'function') {
    showToast(enabled ? 'Morning planning: ON' : 'Morning planning: OFF');
  }
}
```

- [ ] **Step 6: Build + commit**

Run: `xcodebuild ... build 2>&1 | grep -E "error:|BUILD SUCCEEDED" | head`
Expected: `BUILD SUCCEEDED`.

```bash
git add Intentional/AppDelegate.swift Intentional/MainWindow.swift Intentional/dashboard.html
git commit -m "feat(morning-gate): add forceMorningPlanningEnabled toggle (default on)"
```

---

## Task 6: Strict-mode partner-gate the disable action

**Files:**
- Modify: `Intentional/MainWindow.swift` (add `forceMorningPlanningLockEngaged()`; guard in `SAVE_FORCE_MORNING_PLANNING`)
- Modify: `Intentional/dashboard.html` (revert toggle + open partner unlock on gated disable)

Rule: enabling (tightening) is always free; disabling (loosening) is refused under Strict Mode unless an active partner-unlock window exists.

- [ ] **Step 1: Add the lock-engaged check**

In MainWindow.swift, mirror `blockRulesLockEngaged()` (~1748). Reuse the `block_rules` opt-out + `temporaryUnlockUntil` window; use lock key `morning_planning`:
```swift
func forceMorningPlanningLockEngaged() -> Bool {
    guard appDelegate?.daemonClient.isStrictModeEnabledSync() == true else { return false }
    var json: [String: Any] = [:]
    if let data = try? Data(contentsOf: settingsFileURL),
       let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { json = j }
    if let locks = json["strictModeLocks"] as? [String: Any],
       let v = locks["morning_planning"] as? Bool, v == false { return false }
    if let unlockUntil = json["temporaryUnlockUntil"] as? String,
       let date = ISO8601DateFormatter().date(from: unlockUntil), date > Date() { return false }
    return true
}
```

- [ ] **Step 2: Guard the disable in the write handler**

Update the Task-5 handler to refuse a gated disable and bounce the UI back:
```swift
case "SAVE_FORCE_MORNING_PLANNING":
    if let enabled = body["enabled"] as? Bool {
        if !enabled && forceMorningPlanningLockEngaged() {
            appDelegate?.postLog("🔒 SAVE_FORCE_MORNING_PLANNING(off) refused — strict, no unlock window")
            callJS("typeof showToast === 'function' && showToast('Strict Mode — turning off morning planning needs a partner code', 'error')")
            callJS("var t=document.getElementById('force-morning-planning-toggle'); if(t) t.checked=true;")
            return
        }
        UserDefaults.standard.set(enabled, forKey: "forceMorningPlanningEnabled")
        appDelegate?.postLog("☀️ SAVE_FORCE_MORNING_PLANNING: enabled=\(enabled)")
    }
```

- [ ] **Step 3: Dashboard — open partner unlock on gated disable**

Update `onForceMorningPlanningToggle` to mirror `onStrictModeToggle` (~6483): if disabling and not unlocked, revert + open the partner-unlock sheet (reuse `OPEN_PARTNER_UNLOCK_SHEET`). The Swift guard in Step 2 is the real enforcement; this is the UX path.
```javascript
function onForceMorningPlanningToggle(enabled) {
  if (!enabled) {
    var s = window._strictModeState || {};
    if (s.strictEnabled && !s.isUnlocked) {
      var t = document.getElementById('force-morning-planning-toggle');
      if (t) t.checked = true;            // revert optimistic flip
      sendMessage({ type: 'OPEN_PARTNER_UNLOCK_SHEET', purpose: 'morning_planning' });
      return;
    }
  }
  sendMessage({ type: 'SAVE_FORCE_MORNING_PLANNING', enabled: !!enabled });
  if (typeof showToast === 'function') {
    showToast(enabled ? 'Morning planning: ON' : 'Morning planning: OFF');
  }
}
```
(Confirm `window._strictModeState` exposes `strictEnabled` + `isUnlocked` during implementation; if the field names differ, match the existing `onStrictModeToggle` usage exactly.)

- [ ] **Step 4: Build + commit**

Run: `xcodebuild ... build 2>&1 | grep -E "error:|BUILD SUCCEEDED" | head`
Expected: `BUILD SUCCEEDED`.

```bash
git add Intentional/MainWindow.swift Intentional/dashboard.html
git commit -m "feat(morning-gate): partner-gate disabling under Strict Mode"
```

---

## Task 7: VM verification (drive the real app — NOT the host)

**Per user mandate (memory: test-in-vm-not-local):** all GUI/behavior verification runs in the Tart VM, never on the host desktop. Use a `morningGateTestForce` override + a clock/wake shim so we don't have to wait until literal morning.

- [ ] **Step 1: Add a QA force-arm override**

In `FocusMonitor.morningGateEngaged()`, add at the top (after the enabled check) a test hook:
```swift
if UserDefaults.standard.bool(forKey: "morningGateTestForce") { /* skip wake/time guards below */ }
```
Concretely: gate the `now >= wake && now < bed` check behind `!UserDefaults.standard.bool(forKey: "morningGateTestForce")` so QA can arm it any time. Commit this as part of Task 2 if convenient; otherwise here.

- [ ] **Step 2: Verify the matrix in the VM** (screenshot each)

1. Toggle ON, no plan, force-arm → on first activity the full-screen takeover appears.
2. Click **Snooze** → takeover clears; open Chrome/Arc/Safari → each shows the block overlay; open Notes/Finder/Slack → work normally.
3. Plan the day until coverage ≥70% (create blocks via the dashboard/coach) → open a browser → loads normally (no overlay). Confirm via log `morningGateBrowsersBlocked` flips false.
4. Toggle OFF (strict off) → no takeover, browsers free.
5. Enable Strict Mode with a confirmed partner → try to toggle OFF → refused with the partner-code toast; toggle reverts to ON.

- [ ] **Step 3: Capture evidence + write results**

Save screenshots; append a short results section to this plan or a dated HTML report per the docs convention. Do not claim done without the screenshots.

- [ ] **Step 4: Remove/disable the QA override before final**

Ensure `morningGateTestForce` defaults false and is documented as QA-only. Commit.

---

## Self-review checklist (run before execution)

- **Spec coverage:** trigger=first-use-after-wake (Task 2 ✓), window=wake→bedtime (Task 1+2 ✓), snooze=browsers-only-blocked (Task 3+4 ✓), planned=70% coverage incl free blocks (Task 1 ✓), toggle (Task 5 ✓), strict-gate disable (Task 6 ✓), VM-verified (Task 7 ✓).
- **Type consistency:** `planCoverageFraction`/`hasSubstantivePlan` signatures match across Task 1 def + Task 2 calls. `morningGateEngaged()` is the single predicate used by both the full-screen trigger (Task 2) and the continuous browser-block (Task 3). `forceMorningPlanningEnabled` key identical across AppDelegate/MainWindow/FocusMonitor. Lock key `morning_planning` consistent in Task 6.
- **Open confirmations flagged inline:** exact `showOverlay` signature (Task 3/4), BrowserMonitor bundle-id accessor name (Task 3), `window._strictModeState` field names (Task 6), overlay no-plan CTA wiring (Task 3). Each is a "confirm during implementation" note, not a placeholder behavior.
- **Docs:** after merge, update `docs/FOCUS_ENFORCEMENT.md` (planless→morning gate) and add a `docs/features/` entry if one doesn't exist.

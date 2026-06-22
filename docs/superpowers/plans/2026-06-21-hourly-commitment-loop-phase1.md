# Hourly Commitment Loop — Phase 1 Implementation Plan (S0 + S1)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax.

**Goal:** Ship the two safe, high-value slices of the hourly-commitment spec — (S1) make the block-end celebration + pill show the REAL earned-break minutes (today hardcoded to 0), and (S0) route AI relevance scoring through the live session so on-the-fly sessions (and existing manual/scheduled sessions) actually get scored — without touching the wall.

**Architecture:** Both slices isolate the risky/asserted logic into a PURE function unit-tested via a standalone `swiftc` harness (this repo is NOT wired for XCTest), then wire it into `FocusMonitor`. S1 adds `EarnedMinutesDisplay` (mirrors the server `/allowance/earn` credit formula, computed locally so it doesn't race the async earn POST). S0 adds a unified `ScoringContext` + pure mapper that yields the scorer's args from a calendar block (byte-identical to today) OR the live `FocusModeController.currentPeriod` intention.

**Tech Stack:** Swift, AppKit, Xcode (`Intentional.xcodeproj`, scheme `Intentional`), standalone `swiftc` test harnesses, Tart VM for GUI verification.

**Spec:** `docs/superpowers/specs/2026-06-21-hourly-commitment-loop-design.md` (S0 = §3 showstopper fix; S1 = §5 slice S1). S2–S5 (hard-bound spend, commitment store, the gate, cross-device) get their own plans after Phase 1 lands and VM-verifies.

**Execution order:** S1 first (display-only, zero behavior risk — a confidence-building visible win), then S0 (real refactor with blast radius: previously-unscored sessions start scoring). Each slice ends with a Debug build gate; the final VM GUI checks (Task 5 + Task 12) are the done-gates and run ONLY in the Tart VM, never the host.

**Verified facts baked in:**
- `Intention`'s user-facing label is **`name`** (`intentText: String?`, `aiScoringEnabled: Bool`); there is **no** `title` field. `IntentionStore.shared` is an `actor`; `intention(id:) async -> Intention?`.
- `ScheduleManager.FocusBlock` fields used: `title`, `description`, `intentionId`, `ignoreProfile`.
- `FocusMonitor` holds a weak `appDelegate` property (used throughout for `appDelegate?.postLog`); prefer it over any `AppDelegate.shared` accessor.
- App-name scoring `Task` at `FocusMonitor.swift:~2252`; browser-tab path `readAndScoreActiveTab`→`processActiveTabInfo` `:2321`/`:2338`, scoring `Task` `:2567`; justification enrichment `:~4193`.

---

## File Structure

| File | Responsibility | Slice |
|---|---|---|
| `Intentional/EarnedMinutesDisplay.swift` (new) | Pure helper: minutes the server will credit, clamped to bank cap | S1 |
| `IntentionalTests/EarnedMinutesDisplayTests.swift` (new) | swiftc unit test for the helper | S1 |
| `Intentional/FocusMonitor.swift` | Celebration earned-minutes wiring (S1); `ScoringContext` + mapper + resolver + 3 rewired scoring sites (S0) | S1+S0 |
| `Intentional/AppDelegate.swift` | `lastEndedSessionFocusedMinutes` captured in `postAllowanceEarn` | S1 |
| `Intentional.xcodeproj/project.pbxproj` | Add `EarnedMinutesDisplay.swift` to the target | S1 |

---

# SLICE S1 — Un-dead the earned-break reward (display only, ZERO behavior change)

### Task 1: Unit-test `earnedMinutesForDisplay` (pure helper, RED)

**Files:**
- Create: `IntentionalTests/EarnedMinutesDisplayTests.swift`

- [ ] **Step 1: Write the standalone swiftc test harness** (mirror `IntentionalTests/SegmentClassifierTests.swift`'s structure). It references a not-yet-existing helper, so it fails to compile = RED.

```swift
// IntentionalTests/EarnedMinutesDisplayTests.swift
// Standalone test (no XCTest). Run:
//   swiftc -o /tmp/earned-tests Intentional/EarnedMinutesDisplay.swift \
//     IntentionalTests/EarnedMinutesDisplayTests.swift && /tmp/earned-tests
import Foundation

var passed = 0, failed = 0
func assertEqual<T: Equatable>(_ a: T, _ b: T, _ msg: String = "", line: Int = #line) {
    if a == b { passed += 1 } else { failed += 1; print("  FAIL (line \(line)): expected \(b), got \(a). \(msg)") }
}
func test(_ name: String, _ body: () -> Void) { print("  ▸ \(name)"); body() }

@main struct EarnedMinutesDisplayTests {
    static func main() {
        print("\n🧪 EarnedMinutesDisplayTests\n")
        test("50 focused @5:1, room → 10") { assertEqual(EarnedMinutesDisplay.earnedMinutesForDisplay(focusedMinutes: 50, earnRate: 5, availableBefore: 20, bankCap: 60), 10) }
        test("60 focused @5:1, empty → 12") { assertEqual(EarnedMinutesDisplay.earnedMinutesForDisplay(focusedMinutes: 60, earnRate: 5, availableBefore: 0, bankCap: 60), 12) }
        test("near-cap clamp → 5") { assertEqual(EarnedMinutesDisplay.earnedMinutesForDisplay(focusedMinutes: 60, earnRate: 5, availableBefore: 55, bankCap: 60), 5) }
        test("at cap → 0") { assertEqual(EarnedMinutesDisplay.earnedMinutesForDisplay(focusedMinutes: 100, earnRate: 5, availableBefore: 60, bankCap: 60), 0) }
        test("over cap → 0 (never negative)") { assertEqual(EarnedMinutesDisplay.earnedMinutesForDisplay(focusedMinutes: 100, earnRate: 5, availableBefore: 70, bankCap: 60), 0) }
        test("sub-rate → 0") { assertEqual(EarnedMinutesDisplay.earnedMinutesForDisplay(focusedMinutes: 4, earnRate: 5, availableBefore: 0, bankCap: 60), 0) }
        test("zero focused → 0") { assertEqual(EarnedMinutesDisplay.earnedMinutesForDisplay(focusedMinutes: 0, earnRate: 5, availableBefore: 0, bankCap: 60), 0) }
        test("exact boundary 5 → 1") { assertEqual(EarnedMinutesDisplay.earnedMinutesForDisplay(focusedMinutes: 5, earnRate: 5, availableBefore: 0, bankCap: 60), 1) }
        test("earnRate 0 → treated as 1") { assertEqual(EarnedMinutesDisplay.earnedMinutesForDisplay(focusedMinutes: 10, earnRate: 0, availableBefore: 0, bankCap: 60), 10) }
        print("\n  \(passed) passed, \(failed) failed\n")
        exit(failed > 0 ? 1 : 0)
    }
}
```

- [ ] **Step 2: Run, confirm RED.** `swiftc -o /tmp/earned-tests Intentional/EarnedMinutesDisplay.swift IntentionalTests/EarnedMinutesDisplayTests.swift && /tmp/earned-tests` → expect compile error `no such file ... EarnedMinutesDisplay.swift`.
- [ ] **Step 3: Commit** the failing test: `git add IntentionalTests/EarnedMinutesDisplayTests.swift && git commit -m "test: earnedMinutesForDisplay pure helper (RED)"`.

### Task 2: Implement `earnedMinutesForDisplay` (GREEN)

**Files:**
- Create: `Intentional/EarnedMinutesDisplay.swift`
- Modify: `Intentional.xcodeproj/project.pbxproj` (add file to `Intentional` target)

- [ ] **Step 1: Write the pure helper** (Foundation-only, compiles standalone).

```swift
// EarnedMinutesDisplay.swift
// S1 (2026-06-21): display-only recompute of the minutes the server WILL credit
// for a just-ended session (mirrors backend /allowance/earn: floor(focused/rate)
// clamped to bank cap). Computed locally so the celebration card doesn't race
// the async earn POST. Earning/spending logic is unchanged.
import Foundation

enum EarnedMinutesDisplay {
    static func earnedMinutesForDisplay(focusedMinutes: Int, earnRate: Int, availableBefore: Int, bankCap: Int) -> Int {
        let rate = max(1, earnRate)
        let raw = focusedMinutes / rate
        let room = max(0, bankCap - availableBefore)
        return max(0, min(raw, room))
    }
}
```

- [ ] **Step 2: Run the test, confirm GREEN.** Same swiftc command → expect `9 passed, 0 failed`, exit 0.
- [ ] **Step 3: Add the file to the Xcode target.** In `Intentional.xcodeproj/project.pbxproj`, mirror `BlockFocusStats.swift`'s four entries (PBXBuildFile, PBXFileReference, PBXGroup membership, PBXSourcesBuildPhase) for `EarnedMinutesDisplay.swift` using fresh unique 24-hex IDs (grep first to confirm no collision).
- [ ] **Step 4: Commit.** `git add Intentional/EarnedMinutesDisplay.swift Intentional.xcodeproj/project.pbxproj && git commit -m "feat: earnedMinutesForDisplay pure helper (mirrors /allowance/earn)"`.

### Task 3: Wire the real earned number into the celebration card

**Context (verified):** `CelebrationData` is built ONLY in `FocusMonitor.showCelebration` (`:1299-1314`) from `stats.earnedMinutes` (hardcoded 0). `showCelebration` runs synchronously at session end, before `postAllowanceEarn`'s async POST resolves — so compute the display value locally from the cached `Allowance` (`RuleStore.shared.allowance()` → `earnRate`/`bankCap`/`availableMinutes`) + the just-ended session's focused minutes. `FocusMonitor` has an instance `appDelegate` property — use it (do NOT assume an `AppDelegate.shared`).

**Files:**
- Modify: `Intentional/AppDelegate.swift` (~3214, ~3232)
- Modify: `Intentional/FocusMonitor.swift` (showCelebration body ~1299-1314; add instance helper above `func showCelebration`)

- [ ] **Step 1:** In `AppDelegate.swift` after the `pendingAllowanceEarnPeriod` declaration (~3214), add:
```swift
    /// S1 (2026-06-21): wall-clock focused minutes of the most-recently-ended
    /// focus session, captured synchronously before the async earn POST so the
    /// block-end celebration can show real earned-break minutes. Display-only.
    var lastEndedSessionFocusedMinutes: Int = 0
```
- [ ] **Step 2:** In `postAllowanceEarn(for:)`, right after `let focusedMinutes = min(rawMinutes, Self.allowanceEarnCapMinutes)`:
```swift
        lastEndedSessionFocusedMinutes = focusedMinutes   // S1: for celebration display
```
- [ ] **Step 3:** In `FocusMonitor.showCelebration`, change the `CelebrationData(...)` arg `earnedMinutes: stats.earnedMinutes` to `earnedMinutes: earnedForDisplay`, with `let earnedForDisplay = self.earnedMinutesForCelebration(stats: stats)` computed just above the `CelebrationData(` construction. Leave all other args unchanged.
- [ ] **Step 4:** Add this instance method directly above `func showCelebration(` (confirm the real field names on the cached `Allowance` / `AllowanceBalance` first — `earnRate`, `bankCap`, `availableMinutes` — and adjust accessors to match):
```swift
    /// S1: real earned-break minutes for the celebration card. Uses a non-zero
    /// stats.earnedMinutes if some future per-block source repopulates it; else
    /// derives the server's credit from the ended session's focused minutes +
    /// cached Allowance via the unit-tested EarnedMinutesDisplay helper.
    func earnedMinutesForCelebration(stats: BlockFocusStats) -> Double {
        if stats.earnedMinutes > 0 { return stats.earnedMinutes }
        let focused = appDelegate?.lastEndedSessionFocusedMinutes ?? 0
        guard focused >= 1 else { return 0 }
        let a = RuleStore.shared.allowance()
        let earnRate = a?.earnRate ?? 5
        let bankCap = a?.bankCap ?? 60
        let availableBefore = a?.availableMinutes ?? 0
        return Double(EarnedMinutesDisplay.earnedMinutesForDisplay(
            focusedMinutes: focused, earnRate: earnRate, availableBefore: availableBefore, bankCap: bankCap))
    }
```
- [ ] **Step 5:** Build: `xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5` → `** BUILD SUCCEEDED **`.
- [ ] **Step 6:** Re-run the unit test (regression) → `9 passed, 0 failed`.
- [ ] **Step 7:** Commit: `git add Intentional/FocusMonitor.swift Intentional/AppDelegate.swift && git commit -m "feat: show real earned-break minutes on block-end celebration"`.

### Task 4: Debug build gate (S1 compiles)
- [ ] **Step 1:** `xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5` → `** BUILD SUCCEEDED **`. Fix any error in the Task-3 files and re-run before proceeding.

### Task 5: VM verification — celebration shows a real "You earned N min" (Tart VM ONLY)
- [ ] **Step 1:** Via `verifier-intentional-gui`, launch the Debug build in the Tart VM (never the host).
- [ ] **Step 2:** Note the cached allowance (`earnRate 5`, `bankCap 60`, `availableMinutes` under cap) from the app log so the expected number is deterministic.
- [ ] **Step 3:** Start a real session; let ~10 focused minutes pass (expected display `floor(10/5)=2 min`).
- [ ] **Step 4:** End it; screenshot the celebration's "You earned X of recharge time." line.
- [ ] **Step 5:** Assert it shows a real number (e.g. "2 min"), NOT "less than a minute"; cross-check against the `⏳ Earned N allowance min` log line.
- [ ] **Step 6:** Save the screenshot as evidence.

---

# SLICE S0 — Score on-the-fly sessions (route AI intent through the live session)

**Blast radius:** makes previously-unscored manual / on-the-fly sessions actually get scored — red tint / nudges may newly appear there (intended). Calendar-block sessions MUST behave byte-identically (regression guarantee, Task 12 scenario b).

### Task 6: Pure `ScoringContext` field-mapper + standalone swiftc test
**Files:** Create throwaway `/tmp/ScoringContextMapTest.swift` (not committed; ported verbatim in Task 7).
- [ ] **Step 1:** Write the pure types + mapper + asserting `main` (the exact code ported into the app in Task 7):
```swift
import Foundation
struct ScoringContext: Equatable {
    let intention: String; let intentionDescription: String; let intentText: String
    let aiScoringEnabled: Bool; let profile: String; let ignoreProfile: Bool
}
struct BlockFields: Equatable { let title: String; let description: String; let ignoreProfile: Bool }
struct IntentionFields: Equatable { let name: String; let intentText: String?; let aiScoringEnabled: Bool }
func makeScoringContext(block: BlockFields?, blockIntention: IntentionFields?, periodIntention: IntentionFields?, managerProfile: String) -> ScoringContext? {
    if let block = block {
        return ScoringContext(intention: block.title, intentionDescription: block.description,
            intentText: blockIntention?.intentText ?? "", aiScoringEnabled: blockIntention?.aiScoringEnabled ?? true,
            profile: block.ignoreProfile ? "" : managerProfile, ignoreProfile: block.ignoreProfile)
    }
    if let i = periodIntention {
        let text = i.intentText ?? ""
        return ScoringContext(intention: i.name, intentionDescription: text, intentText: text,
            aiScoringEnabled: i.aiScoringEnabled, profile: managerProfile, ignoreProfile: false)
    }
    return nil
}
func eq(_ a: ScoringContext?, _ b: ScoringContext?, _ l: String) { assert(a == b, "FAIL \(l)"); print("ok: \(l)") }
// A: block wins over period, reproduces today's args
eq(makeScoringContext(block: BlockFields(title: "Deep Work", description: "ship the parser", ignoreProfile: false),
    blockIntention: IntentionFields(name: "Ship Parser", intentText: "writing the tokenizer", aiScoringEnabled: false),
    periodIntention: IntentionFields(name: "IGNORED", intentText: "ignored", aiScoringEnabled: true), managerProfile: "PM at Acme"),
   ScoringContext(intention: "Deep Work", intentionDescription: "ship the parser", intentText: "writing the tokenizer", aiScoringEnabled: false, profile: "PM at Acme", ignoreProfile: false), "block wins")
// B: block ignoreProfile blanks profile, safe defaults when no blockIntention
eq(makeScoringContext(block: BlockFields(title: "Reading", description: "research", ignoreProfile: true), blockIntention: nil, periodIntention: nil, managerProfile: "PM at Acme"),
   ScoringContext(intention: "Reading", intentionDescription: "research", intentText: "", aiScoringEnabled: true, profile: "", ignoreProfile: true), "block ignoreProfile")
// C: no block, period intention → live session
eq(makeScoringContext(block: nil, blockIntention: nil, periodIntention: IntentionFields(name: "Write Essay", intentText: "drafting the intro", aiScoringEnabled: true), managerProfile: "PM at Acme"),
   ScoringContext(intention: "Write Essay", intentionDescription: "drafting the intro", intentText: "drafting the intro", aiScoringEnabled: true, profile: "PM at Acme", ignoreProfile: false), "period-only")
// D: no block, nil intentText, AI disabled
eq(makeScoringContext(block: nil, blockIntention: nil, periodIntention: IntentionFields(name: "Email", intentText: nil, aiScoringEnabled: false), managerProfile: "PM at Acme"),
   ScoringContext(intention: "Email", intentionDescription: "", intentText: "", aiScoringEnabled: false, profile: "PM at Acme", ignoreProfile: false), "period nil intentText")
// E: neither → nil
eq(makeScoringContext(block: nil, blockIntention: nil, periodIntention: nil, managerProfile: "PM"), nil, "neither → nil")
print("ALL ASSERTIONS PASSED")
```
> NOTE: Case B asserts `ignoreProfile: true` (the mapper returns `block.ignoreProfile` verbatim). The S0 architect's draft had `ignoreProfile: false` here — that was a test-expectation typo; `ignoreProfile` must echo the block. Confirm the mapper returns `block.ignoreProfile`.
- [ ] **Step 2:** `swiftc /tmp/ScoringContextMapTest.swift -o /tmp/scoringctxtest && /tmp/scoringctxtest; echo "EXIT=$?"` → ends `ALL ASSERTIONS PASSED` / `EXIT=0`. Fix mapper until green. No commit (lives in /tmp).

### Task 7: Port `ScoringContext` + mapper + async resolver into the app (no behavior change yet)
**Files:** Modify `Intentional/FocusMonitor.swift` (insert inside the `FocusMonitor` class, above `evaluateApp`).
- [ ] **Step 1:** Insert the value types + `static func makeScoringContext(...)` (verbatim from Task 6, mapping `IntentionFields` from `Intention` via `name`/`intentText`/`aiScoringEnabled`) PLUS the async resolver:
```swift
    func resolveScoringContext(block: ScheduleManager.FocusBlock?, period: FocusModeController.Period?, managerProfile: String) async -> ScoringContext? {
        var blockFields: BlockFields? = nil, blockIntention: IntentionFields? = nil
        if let block = block {
            blockFields = BlockFields(title: block.title, description: block.description, ignoreProfile: block.ignoreProfile)
            if let iid = block.intentionId, let i = await IntentionStore.shared.intention(id: iid) {
                blockIntention = IntentionFields(name: i.name, intentText: i.intentText, aiScoringEnabled: i.aiScoringEnabled)
            }
        }
        var periodIntention: IntentionFields? = nil
        if block == nil, let pid = period?.intentionId, let i = await IntentionStore.shared.intention(id: pid) {
            periodIntention = IntentionFields(name: i.name, intentText: i.intentText, aiScoringEnabled: i.aiScoringEnabled)
        }
        return Self.makeScoringContext(block: blockFields, blockIntention: blockIntention, periodIntention: periodIntention, managerProfile: managerProfile)
    }
```
- [ ] **Step 2:** Build → `** BUILD SUCCEEDED **`. If `invalid redeclaration`, grep for an existing `ScoringContext`/`BlockFields`/`IntentionFields` and prefix the new ones with `Scoring`.
- [ ] **Step 3:** Commit: `git add Intentional/FocusMonitor.swift && git commit -m "S0: add pure ScoringContext mapper + async resolver (no behavior change)"`.

### Task 8: Rewire the app-name scoring site (`~:2252`)
**Files:** Modify `Intentional/FocusMonitor.swift` app-name `Task` (~2252–2296).
- [ ] **Step 1:** Replace the guard + FIX-11 block with:
```swift
        Task {
            guard let scorer = self.relevanceScorer else { return }
            let isEnforcing = (self.focusModeController?.isOn == true) || manager.currentTimeState.isWork
            guard isEnforcing,
                  let ctx = await self.resolveScoringContext(
                      block: manager.currentBlock, period: self.focusModeController?.currentPeriod,
                      managerProfile: manager.profile) else { return }
```
- [ ] **Step 2:** Replace the `scoreRelevance(...)` call's intent args with `intention: ctx.intention, intentionDescription: ctx.intentionDescription, intentText: ctx.intentText, aiScoringEnabled: ctx.aiScoringEnabled, profile: ctx.profile` (keep `pageTitle: appName`, `dailyPlan:`, `contentType: .application`, `bundleIdentifier: bid`).
- [ ] **Step 3:** Change the downstream `logAssessment(intention: block.title …)` to `intention: ctx.intention`.
- [ ] **Step 4:** Build → SUCCEEDED. If `cannot find 'block'`, replace remaining `block.` in this Task with `ctx.`.
- [ ] **Step 5:** Commit: `git add Intentional/FocusMonitor.swift && git commit -m "S0: route app-name scoring through ScoringContext"`.

### Task 9: Rewire the browser-tab scoring site (`readAndScoreActiveTab`/`processActiveTabInfo`)
**Files:** Modify `Intentional/FocusMonitor.swift` (`:2321`, `:2338`, scoring `Task` `:2567`).
- [ ] **Step 1:** Replace `readAndScoreActiveTab(bundleId:)` to drop the `currentBlock` requirement, require enforcing, resolve `ctx` (await) then hop to MainActor, passing optional `block` + `ctx`:
```swift
    private func readAndScoreActiveTab(bundleId: String) {
        guard let manager = scheduleManager, let scorer = relevanceScorer else { return }
        let isEnforcing = (focusModeController?.isOn == true) || manager.currentTimeState.isWork
        guard isEnforcing else { return }
        let block = manager.currentBlock
        let period = focusModeController?.currentPeriod
        let profile = manager.profile
        appleScriptQueue.async { [weak self] in
            let tabInfo = self?.readActiveTabInfo(for: bundleId)
            Task { [weak self] in
                guard let self = self else { return }
                let ctx = await self.resolveScoringContext(block: block, period: period, managerProfile: profile)
                await MainActor.run {
                    guard let ctx = ctx else { return }
                    self.processActiveTabInfo(tabInfo, bundleId: bundleId, block: block, ctx: ctx, scorer: scorer, manager: manager)
                }
            }
        }
    }
```
- [ ] **Step 2:** Change `processActiveTabInfo` signature: `block: ScheduleManager.FocusBlock?` (optional) and add `ctx: ScoringContext`.
- [ ] **Step 3:** Make the stale-check block-id conditional: `if let block = block, currentManager.currentBlock?.id != block.id { return }` (keep `currentAppBundleId`/`isWork` checks).
- [ ] **Step 4:** Replace synchronous `block.title` uses on the pre-scoring path (EnforcementResolver verdict logs, social-media + always-relevant bypass, `blockActiveTab(intention:)`) with `ctx.intention`. Enumerate: `awk 'NR>=2338 && NR<=2660 && /block\./{print NR": "$0}' Intentional/FocusMonitor.swift` — the only remaining `block` reference must be the Step-3 stale-check.
- [ ] **Step 5:** In the scoring `Task` (~2567), delete the FIX-11 `intentText`/`aiEnabled` resolution and replace the `scoreRelevance(...)` intent args with the `ctx.` fields (keep `pageTitle: info.title`, `dailyPlan:`, `url: info.url`, `bundleIdentifier: bundleId`).
- [ ] **Step 6:** Replace post-score `logAssessment(intention: block.title …)` with `ctx.intention`.
- [ ] **Step 7:** Build → SUCCEEDED.
- [ ] **Step 8:** Commit: `git add Intentional/FocusMonitor.swift && git commit -m "S0: route browser-tab scoring through ScoringContext"`.

### Task 10: Rewire the justification-enrichment site (`~:4193`)
**Files:** Modify `Intentional/FocusMonitor.swift` justification re-scoring path.
- [ ] **Step 1:** Enumerate the function + its `block.` uses: `awk 'NR>=4150 && NR<=4260 && (/func / || /block\.|currentBlock|scoreRelevance|logAssessment/){print NR": "$0}' Intentional/FocusMonitor.swift`.
- [ ] **Step 2:** Drop `let block = scheduleManager?.currentBlock,` from the guard (keep `scorer`/`manager`); replace the synchronous `block.blockType` read with `let blockType = scheduleManager?.currentBlock?.blockType ?? .focusHours`.
- [ ] **Step 3:** Inside the `Task`, resolve `ctx` (await `resolveScoringContext(block: manager.currentBlock, period: self.focusModeController?.currentPeriod, managerProfile: manager.profile)`; on nil → `escalateAfterRejectedJustification()` + return). Reproduce the old base-description precedence:
```swift
            let baseDescription = ctx.intentText.isEmpty ? ctx.intentionDescription : ctx.intentText
            let enrichedDescription = baseDescription.isEmpty
                ? "User explains why this is relevant: \(text)"
                : "\(baseDescription)\nUser explains why this is relevant: \(text)"
```
then call `scoreRelevance(pageTitle: displayName, intention: ctx.intention, intentionDescription: enrichedDescription, intentText: "", aiScoringEnabled: ctx.aiScoringEnabled, profile: ctx.profile, dailyPlan: manager.todaySchedule?.dayNotes ?? "")`.
- [ ] **Step 4:** Replace downstream `logAssessment(intention: block.title …)` with `ctx.intention`. Re-run the Step-1 awk; only the `blockType` line may still mention the block.
- [ ] **Step 5:** Build → SUCCEEDED.
- [ ] **Step 6:** Commit: `git add Intentional/FocusMonitor.swift && git commit -m "S0: route justification re-scoring through ScoringContext"`.

### Task 11: Full Debug build gate + clean-tree + sanity grep
- [ ] **Step 1:** `xcodebuild ... Debug build 2>&1 | tail -5` → SUCCEEDED.
- [ ] **Step 2:** `git status --short` empty; `git log --oneline -6` shows the S0 commits.
- [ ] **Step 3:** `grep -n "let block = manager.currentBlock else { return }\|let block = manager.currentBlock,\|let block = scheduleManager?.currentBlock," Intentional/FocusMonitor.swift` → no output (no scoring site still early-returns on a calendar block).

### Task 12: VM GUI verification — on-the-fly scoring fires + calendar-block regression (Tart VM ONLY)
- [ ] **Step 1:** Launch the Debug build in the Tart VM (`verifier-intentional-gui`). Account has an Intention with non-empty `intentText`, `aiScoringEnabled = true`, and no calendar block for "now".
- [ ] **Step 2 (a):** Start a MANUAL session bound to that Intention (no block). Browse an off-task site → scorer fires (`👁️ Scoring tab:` + trace), scored not relevant, nudge/red-shift appears. Screenshot. (Pre-S0 this produced nothing.)
- [ ] **Step 3 (a-neg):** Confirm guards: Intention with `aiScoringEnabled=false` → logs allow, no nudge; session OFF → no scoring.
- [ ] **Step 4 (b regression):** Start a normal calendar-block session; browse off-task + on-task. Behavior identical to pre-S0; nudge label shows the BLOCK's `title` (not the Intention `name`); on-task → no nudge; `ignoreProfile` still omits profile. Screenshot.
- [ ] **Step 5:** Record the blast-radius observation; confirm (b) shows no behavioral change.
- [ ] **Step 6:** No commit (verification). On failure return to the implicated task.

---

## Self-review (done)
- **Spec coverage:** S0 = spec §3 + slice S0; S1 = slice S1. S2–S5 deferred to follow-on plans (stated). ✓
- **Placeholders:** none — every code step has real Swift. The two "confirm field name / no redeclaration" steps are defensive grep checks with both branches specified, not gaps. ✓
- **Type consistency:** `Intention.name` (not `title`) used everywhere; `ScoringContext` fields identical across Task 6/7; `earnedMinutesForDisplay` signature identical across S1 tasks; mapper returns `block.ignoreProfile` (Task-6 Case-B expectation corrected to `true`). ✓

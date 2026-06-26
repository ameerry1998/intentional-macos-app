# Hourly Commitment Loop v2 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Fix the three dogfood critiques on the hourly-commitment wall — scope the "what's the next hour for?" picker to the current week (with empty state + dedupe + save-as-goal), add a 15/30/60 duration picker, and split the daily/hourly gates into independent on/off switches.

**Architecture:** `CommitChipsBuilder` regains current-week scoping (the clause Fix B deleted) plus dedupe/sort/cap — "archive" is *derived* from each goal's existing `weekOf`, no mutation/cron. The wall (`PlanlessGateOverlay`) gains an empty state, a freeform "save as goal" checkbox, and a duration row; the chosen duration threads through `startCommittedHour`. The 3-state `PlanningMode` is replaced by two independent persisted booleans (`PlanningGates`) with a one-shot migration and a pure composition rule (daily-first-when-unplanned, then hourly fills gaps).

**Tech Stack:** Swift / AppKit / SwiftUI (macOS app), standalone `swiftc` test harnesses (no XCTest), `dashboard.html` (WKWebView) for settings UI.

**Spec:** `docs/superpowers/specs/2026-06-26-hourly-commitment-loop-v2-design.md`

**Conventions for every task:**
- Build check: `xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5` → expect `BUILD SUCCEEDED`. SourceKit "cannot find type" noise is ignored (handoff §5).
- New `.swift` files require a `project.pbxproj` entry (collision-check any literal UUID first). This plan adds **no** new files — all changes are to existing files.
- Commit after each task. You are on `main` (single-branch per the handoff — do NOT create feature branches).
- Co-author trailer on every commit:
  ```
  Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>
  ```

---

## Task 1: CommitChipsBuilder — current-week scope + dedupe + blank-drop + sort + cap

**Files:**
- Modify: `Intentional/CommitChipsBuilder.swift`
- Test: `IntentionalTests/CommitChipsBuilderTests.swift`

- [ ] **Step 1: Rewrite the test for current-week behavior**

Replace the body of `IntentionalTests/CommitChipsBuilderTests.swift` from the `goal(...)` helper through the end of `main()` with this. (Keep lines 1–30 — the harness header, `assertEqual`, `test`.)

```swift
// Minimal Intention builder for tests.
func goal(_ name: String, week: String?, status: GoalStatus = .planned,
          deleted: Bool = false, created: Date = Date()) -> Intention {
    Intention(
        id: UUID(),
        name: name,
        createdAt: created,
        deletedAt: deleted ? Date() : nil,
        status: status,
        weekOf: week
    )
}

@main
struct CommitChipsBuilderTests {
    static func main() {
        let thisWeek = "2026-06-22"   // ISO Monday
        let lastWeek = "2026-06-15"
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        func at(_ secs: TimeInterval) -> Date { t0.addingTimeInterval(secs) }

        print("CommitChipsBuilder")

        test("scopes to the current ISO week; drops other weeks + unscheduled + done/dropped/deleted") {
            let intentions = [
                goal("Ship coach loop", week: thisWeek, created: at(0)),
                goal("Old goal", week: lastWeek, created: at(1)),
                goal("Unscheduled", week: nil, created: at(2)),
                goal("Finished", week: thisWeek, status: .done, created: at(3)),
                goal("Abandoned", week: thisWeek, status: .dropped, created: at(4)),
                goal("Tombstoned", week: thisWeek, deleted: true, created: at(5)),
                goal("In flight", week: thisWeek, status: .inProgress, created: at(6)),
                goal("Slipped last week", week: lastWeek, status: .slipped, created: at(7)),
            ]
            let chips = CommitChipsBuilder.chips(from: intentions, weekOf: thisWeek)
            // Only this-week, active goals. Sorted in_progress → planned, then createdAt.
            assertEqual(chips.map { $0.title }, ["In flight", "Ship coach loop"],
                        "current-week scope + status sort")
        }

        test("dedupes by normalized title within the week (keeps first)") {
            let intentions = [
                goal("Reading", week: thisWeek, created: at(0)),
                goal(" reading ", week: thisWeek, created: at(1)),   // dup (trim+lowercase)
                goal("READING", week: thisWeek, created: at(2)),     // dup
                goal("Writing", week: thisWeek, created: at(3)),
            ]
            let chips = CommitChipsBuilder.chips(from: intentions, weekOf: thisWeek)
            assertEqual(chips.map { $0.title }, ["Reading", "Writing"], "dedupe by normalized title")
        }

        test("drops blank-named goals") {
            let intentions = [
                goal("   ", week: thisWeek, created: at(0)),
                goal("Real goal", week: thisWeek, created: at(1)),
            ]
            let chips = CommitChipsBuilder.chips(from: intentions, weekOf: thisWeek)
            assertEqual(chips.map { $0.title }, ["Real goal"], "blank names dropped")
        }

        test("caps at 8 chips") {
            let many = (0..<20).map { goal("Goal \($0)", week: thisWeek, created: at(TimeInterval($0))) }
            let chips = CommitChipsBuilder.chips(from: many, weekOf: thisWeek)
            assertEqual(chips.count, 8, "cap at 8")
        }

        test("empty input → empty output") {
            assertEqual(CommitChipsBuilder.chips(from: [], weekOf: thisWeek).count, 0)
        }

        test("maps id + title faithfully") {
            let g = goal("Write spec", week: thisWeek)
            let chips = CommitChipsBuilder.chips(from: [g], weekOf: thisWeek)
            assertEqual(chips.count, 1)
            assertEqual(chips.first?.id, g.id)
            assertEqual(chips.first?.title, "Write spec")
        }

        print("\n\(passed) passed, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
```

- [ ] **Step 2: Run the test to verify it FAILS**

Run:
```bash
swiftc -o /tmp/commit-chips-tests \
  Intentional/Intention.swift \
  Intentional/CommitChipsBuilder.swift \
  IntentionalTests/CommitChipsBuilderTests.swift \
  && /tmp/commit-chips-tests
```
Expected: FAIL — the current builder ignores `weekOf` and does no dedupe/cap, so the first/second/fourth assertions fail.

- [ ] **Step 3: Rewrite `CommitChipsBuilder.swift` to the new behavior**

Replace the entire `enum CommitChipsBuilder { … }` (lines 20–34) with:

```swift
enum CommitChipsBuilder {
    /// Commit-an-hour chips, scoped to the CURRENT ISO week (D1/D2). A goal
    /// belongs to its week via `weekOf`; prior-week goals and unscheduled goals
    /// (weekOf == nil) are archived *by construction* and fall out here. Within the
    /// week we drop blanks, dedupe by normalized title, sort in_progress → planned
    /// → slipped (then createdAt), and cap at 8. `now` is unused (kept for the
    /// caller's signature stability).
    static func chips(from intentions: [Intention],
                      weekOf: String,
                      now: Date = Date()) -> [(id: UUID, title: String)] {
        let candidates = intentions.filter {
            $0.deletedAt == nil
                && $0.weekOf == weekOf
                && $0.status != .done
                && $0.status != .dropped
                && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let sorted = candidates.sorted { a, b in
            let ra = statusRank(a.status), rb = statusRank(b.status)
            if ra != rb { return ra < rb }
            return a.createdAt < b.createdAt
        }
        var seen = Set<String>()
        var deduped: [Intention] = []
        for g in sorted {
            let key = g.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if seen.insert(key).inserted { deduped.append(g) }
        }
        return deduped.prefix(8).map { (id: $0.id, title: $0.name) }
    }

    /// Active goals you're on surface first: in_progress, then planned, then slipped.
    private static func statusRank(_ s: GoalStatus) -> Int {
        switch s {
        case .inProgress: return 0
        case .planned: return 1
        case .slipped: return 2
        default: return 3   // .done/.dropped already filtered; defensive
        }
    }
}
```

Also update the file's top doc comment (lines 3–19) so it no longer says "FIX B: candidates are NOT scoped to the current ISO week" — replace that paragraph with a one-line note: `// Scoped to the current ISO week (D1/D2). See chips(...) for the full rule.`

- [ ] **Step 4: Run the test to verify it PASSES**

Run:
```bash
swiftc -o /tmp/commit-chips-tests \
  Intentional/Intention.swift \
  Intentional/CommitChipsBuilder.swift \
  IntentionalTests/CommitChipsBuilderTests.swift \
  && /tmp/commit-chips-tests
```
Expected: `6 passed, 0 failed`.

- [ ] **Step 5: Build the app**

Run: `xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5`
Expected: `BUILD SUCCEEDED`. (The caller already passes `mondayOfWeek(containing: nil)`, so no caller change is needed.)

- [ ] **Step 6: Commit**

```bash
git add Intentional/CommitChipsBuilder.swift IntentionalTests/CommitChipsBuilderTests.swift
git commit -m "fix(C2): scope commit picker to current week + dedupe/blank-drop/sort/cap

Reverts Fix B's removal of the weekOf clause; archive is derived from weekOf
(no mutation/cron). Dedupe by normalized title, drop blanks, sort in_progress
first, cap at 8. Standalone tests updated for current-week behavior.

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

## Task 2: `startCommittedHour` — duration param + save-as-goal (build-green via defaults)

**Files:**
- Modify: `Intentional/AppDelegate.swift:2501-2518` (`startCommittedHour`)

This task makes `startCommittedHour` accept a chosen duration and an opt-in "save the freeform objective as a current-week goal" flag. Both new params get **default values** so the existing call site in `FocusMonitor` keeps compiling — Task 3 updates that call site to pass real values.

- [ ] **Step 1: Replace `startCommittedHour` with the new signature + behavior**

Replace lines 2491–2518 (the doc comment + the whole `startCommittedHour` func) with:

```swift
    /// Group C — "commit to an hour". Starts a real FocusModeController focus
    /// session of `durationMinutes` (the session IS the commitment: it suppresses
    /// the wall via the isOn gate guard and earns allowance on .focus→.off).
    ///
    /// - Parameters:
    ///   - goalId: the picked Weekly Goal's intention id, or nil for "no goal".
    ///   - goalTitle: the picked goal's title (drives the pill label), or nil.
    ///   - durationMinutes: chosen session length (15 / 30 / 60). Defaults 60.
    ///   - saveAsGoal: when true AND this is a freeform commit (goalId == nil) with
    ///     a non-empty goalTitle, also create a current-week Weekly Goal so it
    ///     becomes a chip next time. Non-fatal on failure — the hour still starts.
    @MainActor
    func startCommittedHour(goalId: UUID?, goalTitle: String?,
                            durationMinutes: Int = 60, saveAsGoal: Bool = false) {
        let duration = TimeInterval(max(1, durationMinutes) * 60)
        let endAt = Date().addingTimeInterval(duration)
        focusModeController?.activate(
            intention: goalTitle,
            intentionId: goalId,
            source: .manual,
            scheduledEndAt: endAt
        )
        guard let periodId = focusModeController?.currentPeriod?.id else {
            postLog("⚠️ startCommittedHour: no period after activate — skipping expiry timers")
            return
        }
        armSessionExpiryTimers(periodId: periodId, endAt: endAt)
        postLog("⏱️ Committed \(durationMinutes)-min hour — goal=\(goalTitle ?? "none") ends \(endAt)")

        // D5: opt-in "save freeform as a goal for this week". Only for the freeform
        // path (no goal chip) with real text and the box ticked. Fire-and-forget.
        if saveAsGoal, goalId == nil,
           let title = goalTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !title.isEmpty {
            let monday = AppDelegate.mondayOfWeek(containing: nil)
            Task { [weak self] in
                do {
                    let payload = IntentionCreatePayload(
                        name: title,
                        description: nil,
                        colorHex: nil,
                        icon: nil,
                        macWebsites: [],
                        macBundleIds: [],
                        iosAppTokensB64: nil,
                        iosCategoryTokensB64: nil,
                        outcome: nil,
                        weeklyTargetHours: nil,
                        intentText: title,
                        monthlyGoalId: nil,
                        weekOf: monday
                    )
                    _ = try await IntentionStore.shared.create(payload)
                    await MainActor.run { self?.postLog("✅ Saved freeform objective as this-week goal: \(title)") }
                } catch {
                    await MainActor.run { self?.postLog("⚠️ Save-as-goal failed (hour still running): \(error)") }
                }
            }
        }
    }
```

Note: `IntentionCreatePayload`'s memberwise init requires every non-defaulted field; the call above lists them all (status `.planned`, `aiScoringEnabled true`, allow-lists `[]` come from the struct defaults). Confirm against `Intentional/Intention.swift` `struct IntentionCreatePayload` if the compiler complains about argument order.

- [ ] **Step 2: Build the app**

Run: `xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5`
Expected: `BUILD SUCCEEDED`. The existing `startCommittedHour(goalId:goalTitle:)` call in `FocusMonitor.swift:3429` still compiles because the new params default.

- [ ] **Step 3: Commit**

```bash
git add Intentional/AppDelegate.swift
git commit -m "feat(C3): startCommittedHour accepts durationMinutes + saveAsGoal (defaulted)

Duration drives the session end-time math; saveAsGoal creates a current-week
Weekly Goal from a ticked freeform commit (fire-and-forget, non-fatal). Defaults
keep the existing call site green until the wall wiring lands.

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

## Task 3: Wall UI — empty state, freeform "save as goal" checkbox, duration row, unified `onCommit`

**Files:**
- Modify: `Intentional/PlanlessGateOverlay.swift`
- Modify: `Intentional/FocusMonitor.swift:3426-3430` (the `onCommit` closure)

This is the atomic UI + plumbing task. The `onCommit` closure type changes, so the overlay and its single caller (`FocusMonitor.showPlanlessGate`) update together.

- [ ] **Step 1: Change the `onCommit` type on the controller**

In `PlanlessGateOverlay.swift`, replace line 50–51:
```swift
    /// Commit fired: (pickedGoalId, pickedGoalTitle). Both nil = "no goal".
    var onCommit: ((_ goalId: UUID?, _ goalTitle: String?) -> Void)?
```
with:
```swift
    /// Commit fired: (goalId, goalTitle, durationMinutes, saveAsGoal). goalId nil =
    /// "no goal" (freeform path). saveAsGoal only meaningful on the freeform path.
    var onCommit: ((_ goalId: UUID?, _ goalTitle: String?,
                    _ durationMinutes: Int, _ saveAsGoal: Bool) -> Void)?
```

- [ ] **Step 2: Update the view-model relay + the view-model `onCommit` type**

In `show()` (line 71), replace:
```swift
        viewModel.onCommit = { [weak self] id, title in self?.onCommit?(id, title) }
```
with:
```swift
        viewModel.onCommit = { [weak self] id, title, mins, save in
            self?.onCommit?(id, title, mins, save)
        }
```
In the view model (line 138), replace:
```swift
    var onCommit: ((_ goalId: UUID?, _ goalTitle: String?) -> Void)?
```
with:
```swift
    var onCommit: ((_ goalId: UUID?, _ goalTitle: String?,
                    _ durationMinutes: Int, _ saveAsGoal: Bool) -> Void)?
```

- [ ] **Step 3: Add view state for duration + save-as-goal**

In `struct PlanlessGateView` after line 152 (`@State private var typedObjective: String = ""`), add:
```swift
    @State private var saveAsGoal: Bool = false
    @State private var durationMinutes: Int =
        UserDefaults.standard.integer(forKey: "committedHourDurationMinutes") == 0
            ? 60
            : UserDefaults.standard.integer(forKey: "committedHourDurationMinutes")
    private let durationOptions = [15, 30, 60]
```

- [ ] **Step 4: Rewrite `commitContent` (chip row → empty state, freeform checkbox, duration row, dynamic copy, unified commit)**

Replace the chip-row + freeform + Start + duration-text block. Specifically, replace lines 291–349 (from the `// Chip row:` comment through the `Text("60 minutes. …")` block) with:

```swift
            // Chip row OR empty state. When this week has no goals (D4) we drop the
            // chip row entirely and make the freeform field the primary path.
            if viewModel.commitChips.isEmpty {
                Text("No goals set for this week — just tell me what you're working on.")
                    .font(.system(size: 14))
                    .foregroundColor(textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
                    .padding(.bottom, 16)
            } else {
                FlowChips(
                    titles: ["No goal"] + viewModel.commitChips.map { $0.title },
                    selectedIndex: chipSelectionBinding,
                    accent: accentStart
                )
                .padding(.bottom, 18)
            }

            // Freeform objective: when no goal chip is selected, the text becomes the
            // session intention (period.intention) so AI scoring runs against it.
            TextField("What are you working on?", text: $typedObjective)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .foregroundColor(textPrimary)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(Color.white.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(textSecondary.opacity(0.25), lineWidth: 1)
                )
                .cornerRadius(10)
                .frame(maxWidth: 320)
                .padding(.bottom, 12)

            // D5: opt-in "save as a goal for this week". Only relevant on the freeform
            // path (no chip selected); hidden when a goal chip is chosen.
            if viewModel.selectedChipIndex == nil {
                Toggle(isOn: $saveAsGoal) {
                    Text("Save as a goal for this week")
                        .font(.system(size: 13))
                        .foregroundColor(textSecondary)
                }
                .toggleStyle(.checkbox)
                .frame(maxWidth: 320, alignment: .leading)
                .padding(.bottom, 16)
            }

            // D7: duration picker (15 / 30 / 60). Remembered across sessions.
            HStack(spacing: 10) {
                ForEach(durationOptions, id: \.self) { mins in
                    Button(action: { durationMinutes = mins }) {
                        Text("\(mins) min")
                            .font(.system(size: 13, weight: durationMinutes == mins ? .semibold : .medium))
                            .foregroundColor(durationMinutes == mins ? .white : textSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(
                                Group {
                                    if durationMinutes == mins {
                                        LinearGradient(colors: [accentStart, accentStart.opacity(0.85)],
                                                       startPoint: .leading, endPoint: .trailing)
                                    } else {
                                        Color.white.opacity(0.06)
                                    }
                                }
                            )
                            .cornerRadius(20)
                            .overlay(
                                RoundedRectangle(cornerRadius: 20)
                                    .stroke(durationMinutes == mins ? Color.clear : Color.white.opacity(0.14), lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: 320)
            .padding(.bottom, 18)

            Button(action: {
                UserDefaults.standard.set(durationMinutes, forKey: "committedHourDurationMinutes")
                if let idx = viewModel.selectedChipIndex {
                    let chip = viewModel.commitChips[idx]
                    viewModel.onCommit?(chip.id, chip.title, durationMinutes, false)
                } else {
                    let t = typedObjective.trimmingCharacters(in: .whitespacesAndNewlines)
                    viewModel.onCommit?(nil, t.isEmpty ? nil : t, durationMinutes, saveAsGoal)
                }
            }) {
                Text(startLabel)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(
                        LinearGradient(colors: [accentStart, accentEnd],
                                       startPoint: .leading, endPoint: .trailing)
                    )
                    .cornerRadius(12)
            }
            .buttonStyle(.plain)
            .frame(maxWidth: 320)

            Text("\(durationMinutes) minutes. Your browsers unlock for this goal until it's up.")
                .font(.system(size: 12))
                .foregroundColor(textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
                .padding(.top, 14)
```

This deletes the old standalone `Button(action: {…}) { Text(startLabel) … }` block (old lines 319–342) and the old `Text("60 minutes. …")` (old lines 344–349) — they are reproduced (updated) above, so make sure not to leave duplicates. The "I'll plan later" reprieve block (old lines 351–374) stays unchanged, immediately after.

- [ ] **Step 5: Update the `FocusMonitor.showPlanlessGate` commit closure**

In `Intentional/FocusMonitor.swift`, replace lines 3426–3430:
```swift
                overlay.onCommit = { [weak self] goalId, goalTitle in
                    overlay.dismiss()
                    self?.planlessGateOverlay = nil
                    self?.appDelegate?.startCommittedHour(goalId: goalId, goalTitle: goalTitle)
                }
```
with:
```swift
                overlay.onCommit = { [weak self] goalId, goalTitle, durationMinutes, saveAsGoal in
                    overlay.dismiss()
                    self?.planlessGateOverlay = nil
                    self?.appDelegate?.startCommittedHour(
                        goalId: goalId, goalTitle: goalTitle,
                        durationMinutes: durationMinutes, saveAsGoal: saveAsGoal)
                }
```

- [ ] **Step 6: Build the app**

Run: `xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5`
Expected: `BUILD SUCCEEDED`.

- [ ] **Step 7: Commit**

```bash
git add Intentional/PlanlessGateOverlay.swift Intentional/FocusMonitor.swift
git commit -m "feat(C2+C3): wall empty state, save-as-goal checkbox, 15/30/60 duration picker

Empty week shows a one-line empty state with freeform as the primary path; a
ticked freeform commit can save a current-week goal. Duration picker (remembered)
threads through the unified onCommit → startCommittedHour. Dynamic duration copy.

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

## Task 4: `PlanningGates` — two independent booleans + migration + composition rule (TDD)

**Files:**
- Modify: `Intentional/PlanningMode.swift` (append `PlanningGates` + `PlanlessGateComposition`; keep `PlanLaterReprieve` and `PlanlessGateLogic`)
- Test: `IntentionalTests/PlanningGatesTests.swift` (new test file — compiled standalone, **not** added to the Xcode target, so no `project.pbxproj` change)

- [ ] **Step 1: Write the failing test**

Create `IntentionalTests/PlanningGatesTests.swift`:

```swift
// IntentionalTests/PlanningGatesTests.swift
//
// Standalone test for PlanningGates (two-bool daily/hourly model + migration)
// and PlanlessGateComposition (which wall fires). Compiled via:
//
//   swiftc -o /tmp/planning-gates-tests \
//     Intentional/PlanningMode.swift \
//     IntentionalTests/PlanningGatesTests.swift \
//     && /tmp/planning-gates-tests
import Foundation

var passed = 0, failed = 0
func eq<T: Equatable>(_ a: T, _ b: T, _ m: String = "", line: Int = #line) {
    if a == b { passed += 1 } else { failed += 1; print("  FAIL (line \(line)): expected \(b), got \(a). \(m)") }
}
func test(_ n: String, _ b: () -> Void) { print("  ▸ \(n)"); b() }

func freshDefaults(_ name: String) -> UserDefaults {
    let d = UserDefaults(suiteName: name)!
    d.removePersistentDomain(forName: name)
    return d
}

@main
struct PlanningGatesTests {
    static func main() {
        print("PlanningGates — migration")

        test("legacy planningMode=off → (false,false)") {
            let d = freshDefaults("pg.off"); d.set("off", forKey: "planningMode")
            eq(PlanningGates.dailyEnabled(defaults: d), false)
            eq(PlanningGates.hourlyEnabled(defaults: d), false)
        }
        test("legacy planningMode=planAhead → daily only") {
            let d = freshDefaults("pg.ahead"); d.set("planAhead", forKey: "planningMode")
            eq(PlanningGates.dailyEnabled(defaults: d), true)
            eq(PlanningGates.hourlyEnabled(defaults: d), false)
        }
        test("legacy planningMode=planOnTheFly → hourly only") {
            let d = freshDefaults("pg.fly"); d.set("planOnTheFly", forKey: "planningMode")
            eq(PlanningGates.dailyEnabled(defaults: d), false)
            eq(PlanningGates.hourlyEnabled(defaults: d), true)
        }
        test("no planningMode, no legacy bool → default posture hourly only") {
            let d = freshDefaults("pg.default")
            eq(PlanningGates.dailyEnabled(defaults: d), false)
            eq(PlanningGates.hourlyEnabled(defaults: d), true)
        }
        test("no planningMode, legacy bool=false → both off") {
            let d = freshDefaults("pg.legacyfalse"); d.set(false, forKey: "forceMorningPlanningEnabled")
            eq(PlanningGates.dailyEnabled(defaults: d), false)
            eq(PlanningGates.hourlyEnabled(defaults: d), false)
        }
        test("setters persist + survive re-read (migration runs once)") {
            let d = freshDefaults("pg.set"); d.set("off", forKey: "planningMode")
            PlanningGates.setDaily(true, defaults: d)
            PlanningGates.setHourly(true, defaults: d)
            eq(PlanningGates.dailyEnabled(defaults: d), true)
            eq(PlanningGates.hourlyEnabled(defaults: d), true, "migration must not re-seed over user edits")
        }

        print("PlanningGates — loosening")
        test("disabling an enabled gate is loosening; enabling is not") {
            eq(PlanningGates.isLoosening(oldDaily: true, oldHourly: true, newDaily: false, newHourly: true), true)
            eq(PlanningGates.isLoosening(oldDaily: false, oldHourly: true, newDaily: true, newHourly: true), false)
            eq(PlanningGates.isLoosening(oldDaily: true, oldHourly: true, newDaily: true, newHourly: false), true)
        }

        print("PlanlessGateComposition — precedence")
        test("daily wins while unplanned; hourly fills once planned; both-off = none") {
            eq(PlanlessGateComposition.decide(dailyEnabled: true, hourlyEnabled: true,
                                              dailyPlanUnsatisfied: true, hourlyGuardsPass: true), .daily)
            eq(PlanlessGateComposition.decide(dailyEnabled: true, hourlyEnabled: true,
                                              dailyPlanUnsatisfied: false, hourlyGuardsPass: true), .hourly)
            eq(PlanlessGateComposition.decide(dailyEnabled: false, hourlyEnabled: true,
                                              dailyPlanUnsatisfied: true, hourlyGuardsPass: true), .hourly)
            eq(PlanlessGateComposition.decide(dailyEnabled: true, hourlyEnabled: false,
                                              dailyPlanUnsatisfied: false, hourlyGuardsPass: true), .none)
            eq(PlanlessGateComposition.decide(dailyEnabled: false, hourlyEnabled: false,
                                              dailyPlanUnsatisfied: true, hourlyGuardsPass: true), .none)
        }

        print("\n\(passed) passed, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
```

- [ ] **Step 2: Run the test to verify it FAILS**

Run:
```bash
swiftc -o /tmp/planning-gates-tests \
  Intentional/PlanningMode.swift \
  IntentionalTests/PlanningGatesTests.swift \
  && /tmp/planning-gates-tests
```
Expected: FAIL to compile — `PlanningGates` / `PlanlessGateComposition` don't exist yet.

- [ ] **Step 3: Append `PlanningGates` + `PlanlessGateComposition` to `PlanningMode.swift`**

Add at the end of `Intentional/PlanningMode.swift`:

```swift
// MARK: - PlanningGates (two independent daily/hourly switches)

/// Replaces the mutually-exclusive `PlanningMode` with two independent booleans:
/// the daily "plan your day" gate and the hourly "commit an hour" wall. One-shot
/// migration seeds them from the legacy `planningMode` / `forceMorningPlanningEnabled`
/// the first time, then the booleans own the state. We do NOT register UserDefaults
/// defaults for the bools (a registered default would defeat the legacy mapping).
enum PlanningGates {
    private static let dailyKey = "dailyGateEnabled"
    private static let hourlyKey = "hourlyGateEnabled"
    private static let migratedKey = "planningGatesMigratedV1"
    private static let legacyModeKey = "planningMode"
    private static let legacyBoolKey = "forceMorningPlanningEnabled"

    /// Pure legacy→(daily,hourly) mapping. Exposed for the standalone test.
    static func seedFromLegacy(defaults: UserDefaults) -> (daily: Bool, hourly: Bool) {
        if let raw = defaults.string(forKey: legacyModeKey) {
            switch raw {
            case "off": return (false, false)
            case "planAhead": return (true, false)
            case "planOnTheFly": return (false, true)
            default: break
            }
        }
        // No explicit mode yet → honor the legacy Bool, default posture = hourly.
        if defaults.object(forKey: legacyBoolKey) == nil { return (false, true) }
        return defaults.bool(forKey: legacyBoolKey) ? (false, true) : (false, false)
    }

    static func migrateIfNeeded(defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: migratedKey) else { return }
        let seed = seedFromLegacy(defaults: defaults)
        defaults.set(seed.daily, forKey: dailyKey)
        defaults.set(seed.hourly, forKey: hourlyKey)
        defaults.set(true, forKey: migratedKey)
    }

    static var dailyEnabled: Bool { dailyEnabled(defaults: .standard) }
    static func dailyEnabled(defaults: UserDefaults) -> Bool {
        migrateIfNeeded(defaults: defaults); return defaults.bool(forKey: dailyKey)
    }
    static var hourlyEnabled: Bool { hourlyEnabled(defaults: .standard) }
    static func hourlyEnabled(defaults: UserDefaults) -> Bool {
        migrateIfNeeded(defaults: defaults); return defaults.bool(forKey: hourlyKey)
    }

    static func setDaily(_ on: Bool, defaults: UserDefaults = .standard) {
        migrateIfNeeded(defaults: defaults); defaults.set(on, forKey: dailyKey)
    }
    static func setHourly(_ on: Bool, defaults: UserDefaults = .standard) {
        migrateIfNeeded(defaults: defaults); defaults.set(on, forKey: hourlyKey)
    }

    /// Strict-Mode loosening = disabling a gate that was on. Tightening is free.
    static func isLoosening(oldDaily: Bool, oldHourly: Bool,
                            newDaily: Bool, newHourly: Bool) -> Bool {
        (oldDaily && !newDaily) || (oldHourly && !newHourly)
    }
}

// MARK: - PlanlessGateComposition (which wall fires when both gates are on)

/// Pure precedence: the daily gate governs while the day is unplanned (the
/// once/day "plan your day" moment); once the day is planned (or daily is off),
/// the hourly wall fills uncommitted active hours. Both off → no gate.
enum PlanlessGateComposition {
    enum Decision: Equatable { case none, daily, hourly }
    static func decide(dailyEnabled: Bool, hourlyEnabled: Bool,
                       dailyPlanUnsatisfied: Bool, hourlyGuardsPass: Bool) -> Decision {
        if dailyEnabled && dailyPlanUnsatisfied { return .daily }
        if hourlyEnabled && hourlyGuardsPass { return .hourly }
        return .none
    }
}
```

- [ ] **Step 4: Run the test to verify it PASSES**

Run:
```bash
swiftc -o /tmp/planning-gates-tests \
  Intentional/PlanningMode.swift \
  IntentionalTests/PlanningGatesTests.swift \
  && /tmp/planning-gates-tests
```
Expected: all tests pass (`… passed, 0 failed`).

- [ ] **Step 5: Build the app**

Run: `xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5`
Expected: `BUILD SUCCEEDED` (additive — nothing consumes `PlanningGates` yet).

- [ ] **Step 6: Commit**

```bash
git add Intentional/PlanningMode.swift IntentionalTests/PlanningGatesTests.swift
git commit -m "feat(C1): PlanningGates two-bool model + migration + composition rule (TDD)

Two independent daily/hourly booleans seeded once from legacy planningMode /
forceMorningPlanningEnabled. Pure composition (daily-first-when-unplanned, hourly
fills) + loosening rule for Strict Mode. Standalone tests cover all cases.

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

## Task 5: FocusMonitor — consume `PlanningGates` + composition; route which wall shows

**Files:**
- Modify: `Intentional/FocusMonitor.swift` (`morningGateEnabled`, `morningPlanUnsatisfied`, `checkPlanlessEscalation`, `showPlanlessGate`)

Goal: the gate decision flows through `PlanlessGateComposition` so both gates can run independently, the right wall (`legacyContent` vs `commitContent`) shows, and the once/day-vs-continuous trigger follows the decision.

- [ ] **Step 1: Add a single decision helper + update `morningGateEnabled`**

Replace `morningGateEnabled()` (lines 564–571) with:

```swift
    private func morningGateEnabled() -> Bool {
        // Two independent switches (C1): the gate is engaged if EITHER is on.
        return PlanningGates.dailyEnabled || PlanningGates.hourlyEnabled
    }

    /// The single source of truth for which wall (if any) should show right now.
    /// Daily governs while the day is unplanned; hourly fills once planned.
    private func currentGateDecision() -> PlanlessGateComposition.Decision {
        // Daily: 0.70 day-coverage unsatisfied?
        let dailyUnsatisfied: Bool = {
            let blocks = scheduleManager?.todaySchedule?.blocks ?? []
            let (wake, bed) = wakeBedtimeMinutes()
            return !ScheduleManager.hasSubstantivePlan(
                blocks: blocks, wakeMinutes: wake, bedtimeMinutes: bed,
                threshold: Self.morningPlanCoverageThreshold)
        }()
        // Hourly: same guards as the Plan-on-the-Fly pure decision.
        let withinWakeWindow: Bool
        if UserDefaults.standard.bool(forKey: "morningGateTestForce") {
            withinWakeWindow = true
        } else {
            let now = ScheduleManager.currentMinuteOfDay()
            let (wake, bed) = wakeBedtimeMinutes()
            withinWakeWindow = (now >= wake && now < bed)
        }
        let hourlyGuardsPass = PlanlessGateLogic.planOnTheFlyWallShouldFire(
            mode: .planOnTheFly,   // mode gate is satisfied by PlanningGates.hourlyEnabled below
            isOn: appDelegate?.focusModeController?.isOn ?? false,
            hasCurrentBlock: scheduleManager?.currentBlock != nil,
            isBedtime: appDelegate?.focusModeController?.state == .bedtime,
            withinWakeWindow: withinWakeWindow,
            reprieveActive: appDelegate?.planLaterReprieve.reprieveActive(now: Date()) ?? false)
        return PlanlessGateComposition.decide(
            dailyEnabled: PlanningGates.dailyEnabled,
            hourlyEnabled: PlanningGates.hourlyEnabled,
            dailyPlanUnsatisfied: dailyUnsatisfied,
            hourlyGuardsPass: hourlyGuardsPass)
    }
```

- [ ] **Step 2: Route `morningPlanUnsatisfied` + `morningGateEngaged` through the decision**

Replace `morningPlanUnsatisfied()` (lines 580–616) with:
```swift
    private func morningPlanUnsatisfied() -> Bool {
        return currentGateDecision() != .none
    }
```
`morningGateEngaged()` (lines 624–635) keeps its outer guards but its final line already calls `morningPlanUnsatisfied()`. Leave the body as-is EXCEPT: its guards `currentBlock == nil`, `isOn != true`, `state != .bedtime`, and the wake-window check are now ALSO encoded inside `currentGateDecision()` (for the hourly branch). That's fine — the outer guards short-circuit cheaply; the decision is the precise arbiter. No change needed to `morningGateEngaged()` beyond what's there.

- [ ] **Step 3: Make `checkPlanlessEscalation` branch on the decision (once/day for daily, continuous for hourly)**

Replace `checkPlanlessEscalation()` (lines 3368–3383) with:
```swift
    private func checkPlanlessEscalation() {
        guard morningGateEngaged() else { return }
        guard systemIdleSeconds() < 60 else { return }

        switch currentGateDecision() {
        case .hourly:
            // Gap-filler — no once/day stamp; re-arm every gap. isShowing de-dups.
            showPlanlessGate()
        case .daily:
            // Plan-your-day takeover — at most once per local day.
            if morningGateShownDate != morningTodayStr() {
                morningGateShownDate = morningTodayStr()
                showPlanlessGate()
            }
        case .none:
            break
        }
    }
```

- [ ] **Step 4: Make `showPlanlessGate` pick the wall by the decision (not by `PlanningMode`)**

In `showPlanlessGate()` replace the branch condition at line 3410:
```swift
        if PlanningMode.current() == .planOnTheFly {
```
with:
```swift
        if currentGateDecision() == .hourly {
```
Everything inside that `if` (the commit-mode overlay) is unchanged. The fall-through legacy (`planAhead`) path below it is the `.daily` wall — unchanged.

- [ ] **Step 5: Grep for any remaining gate-driving `PlanningMode` references**

Run: `grep -n "PlanningMode" Intentional/FocusMonitor.swift`
Expected: no remaining references that DRIVE the gate. (`PlanlessGateLogic` / `PlanLaterReprieve` are separate types and stay.) If any `PlanningMode.current()` remains in FocusMonitor, replace it with the `PlanningGates` / `currentGateDecision()` equivalent.

- [ ] **Step 6: Build the app**

Run: `xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5`
Expected: `BUILD SUCCEEDED`.

- [ ] **Step 7: Commit**

```bash
git add Intentional/FocusMonitor.swift
git commit -m "feat(C1): FocusMonitor routes daily/hourly walls via PlanningGates composition

morningGateEnabled = daily||hourly; a single currentGateDecision() arbitrates
daily-first-when-unplanned then hourly fills. Trigger keeps once/day for daily,
continuous for hourly. Wall choice (legacy vs commit) follows the decision.

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

## Task 6: Dashboard settings — two switches + bridge messages + Strict-Mode loosening gate

**Files:**
- Modify: `Intentional/dashboard.html` (Settings: replace the 3-way planning-mode control with two switches; settings payload; JS strict gate)
- Modify: `Intentional/MainWindow.swift` (bridge handlers + real-store Strict loosening gate)
- Modify: `Intentional/AppDelegate.swift` (settings payload pushed to the dashboard — wherever `planning_mode` is currently emitted)

> This is the largest slice and touches a huge file (`dashboard.html`) and Strict Mode (load-bearing). Read the relevant sections FIRST; do not blind-edit.

- [ ] **Step 1: Locate the current planning-mode UI + bridge + payload**

Run:
```bash
grep -n "planningMode\|planning_mode\|PlanningMode\|SET_PLANNING\|forceMorningPlanning" \
  Intentional/dashboard.html Intentional/MainWindow.swift Intentional/AppDelegate.swift
```
Record: (a) the Settings DOM control + its change handler in `dashboard.html`; (b) the bridge message name(s) it posts; (c) where `MainWindow.swift` handles that message and writes `PlanningMode.set(...)`; (d) where the settings payload that the dashboard reads is built (the `planning_mode` field).

- [ ] **Step 2: Define the bridge contract (implement exactly this)**

- New inbound messages (dashboard → Mac), handled in `MainWindow.swift`:
  - `SET_DAILY_GATE` `{ enabled: Bool }`
  - `SET_HOURLY_GATE` `{ enabled: Bool }`
- Each handler, under Strict Mode, must REJECT a loosening change (disabling a gate that is currently on) using the real daemon strict flag — mirror the existing block-rules / planning-mode Strict gate already in `MainWindow.swift` (search `blockRulesLockEngaged` / the existing planning-mode strict check found in Step 1). On reject: do not write; push the unchanged state back + a toast. On accept: call `PlanningGates.setDaily(_:)` / `setHourly(_:)`.
- Outbound settings payload (Mac → dashboard) gains `daily_gate_enabled` / `hourly_gate_enabled` (Bool), read from `PlanningGates.dailyEnabled` / `.hourlyEnabled`. Keep emitting `planning_mode` for one release as a derived alias (`hourly ? "planOnTheFly" : (daily ? "planAhead" : "off")`) only if Step 1 found a reader that still needs it; otherwise drop it.

- [ ] **Step 3: Implement the `MainWindow.swift` handlers**

Add (near the other bridge `case` handlers found in Step 1), adapting the Strict-gate call to the exact symbol Step 1 surfaced:

```swift
        case "SET_DAILY_GATE":
            let enabled = (body["enabled"] as? Bool) ?? false
            applyPlanningGateChange(daily: enabled, hourly: PlanningGates.hourlyEnabled)
        case "SET_HOURLY_GATE":
            let enabled = (body["enabled"] as? Bool) ?? false
            applyPlanningGateChange(daily: PlanningGates.dailyEnabled, hourly: enabled)
```
and a helper (place it near the other settings helpers in `MainWindow.swift`):
```swift
    /// Applies a daily/hourly gate change, blocked under Strict Mode when the change
    /// is a loosening (disabling a gate that was on). Mirrors the block-rules gate.
    private func applyPlanningGateChange(daily: Bool, hourly: Bool) {
        let oldDaily = PlanningGates.dailyEnabled
        let oldHourly = PlanningGates.hourlyEnabled
        let loosening = PlanningGates.isLoosening(
            oldDaily: oldDaily, oldHourly: oldHourly, newDaily: daily, newHourly: hourly)
        // Replace `isStrictModeEngaged()` with the exact real-store strict check used
        // by the existing block-rules gate (found in Step 1 — the daemon flag, NOT
        // the JS mirror).
        if loosening, isStrictModeEngaged() {
            pushPlanningGatesToDashboard()   // re-assert unchanged state
            postToDashboard(js: "showToast('Strict Mode is on — ask your partner to ease a planning gate.')")
            return
        }
        PlanningGates.setDaily(daily)
        PlanningGates.setHourly(hourly)
        pushPlanningGatesToDashboard()
    }

    /// Pushes the current gate booleans to the dashboard settings UI.
    private func pushPlanningGatesToDashboard() {
        let d = PlanningGates.dailyEnabled, h = PlanningGates.hourlyEnabled
        postToDashboard(js: "window.applyPlanningGates && window.applyPlanningGates(\(d), \(h))")
    }
```
> `isStrictModeEngaged()`, `postToDashboard(js:)`, and `showToast` are PLACEHOLDERS for the real symbols Step 1 surfaces. Use the actual ones (e.g. the daemon strict flag accessor and the existing `evaluateJavaScript` wrapper). Do not invent a JS bridge that doesn't already exist.

- [ ] **Step 4: Implement the dashboard UI (two switches)**

In `dashboard.html` Settings, replace the 3-way planning-mode control (located in Step 1) with two toggle switches following the existing toggle markup/CSS in that file:
- "Plan my day" (daily) → on change posts `SET_DAILY_GATE` `{enabled}`.
- "Commit by the hour" (hourly) → on change posts `SET_HOURLY_GATE` `{enabled}`.

Add a receiver the Mac calls to reflect state:
```javascript
window.applyPlanningGates = function (daily, hourly) {
  var d = document.getElementById('daily-gate-toggle');
  var h = document.getElementById('hourly-gate-toggle');
  if (d) d.checked = !!daily;
  if (h) h.checked = !!hourly;
};
```
Wire the settings-load path (where `planning_mode` was previously read) to call `window.applyPlanningGates(payload.daily_gate_enabled, payload.hourly_gate_enabled)`. Use the existing message-post helper (`window.webkit.messageHandlers…`) — do NOT use `prompt()/alert()/confirm()` (WKWebView drops them; use the existing toast + `.ns-modal-overlay` patterns).

- [ ] **Step 5: Update the outbound settings payload**

Where `AppDelegate.swift` (or `MainWindow.swift`, per Step 1) builds the settings dict the dashboard reads, add:
```swift
"daily_gate_enabled": PlanningGates.dailyEnabled,
"hourly_gate_enabled": PlanningGates.hourlyEnabled,
```
and remove the `planning_mode` field unless Step 1 found a still-live reader (then keep the derived alias for one release).

- [ ] **Step 6: Build the app**

Run: `xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5`
Expected: `BUILD SUCCEEDED`.

- [ ] **Step 7: Commit**

```bash
git add Intentional/dashboard.html Intentional/MainWindow.swift Intentional/AppDelegate.swift
git commit -m "feat(C1): dashboard two planning switches + bridge + Strict-Mode loosening gate

Replaces the 3-way planning-mode control with independent daily/hourly switches.
SET_DAILY_GATE / SET_HOURLY_GATE write PlanningGates; loosening is blocked under
Strict Mode via the real daemon flag. Settings payload carries both booleans.

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

## Task 7: Docs + final clean build

**Files:**
- Modify: `docs/features/hourly-commitment-loop.md`

- [ ] **Step 1: Update the feature doc**

In `docs/features/hourly-commitment-loop.md`: (a) bump `last_verified` to `2026-06-26`; (b) ensure `files:` lists `Intentional/PlanningMode.swift`, `Intentional/CommitChipsBuilder.swift`, `Intentional/PlanlessGateOverlay.swift`, `Intentional/FocusMonitor.swift`, `Intentional/AppDelegate.swift`; (c) add three short sections: **Current-week picker** (scope/dedupe/cap, empty state, save-as-goal), **Duration picker** (15/30/60, remembered), **Independent gates** (two switches, composition precedence, migration, Strict loosening). If actively iterating, set `status: wip`.

- [ ] **Step 2: Run the docs linter**

Run: `scripts/check-docs.sh`
Expected: no errors for `hourly-commitment-loop.md` (all `files:` paths resolve).

- [ ] **Step 3: Re-run both standalone test harnesses + a clean build**

Run:
```bash
swiftc -o /tmp/commit-chips-tests Intentional/Intention.swift Intentional/CommitChipsBuilder.swift IntentionalTests/CommitChipsBuilderTests.swift && /tmp/commit-chips-tests
swiftc -o /tmp/planning-gates-tests Intentional/PlanningMode.swift IntentionalTests/PlanningGatesTests.swift && /tmp/planning-gates-tests
xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5
```
Expected: both harnesses `0 failed`; `BUILD SUCCEEDED`.

- [ ] **Step 4: Commit**

```bash
git add docs/features/hourly-commitment-loop.md
git commit -m "docs: hourly commitment loop v2 — current-week picker, duration picker, gates

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

## Task 8: Live dev-build verification (manual — VM only, never the host desktop)

**Sub-skill:** use `verifier-intentional-gui`. Run the dev build via `./scripts/dev-launch.sh`. Set/clear test overrides per handoff §5 (`defaults write com.arayan.intentional dailyGateEnabled/hourlyGateEnabled`, `morningGateTestForce`); **remove all overrides when done.**

- [ ] **Step 1: Critique 2 — empty week.** No goals tagged to this week → wall shows the empty-state line; freeform commit starts a session (screenshot).
- [ ] **Step 2: Critique 2 — populated week.** Tag ≥2 goals to this week (incl. a duplicate + a blank + a prior-week goal) → only this week's, deduped, blank dropped, prior-week absent, capped/sorted (screenshot). Commit a chip.
- [ ] **Step 3: Critique 2 — save-as-goal.** Empty week, type an objective, tick "Save as a goal for this week", commit → re-open the wall and confirm it now appears as a chip (screenshot).
- [ ] **Step 4: Critique 3 — duration.** Pick 15/30/60 → pill counts down the chosen length; the choice is remembered next open; "Keep going +30" appears near the end and extends (screenshot of each).
- [ ] **Step 5: Critique 1 — toggles.** In Settings, exercise daily-only / hourly-only / both / neither. Confirm: daily-only fires the plan-your-day wall and its buttons CLICK (the §4 clickability check — capture before/after); hourly-only fires the commit wall; both → daily first while unplanned, hourly after; neither → no wall. Under Strict Mode, disabling a gate is blocked with the partner toast (screenshot).
- [ ] **Step 6: §4 root-cause (only if needed).** If a daily-gate button is genuinely dead in the DEV build, STOP and root-cause per the debugging protocol (evidence → mechanism → invariant) before any fix. If it clicks fine, record that the original report was the stale production install — no code change.
- [ ] **Step 7:** Write findings to `docs/` (a dated HTML report or appended notes), and remove every test override.

---

## Self-review (against the spec)

- **Spec §1 (Critique 2):** Task 1 (scope/dedupe/blank/sort/cap), Task 3 (empty state, save-as-goal), Task 2 (save-as-goal create). ✅
- **Spec §2 (Critique 3):** Task 2 (duration plumbing), Task 3 (duration row, dynamic copy, remembered). ✅
- **Spec §3 (Critique 1):** Task 4 (two-bool model + migration + composition + loosening), Task 5 (FocusMonitor composition), Task 6 (dashboard + bridge + Strict gate). ✅
- **Spec §4 (clickability verify-first):** Task 8 Steps 5–6. ✅
- **Type consistency:** `onCommit` is `(UUID?, String?, Int, Bool)` in Task 3 (controller + view model + caller) and consumed by `startCommittedHour(goalId:goalTitle:durationMinutes:saveAsGoal:)` from Task 2. `PlanningGates`/`PlanlessGateComposition` names match between Task 4 (defined), Task 5 (consumed), Task 6 (consumed). `GoalStatus.inProgress` matches `Intention.swift:27`. ✅
- **Placeholders:** the only intentional placeholders are in Task 6 (`isStrictModeEngaged()`, `postToDashboard(js:)`) — explicitly flagged to be replaced with the real symbols Step 1 surfaces, because `dashboard.html`/`MainWindow.swift` are too large to reproduce blind and the executing agent reads them first.

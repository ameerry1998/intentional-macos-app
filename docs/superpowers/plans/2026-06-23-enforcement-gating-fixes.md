---
title: Enforcement-Gating Fixes (dogfood findings, 2026-06-23)
status: design
date: 2026-06-23
last_verified: 2026-06-23
spec: docs/features/hourly-commitment-loop.md
---

# Enforcement-Gating Fixes Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development. Steps use checkbox (`- [ ]`) syntax.

**Goal:** Fix four dogfood-surfaced flaws where enforcement/grading is gated on the wrong signal (is-a-session-running / is-app-on-a-list) instead of (is there a goal, and does the screen match it).

**The four fixes:**
- **B** — the commit-an-hour picker shows your real active goals, not just goals tagged to this exact week.
- **C** — a "type what you're doing" field on the wall, so you can always declare an objective (and it gets scored against that text).
- **A** — a no-goal / no-objective session no longer applies the default distracting-apps/sites blocklist (no closed Chrome, no red screen); explicit user blocked/limited rules still fire.
- **D** — decouple the always-allowed list: it becomes an editable ✅-rule safety set seeded with dev-tool defaults (incl. iTerm, fully editable, no hidden floor); allowed apps are no longer auto-stamped "focused" — they're scored against the goal, failing OPEN on unreadable content; per-goal allow keeps its trusted-work behavior.

**Architecture / key decisions (LOCKED):** see the build-order header below. High-confidence off-task in an allowed app counts as not-focused but is never blocked; unreadable terminal/IDE fails open; the safety set is seeded on first launch for fresh installs too; no hidden floor (user accepted the lock-out risk).

**Verification:** B is fully unit-testable (standalone swiftc harness). A, C, D change real enforcement behavior — their tasks build + commit, but the behavior is verified by dogfooding on the dev build (GUI verification is forbidden on the host; the dev build is the path).

**Tech Stack:** Swift, AppKit/SwiftUI (macOS), standalone `swiftc` test harnesses (NOT XCTest), RuleStore + backend rules, WKWebView dashboard.

---

## Build order (LOCKED): B → C → A → D

These four groups land in a fixed sequence and must not be reordered. **FIX B** (commit-hour chip breadth) is self-contained and goes first. **FIX C** defines what "declared intent" means for the rest of the chain — after C, a freeform-text "No goal" commit sets `period.intention = text`, so it counts as a *declared* intention. **FIX A**'s no-intention predicate is therefore written against the *post-C* reality: only *No-goal chip + BLANK text* (`period.intentionId == nil && (period.intention ?? "").isEmpty`) is truly intention-less. **FIX D** (decouple the always-allowed list) is independent of the predicate work and lands last, with its own internal order D1 → D2 → D3 → D4 → D5 (seed the safety set BEFORE deleting the hardcoded floor). Tasks are renumbered 1..N across all four groups below.

---

## FIX B — broaden the commit-an-hour chips beyond this-week

**Context (verified against the files, do not re-derive):**
- `Intentional/CommitChipsBuilder.swift:21-24` currently filters `$0.deletedAt == nil && $0.weekOf == weekOf && $0.status != .done && $0.status != .dropped`, then maps to `(id, title)` preserving input order.
- `GoalStatus` (`Intentional/Intention.swift:25-31`) cases are `planned`, `inProgress` (`"in_progress"`), `done`, `slipped`, `dropped`. The current filter already keeps `slipped` (it only excludes `.done`/`.dropped`), and the new filter keeps it too — no change to slipped behavior.
- Caller `FocusMonitor.swift:3448-3449` computes `let weekOf = AppDelegate.mondayOfWeek(containing: nil)` then calls `CommitChipsBuilder.chips(from: intentions, weekOf: weekOf)`. The label `weekOf:` is supplied at the call site, so the parameter LABEL must stay `weekOf`. Nothing downstream of the call depends on the result being this-week-only, so this caller needs NO edit (confirmed by reading 3444-3463).
- Input ordering is createdAt-ascending because `IntentionStore.active()` sorts that way before passing in (verified by the doc comment at `CommitChipsBuilder.swift:13-14`); the builder preserves input order, so ordering is unchanged.
- The standalone test (`IntentionalTests/CommitChipsBuilderTests.swift`) is a `@main struct` harness compiled via `swiftc Intentional/Intention.swift Intentional/CommitChipsBuilder.swift IntentionalTests/CommitChipsBuilderTests.swift && /tmp/...` — NOT XCTest, NOT in pbxproj. Baseline currently reports `5 passed, 0 failed`.

---

### Task 1: RED — extend the standalone test to expect non-this-week goals to survive

**Files:**
- Test: `IntentionalTests/CommitChipsBuilderTests.swift` (Modify — replace the first two `test(...)` blocks at lines 50-68)

Steps:

- [ ] Edit `IntentionalTests/CommitChipsBuilderTests.swift`. Replace the existing first test block (lines 50-63) so it asserts that a last-week goal AND an unscheduled goal now appear, while `.done` / `.dropped` / tombstoned are still excluded and `.slipped` / `.inProgress` survive. Replace this exact block:

```swift
        test("keeps only this-week, non-deleted, active-status goals") {
            let intentions = [
                goal("Ship coach loop", week: thisWeek),
                goal("Old goal", week: lastWeek),
                goal("Unscheduled", week: nil),
                goal("Finished", week: thisWeek, status: .done),
                goal("Abandoned", week: thisWeek, status: .dropped),
                goal("Tombstoned", week: thisWeek, deleted: true),
                goal("In flight", week: thisWeek, status: .inProgress),
            ]
            let chips = CommitChipsBuilder.chips(from: intentions, weekOf: thisWeek)
            let titles = chips.map { $0.title }
            assertEqual(titles, ["Ship coach loop", "In flight"], "only this-week planned/in_progress survive")
        }
```

with:

```swift
        test("keeps non-deleted, active-status goals of ANY week (incl. unscheduled)") {
            let intentions = [
                goal("Ship coach loop", week: thisWeek),
                goal("Old goal", week: lastWeek),
                goal("Unscheduled", week: nil),
                goal("Finished", week: thisWeek, status: .done),
                goal("Abandoned", week: thisWeek, status: .dropped),
                goal("Tombstoned", week: thisWeek, deleted: true),
                goal("In flight", week: thisWeek, status: .inProgress),
                goal("Slipped from last week", week: lastWeek, status: .slipped),
            ]
            let chips = CommitChipsBuilder.chips(from: intentions, weekOf: thisWeek)
            let titles = chips.map { $0.title }
            // Order preserved from input (createdAt-ascending). Last-week + unscheduled
            // + slipped now survive; only .done / .dropped / tombstoned are dropped.
            assertEqual(titles,
                        ["Ship coach loop", "Old goal", "Unscheduled", "In flight", "Slipped from last week"],
                        "planned/in_progress/slipped of any week survive; weekOf no longer filters")
        }
```

- [ ] Replace the second test block (lines 65-68) — it currently asserts "empty when no goals this week" which contradicts the new behavior. Replace this exact block:

```swift
        test("empty when no goals this week") {
            let chips = CommitChipsBuilder.chips(from: [goal("Old", week: lastWeek)], weekOf: thisWeek)
            assertEqual(chips.count, 0)
        }
```

with:

```swift
        test("a last-week goal still appears (weekOf clause dropped)") {
            let chips = CommitChipsBuilder.chips(from: [goal("Old", week: lastWeek)], weekOf: thisWeek)
            assertEqual(chips.count, 1)
            assertEqual(chips.first?.title, "Old")
        }
```

- [ ] Run the standalone harness and EXPECT FAIL (the impl still has the `$0.weekOf == weekOf` clause, so last-week/unscheduled get filtered out):

```bash
swiftc -o /tmp/commit-chips-tests \
  Intentional/Intention.swift \
  Intentional/CommitChipsBuilder.swift \
  IntentionalTests/CommitChipsBuilderTests.swift \
  && /tmp/commit-chips-tests
```

Expected: the first test fails (got `["Ship coach loop", "In flight"]`, expected the 5-title list) and the second fails (got count 0, expected 1). Confirm `failed` > 0 and exit code 1.

---

### Task 2: GREEN — drop the weekOf clause from the CommitChipsBuilder filter

**Files:**
- Modify: `Intentional/CommitChipsBuilder.swift` (filter at lines 21-24; doc comment at lines 3-15)
- Test: `IntentionalTests/CommitChipsBuilderTests.swift` (re-run the harness from the RED task)

Steps:

- [ ] Edit `Intentional/CommitChipsBuilder.swift`. Replace the filter (lines 21-24). Replace this exact block:

```swift
        // `now` is reserved for future "this-hour" filtering; currently unused.
        let candidates: [Intention] = intentions.filter {
            $0.deletedAt == nil && $0.weekOf == weekOf
                && $0.status != .done && $0.status != .dropped
        }
```

with:

```swift
        // FIX B: the commit-an-hour chips are no longer scoped to the current ISO
        // week. Any active goal (planned / in_progress / slipped, any week or
        // unscheduled) is a valid thing to commit the next hour to. `weekOf` and
        // `now` are now unused — kept in the signature so the caller
        // (FocusMonitor.showPlanlessGate) needs no change.
        let candidates: [Intention] = intentions.filter {
            $0.deletedAt == nil && $0.status != .done && $0.status != .dropped
        }
```

- [ ] Update the doc comment so it stops claiming this-week scoping. Replace the comment block (lines 3-15):

```swift
/// Pure selector: from the device's intentions, pick the Weekly Goals that are
/// commit-chip candidates for "what's the next hour for?" (Group C, D15).
///
/// A candidate is an intention that is:
///   - scheduled to THIS week (weekOf == the current ISO-Monday string), AND
///   - not soft-deleted (caller already filters tombstones via active(), but we
///     re-check defensively), AND
///   - not a finished/abandoned goal (status .done / .dropped are excluded —
///     you don't commit an hour to a goal you've closed out).
///
/// Order is preserved from the input (IntentionStore.active() already sorts by
/// createdAt ascending). Returned as lightweight (id, title) tuples the chip row
/// renders directly.
```

with:

```swift
/// Pure selector: from the device's intentions, pick the Weekly Goals that are
/// commit-chip candidates for "what's the next hour for?" (Group C, D15).
///
/// A candidate is an intention that is:
///   - not soft-deleted (caller already filters tombstones via active(), but we
///     re-check defensively), AND
///   - not a finished/abandoned goal (status .done / .dropped are excluded —
///     you don't commit an hour to a goal you've closed out).
///
/// FIX B: candidates are NOT scoped to the current ISO week. A goal from a prior
/// week, a slipped goal, or an unscheduled goal is still a valid thing to commit
/// the next hour to. `weekOf` is retained in the signature (now unused) so the
/// caller FocusMonitor.showPlanlessGate needs no change.
///
/// Order is preserved from the input (IntentionStore.active() already sorts by
/// createdAt ascending). Returned as lightweight (id, title) tuples the chip row
/// renders directly.
```

- [ ] Re-run the standalone harness and EXPECT PASS:

```bash
swiftc -o /tmp/commit-chips-tests \
  Intentional/Intention.swift \
  Intentional/CommitChipsBuilder.swift \
  IntentionalTests/CommitChipsBuilderTests.swift \
  && /tmp/commit-chips-tests
```

Expected: `5 passed, 0 failed`, exit code 0. (The third unchanged test "maps id + title faithfully" still passes since it uses a this-week goal.)

---

### Task 3: Build verification + commit

**Files:**
- Verify: full Xcode build (the builder is in the app target; the caller `FocusMonitor.swift` compiles unchanged)

Steps:

- [ ] Confirm the caller needs no edit: `CommitChipsBuilder.chips(from: intentions, weekOf: weekOf)` at `FocusMonitor.swift:3449` still matches the unchanged signature `chips(from:weekOf:now:)`. No project.pbxproj change (no files added/removed; the standalone test is not in pbxproj).
- [ ] Run the full build and confirm success (SourceKit "cannot find type" lines are known false noise — judge on the final BUILD SUCCEEDED/FAILED line):

```bash
xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5
```

Expected: `** BUILD SUCCEEDED **`.

- [ ] Commit both files together:

```bash
git add Intentional/CommitChipsBuilder.swift IntentionalTests/CommitChipsBuilderTests.swift
git commit -m "$(cat <<'EOF'
fix(B): commit-hour chips include goals from any week, not just this week

Drop the `$0.weekOf == weekOf` clause from CommitChipsBuilder so a goal
from a prior week, a slipped goal, or an unscheduled goal can be committed
to the next hour. weekOf stays in the signature (now unused) so the caller
needs no change. Extend the standalone swiftc test to assert a non-this-week
goal now appears.

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>
EOF
)"
```

---

**Scope note:** Group B is self-contained — only the builder filter + its standalone test. No pbxproj edits, no UI, no enforcement wiring. Fixes C/A/D are separate groups and build on top of B per the locked build order (B → C → A → D).

---

## FIX C — Freeform objective field + scoring fallback

**Build order context:** This is FIX C, the SECOND group (B → **C** → A → D). C defines what "declared intent" means for the rest of the chain. After C lands, a freeform-text "No goal" commit sets `period.intention = text`, so it counts as a declared intention (FIX A's no-intention predicate `period?.intentionId == nil && (period?.intention ?? "").isEmpty` then treats only No-goal + BLANK text as truly intention-less).

**Scope of this group (ONLY these three changes):**
1. A real native SwiftUI `TextField` in `PlanlessGateOverlay.commitContent` bound to a new `@State typedObjective`.
2. The Start-button no-chip `else` branch now passes the trimmed typed text into `onCommit(nil, text)`.
3. A defensive freeform fallback in `FocusMonitor.resolveScoringContext` for the `block == nil` case.

**Verified facts (read before writing):**
- `onCommit?(nil, text)` already flows to `startCommittedHour(goalId: nil, goalTitle: text)` → `activate(intention: text, intentionId: nil)`. **No change to `startCommittedHour`** (AppDelegate.swift:2450-2468 confirmed — it just forwards `goalTitle` as `intention`).
- The synthetic block already carries freeform text into scoring for the *enforcement* path; the `resolveScoringContext` fallback is a **defensive belt** for the `block == nil` branch, so the live-session (no synthetic block) case still scores against the typed objective.
- `makeScoringContext` is a PURE static func. `resolveScoringContext` is the impure async wrapper that does `IntentionStore` lookups. Keep the synthesis on the impure side; keep `makeScoringContext` pure.
- `ScoringContext` / `BlockFields` / `IntentionFields` / `makeScoringContext` are nested members of the ~5000-line `FocusMonitor` class — they are NOT standalone-swiftc-compilable without extraction. The prompt's "swiftc mapper test if feasible" is therefore **NOT feasible** for C without a refactor out of scope; the verification gate for C is the Debug build + a stated dev-build dogfood check. (Noted in Task 6.)

---

### Task 4: C1 — Add native TextField (`typedObjective`) to commitContent

**Files:**
- Modify: `Intentional/PlanlessGateOverlay.swift` (add `@State private var typedObjective` near the other commit-screen `@State`s; insert TextField in `commitContent` between FlowChips row ~:285 and the Start button ~:287)

First, locate where the other commit-screen `@State` vars live. Search for `selectedChipIndex` / existing `@State` in the same `View` struct that owns `commitContent` (it references `viewModel.selectedChipIndex`, `viewModel.commitChips`). The new `typedObjective` must be declared on that SAME struct, not the view model (it's purely local UI state).

- [ ] **Locate the owning struct's @State block.** Run: `grep -n "@State" Intentional/PlanlessGateOverlay.swift` and confirm which `@State` declarations sit in the same struct as `commitContent` (the one with `var body` rendering `commitContent`). Read ~20 lines around the first `@State` hit in that struct to match indentation/style.

- [ ] **Add the @State declaration.** In that struct's `@State` block, add:
```swift
    @State private var typedObjective: String = ""
```
Place it adjacent to the other commit-screen `@State` declarations, matching surrounding indentation (4 spaces).

- [ ] **Insert the TextField in commitContent.** In `Intentional/PlanlessGateOverlay.swift`, replace the FlowChips block + the immediately-following Start `Button(action:` opener:
```swift
            FlowChips(
                titles: ["No goal"] + viewModel.commitChips.map { $0.title },
                selectedIndex: chipSelectionBinding,
                accent: accentStart
            )
            .padding(.bottom, 26)

            Button(action: {
```
with the FlowChips block, then the new TextField, then the Start button opener:
```swift
            FlowChips(
                titles: ["No goal"] + viewModel.commitChips.map { $0.title },
                selectedIndex: chipSelectionBinding,
                accent: accentStart
            )
            .padding(.bottom, 18)

            // Freeform objective: when no goal chip is selected, the user can
            // type what they're working on. The text becomes the session's
            // intention (period.intention) so AI scoring runs against it and
            // the no-intention default-blocklist skip (FIX A) does NOT apply.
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
                .padding(.bottom, 22)

            Button(action: {
```
(Note: FlowChips `.padding(.bottom, 26)` becomes `.padding(.bottom, 18)` so the chips → text-field → button rhythm stays tight; the TextField carries the `.padding(.bottom, 22)` gap to the Start button. Confirm `textPrimary` / `textSecondary` / `accentStart` color helpers exist in this struct — they're already used in `commitContent`, so they're in scope.)

- [ ] **Build (expect PASS).** Run: `xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5`. (SourceKit "cannot find type" mid-build is known false noise; trust the final `BUILD SUCCEEDED`.)

- [ ] **Commit.**
```
git add Intentional/PlanlessGateOverlay.swift
git commit -m "$(cat <<'EOF'
feat(C): add freeform objective TextField to commit wall

Native SwiftUI TextField bound to a new @State typedObjective, sitting
between the goal chips and the Start button. Not wired to onCommit yet
(C2) — this slice only renders the field.

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>
EOF
)"
```

---

### Task 5: C2 — Pass typed objective into onCommit's no-chip branch

**Files:**
- Modify: `Intentional/PlanlessGateOverlay.swift` (Start button `action` no-chip `else` branch, ~:292-294)

The chip-selected branch (`if let idx = viewModel.selectedChipIndex { ... onCommit?(chip.id, chip.title) }`) is UNCHANGED. Only the `else` (no chip) branch changes: trim `typedObjective`, pass `nil` text when blank, the trimmed text otherwise.

- [ ] **Replace the else branch.** In `Intentional/PlanlessGateOverlay.swift`, replace:
```swift
            Button(action: {
                // index 0 == "No goal" pseudo-chip → nil/nil.
                if let idx = viewModel.selectedChipIndex {
                    let chip = viewModel.commitChips[idx]
                    viewModel.onCommit?(chip.id, chip.title)
                } else {
                    viewModel.onCommit?(nil, nil)
                }
            }) {
```
with:
```swift
            Button(action: {
                // index 0 == "No goal" pseudo-chip → no goal id; the freeform
                // objective (if any) becomes the session intention.
                if let idx = viewModel.selectedChipIndex {
                    let chip = viewModel.commitChips[idx]
                    viewModel.onCommit?(chip.id, chip.title)
                } else {
                    let t = typedObjective.trimmingCharacters(in: .whitespacesAndNewlines)
                    viewModel.onCommit?(nil, t.isEmpty ? nil : t)
                }
            }) {
```
(Confirms: `onCommit?(nil, t)` → `startCommittedHour(goalId: nil, goalTitle: t)` → `activate(intention: t, intentionId: nil)`. When `t` is blank the call is `onCommit?(nil, nil)` — identical to the prior behavior, i.e. the true no-intention case that FIX A handles.)

- [ ] **Build (expect PASS).** Run: `xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5`.

- [ ] **Dev-build dogfood check (host-build, behavior verified on dev instance — NO host GUI synthetic input).** Note for the executing engineer: there is no clean unit test for the SwiftUI action closure (it depends on the live view model + FocusModeController). Verify by launching the dev build per CLAUDE.md's `./scripts/dev-launch.sh`, trigger the planless wall, type an objective with NO chip selected, press Start, and confirm in `/tmp/intentional-fresh.log` the line `⏱️ Committed hour started — goal=<typed text> ends …` (from `startCommittedHour`). Then repeat with the field left blank and confirm `goal=none`. Per repo rules, run GUI verification in the VM, not on the host machine.

- [ ] **Commit.**
```
git add Intentional/PlanlessGateOverlay.swift
git commit -m "$(cat <<'EOF'
feat(C): commit freeform objective as the session intention

No-chip Start branch now trims typedObjective and passes it as the
onCommit text (nil when blank). onCommit(nil, text) → startCommittedHour
→ activate(intention: text, intentionId: nil), so the typed objective
becomes period.intention and gets normal enforcement + AI scoring.

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>
EOF
)"
```

---

### Task 6: C3 — Defensive freeform fallback in resolveScoringContext

**Files:**
- Modify: `Intentional/FocusMonitor.swift` (`resolveScoringContext` ~:2016-2029; `makeScoringContext` pure func at ~:2003-2015 stays UNCHANGED)

The pure `makeScoringContext` already handles a non-nil `periodIntention` (FocusMonitor.swift:2009-2013 — synthesizes a `ScoringContext` from `i.name` / `i.intentText`). The gap is the impure `resolveScoringContext`: today it only builds `periodIntention` when `period?.intentionId != nil` (line 2025 — an IntentionStore lookup by id). A freeform "No goal + text" session has `intentionId == nil` but `period.intention == text`, so no `periodIntention` is built and scoring gets `nil` (S0 bails). This slice synthesizes a `periodIntention` directly from `period.intention` text for that case.

- [ ] **Add the freeform synthesis branch.** In `Intentional/FocusMonitor.swift`, replace:
```swift
        var periodIntention: IntentionFields? = nil
        if block == nil, let pid = period?.intentionId, let i = await IntentionStore.shared.intention(id: pid) {
            periodIntention = IntentionFields(name: i.name, intentText: i.intentText, aiScoringEnabled: i.aiScoringEnabled)
        }
        return Self.makeScoringContext(block: blockFields, blockIntention: blockIntention, periodIntention: periodIntention, managerProfile: managerProfile)
```
with:
```swift
        var periodIntention: IntentionFields? = nil
        if block == nil, let pid = period?.intentionId, let i = await IntentionStore.shared.intention(id: pid) {
            periodIntention = IntentionFields(name: i.name, intentText: i.intentText, aiScoringEnabled: i.aiScoringEnabled)
        }
        // FIX C — freeform objective fallback: a "No goal" commit can carry a
        // typed objective (period.intention) with NO intentionId. There's no
        // IntentionStore row to look up, so synthesize the scoring fields from
        // the typed text directly. Defensive: the enforcement path normally
        // injects a synthetic block carrying this text, but the live block==nil
        // path must still score against the objective.
        if block == nil, periodIntention == nil {
            let text = (period?.intention ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                periodIntention = IntentionFields(name: text, intentText: text, aiScoringEnabled: true)
            }
        }
        return Self.makeScoringContext(block: blockFields, blockIntention: blockIntention, periodIntention: periodIntention, managerProfile: managerProfile)
```
(The pure `makeScoringContext` is left byte-identical — synthesis happens entirely on the impure async side, preserving the pure-mapper contract. `aiScoringEnabled: true` because a typed objective is an explicit declaration that AI scoring should run against it, mirroring the spec.)

- [ ] **Build (expect PASS).** Run: `xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5`.

- [ ] **Note on the swiftc mapper test (NOT feasible for C, recorded for the engineer).** `makeScoringContext` / `ScoringContext` / `IntentionFields` are nested static members of the ~5000-line `FocusMonitor` class with deep dependencies (NSRunningApplication, RelevanceScorer, ScheduleManager, etc.), so they cannot be compiled in an isolated swiftc `@main` harness the way `CommitChipsBuilder` can. A real mapper test would require extracting these types into a standalone file — out of scope for FIX C. The pure mapper's freeform branch (line 2009-2013) is already exercised by C3's input; the build is the gate. Verification of the *runtime* fallback is the dev-build dogfood: start a freeform "No goal" session, confirm `/tmp/intentional-fresh.log` shows scoring running against the typed objective (an S0 scoring line, not the "no ctx → bail" path) for a non-allowlisted app.

- [ ] **Commit.**
```
git add Intentional/FocusMonitor.swift
git commit -m "$(cat <<'EOF'
feat(C): score freeform-objective sessions in resolveScoringContext

When block==nil and the session carries a typed objective
(period.intention) with no intentionId, synthesize an IntentionFields
from the text so the pure makeScoringContext returns a real ScoringContext
and AI scoring runs against the typed goal. Defensive belt for the live
(no synthetic-block) path; pure mapper unchanged.

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>
EOF
)"
```

---

## FIX A — No-intention focus session does NOT apply the default blocklist

**Build order note:** This group is A in the interlock chain B → C → **A** → D. A's no-intention predicate must be written against the post-C reality: after FIX C, a freeform-text "No goal" commit sets `period.intention = text` (with `intentionId == nil`), so it IS an intention and gets normal enforcement. The TRUE no-intention case is ONLY *No-goal chip + blank text* → `period.intentionId == nil && (period.intention ?? "").isEmpty`. The predicate below encodes exactly that (via its De Morgan inverse `hasIntention`). A can be coded before C lands (the predicate is correct either way), but the dogfood verification of the "blank text" path depends on C's TextField existing.

**No clean unit test exists** — this is the `FocusModeController.onStateChanged` fanout in `AppDelegate`, wired to live stores (`websiteBlocker`, `focusMonitor`, `blockingProfileManager`). Per this repo's rules, GUI/enforcement verification is forbidden on the host machine; the "test" for each wiring step is **build green + a documented dev-build dogfood** (run via `./scripts/dev-launch.sh`, exercised on the dev instance / VM).

---

### Task 7: A0 — Document the evidence + the swap-edge finding (no code)

Pure investigation task — capture findings so the implementer doesn't re-derive them. No commit.

**Files:**
- Read `Intentional/AppDelegate.swift:815-816` (the `onStateChanged` closure — confirms `period` is in scope as the 3rd closure param: `{ [weak self] old, new, period in ... }`)
- Read `Intentional/AppDelegate.swift:933-941` (the current gate to replace)
- Read `Intentional/AppDelegate.swift:943-957` (the unconditional `new == .focus` block — clears `projectEnforcement` + `sessionAllowedDomains` for goal-less, but does NOT touch `distractingAppBundleIds`/`updateDistractingSites`)
- Read `Intentional/AppDelegate.swift:3549-3579` (`applyDefaultBlockingProfile` + its three `applyAlwaysActiveProfiles()` fallback returns — the reason the empty branch must NOT call it: every fallback path repopulates the lists)
- Read `Intentional/FocusModeController.swift:218-274` (`activate` — the `.focus → .focus` idempotent-with-intention-change path)
- Read `Intentional/AppDelegate.swift:2451-2468` (`startCommittedHour` → `activate(...)`)

**Findings to record (verified during drafting):**

- [ ] **`period` is in scope** at the gate. The closure is `focusModeController?.onStateChanged = { [weak self] old, new, period in` (AppDelegate.swift:815). `period` is `Period?`; `period?.intentionId` is `UUID?`, `period?.intention` is `String?`. No new plumbing needed.

- [ ] **The empty branch must set the two lists DIRECTLY, never call `applyDefaultBlockingProfile()`.** `applyDefaultBlockingProfile` (AppDelegate.swift:3549) falls through to `applyAlwaysActiveProfiles()` on *every* non-happy path (no default profile :3552-3554, disabled :3561-3565, snoozed :3569-3574). Post-R6 the BlockingProfile stores are EMPTY, so the default profile is gone → it always hits the fallback, which repopulates the distracting lists from always-active layers. Calling it in the no-intention branch would defeat the whole fix. The branch sets `websiteBlocker?.updateDistractingSites([])` and `focusMonitor?.distractingAppBundleIds = []` at source.

- [ ] **Explicit user rules survive the empty lists.** `EnforcementResolver.resolveSite` (EnforcementResolver.swift:87-100) and `resolveApp` (:103-115) evaluate `rules.blockedSites`/`blockedApps` (🚫) and the `limitGate` (⏳, in-session) BEFORE `defaultBlockedDomains`/`defaultBlockedBundleIds`. `WebsiteBlocker.effectiveBlockedDomains` (WebsiteBlocker.swift:57-69) unions rule domains via `EnforcementResolver.effectiveSiteBlocklist` independently of `blockedDomains` (the list A empties). `FocusMonitor.enforcementInputs()` (FocusMonitor.swift:167) sets `defaultBlockedBundleIds = distractingAppBundleIds.union(standaloneBlockedBundleIds)` — emptying `distractingAppBundleIds` only zeroes the default layer, leaving 🚫/⏳ rules + standalone intact. **So `enforcementInputs()` + `effectiveBlockedDomains` need NO change** — they read the lists A empties at source.

- [ ] **What A suppresses:** the `.block(.defaultList)` → `triggerRedShift()` path in `FocusMonitor.evaluateApp` (FocusMonitor.swift:2258-2299, the `default:` reason = "User-configured distracting app" branch). With `distractingAppBundleIds == []`, no bundle id resolves to `.block(.defaultList)`, so no red shift / overlay / nudge fires for default-list apps. 🚫 rule apps still hit `.block(.blockRule)` and fire normally.

- [ ] **SWAP EDGE (load-bearing) — the gate's `old != .focus` guard is INSUFFICIENT on its own.** `FocusModeController.activate` (FocusModeController.swift:222-254): when already `.focus`, an `activate()` with a *changed* intention/intentionId stays `.focus`, rewrites `currentPeriod`, and calls `notify(old: .focus, new: .focus, ...)`. So `onStateChanged` CAN fire with `old == new == .focus` (a goal-swap-in-place — Schedule swap, Cmd+Shift+P, commit-hour swap while a session is live). On such a swap INTO a goal-less state, the current `if new == .focus && old != .focus` gate does **not** run, so neither the old `applyDefaultBlockingProfile()` nor A's empty branch executes → **the previous goal's default list (or, pre-fix, the default profile) would persist as stale enforcement during a session that should have an empty default layer.** The unconditional `new == .focus` block at :943-957 clears `projectEnforcement` + `sessionAllowedDomains` for the goal-less case but does NOT clear `distractingAppBundleIds`/`updateDistractingSites([])`, so it does NOT cover this. **Decision (Task A2): the no-intention CLEAR must run on EVERY `new == .focus` where `hasIntention == false`, not only on `old != .focus`.** The `applyDefaultBlockingProfile()` call stays gated on `old != .focus` (it's a fresh-entry concern + the picker path overrides it; re-applying it on every same-state notify is wasteful and the original comment scopes it to first-entry). Net: A2 splits the gate so the empty/clear branch is reachable on `.focus → .focus` swaps, while the populate branch keeps its original `old != .focus` guard.

- [ ] Confirm the commit-hour path: `FocusMonitor.swift:3463 → startCommittedHour(goalId:goalTitle:)` (AppDelegate.swift:2451) → `focusModeController?.activate(intention:intentionId:source:.manual scheduledEndAt:)`. If the user is NOT already in focus, this is a clean `.off → .focus` (gate runs normally). If a session is ALREADY live and the user commits a different goal (or a goal-less hour) without ending first, `activate` takes the `state == .focus` branch → `.focus → .focus` notify → **the swap edge above applies.** A2 handles it.

---

### Task 8: A1 — Build a clean baseline (build truth before touching the gate)

**Files:**
- (none modified)

Steps:
- [ ] Run the build to confirm a green starting point (so any later failure is attributable to A's change, not pre-existing breakage):
  ```
  xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5
  ```
- [ ] Expect: `** BUILD SUCCEEDED **`. (SourceKit "cannot find type" chatter in the middle of the log is known false noise — only the final `BUILD SUCCEEDED`/`FAILED` line is truth.) If it FAILS for an unrelated reason, stop and resolve before proceeding.

---

### Task 9: A2 — Replace the gate — no-intention sessions empty the default layer; cover the `.focus → .focus` swap edge

**Files:**
- Modify `Intentional/AppDelegate.swift:933-941` (inside the `focusModeController?.onStateChanged` closure; `period` already in scope per A0)

Steps:

- [ ] **Replace** the existing gate. Current code (AppDelegate.swift:933-941):
  ```swift
              if new == .focus && old != .focus {
                  // Cross-device, schedule, and dashboard-toggle paths activate
                  // FocusModeController without going through startFocusSession's
                  // profile picker — so the blocklist is never propagated to
                  // WebsiteBlocker. Apply the user's default profile here so
                  // those paths actually block. The picker path runs AFTER this
                  // and overrides with its explicit profileIds.
                  self.applyDefaultBlockingProfile()
              }
  ```
  New code (exact replacement):
  ```swift
              // FIX A — a session with NO declared intention must NOT inherit the
              // default distracting-apps/sites blocklist. "No intention" iff the
              // period has neither a bound goal id NOR freeform objective text
              // (post-FIX-C, a "No goal" commit with typed text sets
              // period.intention = text, so that IS an intention → normal
              // enforcement; the true no-intention case is No-goal + blank text).
              // Explicit user 🚫/⏳ rules are unaffected: EnforcementResolver
              // evaluates rule layers BEFORE the default layer, and WebsiteBlocker
              // unions rule domains independently — emptying the two lists below
              // only zeroes the DEFAULT layer, not the user's own rules.
              let hasIntention = (period?.intentionId != nil) || !((period?.intention ?? "").isEmpty)
              if new == .focus {
                  if old != .focus {
                      // Fresh entry into a session. With an intention, propagate the
                      // user's default profile here (cross-device/schedule/toggle paths
                      // skip startFocusSession's picker; the picker path runs AFTER
                      // this and overrides with explicit profileIds). With NO intention,
                      // empty the default layer at source — DO NOT call
                      // applyDefaultBlockingProfile(): its applyAlwaysActiveProfiles()
                      // fallback (taken whenever there's no enabled default profile —
                      // which is always, post-R6 the profile stores are empty) would
                      // repopulate the very lists we mean to clear.
                      if hasIntention {
                          self.applyDefaultBlockingProfile()
                      } else {
                          self.websiteBlocker?.updateDistractingSites([])
                          self.focusMonitor?.distractingAppBundleIds = []
                      }
                  } else if !hasIntention {
                      // Swap-in-place edge: activate() can fire onStateChanged with
                      // old == new == .focus when the intention CHANGES while a session
                      // is live (Schedule swap, Cmd+Shift+P, commit-hour swap). On a
                      // swap INTO a goal-less state the old != .focus branch never runs,
                      // so the PRIOR goal's default list would persist as stale
                      // enforcement. Re-clear the default layer here so a goal-less swap
                      // doesn't keep policing against the previous goal's blocklist.
                      self.websiteBlocker?.updateDistractingSites([])
                      self.focusMonitor?.distractingAppBundleIds = []
                  }
                  // (Swap INTO a goal-ful state re-applies per-goal lists via
                  // refreshIntentionEnforcement below; the default layer for that
                  // case is intentionally left as-is — the populate branch is a
                  // fresh-entry concern and the picker/per-goal path owns the rest.)
              }
  ```

- [ ] Build and confirm green:
  ```
  xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5
  ```
  Expect `** BUILD SUCCEEDED **`. (Ignore mid-log SourceKit "cannot find type" noise.) If a real compile error appears (e.g. a typo in the optional-chaining), fix it and rebuild before continuing.

- [ ] Commit:
  ```
  git add Intentional/AppDelegate.swift
  git commit -m "$(cat <<'EOF'
  fix(A): no-intention focus session skips the default blocklist

  A session with no declared intention (no goal id AND blank objective
  text) no longer inherits the default distracting-apps/sites blocklist.
  Empties websiteBlocker.distractingSites + focusMonitor.distractingApp-
  BundleIds at source instead of calling applyDefaultBlockingProfile
  (whose applyAlwaysActiveProfiles fallback would repopulate them).
  Explicit user 🚫/⏳ rules survive — EnforcementResolver evaluates rule
  layers before the default layer. Also covers the .focus->.focus
  swap-into-goal-less edge so a prior goal's default list can't persist.

  Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>
  EOF
  )"
  ```

---

### Task 10: A3 — Dev-build dogfood — prove the three behaviors (the "test")

No clean unit test exists for the fanout; this documented dogfood IS the verification. GUI verification is forbidden on the host — run the dev build via `./scripts/dev-launch.sh` and exercise on the dev instance (per repo "Running a fresh build" procedure; a goal swap must be driven from the Mac dashboard toggle, since `FocusStatePoller` ignores puck-triggered sessions and boot-reconcile bypasses the `.off → .focus` transition).

**Files:**
- (none modified — verification only)

Steps:

- [ ] Launch the fresh Debug build: `./scripts/dev-launch.sh`. Confirm takeover (the log shows `🏗️ Creating NSApplication` then `applicationDidFinishLaunching CALLED`, and `pgrep -lf "DerivedData.*Intentional.app/Contents/MacOS"` returns the dev path).

- [ ] **Precondition:** create at least one explicit 🚫 rule for a recognizable app/site (e.g. 🚫 `youtube.com` or a 🚫 app rule) in the Rules tab, so the "explicit rule still fires" assertion has something to fire on. Also have a *distracting* app/site that is in the default list but NOT an explicit rule (to prove the default layer is empty).

- [ ] **Case 1 — no-intention session does NOT block the default list.** From the dashboard, start a session with **No goal selected + blank objective text** (post-FIX-C this is the only true no-intention path). End any prior session first so this is a clean `.off → .focus`. Then open a default-distracting app and a default-distracting site (NOT explicit rules).
  - [ ] Expect: NO red shift / overlay / nudge on the default-distracting app; default-distracting Chrome/Arc tabs are NOT closed/redirected.
  - [ ] Capture the AppDelegate log line confirming the empty branch ran (look for the absence of `🎯 Default profile ... applied` for this session and the presence of the `Focus Mode: off → focus ("")` transition with no intention).

- [ ] **Case 2 — explicit rule STILL fires in a no-intention session.** In the same no-intention session, open the explicitly 🚫-ruled app/site.
  - [ ] Expect: it IS blocked (app → red shift/overlay/nudge with reason "Blocked by rule"; site → redirected to the block page). This proves emptying the default layer left the rule layer intact.

- [ ] **Case 3 — intention session still blocks normally (regression guard).** End the session, then start a session WITH a goal (or, post-FIX-C, with typed objective text). Open a default-distracting app/site.
  - [ ] Expect: default-list enforcement fires as before (red shift / tab close). Confirms `hasIntention == true` still routes through `applyDefaultBlockingProfile()` / per-goal lists.

- [ ] **Case 4 — swap-into-goal-less edge.** With an intention session live, swap to a goal-less session WITHOUT ending first (drive a commit-hour / Cmd+Shift+P swap into No-goal + blank). Re-open a default-distracting app.
  - [ ] Expect: default-list enforcement STOPS (the prior goal's default list is cleared by the `.focus → .focus` `!hasIntention` branch). If it still fires, the swap-edge branch didn't run — re-check the gate.

- [ ] Quit the dev instance to roll back to the daemon-managed build (the LaunchAgent respawns `/Applications/Intentional.app`).

- [ ] Record results inline in the PR description / dogfood note (this app forbids host-GUI claims without evidence; capture the log lines + a screenshot per case from the dev instance / VM).

---

## FIX D — Decouple the always-allowed list

**Build order reminder:** D is the LAST group (B → C → A → **D**). D's sub-steps must land in order: **D1 seed → D2 delete → D3 decouple → D4 fail-open → D5 gate.** D1 MUST exist before D2 removes the hardcoded floor, otherwise iTerm/Terminal etc. become scorable-and-blockable with no ✅ safety net for the window between launch and the first sync.

**Pinned shared facts (verified by reading the files):**
- `RuleCreatePayload(targetKind: .app, target: bundleId, treatment: .allowed, schedule: nil, enabled: true)` — `Rule.swift:198-207`. Default args mean `RuleCreatePayload(targetKind: .app, target: bid, treatment: .allowed)` is sufficient.
- `RuleStore.create(_:)` throws `BackendClient.RuleError.duplicate` on 409 — `RuleStore.swift:235`, `BackendClient.swift:1895`.
- The resolver `.allow` source enum: `.goalAllow` (per-goal) vs `.allowRule` (✅ rule) — `FocusMonitor.swift:2217-2218`.
- `ConfidenceGate.shouldEnforceOffTask(relevant:confidence:path:)` — `ConfidenceGate.swift:24`. `lowConfThreshold = 50`.
- Conf:0 "Could not assess - AI model error" is returned fail-CLOSED (`relevant: false`) at `RelevanceScorer.swift:1204` and `:1213`.
- Generic non-browser scoring path is `FocusMonitor.swift:2378-2436` (the `Task { … scoreRelevance … }` inside `evaluateApp`).
- `startWorkTickTimer(appName:)` `:3024`, `startNeutralTickTimer(appName:)` `:3058`, `handleRelevantContent()` `:3250`, `handleIrrelevantContent(targetKey:displayName:confidence:reason:)` `:3678`, `logAssessment(...)` `:445`.
- Neutral ticks are EXCLUDED from focus score: `SessionFocusScore.compute` skips `neutral == true` (`:78`) and `logAssessment` skips them from the live tally (`:458`).
- The `com.apple.*` auto-allow (`FocusMonitor.swift:2305`) is a SEPARATE broad heuristic — KEEP it. `appleEntertainmentBundleIds` (`:349`) stays.

---

### Task 11: D1 — SafetySetMigration — seed the dev-tool ✅ safety set as editable rules (idempotent, fresh-install-safe)

Seeds every bundle id currently in `FocusMonitor.alwaysAllowedBundleIds` as a `.allowed` app rule via `RuleStore`, so the safety set survives the hardcoded-list deletion in D2 and is fully editable in the Rules tab. **Must run unconditionally on FIRST launch (receipt-gated) so fresh accounts get the safety set too.** Mirrors `RulesMigration.swift` (receipt + 409-as-skip) and `IntentTextMigration.swift` (receipt-file pattern).

**Files:**
- Create: `Intentional/SafetySetMigration.swift`
- Create (test): `IntentionalTests/SafetySetMigrationTests.swift` (standalone swiftc; NOT added to pbxproj)
- Modify: `Intentional.xcodeproj/project.pbxproj` (PBXBuildFile + PBXFileReference + group + Sources)
- Modify: `Intentional/AppDelegate.swift` (~`:1366`, right after the RulesMigration kickoff `Task` ends)

- [ ] **Write failing test** `IntentionalTests/SafetySetMigrationTests.swift`. The migration's *list source* and *idempotency policy* are the pure, testable core; extract them into a free function `SafetySetSeedPlan.targetsToCreate(allBundleIds:existingAllowedTargets:)` so the test compiles without RuleStore/backend. Test file (standalone @main harness, mirrors `CommitChipsBuilderTests.swift`):

```swift
// IntentionalTests/SafetySetMigrationTests.swift
//
// Standalone test for SafetySetSeedPlan — the pure "which dev-tool bundle ids
// still need a ✅ rule created" selector behind FIX D's safety-set seed.
// Compiled via:
//
//   swiftc -o /tmp/safety-set-tests \
//     IntentionalTests/SafetySetSeedPlanShim.swift \
//     IntentionalTests/SafetySetMigrationTests.swift \
//     && /tmp/safety-set-tests
//
// (SafetySetMigration.swift itself imports AppKit/RuleStore and can't compile
// standalone, so the pure planner lives in its own shim source for the test;
// the app target compiles SafetySetMigration.swift which re-declares the same
// pure func body — kept in sync by the build + this test.)
import Foundation

var passed = 0
var failed = 0

func assertEqual<T: Equatable>(_ a: T, _ b: T, _ msg: String = "", file: String = #file, line: Int = #line) {
    if a == b { passed += 1 }
    else { failed += 1; print("  FAIL (\(file):\(line)): expected \(b), got \(a). \(msg)") }
}

func test(_ name: String, _ body: () -> Void) {
    print("  ▸ \(name)")
    body()
}

@main
struct SafetySetMigrationTests {
    static func main() {
        print("SafetySetSeedPlan")

        test("seeds all bundle ids when none exist as rules yet") {
            let all = ["com.apple.Terminal", "com.googlecode.iterm2", "com.microsoft.VSCode"]
            let out = SafetySetSeedPlan.targetsToCreate(allBundleIds: all, existingAllowedTargets: [])
            assertEqual(out.sorted(), all.sorted(), "fresh install seeds everything")
        }

        test("skips bundle ids already present as ✅ rules") {
            let all = ["com.apple.Terminal", "com.googlecode.iterm2", "com.microsoft.VSCode"]
            let existing: Set<String> = ["com.googlecode.iterm2"]
            let out = SafetySetSeedPlan.targetsToCreate(allBundleIds: all, existingAllowedTargets: existing)
            assertEqual(out.sorted(), ["com.apple.Terminal", "com.microsoft.VSCode"], "only un-ruled survive")
        }

        test("idempotent: nothing to create when all already exist") {
            let all = ["com.apple.Terminal", "com.googlecode.iterm2"]
            let out = SafetySetSeedPlan.targetsToCreate(allBundleIds: all, existingAllowedTargets: Set(all))
            assertEqual(out.count, 0, "second run is a no-op")
        }

        test("iTerm is in the seed set") {
            let all = ["com.apple.Terminal", "com.googlecode.iterm2"]
            let out = SafetySetSeedPlan.targetsToCreate(allBundleIds: all, existingAllowedTargets: [])
            assertEqual(out.contains("com.googlecode.iterm2"), true, "iTerm must be seeded")
        }

        print("\n\(passed) passed, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
```

- [ ] **Write the shim source the test compiles against** `IntentionalTests/SafetySetSeedPlanShim.swift` (standalone copy of the pure planner; NOT added to pbxproj):

```swift
// IntentionalTests/SafetySetSeedPlanShim.swift
// Standalone copy of the pure planner for the swiftc test (the real one lives
// in Intentional/SafetySetMigration.swift, which imports app-only types).
import Foundation

enum SafetySetSeedPlan {
    /// Bundle ids that still need a ✅ rule created: every dev-tool bundle id
    /// not already present as an allowed-rule target. Order preserved from input.
    static func targetsToCreate(allBundleIds: [String], existingAllowedTargets: Set<String>) -> [String] {
        allBundleIds.filter { !existingAllowedTargets.contains($0) }
    }
}
```

- [ ] **Run the test, expect FAIL** (planner not yet defined):

```bash
swiftc -o /tmp/safety-set-tests \
  IntentionalTests/SafetySetSeedPlanShim.swift \
  IntentionalTests/SafetySetMigrationTests.swift \
  && /tmp/safety-set-tests
```

Expect a compile/link failure or assertion failure before the shim is committed. Once the shim above is in place it should PASS — that is the green checkpoint for the pure planner.

- [ ] **Create the real migration** `Intentional/SafetySetMigration.swift`. The dev-tool bundle-id list is moved here from `FocusMonitor` (it gets DELETED from `FocusMonitor` in D2). Includes the pure `SafetySetSeedPlan` (same body as the shim) so the app target owns the canonical copy:

```swift
// SafetySetMigration.swift
//
// FIX D (June 2026) — one-shot seed of the developer-tool "safety set" into the
// unified `rules` table as ✅ allowed app rules, via RuleStore.
//
// WHY: the hardcoded `FocusMonitor.alwaysAllowedBundleIds` floor is being
// deleted (FIX D2). The user chose "fully editable, no hidden floor." To keep
// terminals / IDEs / password managers from becoming scorable-and-blockable for
// fresh accounts, we seed them ONCE as ✅ rules — which then render + edit in the
// Rules tab "✅ Always allowed" accordion like any other allow rule.
//
// MUST run on FIRST launch for fresh installs too (seed unconditionally once,
// receipt-gated): a new user has no rules.json, so without this seed they'd get
// no safety set at all once D2 lands.
//
// Idempotent + duplicate-safe:
//   - Receipt: migration_safety_set_v1.json ({"completed_at": ...} → no-op forever).
//   - Each create skips bundle ids that already have ANY rule for that target
//     (collision set built from RuleStore.all()), and treats the server's
//     409-duplicate as a logged skip (don't fail the whole run on a race).

import Foundation

/// Pure planner — which dev-tool bundle ids still need a ✅ rule created.
/// (Mirrored verbatim in IntentionalTests/SafetySetSeedPlanShim.swift for the
/// standalone swiftc test.)
enum SafetySetSeedPlan {
    static func targetsToCreate(allBundleIds: [String], existingAllowedTargets: Set<String>) -> [String] {
        allBundleIds.filter { !existingAllowedTargets.contains($0) }
    }
}

@MainActor
final class SafetySetMigration {

    /// The developer-tool / infrastructure safety set. This list was the value
    /// of FocusMonitor.alwaysAllowedBundleIds before FIX D2 deleted it. iTerm
    /// (com.googlecode.iterm2) is included per the pinned contract.
    static let safetySetBundleIds: [String] = [
        // ── Terminals ──
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "dev.warp.Warp-Stable",
        "io.alacritty",
        "com.github.wez.wezterm",
        "net.kovidgoyal.kitty",
        "com.panic.Prompt",
        "se.king.Prompt3",
        // ── IDEs & Code Editors ──
        "com.apple.dt.Xcode",
        "com.microsoft.VSCode",
        "com.vscodium",
        "com.sublimetext.4",
        "com.sublimetext.3",
        "com.jetbrains.intellij",
        "com.jetbrains.intellij.ce",
        "com.jetbrains.WebStorm",
        "com.jetbrains.pycharm",
        "com.jetbrains.pycharm.ce",
        "com.jetbrains.CLion",
        "com.jetbrains.goland",
        "com.jetbrains.rider",
        "com.jetbrains.rubymine",
        "com.jetbrains.PhpStorm",
        "com.jetbrains.fleet",
        "com.todesktop.230313mzl4w4u92",
        "dev.zed.Zed",
        "com.panic.Nova",
        "com.barebones.bbedit",
        "co.noteplan.NotePlan3",
        "md.obsidian",
        "com.github.atom",
        // ── Password Managers ──
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.lastpass.LastPass",
        "com.bitwarden.desktop",
        "org.keepassxc.keepassxc",
        // ── Spotlight & Launchers ──
        "com.apple.Spotlight",
        "com.runningwithcrayons.Alfred",
        "com.raycast.macos",
        // ── Notification Center / System Processes ──
        "com.apple.notificationcenterui",
        "com.apple.controlcenter",
        // ── VPN & Network Security ──
        "com.wireguard.macos",
        "net.tunnelblick.tunnelblick",
        "com.tailscale.ipn.macos",
        // ── Clipboard Managers ──
        "com.sindresorhus.Paste",
        "com.p5sys.jump-desktop-connect",
        // ── Window Management ──
        "com.knollsoft.Rectangle",
        "com.hegenberg.BetterTouchTool",
        "com.manytricks.Moom",
        "com.crowdcafe.windowmagnet",
        // ── Screenshot & Recording ──
        "com.apple.Screenshot",
        "cc.ffitch.shottr",
        "com.cleanshot.CleanShot-X",
        "com.getdropzone.Dropzone5",
        // ── Virtualization & Containers ──
        "com.docker.docker",
        "com.docker.Docker",
        "com.utmapp.UTM",
        "com.parallels.desktop.console",
        "com.vmware.fusion",
        // ── Database Tools ──
        "com.tinyapp.TablePlus",
        "eu.sequel-ace.sequel-ace",
        "com.apple.dt.Instruments",
        // ── API & Dev Tools ──
        "com.postmanlabs.mac",
        "com.insomnia.app",
        "com.charlesproxy.Charles",
        "com.proxyman.NSProxy",
        // ── Git GUI ──
        "com.git-tower.Tower3",
        "com.sublimemerge",
        "com.github.GitHubClient",
        "com.RowDaBoat.GitX",
        "abz.SourceTree",
        // ── Calendar, Contacts, Reminders ──
        "com.apple.iCal",
        "com.apple.AddressBook",
        "com.apple.reminders",
        "com.apple.Notes",
        // ── File Management & Archiving ──
        "com.apple.archiveutility",
        "com.apple.dt.FileMerge",
    ]

    private let settingsDir: URL
    private let ruleStore: RuleStore
    private let receiptURL: URL

    init(settingsDir: URL, ruleStore: RuleStore) {
        self.settingsDir = settingsDir
        self.ruleStore = ruleStore
        self.receiptURL = settingsDir.appendingPathComponent("migration_safety_set_v1.json")
    }

    var isCompleted: Bool {
        guard let data = try? Data(contentsOf: receiptURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["completed_at"] is String else { return false }
        return true
    }

    /// Seed the safety set as ✅ rules. No-op once the receipt is stamped.
    func run(log: @escaping (String) -> Void = { _ in }) async {
        if isCompleted {
            log("🛟 SafetySetMigration: receipt present, skipping")
            return
        }

        // Build the collision set from any rule already targeting these apps —
        // not just .allowed ones: if the user already made one 🚫/⏳, don't
        // stomp it with a ✅ (their explicit choice wins; create would 409 anyway).
        _ = await ruleStore.pull()
        let existing = Set(await ruleStore.all()
            .filter { $0.targetKind == .app }
            .map { $0.target })

        let toCreate = SafetySetSeedPlan.targetsToCreate(
            allBundleIds: Self.safetySetBundleIds, existingAllowedTargets: existing)

        log("🛟 SafetySetMigration: \(Self.safetySetBundleIds.count) in safety set, " +
            "\(existing.count) app rules already exist, \(toCreate.count) to create")

        var created = 0
        var skipped = 0
        for bid in toCreate {
            do {
                _ = try await ruleStore.create(
                    RuleCreatePayload(targetKind: .app, target: bid, treatment: .allowed))
                created += 1
            } catch BackendClient.RuleError.duplicate {
                skipped += 1
                log("🛟   ⤫ \(bid) already a rule (409) — existing rule wins")
            } catch {
                // A single network blip should not block the whole seed or the
                // receipt — but DON'T stamp the receipt if anything failed, so
                // the next launch retries the stragglers.
                log("🛟   ✗ create failed for \(bid): \(error.localizedDescription) — will retry next launch")
                return
            }
        }

        stampReceipt(created: created, skipped: skipped)
        log("🛟 SafetySetMigration: COMPLETE — \(created) created, \(skipped) skipped (already existed)")
    }

    private func stampReceipt(created: Int, skipped: Int) {
        let body: [String: Any] = [
            "completed_at": ISO8601DateFormatter().string(from: Date()),
            "version": 1,
            "created": created,
            "skipped": skipped,
        ]
        let data = (try? JSONSerialization.data(withJSONObject: body, options: [.prettyPrinted, .sortedKeys])) ?? Data()
        try? data.write(to: receiptURL, options: .atomic)
    }
}
```

- [ ] **Add `SafetySetMigration.swift` to the pbxproj.** Use these collision-checked UUIDs (verified absent via `grep -c` against the pbxproj): build file `BD0001A000000000000099`, file ref `BD0001A100000000000099`. Four edits:
  - PBXBuildFile section (after line 82, near the RulesMigration build file):
    `BD0001A000000000000099 /* SafetySetMigration.swift in Sources */ = {isa = PBXBuildFile; fileRef = BD0001A100000000000099 /* SafetySetMigration.swift */; };`
  - PBXFileReference section (after line 244):
    `BD0001A100000000000099 /* SafetySetMigration.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = SafetySetMigration.swift; sourceTree = "<group>"; };`
  - Group (after the `RulesMigration.swift` group line at 374):
    `BD0001A100000000000099 /* SafetySetMigration.swift */,`
  - Sources build phase (after the `RulesMigration.swift in Sources` line at 662):
    `BD0001A000000000000099 /* SafetySetMigration.swift in Sources */,`

- [ ] **Wire the kickoff in AppDelegate** right after the RulesMigration `Task` block ends (`AppDelegate.swift:1366`). It must run regardless of receipt-state on first launch (the `isCompleted` check inside `run()` handles repeat launches):

```swift
        // FIX D (June 2026): seed the developer-tool safety set as ✅ rules so
        // terminals / IDEs / password managers stay never-blocked once the
        // hardcoded FocusMonitor.alwaysAllowedBundleIds floor is deleted. Runs
        // unconditionally on FIRST launch (receipt-gated inside run()) so fresh
        // accounts get the safety set too. Idempotent + 409-duplicate-safe.
        Task { @MainActor [weak self] in
            guard let self = self, let ruleStore = self.ruleStore else { return }
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            let dir = support.appendingPathComponent("Intentional", isDirectory: true)
            let safetyMig = SafetySetMigration(settingsDir: dir, ruleStore: ruleStore)
            await safetyMig.run(log: { msg in
                Task { @MainActor in self.postLog(msg) }
            })
        }
```

- [ ] **Build, expect PASS:**

```bash
xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5
```

- [ ] **Commit:**

```
feat(D1): SafetySetMigration seeds dev-tool ✅ safety set as editable rules

Seeds com.googlecode.iterm2 + the rest of the former hardcoded always-allowed
floor as ✅ allowed app rules via RuleStore. Runs once per install (receipt
migration_safety_set_v1.json), 409-duplicate-safe, fresh-account-safe. Renders
in the Rules tab "✅ Always allowed" accordion — fully editable, no hidden floor.

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>
```

---

### Task 12: D2 — Delete the hardcoded `alwaysAllowedBundleIds` list + its evaluateApp branch

Removes the static set (`FocusMonitor.swift:239-346`) and its check branch (`:2321-2340`). KEEPS the `com.apple.*` system-app auto-allow at `:2305` and `appleEntertainmentBundleIds` at `:349`. **Must land AFTER D1** so the ✅ safety rules already exist before the floor is removed.

**Files:**
- Modify: `Intentional/FocusMonitor.swift` (delete `:239-346`, delete `:2321-2340`)

- [ ] **Delete the static set** `Intentional/FocusMonitor.swift:235-346` — the `// MARK: - Always-Allowed Apps` comment block and the entire `private static let alwaysAllowedBundleIds: Set<String> = [ … ]` declaration. Do NOT touch `appleEntertainmentBundleIds` (`:348-358`) — it stays.

- [ ] **Delete the check branch** `Intentional/FocusMonitor.swift:2320-2340` — the whole block beginning with the comment `// Always-allowed apps: never block system utilities…` and the `if Self.alwaysAllowedBundleIds.contains(bid) { … return }` body, up to and including its closing brace and the `muteBackgroundDistractingAudio()` inside it. The `com.apple.*` branch immediately above (`:2304-2319`) and the browser branch immediately below (`:2342`) remain untouched.

- [ ] **Build, expect PASS** (no remaining references to `alwaysAllowedBundleIds`):

```bash
grep -rn "alwaysAllowedBundleIds" Intentional/ ; echo "--- expect: no matches ---"
xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5
```

The `grep` must return zero matches. SourceKit "cannot find type" warnings are known false noise; trust the `BUILD SUCCEEDED` line.

- [ ] **Dev-build dogfood (host build OK; behavior check in VM per repo rules):** launch the dev build, start a goal session, switch to iTerm. With D2 alone (no D3 yet) iTerm now falls through to the generic non-browser scoring path (`:2369`) and gets scored against the goal — it is NO LONGER auto-allowed by the hardcoded floor, but the ✅ rule from D1 still catches it in the resolver `.allow(.allowRule)` branch at `:2217` (which D3 will then re-route). Confirm: app does not crash, iTerm is not hard-blocked. Capture a screenshot of the session pill + assessments popover showing iTerm logged.

- [ ] **Commit:**

```
refactor(D2): delete hardcoded alwaysAllowedBundleIds list + evaluateApp branch

The dev-tool safety set now lives as editable ✅ rules (seeded by D1). Remove the
static floor and its evaluateApp check. Keep the com.apple.* system auto-allow
and appleEntertainmentBundleIds — those are a separate broad heuristic.

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>
```

---

### Task 13: D3 — Decouple the resolver `.allowRule` branch — route ✅ apps through scoring with an `isAllowed` flag

The resolver `.allow` branch (`FocusMonitor.swift:2216-2229`) currently treats BOTH `.goalAllow` and `.allowRule` as auto-focus (logAssessment relevant:true + work tick + return). Per the contract: **keep auto-focus ONLY for `.goalAllow`** (per-goal allow = "this IS my work"); for `.allowRule` (the safety ✅ set) **keep never-block but route through the generic non-browser scoring path** carrying an `isAllowed` flag, with three sub-behaviors plus a no-goal neutral-tick case.

**Files:**
- Modify: `Intentional/FocusMonitor.swift` (`.allow` branch `:2216-2229`; generic non-browser scoring path `:2378-2436`)

- [ ] **Split the `.allow` branch.** Replace the existing `case .allow(let source): … return` block (`:2217-2229`) with: keep the current auto-focus body ONLY for `.goalAllow`; for `.allowRule`, fall through to the generic non-browser scoring path carrying `isAllowed = true`. New code:

```swift
        case .allow(let source):
            if source == .goalAllow {
                // Per-goal allow = explicit "this IS my work" — keep auto-focus.
                debugLog("👁️ EXIT: \(appName) allowed (Project allow list)")
                handleRelevantContent()
                stopBrowserPolling()
                logAssessment(
                    title: appName,
                    intention: scheduleManager?.currentBlock?.title ?? "",
                    relevant: true, confidence: 100,
                    reason: "Project allow list", action: "none"
                )
                startWorkTickTimer(appName: appName)
                return
            }
            // .allowRule = the editable ✅ safety set (terminals/IDEs/etc.).
            // NEVER block these, but DON'T blindly inflate focus: score them
            // against the goal and let the scoring path decide relevant vs
            // honest-not-focused (it never blocks an isAllowed app). Falls
            // through to the generic non-browser scoring path below.
            scoreNonBrowserApp(app: app, appName: appName, bid: bid, manager: manager, state: state, isAllowed: true)
            return
```

- [ ] **Extract the generic non-browser scoring path into a method** `scoreNonBrowserApp(app:appName:bid:manager:state:isAllowed:)`, replacing the inline `stopBrowserPolling() … Task { … }` block at `:2369-2436`. The non-allowed callers (the existing fall-through at the bottom of `evaluateApp`) call it with `isAllowed: false`. The method threads `isAllowed` into the three branches. Full method:

```swift
    /// Score a non-browser app against the current goal. `isAllowed == true`
    /// means the app is a ✅ safety-set rule: NEVER blocked, but still scored so
    /// the focus score stays honest. Behaviors when isAllowed:
    ///   (a) relevant            → handleRelevantContent + work tick (counts).
    ///   (b) HIGH-conf off-task  → NEVER block; logAssessment(relevant:false)
    ///                             so it drags the score down honestly.
    ///   (c) low-conf off-task / conf:0 unreadable → FAIL-OPEN: treat relevant,
    ///                             work tick.
    /// When there is NO goal (resolveScoringContext == nil), isAllowed apps get
    /// NEUTRAL ticks (recorded, never-blocked, EXCLUDED from focus score).
    private func scoreNonBrowserApp(app: NSRunningApplication, appName: String, bid: String,
                                    manager: ScheduleManager, state: TimeState, isAllowed: Bool) {
        stopBrowserPolling()
        debugLog("👁️ App switched to: \(appName) (\(bid))\(isAllowed ? " [✅ allowed]" : "")")

        // Background audio detection: mute distracting browser tabs + apps
        if state.isWork && isEnforcementEnabled(.backgroundAudioDetection) {
            muteBackgroundDistractingAudio()
        }

        Task {
            guard let scorer = self.relevanceScorer else { return }
            let isEnforcing = (self.focusModeController?.isOn == true) || manager.currentTimeState.isWork
            guard isEnforcing else { return }
            let ctx = await self.resolveScoringContext(
                block: manager.currentBlock, period: self.focusModeController?.currentPeriod,
                managerProfile: manager.profile)

            // No goal (e.g. No-goal + blank-text commit). ✅ apps get neutral
            // ticks — never blocked, recorded, excluded from focus score.
            // Non-allowed apps with no goal: nothing to score against, return.
            guard let ctx = ctx else {
                if isAllowed {
                    await MainActor.run {
                        guard self.currentAppBundleId == bid else { return }
                        self.debugLog("👁️ \(appName) ✅ allowed, no goal — neutral ticks")
                        self.handleRelevantContent()
                        self.startNeutralTickTimer(appName: appName)
                    }
                }
                return
            }

            let result = await scorer.scoreRelevance(
                pageTitle: appName,
                intention: ctx.intention,
                intentionDescription: ctx.intentionDescription,
                intentText: ctx.intentText,
                aiScoringEnabled: ctx.aiScoringEnabled,
                profile: ctx.profile,
                dailyPlan: manager.todaySchedule?.dayNotes ?? "",
                contentType: .application,
                bundleIdentifier: bid,
                isAllowed: isAllowed                       // D4: fail-open conf:0 for ✅ apps
            )

            await MainActor.run {
                guard self.currentAppBundleId == bid else {
                    self.appDelegate?.postLog("👁️ Scoring completed but \(appName) no longer frontmost — ignoring")
                    return
                }

                let shouldEnforceOffTask = ConfidenceGate.shouldEnforceOffTask(
                    relevant: result.relevant, confidence: result.confidence,
                    path: result.path, isAllowed: isAllowed)   // D5: thread isAllowed
                let isLowConfPassthrough = !result.relevant && !shouldEnforceOffTask

                if result.relevant {
                    // (a) relevant — counts as focus, work tick.
                    self.logAssessment(
                        title: appName, intention: ctx.intention,
                        relevant: true, confidence: result.confidence,
                        reason: result.reason, action: "none",
                        path: result.path, ocrExcerpt: result.ocrExcerpt, trace: result.trace)
                    self.debugLog("👁️ App is relevant: \(appName)")
                    self.handleRelevantContent()
                    if self.scheduleManager?.currentTimeState.isWork == true {
                        self.startWorkTickTimer(appName: appName)
                    }
                } else if isAllowed && shouldEnforceOffTask {
                    // (b) ✅ app, HIGH-confidence off-task: NEVER block, but log
                    // honest non-focus so the score drags. No work tick, no
                    // overlay/nudge, no red shift. handleIrrelevantContent is
                    // suppressed for ✅ apps.
                    self.logAssessment(
                        title: appName, intention: ctx.intention,
                        relevant: false, confidence: result.confidence,
                        reason: result.reason, action: "none",
                        path: result.path, ocrExcerpt: result.ocrExcerpt, trace: result.trace)
                    self.appDelegate?.postLog("👁️ ✅ allowed app off-task (\(result.confidence)%) — never blocked, logged not-focused: \(appName)")
                } else if isLowConfPassthrough {
                    // (c-low-conf) below threshold — neutral passthrough (same as
                    // the legacy non-allowed low-conf behavior).
                    self.logAssessment(
                        title: appName, intention: ctx.intention,
                        relevant: false, confidence: result.confidence,
                        reason: result.reason, action: "none", neutral: true,
                        path: .metadataOffTaskLowConf, ocrExcerpt: result.ocrExcerpt, trace: result.trace)
                    if isAllowed {
                        // ✅ low-conf off-task → FAIL-OPEN: treat as relevant, work tick.
                        self.handleRelevantContent()
                        if self.scheduleManager?.currentTimeState.isWork == true {
                            self.startWorkTickTimer(appName: appName)
                        }
                    }
                    self.appDelegate?.postLog("👁️ App off-task at \(result.confidence)% confidence — below threshold, letting through: \(appName)")
                } else {
                    // Non-allowed, high-conf off-task — legacy enforcement.
                    self.logAssessment(
                        title: appName, intention: ctx.intention,
                        relevant: false, confidence: result.confidence,
                        reason: result.reason, action: "none",
                        path: result.path, ocrExcerpt: result.ocrExcerpt, trace: result.trace)
                    self.appDelegate?.postLog("👁️ App is NOT relevant: \(appName) — \(result.reason)")
                    self.handleIrrelevantContent(targetKey: bid, displayName: appName)
                }
            }
        }
    }
```

- [ ] **Update the original non-allowed caller** at the bottom of `evaluateApp` (where the inline block used to be, `:2369`). Replace the now-removed inline `stopBrowserPolling() … Task { … }` block with a single call:

```swift
        // Non-browser app: score the app name against the goal (no ✅ rule).
        scoreNonBrowserApp(app: app, appName: appName, bid: bid, manager: manager, state: state, isAllowed: false)
```

- [ ] **Build, expect PASS** (D4's `isAllowed:` param on `scoreRelevance` and D5's `isAllowed:` on `ConfidenceGate` don't exist yet — so this task's build will FAIL on those two call sites until D4/D5 land; that is expected and acceptable as the RED checkpoint for D4/D5). To keep D3 independently green, temporarily land D3 with the `isAllowed:` args OMITTED from both calls (defaults make them compile), then re-add them in D4/D5. **Recommended:** land D3 with `scoreRelevance(... bundleIdentifier: bid)` (no `isAllowed:`) and `ConfidenceGate.shouldEnforceOffTask(relevant:confidence:path:)` (no `isAllowed:`), build green, commit; then D4 adds the scorer param and D5 adds the gate param, re-threading them here. Build command:

```bash
xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5
```

- [ ] **Dev-build dogfood (behavior in VM):** start a goal session whose intent clearly excludes terminal work (e.g. "writing the launch blog post"). Switch to iTerm and run an obviously off-task command visible on screen. Expected with D3 (pre-D4/D5): iTerm is never blocked; the assessments popover logs it as not-focused (relevant:false) at high confidence, and the focus score reflects the drag. Switch to iTerm doing on-task work → logged relevant + work tick. Capture before/after screenshots of the assessments popover.

- [ ] **Commit:**

```
feat(D3): score ✅ allowed apps against the goal instead of auto-focusing

Per-goal allow (.goalAllow) keeps auto-focus. The editable safety set
(.allowRule) now routes through scoreNonBrowserApp with isAllowed=true: relevant
→ work tick; high-conf off-task → never blocked but logged not-focused (honest
score); low-conf/unreadable → fail-open; no goal → neutral ticks.

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>
```

---

### Task 14: D4 — Fail-open the conf:0 "Could not assess" model-error path for `isAllowed` apps

The conf:0 fail-CLOSED return (`RelevanceScorer.swift:1204`, `:1213` — `Result(relevant: false, confidence: 0, reason: "Could not assess - AI model error")`) would, for an ✅ app, otherwise be a high-confidence-bypass case. Thread an `isAllowed` flag into `scoreRelevance` so an unreadable/parse-failed result for an ✅ app returns `relevant: true` (fail-OPEN) — terminal output an LLM can't parse must NOT drag the score or risk enforcement.

**Files:**
- Modify: `Intentional/RelevanceScorer.swift` (`scoreRelevance` signature `:570-582`; the two conf:0 returns in `parseMLXResponse` `:1204`/`:1213` are reached via `scoreWithMLX` — intercept at the `scoreRelevance` level, not inside the pure parser)
- Modify: `Intentional/FocusMonitor.swift` (re-add `isAllowed: isAllowed` at the `scoreRelevance` call in `scoreNonBrowserApp` from D3)

- [ ] **Add `isAllowed` param to `scoreRelevance`.** At `RelevanceScorer.swift:581`, after `bundleIdentifier: String = ""`, add:

```swift
        bundleIdentifier: String = "",
        isAllowed: Bool = false                  // FIX D4: ✅ safety-set app → fail OPEN on unreadable/model-error verdicts
```

- [ ] **Intercept conf:0 model-error for `isAllowed` at the `finalize` boundary.** The cleanest interception is inside the existing `finalize(_:)` helper (`:592`) since EVERY return path goes through it (verified by the comment at `:590`). After it stamps the trace and before returning, add the fail-open rewrite. Locate the body of `finalize` and add, just before it returns `out`:

```swift
            // FIX D4: ✅ safety-set apps fail OPEN. A conf:0 "Could not assess"
            // (model parse/inference error) or any unreadable verdict must NOT
            // be treated as off-task for an allowed app — terminal/IDE content
            // the LLM can't parse is exactly the case the safety set exists for.
            if isAllowed && !out.relevant && out.confidence == 0 {
                tracer.record("fail_open_allowed", "isAllowed + conf:0 → relevant=true (fail open)")
                out.relevant = true
                out.reason = "Allowed app — could not assess, failing open"
            }
```

(Place this after the existing `var out = r` / trace-attach logic in `finalize`, before `return out`. Read `:592-612` first to position it exactly; `out` is the mutable copy already in scope.)

- [ ] **Re-thread `isAllowed` at the FocusMonitor call site** in `scoreNonBrowserApp` (D3) — change `bundleIdentifier: bid` to `bundleIdentifier: bid, isAllowed: isAllowed` in the `scorer.scoreRelevance(...)` call.

- [ ] **Build, expect PASS:**

```bash
xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5
```

- [ ] **Dev-build dogfood (behavior in VM):** start a goal session, switch to iTerm showing dense terminal output the model is likely to choke on (e.g. a raw hexdump or a wall of build logs). Force/observe a conf:0 "Could not assess" verdict in the assessments popover. Expected: the entry shows `relevant=true`, reason "Allowed app — could not assess, failing open" — NOT a not-focused drag, never a block. Contrast: a non-allowed app with the same unreadable verdict should still log conf:0 not-focused (fail-closed unchanged). Capture the two popover entries.

- [ ] **Commit:**

```
feat(D4): fail-open conf:0 "Could not assess" for ✅ allowed apps

Thread isAllowed through scoreRelevance; in finalize(), rewrite an unreadable
conf:0 model-error verdict to relevant=true for safety-set apps. Terminal/IDE
content the LLM can't parse must not drag the score or risk enforcement.
Non-allowed apps keep the fail-closed behavior.

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>
```

---

### Task 15: D5 — Thread `isAllowed` through `ConfidenceGate.shouldEnforceOffTask` (higher off-task bar for ✅ apps)

Rather than inventing a new gate, give `shouldEnforceOffTask` an `isAllowed` parameter. For ✅ apps the gate stays usable for the "honest not-focused" log decision (branch (b) in D3 keys off `shouldEnforceOffTask`), but the OCR-verified-bypass that forces enforcement regardless of confidence must NOT force a *block* on an ✅ app — D3 already suppresses blocking for ✅ apps, so the gate's job for ✅ apps is purely "is this confidently off-task enough to log as not-focused." Keep the threshold at 50 for ✅ apps (high-conf off-task → log not-focused; low-conf → fail-open per D3), but the OCR-bypass should still count as "confidently off-task" for the log.

**Files:**
- Modify: `Intentional/ConfidenceGate.swift` (`shouldEnforceOffTask` `:24`)
- Create (test): `IntentionalTests/ConfidenceGateTests.swift` (standalone swiftc; NOT added to pbxproj)
- Modify: `Intentional/FocusMonitor.swift` (re-add `isAllowed: isAllowed` at the `ConfidenceGate.shouldEnforceOffTask` call in `scoreNonBrowserApp`)

- [ ] **Write failing test** `IntentionalTests/ConfidenceGateTests.swift`. `ScoringPath` is needed; the gate is pure but depends on the `ScoringPath` enum. Provide a minimal local `ScoringPath` shim in the test so it compiles standalone (mirror the real cases used: `.metadataRelevant`, `.metadataOffTaskLowConf`, `.ocrVerifiedOffTask`). Test:

```swift
// IntentionalTests/ConfidenceGateTests.swift
//
// Standalone test for ConfidenceGate.shouldEnforceOffTask with the FIX D5
// isAllowed parameter. Compiled via:
//
//   swiftc -o /tmp/confidence-gate-tests \
//     IntentionalTests/ConfidenceGateShim.swift \
//     IntentionalTests/ConfidenceGateTests.swift \
//     && /tmp/confidence-gate-tests
import Foundation

var passed = 0
var failed = 0

func assertEqual<T: Equatable>(_ a: T, _ b: T, _ msg: String = "", file: String = #file, line: Int = #line) {
    if a == b { passed += 1 }
    else { failed += 1; print("  FAIL (\(file):\(line)): expected \(b), got \(a). \(msg)") }
}

func test(_ name: String, _ body: () -> Void) {
    print("  ▸ \(name)")
    body()
}

@main
struct ConfidenceGateTests {
    static func main() {
        print("ConfidenceGate.shouldEnforceOffTask")

        test("relevant is never enforced") {
            assertEqual(ConfidenceGate.shouldEnforceOffTask(relevant: true, confidence: 99, path: .metadataRelevant, isAllowed: false), false)
            assertEqual(ConfidenceGate.shouldEnforceOffTask(relevant: true, confidence: 99, path: .metadataRelevant, isAllowed: true), false)
        }

        test("non-allowed high-conf off-task → enforce") {
            assertEqual(ConfidenceGate.shouldEnforceOffTask(relevant: false, confidence: 80, path: .metadataOffTaskLowConf, isAllowed: false), true)
        }

        test("non-allowed low-conf off-task → passthrough") {
            assertEqual(ConfidenceGate.shouldEnforceOffTask(relevant: false, confidence: 40, path: .metadataOffTaskLowConf, isAllowed: false), false)
        }

        test("allowed high-conf off-task → still 'confidently off-task' (true → log not-focused)") {
            assertEqual(ConfidenceGate.shouldEnforceOffTask(relevant: false, confidence: 80, path: .metadataOffTaskLowConf, isAllowed: true), true)
        }

        test("allowed low-conf off-task → false (D3 fails open)") {
            assertEqual(ConfidenceGate.shouldEnforceOffTask(relevant: false, confidence: 40, path: .metadataOffTaskLowConf, isAllowed: true), false)
        }

        test("OCR-verified off-task bypasses threshold for both") {
            assertEqual(ConfidenceGate.shouldEnforceOffTask(relevant: false, confidence: 5, path: .ocrVerifiedOffTask, isAllowed: false), true)
            assertEqual(ConfidenceGate.shouldEnforceOffTask(relevant: false, confidence: 5, path: .ocrVerifiedOffTask, isAllowed: true), true)
        }

        print("\n\(passed) passed, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}
```

- [ ] **Write the gate shim** `IntentionalTests/ConfidenceGateShim.swift` (standalone copy + minimal ScoringPath; NOT added to pbxproj):

```swift
// IntentionalTests/ConfidenceGateShim.swift
// Standalone copy of ConfidenceGate + minimal ScoringPath for the swiftc test.
import Foundation

enum ScoringPath: String {
    case metadataRelevant
    case metadataOffTaskLowConf
    case ocrVerifiedOffTask
}

enum ConfidenceGate {
    static let lowConfThreshold = 50
    static func shouldEnforceOffTask(relevant: Bool, confidence: Int, path: ScoringPath, isAllowed: Bool = false) -> Bool {
        guard !relevant else { return false }
        if path == .ocrVerifiedOffTask { return true }
        return confidence >= lowConfThreshold
    }
}
```

- [ ] **Run the test, expect FAIL** before the shim/signature exist (link error). After committing the shim it PASSES — that proves the contract:

```bash
swiftc -o /tmp/confidence-gate-tests \
  IntentionalTests/ConfidenceGateShim.swift \
  IntentionalTests/ConfidenceGateTests.swift \
  && /tmp/confidence-gate-tests
```

- [ ] **Add `isAllowed` to the real gate** `Intentional/ConfidenceGate.swift:24`. The threshold is identical for allowed and non-allowed (the BLOCK suppression for ✅ apps lives in D3's branch logic, not here — this gate only answers "confidently off-task?"). Adding the param keeps the call site honest and documents intent:

```swift
    static func shouldEnforceOffTask(relevant: Bool, confidence: Int, path: ScoringPath, isAllowed: Bool = false) -> Bool {
        guard !relevant else { return false }
        if path == .ocrVerifiedOffTask { return true }
        // isAllowed apps use the same off-task confidence bar — the difference
        // is in the CONSUMER (FocusMonitor.scoreNonBrowserApp never blocks an
        // allowed app; it only logs the high-conf off-task verdict as
        // not-focused so the score stays honest). The default keeps every
        // existing caller's behavior identical.
        return confidence >= lowConfThreshold
    }
```

- [ ] **Re-thread `isAllowed` at the FocusMonitor call site** in `scoreNonBrowserApp` (D3) — change `ConfidenceGate.shouldEnforceOffTask(relevant: result.relevant, confidence: result.confidence, path: result.path)` to add `, isAllowed: isAllowed`.

- [ ] **Build, expect PASS:**

```bash
xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5
```

- [ ] **Dev-build dogfood (behavior in VM):** repeat the D3 iTerm off-task scenario and confirm the gate decision is correct end-to-end (high-conf off-task in iTerm → logged not-focused, never blocked; low-conf → fail-open work tick). This is the integration check that D3+D4+D5 compose correctly. Capture the assessments popover.

- [ ] **Commit:**

```
feat(D5): thread isAllowed through ConfidenceGate.shouldEnforceOffTask

The gate keeps one off-task confidence bar; isAllowed is documented + plumbed so
the call site reads honestly. Block suppression for ✅ apps lives in
scoreNonBrowserApp (D3), not the gate. Adds a standalone ConfidenceGate test.

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>
```

---

### Fresh-account seed-on-first-run requirement (FLAGGED)

D1 MUST seed the safety set on a brand-new install's first launch, not only on upgrade. A fresh account has no `rules.json` and (after D2) no hardcoded floor — without the unconditional, receipt-gated D1 seed, a new user's terminals/IDEs/password managers would become scorable-and-blockable from minute one. The D1 kickoff in `AppDelegate.swift` is intentionally NOT gated on "has existing data"; the only gate is the receipt file (`migration_safety_set_v1.json`), and `run()` seeds whatever is missing. Verify on a fresh-profile dev launch that the "✅ Always allowed" accordion in the Rules tab populates with the dev-tool set after first sync.

---

## Cross-cutting risks (carried from the four groups)

**FIX B:**
- `weekOf` becomes an unused parameter. Swift does NOT emit an unused-parameter warning for function parameters (only for unused local `let`/`var` bindings), so leaving it named `weekOf` is clean and keeps the labeled call site (`FocusMonitor.swift:3449`) compiling unchanged. Do NOT rename it to `_ weekOf:` — that drops the label and breaks the caller.
- Broadening the chip set means a user with many stale prior-week goals could see a long chip row — intended per the locked contract, but the PlanlessGate chip row UI should scroll/wrap rather than overflow (UI lives in FIX C / PlanlessGateOverlay).
- The doc comment previously asserted this-week scoping; it must be updated in the same commit (captured as a step).
- `.slipped` goals already survived under the old filter; status keep-set is unchanged. The only behavioral change is dropping week scoping. The test covers a last-week `.slipped` goal explicitly.

**FIX C:**
- No clean unit test exists for the SwiftUI Start-button action closure or the runtime scoring fallback — both depend on live FocusModeController + view-model state. Verification is Debug build + dev-build dogfood (VM, never host).
- The swiftc mapper test the prompt asks for "if feasible" is NOT feasible for C: `makeScoringContext`/`ScoringContext`/`IntentionFields` are nested in the ~5000-line `FocusMonitor` with heavy deps. Recorded so no time is burned attempting it.
- The synthetic-block injection ALREADY carries the freeform text into scoring on the enforcement path, so the `resolveScoringContext` fallback is a defensive belt — confirmed defensive, not redundant (the `block==nil` live path would otherwise fall through to nil ctx).
- `@State typedObjective` lives on the View struct, NOT the view model — it resets when the overlay is recreated (correct; a fresh wall starts empty). Must land in the struct owning `commitContent`.
- FlowChips bottom padding 26 → 18 to make room for the field — cosmetic; visually confirm chips/field/button spacing.
- **Downstream interlock:** after C, a freeform "No goal" commit makes `period.intention` non-empty, FLIPPING FIX A's no-intention predicate for that session (it now counts as having an intention). FIX A is written against this post-C reality — only No-goal + BLANK text is truly intention-less.

**FIX A:**
- **SWAP EDGE:** `FocusModeController.activate` fires `onStateChanged` with `old==new==.focus` on an in-place intention swap. The original single `old != .focus` gate would NOT run on a goal→goal-less swap, leaving the prior goal's default list as stale enforcement. Task A2 splits the gate so the no-intention CLEAR also runs on the `.focus → .focus` path. If the implementer keeps the single guard, this edge regresses silently.
- **MUST NOT call `applyDefaultBlockingProfile()` in the empty branch:** post-R6 the BlockingProfile stores are empty, so it always hits its `applyAlwaysActiveProfiles()` fallback, which repopulates the distracting lists — defeating the fix. The branch sets `websiteBlocker?.updateDistractingSites([])` + `focusMonitor?.distractingAppBundleIds = []` directly.
- Predicate depends on FIX C ordering (see C interlock). The predicate itself is correct either way; only the Case-1 dogfood step depends on C's UI existing.
- No unit test possible — verification is build-green + dev-build dogfood only, and host-GUI verification is forbidden, so the proof runs on the dev instance / VM. The four dogfood cases are mandatory before claiming done.
- `enforcementInputs()` and `effectiveBlockedDomains` correctly need NO change — they read the lists A empties at source. If a future refactor moves the default-layer read elsewhere, this fix's blast radius needs re-checking.

**FIX D:**
- **D3 build-ordering trap:** `scoreNonBrowserApp` references `scoreRelevance(...isAllowed:)` (D4) and `ConfidenceGate.shouldEnforceOffTask(...isAllowed:)` (D5), which don't exist when D3 lands. Mitigation: land D3 with both `isAllowed` args OMITTED (defaults compile green), then re-thread them in D4/D5. Copying the final code verbatim into D3 fails the D3 build.
- **D4 interception assumption:** the fail-open rewrite is placed inside `finalize()` based on the in-file comment that "every return path goes through this." NOT exhaustively traced. The engineer MUST read `:592-612` and grep for `return Result(` / `return finalize(` inside `scoreRelevance` before trusting the `finalize` interception; if any conf:0 path returns without `finalize`, move the interception to `scoreWithMLX` or each return site.
- **D5 is arguably a behavior no-op:** the gate logic is identical for `isAllowed` true/false. The real ✅-vs-not divergence lives in D3's consumer branches. The param is plumbed for honesty/future-tuning per the contract; documented in the gate comment.
- **Standalone-test duplication drift:** `SafetySetSeedPlan` and `ConfidenceGate` bodies are copied into shim files. The copies can drift from the real sources; bodies are trivial one-liners and the app build is the real gate. Flagged so no one treats the green standalone test as proof the shipped code is right.
- **D3 neutral-tick no-goal path collides with FIX A/C semantics:** after C, a "No-goal + freeform text" commit sets `period.intention=text`, so `resolveScoringContext` returns non-nil — ✅ apps get SCORED, not neutral-ticked, in that case. The neutral-tick branch only fires for the TRUE no-intention case (No-goal + blank text). Correct per the shared predicate but depends on FIX C having landed first; build order B→C→A→D must be respected.
- **`appleEntertainmentBundleIds` survival:** D2 deletes `alwaysAllowedBundleIds` but MUST keep `appleEntertainmentBundleIds` (`:349`, used by the `com.apple.*` branch). The two sets are adjacent (`:346` vs `:349`) and easy to over-delete. Pin exact line ranges + the grep check.
- **Work-tick double-logging:** `startWorkTickTimer` logs its own assessment every tick; D3's relevant + fail-open branches also call `logAssessment` once before starting the timer. Mirrors the pre-existing relevant-app path so it's parity, not a regression — confirm the focus-score tally isn't inflated beyond the old always-allowed path.

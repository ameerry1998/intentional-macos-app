---
title: MVP Hourly Commitment Loop (S4) Implementation Plan
status: design
date: 2026-06-22
last_verified: 2026-06-22
spec: docs/superpowers/specs/2026-06-21-hourly-commitment-loop-design.md
---

# MVP Hourly Commitment Loop (S4) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make every focus session start from an explicit hourly commitment — a time-triggered full-screen wall fires whenever you're active but not in a committed hour; committing starts a real, timed focus session that earns break minutes via the reward that already exists.

**Architecture:** Reshape the existing planless gate (`FocusMonitor`) into a "Plan on the Fly" hourly wall driven by a new 3-state `PlanningMode`. Committing an hour starts a real timed `FocusModeController` session — **the session IS the commitment** (it already suppresses the wall and earns shared minutes), so `SegmentCommitmentStore` stays dormant for the MVP. A generalized expiry/warning timer shows a 1-minute "keep going +30" affordance then fires the wall at the end. "I'll plan later" grants a 30-minute reprieve, capped 3/day.

**Out of scope (deferred to the per-site fast-follow):** per-site daily time limits, the +/- earned-minute allocation cards, the activity-tracker domain-key fix, and cross-device commitment sync.

**Tech Stack:** Swift, AppKit/SwiftUI (macOS app), standalone `swiftc` test harnesses (NOT XCTest), WKWebView dashboard bridge.

---

> **Build order rationale.** Group A ships the `PlanningMode` enum + `PlanLaterReprieve` helpers + D6 (every other group reads `PlanningMode.current()` and the reprieve). Group D ships the expiry/extend primitives (`armSessionExpiryTimers`, `extendCurrentPeriod`, `fireHourlyWallNow`, the pill `TimerExtendData`) that Group C's commit flow references. Group C ships the commit-to-an-hour flow that calls `armSessionExpiryTimers`. Group B reshapes the planless gate (the `morningPlanUnsatisfied`/`checkPlanlessEscalation` reshape + the "I'll plan later" reprieve button) last, tying the wall to the mode + reprieve + commit flow. Tasks are renumbered 1..N in this order.
>
> **Build truth command (run after every code change; SourceKit "cannot find type" noise is expected — ignore):**
> ```
> xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5
> ```
> New `.swift` app files must be registered in `project.pbxproj`; standalone-`swiftc` test files (mirroring `ActivitySegmenterTests.swift`) must NOT.

---

## Phase 1 (Group A) — 3-State Planning Mode + D6 Auto-Start Disable

> Scope guardrail: Phase 1 delivers the `PlanningMode` enum + reprieve helpers (as a standalone, unit-tested file), flips `morningGateEnabled()` to the 3-state read, wires D6 (`.planOnTheFly` forces ask-to-start), and replaces the binary "Force morning planning" toggle with a 3-way control end-to-end (dashboard → bridge → UserDefaults → registerDefaults). It deliberately does **not** reshape the gate firing logic (`morningPlanUnsatisfied` / `checkPlanlessEscalation`) or wire the commit/expiry/extend/pill flow — those are Phases 4 and 2/3. The contract's reprieve helpers ARE built here (so the later gate-reshape phase can consume them) but are not yet read by the gate.

---

### Task 1: Create PlanningMode.swift (enum + back-compat current/set) — RED test

**Files:**
- Create: `Intentional/PlanningMode.swift`
- Create (test): `IntentionalTests/PlanningModeTests.swift`

Steps:

- [ ] Write the failing test harness first. Create `IntentionalTests/PlanningModeTests.swift` with the repo's standalone `@main` assert-style harness (mirrors `IntentionalTests/ActivitySegmenterTests.swift` — NOT XCTest). It exercises `current()` back-compat mapping by driving an injected `UserDefaults` suite. Full file:

```swift
// IntentionalTests/PlanningModeTests.swift
//
// Standalone test for PlanningMode + PlanLaterReprieve — the pure prefs/back-compat
// + per-day reprieve logic behind the 3-state planning gate. Compiled via:
//
//   swiftc -o /tmp/planning-mode-tests \
//     Intentional/PlanningMode.swift \
//     IntentionalTests/PlanningModeTests.swift \
//     && /tmp/planning-mode-tests
//
// No XCTest — the Intentional scheme is not wired for it. Mirrors
// IntentionalTests/ActivitySegmenterTests.swift.
import Foundation

var passed = 0
var failed = 0

func assertEqual<T: Equatable>(_ a: T, _ b: T, _ msg: String = "", file: String = #file, line: Int = #line) {
    if a == b { passed += 1 }
    else { failed += 1; print("  FAIL (\(file):\(line)): expected \(b), got \(a). \(msg)") }
}
func assertTrue(_ a: Bool, _ msg: String = "", file: String = #file, line: Int = #line) {
    if a { passed += 1 } else { failed += 1; print("  FAIL (\(file):\(line)): expected true, got false. \(msg)") }
}
func assertFalse(_ a: Bool, _ msg: String = "", file: String = #file, line: Int = #line) {
    if !a { passed += 1 } else { failed += 1; print("  FAIL (\(file):\(line)): expected false, got true. \(msg)") }
}
func test(_ name: String, _ body: () -> Void) { print("  ▸ \(name)"); body() }

// Fresh, isolated UserDefaults suite per case so keys never bleed between tests.
func freshDefaults(_ label: String) -> UserDefaults {
    let name = "planningmode.tests.\(label)"
    let d = UserDefaults(suiteName: name)!
    d.removePersistentDomain(forName: name)
    return d
}

@main
struct PlanningModeTests {
    static func main() {
        print("\n🧪 PlanningModeTests\n")

        test("absent planningMode + absent legacy Bool => planOnTheFly") {
            let d = freshDefaults("a")
            assertEqual(PlanningMode.current(defaults: d), .planOnTheFly)
        }

        test("absent planningMode + legacy Bool true => planOnTheFly") {
            let d = freshDefaults("b")
            d.set(true, forKey: "forceMorningPlanningEnabled")
            assertEqual(PlanningMode.current(defaults: d), .planOnTheFly)
        }

        test("absent planningMode + legacy Bool false => off") {
            let d = freshDefaults("c")
            d.set(false, forKey: "forceMorningPlanningEnabled")
            assertEqual(PlanningMode.current(defaults: d), .off)
        }

        test("explicit planningMode wins over legacy Bool") {
            let d = freshDefaults("d")
            d.set(true, forKey: "forceMorningPlanningEnabled") // legacy says on
            d.set("planAhead", forKey: "planningMode")          // explicit overrides
            assertEqual(PlanningMode.current(defaults: d), .planAhead)
        }

        test("set() round-trips through current()") {
            let d = freshDefaults("e")
            PlanningMode.set(.off, defaults: d)
            assertEqual(PlanningMode.current(defaults: d), .off)
            PlanningMode.set(.planOnTheFly, defaults: d)
            assertEqual(PlanningMode.current(defaults: d), .planOnTheFly)
        }

        test("garbage planningMode string falls back to legacy/default") {
            let d = freshDefaults("f")
            d.set("nonsense", forKey: "planningMode")
            assertEqual(PlanningMode.current(defaults: d), .planOnTheFly)
        }

        // ---- PlanLaterReprieve (injected day string keeps it deterministic) ----

        test("grantReprieve activates a 30-min window and decrements remaining") {
            let d = freshDefaults("g")
            var day = "2026-06-22"
            let r = PlanLaterReprieve(defaults: d, dayString: { day })
            assertEqual(r.remainingReprievesToday(), 3)
            assertFalse(r.reprieveActive())
            let now = Date(timeIntervalSince1970: 1_000_000)
            assertTrue(r.grantReprieve(now: now))
            assertTrue(r.reprieveActive(now: now.addingTimeInterval(60)))           // 1 min in: active
            assertFalse(r.reprieveActive(now: now.addingTimeInterval(31 * 60)))     // 31 min in: expired
            assertEqual(r.remainingReprievesToday(now: now), 2)
            _ = day // silence unused-write if compiler complains
        }

        test("daily cap of 3 — fourth grant on same day is refused") {
            let d = freshDefaults("h")
            let day = "2026-06-22"
            let r = PlanLaterReprieve(defaults: d, dayString: { day })
            let now = Date(timeIntervalSince1970: 2_000_000)
            assertTrue(r.grantReprieve(now: now))
            assertTrue(r.grantReprieve(now: now))
            assertTrue(r.grantReprieve(now: now))
            assertEqual(r.remainingReprievesToday(now: now), 0)
            assertFalse(r.grantReprieve(now: now), "4th grant same day refused")
        }

        test("day change resets the count to 0 before checking the cap") {
            let d = freshDefaults("i")
            var day = "2026-06-22"
            let r = PlanLaterReprieve(defaults: d, dayString: { day })
            let now = Date(timeIntervalSince1970: 3_000_000)
            assertTrue(r.grantReprieve(now: now))
            assertTrue(r.grantReprieve(now: now))
            assertTrue(r.grantReprieve(now: now))
            assertFalse(r.grantReprieve(now: now))      // capped on day 1
            day = "2026-06-23"                          // new local day
            assertEqual(r.remainingReprievesToday(now: now), 3, "count resets on day change")
            assertTrue(r.grantReprieve(now: now), "first grant of the new day succeeds")
            assertEqual(r.remainingReprievesToday(now: now), 2)
        }

        print("\n  \(passed) passed, \(failed) failed\n")
        if failed > 0 { print("❌ TESTS FAILED"); exit(1) }
        else { print("✅ ALL TESTS PASSED"); exit(0) }
    }
}
```

- [ ] Run it and confirm it FAILS to compile (no `PlanningMode` / `PlanLaterReprieve` yet):
```bash
swiftc -o /tmp/planning-mode-tests \
  Intentional/PlanningMode.swift \
  IntentionalTests/PlanningModeTests.swift && /tmp/planning-mode-tests
```
Expected: `error: no such file or directory: 'Intentional/PlanningMode.swift'` (RED). Good.

---

### Task 2: Implement PlanningMode.swift (enum + reprieve) — GREEN

**Files:**
- Create: `Intentional/PlanningMode.swift`

Steps:

- [ ] Create `Intentional/PlanningMode.swift` with the full implementation. `current()` reads `planningMode` first; if absent (or unparseable), maps the legacy `forceMorningPlanningEnabled` Bool (absent OR true => `.planOnTheFly`; explicit false => `.off`). `current(defaults:)` and `set(_:defaults:)` take an injectable `UserDefaults` for the harness; production call sites use the no-arg overloads. `PlanLaterReprieve` takes an injectable `dayString` closure (production default = `FocusModeController.todayLocalDateString`) so the unit test stays standalone — mirrors the `ActivitySegmenter(dayString:)` seam. Full file:

```swift
// Intentional/PlanningMode.swift
//
// Hourly-Commitment-Loop (Group A, 2026-06-22). Replaces the binary
// "Force morning planning" toggle with a 3-state preference:
//
//   • off          — no morning gate at all
//   • planAhead    — the legacy day-coverage gate (≥70% of waking hours planned)
//   • planOnTheFly  — commit-by-the-hour: the wall fires whenever you're out of
//                    session and not currently reprieved (gate reshape lands in a
//                    later group; this file only owns the preference + reprieve).
//
// Back-compat: existing installs only have the legacy Bool
// `forceMorningPlanningEnabled`. `current()` maps it the first time, until the
// user picks an explicit mode (which writes `planningMode`). We deliberately do
// NOT register a UserDefaults default for `planningMode` — a registered default
// would make `object(forKey:)` non-nil and skip the legacy mapping below.
import Foundation

enum PlanningMode: String, Codable {
    case off
    case planAhead
    case planOnTheFly

    private static let key = "planningMode"
    private static let legacyBoolKey = "forceMorningPlanningEnabled"

    /// Production accessor.
    static func current() -> PlanningMode { current(defaults: .standard) }

    /// Injectable for the standalone test harness.
    static func current(defaults: UserDefaults) -> PlanningMode {
        if let raw = defaults.string(forKey: key), let mode = PlanningMode(rawValue: raw) {
            return mode
        }
        // No explicit planningMode yet → map the legacy Bool.
        // Absent OR true  → planOnTheFly (the default posture).
        // Explicit false  → off.
        if defaults.object(forKey: legacyBoolKey) == nil { return .planOnTheFly }
        return defaults.bool(forKey: legacyBoolKey) ? .planOnTheFly : .off
    }

    static func set(_ mode: PlanningMode) { set(mode, defaults: .standard) }

    static func set(_ mode: PlanningMode, defaults: UserDefaults) {
        defaults.set(mode.rawValue, forKey: key)
    }
}

/// "I'll plan later" reprieve — a short, capped escape valve from the planless
/// wall. 30-minute window, max 3 grants per local day. Persisted in UserDefaults
/// keyed by the local day so a fresh day resets the count.
///
/// The gate reshape that *reads* `reprieveActive` lands in a later group; this
/// type is built now so that group can consume it without re-deriving the
/// per-day bookkeeping.
struct PlanLaterReprieve {
    static let reprieveDurationMinutes = 30
    static let reprieveDailyCap = 3

    private static let untilKey = "planLaterReprieveUntilEpoch"   // Double (epoch seconds)
    private static let dayKey   = "planLaterReprieveDay"          // String (yyyy-MM-dd)
    private static let countKey = "planLaterReprieveCount"        // Int

    private let defaults: UserDefaults
    private let dayString: () -> String

    /// `dayString` defaults to the app-wide local-day string; the test harness
    /// injects a deterministic closure (mirrors `ActivitySegmenter(dayString:)`).
    init(defaults: UserDefaults = .standard,
         dayString: @escaping () -> String = { FocusModeController.todayLocalDateString() }) {
        self.defaults = defaults
        self.dayString = dayString
    }

    /// True while an unexpired reprieve window is open.
    func reprieveActive(now: Date = Date()) -> Bool {
        let until = defaults.double(forKey: Self.untilKey)   // 0.0 when never set
        return until > now.timeIntervalSince1970
    }

    /// How many grants remain today (resets implicitly on a new local day).
    func remainingReprievesToday(now: Date = Date()) -> Int {
        let used = countForToday()
        return max(0, Self.reprieveDailyCap - used)
    }

    /// Opens a 30-min reprieve. Returns false (and changes nothing) if today's
    /// cap is already reached. On a new local day the count resets to 0 first.
    @discardableResult
    func grantReprieve(now: Date = Date()) -> Bool {
        let used = countForToday()
        guard used < Self.reprieveDailyCap else { return false }
        defaults.set(dayString(), forKey: Self.dayKey)
        defaults.set(used + 1, forKey: Self.countKey)
        let until = now.addingTimeInterval(TimeInterval(Self.reprieveDurationMinutes * 60))
        defaults.set(until.timeIntervalSince1970, forKey: Self.untilKey)
        return true
    }

    /// The reprieve count scoped to the *current* local day. If the stored day
    /// string is from a previous day (or absent), today's count is 0.
    private func countForToday() -> Int {
        let storedDay = defaults.string(forKey: Self.dayKey)
        guard storedDay == dayString() else { return 0 }
        return defaults.integer(forKey: Self.countKey)
    }
}
```

- [ ] Run the harness — expect GREEN. Note: the harness can't see `FocusModeController` (not compiled in), but it never hits that default because every test injects `dayString:`, and `current(defaults:)` is `UserDefaults`-only. The default-arg expression `FocusModeController.todayLocalDateString()` is only *referenced* if a call omits `dayString:` — which the harness never does — but Swift still type-checks the default expression, so we keep it behind the injectable param (compiles standalone because default args are only evaluated at call sites that omit them, and no harness call omits it; the unresolved symbol surfaces only if such a call exists). If swiftc errors on the unresolved `FocusModeController` symbol in the default expression, fix by compiling with a 1-line shim file:
```bash
printf 'enum FocusModeController { static func todayLocalDateString() -> String { "" } }\n' > /tmp/fmc_shim.swift
swiftc -o /tmp/planning-mode-tests /tmp/fmc_shim.swift \
  Intentional/PlanningMode.swift IntentionalTests/PlanningModeTests.swift && /tmp/planning-mode-tests
```
Expected final line: `✅ ALL TESTS PASSED`.

- [ ] Commit:
```bash
git add Intentional/PlanningMode.swift IntentionalTests/PlanningModeTests.swift
git commit -m "$(cat <<'EOF'
feat(A): PlanningMode 3-state pref + PlanLaterReprieve (GREEN)

PlanningMode {off, planAhead, planOnTheFly} with legacy
forceMorningPlanningEnabled back-compat mapping in current().
PlanLaterReprieve: 30-min window, 3/day cap, day-keyed reset.
Standalone swiftc harness; not yet read by the gate.

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>
EOF
)"
```

---

### Task 3: Register PlanningMode.swift in project.pbxproj

**Files:**
- Modify: `Intentional.xcodeproj/project.pbxproj` (4 insertion points — mirror the `ActivitySegmenter.swift` entries at lines 94, 254, 382, 668)

Steps:

- [ ] Add a stable file/build UUID pair following the repo's `BD000…` convention (use `BD00014000000000000001` for the file ref and `BD00014100000000000001` for the build file — confirm neither string already appears: `grep -c "BD0001400000000000000\|BD0001410000000000000" Intentional.xcodeproj/project.pbxproj` must print `0`). Insert the **PBXBuildFile** entry next to the ActivitySegmenter one (~line 94):
```
		BD00014100000000000001 /* PlanningMode.swift in Sources */ = {isa = PBXBuildFile; fileRef = BD00014000000000000001 /* PlanningMode.swift */; };
```
- [ ] Insert the **PBXFileReference** entry next to ActivitySegmenter's (~line 254):
```
		BD00014000000000000001 /* PlanningMode.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = PlanningMode.swift; sourceTree = "<group>"; };
```
- [ ] Add the file ref to the **group's children** array next to `ActivitySegmenter.swift` (~line 382):
```
				BD00014000000000000001 /* PlanningMode.swift */,
```
- [ ] Add the build file to the **Sources build phase** next to ActivitySegmenter's (~line 668):
```
				BD00014100000000000001 /* PlanningMode.swift in Sources */,
```
- [ ] Build truth — confirm the new file compiles into the target (ignore SourceKit "cannot find type" noise):
```bash
xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5
```
Expected: `** BUILD SUCCEEDED **`.
- [ ] Commit:
```bash
git add Intentional.xcodeproj/project.pbxproj
git commit -m "$(cat <<'EOF'
build(A): add PlanningMode.swift to project.pbxproj

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>
EOF
)"
```

---

### Task 4: Flip FocusMonitor.morningGateEnabled() to the 3-state read

**Files:**
- Modify: `Intentional/FocusMonitor.swift` (`morningGateEnabled()` at 666-671)

Steps:

- [ ] No unit test (private method on a large class; the harness can't instantiate FocusMonitor). The "test" is the build + a stated manual/VM check. Replace the body of `morningGateEnabled()` so the gate is enabled for both `.planAhead` and `.planOnTheFly`, disabled only for `.off`. This preserves today's firing behavior (the gate-firing reshape per contract #8 is Phase 4); it only changes *what disables the gate* from the legacy Bool to the 3-state pref. Replace:
```swift
    private func morningGateEnabled() -> Bool {
        // Default true; the toggle setting is registered in a later task. Until then
        // UserDefaults returns false unless registered — so default to true here.
        if UserDefaults.standard.object(forKey: "forceMorningPlanningEnabled") == nil { return true }
        return UserDefaults.standard.bool(forKey: "forceMorningPlanningEnabled")
    }
```
with:
```swift
    private func morningGateEnabled() -> Bool {
        // 3-state planning pref (Group A, 2026-06-22). The gate is engaged for
        // planAhead (legacy 0.70 day-coverage check) and planOnTheFly
        // (commit-by-the-hour); only .off disables it. PlanningMode.current()
        // maps the legacy `forceMorningPlanningEnabled` Bool for installs that
        // never picked an explicit mode, so existing users keep their setting.
        return PlanningMode.current() != .off
    }
```
> Note: Phase 4 (Task 33) re-applies an equivalent body to this method with an expanded comment when it branches `morningPlanUnsatisfied()`. The bodies are functionally identical (`PlanningMode.current() != .off`); Phase 4's edit is a no-op-equivalent re-statement co-located with the predicate reshape. If Phase 4's `old_string` no longer matches because of this edit, use the body above as the match target.
- [ ] Build truth:
```bash
xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5
```
Expected: `** BUILD SUCCEEDED **`.
- [ ] Manual/VM check (state, do not run on the host desktop): with `planningMode` unset and legacy Bool absent, `morningGateEnabled()` returns true (default `.planOnTheFly`); with `planningMode = "off"`, returns false. Verify by setting the key via the dashboard control (built two tasks below) in the VM and confirming the planless wall stops/starts engaging.
- [ ] Commit:
```bash
git add Intentional/FocusMonitor.swift
git commit -m "$(cat <<'EOF'
feat(A): morningGateEnabled reads PlanningMode (off disables)

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>
EOF
)"
```

---

### Task 5: D6 — StrictPromptBlockStartPolicy + selection branch (planOnTheFly forces ask-to-start)

**Files:**
- Modify: `Intentional/BlockStartPolicy.swift` (add `StrictPromptBlockStartPolicy` after `StrictBlockStartPolicy`; branch in `activeBlockStartPolicy(for:)` at 77-81)

Steps:

- [ ] Add a new policy struct that ALWAYS returns `.prompt` (the existing `GentleBlockStartPolicy` auto-starts when the user is active — under `.planOnTheFly` we must prompt even then, so a scheduled block never silently engages enforcement; the user commits the hour deliberately). Insert this struct immediately after the closing brace of `StrictBlockStartPolicy` (after line 71):
```swift

/// D6 (planOnTheFly, 2026-06-22). When the user has chosen "plan on the fly",
/// a scheduled block's arrival must NEVER hard auto-start — even if they're
/// active at the computer. The session *is* the commitment, so starting one is
/// always a deliberate act. This policy unconditionally prompts; the call site
/// shows the ask-to-start affordance instead of engaging enforcement.
struct StrictPromptBlockStartPolicy: BlockStartPolicy {
    func decide(_ context: BlockStartContext) -> BlockStartDecision {
        return .prompt
    }
}
```
- [ ] Add the one-line selection branch in `activeBlockStartPolicy(for:)`. Replace:
```swift
func activeBlockStartPolicy(for context: BlockStartContext) -> BlockStartPolicy {
    // v1: gentle only. (Future: inspect strict-mode flag / skip streak /
    // deadline here and return StrictBlockStartPolicy() when warranted.)
    return GentleBlockStartPolicy()
}
```
with:
```swift
func activeBlockStartPolicy(for context: BlockStartContext) -> BlockStartPolicy {
    // D6 (2026-06-22): in "plan on the fly", a scheduled block must ask-to-start,
    // never hard auto-start — the focus session is the user's commitment, so it's
    // always opt-in. Otherwise fall back to the gentle policy (auto-start when the
    // user is already active, prompt when they've walked away).
    if PlanningMode.current() == .planOnTheFly {
        return StrictPromptBlockStartPolicy()
    }
    return GentleBlockStartPolicy()
}
```
- [ ] Build truth:
```bash
xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5
```
Expected: `** BUILD SUCCEEDED **`.
- [ ] Manual/VM check (state): with `planningMode = "planOnTheFly"`, fire a locally-scheduled block while actively typing — the ask-to-start prompt appears (no silent enforcement). With `planningMode = "planAhead"`, the same scenario auto-starts (gentle policy, user active). Drive in the VM only.
- [ ] Commit:
```bash
git add Intentional/BlockStartPolicy.swift
git commit -m "$(cat <<'EOF'
feat(A,D6): planOnTheFly forces ask-to-start on scheduled blocks

StrictPromptBlockStartPolicy (always .prompt) selected in
activeBlockStartPolicy when PlanningMode.current()==.planOnTheFly.

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>
EOF
)"
```

---

### Task 6: Bridge — SAVE_PLANNING_MODE handler + settings echo (Swift side)

**Files:**
- Modify: `Intentional/MainWindow.swift` (add `case "SAVE_PLANNING_MODE"` near `SAVE_FORCE_MORNING_PLANNING` at 633-646; add settings echo near line 1198)

Steps:

- [ ] Add the bridge case. It writes the mode via `PlanningMode.set`, and re-checks `forceMorningPlanningLockEngaged()` server-side for *loosening* directions (toward `.off`, or `planOnTheFly → planAhead`) so a crafted bridge message can't bypass Strict Mode even though the JS gate already intercepts. Tightening (`off → planAhead/planOnTheFly`, `planAhead → planOnTheFly`) is always allowed. Insert immediately after the `SAVE_FORCE_MORNING_PLANNING` case (after its closing `}` at line 646):
```swift
        case "SAVE_PLANNING_MODE":
            // 3-state planning pref (Group A). Loosening directions (toward Off, or
            // planOnTheFly → planAhead) are partner-gated under Strict Mode — same
            // window as block-rule loosening (forceMorningPlanningLockEngaged()).
            // The JS strict gate already intercepts, but we re-check here so a
            // crafted bridge message can't bypass it. Tightening is always free.
            if let raw = body["mode"] as? String, let next = PlanningMode(rawValue: raw) {
                let current = PlanningMode.current()
                let rank: [PlanningMode: Int] = [.off: 0, .planAhead: 1, .planOnTheFly: 2]
                let isLoosening = (rank[next] ?? 0) < (rank[current] ?? 0)
                if isLoosening && forceMorningPlanningLockEngaged() {
                    appDelegate?.postLog("🔒 SAVE_PLANNING_MODE(\(raw)) refused — strict, no unlock window")
                    callJS("typeof showToast === 'function' && showToast('Strict Mode — loosening planning needs a partner code', 'error')")
                    callJS("if (typeof hydratePlanningMode === 'function') hydratePlanningMode('\(current.rawValue)');")
                    return
                }
                PlanningMode.set(next)
                appDelegate?.postLog("🗓️ SAVE_PLANNING_MODE: mode=\(raw)")
            }
```
- [ ] Add the settings echo so the dashboard hydrates the control on load. Insert immediately after the existing `forceMorningPlanningEnabled` echo (after line 1198):
```swift
        result["planningMode"] = PlanningMode.current().rawValue
```
- [ ] Build truth:
```bash
xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5
```
Expected: `** BUILD SUCCEEDED **`.
- [ ] Commit:
```bash
git add Intentional/MainWindow.swift
git commit -m "$(cat <<'EOF'
feat(A): SAVE_PLANNING_MODE bridge + settings echo (strict-gated loosen)

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>
EOF
)"
```

---

### Task 7: AppDelegate — do NOT register planningMode (keep legacy mapping live)

**Files:**
- Modify: `Intentional/AppDelegate.swift` (registerDefaults block, ~398-403) — comment only

Steps:

- [ ] This is a guardrail step, not a behavior change. Registering a default for `planningMode` would make `defaults.object(forKey: "planningMode")` non-nil, which would skip the legacy `forceMorningPlanningEnabled` mapping in `PlanningMode.current()` and break back-compat for existing users. Leave the existing `forceMorningPlanningEnabled: true` line untouched (harmless — `current()` checks `planningMode` first) and add a comment documenting why `planningMode` is intentionally absent. Replace:
```swift
            // Morning Planning Gate (2026-06-18): full-screen plan-your-day takeover
            // on first use after wake; browsers stay locked until a substantive day
            // plan is committed. Default ON (FocusMonitor.morningGateEnabled treats an
            // unregistered key as true; registering keeps the two in sync).
            "forceMorningPlanningEnabled": true,
```
with:
```swift
            // Morning Planning Gate (2026-06-18): full-screen plan-your-day takeover
            // on first use after wake; browsers stay locked until a substantive day
            // plan is committed. Default ON. Group A (2026-06-22) layered the 3-state
            // PlanningMode on top: we intentionally do NOT register a `planningMode`
            // default here — a registered default would make object(forKey:) non-nil
            // and skip PlanningMode.current()'s legacy-Bool back-compat mapping, so
            // existing installs would lose their saved on/off choice. current() owns
            // the fallback; this legacy key is its back-compat source.
            "forceMorningPlanningEnabled": true,
```
- [ ] Build truth:
```bash
xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5
```
Expected: `** BUILD SUCCEEDED **`.
- [ ] Commit:
```bash
git add Intentional/AppDelegate.swift
git commit -m "$(cat <<'EOF'
docs(A): document why planningMode is not registerDefaults'd

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>
EOF
)"
```

---

### Task 8: AppDelegate — add the `planLaterReprieve` stored property (consumed by Phases 2/4)

> **Consistency fix (added during assembly).** Groups B, C, and D all reference `AppDelegate.planLaterReprieve`, but no group's tasks actually create the stored property — Group A only defines the `PlanLaterReprieve` *type*. This task creates the accessor in Phase 1 so every downstream phase compiles. Without it, Phase 2/4's `appDelegate?.planLaterReprieve.reprieveActive(...)` and Phase 1-consumed reprieve calls fail with "value of type 'AppDelegate' has no member 'planLaterReprieve'".

**Files:**
- Modify: `Intentional/AppDelegate.swift` (add a stored property near the other store/manager properties, e.g. just after `focusModeController` at line 35)

Steps:

- [ ] No unit test (a plain stored property; covered by the build + the downstream phases that read it). Add the property. In `Intentional/AppDelegate.swift`, immediately after the `focusModeController` declaration (line 35), insert:
```swift
    /// Hourly Commitment Loop (Group A, 2026-06-22). The shared "I'll plan later"
    /// reprieve store — a 30-min, max-3/day escape valve from the Plan-on-the-Fly
    /// wall. Production uses the default `dayString` (FocusModeController's local-day
    /// string). Read by FocusMonitor.morningPlanUnsatisfied() (suppress the wall
    /// while active) and showPlanlessGate() (grant / count remaining); see Phases 2/4.
    let planLaterReprieve = PlanLaterReprieve()
```
- [ ] Build truth:
```bash
xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5
```
Expected: `** BUILD SUCCEEDED **`.
- [ ] Commit:
```bash
git add Intentional/AppDelegate.swift
git commit -m "$(cat <<'EOF'
feat(A): AppDelegate.planLaterReprieve shared reprieve store

Stored property consumed by the Phase 2 gate reshape (suppress wall while
reprieved) and the Phase 2 'I'll plan later' button (grant / count remaining).

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>
EOF
)"
```

---

### Task 9: Dashboard — replace binary toggle with 3-way control (UI + JS + strict gate)

**Files:**
- Modify: `Intentional/dashboard.html` (toggle markup 5505-5514; JS handler 6576-6596; hydration 6731-6733)

Steps:

- [ ] Replace the "Force morning planning" toggle `setting-row` (markup at 5505-5514) with a 3-way segmented control. Replace:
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
with:
```html
        <div class="setting-row" style="padding:4px 16px 14px; flex-direction:column; align-items:stretch; gap:10px;">
          <div style="flex:1;">
            <div class="setting-label">Planning mode</div>
            <div class="setting-desc">Off = no planning gate. Plan ahead = a full-screen "plan your day" appears until most of your day is scheduled. Plan on the fly = commit your work an hour at a time; the wall appears whenever you're not in a session.</div>
          </div>
          <div class="seg-control" id="planning-mode-seg" role="radiogroup" aria-label="Planning mode" style="display:flex; gap:6px;">
            <button type="button" class="seg-btn" data-mode="off" onclick="onPlanningModeSelect('off')">Off</button>
            <button type="button" class="seg-btn" data-mode="planAhead" onclick="onPlanningModeSelect('planAhead')">Plan ahead</button>
            <button type="button" class="seg-btn" data-mode="planOnTheFly" onclick="onPlanningModeSelect('planOnTheFly')">Plan on the fly</button>
          </div>
        </div>
        <style>
          #planning-mode-seg .seg-btn { flex:1; padding:8px 10px; border-radius:8px; border:1px solid var(--border, rgba(255,255,255,0.12)); background:transparent; color:var(--text-secondary, #aaa); font-size:13px; cursor:pointer; transition:background .12s, color .12s, border-color .12s; }
          #planning-mode-seg .seg-btn[aria-checked="true"] { background:var(--accent, #F38B5C); color:#1a1119; border-color:var(--accent, #F38B5C); font-weight:600; }
        </style>
```
- [ ] Replace the `onForceMorningPlanningToggle` JS (6576-6596) with the 3-way handler + hydration helper. It applies the strict-loosening gate: moving toward Off, or `planOnTheFly → planAhead`, is a loosening action — when strict+locked, revert (re-hydrate the prior mode) and route to the partner-unlock sheet; otherwise persist via `SAVE_PLANNING_MODE`. Replace:
```javascript
// Morning Planning Gate feature toggle. Persists via SAVE_FORCE_MORNING_PLANNING →
// UserDefault `forceMorningPlanningEnabled` → read by FocusMonitor.morningGateEnabled().
// Disabling is a loosening action: under Strict Mode (no active unlock window) we
// revert the toggle and route into the partner-unlock flow. The Swift handler
// (SAVE_FORCE_MORNING_PLANNING) is the real enforcement; this is the UX.
function onForceMorningPlanningToggle(enabled) {
  if (!enabled) {
    var s = window._strictModeState || {};
    if (s.enabled && !s.isUnlocked) {
      var t = document.getElementById('force-morning-planning-toggle');
      if (t) t.checked = true;
      sendMessage({ type: 'OPEN_PARTNER_UNLOCK_SHEET', purpose: 'morning_planning' });
      return;
    }
  }
  sendMessage({ type: 'SAVE_FORCE_MORNING_PLANNING', enabled: !!enabled });
  if (typeof showToast === 'function') {
    showToast(enabled ? 'Morning planning: ON' : 'Morning planning: OFF');
  }
}
window.onForceMorningPlanningToggle = onForceMorningPlanningToggle;
```
with:
```javascript
// 3-state Planning Mode control (Group A, 2026-06-22). Persists via
// SAVE_PLANNING_MODE → UserDefault `planningMode` → PlanningMode.current(),
// read by FocusMonitor.morningGateEnabled() + BlockStartPolicy (D6).
// Loosening directions (toward Off, or planOnTheFly → planAhead) are
// partner-gated under Strict Mode — same window as rules loosening. The Swift
// SAVE_PLANNING_MODE handler re-checks server-side; this is the UX layer.
var PLANNING_MODE_RANK = { off: 0, planAhead: 1, planOnTheFly: 2 };
var _planningModeCurrent = 'planOnTheFly';

function hydratePlanningMode(mode) {
  if (!PLANNING_MODE_RANK.hasOwnProperty(mode)) mode = 'planOnTheFly';
  _planningModeCurrent = mode;
  var seg = document.getElementById('planning-mode-seg');
  if (!seg) return;
  var btns = seg.querySelectorAll('.seg-btn');
  for (var i = 0; i < btns.length; i++) {
    var on = btns[i].getAttribute('data-mode') === mode;
    btns[i].setAttribute('aria-checked', on ? 'true' : 'false');
  }
}
window.hydratePlanningMode = hydratePlanningMode;

function onPlanningModeSelect(mode) {
  if (!PLANNING_MODE_RANK.hasOwnProperty(mode)) return;
  if (mode === _planningModeCurrent) return;
  var isLoosening = PLANNING_MODE_RANK[mode] < PLANNING_MODE_RANK[_planningModeCurrent];
  if (isLoosening) {
    var s = window._strictModeState || {};
    if (s.enabled && !s.isUnlocked) {
      hydratePlanningMode(_planningModeCurrent);   // revert the visual selection
      sendMessage({ type: 'OPEN_PARTNER_UNLOCK_SHEET', purpose: 'morning_planning' });
      if (typeof showToast === 'function') showToast('Locked by Strict Mode — ask your partner for the code to change this.', 'error');
      return;
    }
  }
  hydratePlanningMode(mode);   // optimistic; Swift re-hydrates on refusal
  sendMessage({ type: 'SAVE_PLANNING_MODE', mode: mode });
  if (typeof showToast === 'function') {
    var label = mode === 'off' ? 'Off' : (mode === 'planAhead' ? 'Plan ahead' : 'Plan on the fly');
    showToast('Planning mode: ' + label);
  }
}
window.onPlanningModeSelect = onPlanningModeSelect;
```
- [ ] Update the settings-load hydration. Replace the old toggle hydration (6731-6733):
```javascript
      var fmpToggle = document.getElementById('force-morning-planning-toggle');
      if (fmpToggle && typeof data.forceMorningPlanningEnabled === 'boolean') {
        fmpToggle.checked = data.forceMorningPlanningEnabled;
```
with:
```javascript
      if (typeof data.planningMode === 'string') {
        hydratePlanningMode(data.planningMode);
```
- [ ] Verify the brace/closing structure of the replaced hydration block is still balanced (the old snippet's trailing `}` for the `if (fmpToggle …)` block must be removed too — read the 3 lines that followed 6733 before editing and drop the now-orphaned closing brace if present).
- [ ] Build truth (dashboard.html is bundled; a build confirms it's copied):
```bash
xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5
```
Expected: `** BUILD SUCCEEDED **`.
- [ ] Manual/VM check (drive the REAL dashboard in the Tart VM per the testing rule — NOT on the host): open Settings → Planning prompt. Confirm: (1) the 3 segments render and the current mode is highlighted; (2) selecting `Off` from `planOnTheFly` with Strict Mode ON + no unlock window reverts the selection and opens the partner-unlock sheet; (3) selecting `planOnTheFly` from `off` (tightening) persists with no gate; (4) reloading the dashboard re-hydrates the saved mode (settings echo round-trips). Capture screenshots.
- [ ] Commit:
```bash
git add Intentional/dashboard.html
git commit -m "$(cat <<'EOF'
feat(A): 3-way Planning Mode control in dashboard (strict-gated loosen)

Replaces the binary Force-morning-planning toggle. Off/Plan ahead/
Plan on the fly persist via SAVE_PLANNING_MODE; loosening directions
(toward Off, or planOnTheFly->planAhead) route to partner-unlock under
Strict Mode and are re-checked server-side.

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>
EOF
)"
```

---

### Task 10: Regression sweep — confirm no stranded references to the old toggle

**Files:**
- Read-only check across `Intentional/`

Steps:

- [ ] Confirm the only remaining references to the removed JS symbol / element id are intentional (the Swift `SAVE_FORCE_MORNING_PLANNING` case is kept as the legacy back-compat write path; the dashboard no longer calls it):
```bash
grep -rn "force-morning-planning-toggle\|onForceMorningPlanningToggle" Intentional/dashboard.html
```
Expected: **no matches** in dashboard.html (the element + handler are fully replaced). If any remain, remove them.
- [ ] Confirm `SAVE_FORCE_MORNING_PLANNING` still exists in MainWindow (kept — older bundled HTML or future callers may still send it; harmless legacy write) and that `SAVE_PLANNING_MODE` is present:
```bash
grep -n "SAVE_FORCE_MORNING_PLANNING\|SAVE_PLANNING_MODE\|planningMode" Intentional/MainWindow.swift
```
Expected: both cases present + the `result["planningMode"]` echo.
- [ ] Final build truth + re-run the unit harness to ensure nothing regressed:
```bash
xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5
printf 'enum FocusModeController { static func todayLocalDateString() -> String { "" } }\n' > /tmp/fmc_shim.swift
swiftc -o /tmp/planning-mode-tests /tmp/fmc_shim.swift Intentional/PlanningMode.swift IntentionalTests/PlanningModeTests.swift && /tmp/planning-mode-tests
```
Expected: `** BUILD SUCCEEDED **` and `✅ ALL TESTS PASSED`.
- [ ] No commit (read-only verification task) unless a stranded reference required a fix — in which case commit that fix with `fix(A): remove stranded force-morning-planning reference`.

---

## Phase 2 (Group D) — Committed-Session Expiry (1-min warning, Keep going +30, hard expiry re-fires the wall)

The committed FOCUS session (started in Phase 3 via `FocusModeController.activate(... scheduledEndAt:)`) needs three things at its `scheduledEndAt`: a 1-minute pill warning offering "Keep going +30", a hard expiry that deactivates and immediately re-fires the wall, and an extend path. All timers are owned by AppDelegate and keyed by the live period id; the pill affordance is a button rendered inside the EXISTING `.timer` body (no new PillMode); the wall is re-fired through a thin public method on FocusMonitor.

> **Why Phase 2 precedes Phase 3.** Phase 3's `AppDelegate.startCommittedHour` calls `armSessionExpiryTimers(periodId:endAt:)`, which is defined here. Building Phase 2 first means Phase 3 compiles cleanly. The wall re-fire (`fireHourlyWallNow`) lands here too but is harmless until Phase 4 reshapes the gate (it short-circuits on `morningGateEngaged()`).

Order within this phase: Task 11 (extendCurrentPeriod + its standalone test) → Task 12 (FocusMonitor.fireHourlyWallNow) → Task 13 (pill TimerExtendData + button + endsAt update) → Task 14 (AppDelegate arm/end/extend wiring) → Task 15 (documented VM check).

---

### Task 11: `FocusModeController.extendCurrentPeriod(toEnd:)` + standalone test

Rebuild the live `Period` with a new `scheduledEndAt` (Period fields are `let`), persist, return it. The period id and all other metadata are preserved so the already-armed timers (keyed by id) still match after extend.

**Files:**
- Modify: `Intentional/FocusModeController.swift` (add method after `deactivate(source:)`, ~line 347; uses private `saveToDisk()` at line 192 and `currentPeriod` at line 69 — both same-file accessible)
- Create (Test): `IntentionalTests/FocusModeControllerExtendTests.swift` (standalone swiftc harness, mirrors `IntentionalTests/ActivitySegmenterTests.swift:1-59`)

**Steps:**

- [ ] Write the failing standalone test. Create `IntentionalTests/FocusModeControllerExtendTests.swift`:
```swift
// IntentionalTests/FocusModeControllerExtendTests.swift
//
// Standalone test for FocusModeController.extendCurrentPeriod(toEnd:).
// Compiled via:
//
//   swiftc -o /tmp/fmc-extend-tests \
//     Intentional/FocusModeController.swift \
//     IntentionalTests/FocusModeControllerExtendTests.swift \
//     && /tmp/fmc-extend-tests
//
// No XCTest — the Intentional scheme is not wired for it. Uses the
// `stateDirectory:` test seam so it never touches the real Application
// Support state file.
import Foundation

var passed = 0
var failed = 0

func assertTrue(_ a: Bool, _ msg: String = "", file: String = #file, line: Int = #line) {
    if a { passed += 1 }
    else { failed += 1; print("  FAIL (\(file):\(line)): expected true, got false. \(msg)") }
}

func test(_ name: String, _ body: () -> Void) {
    print("  ▸ \(name)")
    body()
}

@main
struct FocusModeControllerExtendTests {
    static func main() {
        print("\n🧪 FocusModeControllerExtendTests\n")

        // Isolated temp state dir so we don't read/write the real install.
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("fmc-extend-\(UUID().uuidString)")

        test("extend moves scheduledEndAt forward, preserves period id") {
            let fmc = FocusModeController(stateDirectory: dir)
            let firstEnd = Date().addingTimeInterval(60 * 60)   // +1h
            fmc.activate(intention: "Ship Group D", intentionId: nil,
                         source: .manual, scheduledEndAt: firstEnd)
            let originalId = fmc.currentPeriod?.id
            assertTrue(originalId != nil, "session should be active after activate")

            let newEnd = firstEnd.addingTimeInterval(30 * 60)   // +30m
            let extended = fmc.extendCurrentPeriod(toEnd: newEnd)

            assertTrue(extended != nil, "extend should return the new period")
            assertTrue(extended?.id == originalId, "period id must be preserved on extend")
            assertTrue(extended?.scheduledEndAt == newEnd, "scheduledEndAt should be the new end")
            assertTrue(fmc.currentPeriod?.scheduledEndAt == newEnd, "live period reflects new end")
            assertTrue(fmc.currentPeriod?.intention == "Ship Group D", "intention preserved")
            assertTrue(fmc.currentPeriod?.source == .manual, "source preserved")
        }

        test("extend is a no-op (returns nil) when no session is active") {
            let dir2 = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("fmc-extend-off-\(UUID().uuidString)")
            let fmc = FocusModeController(stateDirectory: dir2)
            let result = fmc.extendCurrentPeriod(toEnd: Date().addingTimeInterval(600))
            assertTrue(result == nil, "extend with no active period returns nil")
        }

        print("\n\(passed) passed, \(failed) failed\n")
        // Clean up temp dirs (best-effort).
        try? FileManager.default.removeItem(at: dir)
        if failed > 0 { exit(1) }
    }
}
```

- [ ] Run it and expect FAIL (method does not exist yet — compile error is the RED):
```
swiftc -o /tmp/fmc-extend-tests Intentional/FocusModeController.swift IntentionalTests/FocusModeControllerExtendTests.swift && /tmp/fmc-extend-tests
```

- [ ] Add the minimal implementation. In `Intentional/FocusModeController.swift`, immediately after the closing brace of `deactivate(source:)` (line 347) and before `// MARK: Internal` (line 349), insert:
```swift
    /// Committed-session expiry (Group D): extend the live FOCUS period's end
    /// time. Period fields are `let`, so we rebuild the Period with the new
    /// `scheduledEndAt` — every other field (id, startedAt, intention, source,
    /// floor/dailyFocus/label) is carried forward unchanged so the timers armed
    /// against this period id still match after the extend. Persists to disk so
    /// an app restart mid-extension keeps the later end. Returns the rebuilt
    /// Period, or nil when there is no live period to extend.
    ///
    /// Deliberately does NOT call `notify()`: the state is still `.focus` and the
    /// intention is unchanged, so there's nothing to fan out. AppDelegate re-arms
    /// the warning/expiry timers and updates the pill end after calling this.
    @discardableResult
    func extendCurrentPeriod(toEnd newEnd: Date) -> Period? {
        guard let existing = currentPeriod else { return nil }
        let rebuilt = Period(
            id: existing.id,
            startedAt: existing.startedAt,
            intention: existing.intention,
            intentionId: existing.intentionId,
            source: existing.source,
            floorMinutes: existing.floorMinutes,
            dailyFocusId: existing.dailyFocusId,
            label: existing.label,
            scheduledEndAt: newEnd
        )
        currentPeriod = rebuilt
        saveToDisk()
        return rebuilt
    }
```

- [ ] Run the test and expect PASS:
```
swiftc -o /tmp/fmc-extend-tests Intentional/FocusModeController.swift IntentionalTests/FocusModeControllerExtendTests.swift && /tmp/fmc-extend-tests
```
Expect `2 passed (or more), 0 failed`.

- [ ] Verify the full app still builds:
```
xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5
```

- [ ] Commit:
```
git add Intentional/FocusModeController.swift IntentionalTests/FocusModeControllerExtendTests.swift
git commit -m "$(cat <<'EOF'
feat(D): FocusModeController.extendCurrentPeriod(toEnd:) + standalone test

Rebuilds the live Period with a new scheduledEndAt (Period fields are let),
preserving id + all metadata so timers keyed by period id still match. Used
by the committed-session "Keep going +30" path.

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>
EOF
)"
```

> Note: `IntentionalTests/FocusModeControllerExtendTests.swift` is a standalone swiftc harness — do NOT add it to `Intentional.xcodeproj/project.pbxproj` (it is run via the swiftc command above, exactly like `ActivitySegmenterTests.swift`).

---

### Task 12: `FocusMonitor.fireHourlyWallNow()` — thin public re-fire of the wall

`showPlanlessGate()` (FocusMonitor.swift:3347) and `morningGateEngaged()` (line 694) are both `private`. Expose a public method AppDelegate can call at expiry so the wall lands AT expiry (D12), not up to 60s later via the next planless-check tick.

**Files:**
- Modify: `Intentional/FocusMonitor.swift` (add public method directly above `private func showPlanlessGate()` at line 3347)

**Steps:**

- [ ] No unit test (UI/wiring — the "test" is build + the VM check in Task 15). Add the method. In `Intentional/FocusMonitor.swift`, immediately before `private func showPlanlessGate() {` (line 3347), insert:
```swift
    /// Committed-session expiry (Group D, D12): re-fire the planless wall AT the
    /// moment a committed session ends, instead of waiting up to 60s for the next
    /// `checkPlanlessEscalation()` tick. Only shows the takeover when the gate is
    /// actually engaged right now (`morningGateEngaged()` re-checks the wake/bedtime
    /// window, the morning-gate-enabled flag, and that we're out-of-session) — so
    /// it never pops the wall outside the configured window. The `showPlanlessGate()`
    /// `isShowing` guard prevents a double-show if one is already up.
    func fireHourlyWallNow() {
        guard morningGateEngaged() else {
            appDelegate?.postLog("⏱️ Committed session ended — gate not engaged, no wall")
            return
        }
        showPlanlessGate()
    }
```

- [ ] Verify the build:
```
xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5
```

- [ ] Commit:
```
git add Intentional/FocusMonitor.swift
git commit -m "$(cat <<'EOF'
feat(D): FocusMonitor.fireHourlyWallNow() — re-fire wall at committed-session expiry

Thin public entry that calls showPlanlessGate() only when morningGateEngaged().
Lets AppDelegate land the wall AT expiry (D12) rather than up to 60s later.

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>
EOF
)"
```

---

### Task 13: Pill — `TimerExtendData` + "Keep going +30" button + endsAt update

Add a `TimerExtendData { let onKeepGoing: () -> Void }` to the view model, a setter and an end-time updater on the controller, and render `Button("Keep going +30")` inside the EXISTING `.timer` body's stats row — shown only when `viewModel.isApproachingEnd` (set true by the tick when remaining ≤ 60s, DeepWorkTimerController.swift:469). No new PillMode. Mirrors the `StartPromptData` button pattern (line 96-101 struct, line 3049 button).

**Files:**
- Modify: `Intentional/DeepWorkTimerController.swift`
  - Add struct near `StartPromptData` (line 96-101)
  - Add `@Published var timerExtendData` near `startPromptData` (line 1138)
  - Add `setTimerExtend(_:)` + `updateEndsAt(intention:endsAt:)` near `showStartPrompt` (line 684) / public API (line 380-499)
  - Render button in the stats-row else-branch of `normalTimerContent` (line 1710-1726)

**Steps:**

- [ ] No isolated unit test (SwiftUI/wiring — verified by build + the Task 15 VM check). Add the data struct. In `Intentional/DeepWorkTimerController.swift`, immediately after the closing brace of `struct StartPromptData` (line 101), insert:
```swift

/// Committed-session expiry (Group D): the "Keep going +30" affordance shown
/// inside the EXISTING `.timer` pill body during the last 60s before a committed
/// session's scheduledEndAt. Set by AppDelegate when a committed session starts;
/// `onKeepGoing` extends the live period by 30 min and re-arms the expiry timers.
/// No new PillMode — the button only renders while `viewModel.isApproachingEnd`.
struct TimerExtendData {
    let onKeepGoing: () -> Void
}
```

- [ ] Add the published property. In `class DeepWorkTimerViewModel`, immediately after the `startPromptData` declaration (line 1138):
```swift

    // Committed-session expiry (Group D): "Keep going +30" affordance for the
    // last 60s of a committed session. nil for non-committed sessions / blocks.
    @Published var timerExtendData: TimerExtendData? = nil
```

- [ ] Add the controller methods. In `Intentional/DeepWorkTimerController.swift`, immediately after the closing brace of `func showStartPrompt(data:)` (line 693), insert:
```swift

    /// Committed-session expiry (Group D): attach (or clear) the "Keep going +30"
    /// affordance. Set when a committed session starts; cleared (nil) on dismiss
    /// or when the pill is rebuilt for a non-committed session.
    func setTimerExtend(_ data: TimerExtendData?) {
        viewModel?.timerExtendData = data
    }

    /// Committed-session expiry (Group D): move the pill's countdown end after a
    /// "+30" extension. `vm.endsAt` is a `let`, so we rebuild the pill via
    /// `show(intention:endsAt:)` (this restarts the 1s countdown against the new
    /// end and re-snaps the pill to top-right) and re-attach the extend affordance
    /// so the user can keep extending. Only meaningful while the `.timer` pill is up.
    func updateEndsAt(intention: String, endsAt: Date) {
        let extend = viewModel?.timerExtendData
        show(intention: intention, endsAt: endsAt)
        viewModel?.timerExtendData = extend
    }
```

- [ ] Render the button in the timer body. In `normalTimerContent`, the stats-row `else` branch (line 1710-1726) currently shows only the focus/breaks stats `HStack`. Replace that whole `else { ... }` block (lines 1710-1726) with the version that adds the extend button above the stats when approaching end:
```swift
            } else {
                // Committed-session expiry (Group D): last-60s "Keep going +30"
                // affordance. Rendered only when the tick has flagged
                // isApproachingEnd AND a committed session attached the closure.
                if viewModel.isApproachingEnd, let extend = viewModel.timerExtendData {
                    Button(action: { extend.onKeepGoing() }) {
                        Text("Keep going +30")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(goGreenBright.opacity(0.85))
                            .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 14)
                    .padding(.top, 5)
                }

                // Normal: stats row
                HStack {
                    Text(focusStatText)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(focusColor)

                    Spacer()

                    Text(breaksCoveredText)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(Color(red: 0.3, green: 0.8, blue: 0.5))
                }
                .padding(.horizontal, 14)
                .padding(.top, 6)
                .padding(.bottom, 8)
            }
```

- [ ] Verify the build (this proves the SwiftUI body compiles + `goGreenBright` is in scope — it is the same color used by the start-prompt Start button at line 3054):
```
xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5
```

- [ ] Commit:
```
git add Intentional/DeepWorkTimerController.swift
git commit -m "$(cat <<'EOF'
feat(D): pill "Keep going +30" affordance in the .timer body

TimerExtendData on the view model + setTimerExtend/updateEndsAt on the
controller; Button("Keep going +30") rendered in the existing .timer stats row
only while isApproachingEnd (last 60s). No new PillMode. updateEndsAt rebuilds
the countdown against the extended end (vm.endsAt is let).

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>
EOF
)"
```

---

### Task 14: AppDelegate — arm/expiry timers, endCommittedSession, keep-going extension wiring

Generalize `armScheduledBlockEndTimer` (AppDelegate.swift:2687-2715) into a committed-session pair keyed by periodId: a warning timer at `endAt - 60s` that attaches the pill "Keep going +30" affordance, and an expiry timer at `endAt` that ends the session AND re-fires the wall. The "keep going" closure extends the period and re-arms.

**Files:**
- Modify: `Intentional/AppDelegate.swift`
  - Add two timer dicts near `scheduledBlockEndTimers` (line 57)
  - Add `armSessionExpiryTimers` + `endCommittedSession` + `startKeepGoingExtension` after `armScheduledBlockEndTimer` (line 2715)
  - Invalidate the new dicts alongside `scheduledBlockEndTimers` (lines 964-965)

**Steps:**

- [ ] No isolated unit test (timers can't be unit-tested cleanly — covered by the Task 15 VM check). Add the timer dicts. In `Intentional/AppDelegate.swift`, immediately after the `scheduledBlockEndTimers` declaration (line 57), insert:
```swift
    /// Committed-session expiry (Group D), keyed by the live FocusModeController
    /// period id. `committedSessionWarningTimers` fires at endAt-60s to attach the
    /// pill "Keep going +30" affordance; `committedSessionExpiryTimers` fires at
    /// endAt to end the session + re-fire the wall. Both one-shot; both re-armed
    /// (old ones invalidated first) when the user extends via "+30".
    private var committedSessionWarningTimers: [UUID: Timer] = [:]
    private var committedSessionExpiryTimers: [UUID: Timer] = [:]
```

- [ ] Add the three methods. In `Intentional/AppDelegate.swift`, immediately after the closing brace of `armScheduledBlockEndTimer(block:endAt:)` (line 2715), insert:
```swift

    /// Committed-session expiry (Group D): arm a 1-minute warning + a hard expiry
    /// for a committed FOCUS session (the session IS the commitment — Group C
    /// started it via FocusModeController.activate(... scheduledEndAt:)). Both
    /// timers are keyed by the live period id and re-check that the same period is
    /// still live + still `.focus` before acting, mirroring armScheduledBlockEndTimer.
    /// Re-arming first invalidates any prior timers for this id (the "+30" path
    /// keeps the same period id, so the stale expiry would otherwise fire at the
    /// OLD end and end the session early).
    @MainActor
    private func armSessionExpiryTimers(periodId: UUID, endAt: Date) {
        // Invalidate any prior timers for this period (re-arm on extend).
        committedSessionWarningTimers[periodId]?.invalidate()
        committedSessionWarningTimers[periodId] = nil
        committedSessionExpiryTimers[periodId]?.invalidate()
        committedSessionExpiryTimers[periodId] = nil

        let expiryInterval = endAt.timeIntervalSinceNow
        guard expiryInterval > 0 else {
            // End already passed — end the committed session now.
            postLog("⏱️ Committed session end already passed — ending now")
            endCommittedSession(periodId: periodId)
            return
        }

        // ── Warning timer at endAt - 60s ──
        let warnInterval = max(0, expiryInterval - 60)
        let warnTimer = Timer.scheduledTimer(withTimeInterval: warnInterval, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                self.committedSessionWarningTimers[periodId] = nil
                guard self.focusModeController?.state == .focus,
                      self.focusModeController?.currentPeriod?.id == periodId else {
                    self.postLog("⏱️ Warning timer fired but committed session \(periodId) no longer live — ignoring")
                    return
                }
                // Attach the pill "Keep going +30" affordance; the tick flips
                // isApproachingEnd true within the last 60s, which reveals the button.
                self.focusMonitor?.deepWorkTimerController?.setTimerExtend(
                    DeepWorkTimerController.TimerExtendData(onKeepGoing: { [weak self] in
                        self?.startKeepGoingExtension()
                    })
                )
                self.postLog("⏱️ Committed session \(periodId) — 1-min warning, Keep going +30 offered")
            }
        }
        warnTimer.tolerance = 5
        RunLoop.main.add(warnTimer, forMode: .common)
        committedSessionWarningTimers[periodId] = warnTimer

        // ── Expiry timer at endAt ──
        let expiryTimer = Timer.scheduledTimer(withTimeInterval: expiryInterval, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                self.committedSessionExpiryTimers[periodId] = nil
                guard self.focusModeController?.state == .focus,
                      self.focusModeController?.currentPeriod?.id == periodId else {
                    self.postLog("⏱️ Expiry timer fired but committed session \(periodId) no longer live — ignoring")
                    return
                }
                self.endCommittedSession(periodId: periodId)
            }
        }
        expiryTimer.tolerance = 5
        RunLoop.main.add(expiryTimer, forMode: .common)
        committedSessionExpiryTimers[periodId] = expiryTimer
    }

    /// Committed-session expiry (Group D, D12): end a committed session AT its
    /// scheduledEndAt. Guarded — only acts if `periodId` is still the live `.focus`
    /// period. Deactivates with source `.manual` (the deactivate guard at
    /// FocusModeController only refuses `.schedule`-sourced deactivations, so a
    /// `.manual` end is always honored), then re-fires the wall immediately so it
    /// lands AT expiry instead of up to 60s later via the planless poll.
    @MainActor
    private func endCommittedSession(periodId: UUID) {
        guard focusModeController?.state == .focus,
              focusModeController?.currentPeriod?.id == periodId else {
            postLog("⏱️ endCommittedSession: \(periodId) no longer the live focus period — ignoring")
            return
        }
        // Clear any still-pending timers for this period (defensive).
        committedSessionWarningTimers[periodId]?.invalidate()
        committedSessionWarningTimers[periodId] = nil
        committedSessionExpiryTimers[periodId]?.invalidate()
        committedSessionExpiryTimers[periodId] = nil
        // Drop the pill's "+30" affordance before the session ends.
        focusMonitor?.deepWorkTimerController?.setTimerExtend(nil)

        postLog("⏱️ Committed session \(periodId) reached its end — deactivating + firing wall")
        focusModeController?.deactivate(source: .manual)
        // D12: land the wall AT expiry, not up to 60s later via the poll.
        focusMonitor?.fireHourlyWallNow()
    }

    /// Committed-session expiry (Group D): "Keep going +30" handler. Extends the
    /// live period by 30 min (preserving its id), re-arms the warning/expiry
    /// timers against the new end, and slides the pill countdown forward.
    @MainActor
    private func startKeepGoingExtension() {
        guard let period = focusModeController?.currentPeriod,
              let currentEnd = period.scheduledEndAt else {
            postLog("⏱️ Keep going +30: no committed session with an end to extend — ignoring")
            return
        }
        let newEnd = currentEnd.addingTimeInterval(30 * 60)
        guard let extended = focusModeController?.extendCurrentPeriod(toEnd: newEnd) else {
            postLog("⏱️ Keep going +30: extendCurrentPeriod returned nil — ignoring")
            return
        }
        armSessionExpiryTimers(periodId: extended.id, endAt: newEnd)
        let title = extended.intention ?? "Focus"
        focusMonitor?.deepWorkTimerController?.updateEndsAt(intention: title, endsAt: newEnd)
        postLog("⏱️ Committed session \(extended.id) extended +30 → \(newEnd)")
    }
```

- [ ] Invalidate the new dicts on the same teardown path as `scheduledBlockEndTimers`. At AppDelegate.swift:964-965 the code currently reads:
```swift
                self.scheduledBlockEndTimers.values.forEach { $0.invalidate() }
                self.scheduledBlockEndTimers.removeAll()
```
Replace it with:
```swift
                self.scheduledBlockEndTimers.values.forEach { $0.invalidate() }
                self.scheduledBlockEndTimers.removeAll()
                self.committedSessionWarningTimers.values.forEach { $0.invalidate() }
                self.committedSessionWarningTimers.removeAll()
                self.committedSessionExpiryTimers.values.forEach { $0.invalidate() }
                self.committedSessionExpiryTimers.removeAll()
```

- [ ] Verify the build (confirms `DeepWorkTimerController.TimerExtendData`, `setTimerExtend`, `updateEndsAt`, `fireHourlyWallNow`, `extendCurrentPeriod` all resolve from Tasks 11-13):
```
xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5
```

- [ ] Commit:
```
git add Intentional/AppDelegate.swift
git commit -m "$(cat <<'EOF'
feat(D): AppDelegate committed-session expiry timers + endCommittedSession + keep-going

armSessionExpiryTimers(periodId:endAt:) arms a 1-min warning (attaches the pill
"Keep going +30") and a hard expiry (ends + re-fires the wall at expiry, D12),
both keyed by the live period id and re-checked before firing. startKeepGoingExtension
extends the period +30, re-arms, and slides the pill countdown. Mirrors
armScheduledBlockEndTimer; teardown invalidates the new dicts.

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>
EOF
)"
```

> Note: `armSessionExpiryTimers(periodId:endAt:)` is the public-to-Phase-3 entry point — Phase 3's commit flow calls `focusModeController.activate(... scheduledEndAt: end)` then `armSessionExpiryTimers(periodId: <new period id>, endAt: end)`. The new period's id is `focusModeController.currentPeriod?.id` right after `activate`. No change needed here for that — it's wired by Phase 3. (`armSessionExpiryTimers` is `private` to AppDelegate; Phase 3's `startCommittedHour` is itself an AppDelegate method, so the private access is fine.)

---

### Task 15: Documented VM verification (warning → keep-going → expiry → wall)

Timers and the full-screen wall can't be unit-tested cleanly and MUST NOT run on the user's real desktop (per the "test in the VM, not local" rule). This task records the manual cycle to run in the Tart VM.

> **Sequencing note.** The full expiry → wall behavior is only observable end-to-end once Phase 3 (the commit flow that starts the session) and Phase 4 (the gate reshape that makes the wall fire in planOnTheFly) have landed. Within Phase 2, verify the timer/pill mechanics via the log lines + a manually-started `.manual` session; defer the full "wall lands at expiry" leg to the Phase 4 VM check (Task 36) where the gate is reshaped.

**Files:**
- None (verification only — no code; do NOT write a findings `.md`).

**Steps:**

- [ ] Build the Debug app and launch it in the VM dev instance (per `scripts/dev-launch.sh`; the VM, never Ameer's host):
```
xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5
```

- [ ] In the VM, temporarily shorten the commit duration for the test (Phase 3 uses 60 min). For a fast cycle, set the duration override Phase 3 exposes, OR start a committed session and edit the on-disk end. Minimal path that exercises THIS group only: start a committed session, then verify the timers by watching `/tmp/intentional-fresh.log` for `⏱️ Committed session <id> — 1-min warning, Keep going +30 offered` and `⏱️ Committed session <id> reached its end`.

- [ ] WARNING: with ~60s left, confirm the pill shows the amber countdown AND a green "Keep going +30" button appears (isApproachingEnd true). Screenshot.

- [ ] KEEP GOING: click "Keep going +30". Confirm the countdown jumps up by 30:00, the button disappears (no longer in last 60s), and the log shows `extended +30`. Screenshot.

- [ ] EXPIRY: let the (next) end pass without clicking. Confirm the session deactivates (pill drops out of `.timer`) AND the full-screen planless wall appears immediately (within ~1s, not 60s) — provided the VM clock is inside the configured wake/bedtime window and the morning gate is enabled. Screenshot the wall.

- [ ] EDGE: confirm that if you click "Keep going +30" and the session is later ended manually before the new end, the stale expiry timer does NOT re-fire a wall (it guards on the live period id). Check the log for `no longer live — ignoring`.

- [ ] Restore: end the test session, remove any duration override, and confirm no committed-expiry timers leak (the menubar quit path invalidates both dicts).

---

## Phase 3 (Group C) — "Commit to an hour" flow (chip picker + real timed focus session)

**Architectural choice (justification, 1 line each):**
- **Extend `PlanlessGateOverlay` rather than build a new overlay.** It already owns the load-bearing non-skippable multi-screen window setup, `isShowing` stacking guard, and focus activation; a new overlay would duplicate all of that and risk a skippable wall. The chip row + Start renders inside the existing card when `commitChips` is non-empty (planOnTheFly), otherwise the legacy two-button layout shows unchanged.
- **Chip source = `IntentionStore.shared.active()` (async actor read), pre-fetched in `showPlanlessGate()` before constructing the overlay.** The selection logic is extracted to a pure `CommitChipsBuilder` so it gets a real standalone unit test compiled against the actual `Intention` type.

> **Depends on Phase 1** (`PlanningMode`) and **Phase 2** (`AppDelegate.armSessionExpiryTimers`). `startCommittedHour` references `armSessionExpiryTimers`; with Phase 2 landed, Phase 3 builds cleanly.

---

### Task 16: `CommitChipsBuilder` — pure this-week weekly-goal → chip mapping (RED)

**Files:**
- Create: `Intentional/CommitChipsBuilder.swift`
- Create test: `IntentionalTests/CommitChipsBuilderTests.swift`
- Modify: `Intentional.xcodeproj/project.pbxproj` (add `CommitChipsBuilder.swift` to the Intentional target — do this in Task 17's commit; the test compiles it standalone via swiftc so the project membership isn't needed to run the test)

**Steps:**

- [ ] Write the failing test file `IntentionalTests/CommitChipsBuilderTests.swift`. It compiles `Intention.swift` + `CommitChipsBuilder.swift` together (both typecheck standalone — verified). Full content:

```swift
// IntentionalTests/CommitChipsBuilderTests.swift
//
// Standalone test for CommitChipsBuilder — the pure "which Weekly Goals become
// commit chips for the next hour" selector behind Group C's commit flow.
// Compiled via:
//
//   swiftc -o /tmp/commit-chips-tests \
//     Intentional/Intention.swift \
//     Intentional/CommitChipsBuilder.swift \
//     IntentionalTests/CommitChipsBuilderTests.swift \
//     && /tmp/commit-chips-tests
//
// Mirrors ActivitySegmenterTests harness (no XCTest).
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

// Minimal Intention builder for tests.
func goal(_ name: String, week: String?, status: GoalStatus = .planned, deleted: Bool = false) -> Intention {
    Intention(
        id: UUID(),
        name: name,
        status: status,
        weekOf: week,
        deletedAt: deleted ? Date() : nil
    )
}

let thisWeek = "2026-06-22"   // ISO Monday
let lastWeek = "2026-06-15"

print("CommitChipsBuilder")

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

test("empty when no goals this week") {
    let chips = CommitChipsBuilder.chips(from: [goal("Old", week: lastWeek)], weekOf: thisWeek)
    assertEqual(chips.count, 0)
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
```

- [ ] Run it, expect compile FAIL (CommitChipsBuilder undefined):
```
swiftc -o /tmp/commit-chips-tests Intentional/Intention.swift Intentional/CommitChipsBuilder.swift IntentionalTests/CommitChipsBuilderTests.swift && /tmp/commit-chips-tests
```
(Note: `GoalStatus.inProgress` is the correct Swift identifier — confirmed in `Intentional/Intention.swift:27` the enum declares `case inProgress = "in_progress"`. **Read `Intentional/Intention.swift:25-31` before writing the impl** and use the declared identifiers as-is; the test's `.inProgress` matches the verified source.)

---

### Task 17: `CommitChipsBuilder` minimal impl (GREEN)

**Files:**
- Create: `Intentional/CommitChipsBuilder.swift`
- Modify: `Intentional.xcodeproj/project.pbxproj`

**Steps:**

- [ ] Write `Intentional/CommitChipsBuilder.swift`. Use the EXACT `GoalStatus` case identifiers from `Intentional/Intention.swift:25-31` (read it first — verified `inProgress`/`done`/`dropped` exist). Full content:

```swift
import Foundation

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
enum CommitChipsBuilder {
    static func chips(from intentions: [Intention],
                      weekOf: String,
                      now: Date = Date()) -> [(id: UUID, title: String)] {
        intentions
            .filter { $0.deletedAt == nil }
            .filter { $0.weekOf == weekOf }
            .filter { $0.status != .done && $0.status != .dropped }
            .map { (id: $0.id, title: $0.name) }
    }
}
```

- [ ] Run the test, expect PASS:
```
swiftc -o /tmp/commit-chips-tests Intentional/Intention.swift Intentional/CommitChipsBuilder.swift IntentionalTests/CommitChipsBuilderTests.swift && /tmp/commit-chips-tests
```
- [ ] Add `CommitChipsBuilder.swift` to `Intentional.xcodeproj/project.pbxproj` (PBXBuildFile + PBXFileReference + Sources build phase + group; use a fresh `BD000…` UUID pair confirmed absent via grep, mirroring Task 3). Verify the app still builds:
```
xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5
```
- [ ] Commit:
```
git add Intentional/CommitChipsBuilder.swift IntentionalTests/CommitChipsBuilderTests.swift Intentional.xcodeproj/project.pbxproj
git commit -m "$(cat <<'EOF'
feat(C): CommitChipsBuilder — this-week Weekly-Goal chip selector

Pure selector + standalone test. Picks this-ISO-week, non-deleted,
non-finished intentions and maps to (id, title) for the commit chip row.

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>
EOF
)"
```

---

### Task 18: Extend `PlanlessGateOverlay` to render a chip row + Start (commit mode)

**Files:**
- Modify: `Intentional/PlanlessGateOverlay.swift` (controller 14-71, view model 75-78, view 82-175)

This is a UI/wiring change with no unit test — the "test" is a build + a stated VM manual check.

> **Sequencing note (overlaps with Phase 4).** Phase 4 (Group B) ALSO edits `PlanlessGateOverlay.swift` to add the "I'll plan later" third button (`onPlanLater` + `reprievesLeftToday` + `noReprievesMessageVisible`). These edits are at different insertion points (Phase 3 = commit-mode chip layout + `commitContent`/`legacyContent` split + `FlowChips`; Phase 4 = a third button + reprieve state). Whichever phase runs second must re-read the current file and reconcile the `PlanlessGateViewModel` declaration (both phases add stored/published members to it — combine them, don't clobber). The combined view model ends up with: `onPlanMyDay`, `onTakeRealBreak`, `onPlanLater`, `commitChips`, `onCommit`, `@Published selectedChipIndex`, `@Published reprievesLeftToday`, `@Published noReprievesMessageVisible`. Build after merging.

**Steps:**

- [ ] Read `Intentional/PlanlessGateOverlay.swift` in full before editing.
- [ ] In the controller (`PlanlessGateOverlayController`), add the commit inputs + callback near the existing `onPlanMyDay`/`onTakeRealBreak` (after line 22):

```swift
    /// "Plan my day →" tapped.
    var onPlanMyDay: (() -> Void)?
    /// "Take a real break" tapped.
    var onTakeRealBreak: (() -> Void)?

    /// Group C commit mode. When non-empty (planOnTheFly), the overlay renders a
    /// "What's the next hour for?" chip picker + a primary Start instead of the
    /// legacy "Plan my day / Snooze" pair. Set BEFORE calling show().
    var commitChips: [(id: UUID, title: String)] = []
    /// Commit fired: (pickedGoalId, pickedGoalTitle). Both nil = "no goal".
    var onCommit: ((_ goalId: UUID?, _ goalTitle: String?) -> Void)?
```

- [ ] In `show()`, pass the commit inputs into the view model. Replace the view-model wiring block (lines 31-33):

```swift
        let viewModel = PlanlessGateViewModel()
        viewModel.onPlanMyDay = { [weak self] in self?.onPlanMyDay?() }
        viewModel.onTakeRealBreak = { [weak self] in self?.onTakeRealBreak?() }
        viewModel.commitChips = commitChips
        viewModel.onCommit = { [weak self] id, title in self?.onCommit?(id, title) }
```

- [ ] In `PlanlessGateViewModel` (lines 75-78), add the commit state:

```swift
class PlanlessGateViewModel: ObservableObject {
    var onPlanMyDay: (() -> Void)?
    var onTakeRealBreak: (() -> Void)?

    /// Group C commit mode (set by the controller before show()).
    var commitChips: [(id: UUID, title: String)] = []
    var onCommit: ((_ goalId: UUID?, _ goalTitle: String?) -> Void)?
    /// nil = "No goal" pseudo-chip selected (the default).
    @Published var selectedChipIndex: Int? = nil
}
```

- [ ] In `PlanlessGateView.body`, branch the card content on commit mode. Replace the inner `VStack(spacing: 0) { ... }` block (lines 103-155 — the title + copy + two buttons) so it shows the commit picker when `!viewModel.commitChips.isEmpty`, else the existing legacy content. Insert a computed `legacyContent` and a new `commitContent`, and choose between them. Full replacement of lines 103-155:

```swift
                if viewModel.commitChips.isEmpty {
                    legacyContent
                } else {
                    commitContent
                }
```

- [ ] Add the two `@ViewBuilder` computed properties to `PlanlessGateView` (place them after `body`, before the closing brace of the struct). `legacyContent` is the verbatim former inline content; `commitContent` is the new chip picker:

```swift
    @ViewBuilder private var legacyContent: some View {
        VStack(spacing: 0) {
            Text("PLAN YOUR DAY")
                .font(.system(size: 11, weight: .semibold))
                .tracking(1.5)
                .foregroundColor(accentStart.opacity(0.9))
                .padding(.bottom, 18)

            Text("You haven't planned today.")
                .font(.system(size: 26, weight: .bold))
                .foregroundColor(textPrimary)
                .multilineTextAlignment(.center)
                .padding(.bottom, 10)

            Text("Pick what you're working on. Until you plan most of your day, your web browsers stay locked — everything else works.")
                .font(.system(size: 15))
                .foregroundColor(textSecondary)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .frame(maxWidth: 380)
                .padding(.bottom, 30)

            Button(action: { viewModel.onPlanMyDay?() }) {
                Text("Plan my day →")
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
            .padding(.bottom, 12)

            Button(action: { viewModel.onTakeRealBreak?() }) {
                Text("Snooze (browsers stay locked)")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color.white.opacity(0.05))
                    .cornerRadius(12)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(Color.white.opacity(0.12), lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .frame(maxWidth: 320)
        }
    }

    @ViewBuilder private var commitContent: some View {
        VStack(spacing: 0) {
            Text("COMMIT TO AN HOUR")
                .font(.system(size: 11, weight: .semibold))
                .tracking(1.5)
                .foregroundColor(accentStart.opacity(0.9))
                .padding(.bottom, 18)

            Text("What's the next hour for?")
                .font(.system(size: 26, weight: .bold))
                .foregroundColor(textPrimary)
                .multilineTextAlignment(.center)
                .padding(.bottom, 22)

            // Chip row: one chip per this-week Weekly Goal + a "No goal" chip.
            // Selecting a chip just sets the index; Start commits the hour.
            FlowChips(
                titles: ["No goal"] + viewModel.commitChips.map { $0.title },
                selectedIndex: chipSelectionBinding,
                accent: accentStart
            )
            .padding(.bottom, 26)

            Button(action: {
                // index 0 == "No goal" pseudo-chip → nil/nil.
                if let idx = viewModel.selectedChipIndex {
                    let chip = viewModel.commitChips[idx]
                    viewModel.onCommit?(chip.id, chip.title)
                } else {
                    viewModel.onCommit?(nil, nil)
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

            Text("60 minutes. Your browsers unlock for this goal until the hour's up.")
                .font(.system(size: 12))
                .foregroundColor(textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
                .padding(.top, 14)
        }
    }

    /// Maps the view-model's optional selectedChipIndex (nil = "No goal", at UI
    /// index 0) to a non-optional UI index for the chip row binding.
    private var chipSelectionBinding: Binding<Int> {
        Binding(
            get: { (viewModel.selectedChipIndex.map { $0 + 1 }) ?? 0 },
            set: { uiIndex in
                viewModel.selectedChipIndex = uiIndex == 0 ? nil : uiIndex - 1
            }
        )
    }

    private var startLabel: String {
        if let idx = viewModel.selectedChipIndex {
            return "Start: \(viewModel.commitChips[idx].title) →"
        }
        return "Start the hour →"
    }
```

- [ ] Add a small reusable `FlowChips` view at the bottom of `PlanlessGateOverlay.swift` (after `PlanlessGateView`). Uses a wrapping `HStack`-of-rows layout sized for ≤8 chips (the weekly-goal count is small):

```swift
// MARK: - Chip row

/// A simple wrapping chip selector. Single-select; index 0 is always present
/// (the caller seeds a "No goal" chip there). Kept dependency-free (no external
/// flow-layout package) since the chip count is small (this-week Weekly Goals).
private struct FlowChips: View {
    let titles: [String]
    @Binding var selectedIndex: Int
    let accent: Color

    private let textPrimary = Color(white: 0.95)
    private let textSecondary = Color(white: 0.55)

    var body: some View {
        // Rows of up to 3 chips so long goal titles don't overflow the 460-wide card.
        let rows = stride(from: 0, to: titles.count, by: 3).map {
            Array($0..<min($0 + 3, titles.count))
        }
        VStack(spacing: 10) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 10) {
                    ForEach(row, id: \.self) { i in
                        chip(at: i)
                    }
                }
            }
        }
        .frame(maxWidth: 380)
    }

    @ViewBuilder private func chip(at i: Int) -> some View {
        let isSelected = i == selectedIndex
        Button(action: { selectedIndex = i }) {
            Text(titles[i])
                .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                .foregroundColor(isSelected ? .white : textSecondary)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(
                    Group {
                        if isSelected {
                            LinearGradient(colors: [accent, accent.opacity(0.85)],
                                           startPoint: .leading, endPoint: .trailing)
                        } else {
                            Color.white.opacity(0.06)
                        }
                    }
                )
                .cornerRadius(20)
                .overlay(
                    RoundedRectangle(cornerRadius: 20)
                        .stroke(isSelected ? Color.clear : Color.white.opacity(0.14), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }
}
```

- [ ] Build (the chip row + commit mode are unreferenced until Task 20 wires it, so this just proves the overlay compiles):
```
xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5
```
- [ ] Commit:
```
git add Intentional/PlanlessGateOverlay.swift
git commit -m "$(cat <<'EOF'
feat(C): PlanlessGate commit mode — chip picker + Start

Adds an opt-in commit layout to the planless gate: "What's the next hour
for?" with one chip per this-week Weekly Goal + a "No goal" chip + a primary
Start. Inert until commitChips is set (planOnTheFly). Legacy two-button
layout unchanged when commitChips is empty.

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>
EOF
)"
```

---

### Task 19: `AppDelegate.startCommittedHour` — activate a 60-min focus session + arm timers

**Files:**
- Modify: `Intentional/AppDelegate.swift` (near `openCoachChat` at 2258; `mondayOfWeek` at 2995; `armSessionExpiryTimers` defined in Phase 2 / Task 14)

**Steps:**

- [ ] Read `Intentional/AppDelegate.swift:2258-2280` (the `openCoachChat` neighborhood) and confirm `focusModeController` is a stored property. **VERIFIED during assembly: `focusModeController` is declared `var focusModeController: FocusModeController?` (optional) at AppDelegate.swift:35.** Therefore use optional-chaining (`?.`) throughout `startCommittedHour`. Add `startCommittedHour` right after `openCoachChat`:

```swift
    /// Group C — "commit to an hour". Starts a real 60-minute FocusModeController
    /// focus session (the session IS the commitment per the MVP architecture:
    /// it suppresses the wall via the isOn gate guard and earns shared allowance
    /// minutes via postAllowanceEarn on .focus→.off). No SegmentCommitmentStore
    /// write — that store stays dormant for the MVP.
    ///
    /// - Parameters:
    ///   - goalId: the picked Weekly Goal's intention id, or nil for "no goal".
    ///   - goalTitle: the picked goal's title (drives the pill label), or nil.
    func startCommittedHour(goalId: UUID?, goalTitle: String?) {
        let duration: TimeInterval = 60 * 60   // MVP fixed 60 min, no picker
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
        // armSessionExpiryTimers is defined in Group D (warning at -60s + hard
        // end at endAt that re-fires the wall AT expiry, not up to 60s later).
        armSessionExpiryTimers(periodId: periodId, endAt: endAt)
        postLog("⏱️ Committed hour started — goal=\(goalTitle ?? "none") ends \(endAt)")
    }
```

> Consistency note: `focusModeController` is optional, so this code uses `focusModeController?.activate(...)` / `focusModeController?.currentPeriod?.id` (the original Group C draft used non-optional access with a "verify and adjust" caveat; the verified declaration is optional, so the `?.` form above is the correct one). `armSessionExpiryTimers(periodId:endAt:)` is a `private` AppDelegate method (Phase 2 / Task 14); `startCommittedHour` is also an AppDelegate method, so the private access is legal.

- [ ] Build. With Phase 2 landed, `armSessionExpiryTimers` resolves and the build is clean:
```
xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5
```
- [ ] Commit:
```
git add Intentional/AppDelegate.swift
git commit -m "$(cat <<'EOF'
feat(C): AppDelegate.startCommittedHour — 60-min focus session on commit

Committing an hour starts a real .manual FocusModeController session with a
60-min scheduledEndAt and arms the Group-D expiry/warning timers. The session
IS the commitment (no SegmentCommitmentStore write); it suppresses the wall and
earns shared allowance on .focus→.off.

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>
EOF
)"
```

---

### Task 20: Wire the gate's primary button to the commit flow (planOnTheFly)

**Files:**
- Modify: `Intentional/FocusMonitor.swift` (`showPlanlessGate()` 3347-3373)

> **Sequencing note (overlaps with Phase 4).** Phase 4 (Group B, Task 35) ALSO rewrites `showPlanlessGate()` to wire `onPlanLater` (the "I'll plan later" reprieve) into the legacy path. This task and Phase 4's task touch the SAME method. Whichever runs second must re-read the current `showPlanlessGate()` and MERGE: keep the planOnTheFly commit branch (this task) AND add the `onPlanLater` wiring + `reprievesLeftToday` seeding (Phase 4) to the path that actually shows the wall. Because in planOnTheFly the commit branch is the active path, the reprieve button + `onPlanLater` wiring from Phase 4 must be added to the **commit overlay** constructed here (not only the legacy path). Reconcile at integration; build after merging. The final merged `showPlanlessGate()` is the one in Phase 4 / Task 35 — treat that task's body as the canonical final version and fold this task's commit branch into it.

**Steps:**

- [ ] Read `Intentional/FocusMonitor.swift:3347-3373` and confirm `appDelegate` (33) + `planlessGateOverlay` (656) are the live references.
- [ ] Replace `showPlanlessGate()` (3347-3373) so that, in planOnTheFly mode, it pre-fetches this-week chips and shows the commit overlay; otherwise it keeps the legacy two-button gate. Full replacement:

```swift
    private func showPlanlessGate() {
        // Guard against stacking: if one is already up, do nothing.
        if planlessGateOverlay?.isShowing == true { return }

        // planOnTheFly: the gate becomes a "commit to an hour" picker. We pull
        // this-week Weekly Goals off the IntentionStore actor first, then build
        // and show the overlay on the main thread with the chips resolved. If the
        // pull is empty/slow the overlay still shows — with no goal chips it falls
        // back to a single "Start the hour →" (no-goal) commit, so the wall is
        // never a dead-end and never blocks on the network.
        if PlanningMode.current() == .planOnTheFly {
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                let intentions = await IntentionStore.shared.active()
                let weekOf = AppDelegate.mondayOfWeek(containing: nil)
                let chips = CommitChipsBuilder.chips(from: intentions, weekOf: weekOf)

                // Re-check the stacking guard after the await — another tick may
                // have shown it while we were fetching.
                if self.planlessGateOverlay?.isShowing == true { return }

                let overlay = PlanlessGateOverlayController(appDelegate: self.appDelegate)
                overlay.commitChips = chips
                overlay.onCommit = { [weak self] goalId, goalTitle in
                    overlay.dismiss()
                    self?.planlessGateOverlay = nil
                    self?.appDelegate?.startCommittedHour(goalId: goalId, goalTitle: goalTitle)
                }
                self.planlessGateOverlay = overlay
                overlay.show()
                self.appDelegate?.postLog("☀️ Commit gate shown — \(chips.count) goal chip(s)")
            }
            return
        }

        // Legacy planAhead path: "Plan my day" → coach chat, "Snooze" → dismiss.
        let overlay = PlanlessGateOverlayController(appDelegate: appDelegate)
        overlay.onPlanMyDay = { [weak self] in
            overlay.dismiss()
            self?.planlessGateOverlay = nil
            Task { @MainActor [weak self] in
                self?.appDelegate?.openCoachChat(seed: "", decisionId: nil)
            }
        }
        overlay.onTakeRealBreak = { [weak self] in
            // Snooze = dismiss the full-screen takeover ONLY. We deliberately do
            // NOT clear morningGateShownDate (no re-show today) and we do NOT
            // unblock anything: while the day stays unplanned, every web browser
            // remains blocked via the derived `morningGateBrowsersBlocked` state
            // (evaluateApp pre-gate). Browsers unlock the moment the user commits
            // a substantive plan — that's the "everything except browsers" snooze.
            overlay.dismiss()
            self?.planlessGateOverlay = nil
            self?.appDelegate?.postLog("☀️ Morning gate snoozed — browsers stay blocked until planned")
        }
        planlessGateOverlay = overlay
        overlay.show()
        appDelegate?.postLog("☀️ Morning gate shown — no substantive plan yet")
    }
```

> Note: Phase 4 / Task 35 folds the "I'll plan later" reprieve button into BOTH branches of this method. If Phase 4 has already landed when you reach this task, re-read the method and add only the planOnTheFly commit branch above, preserving the existing `onPlanLater` wiring. If this task lands first, Phase 4's task will fold `onPlanLater` in.

- [ ] Build. Depends on Phase 1 (`PlanningMode`), Tasks 17/18/19, and Phase 2 (`armSessionExpiryTimers`, indirectly via `startCommittedHour`). With all present, expect a clean build:
```
xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5
```
- [ ] **Manual/VM check (per repo rule — run in the Tart VM, never the host):** set planning mode to planOnTheFly, end any active session, let the planless check fire (or trigger `showPlanlessGate` via the dev menu/debug hook). Verify: (a) the wall shows "What's the next hour for?" with one chip per this-week Weekly Goal + a "No goal" chip; (b) tapping a chip then "Start: <goal> →" dismisses the wall and starts a session whose pill shows the goal title and counts down ~60:00; (c) with zero this-week goals, the wall shows only "Start the hour →" and starting it dismisses the wall. Capture before/after screenshots.
- [ ] Commit:
```
git add Intentional/FocusMonitor.swift
git commit -m "$(cat <<'EOF'
feat(C): wire planless gate primary action to the commit flow

In planOnTheFly the gate pre-fetches this-week Weekly Goals from IntentionStore
and shows the commit picker; "Start" → AppDelegate.startCommittedHour (60-min
.manual session). planAhead keeps the legacy "Plan my day → coach" path. Empty
goal list still offers a no-goal Start so the wall is never a dead-end.

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>
EOF
)"
```

---

## Phase 4 (Group B) — Reshape the planless gate into the hourly Plan-on-the-Fly wall + "I'll plan later" reprieve

> **Depends on Phase 1** (`Intentional/PlanningMode.swift` with `enum PlanningMode`, `PlanLaterReprieve` struct + `reprieveActive/grantReprieve/remainingReprievesToday`, and `AppDelegate.planLaterReprieve` accessor — created in Task 8). **Also overlaps Phase 3** in `PlanlessGateOverlay.swift` and `showPlanlessGate()` — see the merge notes in Tasks 18 and 20, and Task 35 below (treat its `showPlanlessGate()` as the canonical final merge). Build-truth command for every build step:
>
> ```
> xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5
> ```
> SourceKit "cannot find type" noise is expected — ignore. New `.swift` files must be registered in `project.pbxproj`.

---

### Task 21: Extract a pure `planOnTheFlyWallShouldFire` decision into PlanningMode.swift

Pull the planOnTheFly gate decision out of FocusMonitor into a pure, dependency-free static function so it is standalone-`swiftc`-testable (FocusMonitor cannot compile standalone — it pulls in AppKit, AppleScript, the whole graph). The function encodes the §8 contract: in planOnTheFly the wall fires iff out-of-session, no current block, not bedtime, inside the wake window, and no active reprieve.

**Files:**
- Modify: `Intentional/PlanningMode.swift` (Phase 1's file — append an enum-namespaced logic helper near the bottom)
- Test: `IntentionalTests/PlanlessGateLogicTests.swift` (Create)

Steps:

- [ ] Write the failing standalone test. Create `IntentionalTests/PlanlessGateLogicTests.swift`:

```swift
// IntentionalTests/PlanlessGateLogicTests.swift
//
// Standalone truth-table test for PlanlessGateLogic.planOnTheFlyWallShouldFire —
// the pure decision behind the Plan-on-the-Fly hourly wall. Compiled via:
//
//   swiftc -o /tmp/planless-gate-logic-tests \
//     Intentional/PlanningMode.swift \
//     IntentionalTests/PlanlessGateLogicTests.swift \
//     && /tmp/planless-gate-logic-tests
//
// Mirrors the repo's MorningPlanCoverageTests harness (no XCTest — the
// Intentional scheme is not wired for it).
import Foundation

var passed = 0
var failed = 0

func assertTrue(_ a: Bool, _ msg: String = "", file: String = #file, line: Int = #line) {
    if a { passed += 1 }
    else { failed += 1; print("  FAIL (\(file):\(line)): expected true, got false. \(msg)") }
}

func assertFalse(_ a: Bool, _ msg: String = "", file: String = #file, line: Int = #line) {
    if !a { passed += 1 }
    else { failed += 1; print("  FAIL (\(file):\(line)): expected false, got true. \(msg)") }
}

func test(_ name: String, _ body: () -> Void) {
    print("  ▸ \(name)")
    body()
}

@main
struct PlanlessGateLogicTests {
    static func main() {
        print("\n🧪 PlanlessGateLogicTests\n")

        // Baseline "wall should fire" inputs for Plan-on-the-Fly:
        // out-of-session, no current block, not bedtime, inside wake window,
        // no active reprieve.
        func fire(mode: PlanningMode = .planOnTheFly,
                  isOn: Bool = false,
                  hasCurrentBlock: Bool = false,
                  isBedtime: Bool = false,
                  withinWakeWindow: Bool = true,
                  reprieveActive: Bool = false) -> Bool {
            PlanlessGateLogic.planOnTheFlyWallShouldFire(
                mode: mode, isOn: isOn, hasCurrentBlock: hasCurrentBlock,
                isBedtime: isBedtime, withinWakeWindow: withinWakeWindow,
                reprieveActive: reprieveActive)
        }

        test("out-of-session + no reprieve → wall fires") {
            assertTrue(fire())
        }

        test("active reprieve → no wall") {
            assertFalse(fire(reprieveActive: true))
        }

        test("in a focus session → no wall") {
            assertFalse(fire(isOn: true))
        }

        test("a scheduled block is current → no wall") {
            assertFalse(fire(hasCurrentBlock: true))
        }

        test("bedtime → no wall") {
            assertFalse(fire(isBedtime: true))
        }

        test("outside the wake/bedtime window → no wall") {
            assertFalse(fire(withinWakeWindow: false))
        }

        test("mode .off → no wall regardless of other inputs") {
            assertFalse(fire(mode: .off))
        }

        test("mode .planAhead → this predicate never fires (planAhead uses the coverage check, not this)") {
            assertFalse(fire(mode: .planAhead))
        }

        print("\n  \(passed) passed, \(failed) failed\n")
        if failed > 0 { print("❌ TESTS FAILED"); exit(1) }
        else { print("✅ ALL TESTS PASSED"); exit(0) }
    }
}
```

- [ ] Run it, expect FAIL (symbol `PlanlessGateLogic` does not exist yet):

```
swiftc -o /tmp/planless-gate-logic-tests Intentional/PlanningMode.swift IntentionalTests/PlanlessGateLogicTests.swift && /tmp/planless-gate-logic-tests
```

- [ ] Minimal impl — append to `Intentional/PlanningMode.swift` (after the `PlanningMode` enum / `PlanLaterReprieve` struct):

```swift
// MARK: - Pure gate decision (Plan-on-the-Fly)

/// Dependency-free decision for the Plan-on-the-Fly hourly wall. Kept pure so it
/// is standalone-`swiftc`-testable (FocusMonitor cannot compile in isolation).
///
/// Mirrors `FocusMonitor.morningGateEngaged()`'s guards, scoped to the
/// Plan-on-the-Fly mode: the wall fires iff the mode is `.planOnTheFly`, the user
/// is NOT in a focus session, NO scheduled block is current, it is NOT bedtime,
/// the clock is inside the wake→bedtime window, and there is NO active "I'll plan
/// later" reprieve. In `.off` and `.planAhead`, this predicate is never the
/// decider (returns false) — `.planAhead` uses the 0.70 day-coverage check.
enum PlanlessGateLogic {
    static func planOnTheFlyWallShouldFire(
        mode: PlanningMode,
        isOn: Bool,
        hasCurrentBlock: Bool,
        isBedtime: Bool,
        withinWakeWindow: Bool,
        reprieveActive: Bool
    ) -> Bool {
        guard mode == .planOnTheFly else { return false }
        guard !isOn else { return false }
        guard !hasCurrentBlock else { return false }
        guard !isBedtime else { return false }
        guard withinWakeWindow else { return false }
        return !reprieveActive
    }
}
```

- [ ] Run it again, expect PASS (8 passed, 0 failed):

```
swiftc -o /tmp/planless-gate-logic-tests Intentional/PlanningMode.swift IntentionalTests/PlanlessGateLogicTests.swift && /tmp/planless-gate-logic-tests
```

- [ ] Register `IntentionalTests/PlanlessGateLogicTests.swift` in `Intentional.xcodeproj/project.pbxproj` only if standalone-swiftc test files are members of the app target. Grep first: `grep -c ActivitySegmenterTests Intentional.xcodeproj/project.pbxproj` — if 0, this file matches that pattern and needs NO pbxproj entry (skip).

- [ ] Commit:

```
git add Intentional/PlanningMode.swift IntentionalTests/PlanlessGateLogicTests.swift
git commit -m "feat(B): pure planOnTheFlyWallShouldFire gate decision + truth-table test

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

### Task 22: Branch `morningPlanUnsatisfied()` on PlanningMode (Off / Plan Ahead / Plan on the Fly)

Reshape the core "should the gate be engaged" predicate. `.off` disables it, `.planAhead` keeps the existing 0.70 coverage check, `.planOnTheFly` returns `!reprieveActive` (the wall fires whenever out-of-session and no active reprieve; the session/block/bedtime/window guards still live in `morningGateEngaged()`).

**Files:**
- Modify: `Intentional/FocusMonitor.swift` (`morningPlanUnsatisfied()`, lines 680-686; `morningGateEnabled()`, lines 666-671)

Steps:

- [ ] Read the current method bodies once more (lines 666-712) to confirm context. `morningGateEnabled()` was already flipped to the 3-state read in Phase 1 / Task 4 (body: `return PlanningMode.current() != .off`). If it still reads the legacy Bool (Phase 1 not applied), replace it now with the 3-state body; if Phase 1 already applied it, leave it as-is (idempotent). Canonical body:

```swift
    private func morningGateEnabled() -> Bool {
        // 3-state mode (Off / Plan Ahead / Plan on the Fly). The gate is enabled
        // for both planning modes; only .off disables it. PlanningMode.current()
        // maps the legacy "forceMorningPlanningEnabled" Bool when "planningMode"
        // is absent, so existing installs keep their behavior.
        return PlanningMode.current() != .off
    }
```

- [ ] Replace `morningPlanUnsatisfied()` (lines 680-686) to branch on the mode:

```swift
    private func morningPlanUnsatisfied() -> Bool {
        switch PlanningMode.current() {
        case .off:
            // Gate disabled (also short-circuited by morningGateEnabled()).
            return false
        case .planAhead:
            // Existing once-a-day "substantive plan" coverage check.
            let blocks = scheduleManager?.todaySchedule?.blocks ?? []
            let (wake, bed) = wakeBedtimeMinutes()
            return !ScheduleManager.hasSubstantivePlan(
                blocks: blocks, wakeMinutes: wake, bedtimeMinutes: bed,
                threshold: Self.morningPlanCoverageThreshold)
        case .planOnTheFly:
            // The hourly wall fires whenever the user is out-of-session and has
            // no active "I'll plan later" reprieve. The in-session / current-block
            // / bedtime / wake-window guards already live in morningGateEngaged().
            return !(appDelegate?.planLaterReprieve.reprieveActive(now: Date()) ?? false)
        }
    }
```

- [ ] Build, expect success (ignore SourceKit noise):

```
xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5
```

- [ ] Manual/VM check (stated, not run on host): with `planningMode` unset and no session/block, `morningGateBrowsersBlocked` evaluates true inside the wake window (planOnTheFly default); after granting a reprieve it flips to false for 30 min. Verify in the VM, not on the host desktop.

- [ ] Commit:

```
git add Intentional/FocusMonitor.swift
git commit -m "feat(B): branch morning gate predicate on PlanningMode (off/ahead/on-the-fly)

planOnTheFly fires whenever out-of-session with no active reprieve; planAhead
keeps the 0.70 day-coverage check; off disables the gate.

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

### Task 23: Re-arm the wall each session-gap in Plan-on-the-Fly (drop the once/day stamp)

In `.planOnTheFly` the wall is a gap-filler (D8/D12): it must re-arm after every session/reprieve ends, NOT once/day. Drop the `morningGateShownDate` once/day stamp for planOnTheFly; keep it for `.planAhead`. Keep the `systemIdleSeconds() < 60` active-user guard for both. The `showPlanlessGate` `isShowing` guard is what prevents double-show now.

**Files:**
- Modify: `Intentional/FocusMonitor.swift` (`checkPlanlessEscalation()`, lines 3338-3345)

Steps:

- [ ] Replace `checkPlanlessEscalation()` (lines 3338-3345):

```swift
    /// Evaluated every 60s. When the gate is engaged and the user is actively at
    /// the computer, show the full-screen wall.
    ///
    /// - Plan Ahead: once/day (the morning takeover) — stamp `morningGateShownDate`.
    /// - Plan on the Fly: a gap-filler — DROP the once/day stamp so the wall
    ///   re-arms after every session / reprieve ends. The `showPlanlessGate`
    ///   `isShowing` guard prevents stacking; the idle guard prevents firing while
    ///   the user is away.
    private func checkPlanlessEscalation() {
        guard morningGateEngaged() else { return }
        guard systemIdleSeconds() < 60 else { return }

        if PlanningMode.current() == .planOnTheFly {
            // No once/day stamp — re-arm every gap. isShowing guard de-dups.
            showPlanlessGate()
            return
        }

        // Plan Ahead: at most once per local day.
        if morningGateShownDate != morningTodayStr() {
            morningGateShownDate = morningTodayStr()
            showPlanlessGate()
        }
    }
```

- [ ] Build, expect success:

```
xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5
```

- [ ] Manual/VM check (stated): in the VM, with planOnTheFly active and no session, the wall appears; dismiss it via a committed session, end the session — the wall returns on the next 60s tick (does NOT stay dismissed for the day). Confirm the wall does NOT stack (only one overlay at a time) by leaving it up across two ticks.

- [ ] Commit:

```
git add Intentional/FocusMonitor.swift
git commit -m "feat(B): re-arm planOnTheFly wall each gap (drop once/day stamp; keep idle guard)

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

### Task 24: Add the "I'll plan later" third button to PlanlessGateOverlay

Add a third button to the wall: `"I'll plan later (N×left today)"`. Wire a new `onPlanLater` closure and a `reprievesLeftToday` count + a `noReprievesMessageVisible` flag through the view model so the controller can show "no reprieves left today" without dismissing when the cap is hit. Reuse `PlanlessGateOverlayController` as the shell.

**Files:**
- Modify: `Intentional/PlanlessGateOverlay.swift` (controller, view model, view)

> **Merge note (overlaps Phase 3 / Task 18).** Task 18 already added commit-mode members to `PlanlessGateViewModel` and the controller (`commitChips`, `onCommit`, `@Published selectedChipIndex`, plus `legacyContent`/`commitContent`/`FlowChips`). Re-read the current file and ADD the reprieve members alongside them — do not replace the whole view model. The combined `PlanlessGateViewModel` after this task: `onPlanMyDay`, `onTakeRealBreak`, `onPlanLater`, `commitChips`, `onCommit`, `@Published selectedChipIndex`, `@Published reprievesLeftToday`, `@Published noReprievesMessageVisible`. The closure-vars block and `show()` wiring below add the reprieve members to whatever Task 18 already placed.

Steps:

- [ ] In `PlanlessGateOverlayController`, add the new closure + count input alongside the existing `onPlanMyDay`/`onTakeRealBreak`/`commitChips`/`onCommit`. Add:

```swift
    /// "I'll plan later" tapped — grants a 30-min reprieve (max 3/day).
    var onPlanLater: (() -> Void)?
    /// Reprieves remaining today, shown in the "I'll plan later (N× left)" label.
    /// Set by the caller before `show()`.
    var reprievesLeftToday: Int = 0
```

- [ ] In `show()`, add the new state to the view-model wiring (alongside the commit-mode wiring from Task 18):

```swift
        viewModel.reprievesLeftToday = reprievesLeftToday
        viewModel.onPlanLater = { [weak self] in self?.onPlanLater?() }
        self.viewModel = viewModel
```

- [ ] Add a stored strong ref to the view model so the controller can mutate it after the cap-hit (the overlay stays up). Add to the controller's stored properties (after `private var overlayWindows: [NSWindow] = []`):

```swift
    private var viewModel: PlanlessGateViewModel?
```

- [ ] Add a method on the controller (after `dismiss()`, before `var isShowing`) the caller uses when the cap is hit:

```swift
    /// Called when "I'll plan later" was tapped but the daily cap is already
    /// spent. Keeps the wall up and surfaces a brief "no reprieves left today"
    /// note instead of dismissing.
    func showNoReprievesLeft() {
        viewModel?.reprievesLeftToday = 0
        viewModel?.noReprievesMessageVisible = true
    }
```

- [ ] Extend the view model with the reprieve state. After Task 18 the view model already has `commitChips`/`onCommit`/`selectedChipIndex`; add `onPlanLater`, `@Published reprievesLeftToday`, `@Published noReprievesMessageVisible`. The final combined declaration:

```swift
class PlanlessGateViewModel: ObservableObject {
    var onPlanMyDay: (() -> Void)?
    var onTakeRealBreak: (() -> Void)?
    var onPlanLater: (() -> Void)?

    // Group C commit mode (set by the controller before show()).
    var commitChips: [(id: UUID, title: String)] = []
    var onCommit: ((_ goalId: UUID?, _ goalTitle: String?) -> Void)?
    /// nil = "No goal" pseudo-chip selected (the default).
    @Published var selectedChipIndex: Int? = nil

    // Group B reprieve state.
    @Published var reprievesLeftToday: Int = 0
    @Published var noReprievesMessageVisible: Bool = false
}
```

- [ ] Add the third button + the cap-hit note in `PlanlessGateView`. Insert AFTER the "Snooze (browsers stay locked)" button inside `legacyContent`'s inner `VStack(spacing: 0)` (the reprieve button belongs to the legacy/planAhead layout; in commit mode the "no goal" Start already provides an exit, so the reprieve button is part of the legacy path):

```swift
                    Button(action: { viewModel.onPlanLater?() }) {
                        Text("I'll plan later (\(viewModel.reprievesLeftToday)× left today)")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(textSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: 320)
                    .padding(.top, 8)
                    .disabled(viewModel.reprievesLeftToday <= 0)
                    .opacity(viewModel.reprievesLeftToday <= 0 ? 0.4 : 1.0)

                    if viewModel.noReprievesMessageVisible {
                        Text("No reprieves left today — pick something to work on.")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(accentStart.opacity(0.9))
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 320)
                            .padding(.top, 10)
                    }
```

> Design note: in planOnTheFly the active layout is `commitContent` (the chip picker), where the no-goal "Start the hour →" is the lightweight exit; the "I'll plan later" reprieve button lives in `legacyContent`. If the product wants the reprieve button ALSO available in the commit layout, add the same button block to `commitContent` and seed `reprievesLeftToday` the same way — flagged as an integration decision, not built here.

- [ ] Build, expect success:

```
xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5
```

- [ ] Commit:

```
git add Intentional/PlanlessGateOverlay.swift
git commit -m "feat(B): add 'I'll plan later (N× left)' button + cap-hit note to planless wall

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

### Task 25: Wire `onPlanLater` in showPlanlessGate (grant reprieve → dismiss, or keep up on cap) — canonical merged method

Wire the wall's `onPlanLater` to `grantReprieve(now:)`. On success (returns true) the reprieve now suppresses the wall for 30 min (via `morningPlanUnsatisfied` → `reprieveActive`), so dismiss the overlay. On failure (cap hit), keep the wall up and surface the "no reprieves left" note. Also seed `reprievesLeftToday` before `show()`.

**Files:**
- Modify: `Intentional/FocusMonitor.swift` (`showPlanlessGate()`)

> **Canonical merge (overlaps Phase 3 / Task 20).** This task and Task 20 both rewrite `showPlanlessGate()`. **Treat THIS task's body as the final, canonical version of the method.** It includes BOTH (a) the Phase 3 planOnTheFly commit branch (chip pre-fetch → commit overlay) WITH the `onPlanLater` reprieve wiring + `reprievesLeftToday` seeding folded into the commit overlay, AND (b) the legacy planAhead path with `onPlanLater` wiring. Read the current method (after Task 20 landed) before replacing. Full canonical replacement:

```swift
    private func showPlanlessGate() {
        // Guard against stacking: if one is already up, do nothing.
        if planlessGateOverlay?.isShowing == true { return }

        // ── planOnTheFly: "commit to an hour" picker ──
        // Pull this-week Weekly Goals off the IntentionStore actor first, then
        // build + show the overlay on the main thread with the chips resolved. If
        // the pull is empty/slow the overlay still shows (no-goal "Start the hour")
        // so the wall is never a dead-end and never blocks on the network.
        if PlanningMode.current() == .planOnTheFly {
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                let intentions = await IntentionStore.shared.active()
                let weekOf = AppDelegate.mondayOfWeek(containing: nil)
                let chips = CommitChipsBuilder.chips(from: intentions, weekOf: weekOf)

                // Re-check the stacking guard after the await.
                if self.planlessGateOverlay?.isShowing == true { return }

                let overlay = PlanlessGateOverlayController(appDelegate: self.appDelegate)
                overlay.commitChips = chips
                overlay.reprievesLeftToday =
                    self.appDelegate?.planLaterReprieve.remainingReprievesToday(now: Date()) ?? 0
                overlay.onCommit = { [weak self] goalId, goalTitle in
                    overlay.dismiss()
                    self?.planlessGateOverlay = nil
                    self?.appDelegate?.startCommittedHour(goalId: goalId, goalTitle: goalTitle)
                }
                overlay.onPlanLater = { [weak self] in
                    // "I'll plan later" — grant a 30-min reprieve (max 3/day). On
                    // success the reprieve suppresses the wall via
                    // morningPlanUnsatisfied() → reprieveActive(), so dismiss. On
                    // cap-hit, keep the wall up and show the "no reprieves" note.
                    let granted = self?.appDelegate?.planLaterReprieve.grantReprieve(now: Date()) ?? false
                    if granted {
                        overlay.dismiss()
                        self?.planlessGateOverlay = nil
                        self?.appDelegate?.postLog("⏳ I'll-plan-later reprieve granted (30 min)")
                    } else {
                        overlay.showNoReprievesLeft()
                        self?.appDelegate?.postLog("⏳ I'll-plan-later reprieve denied — daily cap reached")
                    }
                }
                self.planlessGateOverlay = overlay
                overlay.show()
                self.appDelegate?.postLog("☀️ Commit gate shown — \(chips.count) goal chip(s)")
            }
            return
        }

        // ── Legacy planAhead path ──
        let overlay = PlanlessGateOverlayController(appDelegate: appDelegate)
        overlay.reprievesLeftToday =
            appDelegate?.planLaterReprieve.remainingReprievesToday(now: Date()) ?? 0

        overlay.onPlanMyDay = { [weak self] in
            overlay.dismiss()
            self?.planlessGateOverlay = nil
            // NOTE: planAhead's "Plan my day" opens the coach chat.
            Task { @MainActor [weak self] in
                self?.appDelegate?.openCoachChat(seed: "", decisionId: nil)
            }
        }
        overlay.onTakeRealBreak = { [weak self] in
            // Snooze = dismiss the full-screen takeover ONLY. We deliberately do
            // NOT clear morningGateShownDate (no re-show today in Plan Ahead) and
            // we do NOT unblock anything: while the day stays unplanned, every web
            // browser remains blocked via the derived `morningGateBrowsersBlocked`
            // state (evaluateApp pre-gate). Browsers unlock the moment the user
            // commits — that's the "everything except browsers" snooze.
            overlay.dismiss()
            self?.planlessGateOverlay = nil
            self?.appDelegate?.postLog("☀️ Morning gate snoozed — browsers stay blocked until planned")
        }
        overlay.onPlanLater = { [weak self] in
            let granted = self?.appDelegate?.planLaterReprieve.grantReprieve(now: Date()) ?? false
            if granted {
                overlay.dismiss()
                self?.planlessGateOverlay = nil
                self?.appDelegate?.postLog("⏳ I'll-plan-later reprieve granted (30 min)")
            } else {
                overlay.showNoReprievesLeft()
                self?.appDelegate?.postLog("⏳ I'll-plan-later reprieve denied — daily cap reached")
            }
        }
        planlessGateOverlay = overlay
        overlay.show()
        appDelegate?.postLog("☀️ Morning gate shown — no substantive plan yet")
    }
```

Steps:

- [ ] Read the current `showPlanlessGate()` (post-Task-20) and replace it with the canonical body above.

- [ ] Build, expect success:

```
xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5
```

- [ ] Manual/VM check (stated): in the VM with planOnTheFly active, trigger the wall; tap "I'll plan later (3× left)" → wall dismisses, browsers unlock for 30 min, count drops to 2. Tap it across three sessions until 0× → on the 4th tap the wall stays up and shows "No reprieves left today". Confirm on the host this is NOT exercised (no full-screen overlay on Ameer's desktop).

- [ ] Commit:

```
git add Intentional/FocusMonitor.swift
git commit -m "feat(B): wire 'I'll plan later' to grantReprieve — dismiss on grant, hold wall on cap

Canonical merged showPlanlessGate(): planOnTheFly commit overlay + reprieve, planAhead
legacy path + reprieve. Reprieve suppresses the wall 30 min via morningPlanUnsatisfied.

Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>"
```

---

### Task 26: Final integration build + standalone-test sweep + VM expiry→wall verification

Confirm the whole feature compiles together, the pure tests still pass, and the end-to-end commit → expiry → wall cycle behaves in the VM.

**Files:** (no edits — verification only; do NOT write a findings `.md`)

Steps:

- [ ] Re-run all standalone tests (still green):

```
printf 'enum FocusModeController { static func todayLocalDateString() -> String { "" } }\n' > /tmp/fmc_shim.swift
swiftc -o /tmp/planning-mode-tests /tmp/fmc_shim.swift Intentional/PlanningMode.swift IntentionalTests/PlanningModeTests.swift && /tmp/planning-mode-tests
swiftc -o /tmp/planless-gate-logic-tests Intentional/PlanningMode.swift IntentionalTests/PlanlessGateLogicTests.swift && /tmp/planless-gate-logic-tests
swiftc -o /tmp/commit-chips-tests Intentional/Intention.swift Intentional/CommitChipsBuilder.swift IntentionalTests/CommitChipsBuilderTests.swift && /tmp/commit-chips-tests
swiftc -o /tmp/fmc-extend-tests Intentional/FocusModeController.swift IntentionalTests/FocusModeControllerExtendTests.swift && /tmp/fmc-extend-tests
```
Expected: all `PASSED` / `0 failed`.

- [ ] Full Debug build, expect success:

```
xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5
```

- [ ] Confirm no remaining once/day `morningGateShownDate` reads leak into the planOnTheFly path (`grep -n morningGateShownDate Intentional/FocusMonitor.swift` — should appear only in the `.planAhead` branch of `checkPlanlessEscalation`).

- [ ] **VM end-to-end (Tart VM, never the host) — the deferred leg from Task 15:** set planning mode to planOnTheFly, end any session. (1) Wall fires with the commit chip picker. (2) Commit an hour → pill counts down. (3) At ~60s left, the "Keep going +30" button appears in the pill; clicking it slides the countdown +30 and re-arms. (4) Let the hour expire without extending → session deactivates AND the wall re-appears immediately (within ~1s, not 60s), inside the wake window. (5) "I'll plan later" reprieve: from the wall, grant a reprieve → wall dismisses, browsers unlock 30 min; exhaust the 3/day cap → wall stays up with the "no reprieves left" note. Capture screenshots for each leg.

- [ ] Docs discipline: if a `docs/features/<slug>.md` exists for the planless/morning gate, update its `last_verified` + behavior section to note the 3-mode reshape + reprieve + commit-to-an-hour flow. If none exists, note it as a follow-up — do not block the build on it.

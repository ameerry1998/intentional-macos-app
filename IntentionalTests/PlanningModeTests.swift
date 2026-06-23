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

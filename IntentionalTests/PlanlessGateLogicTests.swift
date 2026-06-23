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

// IntentionalTests/MorningPlanCoverageTests.swift
//
// Standalone test for PlanCoverageCalc — the pure-math backbone of the Morning
// Planning Gate's "substantive plan" check.  Compiled via:
//
//   swiftc -o /tmp/morning-plan-coverage-tests \
//     Intentional/PlanCoverageCalc.swift \
//     IntentionalTests/MorningPlanCoverageTests.swift \
//     && /tmp/morning-plan-coverage-tests
//
// Seven assertions mirror what the plan spec requires of
// ScheduleManager.planCoverageFraction / hasSubstantivePlan.
import Foundation

var passed = 0
var failed = 0

func assertEqual<T: Equatable>(_ a: T, _ b: T, _ msg: String = "", file: String = #file, line: Int = #line) {
    if a == b {
        passed += 1
    } else {
        failed += 1
        print("  FAIL (\(file):\(line)): expected \(b), got \(a). \(msg)")
    }
}

func assertAlmostEqual(_ a: Double, _ b: Double, accuracy: Double = 0.001, _ msg: String = "", file: String = #file, line: Int = #line) {
    if abs(a - b) <= accuracy {
        passed += 1
    } else {
        failed += 1
        print("  FAIL (\(file):\(line)): expected \(b) ± \(accuracy), got \(a). \(msg)")
    }
}

func assertTrue(_ a: Bool, _ msg: String = "", file: String = #file, line: Int = #line) {
    if a {
        passed += 1
    } else {
        failed += 1
        print("  FAIL (\(file):\(line)): expected true, got false. \(msg)")
    }
}

func assertFalse(_ a: Bool, _ msg: String = "", file: String = #file, line: Int = #line) {
    if !a {
        passed += 1
    } else {
        failed += 1
        print("  FAIL (\(file):\(line)): expected false, got true. \(msg)")
    }
}

func test(_ name: String, _ body: () -> Void) {
    print("  ▸ \(name)")
    body()
}

// Convenience: build an interval from plain minute-of-day integers.
func iv(_ start: Int, _ end: Int) -> (start: Int, end: Int) { (start: start, end: end) }

@main
struct MorningPlanCoverageTests {
    static func main() {
        print("\n🧪 MorningPlanCoverageTests\n")

        // Wake=7:00=420min, Bedtime=23:00=1380min  →  window=960min
        let wake = 420
        let bed  = 1380

        test("empty schedule → zero coverage") {
            assertAlmostEqual(
                PlanCoverageCalc.coverageFraction(intervals: [], wakeMinutes: wake, bedtimeMinutes: bed),
                0.0, accuracy: 0.001)
        }

        test("full-day single block → coverage = 1.0") {
            assertAlmostEqual(
                PlanCoverageCalc.coverageFraction(intervals: [iv(420, 1380)], wakeMinutes: wake, bedtimeMinutes: bed),
                1.0, accuracy: 0.001)
        }

        test("overlapping blocks are de-duped, not double-counted") {
            // [420,600) ∪ [540,720) = [420,720) = 300min / 960min
            assertAlmostEqual(
                PlanCoverageCalc.coverageFraction(intervals: [iv(420, 600), iv(540, 720)], wakeMinutes: wake, bedtimeMinutes: bed),
                300.0 / 960.0, accuracy: 0.001)
        }

        test("block entirely outside window (before wake) → zero coverage") {
            // [0,420) is fully before wake=420 → clips to empty
            assertAlmostEqual(
                PlanCoverageCalc.coverageFraction(intervals: [iv(0, 420)], wakeMinutes: wake, bedtimeMinutes: bed),
                0.0, accuracy: 0.001)
        }

        test("block partly outside window is clipped to window") {
            // [300,600) clipped to [420,600) = 180min / 960min
            assertAlmostEqual(
                PlanCoverageCalc.coverageFraction(intervals: [iv(300, 600)], wakeMinutes: wake, bedtimeMinutes: bed),
                180.0 / 960.0, accuracy: 0.001)
        }

        test("hasSubstantiveCoverage threshold boundary (70%)") {
            // 70% of 960 = 672min exactly → True
            assertTrue(
                PlanCoverageCalc.hasSubstantiveCoverage(
                    intervals: [iv(420, 420 + 672)], wakeMinutes: wake, bedtimeMinutes: bed, threshold: 0.70),
                "672 minutes = exactly 70% — should pass")
            // 671min / 960 < 0.70 → False
            assertFalse(
                PlanCoverageCalc.hasSubstantiveCoverage(
                    intervals: [iv(420, 420 + 671)], wakeMinutes: wake, bedtimeMinutes: bed, threshold: 0.70),
                "671 minutes < 70% — should fail")
        }

        test("degenerate window (wake >= bedtime) → 0.0, no crash") {
            assertAlmostEqual(
                PlanCoverageCalc.coverageFraction(intervals: [iv(420, 1380)], wakeMinutes: 1380, bedtimeMinutes: 420),
                0.0, accuracy: 0.001,
                "wake >= bedtime is a config error; return 0 instead of crashing")
        }

        print("\n  \(passed) passed, \(failed) failed\n")
        if failed > 0 {
            print("❌ TESTS FAILED")
            exit(1)
        } else {
            print("✅ ALL TESTS PASSED")
            exit(0)
        }
    }
}

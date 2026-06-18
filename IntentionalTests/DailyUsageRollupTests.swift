// IntentionalTests/DailyUsageRollupTests.swift
//
// Standalone test for DailyUsageRollup — the live per-target "seconds today"
// counter behind the activity ledger (future Facebook-15-min/day cap reads it
// in O(1)). Compiled via:
//
//   swiftc -o /tmp/rollup-tests \
//     Intentional/ActivitySegmenter.swift \
//     Intentional/DailyUsageRollup.swift \
//     IntentionalTests/DailyUsageRollupTests.swift \
//     && /tmp/rollup-tests
//
// Mirrors the repo's ActivitySegmenterTests / MorningPlanCoverageTests harness
// (no XCTest — the Intentional scheme is not wired for it).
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

func assertClose(_ a: Double, _ b: Double, _ msg: String = "", file: String = #file, line: Int = #line) {
    if abs(a - b) < 0.001 {
        passed += 1
    } else {
        failed += 1
        print("  FAIL (\(file):\(line)): expected \(b), got \(a). \(msg)")
    }
}

func test(_ name: String, _ body: () -> Void) {
    print("  ▸ \(name)")
    body()
}

func seg(_ bid: String, _ domain: String?, _ start: Int, _ end: Int) -> ActivitySegment {
    ActivitySegment(
        bundleId: bid,
        appName: bid,
        domain: domain,
        start: Date(timeIntervalSince1970: TimeInterval(start)),
        end: Date(timeIntervalSince1970: TimeInterval(end)),
        category: nil
    )
}

@main
struct DailyUsageRollupTests {
    static func main() {
        print("\n🧪 DailyUsageRollupTests\n")

        test("accrue sums per-domain across ticks") {
            let r = DailyUsageRollup()
            r.accrue(domain: "facebook.com", bundleId: "com.apple.Safari", seconds: 300, day: "2026-06-18")
            r.accrue(domain: "facebook.com", bundleId: "com.apple.Safari", seconds: 300, day: "2026-06-18")
            assertClose(r.secondsToday(domain: "facebook.com", day: "2026-06-18"), 600)
        }

        test("accrue sums per-bundleId across ticks") {
            let r = DailyUsageRollup()
            r.accrue(domain: "facebook.com", bundleId: "com.apple.Safari", seconds: 120, day: "2026-06-18")
            r.accrue(domain: "github.com", bundleId: "com.apple.Safari", seconds: 80, day: "2026-06-18")
            // bundle bucket aggregates both domains under the same app
            assertClose(r.secondsToday(bundleId: "com.apple.Safari", day: "2026-06-18"), 200)
        }

        test("day change resets both maps — read on new day is 0") {
            let r = DailyUsageRollup()
            r.accrue(domain: "facebook.com", bundleId: "x", seconds: 600, day: "2026-06-18")
            assertClose(r.secondsToday(domain: "facebook.com", day: "2026-06-19"), 0)
            assertClose(r.secondsToday(bundleId: "x", day: "2026-06-19"), 0)
            // accruing on the new day starts fresh
            r.accrue(domain: "facebook.com", bundleId: "x", seconds: 50, day: "2026-06-19")
            assertClose(r.secondsToday(domain: "facebook.com", day: "2026-06-19"), 50)
        }

        test("rebuildFromSegments sums durations per domain and bundleId") {
            let r = DailyUsageRollup()
            let segs = [
                seg("com.apple.Safari", "facebook.com", 0, 300),
                seg("com.apple.Safari", "facebook.com", 600, 900),
            ]
            r.rebuild(fromTodaySegments: segs, day: "2026-06-18")
            assertClose(r.secondsToday(domain: "facebook.com", day: "2026-06-18"), 600)
            assertClose(r.secondsToday(bundleId: "com.apple.Safari", day: "2026-06-18"), 600)
        }

        test("unknown domain returns 0") {
            let r = DailyUsageRollup()
            r.accrue(domain: "facebook.com", bundleId: "x", seconds: 100, day: "2026-06-18")
            assertClose(r.secondsToday(domain: "nope.com", day: "2026-06-18"), 0)
        }

        test("nil-domain accrue updates bundleId bucket but not any domain") {
            let r = DailyUsageRollup()
            r.accrue(domain: nil, bundleId: "com.tinyspeck.slackmacgap", seconds: 240, day: "2026-06-18")
            assertClose(r.secondsToday(bundleId: "com.tinyspeck.slackmacgap", day: "2026-06-18"), 240)
            // there is no domain bucket for a nil-domain accrue
            assertClose(r.secondsToday(domain: "com.tinyspeck.slackmacgap", day: "2026-06-18"), 0)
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

// IntentionalTests/EarnedMinutesDisplayTests.swift
//
// Standalone test for EarnedMinutesDisplay — the pure helper that mirrors the
// backend /allowance/earn crediting math so the block-end celebration card and
// ⏳ pill can show REAL earned-break minutes locally without racing the async
// earn POST. Compiled via:
//
//   swiftc -o /tmp/earned-minutes-tests \
//     Intentional/EarnedMinutesDisplay.swift \
//     IntentionalTests/EarnedMinutesDisplayTests.swift \
//     && /tmp/earned-minutes-tests
//
// Mirrors the repo's SegmentClassifierTests harness (no XCTest — the
// Intentional scheme is not wired for it).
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

func test(_ name: String, _ body: () -> Void) {
    print("  ▸ \(name)")
    body()
}

@main
struct EarnedMinutesDisplayTests {
    static func main() {
        print("\n🧪 EarnedMinutesDisplayTests\n")

        // (focusedMinutes, earnRate, availableBefore, bankCap) -> expected
        let cases: [(focused: Int, rate: Int, before: Int, cap: Int, expected: Int)] = [
            (50, 5, 20, 60, 10),  // floor(50/5)=10, room=40 → 10
            (60, 5, 0, 60, 12),   // floor(60/5)=12, room=60 → 12
            (60, 5, 55, 60, 5),   // floor(60/5)=12, room=5 → 5
            (100, 5, 60, 60, 0),  // room=0 → 0
            (100, 5, 70, 60, 0),  // room=max(0,-10)=0 → 0
            (4, 5, 0, 60, 0),     // floor(4/5)=0 → 0
            (0, 5, 0, 60, 0),     // floor(0/5)=0 → 0
            (5, 5, 0, 60, 1),     // floor(5/5)=1, room=60 → 1
            (10, 0, 0, 60, 10),   // rate clamped to 1 → floor(10/1)=10, room=60 → 10
        ]

        for c in cases {
            test("earned(\(c.focused),\(c.rate),\(c.before),\(c.cap)) == \(c.expected)") {
                let got = EarnedMinutesDisplay.earnedMinutesForDisplay(
                    focusedMinutes: c.focused,
                    earnRate: c.rate,
                    availableBefore: c.before,
                    bankCap: c.cap)
                assertEqual(got, c.expected)
            }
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

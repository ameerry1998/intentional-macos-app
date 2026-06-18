// IntentionalTests/ActivitySegmenterTests.swift
//
// Standalone test for ActivitySegmenter — the pure segmentation state machine
// behind the all-day activity ledger. Compiled via:
//
//   swiftc -o /tmp/activity-segmenter-tests \
//     Intentional/ActivitySegmenter.swift \
//     IntentionalTests/ActivitySegmenterTests.swift \
//     && /tmp/activity-segmenter-tests
//
// Mirrors the repo's MorningPlanCoverageTests harness (no XCTest — the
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

// Convenience builders.
func t(_ s: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(s)) }
func obs(_ sec: Int, _ bid: String?, _ domain: String? = nil, idle: Bool = false, category: String? = nil) -> ActivityObservation {
    ActivityObservation(timestamp: t(sec), bundleId: bid, appName: bid ?? "", domain: domain, idle: idle, category: category)
}

@main
struct ActivitySegmenterTests {
    static func main() {
        print("\n🧪 ActivitySegmenterTests\n")

        test("single target stays open — nothing emitted until change") {
            let seg = ActivitySegmenter()
            assertTrue(seg.ingest(obs(0, "com.apple.Safari", "youtube.com")).isEmpty)
            assertTrue(seg.ingest(obs(5, "com.apple.Safari", "youtube.com")).isEmpty)
        }

        test("target change closes prior segment ending at the change time") {
            let seg = ActivitySegmenter()
            _ = seg.ingest(obs(0, "com.apple.Safari", "youtube.com"))
            _ = seg.ingest(obs(5, "com.apple.Safari", "youtube.com"))
            let closed = seg.ingest(obs(10, "com.apple.Safari", "github.com"))
            assertEqual(closed.count, 1)
            if let c = closed.first {
                assertEqual(c.domain, "youtube.com")
                assertEqual(c.start, t(0))
                assertEqual(c.end, t(10), "ends at the moment the new target is observed")
            }
        }

        test("idle closes the segment and resumes as a new one") {
            let seg = ActivitySegmenter()
            _ = seg.ingest(obs(0, "com.apple.Safari", "youtube.com"))
            let closedByIdle = seg.ingest(obs(10, "com.apple.Safari", "youtube.com", idle: true))
            assertEqual(closedByIdle.count, 1)
            if let c = closedByIdle.first { assertEqual(c.end, t(10)) }
            // active again → new segment opens, nothing emitted yet
            assertTrue(seg.ingest(obs(20, "com.apple.Safari", "youtube.com")).isEmpty)
        }

        test("non-browser app change closes the prior segment") {
            let seg = ActivitySegmenter()
            _ = seg.ingest(obs(0, "com.apple.Safari", "youtube.com"))
            let closed = seg.ingest(obs(7, "com.tinyspeck.slackmacgap", nil))
            assertEqual(closed.count, 1)
            if let c = closed.first { assertEqual(c.targetKey, "youtube.com") }
        }

        test("nil bundleId (nothing frontmost) closes and opens nothing") {
            let seg = ActivitySegmenter()
            _ = seg.ingest(obs(0, "com.apple.Safari", "youtube.com"))
            let closed = seg.ingest(obs(8, nil))
            assertEqual(closed.count, 1)
            // nothing open now → next nil-frontmost emits nothing
            assertTrue(seg.ingest(obs(12, nil)).isEmpty)
        }

        test("same-target observation adopts a category that arrives later") {
            let seg = ActivitySegmenter()
            _ = seg.ingest(obs(0, "com.apple.Safari", "youtube.com", category: nil))
            _ = seg.ingest(obs(5, "com.apple.Safari", "youtube.com", category: "entertainment"))
            let closed = seg.ingest(obs(10, "com.apple.Safari", "github.com"))
            assertEqual(closed.count, 1)
            if let c = closed.first { assertEqual(c.category, "entertainment") }
        }

        test("flush closes the open segment, then is a no-op") {
            let seg = ActivitySegmenter()
            _ = seg.ingest(obs(0, "com.apple.Safari", "youtube.com"))
            let flushed = seg.flush(now: t(30))
            assertEqual(flushed.count, 1)
            if let c = flushed.first { assertEqual(c.end, t(30)) }
            assertTrue(seg.flush(now: t(40)).isEmpty, "flushing again closes nothing")
        }

        test("zero/negative-duration segments are dropped") {
            let seg = ActivitySegmenter()
            _ = seg.ingest(obs(0, "com.apple.Safari", "youtube.com"))
            // flush at the exact start time → end == start → dropped
            assertTrue(seg.flush(now: t(0)).isEmpty)
        }

        test("day rollover closes the open segment at the boundary observation") {
            // Inject a deterministic day-string seam: derive the local day from
            // a 100k-second bucket so the two timestamps land on different "days"
            // without depending on the machine's real timezone.
            let bucketDay: (Date) -> String = { date in
                String(Int(date.timeIntervalSince1970) / 100_000)
            }
            let seg = ActivitySegmenter(dayString: bucketDay)
            let late = Date(timeIntervalSince1970: 1_000_000 - 10)  // day "9"
            let next = Date(timeIntervalSince1970: 1_000_000 + 10)  // day "10"
            assertTrue(seg.ingest(obs2(late, "com.apple.Safari", "youtube.com")).isEmpty)
            let closed = seg.ingest(obs2(next, "com.apple.Safari", "youtube.com"))
            assertEqual(closed.count, 1, "a local-day change closes the open segment")
            if let c = closed.first { assertEqual(c.end, next, "closes at the boundary observation's time") }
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

// Observation builder taking an explicit Date (for the day-rollover test).
func obs2(_ ts: Date, _ bid: String?, _ domain: String? = nil, idle: Bool = false) -> ActivityObservation {
    ActivityObservation(timestamp: ts, bundleId: bid, appName: bid ?? "", domain: domain, idle: idle, category: nil)
}

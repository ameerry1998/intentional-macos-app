// IntentionalTests/ActivityLedgerTests.swift
//
// Standalone test for ActivityLedger — the durable append-only JSONL store +
// window queries behind the all-day activity ledger. Compiled via:
//
//   swiftc -o /tmp/ledger-tests \
//     Intentional/ActivitySegmenter.swift \
//     Intentional/ActivityLedger.swift \
//     IntentionalTests/ActivityLedgerTests.swift \
//     && /tmp/ledger-tests
//
// Mirrors ActivitySegmenterTests harness (no XCTest — the Intentional scheme is
// not wired for it). Injects a temp file so the real Application Support dir is
// never touched, and cleans the temp file up at the end.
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

func assertTrue(_ a: Bool, _ msg: String = "", file: String = #file, line: Int = #line) {
    if a {
        passed += 1
    } else {
        failed += 1
        print("  FAIL (\(file):\(line)): expected true, got false. \(msg)")
    }
}

func test(_ name: String, _ body: () -> Void) {
    print("  ▸ \(name)")
    body()
}

// Convenience builders.
func d(_ s: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(s)) }
func seg(_ bid: String, _ domain: String?, _ start: Int, _ end: Int, _ cat: String? = nil) -> ActivitySegment {
    ActivitySegment(bundleId: bid, appName: bid, domain: domain, start: d(start), end: d(end), category: cat)
}

func tempURL() -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ledger-test-\(UUID().uuidString)", isDirectory: true)
    return dir.appendingPathComponent("activity_segments.jsonl")
}

@main
struct ActivityLedgerTests {
    static func main() {
        print("\n🧪 ActivityLedgerTests\n")

        var tempFiles: [URL] = []
        func ledger() -> ActivityLedger {
            let url = tempURL()
            tempFiles.append(url)
            return ActivityLedger(fileURL: url)
        }

        test("append 3 segments → allSegments returns 3 in order") {
            let l = ledger()
            l.append(seg("com.apple.Safari", "youtube.com", 0, 100))
            l.append(seg("com.apple.Safari", "github.com", 100, 200))
            l.append(seg("com.tinyspeck.slackmacgap", nil, 200, 250))
            let all = l.allSegments()
            assertEqual(all.count, 3)
            if all.count == 3 {
                assertEqual(all[0].domain, "youtube.com")
                assertEqual(all[1].domain, "github.com")
                assertEqual(all[2].bundleId, "com.tinyspeck.slackmacgap")
                assertEqual(all[0].start, d(0))
                assertEqual(all[2].end, d(250))
            }
        }

        test("segments(since:until:) window filters; straddling boundary is included") {
            let l = ledger()
            l.append(seg("a", "old.com", 0, 100))      // ends at 100
            l.append(seg("a", "straddle.com", 90, 210)) // straddles since=100
            l.append(seg("a", "inside.com", 150, 180))  // fully inside
            l.append(seg("a", "future.com", 500, 600))  // after until
            // window (100, 300): end>100 && start<300
            let win = l.segments(since: d(100), until: d(300))
            let domains = Set(win.map { $0.domain ?? "" })
            assertEqual(win.count, 2, "straddle + inside, not old (end==100, not >100) nor future")
            assertTrue(domains.contains("straddle.com"))
            assertTrue(domains.contains("inside.com"))
            assertTrue(!domains.contains("old.com"))
            assertTrue(!domains.contains("future.com"))
        }

        test("totalsByDomain clips durations to [since, until]") {
            let l = ledger()
            l.append(seg("a", "facebook.com", 0, 100))   // 100s, but clip to [50,..]
            l.append(seg("a", "facebook.com", 200, 400))  // clip to [..,300]
            l.append(seg("a", nil, 0, 50))                // nil domain → skipped
            // window [50, 300]: first clipped to [50,100]=50s, second to [200,300]=100s
            let totals = l.totalsByDomain(since: d(50), until: d(300))
            assertClose(totals["facebook.com"] ?? -1, 150)
            assertTrue(totals["a"] == nil, "nil-domain segments contribute nothing")
        }

        test("totalsByApp sums clipped durations keyed by bundleId") {
            let l = ledger()
            l.append(seg("com.apple.Safari", "x.com", 0, 100))
            l.append(seg("com.apple.Safari", "y.com", 100, 200))
            l.append(seg("com.tinyspeck.slackmacgap", nil, 200, 260))
            let totals = l.totalsByApp(since: d(0))
            assertClose(totals["com.apple.Safari"] ?? -1, 200)
            assertClose(totals["com.tinyspeck.slackmacgap"] ?? -1, 60)
        }

        test("todaySegments filters by local yyyy-MM-dd day") {
            let l = ledger()
            // Build two segments whose START lands on different local days.
            let fmt = DateFormatter()
            fmt.dateFormat = "yyyy-MM-dd"
            fmt.locale = Locale(identifier: "en_US_POSIX")
            fmt.timeZone = .current
            let today = d(1_700_000_000)        // some fixed instant
            let other = d(1_700_000_000 + 86_400 * 3) // +3 days
            l.append(ActivitySegment(bundleId: "a", appName: "a", domain: "today.com",
                                     start: today, end: today.addingTimeInterval(60), category: nil))
            l.append(ActivitySegment(bundleId: "a", appName: "a", domain: "other.com",
                                     start: other, end: other.addingTimeInterval(60), category: nil))
            let todayStr = fmt.string(from: today)
            let got = l.todaySegments(day: todayStr)
            assertEqual(got.count, 1)
            if let g = got.first { assertEqual(g.domain, "today.com") }
        }

        test("pruneOlderThan drops old, keeps recent") {
            let l = ledger()
            let now = Date()
            let old = now.addingTimeInterval(-100 * 86_400)   // 100 days ago
            let recent = now.addingTimeInterval(-2 * 86_400)   // 2 days ago
            l.append(ActivitySegment(bundleId: "a", appName: "a", domain: "old.com",
                                     start: old, end: old.addingTimeInterval(60), category: nil))
            l.append(ActivitySegment(bundleId: "a", appName: "a", domain: "recent.com",
                                     start: recent, end: recent.addingTimeInterval(60), category: nil))
            l.pruneOlderThan(days: 90)
            let all = l.allSegments()
            assertEqual(all.count, 1)
            if let g = all.first { assertEqual(g.domain, "recent.com") }
        }

        test("reads on a missing file return empty") {
            let l = ledger()  // file never created
            assertEqual(l.allSegments().count, 0)
            assertEqual(l.segments(since: d(0)).count, 0)
            assertEqual(l.todaySegments(day: "2026-06-18").count, 0)
            assertTrue(l.totalsByDomain(since: d(0)).isEmpty)
            assertTrue(l.totalsByApp(since: d(0)).isEmpty)
        }

        test("reads on an empty file return empty") {
            let url = tempURL()
            tempFiles.append(url)
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url.path, contents: Data())
            let l = ActivityLedger(fileURL: url)
            assertEqual(l.allSegments().count, 0)
        }

        // Cleanup temp files + their parent dirs.
        for url in tempFiles {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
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

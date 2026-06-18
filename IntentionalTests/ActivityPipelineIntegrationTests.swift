// Host-safe END-TO-END integration test of the real activity-tracking classes
// wired together (ActivitySegmenter → ActivityLedger → DailyUsageRollup), exactly
// as ActivityTracker.record() chains them. Does NOT exercise NSWorkspace sensing
// (that needs the running app / VM) — it proves the DATA PIPELINE on the real
// production types. Standalone harness (this repo's scheme isn't wired for XCTest).
//
// Run:
//   swiftc -o /tmp/activity-pipeline-tests \
//     Intentional/ActivitySegmenter.swift Intentional/ActivityLedger.swift \
//     Intentional/DailyUsageRollup.swift IntentionalTests/ActivityPipelineIntegrationTests.swift \
//   && /tmp/activity-pipeline-tests

import Foundation

@main
struct ActivityPipelineIntegrationTests {
    static var passed = 0
    static var failed = 0

    static func check(_ cond: Bool, _ label: String) {
        if cond { passed += 1; print("  ✓ \(label)") }
        else { failed += 1; print("  ✗ FAIL: \(label)") }
    }
    static func approx(_ a: Double, _ b: Double, _ label: String) {
        check(abs(a - b) < 0.001, "\(label) (got \(a), want \(b))")
    }

    static func main() {
        print("\n🧪 ActivityPipeline integration\n")

        let base = Date(timeIntervalSince1970: 1_600_000_000) // fixed point well inside one local day
        func t(_ s: Int) -> Date { base.addingTimeInterval(TimeInterval(s)) }
        let dayFmt: DateFormatter = {
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
            f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = .current; return f
        }()
        let day = dayFmt.string(from: base)

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("activity-pipeline-\(UUID().uuidString).jsonl")
        let ledger = ActivityLedger(fileURL: tmp)
        let segmenter = ActivitySegmenter()

        // Mirror ActivityTracker.record(): ingest → append closed segments to ledger.
        func feed(_ sec: Int, _ bundleId: String?, _ domain: String?, idle: Bool = false) {
            let obs = ActivityObservation(timestamp: t(sec), bundleId: bundleId, appName: bundleId ?? "",
                                          domain: domain, idle: idle, category: nil)
            for seg in segmenter.ingest(obs) { ledger.append(seg) }
        }

        // Morning: YouTube 0–300, GitHub 300–420, Slack 420–485, idle, YouTube 600–840.
        feed(0,   "com.apple.Safari", "youtube.com")
        feed(300, "com.apple.Safari", "github.com")
        feed(420, "com.tinyspeck.slackmacgap", nil)
        feed(485, "com.tinyspeck.slackmacgap", nil, idle: true)
        feed(600, "com.apple.Safari", "youtube.com")
        for seg in segmenter.flush(now: t(840)) { ledger.append(seg) }

        // --- Ledger contents ---
        let all = ledger.allSegments()
        check(all.count == 4, "ledger has 4 closed segments")
        let first = all.first
        check(first?.domain == "youtube.com" && first?.start == t(0) && first?.end == t(300),
              "first segment = youtube 0–300")
        check(all.contains { $0.domain == "github.com" && $0.start == t(300) && $0.end == t(420) },
              "github 300–420 present")
        check(all.contains { $0.bundleId == "com.tinyspeck.slackmacgap" && $0.domain == nil && $0.end == t(485) },
              "slack 420–485 present (idle-closed, no domain)")
        check(all.contains { $0.domain == "youtube.com" && $0.start == t(600) && $0.end == t(840) },
              "youtube 600–840 present (post-idle)")

        // --- Totals over the whole day ---
        let byDomain = ledger.totalsByDomain(since: t(-10), until: t(10_000))
        approx(byDomain["youtube.com"] ?? 0, 540, "youtube total = 540s (300 + 240)")
        approx(byDomain["github.com"] ?? 0, 120, "github total = 120s")
        check(byDomain["slack"] == nil, "nil-domain (Slack) excluded from domain totals")
        let byApp = ledger.totalsByApp(since: t(-10), until: t(10_000))
        approx(byApp["com.apple.Safari"] ?? 0, 660, "Safari app total = 660s (300+120+240)")
        approx(byApp["com.tinyspeck.slackmacgap"] ?? 0, 65, "Slack app total = 65s")

        // --- Window query: "since 450s" → only segments still live after 450 ---
        let recent = ledger.segments(since: t(450))
        check(recent.count == 2, "window since 450s returns 2 segments (slack + late youtube)")
        check(recent.allSatisfy { $0.end > t(450) }, "all windowed segments end after the cutoff")

        // --- Rollup rebuilt from the ledger (launch-recovery path the cap reads) ---
        let rollup = DailyUsageRollup()
        rollup.rebuild(fromTodaySegments: ledger.todaySegments(day: day), day: day)
        approx(rollup.secondsToday(domain: "youtube.com", day: day), 540, "rollup youtube secondsToday = 540")
        approx(rollup.secondsToday(domain: "github.com", day: day), 120, "rollup github secondsToday = 120")
        approx(rollup.secondsToday(bundleId: "com.apple.Safari", day: day), 660, "rollup Safari secondsToday = 660")

        // --- Live accrual path (what the 5s tick does while you're actively on a site) ---
        let live = DailyUsageRollup()
        for _ in 0..<12 { live.accrue(domain: "facebook.com", bundleId: "com.apple.Safari", seconds: 5, day: day) }
        approx(live.secondsToday(domain: "facebook.com", day: day), 60, "live accrue: 12×5s on facebook = 60s (cap reads this)")

        try? FileManager.default.removeItem(at: tmp)

        print("\n\(passed) passed, \(failed) failed")
        if failed == 0 { print("✅ ALL TESTS PASSED") } else { print("❌ FAILURES"); exit(1) }
    }
}

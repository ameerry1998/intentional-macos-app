import Foundation

/// Pure-ish shaping layer for the dashboard activity timeline. Takes the durable
/// `ActivityLedger` + the live rule sets and produces a plain `[String: Any]`
/// payload ready for `JSONSerialization` → `window._activityTimeline(...)`.
///
/// Honesty constraint (see plan §11): segments carry no VLM category yet, so the
/// green→red on-task color is computed at QUERY time from signals we actually
/// have — `RuleEnforcementMirror` blocked/allowed sets, a small curated
/// distracting/productive list, else neutral. Idle (no domain + idle app) is
/// faint. `SegmentClassifier` owns the scoring; this type only buckets, groups,
/// and rounds.
///
/// All date math is in LOCAL time. Hour window is fixed at 7 AM … 11 PM (7…22)
/// for both the day rail and the week heat-grid.
enum ActivityTimelineQuery {

    // MARK: - Constants

    /// Inclusive hour window rendered in both day + week views (7 AM … 11 PM).
    static let firstHour = 7
    static let lastHour = 22

    /// Curated fallback lists — used only when a domain isn't covered by the
    /// user's own rules. Lowercased, bare hosts (subdomain match handled by
    /// SegmentClassifier).
    static let knownDistracting: Set<String> = [
        "youtube.com", "x.com", "twitter.com", "reddit.com", "instagram.com",
        "tiktok.com", "facebook.com", "netflix.com", "twitch.tv",
    ]
    static let knownProductive: Set<String> = [
        "github.com", "leetcode.com", "stackoverflow.com", "docs.google.com",
        "notion.so", "figma.com",
    ]

    // MARK: - Public entry

    /// Build the full day + week payload. Nil ledger → empty-but-valid payload.
    static func build(
        ledger: ActivityLedger?,
        ruleSets: EnforcementResolver.RuleSets,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [String: Any] {
        let inputs = ClassifierInputs(
            blockedDomains: ruleSets.blockedSites.union(ruleSets.blockedApps),
            allowedDomains: ruleSets.allowedSites.union(ruleSets.allowedApps),
            knownDistracting: knownDistracting,
            knownProductive: knownProductive
        )

        guard let ledger = ledger else {
            return emptyPayload(now: now, calendar: calendar)
        }

        let dayPayload = buildDay(ledger: ledger, inputs: inputs, day: now, calendar: calendar)
        let weekPayload = buildWeek(ledger: ledger, inputs: inputs, now: now, calendar: calendar)

        return ["day": dayPayload, "week": weekPayload]
    }

    // MARK: - Day

    private static func buildDay(
        ledger: ActivityLedger,
        inputs: ClassifierInputs,
        day: Date,
        calendar: Calendar
    ) -> [String: Any] {
        let (start, end) = dayBounds(day, calendar: calendar)
        let segs = ledger.segments(since: start, until: end)
        let hours = buildHours(segs, inputs: inputs, calendar: calendar, includeItems: true)

        var totalFocusedSec = 0.0
        var totalActiveSec = 0.0
        for seg in segs {
            let r = SegmentClassifier.hourScore([seg], inputs)
            totalFocusedSec += r.focusedSeconds
            totalActiveSec += r.activeSeconds
        }
        let onTaskPct = totalActiveSec > 0
            ? Int((totalFocusedSec / totalActiveSec * 100).rounded())
            : 0

        return [
            "date": dateString(start, calendar: calendar),
            "focusedMin": minutes(totalFocusedSec),
            "activeMin": minutes(totalActiveSec),
            "onTaskPct": onTaskPct,
            "hours": hours,
        ]
    }

    // MARK: - Week

    private static func buildWeek(
        ledger: ActivityLedger,
        inputs: ClassifierInputs,
        now: Date,
        calendar: Calendar
    ) -> [String: Any] {
        // Monday of the current week (ISO Mon=1).
        let monday = startOfISOWeek(now, calendar: calendar)
        let labels = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]

        var days: [[String: Any]] = []
        for offset in 0..<7 {
            guard let dayDate = calendar.date(byAdding: .day, value: offset, to: monday) else { continue }
            let (start, end) = dayBounds(dayDate, calendar: calendar)
            let segs = ledger.segments(since: start, until: end)
            // Week hours omit the per-site item list to keep the payload small;
            // the day view (or a future per-cell fetch) carries the breakdown.
            let hours = buildHours(segs, inputs: inputs, calendar: calendar, includeItems: true)

            var focusedSec = 0.0
            for seg in segs {
                focusedSec += SegmentClassifier.hourScore([seg], inputs).focusedSeconds
            }

            days.append([
                "label": labels[offset],
                "date": dateString(start, calendar: calendar),
                "focusedMin": minutes(focusedSec),
                "hours": hours,
            ])
        }
        return ["days": days]
    }

    // MARK: - Per-hour shaping

    /// Group `segs` by the local hour of their `start`, restricted to the fixed
    /// 7…22 window, and shape each hour into a payload dict.
    private static func buildHours(
        _ segs: [ActivitySegment],
        inputs: ClassifierInputs,
        calendar: Calendar,
        includeItems: Bool
    ) -> [[String: Any]] {
        // Split each segment at hour boundaries so every hour gets exactly the
        // portion that occurred within it. Bucketing a whole segment by its START
        // hour mis-files anything that crosses :00 — e.g. an Away stretch 9:59→10:16
        // would dump all 17 min onto 9 PM and leave 10 PM looking empty.
        var byHour: [Int: [ActivitySegment]] = [:]
        for seg in segs {
            var cursor = seg.start
            while cursor < seg.end {
                let comps = calendar.dateComponents([.year, .month, .day, .hour], from: cursor)
                guard let hourStart = calendar.date(from: comps),
                      let nextHour = calendar.date(byAdding: .hour, value: 1, to: hourStart) else {
                    // Fallback: attribute the remainder to the cursor's hour, unsplit.
                    let h = calendar.component(.hour, from: cursor)
                    byHour[h, default: []].append(ActivitySegment(
                        bundleId: seg.bundleId, appName: seg.appName, domain: seg.domain,
                        start: cursor, end: seg.end, category: seg.category))
                    break
                }
                let pieceEnd = min(seg.end, nextHour)
                let h = calendar.component(.hour, from: cursor)
                byHour[h, default: []].append(ActivitySegment(
                    bundleId: seg.bundleId, appName: seg.appName, domain: seg.domain,
                    start: cursor, end: pieceEnd, category: seg.category))
                cursor = pieceEnd
            }
        }

        var out: [[String: Any]] = []
        for hour in firstHour...lastHour {
            let hourSegs = byHour[hour] ?? []
            let r = SegmentClassifier.hourScore(hourSegs, inputs)

            var dict: [String: Any] = [
                "hour": hour,
                "score": r.score.map { $0 as Any } ?? NSNull(),
                "focusedMin": minutes(r.focusedSeconds),
                "activeMin": minutes(r.activeSeconds),
            ]
            if includeItems {
                dict["items"] = aggregateItems(hourSegs, inputs: inputs)
            }
            out.append(dict)
        }
        return out
    }

    /// Aggregate non-idle segments in an hour by `domain ?? appName`, sum minutes,
    /// sort desc, take the top 6, map each to an on-task kind string.
    private static func aggregateItems(
        _ segs: [ActivitySegment],
        inputs: ClassifierInputs
    ) -> [[String: Any]] {
        struct Bucket { var seconds = 0.0; var score = 0.0 }
        var buckets: [String: Bucket] = [:]
        var idleSeconds = 0.0

        for seg in segs {
            guard let s = SegmentClassifier.score(seg, inputs) else {
                idleSeconds += seg.durationSeconds   // away-time → shown as its own band
                continue
            }
            let key = (seg.domain?.isEmpty == false ? seg.domain! : seg.appName)
            var b = buckets[key] ?? Bucket()
            b.seconds += seg.durationSeconds
            // Track the dominant score for the kind label (duration-weighted mean).
            b.score += s * seg.durationSeconds
            buckets[key] = b
        }

        let sorted = buckets
            .map { (name: $0.key, seconds: $0.value.seconds, score: $0.value.seconds > 0 ? $0.value.score / $0.value.seconds : 0.5) }
            .sorted { $0.seconds > $1.seconds }
            .prefix(6)

        var items: [[String: Any]] = sorted.map { entry in
            [
                "name": entry.name,
                "kind": kind(for: entry.score),
                "minutes": minutes(entry.seconds),
            ]
        }
        // Surface away-time explicitly so the hour accounts for the full 60 min
        // instead of silently dropping idle stretches.
        if idleSeconds > 0 {
            items.append(["name": "Away", "kind": "idle", "minutes": minutes(idleSeconds)])
        }
        return items
    }

    // MARK: - Empty payload

    private static func emptyPayload(now: Date, calendar: Calendar) -> [String: Any] {
        let emptyHours: [[String: Any]] = (firstHour...lastHour).map { h in
            ["hour": h, "score": NSNull(), "focusedMin": 0, "activeMin": 0, "items": [[String: Any]]()]
        }
        let (start, _) = dayBounds(now, calendar: calendar)
        let dayDict: [String: Any] = [
            "date": dateString(start, calendar: calendar),
            "focusedMin": 0, "activeMin": 0, "onTaskPct": 0,
            "hours": emptyHours,
        ]

        let monday = startOfISOWeek(now, calendar: calendar)
        let labels = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
        var days: [[String: Any]] = []
        for offset in 0..<7 {
            let d = calendar.date(byAdding: .day, value: offset, to: monday) ?? monday
            let (s, _) = dayBounds(d, calendar: calendar)
            days.append([
                "label": labels[offset],
                "date": dateString(s, calendar: calendar),
                "focusedMin": 0,
                "hours": emptyHours,
            ])
        }
        return ["day": dayDict, "week": ["days": days]]
    }

    // MARK: - Helpers

    private static func minutes(_ seconds: Double) -> Int { Int((seconds / 60).rounded()) }

    /// >=0.75 onTask, <0.25 offTask, else neutral.
    private static func kind(for score: Double) -> String {
        if score >= 0.75 { return "onTask" }
        if score < 0.25 { return "offTask" }
        return "neutral"
    }

    /// Local midnight … next local midnight for the given date.
    private static func dayBounds(_ date: Date, calendar: Calendar) -> (Date, Date) {
        let start = calendar.startOfDay(for: date)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        return (start, end)
    }

    /// Monday (start of day) of the ISO week containing `date`. Mon=2 in the
    /// Gregorian `weekday` (Sun=1); we normalize to Monday-first.
    private static func startOfISOWeek(_ date: Date, calendar: Calendar) -> Date {
        let startOfToday = calendar.startOfDay(for: date)
        let weekday = calendar.component(.weekday, from: startOfToday)  // Sun=1 … Sat=7
        // Days since Monday: Mon(2)→0, Tue(3)→1 … Sun(1)→6.
        let daysSinceMonday = (weekday + 5) % 7
        return calendar.date(byAdding: .day, value: -daysSinceMonday, to: startOfToday) ?? startOfToday
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        return f
    }()

    private static func dateString(_ date: Date, calendar: Calendar) -> String {
        dayFormatter.timeZone = calendar.timeZone
        return dayFormatter.string(from: date)
    }
}

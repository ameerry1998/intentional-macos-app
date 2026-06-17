// SessionFocusScore.swift
//
// Projects-kill B2 (June 2026): derives the focus score the Mac sends on
// session stop (`POST /focus/toggle {action:"stop", focus_score}`).
//
// Why this source: the old per-block tick accountant (EarnedBrowseManager.
// blockFocusStats) was deleted in Rules R6 and had been producing all-zeros
// behind its feature flag long before that. The only live, honest signal of
// "how relevant was the user's screen during the session" is the relevance
// log — FocusMonitor.logAssessment appends one JSONL line per evaluation
// (~every 10s while a session is active) to
// `~/Library/Application Support/Intentional/relevance_log.jsonl`.
//
// Derivation: fraction of REAL relevance judgments inside the session window
// that came back `relevant == true`. Excluded so the score isn't inflated /
// polluted:
//   - `isEvent == true`  — red-shift / intervention / override EVENTS, not
//     assessments of what was on screen.
//   - `neutral == true`  — neutral-app entries are logged with
//     `relevant: true, confidence: 0` ("Neutral app", "AI override active");
//     they are explicitly NOT a judgment that the content matched the intent.
// Kept: `userOverride == true` lines — the user asserted relevance; honoring
// the override is the product contract.
//
// Fail-honest: fewer than `minimumSamples` qualifying assessments (session
// too short, monitor off, log unreadable) → nil. The caller sends no
// focus_score rather than a fabricated one.

import Foundation

enum SessionFocusScore {

    /// Max bytes read from the end of the log. Assessments are ~300 B at a
    /// 10s cadence (~2.6 MB/day of continuous sessions), so an 8 MB tail
    /// covers any plausible single session with a wide margin while keeping
    /// the read bounded (the full log grows unbounded — 26 MB+ in the wild).
    private static let tailReadBytes = 8 * 1024 * 1024

    /// Minimum qualifying assessments for a meaningful ratio (~30s of
    /// monitoring at the 10s cadence).
    static let minimumSamples = 3

    private static let isoFormatter = ISO8601DateFormatter()

    static func defaultLogURL() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Intentional")
            .appendingPathComponent("relevance_log.jsonl")
    }

    /// Returns the session's focus score in 0.0–1.0, or nil when no sound
    /// signal exists. Reads up to `tailReadBytes` from the end of the log —
    /// call off the main thread.
    static func compute(sessionStart: Date,
                        sessionEnd: Date = Date(),
                        logURL: URL? = nil) -> Double? {
        let url = logURL ?? defaultLogURL()
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        let fileSize = (try? handle.seekToEnd()) ?? 0
        let offset = fileSize > UInt64(tailReadBytes) ? fileSize - UInt64(tailReadBytes) : 0
        try? handle.seek(toOffset: offset)
        guard let data = try? handle.readToEnd(), !data.isEmpty else { return nil }

        var lines = data.split(separator: UInt8(ascii: "\n"))
        // Seeking mid-file may land mid-line; the first fragment is garbage.
        if offset > 0 && !lines.isEmpty { lines.removeFirst() }

        var relevant = 0
        var total = 0
        for line in lines {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let tsString = obj["timestamp"] as? String,
                  let ts = isoFormatter.date(from: tsString) else { continue }
            guard ts >= sessionStart && ts <= sessionEnd else { continue }
            if (obj["isEvent"] as? Bool) == true { continue }
            if (obj["neutral"] as? Bool) == true { continue }
            guard let isRelevant = obj["relevant"] as? Bool else { continue }
            total += 1
            if isRelevant { relevant += 1 }
        }

        guard total >= minimumSamples else { return nil }
        return Double(relevant) / Double(total)
    }

    // MARK: - Focus-weighted hour credit (Coach Period-Plan, Slice D, June 2026)
    //
    // Spec (`2026-06-17-coach-period-plan-design.md` → "Mac — focus-weighted hour
    // counting"): credit hours toward a Weekly Goal's target as
    //   Σ(session_minutes × focus_score)
    // over the goal's linked sessions in its week. A 2h session at 50% focus
    // credits 1h. `focus_score` is a 0.0–1.0 fraction (the value
    // `compute(...)` returns and the Mac sends on stop), so the math is just a
    // weighted sum of durations — no rescaling.
    //
    // The caller passes the goal's own sessions (already linked to the goal —
    // they come from `GET /intentions/{id}/sessions`), so no per-session
    // intention check is needed here. We only window them to the goal's week.

    /// Inclusive-start / exclusive-end week window for an ISO Monday date
    /// (e.g. "2026-06-15"). Returns nil if the string isn't a parseable date.
    /// Boundaries are computed in the current calendar (local time) so a
    /// session started "this week" by the user's clock counts this week.
    static func weekWindow(isoMonday: String) -> (start: Date, end: Date)? {
        let df = DateFormatter()
        df.calendar = Calendar(identifier: .gregorian)
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone.current
        df.dateFormat = "yyyy-MM-dd"
        guard let monday = df.date(from: isoMonday) else { return nil }
        let start = Calendar.current.startOfDay(for: monday)
        guard let end = Calendar.current.date(byAdding: .day, value: 7, to: start) else { return nil }
        return (start, end)
    }

    /// Focus-weighted hours credited toward a Weekly Goal's target, summed over
    /// `sessions` that started within `[window.start, window.end)`. Each session
    /// contributes `(durationSeconds / 3600) * focusScore`. Sessions missing a
    /// duration or a focus score contribute 0 (honest: no fabricated credit).
    /// When `window` is nil, all supplied sessions count (unscheduled goal).
    static func focusWeightedHours(sessions: [GoalSession],
                                   window: (start: Date, end: Date)?) -> Double {
        var hours = 0.0
        for s in sessions {
            if let w = window {
                guard s.startedAt >= w.start && s.startedAt < w.end else { continue }
            }
            guard let secs = s.durationSeconds, secs > 0,
                  let score = s.focusScore else { continue }
            // focusScore is a 0.0–1.0 fraction; clamp defensively.
            let frac = max(0.0, min(1.0, score))
            hours += (Double(secs) / 3600.0) * frac
        }
        return hours
    }

    /// Convenience: focus-weighted hours for a goal identified by its ISO-Monday
    /// `weekOf` (nil = unscheduled → all sessions count).
    static func focusWeightedHours(sessions: [GoalSession], weekOf: String?) -> Double {
        let window = weekOf.flatMap { weekWindow(isoMonday: $0) }
        return focusWeightedHours(sessions: sessions, window: window)
    }
}

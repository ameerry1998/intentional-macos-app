import Foundation

/// Durable, append-only store of closed `ActivitySegment`s — one JSON object per
/// line (JSONL), ISO8601 timestamps. Source of truth for history/charts and for
/// rebuilding the live `DailyUsageRollup` on launch.
///
/// Foundation-only so it compiles standalone for the repo's `swiftc` test harness.
/// Appends use a `FileHandle` seek-to-end (mirrors FocusMonitor's relevance_log.jsonl
/// persistence) so we never load the whole file just to add a line.
final class ActivityLedger {
    private let fileURL: URL

    /// Shared encoder/decoder with ISO8601 date strategy (matches the on-disk format).
    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        return f
    }()

    /// Explicit-path init (used by tests with a temp file).
    init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// Production default: `~/Library/Application Support/Intentional/activity_segments.jsonl`.
    convenience init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Intentional", isDirectory: true)
        self.init(fileURL: dir.appendingPathComponent("activity_segments.jsonl"))
    }

    // MARK: - Append

    /// Encode one segment to a single line and append it. Creates the file/dirs if
    /// missing. Append-only — does not rewrite the whole file.
    func append(_ segment: ActivitySegment) {
        guard let data = try? Self.encoder.encode(segment),
              var line = String(data: data, encoding: .utf8) else { return }
        line += "\n"
        guard let lineData = line.data(using: .utf8) else { return }

        if let handle = try? FileHandle(forWritingTo: fileURL) {
            handle.seekToEndOfFile()
            handle.write(lineData)
            handle.closeFile()
        } else {
            // File (or its dir) doesn't exist yet — create the directory then write.
            try? FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? lineData.write(to: fileURL, options: .atomic)
        }
    }

    // MARK: - Reads

    /// Decode every non-empty line; skip undecodable lines defensively.
    func allSegments() -> [ActivitySegment] {
        guard let raw = try? String(contentsOf: fileURL, encoding: .utf8) else { return [] }
        var out: [ActivitySegment] = []
        for line in raw.split(separator: "\n", omittingEmptySubsequences: true) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            guard let data = trimmed.data(using: .utf8),
                  let seg = try? Self.decoder.decode(ActivitySegment.self, from: data) else { continue }
            out.append(seg)
        }
        return out
    }

    /// Segments overlapping the half-open window — `end > since && start < until`.
    func segments(since: Date, until: Date = Date.distantFuture) -> [ActivitySegment] {
        allSegments().filter { $0.end > since && $0.start < until }
    }

    /// Segments whose `start` falls on the given local day (yyyy-MM-dd).
    func todaySegments(day: String) -> [ActivitySegment] {
        allSegments().filter { Self.dayFormatter.string(from: $0.start) == day }
    }

    /// Sum of clipped durations per domain over the window (nil-domain skipped).
    func totalsByDomain(since: Date, until: Date = Date.distantFuture) -> [String: TimeInterval] {
        var totals: [String: TimeInterval] = [:]
        for seg in segments(since: since, until: until) {
            guard let domain = seg.domain else { continue }
            totals[domain, default: 0] += clippedDuration(seg, since: since, until: until)
        }
        return totals
    }

    /// Sum of clipped durations per app bundle id over the window.
    func totalsByApp(since: Date, until: Date = Date.distantFuture) -> [String: TimeInterval] {
        var totals: [String: TimeInterval] = [:]
        for seg in segments(since: since, until: until) {
            totals[seg.bundleId, default: 0] += clippedDuration(seg, since: since, until: until)
        }
        return totals
    }

    /// Rewrite the file keeping only segments whose `end` is newer than `now - days`.
    func pruneOlderThan(days: Int) {
        let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
        let kept = allSegments().filter { $0.end > cutoff }
        var blob = ""
        for seg in kept {
            guard let data = try? Self.encoder.encode(seg),
                  let line = String(data: data, encoding: .utf8) else { continue }
            blob += line + "\n"
        }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? blob.write(to: fileURL, atomically: true, encoding: .utf8)
    }

    // MARK: - Helpers

    private func clippedDuration(_ seg: ActivitySegment, since: Date, until: Date) -> TimeInterval {
        let lo = max(seg.start, since)
        let hi = min(seg.end, until)
        return max(0, hi.timeIntervalSince(lo))
    }
}

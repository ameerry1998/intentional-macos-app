import Foundation

/// One contiguous slice of "what the user was on" — emitted when the active
/// target changes, the user goes idle, the frontmost app disappears, the local
/// day rolls over, or an explicit flush happens.
struct ActivitySegment: Codable, Equatable {
    let bundleId: String          // frontmost app bundle id
    let appName: String           // localized app name
    let domain: String?           // browser host if a browser was frontmost, else nil
    let start: Date
    let end: Date
    var category: String?         // best-effort category, else nil

    var durationSeconds: Double { end.timeIntervalSince(start) }

    /// Stable identity for "what am I on" — collapses consecutive same-target ticks.
    var targetKey: String { domain ?? bundleId }
}

/// One sensing observation (produced by the live tick).
struct ActivityObservation: Equatable {
    let timestamp: Date
    let bundleId: String?         // nil when nothing frontmost / unknown
    let appName: String
    let domain: String?
    let idle: Bool                // true when idle past threshold (don't accrue)
    var category: String?         // optional latest category for this target
}

/// Pure segmentation state machine. Foundation-only, no AppKit / disk / timers.
///
/// Fed observations in time order via `ingest(_:)`. Maintains exactly one open
/// segment and emits a closed `ActivitySegment` whenever the active target
/// changes, the user goes idle, the frontmost app disappears, or the local day
/// rolls over. `flush(now:)` closes any open segment (used at app quit / midnight).
final class ActivitySegmenter {
    private var open: (obs: ActivityObservation, start: Date)?
    private var currentDay: String?

    /// Local-day derivation. Injectable so tests can drive day rollover
    /// deterministically without a real clock / timezone dependency.
    private let dayString: (Date) -> String

    /// Default day formatter: local timezone, POSIX locale, `yyyy-MM-dd`.
    static func localDayString(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        return f.string(from: date)
    }

    init(dayString: @escaping (Date) -> String = ActivitySegmenter.localDayString) {
        self.dayString = dayString
    }

    /// Feed one observation. Returns any segments closed by this observation (0 or 1).
    @discardableResult
    func ingest(_ o: ActivityObservation) -> [ActivitySegment] {
        let day = dayString(o.timestamp)
        var closed: [ActivitySegment] = []

        // Day rollover closes the open segment at this observation's time.
        if let cur = currentDay, cur != day, let seg = closeOpen(at: o.timestamp) {
            closed.append(seg)
        }
        currentDay = day

        // Idle closes the open segment and opens nothing.
        if o.idle {
            if let seg = closeOpen(at: o.timestamp) { closed.append(seg) }
            return closed
        }

        // No usable target (nothing frontmost) → close, open nothing.
        guard o.bundleId != nil else {
            if let seg = closeOpen(at: o.timestamp) { closed.append(seg) }
            return closed
        }

        // Target change closes prior + opens new; same target keeps it open.
        if let cur = open {
            if targetKey(cur.obs) != targetKey(o) {
                if let seg = closeOpen(at: o.timestamp) { closed.append(seg) }
                open = (o, o.timestamp)
            } else if cur.obs.category == nil, o.category != nil {
                // Same target: adopt a category that arrived on a later observation.
                let enriched = ActivityObservation(
                    timestamp: cur.obs.timestamp,
                    bundleId: cur.obs.bundleId,
                    appName: cur.obs.appName,
                    domain: cur.obs.domain,
                    idle: false,
                    category: o.category
                )
                open = (enriched, cur.start)
            }
        } else {
            open = (o, o.timestamp)
        }
        return closed
    }

    /// Close any open segment at `now` (app quit / explicit flush). Idempotent.
    @discardableResult
    func flush(now: Date) -> [ActivitySegment] {
        if let seg = closeOpen(at: now) { return [seg] }
        return []
    }

    private func targetKey(_ o: ActivityObservation) -> String { o.domain ?? o.bundleId ?? "" }

    private func closeOpen(at end: Date) -> ActivitySegment? {
        guard let cur = open else { return nil }
        open = nil
        guard end > cur.start else { return nil }   // drop zero/negative-duration
        return ActivitySegment(
            bundleId: cur.obs.bundleId ?? "",
            appName: cur.obs.appName,
            domain: cur.obs.domain,
            start: cur.start,
            end: end,
            category: cur.obs.category
        )
    }
}

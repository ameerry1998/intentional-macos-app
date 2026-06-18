import Foundation

/// Live per-target "seconds today" counter behind the activity ledger.
///
/// Keeps running totals for the CURRENT local day only, in two parallel maps:
/// one keyed by browser domain, one keyed by app bundle id. A future per-target
/// cap (e.g. "Facebook 15 min/day") reads `secondsToday(domain:day:)` in O(1).
///
/// The day is passed in explicitly as a `String` (`yyyy-MM-dd`) so behavior is
/// test-deterministic — no clock or timezone dependency. Whenever an `accrue`
/// or `rebuild` arrives on a different day than the one stored, both maps reset
/// and the stored day advances. Reads for a day other than the stored one
/// return 0 (the totals are for "today" only).
///
/// Foundation-only: no AppKit, no disk, no timers.
final class DailyUsageRollup {
    private var currentDay: String?
    private var domainSeconds: [String: Double] = [:]
    private var bundleSeconds: [String: Double] = [:]

    init() {}

    /// Add `seconds` to the running totals for `day`. If `day` differs from the
    /// stored current day, both maps reset first and the current day advances.
    /// The bundleId bucket always updates; the domain bucket updates only when
    /// `domain` is non-nil.
    func accrue(domain: String?, bundleId: String, seconds: Double, day: String) {
        rollIfNeeded(to: day)
        bundleSeconds[bundleId, default: 0] += seconds
        if let domain = domain {
            domainSeconds[domain, default: 0] += seconds
        }
    }

    /// Seconds accrued today for a browser domain. Returns 0 if `day` is not the
    /// stored current day or the domain has no bucket.
    func secondsToday(domain: String, day: String) -> Double {
        guard day == currentDay else { return 0 }
        return domainSeconds[domain] ?? 0
    }

    /// Seconds accrued today for an app bundle id. Returns 0 if `day` is not the
    /// stored current day or the bundle id has no bucket.
    func secondsToday(bundleId: String, day: String) -> Double {
        guard day == currentDay else { return 0 }
        return bundleSeconds[bundleId] ?? 0
    }

    /// Reset to `day` and re-sum from a set of (today's) segments. Used on launch
    /// to recover today's totals from the durable ledger. Each segment's
    /// `durationSeconds` adds to its bundleId bucket and (if non-nil) its domain
    /// bucket.
    func rebuild(fromTodaySegments segments: [ActivitySegment], day: String) {
        reset(to: day)
        for s in segments {
            bundleSeconds[s.bundleId, default: 0] += s.durationSeconds
            if let domain = s.domain {
                domainSeconds[domain, default: 0] += s.durationSeconds
            }
        }
    }

    private func rollIfNeeded(to day: String) {
        if currentDay != day { reset(to: day) }
    }

    private func reset(to day: String) {
        currentDay = day
        domainSeconds.removeAll()
        bundleSeconds.removeAll()
    }
}

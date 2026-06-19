import Foundation

/// Coarse on-task verdict for an activity segment / aggregated hour.
enum OnTask {
    case onTask     // green
    case neutral    // amber
    case offTask    // red
    case idle       // faint / away
}

/// The inputs that decide whether a segment was on-task. All sets are matched
/// case-insensitively with exact-or-subdomain matching for hosts, and exact
/// match for bundle ids (the allow/known sets may hold either). Precedence
/// mirrors `EnforcementResolver`: allow beats block.
struct ClassifierInputs {
    var blockedDomains: Set<String> = []    // 🚫 + ⏳ → off-task
    var allowedDomains: Set<String> = []    // ✅ + goal-allow → on-task (wins)
    var knownDistracting: Set<String> = []  // curated fallback → off-task
    var knownProductive: Set<String> = []   // curated fallback → on-task

    /// Pre-lowercased mirrors, computed lazily on access.
    fileprivate func lowered(_ s: Set<String>) -> Set<String> { Set(s.map { $0.lowercased() }) }
}

/// Pure classifier — Foundation-only, no AppKit / disk / timers. Source of truth
/// for the green→red activity timeline color.
enum SegmentClassifier {

    /// 0.0 (off-task / red) … 1.0 (on-task / green). `nil` = idle / away (faint).
    static func score(_ seg: ActivitySegment, _ inp: ClassifierInputs) -> Double? {
        if isIdle(seg) { return nil }

        let allowed = inp.lowered(inp.allowedDomains)
        let blocked = inp.lowered(inp.blockedDomains)
        let distracting = inp.lowered(inp.knownDistracting)
        let productive = inp.lowered(inp.knownProductive)

        if let domain = seg.domain, !domain.isEmpty {
            let host = domain.lowercased()
            // Allow wins (precedence: allow beats block).
            if hostMatches(host, allowed) { return 1.0 }
            if hostMatches(host, blocked) || hostMatches(host, distracting) { return 0.05 }
            if hostMatches(host, productive) { return 0.95 }
            return 0.5
        }

        // Native app (no domain) — match the bundle id against the same sets.
        let bid = seg.bundleId.lowercased()
        if allowed.contains(bid) || productive.contains(bid) { return 0.95 }
        if blocked.contains(bid) || distracting.contains(bid) { return 0.05 }
        return 0.5
    }

    /// Coarse bucket for a single segment.
    static func bucket(_ seg: ActivitySegment, _ inp: ClassifierInputs) -> OnTask {
        bucket(for: score(seg, inp))
    }

    /// Bucket mapping from a raw score: nil→idle, <0.25→offTask, <0.75→neutral, else onTask.
    static func bucket(for score: Double?) -> OnTask {
        guard let s = score else { return .idle }
        if s < 0.25 { return .offTask }
        if s < 0.75 { return .neutral }
        return .onTask
    }

    /// Collapse a set of segments (e.g. one hour) into a single color.
    /// - activeSeconds: Σ duration over non-idle segments.
    /// - focusedSeconds: Σ duration over segments scoring ≥ 0.75.
    /// - score: duration-weighted mean of segment scores, or nil when the hour
    ///   had no active (all-idle) time.
    static func hourScore(_ segs: [ActivitySegment], _ inp: ClassifierInputs)
        -> (score: Double?, focusedSeconds: Double, activeSeconds: Double) {
        var weightedSum = 0.0
        var activeSeconds = 0.0
        var focusedSeconds = 0.0

        for seg in segs {
            guard let s = score(seg, inp) else { continue }  // idle excluded
            let dur = seg.durationSeconds
            weightedSum += s * dur
            activeSeconds += dur
            if s >= 0.75 { focusedSeconds += dur }
        }

        guard activeSeconds > 0 else {
            return (nil, focusedSeconds, activeSeconds)
        }
        return (weightedSum / activeSeconds, focusedSeconds, activeSeconds)
    }

    // MARK: - helpers

    private static func isIdle(_ seg: ActivitySegment) -> Bool {
        if seg.bundleId.isEmpty { return true }
        if seg.bundleId.lowercased() == "idle" { return true }   // away-time sentinel
        if seg.appName.lowercased() == "idle" || seg.appName.lowercased() == "away" { return true }
        return false
    }

    /// Exact-or-subdomain match: host == d || host.hasSuffix("." + d). Sets are
    /// already lowercased; host is lowercased by the caller.
    private static func hostMatches(_ host: String, _ domains: Set<String>) -> Bool {
        if domains.contains(host) { return true }
        for d in domains where host.hasSuffix("." + d) { return true }
        return false
    }
}

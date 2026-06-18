import Foundation

/// Pure-math utilities for the Morning Planning Gate's "substantive plan" check.
///
/// These functions operate on plain `(startMinutes, endMinutes)` tuples so they
/// are completely dependency-free and trivially unit-testable.  `ScheduleManager`
/// delegates its static `planCoverageFraction` / `hasSubstantivePlan` helpers to
/// this module.
enum PlanCoverageCalc {

    /// Fraction (0...1) of the [wakeMinutes, bedtimeMinutes) window covered by the
    /// UNION of the given intervals (overlaps not double-counted, intervals clipped
    /// to the window). Returns 0 for a non-positive window — never divides by zero.
    static func coverageFraction(
        intervals: [(start: Int, end: Int)],
        wakeMinutes: Int,
        bedtimeMinutes: Int
    ) -> Double {
        let windowLength = bedtimeMinutes - wakeMinutes
        guard windowLength > 0 else { return 0.0 }

        // Clip each interval to the window and discard zero-length results.
        var clipped: [(Int, Int)] = intervals.compactMap { iv in
            let s = max(iv.start, wakeMinutes)
            let e = min(iv.end, bedtimeMinutes)
            return e > s ? (s, e) : nil
        }
        guard !clipped.isEmpty else { return 0.0 }

        // Merge overlapping intervals; sum covered minutes.
        clipped.sort { $0.0 < $1.0 }
        var covered = 0
        var curStart = clipped[0].0
        var curEnd = clipped[0].1
        for (s, e) in clipped.dropFirst() {
            if s > curEnd {
                covered += curEnd - curStart
                curStart = s
                curEnd = e
            } else {
                curEnd = max(curEnd, e)
            }
        }
        covered += curEnd - curStart

        return Double(covered) / Double(windowLength)
    }

    /// True when the intervals cover at least `threshold` of the wake→bedtime window.
    static func hasSubstantiveCoverage(
        intervals: [(start: Int, end: Int)],
        wakeMinutes: Int,
        bedtimeMinutes: Int,
        threshold: Double
    ) -> Bool {
        coverageFraction(intervals: intervals, wakeMinutes: wakeMinutes, bedtimeMinutes: bedtimeMinutes) >= threshold
    }
}

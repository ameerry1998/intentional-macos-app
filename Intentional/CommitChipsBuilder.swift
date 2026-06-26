import Foundation

/// Pure selector: from the device's intentions, pick the Weekly Goals that are
/// commit-chip candidates for "what's the next hour for?" (Group C, D15).
///
/// Scoped to the current ISO week (D1/D2). See `chips(...)` for the full rule.
enum CommitChipsBuilder {
    /// Commit-an-hour chips, scoped to the CURRENT ISO week (D1/D2). A goal
    /// belongs to its week via `weekOf`; prior-week goals and unscheduled goals
    /// (weekOf == nil) are archived *by construction* and fall out here. Within the
    /// week we drop blanks, dedupe by normalized title, sort in_progress → planned
    /// → slipped (then createdAt), and cap at 8. `now` is unused (kept for the
    /// caller's signature stability).
    static func chips(from intentions: [Intention],
                      weekOf: String,
                      now: Date = Date()) -> [(id: UUID, title: String)] {
        let candidates = intentions.filter {
            $0.deletedAt == nil
                && $0.weekOf == weekOf
                && $0.status != .done
                && $0.status != .dropped
                && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let sorted = candidates.sorted { a, b in
            let ra = statusRank(a.status), rb = statusRank(b.status)
            if ra != rb { return ra < rb }
            return a.createdAt < b.createdAt
        }
        var seen = Set<String>()
        var deduped: [Intention] = []
        for g in sorted {
            let key = g.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if seen.insert(key).inserted { deduped.append(g) }
        }
        return deduped.prefix(8).map { (id: $0.id, title: $0.name) }
    }

    /// Active goals you're on surface first: in_progress, then planned, then slipped.
    private static func statusRank(_ s: GoalStatus) -> Int {
        switch s {
        case .inProgress: return 0
        case .planned: return 1
        case .slipped: return 2
        default: return 3   // .done/.dropped already filtered; defensive
        }
    }
}

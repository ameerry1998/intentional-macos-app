import Foundation

/// Pure selector: from the device's intentions, pick the Weekly Goals that are
/// commit-chip candidates for "what's the next hour for?" (Group C, D15).
///
/// A candidate is an intention that is:
///   - not soft-deleted (caller already filters tombstones via active(), but we
///     re-check defensively), AND
///   - not a finished/abandoned goal (status .done / .dropped are excluded —
///     you don't commit an hour to a goal you've closed out).
///
/// FIX B: candidates are NOT scoped to the current ISO week. A goal from a prior
/// week, a slipped goal, or an unscheduled goal is still a valid thing to commit
/// the next hour to. `weekOf` is retained in the signature (now unused) so the
/// caller FocusMonitor.showPlanlessGate needs no change.
///
/// Order is preserved from the input (IntentionStore.active() already sorts by
/// createdAt ascending). Returned as lightweight (id, title) tuples the chip row
/// renders directly.
enum CommitChipsBuilder {
    static func chips(from intentions: [Intention],
                      weekOf: String,
                      now: Date = Date()) -> [(id: UUID, title: String)] {
        // FIX B: the commit-an-hour chips are no longer scoped to the current ISO
        // week. Any active goal (planned / in_progress / slipped, any week or
        // unscheduled) is a valid thing to commit the next hour to. `weekOf` and
        // `now` are now unused — kept in the signature so the caller
        // (FocusMonitor.showPlanlessGate) needs no change.
        let candidates: [Intention] = intentions.filter {
            $0.deletedAt == nil && $0.status != .done && $0.status != .dropped
        }
        return candidates.map { (id: $0.id, title: $0.name) }
    }
}

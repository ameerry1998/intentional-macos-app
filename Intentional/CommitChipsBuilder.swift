import Foundation

/// Pure selector: from the device's intentions, pick the Weekly Goals that are
/// commit-chip candidates for "what's the next hour for?" (Group C, D15).
///
/// A candidate is an intention that is:
///   - scheduled to THIS week (weekOf == the current ISO-Monday string), AND
///   - not soft-deleted (caller already filters tombstones via active(), but we
///     re-check defensively), AND
///   - not a finished/abandoned goal (status .done / .dropped are excluded —
///     you don't commit an hour to a goal you've closed out).
///
/// Order is preserved from the input (IntentionStore.active() already sorts by
/// createdAt ascending). Returned as lightweight (id, title) tuples the chip row
/// renders directly.
enum CommitChipsBuilder {
    static func chips(from intentions: [Intention],
                      weekOf: String,
                      now: Date = Date()) -> [(id: UUID, title: String)] {
        // `now` is reserved for future "this-hour" filtering; currently unused.
        let candidates: [Intention] = intentions.filter {
            $0.deletedAt == nil && $0.weekOf == weekOf
                && $0.status != .done && $0.status != .dropped
        }
        return candidates.map { (id: $0.id, title: $0.name) }
    }
}

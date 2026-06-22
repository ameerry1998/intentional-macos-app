// EarnedMinutesDisplay.swift
//
// Pure helper mirroring the backend /allowance/earn crediting math so the
// block-end celebration card and ⏳ pill can show REAL earned-break minutes
// locally, without racing the async earn POST. DISPLAY ONLY — this does not
// earn, spend, or persist anything. The server remains the source of truth for
// the actual allowance balance (RuleStore.earn).
//
// Crediting rule (matches backend): credited = floor(focusedMinutes / earnRate),
// clamped to the remaining bank room (bankCap - availableBefore), never negative.

import Foundation

enum EarnedMinutesDisplay {
    /// Earned break minutes to DISPLAY for a just-ended focus session.
    /// - focusedMinutes: wall-clock minutes of the ended session.
    /// - earnRate: minutes of focus per 1 earned minute (5:1 default; clamped ≥ 1).
    /// - availableBefore: allowance minutes available before this earn.
    /// - bankCap: max bankable allowance minutes (60 default).
    static func earnedMinutesForDisplay(focusedMinutes: Int, earnRate: Int, availableBefore: Int, bankCap: Int) -> Int {
        let rate = max(1, earnRate)
        let raw = focusedMinutes / rate
        let room = max(0, bankCap - availableBefore)
        return max(0, min(raw, room))
    }
}

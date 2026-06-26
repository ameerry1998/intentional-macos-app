// Intentional/PlanningMode.swift
//
// Hourly-Commitment-Loop (Group A, 2026-06-22). Replaces the binary
// "Force morning planning" toggle with a 3-state preference:
//
//   • off          — no morning gate at all
//   • planAhead    — the legacy day-coverage gate (≥70% of waking hours planned)
//   • planOnTheFly  — commit-by-the-hour: the wall fires whenever you're out of
//                    session and not currently reprieved (gate reshape lands in a
//                    later group; this file only owns the preference + reprieve).
//
// Back-compat: existing installs only have the legacy Bool
// `forceMorningPlanningEnabled`. `current()` maps it the first time, until the
// user picks an explicit mode (which writes `planningMode`). We deliberately do
// NOT register a UserDefaults default for `planningMode` — a registered default
// would make `object(forKey:)` non-nil and skip the legacy mapping below.
import Foundation

enum PlanningMode: String, Codable {
    case off
    case planAhead
    case planOnTheFly

    private static let key = "planningMode"
    private static let legacyBoolKey = "forceMorningPlanningEnabled"

    /// Strictness ordering. Higher rank = stricter; `.off` is the loosest
    /// (the gate is disabled). This is the single source of truth for how the
    /// three modes are ordered — keep any UI / JS gate in sync with it rather
    /// than re-encoding the ordering.
    var strictnessRank: Int {
        switch self {
        case .off: return 0
        case .planAhead: return 1
        case .planOnTheFly: return 2
        }
    }

    /// Loosening = moving toward `.off` (a lower strictness rank). Used to decide
    /// whether a mode change is partner-gated under Strict Mode.
    static func isLoosening(from current: PlanningMode, to next: PlanningMode) -> Bool {
        next.strictnessRank < current.strictnessRank
    }

    /// Production accessor.
    static func current() -> PlanningMode { current(defaults: .standard) }

    /// Injectable for the standalone test harness.
    static func current(defaults: UserDefaults) -> PlanningMode {
        if let raw = defaults.string(forKey: key), let mode = PlanningMode(rawValue: raw) {
            return mode
        }
        // No explicit planningMode yet → map the legacy Bool.
        // Absent OR true  → planOnTheFly (the default posture).
        // Explicit false  → off.
        if defaults.object(forKey: legacyBoolKey) == nil { return .planOnTheFly }
        return defaults.bool(forKey: legacyBoolKey) ? .planOnTheFly : .off
    }

    static func set(_ mode: PlanningMode) { set(mode, defaults: .standard) }

    static func set(_ mode: PlanningMode, defaults: UserDefaults) {
        defaults.set(mode.rawValue, forKey: key)
    }
}

/// "I'll plan later" reprieve — a short, capped escape valve from the planless
/// wall. 30-minute window, max 3 grants per local day. Persisted in UserDefaults
/// keyed by the local day so a fresh day resets the count.
///
/// The gate reshape that *reads* `reprieveActive` lands in a later group; this
/// type is built now so that group can consume it without re-deriving the
/// per-day bookkeeping.
struct PlanLaterReprieve {
    static let reprieveDurationMinutes = 30
    static let reprieveDailyCap = 3

    private static let untilKey = "planLaterReprieveUntilEpoch"   // Double (epoch seconds)
    private static let dayKey   = "planLaterReprieveDay"          // String (yyyy-MM-dd)
    private static let countKey = "planLaterReprieveCount"        // Int

    private let defaults: UserDefaults
    private let dayString: () -> String

    /// Default day formatter: local timezone, POSIX locale, `yyyy-MM-dd`
    /// (mirrors `ActivitySegmenter.localDayString` so the default has no
    /// cross-file dependency and the standalone test recipe compiles as-is).
    static func localDayString(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        return f.string(from: date)
    }

    /// `dayString` defaults to the app-wide local-day string; the test harness
    /// injects a deterministic closure (mirrors `ActivitySegmenter(dayString:)`).
    init(defaults: UserDefaults = .standard,
         dayString: @escaping () -> String = { PlanLaterReprieve.localDayString() }) {
        self.defaults = defaults
        self.dayString = dayString
    }

    /// True while an unexpired reprieve window is open.
    func reprieveActive(now: Date = Date()) -> Bool {
        let until = defaults.double(forKey: Self.untilKey)   // 0.0 when never set
        return until > now.timeIntervalSince1970
    }

    /// How many grants remain today (resets implicitly on a new local day).
    func remainingReprievesToday(now: Date = Date()) -> Int {
        let used = countForToday()
        return max(0, Self.reprieveDailyCap - used)
    }

    /// Opens a 30-min reprieve. Returns false (and changes nothing) if today's
    /// cap is already reached. On a new local day the count resets to 0 first.
    @discardableResult
    func grantReprieve(now: Date = Date()) -> Bool {
        let used = countForToday()
        guard used < Self.reprieveDailyCap else { return false }
        defaults.set(dayString(), forKey: Self.dayKey)
        defaults.set(used + 1, forKey: Self.countKey)
        let until = now.addingTimeInterval(TimeInterval(Self.reprieveDurationMinutes * 60))
        defaults.set(until.timeIntervalSince1970, forKey: Self.untilKey)
        return true
    }

    /// The reprieve count scoped to the *current* local day. If the stored day
    /// string is from a previous day (or absent), today's count is 0.
    private func countForToday() -> Int {
        let storedDay = defaults.string(forKey: Self.dayKey)
        guard storedDay == dayString() else { return 0 }
        return defaults.integer(forKey: Self.countKey)
    }
}

// MARK: - Pure gate decision (Plan-on-the-Fly)

/// Dependency-free decision for the Plan-on-the-Fly hourly wall. Kept pure so it
/// is standalone-`swiftc`-testable (FocusMonitor cannot compile in isolation).
///
/// Mirrors `FocusMonitor.morningGateEngaged()`'s guards, scoped to the
/// Plan-on-the-Fly mode: the wall fires iff the mode is `.planOnTheFly`, the user
/// is NOT in a focus session, NO scheduled block is current, it is NOT bedtime,
/// the clock is inside the wake→bedtime window, and there is NO active "I'll plan
/// later" reprieve. In `.off` and `.planAhead`, this predicate is never the
/// decider (returns false) — `.planAhead` uses the 0.70 day-coverage check.
enum PlanlessGateLogic {
    static func planOnTheFlyWallShouldFire(
        mode: PlanningMode,
        isOn: Bool,
        hasCurrentBlock: Bool,
        isBedtime: Bool,
        withinWakeWindow: Bool,
        reprieveActive: Bool
    ) -> Bool {
        guard mode == .planOnTheFly else { return false }
        guard !isOn else { return false }
        guard !hasCurrentBlock else { return false }
        guard !isBedtime else { return false }
        guard withinWakeWindow else { return false }
        return !reprieveActive
    }
}

// MARK: - PlanningGates (two independent daily/hourly switches)

/// Replaces the mutually-exclusive `PlanningMode` with two independent booleans:
/// the daily "plan your day" gate and the hourly "commit an hour" wall. One-shot
/// migration seeds them from the legacy `planningMode` / `forceMorningPlanningEnabled`
/// the first time, then the booleans own the state. We do NOT register UserDefaults
/// defaults for the bools (a registered default would defeat the legacy mapping).
enum PlanningGates {
    private static let dailyKey = "dailyGateEnabled"
    private static let hourlyKey = "hourlyGateEnabled"
    private static let migratedKey = "planningGatesMigratedV1"
    private static let legacyModeKey = "planningMode"
    private static let legacyBoolKey = "forceMorningPlanningEnabled"

    /// Pure legacy→(daily,hourly) mapping. Exposed for the standalone test.
    static func seedFromLegacy(defaults: UserDefaults) -> (daily: Bool, hourly: Bool) {
        if let raw = defaults.string(forKey: legacyModeKey) {
            switch raw {
            case "off": return (false, false)
            case "planAhead": return (true, false)
            case "planOnTheFly": return (false, true)
            default: break
            }
        }
        // No explicit mode yet → honor the legacy Bool, default posture = hourly.
        if defaults.object(forKey: legacyBoolKey) == nil { return (false, true) }
        return defaults.bool(forKey: legacyBoolKey) ? (false, true) : (false, false)
    }

    static func migrateIfNeeded(defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: migratedKey) else { return }
        let seed = seedFromLegacy(defaults: defaults)
        defaults.set(seed.daily, forKey: dailyKey)
        defaults.set(seed.hourly, forKey: hourlyKey)
        defaults.set(true, forKey: migratedKey)
    }

    static var dailyEnabled: Bool { dailyEnabled(defaults: .standard) }
    static func dailyEnabled(defaults: UserDefaults) -> Bool {
        migrateIfNeeded(defaults: defaults); return defaults.bool(forKey: dailyKey)
    }
    static var hourlyEnabled: Bool { hourlyEnabled(defaults: .standard) }
    static func hourlyEnabled(defaults: UserDefaults) -> Bool {
        migrateIfNeeded(defaults: defaults); return defaults.bool(forKey: hourlyKey)
    }

    static func setDaily(_ on: Bool, defaults: UserDefaults = .standard) {
        migrateIfNeeded(defaults: defaults); defaults.set(on, forKey: dailyKey)
    }
    static func setHourly(_ on: Bool, defaults: UserDefaults = .standard) {
        migrateIfNeeded(defaults: defaults); defaults.set(on, forKey: hourlyKey)
    }

    /// Strict-Mode loosening = disabling a gate that was on. Tightening is free.
    static func isLoosening(oldDaily: Bool, oldHourly: Bool,
                            newDaily: Bool, newHourly: Bool) -> Bool {
        (oldDaily && !newDaily) || (oldHourly && !newHourly)
    }
}

// MARK: - PlanlessGateComposition (which wall fires when both gates are on)

/// Pure precedence: the daily gate governs while the day is unplanned (the
/// once/day "plan your day" moment); once the day is planned (or daily is off),
/// the hourly wall fills uncommitted active hours. Both off → no gate.
enum PlanlessGateComposition {
    enum Decision: Equatable { case none, daily, hourly }
    static func decide(dailyEnabled: Bool, hourlyEnabled: Bool,
                       dailyPlanUnsatisfied: Bool, hourlyGuardsPass: Bool) -> Decision {
        if dailyEnabled && dailyPlanUnsatisfied { return .daily }
        if hourlyEnabled && hourlyGuardsPass { return .hourly }
        return .none
    }
}

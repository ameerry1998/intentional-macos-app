import Foundation
import AppKit

/// Single source of truth for "is the app enforcing right now."
///
/// Replaces IntentionalModeController + FocusSessionManager. All enforcement
/// components (FocusMonitor, SwitchInterventionCoordinator, blocking) consult
/// `isOn` instead of inferring state from TimeState / session presence.
///
/// Three states:
///   - .off      — free time. Enforcement dormant.
///   - .focus    — full intervention bundle active. Optional intention metadata.
///   - .bedtime  — wind-down enforcement. Different blocklist, no AI scoring.
final class FocusModeController {

    enum State: String {
        case off
        case focus
        case bedtime
    }

    enum ActivationSource: String {
        case manual          // dashboard toggle, Cmd+Shift+P
        case schedule        // ScheduleManager.onBlockChanged
        case puck            // iPhone / Puck physical
        case crossDevice     // any other client via WS
        case bedtimeSchedule
    }

    /// Lightweight metadata describing the current FOCUS / BEDTIME period.
    struct Period {
        let id: UUID
        let startedAt: Date
        let intention: String?
        let intentionId: UUID?   // Spec 1 — backend-resident Intention id (nil for legacy/manual no-id activations)
        let source: ActivationSource
        // Daily Focus / floor-not-box (C1, 2026-06-12). All nil for legacy
        // sessions — a session works identically without them.
        let floorMinutes: Int?     // 25-min minimum commitment; nil = no floor
        let dailyFocusId: UUID?    // backend daily_focus row id (best-effort sync)
        let label: String?         // short user-facing session label
        /// Dated-Blocks (Bug #8, 2026-06-17): the scheduled block's END time for a
        /// schedule-sourced session. Drives the synthetic backing block's end
        /// (kills the old hard-coded 23:59) + the one-shot local deactivate timer.
        /// nil for manual / puck / open-ended sessions (unchanged behavior).
        let scheduledEndAt: Date?

        /// When the floor commitment is met; nil when no floor was declared.
        var floorEndsAt: Date? { floorMinutes.map { startedAt.addingTimeInterval(TimeInterval($0 * 60)) } }

        init(id: UUID, startedAt: Date, intention: String?, intentionId: UUID? = nil,
             source: ActivationSource, floorMinutes: Int? = nil,
             dailyFocusId: UUID? = nil, label: String? = nil, scheduledEndAt: Date? = nil) {
            self.id = id
            self.startedAt = startedAt
            self.intention = intention
            self.intentionId = intentionId
            self.source = source
            self.floorMinutes = floorMinutes
            self.dailyFocusId = dailyFocusId
            self.label = label
            self.scheduledEndAt = scheduledEndAt
        }
    }

    // MARK: State

    private(set) var state: State = .off
    private(set) var currentPeriod: Period?

    var isOn: Bool { state == .focus }
    var isBedtime: Bool { state == .bedtime }

    // MARK: Callbacks

    /// Fired whenever state transitions. Always called on the main queue.
    /// Subscribers: FocusMonitor (clear cache, re-evaluate), BlockingProfileManager
    /// (recompute merged blocklist), SwitchInterventionCoordinator (update gate),
    /// dashboard push, menu bar pill.
    var onStateChanged: ((_ old: State, _ new: State, _ period: Period?) -> Void)?

    /// Returns true when the backend says a focus session is currently active
    /// (`/focus/active.active == true`). Wired from AppDelegate to read
    /// `FocusStatePoller.lastKnownActive`. Used to refuse `.schedule`-sourced
    /// deactivations because Spec-1 sessions live in /focus/active but not
    /// /time_blocks — a 0-blocks schedule pull is NOT proof the session ended.
    var isBackendSessionActive: (() -> Bool)?

    // MARK: Lifecycle

    /// `stateDirectory` is a test seam — production callers use the default
    /// (Application Support/Intentional). When provided, state persists to
    /// `<stateDirectory>/focus_mode_state.json` instead.
    init(stateDirectory: URL? = nil) {
        if let dir = stateDirectory {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            persistencePath = dir.appendingPathComponent("focus_mode_state.json")
        } else {
            persistencePath = Self.defaultPersistencePath
        }
        loadFromDisk()
    }

    // MARK: Persistence

    /// Persistence schema. Versioned so we can evolve without breaking existing
    /// installs. Bump `schemaVersion` when changing the disk shape.
    private struct PersistedState: Codable {
        let schemaVersion: Int
        let stateRaw: String
        let periodId: String?
        let periodStartedAt: Date?
        let periodIntention: String?
        let periodIntentionId: String?   // Spec 1 — added in schemaVersion=2
        let periodSourceRaw: String?
        // schemaVersion=3 (Daily Focus C1). All optional — synthesized Codable
        // uses decodeIfPresent, so v1/v2 blobs decode with nils here.
        let periodFloorMinutes: Int?
        let periodDailyFocusId: String?
        let periodLabel: String?
        // schemaVersion=4 (Dated-Blocks Bug #8). Optional — older blobs decode with nil.
        let periodScheduledEndAt: Date?
    }
    /// schemaVersion=2 added periodIntentionId (Spec 1); schemaVersion=3 added
    /// floorMinutes/dailyFocusId/label (Daily Focus C1); schemaVersion=4 added
    /// scheduledEndAt (Dated-Blocks Bug #8). Older blobs decode fine because
    /// every added field is optional and decoded tolerantly.
    private static let persistenceSchemaVersion = 4

    /// Per-instance resolved path (default production path, or the test-seam
    /// directory passed to init). nil if Application Support is unreachable.
    private let persistencePath: URL?

    /// Cached default path. Resolved (with directory creation) once per process;
    /// nil if the Application Support directory itself is unreachable (sandbox
    /// edge case). Reused for every saveToDisk()/loadFromDisk() to avoid a
    /// syscall per state transition.
    private static let defaultPersistencePath: URL? = {
        guard let support = try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) else { return nil }
        let dir = support.appendingPathComponent("Intentional", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("focus_mode_state.json")
    }()

    private static let persistenceEncoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private static let persistenceDecoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    /// Read the last-persisted state on init. If a session was active when the
    /// app was last killed (force quit, crash, OS restart), this rehydrates it
    /// immediately so enforcement engages on the very first frame after launch
    /// rather than waiting up to 2s for the first /focus/active poll. The poll
    /// will reconcile if disk and backend disagree (backend wins).
    private func loadFromDisk() {
        guard let path = persistencePath,
              let data = try? Data(contentsOf: path),
              let persisted = try? Self.persistenceDecoder.decode(PersistedState.self, from: data),
              // Accept v1/v2/v3 — every version bump only added optional fields.
              persisted.schemaVersion <= Self.persistenceSchemaVersion,
              let restoredState = State(rawValue: persisted.stateRaw),
              restoredState != .off else { return }
        state = restoredState
        if let id = persisted.periodId.flatMap(UUID.init),
           let startedAt = persisted.periodStartedAt {
            let source = persisted.periodSourceRaw.flatMap(ActivationSource.init(rawValue:)) ?? .crossDevice
            currentPeriod = Period(
                id: id,
                startedAt: startedAt,
                intention: persisted.periodIntention,
                intentionId: persisted.periodIntentionId.flatMap(UUID.init),
                source: source,
                floorMinutes: persisted.periodFloorMinutes,
                dailyFocusId: persisted.periodDailyFocusId.flatMap(UUID.init),
                label: persisted.periodLabel,
                scheduledEndAt: persisted.periodScheduledEndAt
            )
        }
    }

    private func saveToDisk() {
        guard let path = persistencePath else { return }
        let persisted = PersistedState(
            schemaVersion: Self.persistenceSchemaVersion,
            stateRaw: state.rawValue,
            periodId: currentPeriod?.id.uuidString,
            periodStartedAt: currentPeriod?.startedAt,
            periodIntention: currentPeriod?.intention,
            periodIntentionId: currentPeriod?.intentionId?.uuidString,
            periodSourceRaw: currentPeriod?.source.rawValue,
            periodFloorMinutes: currentPeriod?.floorMinutes,
            periodDailyFocusId: currentPeriod?.dailyFocusId?.uuidString,
            periodLabel: currentPeriod?.label,
            periodScheduledEndAt: currentPeriod?.scheduledEndAt
        )
        if let data = try? Self.persistenceEncoder.encode(persisted) {
            try? data.write(to: path, options: .atomic)
        }
    }

    // MARK: API

    /// Transition to .focus. Idempotent on state — calling while already in .focus
    /// updates the intention/source on the current period. Fires onStateChanged if
    /// the intention changes (e.g., Deep Work A → Deep Work B with same .focus state)
    /// so downstream consumers (cache clear, focusMonitor re-eval) still run.
    func activate(intention: String?, intentionId: UUID? = nil, source: ActivationSource,
                  floorMinutes: Int? = nil, dailyFocusId: UUID? = nil, label: String? = nil,
                  scheduledEndAt: Date? = nil) {
        let old = state
        if state == .focus {
            // Already on; refresh metadata. Notify only if intention actually
            // changed — same-state idempotent reactivations don't re-fan-out.
            guard let existing = currentPeriod else { return }
            let newIntention = intention ?? existing.intention
            let newIntentionId = intentionId ?? existing.intentionId
            let intentionChanged = newIntention != existing.intention || newIntentionId != existing.intentionId
            // Preserve the ORIGINAL source — represents "what kicked off this session."
            // If puck started a session, a subsequent schedule tick that refreshes
            // intention shouldn't relabel it as schedule-driven (Task 8 review #1).
            // Daily Focus fields follow the same nil-coalescing refresh rule:
            // a metadata refresh never wipes the floor/label of a live session.
            currentPeriod = Period(
                id: existing.id,
                startedAt: existing.startedAt,
                intention: newIntention,
                intentionId: newIntentionId,
                source: existing.source,
                floorMinutes: floorMinutes ?? existing.floorMinutes,
                dailyFocusId: dailyFocusId ?? existing.dailyFocusId,
                label: label ?? existing.label,
                scheduledEndAt: scheduledEndAt ?? existing.scheduledEndAt
            )
            if intentionChanged {
                notify(old: old, new: state, period: currentPeriod)
            } else if currentPeriod?.floorMinutes != existing.floorMinutes
                        || currentPeriod?.dailyFocusId != existing.dailyFocusId
                        || currentPeriod?.label != existing.label {
                // Daily Focus metadata changed without an intention change —
                // no fan-out needed, but persist so a restart doesn't lose it.
                saveToDisk()
            }
            return
        }
        let period = Period(
            id: UUID(),
            startedAt: Date(),
            intention: intention,
            intentionId: intentionId,
            source: source,
            floorMinutes: floorMinutes,
            dailyFocusId: dailyFocusId,
            label: label,
            scheduledEndAt: scheduledEndAt
        )
        state = .focus
        currentPeriod = period
        // Planless-gate stamp: any session start (manual, coach, schedule, puck)
        // funnels through .off → .focus here. Record today's local date so the
        // planless gate never fires once the user has declared *anything* today.
        FocusModeController.stampPlannedToday()
        notify(old: old, new: state, period: period)
    }

    /// D3 title-leak guard (2026-07-02): should the schedule callback's `.focus`
    /// dispatch (re)start a session for this block?
    ///
    /// The synthetic backing block injected for an already-running session
    /// (AppDelegate.injectSyntheticBlockForCurrentPeriod / applyFocusSession)
    /// is enforcement plumbing ONLY — the session it backs is already live, so
    /// (re)starting it adds nothing. Worse, re-activating it round-tripped its
    /// fallback title ("Focus") into `period.intention` via activate()'s
    /// idempotent metadata refresh — fabricating an intention the user never
    /// declared (tripping FIX A's hasIntention → default blocklist re-applied
    /// to a no-goal session) and leaking the synthetic 23:59/floor end into
    /// `period.scheduledEndAt`. INVARIANT: a title-less session keeps
    /// intention == nil end-to-end; "Focus" is a display-only pill fallback.
    ///
    /// A REAL schedule block (id differs from the injected one, or nothing is
    /// injected) must still start/refresh normally — that's the legitimate
    /// metadata-refresh path (e.g. a puck session picking up a real goal), so
    /// a blanket "never refresh while live" would be wrong.
    ///
    /// Pure + static so the standalone swiftc harness
    /// (IntentionalTests/FocusModeTitleLeakTests.swift) tests the real gate.
    static func scheduleCallbackShouldStart(blockId: String,
                                            injectedFocusBlockId: String?,
                                            isSessionLive: Bool) -> Bool {
        guard isSessionLive, let injectedId = injectedFocusBlockId else { return true }
        return blockId != injectedId
    }

    // MARK: - Planless-gate "have I planned today?" stamp

    /// Local yyyy-MM-dd of the last day a session/daily-focus/intention session
    /// was started. Read by FocusMonitor's planless gate.
    static let lastPlannedLocalDateKey = "lastPlannedLocalDate"

    /// Local-date formatter (yyyy-MM-dd), stable across calls.
    private static let plannedDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone.current
        return f
    }()

    /// Today's local date string (yyyy-MM-dd).
    static func todayLocalDateString() -> String {
        plannedDateFormatter.string(from: Date())
    }

    /// Stamp today as "planned" — called on every .off → .focus transition.
    static func stampPlannedToday() {
        UserDefaults.standard.set(todayLocalDateString(), forKey: lastPlannedLocalDateKey)
    }

    /// True if a session was started today (local date). Drives the planless gate.
    static func hasPlannedToday() -> Bool {
        let stamp = UserDefaults.standard.string(forKey: lastPlannedLocalDateKey)
        return stamp == todayLocalDateString()
    }

    /// Transition to .bedtime. Same idempotency as activate().
    func activateBedtime(source: ActivationSource = .bedtimeSchedule) {
        let old = state
        if state == .bedtime { return }
        let period = Period(
            id: UUID(),
            startedAt: Date(),
            intention: nil,
            source: source
        )
        state = .bedtime
        currentPeriod = period
        notify(old: old, new: state, period: period)
    }

    /// Transition to .off. Idempotent.
    func deactivate(source: ActivationSource) {
        let old = state
        if state == .off { return }

        // Spec 1 / sessions-vs-schedule guard: a `.schedule` deactivation fires
        // every 60s when ScheduleManager pulls /time_blocks and finds 0 blocks.
        // For Spec 1 MANUAL sessions the session is canonical in /focus/active
        // — not in /time_blocks — so 0 blocks is expected and does not mean the
        // session ended. Refuse that deactivation; the poller / WS will issue a
        // .crossDevice/.puck deactivation when the session actually stops.
        //
        // Bug #8 (2026-06-17): scope the guard to MANUAL-sourced periods. A
        // schedule-sourced session's own block-end deactivate timer fires with
        // source == .schedule and MUST be honored — that's the whole point of the
        // local one-shot end (so a late backend/cron doesn't run it to midnight).
        // We still refuse when the live period is manual (the original case).
        if source == .schedule, currentPeriod?.source == .manual, isBackendSessionActive?() == true {
            print("⚠️ FocusModeController: refusing .schedule deactivation — manual backend session still active")
            return
        }

        state = .off
        currentPeriod = nil
        notify(old: old, new: state, period: nil)
    }

    /// Committed-session expiry (Group D): extend the live FOCUS period's end
    /// time. Period fields are `let`, so we rebuild the Period with the new
    /// `scheduledEndAt` — every other field (id, startedAt, intention, source,
    /// floor/dailyFocus/label) is carried forward unchanged so the timers armed
    /// against this period id still match after the extend. Persists to disk so
    /// an app restart mid-extension keeps the later end. Returns the rebuilt
    /// Period, or nil when there is no live period to extend.
    ///
    /// Deliberately does NOT call `notify()`: the state is still `.focus` and the
    /// intention is unchanged, so there's nothing to fan out. AppDelegate re-arms
    /// the warning/expiry timers and updates the pill end after calling this.
    @discardableResult
    func extendCurrentPeriod(toEnd newEnd: Date) -> Period? {
        guard let existing = currentPeriod else { return nil }
        let rebuilt = Period(
            id: existing.id,
            startedAt: existing.startedAt,
            intention: existing.intention,
            intentionId: existing.intentionId,
            source: existing.source,
            floorMinutes: existing.floorMinutes,
            dailyFocusId: existing.dailyFocusId,
            label: existing.label,
            scheduledEndAt: newEnd
        )
        currentPeriod = rebuilt
        saveToDisk()
        return rebuilt
    }

    // MARK: Internal

    private func notify(old: State, new: State, period: Period?) {
        // Persist BEFORE dispatching to main: writing happens on whatever queue
        // notify was called from, so even if main is blocked we don't lose the
        // transition on a crash. atomic write keeps it consistent.
        saveToDisk()
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.onStateChanged?(old, new, period)
            NotificationCenter.default.post(
                name: .focusModeChanged,
                object: self,
                userInfo: ["old": old.rawValue, "new": new.rawValue]
            )
        }
    }
}

extension Notification.Name {
    static let focusModeChanged = Notification.Name("focusModeChanged")
    static let interventionToggleChanged = Notification.Name("interventionToggleChanged")
}

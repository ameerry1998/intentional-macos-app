import Foundation
import AppKit

/// Manages the daily focus schedule — time blocks, goals, plan text.
/// Determines the current time state (work block, free block, unplanned, no plan).
/// This is opt-in: when disabled, it's invisible to the rest of the system.
class ScheduleManager {

    weak var appDelegate: AppDelegate?

    // MARK: - Data Types

    enum BlockType: String, Codable {
        case deepWork = "deepWork"
        case focusHours = "focusHours"
        // Spec 2: .freeTime removed — represented by absence of a block.
        // Legacy "freeTime" rows are DROPPED on decode by FocusBlock.Skippable
        // (they become absence-of-block, not a real focus block — see D2).
    }

    struct FocusBlock: Codable, Equatable {
        let id: String       // UUID string
        var title: String
        var description: String  // Optional extra context for AI relevance scoring
        var startHour: Int   // 0-23
        var startMinute: Int // 0-59
        var endHour: Int     // 0-23
        var endMinute: Int   // 0-59
        var blockType: BlockType
        var ignoreProfile: Bool  // When true, the AI scorer omits the user's profile for this block.
        // Spec 2: optional binding to an Intention (drives blocklist + AI context)
        var intentionId: UUID?
        // Spec 2: intensity mirrors blockType today; preserved as separate field so the
        // semantic axis (deep_work vs focus_hours) is decoupled from legacy block_type.
        var intensity: BlockType
        /// Dated-Blocks (2026-06-17): the one-off calendar day this block lives on
        /// ("yyyy-MM-dd"), OR empty string `""` = RECURRING (honor `activeDays`).
        /// This mirrors the backend `time_blocks.date` column: `nil`/absent →
        /// recurring; set → one-off, active ONLY on that calendar date.
        /// NOTE: legacy local JSON had this default to today; the decoder below now
        /// defaults ABSENT date to "" (recurring) so old recurring rows keep firing
        /// every day. Coach dated blocks explicitly set a concrete date.
        var date: String

        /// Dated-Blocks (2026-06-17): ISO weekdays (1=Mon..7=Sun) this recurring
        /// block is active on. Ignored when `date` is a concrete one-off date.
        /// Defaults to every-day for back-compat with the old hardcoded push.
        var activeDays: [Int]

        /// True when this block is a one-off on a concrete calendar date.
        var isOneOff: Bool { !date.isEmpty }

        /// True when this block recurs on `activeDays` (no concrete date).
        var isRecurring: Bool { date.isEmpty }

        /// Backwards compat (Spec 2: .freeTime removed; always false for new blocks).
        /// Old extension code paths that branch on isFree no longer trigger.
        var isFree: Bool { false }

        // Custom coding to migrate legacy `isFree` → `blockType`
        enum CodingKeys: String, CodingKey {
            case id, title, description, startHour, startMinute, endHour, endMinute, blockType, isFree, ignoreProfile, intentionId, intensity, date, activeDays
        }

        init(id: String, title: String, description: String, startHour: Int, startMinute: Int,
             endHour: Int, endMinute: Int, blockType: BlockType, ignoreProfile: Bool = false,
             intentionId: UUID? = nil, intensity: BlockType? = nil, date: String? = nil,
             activeDays: [Int]? = nil) {
            self.id = id
            self.title = title
            self.description = description
            self.startHour = startHour
            self.startMinute = startMinute
            self.endHour = endHour
            self.endMinute = endMinute
            self.blockType = blockType
            self.ignoreProfile = ignoreProfile
            self.intentionId = intentionId
            self.intensity = intensity ?? blockType
            // nil date → "" (recurring). Callers that want today MUST pass it explicitly.
            self.date = date ?? ""
            self.activeDays = (activeDays?.isEmpty == false ? activeDays! : [1, 2, 3, 4, 5, 6, 7])
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            title = try container.decode(String.self, forKey: .title)
            description = try container.decode(String.self, forKey: .description)
            startHour = try container.decode(Int.self, forKey: .startHour)
            startMinute = try container.decode(Int.self, forKey: .startMinute)
            endHour = try container.decode(Int.self, forKey: .endHour)
            endMinute = try container.decode(Int.self, forKey: .endMinute)
            // Migration: try blockType first, fall back to isFree.
            // Spec 2 / D2: legacy "freeTime" rows are DROPPED at the array level by
            // FocusBlock.Skippable (free time = absence of a block), so they normally
            // never reach this initializer. This branch is a defensive fallback only:
            // `BlockType(rawValue: "freeTime")` is nil → maps to .focusHours if one ever
            // slips through a non-array decode path.
            if let raw = try? container.decode(String.self, forKey: .blockType) {
                blockType = BlockType(rawValue: raw) ?? .focusHours
            } else if let bt = try? container.decode(BlockType.self, forKey: .blockType) {
                blockType = bt
            } else if let free = try? container.decode(Bool.self, forKey: .isFree) {
                blockType = free ? .focusHours : .focusHours  // legacy: free → focusHours
            } else {
                blockType = .focusHours
            }
            // Migration: ignoreProfile added later; default false when absent.
            ignoreProfile = (try? container.decode(Bool.self, forKey: .ignoreProfile)) ?? false
            // Spec 2: tolerate missing keys for forward-compat with old JSON
            intentionId = try? container.decodeIfPresent(UUID.self, forKey: .intentionId)
            intensity = (try? container.decodeIfPresent(BlockType.self, forKey: .intensity)) ?? blockType
            // Dated-Blocks: tolerate missing date (legacy blocks) → "" (recurring).
            date = (try? container.decodeIfPresent(String.self, forKey: .date)) ?? ""
            let decodedDays = (try? container.decodeIfPresent([Int].self, forKey: .activeDays)) ?? nil
            activeDays = (decodedDays?.isEmpty == false ? decodedDays! : [1, 2, 3, 4, 5, 6, 7])
        }

        /// Spec 2 / D2 (2026-06-25): array-decode wrapper that DROPS legacy free-time
        /// rows so they decode to the *absence of a block*, not a real focus block.
        /// Spec 2 removed `.freeTime` ("free time = absence of a block"), but persisted
        /// JSON may still carry `blockType:"freeTime"` (the old Lunch auto-blocks) or the
        /// even older `isFree:true` / no-blockType encoding. Neither must materialize as
        /// a `.focusHours` block — that would re-enforce a "Break" (the bug this fixes:
        /// old free blocks running a session + tab-sweep). A per-element `init(from:)`
        /// cannot skip itself, so both `[FocusBlock]` decode sites decode `[Skippable]`
        /// and `compactMap { $0.block }`. Genuine decode errors still propagate — only
        /// free-time rows are dropped.
        fileprivate struct Skippable: Decodable {
            let block: FocusBlock?
            private enum K: String, CodingKey { case blockType, isFree }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: K.self)
                let rawType = try? c.decode(String.self, forKey: .blockType)
                let isFree = (try? c.decode(Bool.self, forKey: .isFree)) ?? false
                if rawType == "freeTime" || (rawType == nil && isFree) {
                    block = nil            // free time = absence of a block → drop it
                } else {
                    block = try FocusBlock(from: decoder)
                }
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(id, forKey: .id)
            try container.encode(title, forKey: .title)
            try container.encode(description, forKey: .description)
            try container.encode(startHour, forKey: .startHour)
            try container.encode(startMinute, forKey: .startMinute)
            try container.encode(endHour, forKey: .endHour)
            try container.encode(endMinute, forKey: .endMinute)
            try container.encode(blockType, forKey: .blockType)
            try container.encode(ignoreProfile, forKey: .ignoreProfile)
            try container.encodeIfPresent(intentionId, forKey: .intentionId)
            try container.encode(intensity, forKey: .intensity)
            try container.encode(date, forKey: .date)
            try container.encode(activeDays, forKey: .activeDays)
        }

        /// Start time as minutes from midnight
        var startMinutes: Int { startHour * 60 + startMinute }
        /// End time as minutes from midnight
        var endMinutes: Int { endHour * 60 + endMinute }

        /// Check if a minute-of-day falls within this block
        func contains(minuteOfDay: Int) -> Bool {
            return minuteOfDay >= startMinutes && minuteOfDay < endMinutes
        }

        static func == (lhs: FocusBlock, rhs: FocusBlock) -> Bool {
            return lhs.id == rhs.id
        }
    }

    struct DailySchedule: Codable {
        var date: String  // "yyyy-MM-dd"
        var dayItems: [String]   // RENAMED from goals (frees "Goal" for Spec 3 layer)
        var dayNotes: String     // RENAMED from dailyPlan (frees "Plan" for Spec 3 layer)
        var blocks: [FocusBlock]

        init(date: String, dayItems: [String] = [], dayNotes: String = "", blocks: [FocusBlock] = []) {
            self.date = date
            self.dayItems = dayItems
            self.dayNotes = dayNotes
            self.blocks = blocks
        }

        // Backwards-compat decoding: try new names first, fall back to legacy goals/dailyPlan.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.date = try c.decode(String.self, forKey: .date)
            // Spec 2 / D2: drop legacy free-time rows (absence of a block) on decode.
            self.blocks = try c.decode([FocusBlock.Skippable].self, forKey: .blocks).compactMap { $0.block }
            if let items = try? c.decode([String].self, forKey: .dayItems) {
                self.dayItems = items
            } else if let goals = try? c.decode([String].self, forKey: .goals) {
                self.dayItems = goals
            } else {
                self.dayItems = []
            }
            if let notes = try? c.decode(String.self, forKey: .dayNotes) {
                self.dayNotes = notes
            } else if let plan = try? c.decode(String.self, forKey: .dailyPlan) {
                self.dayNotes = plan
            } else {
                self.dayNotes = ""
            }
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(date, forKey: .date)
            try c.encode(dayItems, forKey: .dayItems)
            try c.encode(dayNotes, forKey: .dayNotes)
            try c.encode(blocks, forKey: .blocks)
        }

        enum CodingKeys: String, CodingKey {
            case date, blocks, dayItems, dayNotes
            case goals       // legacy
            case dailyPlan   // legacy
        }
    }

    // MARK: - Enforcement Settings

    struct BlockEnforcementSettings: Codable, Equatable {
        var nudgeNotifications: Bool
        var screenRedShift: Bool
        var autoRedirect: Bool
        var blockingOverlay: Bool
        var interventionExercises: Bool
        var backgroundAudioDetection: Bool
        var contextSwitchOverlay: Bool

        init(nudgeNotifications: Bool, screenRedShift: Bool, autoRedirect: Bool,
             blockingOverlay: Bool, interventionExercises: Bool,
             backgroundAudioDetection: Bool, contextSwitchOverlay: Bool = true) {
            self.nudgeNotifications = nudgeNotifications
            self.screenRedShift = screenRedShift
            self.autoRedirect = autoRedirect
            self.blockingOverlay = blockingOverlay
            self.interventionExercises = interventionExercises
            self.backgroundAudioDetection = backgroundAudioDetection
            self.contextSwitchOverlay = contextSwitchOverlay
        }

        // Custom decode so persisted settings that predate contextSwitchOverlay decode cleanly (defaults to on for work blocks).
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.nudgeNotifications = try c.decode(Bool.self, forKey: .nudgeNotifications)
            self.screenRedShift = try c.decode(Bool.self, forKey: .screenRedShift)
            self.autoRedirect = try c.decode(Bool.self, forKey: .autoRedirect)
            self.blockingOverlay = try c.decode(Bool.self, forKey: .blockingOverlay)
            self.interventionExercises = try c.decode(Bool.self, forKey: .interventionExercises)
            self.backgroundAudioDetection = try c.decode(Bool.self, forKey: .backgroundAudioDetection)
            self.contextSwitchOverlay = (try? c.decode(Bool.self, forKey: .contextSwitchOverlay)) ?? true
        }

        func toDict() -> [String: Bool] {
            return [
                "nudgeNotifications": nudgeNotifications,
                "screenRedShift": screenRedShift,
                "autoRedirect": autoRedirect,
                "blockingOverlay": blockingOverlay,
                "interventionExercises": interventionExercises,
                "backgroundAudioDetection": backgroundAudioDetection,
                "contextSwitchOverlay": contextSwitchOverlay
            ]
        }
    }

    struct EnforcementSettings: Codable, Equatable {
        var deepWork: BlockEnforcementSettings
        var focusHours: BlockEnforcementSettings

        func settings(for blockType: BlockType) -> BlockEnforcementSettings {
            switch blockType {
            case .deepWork: return deepWork
            case .focusHours: return focusHours
            }
        }

        static let defaults = EnforcementSettings(
            deepWork: BlockEnforcementSettings(
                nudgeNotifications: true, screenRedShift: true, autoRedirect: true,
                blockingOverlay: true, interventionExercises: true, backgroundAudioDetection: false),
            focusHours: BlockEnforcementSettings(
                nudgeNotifications: true, screenRedShift: true, autoRedirect: false,
                blockingOverlay: false, interventionExercises: false, backgroundAudioDetection: false)
        )

        func toDict() -> [String: Any] {
            return [
                "deepWork": deepWork.toDict(),
                "focusHours": focusHours.toDict()
            ]
        }
    }

    // MARK: - Strictness Dial (Calm-Down Pass D2, June 2026)

    /// One global dial replacing the 14 per-block-type intervention checkboxes
    /// as the primary control surface. The checkboxes survive under "Advanced"
    /// — editing any of them flips the stored level to `custom`.
    /// Persisted in UserDefaults under "strictnessLevel" (MainWindow owns the
    /// round-trip; this enum owns the mapping).
    enum StrictnessLevel: String, CaseIterable {
        case gentle      // nudge only (fresh-install default, D1)
        case standard    // nudge + screen red shift + auto-redirect
        case strict      // all 7 mechanisms on
        case custom      // direct checkbox control, no mapping

        /// Mapped enforcement profile per the calm-down spec table. The SAME
        /// values apply to BOTH block types (deepWork + focusHours) — the
        /// per-block-type split confused users. `custom` returns nil.
        var mappedSettings: EnforcementSettings? {
            let block: BlockEnforcementSettings
            switch self {
            case .gentle:
                block = BlockEnforcementSettings(
                    nudgeNotifications: true, screenRedShift: false, autoRedirect: false,
                    blockingOverlay: false, interventionExercises: false,
                    backgroundAudioDetection: false, contextSwitchOverlay: false)
            case .standard:
                block = BlockEnforcementSettings(
                    nudgeNotifications: true, screenRedShift: true, autoRedirect: true,
                    blockingOverlay: false, interventionExercises: false,
                    backgroundAudioDetection: false, contextSwitchOverlay: false)
            case .strict:
                block = BlockEnforcementSettings(
                    nudgeNotifications: true, screenRedShift: true, autoRedirect: true,
                    blockingOverlay: true, interventionExercises: true,
                    backgroundAudioDetection: true, contextSwitchOverlay: true)
            case .custom:
                return nil
            }
            return EnforcementSettings(deepWork: block, focusHours: block)
        }

        /// Preset whose mapping exactly matches `settings`, if any.
        static func matching(_ settings: EnforcementSettings) -> StrictnessLevel? {
            for level in [StrictnessLevel.gentle, .standard, .strict]
            where level.mappedSettings == settings {
                return level
            }
            return nil
        }
    }

    /// Calm-Down Pass D2: keep the stored `strictnessLevel` and the actual
    /// enforcement profiles consistent on every launch.
    /// - No stored level yet (first launch with the dial):
    ///   · settings exactly match a preset → adopt that preset
    ///   · settings are the untouched legacy defaults (never edited, or a
    ///     fresh install) → flip to `gentle` (D1: minimal default posture)
    ///   · anything else (user-edited checkboxes) → `custom`, no behavior change
    /// - Stored level != custom → defensively re-assert the mapping.
    private func reconcileStrictnessLevel() {
        let defaults = UserDefaults.standard
        if let raw = defaults.string(forKey: "strictnessLevel"),
           let level = StrictnessLevel(rawValue: raw) {
            if level != .custom, let mapped = level.mappedSettings, mapped != enforcementSettings {
                enforcementSettings = mapped
                saveSettings()
                appDelegate?.postLog("📋 Strictness: re-asserted '\(level.rawValue)' mapping on launch")
            }
            return
        }
        let inferred: StrictnessLevel
        if let match = StrictnessLevel.matching(enforcementSettings) {
            inferred = match
        } else if enforcementSettings == .defaults {
            inferred = .gentle
            enforcementSettings = StrictnessLevel.gentle.mappedSettings ?? enforcementSettings
            saveSettings()
        } else {
            inferred = .custom
        }
        defaults.set(inferred.rawValue, forKey: "strictnessLevel")
        appDelegate?.postLog("📋 Strictness: initialized level '\(inferred.rawValue)'")
    }

    enum EnforcementMechanism {
        case nudge
        case screenRedShift
        case autoRedirect
        case blockingOverlay
        case interventionExercises
        case backgroundAudioDetection
        case contextSwitchOverlay
    }

    enum TimeState: String {
        case off
        case focus
        case bedtime

        /// Compatibility shim: same semantics as before — true when the schedule
        /// expects work to happen.
        var isWork: Bool { self == .focus }
    }

    // MARK: - Focus Session Injection

    /// When set, this block overrides the schedule (used by manual / cross-device
    /// focus session injection from AppDelegate.startFocusSession).
    private(set) var injectedFocusBlock: FocusBlock?

    func injectFocusSessionBlock(_ block: FocusBlock) {
        injectedFocusBlock = block
        recalculateState(forceCallback: true)
    }

    func clearInjectedFocusSessionBlock() {
        injectedFocusBlock = nil
        recalculateState(forceCallback: true)
    }

    // MARK: - State

    /// Whether Daily Focus Plan is enabled (opt-in toggle)
    private(set) var isEnabled: Bool = true

    /// User profile (set once during opt-in, persisted)
    private(set) var profile: String = ""

    /// Today's schedule (nil if no plan set today).
    /// Dated-Blocks (2026-06-17): `todaySchedule.blocks` is now a PROJECTION of
    /// `allBlocks` for today (see `blocks(forDate:)`), not the storage of record.
    private(set) var todaySchedule: DailySchedule?

    /// Dated-Blocks (2026-06-17): the FULL backend `time_blocks` set — recurring
    /// rows (empty `date`, honor `activeDays`) AND one-off dated rows (concrete
    /// `date`). This is the source of truth synced to `/time_blocks`. The serial
    /// push engine (`requestPush` → `pumpPush` → `doPush`) sends this whole set;
    /// `pullFromBackend` replaces it. A given day's view is
    /// projected via `blocks(forDate:)`.
    private(set) var allBlocks: [FocusBlock] = []

    /// Currently active block (nil if unplanned/no plan)
    private(set) var currentBlock: FocusBlock?

    /// Current time state
    private(set) var currentTimeState: TimeState = .off

    /// Enforcement mode: "nudge" (notify only) or "block" (nudge + redirect tab)
    private(set) var focusEnforcement: String = "block"

    /// AI model for relevance scoring. Hardcoded to "qwen" (MLX Qwen3-4B,
    /// mlx-community/Qwen3-4B-Instruct-2507-4bit) since Settings Consolidation
    /// S2 (2026-06-10) — the model picker UI was removed. Apple Foundation
    /// Models remains an automatic in-code fallback when MLX fails to load,
    /// not a user-selectable option. Kept as a property (not deleted) so the
    /// wire format of getScheduleState() stays stable for one release cycle.
    let aiModel: String = "qwen"

    /// Snooze state
    private(set) var snoozeUntil: Date?
    private(set) var snoozeCount: Int = 0
    static let maxSnoozes = 1
    static let snoozeDurationMinutes = 30

    // MARK: - Callbacks

    /// Called when the active block changes. Drives FocusModeController + dashboard push updates.
    var onBlockChanged: ((_ block: FocusBlock?, _ state: TimeState) -> Void)?

    // MARK: - Persistence

    private let profileFileURL: URL
    private let scheduleFileURL: URL
    private let settingsFileURL: URL
    private let historyFileURL: URL
    /// Coach-Period-Plan (2026-06-17): FUTURE-dated blocks (date > today) staged
    /// by multi-day plans. Promoted into `todaySchedule` when their day arrives.
    /// Local-only — the backend `/time_blocks` API is recurrence-based and has
    /// no per-date dimension, so we can't push these to backend yet (TODO).
    private let futureBlocksFileURL: URL
    /// One-shot receipt for the future-blocks drain. Presence = the drain has
    /// already run; never run again (Bug #3 — the drain re-ran every pull).
    private let futureBlocksReceiptURL: URL
    /// Guards against re-entering the drain within a single launch (the drain is
    /// invoked from pullFromBackend, which fires on launch + foreground + 60s).
    private var futureBlocksDrainRanThisLaunch = false

    /// Calendar zoom level (px per hour): 42 (default) → 140 (max)
    private(set) var calendarZoom: Int = 42

    /// Per-block-type enforcement toggles
    private(set) var enforcementSettings: EnforcementSettings = .defaults

    // MARK: - Backend Sync (Spec 2)

    private weak var backend: BackendClient?
    private var pullTimer: Timer?

    // MARK: - Timer

    private var blockCheckTimer: Timer?

    // MARK: - Init

    init(appDelegate: AppDelegate?) {
        self.appDelegate = appDelegate

        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("Intentional")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        profileFileURL = dir.appendingPathComponent("focus_profile.json")
        scheduleFileURL = dir.appendingPathComponent("daily_schedule.json")
        settingsFileURL = dir.appendingPathComponent("focus_settings.json")
        historyFileURL = dir.appendingPathComponent("schedule_history.json")
        futureBlocksFileURL = dir.appendingPathComponent("coach_future_blocks.json")
        futureBlocksReceiptURL = dir.appendingPathComponent("migration_future_blocks_v1.json")

        loadSettings()
        reconcileStrictnessLevel()   // Calm-Down D2: level ↔ profiles consistency
        loadProfile()
        loadSchedule()
        // Dated-Blocks: future blocks are now real backend rows; the legacy
        // local-file drain runs after the first backend pull (pullFromBackend).

        // Start checking for block transitions every 10 seconds
        startBlockCheckTimer()

        // Set initial state
        recalculateState()

        appDelegate?.postLog("📋 ScheduleManager initialized (enabled: \(isEnabled))")
    }

    deinit {
        blockCheckTimer?.invalidate()
    }

    // MARK: - Public API

    /// Enable/disable the Daily Focus Plan feature
    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        saveSettings()
        recalculateState()
        appDelegate?.postLog("📋 Daily Focus Plan: \(enabled ? "enabled" : "disabled")")
    }

    func setFocusEnforcement(_ mode: String) {
        focusEnforcement = mode
        saveSettings()
        appDelegate?.postLog("📋 Focus enforcement: \(mode)")
    }

    // setAIModel removed (S2, 2026-06-10): model is hardcoded to Qwen3-4B.
    // The SET_AI_MODEL bridge message survives as a no-op for one release cycle.

    func setCalendarZoom(_ zoom: Int) {
        calendarZoom = max(42, min(140, zoom))
        saveSettings()
    }

    func setEnforcementSettings(_ settings: EnforcementSettings) {
        enforcementSettings = settings
        saveSettings()
        appDelegate?.postLog("📋 Enforcement settings updated")
    }

    /// Check if a specific enforcement mechanism is enabled for the current block type.
    /// If no scheduled block is currently active (e.g. manual focus session, or
    /// during free time but a non-block enforcer is asking), fall back to the
    /// user's Focus Hours (Strict) intensity preference rather than defaulting
    /// to `true`. The old `return true` fallback meant the saved toggle was
    /// silently ignored anywhere outside a scheduled block — bug surfaced when
    /// users tried to disable context-switch countdown.
    func isEnforcementEnabled(_ mechanism: EnforcementMechanism) -> Bool {
        let blockType = currentBlock?.blockType ?? .focusHours
        let settings = enforcementSettings.settings(for: blockType)
        switch mechanism {
        case .nudge: return settings.nudgeNotifications
        case .screenRedShift: return settings.screenRedShift
        case .autoRedirect: return settings.autoRedirect
        case .blockingOverlay: return settings.blockingOverlay
        case .interventionExercises: return settings.interventionExercises
        case .backgroundAudioDetection: return settings.backgroundAudioDetection
        case .contextSwitchOverlay: return settings.contextSwitchOverlay
        }
    }

    /// Set user profile (one-time during opt-in)
    func setProfile(_ text: String) {
        profile = text
        saveProfile()
        appDelegate?.postLog("📋 Profile updated (\(text.count) chars)")
    }

    // MARK: - Backend Sync (Spec 2)

    /// Wire to a BackendClient and start the pull/push lifecycle.
    /// - On init: pull immediately.
    /// - Foreground: pull on `didBecomeActive`.
    /// - 60s timer: periodic refresh.
    func wire(backend: BackendClient) {
        self.backend = backend
        startBackendSync()
    }

    private func startBackendSync() {
        // Initial pull
        Task { await pullFromBackend() }

        // Foreground refresh
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { await self?.pullFromBackend() }
        }

        // 60s timer
        let t = Timer.scheduledTimer(withTimeInterval: 60.0, repeats: true) { [weak self] _ in
            Task { await self?.pullFromBackend() }
        }
        t.tolerance = 5.0
        RunLoop.main.add(t, forMode: .common)
        pullTimer = t
    }

    /// Pull `/time_blocks` from backend, replace today's blocks. Network failure → no-op (retry next tick).
    @MainActor
    func pullFromBackend() async {
        guard let backend = backend else { return }
        // Serial-engine invariant: NEVER pull/overwrite `allBlocks` while a push
        // is in-flight or queued-dirty — a pull here would clobber a just-added
        // block before the engine has settled. The engine owns retries.
        if pushInFlight || pushDirty { return }
        guard let dtos = await backend.getTimeBlocks() else {
            // Network failure — keep local state, will retry next tick
            return
        }
        // Dated-Blocks (2026-06-17): map the FULL backend set into `allBlocks`,
        // carrying each row's one-off `date` (nil → "" recurring) and `active_days`.
        let mapped: [FocusBlock] = dtos.map { dto in
            let intensity = BlockType(rawValue: dto.intensity) ?? .deepWork
            // Backend `date` nil → recurring (""); concrete string → one-off.
            let oneOffDate = (dto.date?.isEmpty == false) ? dto.date : nil
            return FocusBlock(
                id: dto.block_id.lowercased(),
                title: dto.title,
                description: "",
                startHour: dto.start_hour, startMinute: dto.start_minute,
                endHour: dto.end_hour, endMinute: dto.end_minute,
                blockType: intensity,
                ignoreProfile: false,
                intentionId: dto.intention_id.flatMap { UUID(uuidString: $0) },
                intensity: intensity,
                date: oneOffDate,
                activeDays: dto.active_days
            )
        }
        allBlocks = mapped
        if !mapped.isEmpty { lastServerSetNonEmpty = true }
        projectTodayFromAllBlocks()
        recalculateState()
        // Notify the dashboard that the pull just refreshed today's projection.
        // Without this, the open Schedule view keeps the pre-pull snapshot it fetched
        // on load (which is empty on a fresh launch, since the pull lands ~2s later) —
        // so today's blocks never appear until the user manually re-navigates. The
        // schedule view must reflect the live schedule, not a one-time load snapshot.
        appDelegate?.mainWindowController?.pushScheduleUpdate()
        renameLegacyScheduleFile()
        appDelegate?.postLog("📋 ScheduleManager pulled \(mapped.count) time blocks from backend (\(mapped.filter { $0.isOneOff }.count) dated)")
        // Dated-Blocks: one-shot drain of any legacy locally-staged future blocks
        // into backend (receipt-gated; runs at most once ever).
        await drainFutureBlocksIntoBackend()
    }

    /// Dated-Blocks (2026-06-17): rebuild `todaySchedule.blocks` from `allBlocks`
    /// via the per-day projection. Preserves any existing dayItems/dayNotes.
    private func projectTodayFromAllBlocks() {
        let today = Self.todayString()
        let todays = blocks(forDate: today)
        if todaySchedule == nil {
            todaySchedule = DailySchedule(date: today, dayItems: [], dayNotes: "", blocks: todays)
        } else {
            todaySchedule?.blocks = todays
        }
    }

    /// Dated-Blocks (2026-06-17): reconcile the editable today-projection back into
    /// the full `allBlocks` set before a push. `todaySchedule.blocks` is the surface
    /// the dashboard edits; any block that today's projection WOULD have surfaced
    /// (recurring-matching-today OR dated-today) is replaced by the current
    /// today-blocks, while non-today rows (other recurring days, future/past dated)
    /// are preserved untouched. Edits, adds, and removes to today thus flow through.
    @MainActor
    private func syncTodayIntoAllBlocks() {
        let today = Self.todayString()
        let todayWeekday = Self.isoWeekday(forDate: today)
        // Rows that today's projection does NOT cover stay as-is.
        let untouched = allBlocks.filter { b in
            if b.isOneOff {
                return b.date != today
            } else {
                guard let wd = todayWeekday else { return false }
                return !b.activeDays.contains(wd)
            }
        }
        let todays = todaySchedule?.blocks ?? []
        allBlocks = untouched + todays
    }

    // MARK: - Serial push engine (race-free sync)
    //
    // ALL writes flow through `requestPush()`. The engine guarantees:
    //  • at most one PUT in flight at any time (no two concurrent putTimeBlocks
    //    racing into `allBlocks`);
    //  • N rapid edits coalesce into ≤1 trailing push (the dirty flag);
    //  • a push only ADOPTS its server response if no newer push has started
    //    since (the epoch guard) — a stale-finishing PUT can't clobber a newer set;
    //  • `pullFromBackend` returns early while `pushInFlight || pushDirty`, so a
    //    racing GET can never overwrite an unsynced local edit.

    /// True while `pumpPush()` is draining the queue.
    private var pushInFlight = false
    /// Set by `requestPush`; means "another push is wanted." Drained by `pumpPush`.
    private var pushDirty = false
    /// The `allowEmpty` flag remembered for the next drained push. Latches true
    /// until a push consumes it so a real clear-all isn't lost behind a coalesce.
    private var pushAllowEmptyPending = false
    /// Monotonic push counter. `doPush` stamps its run; only adopts the response
    /// if its stamp still equals `pushEpoch` (else a newer push superseded it).
    private var pushEpoch = 0
    /// True once we've seen a non-empty server set. Gates the transient-empty
    /// push guard (don't PUT an empty set over a known-non-empty account unless
    /// it's an explicit clear).
    private var lastServerSetNonEmpty = false

    /// Enqueue a push. Coalesces: if a push is already running, just mark dirty
    /// and let the in-flight pump pick it up on its next loop. `allowEmpty: true`
    /// signals a legitimate user clear (empty set is intentional → `confirm_empty`).
    @MainActor
    func requestPush(allowEmpty: Bool = false) {
        pushDirty = true
        if allowEmpty { pushAllowEmptyPending = true }
        if pushInFlight { return }
        Task { await pumpPush() }
    }

    /// Drain the push queue serially. Loops while dirty so edits that arrive
    /// mid-push collapse into one trailing push.
    @MainActor
    private func pumpPush() async {
        guard !pushInFlight else { return }
        pushInFlight = true
        while pushDirty {
            pushDirty = false
            let allowEmpty = pushAllowEmptyPending
            pushAllowEmptyPending = false
            await doPush(allowEmpty: allowEmpty)
        }
        pushInFlight = false
    }

    /// One push run. Folds today's edits back into `allBlocks`, builds the DTO
    /// set, PUTs it, and adopts the confirmed server response ONLY if no newer
    /// push superseded this one (epoch guard).
    @MainActor
    private func doPush(allowEmpty: Bool) async {
        guard let backend = backend else { return }
        syncTodayIntoAllBlocks()
        let epoch = { pushEpoch += 1; return pushEpoch }()
        let dtos = allBlocks.map { dto(from: $0) }

        // E — never push a transient-empty set over a known-non-empty account
        // unless this is an explicit user clear (allowEmpty). Belt + suspenders to
        // the backend's confirm_empty guard: a transient zero in allBlocks (e.g. a
        // mid-sync glitch) must never wipe the account.
        if dtos.isEmpty && lastServerSetNonEmpty && !allowEmpty {
            appDelegate?.postLog("📋 skipping transient-empty push (server set non-empty, no explicit clear)")
            return
        }

        guard let saved = await backend.putTimeBlocks(dtos, confirmEmpty: allowEmpty) else {
            // Network/validation failure — leave state; a later requestPush or the
            // 60s pull recovers. (No stuck-flag: the engine already cleared dirty.)
            return
        }
        // Only adopt if this run is still the newest. A newer doPush bumped the
        // epoch and will write the authoritative set; we must not clobber it.
        guard epoch == pushEpoch else {
            appDelegate?.postLog("📋 push epoch \(epoch) superseded by \(pushEpoch) — skipping adopt")
            return
        }
        allBlocks = saved.map { block(from: $0) }
        if !allBlocks.isEmpty { lastServerSetNonEmpty = true }
        else if allowEmpty { lastServerSetNonEmpty = false }
        projectTodayFromAllBlocks()
        recalculateState()
    }

    /// Map a backend DTO → FocusBlock (one-off `date` nil → "" recurring).
    private func block(from dto: BackendClient.TimeBlockDTO) -> FocusBlock {
        let intensity = BlockType(rawValue: dto.intensity) ?? .deepWork
        let oneOffDate = (dto.date?.isEmpty == false) ? dto.date : nil
        return FocusBlock(
            id: dto.block_id.lowercased(), title: dto.title, description: "",
            startHour: dto.start_hour, startMinute: dto.start_minute,
            endHour: dto.end_hour, endMinute: dto.end_minute,
            blockType: intensity, ignoreProfile: false,
            intentionId: dto.intention_id.flatMap { UUID(uuidString: $0) },
            intensity: intensity, date: oneOffDate, activeDays: dto.active_days
        )
    }

    private func dto(from b: FocusBlock) -> BackendClient.TimeBlockDTO {
        BackendClient.TimeBlockDTO(
            block_id: b.id.lowercased(), title: b.title,
            block_type: b.blockType.rawValue,
            intention_id: b.intentionId?.uuidString,
            intensity: b.intensity.rawValue,
            start_hour: b.startHour, start_minute: b.startMinute,
            end_hour: b.endHour, end_minute: b.endMinute,
            active_days: b.isRecurring ? b.activeDays : [1, 2, 3, 4, 5, 6, 7],
            date: b.isOneOff ? b.date : nil,
            enabled: true, updated_at: nil
        )
    }

    /// Move legacy `daily_schedule.json` → `daily_schedule.legacy.json` after first successful pull.
    private func renameLegacyScheduleFile() {
        let live = scheduleFileURL
        let legacy = live.deletingLastPathComponent().appendingPathComponent("daily_schedule.legacy.json")
        if FileManager.default.fileExists(atPath: live.path) &&
           !FileManager.default.fileExists(atPath: legacy.path) {
            try? FileManager.default.moveItem(at: live, to: legacy)
            appDelegate?.postLog("📋 Renamed daily_schedule.json → daily_schedule.legacy.json (backend is source of truth)")
        }
    }

    /// Set today's plan (dayItems + dayNotes text + time blocks).
    /// Public API parameter names retain `goals` / `dailyPlan` for backwards compat with callers
    /// (MainWindow bridge handlers). Internally they map to dayItems / dayNotes.
    func setTodaySchedule(goals: [String], dailyPlan: String, blocks: [FocusBlock]) {
        let today = Self.todayString()
        todaySchedule = DailySchedule(
            date: today,
            dayItems: goals,
            dayNotes: dailyPlan,
            blocks: blocks.sorted { $0.startMinutes < $1.startMinutes }
        )
        snoozeUntil = nil
        snoozeCount = 0
        saveSchedule()
        recalculateState(forceCallback: true)
        appDelegate?.postLog("📋 Schedule set: \(blocks.count) blocks, \(goals.count) goals")
        // A dashboard save that legitimately clears all blocks IS an explicit
        // user clear → allowEmpty so the backend honors the empty set.
        let allowEmpty = blocks.isEmpty
        Task { @MainActor in self.requestPush(allowEmpty: allowEmpty) }  // Spec 2
    }

    /// Add a single block to today's schedule (e.g., "Quick: free block" from extension)
    func addBlock(_ block: FocusBlock) {
        if todaySchedule == nil {
            todaySchedule = DailySchedule(
                date: Self.todayString(),
                dayItems: [],
                dayNotes: "",
                blocks: []
            )
        }
        todaySchedule?.blocks.append(block)
        todaySchedule?.blocks.sort { $0.startMinutes < $1.startMinutes }
        saveSchedule()
        recalculateState(forceCallback: true)
        appDelegate?.postLog("📋 Block added: \"\(block.title)\" \(block.startHour):\(String(format: "%02d", block.startMinute))–\(block.endHour):\(String(format: "%02d", block.endMinute))")
        Task { @MainActor in self.requestPush() }  // Spec 2
    }

    /// Coach-Period-Plan (2026-06-17): add a one-off block on a specific calendar
    /// date. Dated-Blocks: these are now REAL backend `time_blocks` rows carrying
    /// a concrete `date` — no longer staged in a local file.
    /// - date == today → also surfaces in today's projection (auto-start, recalc).
    /// - date > today → lives in `allBlocks` dormant until its day, when the
    ///   per-day projection (`blocks(forDate:)`) surfaces it. No special promotion
    ///   step needed — it's a real row that comes back on every pull.
    /// - date < today → ignored (can't schedule the past).
    /// All cases push the full `allBlocks` set to `/time_blocks`.
    @MainActor
    func addBlock(_ block: FocusBlock, onDate date: String) {
        let today = Self.todayString()
        guard date >= today else {
            appDelegate?.postLog("📋 Refused to add block for past date \(date)")
            return
        }
        var b = block
        b.date = date                       // one-off, pinned to that calendar day
        b.activeDays = [1, 2, 3, 4, 5, 6, 7] // ignored for one-offs, kept for wire shape
        allBlocks.append(b)
        if date == today {
            projectTodayFromAllBlocks()
            recalculateState(forceCallback: true)
        }
        appDelegate?.postLog("📋 Dated block added for \(date): \"\(block.title)\" \(block.startHour):\(String(format: "%02d", block.startMinute))")
        requestPush()
    }

    // MARK: - Future-dated blocks drain (Coach-Period-Plan → Dated-Blocks migration)

    private func loadFutureBlocks() -> [FocusBlock] {
        guard FileManager.default.fileExists(atPath: futureBlocksFileURL.path) else { return [] }
        do {
            let data = try Data(contentsOf: futureBlocksFileURL)
            // Spec 2 / D2: drop legacy free-time rows (absence of a block) on decode.
            return try JSONDecoder().decode([FocusBlock.Skippable].self, from: data).compactMap { $0.block }
        } catch {
            appDelegate?.postLog("⚠️ ScheduleManager: failed to load future blocks: \(error)")
            return []
        }
    }

    /// Dated-Blocks (2026-06-17): ONE-SHOT migration, receipt-gated (Bug #3 — it
    /// used to re-run on every pull). The old future-store
    /// (`coach_future_blocks.json`) held future-dated coach blocks locally because
    /// the backend was recurrence-only. Now that `/time_blocks` carries a `date`,
    /// drain every staged block (not already in `allBlocks` by lowercased id, date
    /// today-or-later) into `allBlocks` + backend ONCE.
    ///
    /// One-shot guarantees:
    ///  • returns immediately if the receipt (`migration_future_blocks_v1.json`)
    ///    exists — never re-runs across launches;
    ///  • returns immediately if it already ran this launch;
    ///  • only writes the receipt + renames the staged file → `.legacy.json` AFTER
    ///    a CONFIRMED push (engine settled, server set non-empty as expected). If
    ///    the push didn't confirm, leaves both the receipt-absence and the staged
    ///    file so a later launch retries — never loses blocks.
    ///
    /// Must run AFTER the first backend pull populated `allBlocks` (called from
    /// `pullFromBackend`).
    @MainActor
    private func drainFutureBlocksIntoBackend() async {
        // Receipt present → already migrated, ever. Never run again.
        if FileManager.default.fileExists(atPath: futureBlocksReceiptURL.path) { return }
        // Already attempted this launch → don't re-enter (pull fires every 60s).
        if futureBlocksDrainRanThisLaunch { return }
        futureBlocksDrainRanThisLaunch = true

        let live = futureBlocksFileURL
        // No staged file → nothing to migrate; write the receipt so we never even
        // look again. (A fresh install never had the legacy store.)
        guard FileManager.default.fileExists(atPath: live.path) else {
            writeFutureBlocksReceipt(migrated: 0)
            return
        }

        let staged = loadFutureBlocks()
        let today = Self.todayString()
        // Only future-or-today rows not already represented in allBlocks (by
        // lowercased id — Bug #1: case-mismatched dedup re-migrated forever).
        let existingIds = Set(allBlocks.map { $0.id.lowercased() })
        let toMigrate = staged.filter { $0.date >= today && !existingIds.contains($0.id.lowercased()) }
        for var b in toMigrate {
            // Pin as a real one-off; default active_days for wire shape.
            if b.date.isEmpty { b.date = today }
            b.activeDays = [1, 2, 3, 4, 5, 6, 7]
            allBlocks.append(b)
        }

        let expectedCount = allBlocks.count
        if !toMigrate.isEmpty {
            projectTodayFromAllBlocks()
            recalculateState(forceCallback: true)
            requestPush()
            await awaitPushSettled()
            // Confirm the push actually landed (engine settled + set non-empty as
            // expected). Otherwise DON'T write the receipt or retire the file —
            // a later launch retries (futureBlocksDrainRanThisLaunch is per-launch).
            guard !pushInFlight && !pushDirty && allBlocks.count >= expectedCount else {
                appDelegate?.postLog("📋 Drain push not yet confirmed — keeping staged file + no receipt; will retry next launch")
                return
            }
        }

        // Confirmed (or nothing to migrate): write the receipt, then retire the
        // staged file → `.legacy.json`. Receipt is the authority; the rename is
        // best-effort cleanup.
        writeFutureBlocksReceipt(migrated: toMigrate.count)
        let legacy = live.deletingLastPathComponent().appendingPathComponent("coach_future_blocks.legacy.json")
        if !FileManager.default.fileExists(atPath: legacy.path) {
            try? FileManager.default.moveItem(at: live, to: legacy)
        } else {
            try? FileManager.default.removeItem(at: live)
        }
        appDelegate?.postLog("📋 Drained \(toMigrate.count) staged future block(s) → backend; wrote receipt + retired coach_future_blocks.json")
    }

    /// Write the one-shot drain receipt. Its mere presence stops the drain forever.
    @MainActor
    private func writeFutureBlocksReceipt(migrated: Int) {
        let receipt: [String: Any] = [
            "version": 1,
            "migrated_count": migrated,
            "migrated_at": ISO8601DateFormatter().string(from: Date())
        ]
        if let data = try? JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted]) {
            try? data.write(to: futureBlocksReceiptURL)
        }
    }

    /// Await the serial push engine settling (no push in flight or queued).
    /// Polls cooperatively; used by the one-shot drain so it only retires the
    /// staged file after a confirmed push.
    @MainActor
    private func awaitPushSettled() async {
        // Bounded wait so we never hang the launch path indefinitely.
        for _ in 0..<200 { // ~10s max at 50ms
            if !pushInFlight && !pushDirty { return }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    /// Update an existing block
    func updateBlock(_ block: FocusBlock) {
        guard var schedule = todaySchedule,
              let index = schedule.blocks.firstIndex(where: { $0.id.lowercased() == block.id.lowercased() }) else { return }
        schedule.blocks[index] = block
        schedule.blocks.sort { $0.startMinutes < $1.startMinutes }
        todaySchedule = schedule
        saveSchedule()
        recalculateState(forceCallback: true)
        Task { @MainActor in self.requestPush() }  // Spec 2
    }

    /// Remove a block
    func removeBlock(id: String) {
        let target = id.lowercased()
        todaySchedule?.blocks.removeAll { $0.id.lowercased() == target }
        saveSchedule()
        recalculateState(forceCallback: true)
        // A remove is a legitimate path to an empty set (user deleting the last
        // block) → allowEmpty so the resulting empty set is honored. Harmless when
        // the post-sync set is still non-empty (backend ignores confirm_empty then).
        Task { @MainActor in self.requestPush(allowEmpty: true) }  // Spec 2
    }

    /// Spec 3 (May 2026): set the bound Intention for a block by id. No-op if block
    /// not found. Persists locally and pushes to backend. Used by the migration
    /// runner and any future "rebind" UI in the dashboard.
    @MainActor
    func setBlockIntention(blockId: String, intentionId: UUID?) async {
        guard var schedule = todaySchedule,
              let idx = schedule.blocks.firstIndex(where: { $0.id.lowercased() == blockId.lowercased() }) else { return }
        schedule.blocks[idx].intentionId = intentionId
        todaySchedule = schedule
        saveSchedule()
        requestPush()
    }

    /// Push a block's start time forward by N minutes.
    /// Used by the block start ritual's "+15 min" button.
    func pushBlockBack(id: String, minutes: Int = 15) {
        guard var schedule = todaySchedule,
              let index = schedule.blocks.firstIndex(where: { $0.id.lowercased() == id.lowercased() }) else { return }
        var block = schedule.blocks[index]
        let newStartMinutes = block.startMinutes + minutes
        block = FocusBlock(
            id: block.id,
            title: block.title,
            description: block.description,
            startHour: newStartMinutes / 60,
            startMinute: newStartMinutes % 60,
            endHour: block.endHour,
            endMinute: block.endMinute,
            blockType: block.blockType,
            ignoreProfile: block.ignoreProfile
        )
        // Only apply if the block still has positive duration
        guard block.startMinutes < block.endMinutes else { return }
        schedule.blocks[index] = block
        schedule.blocks.sort { $0.startMinutes < $1.startMinutes }
        todaySchedule = schedule
        saveSchedule()
        recalculateState(forceCallback: true)
        appDelegate?.postLog("📋 Block \"\(block.title)\" pushed back \(minutes) min → \(block.startHour):\(String(format: "%02d", block.startMinute))")
        Task { @MainActor in self.requestPush() }  // Spec 2
    }

    /// Snooze the morning planning prompt (30 min, up to 3 times)
    /// Returns true if snooze was accepted
    func snooze() -> Bool {
        guard snoozeCount < Self.maxSnoozes else {
            appDelegate?.postLog("📋 Snooze limit reached (\(Self.maxSnoozes))")
            return false
        }
        snoozeCount += 1
        snoozeUntil = Date().addingTimeInterval(TimeInterval(Self.snoozeDurationMinutes * 60))
        recalculateState()
        appDelegate?.postLog("📋 Snoozed (\(snoozeCount)/\(Self.maxSnoozes)) until \(snoozeUntil!)")
        return true
    }

    /// Get the current time state and active block info for extensions
    func getScheduleState() -> [String: Any] {
        var result: [String: Any] = [
            "enabled": isEnabled,
            "state": currentTimeState.rawValue,
            "hasPlan": todaySchedule != nil && todaySchedule?.date == Self.todayString(),
            "focusEnforcement": focusEnforcement,
            "aiModel": aiModel,
            "calendarZoom": calendarZoom,
            "enforcementSettings": enforcementSettings.toDict()
        ]

        if let block = currentBlock {
            result["currentBlock"] = blockToDict(block)
        }

        // Profile is persisted independently — always include it
        result["profile"] = profile

        if let schedule = todaySchedule {
            // Wire format keeps "goals"/"dailyPlan" keys for dashboard.html compat;
            // internally these map to dayItems/dayNotes (Spec 2 vocab).
            result["goals"] = schedule.dayItems
            result["dailyPlan"] = schedule.dayNotes
            result["blockCount"] = schedule.blocks.count
        }

        if let snooze = snoozeUntil {
            result["snoozeUntil"] = snooze.timeIntervalSince1970 * 1000
            result["snoozeCount"] = snoozeCount
            result["maxSnoozes"] = Self.maxSnoozes
        }

        return result
    }

    /// Get full schedule payload for SCHEDULE_SYNC message
    func getScheduleSyncPayload() -> [String: Any] {
        var payload = getScheduleState()
        payload["type"] = "SCHEDULE_SYNC"

        // Include all blocks so extension can render/display them
        if let schedule = todaySchedule {
            payload["blocks"] = schedule.blocks.map { blockToDict($0) }
        }

        return payload
    }

    // MARK: - State Recalculation

    /// Recalculate the current time state based on time of day.
    /// Called every 10 seconds by the timer, and after any schedule change.
    /// - Parameter forceCallback: When true, always fire onBlockChanged even if state didn't change.
    ///   Used when the schedule is explicitly modified (blocks added/removed/updated) so FocusMonitor
    ///   re-evaluates even if the computed state happens to be the same.
    /// Force an immediate recalculation of the current time state and block.
    /// Used when callers need a fresh state without waiting for the 10s poll timer.
    func forceRecalculate() {
        recalculateState()
    }

    private func recalculateState(forceCallback: Bool = false) {
        let previousState = currentTimeState
        let previousBlockId = currentBlock?.id

        guard isEnabled else {
            currentTimeState = .off
            currentBlock = nil
            if forceCallback || previousState != .off {
                onBlockChanged?(nil, .off)
            }
            return
        }

        // Focus session block overrides normal schedule
        if let injected = injectedFocusBlock {
            currentBlock = injected
            switch injected.blockType {
            case .deepWork, .focusHours: currentTimeState = .focus
            }
            if forceCallback || currentTimeState != previousState || currentBlock?.id != previousBlockId {
                appDelegate?.postLog("📋 State: \(previousState.rawValue) → \(currentTimeState.rawValue) (injected focus session)")
                onBlockChanged?(currentBlock, currentTimeState)
            }
            return
        }

        // Check if plan exists for today
        // If todaySchedule holds a stale date (app stayed open past midnight),
        // archive it and clear so dashboard shows empty for today.
        if let stale = todaySchedule, stale.date != Self.todayString() {
            archiveSchedule(stale)
            todaySchedule = nil
            snoozeUntil = nil
            snoozeCount = 0
            appDelegate?.postLog("📋 Day transition: archived stale schedule for \(stale.date)")
            // Dated-Blocks: re-project the new day's blocks (recurring + dated-today)
            // from the full backend set. Dated future rows surface automatically via
            // the projection on their day — no promotion step needed.
            projectTodayFromAllBlocks()
        }

        guard let schedule = todaySchedule, schedule.date == Self.todayString() else {
            // No plan — check snooze. Both snoozed and no-plan collapse to .off.
            if let snooze = snoozeUntil, Date() < snooze {
                currentTimeState = .off
                currentBlock = nil
            } else {
                currentTimeState = .off
                currentBlock = nil
                // Reset snooze if expired
                if snoozeUntil != nil && Date() >= snoozeUntil! {
                    snoozeUntil = nil
                }
            }
            if forceCallback || currentTimeState != previousState || currentBlock?.id != previousBlockId {
                onBlockChanged?(nil, currentTimeState)
            }
            return
        }

        // Find which block we're in based on current time
        let minuteOfDay = Self.currentMinuteOfDay()

        if let block = schedule.blocks.first(where: { $0.contains(minuteOfDay: minuteOfDay) }) {
            currentBlock = block
            switch block.blockType {
            case .deepWork, .focusHours: currentTimeState = .focus
            }
        } else {
            currentBlock = nil
            currentTimeState = .off  // unplanned gap collapses to .off
        }

        if forceCallback || currentTimeState != previousState || currentBlock?.id != previousBlockId {
            appDelegate?.postLog("📋 State: \(previousState.rawValue) → \(currentTimeState.rawValue)" +
                                (currentBlock != nil ? " (\(currentBlock!.title))" : ""))
            onBlockChanged?(currentBlock, currentTimeState)
        }
    }

    // MARK: - Timer

    /// Spec 2 (May 2026): backend cron now fires sessions via /focus/active → FocusStatePoller
    /// → FocusModeController.activate. This 10s tick still fires `onBlockChanged` for UI-side
    /// updates (calendar pill highlight, currentBlock cache invalidation). FocusModeController is
    /// idempotent so the activation half is harmless when both fire — but the canonical authority
    /// for "is this block running?" is now the backend's focus_sessions row.
    private func startBlockCheckTimer() {
        blockCheckTimer = Timer.scheduledTimer(withTimeInterval: 10.0, repeats: true) { [weak self] _ in
            self?.recalculateState()
        }
    }

    // MARK: - Persistence

    private func loadSettings() {
        guard FileManager.default.fileExists(atPath: settingsFileURL.path) else { return }
        do {
            let data = try Data(contentsOf: settingsFileURL)
            if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
                // Calm-Down Pass D3: the "Enable Daily Focus Plan" settings toggle was
                // removed — scheduling + AI scoring are always-on. Ignore any persisted
                // `false` (there is no UI left to flip it back). Field stays in the model.
                isEnabled = true
                focusEnforcement = json["focusEnforcement"] as? String ?? "block"
                // S2 (2026-06-10): persisted "aiModel" is ignored — Qwen3-4B is hardcoded.
                calendarZoom = json["calendarZoom"] as? Int ?? 42

                // Parse enforcement settings (graceful fallback to defaults)
                if let enfDict = json["enforcementSettings"] as? [String: Any],
                   let enfData = try? JSONSerialization.data(withJSONObject: enfDict),
                   let enf = try? JSONDecoder().decode(EnforcementSettings.self, from: enfData) {
                    enforcementSettings = enf
                }
            }
        } catch {
            appDelegate?.postLog("⚠️ ScheduleManager: Failed to load settings: \(error)")
        }
    }

    private func saveSettings() {
        let json: [String: Any] = [
            "enabled": isEnabled,
            "focusEnforcement": focusEnforcement,
            "aiModel": aiModel,
            "calendarZoom": calendarZoom,
            "enforcementSettings": enforcementSettings.toDict()
        ]
        if let data = try? JSONSerialization.data(withJSONObject: json) {
            try? data.write(to: settingsFileURL)
        }
    }

    private func loadProfile() {
        guard FileManager.default.fileExists(atPath: profileFileURL.path) else { return }
        do {
            let data = try Data(contentsOf: profileFileURL)
            if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
                profile = json["profile"] as? String ?? ""
            }
        } catch {
            appDelegate?.postLog("⚠️ ScheduleManager: Failed to load profile: \(error)")
        }
    }

    private func saveProfile() {
        let json: [String: Any] = ["profile": profile]
        if let data = try? JSONSerialization.data(withJSONObject: json) {
            try? data.write(to: profileFileURL)
        }
    }

    private func loadSchedule() {
        guard FileManager.default.fileExists(atPath: scheduleFileURL.path) else { return }
        do {
            let data = try Data(contentsOf: scheduleFileURL)
            todaySchedule = try JSONDecoder().decode(DailySchedule.self, from: data)

            // Reset if from a different day — archive the old schedule first
            if todaySchedule?.date != Self.todayString() {
                if let oldSchedule = todaySchedule {
                    archiveSchedule(oldSchedule)
                }
                todaySchedule = nil
                snoozeUntil = nil
                snoozeCount = 0
            }
        } catch {
            appDelegate?.postLog("⚠️ ScheduleManager: Failed to load schedule: \(error)")
        }
    }

    // MARK: - Schedule History

    private func archiveSchedule(_ schedule: DailySchedule) {
        var history = loadHistory()
        // Don't archive duplicates
        if history.contains(where: { $0.date == schedule.date }) { return }
        // Don't archive empty schedules
        if schedule.blocks.isEmpty { return }
        history.append(schedule)
        // Cap at 90 entries
        if history.count > 90 {
            history = Array(history.suffix(90))
        }
        saveHistory(history)
        appDelegate?.postLog("📋 Archived schedule for \(schedule.date) (\(schedule.blocks.count) blocks)")
    }

    private func loadHistory() -> [DailySchedule] {
        guard FileManager.default.fileExists(atPath: historyFileURL.path) else { return [] }
        do {
            let data = try Data(contentsOf: historyFileURL)
            return try JSONDecoder().decode([DailySchedule].self, from: data)
        } catch {
            appDelegate?.postLog("⚠️ ScheduleManager: Failed to load history: \(error)")
            return []
        }
    }

    private func saveHistory(_ history: [DailySchedule]) {
        do {
            let data = try JSONEncoder().encode(history)
            try data.write(to: historyFileURL)
        } catch {
            appDelegate?.postLog("⚠️ ScheduleManager: Failed to save history: \(error)")
        }
    }

    /// Get schedule for a specific date (today or from history)
    func getScheduleForDate(_ dateString: String) -> DailySchedule? {
        if dateString == Self.todayString() {
            return todaySchedule
        }
        return loadHistory().first(where: { $0.date == dateString })
    }

    /// Get recent schedule history for planning context.
    func getRecentHistory(days: Int) -> [DailySchedule] {
        let history = loadHistory()
        return Array(history.suffix(days))
    }

    /// Get list of dates with archived schedules
    func availableHistoryDates() -> [String] {
        return loadHistory().map { $0.date }
    }

    private func saveSchedule() {
        guard let schedule = todaySchedule else { return }
        do {
            let data = try JSONEncoder().encode(schedule)
            try data.write(to: scheduleFileURL)
        } catch {
            appDelegate?.postLog("⚠️ ScheduleManager: Failed to save schedule: \(error)")
        }
    }

    // MARK: - Helpers

    /// Returns the next upcoming block after the current time, if any.
    func nextUpcomingBlock() -> FocusBlock? {
        guard let schedule = todaySchedule, schedule.date == Self.todayString() else { return nil }
        let now = Self.currentMinuteOfDay()
        return schedule.blocks.first(where: { $0.startMinutes > now })
    }

    /// Returns all blocks that haven't started yet (start time after now).
    func remainingBlocks() -> [FocusBlock] {
        guard let schedule = todaySchedule, schedule.date == Self.todayString() else { return [] }
        let now = Self.currentMinuteOfDay()
        return schedule.blocks.filter { $0.startMinutes > now }
    }

    /// Number of blocks in today's schedule (0 if no schedule).
    var todayBlockCount: Int { todaySchedule?.blocks.count ?? 0 }

    private func blockToDict(_ block: FocusBlock) -> [String: Any] {
        var d: [String: Any] = [
            "id": block.id,
            "title": block.title,
            "description": block.description,
            "startHour": block.startHour,
            "startMinute": block.startMinute,
            "endHour": block.endHour,
            "endMinute": block.endMinute,
            "blockType": block.blockType.rawValue,
            "isFree": block.isFree,  // backwards compat for extension
            "ignoreProfile": block.ignoreProfile
        ]
        if let intentionId = block.intentionId {
            d["intentionId"] = intentionId.uuidString
        }
        return d
    }

    static func todayString() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }

    /// ISO weekday (1=Mon..7=Sun) for a "yyyy-MM-dd" date string, or nil if unparseable.
    static func isoWeekday(forDate dateString: String) -> Int? {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        fmt.calendar = Calendar(identifier: .gregorian)
        fmt.timeZone = TimeZone.current
        guard let d = fmt.date(from: dateString) else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current
        // Calendar.component(.weekday) is 1=Sun..7=Sat; convert to ISO 1=Mon..7=Sun.
        let wd = cal.component(.weekday, from: d)   // 1=Sun..7=Sat
        return ((wd + 5) % 7) + 1
    }

    /// Dated-Blocks (2026-06-17): project `allBlocks` onto a calendar date.
    /// A date's blocks = recurring rows (empty `date`) whose ISO weekday ∈ `activeDays`
    /// ∪ one-off dated rows whose `date` == the requested date. Sorted by start time.
    func blocks(forDate dateString: String) -> [FocusBlock] {
        let weekday = Self.isoWeekday(forDate: dateString)
        return allBlocks.filter { b in
            if b.isOneOff {
                return b.date == dateString
            } else {
                // recurring: match weekday (default every-day if unparseable date)
                guard let wd = weekday else { return true }
                return b.activeDays.contains(wd)
            }
        }.sorted { $0.startMinutes < $1.startMinutes }
    }

    static func currentMinuteOfDay() -> Int {
        let calendar = Calendar.current
        let components = calendar.dateComponents([.hour, .minute], from: Date())
        return (components.hour ?? 0) * 60 + (components.minute ?? 0)
    }

    /// Returns yesterday's date string in yyyy-MM-dd format.
    static func yesterdayDateString() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Calendar.current.date(byAdding: .day, value: -1, to: Date())!)
    }

    // MARK: - Morning gate: substantive-plan coverage

    /// Fraction (0...1) of the [wakeMinutes, bedtimeMinutes) window covered by the
    /// UNION of the given blocks' time intervals (overlaps not double-counted,
    /// blocks clipped to the window). All block types count. Returns 0 for a
    /// non-positive window (misconfigured wake>=bedtime) — never divides by zero.
    static func planCoverageFraction(blocks: [FocusBlock], wakeMinutes: Int, bedtimeMinutes: Int) -> Double {
        PlanCoverageCalc.coverageFraction(
            intervals: blocks.map { (start: $0.startMinutes, end: $0.endMinutes) },
            wakeMinutes: wakeMinutes,
            bedtimeMinutes: bedtimeMinutes
        )
    }

    /// True when today's blocks cover at least `threshold` of the wake→bedtime window.
    static func hasSubstantivePlan(blocks: [FocusBlock], wakeMinutes: Int, bedtimeMinutes: Int, threshold: Double) -> Bool {
        planCoverageFraction(blocks: blocks, wakeMinutes: wakeMinutes, bedtimeMinutes: bedtimeMinutes) >= threshold
    }
}

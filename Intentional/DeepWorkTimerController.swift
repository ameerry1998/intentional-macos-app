import Cocoa
import SwiftUI

// MARK: - KeyablePanel (supports keyboard input when needed)

class KeyablePanel: NSPanel {
    var allowKeyboardInput = false
    override var canBecomeKey: Bool { allowKeyboardInput }
}

// MARK: - Transparent Hosting View (no default background behind rounded corners)

class TransparentHostingView<Content: View>: NSHostingView<Content> {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        clearBackgroundViews()
        guard let layer = self.layer else { return }
        layer.backgroundColor = .clear
        layer.isOpaque = false
    }

    override func layout() {
        super.layout()
        clearBackgroundViews()
    }

    /// Recursively find and hide any internal background views that NSHostingView creates.
    private func clearBackgroundViews() {
        func clearSubviews(_ view: NSView) {
            let typeName = String(describing: type(of: view))
            if typeName.contains("Background") {
                view.isHidden = true
            }
            view.layer?.backgroundColor = .clear
            view.layer?.isOpaque = false
            for subview in view.subviews {
                clearSubviews(subview)
            }
        }
        for subview in self.subviews {
            clearSubviews(subview)
        }
    }
}

// MARK: - Pill Mode + Celebration Data

enum PillMode {
    case timer              // Normal countdown (300×70)
    case blockComplete      // Transitional "Block complete" at 0:00 (300×70, amber)
    case celebration        // Expanded cards (460×~400 work, 460×~200 free)
    case startRitual        // "Up next" with Start button (460×160)
    case startRitualEdit    // Inline edit (title, description, type) (460×~340)
    case startPrompt        // Coach-Period-Plan ask-to-start: Start / Snooze 15 / Skip (320×96)
    case noPlan             // "No plan set" floating card (460×~260)
    case bedtimeWindDown    // "Bedtime in N min" (300×70, moon glyph)
    case bedtimeLocked      // "Bedtime active — locked until 6:30 AM" (300×70, lock)
    case allowanceBalance   // R5: "⏳ N min" idle balance, out-of-session (300×70)
    case coachCard          // Focus Agent S3: plan-prompt coach card (460×~250)
    case coachChat          // Conversational coach: Plan-it chat thread (460×~420)
}

struct CelebrationData {
    let blockTitle: String
    let blockType: ScheduleManager.BlockType
    let startHour: Int
    let startMinute: Int
    let endHour: Int
    let endMinute: Int
    let focusScore: Int
    let earnedMinutes: Double
    let totalTicks: Int
    let nextBlock: ScheduleManager.FocusBlock?
    let appBreakdown: [(appName: String, seconds: Int)]
    let isFreeTime: Bool
    let nextBlockAvailableMinutes: Double
    let recoveryCount: Int
}

struct StartRitualData {
    let block: ScheduleManager.FocusBlock
    let availableMinutes: Double
    let isFreeTime: Bool
    var onStart: () -> Void
    var onSaveEdit: ((ScheduleManager.FocusBlock) -> Void)?
    var onPushBack: (() -> Void)?
}

/// Coach-Period-Plan (Slice C, 2026-06-17): data for the ask-to-start prompt
/// (`.startPrompt` mode). Shown when a locally-scheduled work block's time
/// arrives and the user is NOT already active at the computer (gentle
/// `BlockStartPolicy`). Three actions, no auto-start, no edit:
///   - Start   → activate the enforced session now.
///   - Snooze  → re-prompt this same block in 15 minutes.
///   - Skip    → don't start; mark skipped so it doesn't immediately re-fire.
struct StartPromptData {
    let blockTitle: String
    var onStart: () -> Void
    var onSnooze: () -> Void
    var onSkip: () -> Void
}

/// Committed-session expiry (Group D): the "Keep going +30" affordance shown
/// inside the EXISTING `.timer` pill body during the last 60s before a committed
/// session's scheduledEndAt. Set by AppDelegate when a committed session starts;
/// `onKeepGoing` extends the live period by 30 min and re-arms the expiry timers.
/// No new PillMode — the button only renders while `viewModel.isApproachingEnd`.
struct TimerExtendData {
    let onKeepGoing: () -> Void
}

struct NoPlanData {
    enum CardState {
        case noPlan        // No schedule today
        case gap           // Between blocks (or all blocks done but before evening)
        case doneForDay    // All blocks complete (evening, 9pm+)
    }
    let state: CardState
    let isAfternoon: Bool
    let canSnooze: Bool
    let remainingBlocks: [ScheduleManager.FocusBlock]  // Up to 3
    let nextBlockCountdown: String?                     // "in 47 min"
    let completedBlockCount: Int
    let totalFocusedTime: String                        // "4h 30m"
    let avgFocusScore: Int
    var onPlanDay: () -> Void
    var onQuickBlock: ((ScheduleManager.BlockType, Int) -> Void)?
    var onScheduleNow: (() -> Void)?
    var onDismiss: (() -> Void)?
    var onSnooze: (() -> Void)?
}

/// One tappable weekly-goal answer on the plan-prompt coach card (card v2).
/// Tapping it starts a Daily Focus session linked to that goal — it never
/// creates anything new.
struct CoachCardChip {
    let title: String
    let intentionId: UUID?
}

/// Focus Agent S3: data for the plan-prompt coach card (.coachCard mode).
/// `onStart` receives the task text the user typed; `onLater` is the quiet
/// dismissal. Both are set by AppDelegate, which owns outcome reporting and
/// the Daily-Focus session-start chain (typed/tapped text NEVER creates an
/// Intention — spec §CONVERGED C2).
///
/// Daily Focus C4 added `.confirm` style: no text field, one confirm button
/// ("End session") + a "Keep going" secondary — used for the post-floor
/// clean-end card. `.planPrompt` (default) is the original task-input card.
///
/// Card v2 (spec §3) added `chips` (in-progress weekly goals as one-tap
/// answers) + `onNotSure` (the 🤷 triage path). `.planPrompt` only —
/// `.confirm` ignores all three.
struct CoachCardData {
    enum Style {
        case planPrompt   // text field + "Start 25 min" (Focus Agent S3)
        case confirm      // confirm/keep-going pair, no text field (Daily Focus C4)
        case rescue       // gentle two-button acknowledge, no text field (Coach Slice 2 C4)
    }
    let message: String
    var style: Style = .planPrompt
    /// Optional button-title overrides (Task 8 warm re-entry card). nil =
    /// the style's defaults ("Start 25 min"/"later" for `.planPrompt`,
    /// "End session"/"Keep going" for `.confirm`).
    var primaryTitle: String? = nil
    var secondaryTitle: String? = nil
    var onStart: (String) -> Void
    var onLater: () -> Void
    // Card v2 (defaulted so the .confirm call sites keep compiling unchanged)
    var chips: [CoachCardChip] = []
    var onChipTap: ((CoachCardChip) -> Void)? = nil
    var onNotSure: (() -> Void)? = nil

    /// Plan-it chat path (conversational coach). When the user has typed free
    /// text, the primary button becomes "Plan it →" and calls `onPlan(typed)`
    /// instead of `onStart` — it opens a planning chat rather than starting a
    /// session. `onNotSure` also routes here (with "" seed). Defaulted nil so
    /// `.confirm`/`.rescue` call sites compile unchanged; when nil, the card
    /// falls back to the original "Start 25 min" → onStart behavior.
    var onPlan: ((String) -> Void)? = nil

    /// Extra card height the chip rows (+ "I'm not sure") need on
    /// `.planPrompt`. Used by both the window sizing and the SwiftUI frame.
    var planPromptExtraHeight: CGFloat {
        guard style == .planPrompt else { return 0 }
        let rows = chips.count + (onNotSure != nil ? 1 : 0)
        return CGFloat(rows) * 38
    }
}

/// Conversational coach ("Plan it → chat"): drives the `.coachChat` pill mode.
/// An ObservableObject so the chat view re-renders as the thread grows, the
/// typing indicator toggles, and a proposed focus appears. AppDelegate owns
/// the network turns + the accept/close chains via the callbacks.
final class CoachChatData: ObservableObject {
    /// Full thread, oldest-first. role is "user" | "coach".
    @Published var messages: [BackendClient.CoachChatTurn] = []
    /// True while a coachChat() call is in flight (shows the typing indicator).
    @Published var isAwaitingReply: Bool = false
    /// Non-nil once the coach proposes a concrete focus → inline Start button.
    @Published var proposed: BackendClient.CoachProposedFocus? = nil
    /// Non-nil once the coach proposes a whole-day plan → session-card stack.
    @Published var proposedPlan: BackendClient.CoachProposedPlan? = nil
    /// Indices (into `proposedPlan.sessions`) the user has checked. Defaults to
    /// all sessions when a plan arrives; "Add N sessions" creates only these.
    @Published var selectedSessions: Set<Int> = []

    // MARK: - Coach-Period-Plan (2026-06-17): multi_day confirm state
    //
    // These only matter when `proposedPlan?.horizon == .multiDay`. They let the
    // user edit each session's start time / duration, capture/edit the Weekly
    // Goal "why", confirm-or-decline the suggested Monthly-goal link, and they
    // hold the overlap flags that block creation.

    /// Per-session time/duration overrides keyed by session index. Absent =
    /// use the backend-proposed start/duration. Edits mutate this; the confirm
    /// step reads the effective value via `effectiveSession(_:)`.
    @Published var sessionEdits: [Int: SessionEdit] = [:]
    /// Editable Weekly-Goal "why" (prefilled from `weekly_goal.why`; the user
    /// can fill it when the coach didn't capture one).
    @Published var weeklyGoalWhy: String = ""
    /// Whether the user confirmed linking to the suggested Monthly goal.
    /// nil = undecided (only matters when a suggestion exists). true = link.
    @Published var monthlyLinkConfirmed: Bool? = nil
    /// Resolved display name of the suggested Monthly goal (nil if none / not
    /// found in cache). Set by AppDelegate when the plan arrives.
    @Published var suggestedMonthlyGoalName: String? = nil
    /// Session indices whose (edited) time overlaps an existing block or a
    /// bedtime band on the same date. Non-empty → "Add" is disabled. Recomputed
    /// by AppDelegate whenever a time edit lands.
    @Published var overlapFlags: Set<Int> = []

    /// A user override of a proposed session's schedule. Stored separately so
    /// the original proposal stays intact for "reset".
    struct SessionEdit: Equatable {
        var startHour: Int
        var startMinute: Int
        var durationMinutes: Int
    }

    /// The effective start/duration for a session: the user's edit if present,
    /// else the backend proposal. `date`/`title`/`intentText` are never edited.
    func effectiveSession(_ index: Int) -> BackendClient.CoachPlanSession? {
        guard let sessions = proposedPlan?.sessions,
              sessions.indices.contains(index) else { return nil }
        let base = sessions[index]
        guard let e = sessionEdits[index] else { return base }
        return BackendClient.CoachPlanSession(
            title: base.title, intentText: base.intentText,
            startHour: e.startHour, startMinute: e.startMinute,
            durationMinutes: e.durationMinutes, date: base.date)
    }
    /// Non-nil once the coach proposes block/limit rules → rule-confirm cards.
    @Published var proposedRules: BackendClient.CoachProposedRules? = nil
    /// Indices (into `proposedRules.rules`) the user has checked. Defaults to
    /// all rules when they arrive; "Apply N limits" creates only these.
    @Published var selectedRules: Set<Int> = []
    /// Inline error line (e.g. "Couldn't reach your coach.") — cleared on send.
    @Published var errorText: String? = nil
    /// The composer's bound text.
    @Published var draft: String = ""
    /// The id of the saved backend thread. nil until the first turn returns it;
    /// thereafter every turn sends it so the same conversation continues. Set
    /// directly when reopening a past chat via the history list.
    @Published var chatId: String? = nil
    /// Recent saved chats, loaded lazily when the history button is tapped.
    @Published var recentChats: [BackendClient.CoachChatSummary] = []
    /// True while the history list is shown over the thread.
    @Published var isShowingHistory: Bool = false

    /// User tapped send with non-empty `text` (already trimmed).
    var onSend: (String) -> Void
    /// User accepted the proposed focus → create Daily Focus + start session.
    var onAcceptProposed: (BackendClient.CoachProposedFocus) -> Void
    /// User accepted a whole-day plan → create auto-starting scheduled blocks.
    /// Passed only the checked sessions, in start-time order (or date+time order
    /// for multi_day). For multi_day the goal/why/link come from the published
    /// fields above (`weeklyGoalWhy`, `monthlyLinkConfirmed`).
    var onAcceptPlan: ([BackendClient.CoachPlanSession]) -> Void = { _ in }
    /// Fired after a session's time/duration edit lands → AppDelegate re-runs
    /// the overlap check and republishes `overlapFlags`.
    var onSessionEdited: (() -> Void)? = nil
    /// User accepted proposed block/limit rules → create real Rules via
    /// RuleStore. Passed only the checked rules, in display order.
    var onAcceptRules: ([BackendClient.CoachProposedRule]) -> Void = { _ in }
    /// User tapped the history button → fetch the recent-chats list.
    var onLoadHistory: () -> Void = { }
    /// User picked a past chat from the history list → load + resume it.
    var onResume: (String) -> Void = { _ in }
    /// User closed the chat.
    var onClose: () -> Void

    init(messages: [BackendClient.CoachChatTurn] = [],
         onSend: @escaping (String) -> Void,
         onAcceptProposed: @escaping (BackendClient.CoachProposedFocus) -> Void,
         onClose: @escaping () -> Void) {
        self.messages = messages
        self.onSend = onSend
        self.onAcceptProposed = onAcceptProposed
        self.onClose = onClose
    }
}

/// Daily Focus C1 (2026-06-12): drives the pill for a floored session.
/// While `floorEndsAt` is in the future the pill counts DOWN (the 25-min
/// commitment); once the floor passes it counts UP from `startedAt` silently
/// — no `.blockComplete`, no end-of-block sounds (flow protection).
struct SessionTimerData {
    let label: String
    let startedAt: Date
    let floorEndsAt: Date?
}

// MARK: - Controller

/// Manages a floating pill-shaped timer widget shown during schedule blocks.
///
/// Displays the block intention + countdown timer in the top-right corner.
/// A colored dot indicates focus state: coral = focused, red = distracted.
/// A stats row below shows focus percentage and earned browse time.
///
/// At block end, the pill transitions to "Block complete" state, then expands
/// into celebration cards showing session stats, focus score, and app breakdown.
///
/// - `show(intention:endsAt:)` — show the widget and start counting down
/// - `update(isDistracted:)` — change the dot color
/// - `update(focusPercent:earnedMinutes:samples:)` — update stats display
/// - `enterCelebration(data:onDone:)` — expand into celebration cards
/// - `dismiss()` — hide the widget
class DeepWorkTimerController {

    // Internal access so FocusMonitor can manage keyboard/resize for edit mode
    var timerWindow: KeyablePanel?
    private var countdownTimer: Timer?
    private(set) var viewModel: DeepWorkTimerViewModel?

    var isShowing: Bool { timerWindow != nil }

    /// Toggle to disable sound effects (set to false to silence all pill sounds)
    static var soundEnabled = true

    private static func playSound(_ name: String) {
        guard soundEnabled else { return }
        NSSound(named: name)?.play()
    }

    // MARK: - Position Persistence

    /// UserDefaults key for saved pill top-right corner position
    private static let positionKey = "pillWindowTopRight"
    private var moveObserver: Any?

    /// Save the pill's top-right corner so we can restore it later.
    private func startTrackingPosition() {
        moveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification, object: timerWindow,
            queue: .main
        ) { [weak self] _ in
            guard let frame = self?.timerWindow?.frame else { return }
            let topRight = NSPoint(x: frame.maxX, y: frame.maxY)
            UserDefaults.standard.set(NSStringFromPoint(topRight), forKey: Self.positionKey)
        }
    }

    private func stopTrackingPosition() {
        if let obs = moveObserver { NotificationCenter.default.removeObserver(obs) }
        moveObserver = nil
    }

    /// Snap the pill window to the top-right of the active display.
    ///
    /// Per the user's spec (April 2026): every new session resets the pill
    /// to top-right; users have lost the pill off-screen too many times.
    /// Drag-during-session is still honored (the user can move the pill
    /// after this snap), but the next `show()` snaps it back. Saved
    /// positions in UserDefaults are intentionally ignored — the legacy
    /// pillWindowTopRight key is no longer read.
    private func positionWindow(_ window: NSWindow, width: CGFloat, height: CGFloat) {
        guard let screenFrame = NSScreen.main?.visibleFrame else { return }
        // 16pt below menu bar / 16pt from right edge per spec; screenFrame
        // is already in visibleFrame coordinates so menu bar is excluded.
        let origin = NSPoint(
            x: screenFrame.maxX - width - 16,
            y: screenFrame.maxY - height - 16
        )
        window.setFrameOrigin(origin)
    }

    // MARK: - Public API

    /// Show the floating timer widget.
    func show(intention: String, endsAt: Date) {
        dismiss()

        let vm = DeepWorkTimerViewModel(intention: intention, endsAt: endsAt)
        self.viewModel = vm

        let view = DeepWorkTimerView(viewModel: vm)
        let hostingView = TransparentHostingView(rootView: view)
        hostingView.autoresizingMask = [.width, .height]
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = .clear

        let windowWidth: CGFloat = 300
        let windowHeight: CGFloat = 70
        hostingView.frame = NSRect(x: 0, y: 0, width: windowWidth, height: windowHeight)

        let window = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: windowWidth, height: windowHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        window.contentView = hostingView
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = true
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.animationBehavior = .utilityWindow

        positionWindow(window, width: windowWidth, height: windowHeight)

        print("🚨 ACTIVATE: DeepWorkTimerController.showFocusPill(timer) — orderFrontRegardless")
        window.orderFrontRegardless()
        timerWindow = window
        startTrackingPosition()
        Self.playSound("Glass")

        // Start 1s countdown
        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self = self, let vm = self.viewModel else { return }

            // ── Floored session (Daily Focus C1): floor countdown → count-up ──
            if let startedAt = vm.sessionStartedAt {
                let floorRemaining = vm.sessionFloorEndsAt?.timeIntervalSinceNow ?? 0
                if floorRemaining > 0 {
                    // Floor countdown — same presentation as the block countdown.
                    let secs = Int(ceil(floorRemaining))
                    vm.timeDisplay = String(format: "%d:%02d", secs / 60, secs % 60)
                    vm.isApproachingEnd = floorRemaining <= 60
                    // Countdown tones at 3, 2, 1 — but ONLY for floors ≥ 10 min.
                    // A short "sort it out" floor shouldn't beep at the user.
                    let floorTotal = vm.sessionFloorEndsAt.map { $0.timeIntervalSince(startedAt) } ?? 0
                    if secs >= 1 && secs <= 3 && vm.mode == .timer && floorTotal >= 600 {
                        Self.playSound("Morse")
                    }
                } else {
                    // Floor met → count UP silently (flow protection). No mode
                    // flip — `.blockComplete` is unreachable from this branch;
                    // sessions only end via an explicit user action.
                    let elapsed = max(0, Int(Date().timeIntervalSince(startedAt)))
                    vm.timeDisplay = String(format: "%d:%02d:%02d ↑",
                                            elapsed / 3600, (elapsed % 3600) / 60, elapsed % 60)
                    vm.isApproachingEnd = false
                }
                return
            }

            // ── Scheduled block: countdown to block end (unchanged) ──
            let remaining = vm.endsAt.timeIntervalSinceNow
            if remaining <= 0 {
                vm.timeDisplay = "0:00"
                vm.isApproachingEnd = false
                if vm.mode == .timer {
                    vm.mode = .blockComplete
                }
                // Don't dismiss — wait for celebration or manual dismiss
            } else {
                let secs = Int(ceil(remaining))
                let mins = secs / 60
                let s = secs % 60
                vm.timeDisplay = String(format: "%d:%02d", mins, s)
                // Lead-up: last 60s → amber timer text
                vm.isApproachingEnd = remaining <= 60
                // Countdown tones at 3, 2, 1
                if secs >= 1 && secs <= 3 && vm.mode == .timer {
                    Self.playSound("Morse")
                }
            }
        }
    }

    /// Show the floating timer widget for a floored session (Daily Focus C1).
    /// Reuses the `show(intention:endsAt:)` plumbing, then stashes the session
    /// anchors on the view model so the tick takes the floor→count-up branch.
    func show(session: SessionTimerData) {
        show(intention: session.label, endsAt: session.floorEndsAt ?? session.startedAt)
        viewModel?.sessionStartedAt = session.startedAt
        viewModel?.sessionFloorEndsAt = session.floorEndsAt
        // Seed the display immediately (the init computed it from endsAt,
        // which is wrong once the floor has already passed — e.g. restart
        // mid-session).
        if let vm = viewModel {
            let floorRemaining = session.floorEndsAt?.timeIntervalSinceNow ?? 0
            if floorRemaining > 0 {
                let secs = Int(ceil(floorRemaining))
                vm.timeDisplay = String(format: "%d:%02d", secs / 60, secs % 60)
            } else {
                let elapsed = max(0, Int(Date().timeIntervalSince(session.startedAt)))
                vm.timeDisplay = String(format: "%d:%02d:%02d ↑",
                                        elapsed / 3600, (elapsed % 3600) / 60, elapsed % 60)
            }
        }
    }

    /// Update the distraction state (changes dot color + plays negative sound on transition).
    func update(isDistracted: Bool) {
        let wasDistracted = viewModel?.isDistracted ?? false
        viewModel?.isDistracted = isDistracted
        // Play negative sound on transition to distracted (not on every poll)
        if isDistracted && !wasDistracted && viewModel?.mode == .timer {
            Self.playSound("Basso")
        }
    }

    private var distractionCardTimer: Timer?

    /// Show an in-pill "Not related to your task" card with a "Back to Task" button.
    /// Auto-dismisses after 8 seconds. Replaces the separate nudge toast for level-1 nudges.
    func showDistractionCard(explanation: String? = nil) {
        guard let vm = viewModel, vm.mode == .timer, !vm.isRecovering else { return }
        // Reset timer if already showing
        distractionCardTimer?.invalidate()
        vm.distractionExplanation = explanation
        vm.isShowingDistractionCard = true

        distractionCardTimer = Timer.scheduledTimer(withTimeInterval: 8.0, repeats: false) { [weak self] _ in
            self?.viewModel?.isShowingDistractionCard = false
            self?.distractionCardTimer = nil
        }
    }

    /// Dismiss the in-pill distraction card (e.g., user tapped Back to Task or returned to focus).
    func dismissDistractionCard() {
        distractionCardTimer?.invalidate()
        distractionCardTimer = nil
        viewModel?.isShowingDistractionCard = false
    }

    // MARK: - Break

    private var breakTimer: Timer?
    private var breakEndTime: Date?

    /// Start a 5-minute break. Pill shows "On Break" with countdown. One break per block.
    func startBreak() {
        guard let vm = viewModel, !vm.breakUsedThisBlock else { return }
        vm.isOnBreak = true
        vm.breakUsedThisBlock = true
        breakEndTime = Date().addingTimeInterval(5 * 60)

        // Update break countdown every second
        breakTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self, let end = self.breakEndTime else { return }
            let remaining = max(0, end.timeIntervalSinceNow)
            if remaining <= 0 {
                self.endBreak()
            } else {
                let mins = Int(remaining) / 60
                let secs = Int(remaining) % 60
                self.viewModel?.breakTimeRemaining = String(format: "%d:%02d", mins, secs)
            }
        }
        Self.playSound("Blow")
    }

    /// End the break and return to normal timer state.
    func endBreak() {
        breakTimer?.invalidate()
        breakTimer = nil
        breakEndTime = nil
        viewModel?.isOnBreak = false
        Self.playSound("Tink")
    }

    private static let recoveryMessages = [
        "Welcome back",
        "Back in the zone",
        "Nice recovery",
        "Locked in",
        "You got this",
        "Focus regained",
        "On track",
        "Let's go",
    ]

    /// Full-pill recovery takeover — replaces all content with a large motivational message + confetti.
    func flashRecovery() {
        guard let vm = viewModel, vm.mode == .timer, !vm.isRecovering else { return }
        vm.recoveryMessage = Self.recoveryMessages.randomElement() ?? "Welcome back"
        vm.isRecovering = true
        Self.playSound("Hero")

        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
            self?.viewModel?.isRecovering = false
        }
    }

    private static let celebrationMessages = [
        "Locked in",
        "Crushing it",
        "Deep in the zone",
        "Flow state",
        "On fire",
        "Dialed in",
        "In the groove",
        "Unstoppable",
    ]

    /// Brief mid-block celebration — subtle text swap in the pill to acknowledge sustained focus.
    func flashCelebration() {
        guard let vm = viewModel, vm.mode == .timer, !vm.isRecovering, !vm.isCelebrating, !vm.isShowingDistractionCard else { return }
        vm.celebrationMessage = Self.celebrationMessages.randomElement() ?? "Locked in"
        vm.isCelebrating = true

        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            self?.viewModel?.isCelebrating = false
        }
    }

    /// Update focus stats displayed in the stats row.
    ///
    /// `samples` is the number of real relevance assessments the live % is
    /// derived from. With 0 samples (session just started, nothing scored yet)
    /// the pill must keep its neutral "Focusing" placeholder instead of flashing
    /// "0% focused" — so `hasFocusData` only flips true once a real score lands.
    ///
    /// `earnedMinutes > 0` indicates a real earned value; the earned chip stays
    /// hidden until then (there's no honest live earned source mid-session — see
    /// FocusMonitor.pushFocusStatsToTimer).
    func update(focusPercent: Int, earnedMinutes: Double, samples: Int) {
        viewModel?.focusPercent = min(max(focusPercent, 0), 100)
        viewModel?.earnedMinutes = earnedMinutes
        if samples > 0 { viewModel?.hasFocusData = true }
        if earnedMinutes > 0 { viewModel?.hasEarnedData = true }
    }

    /// Update the focus goal (from block ritual selection).
    func update(focusGoal: Int) {
        viewModel?.focusGoal = focusGoal
    }

    /// Expand the pill into celebration cards.
    func enterCelebration(data: CelebrationData, onDone: @escaping () -> Void) {
        guard let vm = viewModel, timerWindow != nil else { return }
        vm.celebrationData = data
        vm.onCelebrationDone = onDone
        vm.mode = .celebration
        vm.celebrationCard = 0
        vm.startAutoAdvance()
        let targetSize = data.isFreeTime ? NSSize(width: 460, height: 220) : NSSize(width: 460, height: 420)
        animateWindowResize(to: targetSize)
        Self.playSound("Glass")
    }

    /// Trigger celebration early (from hover End Block button).
    var onEndBlockEarly: (() -> Void)?

    // MARK: - Start Ritual

    /// Transition existing pill into start ritual mode (e.g., after celebration Done).
    func enterStartRitual(data: StartRitualData) {
        guard let vm = viewModel, timerWindow != nil else { return }
        vm.startRitualData = data
        vm.editBlockTitle = data.block.title
        vm.editBlockDescription = data.block.description
        vm.editBlockType = data.block.blockType
        vm.mode = .startRitual

        let timeout: TimeInterval = data.isFreeTime ? 30.0 : 180.0
        vm.startAutoStartTimer(timeout: timeout)

        animateWindowResize(to: NSSize(width: 460, height: 160))
        Self.playSound("Funk")
    }

    /// Show pill directly in start ritual mode (no preceding timer/celebration).
    func showStartRitual(block: ScheduleManager.FocusBlock, endsAt: Date, data: StartRitualData) {
        if timerWindow == nil {
            // Create the pill window (reuse show logic but immediately transition)
            show(intention: block.title, endsAt: endsAt)
        }
        enterStartRitual(data: data)
    }

    /// Coach-Period-Plan (Slice C): show the ask-to-start prompt for a
    /// scheduled work block whose time arrived while the user was away.
    /// Cold-starts the pill window if needed; updates in place otherwise.
    func showStartPrompt(data: StartPromptData) {
        if viewModel == nil || timerWindow == nil {
            buildBarePillWindow(mode: .startPrompt)
        }
        guard let vm = viewModel else { return }
        vm.startPromptData = data
        vm.mode = .startPrompt
        animateWindowResize(to: NSSize(width: 320, height: 96))
        Self.playSound("Funk")
    }

    /// Committed-session expiry (Group D): attach (or clear) the "Keep going +30"
    /// affordance. Set when a committed session starts; cleared (nil) on dismiss
    /// or when the pill is rebuilt for a non-committed session.
    func setTimerExtend(_ data: TimerExtendData?) {
        viewModel?.timerExtendData = data
    }

    /// Committed-session expiry (Group D): move the pill's countdown end after a
    /// "+30" extension. `vm.endsAt` is a `let`, so we rebuild the pill via
    /// `show(intention:endsAt:)` (this restarts the 1s countdown against the new
    /// end and re-snaps the pill to top-right) and re-attach the extend affordance
    /// so the user can keep extending. Only meaningful while the `.timer` pill is up.
    func updateEndsAt(intention: String, endsAt: Date) {
        let extend = viewModel?.timerExtendData
        show(intention: intention, endsAt: endsAt)
        viewModel?.timerExtendData = extend
    }

    /// Build updated block from current edit state.
    func buildUpdatedBlockFromEdit() -> ScheduleManager.FocusBlock? {
        guard let vm = viewModel, let data = vm.startRitualData else { return nil }
        var block = data.block
        block.title = vm.editBlockTitle
        block.description = vm.editBlockDescription
        block.blockType = vm.editBlockType
        return block
    }

    // MARK: - No Plan Card

    private var autoDismissTimer: Timer?

    /// Show the floating pill in noPlan mode (no preceding timer).
    func showNoPlan(data: NoPlanData) {
        dismiss()

        let vm = DeepWorkTimerViewModel(intention: "", endsAt: Date())
        self.viewModel = vm
        vm.noPlanData = data
        vm.mode = .noPlan

        let view = DeepWorkTimerView(viewModel: vm)
        let hostingView = TransparentHostingView(rootView: view)
        hostingView.autoresizingMask = [.width, .height]
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = .clear

        let windowWidth: CGFloat = 310
        let windowHeight: CGFloat
        switch data.state {
        case .noPlan:       windowHeight = 310
        case .gap:
            if data.remainingBlocks.isEmpty {
                // All blocks done — show stats + schedule actions
                windowHeight = 195
            } else {
                windowHeight = CGFloat(130 + min(data.remainingBlocks.count, 3) * 36)
            }
        case .doneForDay:   windowHeight = 155
        }
        hostingView.frame = NSRect(x: 0, y: 0, width: windowWidth, height: windowHeight)

        let window = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: windowWidth, height: windowHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        window.contentView = hostingView
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = true
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.animationBehavior = .utilityWindow

        positionWindow(window, width: windowWidth, height: windowHeight)

        print("🚨 ACTIVATE: DeepWorkTimerController.showNoPlan — orderFrontRegardless")
        window.orderFrontRegardless()
        timerWindow = window
        startTrackingPosition()

        // Auto-dismiss for doneForDay and gap-with-no-blocks (all done) states
        autoDismissTimer?.invalidate()
        if data.state == .doneForDay || (data.state == .gap && data.remainingBlocks.isEmpty) {
            autoDismissTimer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: false) { [weak self] _ in
                self?.dismiss()
            }
        }
    }

    // MARK: - Bedtime Modes

    /// Show / update the pill in bedtime wind-down mode.
    /// - Parameters:
    ///   - minutesUntilBedtime: Minutes until lock. Drives the title text.
    ///   - bedtime: When the lock will engage. Drives the "locks at h:mm" line.
    ///   - allowMinimize: True at T-30, false after T-15. Hides the Push-10 button.
    ///   - onPush10: Optional handler for the Push-10 button. Pass nil to hide it.
    ///   - onAskPartner: Optional handler — usually nil during wind-down (user
    ///     can wait); becomes the "Ask partner" handler after lock.
    func showBedtimeWindDown(
        minutesUntilBedtime: Int,
        bedtime: Date,
        allowMinimize: Bool,
        onPush10: (() -> Void)? = nil,
        onAskPartner: (() -> Void)? = nil
    ) {
        if viewModel == nil || timerWindow == nil {
            // Cold-start: build the pill window with bedtime mode pre-set.
            buildBarePillWindow(mode: .bedtimeWindDown)
        }
        guard let vm = viewModel else { return }
        vm.mode = .bedtimeWindDown
        vm.bedtimeMinutesUntil = minutesUntilBedtime
        vm.bedtimeWakeTime = bedtime
        vm.bedtimeAllowMinimize = allowMinimize
        vm.onBedtimePush10 = onPush10
        vm.onBedtimeAskPartner = onAskPartner
    }

    /// Show / update the pill in bedtime locked mode.
    /// - Parameters:
    ///   - wakeTime: When bedtime ends. Drives the "until h:mm" line.
    ///   - onAskPartner: Tapped when the user wants the unlock-request sheet.
    func showBedtimeLocked(wakeTime: Date, onAskPartner: (() -> Void)?) {
        if viewModel == nil || timerWindow == nil {
            buildBarePillWindow(mode: .bedtimeLocked)
        }
        guard let vm = viewModel else { return }
        vm.mode = .bedtimeLocked
        vm.bedtimeWakeTime = wakeTime
        vm.bedtimeAllowMinimize = false
        vm.onBedtimePush10 = nil
        vm.onBedtimeAskPartner = onAskPartner
    }

    // MARK: - Allowance Balance Mode (R5)

    /// Show / update the pill in allowance-balance mode ("⏳ N min").
    /// Out-of-session only — FocusMonitor's allowance meter owns show,
    /// refresh, and dismissal, and never lets this stomp another mode.
    func showAllowanceBalance(minutes: Int) {
        if viewModel == nil || timerWindow == nil {
            buildBarePillWindow(mode: .allowanceBalance)
        }
        guard let vm = viewModel else { return }
        vm.mode = .allowanceBalance
        vm.allowanceMinutes = minutes
    }

    // MARK: - Coach Card (Focus Agent S3)

    /// Present the plan-prompt coach card. Returns false (one card at a time,
    /// never stomp another surface) when any other pill mode owns the window —
    /// the only mode we replace is the idle allowance-balance pill, which
    /// re-shows itself via FocusMonitor's meter after this card dismisses.
    /// Session/bedtime guards live in the caller (AppDelegate) which also
    /// reads FocusModeController.
    ///
    /// `replacingSessionTimer` (Daily Focus C4): the post-floor clean-end card
    /// is shown DURING a session, replacing the `.timer` pill. The caller
    /// (FocusMonitor) owns restoring the timer when the card dismisses without
    /// ending the session.
    @discardableResult
    func showCoachCard(data: CoachCardData, replacingSessionTimer: Bool = false) -> Bool {
        if timerWindow != nil, let mode = viewModel?.mode {
            let replaceable = mode == .allowanceBalance
                || (replacingSessionTimer && mode == .timer)
            if !replaceable { return false }
        }
        dismiss()

        let vm = DeepWorkTimerViewModel(intention: "", endsAt: Date())
        vm.coachCardData = data
        vm.mode = .coachCard
        self.viewModel = vm

        let view = DeepWorkTimerView(viewModel: vm)
        let hostingView = TransparentHostingView(rootView: view)
        hostingView.autoresizingMask = [.width, .height]
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = .clear

        let windowWidth: CGFloat = 460
        // .confirm / .rescue have no text field — shorter cards. Chip rows
        // (card v2) grow the .planPrompt card.
        let windowHeight: CGFloat
        switch data.style {
        case .confirm: windowHeight = 170
        case .rescue:  windowHeight = 150
        case .planPrompt: windowHeight = 250 + data.planPromptExtraHeight
        }
        hostingView.frame = NSRect(x: 0, y: 0, width: windowWidth, height: windowHeight)

        let window = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: windowWidth, height: windowHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        window.contentView = hostingView
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = true
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.animationBehavior = .utilityWindow

        positionWindow(window, width: windowWidth, height: windowHeight)

        print("🚨 ACTIVATE: DeepWorkTimerController.showCoachCard — orderFrontRegardless")
        if data.style == .planPrompt {
            // Text input needs key status (same pattern as startRitualEdit).
            // .confirm has no field — don't steal key focus mid-session.
            window.allowKeyboardInput = true
        }
        window.orderFrontRegardless()
        if data.style == .planPrompt {
            window.makeKey()
        }
        timerWindow = window
        startTrackingPosition()
        Self.playSound("Glass")
        return true
    }

    /// Disable/enable the coach card's buttons while the start chain runs.
    func setCoachCardBusy(_ busy: Bool) {
        guard viewModel?.mode == .coachCard else { return }
        viewModel?.coachCardBusy = busy
        if busy { viewModel?.coachCardError = nil }
    }

    /// Surface a start failure inside the card and re-enable the buttons.
    func failCoachCard(message: String) {
        guard viewModel?.mode == .coachCard else { return }
        viewModel?.coachCardBusy = false
        viewModel?.coachCardError = message
    }

    /// Dismiss the coach card (no-op when another mode owns the pill).
    func dismissCoachCard() {
        guard viewModel?.mode == .coachCard else { return }
        dismiss()
    }

    /// Conversational coach: render the Plan-it chat thread (`.coachChat`).
    /// Larger than the card (460×420). Replaces the plan-prompt card or the
    /// idle allowance balance; refuses if a real timer/bedtime owns the pill.
    @discardableResult
    func showCoachChat(data: CoachChatData) -> Bool {
        if timerWindow != nil, let mode = viewModel?.mode {
            let replaceable = mode == .coachCard || mode == .coachChat
                || mode == .allowanceBalance
            if !replaceable { return false }
        }
        dismiss()

        let vm = DeepWorkTimerViewModel(intention: "", endsAt: Date())
        vm.coachChatData = data
        vm.mode = .coachChat
        self.viewModel = vm

        let view = DeepWorkTimerView(viewModel: vm)
        let hostingView = TransparentHostingView(rootView: view)
        hostingView.autoresizingMask = [.width, .height]
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = .clear

        let windowWidth: CGFloat = 460
        let windowHeight: CGFloat = 420
        hostingView.frame = NSRect(x: 0, y: 0, width: windowWidth, height: windowHeight)

        let window = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: windowWidth, height: windowHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        window.contentView = hostingView
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = true
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.animationBehavior = .utilityWindow

        positionWindow(window, width: windowWidth, height: windowHeight)

        // The composer needs key status to type into.
        window.allowKeyboardInput = true
        window.orderFrontRegardless()
        window.makeKey()
        timerWindow = window
        startTrackingPosition()
        return true
    }

    /// Dismiss the chat thread (no-op when another mode owns the pill).
    func dismissCoachChat() {
        guard viewModel?.mode == .coachChat else { return }
        dismiss()
    }

    /// Internal helper — builds the floating pill window for modes without a
    /// timer countdown (bedtime, allowance balance) — `show(intention:endsAt:)`
    /// assumes one. Mirrors the show() setup but skips the timer.
    private func buildBarePillWindow(mode: PillMode) {
        dismiss()

        let vm = DeepWorkTimerViewModel(intention: "", endsAt: Date())
        vm.mode = mode
        self.viewModel = vm

        let view = DeepWorkTimerView(viewModel: vm)
        let hostingView = TransparentHostingView(rootView: view)
        hostingView.autoresizingMask = [.width, .height]
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = .clear

        let windowWidth: CGFloat = 300
        let windowHeight: CGFloat = 70
        hostingView.frame = NSRect(x: 0, y: 0, width: windowWidth, height: windowHeight)

        let window = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: windowWidth, height: windowHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        window.contentView = hostingView
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = true
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.animationBehavior = .utilityWindow

        positionWindow(window, width: windowWidth, height: windowHeight)
        window.orderFrontRegardless()
        timerWindow = window
        startTrackingPosition()
    }

    /// Minimize the pill to the dock without destroying state.
    func minimize() {
        guard let window = timerWindow else { return }
        // Borderless panels need .miniaturizable for miniaturize to work
        if !window.styleMask.contains(.miniaturizable) {
            window.styleMask.insert(.miniaturizable)
        }
        window.miniaturize(nil)
    }

    /// Hide the widget and stop the countdown.
    func dismiss() {
        countdownTimer?.invalidate()
        countdownTimer = nil
        autoDismissTimer?.invalidate()
        autoDismissTimer = nil
        breakTimer?.invalidate()
        breakTimer = nil
        breakEndTime = nil
        stopTrackingPosition()
        viewModel?.stopAutoAdvance()
        viewModel?.stopAutoStartTimer()
        timerWindow?.allowKeyboardInput = false
        timerWindow?.close()
        timerWindow = nil
        viewModel = nil
    }

    deinit {
        dismiss()
    }

    // MARK: - Window Animation

    func animateWindowResize(to newSize: NSSize) {
        guard let window = timerWindow else { return }
        let old = window.frame
        // Keep top-right corner fixed
        let newFrame = NSRect(
            x: old.maxX - newSize.width,
            y: old.maxY - newSize.height,
            width: newSize.width,
            height: newSize.height
        )
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.4
            // Spring-like overshoot curve (revert to easeInEaseOut if too bouncy)
            // Old: ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.34, 1.56, 0.64, 1.0)
            window.animator().setFrame(newFrame, display: true)
        }
    }
}

// MARK: - View Model

class DeepWorkTimerViewModel: ObservableObject {
    let intention: String
    let endsAt: Date

    @Published var timeDisplay: String
    @Published var isDistracted: Bool = false
    @Published var isRecovering: Bool = false
    @Published var recoveryMessage: String = "Welcome back"
    @Published var isCelebrating: Bool = false
    @Published var celebrationMessage: String = ""
    @Published var distractionExplanation: String? = nil
    @Published var isShowingDistractionCard: Bool = false
    @Published var isMuted: Bool = false
    @Published var focusPercent: Int = 0
    @Published var hasFocusData: Bool = false  // false until the first real score lands — avoids an angry red "0% focused"
    @Published var hasEarnedData: Bool = false  // false until a real earned-minutes value lands — avoids a misleading "+0m"
    @Published var earnedMinutes: Double = 0.0
    @Published var focusGoal: Int = 80
    @Published var isApproachingEnd: Bool = false
    @Published var isHovered: Bool = false
    @Published var isOnBreak: Bool = false
    @Published var breakTimeRemaining: String = ""
    @Published var breakUsedThisBlock: Bool = false

    // AI Override
    @Published var overridesRemaining: Int = 2
    @Published var partnerApprovalRequired: Bool = false

    var overridesAvailable: Bool { partnerApprovalRequired || overridesRemaining > 0 }

    var overrideLabel: String {
        if partnerApprovalRequired { return "I need this" }
        if overridesRemaining > 0 { return "I need this (\(overridesRemaining) left)" }
        return "No passes left today"
    }

    // Mode
    @Published var mode: PillMode = .timer

    // Celebration
    @Published var celebrationData: CelebrationData? = nil
    @Published var celebrationCard: Int = 0
    var onCelebrationDone: (() -> Void)?
    private var autoAdvanceTimer: Timer?

    // Start Ritual
    @Published var startRitualData: StartRitualData? = nil
    @Published var autoStartRemaining: Int = 0

    // Coach-Period-Plan ask-to-start prompt (.startPrompt mode)
    @Published var startPromptData: StartPromptData? = nil

    // Committed-session expiry (Group D): "Keep going +30" affordance for the
    // last 60s of a committed session. nil for non-committed sessions / blocks.
    @Published var timerExtendData: TimerExtendData? = nil

    // No Plan
    @Published var noPlanData: NoPlanData? = nil
    @Published var editBlockTitle: String = ""
    @Published var editBlockDescription: String = ""
    @Published var editBlockType: ScheduleManager.BlockType = .focusHours
    private var autoStartTimer: Timer?

    // R5: allowance balance ("⏳ N min") for .allowanceBalance mode
    @Published var allowanceMinutes: Int = 0

    // Daily Focus C1: floored-session anchors. Non-nil sessionStartedAt makes
    // the tick take the floor-countdown → count-up branch instead of the
    // block countdown. Set by show(session:); nil for scheduled blocks.
    var sessionStartedAt: Date? = nil
    var sessionFloorEndsAt: Date? = nil

    // Focus Agent S3: coach plan-prompt card (.coachCard mode)
    @Published var coachCardData: CoachCardData? = nil
    @Published var coachTaskInput: String = ""
    @Published var coachCardBusy: Bool = false
    @Published var coachCardError: String? = nil

    // Conversational coach: Plan-it chat thread (.coachChat mode).
    // CoachChatData is its own ObservableObject — the chat view observes it
    // directly so its @Published mutations drive re-render.
    @Published var coachChatData: CoachChatData? = nil

    // Bedtime modes (Apr 2026)
    @Published var bedtimeMinutesUntil: Int = 30        // for .bedtimeWindDown
    @Published var bedtimeWakeTime: Date = Date()       // for .bedtimeLocked
    /// True when wind-down phase is T-30 (16-30 min). Pill can still be
    /// dismissed/minimized; Push-10 button shows. Beyond T-15, the button
    /// hides per the user's "no minimize after T-15" spec.
    @Published var bedtimeAllowMinimize: Bool = true

    /// Action handlers for bedtime pill buttons (set by AppDelegate at
    /// transition time so we don't couple the controller to bedtime APIs).
    var onBedtimePush10: (() -> Void)?
    var onBedtimeAskPartner: (() -> Void)?

    var onStartFromUpNext: (() -> Void)?

    var hasUpNextCard: Bool {
        guard let data = celebrationData, let next = data.nextBlock else { return false }
        let currentEnd = data.endHour * 60 + data.endMinute
        let nextStart = next.startHour * 60 + next.startMinute
        return nextStart - currentEnd <= 5  // within 5 min = back-to-back
    }

    var celebrationCardCount: Int {
        guard let data = celebrationData else { return 1 }
        if data.isFreeTime { return 1 }
        return hasUpNextCard ? 4 : 3
    }

    init(intention: String, endsAt: Date) {
        self.intention = intention
        self.endsAt = endsAt

        let remaining = max(0, endsAt.timeIntervalSinceNow)
        let mins = Int(remaining) / 60
        let secs = Int(remaining) % 60
        self.timeDisplay = String(format: "%d:%02d", mins, secs)
    }

    func nextCelebrationCard() {
        if celebrationCard < celebrationCardCount - 1 {
            celebrationCard += 1
            restartAutoAdvance()
        } else {
            stopAutoAdvance()
            // If we're on the Up Next card, call its specific handler
            if hasUpNextCard && celebrationCard == 3 {
                onStartFromUpNext?()
            } else {
                onCelebrationDone?()
            }
        }
    }

    func startAutoAdvance() {
        autoAdvanceTimer?.invalidate()
        autoAdvanceTimer = Timer.scheduledTimer(withTimeInterval: 10.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            DispatchQueue.main.async {
                self.nextCelebrationCard()
            }
        }
    }

    func restartAutoAdvance() {
        startAutoAdvance()
    }

    func stopAutoAdvance() {
        autoAdvanceTimer?.invalidate()
        autoAdvanceTimer = nil
    }

    // MARK: - Auto-Start Timer (Start Ritual)

    func startAutoStartTimer(timeout: TimeInterval) {
        stopAutoStartTimer()
        autoStartRemaining = Int(timeout)
        autoStartTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            DispatchQueue.main.async {
                self.autoStartRemaining -= 1
                if self.autoStartRemaining <= 0 {
                    self.stopAutoStartTimer()
                    self.startRitualData?.onStart()
                }
            }
        }
    }

    func stopAutoStartTimer() {
        autoStartTimer?.invalidate()
        autoStartTimer = nil
    }

    func pauseAutoStartTimer() {
        autoStartTimer?.invalidate()
        autoStartTimer = nil
    }

    func resumeAutoStartTimer() {
        guard autoStartRemaining > 0 else { return }
        autoStartTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            DispatchQueue.main.async {
                self.autoStartRemaining -= 1
                if self.autoStartRemaining <= 0 {
                    self.stopAutoStartTimer()
                    self.startRitualData?.onStart()
                }
            }
        }
    }

    var autoStartDisplay: String {
        let m = autoStartRemaining / 60
        let s = autoStartRemaining % 60
        return String(format: "%d:%02d", m, s)
    }

    // MARK: - Start Ritual Duration Display

    var startRitualDurationDisplay: String {
        guard let data = startRitualData else { return "" }
        let total = (data.block.endHour * 60 + data.block.endMinute) - (data.block.startHour * 60 + data.block.startMinute)
        guard total > 0 else { return "" }
        let h = total / 60, m = total % 60
        if h > 0 && m > 0 { return "\(h)h \(m)m" }
        return h > 0 ? "\(h)h" : "\(m)m"
    }

    var startRitualTimeDisplay: String {
        guard let data = startRitualData else { return "" }
        return "\(formatTime(hour: data.block.startHour, minute: data.block.startMinute)) — \(formatTime(hour: data.block.endHour, minute: data.block.endMinute))"
    }

    // Formatting helpers

    func formatTime(hour: Int, minute: Int) -> String {
        let h12 = hour % 12 == 0 ? 12 : hour % 12
        let ampm = hour < 12 ? "AM" : "PM"
        return minute == 0 ? "\(h12) \(ampm)" : "\(h12):\(String(format: "%02d", minute)) \(ampm)"
    }

    var durationDisplay: String {
        guard let data = celebrationData else { return "" }
        let total = (data.endHour * 60 + data.endMinute) - (data.startHour * 60 + data.startMinute)
        guard total > 0 else { return "" }
        let h = total / 60, m = total % 60
        if h > 0 && m > 0 { return "\(h)h \(m)m" }
        return h > 0 ? "\(h)h" : "\(m)m"
    }

    var earnedDisplay: String {
        guard let data = celebrationData else { return "" }
        if data.earnedMinutes < 1 { return "less than a minute" }
        return "\(Int(round(data.earnedMinutes))) min"
    }

    var focusMessage: String {
        guard let data = celebrationData else { return "" }
        if data.focusScore >= 80 { return ["Great session!", "Crushed it!", "Nailed it!"].randomElement()! }
        if data.focusScore >= 50 { return "Good effort — next one's yours." }
        return "We'll get there. Keep showing up."
    }

    func formatDuration(_ seconds: Int) -> String {
        if seconds >= 3600 {
            let h = seconds / 3600
            let m = (seconds % 3600) / 60
            return m > 0 ? "\(h)h \(m)m" : "\(h)h"
        } else if seconds >= 60 {
            return "\(seconds / 60)m"
        } else {
            return "\(seconds)s"
        }
    }
}

// MARK: - SwiftUI View

struct DeepWorkTimerView: View {
    @ObservedObject var viewModel: DeepWorkTimerViewModel

    // Dark pill palette
    private let bgColor = Color(red: 0.09, green: 0.09, blue: 0.11)
    private let textPrimary = Color(red: 0.95, green: 0.95, blue: 0.95)
    private let textSecondary = Color(red: 0.70, green: 0.70, blue: 0.70)
    private let borderColor = Color.white.opacity(0.12)
    private let separatorColor = Color.white.opacity(0.08)
    private let amberColor = Color(red: 0.95, green: 0.75, blue: 0.25)

    // Dot colors — coral→gold to match dashboard brand (was indigo→violet, 2026-06-11)
    private let focusedStart = Color(red: 0.910, green: 0.455, blue: 0.380)  // #E87461 coral
    private let focusedEnd = Color(red: 0.941, green: 0.690, blue: 0.376)    // #F0B060 gold
    private let distractedColor = Color(red: 0.95, green: 0.25, blue: 0.25)
    private let recoveryColor = Color(red: 0.25, green: 0.78, blue: 0.45)

    // Button / accent colors
    private let goGreen = Color(red: 0.25, green: 0.78, blue: 0.45)
    private let goGreenBright = Color(red: 0.30, green: 0.88, blue: 0.52)

    private let deepWorkColor = Color(red: 0.95, green: 0.35, blue: 0.35)
    private let focusHoursColor = Color(red: 0.910, green: 0.455, blue: 0.380)  // #E87461 coral (was indigo, 2026-06-11)
    private let freeTimeColor = Color(red: 0.35, green: 0.85, blue: 0.55)

    private var focusColor: Color {
        // No score yet → neutral grey, never an angry red zero (2026-06-11).
        if !viewModel.hasFocusData { return textSecondary }
        let pct = viewModel.focusPercent
        if pct >= 80 { return Color(red: 0.39, green: 0.8, blue: 0.5) }
        if pct >= 50 { return Color(red: 0.95, green: 0.65, blue: 0.15) }
        return Color(red: 0.95, green: 0.25, blue: 0.25)
    }

    /// Stat-row label: neutral "Focusing" until a real score arrives, then "N% focused".
    private var focusStatText: String {
        viewModel.hasFocusData ? "\(viewModel.focusPercent)% focused" : "Focusing"
    }

    /// C6 (mirror, not report card): state, not math. The old "+Nm" earned
    /// arithmetic is gone — once the session has banked ≥1 real minute the
    /// chip says so plainly ("break's covered", never "earn screen time").
    /// Suppressed until real data exists (no honest live earned-minutes
    /// source mid-session — allowance earn lands once, on session stop).
    private var breaksCoveredText: String {
        guard viewModel.hasEarnedData, viewModel.earnedMinutes >= 1 else { return "" }
        return "break's covered"
    }

    var body: some View {
        Group {
            switch viewModel.mode {
            case .timer:
                timerBody
            case .blockComplete:
                blockCompleteBody
            case .celebration:
                celebrationBody
            case .startRitual:
                startRitualBody
            case .startRitualEdit:
                startRitualEditBody
            case .startPrompt:
                startPromptBody
            case .noPlan:
                noPlanBody
            case .bedtimeWindDown:
                bedtimeWindDownBody
            case .bedtimeLocked:
                bedtimeLockedBody
            case .allowanceBalance:
                allowanceBalanceBody
            case .coachCard:
                coachCardBody
            case .coachChat:
                if let chat = viewModel.coachChatData {
                    CoachChatView(chat: chat)
                }
            }
        }
        .onHover { viewModel.isHovered = $0 }
    }

    // MARK: - Timer Mode (normal pill)

    private var timerBody: some View {
        let showTakeover = viewModel.isRecovering || viewModel.isShowingDistractionCard || viewModel.isCelebrating
        return ZStack {
            // Normal timer content — hidden during takeover states
            normalTimerContent
                .opacity(showTakeover ? 0 : 1)

            // Recovery takeover — large motivational message, full pill
            if viewModel.isRecovering {
                recoveryTakeover
                    .transition(.opacity)
            }

            // Mid-block celebration — brief motivational message for sustained focus
            if viewModel.isCelebrating && !viewModel.isRecovering {
                celebrationTakeover
                    .transition(.opacity)
            }

            // Distraction takeover — "Not related to your task" + Back to Task button
            if viewModel.isShowingDistractionCard && !viewModel.isRecovering && !viewModel.isCelebrating {
                distractionTakeover
                    .transition(.opacity)
            }

            // Break takeover — "On Break" with countdown
            if viewModel.isOnBreak && !viewModel.isRecovering {
                breakTakeover
                    .transition(.opacity)
            }
        }
        .frame(width: 300)
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .background(
            ZStack {
                bgColor
                if viewModel.isRecovering {
                    LinearGradient(
                        colors: [recoveryColor.opacity(0.35), goGreenBright.opacity(0.25)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                }
                if viewModel.isShowingDistractionCard && !viewModel.isRecovering {
                    distractedColor.opacity(0.15)
                }
                if viewModel.isOnBreak && !viewModel.isRecovering {
                    Color.blue.opacity(0.15)
                }
            }
            .cornerRadius(18)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18)
                .stroke(
                    viewModel.isRecovering ? recoveryColor :
                    viewModel.isShowingDistractionCard ? distractedColor.opacity(0.6) :
                    borderColor,
                    lineWidth: viewModel.isRecovering || viewModel.isShowingDistractionCard ? 2 : 1
                )
        )
        .shadow(color: viewModel.isRecovering ? recoveryColor.opacity(0.6) : .black.opacity(0.4),
                radius: viewModel.isRecovering ? 16 : 8, x: 0, y: 2)
        .overlay(
            Group {
                if viewModel.isRecovering {
                    ConfettiCanvasView()
                        .allowsHitTesting(false)
                        .cornerRadius(18)
                        .clipped()
                }
            }
        )
        .animation(.easeInOut(duration: 0.4), value: viewModel.isRecovering)
        .animation(.easeInOut(duration: 0.3), value: viewModel.isCelebrating)
        .animation(.easeInOut(duration: 0.3), value: viewModel.isShowingDistractionCard)
        .animation(.easeInOut(duration: 0.3), value: viewModel.isOnBreak)
    }

    /// Break takeover: "On Break" with countdown timer.
    private var breakTakeover: some View {
        VStack(spacing: 4) {
            Text("☕ On Break")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white.opacity(0.9))
            Text(viewModel.breakTimeRemaining)
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundColor(.white.opacity(0.5))
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Full-pill recovery takeover: large motivational message centered in the pill.
    private var recoveryTakeover: some View {
        VStack(spacing: 4) {
            Text(viewModel.recoveryMessage)
                .font(.system(size: 18, weight: .bold))
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(viewModel.timeDisplay)
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundColor(.white.opacity(0.5))
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 14)
    }

    /// Mid-block celebration: subtle motivational message acknowledging sustained focus.
    private var celebrationTakeover: some View {
        VStack(spacing: 4) {
            Text(viewModel.celebrationMessage)
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(focusColor.opacity(0.9))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(viewModel.timeDisplay)
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundColor(.white.opacity(0.5))
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 14)
    }

    /// In-pill distraction card: "Not related to your task" + "Back to Task" button.
    private var distractionTakeover: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                Text("Not related to your task")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(distractedColor)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Button(action: {
                    NotificationCenter.default.post(name: .pillBackToTaskTapped, object: nil)
                }) {
                    Text("Back to Task")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(distractedColor.opacity(0.7))
                        .cornerRadius(8)
                }
                .buttonStyle(.plain)
            }
            if let explanation = viewModel.distractionExplanation {
                Text(explanation)
                    .font(.system(size: 10))
                    .foregroundColor(.white.opacity(0.5))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            // "This is relevant" link — lets user dispute false positives
            Button(action: {
                NotificationCenter.default.post(name: .pillThisIsRelevantTapped, object: nil)
            }) {
                Text("This is relevant")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(.white.opacity(0.5))
                    .underline()
            }
            .buttonStyle(.plain)
            // "Override AI" link — hard bypass with budget limit
            Button(action: {
                NotificationCenter.default.post(name: .pillOverrideAITapped, object: nil)
            }) {
                Text(viewModel.overrideLabel)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(viewModel.overridesAvailable ? .white.opacity(0.5) : .white.opacity(0.25))
                    .underline()
            }
            .buttonStyle(.plain)
            .disabled(!viewModel.overridesAvailable)
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Normal timer layout (dot + intention + countdown + stats row).
    private var normalTimerContent: some View {
        VStack(spacing: 0) {
            // Top row: dot + intention + timer
            HStack(spacing: 8) {
                Circle()
                    .fill(
                        viewModel.isDistracted
                            ? LinearGradient(colors: [distractedColor, distractedColor], startPoint: .topLeading, endPoint: .bottomTrailing)
                            : LinearGradient(colors: [focusedStart, focusedEnd], startPoint: .topLeading, endPoint: .bottomTrailing)
                    )
                    .frame(width: 8, height: 8)

                Text(viewModel.intention)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 8)

                Text(viewModel.timeDisplay)
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundColor(viewModel.isApproachingEnd ? amberColor : textPrimary)

                if viewModel.isHovered {
                    // Mute button
                    Button(action: {
                        NotificationCenter.default.post(name: .pillMuteToggled, object: nil)
                    }) {
                        Image(systemName: viewModel.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundColor(viewModel.isMuted ? amberColor : textSecondary.opacity(0.6))
                            .frame(width: 16, height: 16)
                    }
                    .buttonStyle(.plain)

                    // Minimize button
                    Button(action: {
                        NotificationCenter.default.post(name: .pillMinimizeTapped, object: nil)
                    }) {
                        Text("\u{2212}")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(textSecondary.opacity(0.6))
                            .frame(width: 16, height: 16)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 5)

            // Separator + stats row or End Block button
            Rectangle()
                .fill(separatorColor)
                .frame(height: 1)
                .padding(.horizontal, 14)

            if viewModel.isHovered {
                // Hover: show Break + End Block buttons
                HStack(spacing: 6) {
                    // Take a Break — only if not already used this block and not currently on break
                    if !viewModel.breakUsedThisBlock && !viewModel.isOnBreak {
                        Button(action: {
                            NotificationCenter.default.post(name: .pillBreakTapped, object: nil)
                        }) {
                            Text("Break")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                                .background(Color.blue.opacity(0.6))
                                .cornerRadius(6)
                        }
                        .buttonStyle(.plain)
                    }

                    Button(action: {
                        // Post notification — FocusMonitor will handle
                        NotificationCenter.default.post(name: .pillEndBlockTapped, object: nil)
                    }) {
                        Text("End Block")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(amberColor.opacity(0.8))
                            .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.top, 5)
                .padding(.bottom, 6)
            } else {
                // Committed-session expiry (Group D): last-60s "Keep going +30"
                // affordance. Rendered only when the tick has flagged
                // isApproachingEnd AND a committed session attached the closure.
                if viewModel.isApproachingEnd, let extend = viewModel.timerExtendData {
                    Button(action: { extend.onKeepGoing() }) {
                        Text("Keep going +30")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(goGreenBright.opacity(0.85))
                            .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 14)
                    .padding(.top, 5)
                }

                // Normal: stats row
                HStack {
                    Text(focusStatText)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(focusColor)

                    Spacer()

                    Text(breaksCoveredText)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(Color(red: 0.3, green: 0.8, blue: 0.5))
                }
                .padding(.horizontal, 14)
                .padding(.top, 6)
                .padding(.bottom, 8)
            }
        }
    }

    // MARK: - Block Complete Mode (transitional)

    private var blockCompleteBody: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Circle()
                    .fill(amberColor)
                    .frame(width: 8, height: 8)

                Text("Block complete")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(amberColor)
                    .lineLimit(1)

                Spacer(minLength: 8)

                Text("0:00")
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundColor(amberColor)
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 5)

            Rectangle()
                .fill(separatorColor)
                .frame(height: 1)
                .padding(.horizontal, 14)

            HStack {
                Text(focusStatText)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(focusColor)

                Spacer()

                Text(breaksCoveredText)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(Color(red: 0.3, green: 0.8, blue: 0.5))
            }
            .padding(.horizontal, 14)
            .padding(.top, 6)
            .padding(.bottom, 8)
        }
        .background(bgColor)
        .cornerRadius(18)
        .overlay(
            RoundedRectangle(cornerRadius: 18)
                .stroke(amberColor.opacity(0.5), lineWidth: 1.5)
        )
        .shadow(color: .black.opacity(0.4), radius: 8, x: 0, y: 2)
    }

    // MARK: - Celebration Mode (expanded cards)

    private var celebrationBody: some View {
        VStack(spacing: 0) {
            if let data = viewModel.celebrationData {
                if data.isFreeTime {
                    freeTimeEndCard(data: data)
                } else {
                    workBlockCarousel(data: data)
                }
            }
        }
        .background(bgColor)
        .cornerRadius(18)
        .overlay(
            RoundedRectangle(cornerRadius: 18)
                .stroke(borderColor, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.5), radius: 12, x: 0, y: 4)
    }

    // MARK: - Work Block Carousel

    private func workBlockCarousel(data: CelebrationData) -> some View {
        VStack(spacing: 0) {
            ZStack {
                if viewModel.celebrationCard == 0 {
                    sessionCompleteCard(data: data)
                        .transition(.asymmetric(
                            insertion: .move(edge: .trailing).combined(with: .opacity),
                            removal: .move(edge: .leading).combined(with: .opacity)
                        ))
                }
                if viewModel.celebrationCard == 1 {
                    focusScoreCard(data: data)
                        .transition(.asymmetric(
                            insertion: .move(edge: .trailing).combined(with: .opacity),
                            removal: .move(edge: .leading).combined(with: .opacity)
                        ))
                }
                if viewModel.celebrationCard == 2 {
                    appBreakdownCard(data: data)
                        .transition(.asymmetric(
                            insertion: .move(edge: .trailing).combined(with: .opacity),
                            removal: .move(edge: .leading).combined(with: .opacity)
                        ))
                }
                if viewModel.celebrationCard == 3, viewModel.hasUpNextCard {
                    upNextCard(data: data)
                        .transition(.asymmetric(
                            insertion: .move(edge: .trailing).combined(with: .opacity),
                            removal: .move(edge: .leading).combined(with: .opacity)
                        ))
                }
            }
            .animation(.easeInOut(duration: 0.3), value: viewModel.celebrationCard)

            // Card navigation dots
            HStack(spacing: 6) {
                ForEach(0..<viewModel.celebrationCardCount, id: \.self) { i in
                    Circle()
                        .fill(i == viewModel.celebrationCard ? Color.white : Color.white.opacity(0.3))
                        .frame(width: 6, height: 6)
                }
            }
            .padding(.bottom, 8)
        }
    }

    // MARK: - Card 1: Session Complete

    private func sessionCompleteCard(data: CelebrationData) -> some View {
        let typeColor = blockTypeColor(data.blockType)
        let typeLabel = blockTypeLabel(data.blockType)

        return VStack(spacing: 0) {
            Text("Session complete")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(textSecondary)
                .tracking(0.5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 16)

            // Block title + duration
            HStack(alignment: .top) {
                Text(data.blockTitle)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundColor(textPrimary)
                    .lineLimit(2)
                Spacer()
                Text(viewModel.durationDisplay)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(textSecondary)
            }
            .padding(.bottom, 6)

            // Block type + time
            HStack(spacing: 6) {
                Circle().fill(typeColor).frame(width: 6, height: 6)
                Text(typeLabel)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(typeColor)
                    .tracking(0.8)
                Text("\u{00B7}")
                    .foregroundColor(textSecondary)
                Text(viewModel.formatTime(hour: data.startHour, minute: data.startMinute) + " — " +
                     viewModel.formatTime(hour: data.endHour, minute: data.endMinute))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(textSecondary)
                Spacer()
            }
            .padding(.bottom, 20)

            // Divider
            Rectangle()
                .fill(separatorColor)
                .frame(height: 1)
                .padding(.bottom, 16)

            // Earned minutes
            Text("You earned \(viewModel.earnedDisplay) of recharge time.")
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 20)

            // Next button
            celebrationNextButton(label: "Next")
        }
        .padding(20)
    }

    // MARK: - Card 2: Focus Score

    private func focusScoreCard(data: CelebrationData) -> some View {
        let barColor = celebrationFocusBarColor(data.focusScore)

        return ZStack {
            // Inline confetti for high focus scores
            if data.focusScore >= 80 {
                ConfettiCanvasView()
                    .allowsHitTesting(false)
            }

            VStack(spacing: 0) {
                Spacer().frame(height: 8)

                // Big focus score
                Text("\(data.focusScore)% focused")
                    .font(.system(size: 32, weight: .bold))
                    .foregroundColor(barColor)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.bottom, 16)

                // Focus bar
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color.white.opacity(0.1))
                            .frame(height: 8)
                        RoundedRectangle(cornerRadius: 4)
                            .fill(barColor)
                            .frame(width: geo.size.width * CGFloat(data.focusScore) / 100.0, height: 8)
                    }
                }
                .frame(height: 8)
                .padding(.horizontal, 4)
                .padding(.bottom, 20)

                // Encouragement
                Text(viewModel.focusMessage)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.bottom, data.recoveryCount > 0 ? 12 : 24)

                // Recovery count
                if data.recoveryCount > 0 {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(recoveryColor)
                            .frame(width: 6, height: 6)
                        Text("Recovered focus \(data.recoveryCount) time\(data.recoveryCount == 1 ? "" : "s")")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(recoveryColor)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.bottom, 16)
                }

                // Next button
                celebrationNextButton(label: "Next")
            }
            .padding(20)
        }
    }

    // MARK: - Card 3: App Breakdown

    private func appBreakdownCard(data: CelebrationData) -> some View {
        VStack(spacing: 0) {
            Text("Where you spent your time")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(textSecondary)
                .tracking(0.5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 14)

            if data.appBreakdown.isEmpty {
                Text("No activity recorded.")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 14)
            } else {
                VStack(spacing: 8) {
                    ForEach(Array(data.appBreakdown.prefix(6).enumerated()), id: \.offset) { _, entry in
                        HStack {
                            Text(entry.appName)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(textPrimary)
                                .lineLimit(1)
                            Spacer()
                            Text(viewModel.formatDuration(entry.seconds))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(textSecondary)
                        }
                    }
                }
                .padding(.bottom, 14)
            }

            // Divider
            Rectangle()
                .fill(separatorColor)
                .frame(height: 1)
                .padding(.bottom, 12)

            if viewModel.hasUpNextCard {
                // When Up Next card follows, show "Next" to advance to card 4
                celebrationNextButton(label: "Next")
            } else {
                // Next block preview (only when no Up Next card)
                if let next = data.nextBlock {
                    celebrationNextBlockPreview(next: next)
                        .padding(.bottom, 14)
                }

                // Done button
                celebrationDoneButton()
            }
        }
        .padding(20)
    }

    // MARK: - Card 4: Up Next (back-to-back blocks)

    private func upNextCard(data: CelebrationData) -> some View {
        guard let next = data.nextBlock else {
            return AnyView(EmptyView())
        }

        let nextTypeColor = blockTypeColor(next.blockType)
        let nextTypeLabel = blockTypeLabel(next.blockType)
        // Spec 2: .freeTime removed from BlockType.
        let nextIsFreeTime = false
        let nextDuration: Int = (next.endHour * 60 + next.endMinute) - (next.startHour * 60 + next.startMinute)
        let durationStr: String = {
            let h = nextDuration / 60, m = nextDuration % 60
            if h > 0 && m > 0 { return "\(h)h \(m)m" }
            return h > 0 ? "\(h)h" : "\(m)m"
        }()

        return AnyView(VStack(spacing: 0) {
            Text("Up next")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(textSecondary)
                .tracking(0.5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 12)

            // Divider
            Rectangle()
                .fill(separatorColor)
                .frame(height: 1)
                .padding(.bottom, 14)

            // Block type + time + duration
            HStack(spacing: 6) {
                Circle().fill(nextTypeColor).frame(width: 6, height: 6)
                Text(nextTypeLabel)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(nextTypeColor)
                    .tracking(0.8)
                Text("\u{00B7}")
                    .foregroundColor(textSecondary)
                Text(viewModel.formatTime(hour: next.startHour, minute: next.startMinute) + " — " +
                     viewModel.formatTime(hour: next.endHour, minute: next.endMinute))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(textSecondary)
                Text("\u{00B7}")
                    .foregroundColor(textSecondary)
                Text(durationStr)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(textSecondary)
                Spacer()
            }
            .padding(.bottom, 12)

            if nextIsFreeTime {
                // Free time variant
                Text("Enjoy your break.")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 4)

                if data.nextBlockAvailableMinutes > 0 {
                    Text("\(Int(data.nextBlockAvailableMinutes)) min available")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.bottom, 16)
                } else {
                    Spacer().frame(height: 16)
                }

                // Start Break button
                Button(action: {
                    viewModel.stopAutoAdvance()
                    viewModel.onStartFromUpNext?()
                }) {
                    Text("Start Break")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(freeTimeColor.opacity(0.9))
                        .cornerRadius(10)
                }
                .buttonStyle(.plain)
            } else {
                // Work block variant
                Text(next.title)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(textPrimary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 4)

                if !next.description.isEmpty {
                    Text(next.description)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(textSecondary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.bottom, 16)
                } else {
                    Spacer().frame(height: 16)
                }

                // Start button
                Button(action: {
                    viewModel.stopAutoAdvance()
                    viewModel.onStartFromUpNext?()
                }) {
                    Text("Start")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(
                            LinearGradient(colors: [goGreen, goGreenBright],
                                           startPoint: .leading, endPoint: .trailing)
                        )
                        .cornerRadius(10)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(20))
    }

    // MARK: - Free Time End Card

    private func freeTimeEndCard(data: CelebrationData) -> some View {
        VStack(spacing: 0) {
            Text("Break over")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(textSecondary)
                .tracking(0.5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 14)

            // Block type + time
            HStack(spacing: 6) {
                Circle().fill(freeTimeColor).frame(width: 6, height: 6)
                Text("FREE TIME")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(freeTimeColor)
                    .tracking(0.8)
                Text("\u{00B7}")
                    .foregroundColor(textSecondary)
                Text(viewModel.formatTime(hour: data.startHour, minute: data.startMinute) + " — " +
                     viewModel.formatTime(hour: data.endHour, minute: data.endMinute))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(textSecondary)
                Spacer()
            }
            .padding(.bottom, 16)

            // Next block preview
            if let next = data.nextBlock {
                celebrationNextBlockPreview(next: next)
                    .padding(.bottom, 14)
            }

            // Done button
            celebrationDoneButton()
        }
        .padding(20)
    }

    // MARK: - Start Ritual Mode

    private var startRitualBody: some View {
        VStack(spacing: 0) {
            if let data = viewModel.startRitualData {
                if data.isFreeTime {
                    freeTimeStartRitualContent(data: data)
                } else {
                    workStartRitualContent(data: data)
                }
            }
        }
        .background(bgColor)
        .cornerRadius(18)
        .overlay(
            RoundedRectangle(cornerRadius: 18)
                .stroke(goGreen.opacity(0.35), lineWidth: 1.5)
        )
        .shadow(color: .black.opacity(0.4), radius: 8, x: 0, y: 2)
    }

    private func workStartRitualContent(data: StartRitualData) -> some View {
        let typeColor = blockTypeColor(data.block.blockType)
        let typeLabel = blockTypeLabel(data.block.blockType)

        return VStack(spacing: 0) {
            // Header: type dot + label + duration
            HStack(spacing: 6) {
                Circle().fill(typeColor).frame(width: 7, height: 7)
                Text(typeLabel)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(typeColor)
                    .tracking(0.8)
                Spacer()
                Text(viewModel.startRitualDurationDisplay)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(textSecondary)
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 8)

            // Separator
            Rectangle()
                .fill(separatorColor)
                .frame(height: 1)
                .padding(.horizontal, 14)

            // Block title
            Text(viewModel.editBlockTitle)
                .font(.system(size: 16, weight: .bold))
                .foregroundColor(textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 2)

            // Block description (if non-empty)
            if !viewModel.editBlockDescription.isEmpty {
                Text(viewModel.editBlockDescription)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(textSecondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 2)
            }

            // Time range
            Text(viewModel.startRitualTimeDisplay)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.bottom, 10)

            // Start button + Edit + auto-start
            HStack(spacing: 8) {
                Button(action: {
                    viewModel.stopAutoStartTimer()
                    viewModel.startRitualData?.onStart()
                }) {
                    Text("Start")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 7)
                        .background(
                            LinearGradient(colors: [goGreen, goGreenBright],
                                           startPoint: .leading, endPoint: .trailing)
                        )
                        .cornerRadius(8)
                }
                .buttonStyle(.plain)

                Button(action: {
                    viewModel.pauseAutoStartTimer()
                    viewModel.mode = .startRitualEdit
                    NotificationCenter.default.post(name: .pillEnterEditMode, object: nil)
                }) {
                    Text("Edit")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(textSecondary)
                }
                .buttonStyle(.plain)

                Spacer()

                Text("auto: \(viewModel.autoStartDisplay)")
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundColor(textSecondary)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 12)
        }
    }

    private func freeTimeStartRitualContent(data: StartRitualData) -> some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 6) {
                Circle().fill(freeTimeColor).frame(width: 7, height: 7)
                Text("FREE TIME")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(freeTimeColor)
                    .tracking(0.8)
                Spacer()
                Text(viewModel.startRitualDurationDisplay)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(textSecondary)
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 8)

            // Separator
            Rectangle()
                .fill(separatorColor)
                .frame(height: 1)
                .padding(.horizontal, 14)

            // Message
            Text("Enjoy your break.")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.top, 8)
                .padding(.bottom, 2)

            if data.availableMinutes > 0 {
                Text("\(Int(data.availableMinutes)) min recharge available")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
            } else {
                Spacer().frame(height: 10)
            }

            // Start Break button + auto-start
            HStack(spacing: 8) {
                Button(action: {
                    viewModel.stopAutoStartTimer()
                    viewModel.startRitualData?.onStart()
                }) {
                    Text("Start Break")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 7)
                        .background(freeTimeColor.opacity(0.9))
                        .cornerRadius(8)
                }
                .buttonStyle(.plain)

                Spacer()

                Text("auto: \(viewModel.autoStartDisplay)")
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundColor(textSecondary)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 12)
        }
    }

    // MARK: - No Plan Mode

    private var noPlanBody: some View {
        VStack(spacing: 0) {
            if let data = viewModel.noPlanData {
                noPlanContent(data: data)
            }
        }
        .background(bgColor)
        .cornerRadius(18)
        .overlay(
            RoundedRectangle(cornerRadius: 18)
                .stroke(noPlanBorderColor.opacity(0.35), lineWidth: 1.5)
        )
        .shadow(color: .black.opacity(0.4), radius: 8, x: 0, y: 2)
    }

    private var noPlanBorderColor: Color {
        guard let data = viewModel.noPlanData else { return amberColor }
        switch data.state {
        case .doneForDay: return goGreen
        case .gap where data.remainingBlocks.isEmpty: return goGreen
        default: return amberColor
        }
    }

    @ViewBuilder
    private func noPlanContent(data: NoPlanData) -> some View {
        switch data.state {
        case .noPlan:       noPlanCTA(data: data)
        case .gap:          gapPreview(data: data)
        case .doneForDay:   doneForDay(data: data)
        }
    }

    // MARK: - noPlan CTA: Split Choice Cards (Plan Your Day + Quick Block)

    @State private var quickBlockExpanded = false

    private func noPlanCTA(data: NoPlanData) -> some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 6) {
                Circle().fill(amberColor).frame(width: 7, height: 7)
                Text("NO PLAN")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(amberColor)
                    .tracking(0.8)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 8)

            Rectangle().fill(separatorColor).frame(height: 1).padding(.horizontal, 14)

            // Greeting
            Text(data.isAfternoon ? "Good afternoon" : "Good morning")
                .font(.system(size: 14, weight: .bold))
                .foregroundColor(textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 10)

            // Plan Your Day card — prominent
            Button(action: { data.onPlanDay() }) {
                HStack(spacing: 8) {
                    Text("\u{2600}\u{FE0F}")
                        .font(.system(size: 14))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Plan Your Day")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(textPrimary)
                        Text("Review yesterday & plan today")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(textSecondary)
                    }
                    Spacer()
                    Text("\u{2192}")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(textSecondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color.white.opacity(0.04))
                .cornerRadius(10)
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.purple.opacity(0.6), lineWidth: 1.5)
                )
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 14)
            .padding(.bottom, 8)

            // Start a Quick Block card — muted, expandable
            VStack(spacing: 0) {
                Button(action: {
                    withAnimation(.easeInOut(duration: 0.2)) { quickBlockExpanded.toggle() }
                }) {
                    HStack(spacing: 8) {
                        Text("\u{26A1}")
                            .font(.system(size: 14))
                        Text("Start a Quick Block")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(textSecondary)
                        Spacer()
                        Text("\u{25B8}")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(textSecondary.opacity(0.6))
                            .rotationEffect(.degrees(quickBlockExpanded ? 90 : 0))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                }
                .buttonStyle(.plain)

                if quickBlockExpanded {
                    HStack(spacing: 6) {
                        quickBlockButton(
                            label: "Deep Focus",
                            duration: data.isAfternoon ? "30 min" : "1 hour",
                            color: deepWorkColor,
                            action: { data.onQuickBlock?(.deepWork, data.isAfternoon ? 30 : 60) }
                        )
                        quickBlockButton(
                            label: "Focus",
                            duration: "30 min",
                            color: focusHoursColor,
                            action: { data.onQuickBlock?(.focusHours, 30) }
                        )
                        // Spec 2: Free Time quick block removed — free time = absence of block.
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .background(Color.white.opacity(0.04))
            .cornerRadius(10)
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.white.opacity(0.06), lineWidth: 1)
            )
            .padding(.horizontal, 14)
            .padding(.bottom, 8)

            // Snooze link
            if data.canSnooze {
                Button(action: { data.onSnooze?() }) {
                    Text("Snooze 30 min")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(Color.white.opacity(0.35))
                }
                .buttonStyle(.plain)
                .padding(.bottom, 8)
            }
        }
    }

    private func quickBlockButton(label: String, duration: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Circle().fill(color).frame(width: 6, height: 6)
                Text(label)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(textPrimary)
                    .lineLimit(1)
                Text(duration)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundColor(textSecondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(Color.white.opacity(0.04))
            .cornerRadius(8)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.06), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Gap Preview: "Up next" with block list

    private func gapPreview(data: NoPlanData) -> some View {
        VStack(spacing: 0) {
            // Header
            let allDone = data.remainingBlocks.isEmpty
            let headerColor = allDone ? goGreen : amberColor
            let headerLabel = allDone ? "UNSCHEDULED" : "UNSCHEDULED"

            HStack(spacing: 6) {
                Circle().fill(headerColor).frame(width: 7, height: 7)
                Text(headerLabel)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(headerColor)
                    .tracking(0.8)
                Spacer()
                // Minimize button
                Button(action: { data.onDismiss?() }) {
                    Text("\u{2212}")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(textSecondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 8)

            Rectangle().fill(separatorColor).frame(height: 1).padding(.horizontal, 14)

            if allDone {
                // All blocks done — show stats + actions to schedule more
                Text("\(data.completedBlockCount) block\(data.completedBlockCount == 1 ? "" : "s") done \u{00B7} \(data.totalFocusedTime) focused")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(textSecondary)
                    .padding(.top, 10)
                    .padding(.bottom, 10)

                HStack(spacing: 12) {
                    Button(action: { data.onScheduleNow?() }) {
                        HStack(spacing: 2) {
                            Text("Schedule More")
                                .font(.system(size: 11, weight: .medium))
                            Text("\u{2192}")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundColor(goGreen)
                    }
                    .buttonStyle(.plain)

                    Text("\u{00B7}").foregroundColor(textSecondary.opacity(0.4))

                    Button(action: { data.onPlanDay() }) {
                        HStack(spacing: 2) {
                            Text("Plan Full Day")
                                .font(.system(size: 11, weight: .medium))
                            Text("\u{2192}")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundColor(textSecondary.opacity(0.6))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.bottom, 12)
            } else {
                // "Up next" + countdown
                HStack {
                    Text("Up next")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(textPrimary)
                    Spacer()
                    if let countdown = data.nextBlockCountdown {
                        Text(countdown)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(amberColor)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 8)

                // Block list (up to 3)
                let blocks = Array(data.remainingBlocks.prefix(3))
                ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                    gapBlockRow(block: block, isFirst: index == 0)
                }
                .padding(.bottom, 6)

                // Schedule Now link
                Button(action: { data.onScheduleNow?() }) {
                    HStack(spacing: 2) {
                        Text("Schedule Now")
                            .font(.system(size: 11, weight: .medium))
                        Text("\u{2192}")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundColor(goGreen)
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.bottom, 10)
            }
        }
    }

    private func gapBlockRow(block: ScheduleManager.FocusBlock, isFirst: Bool) -> some View {
        let color = blockTypeColor(block.blockType)
        let typeLabel: String = {
            switch block.blockType {
            case .deepWork: return "Deep Focus"
            case .focusHours: return "Focus"
            }
        }()
        let duration = block.endMinutes - block.startMinutes
        let durationStr: String = {
            let h = duration / 60, m = duration % 60
            if h > 0 && m > 0 { return "\(h)h \(m)m" }
            return h > 0 ? "\(h)h" : "\(m)m"
        }()
        let timeStr = viewModel.formatTime(hour: block.startHour, minute: block.startMinute)

        return HStack(spacing: 8) {
            // Accent bar
            RoundedRectangle(cornerRadius: 1.5)
                .fill(color)
                .frame(width: 3, height: 24)

            // Block info
            VStack(alignment: .leading, spacing: 1) {
                Text(block.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(textPrimary)
                    .lineLimit(1)
                Text("\(typeLabel) \u{00B7} \(durationStr)")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(textSecondary)
            }
            Spacer()
            Text(timeStr)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(Color.white.opacity(0.4))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
        .background(isFirst ? Color.white.opacity(0.04) : Color.clear)
        .opacity(isFirst ? 1.0 : 0.45)
    }

    // MARK: - Done For Day: all blocks complete (evening, 9pm+)

    private func doneForDay(data: NoPlanData) -> some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 6) {
                Circle().fill(goGreen).frame(width: 7, height: 7)
                Text("DAY COMPLETE")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(goGreen)
                    .tracking(0.8)
                Spacer()
                // Minimize button
                Button(action: { data.onDismiss?() }) {
                    Text("\u{2212}")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(textSecondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 8)

            Rectangle().fill(separatorColor).frame(height: 1).padding(.horizontal, 14)

            // Title
            Text("Nice work today")
                .font(.system(size: 14, weight: .bold))
                .foregroundColor(textPrimary)
                .padding(.top, 10)
                .padding(.bottom, 4)

            // Stats line
            Text("\(data.completedBlockCount) block\(data.completedBlockCount == 1 ? "" : "s") \u{00B7} \(data.totalFocusedTime) of focused time")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(textSecondary)
                .padding(.bottom, 8)

            // Focus score badge
            Text("\(data.avgFocusScore)% average focus")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(goGreen)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(goGreen.opacity(0.1))
                .cornerRadius(10)
                .padding(.bottom, 10)
        }
    }

    // MARK: - Allowance Balance Mode (R5)

    /// "⏳ N min" idle balance pill — shown out-of-session when a ⏳ target
    /// was recently used or the balance dipped below the daily base.
    private var allowanceBalanceBody: some View {
        HStack(spacing: 10) {
            Text("⏳")
                .font(.system(size: 16))
            VStack(alignment: .leading, spacing: 1) {
                Text(viewModel.allowanceMinutes == 1
                    ? "1 min left"
                    : "\(viewModel.allowanceMinutes) min left")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(viewModel.allowanceMinutes <= 0 ? distractedColor : textPrimary)
                Text(viewModel.allowanceMinutes <= 0
                    ? "Allowance empty — focus to earn more"
                    : "Today's allowance")
                    .font(.system(size: 10.5))
                    .foregroundStyle(textSecondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: 300, height: 70)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(bgColor)
                .overlay(
                    RoundedRectangle(cornerRadius: 14)
                        .strokeBorder(
                            (viewModel.allowanceMinutes <= 0 ? distractedColor : amberColor).opacity(0.35),
                            lineWidth: 1
                        )
                )
        )
    }

    // MARK: - Coach Card (Focus Agent S3)

    /// Plan-prompt coach card: kicker, the LLM's message, a task input, and a
    /// "Start 25 min" CTA. Coral/warm to match the dashboard brand.
    private var coachCardBody: some View {
        let fieldBg = Color.white.opacity(0.07)
        let fieldBorder = Color.white.opacity(0.12)
        let inputEmpty = viewModel.coachTaskInput
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        // Daily Focus C4: `.confirm` hides the text field and renders an
        // "End session" / "Keep going" pair (post-floor clean-end card).
        // Coach Slice 2 C4: `.rescue` is a gentle two-button acknowledge card —
        // also no text field, no chips; defaults to "Okay" / "I need this".
        let style = viewModel.coachCardData?.style ?? .planPrompt
        let isConfirm = style == .confirm
        let isRescue = style == .rescue
        // Both .confirm and .rescue suppress the text field + chips.
        let noFieldStyle = isConfirm || isRescue

        return VStack(alignment: .leading, spacing: 0) {
            // Kicker
            HStack(spacing: 6) {
                Circle()
                    .fill(LinearGradient(colors: [focusedStart, focusedEnd],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 7, height: 7)
                Text("YOUR COACH")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(focusedStart)
                    .tracking(1.2)
                Spacer()
            }
            .padding(.bottom, 12)

            // The coach's message (1–2 sentences from the LLM)
            if let data = viewModel.coachCardData {
                Text(data.message)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(textPrimary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 14)
            }

            // Card v2: weekly-goal chips + "I'm not sure" (.planPrompt only)
            if !noFieldStyle, let data = viewModel.coachCardData,
               !data.chips.isEmpty || data.onNotSure != nil {
                VStack(spacing: 6) {
                    ForEach(Array(data.chips.enumerated()), id: \.offset) { _, chip in
                        Button(action: {
                            guard !viewModel.coachCardBusy else { return }
                            data.onChipTap?(chip)
                        }) {
                            HStack(spacing: 8) {
                                Text("🎯")
                                    .font(.system(size: 12))
                                Text(chip.title)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundColor(textPrimary)
                                    .lineLimit(1)
                                Spacer()
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(fieldBg)
                            .cornerRadius(8)
                            .overlay(RoundedRectangle(cornerRadius: 8)
                                .stroke(fieldBorder, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .disabled(viewModel.coachCardBusy)
                        .opacity(viewModel.coachCardBusy ? 0.5 : 1.0)
                    }
                    if data.onNotSure != nil {
                        Button(action: {
                            guard !viewModel.coachCardBusy else { return }
                            data.onNotSure?()
                        }) {
                            HStack(spacing: 8) {
                                Text("🤷")
                                    .font(.system(size: 12))
                                Text("I'm not sure")
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundColor(textSecondary)
                                Spacer()
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(fieldBg)
                            .cornerRadius(8)
                            .overlay(RoundedRectangle(cornerRadius: 8)
                                .stroke(fieldBorder, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .disabled(viewModel.coachCardBusy)
                        .opacity(viewModel.coachCardBusy ? 0.5 : 1.0)
                    }
                }
                .padding(.bottom, 10)
            }

            // Task input (.planPrompt only) — never pre-filled.
            // .confirm and .rescue have no text field.
            if !noFieldStyle {
                TextField("or type what you're on…", text: $viewModel.coachTaskInput)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(textPrimary)
                    .padding(10)
                    .background(fieldBg)
                    .cornerRadius(8)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(fieldBorder, lineWidth: 1))
                    .disabled(viewModel.coachCardBusy)
                    .padding(.bottom, 10)
            }

            if let error = viewModel.coachCardError {
                Text(error)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(distractedColor)
                    .lineLimit(2)
                    .padding(.bottom, 8)
            }

            Spacer(minLength: 0)

            // CTA row: primary + quiet secondary.
            // Plan-it: when free text is present AND onPlan is wired, the
            // primary becomes "Plan it →" and opens the chat instead of
            // starting a session. Empty field falls back to "Start 25 min".
            let planMode = !noFieldStyle && !inputEmpty
                && viewModel.coachCardData?.onPlan != nil
            HStack(spacing: 12) {
                Button(action: {
                    guard !viewModel.coachCardBusy else { return }
                    let task = viewModel.coachTaskInput
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    // No-field styles (.confirm/.rescue) acknowledge without text.
                    guard noFieldStyle || !task.isEmpty else { return }
                    if planMode {
                        viewModel.coachCardData?.onPlan?(task)
                    } else {
                        viewModel.coachCardData?.onStart(task)
                    }
                }) {
                    Text(planMode ? "Plan it →"
                         : (viewModel.coachCardData?.primaryTitle
                         ?? (isConfirm ? "End session"
                             : (isRescue ? "Okay"
                                : (viewModel.coachCardBusy ? "Starting…" : "Start 25 min")))))
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(
                            LinearGradient(colors: [focusedStart, focusedEnd],
                                           startPoint: .leading, endPoint: .trailing)
                                .opacity((!noFieldStyle && inputEmpty) || viewModel.coachCardBusy ? 0.35 : 1.0)
                        )
                        .cornerRadius(8)
                }
                .buttonStyle(.plain)
                .disabled((!noFieldStyle && inputEmpty) || viewModel.coachCardBusy)

                Button(action: {
                    guard !viewModel.coachCardBusy else { return }
                    viewModel.coachCardData?.onLater()
                }) {
                    Text(viewModel.coachCardData?.secondaryTitle
                         ?? (isConfirm ? "Keep going"
                             : (isRescue ? "I need this" : "later")))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(textSecondary)
                        .underline()
                }
                .buttonStyle(.plain)
                .disabled(viewModel.coachCardBusy)
            }
        }
        .padding(18)
        .frame(width: 460,
               height: {
                   switch style {
                   case .confirm: return 170
                   case .rescue:  return 150
                   case .planPrompt:
                       return 250 + (viewModel.coachCardData?.planPromptExtraHeight ?? 0)
                   }
               }(),
               alignment: .top)
        .background(bgColor)
        .cornerRadius(18)
        .overlay(
            RoundedRectangle(cornerRadius: 18)
                .stroke(focusedStart.opacity(0.35), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.5), radius: 12, x: 0, y: 4)
    }

    // MARK: - Bedtime Modes (Apr 2026)

    // Lavender accent that matches the rest of the bedtime surfaces
    // (BedtimeCard on iPhone, partner email).
    private let bedtimeAccent = Color(red: 0.70, green: 0.53, blue: 0.85)

    private var bedtimeFormattedWake: String {
        let f = DateFormatter()
        f.dateFormat = "h:mm a"
        return f.string(from: viewModel.bedtimeWakeTime)
    }

    /// "Bedtime in N min" pill body. At T-30 the user can push by 10
    /// minutes (button shown). After T-15, button hides — the spec is
    /// firm that there's no escape past T-15 except via partner code.
    // MARK: - Start Prompt (Coach-Period-Plan ask-to-start)

    /// "Your «block» block's up" with Start / Snooze 15 / Skip. Shown by the
    /// gentle BlockStartPolicy when a scheduled work block fires and the user
    /// isn't already active. No auto-start timer — the user chooses.
    private var startPromptBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(LinearGradient(colors: [focusedStart, focusedEnd],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 9, height: 9)
                Text(startPromptTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                Button("Start") { viewModel.startPromptData?.onStart() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(goGreenBright))
                Button("Snooze 15") { viewModel.startPromptData?.onSnooze() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(textPrimary)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.10)))
                Button("Skip") { viewModel.startPromptData?.onSkip() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(textSecondary)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.06)))
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: 320, height: 96)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(bgColor)
                .overlay(
                    RoundedRectangle(cornerRadius: 14)
                        .strokeBorder(borderColor, lineWidth: 1)
                )
        )
    }

    private var startPromptTitle: String {
        let t = viewModel.startPromptData?.blockTitle ?? "Focus"
        return "Your “\(t)” block’s up"
    }

    private var bedtimeWindDownBody: some View {
        HStack(spacing: 10) {
            Image(systemName: "moon.fill")
                .foregroundStyle(bedtimeAccent)
                .font(.system(size: 16))
            VStack(alignment: .leading, spacing: 1) {
                Text(viewModel.bedtimeMinutesUntil == 1
                    ? "Bedtime in 1 min"
                    : "Bedtime in \(viewModel.bedtimeMinutesUntil) min")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(textPrimary)
                Text("Laptop locks at \(bedtimeFormattedWake)")
                    .font(.system(size: 10.5))
                    .foregroundStyle(textSecondary)
            }
            Spacer(minLength: 0)
            if viewModel.bedtimeAllowMinimize, viewModel.onBedtimePush10 != nil {
                Button("Push 10") { viewModel.onBedtimePush10?() }
                    .font(.system(size: 11, weight: .medium))
                    .buttonStyle(.plain)
                    .foregroundStyle(bedtimeAccent)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: 300, height: 70)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(bgColor)
                .overlay(
                    RoundedRectangle(cornerRadius: 14)
                        .strokeBorder(bedtimeAccent.opacity(0.35), lineWidth: 1)
                )
        )
    }

    /// "Bedtime active — locked until 6:30 AM" pill body with an "Ask
    /// partner" link that triggers the unlock-request sheet.
    private var bedtimeLockedBody: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.fill")
                .foregroundStyle(bedtimeAccent)
                .font(.system(size: 15))
            VStack(alignment: .leading, spacing: 1) {
                Text("Bedtime active")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(textPrimary)
                Text("Locked until \(bedtimeFormattedWake)")
                    .font(.system(size: 10.5))
                    .foregroundStyle(bedtimeAccent.opacity(0.85))
            }
            Spacer(minLength: 0)
            if viewModel.onBedtimeAskPartner != nil {
                Button("Ask partner") { viewModel.onBedtimeAskPartner?() }
                    .font(.system(size: 11, weight: .medium))
                    .buttonStyle(.plain)
                    .foregroundStyle(bedtimeAccent)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: 300, height: 70)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(bgColor)
                .overlay(
                    RoundedRectangle(cornerRadius: 14)
                        .strokeBorder(bedtimeAccent.opacity(0.45), lineWidth: 1)
                )
        )
    }

    // MARK: - Start Ritual Edit Mode

    private var startRitualEditBody: some View {
        let fieldBg = Color.white.opacity(0.07)
        let fieldBorder = Color.white.opacity(0.12)
        let textTertiary = Color(white: 0.40)

        return VStack(alignment: .leading, spacing: 0) {
            if let data = viewModel.startRitualData {
                let typeColor = blockTypeColor(data.block.blockType)
                let typeLabel = blockTypeLabel(data.block.blockType)

                // Header
                HStack(spacing: 6) {
                    Circle().fill(typeColor).frame(width: 7, height: 7)
                    Text(typeLabel)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(typeColor)
                        .tracking(0.8)
                    Text("\u{00B7}")
                        .foregroundColor(textSecondary)
                    Text(viewModel.startRitualTimeDisplay)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(textSecondary)
                    Spacer()
                }
                .padding(.bottom, 14)

                // Separator
                Rectangle()
                    .fill(separatorColor)
                    .frame(height: 1)
                    .padding(.bottom, 14)

                // Title field
                Text("Title")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(textTertiary)
                    .padding(.bottom, 4)

                TextField("What are you working on?", text: $viewModel.editBlockTitle)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(textPrimary)
                    .padding(10)
                    .background(fieldBg)
                    .cornerRadius(8)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(fieldBorder, lineWidth: 1))
                    .padding(.bottom, 12)

                // Description field
                Text("Description")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(textTertiary)
                    .padding(.bottom, 4)

                TextField("What will you accomplish?", text: $viewModel.editBlockDescription)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundColor(textPrimary)
                    .padding(10)
                    .background(fieldBg)
                    .cornerRadius(8)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(fieldBorder, lineWidth: 1))
                    .padding(.bottom, 14)

                // Block type toggle
                HStack(spacing: 8) {
                    startRitualTypePill(.deepWork, label: "Deep Focus", color: deepWorkColor)
                    startRitualTypePill(.focusHours, label: "Focus", color: focusHoursColor)
                }
                .padding(.bottom, 16)

                // Done button
                Button(action: {
                    NotificationCenter.default.post(name: .pillExitEditMode, object: nil)
                }) {
                    Text("Done")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(
                            LinearGradient(colors: [goGreen, goGreenBright],
                                           startPoint: .leading, endPoint: .trailing)
                        )
                        .cornerRadius(8)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .background(bgColor)
        .cornerRadius(18)
        .overlay(
            RoundedRectangle(cornerRadius: 18)
                .stroke(borderColor, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.5), radius: 12, x: 0, y: 4)
    }

    private func startRitualTypePill(_ type: ScheduleManager.BlockType, label: String, color: Color) -> some View {
        let selected = viewModel.editBlockType == type
        return Button(action: { viewModel.editBlockType = type }) {
            HStack(spacing: 5) {
                Circle().fill(selected ? color : Color.clear)
                    .overlay(Circle().stroke(selected ? Color.clear : Color(white: 0.40), lineWidth: 1.5))
                    .frame(width: 10, height: 10)
                Text(label).font(.system(size: 11, weight: .medium))
                    .foregroundColor(selected ? textPrimary : textSecondary)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(selected ? color.opacity(0.15) : Color.white.opacity(0.04))
            .cornerRadius(8)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? color.opacity(0.4) : Color.white.opacity(0.08), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Celebration Shared Components

    private func celebrationNextButton(label: String) -> some View {
        Button(action: {
            withAnimation {
                viewModel.nextCelebrationCard()
            }
        }) {
            HStack(spacing: 6) {
                Text(label)
                    .font(.system(size: 14, weight: .bold))
                Text("\u{2192}")
                    .font(.system(size: 14, weight: .bold))
            }
            .foregroundColor(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(
                LinearGradient(colors: [goGreen, goGreenBright],
                               startPoint: .leading, endPoint: .trailing)
            )
            .cornerRadius(10)
        }
        .buttonStyle(.plain)
    }

    private func celebrationDoneButton() -> some View {
        Button(action: {
            viewModel.stopAutoAdvance()
            viewModel.onCelebrationDone?()
        }) {
            Text("Done")
                .font(.system(size: 14, weight: .bold))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(
                    LinearGradient(colors: [goGreen, goGreenBright],
                                   startPoint: .leading, endPoint: .trailing)
                )
                .cornerRadius(10)
        }
        .buttonStyle(.plain)
    }

    private func celebrationNextBlockPreview(next: ScheduleManager.FocusBlock) -> some View {
        let color = blockTypeColor(next.blockType)
        let typeLabel: String = {
            switch next.blockType {
            case .deepWork: return "Deep Focus"
            case .focusHours: return "Focus"
            }
        }()

        let now = Calendar.current.component(.hour, from: Date()) * 60
            + Calendar.current.component(.minute, from: Date())
        let diff = next.startMinutes - now
        let startsIn: String
        if diff <= 0 {
            startsIn = "now"
        } else if diff < 60 {
            startsIn = "in \(diff) min"
        } else {
            let h = diff / 60, m = diff % 60
            startsIn = m > 0 ? "in \(h)h \(m)m" : "in \(h)h"
        }

        return HStack(spacing: 6) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text("Next: \(typeLabel) — \(next.title)")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(textSecondary)
                .lineLimit(1)
            Spacer()
            Text(startsIn)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(Color.white.opacity(0.4))
        }
    }

    // MARK: - Helpers

    private func blockTypeColor(_ type: ScheduleManager.BlockType) -> Color {
        switch type {
        case .deepWork: return deepWorkColor
        case .focusHours: return focusHoursColor
        }
    }

    private func blockTypeLabel(_ type: ScheduleManager.BlockType) -> String {
        switch type {
        case .deepWork: return "DEEP FOCUS"
        case .focusHours: return "FOCUS"
        }
    }

    private func celebrationFocusBarColor(_ score: Int) -> Color {
        if score >= 80 { return goGreen }
        if score >= 50 { return amberColor }
        return Color(red: 0.95, green: 0.35, blue: 0.35)
    }
}

// MARK: - Inline Confetti (Canvas particle effect)

struct ConfettiCanvasView: View {
    @State private var startTime = Date()
    @State private var particles: [ConfettiParticle] = []

    private let confettiColors: [Color] = [
        Color(red: 0.25, green: 0.78, blue: 0.45),  // green
        Color(red: 0.35, green: 0.55, blue: 1.0),    // blue
        Color(red: 1.0, green: 0.85, blue: 0.2),     // yellow
        Color(red: 1.0, green: 0.55, blue: 0.2),     // orange
        Color(red: 1.0, green: 0.4, blue: 0.6),      // pink
        Color(red: 0.7, green: 0.4, blue: 1.0),      // purple
    ]

    struct ConfettiParticle {
        var x: CGFloat
        var y: CGFloat
        var vx: CGFloat
        var vy: CGFloat
        var rotation: Double
        var rotationSpeed: Double
        var color: Color
        var size: CGFloat
        var isCircle: Bool
    }

    var body: some View {
        TimelineView(.animation) { timeline in
            let elapsed = timeline.date.timeIntervalSince(startTime)
            let opacity = max(0, 1.0 - elapsed / 2.5)

            Canvas { context, size in
                guard opacity > 0 else { return }
                for p in particles {
                    let x = p.x + p.vx * elapsed
                    let y = p.y + p.vy * elapsed + 0.5 * 280 * elapsed * elapsed
                    let rot = Angle.degrees(p.rotation + p.rotationSpeed * elapsed)

                    guard x >= -20 && x <= size.width + 20 && y <= size.height + 20 else { continue }

                    context.opacity = opacity
                    context.translateBy(x: x, y: y)
                    context.rotate(by: rot)

                    if p.isCircle {
                        let rect = CGRect(x: -p.size/2, y: -p.size/2, width: p.size, height: p.size)
                        context.fill(Circle().path(in: rect), with: .color(p.color))
                    } else {
                        let rect = CGRect(x: -p.size/2, y: -p.size * 0.3, width: p.size, height: p.size * 0.6)
                        context.fill(Rectangle().path(in: rect), with: .color(p.color))
                    }

                    context.rotate(by: -rot)
                    context.translateBy(x: -x, y: -y)
                }
            }
        }
        .onAppear {
            startTime = Date()
            particles = (0..<40).map { _ in
                ConfettiParticle(
                    x: CGFloat.random(in: 40...420),
                    y: CGFloat.random(in: -10...10),
                    vx: CGFloat.random(in: -60...60),
                    vy: CGFloat.random(in: -180 ... -60),
                    rotation: Double.random(in: 0...360),
                    rotationSpeed: Double.random(in: -200...200),
                    color: confettiColors.randomElement()!,
                    size: CGFloat.random(in: 4...8),
                    isCircle: Bool.random()
                )
            }
        }
    }
}

// MARK: - Notifications

extension Notification.Name {
    static let pillEndBlockTapped = Notification.Name("pillEndBlockTapped")
    static let pillMinimizeTapped = Notification.Name("pillMinimizeTapped")
    static let pillMuteToggled = Notification.Name("pillMuteToggled")
    static let pillEnterEditMode = Notification.Name("pillEnterEditMode")
    static let pillExitEditMode = Notification.Name("pillExitEditMode")
    static let pillBackToTaskTapped = Notification.Name("pillBackToTaskTapped")
    static let pillThisIsRelevantTapped = Notification.Name("pillThisIsRelevantTapped")
    static let pillOverrideAITapped = Notification.Name("pillOverrideAITapped")
    static let pillBreakTapped = Notification.Name("pillBreakTapped")
}

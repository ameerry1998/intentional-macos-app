//
//  AppDelegate.swift
//  Intentional
//
//  Main application delegate - entry point for the app
//

import Cocoa
import Foundation
import ServiceManagement
import SwiftUI

class AppDelegate: NSObject, NSApplicationDelegate {

    // Menu bar icon
    var statusBarItem: NSStatusItem?

    // Main window
    var mainWindowController: MainWindow?

    // Monitoring components
    var sleepWakeMonitor: SleepWakeMonitor?
    var browserMonitor: BrowserMonitor?
    var websiteBlocker: WebsiteBlocker?
    var backendClient: BackendClient?
    var permissionManager: PermissionManager?

    // Cross-browser time tracking (Phase 3)
    var timeTracker: TimeTracker?

    // Daily Focus Plan (V2)
    var scheduleManager: ScheduleManager?
    var relevanceScorer: RelevanceScorer?
    var focusMonitor: FocusMonitor?
    var focusModeController: FocusModeController?

    /// Hourly Commitment Loop (Group A, 2026-06-22). The shared "I'll plan later"
    /// reprieve store — a 30-min, max-3/day escape valve from the Plan-on-the-Fly
    /// wall. Production uses the default `dayString` (`PlanLaterReprieve.localDayString`,
    /// self-contained — mirrors ActivitySegmenter, no cross-file dep). Read by
    /// FocusMonitor.morningPlanUnsatisfied() (suppress the wall
    /// while active) and showPlanlessGate() (grant / count remaining); see Phases 2/4.
    let planLaterReprieve = PlanLaterReprieve()

    var nudgeController: NudgeWindowController?

    // MARK: - Coach-Period-Plan (Slice C) — block-start policy state
    //
    // When a LOCALLY-scheduled work block fires, we route through
    // BlockStartPolicy instead of hard auto-starting (see
    // handleScheduledFocusBlockStart). The gentle policy auto-starts only when
    // the user is already active; otherwise it shows the ask-to-start prompt.
    //
    /// Block ids the user explicitly Skipped at their start prompt this run.
    /// Checked so a skipped block doesn't immediately re-prompt on the next
    /// schedule recalculation. (Lives in memory — a fresh day / app restart
    /// clears it, which is fine: the prompt is gentle, not a hard gate.)
    private var skippedScheduledBlockIds: Set<String> = []
    /// Active Snooze-15 timers keyed by block id (one-shot). Re-evaluates the
    /// policy for the same block when it fires.
    private var snoozedScheduledBlockTimers: [String: Timer] = [:]
    /// Bug #8 (2026-06-17): one-shot local timer that ends a schedule-sourced
    /// session at its block's end time, so the session doesn't run to midnight /
    /// 12h if the backend cron is late or never fires. Keyed by block id so a
    /// new scheduled block supersedes the prior one's pending end.
    private var scheduledBlockEndTimers: [String: Timer] = [:]
    /// Committed-session expiry (Group D), keyed by the live FocusModeController
    /// period id. `committedSessionWarningTimers` fires at endAt-60s to attach the
    /// pill "Keep going +30" affordance; `committedSessionExpiryTimers` fires at
    /// endAt to end the session + re-fire the wall. Both one-shot; both re-armed
    /// (old ones invalidated first) when the user extends via "+30".
    private var committedSessionWarningTimers: [UUID: Timer] = [:]
    private var committedSessionExpiryTimers: [UUID: Timer] = [:]
    /// Seconds of input-inactivity below which we treat the user as "active at
    /// the computer right now" for the gentle auto-start decision.
    private static let blockStartActiveThresholdSeconds: TimeInterval = 60

    // Focus Agent S2 (shadow mode) — abstracted telemetry collector
    var coachTelemetry: CoachTelemetry?

    // All-day activity tracker — 5s sensing → segmenter + rollup + ledger
    var activityTracker: ActivityTracker?

    // Earn Your Browse budget system: DELETED (R6, June 2026) — replaced by
    // the shared daily allowance (RuleStore + backend /allowance/*).

    // Content Safety — on-device screen monitoring for explicit content
    var contentSafetyMonitor: ContentSafetyMonitor?

    // Enforcement (Content Safety Lockdown) — verifies partner-locked settings
    var enforcementReconciler: EnforcementReconciler?
    var tamperOverlayController: TamperOverlayController?

    // Context-switching overlay v1 — intervenes on switches from work to non-work
    var switchCoordinator: SwitchInterventionCoordinator?
    var switchOverlayController: SwitchOverlayController?

    // Bedtime Enforcer — locks screen during bedtime hours
    var bedtimeEnforcer: BedtimeEnforcer?
    /// Cross-device sync for bedtime config (start/end/enabled/active days).
    /// Pulls from `/bedtime/config` on launch + active + every 60s and feeds
    /// the result into BedtimeEnforcer via applyRemoteSettings. Closes the
    /// gap where Mac and iPhone bedtime configs would diverge (each device
    /// previously read only its local file).
    var bedtimeConfigSync: BedtimeConfigSync?
    /// Floating window hosting BedtimeUnlockRequestView. Singleton so
    /// repeat taps from the pill's "Ask partner" button don't open a
    /// window stack.
    var bedtimeUnlockWindow: NSWindow?

    // Partner cross-device sync — pulls /partner/status on launch + active +
    // every 60s and pushes the result into the dashboard so a partner set
    // on a sibling device (e.g. iPhone) appears here automatically.
    var partnerSyncService: PartnerSyncService?

    /// One-shot observer for the FIRST live partner-status resolution — runs
    /// the AccountabilityMode D8 migration (needs live partner data) then the
    /// backend reconcile. Removed after it fires. (A2, spec 2026-06-30.)
    private var accountabilityMigrationObserver: NSObjectProtocol?

    // Blocking Profiles & Focus Sessions (Puck integration)
    var blockingProfileManager: BlockingProfileManager?

    // Close-the-noise (Stage 2 of Deep Work Protocol): global Always-Allowed list +
    // per-session stash store. Sweep orchestrator fires from focusModeController.onStateChanged
    // when the .off → .focus transition lands.
    var alwaysAllowedStore: AlwaysAllowedStore?
    var sessionStashStore: SessionStashStore?
    var stashInspectorController: StashInspectorWindowController?
    var stageOneIntentController: StageOneIntentWindowController?
    var sweepReviewController: SweepReviewWindowController?

    // Spec 1: cross-device account-scoped focus presets (replaces local-only Project)
    var intentionStore: IntentionStore?

    // May 2026 prototype → production: cross-device monthly goals
    var monthlyGoalStore: MonthlyGoalStore?

    // June 2026 Rules Consolidation R2: unified blocked/limited/allowed rules
    // + shared daily allowance, backend-synced (pull launch+foreground+60s).
    var ruleStore: RuleStore?

    // Slice 1 (Subscription Entitlements): polls /me/entitlements on launch +
    // foreground + every 60s. Caches to entitlement_cache.json for offline
    // resilience. Drives subscription gating across the app (lapsed banner,
    // feature locks). Backend is canonical; local cache is best-effort.
    private(set) var entitlementClient: EntitlementClient!

    // Bridges entitlement state changes to the dashboard's lapsed-subscriber
    // banner via window._entitlementState. Wired after mainWindowController exists.
    private var lapsedBanner: LapsedSubscriberBanner?

    // B3 (projects kill, June 2026): `activeProjectSession` and its
    // set/clear/ensure plumbing are gone. The active session's goal lives in
    // FocusModeController.currentPeriod.intentionId (set by every activation
    // path — manual, schedule, poller, WS) and per-goal enforcement flows
    // exclusively through refreshIntentionEnforcement via the
    // focusModeController.onStateChanged fanout.

    /// Per-goal enforcement from the Weekly Goal (Intention) itself — the canonical
    /// source post-Spec-1. `macWebsites`/`macBundleIds` block; `allowWebsites`/
    /// `allowBundleIds` allow. Stacks on top of the default blocking profile
    /// (applied separately in onStateChanged); fail-safe is "default blocking only,"
    /// never less than today.
    func refreshIntentionEnforcement(for intentionId: UUID) async {
        guard let intention = await IntentionStore.shared.intention(id: intentionId),
              intention.deletedAt == nil else {
            postLog("🎯 Goal enforcement: intention \(intentionId.uuidString.prefix(8)) not found — default blocking only")
            return
        }
        let enforcement = FocusMonitor.ProjectEnforcement(
            projectId: intentionId,
            allowedBundleIds: Set(intention.allowBundleIds),
            allowedDomains: Set(intention.allowWebsites.map { $0.lowercased() }),
            blockedBundleIds: Set(intention.macBundleIds),
            blockedDomains: Set(intention.macWebsites.map { $0.lowercased() })
        )
        await MainActor.run {
            // Stale-guard: only apply if this goal is still the active session's goal.
            let activeGoal = self.focusModeController?.currentPeriod?.intentionId
            guard activeGoal == intentionId else { return }
            self.focusMonitor?.projectEnforcement = enforcement
            // R4(a): the tab sweep must honor the goal's Allow list too —
            // without this, a goal-allowed domain that's also in the default
            // profile gets its tab closed (research §8.4 row 1).
            self.websiteBlocker?.setSessionAllowedDomains(Array(enforcement.allowedDomains))
            self.postLog("🎯 Goal enforcement active: \(intention.name) — block \(enforcement.blockedDomains.count)d/\(enforcement.blockedBundleIds.count)a, allow \(enforcement.allowedDomains.count)d/\(enforcement.allowedBundleIds.count)a")
        }
    }

    var focusWebSocketClient: FocusWebSocketClient?
    var focusStatePoller: FocusStatePoller?
    private var focusStartOverlayWindows: [NSWindow] = []
    private var focusStartOverlayViewModel: FocusStartOverlayViewModel?
    private var puckHotkeyMonitor: Any?

    // Root daemon XPC client (tamper-resistant strict mode)
    let daemonClient = DaemonXPCClient()

    // Native app heartbeat timer (Phase 2: Tamper Detection)
    var heartbeatTimer: Timer?

    private let heartbeatInterval: TimeInterval = 120.0  // 2 minutes
    private let appStartTime = Date()

    // MARK: - Strict Mode (Tamper-Resistant Persistence)
    //
    // Two paths:
    // 1. Daemon installed (PKG): XPC to syspolicyd_helper — config in /private/var/, tamper-resistant
    // 2. No daemon (dev/DMG): fallback to UserDefaults + flag file — bypassable but functional

    /// Path to the strict mode flag file (fallback when daemon is not running).
    func strictModeFlagPath() -> String {
        let appSupport = NSHomeDirectory() + "/Library/Application Support/Intentional"
        try? FileManager.default.createDirectory(atPath: appSupport, withIntermediateDirectories: true)
        return appSupport + "/strict-mode"
    }

    /// Block Cmd+Q when strict mode is enabled — unless the daemon is running
    /// (in which case, let the quit happen and the daemon will relaunch us).
    /// This is critical for macOS permission changes (e.g. Screen Recording)
    /// which require a full process restart to take effect.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let strictEnabled = daemonClient.isStrictModeEnabledSync()
        let decision = QuitPolicy.decide(
            strictModeEnabled: strictEnabled,
            daemonAvailable: daemonClient.isDaemonAvailable
        )

        switch decision {
        case .allowQuit:
            if strictEnabled {
                postLog("🔒 Quit allowed — daemon will relaunch in seconds")
            }
            return .terminateNow
        case .blockQuit:
            postLog("🔒 Quit blocked — strict mode ON, no daemon to relaunch")
            let alert = NSAlert()
            alert.messageText = "App Persistence is On"
            alert.informativeText = "Intentional is set to keep running. To disable this, open settings and request a code from your accountability partner."
            alert.alertStyle = .warning
            alert.addButton(withTitle: "Keep Running")
            alert.runModal()
            return .terminateCancel
        }
    }

    /// Enable/disable strict mode.
    /// If daemon is running, it is the AUTHORITY — UserDefaults cannot override it.
    /// This prevents the `defaults write strictModeEnabled false` bypass.
    func updateStrictMode() {
        var strictEnabled = UserDefaults.standard.bool(forKey: "strictModeEnabled")

        // If daemon is available, check its state FIRST.
        // If daemon says strict=true but UserDefaults says false, someone tampered
        // with UserDefaults. Trust the daemon and restore UserDefaults.
        if daemonClient.isDaemonAvailable {
            let daemonState = daemonClient.isStrictModeEnabledSync()
            if daemonState && !strictEnabled {
                postLog("🔒 TAMPER DETECTED: UserDefaults says strict=false but daemon says true. Restoring.")
                UserDefaults.standard.set(true, forKey: "strictModeEnabled")
                strictEnabled = true
            }
        }

        postLog("🔒 updateStrictMode: strict=\(strictEnabled)")

        // Sync to daemon (if running)
        daemonClient.setStrictMode(enabled: strictEnabled) { [weak self] success, error in
            if success {
                self?.postLog("🔒 Daemon: strict mode synced")
            } else if let error = error {
                self?.postLog("🔒 Daemon: strict mode rejected — \(error)")
            }
        }

        // Also sync partner state to daemon
        var lockMode = UserDefaults.standard.string(forKey: "lockMode") ?? "none"
        if lockMode == "self" { // "self" lock mode removed — migrate on startup
            lockMode = "none"
            UserDefaults.standard.set("none", forKey: "lockMode")
        }
        let isLocked = lockMode != "none"
        let deviceId = UserDefaults.standard.string(forKey: "deviceId")
        // Read partner email from settings file
        let settingsURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Intentional/onboarding_settings.json")
        var partnerEmail: String?
        if let data = try? Data(contentsOf: settingsURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            partnerEmail = json["partnerEmail"] as? String
        }
        daemonClient.updatePartnerLockState(isLocked: isLocked, partnerEmail: partnerEmail, deviceId: deviceId)

        // Fallback: login item (only when daemon is NOT available)
        if !daemonClient.isDaemonAvailable {
            if #available(macOS 13.0, *) {
                if strictEnabled {
                    do {
                        try SMAppService.mainApp.register()
                        postLog("✅ Login item registered (fallback — no daemon)")
                    } catch {
                        postLog("⚠️ Failed to register login item: \(error)")
                    }
                } else {
                    do {
                        try SMAppService.mainApp.unregister()
                        postLog("✅ Login item unregistered")
                    } catch {}
                }
            }
        }

        // Fallback: flag file (only when daemon is NOT available)
        if !daemonClient.isDaemonAvailable {
            let flagPath = strictModeFlagPath()
            if strictEnabled {
                FileManager.default.createFile(atPath: flagPath, contents: "1".data(using: .utf8))
                postLog("✅ Strict mode flag written (fallback)")
            } else {
                try? FileManager.default.removeItem(atPath: flagPath)
                postLog("✅ Strict mode flag removed (fallback)")
            }
            updateWatchdog(enabled: strictEnabled)
        } else {
            // Daemon is available, but main.swift still reads the flag file during SIGTERM
            // to decide whether to write a no-relaunch marker. Keep it in sync.
            let flagPath = strictModeFlagPath()
            if strictEnabled {
                FileManager.default.createFile(atPath: flagPath, contents: "1".data(using: .utf8))
            } else {
                try? FileManager.default.removeItem(atPath: flagPath)
            }
            postLog("🔒 Daemon available — flag file synced, skipping fallback watchdog")
        }
    }

    /// One-time migration: clear local Intentional Mode state on first launch
    /// of the new build (the focus consolidation drops the IntentionalModeController
    /// + FocusSessionManager — these stale settings would persist otherwise).
    /// Wiped: 4 IntentionalMode UserDefaults keys + focus_session.json on disk.
    /// Preserved: account auth, schedule, distractions list, partner config,
    /// strict mode, content safety, intervention preferences.
    private func runFocusModeMigrationIfNeeded() {
        let migrationKey = "focus_mode_v1_migration_complete"
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: migrationKey) else { return }

        postLog("🔄 Running Focus Mode v1 migration — wiping local focus state")

        // 1. Clear UserDefaults keys related to old controllers.
        // Settings written by the now-deleted IntentionalModeController. The
        // dashboard still reads/writes these keys via handleSaveIntentionalMode
        // (Task 10 left that handler as documented dead code) — wiping them
        // gives the user a fresh start.
        let keysToWipe = [
            "intentionalModeEnabled",
            "intentionalModeSchedule",
            "intentionalModeGracePeriod",
            "intentionalModeCustomSchedule"
        ]
        for k in keysToWipe { defaults.removeObject(forKey: k) }

        // 2. Clear on-disk state files that the old controllers wrote.
        // FocusSessionManager wrote `focus_session.json`. IntentionalModeController
        // didn't persist to disk (UserDefaults only) — the speculative
        // `intentional_mode_state.json` is kept as a defensive guard against any
        // future build that may have written it.
        let fm = FileManager.default
        if let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let intentionalDir = appSupport.appendingPathComponent("Intentional", isDirectory: true)
            for filename in ["focus_session.json", "intentional_mode_state.json"] {
                let url = intentionalDir.appendingPathComponent(filename)
                guard fm.fileExists(atPath: url.path) else { continue }
                do {
                    try fm.removeItem(at: url)
                    postLog("🗑️ Focus migration: removed \(filename)")
                } catch {
                    postLog("⚠️ Focus migration: failed to remove \(filename): \(error.localizedDescription)")
                }
            }
        }

        defaults.set(true, forKey: migrationKey)
        postLog("✅ Focus Mode v1 migration complete")
    }

    /// Register/unregister the watchdog LaunchAgent (fallback when daemon is not running).
    private func updateWatchdog(enabled: Bool) {
        if #available(macOS 13.0, *) {
            let agent = SMAppService.agent(plistName: "com.intentional.watchdog.plist")
            if enabled {
                do {
                    try agent.register()
                    postLog("✅ Watchdog agent registered (fallback)")
                } catch {
                    postLog("⚠️ Failed to register watchdog: \(error)")
                }
            } else {
                agent.unregister { [weak self] error in
                    if let error = error {
                        self?.postLog("⚠️ Failed to unregister watchdog: \(error)")
                    } else {
                        self?.postLog("✅ Watchdog agent unregistered")
                    }
                }
            }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Register defaults for newly-added settings keys. UserDefaults.bool returns
        // false for missing keys, which would make a default-true feature appear
        // disabled until the user toggles it once. register(defaults:) fixes that.
        UserDefaults.standard.register(defaults: [
            // Calm-down pass (2026-06-10, D1/D6/D7): minimal opt-in posture.
            // The session-start intent prompt is OFF until the user
            // deliberately enables it.
            // Morning Planning Gate legacy key. The live model is the two
            // `PlanningGates` switches (C1, 2026-06-26); this Bool now survives ONLY
            // as the one-shot migration source `PlanningGates.seedFromLegacy` reads.
            // Default ON so a fresh install seeds to (daily off, hourly on) — the
            // historical default posture. We still do NOT register a `planningMode`
            // default: a registered value would make `string(forKey:)` non-nil and
            // make seedFromLegacy migrate a phantom mode instead of this Bool.
            "forceMorningPlanningEnabled": true,
            "sessionStartPromptEnabled": false,
            // Coach suppression gate (C5 safety rail, 2026-06-12): mute valve +
            // "I need this" 30-min escape + last-nudge rate limit.
            // coachMuteResetDate drives the daily un-mute. These are VOICE-ONLY
            // flags the suppression gate reads — they never touch rules.
            "coachVoiceMutedToday": false,
            "coachEscapeUntil": Date(timeIntervalSince1970: 0),
            "lastCoachNudgeAt": Date(timeIntervalSince1970: 0),
            "coachMuteResetDate": Date(timeIntervalSince1970: 0),
            // Close-the-noise sweep: score tabs via the backend DeepSeek
            // endpoint (/sweep/score) by default, falling back to local Qwen
            // on any failure. Default-ON; toggle off to force local-only.
            "sweepUseCloud": true,
        ])

        // Daily reset: a coach muted yesterday speaks again today.
        let coachMuteResetDate = UserDefaults.standard.object(forKey: "coachMuteResetDate") as? Date
            ?? Date(timeIntervalSince1970: 0)
        if !Calendar.current.isDateInToday(coachMuteResetDate) {
            UserDefaults.standard.set(false, forKey: "coachVoiceMutedToday")
            UserDefaults.standard.set(Date(), forKey: "coachMuteResetDate")
        }

        // Always-Allowed store (used by close-the-noise sweep + Settings UI).
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let intentionalDir = appSupport.appendingPathComponent("Intentional").path
        try? FileManager.default.createDirectory(atPath: intentionalDir, withIntermediateDirectories: true)
        self.alwaysAllowedStore = AlwaysAllowedStore(storageDir: intentionalDir)

        // One-shot migration: per-Intention allowlists → global.
        MigrationAlwaysAllowed.runIfNeeded(
            intentionsCachePath: intentionalDir + "/intentions.json",
            store: self.alwaysAllowedStore!,
            receiptPath: intentionalDir + "/migration_always_allowed_v1.json"
        )

        // Session-stash store + 3-day auto-purge (close-the-noise sweep).
        self.sessionStashStore = SessionStashStore(storageDir: intentionalDir + "/session_stashes")
        let purgedCount = self.sessionStashStore?.purgeOlderThan(maxAgeSeconds: 3 * 24 * 3600) ?? 0
        if purgedCount > 0 { self.postLog("🧹 Purged \(purgedCount) old session stash(es)") }

        // Stash inspector window controller (opens on [View stash] toast action).
        self.stashInspectorController = StashInspectorWindowController(appDelegate: self)

        // Stage 1 of the Deep Work Protocol — forced declaration of intent
        // before the close-the-noise sweep runs at session start.
        self.stageOneIntentController = StageOneIntentWindowController(appDelegate: self)

        // Review-and-confirm modal for the close-the-noise sweep. Replaces
        // the auto-stash flow per CLAUDE.md "Hard-Won Lessons" #1: for the
        // ADHD ICP, agency > automation. AI pre-classifies; user confirms.
        self.sweepReviewController = SweepReviewWindowController(appDelegate: self)

        // DIAGNOSTIC: Log every launch attempt to persistent file
        let diagnosticLogPath = NSTemporaryDirectory() + "intentional-launches.log"
        let launchTime = Date()
        let launchLog = """
        ===== LAUNCH ATTEMPT =====
        Time: \(launchTime)
        PID: \(ProcessInfo.processInfo.processIdentifier)
        Args: \(CommandLine.arguments.joined(separator: " "))
        isatty(STDIN): \(isatty(STDIN_FILENO))
        isatty(STDOUT): \(isatty(STDOUT_FILENO))
        ========================

        """
        if let existingLog = try? String(contentsOfFile: diagnosticLogPath, encoding: .utf8) {
            try? (existingLog + launchLog).write(toFile: diagnosticLogPath, atomically: true, encoding: .utf8)
        } else {
            try? launchLog.write(toFile: diagnosticLogPath, atomically: true, encoding: .utf8)
        }

        // Multiple logging methods to ensure we see SOMETHING
        print("=== applicationDidFinishLaunching CALLED ===")
        NSLog("=== applicationDidFinishLaunching CALLED (NSLog) ===")

        let logPath = NSTemporaryDirectory() + "intentional-debug.log"
        "applicationDidFinishLaunching called at \(Date())\n".appendLine(to: logPath)

        postLog("✅ Intentional app launched")

        // One-time migration: clear legacy focus state from old controllers
        runFocusModeMigrationIfNeeded()

        // Safety net: restore color in case previous instance was killed with red shift active
        RedShiftController.forceRestoreColor()

        // Re-enable auto-launch from extensions (user manually started the app)
        // This allows extension relays to launch the app via NSWorkspace
        UserDefaults.standard.set(true, forKey: "allowAutoLaunchFromExtension")
        postLog("✅ Auto-launch from extensions enabled (app manually started)")

        // Connect to root daemon (if installed via PKG)
        daemonClient.connect()
        if daemonClient.isDaemonAvailable {
            postLog("🔒 Daemon connected — tamper-resistant mode")
        } else {
            postLog("🔒 Daemon not available — using UserDefaults fallback")
        }

        // Initialize backend client
        backendClient = BackendClient(baseURL: "https://api.intentional.social")
        postLog("🔗 Backend URL: https://api.intentional.social")

        // D-B self-heal (2026-07-02): a resurrected instance (watchdog relaunch,
        // different macOS user session) re-mints its JWT from the machine-global
        // device identity. Fire-and-forget — isLoggedIn is already offline-
        // optimistic (bound ⇒ logged in), so MainWindow's login gate doesn't
        // flash login.html while this runs.
        Task { [weak self] in
            _ = await self?.backendClient?.ensureAccessToken()
        }

        // Init step 1.5: EntitlementClient (drives subscription gating across the app).
        // Polls /me/entitlements on launch + foreground + every 60s. Cache survives
        // offline / launch-before-network-ready.
        entitlementClient = EntitlementClient(backendClient: backendClient!)
        entitlementClient.start()
        postLog("✅ EntitlementClient started")

        // Create main window (WKWebView-based: shows onboarding or dashboard)
        mainWindowController = MainWindow(appDelegate: self)
        postLog("🪟 Main window created")

        // Wire entitlement state to dashboard banner (T12).
        // Must be after mainWindowController exists so the bridge has somewhere
        // to send JS calls.
        if let mw = mainWindowController {
            lapsedBanner = LapsedSubscriberBanner(mainWindow: mw, entitlementClient: entitlementClient)
            postLog("✅ LapsedSubscriberBanner wired")
        }

        // Bring window to front
        postLog("🚨 ACTIVATE: AppDelegate.applicationDidFinishLaunching — initial launch")
        NSApp.activate(ignoringOtherApps: true)

        // Create menu bar icon
        setupMenuBar()
        setupMainMenu()
        postLog("🔝 Menu bar icon added")

        // Start permission monitoring
        permissionManager = PermissionManager(appDelegate: self)
        permissionManager?.startMonitoring()
        postLog("✅ Permission monitoring started")

        // Start sleep/wake monitoring
        sleepWakeMonitor = SleepWakeMonitor(backendClient: backendClient!, appDelegate: self)
        postLog("✅ Sleep/wake monitoring registered")

        // Start website blocker (ScreenTime + AppleEvents fallback)
        websiteBlocker = WebsiteBlocker(backendClient: backendClient!, appDelegate: self)
        // Load custom distracting sites from settings
        // Legacy distractingSites loading removed — blocking is now driven by
        // BlockingProfileManager (always-active profiles + focus session profiles).
        // WebsiteBlocker starts empty; applyAlwaysActiveProfiles() populates it below.
        websiteBlocker?.startBlocking()
        postLog("✅ Website blocking initialized (profile-driven)")

        // Start browser monitoring (all browsers)
        browserMonitor = BrowserMonitor(backendClient: backendClient!, appDelegate: self)
        browserMonitor?.websiteBlocker = websiteBlocker  // Connect them
        browserMonitor?.startMonitoring()
        postLog("✅ Multi-browser monitoring started")

        // Register device, sync state, and send startup event (in sequence)
        Task {
            await backendClient?.registerDevice()

            // Sync lock/partner state from backend (fixes stale local state)
            if let status = await backendClient?.getUnlockStatus() {
                await MainActor.run {
                    mainWindowController?.syncStateFromBackend(status)
                }
            }

            // Restore settings from backend on fresh install (no local settings file)
            await self.restoreSettingsFromBackendIfNeeded()

            await backendClient?.sendEvent(type: "app_started", details: [:])
        }

        // Partner cross-device sync — fetches /partner/status on launch +
        // didBecomeActive + every 60s. Posts .partnerSyncDidUpdate which
        // MainWindow forwards to the dashboard via WKWebView. Closes the
        // sibling-sync gap where a Mac that never set the partner locally
        // didn't learn about a partner set on the user's iPhone.
        partnerSyncService = PartnerSyncService.shared
        partnerSyncService?.configure(appDelegate: self, backendClient: backendClient!)

        // Accountability mode (A2): D8 one-shot migration + backend reconcile.
        // Deliberately waits for the FIRST live /partner/status resolution
        // (.partnerSyncDidUpdate only fires on a successful pull) so the
        // migration decides from live values, not a stale local cache. The
        // migration itself is idempotent via its receipt key, so if the app
        // quits before the first pull it simply runs on a later launch.
        // Observer registered BEFORE start() so the launch pull can't race it.
        accountabilityMigrationObserver = NotificationCenter.default.addObserver(
            forName: .partnerSyncDidUpdate,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self else { return }
            if let obs = self.accountabilityMigrationObserver {
                NotificationCenter.default.removeObserver(obs)
                self.accountabilityMigrationObserver = nil
            }
            let confirmed = (note.userInfo?["partnerConsentStatus"] as? String) == "confirmed"
            AccountabilityMode.migrateIfNeeded(
                partnerConfirmed: confirmed,
                strictOn: UserDefaults.standard.bool(forKey: "strictModeEnabled"))
            self.postLog("🔐 AccountabilityMode after D8 migration: \(AccountabilityMode.current()?.rawValue ?? "unset") (partnerConfirmed=\(confirmed))")

            // Fire-and-forget backend reconcile — remote wins when present,
            // else push local. Backend endpoints may not be deployed yet
            // (they ship separately); both calls degrade to nil/false.
            Task { [weak self] in
                if let remote = await self?.backendClient?.getAccountabilityMode(),
                   let m = AccountabilityMode(rawValue: remote) {
                    AccountabilityMode.set(m)
                    self?.postLog("🔐 AccountabilityMode reconciled from backend: \(m.rawValue)")
                } else if let local = AccountabilityMode.current() {
                    let pushed = await self?.backendClient?.putAccountabilityMode(local.rawValue) ?? false
                    self?.postLog("🔐 AccountabilityMode push local→backend (\(local.rawValue)): \(pushed ? "ok" : "unavailable — local mirror stays authoritative")")
                }
                // A4: mirror any backend-persisted strict-off countdown (it
                // survives reinstalls there), then apply it if it has landed.
                // nil is ambiguous pre-deploy (404 == none), so the local
                // mirror is kept when the backend has nothing to say.
                if let pending = await self?.backendClient?.getStrictDisable() {
                    let iso = ISO8601DateFormatter().string(from: pending)
                    UserDefaults.standard.set(iso, forKey: MainWindow.strictOffPendingKey)
                    self?.postLog("⏳ strict-off countdown mirrored from backend: \(iso)")
                }
                await MainActor.run { self?.checkStrictOffCountdownExpiry() }
            }
        }

        partnerSyncService?.start()
        postLog("👥 PartnerSyncService started")

        // Initialize strict mode based on user preference
        updateStrictMode()

        // Notify UI
        postEventNotification(type: "app_started")

        // Start native app heartbeat (Phase 2: Tamper Detection)
        // Backend uses this to detect if native app is quit while computer is awake
        startHeartbeat()

        // Initialize cross-browser time tracking (Phase 3)
        // TimeTracker aggregates time from ALL browsers into single budget
        timeTracker = TimeTracker(appDelegate: self)
        timeTracker?.backendClient = backendClient
        postLog("⏱️ TimeTracker initialized")

        // Earn Your Browse budget system: deleted in R6 (June 2026). The
        // shared daily allowance (RuleStore + /allowance/*) replaced it.

        // B3 (projects kill, June 2026): ProjectStore + IntentionMigration are
        // deleted. The May 2026 projects.json → Intentions migration is
        // receipt-complete on every install that ever held projects;
        // projects.json / projects.legacy.json stay on disk untouched.

        // Spec 1: IntentionStore (cross-device focus presets via backend)
        intentionStore = IntentionStore.shared
        Task { @MainActor in
            await intentionStore?.wire(backend: backendClient!, appDelegate: self)
            await intentionStore?.pull()

            // May 2026 prototype → production: one-shot migration —
            // copy Intention.description → intentText for goals that don't have it.
            if let store = self.intentionStore {
                await IntentTextMigration.runIfNeeded(intentionStore: store) { msg in
                    Task { @MainActor in self.postLog(msg) }
                }

                // B3: one-shot port of legacy per-project learned sites into
                // LearnedSitesStore (keyed by intentionId, mapped by name).
                // Idempotent via migration_learned_sites_v1.json.
                await LearnedSitesStore.shared.migrateFromLegacyProjectsIfNeeded(
                    intentionStore: store
                ) { msg in
                    Task { @MainActor in self.postLog(msg) }
                }
            }
        }
        intentionStore?.startSyncTimer()
        postLog("🎯 IntentionStore wired and pulling")

        // May 2026 prototype → production — MonthlyGoalStore (cross-device monthly goals)
        monthlyGoalStore = MonthlyGoalStore()
        Task {
            await monthlyGoalStore?.wire(backend: backendClient!, appDelegate: self)
            await monthlyGoalStore?.pull()
        }
        monthlyGoalStore?.startSyncTimer()
        postLog("📅 MonthlyGoalStore wired and pulling")

        // June 2026 Rules Consolidation R2 — RuleStore (unified rules +
        // allowance, backend-synced). Initialized HERE — init step 11b, alongside
        // IntentionStore/MonthlyGoalStore — because (a) its only dependency is
        // BackendClient (step 1), which already exists, and (b) the future
        // enforcement consumers (ScheduleManager step 13, FocusMonitor step 15)
        // are created below, so when R4 wires them to read rules the store is
        // already pulling. No enforcement reads it yet (that's slice R4);
        // R2 is data layer + bridge only.
        ruleStore = RuleStore.shared
        Task {
            await ruleStore?.wire(backend: backendClient!, appDelegate: self)
            await ruleStore?.pull()
            await ruleStore?.refreshAllowance()
            // R5: earns that failed to POST in a previous run replay once the
            // store is wired (server dedupes by session_id, so this is safe).
            self.retryPendingAllowanceEarns()
        }
        ruleStore?.startSyncTimer()
        postLog("📐 RuleStore wired and pulling (rules + allowance)")

        // June 2026 Hourly Commitment Loop — slice S3. Load the durable commitment
        // store SYNCHRONOUSLY here (step 11b, alongside RuleStore) so it's hydrated
        // before FocusMonitor's monitoring timer + the activity sensor. The future
        // hourly gate (S4) reads SegmentCommitmentStore.shared.current() on the tick;
        // loading first means it never sees an empty store on launch / after restart.
        // S3 is data layer ONLY — nothing reads this store yet.
        SegmentCommitmentStore.shared.loadFromDisk()
        SegmentCommitmentStore.shared.cleanupExpired()
        postLog("🕐 SegmentCommitmentStore loaded (S3 — dormant, no gate reads it yet)")

        // TimeTracker → EarnedBrowse wiring: removed in R6 (June 2026). The
        // callback's only consumer was EarnedBrowseManager (verified by grep),
        // and its feeder (recordUsageHeartbeat) has had zero callers since the
        // extension removal. ⏳ spend metering lives in FocusMonitor's
        // allowance meter (R5) instead.

        // Initialize Daily Focus Plan (V2: schedule engine + relevance scoring)
        scheduleManager = ScheduleManager(appDelegate: self)
        if let backend = backendClient {
            scheduleManager?.wire(backend: backend)  // Spec 2: backend pull on init + 60s + foreground
            postLog("📅 ScheduleManager wired to backend (pull on init + 60s)")
        }
        relevanceScorer = RelevanceScorer(appDelegate: self)
        relevanceScorer?.loadLearnedOverrides()

        // Initialize focus monitor and nudge window (V2: desktop app monitoring)
        nudgeController = NudgeWindowController(appDelegate: self)
        let focusOverlayController = FocusOverlayWindowController(appDelegate: self)
        focusMonitor = FocusMonitor(appDelegate: self)
        focusMonitor?.scheduleManager = scheduleManager
        focusMonitor?.relevanceScorer = relevanceScorer
        focusMonitor?.nudgeController = nudgeController
        focusMonitor?.overlayController = focusOverlayController
        let interventionController = InterventionOverlayController(appDelegate: self)
        focusMonitor?.interventionController = interventionController
        focusMonitor?.endRitualController = BlockEndRitualController()
        // Legacy distractingApps loading removed — app blocking is now driven by
        // BlockingProfileManager (always-active profiles + focus session profiles).
        // FocusMonitor.distractingAppBundleIds is populated by applyAlwaysActiveProfiles() below.
        let settingsURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Intentional").appendingPathComponent("onboarding_settings.json")
        if let data = try? Data(contentsOf: settingsURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let sites = json["alwaysRelevantSites"] as? [String] {
                focusMonitor?.alwaysRelevantHostnames = Set(sites.map { $0.lowercased() })
                postLog("👁️ Loaded \(sites.count) always-relevant site(s): \(sites)")
            }
            // Load AI override settings
            focusMonitor?.overridePartnerApprovalRequired = json["overridePartnerRequired"] as? Bool ?? false
            let partnerEmail = json["partnerEmail"] as? String ?? ""
            focusMonitor?.hasConfiguredPartner = !partnerEmail.isEmpty
        }
        // Step 15d: Switch intervention coordinator (context-switching overlay v1).
        let switchCoordinator = SwitchInterventionCoordinator(
            exemptBundleIds: Set(["com.arayan.intentional"])
        )
        let switchOverlayController = SwitchOverlayController()
        focusMonitor?.switchCoordinator = switchCoordinator
        focusMonitor?.switchOverlayController = switchOverlayController
        self.switchCoordinator = switchCoordinator
        self.switchOverlayController = switchOverlayController

        // Seed session state from current schedule, in case the app starts mid-block.
        if let block = scheduleManager?.currentBlock,
           block.blockType == .deepWork || block.blockType == .focusHours {
            switchCoordinator.sessionStarted(at: Date())
        }
        postLog("👁️ SwitchInterventionCoordinator + SwitchOverlayController wired to FocusMonitor")

        // Phase B: async backend fetch. Don't block startup.
        Task { [weak self] in
            await self?.enforcementReconciler?.runPhaseB()
        }

        focusMonitor?.start()
        postLog("👁️ FocusMonitor + NudgeWindowController + FocusOverlayWindow + InterventionOverlay initialized")

        // Step 15.5: FocusModeController — single source of truth for "is the app enforcing"
        // (replaces IntentionalModeController + FocusSessionManager — see plan
        // docs/superpowers/plans/2026-04-27-focus-mode-consolidation.md)
        focusModeController = FocusModeController()
        let restoredState = focusModeController?.state ?? .off
        postLog("✅ FocusModeController initialized (state=\(restoredState.rawValue))")
        focusMonitor?.focusModeController = focusModeController
        self.switchCoordinator?.focusModeController = focusModeController

        // All-day activity tracker — senses frontmost app / browser host + idle
        // every 5s, feeding the segmenter (closed segments → ledger) and the
        // live daily rollup. Foundation-only brain; this is just the AppKit glue.
        activityTracker = ActivityTracker(appDelegate: self, focusMonitor: focusMonitor)
        activityTracker?.start()
        postLog("📊 ActivityTracker initialized (5s sensing → segmenter+rollup+ledger)")

        // Focus Agent S2 — shadow-mode telemetry collector (nothing renders).
        // Samples every 60s, flushes every 180s + on boundaries. At the default
        // "descriptions" privacy tier, also emits one on-device screen
        // description per sample (ScreenCapture → OCR → Qwen), out-of-session
        // only — never contends with in-session relevance scoring.
        coachTelemetry = CoachTelemetry(
            backendClient: backendClient,
            focusModeController: focusModeController,
            focusMonitor: focusMonitor,
            relevanceScorer: relevanceScorer
        )
        coachTelemetry?.start()
        postLog("📡 CoachTelemetry started (shadow mode, descriptions tier)")

        // Focus Agent S3 — plan-prompt coach card. CoachTelemetry polls
        // GET /coach/decisions/pending every 60s and hands decisions here
        // (on the main thread). Return value = "actually presented" so the
        // poller only marks presented ids when the card rendered.
        coachTelemetry?.onCoachDecision = { [weak self] decision in
            await self?.presentCoachDecision(decision) ?? false
        }

        // R5 earn: if a session was rehydrated from disk (boot reconcile), the
        // .off→.focus transition never fires, so capture the restored period
        // here — otherwise the eventual session end would have nothing to
        // credit against the allowance.
        if restoredState == .focus, let restored = focusModeController?.currentPeriod {
            pendingAllowanceEarnPeriod = restored
        }

        // R5 spend metering: 5s tick that meters out-of-session time on ⏳
        // targets against the shared allowance. Cheap no-op when in a session
        // or when no limited rules exist. Started after focusModeController is
        // wired into FocusMonitor (the tick reads it).
        focusMonitor?.startAllowanceMeter()

        focusModeController?.onStateChanged = { [weak self] old, new, period in
            guard let self = self else { return }
            let intentionStr = period?.intention.map { " (\"\($0)\")" } ?? ""
            self.postLog("🎯 Focus Mode: \(old.rawValue) → \(new.rawValue)\(intentionStr)")

            // R5 earn: a focus session just ended (.focus → .off/.bedtime) —
            // credit its focused minutes to the shared allowance. The period
            // param is nil on deactivate (FocusModeController clears it before
            // notify), so we use the period captured at activation. Intention
            // swaps keep the same period id/startedAt (activate() preserves
            // them), so one session = one earn = one server-side dedupe key.
            // B2 (projects kill): snapshot the ended session's period BEFORE the
            // earn branch consumes it — the stop POST below derives focus_score
            // from the session window (period is nil on deactivate).
            let endedPeriod: FocusModeController.Period? =
                (old == .focus && new != .focus) ? self.pendingAllowanceEarnPeriod : nil

            if old == .focus && new != .focus, let ended = self.pendingAllowanceEarnPeriod {
                self.pendingAllowanceEarnPeriod = nil
                self.postAllowanceEarn(for: ended)
            }
            if new == .focus, let period {
                self.pendingAllowanceEarnPeriod = period
            }

            // Focus Agent S2 — boundary telemetry (shadow mode; nothing renders).
            // session_end uses the snapshot taken above: the period param is nil
            // on deactivate (FocusModeController clears it before notify).
            if new == .focus && old == .off {
                self.coachTelemetry?.recordBoundary(kind: "session_start",
                    payload: ["goal": period?.intention ?? ""])
            } else if new == .off && old == .focus {
                self.coachTelemetry?.recordBoundary(kind: "session_end",
                    payload: ["goal": endedPeriod?.intention ?? ""])
            }

            // Backend sync — single source of truth. Previously the post was
            // wired only in handleFocusModeToggle + scheduleManager.onBlockChanged,
            // so other activation paths (startFocusSession via Cmd+Shift+P, the
            // focus picker overlay, endFocusSession) updated local state without
            // posting. The next FocusStatePoller tick (2s) would then see no
            // active session on backend and force-deactivate locally — the
            // "focus mode turns off on its own" symptom. Centralizing here
            // covers every activation path.
            //
            // Filter by originator: only post when this Mac IS the originator
            // (.manual, .schedule). Cross-device receivers (.puck, .crossDevice)
            // mean the originating device already posted; re-posting is wasted
            // network traffic. Backend stop is idempotent so .off fall-through
            // is safe even when source isn't carried (period nil on deactivate).
            if old != new {
                let isLocallyOriginated: Bool = {
                    if let src = period?.source {
                        switch src {
                        case .manual, .schedule: return true
                        case .puck, .crossDevice, .bedtimeSchedule: return false
                        }
                    }
                    return true  // .off transition (period nil) — idempotent backend
                }()
                if isLocallyOriginated {
                    if new == .focus {
                        self.postFocusToggleToBackend(action: "start", intentionId: period?.intentionId)
                    } else if new == .off && old == .focus {
                        // B2: derive the session's focus score from the relevance
                        // log (relevant vs not-relevant assessments inside the
                        // session window; events + neutral entries excluded — see
                        // SessionFocusScore.swift). The log read is bounded but
                        // touches disk, so compute off the main thread, then post.
                        let sessionStart = endedPeriod?.startedAt
                        Task.detached(priority: .utility) { [weak self] in
                            let score = sessionStart.flatMap {
                                SessionFocusScore.compute(sessionStart: $0)
                            }
                            await MainActor.run {
                                if let score = score {
                                    self?.postLog("🎯 Session focus_score derived: \(String(format: "%.3f", score)) (window start \(sessionStart.map { ISO8601DateFormatter().string(from: $0) } ?? "-"))")
                                } else {
                                    self?.postLog("🎯 Session focus_score: nil (under \(SessionFocusScore.minimumSamples) qualifying assessments in window — sending stop without score)")
                                }
                                self?.postFocusToggleToBackend(action: "stop", focusScore: score)
                            }
                        }
                    }
                }
            }

            self.relevanceScorer?.clearCache()

            // Before the fanout: if transitioning to .focus and no schedule
            // block backs the activation (cross-device, puck, or manual
            // FOCUS_MODE_TOGGLE), inject a synthetic block so the AI scoring +
            // enforcement paths (which all `guard let block = manager.currentBlock`)
            // have context to work with. MUST run before the focusMonitor
            // fanout below so it sees the injected block on this very first
            // transition. Schedule-driven activations already have
            // currentBlock set; this is a no-op for them.
            if new == .focus && old != .focus && self.scheduleManager?.currentBlock == nil {
                self.injectSyntheticBlockForCurrentPeriod()
            }

            // Zombie-pill fix (2026-06-12): on .off, clear the injected
            // synthetic block BEFORE the focusMonitor fanout below. The old
            // order cleared it at the bottom of this closure — so
            // showTimerForCurrentBlock still saw a currentBlock (the
            // synthetic) with currentPeriod already nil and re-showed a timer
            // pill for a dead session ("🚨 ACTIVATE: showFocusPill(timer)"
            // right after a clean idle end), and nothing ever rescued it.
            // No-op when nothing was injected.
            if new == .off {
                self.scheduleManager?.clearInjectedFocusSessionBlock()
            }

            // (R6: the earnedBrowseManager.onBlockChanged ordering invariant
            // is gone with the engine — focusMonitor is the only consumer now.)
            self.focusMonitor?.onBlockChanged()
            self.mainWindowController?.pushScheduleUpdate()

            // FIX A — a session with NO declared intention must NOT inherit the
            // default distracting-apps/sites blocklist. "No intention" iff the
            // period has neither a bound goal id NOR freeform objective text
            // (post-FIX-C, a "No goal" commit with typed text sets
            // period.intention = text, so that IS an intention → normal
            // enforcement; the true no-intention case is No-goal + blank text).
            // Explicit user 🚫/⏳ rules are unaffected: EnforcementResolver
            // evaluates rule layers BEFORE the default layer, and WebsiteBlocker
            // unions rule domains independently — emptying the two lists below
            // only zeroes the DEFAULT layer, not the user's own rules.
            let hasIntention = (period?.intentionId != nil) || !((period?.intention ?? "").isEmpty)
            if new == .focus {
                if old != .focus {
                    // Fresh entry into a session. With an intention, propagate the
                    // user's default profile here (cross-device/schedule/toggle paths
                    // skip startFocusSession's picker; the picker path runs AFTER
                    // this and overrides with explicit profileIds). With NO intention,
                    // empty the default layer at source — DO NOT call
                    // applyDefaultBlockingProfile(): its applyAlwaysActiveProfiles()
                    // fallback (taken whenever there's no enabled default profile —
                    // which is always, post-R6 the profile stores are empty) would
                    // repopulate the very lists we mean to clear.
                    if hasIntention {
                        self.applyDefaultBlockingProfile()
                    } else {
                        self.websiteBlocker?.updateDistractingSites([])
                        self.focusMonitor?.distractingAppBundleIds = []
                    }
                } else if !hasIntention {
                    // Swap-in-place edge: activate() can fire onStateChanged with
                    // old == new == .focus when the intention CHANGES while a session
                    // is live (Schedule swap, Cmd+Shift+P, commit-hour swap). On a
                    // swap INTO a goal-less state the old != .focus branch never runs,
                    // so the PRIOR goal's default list would persist as stale
                    // enforcement. Re-clear the default layer here so a goal-less swap
                    // doesn't keep policing against the previous goal's blocklist.
                    self.websiteBlocker?.updateDistractingSites([])
                    self.focusMonitor?.distractingAppBundleIds = []
                }
                // (Swap INTO a goal-ful state re-applies per-goal lists via
                // refreshIntentionEnforcement below; the default layer for that
                // case is intentionally left as-is — the populate branch is a
                // fresh-entry concern and the picker/per-goal path owns the rest.)
            }

            if new == .focus {
                if let goalId = period?.intentionId {
                    // Per-goal block/allow lists + stacks on the default profile
                    // above. THE single enforcement path for every activation
                    // source (manual, schedule, poller/WS) post projects-kill.
                    Task { await self.refreshIntentionEnforcement(for: goalId) }
                } else {
                    // Goal-less session (e.g. dashboard toggle without a goal, or
                    // a block with no bound Intention): drop any previous goal's
                    // overlay so it doesn't leak across sessions. Pre-B3 this
                    // clearing lived in clearActiveProjectSession on block change.
                    self.focusMonitor?.projectEnforcement = nil
                    self.websiteBlocker?.setSessionAllowedDomains([])
                }
            }

            if new == .focus {
                // Close-the-noise sweep: fires whenever a focus session starts —
                // entering focus from .off OR switching intention while already in
                // focus (Schedule swap, Cmd+Shift+P switch, etc.). FocusModeController
                // only notifies on .focus → .focus when intention/intentionId actually
                // changed, so this branch is naturally guarded against same-session
                // noise. Each intention swap is a NEW session and deserves a fresh
                // sweep (the spec describes Stage 2 as "before the session timer
                // starts" — every session, not just the day's first).
                //
                // Fire-and-forget Task; sweep does its own logging + toast.
                let sweepSessionId = period?.id.uuidString ?? UUID().uuidString
                let voiceIntent = period?.intention ?? ""
                let intentionId = period?.intentionId
                Task { @MainActor in
                    await self.runCloseTheNoiseSweep(sessionId: sweepSessionId,
                                                    voiceIntent: voiceIntent,
                                                    intentionId: intentionId)
                }
            }
            if new == .off {
                self.switchCoordinator?.reset()
                self.applyAlwaysActiveProfiles()
                // Bug #8: a session ended (any path) — cancel any pending
                // scheduled-block-end timers so a stale one can't fire later.
                self.scheduledBlockEndTimers.values.forEach { $0.invalidate() }
                self.scheduledBlockEndTimers.removeAll()
                self.committedSessionWarningTimers.values.forEach { $0.invalidate() }
                self.committedSessionWarningTimers.removeAll()
                self.committedSessionExpiryTimers.values.forEach { $0.invalidate() }
                self.committedSessionExpiryTimers.removeAll()
                // Session over — drop per-goal enforcement so free time isn't
                // policed by the last goal's lists.
                self.focusMonitor?.projectEnforcement = nil
                // R4(a): and drop the goal's allow list from the tab sweep so
                // standalone block rules aren't weakened outside the session.
                self.websiteBlocker?.setSessionAllowedDomains([])
                // (The injected synthetic block is cleared at the TOP of this
                // closure — before the focusMonitor fanout — see the
                // zombie-pill fix comment above.)
                // Dismiss the pill if it's stuck in `.blockComplete` — this is
                // the "session ended but celebration was skipped" state (happens
                // when prevStats.totalTicks == 0, i.e. user was distracted the
                // whole block). Without this, the pill sits showing "Block
                // complete" indefinitely, making users think a session is still
                // active when it isn't. Celebration mode self-dismisses via its
                // own carousel, so we leave that alone.
                if self.focusMonitor?.deepWorkTimerController?.viewModel?.mode == .blockComplete {
                    self.focusMonitor?.deepWorkTimerController?.dismiss()
                }
            }
            self.mainWindowController?.pushFocusModeUpdate(state: new)
        }

        // Bedtime Enforcer
        bedtimeEnforcer = BedtimeEnforcer(appDelegate: self)
        sleepWakeMonitor?.onWake = { [weak self] in
            self?.bedtimeEnforcer?.onMacWoke()
            // Task 8 (idle/away clean end): a floored session that slept ≥5 min
            // ends at sleep time with credit kept + a warm re-entry offer.
            self?.focusMonitor?.handleSystemWake(
                sleptAt: self?.sleepWakeMonitor?.lastWillSleepAt)
        }
        // Drive the pill widget from bedtime state transitions.
        // - .windDown(phase) → bedtimeWindDown pill (allowMinimize only at T-30)
        // - .locked          → bedtimeLocked pill with Ask Partner button
        // - .inactive / .released → dismiss bedtime pill (other pill modes
        //   such as deep-work timer are owned by FocusMonitor and unaffected)
        bedtimeEnforcer?.onStateChanged = { [weak self] oldState, newState in
            self?.handleBedtimeStateChange(from: oldState, to: newState)
        }
        bedtimeEnforcer?.start()
        // BedtimeLockLoop reads state from the enforcer on every tick to
        // self-cancel when bedtime ends (R10 mitigation). Bind once here
        // so the loop knows which enforcer to consult.
        if let enforcer = bedtimeEnforcer {
            DispatchQueue.main.async {
                BedtimeLockLoop.shared.bind(to: enforcer)
            }
        }
        postLog("🌙 BedtimeEnforcer initialized and started")

        // Cross-device bedtime config sync. Pulls /bedtime/config on launch +
        // didBecomeActive + every 60s. Pushes user edits to backend (via
        // MainWindow's saveSettings handler) so a change on Mac is mirrored
        // on iPhone within ~60s, and vice versa. Migrates the legacy local
        // bedtime_settings.json to the backend on first run.
        if let enforcer = bedtimeEnforcer, let backend = backendClient {
            bedtimeConfigSync = BedtimeConfigSync(
                appDelegate: self, enforcer: enforcer, backendClient: backend
            )
            bedtimeConfigSync?.start()
            postLog("🌙 BedtimeConfigSync started")
        }

        // Blocking Profiles & Focus Sessions
        blockingProfileManager = BlockingProfileManager()

        // Apply always-active profiles on startup
        applyAlwaysActiveProfiles()

        // If FocusModeController restored .focus from disk (Mac was killed
        // mid-session — force quit, crash, OS restart), re-engage enforcement
        // now that BlockingProfileManager + FocusMonitor are ready. Without
        // this, the controller's in-memory state is correct but no blocklist
        // is applied until the next state transition. Poller will reconcile
        // within 2s if disk and backend disagree (backend wins).
        if focusModeController?.state == .focus {
            postLog("🎯 Restored .focus from disk — re-engaging enforcement")
            applyDefaultBlockingProfile()
            // Re-engage per-goal lists too — this path bypasses the onStateChanged
            // fanout, so without this a mid-session restart silently drops the
            // Weekly Goal's own block/allow enforcement.
            if let goalId = focusModeController?.currentPeriod?.intentionId {
                Task { await self.refreshIntentionEnforcement(for: goalId) }
            }
            // Restart survival (Daily Focus C1): a floored manual session has
            // no schedule block after a restart — re-inject the synthetic block
            // so enforcement + the pill re-engage. Must run BEFORE the
            // onBlockChanged below so it sees the block.
            if focusModeController?.currentPeriod?.floorMinutes != nil,
               scheduleManager?.currentBlock == nil {
                injectSyntheticBlockForCurrentPeriod()
            }
            // Restart survival for a committed hour (MVP Hourly Commitment Loop,
            // D12 "sticky: survives relaunch"): a committed session has a concrete
            // `scheduledEndAt` and NO floor, so the floored branch above skips it.
            // Without this it would have no synthetic block, no pill, and no
            // warning/expiry timers — orphaned until manual end or the 12h backend
            // TTL. Re-inject the synthetic block (enforcement plumbing) AND re-arm
            // the warning/expiry timers against scheduledEndAt. armSessionExpiryTimers
            // ends the session immediately when endAt has already passed, so a
            // restart AFTER the end cleanly ends + fires the wall. Gated on `.manual`
            // + scheduledEndAt to mirror the live committed-hour path exactly.
            if let period = focusModeController?.currentPeriod,
               period.source == .manual,
               let scheduledEndAt = period.scheduledEndAt {
                if scheduleManager?.currentBlock == nil {
                    injectSyntheticBlockForCurrentPeriod()
                }
                armSessionExpiryTimers(periodId: period.id, endAt: scheduledEndAt)
            }
            focusMonitor?.onBlockChanged()
        }

        // Mock Puck trigger: Cmd+Shift+P global hotkey
        puckHotkeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.modifierFlags.contains([.command, .shift]) && event.keyCode == 35 {
                DispatchQueue.main.async { self?.togglePuckFocus() }
            }
        }
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.modifierFlags.contains([.command, .shift]) && event.keyCode == 35 {
                DispatchQueue.main.async { self?.togglePuckFocus() }
                return nil
            }
            return event
        }
        postLog("🎯 BlockingProfileManager initialized")

        // BlockRuleEnforcer (Opal-style Blocks): every 30s, evaluates each
        // BlockingProfile for `enabled && isCurrentlyActive`, then unions
        // their blockedDomains + blockedAppBundleIds and pushes the union into
        // WebsiteBlocker + FocusMonitor. Engages enforcement OUTSIDE of a focus
        // session and composes with session enforcement via union (both apply).
        if let bpm = blockingProfileManager {
            BlockRuleEnforcer.shared.wire(
                profileManager: bpm,
                websiteBlocker: websiteBlocker,
                focusMonitor: focusMonitor
            )
            BlockRuleEnforcer.shared.start()
            postLog("🛡 BlockRuleEnforcer started")
        }

        // WebSocket focus signal client (receives start/stop from Puck via backend)
        focusWebSocketClient = FocusWebSocketClient()
        focusWebSocketClient?.onFocusSignal = { [weak self] action, sessionId, triggeredBy in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if action == "start" {
                    self.postLog("🔌 Focus signal: START (session: \(sessionId), triggeredBy: \(triggeredBy))")
                    // Puck-triggered focus starts ARE now honored: tapping the puck
                    // on iPhone engages enforcement on the Mac (phone→Mac tie-in).
                    // Mac runs its OWN scheduled blocks locally (correct local time).
                    // The backend schedule cron fires them in UTC (hours early) and
                    // they'd otherwise wrap into a synthetic "ends 23:59" phantom.
                    // Mirror the FocusStatePoller ignore. (Backend cron tz bug still
                    // needs its own fix for iOS — see time_block_scheduler.py.)
                    if triggeredBy == "schedule" {
                        self.postLog("🔌 Focus signal: ignoring schedule-triggered start (Mac runs its own local schedule)")
                        return
                    }
                    self.focusWebSocketClient?.startHeartbeat(sessionId: sessionId)
                    // Cross-device start: the user is on the originating device
                    // (iPhone), not at the Mac. Auto-engage so enforcement
                    // fires immediately — don't wait for a click on the local
                    // intention picker. If a stale picker is already on screen
                    // from a prior signal or local Cmd+Shift+P, dismiss it first
                    // so it doesn't compete with the auto-started session.
                    self.dismissFocusStartOverlay()

                    let intention = "Focus session"
                    self.focusModeController?.activate(intention: intention, source: .crossDevice)
                } else if action == "stop" {
                    self.postLog("🔌 Focus signal: STOP (session: \(sessionId))")
                    self.focusWebSocketClient?.stopHeartbeat()
                    self.focusModeController?.deactivate(source: .crossDevice)
                }
            }
        }
        focusWebSocketClient?.onConnectionStateChanged = { [weak self] connected in
            self?.postLog("🔌 WebSocket \(connected ? "connected" : "disconnected")")
            if connected {
                self?.checkForActiveFocusSession()
            }
        }
        // When backend rejects WS auth (expired JWT), refresh the token and
        // reconnect. Without this, the WS retries forever with the same
        // expired token and cross-device focus signals stop arriving until
        // the user manually re-signs in.
        focusWebSocketClient?.onAuthExpired = { [weak self] in
            guard let self = self else { return }
            self.postLog("🔌 WebSocket auth expired — refreshing token")
            Task { [weak self] in
                guard let self = self else { return }
                let refreshed = await self.backendClient?.authRefresh() ?? false
                await MainActor.run { [weak self] in
                    guard let self = self else { return }
                    if refreshed, let newToken = self.backendClient?.getAccessToken() {
                        self.postLog("🔌 Token refreshed — reconnecting WebSocket")
                        self.focusWebSocketClient?.reconnect(token: newToken)
                        IntentionalDeviceRegistration.shared.registerIfNeeded(token: newToken, log: { msg in self.postLog(msg) })
                    } else {
                        self.postLog("🔌 Token refresh failed — user must sign in again")
                    }
                }
            }
        }

        // Connect WebSocket + register device. Extracted so MainWindow's
        // AUTH_COMPLETE handler can call it after a mid-session sign-in
        // (cold launches with no token would otherwise leave the WS
        // permanently disconnected even after the user signs in via login.html).
        connectFocusWebSocketIfNeeded()

        // Start the focus-state debug dump timer. Writes JSON every 5s to
        // /tmp/.../intentional-focus-state.json so scripts/focus-debug.py
        // can show GROUND-TRUTH Mac state instead of log-scraped guesses.
        startFocusDebugStateTimer()

        // Polling fallback for cross-device focus signal. Runs in parallel with
        // the WebSocket — whichever path detects the transition first wins.
        // activate / deactivate on FocusModeController are idempotent. Polling
        // is more robust against the WS reconnect-after-offline failure mode.
        if let controller = focusModeController {
            focusStatePoller = FocusStatePoller(
                appDelegate: self,
                focusModeController: controller
            )
            focusStatePoller?.start()

            // Wire poller's known-active state into the controller's deactivation
            // gate. ScheduleManager.onBlockChanged fires .schedule-sourced
            // deactivations on every 60s pull, but Spec 1 sessions don't live
            // in /time_blocks — only in /focus/active. So a 0-blocks pull
            // shouldn't kill an active session. The closure stays loosely
            // coupled (no direct ref) so either side can be replaced.
            controller.isBackendSessionActive = { [weak self] in
                self?.focusStatePoller?.lastKnownActive ?? false
            }
        }

        // Wire schedule block changes: the schedule is a trigger source for
        // FocusModeController. All enforcement fanout (cache clear, focusMonitor
        // re-eval, broadcasts, dashboard push) lives in focusModeController.onStateChanged.
        // This closure only:
        //   (a) routes the new TimeState into FocusModeController, and
        //   (b) handles domain logic (project sessions, celebration) that is NOT fanout.
        scheduleManager?.onBlockChanged = { [weak self] block, state in
            guard let self = self else { return }
            self.postLog("📋 Block changed → \(state.rawValue)" + (block != nil ? " (\(block!.title))" : ""))

            // (R6: the celebration-on-block-change path is retired with
            // EarnedBrowseManager. Its per-block stats had been all-zeros since
            // the engine's feature flag went false, so `prevStats.totalTicks
            // > 0` never held and showCelebration never fired from here —
            // removing the capture preserves runtime behavior exactly.)

            // Route into FocusModeController. Fanout (clearCache, focusMonitor,
            // broadcasts) runs via focusModeController.onStateChanged.
            switch state {
            case .focus:
                // Coach-Period-Plan (Slice C): instead of hard auto-starting
                // every locally-scheduled work block, route through
                // BlockStartPolicy. Gentle policy: auto-start only if the user
                // is already active at the computer; otherwise show the
                // ask-to-start prompt (Start / Snooze 15 / Skip). Bedtime
                // (.bedtime case below) and cross-device activations (which
                // reach FocusModeController via FocusStatePoller, not this
                // schedule callback) are unaffected.
                self.handleScheduledFocusBlockStart(block: block)
            case .bedtime:
                self.focusModeController?.activateBedtime(source: .bedtimeSchedule)
                // Bedtime is phone-and-Mac local for now — separate backend
                // surface will be added by the bedtime cross-device feature
                // (docs/superpowers/plans/2026-04-27-bedtime-cross-device.md).
                // Don't reuse /focus/toggle for bedtime; semantically different.
            case .off:
                // Manual sessions outlive schedule churn (2026-06-12): a
                // backend /time_blocks pull returning 0 blocks — or a stale
                // block expiring — says NOTHING about a manual-source session
                // (it lives in /focus/active, not /time_blocks). The old
                // unconditional deactivate killed restored floored sessions
                // ~13s after boot when the schedule pull came back empty.
                // (FocusModeController has its own .schedule-refusal guard,
                // but it depends on the poller's lastKnownActive which is
                // false/unknown right after boot — guard here too.)
                if self.focusModeController?.state == .focus,
                   self.focusModeController?.currentPeriod?.source == .manual {
                    self.postLog("📋 Schedule → off ignored — manual session active (outlives schedule churn)")
                    // The session may have just lost its backing block (stale
                    // real block expired). Re-inject the synthetic block so
                    // enforcement + the pill keep their context. No-op when a
                    // block is still current.
                    if self.scheduleManager?.currentBlock == nil {
                        self.injectSyntheticBlockForCurrentPeriod()
                    }
                } else {
                    self.focusModeController?.deactivate(source: .schedule)
                }
            }
            // Backend post happens inside focusModeController.onStateChanged
            // — keyed off the period's source so .schedule transitions sync
            // and .crossDevice receivers don't echo-post.

            // If celebration was skipped but pill was in blockComplete, resume deferred start
            self.focusMonitor?.resumeIfPendingBlockStart()

            // B3 (projects kill): local SessionEntry bookkeeping is gone — the
            // backend's focus_sessions table is the permanent session record
            // (focus_score included, posted by the stop branch of the
            // focusModeController fanout). Per-goal enforcement clearing on
            // block change also lives in that fanout now.
        }

        // ScheduleManager.init() already called recalculateState(), but the callback
        // wasn't wired yet. Sync focusMonitor now so the floating timer shows
        // immediately when the app starts during a work block.
        if scheduleManager?.currentBlock != nil {
            focusMonitor?.onBlockChanged()
        }

        // Spec 3 (May 2026): rebind any block.profileIds → block.intentionId.
        // Idempotent + resumable; receipt at migration_profiles_to_intentions_v1.json.
        // Runs after scheduleManager + intentionStore + blockingProfileManager + backendClient
        // are all wired. Fire-and-forget on a Task so app launch isn't blocked.
        Task { [weak self] in
            guard let self = self,
                  let scheduleManager = self.scheduleManager,
                  let bpm = self.blockingProfileManager,
                  let store = self.intentionStore,
                  let backend = self.backendClient else { return }
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            let dir = support.appendingPathComponent("Intentional", isDirectory: true)
            let mig = await BlockingProfilesToIntentionsMigration(
                scheduleManager: scheduleManager,
                blockingProfileManager: bpm,
                intentionStore: store,
                backend: backend,
                settingsDir: dir
            )
            await mig.run(log: { msg in
                Task { @MainActor in self.postLog(msg) }
            })
        }

        // R6 (June 2026): one-shot migration of the legacy list systems into
        // unified rules — BlockingProfile block rules → 🚫, AlwaysAllowedStore
        // → ✅, backend always_blocked/distractions rows → 🚫. Idempotent +
        // resumable via migration_rules_v1.json; backs the originals up
        // before any mutation; renames them to *.legacy.json only after every
        // create landed. Runs after blockingProfileManager + ruleStore exist.
        // Env INTENTIONAL_RULES_MIGRATION_DRY_RUN=1 → plan + log only.
        Task { @MainActor [weak self] in
            guard let self = self,
                  let ruleStore = self.ruleStore,
                  let backend = self.backendClient else { return }
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            let dir = support.appendingPathComponent("Intentional", isDirectory: true)
            let rulesMig = RulesMigration(
                settingsDir: dir,
                ruleStore: ruleStore,
                backend: backend,
                blockingProfileManager: self.blockingProfileManager,
                alwaysAllowedStore: self.alwaysAllowedStore,
                appDelegate: self
            )
            let dryRun = ProcessInfo.processInfo.environment["INTENTIONAL_RULES_MIGRATION_DRY_RUN"] == "1"
            await rulesMig.run(dryRun: dryRun, log: { msg in
                Task { @MainActor in self.postLog(msg) }
            })
        }

        // FIX D (June 2026): seed the developer-tool safety set as ✅ rules so
        // terminals / IDEs / password managers stay never-blocked once the
        // hardcoded FocusMonitor.alwaysAllowedBundleIds floor is deleted. Runs
        // unconditionally on FIRST launch (receipt-gated inside run()) so fresh
        // accounts get the safety set too. Idempotent + 409-duplicate-safe.
        Task { @MainActor [weak self] in
            guard let self = self, let ruleStore = self.ruleStore else { return }
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            let dir = support.appendingPathComponent("Intentional", isDirectory: true)
            let safetyMig = SafetySetMigration(settingsDir: dir, ruleStore: ruleStore)
            await safetyMig.run(log: { msg in
                Task { @MainActor in self.postLog(msg) }
            })
        }

        // Initial sync: if a block is already active when the app starts, activate
        // Focus Mode immediately. (Catches app-started-during-block.) FocusModeController
        // fanout will then trigger downstream re-eval.
        if let currentBlock = scheduleManager?.currentBlock {
            let timeState = scheduleManager?.currentTimeState ?? .off
            switch timeState {
            case .focus:
                focusModeController?.activate(intention: currentBlock.title,
                                              intentionId: currentBlock.intentionId,
                                              source: .schedule)
            case .bedtime:
                focusModeController?.activateBedtime(source: .bedtimeSchedule)
            case .off:
                break  // already off
            }
        }

        // Step 15b: Enforcement Reconciler — runs BEFORE ContentSafetyMonitor
        // so CS reads a verified state.
        tamperOverlayController = TamperOverlayController()
        let enforcementDaemonClient = EnforcementDaemonClient(daemonClient: daemonClient)
        enforcementReconciler = EnforcementReconciler(
            appDelegate: self,
            backendClient: backendClient!,
            daemonClient: enforcementDaemonClient
        )

        // Phase A is async but fast (local XPC). Block startup briefly with a hard cap.
        let enforcementSema = DispatchSemaphore(value: 0)
        Task {
            await enforcementReconciler?.runBlockingPhaseA()
            enforcementSema.signal()
        }
        _ = enforcementSema.wait(timeout: .now() + 1.0)  // hard cap at 1s; if daemon hangs, proceed
        postLog("🛡️ Enforcement: Phase A complete")

        // Push daemon-available flag to dashboard for the degraded-mode banner.
        let daemonAvailable = enforcementDaemonClient.daemonAvailable
        DispatchQueue.main.async { [weak self] in
            let js = "window._daemonAvailable && window._daemonAvailable(\(daemonAvailable ? "true" : "false"))"
            self?.mainWindowController?.callJS(js)
        }

        // Observe post-unlock refresh notifications from MainWindow
        NotificationCenter.default.addObserver(
            forName: Notification.Name("enforcementShouldRefresh"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { await self?.enforcementReconciler?.refresh() }
        }

        // Content Safety Monitor — on-device screen monitoring for explicit content
        contentSafetyMonitor = ContentSafetyMonitor(appDelegate: self)

        // Tamper-detection: compare onboarding_settings.json against the signed
        // cs-state.json before loading the enabled flag. Detects users who edit
        // the JSON between sessions to disable Content Safety silently. See
        // docs/CONTENT_SAFETY_MONITOR.md → "Startup divergence check".
        let csDeviceId = UserDefaults.standard.string(forKey: "deviceId") ?? ""
        let csCheck = ContentSafetyStateGuard.performStartupDivergenceCheck(deviceId: csDeviceId)
        postLog(csCheck.logMessage)
        if let reason = csCheck.tamperReason {
            Task { [weak self] in
                await self?.backendClient?.reportContentSafetyTamper(
                    eventType: reason,
                    detail: csCheck.didForceEnable ? "force_enabled" : "logged_only"
                )
            }
        }
        // Apply the corrected effective state. After performStartupDivergenceCheck
        // any necessary force-enable has already been written back to onboarding_settings.json.
        if csCheck.effectiveEnabled {
            contentSafetyMonitor?.onSettingsChanged(enabled: true)
        }
        postLog("🛡️ ContentSafetyMonitor initialized")

        postLog("✅ All monitors initialized")
    }

    // MARK: - Native App Heartbeat (Tamper Detection)

    private func startHeartbeat() {
        // Send first heartbeat immediately
        sendHeartbeat()

        // Schedule recurring heartbeats every 2 minutes
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: heartbeatInterval, repeats: true) { [weak self] _ in
            self?.sendHeartbeat()
            // A4: apply the solo strict-off countdown if it landed while
            // the app was running (launch + foreground cover the rest).
            self?.checkStrictOffCountdownExpiry()
            Task { [weak self] in
                await self?.enforcementReconciler?.refreshIfDue()
            }
        }
        // A4: also re-check on foreground — a countdown that landed while the
        // Mac slept applies the moment the user comes back.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            self?.checkStrictOffCountdownExpiry()
        }
        postLog("💓 Heartbeat timer started (every \(Int(heartbeatInterval))s)")
    }

    /// A4: applies a landed solo strict-off countdown. Runs on launch (after
    /// the accountability backend reconcile), on app foreground, and on every
    /// heartbeat tick. When `strictOffPendingAt` has passed, this runs the
    /// SAME verified-disable path the partner-code flow uses
    /// (`MainWindow.applyStrictModeState(false)` — UserDefaults + settings
    /// JSON + daemon sync via `updateStrictMode()`); there is deliberately no
    /// second way to clear the daemon flag.
    func checkStrictOffCountdownExpiry() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { self.checkStrictOffCountdownExpiry() }
            return
        }
        guard let iso = UserDefaults.standard.string(forKey: MainWindow.strictOffPendingKey) else { return }
        guard let date = ISO8601Tolerant.parse(iso) else {
            // Unparseable mirror — clear it (fail-safe: strict stays ON).
            UserDefaults.standard.removeObject(forKey: MainWindow.strictOffPendingKey)
            return
        }
        guard AccountabilityMode.current() == .solo else {
            // The countdown is a solo-only concept; a mode switch retires it.
            UserDefaults.standard.removeObject(forKey: MainWindow.strictOffPendingKey)
            mainWindowController?.pushAccountabilityModeState()
            return
        }
        guard date <= Date() else { return }

        UserDefaults.standard.removeObject(forKey: MainWindow.strictOffPendingKey)
        postLog("⏳ Solo strict-off countdown landed (\(iso)) — disabling Strict Mode via the verified path")
        mainWindowController?.applyStrictModeState(false)
        // Consume the backend row so a later reconcile doesn't re-mirror it.
        Task { await backendClient?.cancelStrictDisable() }
        mainWindowController?.pushAccountabilityModeState()
    }

    private func stopHeartbeat() {
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        postLog("💔 Heartbeat timer stopped")
    }

    private func sendHeartbeat() {
        // Also ping the daemon so it knows the app is alive
        daemonClient.sendHeartbeat()

        let uptime = Date().timeIntervalSince(appStartTime)

        // Collect running browsers for additional context
        var runningBrowsers: [String] = []
        if let browsers = browserMonitor?.getAllBrowsers() {
            let runningApps = NSWorkspace.shared.runningApplications
            for (bundleId, info) in browsers {
                if runningApps.contains(where: { $0.bundleIdentifier == bundleId }) {
                    runningBrowsers.append(info.name)
                }
            }
        }

        Task {
            await backendClient?.sendEvent(type: "native_app_heartbeat", details: [
                "version": "1.0",
                "uptime_seconds": Int(uptime),
                "running_browsers": runningBrowsers,
                "browser_count": runningBrowsers.count
            ])
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        postLog("⚠️ App terminating")

        // User quit the primary app — disable auto-launch from extensions.
        // With the relay architecture, the primary is always manually launched,
        // so this always runs when the user quits.
        UserDefaults.standard.set(false, forKey: "allowAutoLaunchFromExtension")
        postLog("🚫 Auto-launch from extensions disabled (app was quit by user)")

        // Stop timers
        stopHeartbeat()

        // Disconnect WebSocket
        focusWebSocketClient?.disconnect()
        focusStatePoller?.stop()

        // Persist a signed snapshot of the current Content Safety enabled state.
        // Read fresh from the on-disk settings so we always re-baseline against
        // what the rest of the app considers truth at shutdown time.
        let csShutdownDeviceId = UserDefaults.standard.string(forKey: "deviceId") ?? ""
        let csShutdownEnabled = ContentSafetyStateGuard.readOnboardingEnabled() ?? (contentSafetyMonitor?.isEnabled ?? false)
        ContentSafetyStateGuard.write(enabled: csShutdownEnabled, deviceId: csShutdownDeviceId)
        postLog("🛡️ CS state guard: snapshot written on shutdown (enabled=\(csShutdownEnabled))")

        // Stop content safety monitor
        contentSafetyMonitor?.stop()

        // Stop focus monitor
        focusMonitor?.stop()

        // Flush the activity tracker's open segment to the ledger
        activityTracker?.stop()

        // Force sync time tracking data
        timeTracker?.forceSync()

        // Send shutdown event before quitting (synchronously to ensure it's sent)
        let semaphore = DispatchSemaphore(value: 0)
        Task {
            await backendClient?.sendEvent(type: "app_quit", details: [
                "uptime_seconds": Int(Date().timeIntervalSince(appStartTime)),
                "quit_type": "normal"  // Distinguishes from crash/force-quit
            ])
            semaphore.signal()
        }
        // Wait up to 2 seconds for the event to send
        _ = semaphore.wait(timeout: .now() + 2.0)
    }

    // MARK: - Menu Bar Setup

    func setupMenuBar() {
        statusBarItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

        if let button = statusBarItem?.button {
            // Use SF Symbol
            if #available(macOS 11.0, *) {
                button.image = NSImage(systemSymbolName: "eye.circle.fill", accessibilityDescription: "Intentional")
            } else {
                button.title = "👁️"
            }
        }

        // Create menu
        let menu = NSMenu()

        // Status item
        let statusItem = NSMenuItem(title: "Status: Active ✓", action: nil, keyEquivalent: "")
        statusItem.isEnabled = false
        menu.addItem(statusItem)

        menu.addItem(NSMenuItem.separator())

        // Show window
        menu.addItem(NSMenuItem(title: "Show Window", action: #selector(showMainWindow), keyEquivalent: "w"))

        // Dashboard
        menu.addItem(NSMenuItem(title: "Open Dashboard", action: #selector(openDashboard), keyEquivalent: "d"))

        menu.addItem(NSMenuItem.separator())

        // Focus Session Toggle
        menu.addItem(NSMenuItem(title: "Toggle Focus (\u{2318}\u{21E7}P)", action: #selector(menuToggleFocus), keyEquivalent: ""))

        #if DEBUG
        menu.addItem(NSMenuItem.separator())
        // Manual sweep trigger — bypasses FocusModeController state gate so we
        // can test the close-the-noise sweep even when the controller is stuck
        // (e.g. backend session refusing .schedule deactivation).
        menu.addItem(NSMenuItem(title: "Run Sweep Now (debug)", action: #selector(debugRunSweepNow), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Run Sweep Benchmark — batch (debug)", action: #selector(debugRunSweepBenchmarkBatch), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Run Sweep Benchmark — single (debug)", action: #selector(debugRunSweepBenchmarkSingle), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Run Sweep Benchmark — 4B vs 8B compare (debug)", action: #selector(debugRunSweepBenchmarkCompare), keyEquivalent: ""))
        #endif

        menu.addItem(NSMenuItem.separator())

        // Quit
        menu.addItem(NSMenuItem(title: "Quit Intentional", action: #selector(quitApp), keyEquivalent: "q"))

        statusBarItem?.menu = menu
    }

    /// Set up the main menu bar with an Edit menu so Cmd+C/V/X work in WKWebView text fields.
    func setupMainMenu() {
        let mainMenu = NSMenu()

        // App menu (required as first item)
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(NSMenuItem(title: "Quit Intentional", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // Edit menu — enables Cmd+C, Cmd+V, Cmd+X, Cmd+A, Cmd+Z in WKWebView
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        editMenu.addItem(NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z"))
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }

    @objc func showMainWindow() {
        postLog("🚨 ACTIVATE: AppDelegate.showMainWindow — caller: \(Thread.callStackSymbols.prefix(5).joined(separator: "\n"))")
        mainWindowController?.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Show main window and navigate to a specific dashboard page (e.g., "focus").
    func showDashboardPage(_ pageId: String) {
        showMainWindow()
        // Small delay to ensure the webview is ready after showing
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.mainWindowController?.navigateToPage(pageId)
        }
    }

    // MARK: - URL Scheme Handler (intentional://)
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            guard url.scheme == "intentional" else { continue }
            let action = url.host ?? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            postLog("🔗 URL scheme opened: \(url.absoluteString) (action: \(action))")

            switch action {
            case "open", "dashboard", "":
                showMainWindow()
            case "start-focus":
                // R5: deep link from the allowance-empty wall
                // (focus-blocked.html?mode=allowance) — "Start a focus session".
                if focusModeController?.isOn == true {
                    postLog("🔗 start-focus: session already active — showing dashboard")
                    showMainWindow()
                } else {
                    showFocusStartOverlay(isPuckTriggered: false)
                }
            default:
                postLog("🔗 Unknown URL action: \(action), showing main window")
                showMainWindow()
            }
        }
    }

    @objc func openDashboard() {
        // Open web dashboard
        if let url = URL(string: "https://intentional.social/dashboard") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc func quitApp() {
        NSApplication.shared.terminate(self)
    }

    // MARK: - Event Notifications

    func postEventNotification(type: String) {
        NotificationCenter.default.post(
            name: NSNotification.Name("SystemEventOccurred"),
            object: nil,
            userInfo: ["type": type]
        )
    }

    // MARK: - Settings Restore from Backend

    /// On fresh install (no local settings file), pull settings from backend and restore them.
    /// Local settings always win if they exist — backend is only the fallback.
    private func restoreSettingsFromBackendIfNeeded() async {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("Intentional")
        let settingsURL = dir.appendingPathComponent("onboarding_settings.json")

        // Only restore if local settings file doesn't exist (fresh install)
        guard !FileManager.default.fileExists(atPath: settingsURL.path) else {
            postLog("☁️ Settings restore: local file exists, skipping backend pull")
            return
        }

        guard let backendSettings = await backendClient?.getSettings() else {
            postLog("☁️ Settings restore: no backend settings available")
            return
        }

        postLog("☁️ Settings restore: fresh install detected, restoring from backend")

        // Write backend settings to disk
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: backendSettings, options: .prettyPrinted) {
            try? data.write(to: settingsURL)
            postLog("☁️ Settings restore: wrote settings to \(settingsURL.lastPathComponent)")
        }

        // Update in-memory components on the main thread
        await MainActor.run {
            // Legacy distractingSites/distractingApps restore removed — blocking is now
            // profile-driven via BlockingProfileManager. Backend settings may still contain
            // these fields for backward compat but they no longer feed WebsiteBlocker/FocusMonitor.
            // Re-apply always-active profiles after settings restore.
            applyAlwaysActiveProfiles()

            // Restore always-relevant sites into FocusMonitor
            if let sites = backendSettings["alwaysRelevantSites"] as? [String] {
                focusMonitor?.alwaysRelevantHostnames = Set(sites.map { $0.lowercased() })
                postLog("☁️ Settings restore: updated FocusMonitor with \(sites.count) always-relevant site(s)")
            }
        }
    }

    // MARK: - Focus Session Control

    @objc func menuToggleFocus() {
        togglePuckFocus()
    }

    func togglePuckFocus() {
        if focusModeController?.isOn == true {
            endFocusSession()
        } else {
            showFocusStartOverlay(isPuckTriggered: true)
        }
    }

    func showFocusStartOverlay(isPuckTriggered: Bool) {
        guard focusStartOverlayWindows.isEmpty else { return }

        // Ensure profiles are loaded before showing the overlay
        if blockingProfileManager == nil {
            blockingProfileManager = BlockingProfileManager()
        }

        let vm = FocusStartOverlayViewModel()
        vm.availableProfiles = blockingProfileManager?.profiles ?? []
        vm.isPuckTriggered = isPuckTriggered
        vm.aiScoringEnabled = UserDefaults.standard.bool(forKey: "aiScoringEnabled")

        if isPuckTriggered, let defaultProfile = blockingProfileManager?.profiles.first(where: { $0.isDefault }) {
            vm.selectedProfileIds = [defaultProfile.id]
        }

        vm.onStartFocus = { [weak self] profileIds, intention, aiEnabled in
            self?.startFocusSession(profileIds: profileIds, intention: intention, aiEnabled: aiEnabled, triggeredByPuck: isPuckTriggered)
            self?.dismissFocusStartOverlay()
        }
        vm.onCancel = { [weak self] in
            self?.dismissFocusStartOverlay()
        }
        self.focusStartOverlayViewModel = vm

        for screen in NSScreen.screens {
            let view = FocusStartOverlayView(viewModel: vm)
            let hostingView = NSHostingView(rootView: view)
            hostingView.frame = screen.frame

            let window = KeyableWindow(
                contentRect: screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.contentView = hostingView
            window.backgroundColor = .clear
            window.isOpaque = false
            window.hasShadow = false
            window.level = .screenSaver
            window.isReleasedWhenClosed = false
            window.ignoresMouseEvents = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.setFrame(screen.frame, display: true)
            window.makeKeyAndOrderFront(nil)
            focusStartOverlayWindows.append(window)
        }
        postLog("🎯 Focus start overlay shown (puck=\(isPuckTriggered))")
    }

    func dismissFocusStartOverlay() {
        for window in focusStartOverlayWindows { window.close() }
        focusStartOverlayWindows.removeAll()
        focusStartOverlayViewModel = nil
    }

    /// Dump live focus / WS / auth state to a JSON file for the debug page.
    /// The file is the source of truth for `scripts/focus-debug.py` so its
    /// dashboard reflects ACTUAL Mac state, not log-scraped approximations.
    /// Called every 5s by `focusDebugStateTimer`.
    func writeFocusDebugState() {
        let now = ISO8601DateFormatter().string(from: Date())
        let block = scheduleManager?.currentBlock
        let modeState = focusModeController?.state.rawValue ?? "off"
        let period = focusModeController?.currentPeriod

        var blockJSON: [String: Any] = ["present": false]
        if let block = block {
            blockJSON = [
                "present": true,
                "id": block.id,
                "title": block.title,
                "type": block.blockType.rawValue,
                "startHour": block.startHour,
                "startMinute": block.startMinute,
                "endHour": block.endHour,
                "endMinute": block.endMinute,
            ]
        }

        var sessionJSON: [String: Any] = ["active": false, "mode": modeState]
        if let period = period {
            sessionJSON = [
                "active": focusModeController?.isOn == true,
                "mode": modeState,
                "intention": period.intention as Any,
                "intentionId": period.intentionId?.uuidString as Any,
                "source": period.source.rawValue,
                "startedAt": ISO8601DateFormatter().string(from: period.startedAt),
            ]
        }

        let payload: [String: Any] = [
            "generated_at": now,
            "process_pid": ProcessInfo.processInfo.processIdentifier,
            "websocket": [
                "is_connected": focusWebSocketClient?.isConnected ?? false,
            ],
            "auth": [
                "is_logged_in": backendClient?.isLoggedIn ?? false,
                "has_access_token": backendClient?.getAccessToken() != nil,
            ],
            "focus_session": sessionJSON,
            "current_block": blockJSON,
            "enforcement": [
                "is_session_active_locally": focusModeController?.isOn == true,
                "distracting_app_bundle_ids_count": focusMonitor?.distractingAppBundleIds.count ?? 0,
            ],
        ]

        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: .prettyPrinted) else { return }
        let path = NSTemporaryDirectory() + "intentional-focus-state.json"
        try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    private var focusDebugStateTimer: Timer?

    func startFocusDebugStateTimer() {
        focusDebugStateTimer?.invalidate()
        let timer = Timer(timeInterval: 5.0, repeats: true) { [weak self] _ in
            self?.writeFocusDebugState()
        }
        RunLoop.main.add(timer, forMode: .common)
        focusDebugStateTimer = timer
        // Fire once immediately so the file exists right after launch.
        writeFocusDebugState()
    }

    /// Connect the focus WebSocket and register this device with the backend,
    /// using whatever access token is currently in Keychain. Idempotent: safe
    /// to call multiple times — the WS bails out internally if it's already
    /// connected, and device-register is upsert-by-(account, type, name).
    ///
    /// Call this on every transition that *could* introduce a fresh token:
    /// app launch, mid-session sign-in (AUTH_COMPLETE bridge message), and
    /// after a successful authRefresh. Without this, a user who signs in via
    /// the in-app login screen has a valid token but a disconnected WebSocket,
    /// because the original connect logic only ran once at app boot.
    func connectFocusWebSocketIfNeeded() {
        guard let token = backendClient?.getAccessToken() else {
            postLog("🔌 connectFocusWebSocketIfNeeded: no access token, skipping")
            return
        }
        focusWebSocketClient?.connect(token: token)
        postLog("🔌 WebSocket connecting with stored token")

        IntentionalDeviceRegistration.shared.registerIfNeeded(
            token: token,
            log: { [weak self] msg in self?.postLog(msg) },
            onAuthExpired: { [weak self] in
                guard let self = self else { return }
                Task { [weak self] in
                    guard let self = self else { return }
                    let refreshed = await self.backendClient?.authRefresh() ?? false
                    await MainActor.run { [weak self] in
                        guard let self = self,
                              refreshed,
                              let newToken = self.backendClient?.getAccessToken() else { return }
                        self.postLog("🔌 DeviceRegister retry with refreshed token")
                        IntentionalDeviceRegistration.shared.registerIfNeeded(
                            token: newToken,
                            log: { msg in self.postLog(msg) }
                        )
                    }
                }
            }
        )
    }

    // MARK: - Goal-bound session start (shared: dashboard bridge + coach card)

    enum IntentionSessionStartOutcome {
        case started(sessionId: String)
        case refused(reason: String)
        case error(reason: String)
    }

    /// THE goal-bound manual session-start sequence (extracted 2026-06-12 from
    /// MainWindow.handleStartIntentionSession so the coach card shares it):
    /// look up the Intention → optimistic local activation → POST /focus/toggle
    /// → roll back local activation if the backend is unreachable. Per-goal
    /// enforcement engages via the focusModeController.onStateChanged fanout.
    func startIntentionSession(id: UUID) async -> IntentionSessionStartOutcome {
        guard let intention = await IntentionStore.shared.intention(id: id),
              intention.deletedAt == nil else {
            return .refused(reason: "Focus mode not found")
        }
        // Optimistic local activation. Per-goal enforcement engages via the
        // focusModeController.onStateChanged fanout (B3 — no separate mirror).
        // floorMinutes/label (Daily Focus C1): dashboard-started goal sessions
        // get the floored count-down→count-up pill too. NO DailyFocus row for
        // direct goal starts — the goal itself is the commitment.
        await MainActor.run {
            self.focusModeController?.activate(
                intention: intention.name,
                intentionId: id,
                source: .manual,
                floorMinutes: 25,
                label: intention.name
            )
        }
        // Backend POST (rollback on failure)
        let result = await self.backendClient?.postFocusToggle(
            action: .start, intentionId: id, triggeredBy: "mac_manual",
            floorMinutes: 25, label: intention.name
        )
        guard let result else {
            // Roll back local activation on backend failure
            await MainActor.run {
                self.focusModeController?.deactivate(source: .manual)
            }
            return .error(reason: "Backend unreachable — local enforcement reverted")
        }
        return .started(sessionId: result.sessionId ?? "")
    }

    // MARK: - Daily Focus session start (coach card v2)

    /// The ONLY way coach-card input becomes work: a today-scoped Daily Focus
    /// + a floored session. NEVER creates an Intention (spec §CONVERGED C2 —
    /// the old CREATE_INTENTION chain made "Idk what to do" a permanent
    /// Weekly Goal). Mirrors startIntentionSession's idiom exactly:
    /// best-effort backend daily_focus row → optimistic local activation →
    /// POST /focus/toggle → rollback + in-card error on backend failure.
    private func startDailyFocusSession(title: String, linkedIntentionId: UUID?,
                                        via: String, floorMinutes: Int = 25,
                                        intentText: String? = nil,
                                        targetMinutes: Int? = nil) {
        Task { [weak self] in
            guard let self else { return }
            // Best-effort backend row (nil offline — the session works
            // identically without it; DailyFocusClient degrades gracefully).
            // `targetMinutes` is the daily goal carried on the daily_focus row
            // (from the coach's proposed focus); `floorMinutes` is the session
            // commitment floor — two different concepts.
            let dfId = await DailyFocusClient.create(
                title: title, linkedIntentionId: linkedIntentionId,
                via: via, backend: self.backendClient,
                intentText: intentText, targetMinutes: targetMinutes)
            // Optimistic local activation (instant pill + enforcement via the
            // onStateChanged fanout).
            await MainActor.run {
                self.focusModeController?.activate(
                    intention: title, intentionId: linkedIntentionId,
                    source: .manual, floorMinutes: floorMinutes,
                    dailyFocusId: dfId, label: title)
            }
            // Backend POST (rollback on failure — same idiom as
            // startIntentionSession: nil result = unreachable).
            let result = await self.backendClient?.postFocusToggle(
                action: .start, intentionId: linkedIntentionId,
                triggeredBy: "mac_manual",
                dailyFocusId: dfId, floorMinutes: floorMinutes, label: title)
            await MainActor.run {
                if result == nil {
                    self.focusModeController?.deactivate(source: .manual)
                    self.postLog("🧭 Daily Focus: start failed for \"\(title)\" — backend unreachable, rolled back")
                    // Surface the failure on the card if it's still up
                    // (failCoachCard no-ops when another mode owns the pill).
                    self.focusMonitor?.deepWorkTimerController?.failCoachCard(
                        message: "Couldn't start — check your connection and try again.")
                } else {
                    self.postLog("🧭 Daily Focus: session started \"\(title)\" (via \(via), floor \(floorMinutes)m)")
                    // The activation fanout usually already replaced/dismissed
                    // the pill (showTimerForCurrentBlock) — this is a safety net.
                    self.focusMonitor?.deepWorkTimerController?.dismissCoachCard()
                }
            }
        }
    }

    // MARK: - Coach Card (Focus Agent S3)

    /// Sort-it-out guard (card v2 🤷 path): at most one 10-min sort-it-out
    /// session per 90-min stretch; within the window 🤷 is a plain dismiss.
    private var lastSortItOutAt: Date?

    /// Present a pending plan_prompt coach decision as a pill card (v2:
    /// weekly-goal chips + 🤷 triage + free-text — spec §3 / §C2).
    /// Returns true only when the card actually rendered.
    /// Guards (one card at a time, never interrupt):
    /// - never during a session or bedtime (FocusModeController.state must be .off)
    /// - never over another pill mode (showCoachCard refuses unless the pill is
    ///   free or showing the idle allowance balance)
    /// On render, outcome "shown" posts fire-and-forget.
    @MainActor
    func presentCoachDecision(_ decision: [String: Any]) async -> Bool {
        guard let decisionId = decision["id"] as? String else { return false }
        // Coach Slice 2: nudge (drift reminder) + rescue (stuck → tiny step).
        // Only reachable when the backend marks them shadow=false (env-gated);
        // the suppression gate in CoachTelemetry already ran upstream.
        switch (decision["action"] as? String ?? "plan_prompt") {
        case "nudge":  return await presentCoachNudge(decision)
        case "rescue": return await presentCoachRescue(decision)
        case "plan_prompt": break  // fall through to the existing plan-prompt body
        default: return false
        }

        // Card v2 chips: in-progress weekly goals as one-tap answers (≤4).
        let chips = await IntentionStore.shared.active()
            .filter { $0.status == .inProgress }
            .prefix(4)
            .map { CoachCardChip(title: $0.name, intentionId: $0.id) }

        // State guards AFTER the suspension point — a session could have
        // started while we fetched the goals.
        guard focusModeController?.state == .off else { return false }
        guard let pill = focusMonitor?.deepWorkTimerController else { return false }

        let raw = (decision["message"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let message = raw.isEmpty ? "What's the one thing today?" : raw

        var data = CoachCardData(
            message: message,
            onStart: { [weak self] task in
                self?.handleCoachCardStart(decisionId: decisionId, task: task)
            },
            onLater: { [weak self] in
                guard let self = self else { return }
                self.focusMonitor?.deepWorkTimerController?.dismissCoachCard()
                self.postLog("🧭 Coach card: dismissed (later) — decision \(decisionId.prefix(8))")
                Task { [weak self] in
                    _ = await self?.backendClient?.postCoachDecisionOutcome(
                        id: decisionId, outcome: "dismissed")
                }
            }
        )
        data.chips = chips
        data.onChipTap = { [weak self] chip in
            self?.handleCoachCardChip(decisionId: decisionId, chip: chip)
        }
        // Conversational coach: typed free text → open the planning chat
        // (seeded with that text) instead of starting a session immediately.
        data.onPlan = { [weak self] typed in
            self?.openCoachChat(seed: typed, decisionId: decisionId)
        }
        // "I'm not sure" now also opens the chat fresh (empty seed) — it's a
        // planning conversation, not an instant sort-it-out session.
        data.onNotSure = { [weak self] in
            self?.openCoachChat(seed: "", decisionId: decisionId)
        }
        let presented = pill.showCoachCard(data: data)
        if presented {
            postLog("🧭 Coach card presented — decision \(decisionId.prefix(8)), \(chips.count) goal chips")
            Task { [weak self] in
                _ = await self?.backendClient?.postCoachDecisionOutcome(
                    id: decisionId, outcome: "shown")
            }
        }
        return presented
    }

    // MARK: - Coach nudge + rescue (Slice 2 C4/C5/C6)

    /// First label in the decision's `buttons` array, if present. Backend may
    /// send `buttons: ["Okay", …]` or `buttons: [{title: "Okay"}, …]`.
    private func firstButtonLabel(_ decision: [String: Any]) -> String? {
        guard let buttons = decision["buttons"] as? [Any], let first = buttons.first else { return nil }
        if let s = first as? String {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        if let dict = first as? [String: Any],
           let title = (dict["title"] ?? dict["label"]) as? String {
            let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        return nil
    }

    /// Mute the coach's VOICE for the rest of today (auto-resets at the next
    /// day boundary via the launch reset). VOICE ONLY — a UserDefaults flag the
    /// suppression gate reads; never touches rules/blocking/enforcement.
    func setCoachVoiceMuted(_ muted: Bool) {
        UserDefaults.standard.set(muted, forKey: "coachVoiceMutedToday")
        postLog("🧭 Coach: voice \(muted ? "muted for today" : "unmuted") (rules untouched)")
    }

    /// Set the 30-min "I need this" escape window the suppression gate reads.
    /// VOICE ONLY — a UserDefaults timestamp; never touches rules/blocking.
    private func setCoachEscape() {
        let until = Date().addingTimeInterval(1800)  // 30 min
        UserDefaults.standard.set(until, forKey: "coachEscapeUntil")
        postLog("🧭 Coach: 'I need this' — voice muted for 30 min (rules untouched)")
    }

    /// Present a coach NUDGE as the external red toast (the same surface
    /// FocusMonitor uses for escalated relevance nudges). A drift reminder —
    /// in-session only; plan_prompt owns the planless case. On show: stamp
    /// `lastCoachNudgeAt` (rate-limit input) + POST "shown".
    @MainActor
    func presentCoachNudge(_ decision: [String: Any]) async -> Bool {
        guard let decisionId = decision["id"] as? String else { return false }
        // A nudge is a drift reminder DURING a session. Out of session,
        // plan_prompt owns the surface — don't nudge against nothing.
        guard focusModeController?.isOn == true else { return false }
        guard let nudgeController = focusMonitor?.nudgeController else { return false }

        let raw = (decision["message"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !raw.isEmpty else { return false }

        // Rate-limit input: record this nudge so the gate enforces ≤1/hour.
        UserDefaults.standard.set(Date(), forKey: "lastCoachNudgeAt")

        nudgeController.pillWindow = focusMonitor?.deepWorkTimerController?.timerWindow
        nudgeController.showCoachNudge(
            message: raw,
            onMute: { [weak self] in
                self?.setCoachVoiceMuted(true)
                self?.postCoachDecisionOutcome(decisionId, "dismissed")
            },
            onINeedThis: { [weak self] in
                self?.setCoachEscape()
                self?.postCoachDecisionOutcome(decisionId, "dismissed")
            },
            onDismiss: { [weak self] in
                self?.postCoachDecisionOutcome(decisionId, "dismissed")
            }
        )
        postLog("🧭 Coach nudge presented — decision \(decisionId.prefix(8))")
        postCoachDecisionOutcome(decisionId, "shown")
        return true
    }

    /// Present a coach RESCUE as a gentle two-button card (no text field, no
    /// chips, no enforcement, no session start in Slice 2). Primary = an
    /// acknowledge ("Okay" or the decision's first button label) → POST
    /// "tapped_start". Secondary = "I need this" → 30-min escape + POST
    /// "dismissed". Shown regardless of session state.
    @MainActor
    func presentCoachRescue(_ decision: [String: Any]) async -> Bool {
        guard let decisionId = decision["id"] as? String else { return false }
        guard let pill = focusMonitor?.deepWorkTimerController else { return false }

        let raw = (decision["message"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !raw.isEmpty else { return false }

        var data = CoachCardData(
            message: raw,
            onStart: { [weak self] _ in
                // Slice-2 rescue: acknowledge only — no session, no enforcement.
                self?.focusMonitor?.deepWorkTimerController?.dismissCoachCard()
                // If a floored session is still live, the rescue card replaced
                // the timer pill — restore it (no-op out of session).
                self?.focusMonitor?.restoreSessionTimerAfterCoachCard()
                self?.postLog("🧭 Coach rescue: acknowledged — decision \(decisionId.prefix(8))")
                self?.postCoachDecisionOutcome(decisionId, "tapped_start")
            },
            onLater: { [weak self] in
                // "I need this" → 30-min escape (voice only) + dismiss.
                self?.setCoachEscape()
                self?.focusMonitor?.deepWorkTimerController?.dismissCoachCard()
                // Restore the session timer pill if a floored session is live.
                self?.focusMonitor?.restoreSessionTimerAfterCoachCard()
                self?.postCoachDecisionOutcome(decisionId, "dismissed")
            }
        )
        data.style = .rescue
        data.primaryTitle = firstButtonLabel(decision) ?? "Okay"
        data.secondaryTitle = "I need this"

        let presented = pill.showCoachCard(data: data, replacingSessionTimer: true)
        if presented {
            postLog("🧭 Coach rescue presented — decision \(decisionId.prefix(8))")
            postCoachDecisionOutcome(decisionId, "shown")
        }
        return presented
    }

    /// Fire-and-forget coach decision outcome POST.
    private func postCoachDecisionOutcome(_ id: String, _ outcome: String) {
        Task { [weak self] in
            _ = await self?.backendClient?.postCoachDecisionOutcome(id: id, outcome: outcome)
        }
    }

    /// "Start 25 min" with typed text: report tapped_start once, then start a
    /// today-only Daily Focus session. NEVER creates an Intention — the old
    /// CREATE_INTENTION chain here made "Idk what to do" a permanent Weekly
    /// Goal (spec §CONVERGED C2: typed/tapped text → Daily Focus + floored
    /// session; promotion to a goal is always an explicit separate act).
    private func handleCoachCardStart(decisionId: String, task: String) {
        let trimmed = task.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let pill = focusMonitor?.deepWorkTimerController,
              pill.viewModel?.coachCardBusy != true else { return }
        pill.setCoachCardBusy(true)
        // Outcome exactly once per tap (the busy gate above blocks re-entry).
        Task { [weak self] in
            _ = await self?.backendClient?.postCoachDecisionOutcome(
                id: decisionId, outcome: "tapped_start")
        }
        startDailyFocusSession(title: trimmed, linkedIntentionId: nil,
                               via: "coach_card")
    }

    /// Goal chip tap: that goal becomes today's Daily Focus (linked) with a
    /// floored session. Nothing new is created.
    private func handleCoachCardChip(decisionId: String, chip: CoachCardChip) {
        guard let pill = focusMonitor?.deepWorkTimerController,
              pill.viewModel?.coachCardBusy != true else { return }
        pill.setCoachCardBusy(true)
        // Outcome exactly once per tap (the busy gate above blocks re-entry).
        Task { [weak self] in
            _ = await self?.backendClient?.postCoachDecisionOutcome(
                id: decisionId, outcome: "tapped_start")
        }
        postLog("🧭 Coach card: goal chip \"\(chip.title)\"")
        startDailyFocusSession(title: chip.title, linkedIntentionId: chip.intentionId,
                               via: "coach_card")
    }

    /// "🤷 I'm not sure" → a 10-min sort-it-out session whose intent IS
    /// planning (spec §3 triage fallback). One per stretch: within 90 min of
    /// the last sort-it-out this is a plain dismiss instead.
    private func handleCoachCardNotSure(decisionId: String) {
        if let last = lastSortItOutAt, Date().timeIntervalSince(last) < 90 * 60 {
            focusMonitor?.deepWorkTimerController?.dismissCoachCard()
            postLog("🧭 Coach card: not-sure within 90 min of last sort-it-out — dismissed (decision \(decisionId.prefix(8)))")
            Task { [weak self] in
                _ = await self?.backendClient?.postCoachDecisionOutcome(
                    id: decisionId, outcome: "dismissed")
            }
            return
        }
        guard let pill = focusMonitor?.deepWorkTimerController,
              pill.viewModel?.coachCardBusy != true else { return }
        pill.setCoachCardBusy(true)
        // Outcome exactly once per tap (the busy gate above blocks re-entry).
        Task { [weak self] in
            _ = await self?.backendClient?.postCoachDecisionOutcome(
                id: decisionId, outcome: "tapped_start")
        }
        lastSortItOutAt = Date()
        postLog("🧭 Coach card: not sure — starting 10-min sort-it-out session")
        startDailyFocusSession(title: "Sort out the day", linkedIntentionId: nil,
                               via: "coach_card", floorMinutes: 10)
    }

    // MARK: - Conversational Coach (Plan-it chat)

    /// Open the planning chat thread. If `seed` is non-empty it becomes the
    /// first user message and we immediately fire the first coachChat() turn;
    /// if empty (the 🤷 path) we open with a single coach prompt and wait for
    /// the user to type. `decisionId` (when present) gets a "tapped_start"
    /// outcome when a focus is accepted and "dismissed" on close.
    @MainActor
    func openCoachChat(seed: String, decisionId: String?) {
        guard let pill = focusMonitor?.deepWorkTimerController else { return }

        let trimmedSeed = seed.trimmingCharacters(in: .whitespacesAndNewlines)

        let chat = CoachChatData(
            messages: [],
            onSend: { _ in },          // replaced below (needs `chat` capture)
            onAcceptProposed: { _ in },
            onClose: { }
        )

        // Close: dismiss + report "dismissed" once (only if nothing accepted).
        chat.onClose = { [weak self, weak chat] in
            self?.focusMonitor?.deepWorkTimerController?.dismissCoachChat()
            self?.postLog("🧭 Coach chat: closed")
            if let id = decisionId {
                self?.postCoachDecisionOutcome(id, "dismissed")
            }
            chat?.proposed = nil
        }

        // Accept proposed focus: create the daily focus + start the session,
        // carrying its title/intent/target. Report "tapped_start" once.
        chat.onAcceptProposed = { [weak self] proposed in
            self?.focusMonitor?.deepWorkTimerController?.dismissCoachChat()
            if let id = decisionId {
                self?.postCoachDecisionOutcome(id, "tapped_start")
            }
            self?.postLog("🧭 Coach chat: accepted proposed focus \"\(proposed.title)\" (target \(proposed.targetMinutes)m)")
            self?.startDailyFocusSession(
                title: proposed.title, linkedIntentionId: nil,
                via: "coach_chat",
                intentText: proposed.intentText,
                targetMinutes: proposed.targetMinutes > 0 ? proposed.targetMinutes : nil)
        }

        // Accept the plan. single_day → existing day-blocks path (unchanged).
        // multi_day → create-or-update a Weekly Goal (Intention), then create
        // one dated block per checked session bound to that goal. Report once.
        chat.onAcceptPlan = { [weak self, weak chat] sessions in
            self?.focusMonitor?.deepWorkTimerController?.dismissCoachChat()
            if let chat = chat,
               chat.proposedPlan?.horizon == .multiDay,
               let goal = chat.proposedPlan?.weeklyGoal {
                let why = chat.weeklyGoalWhy.trimmingCharacters(in: .whitespacesAndNewlines)
                let monthlyId: UUID? = (chat.monthlyLinkConfirmed == true)
                    ? goal.suggestedMonthlyGoalId : nil
                self?.acceptMultiDayPlan(goal: goal, why: why,
                                         monthlyGoalId: monthlyId, sessions: sessions)
            } else {
                self?.createScheduledBlocksFromPlan(sessions)
            }
            if let id = decisionId {
                self?.postCoachDecisionOutcome(id, "tapped_start")
            }
        }

        // Accept proposed block/limit rules: create real Rules via RuleStore,
        // then dismiss the cards + confirm in-thread. Does NOT close the chat —
        // the user may keep talking. Tighten-only (creating never trips strict).
        chat.onAcceptRules = { [weak self, weak chat] rules in
            let summaries = self?.applyCoachProposedRules(rules) ?? []
            guard let chat = chat else { return }
            chat.proposedRules = nil
            chat.selectedRules = []
            // Honest confirmation: name each rule + whether it auto-lifts.
            // "Done — facebook blocked until 3:42 PM." / "...blocked indefinitely."
            let body: String
            if summaries.isEmpty {
                body = "Done. You can manage your rules in Rules anytime."
            } else {
                body = "Done — \(summaries.joined(separator: "; "))."
                    + " You can manage these in Rules anytime."
            }
            chat.messages.append(.init(role: "coach", content: body))
        }

        // Send: append the user turn + fire the next coachChat() turn.
        chat.onSend = { [weak self, weak chat] text in
            guard let chat = chat else { return }
            chat.errorText = nil
            chat.messages.append(.init(role: "user", content: text))
            self?.runCoachChatTurn(chat)
        }

        // History: lazily fetch the recent-chats list when the button is tapped.
        chat.onLoadHistory = { [weak self, weak chat] in
            Task { [weak self, weak chat] in
                let chats = await self?.backendClient?.listCoachChats()
                await MainActor.run {
                    guard let chat = chat else { return }
                    chat.recentChats = chats ?? []
                }
            }
        }

        // Resume: load a past thread and continue it. Replace the visible
        // messages, adopt its id, and clear any in-flight proposal/error so the
        // user starts clean on the reopened conversation.
        chat.onResume = { [weak self, weak chat] id in
            Task { [weak self, weak chat] in
                let turns = await self?.backendClient?.getCoachChat(id: id)
                await MainActor.run {
                    guard let chat = chat else { return }
                    chat.isShowingHistory = false
                    guard let turns = turns, !turns.isEmpty else {
                        chat.errorText = "Couldn't load that chat. Try again."
                        return
                    }
                    chat.messages = turns
                    chat.chatId = id
                    chat.proposed = nil
                    chat.proposedPlan = nil
                    chat.selectedSessions = []
                    chat.proposedRules = nil
                    chat.selectedRules = []
                    chat.errorText = nil
                    self?.postLog("🧭 Coach chat: resumed thread \(id) (\(turns.count) msgs)")
                }
            }
        }

        if !trimmedSeed.isEmpty {
            chat.messages.append(.init(role: "user", content: trimmedSeed))
        }

        _ = pill.showCoachChat(data: chat)
        postLog("🧭 Coach chat opened (seed: \(trimmedSeed.isEmpty ? "—" : "\"\(trimmedSeed.prefix(40))\""))")

        if trimmedSeed.isEmpty {
            // 🤷 path: no seed — show a gentle opener and wait for the user.
            chat.messages.append(.init(
                role: "coach",
                content: "Let's figure out what's worth your focus right now. What's on your mind?"))
        } else {
            // Seeded — fire the first turn against the seed immediately.
            runCoachChatTurn(chat)
        }
    }

    /// Group C — "commit to an hour". Starts a real FocusModeController focus
    /// session of `durationMinutes` (the session IS the commitment: it suppresses
    /// the wall via the isOn gate guard and earns allowance on .focus→.off).
    ///
    /// - Parameters:
    ///   - goalId: the picked Weekly Goal's intention id, or nil for "no goal".
    ///   - goalTitle: the picked goal's title (drives the pill label), or nil.
    ///   - durationMinutes: chosen session length (15 / 30 / 60). Defaults 60.
    ///   - saveAsGoal: when true AND this is a freeform commit (goalId == nil) with
    ///     a non-empty goalTitle, also create a current-week Weekly Goal so it
    ///     becomes a chip next time. Non-fatal on failure — the hour still starts.
    @MainActor
    func startCommittedHour(goalId: UUID?, goalTitle: String?,
                            durationMinutes: Int = 60, saveAsGoal: Bool = false) {
        let duration = TimeInterval(max(1, durationMinutes) * 60)
        let endAt = Date().addingTimeInterval(duration)
        focusModeController?.activate(
            intention: goalTitle,
            intentionId: goalId,
            source: .manual,
            scheduledEndAt: endAt
        )
        guard let periodId = focusModeController?.currentPeriod?.id else {
            postLog("⚠️ startCommittedHour: no period after activate — skipping expiry timers")
            return
        }
        armSessionExpiryTimers(periodId: periodId, endAt: endAt)
        postLog("⏱️ Committed \(durationMinutes)-min hour — goal=\(goalTitle ?? "none") ends \(endAt)")

        // D5: opt-in "save freeform as a goal for this week". Only for the freeform
        // path (no goal chip) with real text and the box ticked. Fire-and-forget.
        if saveAsGoal, goalId == nil,
           let title = goalTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !title.isEmpty {
            let monday = AppDelegate.mondayOfWeek(containing: nil)
            Task { [weak self] in
                do {
                    let payload = IntentionCreatePayload(
                        name: title,
                        description: nil,
                        colorHex: nil,
                        icon: nil,
                        macWebsites: [],
                        macBundleIds: [],
                        iosAppTokensB64: nil,
                        iosCategoryTokensB64: nil,
                        outcome: nil,
                        weeklyTargetHours: nil,
                        intentText: title,
                        monthlyGoalId: nil,
                        weekOf: monday
                    )
                    _ = try await IntentionStore.shared.create(payload)
                    await MainActor.run { self?.postLog("✅ Saved freeform objective as this-week goal: \(title)") }
                } catch {
                    await MainActor.run { self?.postLog("⚠️ Save-as-goal failed (hour still running): \(error)") }
                }
            }
        }
    }

    /// Fire one coachChat() network turn for the given thread: set the typing
    /// indicator, POST the full thread, append the coach reply + any proposed
    /// focus, and surface a gentle inline error on failure.
    @MainActor
    private func runCoachChatTurn(_ chat: CoachChatData) {
        chat.isAwaitingReply = true
        let thread = chat.messages
        let threadId = chat.chatId
        Task { [weak self, weak chat] in
            let result = await self?.backendClient?.coachChat(messages: thread, chatId: threadId)
            await MainActor.run {
                guard let chat = chat else { return }
                chat.isAwaitingReply = false
                guard let result = result else {
                    chat.errorText = "Couldn't reach your coach. Check your connection and try again."
                    return
                }
                // Capture (first turn) / confirm (later turns) the saved thread
                // id so the conversation persists + continues.
                if let id = result.chatId, !id.isEmpty {
                    chat.chatId = id
                }
                chat.messages.append(.init(role: "coach", content: result.reply))
                if let proposed = result.proposed {
                    chat.proposed = proposed
                    // A focus and a plan are mutually exclusive — a new focus
                    // supersedes any pending plan so the UI can't show both.
                    chat.proposedPlan = nil
                    chat.selectedSessions = []
                }
                if let plan = result.plan {
                    chat.proposedPlan = plan
                    // A new plan supersedes any pending single-thing focus.
                    chat.proposed = nil
                    // Default: every session checked.
                    chat.selectedSessions = Set(plan.sessions.indices)
                    // Reset any edits/overlaps from a prior plan in this thread.
                    chat.sessionEdits = [:]
                    chat.overlapFlags = []
                    chat.monthlyLinkConfirmed = nil
                    chat.suggestedMonthlyGoalName = nil
                    // Overlap guard runs for EVERY plan — single_day too, not just
                    // multi_day — so a day-plan can't silently stack on existing
                    // blocks or the bedtime band.
                    self?.recomputeCoachPlanOverlaps(chat)
                    // multi_day: prefill the "why" + resolve the suggested
                    // Monthly-goal name.
                    if plan.horizon == .multiDay, let goal = plan.weeklyGoal {
                        chat.weeklyGoalWhy = goal.why
                        if let mgId = goal.suggestedMonthlyGoalId {
                            Task { [weak self, weak chat] in
                                let mg = await MonthlyGoalStore.shared.goal(id: mgId)
                                await MainActor.run {
                                    guard let chat = chat else { return }
                                    if let mg = mg {
                                        chat.suggestedMonthlyGoalName = mg.title
                                        // Default to linking ONLY if the user hasn't
                                        // already chosen — don't clobber a tapped "No"
                                        // that landed before this async resolved.
                                        if chat.monthlyLinkConfirmed == nil {
                                            chat.monthlyLinkConfirmed = true
                                        }
                                    }
                                    self?.recomputeCoachPlanOverlaps(chat)
                                }
                            }
                        }
                    }
                    // Re-run overlaps after any time edit.
                    chat.onSessionEdited = { [weak self, weak chat] in
                        guard let chat = chat else { return }
                        self?.recomputeCoachPlanOverlaps(chat)
                    }
                }
                if let rules = result.rules {
                    chat.proposedRules = rules
                    // Default: every rule checked.
                    chat.selectedRules = Set(rules.rules.indices)
                }
            }
        }
    }

    /// Turn the user-confirmed coach rules into real `Rule`s via RuleStore.
    /// Tighten-only — only 🚫 blocked / ⏳ limited are created (never ✅ allowed),
    /// and creating a tightening rule does NOT trip the strict-mode gate. Each
    /// create is fire-and-forget; a `.duplicate` (409 — already blocked/limited)
    /// is success from the user's point of view, so it's swallowed.
    @MainActor
    /// Create the user-confirmed coach block/limit rules. A rule carrying
    /// `durationMinutes` becomes a TIMED block: `expires_at = now + duration`,
    /// which auto-lifts at that time (even under strict mode). Returns one
    /// human phrase per created rule (e.g. "facebook blocked until 3:42 PM" or
    /// "facebook blocked indefinitely") so the in-chat confirmation is honest.
    @discardableResult
    private func applyCoachProposedRules(_ rules: [BackendClient.CoachProposedRule]) -> [String] {
        guard let store = ruleStore else {
            postLog("🧭 Coach rules: rule store unavailable — cannot create rules")
            return []
        }
        let timeFmt = DateFormatter()
        timeFmt.dateStyle = .none
        timeFmt.timeStyle = .short
        var summaries: [String] = []
        for r in rules {
            let kind: RuleTargetKind = (r.targetKind == "app") ? .app : .site
            let treatment: RuleTreatment
            switch r.treatment {
            case "blocked": treatment = .blocked
            case "limited": treatment = .limited
            default: continue   // safety net — never create .allowed or anything else
            }
            let verb = (treatment == .blocked) ? "blocked" : "limited"
            // Timed block → expires_at = now + duration.
            var expiresAt: Date? = nil
            if let mins = r.durationMinutes, mins > 0 {
                expiresAt = Date().addingTimeInterval(Double(mins) * 60.0)
            }
            if let exp = expiresAt {
                summaries.append("\(r.target) \(verb) until \(timeFmt.string(from: exp))")
            } else {
                summaries.append("\(r.target) \(verb) indefinitely")
            }
            let payload = RuleCreatePayload(
                targetKind: kind, target: r.target,
                treatment: treatment, schedule: nil, enabled: true,
                expiresAt: expiresAt)
            Task {
                do {
                    _ = try await store.create(payload)
                } catch BackendClient.RuleError.duplicate {
                    // Already blocked/limited — success from the user's view.
                } catch {
                    self.postLog("🧭 Coach rules: create failed for \(r.target): \(error)")
                }
            }
        }
        postLog("🧭 Coach rules: applying \(summaries.count) — \(summaries.joined(separator: ", "))")
        return summaries
    }

    /// Coach-Period-Plan overlap guard: recompute which CHECKED sessions
    /// collide on the SAME date, and publish them so the UI flags them inline
    /// and disables create until resolved. Three collision sources:
    ///   1. another checked session in this plan on the same date (intra-plan),
    ///   2. an existing scheduled block on that date (only the TODAY date has
    ///      local blocks — future-date schedules aren't held locally, so we
    ///      can't check them; that's an honest limitation),
    ///   3. the bedtime band for that date (active-day + midnight-crossover aware).
    /// A session is [startMin, endMin) on its date; sessions never cross
    /// midnight (clamped ≤ 23:59), so a single interval suffices.
    @MainActor
    func recomputeCoachPlanOverlaps(_ chat: CoachChatData) {
        guard let plan = chat.proposedPlan else { chat.overlapFlags = []; return }

        // Materialize each CHECKED session as (date, start, end).
        struct Span { let date: String; let start: Int; let end: Int }
        var spans: [Int: Span] = [:]
        for idx in plan.sessions.indices where chat.selectedSessions.contains(idx) {
            guard let s = chat.effectiveSession(idx) else { continue }
            let start = s.startHour * 60 + s.startMinute
            let end = min(start + s.durationMinutes, 23 * 60 + 59)
            spans[idx] = Span(date: s.date, start: start, end: end)
        }

        func intervalsOverlap(_ aS: Int, _ aE: Int, _ bS: Int, _ bE: Int) -> Bool {
            return aS < bE && bS < aE
        }

        // Existing blocks for a date (today only — see doc comment).
        let scheduleByDate: (String) -> [ScheduleManager.FocusBlock] = { [weak self] date in
            self?.scheduleManager?.getScheduleForDate(date)?.blocks ?? []
        }

        // Bedtime bands [start,end) on a given date, active-day aware. Returns
        // up to two intervals because a midnight-crossing band shows on a date
        // both as the evening tail (start..1440) and the morning head (0..wake)
        // depending on whether that date is the window's start day or the day
        // after. We compute both contributions for the date.
        let bedtimeBands: (String) -> [(Int, Int)] = { [weak self] date in
            guard let settings = self?.bedtimeEnforcer?.currentSettings,
                  settings.enabled else { return [] }
            let df = DateFormatter()
            df.dateFormat = "yyyy-MM-dd"
            df.locale = Locale(identifier: "en_US_POSIX")
            df.timeZone = TimeZone.current
            guard let day = df.date(from: date) else { return [] }
            let cal = Calendar.current
            let startMin = settings.bedtimeStart.minutesSinceMidnight
            let endMin = settings.wakeTime.minutesSinceMidnight
            // weekday: Calendar 1=Sun..7=Sat → our 0=Sun..6=Sat.
            let wd = cal.component(.weekday, from: day) - 1
            let yesterdayWd = (wd + 6) % 7
            var bands: [(Int, Int)] = []
            if startMin > endMin {
                // Midnight-crossing band, e.g. 23:00→07:00.
                // Evening tail belongs to THIS date if it's an active start day.
                if settings.activeDays.contains(wd) {
                    bands.append((startMin, 24 * 60))
                }
                // Morning head belongs to THIS date if YESTERDAY was an active
                // start day (the window started last night).
                if settings.activeDays.contains(yesterdayWd) {
                    bands.append((0, endMin))
                }
            } else if startMin < endMin {
                // Same-day band, e.g. 13:00→14:00 nap window.
                if settings.activeDays.contains(wd) {
                    bands.append((startMin, endMin))
                }
            }
            return bands
        }

        var flags: Set<Int> = []
        let indices = Array(spans.keys)
        for i in indices {
            guard let a = spans[i] else { continue }
            // 1. intra-plan vs other checked sessions on the same date.
            for j in indices where j != i {
                guard let b = spans[j], b.date == a.date else { continue }
                if intervalsOverlap(a.start, a.end, b.start, b.end) {
                    flags.insert(i); flags.insert(j)
                }
            }
            // 2. existing scheduled blocks on the same date.
            for blk in scheduleByDate(a.date) {
                if intervalsOverlap(a.start, a.end, blk.startMinutes, blk.endMinutes) {
                    flags.insert(i)
                }
            }
            // 3. bedtime bands on the same date.
            for (bs, be) in bedtimeBands(a.date) {
                if intervalsOverlap(a.start, a.end, bs, be) {
                    flags.insert(i)
                }
            }
        }
        chat.overlapFlags = flags
    }

    // MARK: - Coach-Period-Plan (Slice C): scheduled-block ask-to-start

    /// Is the user actively using the computer right now? Reads seconds since
    /// the last HID input event (keyboard / mouse / trackpad) — the same signal
    /// FocusMonitor uses for idle detection — and compares to the active
    /// threshold. Used by the gentle BlockStartPolicy to decide auto-start vs
    /// prompt at block-start time.
    private func userIsActiveNow() -> Bool {
        let idle = CGEventSource.secondsSinceLastEventType(
            .combinedSessionState,
            eventType: CGEventType(rawValue: ~0)!
        )
        return idle < Self.blockStartActiveThresholdSeconds
    }

    /// Activate the enforced focus session for a scheduled block — the legacy
    /// (auto-start) path, factored out so the policy's `.autoStart` and the
    /// prompt's "Start" both reach it identically.
    @MainActor
    private func activateScheduledFocusSession(block: ScheduleManager.FocusBlock?) {
        // Bug #8 (2026-06-17): compute the block's END as today (local) at
        // endHour:endMinute so the session ends at the block end, not midnight.
        let scheduledEndAt = block.flatMap { scheduledEndDate(for: $0) }
        focusModeController?.activate(intention: block?.title,
                                      intentionId: block?.intentionId,
                                      source: .schedule,
                                      scheduledEndAt: scheduledEndAt)
        if let block = block, let endAt = scheduledEndAt {
            armScheduledBlockEndTimer(block: block, endAt: endAt)
        }
    }

    /// Bug #8 (2026-06-17): today's date at the block's local end time. Returns
    /// nil only if the calendar math fails (it shouldn't for valid 0–23 / 0–59).
    @MainActor
    private func scheduledEndDate(for block: ScheduleManager.FocusBlock) -> Date? {
        let cal = Calendar.current
        return cal.date(bySettingHour: block.endHour,
                        minute: block.endMinute,
                        second: 0,
                        of: Date())
    }

    /// Bug #8 (2026-06-17): arm a one-shot local timer that deactivates the
    /// session at the block's end time. Guarantees the scheduled session ends
    /// locally even if the backend cron / poller is late. Fires only if the same
    /// block is still the current scheduled session AND we're still in .focus.
    @MainActor
    private func armScheduledBlockEndTimer(block: ScheduleManager.FocusBlock, endAt: Date) {
        scheduledBlockEndTimers[block.id]?.invalidate()
        let interval = endAt.timeIntervalSinceNow
        guard interval > 0 else {
            // End already passed (e.g. activated after the block end) — end now.
            postLog("⏯️ Scheduled block \"\(block.title)\" end already passed — deactivating now")
            focusModeController?.deactivate(source: .schedule)
            return
        }
        let timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                self.scheduledBlockEndTimers[block.id] = nil
                // Only end if THIS scheduled session is still the live one.
                guard self.focusModeController?.state == .focus,
                      self.focusModeController?.currentPeriod?.source == .schedule,
                      self.focusModeController?.currentPeriod?.intentionId == block.intentionId else {
                    self.postLog("⏯️ Scheduled block-end timer fired but \"\(block.title)\" no longer the active scheduled session — ignoring")
                    return
                }
                self.postLog("⏯️ Scheduled block \"\(block.title)\" reached its end time — deactivating")
                self.focusModeController?.deactivate(source: .schedule)
            }
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        scheduledBlockEndTimers[block.id] = timer
    }

    /// Committed-session expiry (Group D): arm a 1-minute warning + a hard expiry
    /// for a committed FOCUS session (the session IS the commitment — Group C
    /// started it via FocusModeController.activate(... scheduledEndAt:)). Both
    /// timers are keyed by the live period id and re-check that the same period is
    /// still live + still `.focus` before acting, mirroring armScheduledBlockEndTimer.
    /// Re-arming first invalidates any prior timers for this id (the "+30" path
    /// keeps the same period id, so the stale expiry would otherwise fire at the
    /// OLD end and end the session early).
    @MainActor
    private func armSessionExpiryTimers(periodId: UUID, endAt: Date) {
        // Invalidate any prior timers for this period (re-arm on extend).
        committedSessionWarningTimers[periodId]?.invalidate()
        committedSessionWarningTimers[periodId] = nil
        committedSessionExpiryTimers[periodId]?.invalidate()
        committedSessionExpiryTimers[periodId] = nil

        let expiryInterval = endAt.timeIntervalSinceNow
        guard expiryInterval > 0 else {
            // End already passed — end the committed session now.
            postLog("⏱️ Committed session end already passed — ending now")
            endCommittedSession(periodId: periodId)
            return
        }

        // ── Warning timer at endAt - 60s ──
        let warnInterval = max(0, expiryInterval - 60)
        let warnTimer = Timer.scheduledTimer(withTimeInterval: warnInterval, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                self.committedSessionWarningTimers[periodId] = nil
                guard self.focusModeController?.state == .focus,
                      self.focusModeController?.currentPeriod?.id == periodId else {
                    self.postLog("⏱️ Warning timer fired but committed session \(periodId) no longer live — ignoring")
                    return
                }
                // Attach the pill "Keep going +30" affordance; the tick flips
                // isApproachingEnd true within the last 60s, which reveals the button.
                self.focusMonitor?.deepWorkTimerController?.setTimerExtend(
                    TimerExtendData(onKeepGoing: { [weak self] in
                        self?.startKeepGoingExtension()
                    })
                )
                self.postLog("⏱️ Committed session \(periodId) — 1-min warning, Keep going +30 offered")
            }
        }
        warnTimer.tolerance = 5
        RunLoop.main.add(warnTimer, forMode: .common)
        committedSessionWarningTimers[periodId] = warnTimer

        // ── Expiry timer at endAt ──
        let expiryTimer = Timer.scheduledTimer(withTimeInterval: expiryInterval, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                self.committedSessionExpiryTimers[periodId] = nil
                guard self.focusModeController?.state == .focus,
                      self.focusModeController?.currentPeriod?.id == periodId else {
                    self.postLog("⏱️ Expiry timer fired but committed session \(periodId) no longer live — ignoring")
                    return
                }
                self.endCommittedSession(periodId: periodId)
            }
        }
        expiryTimer.tolerance = 5
        RunLoop.main.add(expiryTimer, forMode: .common)
        committedSessionExpiryTimers[periodId] = expiryTimer
    }

    /// Committed-session expiry (Group D, D12): end a committed session AT its
    /// scheduledEndAt. Guarded — only acts if `periodId` is still the live `.focus`
    /// period. Deactivates with source `.manual` (the deactivate guard at
    /// FocusModeController only refuses `.schedule`-sourced deactivations, so a
    /// `.manual` end is always honored), then re-fires the wall immediately so it
    /// lands AT expiry instead of up to 60s later via the planless poll.
    @MainActor
    private func endCommittedSession(periodId: UUID) {
        guard focusModeController?.state == .focus,
              focusModeController?.currentPeriod?.id == periodId else {
            postLog("⏱️ endCommittedSession: \(periodId) no longer the live focus period — ignoring")
            return
        }
        // Clear any still-pending timers for this period (defensive).
        committedSessionWarningTimers[periodId]?.invalidate()
        committedSessionWarningTimers[periodId] = nil
        committedSessionExpiryTimers[periodId]?.invalidate()
        committedSessionExpiryTimers[periodId] = nil
        // Drop the pill's "+30" affordance before the session ends.
        focusMonitor?.deepWorkTimerController?.setTimerExtend(nil)

        postLog("⏱️ Committed session \(periodId) reached its end — deactivating + firing wall")
        focusModeController?.deactivate(source: .manual)
        // D12: land the wall AT expiry, not up to 60s later via the poll.
        focusMonitor?.fireHourlyWallNow()
    }

    /// Committed-session expiry (Group D): "Keep going +30" handler. Extends the
    /// live period by 30 min (preserving its id), re-arms the warning/expiry
    /// timers against the new end, and slides the pill countdown forward.
    @MainActor
    private func startKeepGoingExtension() {
        guard let period = focusModeController?.currentPeriod,
              let currentEnd = period.scheduledEndAt else {
            postLog("⏱️ Keep going +30: no committed session with an end to extend — ignoring")
            return
        }
        let newEnd = currentEnd.addingTimeInterval(30 * 60)
        guard let extended = focusModeController?.extendCurrentPeriod(toEnd: newEnd) else {
            postLog("⏱️ Keep going +30: extendCurrentPeriod returned nil — ignoring")
            return
        }
        armSessionExpiryTimers(periodId: extended.id, endAt: newEnd)
        let title = extended.intention ?? "Focus"
        focusMonitor?.deepWorkTimerController?.updateEndsAt(intention: title, endsAt: newEnd)
        postLog("⏱️ Committed session \(extended.id) extended +30 → \(newEnd)")
    }

    /// Entry point from ScheduleManager.onBlockChanged → `.focus`. Consults
    /// `BlockStartPolicy` with a FRESH activity reading and either auto-starts,
    /// shows the ask-to-start prompt, or skips.
    ///
    /// SCOPED to locally-scheduled WORK blocks only: it's called solely from
    /// the schedule callback's `.focus` branch. Bedtime is the sibling
    /// `.bedtime` branch (untouched). Cross-device / manual / puck activations
    /// reach FocusModeController.activate directly via FocusStatePoller /
    /// handleFocusModeToggle — they never pass through here.
    @MainActor
    private func handleScheduledFocusBlockStart(block: ScheduleManager.FocusBlock?) {
        guard let block = block else {
            // No backing block (shouldn't happen for .focus) — preserve the
            // legacy behavior rather than silently doing nothing.
            activateScheduledFocusSession(block: nil)
            return
        }

        // D3 title-leak fix (2026-07-02): the injected synthetic block backs an
        // ALREADY-RUNNING session — it exists purely so enforcement paths that
        // `guard let block = manager.currentBlock` have context. Re-activating
        // it round-tripped its fallback title ("Focus") into period.intention
        // (fabricating an intention for a title-less session → FIX A re-applied
        // the default blocklist) and leaked the synthetic end into
        // period.scheduledEndAt. The session already exists; there is nothing
        // to start. Real schedule blocks (id ≠ injected) proceed normally.
        guard FocusModeController.scheduleCallbackShouldStart(
            blockId: block.id,
            injectedFocusBlockId: scheduleManager?.injectedFocusBlock?.id,
            isSessionLive: focusModeController?.state == .focus
        ) else {
            postLog("⏯️ Block start: \"\(block.title)\" is the synthetic backing block for the live session — skipping re-activation (intention stays as declared)")
            return
        }

        // Honor an explicit Skip this run: don't re-prompt the same block.
        if skippedScheduledBlockIds.contains(block.id) {
            postLog("⏯️ Block start: \"\(block.title)\" was skipped — not re-prompting")
            return
        }

        let context = BlockStartContext(block: block, isUserActive: userIsActiveNow())
        let decision = activeBlockStartPolicy(for: context).decide(context)

        switch decision {
        case .autoStart:
            postLog("⏯️ Block start policy → autoStart (user active) for \"\(block.title)\"")
            activateScheduledFocusSession(block: block)
        case .prompt:
            postLog("⏯️ Block start policy → prompt (user away) for \"\(block.title)\"")
            presentScheduledStartPrompt(block: block)
        case .skip:
            // Not produced by the gentle policy in v1, but handled defensively.
            postLog("⏯️ Block start policy → skip for \"\(block.title)\"")
            skippedScheduledBlockIds.insert(block.id)
        }
    }

    /// Show the ask-to-start pill prompt and wire its three actions.
    @MainActor
    private func presentScheduledStartPrompt(block: ScheduleManager.FocusBlock) {
        guard let pill = focusMonitor?.deepWorkTimerController else {
            // No pill controller — fail toward the old behavior (start) rather
            // than silently leaving the user with no enforcement.
            activateScheduledFocusSession(block: block)
            return
        }
        // Cancel any pending snooze timer for this block — we're prompting now.
        snoozedScheduledBlockTimers[block.id]?.invalidate()
        snoozedScheduledBlockTimers[block.id] = nil

        let data = StartPromptData(
            blockTitle: block.title,
            onStart: { [weak self] in
                guard let self = self else { return }
                // The prompt WAS the start ceremony — suppress the legacy
                // start-ritual pill that activation would otherwise fan out to.
                self.focusMonitor?.suppressNextStartRitual()
                self.focusMonitor?.deepWorkTimerController?.dismiss()
                self.activateScheduledFocusSession(block: block)
            },
            onSnooze: { [weak self] in
                guard let self = self else { return }
                self.focusMonitor?.deepWorkTimerController?.dismiss()
                self.snoozeScheduledBlock(block)
            },
            onSkip: { [weak self] in
                guard let self = self else { return }
                self.focusMonitor?.deepWorkTimerController?.dismiss()
                self.skippedScheduledBlockIds.insert(block.id)
                self.postLog("⏯️ Block start: user skipped \"\(block.title)\"")
            }
        )
        pill.showStartPrompt(data: data)
    }

    /// Snooze 15: a one-shot timer that re-evaluates the policy for this same
    /// block in 15 minutes. If the user is active by then it auto-starts;
    /// otherwise it re-prompts. No-op if the block is no longer current when
    /// the timer fires (the day moved on).
    @MainActor
    private func snoozeScheduledBlock(_ block: ScheduleManager.FocusBlock) {
        postLog("⏯️ Block start: snoozed \"\(block.title)\" for 15 min")
        snoozedScheduledBlockTimers[block.id]?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: 15 * 60, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                self.snoozedScheduledBlockTimers[block.id] = nil
                // Only act if this block is still the current scheduled block
                // and a session isn't already running.
                guard self.scheduleManager?.currentBlock?.id == block.id else {
                    self.postLog("⏯️ Snooze fired but \"\(block.title)\" no longer current — ignoring")
                    return
                }
                guard self.focusModeController?.state != .focus else {
                    self.postLog("⏯️ Snooze fired but a session is already active — ignoring")
                    return
                }
                self.handleScheduledFocusBlockStart(block: block)
            }
        }
        timer.tolerance = 30
        snoozedScheduledBlockTimers[block.id] = timer
    }

    /// Turn the user-confirmed plan sessions into real scheduled Time Blocks.
    /// Each session's intentText becomes the block's `description` (drives AI
    /// relevance scoring). Blocks are .focusHours. The
    /// ScheduleManager.onBlockChanged wiring routes the now-current block
    /// through BlockStartPolicy (Slice C) — gentle ask-to-start unless the
    /// user is already active — and starts future ones at their scheduled time.
    @MainActor
    private func createScheduledBlocksFromPlan(_ sessions: [BackendClient.CoachPlanSession]) {
        guard let sm = scheduleManager else {
            postLog("🧭 Coach plan: schedule manager unavailable — cannot create blocks")
            return
        }
        var created = 0
        for s in sessions {
            // Compute end = start + duration, carrying minutes; clamp ≤ 23:59.
            let startTotal = s.startHour * 60 + s.startMinute
            let endTotal = min(startTotal + s.durationMinutes, 23 * 60 + 59)
            let endHour = endTotal / 60
            let endMinute = endTotal % 60
            let block = ScheduleManager.FocusBlock(
                id: UUID().uuidString.lowercased(),
                title: s.title,
                description: s.intentText,   // carries the AI-scoring intent
                startHour: s.startHour,
                startMinute: s.startMinute,
                endHour: endHour,
                endMinute: endMinute,
                blockType: .focusHours,
                ignoreProfile: false,
                intentionId: nil,
                intensity: .focusHours)
            sm.addBlock(block)
            created += 1
        }
        mainWindowController?.pushScheduleUpdate()
        postLog("🧭 Coach plan: created \(created) scheduled block(s) from confirmed day plan")
    }

    /// Coach-Period-Plan multi_day confirm. Create-or-update a Weekly Goal
    /// (Intention) for the plan's week, then create one DATED block per checked
    /// session, each bound to that goal.
    ///
    /// Dedup by (title, weekOf): if an active Intention with the same name + the
    /// same `week_of` already exists, we UPDATE it (don't duplicate). Otherwise
    /// we create a new one.
    ///
    /// DEADLINE STORAGE: `Intention` has no `deadline` field and we're not
    /// adding a backend migration tonight. We stash it in `outcome` as a clearly
    /// marked suffix ("[deadline: yyyy-MM-dd]") AND in a small local cache keyed
    /// by intentionId (`coach_goal_deadlines.json`) so Spec 4 reminders can read
    /// it without parsing prose. TODO: promote to a real backend column.
    @MainActor
    private func acceptMultiDayPlan(goal: BackendClient.CoachWeeklyGoal,
                                    why: String,
                                    monthlyGoalId: UUID?,
                                    sessions: [BackendClient.CoachPlanSession]) {
        // weekOf = Monday of the FIRST session's week (sessions are date-ordered
        // by the confirm UI). Fall back to today's week if no sessions.
        let weekRefDate = sessions.first?.date
        let weekOf = Self.mondayOfWeek(containing: weekRefDate)

        // Compose outcome: the user's "why" + a machine-readable deadline tag.
        let intent = why.isEmpty ? goal.why : why
        var outcomeText = intent
        if let dl = goal.deadline {
            let tag = "[deadline: \(dl)]"
            outcomeText = outcomeText.isEmpty ? tag : "\(outcomeText)\n\(tag)"
        }

        Task { [weak self] in
            guard let self = self else { return }

            // Dedup: find an active goal with the same name + same week.
            let existing = await IntentionStore.shared.active().first {
                $0.name.lowercased() == goal.title.lowercased() && $0.weekOf == weekOf
            }

            var resolvedGoalId: UUID? = nil
            do {
                if let ex = existing {
                    var upd = IntentionUpdatePayload(
                        name: ex.name,
                        description: ex.description,
                        colorHex: ex.colorHex,
                        icon: ex.icon,
                        macWebsites: ex.macWebsites,
                        macBundleIds: ex.macBundleIds,
                        iosAppTokensB64: ex.iosAppTokensB64,
                        iosCategoryTokensB64: ex.iosCategoryTokensB64,
                        version: ex.version)
                    upd.outcome = outcomeText
                    upd.status = .inProgress
                    upd.weeklyTargetHours = goal.targetHours
                    upd.intentText = String(intent.prefix(140))
                    upd.aiScoringEnabled = ex.aiScoringEnabled
                    upd.allowWebsites = ex.allowWebsites
                    upd.allowBundleIds = ex.allowBundleIds
                    upd.monthlyGoalId = monthlyGoalId ?? ex.monthlyGoalId
                    upd.weekOf = weekOf
                    let saved = try await IntentionStore.shared.update(id: ex.id, payload: upd)
                    resolvedGoalId = saved.id
                } else {
                    var payload = IntentionCreatePayload(
                        name: String(goal.title.prefix(60)),
                        description: nil,
                        colorHex: nil,
                        icon: nil,
                        macWebsites: [],
                        macBundleIds: [],
                        iosAppTokensB64: nil,
                        iosCategoryTokensB64: nil)
                    payload.outcome = outcomeText
                    payload.status = .inProgress
                    payload.weeklyTargetHours = goal.targetHours
                    payload.intentText = String(intent.prefix(140))
                    payload.aiScoringEnabled = true
                    payload.monthlyGoalId = monthlyGoalId
                    payload.weekOf = weekOf
                    let created = try await IntentionStore.shared.create(payload)
                    resolvedGoalId = created.id
                }
            } catch {
                self.postLog("🧭 Coach multi_day: weekly-goal create/update failed: \(error)")
            }

            // Persist the deadline locally keyed by goal id (Spec 4 reminders).
            if let gid = resolvedGoalId, let dl = goal.deadline {
                self.saveCoachGoalDeadline(goalId: gid, deadline: dl)
            }

            await MainActor.run {
                self.createDatedBlocksFromPlan(sessions, intentionId: resolvedGoalId)
                self.postLog("🧭 Coach multi_day: goal \(resolvedGoalId?.uuidString.prefix(8) ?? "nil") target \(goal.targetHours)h weekOf \(weekOf), \(sessions.count) session(s)")
            }
        }
    }

    /// Create one DATED block per session, bound to `intentionId`. Today's
    /// sessions go live immediately; future sessions are staged in
    /// ScheduleManager's future-blocks store and promoted on their day.
    @MainActor
    private func createDatedBlocksFromPlan(_ sessions: [BackendClient.CoachPlanSession],
                                           intentionId: UUID?) {
        guard let sm = scheduleManager else {
            postLog("🧭 Coach plan: schedule manager unavailable — cannot create dated blocks")
            return
        }
        for s in sessions {
            let startTotal = s.startHour * 60 + s.startMinute
            let endTotal = min(startTotal + s.durationMinutes, 23 * 60 + 59)
            let block = ScheduleManager.FocusBlock(
                id: UUID().uuidString.lowercased(),
                title: s.title,
                description: s.intentText,
                startHour: s.startHour,
                startMinute: s.startMinute,
                endHour: endTotal / 60,
                endMinute: endTotal % 60,
                blockType: .focusHours,
                ignoreProfile: false,
                intentionId: intentionId,
                intensity: .focusHours,
                date: s.date)
            sm.addBlock(block, onDate: s.date)
        }
        mainWindowController?.pushScheduleUpdate()
    }

    /// Monday (yyyy-MM-dd) of the ISO week containing `dateString` (or today if
    /// nil/unparseable). Used for an Intention's `weekOf`.
    static func mondayOfWeek(containing dateString: String?) -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone.current
        let base = dateString.flatMap { df.date(from: $0) } ?? Date()
        var cal = Calendar(identifier: .iso8601)
        cal.timeZone = TimeZone.current
        let comps = cal.dateComponents([.yearForWeekOfYear, .weekOfYear], from: base)
        let monday = cal.date(from: comps) ?? base
        return df.string(from: monday)
    }

    /// Local deadline cache (Spec 4). Keyed by intention id → "yyyy-MM-dd".
    private var coachGoalDeadlinesURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Intentional")
        return dir.appendingPathComponent("coach_goal_deadlines.json")
    }

    private func saveCoachGoalDeadline(goalId: UUID, deadline: String) {
        var map: [String: String] = [:]
        if let data = try? Data(contentsOf: coachGoalDeadlinesURL),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            map = decoded
        }
        map[goalId.uuidString] = deadline
        if let data = try? JSONEncoder().encode(map) {
            try? data.write(to: coachGoalDeadlinesURL)
        }
    }

    func startFocusSession(profileIds: [UUID], intention: String?, aiEnabled: Bool, triggeredByPuck: Bool) {
        // Pre-flight: don't engage if there's nothing to enforce. Without this
        // guard a no-profiles + no-intention call would still flip
        // focusModeController to .focus while applyFocusSession() bails on its
        // own guard, leaving the controller "on" with no actual enforcement.
        let hasIntention = intention != nil && !(intention!.isEmpty)
        if profileIds.isEmpty && !hasIntention {
            postLog("🎯 startFocusSession: no profiles + no intention — ignoring (would have been a phantom session)")
            return
        }
        let source: FocusModeController.ActivationSource = triggeredByPuck ? .puck : .manual
        focusModeController?.activate(intention: intention, source: source)
        applyFocusSession(profileIds: profileIds, intention: intention)
        postLog("🎯 Focus session started (profiles=\(profileIds.count), intention=\(intention ?? "none"), puck=\(triggeredByPuck))")
    }

    func applyFocusSession(profileIds: [UUID], intention: String?) {
        let merged = blockingProfileManager?.mergedBlockList(profileIds: profileIds)
        let domains = merged?.domains ?? []
        let appBundleIds = merged?.appBundleIds ?? []
        let hasProfiles = !profileIds.isEmpty && !domains.isEmpty
        let hasIntention = intention != nil && !intention!.isEmpty

        // Only enforce if there's something to enforce
        guard hasProfiles || hasIntention else {
            postLog("🎯 Focus session has no profiles and no intention — skipping enforcement")
            return
        }

        websiteBlocker?.updateDistractingSites(domains)
        focusMonitor?.distractingAppBundleIds = Set(appBundleIds)

        if hasIntention {
            let now = Date()
            let cal = Calendar.current
            // Bug #8: end the backing block at the period's scheduledEndAt /
            // floor end when present, instead of a blanket 23:59. For a plain
            // open-ended manual session (no end signal) it still falls back to
            // 23:59 — that's a genuinely open-ended floor, not a fake midnight end.
            let end = syntheticBlockEnd(for: focusModeController?.currentPeriod, now: now, cal: cal)
            let block = ScheduleManager.FocusBlock(
                id: UUID().uuidString.lowercased(),
                title: intention!,
                description: "",
                startHour: cal.component(.hour, from: now),
                startMinute: cal.component(.minute, from: now),
                endHour: end.hour,
                endMinute: end.minute,
                blockType: hasProfiles ? .deepWork : .focusHours
            )
            scheduleManager?.injectFocusSessionBlock(block)
        }
        focusMonitor?.onBlockChanged()
    }

    /// Inject a synthetic schedule block backing the current sessionless
    /// `.focus` period so the AI scoring + enforcement paths (which all
    /// `guard let block = manager.currentBlock`) have context to work with.
    /// Called from the onStateChanged `.off → .focus` site AND the boot
    /// reconcile (a restart mid-manual-session used to lose the block, so the
    /// pill died). No-op when a real schedule block is already current.
    /// Bug #8: the synthetic end is enforcement plumbing only — the pill renders
    /// from the Period (floor → count-up), never from this block's end time. When
    /// the period carries a `scheduledEndAt` (schedule-sourced) use it instead of
    /// a blanket 23:59; otherwise fall back to the floor end, then 23:59.
    func injectSyntheticBlockForCurrentPeriod() {
        guard scheduleManager?.currentBlock == nil else { return }
        let period = focusModeController?.currentPeriod
        let now = Date()
        let cal = Calendar.current
        let end = syntheticBlockEnd(for: period, now: now, cal: cal)
        let synthetic = ScheduleManager.FocusBlock(
            id: UUID().uuidString.lowercased(),
            title: period?.intention ?? "Focus",
            description: "",
            startHour: cal.component(.hour, from: now),
            startMinute: cal.component(.minute, from: now),
            endHour: end.hour, endMinute: end.minute,
            blockType: .focusHours,
            intentionId: period?.intentionId
        )
        scheduleManager?.injectFocusSessionBlock(synthetic)
        postLog("🎯 Injected synthetic block for sessionless .focus activation: \"\(synthetic.title)\" (ends \(end.hour):\(String(format: "%02d", end.minute)))")
    }

    /// Bug #8 (2026-06-17): resolve the backing synthetic block's end hour/minute
    /// WITHOUT the old blanket 23:59. Precedence:
    ///   1. period.scheduledEndAt — schedule-sourced session ends at the block end.
    ///   2. period.floorEndsAt    — open-ended manual session with a declared floor.
    ///   3. 23:59                  — genuinely open-ended session, no end signal.
    private func syntheticBlockEnd(for period: FocusModeController.Period?,
                                   now: Date,
                                   cal: Calendar) -> (hour: Int, minute: Int) {
        if let endAt = period?.scheduledEndAt, endAt > now {
            return (cal.component(.hour, from: endAt), cal.component(.minute, from: endAt))
        }
        if let floorEnd = period?.floorEndsAt, floorEnd > now {
            return (cal.component(.hour, from: floorEnd), cal.component(.minute, from: floorEnd))
        }
        return (23, 59)
    }

    /// THE single session-end path (Daily Focus C4, 2026-06-12). Every way a
    /// session ends — pill End button, post-floor clean-end card, dashboard
    /// toggle, menu/puck toggle — flows through here so end semantics can't
    /// drift apart again.
    ///
    /// What it does NOT do directly: post the backend stop. Deactivating fires
    /// focusModeController.onStateChanged's `.focus → .off` branch, which is
    /// the EXISTING single stop mechanism — it derives the session focus score
    /// off-main via SessionFocusScore.compute(sessionStart:) and POSTs
    /// /focus/toggle stop (focus_score, triggered_by "mac"). Posting a second
    /// stop here would double-stop and double-compute, so we deliberately
    /// don't.
    func endCurrentSession(reason: String) {
        guard let fmc = focusModeController, fmc.state != .off else { return }
        let period = fmc.currentPeriod

        // NOTE: the Daily Focus row stays "active" — several sessions can run
        // against one focus across the day (spec §1). "done" is an explicit
        // user action (later slice); "expired" is the day boundary.

        let minutes = period.map { Int(Date().timeIntervalSince($0.startedAt) / 60) } ?? 0
        // Triggers the onStateChanged fanout: backend stop POST (with score),
        // synthetic-block clear, enforcement teardown, pill dismissal.
        fmc.deactivate(source: .manual)
        postLog("🎯 endCurrentSession(\(reason)) — \(minutes) min counted")
    }

    func endFocusSession() {
        endCurrentSession(reason: "menu/puck toggle")

        // Fall back to always-active profiles (or empty if none)
        applyAlwaysActiveProfiles()

        scheduleManager?.clearInjectedFocusSessionBlock()
        focusMonitor?.stop()
        focusMonitor?.start()
        postLog("🎯 Focus session ended")
    }

    /// Enforce always-active profiles. Called on startup, after profile edits, and when focus sessions end.
    func applyAlwaysActiveProfiles() {
        let alwaysActive = blockingProfileManager?.alwaysActiveBlockList()
        let domains = alwaysActive?.domains ?? []
        let appBundleIds = alwaysActive?.appBundleIds ?? []
        websiteBlocker?.updateDistractingSites(domains)
        focusMonitor?.distractingAppBundleIds = Set(appBundleIds)
        postLog("🎯 Always-active enforcement: \(domains.count) domains, \(appBundleIds.count) apps")
    }

    /// POST /focus/toggle to the backend with X-Device-ID auth. Used by:
    /// - Mac dashboard toggle (manual)
    /// - Mac scheduler (when a focus block starts/ends)
    /// Local FocusModeController.activate/deactivate runs FIRST for instant
    /// feedback; this fires async to mirror the change to backend so other
    /// devices (iPhone, future) and the Mac's own poller see it. On failure
    /// the next poller tick reconciles (backend wins).
    func postFocusToggleToBackend(action: String, intentionId: UUID? = nil, focusScore: Double? = nil) {
        guard let deviceId = backendClient?.getDeviceId(),
              let url = URL(string: "https://api.intentional.social/focus/toggle") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Without intention_id the backend falls back to binding the session to the
        // account's earliest goal — hours_done then credits the wrong Weekly Goal.
        // Without triggered_by the backend records "puck" for Mac-originated sessions.
        var body: [String: Any] = ["action": action, "triggered_by": "mac"]
        if let intentionId = intentionId { body["intention_id"] = intentionId.uuidString }
        // B2: stop carries the session's derived focus score (0.0–1.0) so the
        // backend's focus_sessions row is the permanent record. nil = no sound
        // signal (key omitted; never fabricate).
        if let focusScore = focusScore {
            body["focus_score"] = (focusScore * 1000).rounded() / 1000
        }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        req.timeoutInterval = 5
        URLSession.shared.dataTask(with: req) { [weak self] _, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            if let error = error {
                self?.postLog("⚠️ /focus/toggle \(action) failed: \(error.localizedDescription)")
            } else if status >= 400 {
                self?.postLog("⚠️ /focus/toggle \(action) HTTP \(status)")
            } else {
                let scoreNote = focusScore.map { String(format: " (focus_score=%.3f)", $0) } ?? ""
                self?.postLog("🎯 /focus/toggle \(action) → backend OK\(scoreNote)")
            }
        }.resume()
    }

    // MARK: - R5: Allowance earn on session end

    /// Period of the running focus session, captured at activation (and at
    /// boot reconcile for disk-restored sessions). FocusModeController clears
    /// currentPeriod BEFORE notifying .off, so the earn path needs its own
    /// capture. One session keeps one period id across intention swaps.
    var pendingAllowanceEarnPeriod: FocusModeController.Period?

    /// Capped wall-clock minutes of the most-recently-ended focus session,
    /// stamped synchronously by `postAllowanceEarn` BEFORE the async /earn POST.
    /// Read by FocusMonitor.earnedMinutesForCelebration so the block-end card can
    /// show real earned-break minutes without racing the network round-trip.
    /// DISPLAY ONLY — does not feed the earn/spend math.
    var lastEndedSessionFocusedMinutes: Int = 0

    /// Wall-clock minutes cap for a single earn post — a stale 12h-TTL session
    /// must not credit unbounded allowance.
    private static let allowanceEarnCapMinutes = 480

    /// POST the ended session's focused minutes to /allowance/earn via
    /// RuleStore (server credits floor(focused/earn_rate), dedupes by
    /// session_id).
    ///
    /// "Focused minutes" here is the session's WALL-CLOCK length. Investigated
    /// alternatives (plan R5): the old EarnedBrowseManager per-block tick
    /// stats were dead behind its feature flag (the engine was deleted
    /// outright in R6) and TimeTracker only meters social-media platforms —
    /// wall clock is the only live, reliable signal today. AI scoring polices
    /// session quality per spec decision #2 ("any focus session earns").
    private func postAllowanceEarn(for period: FocusModeController.Period) {
        let rawMinutes = Int(Date().timeIntervalSince(period.startedAt) / 60.0)
        let focusedMinutes = min(rawMinutes, Self.allowanceEarnCapMinutes)
        lastEndedSessionFocusedMinutes = focusedMinutes
        guard focusedMinutes >= 1 else {
            postLog("⏳ Session ended under 1 min — no allowance earn")
            return
        }
        if rawMinutes > Self.allowanceEarnCapMinutes {
            postLog("⏳ Session length \(rawMinutes) min exceeds earn cap — crediting \(focusedMinutes) min")
        }
        let sessionId = period.id.uuidString
        Task { [weak self] in
            if let a = await RuleStore.shared.earn(focusedMinutes: focusedMinutes, sessionId: sessionId) {
                if a.deduped == true {
                    self?.postLog("⏳ Allowance earn deduped (session \(sessionId) already credited)")
                } else {
                    self?.postLog("⏳ Earned \(a.creditedMinutes ?? 0) allowance min (\(focusedMinutes) focused) — available now \(a.availableMinutes)")
                }
                // Backend is reachable — flush any earns that failed earlier.
                self?.retryPendingAllowanceEarns()
            } else {
                // The credit must survive the outage (and restarts) — persist
                // and replay later. Server dedupe by session_id makes the
                // replay idempotent.
                PendingAllowanceEarn.append(.init(
                    sessionId: sessionId, focusedMinutes: focusedMinutes, endedAt: Date()
                ))
                self?.postLog("⚠️ Allowance earn post failed (\(focusedMinutes) focused min, session \(sessionId)) — queued for retry")
            }
        }
    }

    /// Earn POSTs that failed (backend unreachable), persisted so the credit
    /// survives restarts. Mirrors the spend path's keep-pending-on-failure
    /// rule. Server-side dedupe by session_id makes replays safe (credit 0,
    /// deduped=true) — no client-side dedupe needed.
    private struct PendingAllowanceEarn: Codable {
        let sessionId: String
        let focusedMinutes: Int
        let endedAt: Date

        /// Entries past this age are dropped on every load — the file must
        /// not grow unbounded if the backend stays unreachable.
        static let maxAge: TimeInterval = 7 * 24 * 3600

        private static let lock = NSLock()
        private static let fileURL: URL = {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            let dir = support.appendingPathComponent("Intentional", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir.appendingPathComponent("pending_allowance_earns.json")
        }()

        static func append(_ entry: PendingAllowanceEarn) {
            lock.lock(); defer { lock.unlock() }
            saveLocked(loadLocked() + [entry])
        }

        static func snapshot() -> [PendingAllowanceEarn] {
            lock.lock(); defer { lock.unlock() }
            return loadLocked()
        }

        static func remove(sessionId: String) {
            lock.lock(); defer { lock.unlock() }
            saveLocked(loadLocked().filter { $0.sessionId != sessionId })
        }

        private static func loadLocked() -> [PendingAllowanceEarn] {
            guard let data = try? Data(contentsOf: fileURL),
                  let entries = try? JSONDecoder().decode([PendingAllowanceEarn].self, from: data)
            else { return [] }
            return entries.filter { Date().timeIntervalSince($0.endedAt) < maxAge }
        }

        private static func saveLocked(_ entries: [PendingAllowanceEarn]) {
            if entries.isEmpty {
                try? FileManager.default.removeItem(at: fileURL)
            } else if let data = try? JSONEncoder().encode(entries) {
                try? data.write(to: fileURL, options: .atomic)
            }
        }
    }

    /// Replay earns whose POST failed. Hooks: app launch (after RuleStore is
    /// wired + pulling) and after any successful earn (backend reachable
    /// again). Entries are removed only once the server acknowledges them.
    private func retryPendingAllowanceEarns() {
        let pending = PendingAllowanceEarn.snapshot()
        guard !pending.isEmpty else { return }
        postLog("⏳ Replaying \(pending.count) pending allowance earn(s)")
        Task { [weak self] in
            for entry in pending {
                guard let a = await RuleStore.shared.earn(
                    focusedMinutes: entry.focusedMinutes, sessionId: entry.sessionId
                ) else {
                    // Backend still unreachable — keep this and the rest for
                    // the next hook instead of hammering a dead connection.
                    self?.postLog("⏳ Pending earn replay failed (session \(entry.sessionId)) — kept for next attempt")
                    break
                }
                PendingAllowanceEarn.remove(sessionId: entry.sessionId)
                if a.deduped == true {
                    self?.postLog("⏳ Pending earn replay deduped (session \(entry.sessionId) already credited)")
                } else {
                    self?.postLog("⏳ Pending earn replayed: \(a.creditedMinutes ?? 0) min credited (\(entry.focusedMinutes) focused, session \(entry.sessionId)) — available now \(a.availableMinutes)")
                }
            }
        }
    }

    /// Apply the user's default blocking profile (the one with `isDefault: true`).
    /// Used by FocusModeController.onStateChanged when entering .focus from any path
    /// that doesn't explicitly select profiles (cross-device puck, schedule, manual
    /// dashboard toggle). Falls back to always-active if no default profile exists.
    func applyDefaultBlockingProfile() {
        guard let manager = blockingProfileManager,
              let defaultProfile = manager.profiles.first(where: { $0.isDefault }) else {
            postLog("🎯 No default blocking profile — falling back to always-active")
            applyAlwaysActiveProfiles()
            return
        }
        // R4(b): page state == enforced state. Session start must honor the
        // rule's enabled toggle AND any active snooze — previously this
        // filtered on `isDefault` only, so a rule the user switched OFF in the
        // Blocks tab was still applied as the session blocklist (research
        // §8.5 trap #1).
        if !defaultProfile.enabled {
            postLog("🎯 Default profile '\(defaultProfile.name)' is disabled — not applying (falling back to always-active)")
            applyAlwaysActiveProfiles()
            return
        }
        // (BlockRuleEnforcer is @MainActor; every applyDefaultBlockingProfile
        // call site runs on the main thread — onStateChanged fan-out, boot
        // reconcile — so assumeIsolated is safe and crash-loud if that drifts.)
        let snoozedIds = MainActor.assumeIsolated { BlockRuleEnforcer.shared.currentlySnoozedIds() }
        if snoozedIds.contains(defaultProfile.id) {
            postLog("🎯 Default profile '\(defaultProfile.name)' is snoozed — not applying (falling back to always-active)")
            applyAlwaysActiveProfiles()
            return
        }
        let merged = manager.mergedBlockList(profileIds: [defaultProfile.id])
        websiteBlocker?.updateDistractingSites(merged.domains)
        focusMonitor?.distractingAppBundleIds = Set(merged.appBundleIds)
        postLog("🎯 Default profile '\(defaultProfile.name)' applied: \(merged.domains.count) domains, \(merged.appBundleIds.count) apps")
    }

    /// Close-the-noise sweep at session start.
    ///
    /// Pipeline: resolve scope → read all browser tabs → three-tier decide →
    /// AI-batch the borderline tabs → stash (bookmarks folder + close tabs) →
    /// hide off-scope native apps via Cmd+H → persist SessionStash + push
    /// dashboard toast.
    ///
    /// Fire-and-forget from FocusModeController.onStateChanged on the
    /// .off → .focus transition. The `voiceIntent` + `intentionId` come from
    /// the new Period so we don't re-read state mid-flight.
    @MainActor
    func runCloseTheNoiseSweep(sessionId: String,
                               voiceIntent: String,
                               intentionId: UUID?) async {
        guard let storedAllowed = alwaysAllowedStore?.list,
              let stashStore = sessionStashStore,
              let blocker = websiteBlocker else {
            postLog("⚠️ Sweep skipped — stores not ready")
            return
        }

        // R6: ✅ allow rules are "never blocked, never swept" (spec) — union
        // them into the sweep's always-allowed input. Post-migration the
        // legacy store is empty and the rules ARE the allow list; pre-pull /
        // offline the cached mirror still serves. Schedule-active sets only
        // (a windowed ✅ outside its window doesn't protect).
        let ruleSets = RuleEnforcementMirror.shared.activeSets()
        let alwaysAllowed = AlwaysAllowedList(
            bundleIds: storedAllowed.bundleIds.union(ruleSets.allowedApps),
            domains: storedAllowed.domains.union(ruleSets.allowedSites)
        )

        // 0. Stage 1 prompt — forced declaration of intent before the sweep
        //    runs. Text-only v1. User can Skip to fall back to Intention's
        //    saved intentText.
        var intentionSavedText = ""
        var intentionOutcome = ""
        if let intentionId = intentionId,
           let intention = await IntentionStore.shared.intention(id: intentionId) {
            intentionSavedText = intention.intentText ?? ""
            intentionOutcome = intention.outcome ?? ""
        }
        let suggestedIntent = [voiceIntent, intentionSavedText].filter { !$0.isEmpty }.joined(separator: " — ")
        // D7: the "Before you start" prompt is opt-in. Off → same path as Skip
        // (Intention's saved intentText/outcome drive the sweep scope).
        let stageOneAnswer: StageOneAnswer
        if UserDefaults.standard.bool(forKey: "sessionStartPromptEnabled") {
            stageOneAnswer = await stageOneIntentController?.prompt(suggestedIntent: suggestedIntent) ?? .skipped
        } else {
            stageOneAnswer = .skipped
        }

        // 1. Resolve scope. Stage 1 user-typed answer (if any) takes priority;
        //    falls back to Intention's saved intentText + outcome + the
        //    schedule-derived intention title.
        var scope = ResolvedScope(domains: [], bundleIds: [], voiceIntent: "")
        if let stageOne = stageOneAnswer.combinedIntent {
            scope.voiceIntent = stageOne
            postLog("🧹 Stage 1: user answered (\(stageOne.count) chars)")
        } else {
            let parts = [voiceIntent, intentionSavedText, intentionOutcome].filter { !$0.isEmpty }
            scope.voiceIntent = parts.joined(separator: ". ")
            postLog("🧹 Stage 1: skipped — using Intention's intentText + outcome (\(scope.voiceIntent.count) chars)")
        }

        // 1b. Extract intent keywords (project domains, stems, named tools) so
        //     tabs that name those tokens get auto-kept without consulting the
        //     model. Solves the "model can't connect 'thebeseen.app' in intent
        //     with 'Resend - thebeseen.app · Domains' in title" plateau.
        scope.intentKeywords = IntentKeywordExtractor.extract(from: scope.voiceIntent)
        if !scope.intentKeywords.isEmpty {
            let kws = scope.intentKeywords.sorted().joined(separator: ", ")
            postLog("🧹   Intent keywords (auto-keep): \(kws)")
        }

        // 2. Active block-rule hosts + bundleIds (enabled + inside scheduled
        //    window if any). R4(b): also honor snoozes — the manager's
        //    activeBlocked* helpers check isCurrentlyActive only, so a snoozed
        //    rule used to stash tabs at session start (research §8.3).
        let sweepProfiles = (blockingProfileManager?.profiles ?? [])
            .filter { BlockRuleEnforcer.shared.isEffectivelyActive($0) }
        // R6: 🚫 rules (enabled + in-window) join the legacy profile hosts as
        // auto-stash inputs — post-migration the profiles are empty and the
        // rules carry this signal. ⏳ rules act as 🚫 during a session (spec),
        // so they pre-bucket as probably-close too; the user confirms in the
        // review modal before anything closes.
        let activeRuleHosts: Set<String> = Set(sweepProfiles.flatMap { $0.blockedDomains })
            .union(ruleSets.blockedSites).union(ruleSets.limitedSites)
        let activeRuleBundleIds: Set<String> = Set(sweepProfiles.flatMap { $0.blockedAppBundleIds })
            .union(ruleSets.blockedApps).union(ruleSets.limitedApps)

        // 3. Sweep browser tabs across every browser BrowserMonitor discovered
        //    at launch (Launch Services → LSCopyAllHandlersForURLScheme).
        //    No hardcoded list — Chromium-based browsers (Comet, Brave, Edge,
        //    Vivaldi, etc.) are picked up automatically.
        let allDiscoveredBrowsers = self.browserMonitor?.getAllBrowsers() ?? [:]
        // Filter to ONLY browsers that are currently running. Avoids macOS
        // popping a "Where is X?" dialog when AppleScript tries to address a
        // browser that's installed but not open — and an extra-nasty case
        // where Launch Services exposes nested sub-bundles (e.g. ChatGPT
        // Atlas's `com.openai.atlas.web` inside `/Applications/ChatGPT
        // Atlas.app/Contents/Support/...`) that AppleScript can't resolve by
        // name without prompting the user.
        let runningBundles: Set<String> = Set(
            NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier }
        )
        let discoveredBrowsers = allDiscoveredBrowsers.filter { runningBundles.contains($0.key) }
        let skippedNotRunning = allDiscoveredBrowsers.keys.filter { !runningBundles.contains($0) }
        if !skippedNotRunning.isEmpty {
            let joined = skippedNotRunning.sorted().joined(separator: ", ")
            postLog("🧹 Browsers discovered but not running (skipped): \(joined)")
        }
        // Never-hide set still uses the full discovered list so an off-scope
        // running browser doesn't get Cmd+H'd just because the sweep skipped
        // its tabs.
        let neverHideBrowsers: Set<String> = Set(allDiscoveredBrowsers.keys)
        postLog("🧹 Sweep starting. Scope: domains=\(scope.domains.count) bundleIds=\(scope.bundleIds.count) intent=\"\(scope.voiceIntent.prefix(120))\"")
        postLog("🧹   Always-allowed: \(alwaysAllowed.bundleIds.count) apps, \(alwaysAllowed.domains.count) domains")
        postLog("🧹   Active block rules: \(activeRuleHosts.count) hosts, \(activeRuleBundleIds.count) bundleIds")

        // ─── PHASE 1: COLLECT CANDIDATES ──────────────────────────────
        // Classify every running browser tab + every running native app
        // into review buckets (probablyKeep / borderline / probablyClose).
        // Do NOT act yet — we build the review-modal payload first.

        // Tab metadata we need for the eventual close/bookmark action,
        // keyed by URL (the modal speaks in URLs).
        struct TabAction {
            let info: WebsiteBlocker.AllTabsInfo
            let browserBid: String
            let appName: String
        }
        var tabActionByURL: [String: TabAction] = [:]
        var candidateItems: [SweepReviewItem] = []

        for (browserBid, browserInfo) in discoveredBrowsers {
            let appName = browserInfo.scriptName
            let allTabs = await blocker.readAllTabsAcrossWindows(forBundleId: browserBid, appName: appName)
            postLog("🧹   [\(browserInfo.name)] read \(allTabs.count) tab(s)")
            if allTabs.isEmpty { continue }

            // Pre-classify via the existing decideTab + intent-keyword gate.
            // Tabs that don't need the AI go straight into probably-keep or
            // probably-close. Tabs that DO need AI get scored next.
            var aiInput: [WebsiteBlocker.AllTabsInfo] = []
            var prebucket: [(WebsiteBlocker.AllTabsInfo, SweepReviewBucket)] = []
            var intentKeywordMatches = 0
            for t in allTabs {
                let host = URL(string: t.url)?.host ?? ""
                if host.isEmpty {
                    prebucket.append((t, .probablyKeep))  // empty host → keep
                    continue
                }
                let v = Sweeper.decideTab(host: host, isPinned: t.isPinned,
                                          blockedHosts: activeRuleHosts,
                                          scope: scope, alwaysAllowed: alwaysAllowed)
                switch v {
                case .keep:    prebucket.append((t, .probablyKeep))
                case .stash:   prebucket.append((t, .probablyClose))
                case .needsAI:
                    if scope.matchesIntentKeyword(host: host, url: t.url, title: t.title) {
                        prebucket.append((t, .probablyKeep))
                        intentKeywordMatches += 1
                    } else {
                        aiInput.append(t)
                    }
                }
            }
            postLog("🧹   [\(browserInfo.name)] pre-classified: probablyKeep=\(prebucket.filter { $0.1 == .probablyKeep }.count) (incl. \(intentKeywordMatches) intent-keyword) probablyClose=\(prebucket.filter { $0.1 == .probablyClose }.count) needsAI=\(aiInput.count)")

            // AI batch for the unclassified ones. We DO NOT act on the
            // verdict — we use it only to pre-fill the modal bucket.
            var aiVerdictByURL: [String: RelevanceScorer.TabVerdict] = [:]
            if !aiInput.isEmpty, let scorer = relevanceScorer {
                let intentForAI = scope.voiceIntent.isEmpty ? "Focused work session" : scope.voiceIntent
                let verdicts = await scorer.scoreTabBatch(
                    intent: intentForAI,
                    tabs: aiInput.map { ($0.title, $0.url) }
                )
                for (i, v) in verdicts.enumerated() where i < aiInput.count {
                    aiVerdictByURL[aiInput[i].url] = v
                }
                postLog("🧹   [\(browserInfo.name)] AI batch returned \(verdicts.count) verdict(s)")
            }

            // Build SweepReviewItems for every tab.
            for (t, prebkt) in prebucket {
                tabActionByURL[t.url] = TabAction(info: t, browserBid: browserBid, appName: appName)
                candidateItems.append(SweepReviewItem(
                    id: t.url,
                    title: t.title,
                    subtitle: t.url,
                    kind: .browserTab(originalURL: t.url,
                                      originalWindow: t.windowIndex,
                                      originalIndex: t.tabIndex,
                                      browserBundleId: browserBid),
                    bucket: prebkt,
                    aiConfidence: 100
                ))
            }
            for t in aiInput {
                tabActionByURL[t.url] = TabAction(info: t, browserBid: browserBid, appName: appName)
                let v = aiVerdictByURL[t.url]
                let bkt: SweepReviewBucket
                if let v = v {
                    if v.relevant && v.confidence >= 65 { bkt = .probablyKeep }
                    else if !v.relevant && v.confidence >= 65 { bkt = .probablyClose }
                    else { bkt = .borderline }
                } else {
                    bkt = .borderline
                }
                candidateItems.append(SweepReviewItem(
                    id: t.url,
                    title: t.title,
                    subtitle: t.url,
                    kind: .browserTab(originalURL: t.url,
                                      originalWindow: t.windowIndex,
                                      originalIndex: t.tabIndex,
                                      browserBundleId: browserBid),
                    bucket: bkt,
                    aiConfidence: v?.confidence ?? 0
                ))
            }
        }

        // Native apps — same pattern: classify, append to candidate list,
        // don't hide yet. Browsers are skipped entirely (containers).
        let ownBundleId = Bundle.main.bundleIdentifier ?? ""
        var appByBundleId: [String: NSRunningApplication] = [:]
        var skippedAsBrowser: [String] = []
        for app in NSWorkspace.shared.runningApplications {
            guard let bid = app.bundleIdentifier,
                  app.activationPolicy == .regular,
                  bid != ownBundleId else { continue }
            if neverHideBrowsers.contains(bid) {
                skippedAsBrowser.append(bid)
                continue
            }
            let v = Sweeper.decideApp(bundleId: bid,
                                      blockedBundleIds: activeRuleBundleIds,
                                      scope: scope, alwaysAllowed: alwaysAllowed)
            if v == .hide {
                appByBundleId[bid] = app
                candidateItems.append(SweepReviewItem(
                    id: "app:\(bid)",
                    title: app.localizedName ?? bid,
                    subtitle: bid,
                    kind: .nativeApp(bundleId: bid),
                    bucket: .probablyClose,
                    aiConfidence: 100
                ))
            }
        }
        if !skippedAsBrowser.isEmpty {
            postLog("🧹   Browsers spared from hide candidates: \(skippedAsBrowser.joined(separator: ", "))")
        }

        if candidateItems.isEmpty {
            postLog("🧹 Sweep: no candidates after classification — nothing to review")
            return
        }

        // ─── PHASE 2: REVIEW MODAL (unless user opted out) ────────────
        // Per CLAUDE.md "Hard-Won Lessons" #1, user confirms every
        // destructive action by default. The opt-out toggle is for
        // power users who have calibrated trust.
        let autoCloseWithoutReview = UserDefaults.standard.bool(forKey: "sweepAutoCloseWithoutReview")
        let result: SweepReviewResult
        if autoCloseWithoutReview {
            postLog("🧹 Skipping review modal — user opted in to auto-close")
            // Close every probably-close + borderline + app (mirrors the
            // modal's default checkbox state if user clicks straight through).
            let toClose = candidateItems.filter { item in
                if case .nativeApp = item.kind { return true }
                return item.bucket == .probablyClose || item.bucket == .borderline
            }
            result = SweepReviewResult(
                confirmedCloseTabs: toClose.filter {
                    if case .browserTab = $0.kind { return true } else { return false }
                },
                confirmedHideApps: toClose.filter {
                    if case .nativeApp = $0.kind { return true } else { return false }
                },
                cancelled: false,
                autoCloseNextTime: true
            )
        } else {
            postLog("🧹 Awaiting review modal — \(candidateItems.count) candidate(s)")
            result = await sweepReviewController?.present(
                items: candidateItems,
                intent: scope.voiceIntent
            ) ?? SweepReviewResult(
                confirmedCloseTabs: [], confirmedHideApps: [],
                cancelled: true, autoCloseNextTime: false
            )
        }

        // Persist the "skip next time" preference if user toggled it.
        if result.autoCloseNextTime != autoCloseWithoutReview {
            UserDefaults.standard.set(result.autoCloseNextTime, forKey: "sweepAutoCloseWithoutReview")
            postLog("🧹 sweepAutoCloseWithoutReview = \(result.autoCloseNextTime)")
        }

        if result.cancelled {
            postLog("🧹 Sweep cancelled by user — nothing closed")
            return
        }

        // ─── PHASE 3: ACT on user's confirmed selections ──────────────
        // Group tabs by browser so we batch one close-script per browser.
        var stashedTabs: [StashedTab] = []
        var bookmarksFolderName: String? = nil
        let stampedName = "Intentional / Stash \(SessionStashStore.timestampString())"
        var tabsByBrowser: [String: (appName: String, infos: [WebsiteBlocker.AllTabsInfo])] = [:]
        for item in result.confirmedCloseTabs {
            guard let action = tabActionByURL[item.id] else { continue }
            tabsByBrowser[action.browserBid, default: (action.appName, [])].infos.append(action.info)
        }

        for (browserBid, group) in tabsByBrowser {
            let appName = group.appName
            let infos = group.infos
            // Create the bookmarks folder once (first browser that needs it).
            if bookmarksFolderName == nil {
                bookmarksFolderName = await blocker.createBookmarkFolder(forBundleId: browserBid,
                                                                         appName: appName,
                                                                         name: stampedName)
            }
            if let folder = bookmarksFolderName {
                for info in infos {
                    await blocker.addBookmark(forBundleId: browserBid, appName: appName, folderName: folder,
                                              title: info.title, url: info.url)
                    stashedTabs.append(StashedTab(title: info.title,
                                                  url: info.url,
                                                  browserBundleId: browserBid,
                                                  originalWindow: info.windowIndex,
                                                  originalIndex: info.tabIndex))
                }
            } else {
                // Bookmarks unsupported (Safari) — still record for restore.
                for info in infos {
                    stashedTabs.append(StashedTab(title: info.title,
                                                  url: info.url,
                                                  browserBundleId: browserBid,
                                                  originalWindow: info.windowIndex,
                                                  originalIndex: info.tabIndex))
                }
            }
            let urls = Set(infos.map { $0.url })
            postLog("🧹   [\(browserBid)] closing \(urls.count) URL(s) per user confirmation")
            let actuallyClosed = await blocker.closeTabsByURL(urls, forBundleId: browserBid, appName: appName)
            postLog("🧹   [\(browserBid)] AppleScript closed \(actuallyClosed) tab(s)")
        }

        // Hide confirmed apps.
        var hiddenBundleIds: [String] = []
        for item in result.confirmedHideApps {
            if case .nativeApp(let bid) = item.kind, let app = appByBundleId[bid] {
                app.hide()
                hiddenBundleIds.append(bid)
            }
        }
        if !hiddenBundleIds.isEmpty {
            postLog("🧹   Hidden: \(hiddenBundleIds.joined(separator: ", "))")
        }

        // Persist + toast.
        let stash = SessionStash(sessionId: sessionId,
                                 createdAt: Date(),
                                 bookmarksFolderId: bookmarksFolderName,
                                 hiddenBundleIds: hiddenBundleIds,
                                 stashedTabs: stashedTabs)
        stashStore.save(stash)
        postLog("🧹 Sweep complete: closed \(stashedTabs.count) tab(s), hid \(hiddenBundleIds.count) app(s) — by user confirmation")
        mainWindowController?.pushSweepToast(stashedTabs: stashedTabs.count,
                                             hiddenApps: hiddenBundleIds.count,
                                             sessionId: sessionId)
    }

    /// Open the SwiftUI stash inspector for a given sessionId. No-op if the
    /// stash doesn't exist (e.g. already purged).
    func showStashInspector(sessionId: String) {
        guard let stash = sessionStashStore?.load(sessionId: sessionId) else {
            postLog("⚠️ showStashInspector: no stash found for session \(sessionId)")
            return
        }
        stashInspectorController?.show(stash: stash)
    }

    /// Reopen a single stashed tab in its original browser via AppleScript.
    func restoreSingleTab(_ tab: StashedTab, fromSession sessionId: String) {
        let script: String
        switch tab.browserBundleId {
        case "com.google.Chrome":
            script = "tell application \"Google Chrome\" to open location \"\(tab.url)\""
        case "company.thebrowser.Browser":
            script = "tell application \"Arc\" to open location \"\(tab.url)\""
        case "com.apple.Safari":
            script = "tell application \"Safari\" to open location \"\(tab.url)\""
        default:
            postLog("⚠️ restoreSingleTab: unknown browser \(tab.browserBundleId)")
            return
        }
        var err: NSDictionary?
        _ = NSAppleScript(source: script)?.executeAndReturnError(&err)
        if err == nil {
            postLog("↩️ Restored tab: \(tab.url)")
        } else if let err = err {
            let msg = err["NSAppleScriptErrorMessage"] as? String ?? "unknown"
            postLog("⚠️ restoreSingleTab AppleScript error: \(msg)")
        }
    }

    /// Reopen / unhide a previously-hidden app via NSWorkspace.
    func restoreSingleApp(bundleId: String, fromSession sessionId: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else {
            postLog("⚠️ restoreSingleApp: no URL for bundle \(bundleId)")
            return
        }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = false  // Don't steal focus from the active session
        NSWorkspace.shared.openApplication(at: url, configuration: cfg, completionHandler: nil)
        postLog("↩️ Restored app: \(bundleId)")
    }

    // Bulk-restore intentionally NOT implemented. Per the 2026-05-18 design
    // pivot, the OneTab-style pattern wins: stashed tabs live as a clickable
    // list (the StashInspectorWindow), and the user reopens individual items
    // they actually want. Mass-`open location` would auto-play every stashed
    // YouTube video / autoplay site at once and burn RAM. If we want lazy
    // bulk restore later, it needs to route through the Chrome extension
    // (chrome.tabs.create({ discarded: true })) — AppleScript has no
    // primitive for inactive/discarded tabs.

    #if DEBUG
    /// Debug-only manual trigger for the sweep. Bypasses the FocusModeController
    /// state gate. Bound to the menubar "Run Sweep Now (debug)" item.
    @objc func debugRunSweepNow() {
        postLog("🧹 [DEBUG] Manual sweep trigger via menubar")
        let sessionId = focusModeController?.currentPeriod?.id.uuidString ?? "debug-\(UUID().uuidString)"
        let voiceIntent = focusModeController?.currentPeriod?.intention ?? "Manual debug sweep"
        let intentionId = focusModeController?.currentPeriod?.intentionId
        Task { @MainActor in
            await self.runCloseTheNoiseSweep(sessionId: sessionId,
                                            voiceIntent: voiceIntent,
                                            intentionId: intentionId)
        }
    }

    /// Run the AI-scoring accuracy benchmark in BATCH mode (production path).
    @objc func debugRunSweepBenchmarkBatch() {
        postLog("📊 [DEBUG] Sweep benchmark — batch")
        Task { @MainActor in
            let bench = SweepBenchmark(appDelegate: self)
            await bench.runAll(mode: .batch)
        }
    }

    /// Run the same case in SINGLE mode — one prompt per tab. Slower but tests
    /// whether batching is what's hurting accuracy.
    @objc func debugRunSweepBenchmarkSingle() {
        postLog("📊 [DEBUG] Sweep benchmark — single-tab")
        Task { @MainActor in
            let bench = SweepBenchmark(appDelegate: self)
            await bench.runAll(mode: .single)
        }
    }

    /// Run BATCH mode on both Qwen3-4B AND Qwen3-8B back-to-back. Hot-swaps
    /// the loaded MLX model between the two. ~30s model-load overhead per
    /// swap, then the actual benchmarks. Final reports print side-by-side
    /// in the log so we can compare apples-to-apples on the same test case.
    @objc func debugRunSweepBenchmarkCompare() {
        postLog("📊 [DEBUG] Sweep benchmark — 4B vs 8B compare (batch mode)")
        Task { @MainActor in
            let bench = SweepBenchmark(appDelegate: self)
            await bench.runAll(mode: .batch, modelIds: [
                "mlx-community/Qwen3-4B-Instruct-2507-4bit",
                "mlx-community/Qwen3-8B-4bit"
            ])
            self.postLog("📊 [DEBUG] Sweep benchmark — compare complete")
        }
    }
    #endif

    func checkForActiveFocusSession() {
        guard let token = backendClient?.getAccessToken() else { return }
        guard focusModeController?.isOn != true else { return } // Already in a session

        #if DEBUG
        let urlString = "http://localhost:8000/focus/active"
        #else
        let urlString = "https://api.intentional.social/focus/active"
        #endif
        var request = URLRequest(url: URL(string: urlString)!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            guard let data = data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let active = json["active"] as? Bool, active else { return }
            let triggeredBy = (json["triggered_by"] as? String) ?? "puck"
            let sessionId = (json["session_id"] as? String) ?? ""

            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                // Puck-triggered sessions found on reconnect are now honored
                // (phone→Mac tie-in) and engage enforcement below.
                self.postLog("🔌 Found active focus session on reconnect — engaging enforcement (session=\(sessionId), triggeredBy=\(triggeredBy))")

                // Auto-engage with default profile + placeholder intention,
                // matching the WS-signal handler. Don't show the interactive
                // picker — the user expressed intent on the originating device
                // (their phone) and isn't here to click anything.
                self.dismissFocusStartOverlay()
                let defaultProfileIds = self.blockingProfileManager?.profiles
                    .filter { $0.isDefault }
                    .map { $0.id } ?? []
                let intention = "Focus session (recovered)"
                self.startFocusSession(
                    profileIds: defaultProfileIds,
                    intention: intention,
                    aiEnabled: false,
                    triggeredByPuck: false
                )
                if !sessionId.isEmpty {
                    self.focusWebSocketClient?.startHeartbeat(sessionId: sessionId)
                }
            }
        }.resume()
    }

    // MARK: - Bedtime → Pill bridge

    /// Drive the pill widget from BedtimeEnforcer state transitions.
    /// Wired in `applicationDidFinishLaunching` after the enforcer is
    /// created. Runs on the main queue (state transitions originate from
    /// the recalc tickTimer, which is a main-queue Timer).
    func handleBedtimeStateChange(from old: BedtimeState, to new: BedtimeState) {
        guard let pill = focusMonitor?.deepWorkTimerController else { return }

        switch new {
        case .inactive, .released:
            // Bedtime pill should go away. We only dismiss when the pill
            // is currently in a bedtime mode — otherwise we'd kill an
            // active deep-work / focus-hours timer that's unrelated.
            if let mode = pill.viewModel?.mode, mode == .bedtimeWindDown || mode == .bedtimeLocked {
                pill.dismiss()
            }

        case .windDown(let phase):
            guard let settings = bedtimeEnforcer?.currentSettings else { return }
            let cal = Calendar.current
            let now = Date()
            // Same logic as scheduleWindDownForTonight — the next bedtime
            // boundary on the user's wall clock.
            guard let candidate = cal.date(
                bySettingHour: settings.bedtimeStart.hour,
                minute: settings.bedtimeStart.minute,
                second: 0,
                of: now
            ) else { return }
            let nextBedtime = candidate > now
                ? candidate
                : (cal.date(byAdding: .day, value: 1, to: candidate) ?? candidate)
            let minutesUntil = max(1, Int((nextBedtime.timeIntervalSince(now) / 60).rounded()))

            // T-30 phase only allows minimize / push-10. Beyond that, the
            // user has to wait or ask partner — no escape.
            let allowMinimize = (phase == .t30)
            let push10Handler: (() -> Void)? = allowMinimize ? { [weak self] in
                self?.focusMonitor?.deepWorkTimerController?.minimize()
            } : nil

            pill.showBedtimeWindDown(
                minutesUntilBedtime: minutesUntil,
                bedtime: nextBedtime,
                allowMinimize: allowMinimize,
                onPush10: push10Handler,
                onAskPartner: nil
            )

        case .locked:
            guard let settings = bedtimeEnforcer?.currentSettings else { return }
            let cal = Calendar.current
            let now = Date()
            // Wake time on tomorrow's clock if bedtime crosses midnight,
            // else today.
            guard let candidate = cal.date(
                bySettingHour: settings.wakeTime.hour,
                minute: settings.wakeTime.minute,
                second: 0,
                of: now
            ) else { return }
            let wakeTime = candidate > now
                ? candidate
                : (cal.date(byAdding: .day, value: 1, to: candidate) ?? candidate)

            pill.showBedtimeLocked(wakeTime: wakeTime) { [weak self] in
                self?.openBedtimeUnlockRequestSheet()
            }
        }
    }

    /// Open the bedtime unlock-request sheet in a floating window.
    /// Hosts BedtimeUnlockRequestView in a SwiftUI NSHostingController.
    /// The window is reused across taps so multiple openings don't pile
    /// up (single source of truth — the underlying request flow is
    /// already idempotent, but window proliferation is a UX papercut).
    func openBedtimeUnlockRequestSheet() {
        if let existing = bedtimeUnlockWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let host = NSHostingController(rootView: BedtimeUnlockRequestView())
        let window = NSWindow(contentViewController: host)
        // D6: in solo mode the same sheet shows the emergency-unlock pane.
        window.title = AccountabilityMode.current() == .solo
            ? "Unlock tonight"
            : "Ask Partner to Unlock"
        window.styleMask = [.titled, .closable]
        window.level = .floating
        window.center()
        window.isReleasedWhenClosed = false
        // Track close so the next tap re-creates the window with fresh
        // state (slider snaps back to default 30 min, etc.).
        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            self?.bedtimeUnlockWindow = nil
        }
        bedtimeUnlockWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Spec 3 (May 2026): Hosts BedtimeUnlockRequestView in `.intentionStrictness`
    /// mode. Singleton window so the user can't open multiple. Closes when the
    /// request is verified or cancelled.
    var intentionStrictnessUnlockWindow: NSWindow?

    func openIntentionStrictnessUnlockSheet(
        intentionId: UUID,
        toPreset: StrictnessPreset,
        intentionName: String
    ) {
        if let existing = intentionStrictnessUnlockWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let kind: UnlockRequestKind = .intentionStrictness(
            intentionId: intentionId, toPreset: toPreset, intentionName: intentionName
        )
        let host = NSHostingController(rootView: BedtimeUnlockRequestView(kind: kind))
        let win = NSWindow(contentViewController: host)
        win.title = "Soften \(intentionName)"
        win.styleMask = [.titled, .closable]
        win.level = .floating
        win.setContentSize(NSSize(width: 460, height: 520))
        win.center()
        win.isReleasedWhenClosed = false
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        intentionStrictnessUnlockWindow = win
        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: win, queue: .main
        ) { [weak self] _ in
            self?.intentionStrictnessUnlockWindow = nil
        }
    }

    func postLog(_ message: String) {
        print(message)

        // Also write to log file for debugging
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let logPath = NSTemporaryDirectory() + "intentional-debug.log"

        // Log rotation: if file exceeds 50MB, rotate
        if let attrs = try? FileManager.default.attributesOfItem(atPath: logPath),
           let size = attrs[.size] as? Int,
           size > 50_000_000 {
            let oldPath = logPath + ".old"
            try? FileManager.default.removeItem(atPath: oldPath)
            try? FileManager.default.moveItem(atPath: logPath, toPath: oldPath)
        }

        "[\(timestamp)] \(message)\n".appendLine(to: logPath)

        NotificationCenter.default.post(
            name: NSNotification.Name("AppLogMessage"),
            object: nil,
            userInfo: ["message": message]
        )
    }
}

// Helper extension for file logging
extension String {
    func appendLine(to path: String) {
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            if let data = self.data(using: .utf8) {
                handle.write(data)
            }
            handle.closeFile()
        } else {
            // File doesn't exist, create it
            try? self.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }
}

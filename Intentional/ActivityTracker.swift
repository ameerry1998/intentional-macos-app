import AppKit
import CoreGraphics
import Foundation

/// AppKit glue for the all-day activity tracker. Senses the frontmost app /
/// browser host + idle state every 5s and feeds the three Foundation-only
/// pieces that do the real work:
///   - `ActivitySegmenter` → coalesces ticks into closed `ActivitySegment`s
///   - `ActivityLedger`    → durable JSONL store + range queries
///   - `DailyUsageRollup`  → live per-target seconds-today counters
///
/// THREADING: the segmenter and rollup are NOT thread-safe. All reads/writes
/// happen on the main thread. The 5s timer fires on the main runloop, and the
/// only off-main hop is `FocusMonitor.fetchTabInfoForTelemetry`, whose
/// completion fires on its AppleScript queue — we dispatch `record(...)` back
/// to main from there before touching the segmenter/rollup.
final class ActivityTracker {
    private let segmenter = ActivitySegmenter()
    let rollup = DailyUsageRollup()
    let ledger = ActivityLedger()
    private weak var appDelegate: AppDelegate?
    private weak var focusMonitor: FocusMonitor?
    private var timer: Timer?
    /// App Nap assertion. Without this, macOS throttles/suspends the background
    /// app's RunLoop timers — the 5s tick stops firing for MINUTES whenever
    /// Intentional is backgrounded (which is most of the time, since the user
    /// works in other apps), leaving multi-minute holes in the day. `.userInitiated`
    /// disables App Nap (keeps our timer firing) WITHOUT blocking system sleep.
    private var napAssertion: NSObjectProtocol?

    static let tickInterval: TimeInterval = 5
    /// No input for >= this → "Away". 5 minutes (not 60s) so reading a doc or
    /// watching a video through short input gaps still counts as time on the
    /// foreground app — the way RescueTime/Rize do it. A 60s threshold dropped
    /// all reading/watching time as "idle", which made hours look empty.
    static let idleThreshold: TimeInterval = 300
    /// Sentinel target for tracked away-time, shown as its own dim band.
    static let idleBundleId = "idle"

    init(appDelegate: AppDelegate?, focusMonitor: FocusMonitor?) {
        self.appDelegate = appDelegate
        self.focusMonitor = focusMonitor
    }

    func start() {
        ledger.pruneOlderThan(days: 90)
        let day = FocusModeController.todayLocalDateString()
        rollup.rebuild(fromTodaySegments: ledger.todaySegments(day: day), day: day)

        // Keep the 5s tick firing when backgrounded — otherwise App Nap suspends
        // it for minutes and the day is full of holes.
        napAssertion = ProcessInfo.processInfo.beginActivity(
            options: .userInitiated, reason: "Continuous activity tracking (5s tick)")

        let t = Timer(timeInterval: Self.tickInterval, repeats: true) { [weak self] _ in
            self?.tick()
        }
        t.tolerance = 1
        RunLoop.main.add(t, forMode: .common)
        timer = t
        appDelegate?.postLog("📊 ActivityTracker started (5s tick, App Nap disabled)")
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let a = napAssertion { ProcessInfo.processInfo.endActivity(a); napAssertion = nil }
        flushNow()
    }

    // MARK: - Sensing

    private func tick() {
        let now = Date()
        let idleSeconds = CGEventSource.secondsSinceLastEventType(
            .combinedSessionState,
            eventType: CGEventType(rawValue: ~0)!
        )
        let day = FocusModeController.todayLocalDateString()

        // Away: no input for >= threshold. Record it as its own tracked band
        // (instead of dropping the time) so each hour accounts for the full 60 min.
        if idleSeconds >= Self.idleThreshold {
            record(now: now, bundleId: Self.idleBundleId, appName: "Away", domain: nil, idle: false, day: day)
            return
        }

        let front = NSWorkspace.shared.frontmostApplication
        let bundleId = front?.bundleIdentifier
        let appName = front?.localizedName ?? bundleId ?? "unknown"

        let isBrowser = bundleId.map { focusMonitor?.isBrowserBundleId($0) ?? false } ?? false
        if isBrowser, let fm = focusMonitor {
            // Completion fires on FocusMonitor's AppleScript queue (off-main).
            // Hop back to main before touching the segmenter/rollup.
            fm.fetchTabInfoForTelemetry { [weak self] host, _ in
                DispatchQueue.main.async {
                    self?.record(now: now, bundleId: bundleId, appName: appName, domain: host, idle: false, day: day)
                }
            }
        } else {
            record(now: now, bundleId: bundleId, appName: appName, domain: nil, idle: false, day: day)
        }
    }

    /// Always called on the main thread.
    private func record(now: Date, bundleId: String?, appName: String, domain: String?, idle: Bool, day: String) {
        let obs = ActivityObservation(
            timestamp: now,
            bundleId: bundleId,
            appName: appName,
            domain: domain,
            idle: idle,
            category: nil
        )
        let closed = segmenter.ingest(obs)
        for seg in closed { ledger.append(seg) }
        // Don't spend rollup time on the away band — the per-site daily cap
        // counts active use only.
        if !idle, let bid = bundleId, bid != Self.idleBundleId {
            rollup.accrue(domain: domain, bundleId: bid, seconds: Self.tickInterval, day: day)
        }
    }

    private func flushNow() {
        let closed = segmenter.flush(now: Date())
        for seg in closed { ledger.append(seg) }
    }

    // MARK: - Queries (future per-site cap + UI)

    func secondsOnDomainToday(_ domain: String) -> TimeInterval {
        rollup.secondsToday(domain: domain, day: FocusModeController.todayLocalDateString())
    }

    func queryWindow(since: Date) -> [ActivitySegment] {
        ledger.segments(since: since)
    }
}

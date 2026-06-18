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

    static let tickInterval: TimeInterval = 5
    static let idleThreshold: TimeInterval = 60

    init(appDelegate: AppDelegate?, focusMonitor: FocusMonitor?) {
        self.appDelegate = appDelegate
        self.focusMonitor = focusMonitor
    }

    func start() {
        ledger.pruneOlderThan(days: 90)
        let day = FocusModeController.todayLocalDateString()
        rollup.rebuild(fromTodaySegments: ledger.todaySegments(day: day), day: day)

        let t = Timer(timeInterval: Self.tickInterval, repeats: true) { [weak self] _ in
            self?.tick()
        }
        t.tolerance = 1
        RunLoop.main.add(t, forMode: .common)
        timer = t
        appDelegate?.postLog("📊 ActivityTracker started (5s tick)")
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        flushNow()
    }

    // MARK: - Sensing

    private func tick() {
        let now = Date()
        let idleSeconds = CGEventSource.secondsSinceLastEventType(
            .combinedSessionState,
            eventType: CGEventType(rawValue: ~0)!
        )
        let idle = idleSeconds >= Self.idleThreshold
        let front = NSWorkspace.shared.frontmostApplication
        let bundleId = front?.bundleIdentifier
        let appName = front?.localizedName ?? bundleId ?? "unknown"
        let day = FocusModeController.todayLocalDateString()

        let isBrowser = bundleId.map { focusMonitor?.isBrowserBundleId($0) ?? false } ?? false
        if isBrowser, let fm = focusMonitor {
            // Completion fires on FocusMonitor's AppleScript queue (off-main).
            // Hop back to main before touching the segmenter/rollup.
            fm.fetchTabInfoForTelemetry { [weak self] host, _ in
                DispatchQueue.main.async {
                    self?.record(now: now, bundleId: bundleId, appName: appName, domain: host, idle: idle, day: day)
                }
            }
        } else {
            record(now: now, bundleId: bundleId, appName: appName, domain: nil, idle: idle, day: day)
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
        if !idle, let bid = bundleId {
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

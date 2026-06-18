# Activity Ledger + Live Daily Rollup — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:subagent-driven-development. Steps use checkbox (`- [ ]`) syntax.

**Goal:** Continuously record what app/site the user is on, as durable time-intervals (`{app, domain, start, end, category}`), queryable by arbitrary window (last 15 min / hour / day / week), AND maintain a live per-target "seconds today" rollup that a future per-site cap (e.g. Facebook ≤ 15 min/day) can read in O(1).

**Architecture (two layers, one sensing tick):**
- **Sensing:** a 5s tick (mirrors the existing allowance meter) reads `{frontmost bundleId, frontmost app name, active browser host, idle}`. Idle ticks accrue nothing.
- **Brain (pure, unit-tested):** `ActivitySegmenter` turns the observation stream into closed `ActivitySegment`s (close on target-change / idle / midnight); `DailyUsageRollup` keeps `[target → secondsToday]` live (incl. the open segment), resets at local midnight, rebuilds from the ledger on launch.
- **Durable store:** `ActivityLedger` appends closed segments to `activity_segments.jsonl` and answers window queries. Source of truth for history/charts + rollup rebuild.
- **Glue:** `ActivityTracker` (AppKit) owns the timer + sensing, feeds the brain, writes the ledger. Wired in `AppDelegate`.

**Out of scope (explicit follow-ons):** the chart UI, the Facebook cap enforcement, backend sync. This build exposes `rollup.secondsToday(domain:)` so the cap is a small later addition.

**Tech:** Swift, the repo's custom test harness (`swiftc` standalone, NOT XCTest — confirmed in Task 1 of the morning-gate plan). Pure modules must be Foundation-only so they compile standalone for tests.

---

## Key reuse facts (from the tracking audit, verified)
- Frontmost app: `NSWorkspace.shared.frontmostApplication` (bundleIdentifier, localizedName); change notification `NSWorkspace.didActivateApplicationNotification`.
- Active tab host: `FocusMonitor.readActiveTabInfo(for:)` / `fetchTabInfoForTelemetry` already read `(title, url, host)` per browser on a background AppleScript queue. Reuse a tab-host read; do NOT add a new AppleScript path.
- Browser set: `FocusMonitor.browserBundleIds` (static Set) tells us when the frontmost app is a browser (→ read host; non-browser → domain nil).
- Idle: `CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: ~0)` (FocusMonitor `systemIdleSeconds()`).
- Category (best-effort): the VLM describe path (`CoachTelemetry` description events) yields a category per screen. v1 attaches the **last known category** for a target if available, else nil. Do not block on it.
- Local-day string: `FocusModeController.todayLocalDateString()` (yyyy-MM-dd).
- Pattern to mirror: the allowance meter — `FocusMonitor.startAllowanceMeter()`, 5s `allowanceMeterInterval`, accrues `allowancePendingSpendSeconds`. We build the per-target analogue.

---

## Data model (shared)

```swift
struct ActivitySegment: Codable, Equatable {
    let bundleId: String          // frontmost app bundle id
    let appName: String           // localized app name
    let domain: String?           // browser host if a browser was frontmost, else nil
    let start: Date
    let end: Date
    var category: String?         // best-effort from VLM (work/communication/entertainment/shopping/neutral), else nil
    var durationSeconds: Double { end.timeIntervalSince(start) }

    /// Stable identity for "what am I on" — collapses consecutive same-target ticks.
    var targetKey: String { domain ?? bundleId }
}

/// One sensing observation (produced by the 5s tick).
struct ActivityObservation: Equatable {
    let timestamp: Date
    let bundleId: String?         // nil when nothing frontmost / unknown
    let appName: String
    let domain: String?
    let idle: Bool                // true when idle >= idleThreshold (don't accrue)
    var category: String?         // optional latest category for this target
}
```

---

## Task 1: `ActivitySegmenter` — pure segmentation state machine + tests

**Files:** Create `Intentional/ActivitySegmenter.swift` (Foundation-only); Test `IntentionalTests/ActivitySegmenterTests.swift`.

Behavior: fed observations in time order, it maintains an open segment and emits a closed `ActivitySegment` whenever the active target changes, the user goes idle, or the local day rolls over. `flush(now:)` closes any open segment (used at app quit / midnight).

- [ ] **Step 1: failing tests**

```swift
import XCTest
@testable import Intentional   // or the repo's harness equivalent — match Task-1-of-morning-gate style

final class ActivitySegmenterTests: XCTestCase {
    private func t(_ s: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(s)) }
    private func obs(_ sec: Int, _ bid: String?, _ domain: String? = nil, idle: Bool = false) -> ActivityObservation {
        ActivityObservation(timestamp: t(sec), bundleId: bid, appName: bid ?? "", domain: domain, idle: idle, category: nil)
    }

    func test_singleTarget_noCloseUntilChange() {
        let seg = ActivitySegmenter()
        XCTAssertTrue(seg.ingest(obs(0, "com.apple.Safari", "youtube.com")).isEmpty)
        XCTAssertTrue(seg.ingest(obs(5, "com.apple.Safari", "youtube.com")).isEmpty)
        // still open, nothing emitted
    }

    func test_targetChange_closesPriorSegment() {
        let seg = ActivitySegmenter()
        _ = seg.ingest(obs(0, "com.apple.Safari", "youtube.com"))
        _ = seg.ingest(obs(5, "com.apple.Safari", "youtube.com"))
        let closed = seg.ingest(obs(10, "com.apple.Safari", "github.com"))
        XCTAssertEqual(closed.count, 1)
        XCTAssertEqual(closed[0].domain, "youtube.com")
        XCTAssertEqual(closed[0].start, t(0))
        XCTAssertEqual(closed[0].end, t(10))   // ends at the moment the new target is observed
    }

    func test_idle_closesSegment_andResumesAsNew() {
        let seg = ActivitySegmenter()
        _ = seg.ingest(obs(0, "com.apple.Safari", "youtube.com"))
        let closedByIdle = seg.ingest(obs(10, "com.apple.Safari", "youtube.com", idle: true))
        XCTAssertEqual(closedByIdle.count, 1)
        XCTAssertEqual(closedByIdle[0].end, t(10))
        // active again → new segment opens, nothing emitted yet
        XCTAssertTrue(seg.ingest(obs(20, "com.apple.Safari", "youtube.com")).isEmpty)
    }

    func test_appChange_nonBrowser() {
        let seg = ActivitySegmenter()
        _ = seg.ingest(obs(0, "com.apple.Safari", "youtube.com"))
        let closed = seg.ingest(obs(7, "com.tinyspeck.slackmacgap", nil))
        XCTAssertEqual(closed.count, 1)
        XCTAssertEqual(closed[0].targetKey, "youtube.com")
    }

    func test_flush_closesOpenSegment() {
        let seg = ActivitySegmenter()
        _ = seg.ingest(obs(0, "com.apple.Safari", "youtube.com"))
        let flushed = seg.flush(now: t(30))
        XCTAssertEqual(flushed.count, 1)
        XCTAssertEqual(flushed[0].end, t(30))
        // flushing again closes nothing
        XCTAssertTrue(seg.flush(now: t(40)).isEmpty)
    }

    func test_dayRollover_closesAtBoundary() {
        let seg = ActivitySegmenter()
        // 23:59:50 → 00:00:10 next day should close the prior segment.
        let late = Date(timeIntervalSince1970: 1_000_000 - 10)
        let next = Date(timeIntervalSince1970: 1_000_000 + 10)
        _ = seg.ingest(ActivityObservation(timestamp: late, bundleId: "com.apple.Safari", appName: "Safari", domain: "youtube.com", idle: false, category: nil))
        let closed = seg.ingestForcingDayBoundaryCheck(prevDay: "2026-06-18", obs: ActivityObservation(timestamp: next, bundleId: "com.apple.Safari", appName: "Safari", domain: "youtube.com", idle: false, category: nil), newDay: "2026-06-19")
        XCTAssertEqual(closed.count, 1)
    }
}
```

- [ ] **Step 2: run, confirm fail.** (Use the repo's standalone `swiftc` harness — see how `MorningPlanCoverageTests`/`PlanCoverageCalc` are compiled & run; mirror exactly. If the project uses XCTest target wiring, follow that. Confirm the discovered harness style before writing the run command.)

- [ ] **Step 3: implement `ActivitySegmenter`** (Foundation-only, no AppKit):

```swift
import Foundation

final class ActivitySegmenter {
    private var open: (obs: ActivityObservation, start: Date)?
    private var currentDay: String?

    /// Local day string for a date. Injectable for tests via the explicit-day APIs below.
    private func dayString(_ date: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = .current
        return f.string(from: date)
    }

    /// Feed one observation. Returns any segments closed by this observation (0 or 1).
    @discardableResult
    func ingest(_ o: ActivityObservation) -> [ActivitySegment] {
        let day = dayString(o.timestamp)
        var closed: [ActivitySegment] = []

        // Day rollover closes the open segment at this observation's time.
        if let cur = currentDay, cur != day, let seg = closeOpen(at: o.timestamp) { closed.append(seg) }
        currentDay = day

        // Idle closes the open segment and opens nothing.
        if o.idle {
            if let seg = closeOpen(at: o.timestamp) { closed.append(seg) }
            return closed
        }

        // No usable target (nothing frontmost) → close, open nothing.
        guard o.bundleId != nil else {
            if let seg = closeOpen(at: o.timestamp) { closed.append(seg) }
            return closed
        }

        // Target change closes prior + opens new.
        if let cur = open {
            if targetKey(cur.obs) != targetKey(o) {
                if let seg = closeOpen(at: o.timestamp) { closed.append(seg) }
                open = (o, o.timestamp)
            } else {
                // same target: keep latest category if it arrived
                if cur.obs.category == nil, o.category != nil {
                    open = (ActivityObservation(timestamp: cur.obs.timestamp, bundleId: cur.obs.bundleId, appName: cur.obs.appName, domain: cur.obs.domain, idle: false, category: o.category), cur.start)
                }
            }
        } else {
            open = (o, o.timestamp)
        }
        return closed
    }

    /// Close any open segment at `now` (app quit / explicit flush).
    @discardableResult
    func flush(now: Date) -> [ActivitySegment] {
        if let seg = closeOpen(at: now) { return [seg] }
        return []
    }

    private func targetKey(_ o: ActivityObservation) -> String { o.domain ?? o.bundleId ?? "" }

    private func closeOpen(at end: Date) -> ActivitySegment? {
        guard let cur = open else { return nil }
        open = nil
        guard end > cur.start else { return nil }   // drop zero/negative
        return ActivitySegment(bundleId: cur.obs.bundleId ?? "", appName: cur.obs.appName,
                               domain: cur.obs.domain, start: cur.start, end: end, category: cur.obs.category)
    }

    // Test seam for the day-rollover case (explicit days, no clock dependency).
    func ingestForcingDayBoundaryCheck(prevDay: String, obs o: ActivityObservation, newDay: String) -> [ActivitySegment] {
        currentDay = prevDay
        // emulate that `open` exists from prevDay:
        if open == nil { open = (o, o.timestamp.addingTimeInterval(-20)) }
        return ingest(o)
    }
}
```
(If the test seam feels hacky, the implementer may refactor `dayString` to be an injectable closure and rewrite `test_dayRollover` accordingly — keep the *behavior* asserted: a day change closes the open segment. No placeholder.)

- [ ] **Step 4: run tests, all pass.**
- [ ] **Step 5: commit** `feat(activity): segmenter pure state machine + tests`.

---

## Task 2: `DailyUsageRollup` — live per-target seconds-today + tests

**Files:** Create `Intentional/DailyUsageRollup.swift` (Foundation-only); Test `IntentionalTests/DailyUsageRollupTests.swift`.

Responsibilities: (a) live-accrue seconds per target as ticks arrive (incl. the open sitting), (b) reset at local-day change, (c) rebuild from a set of segments (launch recovery), (d) O(1) `secondsToday(domain:)` / `secondsToday(bundleId:)`.

- [ ] **Step 1: failing tests**

```swift
final class DailyUsageRollupTests: XCTestCase {
    func test_accrue_perDomain() {
        let r = DailyUsageRollup()
        r.accrue(domain: "facebook.com", bundleId: "com.apple.Safari", seconds: 300, day: "2026-06-18")
        r.accrue(domain: "facebook.com", bundleId: "com.apple.Safari", seconds: 300, day: "2026-06-18")
        XCTAssertEqual(r.secondsToday(domain: "facebook.com", day: "2026-06-18"), 600, accuracy: 0.001)
    }
    func test_dayChange_resets() {
        let r = DailyUsageRollup()
        r.accrue(domain: "facebook.com", bundleId: "x", seconds: 600, day: "2026-06-18")
        XCTAssertEqual(r.secondsToday(domain: "facebook.com", day: "2026-06-19"), 0, accuracy: 0.001) // new day → 0
    }
    func test_rebuildFromSegments() {
        let r = DailyUsageRollup()
        let segs = [
            ActivitySegment(bundleId: "com.apple.Safari", appName: "Safari", domain: "facebook.com",
                            start: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSince1970: 300), category: nil),
            ActivitySegment(bundleId: "com.apple.Safari", appName: "Safari", domain: "facebook.com",
                            start: Date(timeIntervalSince1970: 600), end: Date(timeIntervalSince1970: 900), category: nil),
        ]
        r.rebuild(fromTodaySegments: segs, day: "2026-06-18")
        XCTAssertEqual(r.secondsToday(domain: "facebook.com", day: "2026-06-18"), 600, accuracy: 0.001)
    }
    func test_unknownDomain_zero() {
        let r = DailyUsageRollup()
        XCTAssertEqual(r.secondsToday(domain: "nope.com", day: "2026-06-18"), 0, accuracy: 0.001)
    }
}
```

- [ ] **Step 2: run, confirm fail.**
- [ ] **Step 3: implement** — internal `[day: [key: seconds]]`, `accrue` adds (resetting when `day` differs from stored), `secondsToday` returns 0 on day-mismatch or missing key, `rebuild` clears the day and sums segment durations by `targetKey` (and also by bundleId). Maintain BOTH a domain map and a bundleId map.
- [ ] **Step 4: run, pass.**
- [ ] **Step 5: commit** `feat(activity): live daily usage rollup + tests`.

---

## Task 3: `ActivityLedger` — durable append-only store + window query

**Files:** Create `Intentional/ActivityLedger.swift`.

- [ ] **Step 1:** Implement append + query against `~/Library/Application Support/Intentional/activity_segments.jsonl` (one JSON `ActivitySegment` per line, ISO timestamps via a shared encoder).
  - `append(_ segment: ActivitySegment)` — serialize one line, append (same pattern as `relevance_log.jsonl` persistence in FocusMonitor; reuse that file-append approach).
  - `segments(since: Date, until: Date = .distantFuture) -> [ActivitySegment]` — read file, decode lines, filter by `end > since && start < until`.
  - `todaySegments(day: String) -> [ActivitySegment]` — convenience for rollup rebuild.
  - `totalsByDomain(since:until:) -> [String: TimeInterval]` and `totalsByApp(...)` — aggregate helper for charts/queries.
  - `pruneOlderThan(days: Int)` — drop lines older than N days (default 90); run once on launch.
- [ ] **Step 2:** A small standalone test (round-trip append → query window → totals) using a temp file path injected via the initializer (`init(fileURL:)`). Run via the repo harness.
- [ ] **Step 3: commit** `feat(activity): durable jsonl ledger + window queries`.

---

## Task 4: `ActivityTracker` glue (5s tick sensing) + AppDelegate wiring

**Files:** Create `Intentional/ActivityTracker.swift`; modify `Intentional/AppDelegate.swift` (init + start).

- [ ] **Step 1:** Implement `ActivityTracker`:
  - Holds `ActivitySegmenter`, `DailyUsageRollup`, `ActivityLedger`; weak `appDelegate` / `focusMonitor`.
  - On `start()`: `pruneOlderThan(90)`, then `rollup.rebuild(fromTodaySegments: ledger.todaySegments(day:))`, then start a **5s repeating timer** (mirror `allowanceMeterInterval`; `RunLoop.main.add(_, forMode: .common)`, tolerance 1s).
  - Each tick (`sample()`):
    1. `idle = focusMonitor.systemIdleSecondsPublic() >= 60` (expose a tiny public accessor on FocusMonitor, or read `CGEventSource` directly here).
    2. `front = NSWorkspace.shared.frontmostApplication`; bundleId + localizedName.
    3. If `front` is a browser (`FocusMonitor.browserBundleIds.contains(bundleId)`), read host via `focusMonitor.fetchTabInfoForTelemetry { host, _ in … }` (async on the AppleScript queue) — build the observation in that callback; else domain = nil and build synchronously.
    4. Build `ActivityObservation(timestamp: Date(), …)`; `let closed = segmenter.ingest(obs)`; append each closed seg to the ledger; and **accrue the live tick**: if `!idle`, `rollup.accrue(domain: obs.domain, bundleId: obs.bundleId, seconds: 5, day: today)`.
    5. Category best-effort: keep a `[targetKey: String]` cache updated from the VLM describe path if cheaply available; attach to the observation. If wiring that is non-trivial, ship category = nil for v1 and note it (follow-on).
  - On `applicationWillTerminate` (or a `stop()`), `segmenter.flush(now:)` → append closed seg.
  - Expose for the future cap: `func secondsOnDomainToday(_ domain: String) -> TimeInterval` (delegates to rollup) and `func queryWindow(since:) -> [ActivitySegment]` (delegates to ledger).
- [ ] **Step 2:** Wire in `AppDelegate`: declare `var activityTracker: ActivityTracker?`, init it after `focusMonitor` exists, call `start()`. Add a one-line `postLog` on start. Hook `stop()`/flush in the existing terminate path.
- [ ] **Step 3:** Build (`xcodebuild … Debug build` → BUILD SUCCEEDED; SourceKit "Cannot find type" noise is expected).
- [ ] **Step 4: commit** `feat(activity): 5s sensing tracker → segmenter+rollup+ledger, wired in AppDelegate`.

---

## Task 5: Real verification (prove segments accrue) — host-safe

**This is read-only/log-based, no GUI takeover, so it can run on the host** (unlike the morning gate). Plan:
- [ ] Launch the dev build (`./scripts/dev-launch.sh`).
- [ ] Drive normal usage for a few minutes (switch between a browser on 2–3 sites and a native app), then read `activity_segments.jsonl` and confirm: segments exist with correct `{bundleId, domain, start, end}`, durations are sane, idle gaps aren't counted, and `totalsByDomain` over the last 15 min matches what you actually did.
- [ ] Confirm the rollup rebuilds correctly after a relaunch (today's total survives restart).
- [ ] Capture the JSONL excerpt + a totals query as evidence. Write a short results note.

---

## Self-review checklist
- **Schema** is `{bundleId, appName, domain, start, end, category}` (is-distraction dropped, per decision).
- **Two layers present:** ledger (durable, query) + rollup (live, O(1), midnight reset, rebuild-on-launch). Cap reads `secondsOnDomainToday`.
- **Pure brain is unit-tested** (segmenter + rollup), glue is thin (tracker), mirroring the PlanCoverageCalc separation that compiled & tested cleanly.
- **Reuses existing sensing** (frontmost app, `fetchTabInfoForTelemetry`, `browserBundleIds`, idle) — no new AppleScript path.
- **Follow-ons noted:** chart UI, Facebook cap enforcement, backend sync, robust category.

# Activity Timeline UI — Day rail + Week heat-grid (Implementation Plan)

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:subagent-driven-development. Steps use checkbox (`- [ ]`).

**Goal:** Surface the already-built activity ledger in the dashboard's Schedule view, matching the approved mockup `docs/activity-timeline-v4-day-week.html`:
- **Day view:** a thin side rail next to the hour grid; **each hour is ONE solid color** on a green→red on-task spectrum (idle = faint). Planned blocks sit beside it. Click an hour → side panel with per-site **aggregate minutes**.
- **Week view:** a green→red **heat-grid** (7 days × hours), each cell one solid color = that hour's on-task score; per-day focused totals; click a cell → that hour's site breakdown.

**Reuses (already built + tested):** `ActivityLedger` (`segments(since:until:)`, `totalsByDomain`), `DailyUsageRollup`, `ActivityTracker` (`appDelegate.activityTracker`). Schema `ActivitySegment {bundleId, appName, domain, start, end, category}`.

**Key honesty constraint:** segments store `category = nil` today (VLM category not yet wired). So the green→red on-task score must be computed at QUERY time from signals we actually have. v1 classification source (documented, in priority order): **rules** (🚫/⏳ limited → off-task; ✅/goal-allowed → on-task) via `RuleEnforcementMirror`, then a small **known-distracting domain list**, else **neutral**; `idle`/no-domain segments are faint. (When VLM category later lands on segments, the classifier upgrades to use it — leave the seam.) Do NOT invent an on-task signal we don't have; color must mean something real.

---

## Task 1: `SegmentClassifier` — segment → on-task score (pure, TDD)

**Files:** `Intentional/SegmentClassifier.swift` (Foundation-only); test mirrors `IntentionalTests/ActivitySegmenterTests.swift` standalone harness.

- [ ] Define:
```swift
enum OnTask { case onTask, neutral, offTask, idle }   // idle = away / no domain
struct ClassifierInputs {
    var blockedDomains: Set<String> = []     // 🚫 + ⏳ sites (off-task)
    var allowedDomains: Set<String> = []      // ✅ + goal-allow (on-task)
    var knownDistracting: Set<String> = []    // curated fallback (youtube, x, reddit, instagram, tiktok, facebook…)
    var knownProductive: Set<String> = []     // optional curated (github, leetcode, docs.google…)
}
enum SegmentClassifier {
    /// 0.0 (off-task/red) … 1.0 (on-task/green); nil = idle/faint.
    static func score(_ seg: ActivitySegment, _ inp: ClassifierInputs) -> Double?
    static func bucket(_ seg: ActivitySegment, _ inp: ClassifierInputs) -> OnTask
}
```
Logic: no `domain` (native app) → score from app heuristics or neutral 0.5; domain in allowed → 1.0; in blocked or knownDistracting → 0.05; in knownProductive → 0.95; else neutral 0.5. `bundleId`/`appName == "idle"` or empty → nil (idle). Precedence: allowed beats blocked (matches `EnforcementResolver`).
- [ ] **Hour aggregate:** `static func hourScore(_ segs: [ActivitySegment], _ inp) -> (score: Double?, focusedSec: Double, activeSec: Double)` — active = non-idle seconds; score = Σ(score·sec)/activeSec (nil if no active). This is the single color per hour.
- [ ] Tests: allowed→1, blocked→0, knownDistracting→0, unknown→0.5, idle→nil, hourScore weights by duration, all-idle hour→nil. ~7 cases. Run via swiftc, add to pbxproj.
- [ ] Commit `feat(timeline): segment on-task classifier + tests`.

## Task 2: Aggregation + `GET_ACTIVITY_TIMELINE` bridge

**Files:** `Intentional/MainWindow.swift` (new message), maybe a small `ActivityTimelineQuery.swift` for the shaping.

- [ ] Add a query that builds the dashboard payload from `appDelegate.activityTracker.ledger` + `SegmentClassifier` (feed it `RuleEnforcementMirror.shared.activeSets()` for blocked/allowed + a `knownDistracting`/`knownProductive` constant list):
```
{
  day: { date, hours: [{ hour, score|null, focusedMin, activeMin,
                          items: [{name, kind, minutes}] }], focusedMin, onTaskPct },
  week: { days: [{ label, date, focusedMin,
                   hours: [{ hour, score|null, items:[…] }] }] }
}
```
  - Day = today's segments grouped by hour (use a working window, e.g. 6 AM–midnight, but only render hours with activity or within wake→bedtime — reuse `BedtimeSettings` if cheap, else 7 AM–11 PM).
  - Week = last 7 local days (Mon–Sun of the current week), same per-hour shaping.
  - `items` per hour: aggregate by domain (fallback appName) summing minutes, sorted desc; include an `idle` rollup.
- [ ] Add `case "GET_ACTIVITY_TIMELINE"` in the MainWindow message dispatcher → builds payload → `callJS("window._activityTimeline && window._activityTimeline(\(json))")`. Mirror an existing GET_* handler for the plumbing.
- [ ] Manual sanity: log the payload for today; confirm numbers match `ledger.totalsByDomain`.
- [ ] Commit `feat(timeline): GET_ACTIVITY_TIMELINE bridge (day + week aggregates)`.

## Task 3: Dashboard UI — Day rail + Week heat-grid in the Schedule view

**Files:** `Intentional/dashboard.html` (Schedule section: the Day/Week toggle already exists; the calendar grid already renders hours + blocks).

- [ ] On entering the Schedule view (and on Day/Week toggle), `sendMessage({type:'GET_ACTIVITY_TIMELINE'})`; implement `window._activityTimeline(data)` to render.
- [ ] **Day:** inject a thin rail column to the LEFT of the existing planned-block lane, aligned to the same hour rows. Each hour cell = one solid color via the same green→red interpolation as the mockup (`spectrum(score)`, faint when score==null). Click an hour → render the side panel breakdown (reuse mockup markup). Use `.ns-modal`/inline panel patterns — NO `prompt/alert/confirm` (WKWebView drops them).
- [ ] **Week:** when Week is active, render the heat-grid (7 cols × hour rows, solid color per cell, per-day focused totals, click → breakdown) in the schedule area. Match the mockup's CSS (port the classes/colors).
- [ ] Reuse the exact palette + `spectrum()` from `docs/activity-timeline-v4-day-week.html` so production matches the approved look.
- [ ] Commit `feat(timeline): Day rail + Week heat-grid in Schedule view`.

## Task 4: Verification

- [ ] **Host-safe:** seed a known `activity_segments.jsonl`, call the query, assert the payload's hour scores + breakdowns match the seed (a small standalone harness over `ActivityTimelineQuery` + `SegmentClassifier` + `ActivityLedger`).
- [ ] **VM (rendered UI):** launch the dev build in the Tart VM, open Schedule, confirm the Day rail colors + Week heat-grid render and clicking an hour shows the right sites. Screenshot evidence. (UI render in the app → VM, per test-in-VM rule.)
- [ ] Update `docs/features/` (new `activity-timeline.md`) + the docs index card. Commit.

---

## Self-review checklist
- Color means something real (rule/curated classification), not a synthetic score; VLM-category seam left for later.
- Day = one solid color per hour; Week = one solid color per cell; details only on click (matches approved mockup, not the rejected multi-segment v1).
- Read-only: this feature only READS the ledger + rules — it does not touch session lifecycle (no conflict with the bounded-sessions work) or enforcement.
- WKWebView rules respected (no prompt/alert; HTML modals/panels).
- Palette/spectrum ported verbatim from `activity-timeline-v4-day-week.html`.

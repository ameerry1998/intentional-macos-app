# Handoff — Per-Site Time Limits + Day-Tracking UI

Paste-ready brief for the agent picking up website time-limits + "how I spent my day" tracking. Written 2026-06-18 on branch `feat/coach-period-plan`.

---

## What you're building
1. **Per-site daily time caps** — e.g. "Facebook ≤ 15 min/day": when a site's usage today crosses its limit, block it for the rest of the day.
2. **Day-tracking UI** — a chronological view of how the day was spent per site/app ("YouTube 9:07–9:12, then 11:13–11:17"), queryable by last 15 min / hour / day / week.

## CRITICAL: the data foundation already exists — DO NOT rebuild it
Earlier in this session we built and committed (all unit + integration tested, app builds clean) the **activity ledger subsystem**. Read `docs/superpowers/plans/2026-06-18-activity-ledger.md` and `docs/overnight-run-2026-06-18.md` first. Files:

- **`Intentional/ActivitySegmenter.swift`** — pure state machine: a stream of observations → closed `ActivitySegment {bundleId, appName, domain, start, end, category}`. Closes a segment on app/site change, idle, or midnight.
- **`Intentional/DailyUsageRollup.swift`** — live per-domain/per-app **"seconds today"** counter. Resets at local midnight, rebuilds from the ledger on launch. **This is the O(1) counter your cap reads.**
- **`Intentional/ActivityLedger.swift`** — durable append-only `~/Library/Application Support/Intentional/activity_segments.jsonl` + window queries: `segments(since:until:)`, `todaySegments(day:)`, `totalsByDomain(since:until:)`, `totalsByApp(...)`, `pruneOlderThan(days:)`.
- **`Intentional/ActivityTracker.swift`** — 5s sensing tick (frontmost app/host/idle, reuses `FocusMonitor.fetchTabInfoForTelemetry` + `isBrowserBundleId` + CGEventSource idle), feeds segmenter+rollup+ledger. Wired in `AppDelegate` (init/start at ~745, stop at ~1467). **`appDelegate.activityTracker`** is the handle.

**The API you build on (already exposed on `ActivityTracker`):**
- `secondsOnDomainToday(_ domain: String) -> TimeInterval` — for the cap.
- `queryWindow(since: Date) -> [ActivitySegment]` — for the timeline UI.
- plus `ledger.totalsByDomain(since:until:)` for chart aggregates.

**Architecture decision (locked):** two layers off ONE sensing tick — durable **ledger** (history/charts) + live **rollup** (the cap's O(1) counter). Schema is `{bundleId, appName, domain, start, end, category}` (no `is-distraction` — dropped). Idle time is excluded. See `docs/AI_MODEL_CONSOLIDATION_DECISION.md` for why the VLM category is best-effort (currently segments store `category = nil`; wiring the Qwen3-VL category into the open segment is an open follow-on you may want for the UI).

## The cap — how to wire it into enforcement (don't reinvent the gate)
The app ALREADY has the exact pattern for "this site is over its limit → block it," via the shared allowance:
- `AllowanceBalance.shared.isExhausted` → feeds `EnforcementResolver.Inputs.allowanceExhausted` → the resolver gates ⏳ (limited) sites as blocked → `WebsiteBlocker`'s 0.5s sweep walls them (redirects the tab to `focus-blocked.html`) and `FocusMonitor`'s allowance meter walls limited apps.

**IMPORTANT:** that allowance is a **single shared pool**, NOT per-site. Per-site caps are a NEW concept. The clean approach (mirror the allowance pattern, per-domain):
1. A cap-rule config: `{ target: "facebook.com", dailyLimitSeconds: 900 }` (decide where it lives — likely extend the existing `RuleStore`/rules, which already model per-target site rules with treatments 🚫/⏳/✅).
2. A small evaluator that, on each enforcement pass, computes the set of domains where `activityTracker.secondsOnDomainToday(domain) >= limit` → an **"over-cap" domain set**.
3. Feed that set into `EnforcementResolver` (add an input like `overCapDomains: Set<String>`, gated like `allowanceExhausted`) so `WebsiteBlocker.effectiveBlockedDomains` includes over-cap domains. Reuse the existing `focus-blocked.html` interstitial.
Read `docs/features/rules.md` + `Intentional/EnforcementResolver.swift` + `Intentional/WebsiteBlocker.swift` (`effectiveBlockedDomains` ~57) + `Intentional/RuleStore.swift` before designing.

## Hard constraints / gotchas (these will bite you)
- **Tests:** the `Intentional` scheme is NOT wired for XCTest. Tests are standalone `swiftc` harnesses (`@main struct … { static func main() }`, own `assert`-style checks). Copy the style of `IntentionalTests/ActivitySegmenterTests.swift`.
- **Build truth:** `xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build` is the only build truth. **SourceKit "Cannot find type AppDelegate/…" diagnostics are known false noise — ignore them.** New `.swift` files must be added to `project.pbxproj` (mirror how ActivitySegmenter.swift was added — PBXFileReference + PBXBuildFile + Sources phase + group).
- **GUI/behavior verification runs in the Tart VM, NEVER the host** (full-screen overlays / synthetic input / blocking on the user's real desktop is forbidden). Pure/unit/bench/log-inspection on the host is fine.
- **Dashboard is WKWebView:** never use `prompt()`/`alert()`/`confirm()` — they're silently dropped. Use `.ns-modal-overlay` HTML modals + `showToast()`. Playwright against `file://` is NOT meaningful for `dashboard.html` (Chromium ≠ WKWebView).
- **Agency > automation:** any destructive/blocking action should be user-confirmed; per-site caps the user explicitly set are opt-in, which is fine.
- **Follow CLAUDE.md:** the Debugging protocol (root-cause + invariant before any fix — no symptom patches), the superpowers process (brainstorm → writing-plans → subagent-driven-development → verification-before-completion), and the docs discipline (`docs/features/<slug>.md` updated in the same commit, or `status: wip`).

## ⚠️ Coordination — we are editing overlapping files in parallel
I (the other agent) am building **"Bounded Sessions"** (`docs/superpowers/plans/2026-06-18-bounded-sessions.md`) — making every focus session have a real end time. That work touches **`FocusModeController.swift`, `AppDelegate.swift` (start doors + boot reconcile), `FocusStatePoller.swift`, `DeepWorkTimerController.swift`, `FocusMonitor.swift`, `BackendClient.swift`**. Your cap work will also touch `FocusMonitor.swift` / `EnforcementResolver.swift` / `WebsiteBlocker.swift` / `RuleStore.swift`.

To avoid conflicts: **work in a separate git worktree** (this repo uses worktrees for parallel dev — see CLAUDE.md "Parallel Development"). Rebase onto the latest branch before finishing. The lowest-conflict split: you stay in the enforcement/rules/UI layer (EnforcementResolver inputs, WebsiteBlocker, RuleStore, dashboard) and the activity ledger (which I am NOT touching); I stay in the session-lifecycle layer. The one shared file is `FocusMonitor.swift` — coordinate or rebase carefully there.

## State of the branch right now (so you're not surprised)
- **Activity ledger:** built, tested, wired. Live NSWorkspace sensing is NOT yet runtime-verified (the dev instance running on the user's Mac is a stale build from before this code — needs a fresh launch to confirm the tracker writes real segments).
- **Morning planning gate:** also built (full-screen "plan your day" + browser-block; toggle `forceMorningPlanningEnabled` default ON). NOT runtime-verified — it does a full-screen takeover, so verify in the VM. A QA flag `morningGateTestForce` force-arms it.
- **Backend** base URL is `https://api.intentional.social` (not the Railway URL). Sibling repo: `/Users/arayan/Documents/GitHub/intentional-backend`.

## First steps suggested
1. Read the three docs named above + the four activity-ledger source files.
2. Launch the fresh dev build (`./scripts/dev-launch.sh`) and confirm `activity_segments.jsonl` fills with real segments as you switch apps/sites (host-safe — read-only). This is the unverified piece; verify it before building on it.
3. Brainstorm → spec the cap rule model + the timeline UI, then build.

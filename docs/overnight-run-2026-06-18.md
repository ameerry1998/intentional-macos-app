# Overnight Run — 2026-06-18

**Branch:** `feat/coach-period-plan` (NOT merged to main). All work committed.
**Authoritative hand-off** per the cross-repo/overnight convention.

---

## TL;DR for the morning

Two features were built and **all code compiles + all unit/integration tests pass**. **Neither is runtime-verified** (that's the honest gap — see "Remaining"). Nothing was installed to your production app (it runs as `caity`; this is all on the dev branch). The Qwen3.5 model switch was investigated and **deferred** with a documented reason.

1. **Morning Planning Gate** — full-screen "plan your day" on first use after your wake time; until you've planned ~70% of your waking day, all browsers stay blocked (everything else works); on/off toggle, partner-gated under Strict Mode. **Built, not runtime-verified.**
2. **Activity Ledger + live rollup** — the all-day per-site/app time tracker you asked for ("YouTube 9:07–9:12, then 11:13–11:17", queryable by last 15min/hour/day/week) + the live per-site "minutes today" counter that the **Facebook 15-min/day cap** will read. **Built, pipeline verified end-to-end host-safely; live on-screen sensing not yet verified.**

---

## 1. Morning Planning Gate (Tasks 1–6 done; Task 7 = VM verify, NOT done)

Plan: `docs/superpowers/plans/2026-06-18-morning-planning-gate.md`. Re-points the pre-existing "planless gate" rather than building new.

| # | What | Commit | Verified |
|---|------|--------|----------|
| 1 | Substantive-plan coverage math (≥70% of wake→bedtime) | `dd4255a` | ✅ 8/8 unit |
| 2 | Fire on first active use after **wake time** (not 1h); window = wake→bedtime (reads BedtimeSettings) | `9457937` | builds |
| 3 | Block ALL browsers while unplanned (app-level pre-gate in `evaluateApp`, reuses tested overlay path) | `7f544ad` | builds |
| 4 | Snooze keeps browsers blocked until planned (no free pass) | `c129dcc` | builds |
| 5 | `forceMorningPlanningEnabled` toggle in Settings (default ON) | `1acfa95` | builds |
| 6 | Disabling it is partner-gated under Strict Mode | `1acfa95` | builds |

**⚠️ Heads-up:** the gate defaults **ON** and is **unverified at runtime**. It does a full-screen takeover + browser block. It only exists in this branch / dev build — your installed production app (caity) does NOT have it. **Do not trust it until VM-verified.** A QA flag `morningGateTestForce` (UserDefaults bool) force-arms it regardless of wake time for testing.

**Task 7 (NOT done): VM verification.** Must run in the Tart VM (full-screen GUI + browser block — never the host, per the test-in-VM rule). Matrix to prove: gate appears after wake → snooze blocks only browsers (native apps still work) → planning to 70% unlocks browsers → toggle off disables → strict-mode disable demands a partner code.

---

## 2. Activity Ledger + Live Rollup (Tasks 8–12; live-sensing verify remains)

Plan: `docs/superpowers/plans/2026-06-18-activity-ledger.md`. Architecture decided with you: **two layers off one sensing tick** — durable interval **ledger** (history/charts/queries) + live per-target **rollup** (the O(1) "seconds today" the cap reads). Schema: `{bundleId, appName, domain, start, end, category}` (you dropped `is-distraction`).

| # | Module | Commit | Verified |
|---|--------|--------|----------|
| 8 | `ActivitySegmenter` — pure state machine (observations → closed segments; close on target-change/idle/midnight) | `af97790` | ✅ 22/22 unit |
| 9 | `DailyUsageRollup` — live per-domain/app seconds today, midnight reset, rebuild-from-ledger | `8d50b01` | ✅ 10/10 unit |
| 10 | `ActivityLedger` — append-only `activity_segments.jsonl` + window queries + prune | `25bf20b` | ✅ 25/25 unit |
| 11 | `ActivityTracker` — 5s sensing tick (frontmost app/host/idle), wired in AppDelegate (init/start/stop) | `e586888` | builds |
| 12 | End-to-end pipeline integration (real classes, simulated day) | `0292381` | ✅ 16/16 integration |

**What IS proven (host-safe):** the data pipeline is correct end-to-end on the real production classes — a simulated day (YouTube 0–300s, GitHub, Slack, idle gap, YouTube 600–840s) produces correct intervals, correct per-domain/app totals, correct window queries ("since 450s"), correct rollup totals, and the live accrue path (12×5s = 60s) the cap reads. Idle time is correctly excluded. Restart-recovery (rollup rebuild from ledger) works.

**What is NOT proven:** the live `NSWorkspace` sensing — i.e. the running tracker actually capturing your *real* frontmost app + browser tab into segments. The sensing glue (`ActivityTracker.tick()`) is thin and reviewed (reuses `fetchTabInfoForTelemetry`, `isBrowserBundleId`, CGEventSource idle; dispatches the async tab-read back to main before touching the non-thread-safe segmenter/rollup) — but it has not been observed running. **Remaining verification:** launch the dev build (host-safe — the tracker only observes + writes a JSONL file, no overlays), use the machine normally for a few minutes, then inspect `~/Library/Application Support/Intentional/activity_segments.jsonl` and confirm real segments with sane intervals. (I did not launch it overnight because launching the dev build also activates the unverified morning gate.)

**Exposed for the next step:** `ActivityTracker.secondsOnDomainToday(_:)` and `.queryWindow(since:)`.

---

## 3. Model consolidation (Qwen3.5) — investigated, DEFERRED

Decision record: `docs/AI_MODEL_CONSOLIDATION_DECISION.md`.

- You currently run **two** models: text **Qwen3-4B** for relevance scoring (+ OCR), and vision **Qwen3-VL-4B** for the coach's screen descriptions only.
- The bench (`vlm_bench/RESULTS.md`) recommends one model (**Qwen3.5-4B**, 100% cat tuned) replacing both → the RAM win.
- **Blocked:** the Swift `mlx-swift-lm` library has **no Qwen3.5 *vision* port** (only text); even upstream `qwen3_5` maps to a text config. The bench ran Qwen3.5 in *Python* mlx-vlm, which the app doesn't use.
- **Your call:** keep two models for now. Triggers to revisit + the achievable Qwen3-VL-for-both alternative are in the decision doc. (Also corrected my own stale memory that wrongly claimed "no VLM" — that's what kept derailing the conversation.)

---

## Remaining / next steps (in priority order)

1. **Facebook 15-min/day cap (the feature you actually want)** — now unblocked: read `activityTracker.secondsOnDomainToday("facebook.com")`; when ≥ 900s, add the domain to an "over-cap" blocked set fed into `EnforcementResolver`/`WebsiteBlocker` (mirrors how `allowanceExhausted` already gates ⏳ sites, but per-domain). Plus a cap-rule config + UI. Small build on top of what shipped tonight.
2. **Activity live-sensing verification** — launch dev build, drive normal usage, inspect `activity_segments.jsonl` (host-safe).
3. **Morning gate VM verification (Task 7)** — the full matrix, in the Tart VM.
4. **Activity timeline UI / chart** — render the chronological chart from `ledger.segments(since:)` / `totalsByDomain`.
5. **Category enrichment** — segments currently store `category = nil` (v1). Wire the VLM category from the describe path into the open segment (best-effort).
6. **Backend sync** of the ledger (optional; currently local-only).

## Test commands (all green tonight)
```
swiftc -o /tmp/seg     Intentional/ActivitySegmenter.swift IntentionalTests/ActivitySegmenterTests.swift && /tmp/seg
swiftc -o /tmp/rollup  Intentional/ActivitySegmenter.swift Intentional/DailyUsageRollup.swift IntentionalTests/DailyUsageRollupTests.swift && /tmp/rollup
swiftc -o /tmp/ledger  Intentional/ActivitySegmenter.swift Intentional/ActivityLedger.swift IntentionalTests/ActivityLedgerTests.swift && /tmp/ledger
swiftc -o /tmp/pipe    Intentional/ActivitySegmenter.swift Intentional/ActivityLedger.swift Intentional/DailyUsageRollup.swift IntentionalTests/ActivityPipelineIntegrationTests.swift && /tmp/pipe
swiftc -o /tmp/cov     Intentional/PlanCoverageCalc.swift IntentionalTests/MorningPlanCoverageTests.swift && /tmp/cov
xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build   # BUILD SUCCEEDED
```

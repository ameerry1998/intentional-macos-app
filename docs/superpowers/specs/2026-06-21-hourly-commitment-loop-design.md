---
title: Hourly Commitment Loop + Earned Break Time
status: design
date: 2026-06-21
last_verified: 2026-06-21
authors: [Ameer, Claude]
supersedes_behavior: docs/superpowers/plans/2026-06-18-morning-planning-gate.md (day-wide gate)
files:
  - Intentional/FocusMonitor.swift
  - Intentional/FocusModeController.swift
  - Intentional/ScheduleManager.swift
  - Intentional/EnforcementResolver.swift
  - Intentional/RuleStore.swift
  - Intentional/Rule.swift
  - Intentional/AppDelegate.swift
  - Intentional/BlockEndRitualController.swift
  - Intentional/BlockFocusStats.swift
  - Intentional/DeepWorkTimerController.swift
  - Intentional/PlanlessGateOverlay.swift
---

# Hourly Commitment Loop + Earned Break Time

**Goal:** Offer a second, user-selectable planning mode alongside the existing once-a-day "plan your whole day" gate (kept, per §8 D5) — a recurring, low-scope **hourly commitment**: every 30–60 minutes (when nothing is committed), the page is gated until the user names what the next chunk is for. Focusing on that commitment **earns visible "brain-rot" break time** the user can cash in. Keep the teeth; shrink the commitment horizon; pay the user a visible carrot.

**Why:** The user (also the ICP — ADHD impulse-scroller) avoids the app daily. Verified root cause: the gate demands a plan covering ≥70 % of the waking day (`FocusMonitor.swift:659`, `ScheduleManager.hasSubstantivePlan:1479`) before unlocking browsers — i.e. it charges a *daily planning tax* the user hates, and the only "Snooze" keeps browsers locked (`onTakeRealBreak`, ~`FocusMonitor.swift:3281`). The user does not reject commitment (he hardware-locked himself); he rejects **scope** (a whole day) and **pure restriction with no payoff**. The fix shrinks scope to one hour and pairs the wall with an earned, visible reward.

---

## 1. The loop (plain English, user-facing)

1. You open your browser. If you haven't committed the current chunk, the page is gated.
2. The gate asks: **"What's the next hour for?"** — tap a Weekly Goal chip, or type it. Pick **30 or 60 min** (default 60). ~5 seconds.
3. The browser unlocks for that window. You work on the thing.
4. Focusing **earns brain-rot minutes** (shown live: "🎁 earned 12 min"). At the end you see **"You earned 27 min of YouTube/IG."**
5. At the gate, a **secondary** choice is **"Cash in your earned break →."** Spending it starts a countdown; the wall slams back at 0:00. Out of earned minutes → no break; you commit a chunk or stay locked.

The word "segment" is internal-only. User-facing copy never says it.

---

## 2. What already exists (verified against code, 2026-06-21)

- **Gate engine** — `FocusMonitor` planless gate: `morningGateEngaged()` (~`:659-704`), `checkPlanlessEscalation()` 60 s timer (`:3250-3290`), `morningGateBrowsersBlocked` state, `PlanlessGateOverlay` non-skippable. Today: fires **once/day**, keyed to **day-wide** 0.70 coverage. → We **reshape** this, not rebuild.
- **Earn/allowance economy (alive)** — `RuleStore` + `AllowanceBalance` (`Rule.swift:277-323`). Earn on focus-session end: `AppDelegate.postAllowanceEarn` (`:3230-3260`) → `POST /allowance/earn` (5:1 rate, 60-min bank cap, 15 base min/day). Spend metering: `FocusMonitor.registerAllowanceUse` (`:3975-4012`). Block gate: `EnforcementResolver` (`:92-96`) blocks ⏳ in-session and at balance ≤ 0; exhaustion wall (`:4016-4029`). Dashboard card (`dashboard.html:10356-10371`); pill `.allowanceBalance` (`DeepWorkTimerController.swift:2782`).
- **Dead reward** — `BlockEndRitualController.swift:437` renders "You earned X of recharge time," but `BlockFocusStats.earnedMinutes` is **hardcoded 0** (engine deleted R6) → always shows "less than a minute."
- **Session state** — `FocusModeController` (off/focus/bedtime) is the is-enforcing source of truth; persists to disk every transition; boot-reconcile rehydrates focus **without** firing `onStateChanged`. `Period` already carries `intentionId`.

---

## 3. The showstopper + structural fix (PREREQUISITE — build first)

**Verified bug** (`FocusMonitor.swift:2253-2254` and `:2324`): both AI-scoring paths open with
```swift
guard let scorer = self.relevanceScorer, let block = manager.currentBlock else { return }
```
and resolve intent **only** from `block.intentionId` (`:2261`, `:2571`, `:4199`). They never read `focusModeController.currentPeriod.intentionId`.

**Consequence:** any enforced session **without a scheduled calendar block** is AI-scored against **nothing** — scoring returns early. An hourly commitment is not a `currentBlock`, so as designed the relevance engine — the whole differentiator — would be dark. This also already breaks manual and schedule-started sessions (they score against an empty intention), matching the known note that scheduled blocks lost their goal link.

**Invariant violated:** *every enforced focus session must score frontmost content against the intention that justified it.*

**Structural fix (not a patch):**
- Resolve scoring intent from `FocusModeController.currentPeriod.intentionId` first, falling back to `currentBlock?.intentionId`.
- Remove the `guard let block = manager.currentBlock else { return }` early-return; gate scoring on "is enforcing" (`focusModeController.isOn`) + a resolvable intention, not on the schedule layer.
- One change fixes three things (segment loop, manual sessions, scheduled sessions). A segment-only special-case is rejected — it leaves the sibling bugs alive.

---

## 4. Components

- **`SegmentCommitment` (new, pure):** `{ id: UUID, intentionId: UUID?, freeformText: String?, committedAt: Date, committedUntil: Date, durationMinutes: Int }`. Stores **absolute `committedUntil`** — no date+hour pairs (DST/midnight-safe). Predicate is pure `now < committedUntil`.
- **`SegmentCommitmentStore` (new):** singleton; `current()`/`commit()`/`clear()`; synchronous `saveToDisk()`/`loadFromDisk()` to `segment_commitments.json`; `cleanupExpired()` at launch. Loaded **before** `FocusMonitor` timer starts.
- **`segmentGateEngaged()` predicate (in FocusMonitor):** fires only when **all four** hold —
  1. `store.current() == nil` (nothing committed),
  2. `focusModeController?.isOn != true` (not in a session),
  3. `scheduleManager?.currentBlock == nil` (a scheduled block *is* the commitment),
  4. `systemIdleSeconds() < 60` (user active).
  Boundary = device-local minute hits :00/:30 **or** the prior commitment expired. **Never** uses the backend cron / UTC.
- **Hard-bounded spend:** `AllowanceBalance` gains `spendSessionActive` + `spendExpiresAt` (persisted). Resolver gate: `(inFocusSession || exhausted || spendSessionActive) && matches(limited) → block`. On expiry, flip the resolver input (the 0.5 s WebsiteBlocker sweep re-blocks within one cycle) — do **not** dispatch a sweep directly.
- **Earn rewire + reward surfacing:** populate `BlockFocusStats.earnedMinutes` from the real `/allowance/earn` `creditedMinutes`; credit **active minutes only** (not wall-clock); live pill chip + celebration number.

---

## 5. Build slices (ordered — reward before wall)

Each slice is independently shippable behind a flag. **Never ship the new wall before its reward is real.**

- **S0 — Scoring fix (§3).** Route intent via `currentPeriod`; drop the `currentBlock` early-return. *Invariant:* a session with no calendar block but a resolvable goal gets scored (VM-verified).
- **S1 — Un-dead the reward (display only).** Real `creditedMinutes` → celebration + pill chip + "earned today" label. Zero behavior change. *Invariant:* card shows the real number after a real session.
- **S2 — Hard-bounded break spend.** Spend countdown + auto re-block ≤ 0.5 s, persisted across restart. *Invariant:* cash in → countdown → wall returns; survives reboot. Spend capped < 30 min (no midnight straddle).
- **S3 — `SegmentCommitmentStore` + disk persistence (no gate yet).** *Invariant:* commit, kill app mid-window, relaunch → `current()` still valid.
- **S4 — The hourly gate (the teeth).** `SegmentGateOverlay` (goal chips + freeform + 30/60, secondary "cash in" choice); `segmentGateEngaged()` with all four guards baked in; `segmentGateActive` resolver input; ~2-min active-time grace before earn (anti fake-commit); keep day-gate as a once/day fallback nudge. *Invariant:* fires at boundary only when all guards pass; **never** during a session, a scheduled block, or a valid committed window. VM-verified.
- **S5 — Cross-device sync (cross-repo, last).** Backend `segment_commitments` table + `GET /segment-commitments/today` + `POST /commit`; folded into `RuleStore`'s 60 s rhythm; backend source of truth; absolute timestamps honored on any device. *Invariant:* commit on iPhone → Mac's next poll suppresses its gate for that window.

---

## 6. Risk register (top, deduped — silent regressions first)

| Risk | Mitigation | Slice |
|---|---|---|
| **SILENT: segment never AI-scored** | Structural intent rewire (§3) | S0 |
| **SILENT: earn while asleep/AFK** | Credit **active minutes only**; hook `SleepWakeMonitor` pause/resume; idle > 5 min pauses earn | S1/S4 |
| **SILENT: gate re-fires after restart** | `SegmentCommitmentStore` synchronous disk load before timer; `Period.segmentCommittedUntil` persisted | S3 |
| **SILENT: reward invisible → gate = pure punishment** | S1 ships first; after > 3 snoozes, swap gate for a "rough day?" coach card + honorable "pause today" exit | S1 + S4 |
| **SILENT: gate stomps an active session** | `guard focusModeController?.isOn != true` (copy `:696`) | S4 |
| **Earn double-credit (per-segment vs session-end)** | Dedup key `(account, session, segment, date)` `INSERT OR IGNORE`; one trigger path only (D1) | S4 |
| **Fake-commit gaming** | ~2-min active grace before earn; freeform earns 0 until a real goal picked; show intent on pill so scorer flags drift | S4 |
| **Gate fatigue / mid-flow interrupt (day-7 killer)** | 60-min default; never fire inside a live committed window | S4 |
| **DST / midnight window math** | absolute `committedUntil`, pure `now <` compare; `Calendar` math; spring/fall unit tests | S3 |
| **Day rollover at UTC not local** | device-local boundaries; depends on per-account tz (Task #18/#19) | S3 |

*Calibration:* the raw risk pass over-weighted timezone (~10/68) — mostly already solved on this branch (device-local time, ignoring the UTC cron). Real exposure is the scoring gap (§3) and privacy (§7).

---

## 7. Privacy (parent-teen ICP)

Freeform commitment text (e.g. "finish the divorce paperwork") would be written to app logs (`scoreRelevance` → `postLog`), saved to disk, and (S5) synced to every device on the account — including a linked parent's. **Required before any freeform text syncs:**
- Backend `segment_commitments` rows get a **TTL / retention** (mirror allowance `poolDate`).
- Freeform text is **not** written to the relevance/`postLog` trail (or is redacted there).
- S5 sync of freeform text to parent-linked devices is **opt-in / off by default**; Weekly-Goal-chip commits (no free text) sync fine.

---

## 8. Locked decisions

- **D1 — Earn per-hour (per-commitment close), session-end disabled** while the loop is active (`blockEarnings` flag). Gives the "watch your break grow each hour" feel; dedup key prevents double-credit.
- **D2 — Cap earned break ~30 min/day**, diminishing returns on commit count (1st full, 2nd 50 %, 3rd 25 %) — prevents grinding short commits into a free afternoon. Exact number is a product-feel knob.
- **D3 — Default 60 min, 30 optional** (halves interruptions; still "never more than the next hour").
- **D4 — Break placement:** secondary "cash in" at the gate **plus** a low-friction pill "take a break" that starts the countdown without re-firing the gate until the next browser attempt.
- **D5 — Two planning modes via a user preference (2026-06-22):** keep the existing once-a-day **"Plan Ahead"** gate AND add the **"Plan on the Fly"** hourly gate; a Settings preference picks which engages. The daily gate is NOT removed (this reverses the original "replace" framing). Default = Plan on the Fly. The gate slice (S4) reads this preference and engages the corresponding gate; the earn/break economy is shared by both modes.

## 9. Out of scope (YAGNI)

Calendar drag-to-create; theme toggle; changing the 5:1 base earn rate; redesigning Weekly Goals; iPhone gate parity (Mac-first). Real-world reward redemption (trees/charity) — parked.

## 10. Testing

- **Pure/unit** (standalone `swiftc` harness): `SegmentCommitment` window math (incl. DST spring-forward/fall-back, midnight straddle), `segmentGateEngaged()` truth table, earn active-minutes-only accounting, spend countdown expiry.
- **GUI/behavior**: VM only (never the host) — gate fires at boundary, never mid-session/mid-block/mid-window; reward shows real minutes; cash-in countdown → wall returns ≤ 0.5 s; restart mid-window does not re-gate.
- **Reconciliation**: earned/spent minutes vs wall-clock on the real on-disk ledger.

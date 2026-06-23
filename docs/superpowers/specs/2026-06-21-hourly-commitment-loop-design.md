---
title: Hourly Commitment Loop + Earned Break Time
status: design
date: 2026-06-21
last_verified: 2026-06-22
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

1. Your committed window expires (or you sit down with nothing committed). A **1-minute warning** fires, then the **wall** (full-screen, sticky).
2. The wall asks: **"What's the next hour for?"** — tap a Weekly Goal chip (default **60 min**). ~5 seconds. Secondary option: **"I'll plan later"** — a 30-minute reprieve, **max 3/day**. ("I'll plan later" is a *planning skip*, NOT a scroll unblock — normal blocking stays on the whole time; you simply aren't committing a task.)
3. Commit → a real focus session starts; the AI scores your screen against that commitment.
4. Focusing **earns bonus distraction-minutes** (shown live). At the end, a **row of +/- cards (one per time-limited site)** lets you hand those minutes to specific sites (all to YouTube, split YT/IG…), **raising each site's daily limit**.
5. You browse those sites under their (now-higher) per-site limits. **Always-blocked never moves.** No focus earned → just your base per-site limits. There is no separate "cash-in" / spend session — scrolling is always just the per-site limit, which earning raises.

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
- **S2 — Per-site earned-minute top-ups + allocation cards (revised under D11).** Each ⏳ time-limited site has a base daily limit; focusing earns a pool; a session-end **row of +/- cards** allocates the pool across sites, raising each site's daily limit. **No separate spend session / cash-in.** *Invariant:* earned minutes raise the correct site's limit for the day, persist across restart, reset at local midnight; always-blocked never affected.
- **S3 — `SegmentCommitmentStore` + disk persistence (no gate yet).** *Invariant:* commit, kill app mid-window, relaunch → `current()` still valid.
- **S4 — The hourly gate (the teeth).** `SegmentGateOverlay` = **one primary "what's the next hour for?" screen** — goal chips + default 60-min (picker opt-in); **"I'll plan later"** secondary (30-min × 3/day, D10); **goal-chips-only in v1, no freeform** (D15, privacy). **Time-triggered at commitment expiry** over any frontmost app + **1-min warning** + one-tap **"keep going +30"** (D12); **sticky wall** (survives quit/relaunch + idle re-arm; does NOT inherit the morning-gate dismiss-for-day). `segmentGateActive` resolver input; ~2-min active-time grace before earn (anti fake-commit); mode routing per D14 (3-state Off / Plan Ahead / Plan on the Fly). *Invariant:* fires at expiry/cold-start only when guards pass; **never** during a valid committed window. VM-verified.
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
- **D6 — Gate trigger = "prompt me to pick" (2026-06-22):** the app PROACTIVELY prompts (it summons the user, who won't self-start) but NEVER starts a task — the user always picks. `GentleBlockStartPolicy` auto-start is **disabled** in Plan-on-the-Fly mode; the gate replaces it. (The app initiates the *moment*, not the *task*.)
- **D7 — Teeth = hard wall on the prompt (2026-06-22):** when prompted and uncommitted, the screen is gated (full-screen, non-skippable, like today's morning gate) until the user commits. Forces engagement; still never picks the task. Consistent with the user's own hardware lockdown (wants teeth, not auto-control).
- **D8 — Cadence = gap-driven + 1-minute warning (2026-06-22):** the gate is fundamentally a **gap-filler** — "no stretch of active time goes uncommitted." It fires a 1-minute warning before the current commitment expires / before uncommitted active time begins ("your time's almost up — what's next?"), THEN the hard wall if still uncommitted. NOT top-of-the-hour (arbitrary). The 1-min warning is the answer to "how does the wall return without interrupting flow." This unifies the two modes: Plan Ahead = fill gaps in advance; Plan on the Fly = fill each gap as its warning fires.
- **D9 — [SUPERSEDED 2026-06-22 PM by D10–D11].** ~~Free time is a first-class commit option, with two flavors: "free time" = step away (blocking stays on); "cash in earned break" = unblock distractions, spends earned minutes.~~ The "two flavors of free time" framing was wrong. The user clarified: **"free time" means "I'll plan later"** (a planning skip, blocking unchanged — see D10), and scrolling is **never** a separate unblock action — it is governed by **per-site time limits that earning raises** (see D11). Kept for history.
- **D10 — "I'll plan later" replaces "free time" (2026-06-22 PM):** The non-work way past the wall is a **planning skip**, not a scroll unblock — "I don't want to commit a task right now." Grants a **30-minute reprieve** from the gate; **max 3/day**. **Normal blocking is unchanged** during it (always-blocked stays blocked, time-limited sites keep their base limits); you simply aren't in a committed / AI-scored session. After the 30 min (or once 3/day is spent), the wall returns and a real commit is required. This is BOTH the humane release valve AND the refusal-path answer — **no separate "pause today" exit** (resolves Q5 + the spec's old hard-wall-vs-pause contradiction).
- **D11 — Earned minutes raise PER-SITE time limits (2026-06-22 PM):** The ⏳ time-limited ("distracting") list gives each site a **base daily limit** (e.g. YouTube 30 min/day). Focusing on a commitment earns a **pool of bonus minutes**; at session end a **row of +/- cards (one per time-limited site)** lets the user allocate the pool across sites (all to YouTube, split YT/IG, …), and each allocation **stacks on top of that site's base limit for the day**. **Always-blocked is never affected** (hardware-lockdown preserved). There is **NO separate "cash-in" / spend session** — scrolling is always just the per-site limit, which earning raises. *(This is the same mechanic as the standalone "per-site daily time limits" feature — they converge; S2/S4 should build on shared per-site-limit infra, not the single shared allowance pool.)*
- **D12 — Wall timing + lifecycle (2026-06-22 PM):** **Time-triggered** — fires when the committed window **expires**, over whatever app is frontmost (user chose this over action-triggered, knowingly accepting the deep-work-interrupt cost). A **1-minute warning** precedes it with a one-tap **"keep going +30"** (manual extend of the SAME commitment — *not* silent auto-extend, which was rejected) so flow isn't shattered. Cold-start (nothing ever committed) fires the wall shortly after the user becomes active. The wall is **sticky**: survives quit/relaunch, re-arms after idle. It must **NOT** inherit the old morning-gate's dismiss-for-the-day lifecycle.
- **D13 — Committing starts a real (sub-flavored) focus session (2026-06-22 PM):** A commitment activates a real `FocusModeController` focus session tagged as a segment, so the §3 AI-scoring intent fix and the earn payout **reuse existing session plumbing**. It needs a sub-flag distinguishing "enforced focus" from "committed-but-plan-later" so every reader of *is-in-session* behaves correctly (audit those call sites first). Backend owns the earn cap/curve once cross-device (S5) lands; single-device best-effort until then.
- **D14 — Mode toggle = one 3-state picker (2026-06-22 PM):** **Off / Plan Ahead / Plan on the Fly** (default Plan on the Fly), replacing the current binary morning-planning toggle. In **Plan Ahead**, scheduled blocks auto-start and the hourly wall fills only the **gaps** between them; in **Plan on the Fly**, every gap is walled. Switches take effect **at the next boundary** (never strand a live commitment/block). Only **teeth-reducing** switches are partner-gated under Strict Mode.
- **D15 — Wall UI = one primary screen (2026-06-22 PM):** A single **"What's the next hour for?"** screen — weekly-goal chips + default 60-min duration (picker opt-in), with **"I'll plan later"** as the secondary tap. **Ship goal-chips-only in v1; defer the free-type field** until log-redaction / opt-in lands (parent-teen privacy). Honors the "one decision per screen" rule.

## 9. Out of scope (YAGNI)

Calendar drag-to-create; theme toggle; changing the 5:1 base earn rate; redesigning Weekly Goals; iPhone gate parity (Mac-first). Real-world reward redemption (trees/charity) — parked.

## 10. Testing

- **Pure/unit** (standalone `swiftc` harness): `SegmentCommitment` window math (incl. DST spring-forward/fall-back, midnight straddle), `segmentGateEngaged()` truth table, earn active-minutes-only accounting, spend countdown expiry.
- **GUI/behavior**: VM only (never the host) — gate fires at boundary, never mid-session/mid-block/mid-window; reward shows real minutes; cash-in countdown → wall returns ≤ 0.5 s; restart mid-window does not re-gate.
- **Reconciliation**: earned/spent minutes vs wall-clock on the real on-disk ledger.

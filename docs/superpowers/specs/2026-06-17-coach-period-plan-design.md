# Coach Period-Adaptive Plan → Weekly Goal + Multi-Day Blocks — Design Spec

**Date:** 2026-06-17
**Status:** design (approved point-by-point in chat 2026-06-16/17; building now)
**Builds on:** Plan My Day (`2026-06-16-plan-my-day-design.md`), Conversational Coach (`2026-06-13`), Daily Focus + sessions (`2026-06-12`), the Rules/enforcement system.
**ICP anchor:** the product must INITIATE, not wait ([[feedback-product-must-initiate-adoption]]); the coach is a TIME + ACCOUNTABILITY coach, not a content coach ([[project-coach-planning-session-lessons]]).

## The gap (from a real user session)
The coach can talk a multi-day plan but (a) only creates **today's** blocks (the schedule model already stores a per-block `date`, but the coach proposes sessions with a *time* and no *day*); (b) no longer creates **Weekly Goals** from chat (deliberately removed to stop "idk" chats spawning permanent goals). So "plan my week, 18h interview prep" produces nothing durable.

## The spine: ONE signal — the planning **horizon** — drives three things
The coach's plan carries a horizon (`single_day` vs `multi_day` span). That single switch decides:
1. **The review/confirm surface.** single_day → compact **day view**; multi_day → **day-grouped editable cards** (visual week grid is a v1.5 fast-follow).
2. **What goal gets created.** single_day → today's **Daily Focus** (lightweight, existing path; no permanent goal). multi_day → a real **Weekly Goal** (Intention w/ `weeklyTargetHours`), captured `why`, `deadline`, and a **suggested Monthly-goal link** confirmed by the user.
3. **Accountability framing (Spec 2, later).** day → "2 sessions left today"; week → "12h focused of 18, 3 days to the interview."

## Scope of THIS spec (Spec 1 — creation pipeline)

### Backend (coach)
- `proposed_plan` gains: `horizon` (`single_day`|`multi_day`); each session gains a `date` (`yyyy-MM-dd`, derived from the injected current date + the day the user meant); a `weekly_goal` block `{title, target_hours, why, deadline (nullable yyyy-MM-dd), suggested_monthly_goal_id (nullable)}` present only when `horizon == multi_day`.
- Charter: emit `multi_day` only when the user expresses a multi-day target ("18h this week", "prep over the next 6 days"). Capture the user's **why in their own words** and any **deadline** mentioned. Sessions are dated, non-overlapping, ordered, and respect stated constraints. Never invent a weekly goal from a vague/"idk" chat — require an explicit target.
- Validation: title ≤60, why ≤200, target_hours 1–80, dates valid + within the next 14 days, per-session duration 5–600.

### Mac — confirm surface (period-adaptive)
- A confirm panel rendered in the coach chat surface. `single_day` → day list; `multi_day` → sessions **grouped by day** with a **Weekly Goal header card** (title · target hours · "link to «Monthly goal»? [confirm]" · a one-line **"why does this matter?"** capture if the coach didn't get it).
- Each session: checkbox (default on) + tap-to-edit time/duration.
- **Overlap guard:** before create, check each proposed block against existing blocks for the same date (incl. bedtime bands). Overlaps are **flagged inline and blocked from creation** until resolved — never silently stacked.
- Footer shows the running total ("19.5h") and the primary action: "Add N sessions to my week →".

### Mac — on confirm
- `multi_day`: create-or-update a **Weekly Goal** (Intention) with `weeklyTargetHours`, `intentText`/why, `weekOf`; store `deadline`; set `monthlyGoalId` if the link was confirmed. Dedup by title+week (update, don't duplicate). Then create one dated `FocusBlock` per checked session, `intentionId` = the goal, no-overlap guaranteed by the guard.
- `single_day`: existing Daily Focus + today's blocks path.

### Mac — block-time behavior (ask-to-start, with a strict hook)
- When a planned block's time arrives, instead of hard auto-start: a **prompt** — "Your «goal» block's up — **Start / Snooze 15 / Skip**." It **auto-starts only if the user is already active at the computer** at block time.
- Implement behind a `BlockStartPolicy` so a future "strict" mode (conditions: account strict-mode on, N consecutive skips, deadline imminent) can escalate to hard auto-start without reworking the call sites. v1 ships the gentle policy; the strict policy is a stub the conditions plug into later.

### Mac — focus-weighted hour counting
- Hours credited toward a Weekly Goal's target = `Σ(session_minutes × focus_score)` over its linked sessions. A 2h session at 50% focus credits 1h. Surface as "**12h focused of 18**". Uses the existing per-session focus score (`SessionFocusScore`). This is the same fairness rule as the leaderboard metric.

## Explicitly DEFERRED (named so coverage isn't silently dropped)
- **Re-plan / redistribute remaining hours** (#4) → the **accountability spec (Spec 2)**, with drift-rescue + "why" reminders.
- **Google Calendar write** (#1) → Spec 3.
- **Deadline reminders** (#5) → Spec 4 (we *store* the deadline now; reminders later).
- **Visual week grid** → v1.5 (cards first).
- **Strict auto-start conditions** → policy hook now, conditions later.
- **Planless gate / morning prompt** (the adoption levers) → companion track; turn on/tune separately, referenced by [[feedback-product-must-initiate-adoption]].

## Build slices
1. **Slice A — backend:** `proposed_plan` horizon + dated sessions + `weekly_goal` block + charter (capture why/deadline, multi_day gating) + validation. Bench: no weekly-goal from vague chat.
2. **Slice B — Mac creation:** period-adaptive confirm UI, overlap guard, Weekly-Goal create/update (+monthly link, why, deadline), multi-day dated block creation.
3. **Slice C — block-time policy:** `BlockStartPolicy` gentle ask-to-start (+ active-at-computer auto-start) with the strict stub; wire into the schedule fire path.
4. **Slice D — focus-weighted hours:** credit `Σ(minutes×focus%)` to the weekly target; surface "X focused of N" on the goal.

Each slice: build green + live-verify the control actually works (per "no half-working controls").

## Open questions
None blocking — decisions locked in chat. The strict-auto-start *conditions* and the exact day-grouped-card visuals will be detailed in the implementation plan.

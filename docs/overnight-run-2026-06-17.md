# Overnight Run — 2026-06-17 → morning hand-off

**Goal:** Implement Spec 1 — Coach Period-Adaptive Plan → Weekly Goal + Multi-Day Blocks.
**Spec:** [`docs/superpowers/specs/2026-06-17-coach-period-plan-design.md`](superpowers/specs/2026-06-17-coach-period-plan-design.md)
**Repos:** `intentional-backend` (coach/proposed_plan) + this Mac app (confirm UI, goal+block creation, block-start policy, focus-weighted hours).
**Cross-repo convention:** this file is the authoritative hand-off (per CLAUDE.md).

## Locked decisions (from chat 2026-06-16/17)
1. Block-time = **ask-to-start** (Start/Snooze/Skip; auto-start only if already active at computer), behind a `BlockStartPolicy` so a **strict** policy can escalate later.
2. **Capture the "why"** at confirm.
3. Hours credited = **Σ(session_minutes × focus_score)** ("12h focused of 18").
4. Re-plan/redistribute → **deferred** to the accountability spec (Spec 2).
5. **No overlap/stacking** — flag at confirm, block creation until resolved.
- Period (`single_day` vs `multi_day`) is the one switch driving display + goal type + (later) accountability framing.

## Verification approach overnight (+ limits)
- ✅ Backend: `railway up` deploy + curl/bench verification.
- ✅ Mac: `xcodebuild` green + unit/bench tests + per-slice code review (subagent).
- ⚠️ **No live GUI puppeting on the user's machine while he sleeps** (his rule; VM disk-blocked). Live click-through verification is a MORNING task — listed below.

## Slices + live status
| Slice | What | Status |
|---|---|---|
| A | Backend: `proposed_plan` horizon + dated sessions + `weekly_goal` block + charter + validation | ⏳ pending |
| B | Mac: period-adaptive confirm UI, overlap guard, Weekly-Goal create/update (+monthly link, why, deadline), multi-day dated blocks | ⏳ pending |
| C | Mac: `BlockStartPolicy` ask-to-start (+active-at-computer auto-start) + strict stub; wire to schedule fire | ⏳ pending |
| D | Mac: focus-weighted hour credit + "X focused of N" surface | ⏳ pending |

## Decisions made autonomously (user asleep — flag for review)
- _(append here as they arise)_

## Blocked / needs the user
- _(append here)_

## MORNING hand-off — live GUI tests to run together
- _(append the click-through checklist here once slices land)_

## Parked (not tonight, captured)
- Opal-style UI loops research (locking-in beat, session-complete re-up, earn/streak) — in chat + research; revisit.
- Social leaderboard idea — `memory/project_social_leaderboard_idea.md`.
- Planless gate / morning prompt (the adoption levers) — companion track to turn on/tune.

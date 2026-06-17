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
| A | Backend: `proposed_plan` horizon + dated sessions + `weekly_goal` block + charter + validation | ✅ done + DEPLOYED + LIVE-VERIFIED |
| B | Mac: period-adaptive confirm UI, overlap guard, Weekly-Goal create/update (+monthly link, why, deadline), multi-day dated blocks | ✅ done (build green; live GUI = morning) |
| C | Mac: `BlockStartPolicy` ask-to-start (+active-at-computer auto-start) + strict stub; wire to schedule fire | ✅ done (build green; live GUI = morning) |
| D | Mac: focus-weighted hour credit + "X focused of N" surface | ✅ done (build green + JSX transpiles clean; live GUI = morning) |

## STATE AT END OF RUN
- **Backend** `feat/coach-period-plan` (intentional-backend): committed + **pushed** + **DEPLOYED to production** (Railway). Slice A live-verified against the real model. NOT merged to main (origin/main still f15bedf) — production is running this branch.
- **Mac** `feat/coach-period-plan` (this repo): 8 commits (Goals/Blocks fixes + Slices B/C/D), committed + **pushed**. NOT built into the running dev app and NOT merged to main. The dev instance the user sees is the OLD build until we rebuild+relaunch.
- All Swift builds green (0 errors); the editor's "cannot find type X in scope" diagnostics were stale-index noise (disproven by clean xcodebuild each time). dashboard.html JSX transpiles clean.

### Slice A live verification (real DeepSeek, deployed)
"18h interview prep this week" → `horizon=multi_day`, 13 dated sessions Wed→Mon, weekly_goal{target 18h, why captured, deadline 2026-06-22, **auto-linked to the "interview pipelines" monthly goal**}. Caught + fixed a real bug: chat `max_tokens=300` truncated multi_day JSON → parse-fallback; bumped chat to 2000 (decision path unchanged), redeployed, re-verified.

## Decisions made autonomously (flag for review)
- **Future-dated blocks are DEVICE-LOCAL** (`coach_future_blocks.json`), promoted into the live schedule on their day (launch + midnight rollover). The backend block API is recurrence-based (`active_days`) with no per-date storage, so multi-day one-off blocks can't sync yet. This is the hole that **Google Calendar write (#1)** would fill. Overlap check for FUTURE dates is intra-plan + bedtime only (no stored future blocks to compare).
- **Deadline** stashed in the goal's `outcome` text + a local cache (`coach_goal_deadlines.json`) — no `Intention.deadline` column / migration done tonight (deferred; reminders are a later spec).
- `FocusBlock` gained a real `date` field (it lacked one; `CREATE_SCHEDULED_SESSION` had been ignoring its computed start_date and dumping everything into today).

## Blocked / needs the user
- _(append here)_

## MORNING hand-off — live GUI tests to run together
Nothing below was runtime-verified overnight (build/deploy/compile + live-backend only — no GUI puppeting on the user's machine while asleep). First step: rebuild + relaunch the dev app (`./scripts/dev-launch.sh`), then drive these:

1. **Multi-day plan end-to-end (the headline):** open the coach, say *"plan 18h of interview prep this week, two 1.5h blocks a day."* → confirm the panel shows the **Weekly Goal header** (title, 18h, "link to «interview pipelines» monthly goal?", editable "why") + sessions **grouped by day** with overlap warnings → tap "Add N sessions" → verify (a) a Weekly Goal is created/linked, (b) dated blocks appear, (c) future blocks persist in `coach_future_blocks.json`.
2. **Goals tab still renders** (Slice D touched its JSX — transpiles clean, but eyeball it) and a weekly goal shows **"Xh focused of N"**.
3. **Overlap guard:** propose a block that collides with an existing block or bedtime → confirm it's flagged + the Add button disables until resolved (no silent stacking).
4. **Ask-to-start (Slice C):** let a scheduled block's time arrive while idle (>60s) → expect the pill prompt **Start / Snooze 15 / Skip** (not a silent enforced session); be at the keyboard → expect auto-start. ⚠️ This changed the default for **all** scheduled work blocks.
5. **Focus-weighted credit:** run a session at partial focus → confirm the goal credits `minutes × focus%`, not chair-time.

## Known gaps / follow-ups (not bugs — scoped out tonight)
- **Future blocks are device-local** (no dated-block backend) → this is what **Google Calendar write (#1)** would solve. Next spec.
- **Deadline** in `outcome` text + local cache (no column) → promote when we build deadline reminders (#5).
- **Re-plan / redistribute (#4)** → accountability spec (Spec 2).
- **Back-to-back-after-celebration** block starts NOT yet governed by the ask-to-start policy (separate UI path) — flagged by the Slice C agent.
- Branches not merged to main; backend deployed from branch. Merge after the morning live-verify passes.

## Parked (not tonight, captured)
- Opal-style UI loops research (locking-in beat, session-complete re-up, earn/streak) — in chat + research; revisit.
- Social leaderboard idea — `memory/project_social_leaderboard_idea.md`.
- Planless gate / morning prompt (the adoption levers) — companion track to turn on/tune.

# Opal-Style Blocks — Design Spec (rebuild on the Rules system)

**Date:** 2026-06-16
**Status:** design — for Ameer's review before build. He mandated this surface be **planned deeply, no half-working controls** ([[feedback-blocks-consolidation-plan-deeply]]).
**Reference:** Opal's Blocks page (Ameer's screenshots): New Block, "Block Now / Create Schedule / Set Open Limit / Set Time Limit", a live "Now · Remaining 10:05:23 · Blocking" card, block templates (Work Time, Morning, Deep Work Hour, Wind Down), and a block editor with Apps Blocked / Difficulty / Time(duration or window + days).
**Builds on:** the existing Rules + allowance + schedule system (RuleStore, EnforcementResolver, /rules, /allowance). R6 unified always-blocked/always-allowed/limited into rules; this rebuilds the Opal *experience* on top of that, plus the missing primitives.

## What already exists (don't rebuild)
- **Rule** = target (site/app) + treatment (`blocked`/`limited`/`allowed`) + `schedule` {start "HH:MM", end "HH:MM", days [1..7]} + `enabled`. CRUD via RuleStore + `/rules`.
- **Always-blocked = a `blocked` rule with no schedule. Always-allowed = an `allowed` rule.** These lists ALREADY exist — they're the Rules page's Blocked/Allowed sections.
- **Recurring schedules** already work: `scheduleActive()` evaluates {start,end,days}. So Opal's "Create Schedule / Work Time 9–5 weekdays" = a `blocked` rule with that schedule. Already expressible.
- **Time limits** = the **allowance** system (base + earned + bank, 5:1 earn). Opal's "Set Time Limit / Open Limit" = a `limited` treatment rule spending the daily allowance. Already expressible.
- **Active countdown** primitive exists on the pill (FocusModeController.Period.floorEndsAt).

## What's MISSING (the actual build)
1. **Timed / one-shot expiring blocks** — the "block Facebook for an hour" primitive. Rules have NO expiry; a created block is permanent (the bug Ameer hit). **This is the keystone.**
2. **The Opal Blocks UI** — the page that makes all of the above *feel* like Opal: an active-block "Now" card with a live countdown, the New-Block / Block-Now / Create-Schedule / Set-Time-Limit entry points, and templates.
3. **Per-block difficulty** — Opal's Easy / Hardcore (how hard to bypass). We have account-level Strict Mode but no per-block difficulty.

---

## FEATURE 1 — Timed blocks (`expires_at`) — THE KEYSTONE
A block can auto-lift after a duration. "Block Facebook for 1 hour" → a rule that enforcement stops applying at the expiry, automatically.

**Backend (migration + model + endpoints):**
- Migration: `ALTER TABLE rules ADD COLUMN expires_at TIMESTAMPTZ DEFAULT NULL;` + a partial index `WHERE expires_at IS NOT NULL`. null = no expiry (permanent / schedule-driven).
- `RuleCreate`/`RuleUpdate` accept `expires_at: Optional[datetime]` (+ `clear_expires: bool` on update). `_rule_to_dict` returns it.
- No server cron needed — enforcement is client-side; but a tidy-up: `/rules` GET may omit returning expired one-shots, or leave them (the Mac filters). Keep server dumb; Mac enforces.

**Mac (model + enforcement):**
- `Rule.expiresAt: Date?` (coding key `expires_at`). RuleCreatePayload/UpdatePayload gain it.
- `EnforcementResolver.scheduleActive(schedule:expiresAt:at:)`: FIRST check `if let exp = expiresAt, date >= exp { return false }` — an expired rule is simply not active (the block lifts). Thread through `activeRuleSets`.
- A lightweight reaper (RuleStore 60s timer, or on each sync): hard-delete rules whose `expires_at` passed > ~1h ago, so expired one-shots don't pile up. (Enforcement already ignores them the instant they expire; the reaper is just cleanup.)
- **Strict-mode interaction (IMPORTANT, the trap Ameer hit):** a timed/one-shot block must STILL auto-lift at expiry even under strict mode — expiry is the block doing what the user asked, not "loosening." So the expiry check is unconditional; strict mode never keeps a timed block alive past its expiry. (Strict mode only gates the user *manually* deleting a *permanent* block early.)

**The coach + chat (close the over-promise):**
- `ProposedRule` gains `duration_minutes: Optional[int]`. When the user says "for an hour", the coach sets duration_minutes=60; the Mac computes `expires_at = now + duration` on create. The coach's reply states it honestly: "blocked until 11:46" when timed, "blocked indefinitely" when not.
- Charter: if the user gives a duration, ALWAYS carry it as duration_minutes; if they don't, ask "for how long, or indefinitely?" before an indefinite block (so it never silently makes a permanent block the user can't easily undo under strict mode).

---

## FEATURE 2 — The Opal Blocks page (UI rebuild)
Rebuild the Blocks experience in the dashboard (or as the Rules tab's primary view), mapped onto rules + allowance.

**The "Now" card** — when any block is active (a timed one-shot, OR a scheduled window currently in-effect), show Opal's active card: block name, **live countdown** to expiry/window-end ("Remaining 47:23"), a "Blocking" pill, and a stop affordance (stopping a timed block early = loosening → strict-mode-gated). Reuses the countdown pattern.

**Entry points (Opal's "More Ideas"):**
- **Block Now** → pick targets + a duration → creates timed `blocked` rules (`expires_at = now+duration`). The instant "block X for an hour" flow, now with a real timer.
- **Create Schedule** → targets + a {start,end,days} window → recurring `blocked` rules. (Already the schedule primitive.)
- **Set Time Limit** → targets + a daily limit → `limited` rules spending allowance. (Already the allowance primitive; surface the config.)

**Block editor** (mirror Opal's): Apps/Sites Blocked (multi-select targets), Difficulty (Feature 3), Time (a duration for one-shot, OR a window + days for recurring). Save → creates the underlying rule(s).

**Templates** (Opal's Work Time / Morning / Deep Work Hour / Wind Down): pre-filled block editors. Pure convenience on top of Create-Schedule — ship a small starter set.

**Always-blocked / always-allowed:** surface the existing Blocked/Allowed rule sections clearly within Blocks (an "Always blocked" list = blocked rules with no schedule + no expiry; "Always allowed" = allowed rules). No new data — just present them as Opal-style lists you can add/remove from.

**Visual:** match the app's existing dark/coral system (NOT Opal's green) — clone Opal's *structure/affordances*, not its palette ([[feedback-app-design-no-paragraph-subtitles]], the existing Rules card styling).

---

## FEATURE 3 — Per-block difficulty (Easy / Hardcore)
Opal's difficulty = how hard it is to bypass a block. We have account-level Strict Mode (partner-gated loosening) but nothing per-block.
- Add `difficulty` to a rule: **easy** (can disable/stop anytime) vs **hard** (stopping/deleting early requires friction — a delay, a typed confirmation, or the partner unlock under strict mode). Stored on the rule (a new column or folded into a `meta` jsonb).
- v1 can be lean: `easy` = normal; `hard` = the existing strict-mode-style gate applied per-rule (typed-confirm or partner code to lift early). The timed expiry still always auto-lifts regardless of difficulty.
- This is the lower-priority slice — ship Features 1+2 first; difficulty can follow.

---

## Build sequence (slices)
1. **Slice A — timed blocks (Feature 1).** `expires_at` end-to-end (backend column + Mac model + enforcement check + reaper) + the coach proposing `duration_minutes` + honest copy. **This fixes the bug Ameer hit and is the keystone primitive.** Also: delete/timebox the current permanent Facebook block.
2. **Slice B — the Blocks page (Feature 2).** The "Now" active card w/ live countdown, Block Now / Create Schedule / Set Time Limit entry points, the block editor, always-blocked/allowed lists, a starter template set. The big UI lift.
3. **Slice C — difficulty (Feature 3).** Per-block easy/hard + the per-rule lift gate.

Each slice: build green, and because this is the "plan deeply / no half-working controls" surface, **live-verify each control actually enforces** before calling it done (a created timed block must actually block, then actually lift at expiry; a schedule must engage in-window; a limit must spend allowance).

## Open questions for Ameer
1. **Where does the Blocks page live** — bring back a dedicated "Blocks" sidebar tab (like Opal / the old page), or make it the Rules tab's main view? (Recommend: rename/relaunch the Rules tab as **Blocks** with this Opal layout — one place for all block/limit/allow.)
2. **Difficulty (Slice C) priority** — worth doing, or is timed-blocks + the Opal page enough for now?
3. **The current permanent Facebook block** — delete it now, or convert it to a 1-hour timed block as the first dogfood of Slice A?
4. **App blocking by category** — Opal blocks "1 Category + 5 Exceptions" (app categories). We block by explicit bundle id / domain. Category-level blocking is a bigger lift (needs a category taxonomy) — defer, or in scope?

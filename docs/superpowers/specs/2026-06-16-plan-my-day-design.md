# Plan My Day — Conversational Day-Planner Design Spec

**Date:** 2026-06-16
**Status:** design — for Ameer's review before build
**Builds on:** the conversational coach (`2026-06-13-conversational-coach-design.md`), Daily Focus + sessions (`2026-06-12-daily-focus-and-coach-powers-design.md`), the Deep Work Protocol (`2026-05-18-deep-work-protocol.md`). This is the "Enter + Prepare" stage made conversational.

## What exists today (the starting point)
- `/coach/chat` — the coach converses, knows the user's goals + the current time, and can emit a single `proposed_focus` (one focus + a daily target) that the pill renders as one "▶ Start" button.
- The chat is ephemeral (in-memory, lost on close), text-only, single-focus.
- Sessions, the Today schedule (Time Blocks), and block→auto-start (`ScheduleManager.onBlockChanged → FocusModeController.activate`) all exist and work.

## The gap
When the coach builds a *whole-day schedule* (several blocks), it can only talk it — there's no way to turn that into a real, scheduled, auto-starting day. And every conversation starts from zero. This spec closes both.

---

## FEATURE 1 — Structured day plan → confirmable session cards → real blocks (the headline)

The chat's terminal output for a multi-block plan is a **structured plan**, not prose.

### Backend
- Extend the `/coach/chat` response with `proposed_plan` (alongside the existing single `proposed_focus`):
  ```json
  { "reply": "...",
    "proposed_focus": null,
    "proposed_plan": {
      "sessions": [
        {"title":"Interview prep — LeetCode", "intent_text":"one LeetCode medium, pair-programming style",
         "start_time":"12:00", "duration_minutes":90},
        {"title":"Intentional v1", "intent_text":"finalize v1 build", "start_time":"14:00", "duration_minutes":60}
      ]
    }
  }
  ```
- Charter: emit `proposed_plan` only on convergence to a *day shape* (the user asked for a schedule / multiple things + agreed to the rough breakdown). `start_time` uses the injected real current time; sessions are ordered, non-overlapping, and respect stated constraints (meetings, commute, the game). `proposed_focus` stays for the single-thing case; a turn emits at most one of the two.
- Validation: each session title ≤60, intent_text ≤140, duration 5–600, start_time HH:MM 24h; drop malformed sessions; if none valid, plan = null (reply still returns).

### Mac (the confirm UI)
- The chat renders `proposed_plan` as a **stack of session cards** above the composer — each shows time range + title + duration, with a per-card checkbox (default checked) and a tap-to-edit (time/duration).
- A primary **"Add N sessions to today →"** button + a secondary "Not now."
- Accept → for each checked session, create a **Time Block** on today's schedule (reuse the schedule-block creation path — `CREATE_SCHEDULED_SESSION` / `ScheduleManager`), carrying `intent_text` so relevance scoring works, and bound to a Daily Focus. The existing `ScheduleManager.onBlockChanged` auto-starts each session at its block time. So the accepted plan becomes a real day the app walks the user through.
- Per-card reject (uncheck) excludes it; edit adjusts the block before creation. Overlaps with existing blocks are flagged, not silently merged.

### Why this is the keystone
Without it, "plan my day" is a chatbot. With it: talk → review → your day is scheduled and auto-runs. Build this first.

---

## FEATURE 2 — Continue previous conversations (persistence)

### Backend
- New table `coach_chats` (migration): `id, account_id, created_at, updated_at, title (short, coach- or first-message-derived), messages (jsonb array of {role,content}), status (open|archived)`.
- `/coach/chat` gains an optional `chat_id`: when present, the turn appends to that stored thread (server loads history, no need for the Mac to send the whole thread every time — though it still can). When absent, a new chat row is created and its `id` returned.
- `GET /coach/chats` (recent, newest first, title + updated_at + id) and `GET /coach/chats/{id}` (full thread) for resuming.
- Title: set from the first user message (truncated) or a coach-generated one-liner.

### Mac
- The chat header gets a small **history affordance** (a list/dropdown of recent chats by title + date). Tapping one loads it and the user can continue where they left off.
- A new chat starts fresh; resuming sends `chat_id` so the server has the context.
- Pairs with memory (Feature 8): a saved thread is durable context the coach can draw on.

---

## FEATURE 3 — Copy the whole conversation
- Mac-only: a copy icon in the chat header → serializes the thread to plain text ("You: …\nCoach: …") onto the clipboard + a "Copied" toast. Trivial.

---

## FEATURE 4 — Re-plan / mid-day adjust
- The user reopens the chat (or taps "Re-plan today") when the day shifts. The coach context includes: the current real time, today's *remaining* accepted blocks (and which already happened), and the unspent goal time. It re-plans only the remaining hours.
- Mechanically: same `proposed_plan` flow, but accepting **replaces/updates** the remaining future blocks rather than appending (past/in-progress blocks are untouched). A clear "this replaces your afternoon" confirmation.

---

## FEATURE 5 — Reads your real calendar (plan around reality)
- Integrate the user's calendar (Google Calendar) so the coach plans *around* real meetings instead of needing to be told ("a game 3–6pm").
- Backend: OAuth + a read of today's events (busy blocks: title, start, end); inject into the chat context as "TODAY'S CALENDAR: 15:00–18:00 busy (World Cup game)". The coach treats these as immovable and schedules focus around them.
- This is a larger lift (OAuth, token storage, calendar API). Sequence it after Features 1–3. Privacy: read-only, only today's busy windows leave into the coach context (titles optional per a privacy toggle, consistent with `coachTelemetryLevel`).

---

## FEATURE 6 — Voice input
- The Deep Work "Enter" stage was always meant to be a *spoken* declaration — lower friction than typing for an ADHD brain mid-task.
- Mac: a mic button in the chat composer → on-device transcription (macOS `SFSpeechRecognizer` or a local Whisper-class model, consistent with the on-device-sensing principle) → fills the input → user sends. Text remains the fallback.
- Sequence after the text flow is solid.

---

## FEATURE 7 — Honesty when it can't fit your ask
- Charter rule: when the user's requested time doesn't fit the available window (e.g. "3h each" but only 4h before the game), the coach must **flag the squeeze explicitly** ("You asked for 3h each, but with the game at 3pm there's only ~4h — I gave interview prep 1.5h and Intentional 2.5h; want to drop something or move the game?") — never silently compress. Small charter change, ship with Feature 1.

---

## FEATURE 8 — The plan feeds the reckoning
- The accepted day plan IS the morning commitment. The evening review (Today mirror) and the partner/parent email rate adherence against the *planned* blocks vs what actually happened. Ties planning to accountability (the core loop). Mostly a data link — the accepted plan's blocks + their session outcomes are already recorded; the reckoning just reads "planned X, did Y."

---

## Data model summary (new)
- `coach_chats` table (Feature 2).
- `/coach/chat` response gains `proposed_plan` (Feature 1) + optional `chat_id` round-trip (Feature 2).
- Accepted plan → existing Time Block + Daily Focus rows (no new model for Feature 1 — it reuses the schedule).
- Calendar tokens (Feature 5) — a `calendar_connections` table, later.

## Build sequence (slices)
1. **Slice A — confirmable day plan** (Feature 1 + 7): `proposed_plan` in the API + charter, the session-card confirm UI, accept → real auto-starting blocks, honesty-on-squeeze. *This is the one that makes the feature real.*
2. **Slice B — conversation continuity** (Features 2 + 3): persist/resume chats + copy. Cheap, high-everyday-value.
3. **Slice C — re-plan** (Feature 4): mid-day adjust against remaining time/blocks.
4. **Slice D — calendar read** (Feature 5): the big accuracy multiplier; larger lift (OAuth).
5. **Slice E — voice** (Feature 6): friction reduction once the loop is proven.
6. **Reckoning link** (Feature 8): fold in as the plan becomes durable.
- (Memory / Mem0 is its own track — it supercharges all of these but is specced separately.)

## Open questions for Ameer
1. **Accepted blocks: auto-start or just scheduled?** Do the planned blocks *auto-start* a focus session at their time (full enforcement) like scheduled blocks do today, or just appear on the timeline as reminders you start manually? (Recommend: auto-start — that's the point.)
2. **Calendar (Slice D): worth the OAuth lift soon, or later?** It's the difference between planning around reality vs. you telling it your meetings.
3. **Conversation persistence scope:** keep all chats forever, or auto-archive after N days? (Recommend: keep, with archive.)
4. **Voice (Slice E): on-device only (privacy) — confirm.** And is it a v1 priority or a fast-follow?

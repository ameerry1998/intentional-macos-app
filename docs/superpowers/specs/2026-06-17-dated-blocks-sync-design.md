# Dated Focus Blocks — Cross-Device Sync Design (research → recommendation)

**Date:** 2026-06-17
**Status:** research synthesis + recommendation — for Ameer's decision before implementation.
**Problem:** the coach creates **dated one-off blocks** ("2026-06-19 10:00–11:30"), but the schedule is **recurrence-based** (`active_days`) and **backend-source-of-truth**, so today's dated blocks get wiped by the backend pull and future ones live invisibly in a local file. Need: persist them + see a week view + keep **Mac and iPhone in sync**.

## What the research found (3 parallel investigations)

### Backend — there is ONE schedule system, not two
- The iPhone's old `/schedule/blocks` was **renamed into the Mac's `/time_blocks`** (migration `019`) and now 301-redirects. Both apps already hit `/time_blocks`, account-scoped (JWT **or** X-Device-ID). Cross-device sync is already wired — they just share a table.
- That table is **purely recurring** — `active_days INTEGER[]` (ISO weekdays). **No `date` column anywhere.** Nothing in the DB can say "a block on June 19th that doesn't repeat."
- A backend cron (`time_block_scheduler.py`) already fires sessions when `minute_of_day` matches + weekday ∈ active_days, and **already dedups by calendar date** via `focus_sessions`.

### iPhone — same recurring-only model; iOS can't natively do a dated block
- iPhone blocks are also `active_days`-only (no date). Enforcement = `DeviceActivityMonitor` extension applying `ManagedSettingsStore` shields.
- **`DeviceActivitySchedule` is fundamentally "time-of-day + repeats," NOT a calendar scheduler** — its interval is `DateComponents(hour,minute)`; a specific Y-M-D `repeats:false` schedule is **documented-flaky** (`intervalDidStart` often never fires). Hard **~20-activity cap**.
- A one-off dated block on iOS is only doable by **emulation** (register a daily schedule, self-gate on the date in the extension — extending the existing weekday-gating — then tear it down) **or** by the path the iPhone is **already migrating toward**: the Spec-2 `TimeBlocksService` registers **no DeviceActivity at all** and relies on **backend cron + silent APNs** to fire sessions.

### Industry standard
- One row per block: **one-off = explicit start/end; recurring = RRULE (RFC 5545)**. Store **local wall-clock + IANA timezone** (not pure UTC) so "9am weekdays" survives DST. Clients are caches; **server-authoritative last-write-wins** on `version`/`updated_at` + tombstones. CRDTs are overkill for a 2-client app.
- For iOS, real apps (Opal/Jomo/ScreenZen) **don't schedule far-future dated DeviceActivities** — they keep durable weekly schedules and **re-register only the next ~48–72h** of occurrences on launch / BGTask, and apply the shield **immediately** for "start now."

## Recommended design

### 1. Data model — add a nullable `date` to `time_blocks` (the keystone)
`ALTER TABLE time_blocks ADD COLUMN date DATE` (+ partial index on `(account_id, date)`), semantics:
- **`date IS NULL` → recurring** (honor `active_days`, today's behavior — unchanged).
- **`date = 'YYYY-MM-DD'` → one-off** (ignore `active_days`, fire only on that date).

Plus a `timezone` (IANA) column for correctness. This is the **minimal** extension — one table, one endpoint, one cron, one client contract — and it **syncs to both Mac and iPhone for free** because both already read `/time_blocks` with the same account. (Full RRULE is the gold standard but overkill: our recurrence is just weekday flags. Note RRULE as a future evolution if recurrence gets richer.)

**Sync caveat to decide:** `PUT /time_blocks` is currently **atomic replace the whole account's set**. Fine for full-set push, but two clients PUTting concurrently = last-writer-wins on the *entire set* (a race). For v1 this is acceptable (matches today); a per-row `PATCH/DELETE` + delta-pull is the more robust follow-up.

### 2. Mac — kill the local-file home; make the pull date-aware (this fixes the disappearing bug)
- Push **all** coach dated blocks (today *and* future) to `/time_blocks` **with their `date`** — retire `coach_future_blocks.json` as the home. They become real backend rows.
- `pullFromBackend` becomes date-aware: a day's blocks = (recurring rows whose weekday matches) ∪ (dated rows whose `date` == that day). The pull **no longer wipes** dated blocks because they're now real rows that come back on pull.
- **Day / Week toggle** on the schedule: Week view renders 7 days, each = recurring + dated rows for that date. Directly answers "let me see a week view."

### 3. iPhone enforcement — the one real fork (needs your call)
- **Recurring blocks:** keep the existing per-weekday DeviceActivity schedules.
- **One-off dated blocks — two options:**
  - **(A) Backend cron + APNs** *(recommended)* — the cron already targets an exact minute + dedups by date; extend it to also fire `date`-matched rows and push a silent APNs to start the session. This is the Spec-2 direction the iPhone is **already moving to**, and it's **clean for exact dates**. Trade-off: best-effort (depends on silent-push delivery; weaker than a registered OS schedule when the app is killed).
  - **(B) DeviceActivity emulation** — register near-term (next ~48–72h) one-off occurrences as daily schedules self-gated on the date, refreshed via BGTask. More robust app-killed, but fights the ~20-activity cap + the documented one-off-date flakiness, and is materially more code.

**Recommendation: (A) cron + APNs** — it matches the migration direction, is far less code, and exact-date firing is its strength; we accept "best-effort on iPhone, honestly communicated." The Mac enforces dated blocks reliably via its own schedule loop regardless.

## Build sequence (if approved)
1. **Backend:** `date` (+ `timezone`) on `time_blocks`; round-trip in DTO/PUT/GET-today; cron fires date-matched rows. Deploy.
2. **Mac:** push coach blocks with `date`; date-aware pull/merge; retire local future-store; Day/Week toggle. *(Fixes the bug + adds the week view.)*
3. **iPhone:** read dated rows in the week/schedule UI; enforcement via the chosen path (A recommended).
4. *(Follow-up)* per-row PATCH/DELETE + delta-pull for race-free multi-client edits.

## Open decision for Ameer
**iPhone one-off enforcement: cron + APNs (recommended, lean, exact-date, best-effort) vs DeviceActivity emulation (robust app-killed, but cap-bound + flaky + more code)?**

## Mac enforcement sanity (Step 4, implemented 2026-06-17)
Audited the `recalculateState` → `onBlockChanged` enforcement path after making
`todaySchedule.blocks` a projection of `allBlocks` (recurring-matching-today ∪
dated-today):
- `recalculateState` resolves `currentBlock` purely from `todaySchedule.blocks`
  by `contains(minuteOfDay:)` — it never branches on recurring vs one-off, so
  today's dated blocks drive sessions identically to recurring ones.
- `AppDelegate.scheduleManager.onBlockChanged` consumes `(block, state)` only;
  it has no recurring-only assumption.
- `nextUpcomingBlock` / `remainingBlocks` / `todayBlockCount` all read
  `todaySchedule.blocks` → automatically include today's dated blocks.
- The only `activeDays` use in `AppDelegate` is `BedtimeConfig.activeDays`
  (unrelated to `FocusBlock`).
**Finding:** no code change needed for enforcement; the projection is sufficient.

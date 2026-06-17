# Schedule / Time-Blocks Sync — Exhaustive Audit + Correction Plan

**Date:** 2026-06-17
**Why:** dated coach blocks keep vanishing; a 15:00–16:30 block produced a 3:06 PM→11:59 PM session. We patched 3 races and hit a 4th — so this is a full function-by-function trace of the sync across the Mac app + backend, every bug ranked, and the complete fix plan. Drives the careful rewrite.

## Root causes (the short list)
1. **Bug #1 — ID letter-case round-trips (CRITICAL).** Mac generates block IDs UPPERCASE (`UUID().uuidString`); Postgres returns them lowercase; the Mac adopts the lowercase set. So every id-keyed check fails — the one-shot drain's "already migrated?" dedup NEVER matches → it re-migrates + re-pushes the same blocks every 60s (dupes + churn), and `updateBlock`/`removeBlock` `firstIndex(by id)` silently miss.
2. **Bug #9 — backend empty-PUT wipes everything (CRITICAL).** `PUT /time_blocks` does `DELETE all for account` then `if request.blocks: INSERT`. An empty push erases the whole account. And delete+insert are two separate REST calls — not transactional (a failure between them leaves the table empty).
3. **Bug #2 — Mac sync isn't serialized (CRITICAL, the "4th race").** 9 push call-sites + 3 pull call-sites all fire `Task{}` into one `allBlocks`, coordinated only by a single `Bool` (`pendingPush`) that's cleared the instant a 200 lands. Overlapping pull/push → a stale GET overwrites a just-added block; two concurrent PUTs → last-finisher wins.
4. **Bug #3 — the drain isn't actually one-shot.** Runs on EVERY pull (no receipt); only stops when the file rename succeeds, which (with #1) it never cleanly does.
5. **Bug #5 — the dashboard strips the date off dated blocks.** Editing today's schedule rebuilds blocks with no `date`/`activeDays` → coerces a one-off dated block into recurring-every-day (or drops it).
6. **Bug #8 — the midnight session.** Nothing ends a scheduled session at the block's end time: `FocusModeController.activate` stores no end; the synthetic backing block is hard-coded `endHour:23,minute:59`; the backend session `expires_at = now+12h`; the cron END only fires on exact-minute `==`. So a 15:00–16:30 block runs to 23:59 / 12h.
7. **Bug #7 — a single invalid block (end≤start) 400s the whole PUT** → `pendingPush` stuck → all syncs retry the same bad payload forever.
8. **Bug #10 — cron START/END use exact-minute `==`** → any tick drift/restart skips it; Mac-auto-started sessions (no `time_block_id`) are never cron-ended.

---

## Full audit

(verbatim from the deep-dive trace)

### Data flow + every sync trigger
Pulls: app launch, `didBecomeActive`, 60s timer. Pushes (9): `addBlock(onDate:)` (coach dated), `setTodaySchedule` (dashboard save), `addBlock` (quick), `updateBlock`, `removeBlock`, `pushBlockBack`, `setBlockIntention`, the drain, + retries. All into one `allBlocks`, one `pendingPush` Bool.

### Function-by-function (file:line · role · bug)
**ScheduleManager.swift:** `allBlocks`(414, source of truth, mutated 9 ways no lock), `todaySchedule`(407, today projection), `pendingPush`(680, leaky lock), `wire/startBackendSync`(570/575, init+foreground+60s), `pullFromBackend`(597, overwrites allBlocks; drains every pull), `pushToBackend`(714, adopts lowercased ids — Bug#1; no coalesce — Bug#2), `pushAllBlocks`(813, alias; doc mismatch Bug#6), `syncTodayIntoAllBlocks`(660, can drop dated-today on empty edit — Bug#5), `projectTodayFromAllBlocks`(643), `blocks(forDate:)`(1311, the projection), `block(from:)`/`dto(from:)`(683/696, dto sends UPPERCASE id — Bug#1 origin), `addBlock`(760), `addBlock(onDate:)`(787, coach dated), `setTodaySchedule`(743, dashboard save — Bug#5), `updateBlock`/`removeBlock`(875/887, today-only + id-miss Bug#1), `drainFutureBlocksIntoBackend`(838, not one-shot Bug#3 + case dedup Bug#1), `recalculateState`(1012, no push), `mondayOfWeek` is at AppDelegate:2897.
**BackendClient.swift:** `getTimeBlocks`(2759, nil≠empty, correct), `putTimeBlocks`(2777, nil on non-200 → stuck retry Bug#7).
**AppDelegate.swift:** `onBlockChanged`(1158), `handleScheduledFocusBlockStart`(2629, no end — Bug#8), `createDatedBlocksFromPlan`(2868, end math correct), `injectSyntheticBlockForCurrentPeriod`(2987, hard-coded 23:59 — Bug#8 literal source), `applyFocusSession`(2945, 23:59 too).
**MainWindow.swift:** `handleGetWeekSchedule`(2473, week grid, correct), `handleSetSchedule`(2390, strips date/days — Bug#5).
**Backend main.py:** `replace_time_blocks`(4781, DELETE-all + conditional INSERT, non-transactional — Bug#9), `_row_to_time_block`(4717, lowercases id — Bug#1), `_create_focus_session`(3198, expires_at=12h — Bug#8). **time_block_scheduler.py:** `time_block_tick`(28, exact-minute `==` — Bug#10).

---

## Correction plan
- **A. Serialize the Mac sync (Bug#2):** make sync single-in-flight + coalesced (an `actor`/SerialSyncEngine). One push at a time; rapid edits collapse to one trailing push; pull returns early (really, not via the leaky Bool) while a push is in-flight or dirty; adopt-response only if it matches the payload's "push epoch."
- **B. Canonical lowercase IDs (Bug#1):** generate ids `.lowercased()`, lowercase on decode; all id compares `.lowercased()` both sides. Single-point fix for the drain loop + edit/remove misses.
- **C. Drain truly one-shot (Bug#3):** a receipt file (`migration_future_blocks_v1.json`), run once after first successful pull, dedup by lowercased id, retire the file only after confirmed push + receipt; never re-run if receipt exists.
- **D. Backend PUT safe (Bug#9):** refuse a truly-empty push that would clear a non-empty account unless `confirm_empty:true`; make replace atomic via a Postgres function (single txn); prefer diff-upsert by `block_id` + delete-missing over delete-all.
- **E. Client never pushes transient-empty (Bug#9 client side):** guard `pushToBackend` to abort if `allBlocks.isEmpty` while the server set was non-empty and no explicit clear-all; audit `syncTodayIntoAllBlocks` to never zero out dated/other-day rows.
- **F. Dashboard preserves dated blocks (Bug#5):** `handleSetSchedule` forwards `date`/`activeDays`/`isOneOff`; edits operate on `allBlocks` rows by id, preserving the one-off identity.
- **G. Session end = block end (Bug#8/#10):** `activate(scheduledEndAt:)`; Mac one-shot deactivate timer at block end; stop injecting 23:59 (use the period end); set session `expires_at` to the block's computed end; cron START/END use `>=` range matching + back-fill missed ENDs.

## Verification gates (before claiming fixed)
1. ID round-trip unit test. 2. Backend: empty PUT on non-empty account is no-op; concurrent PUTs lose no rows. 3. Integration: 3 dated blocks across 3 days survive a foreground pull + a dashboard save + 5 min of ticks, no dupes/vanish. 4. Live GUI (VM): a 15:00–15:30 dated block auto-starts at 15:00 and ENDS at 15:30, not 23:59.

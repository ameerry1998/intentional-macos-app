# Cross-repo log — Accountability Modes (2026-06-30)

Authoritative hand-off for the solo/partner accountability-mode feature (fixes dogfood **B7**: strict-on-with-no-partner = permanent lockout; also kills the remove-partner instant-unlock bypass).

Spec: `docs/superpowers/specs/2026-06-30-accountability-modes-design.md` · Plan: `docs/superpowers/plans/2026-06-30-accountability-modes-plan.md` · Mockup: `docs/strict-mode-lock-methods-v1.html`

## What landed where

**Mac (`intentional-macos-app`, branch `puck-mac-tiein`):**
- `b11bf43` A2 — `AccountabilityMode` enum (solo/partner/unset, local mirror `accountabilityMode`), D8 one-shot migration (confirmed partner → partner; strict-no-partner → **solo, the un-trap**; else unset) wired after the first successful partner-status sync; tolerant BackendClient methods (nil on 404 — endpoints not yet deployed); 13/13 standalone tests.
- `0b4b8f6` A3+A4 — Accountability page 4-state machine (unset picker "How do you want to stay accountable?" → solo card / partner invite / partner confirmed; solo skips the invite flow entirely); strict-enable gates on mode-chosen; solo strict-off = visible cancellable 24h countdown (`REQUEST_STRICT_DISABLE`/`CANCEL_STRICT_DISABLE`, backend row + `strictOffPendingAt` local fallback), expiry runs the same `applyStrictModeState(false)` path as partner-verified disable (launch/foreground/heartbeat check); solo `strict_mode_locked` refusals point at the countdown; a pending countdown is retired when mode ≠ solo.
- `e214ec4` A5+A6 — removing a CONFIRMED partner requires an active partner-unlock window (it IS the partner→solo switch) and **no longer disables Strict Mode**; pending invites remove freely. Solo bedtime unlock = **2/month emergency unlocks** ("until wake" via `BedtimeEnforcer.markReleasedUntilWake()` → `markReleased()` + one-shot wake-boundary expiry timer; backend counter with local month-key fallback; button disabled at 0).

**Backend (`intentional-backend`, branch `feat/accountability-modes`, **NOT pushed/deployed**):**
- `fbe2381` — migration `039_accountability_modes.sql` (`accounts.accountability_mode`, `strict_mode_disable_requests`, `emergency_unlocks`, RLS) + 6 endpoints + 27/27 tests. Partner→solo PUT is server-gated: active unlock window OR inline `unlock_code` verified against the same one-time hash `/unlock/verify` trusts.

## Wire formats (Bearer JWT or X-Device-ID)

| Method/Path | Request | Success | Errors |
|---|---|---|---|
| GET `/accountability/mode` | — | `{"mode":"solo"\|"partner"\|null}` | 401 |
| PUT `/accountability/mode` | `{"mode", "unlock_code"?}` | `{"mode":...}` | 403 `partner_unlock_required`, 422 |
| POST `/strict_mode/disable_request` | — | `{"id","requested_at","takes_effect_at"}` (now+24h) | 409 `disable_request_already_pending` |
| GET `/strict_mode/disable_request` | — | `{"request":{...}\|null}` | — |
| POST `/strict_mode/disable_request/cancel` | — | `{"cancelled":true}` | 404 `no_active_disable_request` |
| POST `/bedtime/emergency_unlock` | — | `{"used","remaining"}` | 409 `no_emergency_unlocks_left` |

Semantics: "active" disable request = not cancelled AND `takes_effect_at` future (past = spent; Mac applies locally). Emergency unlocks: 2 per UTC calendar month, month-key rollover, no cron.

## Deploy handoff

1. ~~Apply `migrations/039_accountability_modes.sql`~~ — **DONE 2026-07-02**, applied directly to production Postgres (us-west-2 session pooler, single transaction) and schema-verified: column + CHECK, both tables with RLS ON, index present, 6 existing accounts untouched (mode unset).
2. ~~Merge/deploy the endpoints~~ — **DONE 2026-07-02**: fast-forwarded `feat/accountability-modes` → `main`, pushed (`fbe2381`); deploy went live in ~90s. Smoke-verified in production: `/accountability/mode` 401, `/strict_mode/disable_request` 401, `/bedtime/emergency_unlock` 405-on-GET — all new-code responses (were 404).
3. The Mac now syncs mode + countdown + emergency counter to the backend (local mirrors remain the offline fallback).

## Follow-ups

- **iOS (puck-ios):** adopt `accountability_mode` for the bedtime unlock UI (solo → emergency unlock instead of partner code). Mac-first per spec.
- **Live VM verification** of the whole flow (pick-solo skips invite; countdown start/cancel/expiry; remove-partner gate; emergency unlock burn/cap) — queued with the global VM pass alongside the hourly-commitment v2 + simplification work.
- `BedtimeEnforcer.markReleased()` had no Mac-side caller before this work (the partner bedtime release was evidently never wired on Mac) — worth a look at whether partner-mode bedtime release should use the same until-wake path.

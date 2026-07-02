# Strict Mode (App Persistence)

Strict mode is an **independent toggle** (`strictModeEnabled` in UserDefaults), gated by the account's **accountability mode** (2026-06-30, spec `docs/superpowers/specs/2026-06-30-accountability-modes-design.md`): the user picks **solo** (loosening waits behind a visible, cancellable 24h countdown) or **partner** (a 6-digit code from the partner unlocks) on the Accountability page before Strict Mode is available. Invariant: *a lock never exists without a working key.*

**Default: OFF.** Existing users upgrading will have strict mode off (UserDefaults returns false for missing keys).

When `strictModeEnabled` is true:
1. **Login item registered** — auto-start on login (macOS 13+, `SMAppService`)
2. **Strict mode flag file** — `~/Library/Application Support/Intentional/strict-mode`
3. **Watchdog LaunchAgent** — relaunches app if force-quit (checks flag file)
4. **SIGTERM handler** — skips no-relaunch marker when strict mode active

## Enabling Strict Mode
- Requires `AccountabilityMode.current() != nil` (the user picked solo or partner on the Accountability page)
- User toggles ON in Accountability tab → confirmation dialog → `SAVE_STRICT_MODE { enabled: true }`
- Swift validates the mode before saving

## Disabling Strict Mode
- **Partner mode:** partner code (the existing `REQUEST_UNLOCK` / `VERIFY_UNLOCK` flow) — code emailed to partner → inline entry → verify → disabled. Swift validates `temporaryUnlockUntil` is in the future.
- **Solo mode:** `REQUEST_STRICT_DISABLE` starts a visible 24h countdown (backend `strict_mode_disable_requests`, local mirror `strictOffPendingAt`). Cancellable via `CANCEL_STRICT_DISABLE`. On expiry (launch/foreground/heartbeat check) the same `applyStrictModeState(false)` path the partner-verified disable uses runs. A pending countdown is retired if the mode isn't solo — the countdown can never disable strict in partner mode.
- **Removing a confirmed partner** requires an active partner-unlock window (it IS the partner→solo switch) and **no longer disables Strict Mode** (the old auto-disable was a one-click bypass; removed 2026-06-30).
- Solo bedtime: 2 emergency unlocks per calendar month ("until wake", counted + logged) replace the partner-code bedtime unlock.

## Cmd+Q Behavior

| Strict Mode | Cmd+Q Result |
|-------------|-------------|
| OFF | Quits immediately |
| ON | "Keep Running" only (must disable via dashboard with partner code) |

## Dashboard UI (Accountability Tab)

The "App Persistence" card in `renderLockState()` has four states:
1. **No confirmed partner** → grayed out toggle + info text ("Requires an accountability partner")
2. **Partner confirmed, strict OFF** → toggleable, confirmation dialog on enable
3. **Partner confirmed, strict ON** → checked/disabled toggle + "Request Code to Disable" button
4. **Code entry** → inline 6-digit code input + Verify/Cancel (tracked by `strictDisableState` variable)

## Edge Cases
- **Partner removed** → gated by the partner-unlock window when the partner is confirmed; on success mode becomes solo and strict is untouched (2026-06-30 — the old auto-disable bypass is gone). Pending/unconfirmed invites remove freely.
- **Strict flag arrives without a key** (e.g. the machine-wide daemon flag bleeding into a fresh install — the 2026-06-30 dogfood trap): the D8 migration assigns solo mode on sight, so a usable key always exists.
- **Cmd+Q with strict ON** → always blocks quit, regardless of lock mode

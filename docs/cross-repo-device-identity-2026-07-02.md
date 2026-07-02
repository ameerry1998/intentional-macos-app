# Cross-repo log — Device-scoped identity + self-healing login (2026-07-02)

Fixes **B8** (watchdog relaunch → logged out, blocks vanish; root cause in `docs/dogfood-bugs-2026-06-30.md` §B8). Spec: `docs/superpowers/specs/2026-07-02-device-identity-login-design.md`.

## Shipped
- **Backend `main` @ `1443263` — DEPLOYED 2026-07-02** (live-verified: both endpoints 422 on header-less probes). Migration **040** (`users.revoked_at`) applied to production Postgres + verified BEFORE the code deploy. `POST /auth/token_from_device` (X-Device-ID → 15-min JWT with `scope:device`; 403 `device_revoked`), `POST /devices/revoke` (partner-mode gate = unlock window OR one-time code, same helpers as accountability modes; revoke = `account_id→NULL` + `revoked_at`; only a real login re-binds). Scope enforcement on account-admin endpoints (`/auth/delete`, `/devices/link-legacy`, all `/partner/dashboard/*`). 21/21 new tests + 420 suite (2 pre-existing failures).
- **Mac `puck-mac-tiein` @ `47e9194` + security fixes `46f8e66`:** `DeviceIdentity` (machine-global `/Users/Shared/Intentional/device_identity.json` — any macOS user = same account; legacy `deviceId` stays a live mirror), `ensureAccessToken()` self-heal (throttled, offline-optimistic, revoked→honest signed-out, launch + 401-retry hooks), Settings "Sign out this device" (strict-off client gate → server revocation). 27/27 tests.
- **Security review: SHIP-WITH-FIXES, both fixes landed** — C1: mirror-wins-over-planted-file tamper guard (world-writable file replacement can no longer displace a proven identity or flip the bound flag; file auto-restored + tamper logged); I1: 404 no longer degrades to local sign-out.

## Remaining
1. **Production PKG install (Caity needed):** delivers the self-healing login to `/Applications` (retires the stale May-15 build the watchdog resurrects) — without it B8 still bites the production install.
2. **Daemon hardening (with the PKG):** daemon-owned `root:wheel` identity file (closes the residual C1 window for brand-new user contexts + the cross-user read exposure).
3. Live VM verification (kill→relaunch stays logged in; fast-user-switch same account; sign-out gates; tamper restore).
4. Backend repo note: unrelated uncommitted account-delete WIP left untouched in the main checkout; its future `DELETE /account` needs `require_full_scope`. Worktree `intentional-backend-wt-device-identity` left for inspection.

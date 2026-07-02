# Device-scoped identity + self-healing login (fixes B8)

> Status: design (user-approved 2026-07-02)
> Fixes: **B8** — watchdog relaunch comes back logged out, blocks vanish (root cause in `docs/dogfood-bugs-2026-06-30.md` §B8)
> Related: accountability modes (`2026-06-30-accountability-modes-design.md`) — sign-out inherits its gating

## Locked decisions (user, 2026-07-02)

- **D1 — Identity is per-DEVICE, not per-macOS-user.** "The same device needs to have the same blocks and everything." Any macOS user on the machine (arayan, Caity, anyone) gets the SAME account, blocks, and full app access. The deviceId moves to a machine-global store; per-user divergence is a bug, not a feature.
- **D2 — Login self-heals.** A restart/relaunch in any user context must come back logged in. The JWT becomes a cache: when missing/expired, the client silently re-mints it from the device identity. The login screen appears ONLY when the device is genuinely not bound to an account (fresh install or signed out).
- **D3 — Minted tokens are SCOPED.** `POST /auth/token_from_device` issues a token with `scope: device` — full normal-app surface (same power X-Device-ID already grants) but NOT account-admin (email change, partner management, data export, content-safety report access). Admin actions keep requiring a real login. (Marginal exposure of the plaintext deviceId ≈ zero vs today.)
- **D4 — Sign-out = server-side device revocation, accountability-gated.** "Sign out" revokes the device binding on the backend; the self-heal then fails BY DESIGN and the app shows a real signed-out state. Gates: client requires Strict Mode OFF first (turning strict off already costs the accountability key — solo 24h countdown / partner code), and server-side, partner-mode accounts require the partner-unlock window or inline `unlock_code` (reuse the exact `PUT /accountability/mode` partner→solo gate machinery). Closes today's force-a-logout-kills-blocks bypass.
- **D5 — Delivery pairs with a production reinstall.** The fix must ship in a new PKG replacing the stale May-15 `/Applications` build (needs Caity), and the machine consolidates to ONE current install (retire the caity-session era). Without this, the fix would wake the old-code zombie.

## Invariants

1. A restart preserves identity: the app comes back logged in regardless of which user session or binary resurrects it.
2. Every macOS user on the device sees the same account state.
3. The illegal state "device bound to an account but app logged out" is unrepresentable (self-heal); the state "device revoked" renders honestly as signed-out (no retry loop).

## Design

### Machine-global device identity (Mac)

New `DeviceIdentity` (small, pure, testable):
- **Store:** `/Users/Shared/Intentional/device_identity.json` — machine-global, readable/writable by every user, no admin needed. Shape: `{"device_id": "<64-hex>", "bound": true|false}`.
- **Read order:** shared file → legacy per-user UserDefaults `deviceId` (migrate UP into the shared file, one-shot) → generate new (existing 64-hex format).
- **Tamper resilience:** every user context keeps a UserDefaults MIRROR; if the shared file is missing/corrupt but a mirror exists, rewrite the shared file from the mirror (deleting the file is not a bypass — and server-side revocation is the only real unbind).
- `BackendClient` reads deviceId via `DeviceIdentity` (single source). Future hardening (root daemon owning the file via XPC) noted, not in this slice.

### Self-healing login (Mac)

- `ensureAccessToken()` in `BackendClient`: on keychain miss OR 401 from a JWT endpoint → `POST /auth/token_from_device` (X-Device-ID auth) → store in keychain + memory. Throttled (≥60s between attempts). On `device_revoked`/`device_unbound` response → set `bound=false`, flip to signed-out state, stop retrying.
- `isLoggedIn` becomes: keychain token exists **OR** (`DeviceIdentity.bound` and re-mint not yet refused) — offline-optimistic so bad wifi can't flash a logout. MainWindow's login gate consumes this.
- On successful mint, mark `bound=true`.

### Sign-out (Mac + backend)

- Dashboard Settings gains "Sign out this device". Client gate: Strict Mode must be OFF (toast otherwise: "Turn off Strict Mode first — that's the accountability step."). Then `POST /devices/revoke` (X-Device-ID; body may carry `unlock_code`); on 2xx: clear token, `bound=false`, show login. Server gate: if `accounts.accountability_mode == 'partner'` → require active unlock window OR valid `unlock_code` (same helpers as `PUT /accountability/mode`); solo/unset → allow (client gate + self-accountability; documented v1 gap: a terminal-savvy solo user can curl it — acceptable, they own the lockdown).
- Logging back in binds the device to whatever account authenticates (fixes wrong-binding permanently).

### Backend

- `POST /auth/token_from_device` — X-Device-ID → scoped JWT (`scope: device`) if the device row is bound to an account; 403 `device_revoked` otherwise. **Audit JWT-only endpoints** and enforce `scope: full` on account-admin ones (email/partner management, export, CS reports).
- `POST /devices/revoke` — marks the device row unbound (kills X-Device-ID auth for it too); partner-mode gate per D4.
- Both follow the existing X-Device-ID auth patterns; tests per repo convention.

## Non-goals

- No Secure-Enclave/device-bound keys (reintroduces the per-context fragility; later hardening).
- No change to what X-Device-ID can already access (that surface is the pre-existing status quo).
- No iOS work in this slice (backend contract is shared; puck-ios follows).
- No multi-account-per-device.

## Verification

- Standalone tests: DeviceIdentity read-order/migration/mirror-restore; isLoggedIn truth table (token / bound / refused / offline).
- Backend tests: mint (bound/revoked/scope), revoke (partner gate / solo).
- Live: kill app → relaunch → still logged in; fast-user-switch to another macOS user → same account/blocks; sign-out with strict on → refused; strict off → sign-out lands and self-heal stops; log back in → rebinds. Security review pass (auth change) before merge.

## Delivery

Code (backend + Mac) → security review → **new production PKG installed with Caity (D5)** → VM/live verify. Cross-repo log: `docs/cross-repo-device-identity-2026-07-02.md`.

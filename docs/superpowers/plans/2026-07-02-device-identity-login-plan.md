# Device Identity + Self-Healing Login Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:subagent-driven-development.

**Goal:** Ship `docs/superpowers/specs/2026-07-02-device-identity-login-design.md` (fixes B8).
**Spec is authoritative** — this plan sequences it. Conventions identical to `2026-06-30-accountability-modes-plan.md` (clean builds, standalone swiftc tests, pbxproj UUID checks, tolerant client fallbacks, backend branch from main, no push until told, Co-Authored-By trailer).

- **Task D-A (backend, parallel):** `POST /auth/token_from_device` (scoped JWT; 403 device_revoked), `POST /devices/revoke` (partner-mode gate reusing the accountability-mode helpers), JWT-only-endpoint scope audit (`scope: full` on account-admin), tests. Branch `feat/device-identity` from main.
- **Task D-B (Mac, parallel):** `DeviceIdentity` (shared-file store `/Users/Shared/Intentional/device_identity.json`, legacy migration, mirrors) + standalone tests; `BackendClient.ensureAccessToken()` self-heal (throttled, offline-optimistic isLoggedIn, revoked→signed-out); MainWindow login gate consumes it; Settings "Sign out this device" (strict-off client gate → revoke → signed-out). pbxproj entry for the new file.
- **Task D-C:** security-review pass on the diff (auth change), docs (feature doc, B8 resolution, cross-repo log), final builds/harnesses.
- **Task D-D:** production PKG build + install with Caity (D5) + live verification (kill→relaunch stays logged in; fast-user-switch same account; sign-out gates).

---
feature: AccountabilityModes
status: wip
owner: Intentional Mac
last_verified: 2026-06-30
files:
  - Intentional/AccountabilityMode.swift
  - Intentional/MainWindow.swift
  - Intentional/AppDelegate.swift
  - Intentional/BackendClient.swift
  - Intentional/BedtimeUnlockRequestView.swift
  - Intentional/BedtimeEnforcer.swift
  - Intentional/dashboard.html
related:
  - rules
---

## TL;DR

Before Strict Mode is available, the Accountability page makes you pick **how you unlock**: **Just me** (solo — loosening anything waits behind a visible, cancellable **24-hour countdown**) or **A partner** (they hold the 6-digit code; the existing flows). Solo skips the partner invite entirely. Invariant: *a lock never exists without a working key* — worst case is "wait 24 hours," never "trapped."

## Status

Code-complete on `puck-mac-tiein` (2026-06-30); `status: wip` pending the live VM pass. Backend branch `feat/accountability-modes` (`fbe2381`) is **not deployed** — until then the Mac runs on local mirrors (fully functional, not cross-device). Deploy handoff + wire formats: `docs/cross-repo-accountability-modes-2026-06-30.md`.

## Behavior

- **Mode picker (Accountability page, state 1):** "How do you want to stay accountable?" — ⏳ *Just me* / 👥 *A partner*. Forced choice, no default; Strict Mode greyed until picked. Choosing partner reveals the existing invite flow; choosing solo shows the solo card + enableable Strict Mode.
- **Solo strict-off:** starts a 24h countdown ("Strict Mode turns off {time} — Keep Strict Mode on" to cancel). Everything stays locked until it lands; expiry runs the same verified-disable path as a partner code. `strict_mode_locked` refusals point at the countdown.
- **Partner mode:** unchanged flows. **Partner → solo (incl. removing a confirmed partner) requires the partner's code** — and removing a partner **no longer disables Strict Mode** (the old auto-disable bypass is gone). Solo → partner is free.
- **Solo bedtime:** the partner-code unlock is replaced by **2 emergency unlocks per calendar month** — one tap, unlocks until wake, counted + logged; disabled at 0.
- **Migration (one-shot, after first partner sync):** confirmed partner → partner mode; strict-ON-without-partner (the lockout trap) → solo mode (un-trapped by design); else unset.

## Key symbols

`AccountabilityMode` (enum + mirror + D8 migration) · MainWindow: `GET/SET_ACCOUNTABILITY_MODE`, `REQUEST/CANCEL_STRICT_DISABLE`, `applyStrictModeState(_:)`, `hasActivePartnerUnlockWindow()`, `handleRemovePartner` · AppDelegate: `checkStrictOffCountdownExpiry()` (launch/foreground/heartbeat) · `BedtimeEnforcer.markReleasedUntilWake()` · dashboard: `renderAccountabilityMode()`, `_accountabilityModeResult`, `strictRefusalUX()`.

## Decision history

- **2026-06-30** — Designed + built same-day from the dogfood lockout (B7). User decisions: forced choice (no default); solo bedtime = limited emergency unlocks; partner→solo = partner code ONLY (accepted risk: unreachable partner = stay in partner mode; deliberate for parent-teen). Spec `docs/superpowers/specs/2026-06-30-accountability-modes-design.md`.

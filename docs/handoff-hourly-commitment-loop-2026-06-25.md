# Handoff — Hourly Commitment Loop: state, critiques, next work (2026-06-25)

> **Why this exists:** the prior chat's context filled up and quality started degrading (the user flagged it directly). This is the clean-start brief for a **fresh chat**. Read it fully before touching anything.
>
> **Repo:** `/Users/arayan/Documents/GitHub/intentional-macos-app`, branch **`main`** (the user merged everything to `main` and works single-branch — do NOT make feature branches unless asked). Backend sibling: `/Users/arayan/Documents/GitHub/intentional-backend`.
>
> **`main` HEAD at handoff:** `17572d6`.

---

## 0. Read these first (don't skip)
- **Process is mandatory** (the user enforces it): `superpowers:brainstorming` → `superpowers:writing-plans` → `superpowers:subagent-driven-development` (fresh subagent per task + spec-compliance review + code-quality review) → `superpowers:verification-before-completion`. The user explicitly mandates **deep planning for any blocking/enforcement change** ("no half-working controls; full research→spec→plan→verify").
- **The user's standing product principles** (in the project memory): ICP-walkthrough-first, **agency > automation** (user clicks the button, not the app), **one decision per screen**, **the product must INITIATE** (the ICP won't self-start), **clear empty states**, "make obvious smart decisions." Apply all of these to the critiques below.
- **GUI verification rule:** the *agent* must not puppet the user's cursor or fire full-screen gates on his real desktop during *its own* testing (use the Tart VM for that). The *user* dogfooding his own dev build is fine and is how every bug below was found.
- The canonical product vision: `docs/superpowers/specs/2026-05-18-deep-work-protocol.md` + the "Product Vision" section of `CLAUDE.md`.

## 1. The product (what the user is building)
Intentional is **structural enforcement of deep work** for an ADHD impulse-scroller who cannot self-administer it — an *external executive function he can't override*. The commercial wedge is **parent-teen** (buyer ≠ bypasser). The core loop the user wants: a **planning prompt** (daily and/or hourly) that forces a declaration of intent, then **teeth** (block/score) against that declared intent, then accountability. The wall is "forced declaration of intent"; the app must **initiate** (summon the user) and have **teeth** (consequences), but never auto-decide *for* him.

## 2. What was built this session (all on `main`)

### 2a. Hourly Commitment Loop — MVP (29 commits)
Instead of one daily "plan your whole day" gate, a wall fires whenever the user is active but hasn't committed the current hour: **"What's the next hour for?"** → pick a weekly-goal chip OR type an objective → starts a real **60-min** focus session → count-down pill → **"Keep going +30"** near the end → **"I'll plan later"** (30-min reprieve, 3/day). Controlled by a **3-state mode**: Off / Plan Ahead (daily gate) / Plan on the Fly (hourly gate), default Plan on the Fly.
- **Spec:** `docs/superpowers/specs/2026-06-21-hourly-commitment-loop-design.md` (§8 **D5–D15** are the authoritative locked decisions).
- **Plan:** `docs/superpowers/plans/2026-06-22-hourly-commitment-loop-s4-mvp.md`.
- **Feature doc:** `docs/features/hourly-commitment-loop.md`.
- Key files: `PlanningMode.swift` (the 3-state enum + the `PlanLaterReprieve`), `PlanlessGateOverlay.swift` (the wall, native SwiftUI — `commitContent` = hourly screen, `legacyContent` = old daily screen, gated by `commitMode`), `FocusMonitor.swift` (`showPlanlessGate`, `morningGateEngaged`/`morningPlanUnsatisfied`, the gate poll, scoring), `AppDelegate.swift` (`startCommittedHour`, the expiry/warning timers, the `.off→.focus` fanout), `FocusModeController.swift` (sessions, `extendCurrentPeriod`), `DeepWorkTimerController.swift` (count-down pill + "Keep going +30"), `CommitChipsBuilder.swift` (the goal-chip selector — **see Critique 2**).

### 2b. Four enforcement-gating fixes (from the user's dogfood findings)
Plan: `docs/superpowers/plans/2026-06-23-enforcement-gating-fixes.md`.
- **A** — a no-goal **AND** no-typed-text session no longer applies the default distracting-apps/sites blocklist (it was closing Chrome + red-screening for a session the user committed *nothing* to). Explicit 🚫/⏳ rules still fire. (AppDelegate fanout gate ~`933`.)
- **B** — broadened `CommitChipsBuilder` to show **all** active goals, not just this week's. **⚠️ THIS OVERCORRECTED AND IS NOW WRONG — see Critique 2. The next chat should fix this first.**
- **C** — added the **"type what you're doing"** freeform field to the wall, + a `KeyableBorderlessWindow` subclass so the wall's window can take keyboard focus (it's a borderless `NSWindow`, which by default can't become key → the field was untypable). (`PlanlessGateOverlay.swift`.)
- **D** — **decoupled the always-allowed list.** Deleted the hidden hardcoded `alwaysAllowedBundleIds` (terminals/IDEs incl. iTerm); replaced it with an **editable ✅-rule safety set** seeded on first launch via `SafetySetMigration.swift` (incl. `com.googlecode.iterm2`), surfaced in Rules → ✅ Always allowed. Allowed apps are no longer auto-stamped "100% focused"; they're **scored against the goal**, **fail-open** when the AI can't read the screen, and **never hard-blocked**. (`FocusMonitor.swift` + `RelevanceScorer.swift` + `ConfidenceGate.swift` + `RuleStore.swift`.)

### 2c. Supabase security fix (DONE + applied to production)
The advisor flagged RLS disabled on older public tables (exposed `accounts`, `auth_codes`, `refresh_tokens`, `content_safety_reports`, etc.). **Fixed:** enabled RLS on all 34 public tables via `intentional-backend/migrations/038_enable_rls_all_public_tables.sql` (applied through the Supabase SQL editor; verified every `rowsecurity=true`). Safe because the backend uses the **service-role key** (bypasses RLS) and no client uses the anon key.
- **STILL OPEN:** the user's separate **`addy`** Supabase project (`gycykhysxyitvqodusso`) has the same vulnerability — same fix, but confirm `addy`'s backend also uses the service role before enabling RLS, or it could break `addy`. The user will provide that repo.

## 3. Verification status
Everything in 2a/2b is **code-verified** (per-task spec + correctness reviews, standalone `swiftc` unit tests, an integration capstone, clean `xcodebuild`). It is **NOT fully live-verified** — the dev-build dogfood on 2026-06-25 is what surfaced the critiques below. **Treat the critiques as the truth about current behavior.**

---

## 4. THE CRITIQUES — this is the next work (user, 2026-06-25 dogfood)

### Critique 1 — the DAILY planning gate is broken (unclickable) + daily/hourly should be independently toggleable
- The user wants **both** a daily planning prompt **and** an hourly one, and to **choose to enable one or both**. Today the 3-state mode is mutually exclusive (Off / Plan Ahead / Plan on the Fly). The user may want them **combinable** (e.g. a daily plan AND hourly gap-fills), or at minimum each must work on its own.
- The **daily gate is BROKEN: unclickable** — pressing "Plan My Day" / "Quick session" / "Snooze 30 min" does nothing and the overlay won't dismiss (screenshot: "You're not in a session…"). This is the `legacyContent` path / the old daily planless gate.
  - **Likely root cause:** the SAME keyboard/click-focus class as the C fix — OR the `onPlanMyDay`/`onTakeRealBreak` closures aren't wired on this path, OR (most likely) **the screenshot is the OLD PRODUCTION build** (its design predates the rebuild). The production install runs as user `caity` with old code; the user (arayan) sees its gate. Investigate: does the **dev build's** `legacyContent` also fail to click? If yes, fix it (probably the same `KeyableBorderlessWindow` + verify the button closures fire). The new 3-state build, once installed to production, replaces the broken old gate.
- **Immediate ask (handled):** the user wanted the daily prompt off — the dev build's mode override was removed (it's back to "off"); the unclickable one in the screenshot is the production install, which the agent can't toggle as `arayan`.

### Critique 2 — the "What's the next hour for?" picker shows EVERY weekly goal ever set (REGRESSION from Fix B — fix this first)
- Screenshot shows ~15 chips: Focus, Deep Work, Study, Family, Intentional, Reading, **Reading (dup)**, test, Aaaa, test, test 2, "750 personal…", "Finalize v1 of…", "prep for pro…", "Interview prep for Monday". The user: *"this is ridiculous."*
- **Root cause:** **Fix B** dropped the week filter entirely (`CommitChipsBuilder.swift`) to show all active goals. The original problem was the user had **no goals tagged to the current week**, so the old "this-week-only" filter showed empty → only "No goal". Fix B swung too far the other way.
- **What the user actually wants:**
  1. Show **only the CURRENT week's** weekly goals.
  2. **Weekly goals should be deleted/archived at the end of their week** — a lifecycle that doesn't exist today (old goals persist forever). This is the deeper fix (touches the goal model `Intention.swift` / `IntentionStore.swift` / the backend `intentions` table + `week_of`).
  3. If there are **no current weekly goals**, the picker must **state that clearly** (a real empty state), NOT fall back to all-time goals.
  4. **Dedupe** + don't surface obvious junk/test goals ("test", "Aaaa", "test 2", duplicate "Reading").
  5. The user said verbatim: *"tell the new agent to make other clearly obvious smart decisions like that."* — so apply judgment broadly (empty states, dedupe, sensible defaults).
- **Recommended approach:** revert `CommitChipsBuilder` to current-week scoping (this is mostly undoing Fix B), add the empty-state copy on the wall, and spec a **weekly-goal lifecycle** (roll/archive at week boundary) as its own slice.

### Critique 3 — no duration selector
- The wall hardcodes **60 minutes** ("60 minutes. Your browsers unlock for this goal until the hour's up."). The user wants a **time selector — 15 / 30 / 60 min** (at least). This is spec decision **D3**, which defaulted to 60 and deferred the picker. Add the picker to `commitContent` and thread the chosen duration through `startCommittedHour` → `FocusModeController.activate(scheduledEndAt:)`.

---

## 5. Dev environment + how to test (critical, non-obvious)
- **The user has NO sudo** (`arayan` is not admin; `caity` is). Never propose `sudo`/`pkill` of `/Applications`. Use **`./scripts/dev-launch.sh`** — the dev build runs **alongside** production.
- **Two-user split-brain:** production `/Applications/Intentional.app` runs as `caity` with **OLD code** (its gate is the unclickable screenshot). The dev build (DerivedData) runs as `arayan`. Both coexist. The dev build's bundle id is **`com.arayan.intentional`**.
- **To make the hourly wall fire on demand for dogfooding:** `defaults write com.arayan.intentional planningMode -string "planOnTheFly"` + `defaults write com.arayan.intentional morningGateTestForce -bool YES`; `rm -f "/Users/arayan/Library/Application Support/Intentional/focus_mode_state.json"`; then `./scripts/dev-launch.sh`. **Remove those overrides when done** (no test flags left set). The wall needs: active user (idle<60), no live session, not bedtime, inside wake window (or the testForce override), mode = planOnTheFly.
- **Build truth:** `xcodebuild -project Intentional.xcodeproj -scheme Intentional -configuration Debug build 2>&1 | tail -5`. SourceKit "cannot find type" diagnostics are **known false noise** — trust `xcodebuild`. Tests are **standalone `swiftc` harnesses** (not XCTest). New `.swift` files go in `project.pbxproj` (collision-check any literal UUID first).

## 6. Suggested order for the fresh chat
1. **Critique 2 first** (it's the most broken + it's my regression): brainstorm the weekly-goal scoping + lifecycle + empty state, then fix `CommitChipsBuilder` to current-week and spec the archive-at-week-end.
2. **Critique 3** (duration picker) — small, additive.
3. **Critique 1** (daily gate clickability + daily/hourly independence) — investigate the legacy overlay; decide the daily/hourly toggle model with the user.
4. The **`addy`** Supabase RLS fix when the user provides that repo.
5. Then a clean dev-build dogfood of all of it.

## 7. State at handoff
- Dev build was launched then quit; test overrides removed; the user's saved mode is "off" (no dev gate). `main` HEAD `17572d6`. Working tree: this handoff + a docs update. Nothing else in flight.

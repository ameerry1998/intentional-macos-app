# Dogfood bug tracker — 2026-06-30 (hourly-commitment-loop v2 live test)

Bugs the user hit dogfooding the v2 dev build. Evidence-backed. Classification:
**MINE** = introduced by the v2 critique work; **PRE-EXISTING** = already in the app, surfaced by dogfooding; **OVERLAP** = my new feature coexists badly with a pre-existing one.

Root cause is dominated by ONE theme: the app now has **multiple competing "you're not in a session / plan something" surfaces** that aren't unified (the exact "tangled focus state" class from CLAUDE.md bug #11). My new `PlanlessGateOverlay` hourly wall was added without retiring/gating the old ones.

---

## B1 — "+ Free Time" creates a *focus* block (runs a session + fires the tab-sweep) · PRE-EXISTING
- **Evidence:** `daily_schedule.json` → `{"title":"Break","blockType":"focusHours","14:07–14:37"}`. Log: `🧘 Block ritual (pill): showing for focusHours block`. The close-the-noise sweep ("Before you focus — what stays open?", 57 items) fired on the resulting off→focus transition.
- **Symptom:** clicking "+ Free Time" made the user a *focus* session named "Break", which (a) ran focus enforcement, (b) triggered the tab-sweep ("close 57 tabs for a break"), (c) became a current block that suppressed the hourly wall.
- **Expected:** Free Time = a break / absence of enforcement. No session, no sweep, no focus block.
- **Likely fix:** "+ Free Time" should create a free/break block type (not `focusHours`), and the off→focus sweep + enforcement must not run for it.

## B2 — A block (incl. Free Time/Break) can't be deleted from the editor · PRE-EXISTING
- **Evidence:** block editor (screenshot) shows Title/Description/Time/Weekly-Goal/Active-days/Done — **no delete control**.
- **Expected:** a block you created is deletable (button in the editor and/or select-on-timeline + Delete).
- **Likely fix:** add a delete affordance to the block editor; verify the timeline select+Delete path.

## B3 — Two overlapping "you're not in a session" overlays fire · OVERLAP (core issue)
- **Evidence (log):** BOTH fired — `🌑 Native focus overlay shown: "Plan your day" (isNoPlan: true)` (the old `FocusOverlayWindow` noPlan/"free time" card — screenshot 4) AND `🚧 PlanlessGate window shown / ☀️ Commit gate shown — 0 goal chips` (my new hourly wall).
- **Symptom:** the user turned on only "Commit by the hour" but still got the old "Plan My Day / Quick session / Snooze 30 min" card, which is NOT gated by the new switches. Two prompts for the same thing.
- **Expected:** ONE planless surface, chosen by the daily/hourly switches.
- **Likely fix (structural):** consolidate the planless surfaces — the old `FocusOverlayWindow` isNoPlan card + the pill `NoPlanData` card + my `PlanlessGateOverlay` — into one, gated by `PlanningGates`. Retire or route the old ones through the same decision. This is the big one; needs its own spec.

## B4 — Started focus session shows generic "Focus", no title · NEEDS ROOT-CAUSE
- **Evidence:** `focus_mode_state.json` → `"periodIntention":"Focus"` on a `manual` 60-min session. Yet a block ritual logged a long typed title ("prepaing for a question set for people learning about AI…") that didn't become the session intention.
- **Symptom:** pill shows "Focus / 100% focused" with no goal/objective title (screenshot 5).
- **Open question:** which start path was used — my hourly wall with an *empty* objective (→ intention nil → "Focus", arguably correct), the old "Quick session" (pre-existing, no title), or a real title-threading break? Must trace before fixing.

## B5 — Redundant/confusing planning toggles · MINE (incomplete consolidation)
- **Evidence:** Settings → PLANNING PROMPT now shows THREE toggles: "Show plan-first prompt" (old `planFirstPromptEnabled`), "Plan my day" (new), "Commit by the hour" (new).
- **Symptom:** three overlapping planning switches; unclear which does what.
- **Likely fix:** reconcile — the old "Show plan-first prompt" likely overlaps the two new gates; fold/retire it or clearly differentiate.

## B6 — Daily-gate clickability (Critique 1 §4) · UNVERIFIED
- Status: not yet exercised in this session (the daily switch was off). Verify the daily "Plan your day" wall's buttons click in the dev build.

---

## B7 (HIGH, added later same day) — Strict Mode ON with no partner → permanent lockout · RESOLVED
- **Evidence:** `strictModeEnabled=1` in the dev build with no partner; every rule toggle rejected `strict_mode_locked`; no unlock path existed. Root cause: the machine-wide daemon flag (the production lockdown) bled into the dev build via the anti-tamper reconcile — the lock arrived without its key. Also found: removing a partner instantly disabled Strict Mode (a one-click bypass).
- **Fix (accountability modes):** spec `2026-06-30-accountability-modes-design.md` — forced solo/partner choice; solo = 24h countdown key; migration assigns solo to strict-no-partner installs (un-traps by design); remove-partner is code-gated and never touches strict. Mac `b11bf43`/`0b4b8f6`/`e214ec4`; backend `fbe2381` (deploy pending). Log: `docs/cross-repo-accountability-modes-2026-06-30.md`.

---

## RESOLUTION (2026-06-30, all code-complete — VM verification pending)
B1+B2: spec `2026-06-30-planless-and-freetime-simplification-design.md` → `f192335` (Free Time removed), `307e844` (active-block delete). B3+B5: `b6ada5a` (one wall; plan-first toggle retired). B4: `b6344bb` (title-leak — the skip-guard cut also killed the leaked end-time + double-sweep siblings; 15/15 tests). B7: see above. Dead code: `f2b2283`.

## Recommended approach
B3 is the spine — the others are partly downstream of the surface tangle. Recommend: **one consolidation spec** ("unify the planless / free-time / commit surfaces into a single switch-gated surface") that resolves B3 + B5 + B4, plus a **separate Free Time fix** for B1 + B2 (schedule block-type + delete). Root-cause each (debugging protocol) before code. Do NOT whack-a-mole — that risks deepening the tangle.

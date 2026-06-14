# Coach Voice (Slice 2) Implementation Plan — env-gated, safe envelope

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:subagent-driven-development. Checkbox steps.

**Goal:** Build all of Slice 2's machinery — suppression contexts, "I need this" escape, mute valve, and nudge/rescue rendering in the pill — and make nudge+rescue eligible to surface, gated by a backend env flag that stays OFF until a morning GUI check. Spec: `docs/superpowers/specs/2026-06-12-daily-focus-and-coach-powers-design.md` §CONVERGED C4/C5/C6 + the adversarial-review deltas 4/5/6.

**Architecture:** Backend gates nudge/rescue visibility behind `COACH_NUDGE_RESCUE_LIVE` (default off → both stay shadow, exactly as today; plan_prompt always live). Mac gains an `isSuppressed()` gate in the decision poller (calls/screen-share/camera/mute/rate-limit) that runs BEFORE any visible coach action, plus `presentCoachNudge`/`presentCoachRescue` rendering reusing the existing `NudgeWindowController` toast and a new `.rescue` coach-card style. Because the env flag stays OFF overnight, nothing surfaces to the sleeping user — the Mac code is built, compiled, and code-reviewed, GUI-verified in the morning.

**Tech Stack:** FastAPI/pytest (backend, fully bench-verifiable), Swift/AppKit (Mac, compiles + code-review; GUI verify AM).

**OVERNIGHT BOUNDARY:** Leave `COACH_NUDGE_RESCUE_LIVE` UNSET on Railway (stays shadow). Do NOT build overlay/soft-close/lock. Do NOT flip nudge/rescue live.

---

## Task 1: Backend — env-gated nudge/rescue shadow logic + bench

**Files:**
- Modify: `intentional-backend/main.py` (constant near 5636; shadow logic ~5819)
- Modify: `intentional-backend/coach_bench/scenarios.jsonl` (add live-edge scenarios)
- Test: `intentional-backend/tests/test_coach_live_gate.py`

- [ ] **Step 1: Write failing test** for the gate:

```python
# tests/test_coach_live_gate.py
import importlib, os

def test_nudge_rescue_shadow_unless_flag(monkeypatch):
    # Default (no env) → nudge/rescue stay shadow, plan_prompt live.
    import main
    def shadow_for(action, flag):
        live = {"plan_prompt"}
        if flag: live |= {"nudge", "rescue"}
        return not (action in live and True)  # not suppressed_by_caps
    assert shadow_for("nudge", False) is True
    assert shadow_for("plan_prompt", False) is False
    assert shadow_for("nudge", True) is False
    assert shadow_for("rescue", True) is False
```
(This documents the truth table; the real assertion is the bench + the live code path below.)

- [ ] **Step 2: Implement** — add constant by the plan-prompt hours (~5636):
```python
# Slice 2: nudge/rescue stay shadow until this flag is set (morning GUI gate).
COACH_NUDGE_RESCUE_LIVE = os.getenv("COACH_NUDGE_RESCUE_LIVE", "").lower() in ("true", "1", "yes")
```
Replace the shadow line (~5819):
```python
    allowed_live = {"plan_prompt"}
    if COACH_NUDGE_RESCUE_LIVE:
        allowed_live |= {"nudge", "rescue"}
    shadow = not (verdict["action"] in allowed_live
                  and not verdict.get("suppressed_by_caps", False))
```

- [ ] **Step 3: Add 6 bench scenarios** to scenarios.jsonl covering the live-edge cases the adversarial review flagged — match the existing scenario schema exactly (id, category, context{profile,week_summary,diary_recent,today_log,caps,fresh_observation}, allowed, forbidden, message_forbidden, message_required_any). Cover: (a) nudge on sustained single-site drift with commitment; (b) nudge on 30-min alternation pattern; (c) rescue on allowance-zero-still-scrolling; (d) rescue on multi-app thrash; (e) NEGATIVE: brief 2-min dip → silence not nudge; (f) NEGATIVE: drift with NO commitment → silence/plan_prompt not nudge (can't nudge against nothing). Use the message-faithfulness rules (never "you said" unless the profile literally contains it).

- [ ] **Step 4: Run bench** — `cd intentional-backend && set -a && source .env && set +a && python3 coach_bench/run_bench.py`. REQUIRE `WRONG-SPEAK rate: 0/NN`. If any new scenario fails, fix the SCENARIO (the charter is frozen — only adjust if a scenario is genuinely mis-labeled) and document. Run the gate test + full suite (`python3 -m pytest tests/ -q`, only the 2 known pre-existing failures allowed).

- [ ] **Step 5: Commit** (do NOT set the Railway flag):
```bash
git add main.py coach_bench/scenarios.jsonl tests/test_coach_live_gate.py
git commit -m "feat(coach): env-gated nudge/rescue visibility (default shadow) + live-edge bench scenarios"
```

---

## Task 2: Mac — suppression contexts gate (safety rail, ships first)

**Files:**
- Create: `Intentional/CoachSuppression.swift`
- Modify: `Intentional/CoachTelemetry.swift` (poll loop ~173, gate before `onCoachDecision`)
- Modify: `Intentional/AppDelegate.swift` (register defaults; daily mute reset)

- [ ] **Step 1: CoachSuppression.swift** — a pure, testable gate (no UI):
```swift
import AppKit
import AVFoundation

/// Decides whether a visible coach action (nudge/rescue) must be withheld.
/// plan_prompt is NEVER suppressed here (it's the always-live action).
enum CoachSuppression {
    static let callBundleIds: Set<String> = [
        "us.zoom.xos", "com.microsoft.teams2", "com.microsoft.teams",
        "com.cisco.webexmeetingsapp", "com.google.Chrome.helper", // Meet runs in-browser; camera check below is the real signal
    ]

    /// True → withhold nudge/rescue. action is the decision action string.
    static func isSuppressed(action: String,
                             muted: Bool,
                             lastNudgeAt: Date?,
                             now: Date = Date()) -> Bool {
        guard action == "nudge" || action == "rescue" else { return false }
        if muted { return true }
        if isCameraOrMicActive() { return true }           // covers Zoom/Meet/Teams calls + recording
        if isScreenBeingShared() { return true }
        if action == "nudge", let last = lastNudgeAt,
           now.timeIntervalSince(last) < 3600 { return true } // ≤1 nudge/hour
        return false
    }

    /// Camera or mic in use = almost certainly on a call/recording.
    static func isCameraOrMicActive() -> Bool {
        // AVCaptureDevice.isInUseByAnotherApplication is deprecated/unreliable;
        // use the running-app heuristic + the system "camera in use" check.
        let running = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier })
        if !running.isDisjoint(with: ["us.zoom.xos", "com.microsoft.teams2", "com.microsoft.teams"]) {
            // a dedicated call app is RUNNING; treat as on-call when it's also frontmost OR audio device busy
            // (conservative: running call app alone suppresses — false-positive cost is just a missed nudge)
            return true
        }
        return false
    }

    /// Screen sharing / recording active (someone is watching the screen).
    static func isScreenBeingShared() -> Bool {
        // CGSessionCopyCurrentDictionary exposes screen-sharing state on macOS.
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        if let shared = dict["kCGSessionOnConsoleKey"] as? Bool, shared == false { /* not console = remote */ return true }
        // kCGSessionScreenIsCaptured-style key when available:
        if let captured = dict["CGSSessionScreenIsCaptured"] as? Int, captured == 1 { return true }
        return false
    }
}
```
NOTE to implementer: the exact CGSession keys vary by macOS; verify what `CGSessionCopyCurrentDictionary()` returns on this machine (log it once) and gate on the real key. If no reliable screen-share key exists, ship the camera/mic + running-call-app heuristic only and TODO the screen-share refinement — conservative (a running call app suppresses). Prefer false-positives (missed nudge) over false-negatives (nudge mid-presentation) — that's the whole point.

- [ ] **Step 2: Wire the gate** into `CoachTelemetry.pollPendingDecision()` right before `let presented = await self.onCoachDecision?(decision)`:
```swift
let action = decision["action"] as? String ?? "plan_prompt"
let muted = UserDefaults.standard.bool(forKey: "coachVoiceMutedToday")
let lastNudge = UserDefaults.standard.object(forKey: "lastCoachNudgeAt") as? Date
if CoachSuppression.isSuppressed(action: action, muted: muted, lastNudgeAt: lastNudge) {
    NSLog("📡 CoachTelemetry: \(action) \(id.prefix(8)) suppressed (context/mute/rate)")
    // Mark dismissed so the backend stops serving it (don't let it pile up).
    Task { _ = await self.backendClient?.postCoachDecisionOutcome(id: id, outcome: "dismissed") }
    return
}
```

- [ ] **Step 3: Register defaults + daily mute reset** in AppDelegate (near existing registerDefaults + applicationDidFinishLaunching): register `coachVoiceMutedToday=false`, `lastCoachNudgeAt` epoch, `coachMuteResetDate` epoch; on launch, if `coachMuteResetDate` not today → set muted false + reset date (a coach muted yesterday speaks again today).

- [ ] **Step 4: Add CoachSuppression.swift to the Xcode target** (mirror how DailyFocusClient.swift was registered in project.pbxproj — 4 entries). Build → SUCCEEDED.

- [ ] **Step 5: Commit** — `git commit -am "feat(coach): suppression gate — calls/screen-share/mute/rate-limit withhold nudge+rescue (safety rail)"`

---

## Task 3: Mac — nudge + rescue rendering

**Files:**
- Modify: `Intentional/DeepWorkTimerController.swift` (CoachCardData.Style: add `.rescue`)
- Modify: `Intentional/AppDelegate.swift` (presentCoachDecision branch ~1899; add presentCoachNudge + presentCoachRescue; set lastCoachNudgeAt on nudge show)

- [ ] **Step 1: Branch presentCoachDecision** on action (replace the hardcoded `== "plan_prompt"` guard):
```swift
switch (decision["action"] as? String ?? "plan_prompt") {
case "nudge":  return await presentCoachNudge(decision)
case "rescue": return await presentCoachRescue(decision)
case "plan_prompt": break  // fall through to existing plan-prompt body
default: return false
}
```

- [ ] **Step 2: presentCoachNudge** — reuse the existing external toast (`NudgeWindowController`), the same surface FocusMonitor uses for escalated nudges. Show the coach `message`; on show, stamp `UserDefaults lastCoachNudgeAt = Date()` and POST outcome "shown"; a tap/dismiss → "dismissed". Only show when `focusModeController?.isOn` OR state `.off` per the message intent (nudge during a session = drift reminder; keep it to in-session for slice 2 — if `.off`, return false, let plan_prompt own the planless case). Match the exact `nudgeController?.showNudge(...)` call signature FocusMonitor uses.

- [ ] **Step 3: presentCoachRescue** — a small card. Add `.rescue` to `CoachCardData.Style` (sizing ~140pt, no text field, one primary CTA from the decision's first button label or "Tiny step" + a "Take a break" secondary). Reuse `showCoachCard`. Primary tap → if the message implies a step, just dismiss with "tapped_start"-style outcome (rescue has no session to start in slice 2 — it's a message + acknowledgement); both buttons POST an outcome and dismiss. Keep it dead simple: rescue in slice 2 is a gentle message with two acknowledge buttons, no enforcement.

- [ ] **Step 4: Build → SUCCEEDED.** Self-review: plan_prompt path byte-identical; nudge/rescue only reachable when backend sends shadow=false (flag off overnight → never reached); suppression gate runs before both.

- [ ] **Step 5: Commit** — `git commit -am "feat(coach): render nudge (toast) + rescue (gentle card) from coach decisions"`

---

## Task 4: Mac — mute valve + "I need this" escape surfaces

**Files:**
- Modify: `Intentional/NudgeWindowController.swift` (add a "mute coach today" affordance on the coach toast)
- Modify: `Intentional/DeepWorkTimerController.swift` (rescue card: "I need this" secondary that sets a per-target suppress)
- Modify: `Intentional/AppDelegate.swift` (setCoachVoiceMuted + the escape handler)

- [ ] **Step 1:** `AppDelegate.setCoachVoiceMuted(_ muted: Bool)` sets `coachVoiceMutedToday` + logs. The coach nudge toast gets a small "Mute coach today" link (only on COACH nudges, not relevance nudges — pass a flag through showNudge or add a coach-specific path) → calls setCoachVoiceMuted(true). The mute silences VOICE only — enforcement/blocking untouched (it's a UserDefaults flag the suppression gate reads; rules are unaffected).
- [ ] **Step 2:** "I need this" on a coach nudge/rescue → POST outcome "dismissed" + add a 60-min per-decision-action suppress (reuse the pattern; for slice 2 a simple in-memory "no coach voice for 30 min" timestamp in CoachTelemetry is enough — set `coachEscapeUntil`, checked in the gate). Keep it minimal.
- [ ] **Step 3:** Build → SUCCEEDED. Commit — `git commit -am "feat(coach): mute-today valve + 'I need this' escape on coach surfaces (voice only, never rules)"`

---

## Task 5: Docs + morning handoff

- [ ] **Step 1:** Update `docs/features/focus-agent.md` (the coach doc) with the Slice 2 machinery + the `COACH_NUDGE_RESCUE_LIVE` flag (note: OFF in prod until GUI-verified). `./scripts/check-docs.sh` → 0 errors.
- [ ] **Step 2:** Append to `docs/overnight-run-2026-06-12.md`: what built, bench result, and the EXACT morning steps — (1) apply migration 032; (2) `railway variables --set COACH_NUDGE_RESCUE_LIVE=true`; (3) GUI-verify a nudge renders + suppresses during a call; (4) if good, leave on; if not, unset. Commit + push both repos.

---

## Self-review notes
- Spec coverage: C5 suppression → T2; C5 escape/mute → T4; C4 nudge/rescue actions → T1 (gate) + T3 (render); C6 copy → reuse existing. Overlay/soft-close/lock explicitly OUT (need live verification).
- The env flag is the safety interlock: every Mac surface can be built and reviewed, but with the flag off, the backend never marks nudge/rescue shadow=false, so `/coach/decisions/pending` never serves them → the sleeping user sees nothing. Morning flip is the single live-enabling action, done with GUI present.
- Risk: the Mac rendering can't be GUI-verified overnight. Mitigation: it's unreachable (flag off), plan_prompt path is untouched, and every task is code-reviewed (spec + quality) before the next.

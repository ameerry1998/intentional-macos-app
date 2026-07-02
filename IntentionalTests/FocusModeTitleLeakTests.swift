// IntentionalTests/FocusModeTitleLeakTests.swift
//
// D3 title-leak regression (planless/free-time simplification, 2026-07-02).
//
// A title-less manual session (hourly wall empty commit, dashboard Focus
// toggle) starts with period.intention == nil. The .off→.focus fanout injects
// a synthetic backing schedule block titled "Focus" (enforcement plumbing +
// display only); ScheduleManager then fires onBlockChanged(synthetic, .focus)
// → handleScheduledFocusBlockStart → activateScheduledFocusSession →
// activate(intention: "Focus", source: .schedule) — whose idempotent branch
// overwrote the nil intention with the fabricated title. Downstream,
// hasIntention (AppDelegate FIX A) saw "Focus" and re-applied the default
// blocklist to a session the user committed nothing to.
//
// INVARIANT: a title-less session persists intention == nil end-to-end.
// "Focus" is a DISPLAY-ONLY pill fallback (FocusMonitor:
// period.label ?? period.intention ?? "Focus").
//
// The fix: AppDelegate.handleScheduledFocusBlockStart skips (re)starting the
// injected synthetic backing block while its session is already live. The
// decision lives in FocusModeController.scheduleCallbackShouldStart (pure,
// static) so this standalone harness exercises the REAL gate — AppDelegate
// itself can't compile standalone, so its call-site wiring is pinned by
// review while the decision logic is pinned here.
//
// Compiled via:
//
//   swiftc -o /tmp/fmc-title-leak-tests \
//     Intentional/FocusModeController.swift \
//     IntentionalTests/FocusModeTitleLeakTests.swift \
//     && /tmp/fmc-title-leak-tests
//
// No XCTest — the Intentional scheme is not wired for it. Uses the
// `stateDirectory:` test seam so it never touches the real Application
// Support state file.
import Foundation

var passed = 0
var failed = 0

func assertTrue(_ a: Bool, _ msg: String = "", file: String = #file, line: Int = #line) {
    if a { passed += 1 }
    else { failed += 1; print("  FAIL (\(file):\(line)): expected true, got false. \(msg)") }
}

func test(_ name: String, _ body: () -> Void) {
    print("  ▸ \(name)")
    body()
}

@main
struct FocusModeTitleLeakTests {
    static func main() {
        print("\n🧪 FocusModeTitleLeakTests\n")
        var tempDirs: [URL] = []
        func freshDir(_ tag: String) -> URL {
            let dir = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("fmc-title-leak-\(tag)-\(UUID().uuidString)")
            tempDirs.append(dir)
            return dir
        }

        test("leak: title-less manual session keeps intention == nil through the synthetic re-activation") {
            let dir = freshDir("leak")
            let fmc = FocusModeController(stateDirectory: dir)
            // Hourly wall empty commit / dashboard toggle: no title.
            fmc.activate(intention: nil, intentionId: nil, source: .manual)
            assertTrue(fmc.state == .focus, "session live after manual activate")
            assertTrue(fmc.currentPeriod?.intention == nil, "starts title-less")

            // The .off→.focus fanout injects a synthetic backing block titled
            // "Focus"; ScheduleManager fires onBlockChanged(synthetic, .focus)
            // → handleScheduledFocusBlockStart. Simulate that dispatch exactly
            // as AppDelegate does post-fix: gate on the injected-block check.
            // (Pre-fix the activate below ran unconditionally — that's the leak.)
            let syntheticBlockId = UUID().uuidString.lowercased()
            let injectedFocusBlockId: String? = syntheticBlockId  // ScheduleManager.injectedFocusBlock?.id
            if FocusModeController.scheduleCallbackShouldStart(
                blockId: syntheticBlockId,
                injectedFocusBlockId: injectedFocusBlockId,
                isSessionLive: fmc.state == .focus
            ) {
                fmc.activate(intention: "Focus", intentionId: nil, source: .schedule,
                             scheduledEndAt: Date().addingTimeInterval(3600))
            }

            assertTrue(fmc.currentPeriod?.intention == nil,
                       "intention must stay nil — 'Focus' is display-only (got \(fmc.currentPeriod?.intention ?? "nil"))")
            assertTrue(fmc.currentPeriod?.source == .manual, "source must stay .manual")
            assertTrue(fmc.currentPeriod?.scheduledEndAt == nil,
                       "open-ended manual session must not inherit the synthetic block's end")

            // End-to-end: the persisted state must keep intention nil too.
            let restored = FocusModeController(stateDirectory: dir)
            assertTrue(restored.state == .focus, "restored session still live")
            assertTrue(restored.currentPeriod?.intention == nil, "persisted intention stays nil")
            assertTrue(restored.currentPeriod?.source == .manual, "persisted source stays .manual")
        }

        test("guard: injected synthetic block for a live session must not (re)start") {
            let id = "abc-123"
            assertTrue(FocusModeController.scheduleCallbackShouldStart(
                blockId: id, injectedFocusBlockId: id, isSessionLive: true) == false,
                "synthetic backing block of a live session → skip")
        }

        test("guard: a REAL schedule block still starts / refreshes normally") {
            assertTrue(FocusModeController.scheduleCallbackShouldStart(
                blockId: "real-block", injectedFocusBlockId: "synthetic-block", isSessionLive: true),
                "different id → real block → proceed")
            assertTrue(FocusModeController.scheduleCallbackShouldStart(
                blockId: "any-block", injectedFocusBlockId: nil, isSessionLive: true),
                "nothing injected → proceed")
            assertTrue(FocusModeController.scheduleCallbackShouldStart(
                blockId: "stale-injected", injectedFocusBlockId: "stale-injected", isSessionLive: false),
                "no live session → proceed (never orphan a scheduled start)")
        }

        test("positive: idempotent refresh with a REAL intention still updates (puck → schedule metadata)") {
            let dir = freshDir("positive")
            let fmc = FocusModeController(stateDirectory: dir)
            fmc.activate(intention: nil, intentionId: nil, source: .puck)
            assertTrue(fmc.currentPeriod?.intention == nil, "puck session starts title-less")

            // A REAL block (id ≠ injected) refreshes metadata through the same
            // gate — must NOT be skipped. A blanket "never overwrite on
            // idempotent activate" would break this.
            if FocusModeController.scheduleCallbackShouldStart(
                blockId: "real-block-id",
                injectedFocusBlockId: "synthetic-id",
                isSessionLive: fmc.state == .focus
            ) {
                fmc.activate(intention: "Real goal", intentionId: nil, source: .schedule)
            }

            assertTrue(fmc.currentPeriod?.intention == "Real goal",
                       "real metadata refresh must still update the intention (got \(fmc.currentPeriod?.intention ?? "nil"))")
            assertTrue(fmc.currentPeriod?.source == .puck,
                       "original source preserved on idempotent refresh")
        }

        print("\n\(passed) passed, \(failed) failed\n")
        for dir in tempDirs { try? FileManager.default.removeItem(at: dir) }
        if failed > 0 { exit(1) }
    }
}

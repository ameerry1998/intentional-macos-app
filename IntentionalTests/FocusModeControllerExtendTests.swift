// IntentionalTests/FocusModeControllerExtendTests.swift
//
// Standalone test for FocusModeController.extendCurrentPeriod(toEnd:).
// Compiled via:
//
//   swiftc -o /tmp/fmc-extend-tests \
//     Intentional/FocusModeController.swift \
//     IntentionalTests/FocusModeControllerExtendTests.swift \
//     && /tmp/fmc-extend-tests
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
struct FocusModeControllerExtendTests {
    static func main() {
        print("\n🧪 FocusModeControllerExtendTests\n")

        // Isolated temp state dir so we don't read/write the real install.
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("fmc-extend-\(UUID().uuidString)")

        test("extend moves scheduledEndAt forward, preserves period id") {
            let fmc = FocusModeController(stateDirectory: dir)
            let firstEnd = Date().addingTimeInterval(60 * 60)   // +1h
            fmc.activate(intention: "Ship Group D", intentionId: nil,
                         source: .manual, scheduledEndAt: firstEnd)
            let originalId = fmc.currentPeriod?.id
            assertTrue(originalId != nil, "session should be active after activate")

            let newEnd = firstEnd.addingTimeInterval(30 * 60)   // +30m
            let extended = fmc.extendCurrentPeriod(toEnd: newEnd)

            assertTrue(extended != nil, "extend should return the new period")
            assertTrue(extended?.id == originalId, "period id must be preserved on extend")
            assertTrue(extended?.scheduledEndAt == newEnd, "scheduledEndAt should be the new end")
            assertTrue(fmc.currentPeriod?.scheduledEndAt == newEnd, "live period reflects new end")
            assertTrue(fmc.currentPeriod?.intention == "Ship Group D", "intention preserved")
            assertTrue(fmc.currentPeriod?.source == .manual, "source preserved")
        }

        test("extend is a no-op (returns nil) when no session is active") {
            let dir2 = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("fmc-extend-off-\(UUID().uuidString)")
            let fmc = FocusModeController(stateDirectory: dir2)
            let result = fmc.extendCurrentPeriod(toEnd: Date().addingTimeInterval(600))
            assertTrue(result == nil, "extend with no active period returns nil")
        }

        print("\n\(passed) passed, \(failed) failed\n")
        // Clean up temp dirs (best-effort).
        try? FileManager.default.removeItem(at: dir)
        if failed > 0 { exit(1) }
    }
}

// IntentionalTests/CommitChipsBuilderTests.swift
//
// Standalone test for CommitChipsBuilder — the pure "which Weekly Goals become
// commit chips for the next hour" selector behind Group C's commit flow.
// Compiled via:
//
//   swiftc -o /tmp/commit-chips-tests \
//     Intentional/Intention.swift \
//     Intentional/CommitChipsBuilder.swift \
//     IntentionalTests/CommitChipsBuilderTests.swift \
//     && /tmp/commit-chips-tests
//
// Mirrors the repo's SegmentCommitmentTests harness (no XCTest — the
// Intentional scheme is not wired for it; @main entry so it compiles
// alongside its source dependencies as a multi-file build).
import Foundation

var passed = 0
var failed = 0

func assertEqual<T: Equatable>(_ a: T, _ b: T, _ msg: String = "", file: String = #file, line: Int = #line) {
    if a == b { passed += 1 }
    else { failed += 1; print("  FAIL (\(file):\(line)): expected \(b), got \(a). \(msg)") }
}

func test(_ name: String, _ body: () -> Void) {
    print("  ▸ \(name)")
    body()
}

// Minimal Intention builder for tests.
func goal(_ name: String, week: String?, status: GoalStatus = .planned, deleted: Bool = false) -> Intention {
    Intention(
        id: UUID(),
        name: name,
        deletedAt: deleted ? Date() : nil,
        status: status,
        weekOf: week
    )
}

@main
struct CommitChipsBuilderTests {
    static func main() {
        let thisWeek = "2026-06-22"   // ISO Monday
        let lastWeek = "2026-06-15"

        print("CommitChipsBuilder")

        test("keeps non-deleted, active-status goals of ANY week (incl. unscheduled)") {
            let intentions = [
                goal("Ship coach loop", week: thisWeek),
                goal("Old goal", week: lastWeek),
                goal("Unscheduled", week: nil),
                goal("Finished", week: thisWeek, status: .done),
                goal("Abandoned", week: thisWeek, status: .dropped),
                goal("Tombstoned", week: thisWeek, deleted: true),
                goal("In flight", week: thisWeek, status: .inProgress),
                goal("Slipped from last week", week: lastWeek, status: .slipped),
            ]
            let chips = CommitChipsBuilder.chips(from: intentions, weekOf: thisWeek)
            let titles = chips.map { $0.title }
            // Order preserved from input (createdAt-ascending). Last-week + unscheduled
            // + slipped now survive; only .done / .dropped / tombstoned are dropped.
            assertEqual(titles,
                        ["Ship coach loop", "Old goal", "Unscheduled", "In flight", "Slipped from last week"],
                        "planned/in_progress/slipped of any week survive; weekOf no longer filters")
        }

        test("a last-week goal still appears (weekOf clause dropped)") {
            let chips = CommitChipsBuilder.chips(from: [goal("Old", week: lastWeek)], weekOf: thisWeek)
            assertEqual(chips.count, 1)
            assertEqual(chips.first?.title, "Old")
        }

        test("maps id + title faithfully") {
            let g = goal("Write spec", week: thisWeek)
            let chips = CommitChipsBuilder.chips(from: [g], weekOf: thisWeek)
            assertEqual(chips.count, 1)
            assertEqual(chips.first?.id, g.id)
            assertEqual(chips.first?.title, "Write spec")
        }

        print("\n\(passed) passed, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}

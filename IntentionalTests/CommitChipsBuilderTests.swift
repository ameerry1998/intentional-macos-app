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
func goal(_ name: String, week: String?, status: GoalStatus = .planned,
          deleted: Bool = false, created: Date = Date()) -> Intention {
    Intention(
        id: UUID(),
        name: name,
        createdAt: created,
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
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        func at(_ secs: TimeInterval) -> Date { t0.addingTimeInterval(secs) }

        print("CommitChipsBuilder")

        test("scopes to the current ISO week; drops other weeks + unscheduled + done/dropped/deleted") {
            let intentions = [
                goal("Ship coach loop", week: thisWeek, created: at(0)),
                goal("Old goal", week: lastWeek, created: at(1)),
                goal("Unscheduled", week: nil, created: at(2)),
                goal("Finished", week: thisWeek, status: .done, created: at(3)),
                goal("Abandoned", week: thisWeek, status: .dropped, created: at(4)),
                goal("Tombstoned", week: thisWeek, deleted: true, created: at(5)),
                goal("In flight", week: thisWeek, status: .inProgress, created: at(6)),
                goal("Slipped last week", week: lastWeek, status: .slipped, created: at(7)),
            ]
            let chips = CommitChipsBuilder.chips(from: intentions, weekOf: thisWeek)
            // Only this-week, active goals. Sorted in_progress → planned, then createdAt.
            assertEqual(chips.map { $0.title }, ["In flight", "Ship coach loop"],
                        "current-week scope + status sort")
        }

        test("dedupes by normalized title within the week (keeps first)") {
            let intentions = [
                goal("Reading", week: thisWeek, created: at(0)),
                goal(" reading ", week: thisWeek, created: at(1)),   // dup (trim+lowercase)
                goal("READING", week: thisWeek, created: at(2)),     // dup
                goal("Writing", week: thisWeek, created: at(3)),
            ]
            let chips = CommitChipsBuilder.chips(from: intentions, weekOf: thisWeek)
            assertEqual(chips.map { $0.title }, ["Reading", "Writing"], "dedupe by normalized title")
        }

        test("a slipped goal in the CURRENT week survives and sorts after planned") {
            let intentions = [
                goal("Slipped this week", week: thisWeek, status: .slipped, created: at(0)),
                goal("Planned this week", week: thisWeek, status: .planned, created: at(1)),
                goal("In flight this week", week: thisWeek, status: .inProgress, created: at(2)),
            ]
            let chips = CommitChipsBuilder.chips(from: intentions, weekOf: thisWeek)
            // Order: inProgress(0) → planned(1) → slipped(2), regardless of createdAt.
            assertEqual(chips.map { $0.title },
                        ["In flight this week", "Planned this week", "Slipped this week"],
                        "slipped survives in-week and ranks last among active")
        }

        test("sort runs BEFORE dedupe: higher-status duplicate wins") {
            // Same normalized title, different status. The in_progress one must be
            // the survivor even though it was created later — sort precedes dedupe.
            let intentions = [
                goal("Reading", week: thisWeek, status: .planned, created: at(0)),
                goal("reading", week: thisWeek, status: .inProgress, created: at(1)),
            ]
            let chips = CommitChipsBuilder.chips(from: intentions, weekOf: thisWeek)
            assertEqual(chips.count, 1)
            // The surviving chip is the in_progress goal (title "reading"), not "Reading".
            assertEqual(chips.first?.title, "reading", "sort-before-dedupe keeps the higher-status dup")
        }

        test("drops blank-named goals") {
            let intentions = [
                goal("   ", week: thisWeek, created: at(0)),
                goal("Real goal", week: thisWeek, created: at(1)),
            ]
            let chips = CommitChipsBuilder.chips(from: intentions, weekOf: thisWeek)
            assertEqual(chips.map { $0.title }, ["Real goal"], "blank names dropped")
        }

        test("caps at 8 chips") {
            let many = (0..<20).map { goal("Goal \($0)", week: thisWeek, created: at(TimeInterval($0))) }
            let chips = CommitChipsBuilder.chips(from: many, weekOf: thisWeek)
            assertEqual(chips.count, 8, "cap at 8")
        }

        test("empty input → empty output") {
            assertEqual(CommitChipsBuilder.chips(from: [], weekOf: thisWeek).count, 0)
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

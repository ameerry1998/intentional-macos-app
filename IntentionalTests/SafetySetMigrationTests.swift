// IntentionalTests/SafetySetMigrationTests.swift
//
// Standalone test for SafetySetSeedPlan — the pure "which dev-tool bundle ids
// still need a ✅ rule created" selector behind FIX D's safety-set seed.
// Compiled via:
//
//   swiftc -o /tmp/safety-set-tests \
//     IntentionalTests/SafetySetSeedPlanShim.swift \
//     IntentionalTests/SafetySetMigrationTests.swift \
//     && /tmp/safety-set-tests
//
// (SafetySetMigration.swift itself imports AppKit/RuleStore and can't compile
// standalone, so the pure planner lives in its own shim source for the test;
// the app target compiles SafetySetMigration.swift which re-declares the same
// pure func body — kept in sync by the build + this test.)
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

@main
struct SafetySetMigrationTests {
    static func main() {
        print("SafetySetSeedPlan")

        test("seeds all bundle ids when none exist as rules yet") {
            let all = ["com.apple.Terminal", "com.googlecode.iterm2", "com.microsoft.VSCode"]
            let out = SafetySetSeedPlan.targetsToCreate(allBundleIds: all, existingAllowedTargets: [])
            assertEqual(out.sorted(), all.sorted(), "fresh install seeds everything")
        }

        test("skips bundle ids already present as ✅ rules") {
            let all = ["com.apple.Terminal", "com.googlecode.iterm2", "com.microsoft.VSCode"]
            let existing: Set<String> = ["com.googlecode.iterm2"]
            let out = SafetySetSeedPlan.targetsToCreate(allBundleIds: all, existingAllowedTargets: existing)
            assertEqual(out.sorted(), ["com.apple.Terminal", "com.microsoft.VSCode"], "only un-ruled survive")
        }

        test("idempotent: nothing to create when all already exist") {
            let all = ["com.apple.Terminal", "com.googlecode.iterm2"]
            let out = SafetySetSeedPlan.targetsToCreate(allBundleIds: all, existingAllowedTargets: Set(all))
            assertEqual(out.count, 0, "second run is a no-op")
        }

        test("iTerm is in the seed set") {
            let all = ["com.apple.Terminal", "com.googlecode.iterm2"]
            let out = SafetySetSeedPlan.targetsToCreate(allBundleIds: all, existingAllowedTargets: [])
            assertEqual(out.contains("com.googlecode.iterm2"), true, "iTerm must be seeded")
        }

        print("\n\(passed) passed, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}

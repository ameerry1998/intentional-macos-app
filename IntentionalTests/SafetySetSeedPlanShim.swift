// IntentionalTests/SafetySetSeedPlanShim.swift
// Standalone copy of the pure planner for the swiftc test (the real one lives
// in Intentional/SafetySetMigration.swift, which imports app-only types).
import Foundation

enum SafetySetSeedPlan {
    /// Bundle ids that still need a ✅ rule created: every dev-tool bundle id
    /// not already present as an allowed-rule target. Order preserved from input.
    static func targetsToCreate(allBundleIds: [String], existingAllowedTargets: Set<String>) -> [String] {
        allBundleIds.filter { !existingAllowedTargets.contains($0) }
    }
}

// IntentionalTests/ConfidenceGateShim.swift
// Standalone copy of ConfidenceGate + minimal ScoringPath for the swiftc test.
// NOT added to pbxproj — this is a swiftc-only harness. Body mirrors the real
// Intentional/ConfidenceGate.swift; the app build is the real gate of correctness.
import Foundation

enum ScoringPath: String {
    case metadataRelevant
    case metadataOffTask
    case metadataOffTaskLowConf
    case ocrVerifiedRelevant
    case ocrVerifiedOffTask
}

enum ConfidenceGate {
    static let lowConfThreshold = 50
    static func shouldEnforceOffTask(relevant: Bool, confidence: Int, path: ScoringPath, isAllowed: Bool = false) -> Bool {
        guard !relevant else { return false }
        if path == .ocrVerifiedOffTask { return true }
        return confidence >= lowConfThreshold
    }
}

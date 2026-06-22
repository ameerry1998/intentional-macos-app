import Foundation

struct SegmentCommitment: Codable, Equatable {
    let id: UUID
    let intentionId: UUID?
    let freeformText: String?
    let committedAt: Date
    let committedUntil: Date
    let durationMinutes: Int

    func isActive(at now: Date) -> Bool { now < committedUntil }

    static func make(intentionId: UUID?, freeformText: String?, durationMinutes: Int, now: Date = Date()) -> SegmentCommitment {
        SegmentCommitment(
            id: UUID(), intentionId: intentionId, freeformText: freeformText,
            committedAt: now,
            committedUntil: Date(timeInterval: TimeInterval(durationMinutes) * 60.0, since: now),
            durationMinutes: durationMinutes)
    }
}

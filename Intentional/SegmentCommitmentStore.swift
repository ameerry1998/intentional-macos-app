import Foundation

final class SegmentCommitmentStore: @unchecked Sendable {
    static let shared = SegmentCommitmentStore()
    private let lock = NSLock()
    private var commitment: SegmentCommitment?
    private let fileURL: URL
    private static let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted, .sortedKeys]; return e }()
    private static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()

    private convenience init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        self.init(directory: support.appendingPathComponent("Intentional", isDirectory: true))
    }
    init(directory: URL) {
        self.fileURL = directory.appendingPathComponent("segment_commitments.json")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func current(now: Date = Date()) -> SegmentCommitment? {
        lock.lock(); defer { lock.unlock() }
        guard let c = commitment, c.isActive(at: now) else { return nil }
        return c
    }
    func commit(_ newCommitment: SegmentCommitment) { lock.lock(); commitment = newCommitment; lock.unlock(); saveToDisk() }
    func clear() { lock.lock(); commitment = nil; lock.unlock(); saveToDisk() }
    func cleanupExpired(now: Date = Date()) {
        lock.lock(); let shouldClear = commitment.map { !$0.isActive(at: now) } ?? false; if shouldClear { commitment = nil }; lock.unlock()
        if shouldClear { saveToDisk() }
    }
    func saveToDisk() {
        lock.lock(); let snapshot = commitment; lock.unlock()
        guard let snapshot else { try? FileManager.default.removeItem(at: fileURL); return }
        guard let data = try? Self.encoder.encode(snapshot) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
    func loadFromDisk() {
        var loaded: SegmentCommitment?
        if let data = try? Data(contentsOf: fileURL) { loaded = try? Self.decoder.decode(SegmentCommitment.self, from: data) }
        lock.lock(); commitment = loaded; lock.unlock()
    }
}

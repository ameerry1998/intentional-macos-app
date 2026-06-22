# Hourly Commitment Loop — S3: SegmentCommitmentStore + Persistence

> **For agentic workers:** REQUIRED SUB-SKILL: superpowers:subagent-driven-development. Steps use `- [ ]` checkboxes.

**Goal:** Build the durable state the future hourly gate will read — "what did the user commit the current chunk to, and until when" — with disk persistence and unit tests. NO gate, UI, or enforcement. The store must be **inert at runtime** until the gate slice (S4) reads it.

**Architecture:** A pure `SegmentCommitment` value type (absolute `committedUntil`, so window math is a single comparison — DST/midnight-safe), and a `SegmentCommitmentStore` singleton mirroring the existing sync `NSLock` holders (`AllowanceBalance`/`RuleEnforcementMirror`) + the Application-Support JSON cache pattern (`RuleStore`/`ActivityLedger`), with an injectable directory for swiftc round-trip tests. Loaded synchronously in `AppDelegate` init step 11b (before `focusMonitor.start()`).

**Tech Stack:** Swift, Foundation, standalone `swiftc` test harnesses.

**Spec:** `docs/superpowers/specs/2026-06-21-hourly-commitment-loop-design.md` §4–5 (slice S3) + §8 D5 (the daily/hourly mode preference the later gate reads).

**Anchor-text rule:** line numbers (AppDelegate 664/666/730/746; pbxproj 98/256/382/666) are HEAD-accurate but re-grep the anchor strings (`postLog("📐 RuleStore wired`, `ActivityLedger.swift`) before inserting if anything shifted.

---

### Task 1: RED unit test for `SegmentCommitment` window logic

**Files:** Create `IntentionalTests/SegmentCommitmentTests.swift` (standalone swiftc harness, mirrors `SegmentClassifierTests.swift`).

Tests: `make()` sets `committedUntil == now + duration*60` (absolute) + `committedAt==now`; `isActive(at:)` true strictly before, **false at and after** `committedUntil` (half-open); Codable round-trip (iso8601) encode→decode equal.

- [ ] Write the harness exercising `SegmentCommitment.make(intentionId:freeformText:durationMinutes:now:)`, `.isActive(at:)`, and the memberwise init with fields `id/intentionId/freeformText/committedAt/committedUntil/durationMinutes`.
- [ ] Run `swiftc -o /tmp/segment-commitment-tests Intentional/SegmentCommitment.swift IntentionalTests/SegmentCommitmentTests.swift && /tmp/segment-commitment-tests` → RED (no such file). 
- [ ] Commit: `git add IntentionalTests/SegmentCommitmentTests.swift && git commit -m "test(S3): RED SegmentCommitment window + Codable harness"`.

### Task 2: Implement `SegmentCommitment` (GREEN) + add to target

**Files:** Create `Intentional/SegmentCommitment.swift`; modify `Intentional.xcodeproj/project.pbxproj` (4 entries, after `ActivityLedger.swift`).

```swift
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
```

- [ ] Create the file; run the harness → GREEN (`0 failed`, exit 0).
- [ ] Add 4 pbxproj entries (PBXBuildFile, PBXFileReference, group child, Sources phase) mirroring `ActivityLedger.swift`, with fresh unique IDs (`grep -c` to confirm no collision).
- [ ] `xcodebuild … Debug build` → `** BUILD SUCCEEDED **`.
- [ ] Commit: `git add Intentional/SegmentCommitment.swift Intentional.xcodeproj/project.pbxproj && git commit -m "feat(S3): SegmentCommitment pure value type (GREEN)"`.

### Task 3: Implement `SegmentCommitmentStore` + persistence (RED→GREEN) + add to target

**Files:** Create `IntentionalTests/SegmentCommitmentStoreTests.swift` + `Intentional/SegmentCommitmentStore.swift`; modify pbxproj (4 entries).

Store: `final class … @unchecked Sendable`, `static let shared`, `NSLock`-guarded `commitment: SegmentCommitment?`, `init(directory:)` (test seam) + private `convenience init()` (Application Support / Intentional / `segment_commitments.json`). API: `current(now:)` (active-only, non-mutating), `commit(_:)`, `clear()`, `cleanupExpired(now:)`, synchronous atomic `saveToDisk()` (removes file when empty), `loadFromDisk()`. iso8601 dates.

Tests (temp-dir round-trip via `init(directory:)`): save→load equal; `current(now:)` nil at/after `committedUntil`; `cleanupExpired` drops expired (persisted) and keeps active; `clear()` persists removal.

```swift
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
```

- [ ] Write the store test (temp-dir seam) → RED; implement the store → GREEN; add 4 pbxproj entries (unique IDs); `xcodebuild` → SUCCEEDED.
- [ ] Commit: `git add IntentionalTests/SegmentCommitmentStoreTests.swift Intentional/SegmentCommitmentStore.swift Intentional.xcodeproj/project.pbxproj && git commit -m "feat(S3): SegmentCommitmentStore + disk persistence"`.

### Task 4: Wire `loadFromDisk()` into AppDelegate (early, dormant)

**Files:** Modify `Intentional/AppDelegate.swift` — insert after the `postLog("📐 RuleStore wired and pulling (rules + allowance)")` line (init step 11b, ~664), before `focusMonitor?.start()` (~730) and `activityTracker?.start()` (~746).

```swift

        // June 2026 Hourly Commitment Loop — slice S3. Load the durable commitment
        // store SYNCHRONOUSLY here (step 11b, alongside RuleStore) so it's hydrated
        // before FocusMonitor's monitoring timer + the activity sensor. The future
        // hourly gate (S4) reads SegmentCommitmentStore.shared.current() on the tick;
        // loading first means it never sees an empty store on launch / after restart.
        // S3 is data layer ONLY — nothing reads this store yet.
        SegmentCommitmentStore.shared.loadFromDisk()
        SegmentCommitmentStore.shared.cleanupExpired()
        postLog("🕐 SegmentCommitmentStore loaded (S3 — dormant, no gate reads it yet)")
```

- [ ] Insert; `xcodebuild` → SUCCEEDED.
- [ ] Confirm INERT: `grep -rn "SegmentCommitmentStore" Intentional/` matches ONLY the store file + this AppDelegate block (no FocusMonitor/EnforcementResolver/WebsiteBlocker/overlay refs). Confirm the `loadFromDisk` line is BEFORE `focusMonitor?.start()` and `activityTracker?.start()`.
- [ ] Commit: `git add Intentional/AppDelegate.swift && git commit -m "feat(S3): load SegmentCommitmentStore early in AppDelegate init"`.

### Task 5: Final gate — build, clean tree, dormancy

- [ ] Full Debug build → SUCCEEDED.
- [ ] Re-run both harnesses (`SegmentCommitmentTests` + `SegmentCommitmentStoreTests`) → both `✅ ALL TESTS PASSED`.
- [ ] `git status --short` empty.
- [ ] Dormancy invariant: `grep -rn "SegmentCommitmentStore.shared.current\|.current(now" Intentional/FocusMonitor.swift Intentional/EnforcementResolver.swift Intentional/WebsiteBlocker.swift` → NO matches (the reader lands in S4).

---

## Design notes / deviations (from architect)
- No named Application-Support helper exists — mirror the inline `FileManager…applicationSupportDirectory…appendingPathComponent("Intentional")` pattern (`RuleStore.init`/`ActivityLedger.init`).
- `NSLock` holder (not a Swift `actor`) — the future gate reads on FocusMonitor's synchronous tick; `actor` would force `await` (the exact reason `AllowanceBalance`/`RuleEnforcementMirror` exist as sync mirrors).
- `current(now:)` is a pure read; expiry-sweep lives in `cleanupExpired(now:)`.
- `saveToDisk()` deletes the file when empty so a fresh load yields no commitment.
- Test harnesses are NOT added to pbxproj (repo convention — `IntentionalTests/*.swift` are swiftc-only). Only the 2 production files get the 4-entry treatment.

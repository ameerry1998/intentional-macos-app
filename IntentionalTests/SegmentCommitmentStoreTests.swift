// IntentionalTests/SegmentCommitmentStoreTests.swift
//
// Standalone test for SegmentCommitmentStore — the durable "current hourly
// commitment" holder (S3). NSLock-guarded (sync read on FocusMonitor's tick in a
// later slice), Application-Support JSON cache, expiry-aware reads. Uses the
// init(directory:) test seam so the round-trip runs in a temp dir. Compiled via:
//
//   swiftc -o /tmp/segment-commitment-store-tests \
//     Intentional/SegmentCommitment.swift \
//     Intentional/SegmentCommitmentStore.swift \
//     IntentionalTests/SegmentCommitmentStoreTests.swift \
//     && /tmp/segment-commitment-store-tests
//
// Mirrors the repo's SegmentClassifierTests harness (no XCTest — the
// Intentional scheme is not wired for it).
import Foundation

var passed = 0
var failed = 0

func assertEqual<T: Equatable>(_ a: T, _ b: T, _ msg: String = "", file: String = #file, line: Int = #line) {
    if a == b {
        passed += 1
    } else {
        failed += 1
        print("  FAIL (\(file):\(line)): expected \(b), got \(a). \(msg)")
    }
}

func assertTrue(_ a: Bool, _ msg: String = "", file: String = #file, line: Int = #line) {
    if a {
        passed += 1
    } else {
        failed += 1
        print("  FAIL (\(file):\(line)): expected true, got false. \(msg)")
    }
}

func assertNil<T>(_ a: T?, _ msg: String = "", file: String = #file, line: Int = #line) {
    if a == nil {
        passed += 1
    } else {
        failed += 1
        print("  FAIL (\(file):\(line)): expected nil, got \(String(describing: a)). \(msg)")
    }
}

func assertNotNil<T>(_ a: T?, _ msg: String = "", file: String = #file, line: Int = #line) {
    if a != nil {
        passed += 1
    } else {
        failed += 1
        print("  FAIL (\(file):\(line)): expected non-nil, got nil. \(msg)")
    }
}

func test(_ name: String, _ body: () -> Void) {
    print("  ▸ \(name)")
    body()
}

func freshTempDir() -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("segcommit-tests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

@main
struct SegmentCommitmentStoreTests {
    static func main() {
        print("\n🧪 SegmentCommitmentStoreTests\n")

        let now = Date(timeIntervalSince1970: 1_700_000_000)

        test("commit → saveToDisk → fresh load yields equal commitment") {
            let dir = freshTempDir()
            let store = SegmentCommitmentStore(directory: dir)
            let c = SegmentCommitment.make(intentionId: UUID(), freeformText: "deep work", durationMinutes: 60, now: now)
            store.commit(c)

            // Fresh store over the same dir must read it back identically.
            let reload = SegmentCommitmentStore(directory: dir)
            reload.loadFromDisk()
            assertEqual(reload.current(now: now), c)
        }

        test("current(now:) — nil at and after committedUntil (half-open expiry)") {
            let dir = freshTempDir()
            let store = SegmentCommitmentStore(directory: dir)
            let c = SegmentCommitment.make(intentionId: nil, freeformText: "x", durationMinutes: 60, now: now)
            store.commit(c)
            assertNotNil(store.current(now: now))                           // active at start
            assertNotNil(store.current(now: now.addingTimeInterval(3599)))  // active 1s before end
            assertNil(store.current(now: c.committedUntil))                 // expired exactly at end
            assertNil(store.current(now: c.committedUntil.addingTimeInterval(1)))  // expired after
        }

        test("cleanupExpired drops an expired commitment (and persists removal)") {
            let dir = freshTempDir()
            let store = SegmentCommitmentStore(directory: dir)
            let c = SegmentCommitment.make(intentionId: nil, freeformText: "x", durationMinutes: 60, now: now)
            store.commit(c)
            store.cleanupExpired(now: c.committedUntil.addingTimeInterval(1))   // past end → drop
            assertNil(store.current(now: now))

            // Removal is persisted: a fresh load over the dir sees nothing.
            let reload = SegmentCommitmentStore(directory: dir)
            reload.loadFromDisk()
            assertNil(reload.current(now: now))
        }

        test("cleanupExpired keeps an active commitment (no-op)") {
            let dir = freshTempDir()
            let store = SegmentCommitmentStore(directory: dir)
            let c = SegmentCommitment.make(intentionId: nil, freeformText: "x", durationMinutes: 60, now: now)
            store.commit(c)
            store.cleanupExpired(now: now.addingTimeInterval(60))   // still within window
            assertEqual(store.current(now: now), c)

            let reload = SegmentCommitmentStore(directory: dir)
            reload.loadFromDisk()
            assertEqual(reload.current(now: now), c)
        }

        test("clear() removes the commitment and persists the removal") {
            let dir = freshTempDir()
            let store = SegmentCommitmentStore(directory: dir)
            store.commit(SegmentCommitment.make(intentionId: nil, freeformText: "x", durationMinutes: 60, now: now))
            store.clear()
            assertNil(store.current(now: now))

            let reload = SegmentCommitmentStore(directory: dir)
            reload.loadFromDisk()
            assertNil(reload.current(now: now))
        }

        test("loadFromDisk on an empty dir yields nil (no commitment)") {
            let dir = freshTempDir()
            let store = SegmentCommitmentStore(directory: dir)
            store.loadFromDisk()
            assertNil(store.current(now: now))
        }

        test("commit overwrites the previous commitment") {
            let dir = freshTempDir()
            let store = SegmentCommitmentStore(directory: dir)
            let first = SegmentCommitment.make(intentionId: nil, freeformText: "first", durationMinutes: 30, now: now)
            let second = SegmentCommitment.make(intentionId: UUID(), freeformText: "second", durationMinutes: 60, now: now)
            store.commit(first)
            store.commit(second)
            assertEqual(store.current(now: now), second)

            let reload = SegmentCommitmentStore(directory: dir)
            reload.loadFromDisk()
            assertEqual(reload.current(now: now), second)
        }

        print("\n  \(passed) passed, \(failed) failed\n")
        if failed > 0 {
            print("❌ TESTS FAILED")
            exit(1)
        } else {
            print("✅ ALL TESTS PASSED")
            exit(0)
        }
    }
}

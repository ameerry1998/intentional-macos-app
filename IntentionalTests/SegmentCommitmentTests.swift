// IntentionalTests/SegmentCommitmentTests.swift
//
// Standalone test for SegmentCommitment — the pure value type holding "what the
// user committed the current hourly chunk to, and until when" (S3 of the Hourly
// Commitment Loop). Window math is a single half-open comparison against the
// absolute committedUntil (DST/midnight-safe). Compiled via:
//
//   swiftc -o /tmp/segment-commitment-tests \
//     Intentional/SegmentCommitment.swift \
//     IntentionalTests/SegmentCommitmentTests.swift \
//     && /tmp/segment-commitment-tests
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

func assertFalse(_ a: Bool, _ msg: String = "", file: String = #file, line: Int = #line) {
    if !a {
        passed += 1
    } else {
        failed += 1
        print("  FAIL (\(file):\(line)): expected false, got true. \(msg)")
    }
}

func assertClose(_ a: Double, _ b: Double, _ tol: Double = 0.0001, _ msg: String = "", file: String = #file, line: Int = #line) {
    if abs(a - b) <= tol {
        passed += 1
    } else {
        failed += 1
        print("  FAIL (\(file):\(line)): expected \(b)±\(tol), got \(a). \(msg)")
    }
}

func test(_ name: String, _ body: () -> Void) {
    print("  ▸ \(name)")
    body()
}

@main
struct SegmentCommitmentTests {
    static func main() {
        print("\n🧪 SegmentCommitmentTests\n")

        let now = Date(timeIntervalSince1970: 1_700_000_000)

        test("make() sets committedUntil = now + duration*60 (absolute), committedAt = now") {
            let c = SegmentCommitment.make(intentionId: nil, freeformText: "write the plan", durationMinutes: 60, now: now)
            assertClose(c.committedAt.timeIntervalSince1970, now.timeIntervalSince1970)
            assertClose(c.committedUntil.timeIntervalSince1970, now.timeIntervalSince1970 + 3600.0)
            assertEqual(c.durationMinutes, 60)
            assertEqual(c.freeformText, "write the plan")
            assertTrue(c.intentionId == nil)
        }

        test("make() with intentionId + 25 minutes") {
            let intentionId = UUID()
            let c = SegmentCommitment.make(intentionId: intentionId, freeformText: nil, durationMinutes: 25, now: now)
            assertEqual(c.intentionId, intentionId)
            assertTrue(c.freeformText == nil)
            assertClose(c.committedUntil.timeIntervalSince1970, now.timeIntervalSince1970 + 25.0 * 60.0)
        }

        test("isActive(at:) — true strictly BEFORE committedUntil") {
            let c = SegmentCommitment.make(intentionId: nil, freeformText: "x", durationMinutes: 60, now: now)
            assertTrue(c.isActive(at: now))                                  // at start
            assertTrue(c.isActive(at: now.addingTimeInterval(1)))           // 1s in
            assertTrue(c.isActive(at: now.addingTimeInterval(3599)))        // 1s before end
        }

        test("isActive(at:) — half-open: FALSE at and after committedUntil") {
            let c = SegmentCommitment.make(intentionId: nil, freeformText: "x", durationMinutes: 60, now: now)
            assertFalse(c.isActive(at: c.committedUntil))                   // exactly at end
            assertFalse(c.isActive(at: c.committedUntil.addingTimeInterval(1)))   // 1s after
            assertFalse(c.isActive(at: now.addingTimeInterval(7200)))      // long after
        }

        test("Codable round-trip (iso8601) encode→decode equal") {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601

            let original = SegmentCommitment.make(intentionId: UUID(), freeformText: "round trip", durationMinutes: 45, now: now)
            guard let data = try? encoder.encode(original),
                  let decoded = try? decoder.decode(SegmentCommitment.self, from: data) else {
                failed += 1
                print("  FAIL: encode/decode threw")
                return
            }
            assertEqual(decoded, original)
        }

        test("Codable round-trip with nil intentionId + nil freeformText") {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601

            let original = SegmentCommitment.make(intentionId: nil, freeformText: nil, durationMinutes: 30, now: now)
            guard let data = try? encoder.encode(original),
                  let decoded = try? decoder.decode(SegmentCommitment.self, from: data) else {
                failed += 1
                print("  FAIL: encode/decode threw")
                return
            }
            assertEqual(decoded, original)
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

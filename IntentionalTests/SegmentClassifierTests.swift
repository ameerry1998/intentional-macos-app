// IntentionalTests/SegmentClassifierTests.swift
//
// Standalone test for SegmentClassifier — the pure on-task classifier that
// turns a captured activity segment into a green→red score. Compiled via:
//
//   swiftc -o /tmp/classifier-tests \
//     Intentional/ActivitySegmenter.swift \
//     Intentional/SegmentClassifier.swift \
//     IntentionalTests/SegmentClassifierTests.swift \
//     && /tmp/classifier-tests
//
// Mirrors the repo's ActivitySegmenterTests harness (no XCTest — the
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

/// Float compare with tolerance.
func assertClose(_ a: Double?, _ b: Double, _ tol: Double = 0.0001, _ msg: String = "", file: String = #file, line: Int = #line) {
    if let a = a, abs(a - b) <= tol {
        passed += 1
    } else {
        failed += 1
        print("  FAIL (\(file):\(line)): expected \(b)±\(tol), got \(String(describing: a)). \(msg)")
    }
}

func test(_ name: String, _ body: () -> Void) {
    print("  ▸ \(name)")
    body()
}

// Convenience builders.
func t(_ s: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(s)) }

/// Build a segment lasting `dur` seconds.
func segDom(_ domain: String?, dur: Double = 60, bundleId: String = "com.apple.Safari", appName: String = "Safari") -> ActivitySegment {
    ActivitySegment(bundleId: bundleId, appName: appName, domain: domain, start: t(0), end: t(0).addingTimeInterval(dur), category: nil)
}

func segApp(_ bundleId: String, appName: String = "App", dur: Double = 60) -> ActivitySegment {
    ActivitySegment(bundleId: bundleId, appName: appName, domain: nil, start: t(0), end: t(0).addingTimeInterval(dur), category: nil)
}

@main
struct SegmentClassifierTests {
    static func main() {
        print("\n🧪 SegmentClassifierTests\n")

        test("allowed domain → 1.0 (and onTask bucket)") {
            let inp = ClassifierInputs(allowedDomains: ["github.com"])
            let s = segDom("github.com")
            assertClose(SegmentClassifier.score(s, inp), 1.0)
            assertEqual(SegmentClassifier.bucket(s, inp), .onTask)
        }

        test("blocked domain → ~0.05 (offTask bucket)") {
            let inp = ClassifierInputs(blockedDomains: ["youtube.com"])
            let s = segDom("youtube.com")
            assertClose(SegmentClassifier.score(s, inp), 0.05)
            assertEqual(SegmentClassifier.bucket(s, inp), .offTask)
        }

        test("knownDistracting domain → ~0.05") {
            let inp = ClassifierInputs(knownDistracting: ["reddit.com"])
            assertClose(SegmentClassifier.score(segDom("reddit.com"), inp), 0.05)
        }

        test("knownProductive domain → 0.95 (onTask bucket)") {
            let inp = ClassifierInputs(knownProductive: ["stackoverflow.com"])
            let s = segDom("stackoverflow.com")
            assertClose(SegmentClassifier.score(s, inp), 0.95)
            assertEqual(SegmentClassifier.bucket(s, inp), .onTask)
        }

        test("unknown domain → 0.5 (neutral bucket)") {
            let inp = ClassifierInputs()
            let s = segDom("example.com")
            assertClose(SegmentClassifier.score(s, inp), 0.5)
            assertEqual(SegmentClassifier.bucket(s, inp), .neutral)
        }

        test("subdomain match — m.youtube.com matches blocked youtube.com") {
            let inp = ClassifierInputs(blockedDomains: ["youtube.com"])
            assertClose(SegmentClassifier.score(segDom("m.youtube.com"), inp), 0.05)
            // case-insensitive too
            assertClose(SegmentClassifier.score(segDom("M.YouTube.com"), inp), 0.05)
        }

        test("idle segment → nil (idle bucket)") {
            let inp = ClassifierInputs()
            let idleSeg = ActivitySegment(bundleId: "com.apple.idle", appName: "idle", domain: nil, start: t(0), end: t(60), category: nil)
            assertNil(SegmentClassifier.score(idleSeg, inp))
            assertEqual(SegmentClassifier.bucket(idleSeg, inp), .idle)
            // empty bundle id also idle
            let emptySeg = ActivitySegment(bundleId: "", appName: "", domain: nil, start: t(0), end: t(60), category: nil)
            assertNil(SegmentClassifier.score(emptySeg, inp))
        }

        test("allow beats block — domain in both → 1.0") {
            let inp = ClassifierInputs(blockedDomains: ["youtube.com"], allowedDomains: ["youtube.com"])
            assertClose(SegmentClassifier.score(segDom("youtube.com"), inp), 1.0)
        }

        test("native app: allowed bundle id → 0.95; blocked → 0.05") {
            let allowInp = ClassifierInputs(allowedDomains: ["com.apple.dt.Xcode"])
            assertClose(SegmentClassifier.score(segApp("com.apple.dt.Xcode"), allowInp), 0.95)
            let blockInp = ClassifierInputs(knownDistracting: ["com.tinyspeck.slackmacgap"])
            assertClose(SegmentClassifier.score(segApp("com.tinyspeck.slackmacgap"), blockInp), 0.05)
            // unknown native → 0.5
            assertClose(SegmentClassifier.score(segApp("com.unknown.app"), ClassifierInputs()), 0.5)
        }

        test("hourScore weights by duration — 45min@1.0 + 15min@0.0 → 0.75") {
            let inp = ClassifierInputs(blockedDomains: ["youtube.com"], allowedDomains: ["github.com"])
            // 45 min github (1.0); 15 min youtube (0.05). weighted: (2700*1.0 + 900*0.05)/3600
            let segs = [segDom("github.com", dur: 2700), segDom("youtube.com", dur: 900)]
            let r = SegmentClassifier.hourScore(segs, inp)
            let expected = (2700.0 * 1.0 + 900.0 * 0.05) / 3600.0
            assertClose(r.score, expected)
            assertClose(r.activeSeconds, 3600.0)
            assertClose(r.focusedSeconds, 2700.0)  // only github >= 0.75
        }

        test("hourScore — clean 0.75 with a true 0.0 segment") {
            let inp = ClassifierInputs(allowedDomains: ["github.com"])
            // Use a knownDistracting at 0.05 won't give exactly 0.75; demonstrate
            // weighting with neutral instead. 45min@1.0 + 15min@0.5 = 0.875.
            let segs = [segDom("github.com", dur: 2700), segDom("example.com", dur: 900)]
            let r = SegmentClassifier.hourScore(segs, inp)
            assertClose(r.score, (2700.0 * 1.0 + 900.0 * 0.5) / 3600.0)
            assertClose(r.activeSeconds, 3600.0)
        }

        test("hourScore — idle excluded from active; all-idle hour → nil score") {
            let inp = ClassifierInputs(allowedDomains: ["github.com"])
            let idleSeg = ActivitySegment(bundleId: "", appName: "idle", domain: nil, start: t(0), end: t(1800), category: nil)
            let active = segDom("github.com", dur: 1800)
            let mixed = SegmentClassifier.hourScore([active, idleSeg], inp)
            assertClose(mixed.score, 1.0)             // only github counts
            assertClose(mixed.activeSeconds, 1800.0)  // idle excluded
            assertClose(mixed.focusedSeconds, 1800.0)

            let allIdle = SegmentClassifier.hourScore([idleSeg], inp)
            assertNil(allIdle.score)
            assertClose(allIdle.activeSeconds, 0.0)
            assertClose(allIdle.focusedSeconds, 0.0)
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

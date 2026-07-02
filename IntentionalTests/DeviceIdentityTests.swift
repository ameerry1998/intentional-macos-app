// IntentionalTests/DeviceIdentityTests.swift
//
// Standalone test for DeviceIdentity (machine-global device identity, D-B).
// Compiled via:
//
//   swiftc -o /tmp/device-identity-tests \
//     Intentional/DeviceIdentity.swift \
//     IntentionalTests/DeviceIdentityTests.swift \
//     && /tmp/device-identity-tests
import Foundation

var passed = 0, failed = 0
func eq<T: Equatable>(_ a: T, _ b: T, _ m: String = "", line: Int = #line) {
    if a == b { passed += 1 } else { failed += 1; print("  FAIL (line \(line)): expected \(b), got \(a). \(m)") }
}
func ok(_ c: Bool, _ m: String = "", line: Int = #line) {
    if c { passed += 1 } else { failed += 1; print("  FAIL (line \(line)): \(m)") }
}
func test(_ n: String, _ b: () -> Void) { print("  ▸ \(n)"); b() }

func freshDefaults(_ name: String) -> UserDefaults {
    let d = UserDefaults(suiteName: name)!
    d.removePersistentDomain(forName: name)
    return d
}

/// Fresh temp "shared file" path per test (dir intentionally not pre-created —
/// DeviceIdentity must create it).
func freshFileURL(_ name: String) -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("device-identity-tests-\(name)-\(UUID().uuidString)")
    return dir.appendingPathComponent("device_identity.json")
}

func readFileJSON(_ url: URL) -> [String: Any]? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
}

let hex64 = try! NSRegularExpression(pattern: "^[0-9a-f]{64}$")
func isHex64(_ s: String) -> Bool {
    hex64.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
}

@main
struct DeviceIdentityTests {
    static func main() {
        print("DeviceIdentity — fresh generate")

        test("fresh state generates 64-hex and writes BOTH stores") {
            let f = freshFileURL("fresh"), d = freshDefaults("di.fresh")
            let id = DeviceIdentity.deviceId(fileURL: f, defaults: d)
            ok(isHex64(id), "id must be 64 lowercase hex chars, got \(id)")
            eq(readFileJSON(f)?["device_id"] as? String, id, "shared file must carry the id")
            eq(readFileJSON(f)?["bound"] as? Bool, false, "fresh device starts unbound")
            eq(d.string(forKey: "deviceId"), id, "legacy mirror must carry the id")
        }
        test("second read returns the same id (stable)") {
            let f = freshFileURL("stable"), d = freshDefaults("di.stable")
            let a = DeviceIdentity.deviceId(fileURL: f, defaults: d)
            let b = DeviceIdentity.deviceId(fileURL: f, defaults: d)
            eq(a, b)
        }

        print("DeviceIdentity — legacy migration")

        test("legacy UserDefaults id migrates UP into the shared file") {
            let f = freshFileURL("legacy"), d = freshDefaults("di.legacy")
            d.set("aabb00112233445566778899aabbccddeeff00112233445566778899aabbccdd",
                  forKey: "deviceId")
            let id = DeviceIdentity.deviceId(fileURL: f, defaults: d)
            eq(id, "aabb00112233445566778899aabbccddeeff00112233445566778899aabbccdd")
            eq(readFileJSON(f)?["device_id"] as? String, id, "migration must write the shared file")
        }
        test("legacy key survives as mirror after migration") {
            let f = freshFileURL("mirrorkey"), d = freshDefaults("di.mirrorkey")
            d.set("11" + String(repeating: "ab", count: 31), forKey: "deviceId")
            _ = DeviceIdentity.deviceId(fileURL: f, defaults: d)
            ok(d.string(forKey: "deviceId") != nil, "legacy key must NOT be removed")
        }

        print("DeviceIdentity — shared file wins")

        test("shared file wins over a divergent legacy default") {
            let f = freshFileURL("wins"), d = freshDefaults("di.wins")
            let fileId = String(repeating: "0f", count: 32)
            let legacyId = String(repeating: "9c", count: 32)
            // seed shared file directly
            try! FileManager.default.createDirectory(at: f.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            try! JSONSerialization.data(withJSONObject: ["device_id": fileId, "bound": true])
                .write(to: f)
            d.set(legacyId, forKey: "deviceId")
            let id = DeviceIdentity.deviceId(fileURL: f, defaults: d)
            eq(id, fileId, "shared file must win")
            eq(d.string(forKey: "deviceId"), fileId, "mirror re-syncs to the canonical id")
            eq(d.bool(forKey: "deviceIdentityBound"), true, "bound mirror re-syncs too")
        }

        print("DeviceIdentity — mirror restore")

        test("mirror restores a DELETED shared file (same id, same bound)") {
            let f = freshFileURL("restore"), d = freshDefaults("di.restore")
            let id = DeviceIdentity.deviceId(fileURL: f, defaults: d)
            DeviceIdentity.setBound(true, fileURL: f, defaults: d)
            try? FileManager.default.removeItem(at: f)
            let restored = DeviceIdentity.deviceId(fileURL: f, defaults: d)
            eq(restored, id, "id must survive shared-file deletion")
            eq(readFileJSON(f)?["device_id"] as? String, id, "shared file must be rewritten")
            eq(readFileJSON(f)?["bound"] as? Bool, true, "bound must be restored from mirror")
        }
        test("mirror restores a CORRUPT shared file") {
            let f = freshFileURL("corrupt"), d = freshDefaults("di.corrupt")
            let id = DeviceIdentity.deviceId(fileURL: f, defaults: d)
            try! "not json at all {{{".data(using: .utf8)!.write(to: f)
            let restored = DeviceIdentity.deviceId(fileURL: f, defaults: d)
            eq(restored, id, "id must survive shared-file corruption")
            eq(readFileJSON(f)?["device_id"] as? String, id)
        }

        print("DeviceIdentity — bound round-trip")

        test("bound defaults to false, round-trips true/false") {
            let f = freshFileURL("bound"), d = freshDefaults("di.bound")
            _ = DeviceIdentity.deviceId(fileURL: f, defaults: d)
            eq(DeviceIdentity.isBound(fileURL: f, defaults: d), false)
            DeviceIdentity.setBound(true, fileURL: f, defaults: d)
            eq(DeviceIdentity.isBound(fileURL: f, defaults: d), true)
            DeviceIdentity.setBound(false, fileURL: f, defaults: d)
            eq(DeviceIdentity.isBound(fileURL: f, defaults: d), false)
        }
        test("isBound falls back to the mirror when the shared file is gone") {
            let f = freshFileURL("boundmirror"), d = freshDefaults("di.boundmirror")
            _ = DeviceIdentity.deviceId(fileURL: f, defaults: d)
            DeviceIdentity.setBound(true, fileURL: f, defaults: d)
            try? FileManager.default.removeItem(at: f)
            eq(DeviceIdentity.isBound(fileURL: f, defaults: d), true,
               "deleting the shared file must not read as signed-out")
        }
        test("setBound on totally fresh state still records an id") {
            let f = freshFileURL("boundfresh"), d = freshDefaults("di.boundfresh")
            DeviceIdentity.setBound(true, fileURL: f, defaults: d)
            let id = readFileJSON(f)?["device_id"] as? String ?? ""
            ok(isHex64(id), "setBound must not write an id-less file, got '\(id)'")
            eq(DeviceIdentity.deviceId(fileURL: f, defaults: d), id)
        }

        print("\n\(passed) passed, \(failed) failed")
        exit(failed == 0 ? 0 : 1)
    }
}

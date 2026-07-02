//
//  DeviceIdentity.swift
//  Intentional
//
//  Machine-global device identity (D-B, spec: 2026-07-02-device-identity-login-design.md).
//
//  Identity is per-DEVICE, not per-macOS-user (D1): every macOS user on this
//  machine resolves the SAME deviceId, so a watchdog relaunch in another user
//  session keeps the same account, blocks, and login state.
//
//  Store: /Users/Shared/Intentional/device_identity.json
//         {"device_id": "<64-hex>", "bound": true|false}
//
//  Read order: shared file → legacy per-user UserDefaults "deviceId"
//  (one-shot migrate UP into the shared file; the legacy key stays alive as a
//  per-user MIRROR — several call sites still read it directly) → generate new.
//
//  Tamper resilience: if the shared file is missing/corrupt but a per-user
//  mirror exists, the shared file is rewritten from the mirror. Deleting the
//  file is not a bypass — server-side revocation is the only real unbind.
//
//  Foundation-only on purpose: compiled standalone by the swiftc test harness
//  (IntentionalTests/DeviceIdentityTests.swift).
//

import Foundation

enum DeviceIdentity {

    /// Pre-existing per-user key (BackendClient wrote it since v1). Kept as a
    /// live mirror: ContentSafetyMonitor / MainWindow / AppDelegate read it
    /// directly via UserDefaults.
    static let legacyDeviceIdKey = "deviceId"

    /// Per-user mirror of the `bound` flag (used when the shared file is
    /// unreadable, e.g. /Users/Shared unavailable).
    static let boundMirrorKey = "deviceIdentityBound"

    /// Machine-global store — world-readable/writable, no admin needed.
    static let defaultSharedFileURL =
        URL(fileURLWithPath: "/Users/Shared/Intentional/device_identity.json")

    private static let lock = NSLock()

    // MARK: - API

    /// The stable 64-hex device id. Reads shared file → legacy mirror
    /// (migrating up / restoring the shared file) → generates fresh.
    /// Always refreshes the per-user mirrors.
    static func deviceId(fileURL: URL = defaultSharedFileURL,
                         defaults: UserDefaults = .standard) -> String {
        lock.lock(); defer { lock.unlock() }

        // 1. Shared file is the source of truth when readable — UNLESS it
        //    disagrees with this user's existing mirror. TAMPER GUARD
        //    (security review C1, 2026-07-02): the file is world-writable, so a
        //    well-formed but PLANTED file must never displace a proven local
        //    identity (that would silently unbind enforcement). On mismatch the
        //    mirror is authoritative: restore the file from it and log.
        //    Adoption of the file is only for a context with NO mirror yet
        //    (e.g. a second macOS user's first launch). Full hardening
        //    (daemon-owned root:wheel file) is the PKG follow-up.
        if let shared = readShared(fileURL) {
            if let mirror = defaults.string(forKey: legacyDeviceIdKey),
               !mirror.isEmpty, mirror != shared.id {
                writeShared(id: mirror, bound: defaults.bool(forKey: boundMirrorKey),
                            fileURL: fileURL)
                NSLog("⚠️ DeviceIdentity: shared-file id mismatch — restored from local mirror (possible tamper)")
                return mirror
            }
            defaults.set(shared.id, forKey: legacyDeviceIdKey)
            defaults.set(shared.bound, forKey: boundMirrorKey)
            return shared.id
        }

        // 2. Legacy per-user UserDefaults — migrate UP into the shared file
        //    (this is also the mirror-restore path when the file was deleted
        //    or corrupted).
        if let legacy = defaults.string(forKey: legacyDeviceIdKey), !legacy.isEmpty {
            writeShared(id: legacy, bound: defaults.bool(forKey: boundMirrorKey),
                        fileURL: fileURL)
            return legacy
        }

        // 3. Fresh install — generate (same 64-hex format BackendClient.init
        //    used) and write both stores.
        let id = generateId()
        writeShared(id: id, bound: false, fileURL: fileURL)
        defaults.set(id, forKey: legacyDeviceIdKey)
        defaults.set(false, forKey: boundMirrorKey)
        return id
    }

    /// Whether this device is bound to an account (offline-optimistic login
    /// signal). Shared file wins; per-user mirror is the fallback.
    static func isBound(fileURL: URL = defaultSharedFileURL,
                        defaults: UserDefaults = .standard) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if let shared = readShared(fileURL) {
            // Same tamper guard as deviceId(): a planted file (id mismatch vs
            // this user's mirror) must not flip the login/bound signal.
            if let mirror = defaults.string(forKey: legacyDeviceIdKey),
               !mirror.isEmpty, mirror != shared.id {
                return defaults.bool(forKey: boundMirrorKey)
            }
            return shared.bound
        }
        return defaults.bool(forKey: boundMirrorKey)
    }

    /// Record binding state (true after a successful login / token mint,
    /// false after server-side revocation or a device_revoked refusal).
    static func setBound(_ bound: Bool,
                         fileURL: URL = defaultSharedFileURL,
                         defaults: UserDefaults = .standard) {
        lock.lock(); defer { lock.unlock() }
        // Mirror-first (same C1 tamper guard): never stamp the new bound state
        // onto a planted file id.
        let mirror = defaults.string(forKey: legacyDeviceIdKey)
        let id = (mirror?.isEmpty == false ? mirror : nil)
            ?? readShared(fileURL)?.id
            ?? generateId()
        writeShared(id: id, bound: bound, fileURL: fileURL)
        defaults.set(id, forKey: legacyDeviceIdKey)
        defaults.set(bound, forKey: boundMirrorKey)
    }

    // MARK: - Shared file I/O (defensive: any failure falls back to mirrors)

    private static func readShared(_ fileURL: URL) -> (id: String, bound: Bool)? {
        guard let data = try? Data(contentsOf: fileURL),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let id = json["device_id"] as? String, !id.isEmpty else {
            return nil
        }
        return (id, json["bound"] as? Bool ?? false)
    }

    @discardableResult
    private static func writeShared(id: String, bound: Bool, fileURL: URL) -> Bool {
        let fm = FileManager.default
        let dir = fileURL.deletingLastPathComponent()
        do {
            if !fm.fileExists(atPath: dir.path) {
                // 0777 so every macOS user on the machine can read AND write —
                // that's the whole point of the shared location.
                try fm.createDirectory(at: dir, withIntermediateDirectories: true,
                                       attributes: [.posixPermissions: 0o777])
            }
            let json: [String: Any] = ["device_id": id, "bound": bound]
            let data = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
            try data.write(to: fileURL, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o666], ofItemAtPath: fileURL.path)
            return true
        } catch {
            // Shared location unavailable (permissions, exotic setups) — the
            // per-user mirrors still carry the identity; next writer retries.
            NSLog("DeviceIdentity: failed writing %@: %@", fileURL.path, "\(error)")
            return false
        }
    }

    private static func generateId() -> String {
        let uuid = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let random = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        return String((uuid + random).prefix(64)).lowercased()
    }
}

//
//  BackendClient.swift
//  Intentional
//
//  Handles communication with backend API
//

import Foundation
import Cocoa
import Security
import CommonCrypto

struct EnforcementFetchResult {
    let success: Bool
    let lockMode: String
    let enforcementActive: Bool
    let constraints: [String: [String: Any]]
    let temporaryUnlockUntil: String?
    let updatedAt: String?
    let deviceId: String
    let rawJSON: Data  // the bytes we'll hand to daemon for signing
    let error: String?
}

class BackendClient {

    private let baseURL: String
    private let deviceId: String
    private static var loggedFailures: Set<String> = []

    /// SHA-256 fingerprint of the backend leaf certificate for the /device/enforcement call.
    /// Empty array = pinning disabled (dev/staging). In production, populate with uppercase
    /// colon-separated hex. When the cert is about to rotate, ship an app update with BOTH
    /// fingerprints (old + new), then drop the old after users have upgraded.
    ///
    /// To compute: `openssl s_client -connect api.intentional.social:443 -servername api.intentional.social </dev/null 2>/dev/null | openssl x509 -fingerprint -sha256 -noout`
    private static let pinnedBackendCertSHA256: [String] = [
        // TODO(ops): fill in actual fingerprint before production ship.
    ]

    init(baseURL: String) {
        self.baseURL = baseURL

        // Machine-global device identity (D-B, 2026-07-02): every macOS user
        // on this machine resolves the SAME id via /Users/Shared. DeviceIdentity
        // migrates the legacy per-user UserDefaults "deviceId" up and keeps that
        // key alive as a mirror (ContentSafetyMonitor / MainWindow / AppDelegate
        // still read it directly).
        self.deviceId = DeviceIdentity.deviceId()

        // Log device ID via AppDelegate if available
        if let appDelegate = NSApplication.shared.delegate as? AppDelegate {
            appDelegate.postLog("📱 Device ID: \(deviceId.prefix(16))...")
        } else {
            print("📱 Device ID: \(deviceId.prefix(16))...")
        }
    }

    /// Send system event to backend
    func sendEvent(type: String, details: [String: Any]) async {
        let endpoint = "\(baseURL)/system-event"

        var payload: [String: Any] = [
            "event_type": type,
            "timestamp": ISO8601DateFormatter().string(from: Date()),
            "source": "native_app_macos"
        ]

        // Merge details
        payload.merge(details) { (_, new) in new }

        guard let url = URL(string: endpoint) else {
            if let appDelegate = NSApplication.shared.delegate as? AppDelegate {
                appDelegate.postLog("❌ Invalid URL: \(endpoint)")
            }
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)

            let (data, response) = try await URLSession.shared.data(for: request)

            if let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode != 200 {
                let statusCode = httpResponse.statusCode
                await MainActor.run {
                    if !Self.loggedFailures.contains(type) {
                        Self.loggedFailures.insert(type)
                        let appDelegate = NSApplication.shared.delegate as? AppDelegate
                        appDelegate?.postLog("⚠️ Event failed: \(type) - Status \(statusCode)")
                    }
                }
            }
        } catch {
            await MainActor.run {
                if let appDelegate = NSApplication.shared.delegate as? AppDelegate {
                    appDelegate.postLog("❌ Network error sending event \(type): \(error.localizedDescription)")
                }
            }
        }
    }

    /// Set accountability partner via backend API
    func setPartner(email: String, name: String?) async {
        let endpoint = "\(baseURL)/partner"

        guard let url = URL(string: endpoint) else { return }

        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")

        var payload: [String: Any] = ["partner_email": email]
        if let name = name, !name.isEmpty { payload["partner_name"] = name }

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            let (data, response) = try await URLSession.shared.data(for: request)

            let appDelegate = NSApplication.shared.delegate as? AppDelegate
            if let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 {
                appDelegate?.postLog("✅ Partner set: \(email)")
            } else {
                if let body = String(data: data, encoding: .utf8) {
                    appDelegate?.postLog("⚠️ Partner set failed: \(body)")
                }
            }
        } catch {
            let appDelegate = NSApplication.shared.delegate as? AppDelegate
            appDelegate?.postLog("❌ Partner set error: \(error.localizedDescription)")
        }
    }

    /// Remove accountability partner via backend API (DELETE /partner)
    func removePartner() async -> Bool {
        let endpoint = "\(baseURL)/partner"

        guard let url = URL(string: endpoint) else { return false }

        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let appDelegate = NSApplication.shared.delegate as? AppDelegate
            if let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 {
                appDelegate?.postLog("✅ Partner removed via DELETE /partner")
                return true
            } else {
                if let body = String(data: data, encoding: .utf8) {
                    appDelegate?.postLog("⚠️ Partner removal failed: \(body)")
                }
                return false
            }
        } catch {
            let appDelegate = NSApplication.shared.delegate as? AppDelegate
            appDelegate?.postLog("❌ Partner removal error: \(error.localizedDescription)")
            return false
        }
    }

    /// Debug access to base URL
    var baseURLForDebug: String { baseURL }

    // MARK: - Lock Mode (with structured result)

    struct LockResult {
        let success: Bool
        let message: String
        let statusCode: Int
    }

    /// Set lock mode via backend API — returns structured result
    func setLockMode(mode: String) async -> LockResult {
        let endpoint = "\(baseURL)/lock"

        guard let url = URL(string: endpoint) else {
            return LockResult(success: false, message: "Invalid URL", statusCode: 0)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")

        let payload = ["mode": mode]

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            let (data, response) = try await URLSession.shared.data(for: request)

            let appDelegate = NSApplication.shared.delegate as? AppDelegate
            if let httpResponse = response as? HTTPURLResponse {
                if isSuccess(httpResponse.statusCode) {
                    appDelegate?.postLog("✅ Lock mode set: \(mode)")
                    return LockResult(success: true, message: "Lock mode set to \(mode)", statusCode: httpResponse.statusCode)
                } else {
                    let msg = errorMessage(from: data)
                    appDelegate?.postLog("⚠️ Lock mode set failed (\(httpResponse.statusCode)): \(msg)")
                    return LockResult(success: false, message: msg, statusCode: httpResponse.statusCode)
                }
            }
        } catch {
            let appDelegate = NSApplication.shared.delegate as? AppDelegate
            appDelegate?.postLog("❌ Lock mode error: \(error.localizedDescription)")
            return LockResult(success: false, message: error.localizedDescription, statusCode: 0)
        }
        return LockResult(success: false, message: "Unknown error", statusCode: 0)
    }

    // MARK: - Unlock

    struct UnlockResult {
        let success: Bool
        let message: String
        let statusCode: Int
        let mode: String?
    }

    /// Request an unlock code from the backend
    func requestUnlock() async -> UnlockResult {
        let endpoint = "\(baseURL)/unlock/request"

        guard let url = URL(string: endpoint) else {
            return UnlockResult(success: false, message: "Invalid URL", statusCode: 0, mode: nil)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: [:] as [String: String])
            let (data, response) = try await URLSession.shared.data(for: request)

            if let httpResponse = response as? HTTPURLResponse {
                let json = parseJSON(data)
                let msg = (json?["message"] as? String) ?? errorMessage(from: data)
                let mode = json?["mode"] as? String
                if isSuccess(httpResponse.statusCode) {
                    return UnlockResult(success: true, message: msg, statusCode: httpResponse.statusCode, mode: mode)
                } else {
                    return UnlockResult(success: false, message: msg, statusCode: httpResponse.statusCode, mode: mode)
                }
            }
        } catch {
            return UnlockResult(success: false, message: error.localizedDescription, statusCode: 0, mode: nil)
        }
        return UnlockResult(success: false, message: "Unknown error", statusCode: 0, mode: nil)
    }

    // MARK: - Verify Unlock Code

    struct VerifyResult {
        let success: Bool
        let message: String
        let autoRelock: Bool
        let temporaryUnlockUntil: String?  // ISO8601 timestamp or nil for permanent
        let statusCode: Int
    }

    /// Verify an unlock code with the backend
    func verifyUnlock(code: String, autoRelock: Bool) async -> VerifyResult {
        let endpoint = "\(baseURL)/unlock/verify"

        guard let url = URL(string: endpoint) else {
            return VerifyResult(success: false, message: "Invalid URL", autoRelock: autoRelock, temporaryUnlockUntil: nil, statusCode: 0)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")

        var body: [String: Any] = ["auto_relock": autoRelock]
        if !code.isEmpty { body["code"] = code }

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await URLSession.shared.data(for: request)

            if let httpResponse = response as? HTTPURLResponse,
               let json = parseJSON(data) {
                let msg = json["message"] as? String ?? errorMessage(from: data)
                let success = json["success"] as? Bool ?? false
                let tuu = json["temporary_unlock_until"] as? String
                let ar = json["auto_relock"] as? Bool ?? autoRelock

                return VerifyResult(
                    success: success,
                    message: msg,
                    autoRelock: ar,
                    temporaryUnlockUntil: tuu,
                    statusCode: httpResponse.statusCode
                )
            }
        } catch {
            let appDelegate = NSApplication.shared.delegate as? AppDelegate
            appDelegate?.postLog("❌ Verify unlock error: \(error.localizedDescription)")
            return VerifyResult(success: false, message: error.localizedDescription, autoRelock: autoRelock, temporaryUnlockUntil: nil, statusCode: 0)
        }
        return VerifyResult(success: false, message: "Unknown error", autoRelock: autoRelock, temporaryUnlockUntil: nil, statusCode: 0)
    }

    // MARK: - Extra Time

    struct ExtraTimeRequestResult {
        let success: Bool
        let message: String
        let requestId: String?
        let partnerName: String?
        let statusCode: Int
        let verifiedToday: Int
        let remainingToday: Int
    }

    /// Request extra browse time via accountability partner
    func requestExtraTime(minutes: Int) async -> ExtraTimeRequestResult {
        let endpoint = "\(baseURL)/extra-time/request"

        guard let url = URL(string: endpoint) else {
            return ExtraTimeRequestResult(success: false, message: "Invalid URL", requestId: nil, partnerName: nil, statusCode: 0, verifiedToday: 0, remainingToday: 2)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: ["minutes": minutes])
            let (data, response) = try await URLSession.shared.data(for: request)

            if let httpResponse = response as? HTTPURLResponse {
                let json = parseJSON(data)
                let msg = (json?["message"] as? String) ?? errorMessage(from: data)
                let requestId = json?["request_id"] as? String
                let partnerName = json?["partner_name"] as? String
                let verifiedToday = json?["verified_today"] as? Int ?? 0
                let remainingToday = json?["remaining_today"] as? Int ?? 2
                if isSuccess(httpResponse.statusCode) {
                    return ExtraTimeRequestResult(success: true, message: msg, requestId: requestId, partnerName: partnerName, statusCode: httpResponse.statusCode, verifiedToday: verifiedToday, remainingToday: remainingToday)
                } else {
                    return ExtraTimeRequestResult(success: false, message: msg, requestId: nil, partnerName: partnerName, statusCode: httpResponse.statusCode, verifiedToday: verifiedToday, remainingToday: remainingToday)
                }
            }
        } catch {
            return ExtraTimeRequestResult(success: false, message: error.localizedDescription, requestId: nil, partnerName: nil, statusCode: 0, verifiedToday: 0, remainingToday: 2)
        }
        return ExtraTimeRequestResult(success: false, message: "Unknown error", requestId: nil, partnerName: nil, statusCode: 0, verifiedToday: 0, remainingToday: 2)
    }

    struct ExtraTimeVerifyResult {
        let success: Bool
        let message: String
        let addedMinutes: Int
        let statusCode: Int
        let verifiedToday: Int
        let remainingToday: Int
    }

    /// Verify an extra time code with the backend
    func verifyExtraTime(code: String, requestId: String) async -> ExtraTimeVerifyResult {
        let endpoint = "\(baseURL)/extra-time/verify"

        guard let url = URL(string: endpoint) else {
            return ExtraTimeVerifyResult(success: false, message: "Invalid URL", addedMinutes: 0, statusCode: 0, verifiedToday: 0, remainingToday: 2)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: ["code": code, "request_id": requestId])
            let (data, response) = try await URLSession.shared.data(for: request)

            if let httpResponse = response as? HTTPURLResponse {
                let json = parseJSON(data)
                let msg = (json?["message"] as? String) ?? errorMessage(from: data)
                let success = json?["success"] as? Bool ?? false
                let addedMinutes = json?["added_minutes"] as? Int ?? 0
                let verifiedToday = json?["verified_today"] as? Int ?? 0
                let remainingToday = json?["remaining_today"] as? Int ?? 2
                if isSuccess(httpResponse.statusCode) && success {
                    return ExtraTimeVerifyResult(success: true, message: msg, addedMinutes: addedMinutes, statusCode: httpResponse.statusCode, verifiedToday: verifiedToday, remainingToday: remainingToday)
                } else {
                    return ExtraTimeVerifyResult(success: false, message: msg, addedMinutes: 0, statusCode: httpResponse.statusCode, verifiedToday: verifiedToday, remainingToday: remainingToday)
                }
            }
        } catch {
            let appDelegate = NSApplication.shared.delegate as? AppDelegate
            appDelegate?.postLog("❌ Verify extra time error: \(error.localizedDescription)")
            return ExtraTimeVerifyResult(success: false, message: error.localizedDescription, addedMinutes: 0, statusCode: 0, verifiedToday: 0, remainingToday: 2)
        }
        return ExtraTimeVerifyResult(success: false, message: "Unknown error", addedMinutes: 0, statusCode: 0, verifiedToday: 0, remainingToday: 2)
    }

    // MARK: - AI Override

    struct OverrideRequestResult {
        let success: Bool
        let message: String
        let requestId: String?
        let partnerName: String?
    }

    struct OverrideVerifyResult {
        let success: Bool
        let message: String
    }

    /// Request an AI override from accountability partner
    func requestOverride(blockType: String, pageTitle: String, intention: String) async -> OverrideRequestResult {
        let endpoint = "\(baseURL)/override/request"

        guard let url = URL(string: endpoint) else {
            return OverrideRequestResult(success: false, message: "Invalid URL", requestId: nil, partnerName: nil)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "block_type": blockType,
                "page_title": pageTitle,
                "intention": intention
            ])
            let (data, response) = try await URLSession.shared.data(for: request)

            if let httpResponse = response as? HTTPURLResponse {
                let json = parseJSON(data)
                let msg = (json?["message"] as? String) ?? errorMessage(from: data)
                let requestId = json?["request_id"] as? String
                let partnerName = json?["partner_name"] as? String
                if isSuccess(httpResponse.statusCode) {
                    return OverrideRequestResult(success: true, message: msg, requestId: requestId, partnerName: partnerName)
                } else {
                    return OverrideRequestResult(success: false, message: msg, requestId: nil, partnerName: partnerName)
                }
            }
        } catch {
            return OverrideRequestResult(success: false, message: error.localizedDescription, requestId: nil, partnerName: nil)
        }
        return OverrideRequestResult(success: false, message: "Unknown error", requestId: nil, partnerName: nil)
    }

    /// Verify an AI override code with the backend
    func verifyOverride(code: String, requestId: String) async -> OverrideVerifyResult {
        let endpoint = "\(baseURL)/override/verify"

        guard let url = URL(string: endpoint) else {
            return OverrideVerifyResult(success: false, message: "Invalid URL")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: ["code": code, "request_id": requestId])
            let (data, response) = try await URLSession.shared.data(for: request)

            if let httpResponse = response as? HTTPURLResponse {
                let json = parseJSON(data)
                let msg = (json?["message"] as? String) ?? errorMessage(from: data)
                let success = json?["success"] as? Bool ?? false
                if isSuccess(httpResponse.statusCode) && success {
                    return OverrideVerifyResult(success: true, message: msg)
                } else {
                    return OverrideVerifyResult(success: false, message: msg)
                }
            }
        } catch {
            let appDelegate = NSApplication.shared.delegate as? AppDelegate
            appDelegate?.postLog("❌ Verify override error: \(error.localizedDescription)")
            return OverrideVerifyResult(success: false, message: error.localizedDescription)
        }
        return OverrideVerifyResult(success: false, message: "Unknown error")
    }

    // MARK: - Relock

    /// Re-lock settings by re-applying the current lock mode (clears temporary_unlock_until on backend)
    func relockSettings() async -> UnlockResult {
        // Get current lock mode first
        let currentMode = UserDefaults.standard.string(forKey: "lockMode") ?? "partner"

        // PUT /lock with the same mode clears temporary_unlock_until
        let result = await setLockMode(mode: currentMode)
        return UnlockResult(
            success: result.success,
            message: result.success ? "Settings re-locked" : result.message,
            statusCode: result.statusCode,
            mode: currentMode
        )
    }

    // MARK: - Unlock Status

    struct StatusResult {
        let success: Bool
        let lockMode: String
        let partnerEmail: String?
        let consentStatus: String?
        let isLocked: Bool
        let isTemporarilyUnlocked: Bool
        let temporaryUnlockUntil: String?
        let autoRelock: Bool
        let hasPendingRequest: Bool
    }

    /// Get current lock/unlock status from backend
    func getUnlockStatus() async -> StatusResult? {
        let endpoint = "\(baseURL)/unlock/status"

        guard let url = URL(string: endpoint) else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)

            if let httpResponse = response as? HTTPURLResponse, isSuccess(httpResponse.statusCode),
               let json = parseJSON(data) {
                return StatusResult(
                    success: true,
                    lockMode: json["lock_mode"] as? String ?? "none",
                    partnerEmail: json["partner_email"] as? String,
                    consentStatus: json["consent_status"] as? String,
                    isLocked: json["is_locked"] as? Bool ?? false,
                    isTemporarilyUnlocked: json["is_temporarily_unlocked"] as? Bool ?? false,
                    temporaryUnlockUntil: json["temporary_unlock_until"] as? String,
                    autoRelock: json["auto_relock"] as? Bool ?? true,
                    hasPendingRequest: json["has_pending_request"] as? Bool ?? false
                )
            }
        } catch {
            let appDelegate = NSApplication.shared.delegate as? AppDelegate
            appDelegate?.postLog("⚠️ Failed to fetch unlock status: \(error.localizedDescription)")
        }
        return nil
    }

    // MARK: - Bedtime Config (cross-device sync)

    struct BedtimeTimeOfDayDTO: Codable, Equatable {
        let hour: Int
        let minute: Int
    }

    struct BedtimeConfigDTO: Codable, Equatable {
        let enabled: Bool
        let bedtime_start: BedtimeTimeOfDayDTO
        let wake: BedtimeTimeOfDayDTO
        let active_days: [Int]   // ISO 1=Mon..7=Sun
        let allowlist_bundle_ids: [String]
        let partner_locked: Bool
        let updated_at: String?
    }

    /// GET /bedtime/config — returns nil on any failure (offline, 4xx, decode error).
    /// Caller falls back to the on-disk cache.
    func getBedtimeConfig() async -> BedtimeConfigDTO? {
        let endpoint = "\(baseURL)/bedtime/config"
        guard let url = URL(string: endpoint) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return nil
            }
            return try JSONDecoder().decode(BedtimeConfigDTO.self, from: data)
        } catch {
            return nil
        }
    }

    /// PUT /bedtime/config — replaces the full config on the backend so
    /// sibling devices (iPhone) pick up the change on their next pull.
    /// Returns true on 2xx.
    @discardableResult
    func putBedtimeConfig(_ config: BedtimeConfigDTO) async -> Bool {
        let endpoint = "\(baseURL)/bedtime/config"
        guard let url = URL(string: endpoint) else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        do {
            req.httpBody = try JSONEncoder().encode(config)
            let (_, response) = try await URLSession.shared.data(for: req)
            return (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false
        } catch {
            return false
        }
    }

    // MARK: - Accountability Mode (A2, spec 2026-06-30)
    //
    // Backend endpoints ship separately (intentional-backend migration 039) and
    // may NOT be deployed yet. Every method here degrades gracefully — nil /
    // false on 404, network error, or parse failure — and the caller falls back
    // to the UserDefaults local mirror (AccountabilityMode.current()).

    /// GET /accountability/mode — returns the account's mode string
    /// ("solo" / "partner") or nil on any failure (incl. 404 pre-deploy).
    func getAccountabilityMode() async -> String? {
        let endpoint = "\(baseURL)/accountability/mode"
        guard let url = URL(string: endpoint) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, isSuccess(http.statusCode),
                  let json = parseJSON(data),
                  let mode = json["mode"] as? String, !mode.isEmpty else {
                return nil
            }
            return mode
        } catch {
            let appDelegate = NSApplication.shared.delegate as? AppDelegate
            appDelegate?.postLog("⚠️ getAccountabilityMode failed: \(error.localizedDescription)")
            return nil
        }
    }

    /// PUT /accountability/mode body {"mode": mode} (+ "unlock_code" when the
    /// partner→solo switch needs it). True on 2xx.
    @discardableResult
    func putAccountabilityMode(_ mode: String, unlockCode: String? = nil) async -> Bool {
        let endpoint = "\(baseURL)/accountability/mode"
        guard let url = URL(string: endpoint) else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        var body: [String: Any] = ["mode": mode]
        if let unlockCode { body["unlock_code"] = unlockCode }
        do {
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (_, response) = try await URLSession.shared.data(for: req)
            return (response as? HTTPURLResponse).map { isSuccess($0.statusCode) } ?? false
        } catch {
            let appDelegate = NSApplication.shared.delegate as? AppDelegate
            appDelegate?.postLog("⚠️ putAccountabilityMode(\(mode)) failed: \(error.localizedDescription)")
            return false
        }
    }

    /// POST /strict_mode/disable_request — start the solo 24h countdown to
    /// disable Strict Mode. Returns the takes_effect_at date or nil on failure.
    func requestStrictDisable() async -> Date? {
        return await strictDisableCall(method: "POST", path: "/strict_mode/disable_request")
    }

    /// POST /strict_mode/disable_request/cancel — abort the pending countdown.
    /// True on 2xx.
    @discardableResult
    func cancelStrictDisable() async -> Bool {
        let endpoint = "\(baseURL)/strict_mode/disable_request/cancel"
        guard let url = URL(string: endpoint) else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        do {
            let (_, response) = try await URLSession.shared.data(for: req)
            return (response as? HTTPURLResponse).map { isSuccess($0.statusCode) } ?? false
        } catch {
            let appDelegate = NSApplication.shared.delegate as? AppDelegate
            appDelegate?.postLog("⚠️ cancelStrictDisable failed: \(error.localizedDescription)")
            return false
        }
    }

    /// GET /strict_mode/disable_request — the active pending countdown's
    /// takes_effect_at, or nil when none is pending (or on any failure).
    func getStrictDisable() async -> Date? {
        return await strictDisableCall(method: "GET", path: "/strict_mode/disable_request")
    }

    /// Shared GET/POST for the strict-disable countdown endpoints: both return
    /// {"takes_effect_at": "<ISO8601>"} when a request is active.
    private func strictDisableCall(method: String, path: String) async -> Date? {
        let endpoint = "\(baseURL)\(path)"
        guard let url = URL(string: endpoint) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, isSuccess(http.statusCode),
                  let json = parseJSON(data),
                  let ts = json["takes_effect_at"] as? String else {
                return nil
            }
            return ISO8601Tolerant.parse(ts)
        } catch {
            let appDelegate = NSApplication.shared.delegate as? AppDelegate
            appDelegate?.postLog("⚠️ \(method) \(path) failed: \(error.localizedDescription)")
            return nil
        }
    }

    /// POST /bedtime/emergency_unlock — solo-mode once-a-month bedtime escape
    /// hatch. Returns (used, remaining) on success; nil on 409 (already used
    /// this month) or any other failure.
    func postEmergencyUnlock() async -> (used: Int, remaining: Int)? {
        let endpoint = "\(baseURL)/bedtime/emergency_unlock"
        guard let url = URL(string: endpoint) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, isSuccess(http.statusCode),
                  let json = parseJSON(data),
                  let used = json["used"] as? Int,
                  let remaining = json["remaining"] as? Int else {
                return nil
            }
            return (used: used, remaining: remaining)
        } catch {
            let appDelegate = NSApplication.shared.delegate as? AppDelegate
            appDelegate?.postLog("⚠️ postEmergencyUnlock failed: \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: - Close-the-Noise Sweep (cloud tab scoring)

    /// POST /sweep/score — score open browser tabs against the focus intent
    /// using the backend's DeepSeek model (smarter than local Qwen for this
    /// reasoning task). Returns verdicts IN THE SAME ORDER as the input tabs.
    ///
    /// Returns nil on ANY failure (non-200, parse error, offline, timeout) so
    /// the caller falls back to local Qwen scoring. If the backend returns
    /// fewer verdicts than tabs, the missing tail is padded with
    /// relevant=false, confidence=0 — matches the sweep's "default-stash for
    /// unsure" rule (a stash is recoverable; a false-keep is noise).
    ///
    /// Tabs capped to 80 to match the backend's cap. 20s timeout: DeepSeek
    /// batch scoring of ~50 tabs takes a few seconds; we don't let it hang the
    /// sweep forever.
    func scoreSweepTabs(intent: String,
                        tabs: [(title: String, url: String)]) async -> [RelevanceScorer.TabVerdict]? {
        guard !tabs.isEmpty else { return [] }
        let endpoint = "\(baseURL)/sweep/score"
        guard let url = URL(string: endpoint) else { return nil }

        let cappedTabs = Array(tabs.prefix(80))

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        request.timeoutInterval = 20

        let body: [String: Any] = [
            "intent": intent,
            "tabs": cappedTabs.map { ["title": $0.title, "url": $0.url] }
        ]

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, isSuccess(http.statusCode),
                  let json = parseJSON(data),
                  let rawVerdicts = json["verdicts"] as? [[String: Any]] else {
                return nil
            }

            var verdicts = [RelevanceScorer.TabVerdict]()
            verdicts.reserveCapacity(cappedTabs.count)
            // Map IN ORDER, pairing each input tab with its positional verdict.
            // We trust the input tab's title/url (backend echoes them) so the
            // mapping back into the sweep's URL-keyed dict stays exact.
            for (i, tab) in cappedTabs.enumerated() {
                if i < rawVerdicts.count {
                    let v = rawVerdicts[i]
                    let relevant = v["relevant"] as? Bool ?? false
                    let confidence = v["confidence"] as? Int ?? 0
                    verdicts.append(.init(title: tab.title, url: tab.url,
                                          relevant: relevant, confidence: confidence))
                } else {
                    // Fewer verdicts than tabs — default-stash the remainder.
                    verdicts.append(.init(title: tab.title, url: tab.url,
                                          relevant: false, confidence: 0))
                }
            }
            return verdicts
        } catch {
            return nil
        }
    }

    // MARK: - Bedtime Unlock

    /// Errors specific to the bedtime-unlock flow. Surfaced to the UI so
    /// the user sees the right phrasing for once-per-night cap vs no
    /// partner configured vs network failure.
    enum BedtimeUnlockError: Error, LocalizedError {
        /// Backend 409 with "already used your extension" — the user has a
        /// verified row with released_until > now. New requests blocked
        /// until wake.
        case alreadyUsed
        /// Backend 409 with "no partner" — onboarding incomplete.
        case noPartner
        case other(String)

        var errorDescription: String? {
            switch self {
            case .alreadyUsed:
                return "You've already used your extension for tonight. Bedtime ends at your wake alarm."
            case .noPartner:
                return "Add an accountability partner to request a bedtime extension."
            case .other(let msg):
                return msg
            }
        }
    }

    struct BedtimeUnlockRequestResult {
        let requestId: String
        let partnerEmail: String
        let expiresAt: String  // ISO8601
    }

    /// Send a bedtime-unlock request. The slider value (15 / 30 / 60 / 120
    /// or -1 for "until wake") is sent as `duration_minutes`; backend
    /// stores it on the `bedtime_unlock_requests` row and uses it at
    /// verify time to compute released_until.
    ///
    /// Throws `BedtimeUnlockError.alreadyUsed` on backend 409 — the user
    /// has already consumed tonight's extension. Once-per-night enforced
    /// backend-side per migration 016.
    func bedtimeUnlockRequest(
        durationMinutes: Int,
        reason: String?,
        note: String?
    ) async throws -> BedtimeUnlockRequestResult {
        let endpoint = "\(baseURL)/bedtime/unlock-request"
        guard let url = URL(string: endpoint) else {
            throw BedtimeUnlockError.other("Invalid URL")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        if let token = await loadJWT() {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        var body: [String: Any] = ["duration_minutes": durationMinutes]
        if let reason { body["reason"] = reason }
        if let note { body["note"] = note }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                throw BedtimeUnlockError.other("No response")
            }
            let json = parseJSON(data)

            if httpResponse.statusCode == 200 {
                guard
                    let requestId = json?["request_id"] as? String,
                    let partnerEmail = json?["partner_email"] as? String,
                    let expiresAt = json?["expires_at"] as? String
                else {
                    throw BedtimeUnlockError.other("Malformed response")
                }
                return BedtimeUnlockRequestResult(
                    requestId: requestId,
                    partnerEmail: partnerEmail,
                    expiresAt: expiresAt
                )
            }

            if httpResponse.statusCode == 409 {
                let detail = (json?["detail"] as? String)?.lowercased() ?? ""
                if detail.contains("already") {
                    throw BedtimeUnlockError.alreadyUsed
                }
                if detail.contains("partner") {
                    throw BedtimeUnlockError.noPartner
                }
                throw BedtimeUnlockError.other(json?["detail"] as? String ?? "Conflict")
            }

            throw BedtimeUnlockError.other(
                json?["detail"] as? String ?? "HTTP \(httpResponse.statusCode)"
            )
        } catch let err as BedtimeUnlockError {
            throw err
        } catch {
            throw BedtimeUnlockError.other(error.localizedDescription)
        }
    }

    /// Helper: load the cached Supabase JWT for Authorization header. Some
    /// callers may not have a JWT (legacy device-only auth still works via
    /// X-Device-ID — backend resolves account via dual-auth).
    private func loadJWT() async -> String? {
        return keychainGet("access_token")
    }

    // MARK: - Partner Status

    /// Result from partner status query
    struct PartnerStatusResult {
        let success: Bool
        let partnerEmail: String?
        let partnerName: String?
        let consentStatus: String
        let message: String
    }

    /// Fetch current partner and consent status from backend
    func getPartnerStatus() async -> PartnerStatusResult? {
        let endpoint = "\(baseURL)/partner/status"

        guard let url = URL(string: endpoint) else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)

            if let httpResponse = response as? HTTPURLResponse, isSuccess(httpResponse.statusCode),
               let json = parseJSON(data) {
                return PartnerStatusResult(
                    success: true,
                    partnerEmail: json["partner_email"] as? String,
                    partnerName: json["partner_name"] as? String,
                    consentStatus: json["consent_status"] as? String ?? "none",
                    message: json["message"] as? String ?? ""
                )
            }
        } catch {
            let appDelegate = NSApplication.shared.delegate as? AppDelegate
            appDelegate?.postLog("⚠️ Failed to fetch partner status: \(error.localizedDescription)")
        }

        return nil
    }

    // MARK: - Helpers

    private func isSuccess(_ statusCode: Int) -> Bool {
        return statusCode >= 200 && statusCode < 300
    }

    private func parseJSON(_ data: Data) -> [String: Any]? {
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private func errorMessage(from data: Data) -> String {
        if let json = parseJSON(data) {
            return (json["error"] as? String)
                ?? (json["message"] as? String)
                ?? (json["detail"] as? String)
                ?? "Unknown error"
        }
        return String(data: data, encoding: .utf8) ?? "Unknown error"
    }

    /// Register device with backend (call on first launch)
    func registerDevice() async {
        let endpoint = "\(baseURL)/register"

        guard let url = URL(string: endpoint) else { return }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        // Send the device's IANA timezone so the backend fires scheduled blocks
        // in the user's LOCAL time (the scheduler runs in UTC otherwise).
        let payload: [String: Any] = [
            "device_id": deviceId,
            "timezone": TimeZone.current.identifier,
        ]

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            let (data, response) = try await URLSession.shared.data(for: request)

            let appDelegate = NSApplication.shared.delegate as? AppDelegate
            if let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 {
                appDelegate?.postLog("✅ Device registered")
            } else {
                appDelegate?.postLog("⚠️ Device registration failed")
                if let body = String(data: data, encoding: .utf8) {
                    appDelegate?.postLog("   Response: \(body)")
                }
            }
        } catch {
            if let appDelegate = NSApplication.shared.delegate as? AppDelegate {
                appDelegate.postLog("❌ Registration error: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Sessions

    /// POST /sessions — record a completed browsing session
    func recordSession(
        platform: String,
        browser: String,
        intent: String?,
        freeBrowse: Bool,
        startedAt: Date,
        endedAt: Date,
        durationSeconds: Int,
        plannedDurationSeconds: Int?,
        videoSeconds: Int
    ) async {
        let endpoint = "\(baseURL)/sessions"
        guard let url = URL(string: endpoint) else { return }

        let formatter = ISO8601DateFormatter()
        var payload: [String: Any] = [
            "platform": platform,
            "browser": browser,
            "free_browse": freeBrowse,
            "started_at": formatter.string(from: startedAt),
            "ended_at": formatter.string(from: endedAt),
            "duration_seconds": durationSeconds,
            "video_seconds": videoSeconds
        ]
        if let intent = intent { payload["intent"] = intent }
        if let planned = plannedDurationSeconds { payload["planned_duration_seconds"] = planned }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            let (data, response) = try await URLSession.shared.data(for: request)

            if let httpResponse = response as? HTTPURLResponse {
                let appDelegate = NSApplication.shared.delegate as? AppDelegate
                if isSuccess(httpResponse.statusCode) {
                    appDelegate?.postLog("📊 Session recorded: \(platform) (\(durationSeconds)s)")
                } else {
                    appDelegate?.postLog("⚠️ Session record failed: \(httpResponse.statusCode)")
                    if let body = String(data: data, encoding: .utf8) {
                        appDelegate?.postLog("   Response: \(body)")
                    }
                }
            }
        } catch {
            let appDelegate = NSApplication.shared.delegate as? AppDelegate
            appDelegate?.postLog("❌ Session record error: \(error.localizedDescription)")
        }
    }

    // MARK: - Usage Sync

    /// POST /usage/sync — upsert daily usage data (called every 60s by TimeTracker)
    func syncUsage(platforms: [[String: Any]]) async {
        let endpoint = "\(baseURL)/usage/sync"
        guard let url = URL(string: endpoint) else { return }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")

        let payload: [String: Any] = ["platforms": platforms]

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            let (data, response) = try await URLSession.shared.data(for: request)

            if let httpResponse = response as? HTTPURLResponse, !isSuccess(httpResponse.statusCode) {
                let appDelegate = NSApplication.shared.delegate as? AppDelegate
                appDelegate?.postLog("⚠️ Usage sync failed: \(httpResponse.statusCode)")
                if let body = String(data: data, encoding: .utf8) {
                    appDelegate?.postLog("   Response: \(body)")
                }
            }
        } catch {
            let appDelegate = NSApplication.shared.delegate as? AppDelegate
            appDelegate?.postLog("❌ Usage sync error: \(error.localizedDescription)")
        }
    }

    /// GET /usage/history — fetch daily usage history
    func getUsageHistory(days: Int = 7) async -> [String: Any]? {
        let endpoint = "\(baseURL)/usage/history?days=\(days)"
        guard let url = URL(string: endpoint) else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let httpResponse = response as? HTTPURLResponse, isSuccess(httpResponse.statusCode) {
                return parseJSON(data)
            }
        } catch {
            let appDelegate = NSApplication.shared.delegate as? AppDelegate
            appDelegate?.postLog("⚠️ Usage history fetch error: \(error.localizedDescription)")
        }
        return nil
    }

    /// GET /sessions/journal — fetch session journal for a date
    func getJournal(date: String? = nil) async -> [String: Any]? {
        var endpoint = "\(baseURL)/sessions/journal"
        if let date = date { endpoint += "?date=\(date)" }
        guard let url = URL(string: endpoint) else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let httpResponse = response as? HTTPURLResponse, isSuccess(httpResponse.statusCode) {
                return parseJSON(data)
            }
        } catch {
            let appDelegate = NSApplication.shared.delegate as? AppDelegate
            appDelegate?.postLog("⚠️ Journal fetch error: \(error.localizedDescription)")
        }
        return nil
    }

    // MARK: - Settings Sync

    /// PUT /settings/sync — save settings to backend (requires JWT auth)
    func syncSettings(settings: [String: Any]) async {
        guard let accessToken = keychainGet("access_token") else { return }

        let endpoint = "\(baseURL)/settings/sync"
        guard let url = URL(string: endpoint) else { return }

        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        let payload: [String: Any] = ["settings": settings]

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            let (_, response) = try await URLSession.shared.data(for: request)

            if let httpResponse = response as? HTTPURLResponse {
                if httpResponse.statusCode == 401 {
                    let refreshed = await authRefresh()
                    if refreshed { await syncSettings(settings: settings) }
                    return
                }
                if isSuccess(httpResponse.statusCode) {
                    let appDelegate = NSApplication.shared.delegate as? AppDelegate
                    appDelegate?.postLog("☁️ Settings synced to backend")
                }
            }
        } catch {
            let appDelegate = NSApplication.shared.delegate as? AppDelegate
            appDelegate?.postLog("❌ Settings sync error: \(error.localizedDescription)")
        }
    }

    /// GET /settings/sync — retrieve settings from backend (requires JWT auth)
    func getSettings() async -> [String: Any]? {
        guard let accessToken = keychainGet("access_token") else { return nil }

        let endpoint = "\(baseURL)/settings/sync"
        guard let url = URL(string: endpoint) else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)

            if let httpResponse = response as? HTTPURLResponse {
                if httpResponse.statusCode == 401 {
                    let refreshed = await authRefresh()
                    if refreshed { return await getSettings() }
                    return nil
                }
                if isSuccess(httpResponse.statusCode), let json = parseJSON(data) {
                    return json["settings"] as? [String: Any]
                }
            }
        } catch {
            let appDelegate = NSApplication.shared.delegate as? AppDelegate
            appDelegate?.postLog("⚠️ Settings fetch error: \(error.localizedDescription)")
        }
        return nil
    }

    // MARK: - Keychain Helpers

    private static let keychainService = "com.intentional.auth"

    private func keychainSet(_ value: String, forKey key: String) {
        guard let data = value.data(using: .utf8) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)
        var addQuery = query
        addQuery[kSecValueData as String] = data
        SecItemAdd(addQuery as CFDictionary, nil)
    }

    private func keychainGet(_ key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func keychainDelete(_ key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)
    }

    func clearAuthTokens() {
        keychainDelete("access_token")
        keychainDelete("refresh_token")
        keychainDelete("account_id")
        keychainDelete("email")
    }

    var isLoggedIn: Bool {
        // Offline-optimistic (D-B spec, D2): a device bound to an account counts
        // as logged in even when the JWT cache is empty — ensureAccessToken()
        // silently re-mints it. A revoked device flips bound=false (see
        // mintTokenFromDevice / markSignedOut), so it renders honestly signed-out.
        return keychainGet("access_token") != nil || DeviceIdentity.isBound()
    }

    // MARK: - Device-Scoped Self-Healing Login (D-B, 2026-07-02)

    private let mintLock = NSLock()
    private var mintTask: Task<Bool, Never>?
    private var lastMintAttempt: Date?
    /// Backend answered 403 device_revoked — stop hammering the mint endpoint
    /// until a real login (authVerify) rebinds the device. In-memory only.
    private var mintRefused = false

    /// Self-heal: make sure a JWT exists, minting one from the device identity
    /// when the keychain is empty (e.g. resurrected in another macOS user
    /// session). Returns whether a token is now available.
    ///
    /// Degrades gracefully: 404/5xx/network → false WITHOUT unbinding (offline
    /// must never log the user out); 403 device_revoked → unbind + remember
    /// refusal. Throttled to one attempt per 60s; concurrent callers coalesce.
    func ensureAccessToken() async -> Bool {
        if keychainGet("access_token") != nil { return true }
        // Only worth trying while the device is (or may still be) bound.
        if !DeviceIdentity.isBound() && mintRefused { return false }

        mintLock.lock()
        if let inFlight = mintTask {
            mintLock.unlock()
            return await inFlight.value
        }
        if let last = lastMintAttempt, Date().timeIntervalSince(last) < 60 {
            mintLock.unlock()
            return false
        }
        lastMintAttempt = Date()
        let task = Task<Bool, Never> { [weak self] in
            guard let self = self else { return false }
            return await self.mintTokenFromDevice()
        }
        mintTask = task
        mintLock.unlock()

        let result = await task.value
        mintLock.lock()
        mintTask = nil
        mintLock.unlock()
        return result
    }

    /// POST /auth/token_from_device (X-Device-ID auth) → device-scoped JWT.
    private func mintTokenFromDevice() async -> Bool {
        let endpoint = "\(baseURL)/auth/token_from_device"
        guard let url = URL(string: endpoint) else { return false }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")

        let appDelegate = NSApplication.shared.delegate as? AppDelegate
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else { return false }

            if isSuccess(httpResponse.statusCode),
               let json = parseJSON(data),
               let token = json["access_token"] as? String, !token.isEmpty {
                keychainSet(token, forKey: "access_token")
                DeviceIdentity.setBound(true)
                mintRefused = false
                appDelegate?.postLog("🔑 Self-heal: minted device-scoped token")
                return true
            }

            if httpResponse.statusCode == 403 {
                let detail = ((parseJSON(data)?["detail"] as? String) ?? "").lowercased()
                if detail.contains("revoked") || detail.contains("unbound") {
                    // Honest signed-out state (spec invariant 3): stop retrying.
                    DeviceIdentity.setBound(false)
                    mintRefused = true
                    appDelegate?.postLog("🔒 Self-heal: device revoked — staying signed out")
                    return false
                }
            }

            // 404 (endpoint not deployed yet) / 5xx / unexpected body:
            // degrade gracefully — do NOT unbind, do NOT mark refused.
            appDelegate?.postLog("⚠️ Self-heal: token_from_device HTTP \(httpResponse.statusCode) — will retry later")
            return false
        } catch {
            // Network failure — offline must not log the user out.
            appDelegate?.postLog("⚠️ Self-heal: token_from_device network error: \(error.localizedDescription)")
            return false
        }
    }

    /// Outcome of POST /devices/revoke (D-B sign-out).
    enum DeviceRevokeOutcome {
        case success
        case partnerUnlockRequired
        case endpointMissing   // backend slice not deployed — caller may fall back to local-only sign-out
        case failure(String)
    }

    /// POST /devices/revoke — server-side device unbind (kills the self-heal
    /// BY DESIGN). Partner-mode accounts may need `unlock_code`.
    func revokeDevice(unlockCode: String? = nil) async -> DeviceRevokeOutcome {
        let endpoint = "\(baseURL)/devices/revoke"
        guard let url = URL(string: endpoint) else { return .failure("Invalid URL") }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")

        var payload: [String: Any] = [:]
        if let unlockCode = unlockCode, !unlockCode.isEmpty {
            payload["unlock_code"] = unlockCode
        }

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                return .failure("No response")
            }
            if isSuccess(httpResponse.statusCode) { return .success }
            if httpResponse.statusCode == 403,
               ((parseJSON(data)?["detail"] as? String) ?? "").contains("partner_unlock_required") {
                return .partnerUnlockRequired
            }
            if httpResponse.statusCode == 404 { return .endpointMissing }
            return .failure(errorMessage(from: data))
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    /// Local half of sign-out: wipe the JWT cache AND the device binding so
    /// the self-heal doesn't immediately log back in. Refresh token included —
    /// leaving it behind would let performAuthRefresh resurrect the session.
    func markSignedOut() {
        clearAuthTokens()
        DeviceIdentity.setBound(false)
        mintRefused = true
    }

    /// Returns the stored JWT access token, or nil if not logged in.
    /// Used by FocusWebSocketClient for WebSocket authentication.
    func getAccessToken() -> String? {
        return keychainGet("access_token")
    }

    /// Returns the stable 64-char hex device ID. Linked to the user's account
    /// after `/auth/verify`. Used as `X-Device-ID` on legacy endpoints and
    /// (via FocusStatePoller) on `/focus/active` for long-lived auth that
    /// doesn't suffer 15-min JWT expiry.
    func getDeviceId() -> String {
        return deviceId
    }

    var storedEmail: String? {
        return keychainGet("email")
    }

    var storedAccountId: String? {
        return keychainGet("account_id")
    }

    // MARK: - Auth API

    struct AuthResult {
        let success: Bool
        let message: String
        let data: [String: Any]?
    }

    /// POST /auth/login — send verification code
    func authLogin(email: String) async -> AuthResult {
        let endpoint = "\(baseURL)/auth/login"
        guard let url = URL(string: endpoint) else {
            return AuthResult(success: false, message: "Invalid URL", data: nil)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: ["email": email])
            let (data, response) = try await URLSession.shared.data(for: request)

            if let httpResponse = response as? HTTPURLResponse {
                let json = parseJSON(data)
                let msg = json?["message"] as? String ?? errorMessage(from: data)
                return AuthResult(success: isSuccess(httpResponse.statusCode), message: msg, data: json)
            }
        } catch {
            return AuthResult(success: false, message: error.localizedDescription, data: nil)
        }
        return AuthResult(success: false, message: "Unknown error", data: nil)
    }

    /// POST /auth/verify — verify code, get tokens, link device
    func authVerify(email: String, code: String) async -> AuthResult {
        let endpoint = "\(baseURL)/auth/verify"
        guard let url = URL(string: endpoint) else {
            return AuthResult(success: false, message: "Invalid URL", data: nil)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let payload: [String: Any] = ["email": email, "code": code, "device_id": deviceId]

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            let (data, response) = try await URLSession.shared.data(for: request)

            if let httpResponse = response as? HTTPURLResponse {
                let json = parseJSON(data)

                if isSuccess(httpResponse.statusCode), let json = json {
                    if let t = json["access_token"] as? String { keychainSet(t, forKey: "access_token") }
                    if let t = json["refresh_token"] as? String { keychainSet(t, forKey: "refresh_token") }
                    if let v = json["account_id"] as? String { keychainSet(v, forKey: "account_id") }
                    if let v = json["email"] as? String { keychainSet(v, forKey: "email") }

                    // D-B: a real login (re)binds the device to whatever account
                    // authenticated, and clears any earlier mint refusal.
                    DeviceIdentity.setBound(true)
                    mintRefused = false

                    let appDelegate = NSApplication.shared.delegate as? AppDelegate
                    appDelegate?.postLog("✅ Auth: Signed in as \(json["email"] as? String ?? "unknown")")
                    return AuthResult(success: true, message: "Signed in", data: json)
                } else {
                    let msg = json?["detail"] as? String ?? json?["message"] as? String ?? errorMessage(from: data)
                    return AuthResult(success: false, message: msg, data: json)
                }
            }
        } catch {
            return AuthResult(success: false, message: error.localizedDescription, data: nil)
        }
        return AuthResult(success: false, message: "Unknown error", data: nil)
    }

    /// POST /auth/refresh — rotate tokens
    /// Serialised refresh: concurrent callers share a single in-flight task.
    /// Without this, two paths (DeviceRegister + WebSocket, or two API calls)
    /// hitting 401 at the same time both POST `/auth/refresh` with the same
    /// refresh token. The first succeeds (rotates the refresh token); the
    /// second uses the now-invalidated old refresh token, gets rejected, and
    /// — under the previous logic — called `clearAuthTokens()`, wiping
    /// BOTH the access AND refresh tokens that the first call had just
    /// written. Net effect: race losers logged the user out.
    private let refreshLock = NSLock()
    private var refreshTask: Task<Bool, Never>?

    func authRefresh() async -> Bool {
        // Coalesce: if a refresh is already running, await its result.
        refreshLock.lock()
        if let inFlight = refreshTask {
            refreshLock.unlock()
            return await inFlight.value
        }
        let task = Task<Bool, Never> { [weak self] in
            guard let self = self else { return false }
            return await self.performAuthRefresh()
        }
        refreshTask = task
        refreshLock.unlock()

        let result = await task.value

        refreshLock.lock()
        refreshTask = nil
        refreshLock.unlock()
        return result
    }

    private func performAuthRefresh() async -> Bool {
        guard let refreshToken = keychainGet("refresh_token") else {
            // D-B self-heal: no refresh token at all (e.g. resurrected in a
            // different macOS user session whose keychain is empty). All the
            // JWT call sites funnel their 401s through authRefresh(), so this
            // is THE central hook: fall back to minting a device-scoped token.
            return await ensureAccessToken()
        }

        let endpoint = "\(baseURL)/auth/refresh"
        guard let url = URL(string: endpoint) else { return false }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: ["refresh_token": refreshToken])
            let (data, response) = try await URLSession.shared.data(for: request)

            if let httpResponse = response as? HTTPURLResponse, isSuccess(httpResponse.statusCode),
               let json = parseJSON(data) {
                if let t = json["access_token"] as? String { keychainSet(t, forKey: "access_token") }
                if let t = json["refresh_token"] as? String { keychainSet(t, forKey: "refresh_token") }
                return true
            } else {
                // Defensive: only clear tokens on a 4xx (definitive "refresh
                // token is invalid"). Don't clear on 5xx / network error /
                // ambiguous failure — those are transient and the user should
                // be allowed to retry without being signed out.
                let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
                if (400..<500).contains(statusCode) {
                    clearAuthTokens()
                    // D-B self-heal: refresh token definitively dead — try
                    // re-minting from the device identity before giving up.
                    return await ensureAccessToken()
                }
                return false
            }
        } catch {
            // Network error — leave tokens alone, user can retry.
            return false
        }
    }

    /// POST /auth/logout — revoke token family
    func authLogout() async -> AuthResult {
        let refreshToken = keychainGet("refresh_token")

        if let refreshToken = refreshToken {
            let endpoint = "\(baseURL)/auth/logout"
            if let url = URL(string: endpoint) {
                var request = URLRequest(url: url)
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try? JSONSerialization.data(withJSONObject: ["refresh_token": refreshToken])
                _ = try? await URLSession.shared.data(for: request)
            }
        }

        clearAuthTokens()
        let appDelegate = NSApplication.shared.delegate as? AppDelegate
        appDelegate?.postLog("✅ Auth: Signed out")
        return AuthResult(success: true, message: "Signed out", data: nil)
    }

    /// GET /auth/me — get account info (auto-refreshes on 401)
    func authMe(retried: Bool = false) async -> AuthResult {
        guard let accessToken = keychainGet("access_token") else {
            return AuthResult(success: false, message: "Not signed in", data: nil)
        }

        let endpoint = "\(baseURL)/auth/me"
        guard let url = URL(string: endpoint) else {
            return AuthResult(success: false, message: "Invalid URL", data: nil)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)

            if let httpResponse = response as? HTTPURLResponse {
                if httpResponse.statusCode == 401 && !retried {
                    let refreshed = await authRefresh()
                    if refreshed {
                        return await authMe(retried: true)
                    } else {
                        return AuthResult(success: false, message: "Session expired", data: nil)
                    }
                }

                if isSuccess(httpResponse.statusCode), let json = parseJSON(data) {
                    return AuthResult(success: true, message: "OK", data: json)
                }
            }
        } catch {
            return AuthResult(success: false, message: error.localizedDescription, data: nil)
        }
        return AuthResult(success: false, message: "Unknown error", data: nil)
    }

    /// POST /auth/delete — request account deletion (auto-refreshes on 401)
    func authDelete(retried: Bool = false) async -> AuthResult {
        guard let accessToken = keychainGet("access_token") else {
            return AuthResult(success: false, message: "Not signed in", data: nil)
        }

        let endpoint = "\(baseURL)/auth/delete"
        guard let url = URL(string: endpoint) else {
            return AuthResult(success: false, message: "Invalid URL", data: nil)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)

            if let httpResponse = response as? HTTPURLResponse {
                if httpResponse.statusCode == 401 && !retried {
                    let refreshed = await authRefresh()
                    if refreshed {
                        return await authDelete(retried: true)
                    } else {
                        return AuthResult(success: false, message: "Session expired", data: nil)
                    }
                }

                let json = parseJSON(data)
                let msg = json?["message"] as? String ?? errorMessage(from: data)
                return AuthResult(success: isSuccess(httpResponse.statusCode), message: msg, data: json)
            }
        } catch {
            return AuthResult(success: false, message: error.localizedDescription, data: nil)
        }
        return AuthResult(success: false, message: "Unknown error", data: nil)
    }

    // MARK: - Content Safety

    /// Report a content safety detection to the backend.
    /// The backend sends a blurred screenshot to the accountability partner.
    /// Returns true if the report was accepted (email may or may not have been sent).
    func reportContentSafety(blurredImageBase64: String, timestamp: String) async -> Bool {
        let endpoint = "\(baseURL)/content-safety/report"

        guard let url = URL(string: endpoint) else { return false }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        // Longer timeout for large base64 payloads
        request.timeoutInterval = 30

        let payload: [String: Any] = [
            "timestamp": timestamp,
            "blurred_image_base64": blurredImageBase64
        ]

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            let (data, response) = try await URLSession.shared.data(for: request)

            let appDelegate = NSApplication.shared.delegate as? AppDelegate
            if let httpResponse = response as? HTTPURLResponse {
                if httpResponse.statusCode == 200 {
                    appDelegate?.postLog("🛡️ Content safety report accepted")
                    return true
                } else if httpResponse.statusCode == 429 {
                    appDelegate?.postLog("🛡️ Content safety report rate-limited (429)")
                    return false
                } else {
                    if let body = String(data: data, encoding: .utf8) {
                        appDelegate?.postLog("⚠️ Content safety report failed (\(httpResponse.statusCode)): \(body)")
                    }
                    return false
                }
            }
        } catch {
            let appDelegate = NSApplication.shared.delegate as? AppDelegate
            appDelegate?.postLog("❌ Content safety report error: \(error.localizedDescription)")
        }

        return false
    }

    // MARK: - Enforcement

    /// Fetch authoritative enforcement state. Uses cert-pinned URLSession when pinning
    /// fingerprints are configured; otherwise falls back to the default session with a
    /// warning log (dev/staging).
    func fetchEnforcement() async -> EnforcementFetchResult? {
        let endpoint = "\(baseURL)/device/enforcement"
        guard let url = URL(string: endpoint) else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")

        let session = Self.pinnedBackendCertSHA256.isEmpty
            ? URLSession.shared
            : URLSession(configuration: .default,
                         delegate: CertPinningDelegate(pinned: Self.pinnedBackendCertSHA256),
                         delegateQueue: nil)

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                let appDelegate = NSApplication.shared.delegate as? AppDelegate
                appDelegate?.postLog("⚠️ fetchEnforcement non-200: \(String(describing: (response as? HTTPURLResponse)?.statusCode))")
                return nil
            }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return nil
            }
            let constraints = (json["constraints"] as? [String: [String: Any]]) ?? [:]
            return EnforcementFetchResult(
                success: (json["success"] as? Bool) ?? false,
                lockMode: (json["lock_mode"] as? String) ?? "none",
                enforcementActive: (json["enforcement_active"] as? Bool) ?? false,
                constraints: constraints,
                temporaryUnlockUntil: json["temporary_unlock_until"] as? String,
                updatedAt: json["updated_at"] as? String,
                deviceId: (json["device_id"] as? String) ?? deviceId,
                rawJSON: data,
                error: nil
            )
        } catch {
            let appDelegate = NSApplication.shared.delegate as? AppDelegate
            appDelegate?.postLog("⚠️ fetchEnforcement failed: \(error.localizedDescription)")
            return nil
        }
    }

    /// Report a tamper event (permission revoked or feature disabled).
    /// Backend notifies the accountability partner.
    func reportContentSafetyTamper(eventType: String, detail: String) async {
        let endpoint = "\(baseURL)/content-safety/tamper"

        guard let url = URL(string: endpoint) else { return }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")

        let payload: [String: Any] = [
            "event_type": eventType,
            "detail": detail,
            "timestamp": ISO8601DateFormatter().string(from: Date())
        ]

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            let (_, response) = try await URLSession.shared.data(for: request)

            let appDelegate = NSApplication.shared.delegate as? AppDelegate
            if let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 {
                appDelegate?.postLog("🛡️ Tamper event reported: \(eventType)/\(detail)")
            }
        } catch {
            let appDelegate = NSApplication.shared.delegate as? AppDelegate
            appDelegate?.postLog("⚠️ Tamper report error: \(error.localizedDescription)")
        }
    }

    // MARK: - Intentions (Spec 1)

    /// Custom error for /intentions PUT 409 (stale version).
    enum IntentionError: Error, LocalizedError {
        case versionConflict(currentServerVersion: Int?)
        case notFound
        case network(String)

        var errorDescription: String? {
            switch self {
            case .versionConflict(let v):
                return "Server has a newer version (\(v.map(String.init) ?? "?")). Refetch and retry."
            case .notFound:
                return "Focus mode not found on server"
            case .network(let s):
                return s
            }
        }
    }

    private func intentionsJSONDecoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = ISO8601Tolerant.decodingStrategy
        return d
    }
    private func intentionsJSONEncoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }

    /// GET /intentions — returns nil on network failure, [] when truly empty.
    /// `includeDeleted` true returns tombstones (used for session-history rendering).
    /// `week` filter (ISO Monday date `YYYY-MM-DD`) scopes results to weekly-goal context.
    func getIntentions(includeDeleted: Bool = false, week: String? = nil) async -> [Intention]? {
        var components = URLComponents(string: "\(baseURL)/intentions")
        var items: [URLQueryItem] = []
        if includeDeleted {
            items.append(URLQueryItem(name: "include_deleted", value: "true"))
        }
        if let week {
            items.append(URLQueryItem(name: "week", value: week))
        }
        if !items.isEmpty {
            components?.queryItems = items
        }
        guard let url = components?.url else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return nil
            }
            let resp = try intentionsJSONDecoder().decode(IntentionListResponse.self, from: data)
            return resp.intentions
        } catch {
            return nil
        }
    }

    /// GET /intentions/{id} — includes soft-deleted (for history). Returns nil on 404.
    func getIntention(id: UUID) async -> Intention? {
        guard let url = URL(string: "\(baseURL)/intentions/\(id.uuidString)") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return nil
            }
            return try intentionsJSONDecoder().decode(Intention.self, from: data)
        } catch {
            return nil
        }
    }

    /// POST /intentions/{id}/log_time — manually log minutes spent on the goal.
    /// Backend writes a focus_sessions row + returns fresh hours_done. nil on error.
    func logIntentionTime(id: UUID, minutes: Int) async -> Double? {
        guard let url = URL(string: "\(baseURL)/intentions/\(id.uuidString)/log_time") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["minutes": minutes])
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return nil
            }
            if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
               let hours = json["hours_done"] as? Double {
                return hours
            }
            return nil
        } catch {
            return nil
        }
    }

    /// GET /intentions/{id}/hours_done?week=YYYY-MM-DD — sums focus_sessions for
    /// the week (defaults to current week). Returns nil on any error.
    func getIntentionHoursDone(id: UUID, week: String? = nil) async -> Double? {
        var components = URLComponents(string: "\(baseURL)/intentions/\(id.uuidString)/hours_done")
        if let week = week {
            components?.queryItems = [URLQueryItem(name: "week", value: week)]
        }
        guard let url = components?.url else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return nil
            }
            if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
               let hours = json["hours_done"] as? Double {
                return hours
            }
            return nil
        } catch {
            return nil
        }
    }

    /// GET /intentions/{id}/sessions?limit=N — recent focus_sessions rows for
    /// the goal (started_at, ended_at, duration_seconds, focus_score,
    /// triggered_by), newest first. Returns nil on any network/decode error
    /// so the caller can fall back to the local cache.
    func getIntentionSessions(id: UUID, limit: Int = 20) async -> [GoalSession]? {
        var components = URLComponents(string: "\(baseURL)/intentions/\(id.uuidString)/sessions")
        components?.queryItems = [URLQueryItem(name: "limit", value: String(limit))]
        guard let url = components?.url else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return nil
            }
            struct SessionsResponse: Codable { let sessions: [GoalSession] }
            let resp = try GoalSessionHistoryCache.wireDecoder().decode(SessionsResponse.self, from: data)
            return resp.sessions
        } catch {
            return nil
        }
    }

    /// POST /intentions — server assigns id and version=1.
    func createIntention(_ payload: IntentionCreatePayload) async throws -> Intention {
        guard let url = URL(string: "\(baseURL)/intentions") else {
            throw IntentionError.network("Bad URL")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        req.httpBody = try intentionsJSONEncoder().encode(payload)
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw IntentionError.network("HTTP \(code)")
        }
        return try intentionsJSONDecoder().decode(Intention.self, from: data)
    }

    /// PUT /intentions/{id} — caller must include current version. Throws .versionConflict on 409.
    func updateIntention(id: UUID, payload: IntentionUpdatePayload) async throws -> Intention {
        guard let url = URL(string: "\(baseURL)/intentions/\(id.uuidString)") else {
            throw IntentionError.network("Bad URL")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        req.httpBody = try intentionsJSONEncoder().encode(payload)
        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? -1
        if code == 409 {
            // Try to refetch the current version for the error
            let current = await getIntention(id: id)
            throw IntentionError.versionConflict(currentServerVersion: current?.version)
        }
        if code == 404 || code == 410 {
            throw IntentionError.notFound
        }
        guard code == 200 else {
            throw IntentionError.network("HTTP \(code)")
        }
        return try intentionsJSONDecoder().decode(Intention.self, from: data)
    }

    /// DELETE /intentions/{id} — soft delete. Returns true on 204.
    @discardableResult
    func deleteIntention(id: UUID) async -> Bool {
        guard let url = URL(string: "\(baseURL)/intentions/\(id.uuidString)") else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "DELETE"
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        do {
            let (_, response) = try await URLSession.shared.data(for: req)
            return ((response as? HTTPURLResponse)?.statusCode ?? -1) == 204
        } catch {
            return false
        }
    }

    // MARK: - Monthly Goals (May 2026)

    /// GET /monthly_goals — returns nil on network failure, [] when empty.
    func getMonthlyGoals(month: String? = nil, includeDeleted: Bool = false) async -> [MonthlyGoal]? {
        var components = URLComponents(string: "\(baseURL)/monthly_goals")
        var items: [URLQueryItem] = []
        if let m = month { items.append(URLQueryItem(name: "month", value: m)) }
        if includeDeleted { items.append(URLQueryItem(name: "include_deleted", value: "true")) }
        if !items.isEmpty { components?.queryItems = items }
        guard let url = components?.url else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            let resp = try intentionsJSONDecoder().decode(MonthlyGoalListResponse.self, from: data)
            return resp.monthlyGoals
        } catch {
            return nil
        }
    }

    /// GET /monthly_goals/{id}.
    func getMonthlyGoal(id: UUID) async -> MonthlyGoal? {
        guard let url = URL(string: "\(baseURL)/monthly_goals/\(id.uuidString)") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            return try intentionsJSONDecoder().decode(MonthlyGoal.self, from: data)
        } catch {
            return nil
        }
    }

    /// POST /monthly_goals.
    func createMonthlyGoal(_ payload: MonthlyGoalCreatePayload) async throws -> MonthlyGoal {
        guard let url = URL(string: "\(baseURL)/monthly_goals") else {
            throw IntentionError.network("Bad URL")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        req.httpBody = try intentionsJSONEncoder().encode(payload)
        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard code == 200 else { throw IntentionError.network("HTTP \(code)") }
        return try intentionsJSONDecoder().decode(MonthlyGoal.self, from: data)
    }

    /// PUT /monthly_goals/{id}. Throws .versionConflict on 409.
    func updateMonthlyGoal(id: UUID, payload: MonthlyGoalUpdatePayload) async throws -> MonthlyGoal {
        guard let url = URL(string: "\(baseURL)/monthly_goals/\(id.uuidString)") else {
            throw IntentionError.network("Bad URL")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        req.httpBody = try intentionsJSONEncoder().encode(payload)
        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? -1
        if code == 409 {
            let current = await getMonthlyGoal(id: id)
            throw IntentionError.versionConflict(currentServerVersion: current?.version)
        }
        if code == 404 || code == 410 {
            throw IntentionError.notFound
        }
        guard code == 200 else { throw IntentionError.network("HTTP \(code)") }
        return try intentionsJSONDecoder().decode(MonthlyGoal.self, from: data)
    }

    /// DELETE /monthly_goals/{id} — soft delete. Returns true on 204.
    @discardableResult
    func deleteMonthlyGoal(id: UUID) async -> Bool {
        guard let url = URL(string: "\(baseURL)/monthly_goals/\(id.uuidString)") else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "DELETE"
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        do {
            let (_, response) = try await URLSession.shared.data(for: req)
            return ((response as? HTTPURLResponse)?.statusCode ?? -1) == 204
        } catch {
            return false
        }
    }

    // MARK: - Rules + Allowance (Rules Consolidation R2 — June 2026; "leisure pool" renamed "allowance" 2026-06-11)
    // Wire format: intentional-backend feat/rules-table commit 5603ab5
    // (migration 028; allowance rename in commit 6058f75 — paths + table
    // renamed, JSON field names frozen). Dual-auth via X-Device-ID.

    enum RuleError: Error, LocalizedError {
        /// 409 — a rule for this (target_kind, target) already exists.
        /// Clients should PUT the existing rule instead of stacking duplicates.
        case duplicate
        case notFound
        case network(String)

        var errorDescription: String? {
            switch self {
            case .duplicate: return "A rule for this target already exists"
            case .notFound:  return "Rule not found on server"
            case .network(let s): return s
            }
        }
    }

    /// GET /rules — returns nil on network failure, [] when truly empty.
    /// Decoding is lossy: one malformed rule is skipped, not the whole list.
    func getRules() async -> [Rule]? {
        guard let url = URL(string: "\(baseURL)/rules") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            let resp = try JSONDecoder().decode(RuleListResponse.self, from: data)
            return resp.rules
        } catch {
            return nil
        }
    }

    /// POST /rules — 201 with the created rule. Throws .duplicate on 409.
    func createRule(_ payload: RuleCreatePayload) async throws -> Rule {
        guard let url = URL(string: "\(baseURL)/rules") else {
            throw RuleError.network("Bad URL")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        req.httpBody = try JSONEncoder().encode(payload)
        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? -1
        if code == 409 { throw RuleError.duplicate }
        guard code == 201 else { throw RuleError.network("HTTP \(code)") }
        return try JSONDecoder().decode(Rule.self, from: data)
    }

    /// PUT /rules/{id} — partial update; omitted payload fields keep their
    /// value (send clearSchedule=true to null a schedule — a bare
    /// "schedule": null is treated as omitted by the backend).
    /// Throws .notFound on 404, .duplicate on 409 (retarget collision).
    func updateRule(id: UUID, payload: RuleUpdatePayload) async throws -> Rule {
        guard let url = URL(string: "\(baseURL)/rules/\(id.uuidString.lowercased())") else {
            throw RuleError.network("Bad URL")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        req.httpBody = try JSONEncoder().encode(payload)
        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? -1
        if code == 404 { throw RuleError.notFound }
        if code == 409 { throw RuleError.duplicate }
        guard code == 200 else { throw RuleError.network("HTTP \(code)") }
        return try JSONDecoder().decode(Rule.self, from: data)
    }

    /// DELETE /rules/{id} — hard delete. Returns true on 204.
    @discardableResult
    func deleteRule(id: UUID) async -> Bool {
        guard let url = URL(string: "\(baseURL)/rules/\(id.uuidString.lowercased())") else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "DELETE"
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        do {
            let (_, response) = try await URLSession.shared.data(for: req)
            return ((response as? HTTPURLResponse)?.statusCode ?? -1) == 204
        } catch {
            return false
        }
    }

    /// GET /allowance/today — creates today's row server-side on first
    /// call of the day (with bank rollover). nil on any failure.
    func getAllowanceToday() async -> Allowance? {
        guard let url = URL(string: "\(baseURL)/allowance/today") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            return try JSONDecoder().decode(Allowance.self, from: data)
        } catch {
            return nil
        }
    }

    /// POST /allowance/earn — credit focused minutes at earn_rate:1
    /// (server-side floor). sessionId makes replays idempotent (deduped).
    func postAllowanceEarn(focusedMinutes: Int, sessionId: String? = nil) async -> Allowance? {
        guard let url = URL(string: "\(baseURL)/allowance/earn") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        var body: [String: Any] = ["focused_minutes": focusedMinutes]
        if let sessionId { body["session_id"] = sessionId }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            return try JSONDecoder().decode(Allowance.self, from: data)
        } catch {
            return nil
        }
    }

    /// POST /allowance/spend — record allowance spend (server clamps at
    /// available; the response's spent_applied says how much stuck).
    func postAllowanceSpend(minutes: Int) async -> Allowance? {
        guard let url = URL(string: "\(baseURL)/allowance/spend") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["minutes": minutes])
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            return try JSONDecoder().decode(Allowance.self, from: data)
        } catch {
            return nil
        }
    }

    /// PUT /allowance/config — base 0-240, rate 1-20, cap 0-240 (server
    /// 422s outside ranges → nil). Applies to today's row; future days
    /// inherit via rollover carry-forward.
    func putAllowanceConfig(baseMinutes: Int? = nil, earnRate: Int? = nil,
                            bankCap: Int? = nil) async -> Allowance? {
        guard let url = URL(string: "\(baseURL)/allowance/config") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        var body: [String: Any] = [:]
        if let baseMinutes { body["base_minutes"] = baseMinutes }
        if let earnRate { body["earn_rate"] = earnRate }
        if let bankCap { body["bank_cap"] = bankCap }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            return try JSONDecoder().decode(Allowance.self, from: data)
        } catch {
            return nil
        }
    }

    // MARK: - Focus Toggle (Spec 1 — extended with intention_id)

    enum FocusToggleAction: String { case start, stop }

    struct FocusToggleResult {
        let sessionId: String?
        let status: String  // "started" | "stopped" | "no_active_session"
    }

    /// POST /focus/toggle. `intentionId` and `triggeredBy` are optional —
    /// when sent on start, the backend stamps focus_sessions.intention_id and
    /// pushes a silent APNs to peer iOS devices.
    @discardableResult
    func postFocusToggle(
        action: FocusToggleAction,
        intentionId: UUID? = nil,
        triggeredBy: String = "mac_manual",
        dailyFocusId: UUID? = nil,
        floorMinutes: Int? = nil,
        label: String? = nil
    ) async -> FocusToggleResult? {
        guard let url = URL(string: "\(baseURL)/focus/toggle") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        var body: [String: Any] = [
            "action": action.rawValue,
            "triggered_by": triggeredBy,
        ]
        if let intentionId {
            body["intention_id"] = intentionId.uuidString
        }
        // Daily Focus (C1, 2026-06-12) — sent on start so the backend links
        // the focus_sessions row to the daily_focus row + floor/label.
        if let dailyFocusId {
            body["daily_focus_id"] = dailyFocusId.uuidString
        }
        if let floorMinutes {
            body["floor_minutes"] = floorMinutes
        }
        if let label {
            body["label"] = label
        }
        do {
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return nil
            }
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return nil
            }
            return FocusToggleResult(
                sessionId: json["session_id"] as? String,
                status: json["status"] as? String ?? "unknown"
            )
        } catch {
            return nil
        }
    }

    // MARK: - Daily Focus (C1, 2026-06-12)

    /// POST /daily_focus — create today's Daily Focus row. Best-effort:
    /// returns nil on ANY failure (offline, non-200, unparseable id) — the
    /// session works identically without a backend row.
    func createDailyFocus(localDate: String, title: String, intentText: String?,
                          linkedIntentionId: UUID?, createdVia: String,
                          targetMinutes: Int? = nil) async -> UUID? {
        guard let url = URL(string: "\(baseURL)/daily_focus") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        var body: [String: Any] = [
            "local_date": localDate,
            "title": title,
            "created_via": createdVia,
        ]
        if let intentText {
            body["intent_text"] = intentText
        }
        if let linkedIntentionId {
            body["linked_intention_id"] = linkedIntentionId.uuidString
        }
        if let targetMinutes {
            body["target_minutes"] = targetMinutes
        }
        do {
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let idString = json["id"] as? String else {
                return nil
            }
            return UUID(uuidString: idString)
        } catch {
            return nil
        }
    }

    /// POST /daily_focus/{id}/status — flip the row's status
    /// (e.g. "in_progress" | "done" | "abandoned"). Fire-and-forget:
    /// failures are ignored (offline-safe).
    func setDailyFocusStatus(id: UUID, status: String) async {
        guard let url = URL(string: "\(baseURL)/daily_focus/\(id.uuidString)/status") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["status": status])
        _ = try? await URLSession.shared.data(for: req)
    }

    /// Focus Agent S2: batch-post abstracted telemetry (names-only privacy —
    /// app bundle ids + hosts + durations, never titles/paths). Returns success.
    func postCoachTelemetry(events: [[String: Any]]) async -> Bool {
        guard let url = URL(string: "\(baseURL)/coach/telemetry") else { return false }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: ["events": events])
            let (_, response) = try await URLSession.shared.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }

    /// Focus Agent S3: GET /coach/decisions/pending — the newest unshadowed
    /// coach decision awaiting user action (outcome null or "shown"), or nil.
    /// Returns the raw decision dict: {id, action, message, ts, outcome, ...}.
    func fetchPendingCoachDecision() async -> [String: Any]? {
        guard let url = URL(string: "\(baseURL)/coach/decisions/pending") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return nil
            }
            return json["decision"] as? [String: Any]
        } catch {
            return nil
        }
    }

    /// Focus Agent S3: POST /coach/decisions/{id}/outcome
    /// body {"outcome": "shown" | "tapped_start" | "dismissed"}. Returns success.
    func postCoachDecisionOutcome(id: String, outcome: String) async -> Bool {
        guard let url = URL(string: "\(baseURL)/coach/decisions/\(id)/outcome") else { return false }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: ["outcome": outcome])
            let (_, response) = try await URLSession.shared.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }

    // MARK: - Conversational Coach (Plan-it chat)

    /// One turn in a coach planning thread. `role` is "user" | "coach".
    struct CoachChatTurn {
        let role: String
        let content: String
    }

    /// A concrete focus the coach proposes once the conversation converges.
    /// Accepting it creates a Daily Focus + starts a floored session.
    struct CoachProposedFocus {
        let title: String
        let intentText: String
        let targetMinutes: Int
    }

    /// One session within a proposed whole-day plan. `startHour`/`startMinute`
    /// are split from the backend's "HH:MM" `start_time` string. The end time is
    /// computed from start + `durationMinutes` by the caller.
    struct CoachPlanSession {
        let title: String
        let intentText: String
        let startHour: Int
        let startMinute: Int
        let durationMinutes: Int
        /// "yyyy-MM-dd" — the day this session lands on. For a single_day plan
        /// the backend may omit it (= today); we default to today on parse so
        /// older single_day payloads stay back-compat.
        let date: String
    }

    /// Coach-Period-Plan (2026-06-17): the planning *horizon* the coach
    /// committed to. `single_day` → today's Daily-Focus / today's-blocks path.
    /// `multi_day` → a real Weekly Goal (Intention) + dated blocks across days.
    enum CoachPlanHorizon: String {
        case singleDay = "single_day"
        case multiDay = "multi_day"
    }

    /// The Weekly Goal block the coach proposes alongside a `multi_day` plan.
    /// Present ONLY when `horizon == .multiDay`. Drives a create-or-update of
    /// an Intention (Weekly Goal) on confirm.
    struct CoachWeeklyGoal {
        let title: String
        let targetHours: Double
        /// The user's "why" in their own words (≤200). May be empty → the
        /// confirm UI prompts the user to fill it.
        let why: String
        /// "yyyy-MM-dd" deadline the user mentioned, or nil. Stored (no
        /// backend column yet — stashed in outcome + local cache) for Spec 4.
        let deadline: String?
        /// A Monthly Goal the backend suggests linking to; resolved against the
        /// monthly-goal cache and confirmed/declined by the user. nil = no
        /// suggestion.
        let suggestedMonthlyGoalId: UUID?
    }

    /// A plan the coach proposes (plan-my-day / plan-my-week). `horizon` is the
    /// single switch that drives the confirm surface, what goal gets created,
    /// and the accountability framing. `weeklyGoal` is present only for
    /// multi_day. The user confirms a subset of sessions; each becomes a dated
    /// Time Block.
    struct CoachProposedPlan {
        let horizon: CoachPlanHorizon
        let sessions: [CoachPlanSession]
        let weeklyGoal: CoachWeeklyGoal?
    }

    /// One block/limit rule the coach proposes (e.g. "limit facebook"). The
    /// user confirms a subset; each accepted one becomes a real `Rule` via
    /// `RuleStore.create`. Tighten-only: `treatment` is "blocked" or "limited"
    /// (the backend strips "allowed", and we drop anything else as a safety net).
    struct CoachProposedRule {
        let target: String
        let targetKind: String   // "site" | "app"
        let treatment: String    // "blocked" | "limited"
        let reason: String
        /// Timed block (Feature 1): when present + positive, the accepted rule
        /// gets `expires_at = now + durationMinutes` and auto-lifts at that
        /// time. nil/0 = an indefinite block.
        let durationMinutes: Int?
    }

    /// A set of block/limit rules the coach proposes in one turn.
    struct CoachProposedRules {
        let rules: [CoachProposedRule]
    }

    /// POST /coach/chat — the "Plan it → chat" planning conversation. Send the
    /// full thread oldest-first (last entry is the newest user message); the
    /// backend (DeepSeek) replies and, once it has enough to commit to, returns
    /// a `proposed_focus`.
    ///
    /// Returns nil on ANY failure (non-200, parse error, offline, timeout) so
    /// the UI can show a gentle "couldn't reach coach" line inline. ~25s
    /// timeout (DeepSeek is slow on the first reasoning turn).
    func coachChat(messages: [CoachChatTurn], chatId: String? = nil) async -> (reply: String, proposed: CoachProposedFocus?, plan: CoachProposedPlan?, rules: CoachProposedRules?, chatId: String?)? {
        guard let url = URL(string: "\(baseURL)/coach/chat") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        request.timeoutInterval = 25

        var body: [String: Any] = [
            "messages": messages.map { ["role": $0.role, "content": $0.content] }
        ]
        // Continue an existing saved thread when we have its id; omit on the
        // first turn so the backend mints a new chat_id and returns it.
        if let chatId = chatId, !chatId.isEmpty {
            body["chat_id"] = chatId
        }
        // Send the device's IANA timezone so the backend dates the plan in the
        // SAME calendar day the Mac uses — otherwise a near-midnight "today"
        // session can land a day off and get rejected as past on create.
        body["timezone"] = TimeZone.current.identifier

        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, isSuccess(http.statusCode),
                  let json = parseJSON(data),
                  let reply = (json["reply"] as? String)?
                      .trimmingCharacters(in: .whitespacesAndNewlines),
                  !reply.isEmpty else {
                return nil
            }

            var proposed: CoachProposedFocus? = nil
            if let pf = json["proposed_focus"] as? [String: Any] {
                let title = (pf["title"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let intentText = (pf["intent_text"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? title
                let target = pf["target_minutes"] as? Int ?? 0
                // Only surface a proposal that's actually actionable.
                if !title.isEmpty {
                    proposed = CoachProposedFocus(
                        title: title,
                        intentText: intentText.isEmpty ? title : intentText,
                        targetMinutes: target > 0 ? target : 0)
                }
            }

            // A whole-day plan (Feature 1). A turn returns at most one of
            // proposed_focus / proposed_plan. We parse defensively: drop any
            // malformed session; if none survive, the plan is nil.
            var plan: CoachProposedPlan? = nil
            if let pp = json["proposed_plan"] as? [String: Any],
               let rawSessions = pp["sessions"] as? [[String: Any]] {
                // Today (yyyy-MM-dd, user's local zone) — the default day for a
                // single_day plan whose sessions omit `date`.
                let dayFmt = DateFormatter()
                dayFmt.dateFormat = "yyyy-MM-dd"
                dayFmt.timeZone = TimeZone.current
                dayFmt.locale = Locale(identifier: "en_US_POSIX")
                let todayStr = dayFmt.string(from: Date())

                // horizon drives the whole confirm/create pipeline. Default to
                // single_day when missing/unknown so old payloads stay safe.
                let horizon = CoachPlanHorizon(
                    rawValue: (pp["horizon"] as? String) ?? "") ?? .singleDay

                var sessions: [CoachPlanSession] = []
                for s in rawSessions {
                    let title = (s["title"] as? String)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let intentText = (s["intent_text"] as? String)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? title
                    // start_time is a "HH:MM" 24h string — split + validate.
                    let startTime = (s["start_time"] as? String) ?? ""
                    let parts = startTime.split(separator: ":")
                    guard parts.count == 2,
                          let sh = Int(parts[0]), (0...23).contains(sh),
                          let sm = Int(parts[1]), (0...59).contains(sm) else {
                        continue
                    }
                    let duration = s["duration_minutes"] as? Int ?? 0
                    guard (5...600).contains(duration) else { continue }
                    guard !title.isEmpty else { continue }
                    // date: validate yyyy-MM-dd shape; absent/invalid → today.
                    let rawDate = (s["date"] as? String)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let date = (dayFmt.date(from: rawDate) != nil) ? rawDate : todayStr
                    sessions.append(CoachPlanSession(
                        title: title,
                        intentText: intentText.isEmpty ? title : intentText,
                        startHour: sh,
                        startMinute: sm,
                        durationMinutes: duration,
                        date: date))
                }

                // weekly_goal — present only on multi_day. Parsed defensively;
                // a malformed/missing target → no weekly goal (the multi_day
                // confirm UI then has nothing durable to create, which the
                // caller can decide to fall back from).
                var weeklyGoal: CoachWeeklyGoal? = nil
                if horizon == .multiDay,
                   let wg = pp["weekly_goal"] as? [String: Any] {
                    let wgTitle = (wg["title"] as? String)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    // target_hours may arrive as Int or Double.
                    let target: Double = {
                        if let d = wg["target_hours"] as? Double { return d }
                        if let i = wg["target_hours"] as? Int { return Double(i) }
                        return 0
                    }()
                    let why = (wg["why"] as? String)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let rawDeadline = (wg["deadline"] as? String)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let deadline: String? =
                        (dayFmt.date(from: rawDeadline) != nil) ? rawDeadline : nil
                    let monthlyId: UUID? = (wg["suggested_monthly_goal_id"] as? String)
                        .flatMap { UUID(uuidString: $0) }
                    if !wgTitle.isEmpty, (1...80).contains(target) {
                        weeklyGoal = CoachWeeklyGoal(
                            title: String(wgTitle.prefix(60)),
                            targetHours: target,
                            why: String(why.prefix(200)),
                            deadline: deadline,
                            suggestedMonthlyGoalId: monthlyId)
                    }
                }

                if !sessions.isEmpty {
                    plan = CoachProposedPlan(
                        horizon: horizon, sessions: sessions, weeklyGoal: weeklyGoal)
                }
            }

            // Block/limit rules the coach proposes (e.g. "limit facebook").
            // Tighten-only: keep "blocked"/"limited", drop anything else as a
            // safety net (the backend already strips "allowed"). Drop malformed
            // rows (empty target); if none survive, rules is nil.
            var rules: CoachProposedRules? = nil
            if let pr = json["proposed_rules"] as? [String: Any],
               let rawRules = pr["rules"] as? [[String: Any]] {
                var parsed: [CoachProposedRule] = []
                for r in rawRules {
                    let target = (r["target"] as? String)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    guard !target.isEmpty else { continue }
                    var kind = (r["target_kind"] as? String)?
                        .trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "site"
                    if kind != "site" && kind != "app" { kind = "site" }
                    let treatment = (r["treatment"] as? String)?
                        .trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
                    guard treatment == "blocked" || treatment == "limited" else { continue }
                    let reason = (r["reason"] as? String)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    // Optional timed expiry. Accept only a sane positive window;
                    // ignore 0/negative/huge values (treat as indefinite).
                    let rawDuration = r["duration_minutes"] as? Int
                    let duration: Int? = (rawDuration.map { (1...1440).contains($0) } ?? false)
                        ? rawDuration : nil
                    parsed.append(CoachProposedRule(
                        target: target, targetKind: kind,
                        treatment: treatment, reason: reason,
                        durationMinutes: duration))
                }
                if !parsed.isEmpty {
                    rules = CoachProposedRules(rules: parsed)
                }
            }

            // The id of the saved thread — new if none was sent. Lets the next
            // turn continue the same conversation and lets us list/reopen it.
            let returnedChatId = (json["chat_id"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)

            return (reply, proposed, plan, rules, (returnedChatId?.isEmpty == false) ? returnedChatId : chatId)
        } catch {
            return nil
        }
    }

    /// A saved coach planning thread, as listed by GET /coach/chats.
    struct CoachChatSummary {
        let id: String
        let title: String
        let updatedAt: String
    }

    /// GET /coach/chats — recent saved planning threads, newest first.
    /// Returns nil on any failure.
    func listCoachChats() async -> [CoachChatSummary]? {
        guard let url = URL(string: "\(baseURL)/coach/chats") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, isSuccess(http.statusCode),
                  let json = parseJSON(data),
                  let rawChats = json["chats"] as? [[String: Any]] else {
                return nil
            }
            var chats: [CoachChatSummary] = []
            for c in rawChats {
                guard let id = (c["id"] as? String), !id.isEmpty else { continue }
                let title = (c["title"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let updatedAt = (c["updated_at"] as? String) ?? ""
                chats.append(CoachChatSummary(
                    id: id,
                    title: title.isEmpty ? "Planning chat" : title,
                    updatedAt: updatedAt))
            }
            return chats
        } catch {
            return nil
        }
    }

    /// GET /coach/chats/{id} — the full message thread of a saved chat,
    /// oldest-first. Returns nil on any failure.
    func getCoachChat(id: String) async -> [CoachChatTurn]? {
        guard !id.isEmpty,
              let url = URL(string: "\(baseURL)/coach/chats/\(id)") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, isSuccess(http.statusCode),
                  let json = parseJSON(data),
                  let rawMessages = json["messages"] as? [[String: Any]] else {
                return nil
            }
            var turns: [CoachChatTurn] = []
            for m in rawMessages {
                guard let role = (m["role"] as? String),
                      let content = (m["content"] as? String) else { continue }
                turns.append(CoachChatTurn(role: role, content: content))
            }
            return turns
        } catch {
            return nil
        }
    }

    // MARK: - Coach Memory (durable profile the coach remembers)

    /// GET /coach/memory → {"content": "<profile text or ''>"}.
    /// Returns the stored profile text ("" when empty) or nil on any failure.
    func getCoachMemory() async -> String? {
        guard let url = URL(string: "\(baseURL)/coach/memory") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, isSuccess(http.statusCode),
                  let json = parseJSON(data) else {
                return nil
            }
            return (json["content"] as? String) ?? ""
        } catch {
            return nil
        }
    }

    /// PUT /coach/memory body {"content": "<text>"} (≤4000 chars) →
    /// {"content": "<saved>"}. Returns the saved text or nil on any failure.
    func putCoachMemory(_ content: String) async -> String? {
        guard let url = URL(string: "\(baseURL)/coach/memory") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        do {
            request.httpBody = try JSONSerialization.data(withJSONObject: ["content": content])
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, isSuccess(http.statusCode),
                  let json = parseJSON(data) else {
                return nil
            }
            return (json["content"] as? String) ?? content
        } catch {
            return nil
        }
    }

    /// DELETE /coach/memory → {"cleared": true}. Returns success.
    func clearCoachMemory() async -> Bool {
        guard let url = URL(string: "\(baseURL)/coach/memory") else { return false }
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        request.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            return (response as? HTTPURLResponse).map { isSuccess($0.statusCode) } ?? false
        } catch {
            return false
        }
    }

    // MARK: - Intention Strictness (Spec 3 — May 2026)

    enum StrictnessUpdateError: Error, LocalizedError {
        case requiresPartnerUnlock           // 423 from server
        case requires24hCooldown             // 425 from server
        case sessionInProgress               // 409 from server (D6)
        case network(String)

        var errorDescription: String? {
            switch self {
            case .requiresPartnerUnlock: return "Stepping down from Strict requires partner unlock"
            case .requires24hCooldown:   return "Softening Standard→Soft is queued for 24h"
            case .sessionInProgress:     return "Cannot change strictness while a session of this focus mode is running"
            case .network(let s):        return s
            }
        }
    }

    /// PUT /intentions/{id}/strictness
    /// - 200 (instant tightening or queued softening — server returns updated Intention with optional pending_strictness_change)
    /// - 409 if a session is in progress (D6)
    /// - 423 if going from Strict requires partner unlock (caller must use partner flow)
    /// - 425 if Standard→Soft and the 24h cool-down was implicitly accepted (we still surface to UI as info)
    func updateIntentionStrictness(
        id: UUID,
        toPreset: StrictnessPreset,
        partnerUnlockCode: String? = nil
    ) async throws -> Intention {
        guard let url = URL(string: "\(baseURL)/intentions/\(id.uuidString)/strictness") else {
            throw StrictnessUpdateError.network("Bad URL")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        var body: [String: Any] = ["to_preset": toPreset.rawValue]
        if let code = partnerUnlockCode { body["partner_unlock_code"] = code }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? -1
        switch code {
        case 200: return try intentionsJSONDecoder().decode(Intention.self, from: data)
        case 409: throw StrictnessUpdateError.sessionInProgress
        case 423: throw StrictnessUpdateError.requiresPartnerUnlock
        case 425: throw StrictnessUpdateError.requires24hCooldown
        default:  throw StrictnessUpdateError.network("HTTP \(code)")
        }
    }

    /// GET /intentions/{id}/strictness/pending → returns nil if none pending.
    /// Backend route confirmed in main.py (Plan A backend executor).
    /// KEPT INTENTIONALLY (audit 2026-06-10): no live caller yet — wired up when the
    /// partner-unlock strictness flow ships. Do not delete as dead code.
    func getPendingStrictnessChange(id: UUID) async -> PendingStrictnessChange? {
        guard let url = URL(string: "\(baseURL)/intentions/\(id.uuidString)/strictness/pending") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            return try intentionsJSONDecoder().decode(PendingStrictnessChange.self, from: data)
        } catch {
            return nil
        }
    }

    /// POST /intentions/{id}/strictness/cancel — cancel a queued softening.
    /// Backend route confirmed in main.py (Plan A backend executor). 204 on success, idempotent.
    @discardableResult
    func cancelPendingStrictnessChange(id: UUID) async -> Bool {
        guard let url = URL(string: "\(baseURL)/intentions/\(id.uuidString)/strictness/cancel") else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        do {
            let (_, response) = try await URLSession.shared.data(for: req)
            return ((response as? HTTPURLResponse)?.statusCode ?? -1) == 204
        } catch { return false }
    }

    // MARK: - Intention Strictness Partner Unlock (NOT YET IMPLEMENTED ON BACKEND)
    //
    // KNOWN LIMITATION (overnight 2026-05-04): These endpoints are CALLED by the
    // Mac UI flow for Strict-step-down softening, but the backend (Plan A) explicitly
    // deferred the partner-unlock endpoints to a follow-up sprint. Until added:
    //   • requestIntentionStrictnessUnlock will throw (HTTP 404)
    //   • The Mac dialog will show an error toast
    //   • Strict-step-down is BLOCKED end-to-end (which is actually safer than
    //     auto-softening; users can use "Cancel" and stay Strict)
    //
    // To unblock: backend needs (see overnight log + plan A "What this plan does NOT do"):
    //   • Table: intention_strictness_unlock_requests (mirrors bedtime_unlock_requests)
    //   • POST /intention_strictness_unlock_requests — create + email partner code
    //   • POST /intention_strictness_unlock_requests/{id}/verify — verify code,
    //     stamp partner_unlocked_at on the matching pending row, scheduler then applies

    struct IntentionStrictnessUnlockRequestResult {
        let requestId: String
        let sentTo: String
    }

    func requestIntentionStrictnessUnlock(
        intentionId: UUID,
        toPreset: StrictnessPreset,
        reason: String,
        note: String?
    ) async throws -> IntentionStrictnessUnlockRequestResult {
        guard let url = URL(string: "\(baseURL)/intention_strictness_unlock_requests") else {
            throw StrictnessUpdateError.network("Bad URL")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        var body: [String: Any] = [
            "intention_id": intentionId.uuidString,
            "to_preset": toPreset.rawValue,
            "reason": reason,
        ]
        if let note { body["note"] = note }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard code == 200 else { throw StrictnessUpdateError.network("HTTP \(code) — partner-unlock endpoint not deployed yet") }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rid = json["request_id"] as? String,
              let to = json["sent_to"] as? String else {
            throw StrictnessUpdateError.network("Malformed response")
        }
        return IntentionStrictnessUnlockRequestResult(requestId: rid, sentTo: to)
    }

    /// Verify the 6-digit code the partner emailed; on success the server flips strictness AND
    /// returns the updated Intention.
    /// NOT YET IMPLEMENTED ON BACKEND — see comment above.
    /// KEPT INTENTIONALLY (audit 2026-06-10): backend endpoint pending deployment.
    /// Do not delete as dead code.
    func verifyIntentionStrictnessUnlock(
        requestId: String,
        code: String
    ) async throws -> Intention {
        guard let url = URL(string: "\(baseURL)/intention_strictness_unlock_requests/\(requestId)/verify") else {
            throw StrictnessUpdateError.network("Bad URL")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["code": code])
        let (data, response) = try await URLSession.shared.data(for: req)
        let httpCode = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard httpCode == 200 else { throw StrictnessUpdateError.network("HTTP \(httpCode) — partner-unlock endpoint not deployed yet") }
        return try intentionsJSONDecoder().decode(Intention.self, from: data)
    }

    // MARK: - Time Blocks (Spec 2)

    struct TimeBlockDTO: Codable, Equatable {
        let block_id: String
        let title: String
        let block_type: String  // "deep_work" | "focus_hours" (legacy carryover)
        let intention_id: String?
        let intensity: String  // "deep_work" | "focus_hours"
        let start_hour: Int
        let start_minute: Int
        let end_hour: Int
        let end_minute: Int
        let active_days: [Int]   // ISO 1=Mon..7=Sun
        /// One-off date "yyyy-MM-dd". `nil`/absent → recurring (honor active_days);
        /// set → one-off, active ONLY on that calendar date.
        let date: String?
        let enabled: Bool
        let updated_at: String?
    }

    struct TimeBlocksResponse: Codable {
        let blocks: [TimeBlockDTO]
    }

    /// GET /time_blocks — returns nil on network failure, [] when truly empty.
    func getTimeBlocks() async -> [TimeBlockDTO]? {
        guard let url = URL(string: "\(baseURL)/time_blocks") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return nil
            }
            return try JSONDecoder().decode(TimeBlocksResponse.self, from: data).blocks
        } catch {
            return nil
        }
    }

    /// PUT /time_blocks — atomic diff-upsert. Returns the new blocks list on success.
    ///
    /// The backend refuses an EMPTY payload (clears the whole account) unless the
    /// body carries `confirm_empty: true`. An empty push without that flag is a
    /// no-op that returns the existing set — so the client must pass
    /// `confirmEmpty: true` ONLY on a real user clear, never on a routine sync.
    @discardableResult
    func putTimeBlocks(_ blocks: [TimeBlockDTO], confirmEmpty: Bool = false) async -> [TimeBlockDTO]? {
        guard let url = URL(string: "\(baseURL)/time_blocks") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        do {
            let encoder = JSONEncoder()
            let blocksData = try encoder.encode(blocks)
            guard let blocksArray = try JSONSerialization.jsonObject(with: blocksData) as? [[String: Any]] else {
                return nil
            }
            var payload: [String: Any] = ["blocks": blocksArray]
            if confirmEmpty { payload["confirm_empty"] = true }
            req.httpBody = try JSONSerialization.data(withJSONObject: payload)
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return nil
            }
            return try JSONDecoder().decode(TimeBlocksResponse.self, from: data).blocks
        } catch {
            return nil
        }
    }

    // MARK: - Entitlements (Slice 1)

    /// Wire-format entitlement (no cachedAt; we stamp client-side after decode).
    private struct BackendEntitlement: Codable {
        let tier: Entitlement.Tier
        let plan: Entitlement.Plan?
        let trialEndsAt: Date?
        let currentPeriodEndsAt: Date?
        let shipPuck: Bool

        enum CodingKeys: String, CodingKey {
            case tier
            case plan
            case trialEndsAt = "trial_ends_at"
            case currentPeriodEndsAt = "current_period_ends_at"
            case shipPuck = "ship_puck"
        }
    }

    /// Fetches the current user's subscription entitlement state.
    ///
    /// Auth: prefers X-Device-ID (matches /focus/active polling pattern).
    /// Falls back to Bearer JWT if a token is cached.
    ///
    /// - Returns: Entitlement on success; nil on network failure / 401 / parse error.
    func getEntitlements() async -> Entitlement? {
        guard let url = URL(string: "\(baseURL)/me/entitlements") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        if let token = await loadJWT() {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return nil
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let wire = try decoder.decode(BackendEntitlement.self, from: data)
            return Entitlement(
                tier: wire.tier,
                plan: wire.plan,
                trialEndsAt: wire.trialEndsAt,
                currentPeriodEndsAt: wire.currentPeriodEndsAt,
                shipPuck: wire.shipPuck,
                cachedAt: Date()
            )
        } catch {
            print("getEntitlements error: \(error)")
            return nil
        }
    }

    // MARK: - Distraction Budget (Slice 3 of 2026-05-05 redesign)

    struct DistractionBudgetState: Codable, Equatable {
        let day: String
        let baselineMinutes: Int
        let earnedMinutes: Double
        let consumedMinutes: Double
        let availableMinutes: Double
        let isLocked: Bool

        enum CodingKeys: String, CodingKey {
            case day
            case baselineMinutes = "baseline_minutes"
            case earnedMinutes = "earned_minutes"
            case consumedMinutes = "consumed_minutes"
            case availableMinutes = "available_minutes"
            case isLocked = "is_locked"
        }

        var isEmpty: Bool { availableMinutes <= 0 }
    }

    func getBudgetState() async -> BackendClient.DistractionBudgetState? {
        guard let url = URL(string: "\(baseURL)/budget_state") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        if let token = await loadJWT() {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            return try JSONDecoder().decode(BackendClient.DistractionBudgetState.self, from: data)
        } catch {
            print("getBudgetState error: \(error)")
            return nil
        }
    }

    func postBudgetConsume(minutes: Double) async -> BackendClient.DistractionBudgetState? {
        return await postBudgetMutation(path: "/budget_state/consume", minutes: minutes)
    }

    func postBudgetEarn(minutes: Double) async -> BackendClient.DistractionBudgetState? {
        return await postBudgetMutation(path: "/budget_state/earn", minutes: minutes)
    }

    private func postBudgetMutation(path: String, minutes: Double) async -> BackendClient.DistractionBudgetState? {
        guard let url = URL(string: "\(baseURL)\(path)") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        if let token = await loadJWT() {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let body: [String: Any] = ["minutes": minutes]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            return try JSONDecoder().decode(BackendClient.DistractionBudgetState.self, from: data)
        } catch {
            print("postBudget\(path) error: \(error)")
            return nil
        }
    }

    func putBudgetConfig(baselineMinutes: Int, isLocked: Bool, partnerCode: String? = nil) async -> Bool {
        guard let url = URL(string: "\(baseURL)/budget_config") else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        if let token = await loadJWT() {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        var body: [String: Any] = [
            "baseline_minutes": baselineMinutes,
            "is_locked": isLocked,
        ]
        if let code = partnerCode {
            body["partner_code"] = code
        }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (_, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse else { return false }
            return http.statusCode == 200
        } catch {
            print("putBudgetConfig error: \(error)")
            return false
        }
    }

    // MARK: - App Taxonomy (Slice 5 of 2026-05-05 redesign)
    // Distractions list + Always-Blocked list + per-Focus-Mode rules.
    // See migration 024_app_taxonomy.sql.

    /// Returns list of app identifiers user has marked as Distractions.
    func getDistractions() async -> [String] {
        return await getAppList(path: "/distractions")
    }

    /// Returns list of app identifiers user has marked as Always-Blocked.
    func getAlwaysBlocked() async -> [String] {
        return await getAppList(path: "/always_blocked")
    }

    /// R6 RulesMigration variant: returns nil on network/HTTP failure so the
    /// migration can tell "table is empty" from "server unreachable" (it must
    /// NOT stamp its receipt after silently dropping backend rows).
    func getAppListForMigration(path: String) async -> [String]? {
        guard let url = URL(string: "\(baseURL)\(path)") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        if let token = await loadJWT() {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            struct Response: Codable { let apps: [Entry]
                struct Entry: Codable { let app_identifier: String }
            }
            let decoded = try JSONDecoder().decode(Response.self, from: data)
            return decoded.apps.map { $0.app_identifier }
        } catch {
            print("getAppListForMigration \(path) error: \(error)")
            return nil
        }
    }

    private func getAppList(path: String) async -> [String] {
        guard let url = URL(string: "\(baseURL)\(path)") else { return [] }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        if let token = await loadJWT() {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return [] }
            struct Response: Codable { let apps: [Entry]
                struct Entry: Codable { let app_identifier: String }
            }
            let decoded = try JSONDecoder().decode(Response.self, from: data)
            return decoded.apps.map { $0.app_identifier }
        } catch {
            print("getAppList \(path) error: \(error)")
            return []
        }
    }

    @discardableResult func addDistraction(appIdentifier: String) async -> Bool {
        return await addToAppList(path: "/distractions", appIdentifier: appIdentifier)
    }

    @discardableResult func addAlwaysBlocked(appIdentifier: String) async -> Bool {
        return await addToAppList(path: "/always_blocked", appIdentifier: appIdentifier)
    }

    @discardableResult func removeDistraction(appIdentifier: String) async -> Bool {
        return await removeFromAppList(path: "/distractions", appIdentifier: appIdentifier)
    }

    @discardableResult func removeAlwaysBlocked(appIdentifier: String) async -> Bool {
        return await removeFromAppList(path: "/always_blocked", appIdentifier: appIdentifier)
    }

    private func addToAppList(path: String, appIdentifier: String) async -> Bool {
        guard let url = URL(string: "\(baseURL)\(path)") else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        if let token = await loadJWT() {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let body: [String: Any] = ["app_identifier": appIdentifier]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (_, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse else { return false }
            return http.statusCode == 200
        } catch {
            print("addToAppList \(path) error: \(error)")
            return false
        }
    }

    private func removeFromAppList(path: String, appIdentifier: String) async -> Bool {
        let encoded = appIdentifier.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? appIdentifier
        guard let url = URL(string: "\(baseURL)\(path)/\(encoded)") else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "DELETE"
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-ID")
        if let token = await loadJWT() {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        do {
            let (_, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse else { return false }
            return http.statusCode == 204
        } catch {
            print("removeFromAppList \(path) error: \(error)")
            return false
        }
    }
}

// MARK: - TLS Certificate Pinning

final class CertPinningDelegate: NSObject, URLSessionDelegate {
    let pinned: [String]

    init(pinned: [String]) { self.pinned = pinned }

    func urlSession(_ session: URLSession,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        // Let system evaluate trust first (chain + expiry).
        var error: CFError?
        guard SecTrustEvaluateWithError(trust, &error) else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        // Then check the leaf cert SHA-256 against our pinned list.
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        let data = SecCertificateCopyData(leaf) as Data
        let fingerprint = data.sha256HexColons.uppercased()
        if pinned.map({ $0.uppercased() }).contains(fingerprint) {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}

private extension Data {
    var sha256HexColons: String {
        var hash = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        self.withUnsafeBytes { buf in
            _ = CC_SHA256(buf.baseAddress, CC_LONG(self.count), &hash)
        }
        return hash.map { String(format: "%02X", $0) }.joined(separator: ":")
    }
}

/// Backend timestamps arrive as fractional ISO8601 ("2026-06-11T23:51:21.195335+00:00").
/// Foundation's `.iso8601` strategy rejects fractional seconds, so decoders that touch
/// backend JSON must use this strategy instead. Generalized 2026-06-11 from
/// GoalSessionHistoryCache.parseISO after fresh-account intention sync was found
/// silently failing (decode error → getIntentions returned nil → app ran off stale cache).
enum ISO8601Tolerant {
    static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    static let plain = ISO8601DateFormatter()

    static func parse(_ s: String) -> Date? {
        if let d = fractional.date(from: s) ?? plain.date(from: s) { return d }
        // Defensive: strip a fraction of any length and retry (formatter quirks).
        if let r = s.range(of: #"\.\d+"#, options: .regularExpression) {
            var t = s
            t.removeSubrange(r)
            return plain.date(from: t)
        }
        return nil
    }

    static let decodingStrategy: JSONDecoder.DateDecodingStrategy = .custom { dec in
        let c = try dec.singleValueContainer()
        let s = try c.decode(String.self)
        guard let d = parse(s) else {
            throw DecodingError.dataCorruptedError(
                in: c, debugDescription: "Unparseable ISO8601 date: \(s)")
        }
        return d
    }
}

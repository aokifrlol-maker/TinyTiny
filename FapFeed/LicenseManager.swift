import Foundation
import SwiftUI
import UIKit
import Security
import CryptoKit
import WebKit

struct AlgoV3RemoteConfig: Codable, Equatable, Sendable {
    var enabled: Bool = true
    var explorationRate: Double = 0.12
    var sessionWeight: Double = 0.35
    var moodShiftWeight: Double = 0.60
    var creatorSpacing: Int = 8
    var maxSameSourceRun: Int = 4

    init(
        enabled: Bool = true,
        explorationRate: Double = 0.12,
        sessionWeight: Double = 0.35,
        moodShiftWeight: Double = 0.60,
        creatorSpacing: Int = 8,
        maxSameSourceRun: Int = 4
    ) {
        self.enabled = enabled
        self.explorationRate = explorationRate
        self.sessionWeight = sessionWeight
        self.moodShiftWeight = moodShiftWeight
        self.creatorSpacing = creatorSpacing
        self.maxSameSourceRun = maxSameSourceRun
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
        explorationRate = (try? c.decodeIfPresent(Double.self, forKey: .explorationRate)) ?? 0.12
        sessionWeight = (try? c.decodeIfPresent(Double.self, forKey: .sessionWeight)) ?? 0.35
        moodShiftWeight = (try? c.decodeIfPresent(Double.self, forKey: .moodShiftWeight)) ?? 0.60
        creatorSpacing = (try? c.decodeIfPresent(Int.self, forKey: .creatorSpacing)) ?? 8
        maxSameSourceRun = (try? c.decodeIfPresent(Int.self, forKey: .maxSameSourceRun)) ?? 4
    }
}

struct RemoteAppConfig: Codable, Equatable {
    var announcement: String?
    var announcementId: String?
    var minVersion: String?
    var maintenance: String?
    var algoConfig: AlgoV3RemoteConfig?
}

enum DeviceTelemetry {
    static var modelIdentifier: String {
        var sysinfo = utsname()
        uname(&sysinfo)
        return withUnsafePointer(to: &sysinfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) {
                String(cString: $0)
            }
        }
    }

    static var friendlyModel: String {
        let id = modelIdentifier
        let map: [String: String] = [
            "iPhone12,1": "iPhone 11", "iPhone12,3": "iPhone 11 Pro", "iPhone12,5": "iPhone 11 Pro Max",
            "iPhone12,8": "iPhone SE (2nd)",
            "iPhone13,1": "iPhone 12 mini", "iPhone13,2": "iPhone 12", "iPhone13,3": "iPhone 12 Pro", "iPhone13,4": "iPhone 12 Pro Max",
            "iPhone14,2": "iPhone 13 Pro", "iPhone14,3": "iPhone 13 Pro Max", "iPhone14,4": "iPhone 13 mini", "iPhone14,5": "iPhone 13",
            "iPhone14,6": "iPhone SE (3rd)", "iPhone14,7": "iPhone 14", "iPhone14,8": "iPhone 14 Plus",
            "iPhone15,2": "iPhone 14 Pro", "iPhone15,3": "iPhone 14 Pro Max",
            "iPhone15,4": "iPhone 15", "iPhone15,5": "iPhone 15 Plus",
            "iPhone16,1": "iPhone 15 Pro", "iPhone16,2": "iPhone 15 Pro Max",
            "iPhone17,1": "iPhone 16 Pro", "iPhone17,2": "iPhone 16 Pro Max",
            "iPhone17,3": "iPhone 16", "iPhone17,4": "iPhone 16 Plus", "iPhone17,5": "iPhone 16e",
            "x86_64": "Simulator", "arm64": "Simulator"
        ]
        return map[id] ?? id
    }

    @MainActor
    static var payload: [String: String] {
        [
            "model": friendlyModel,
            "modelId": modelIdentifier,
            "ios": UIDevice.current.systemVersion,
            "platform": "ios",
            "app": (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0"
        ]
    }
}

// MARK: - Persistent License + Encrypted Profile Backup Manager

struct LicenseStatus: Codable, Equatable {
    var licenseKey: String = ""
    var isAdmin: Bool = false
    var expiresAt: TimeInterval? = nil // nil = lifetime when valid == true
    var isLifetime: Bool = false
    var durationLabel: String = ""
    var isActivated: Bool = false
    var isExpiredOrRevoked: Bool = false
    var lastVerifiedAt: TimeInterval = 0
    var serverTimeOffset: TimeInterval = 0

    init(
        licenseKey: String = "",
        isAdmin: Bool = false,
        expiresAt: TimeInterval? = nil,
        isLifetime: Bool = false,
        durationLabel: String = "",
        isActivated: Bool = false,
        isExpiredOrRevoked: Bool = false,
        lastVerifiedAt: TimeInterval = 0,
        serverTimeOffset: TimeInterval = 0
    ) {
        self.licenseKey = licenseKey
        self.isAdmin = isAdmin
        self.expiresAt = expiresAt
        self.isLifetime = isLifetime
        self.durationLabel = durationLabel
        self.isActivated = isActivated
        self.isExpiredOrRevoked = isExpiredOrRevoked
        self.lastVerifiedAt = lastVerifiedAt
        self.serverTimeOffset = serverTimeOffset
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        licenseKey = try c.decodeIfPresent(String.self, forKey: .licenseKey) ?? ""
        isAdmin = try c.decodeIfPresent(Bool.self, forKey: .isAdmin) ?? false
        expiresAt = try c.decodeIfPresent(TimeInterval.self, forKey: .expiresAt)
        isLifetime = try c.decodeIfPresent(Bool.self, forKey: .isLifetime) ?? false
        durationLabel = try c.decodeIfPresent(String.self, forKey: .durationLabel) ?? ""
        isActivated = try c.decodeIfPresent(Bool.self, forKey: .isActivated) ?? false
        isExpiredOrRevoked = try c.decodeIfPresent(Bool.self, forKey: .isExpiredOrRevoked) ?? false
        lastVerifiedAt = try c.decodeIfPresent(TimeInterval.self, forKey: .lastVerifiedAt) ?? 0
        serverTimeOffset = try c.decodeIfPresent(TimeInterval.self, forKey: .serverTimeOffset) ?? 0
    }
}

struct EncryptedProfileBackup: Codable {
    var userData: UserData
    var tasteV2: TasteV2Data
    var seedrMasterKey: String
    var updatedAt: TimeInterval
}

@MainActor
final class LicenseManager: ObservableObject {
    static let shared = LicenseManager()

    private static let statusKeychainAccount = "tinytiny.license.status.v1"
    private static let deviceIdKeychainAccount = "tinytiny.device.id.v1"
    private static let serverURLDefaultsKey = "tinytiny.license.server.url"
    private static let algoConfigDefaultsKey = "tinytiny.algo_v3.remote_config.v1"

    /// Default backend Cloudflare Worker URL (can be updated cleanly after `wrangler deploy` or customized in-app).
    nonisolated static let defaultServerURL = "https://tinytiny-license.aokifrlol.workers.dev"

    @Published var status: LicenseStatus {
        didSet { saveKeychainCodable(status, account: Self.statusKeychainAccount) }
    }
    @Published var isChecking: Bool = false
    @Published var errorMessage: String?
    @Published var remoteConfig: RemoteAppConfig?
    @Published var algoConfig: AlgoV3RemoteConfig = {
        if let raw = UserDefaults.standard.data(forKey: "tinytiny.algo_v3.remote_config.v1"),
           let decoded = try? JSONDecoder().decode(AlgoV3RemoteConfig.self, from: raw) {
            return decoded
        }
        return AlgoV3RemoteConfig()
    }()
    @Published var remoteSettingFlags: [String: Bool] = [:]
    @Published var latestAppVersion: String? = nil
    @Published var dismissedAnnouncementId: String = UserDefaults.standard.string(forKey: "tinytiny.dismissed.announcement") ?? ""

    private var lastErrorReportAt: [String: Date] = [:]
    private var lastSyncError: String? = nil
    private var isSyncingBackup: Bool = false
    private var cloudSyncTask: Task<Void, Never>? = nil
    private var liveSyncTask: Task<Void, Never>? = nil
    private var verifyTask: Task<Void, Never>? = nil
    private var activationEpoch: UInt64 = 0
    private var lastRemoteBackupVersion: String? {
        get { UserDefaults.standard.string(forKey: "tinytiny.backup.version." + deviceId) }
        set { UserDefaults.standard.set(newValue, forKey: "tinytiny.backup.version." + deviceId) }
    }

    /// L1: Canonicalizes any pasted license key blob (strips invisible/control Unicode chars,
    /// normalizes Unicode dashes to ASCII `-`, extracts `TT-XXXX-XXXX-XXXX`, or reformats `TTXXXXXXXXXXXX`).
    static func canonicalizeLicenseKey(_ raw: String) -> String {
        let invisibleScalars: Set<UInt32> = [
            0x200B, 0x200C, 0x200D, 0x200E, 0x200F,
            0x202A, 0x202B, 0x202C, 0x202D, 0x202E,
            0x2060, 0xFEFF, 0x00AD, 0x00A0
        ]
        let dashScalars: Set<UInt32> = [
            0x2010, 0x2011, 0x2012, 0x2013, 0x2014, 0x2015,
            0x2212, 0xFE58, 0xFE63, 0xFF0D
        ]

        var normalizedScalars = String.UnicodeScalarView()
        normalizedScalars.reserveCapacity(raw.unicodeScalars.count)
        for scalar in raw.unicodeScalars {
            let v = scalar.value
            if invisibleScalars.contains(v) { continue }
            if scalar.properties.generalCategory == .format || scalar.properties.generalCategory == .control {
                if v == 0x0A || v == 0x0D || v == 0x09 {
                    normalizedScalars.append(UnicodeScalar(0x20)!)
                }
                continue
            }
            if dashScalars.contains(v) {
                normalizedScalars.append(UnicodeScalar(0x2D)!)
            } else {
                normalizedScalars.append(scalar)
            }
        }

        let posix = Locale(identifier: "en_US_POSIX")
        let upper = String(normalizedScalars).uppercased(with: posix)

        // 1. Extract canonical TT-XXXX-XXXX-XXXX from any pasted blob
        if let regex = try? NSRegularExpression(pattern: "TT-[A-Z0-9]{4}-[A-Z0-9]{4}-[A-Z0-9]{4}"),
           let match = regex.firstMatch(in: upper, range: NSRange(upper.startIndex..., in: upper)),
           let range = Range(match.range, in: upper) {
            return String(upper[range])
        }

        // 2. Match spaced/dashed variants like "TT XXXX XXXX XXXX" or "TTXXXXXXXXXXXX"
        let compactAlnum = String(upper.unicodeScalars.filter {
            ($0.value >= 0x30 && $0.value <= 0x39) || ($0.value >= 0x41 && $0.value <= 0x5A)
        })
        if let regex = try? NSRegularExpression(pattern: "TT[A-Z0-9]{12}"),
           let match = regex.firstMatch(in: compactAlnum, range: NSRange(compactAlnum.startIndex..., in: compactAlnum)),
           let range = Range(match.range, in: compactAlnum) {
            let s = String(compactAlnum[range])
            let i2 = s.index(s.startIndex, offsetBy: 2)
            let i6 = s.index(s.startIndex, offsetBy: 6)
            let i10 = s.index(s.startIndex, offsetBy: 10)
            return "TT-\(s[i2..<i6])-\(s[i6..<i10])-\(s[i10...])"
        }

        // 3. Fallback: trim whitespace & remove spaces
        return upper
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
    }

    private static func parseServerTimeOffset(from json: [String: Any]) -> TimeInterval? {
        guard let raw = (json["serverTime"] as? TimeInterval)
                ?? (json["serverTime"] as? Int).map(TimeInterval.init)
                ?? (json["server_time"] as? TimeInterval) else {
            return nil
        }
        let serverSec = raw > 1_000_000_000_000 ? raw / 1000.0 : raw
        guard serverSec > 1_600_000_000 else { return nil }
        return serverSec - Date().timeIntervalSince1970
    }

    func scheduleCloudSync() {
        guard isValidAccess, !status.licenseKey.isEmpty else { return }
        cloudSyncTask?.cancel()
        cloudSyncTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            guard !Task.isCancelled, let self else { return }
            _ = await self.syncBidirectionalBackup()
        }
    }

    func startLiveAutoSync() {
        guard isValidAccess, !status.licenseKey.isEmpty else { return }
        liveSyncTask?.cancel()
        liveSyncTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.checkAndPullIfRemoteChanged()
                try? await Task.sleep(nanoseconds: 18_000_000_000)
            }
        }
    }

    func stopLiveAutoSync() {
        liveSyncTask?.cancel()
        liveSyncTask = nil
    }

    func checkAndPullIfRemoteChanged() async {
        guard isValidAccess, !status.licenseKey.isEmpty, !isSyncingBackup,
              let url = URL(string: "\(normalizedBaseURL)/v1/backup/version") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: [
            "key": status.licenseKey,
            "deviceId": deviceId
        ])
        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let remoteVer = json["version"] as? String,
              !remoteVer.isEmpty else {
            return
        }
        guard !isSyncingBackup else { return }
        if remoteVer != lastRemoteBackupVersion {
            isSyncingBackup = true
            defer { isSyncingBackup = false }
            if await restoreEncryptedBackupIfPresent() {
                lastRemoteBackupVersion = remoteVer
            }
        }
    }

    var activeAnnouncement: (id: String, text: String)? {
        guard let text = remoteConfig?.announcement?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        let id = remoteConfig?.announcementId ?? text
        guard id != dismissedAnnouncementId else { return nil }
        return (id, text)
    }

    var currentAppVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "2.0.0"
    }

    var isUpdateAvailable: Bool {
        guard let latest = latestAppVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
              !latest.isEmpty else { return false }
        return Self.compareVersions(currentAppVersion, latest) < 0
    }

    func checkLatestAppVersion() async {
        guard let url = URL(string: "\(normalizedBaseURL)/v1/app/latest") else { return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 4
        req.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let latest = (json["latestVersion"] as? String) ?? (json["version"] as? String),
              !latest.isEmpty else {
            return
        }
        self.latestAppVersion = latest
    }

    var isUpdateRequired: Bool {
        guard let minVer = remoteConfig?.minVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
              !minVer.isEmpty else { return false }
        let current = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0"
        return Self.compareVersions(current, minVer) < 0
    }

    func dismissAnnouncement(_ id: String) {
        dismissedAnnouncementId = id
        UserDefaults.standard.set(id, forKey: "tinytiny.dismissed.announcement")
    }

    private static func compareVersions(_ a: String, _ b: String) -> Int {
        let pa = a.split(separator: ".").compactMap { Int($0) }
        let pb = b.split(separator: ".").compactMap { Int($0) }
        let n = max(pa.count, pb.count)
        for i in 0..<n {
            let va = i < pa.count ? pa[i] : 0
            let vb = i < pb.count ? pb[i] : 0
            if va != vb { return va < vb ? -1 : 1 }
        }
        return 0
    }

    private func applyAlgoConfig(from dict: [String: Any]) {
        guard let rawAlgo = dict["algoConfig"] as? [String: Any],
              let data = try? JSONSerialization.data(withJSONObject: rawAlgo),
              let parsed = try? JSONDecoder().decode(AlgoV3RemoteConfig.self, from: data) else {
            return
        }
        algoConfig = parsed
        if let encoded = try? JSONEncoder().encode(parsed) {
            UserDefaults.standard.set(encoded, forKey: Self.algoConfigDefaultsKey)
        }
        Task {
            await AlgoV3Engine.shared.updateRemoteConfig(parsed)
        }
    }

    private func applyRemoteConfig(from json: [String: Any]) {
        if let flags = parseSettingFlags(from: json) {
            remoteSettingFlags = flags
        }
        applyAlgoConfig(from: json)
        guard let cfgDict = json["config"] as? [String: Any] else { return }
        if let flags = parseSettingFlags(from: cfgDict) {
            remoteSettingFlags = flags
        }
        applyAlgoConfig(from: cfgDict)
        guard let data = try? JSONSerialization.data(withJSONObject: cfgDict),
              let cfg = try? JSONDecoder().decode(RemoteAppConfig.self, from: data) else {
            return
        }
        remoteConfig = cfg
        if let nestedAlgo = cfg.algoConfig {
            algoConfig = nestedAlgo
            if let encoded = try? JSONEncoder().encode(nestedAlgo) {
                UserDefaults.standard.set(encoded, forKey: Self.algoConfigDefaultsKey)
            }
            Task {
                await AlgoV3Engine.shared.updateRemoteConfig(nestedAlgo)
            }
        }
    }

    private func parseSettingFlags(from dict: [String: Any]) -> [String: Bool]? {
        guard let rawFlags = dict["settingFlags"] as? [String: Any] else { return nil }
        var parsed: [String: Bool] = [:]
        for (key, value) in rawFlags {
            if let b = value as? Bool {
                parsed[key] = b
            } else if let n = value as? NSNumber {
                parsed[key] = n.boolValue
            }
        }
        return parsed
    }

    func fetchRemoteConfig() async {
        guard let url = URL(string: "\(Self.defaultServerURL)/v1/app/config") else { return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        req.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }
        if let flags = parseSettingFlags(from: json) {
            remoteSettingFlags = flags
        }
        applyRemoteConfig(from: json)
    }

    func reportError(source: String, detail: String) {
        let now = Date()
        if let prev = lastErrorReportAt[source], now.timeIntervalSince(prev) < 300 { return }
        lastErrorReportAt[source] = now
        guard let url = URL(string: "\(normalizedBaseURL)/v1/report-error") else { return }
        let devInfo = DeviceTelemetry.payload
        let key = status.licenseKey
        let devId = deviceId
        Task.detached(priority: .utility) { [session] in
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: [
                "key": key,
                "deviceId": devId,
                "deviceInfo": devInfo,
                "source": String(source.prefix(40)),
                "detail": String(detail.prefix(240))
            ])
            _ = try? await session.data(for: req)
        }
    }

    let deviceId: String

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 12
        return URLSession(configuration: cfg)
    }()

    private init() {
        if let loaded: LicenseStatus = Self.loadKeychainCodable(account: Self.statusKeychainAccount) {
            self.status = loaded
        } else {
            self.status = LicenseStatus()
        }

        if let existingId = Self.readRawKeychain(account: Self.deviceIdKeychainAccount), !existingId.isEmpty {
            self.deviceId = existingId
        } else {
            let fresh = UUID().uuidString
            Self.saveRawKeychain(fresh, account: Self.deviceIdKeychainAccount)
            self.deviceId = fresh
        }
    }

    var normalizedBaseURL: String {
        Self.defaultServerURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    var isValidAccess: Bool {
        guard status.isActivated, !status.isExpiredOrRevoked else { return false }
        if status.isLifetime { return true }
        guard let exp = status.expiresAt else { return false }
        let now = Date().timeIntervalSince1970 + status.serverTimeOffset
        // Detect blatant clock rollback (> 24h behind lastVerifiedAt)
        if status.lastVerifiedAt > 0 && now + 86_400 < status.lastVerifiedAt {
            return false
        }
        return now < exp
    }

    var isAdmin: Bool {
        isValidAccess && status.isAdmin
    }

    var expirySummary: String {
        guard status.isActivated else { return "Not activated" }
        if status.isExpiredOrRevoked { return "Expired / Revoked" }
        if status.isLifetime || status.expiresAt == nil { return "Lifetime License" }
        let now = Date().timeIntervalSince1970 + status.serverTimeOffset
        let rem = max(0, Int((status.expiresAt ?? 0) - now))
        let days = rem / 86400
        let hours = (rem % 86400) / 3600
        if days > 0 { return "\(days)d \(hours)h remaining" }
        let mins = max(1, (rem % 3600) / 60)
        return "\(hours)h \(mins)m remaining"
    }

    // MARK: - Activation & Verification

    func clearLicense() {
        verifyTask?.cancel()
        verifyTask = nil
        activationEpoch &+= 1
        lastRemoteBackupVersion = nil
        status = LicenseStatus()
        errorMessage = nil
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: Self.statusKeychainAccount
        ]
        SecItemDelete(q as CFDictionary)
    }

    func activate(rawKey: String) async -> Bool {
        // L2: Cancel any in-flight silent verify so it can never clobber a freshly activated key
        verifyTask?.cancel()
        verifyTask = nil
        activationEpoch &+= 1

        let cleanKey = Self.canonicalizeLicenseKey(rawKey)
        guard cleanKey.count >= 6 else {
            errorMessage = "Enter a valid License Key."
            return false
        }

        isChecking = true
        errorMessage = nil
        defer { isChecking = false }

        // Call License Server (`/v1/activate`)
        guard let url = URL(string: "\(normalizedBaseURL)/v1/activate") else {
            errorMessage = "Invalid License Server URL."
            return false
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "key": cleanKey,
            "deviceId": deviceId,
            "deviceInfo": DeviceTelemetry.payload
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        // L5: 1 automatic retry (600ms backoff) on transient network error
        var responsePair: (Data, URLResponse)? = nil
        var lastErr: Error? = nil
        for attempt in 0..<2 {
            do {
                responsePair = try await session.data(for: req)
                lastErr = nil
                break
            } catch {
                lastErr = error
                if attempt == 0 {
                    try? await Task.sleep(nanoseconds: 600_000_000)
                }
            }
        }

        guard let (data, resp) = responsePair else {
            errorMessage = "Connection failed: \(lastErr?.localizedDescription ?? "Network error")"
            return false
        }

        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            errorMessage = "Server error (HTTP \(code)). Check Worker URL."
            return false
        }

        if (json["valid"] as? Bool) == true {
            applyRemoteConfig(from: json)
            var next = LicenseStatus()
            if let srvKey = json["key"] as? String, !srvKey.isEmpty {
                next.licenseKey = Self.canonicalizeLicenseKey(srvKey)
            } else {
                next.licenseKey = cleanKey
            }
            next.isAdmin = (json["admin"] as? Bool) ?? false
            next.isActivated = true
            next.isExpiredOrRevoked = false
            next.isLifetime = (json["lifetime"] as? Bool) ?? (json["expiresAt"] == nil)
            next.expiresAt = json["expiresAt"] as? TimeInterval
            next.durationLabel = (json["durationLabel"] as? String) ?? ""
            next.serverTimeOffset = Self.parseServerTimeOffset(from: json) ?? 0
            next.lastVerifiedAt = Date().timeIntervalSince1970 + next.serverTimeOffset
            status = next

            // L5: Unlock UI immediately; run encrypted backup restore + live auto-sync asynchronously
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = await self.restoreEncryptedBackupIfPresent()
                self.startLiveAutoSync()
            }
            return true
        } else {
            errorMessage = (json["error"] as? String) ?? "Invalid, expired, or device-locked key."
            return false
        }
    }

    /// Silent check on cold launch / foreground; only flags expired/revoked when server definitively rejects.
    func verifySilently() async {
        Task { @MainActor [weak self] in
            await self?.fetchRemoteConfig()
        }
        guard status.isActivated, !status.licenseKey.isEmpty, !isChecking,
              let url = URL(string: "\(normalizedBaseURL)/v1/verify") else { return }

        let capturedKey = status.licenseKey
        let capturedEpoch = activationEpoch

        if let running = verifyTask { await running.value; return }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.cachePolicy = .reloadIgnoringLocalCacheData
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: [
                "key": capturedKey,
                "deviceId": self.deviceId,
                "deviceInfo": DeviceTelemetry.payload
            ])

            guard let (data, resp) = try? await self.session.data(for: req),
                  !Task.isCancelled,
                  let code = (resp as? HTTPURLResponse)?.statusCode,
                  (code == 200 || code == 401 || code == 403),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return
            }

            // L2: Abort updating status if key changed, epoch advanced, or activate() is running
            guard !Task.isCancelled,
                  self.activationEpoch == capturedEpoch,
                  self.status.licenseKey == capturedKey,
                  !self.isChecking else {
                return
            }

            self.applyRemoteConfig(from: json)
            var next = self.status
            if let offset = Self.parseServerTimeOffset(from: json) {
                next.serverTimeOffset = offset
            }
            next.lastVerifiedAt = Date().timeIntervalSince1970 + next.serverTimeOffset
            if let valid = json["valid"] as? Bool {
                next.isExpiredOrRevoked = !valid
                if valid {
                    next.isAdmin = (json["admin"] as? Bool) ?? next.isAdmin
                    next.isLifetime = (json["lifetime"] as? Bool) ?? (json["expiresAt"] == nil)
                    next.expiresAt = json["expiresAt"] as? TimeInterval
                    if let lbl = json["durationLabel"] as? String, !lbl.isEmpty {
                        next.durationLabel = lbl
                    }
                }
            }
            self.status = next
        }
        verifyTask = task
        await task.value
        if capturedEpoch == activationEpoch { verifyTask = nil }
    }

    /// L5: Manual "Check Status" with surfaced errors and auto-re-activate if device was unbound.
    func checkStatusManually() async -> Bool {
        let key = Self.canonicalizeLicenseKey(status.licenseKey)
        guard !key.isEmpty, let url = URL(string: "\(normalizedBaseURL)/v1/verify") else {
            errorMessage = "No license key saved."
            return false
        }

        verifyTask?.cancel()
        verifyTask = nil
        isChecking = true
        errorMessage = nil

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: [
            "key": key,
            "deviceId": deviceId,
            "deviceInfo": DeviceTelemetry.payload
        ])

        do {
            let (data, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                isChecking = false
                errorMessage = "Server error (HTTP \(code))."
                return false
            }

            applyRemoteConfig(from: json)
            if (json["valid"] as? Bool) == true {
                var next = status
                next.isActivated = true
                next.isExpiredOrRevoked = false
                next.isAdmin = (json["admin"] as? Bool) ?? next.isAdmin
                next.isLifetime = (json["lifetime"] as? Bool) ?? (json["expiresAt"] == nil)
                next.expiresAt = json["expiresAt"] as? TimeInterval
                if let lbl = json["durationLabel"] as? String, !lbl.isEmpty {
                    next.durationLabel = lbl
                }
                if let offset = Self.parseServerTimeOffset(from: json) {
                    next.serverTimeOffset = offset
                }
                next.lastVerifiedAt = Date().timeIntervalSince1970 + next.serverTimeOffset
                status = next
                isChecking = false
                startLiveAutoSync()
                return isValidAccess
            } else {
                let errMsg = (json["error"] as? String) ?? "License is expired or revoked."
                let lower = errMsg.lowercased()
                isChecking = false
                // If admin ran /unbind, auto-re-activate this device seamlessly
                if lower.contains("not activated") || lower.contains("unbound") || lower.contains("device") {
                    return await activate(rawKey: key)
                }
                var next = status
                next.isExpiredOrRevoked = true
                status = next
                errorMessage = errMsg
                return false
            }
        } catch {
            isChecking = false
            errorMessage = "Connection failed: \(error.localizedDescription)"
            return false
        }
    }

    func verifyPasscodeRecovery(rawKey: String) async -> Bool {
        let entered = Self.canonicalizeLicenseKey(rawKey)
        let active = Self.canonicalizeLicenseKey(status.licenseKey)
        guard !entered.isEmpty, !active.isEmpty, entered == active else { return false }
        await verifySilently()
        return isValidAccess
    }

    // MARK: - Zero-Knowledge Encrypted Profile Sync (Likes, Follows, Taste)

    private func backupKey(for licenseKey: String) -> SymmetricKey {
        let input = SymmetricKey(data: Data(licenseKey.uppercased().utf8))
        let salt = Data("tinytiny.backup.v2.salt".utf8)
        let info = Data("tinytiny.profile.backup".utf8)
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: input, salt: salt, info: info, outputByteCount: 32)
    }

    private func legacyBackupKey(for licenseKey: String) -> SymmetricKey {
        let digest = SHA256.hash(data: Data(("tinytiny.backup.v1." + licenseKey.uppercased()).utf8))
        return SymmetricKey(data: digest)
    }

    func syncEncryptedBackupNow() async {
        guard isValidAccess, !status.licenseKey.isEmpty,
              let url = URL(string: "\(normalizedBaseURL)/v1/backup") else { return }

        lastSyncError = nil
        let licKey = status.licenseKey
        let devId = deviceId
        let key = backupKey(for: licKey)
        let snapshot = EncryptedProfileBackup(
            userData: UserStore.shared.exportSnapshotForBackup(),
            tasteV2: SmartTasteEngine.shared.state,
            seedrMasterKey: CryptoBox.exportSeedrMasterKeyString(),
            updatedAt: Date().timeIntervalSince1970
        )
        let sessionRef = session
        let uploadResult: (err: String?, version: String?) = await Task.detached(priority: .utility) {
            guard let rawJson = try? JSONEncoder().encode(snapshot),
                  let sealed = try? CryptoBox.seal(rawJson, using: key) else {
                return ("Failed to encrypt backup", nil)
            }

            var req = URLRequest(url: url)
            req.httpMethod = "PUT"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: [
                "key": licKey,
                "deviceId": devId,
                "blob": sealed.base64EncodedString()
            ])
            do {
                let (respData, resp) = try await sessionRef.data(for: req)
                let parsed = try? JSONSerialization.jsonObject(with: respData) as? [String: Any]
                if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    let srvErr = parsed?["error"] as? String
                    if let srvErr, !srvErr.isEmpty {
                        return ("HTTP \(http.statusCode): \(srvErr)", nil)
                    }
                    return ("HTTP \(http.statusCode)", nil)
                }
                return (nil, parsed?["version"] as? String)
            } catch {
                return (error.localizedDescription, nil)
            }
        }.value
        lastSyncError = uploadResult.err
        if let v = uploadResult.version, !v.isEmpty {
            lastRemoteBackupVersion = v
        }
    }

    @discardableResult
    func restoreEncryptedBackupIfPresent() async -> Bool {
        guard !status.licenseKey.isEmpty,
              let url = URL(string: "\(normalizedBaseURL)/v1/backup/get") else {
            lastSyncError = "No active license key"
            return false
        }
        lastSyncError = nil

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: [
            "key": status.licenseKey,
            "deviceId": deviceId
        ])

        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse else {
            lastSyncError = "Network error"
            return false
        }
        if http.statusCode == 404 {
            // No cloud backup exists yet for this key — safe to upload local state
            return true
        }
        guard http.statusCode == 200 else {
            let srvErr = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            lastSyncError = srvErr ?? "Server returned HTTP \(http.statusCode)"
            return false
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let b64 = json["blob"] as? String else {
            lastSyncError = "Backup decode failed"
            return false
        }
        if let ver = json["version"] as? String, !ver.isEmpty {
            lastRemoteBackupVersion = ver
        }
        let kV2 = backupKey(for: status.licenseKey)
        let kV1 = legacyBackupKey(for: status.licenseKey)
        let backup: EncryptedProfileBackup? = await Task.detached(priority: .userInitiated) {
            guard let cipher = Data(base64Encoded: b64),
                  let plain = (try? CryptoBox.open(cipher, using: kV2))
                    ?? (try? CryptoBox.open(cipher, using: kV1)) else {
                return nil
            }
            return try? JSONDecoder().decode(EncryptedProfileBackup.self, from: plain)
        }.value
        guard let backup else {
            lastSyncError = "Backup decode failed"
            return false
        }

        // Merge non-destructively so existing local likes/follows/sessions aren't overwritten if newer
        let local = UserStore.shared.data
        let isTrulyEmpty = local.liked.isEmpty && local.downloaded.isEmpty
            && !local.xSession.isConnected && !local.redditSession.isConnected
            && !local.pixivSession.isConnected && !local.r34Credentials.isConnected
            && local.followedUsers.isEmpty && local.followedXUsers.isEmpty
            && local.followedSubreddits.isEmpty
            && local.followedOFCreators.isEmpty
            && local.removedLikedIDs.isEmpty && local.removedDownloadedIDs.isEmpty && local.removedFollows.isEmpty
        let remoteHasData = !backup.userData.liked.isEmpty || !backup.userData.downloaded.isEmpty
            || backup.userData.xSession.isConnected || backup.userData.redditSession.isConnected
            || backup.userData.pixivSession.isConnected || backup.userData.r34Credentials.isConnected
            || !backup.userData.followedUsers.isEmpty || !backup.userData.followedXUsers.isEmpty
            || !backup.userData.followedSubreddits.isEmpty
            || !backup.userData.followedOFCreators.isEmpty
        if isTrulyEmpty && remoteHasData {
            var deduped = backup.userData
            var seenLikes = Set<String>()
            deduped.liked = deduped.liked.filter { seenLikes.insert($0.id).inserted }
            var seenDl = Set<String>()
            deduped.downloaded = deduped.downloaded.filter { seenDl.insert($0.id).inserted }
            UserStore.shared.replaceAllData(deduped)
        } else {
            // Merge unlike/unfollow/delete-download tombstones so deletions propagate live without undoing newer local re-adds!
            let localAdded = UserStore.shared.localAddedTimestamps
            var mergedRemovedLikes = UserStore.shared.data.removedLikedIDs
            for (k, ts) in backup.userData.removedLikedIDs {
                if let addedAt = localAdded["like:\(k)"], addedAt > ts { continue }
                if ts > (mergedRemovedLikes[k] ?? 0) { mergedRemovedLikes[k] = ts }
            }
            UserStore.shared.data.removedLikedIDs = mergedRemovedLikes
            let remoteRemovedLikes = backup.userData.removedLikedIDs
            if !remoteRemovedLikes.isEmpty {
                UserStore.shared.data.liked.removeAll { item in
                    guard let remTs = remoteRemovedLikes[item.id] else { return false }
                    if let addedAt = localAdded["like:\(item.id)"], addedAt > remTs { return false }
                    return true
                }
            }

            var existingIds = Set(UserStore.shared.data.liked.map(\.id))
            var newRemoteLikes: [Gif] = []
            for item in backup.userData.liked where mergedRemovedLikes[item.id] == nil && existingIds.insert(item.id).inserted {
                newRemoteLikes.append(item)
            }
            if !newRemoteLikes.isEmpty {
                UserStore.shared.data.liked.insert(contentsOf: newRemoteLikes, at: 0)
            }

            var mergedRemovedDl = UserStore.shared.data.removedDownloadedIDs
            for (k, ts) in backup.userData.removedDownloadedIDs {
                if let addedAt = localAdded["dl:\(k)"], addedAt > ts { continue }
                if ts > (mergedRemovedDl[k] ?? 0) { mergedRemovedDl[k] = ts }
            }
            UserStore.shared.data.removedDownloadedIDs = mergedRemovedDl
            let remoteRemovedDl = backup.userData.removedDownloadedIDs
            if !remoteRemovedDl.isEmpty {
                UserStore.shared.data.downloaded.removeAll { item in
                    guard let remTs = remoteRemovedDl[item.id] else { return false }
                    if let addedAt = localAdded["dl:\(item.id)"], addedAt > remTs { return false }
                    return true
                }
            }

            var dlIds = Set(UserStore.shared.data.downloaded.map(\.id))
            var newRemoteDl: [Gif] = []
            for item in backup.userData.downloaded where mergedRemovedDl[item.id] == nil && dlIds.insert(item.id).inserted {
                newRemoteDl.append(item)
            }
            if !newRemoteDl.isEmpty {
                UserStore.shared.data.downloaded.insert(contentsOf: newRemoteDl, at: 0)
            }

            var mergedRemovedFollows = UserStore.shared.data.removedFollows
            for (k, ts) in backup.userData.removedFollows {
                if let addedAt = localAdded["follow:\(k)"] ?? localAdded[k], addedAt > ts { continue }
                if ts > (mergedRemovedFollows[k] ?? 0) { mergedRemovedFollows[k] = ts }
            }
            UserStore.shared.data.removedFollows = mergedRemovedFollows
            let rf = backup.userData.removedFollows
            func shouldDropFollow(_ fk: String) -> Bool {
                guard let remTs = rf[fk] else { return false }
                if let addedAt = localAdded["follow:\(fk)"] ?? localAdded[fk], addedAt > remTs { return false }
                return true
            }
            if !rf.isEmpty {
                UserStore.shared.data.followedUsers.removeAll { shouldDropFollow("u:\($0.lowercased())") }
                UserStore.shared.data.followedSubreddits.removeAll { shouldDropFollow("sub:\($0.lowercased())") }
                UserStore.shared.data.followedXUsers.removeAll { shouldDropFollow("x:\($0.lowercased())") }
                UserStore.shared.data.followedOFCreators.removeAll { shouldDropFollow("of:\($0.id.lowercased())") }
            }

            for u in backup.userData.followedUsers where mergedRemovedFollows["u:\(u.lowercased())"] == nil && !UserStore.shared.isFollowingUser(u) {
                UserStore.shared.data.followedUsers.insert(u, at: 0)
            }
            for s in backup.userData.followedSubreddits where mergedRemovedFollows["sub:\(s.lowercased())"] == nil && !UserStore.shared.isFollowingSubreddit(s) {
                UserStore.shared.data.followedSubreddits.insert(s, at: 0)
            }
            for x in backup.userData.followedXUsers where mergedRemovedFollows["x:\(x.lowercased())"] == nil && !UserStore.shared.isFollowingXUser(x) {
                UserStore.shared.data.followedXUsers.insert(x, at: 0)
            }
            for of in backup.userData.followedOFCreators where mergedRemovedFollows["of:\(of.id.lowercased())"] == nil && !UserStore.shared.isFollowingOFCreator(id: of.id, handle: of.name) {
                UserStore.shared.data.followedOFCreators.insert(of, at: 0)
            }

            // Merge trained algorithm tags & weights across devices
            for bt in backup.userData.algorithm.boostedTags where !UserStore.shared.data.algorithm.boostedTags.contains(bt) {
                UserStore.shared.data.algorithm.boostedTags.append(bt)
            }
            for bl in backup.userData.algorithm.blockedTags where !UserStore.shared.data.algorithm.blockedTags.contains(bl) {
                UserStore.shared.data.algorithm.blockedTags.append(bl)
            }
            for (tk, tv) in backup.userData.algorithm.tagWeights {
                let cur = UserStore.shared.data.algorithm.tagWeights[tk] ?? 0
                if abs(tv) > abs(cur) { UserStore.shared.data.algorithm.tagWeights[tk] = tv }
            }
            for r34Tag in backup.userData.savedRule34Tags where !UserStore.shared.isSavedRule34Tag(r34Tag) {
                UserStore.shared.data.savedRule34Tags.append(r34Tag)
            }
            if UserStore.shared.data.r34AiFilterMode == "hide" && backup.userData.r34AiFilterMode != "hide" {
                UserStore.shared.data.r34AiFilterMode = backup.userData.r34AiFilterMode
            }
            if mergedRemovedFollows["session:x"] != nil {
                if UserStore.shared.data.xSession.isConnected && shouldDropFollow("session:x") {
                    UserStore.shared.data.xSession = XAccountSession()
                }
            } else if !UserStore.shared.data.xSession.isConnected && backup.userData.xSession.isConnected {
                UserStore.shared.data.xSession = backup.userData.xSession
            }
            if mergedRemovedFollows["session:reddit"] != nil {
                if UserStore.shared.data.redditSession.isConnected && shouldDropFollow("session:reddit") {
                    UserStore.shared.data.redditSession = RedditAccountSession()
                }
            } else if !UserStore.shared.data.redditSession.isConnected && backup.userData.redditSession.isConnected {
                UserStore.shared.data.redditSession = backup.userData.redditSession
            }
            if mergedRemovedFollows["session:pixiv"] != nil {
                if shouldDropFollow("session:pixiv") { UserStore.shared.data.pixivSession = PixivSession() }
            } else if !local.pixivSession.isConnected {
                UserStore.shared.data.pixivSession = backup.userData.pixivSession
            } else if local.pixivSession.fanboxSessId.isEmpty {
                UserStore.shared.data.pixivSession.fanboxSessId = backup.userData.pixivSession.fanboxSessId
            }
            if !local.r34Credentials.isConnected && backup.userData.r34Credentials.isConnected {
                UserStore.shared.data.r34Credentials = backup.userData.r34Credentials
            }
            UserStore.shared.markSeenBulk(backup.userData.seenIDs)
        }
        SmartTasteEngine.shared.mergeImportedBackup(backup.tasteV2, isLocalEmpty: isTrulyEmpty)
        CryptoBox.restoreSeedrMasterKeyIfMissing(from: backup.seedrMasterKey, force: isTrulyEmpty && remoteHasData)
        UserStore.shared.saveNow()
        await injectRestoredSocialCookies()
        return true
    }

    private func injectRestoredSocialCookies() async {
        let store = WKWebsiteDataStore.default().httpCookieStore
        let pixiv = UserStore.shared.data.pixivSession
        for (domain, name, value) in [(".pixiv.net", "PHPSESSID", pixiv.phpSessId), (".fanbox.cc", "FANBOXSESSID", pixiv.fanboxSessId)] where !value.isEmpty {
            if let cookie = HTTPCookie(properties: [.domain: domain, .name: name, .value: value, .path: "/", .secure: "TRUE"]) {
                await store.setCookie(cookie)
            }
        }
        let x = UserStore.shared.data.xSession
        if x.isConnected {
            let xPairs: [(String, String)] = [
                ("auth_token", x.authToken),
                ("ct0", x.ct0),
            ]
            for (name, val) in xPairs where !val.isEmpty {
                for domain in [".x.com", ".twitter.com"] {
                    if let cookie = HTTPCookie(properties: [
                        .domain: domain,
                        .path: "/",
                        .name: name,
                        .value: val,
                        .secure: "TRUE",
                        .expires: Date().addingTimeInterval(365 * 86400)
                    ]) {
                        await store.setCookie(cookie)
                    }
                }
            }
        }
        let rd = UserStore.shared.data.redditSession
        if rd.isConnected {
            let rdPairs: [(String, String)] = [
                ("reddit_session", rd.redditSessionCookie),
                ("token_v2", rd.tokenV2),
                ("over18", "1")
            ]
            for (name, val) in rdPairs where !val.isEmpty {
                if let cookie = HTTPCookie(properties: [
                    .domain: ".reddit.com",
                    .path: "/",
                    .name: name,
                    .value: val,
                    .secure: "TRUE",
                    .expires: Date().addingTimeInterval(365 * 86400)
                ]) {
                    await store.setCookie(cookie)
                }
            }
        }
    }

    func syncBidirectionalBackup() async -> String {
        if isSyncingBackup {
            return "Sync already in progress..."
        }
        isSyncingBackup = true
        defer { isSyncingBackup = false }

        let restoredOK = await restoreEncryptedBackupIfPresent()
        guard restoredOK else {
            let reason = lastSyncError.map { " (\($0))" } ?? ""
            return "Sync paused: couldn't restore cloud backup\(reason)."
        }
        let d = UserStore.shared.data
        let hasAnyData = !d.liked.isEmpty
            || !d.downloaded.isEmpty
            || d.xSession.isConnected
            || d.redditSession.isConnected
            || !d.followedUsers.isEmpty
            || !d.followedXUsers.isEmpty
            || !d.followedSubreddits.isEmpty
            || !d.followedOFCreators.isEmpty
            || !d.removedLikedIDs.isEmpty
            || !d.removedDownloadedIDs.isEmpty
            || !d.removedFollows.isEmpty
        if hasAnyData {
            await syncEncryptedBackupNow()
            if let upErr = lastSyncError, !upErr.isEmpty {
                return "Restored \(d.liked.count) likes, but upload failed: \(upErr)"
            }
        }
        var parts = ["\(d.liked.count) likes", "\(d.downloaded.count) saved"]
        if d.xSession.isConnected { parts.append("X login") }
        return "Synced: " + parts.joined(separator: " · ")
    }

    // MARK: - Encrypted Drop Relay Helper

    func uploadTemporaryEncryptedBlob(_ cipherData: Data, filename: String) async -> URL? {
        guard isValidAccess, !status.licenseKey.isEmpty,
              let url = URL(string: "\(normalizedBaseURL)/v1/blob") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 120
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.setValue(status.licenseKey, forHTTPHeaderField: "X-License-Key")
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-Id")
        req.setValue(filename, forHTTPHeaderField: "X-File-Name")
        req.httpBody = cipherData

        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let uStr = json["url"] as? String else {
            return nil
        }
        return URL(string: uStr)
    }

    // MARK: - Keychain Persistence

    private static func saveRawKeychain(_ str: String, account: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account]
        let attrs: [String: Any] = [
            kSecValueData as String: Data(str.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        if SecItemUpdate(query as CFDictionary, attrs as CFDictionary) == errSecItemNotFound {
            let add = query.merging(attrs) { _, new in new }
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    private static func readRawKeychain(account: String) -> String? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var out: AnyObject?
        if SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data {
            return String(data: d, encoding: .utf8)
        }
        return nil
    }

    private func saveKeychainCodable<T: Encodable>(_ val: T, account: String) {
        guard let d = try? JSONEncoder().encode(val) else { return }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account]
        let attrs: [String: Any] = [
            kSecValueData as String: d,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        if SecItemUpdate(query as CFDictionary, attrs as CFDictionary) == errSecItemNotFound {
            let add = query.merging(attrs) { _, new in new }
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    private static func loadKeychainCodable<T: Decodable>(account: String) -> T? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var out: AnyObject?
        if SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data {
            return try? JSONDecoder().decode(T.self, from: d)
        }
        return nil
    }
}

// MARK: - License Key Gate View (Replaces Mandatory First-Launch Passcode)

struct LicenseGateView: View {
    @ObservedObject private var license = LicenseManager.shared
    var onActivated: () -> Void

    @State private var keyInput = ""
    @State private var copiedToast = false

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            RadialGradient(
                colors: [Color(red: 0.72, green: 0.16, blue: 0.38).opacity(0.28), .clear],
                center: UnitPoint(x: 0.25, y: 0.2),
                startRadius: 20,
                endRadius: 360
            )
            .ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(spacing: 22) {
                    Spacer(minLength: 48)

                    ZStack {
                        Circle().fill(Theme.accent.opacity(0.24)).frame(width: 78, height: 78).blur(radius: 16)
                        Circle().fill(.ultraThinMaterial).frame(width: 68, height: 68)
                            .overlay(Circle().stroke(Color.white.opacity(0.32), lineWidth: 1))
                            .overlay(
                                Image(systemName: license.status.isExpiredOrRevoked ? "key.slash.fill" : "key.fill")
                                    .font(.system(size: 24, weight: .semibold))
                                    .foregroundStyle(.white)
                            )
                    }

                    VStack(spacing: 6) {
                        Text(license.status.isExpiredOrRevoked ? "License Expired" : "Activate Access")
                            .font(.system(size: 24, weight: .bold, design: .rounded))
                        Text(license.status.isExpiredOrRevoked
                             ? "Your license key expired. Enter a valid key below — all likes & follows stay saved."
                             : "Enter your license key to unlock & sync your vault.")
                            .font(.system(size: 13.5))
                            .foregroundStyle(.white.opacity(0.70))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                    }

                    VStack(spacing: 12) {
                        HStack(spacing: 8) {
                            TextField("TT-XXXX-XXXX-XXXX", text: $keyInput)
                                .textInputAutocapitalization(.characters)
                                .autocorrectionDisabled()
                                .submitLabel(.done)
                                .onSubmit { triggerActivate() }
                                .onChange(of: keyInput) { _, _ in
                                    if license.errorMessage != nil {
                                        license.errorMessage = nil
                                    }
                                }
                                .font(.system(size: 16, weight: .bold, design: .monospaced))
                                .padding(.vertical, 14)
                                .padding(.leading, 14)

                            if !keyInput.isEmpty {
                                Button {
                                    keyInput = ""
                                    license.errorMessage = nil
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 17))
                                        .foregroundStyle(.white.opacity(0.55))
                                }
                                .accessibilityLabel("Clear key")
                            }

                            Button {
                                if let pasted = UIPasteboard.general.string, !pasted.isEmpty {
                                    keyInput = LicenseManager.canonicalizeLicenseKey(pasted)
                                    license.errorMessage = nil
                                }
                            } label: {
                                Text("Paste")
                                    .font(.caption.bold())
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(Color.white.opacity(0.14), in: Capsule())
                            }
                            .padding(.trailing, 10)
                        }
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(Color.white.opacity(0.22), lineWidth: 0.9)
                        )

                        if let err = license.errorMessage {
                            Text(err)
                                .font(.caption.bold())
                                .foregroundStyle(.red.opacity(0.9))
                                .multilineTextAlignment(.center)
                        }

                        Button {
                            triggerActivate()
                        } label: {
                            Group {
                                if license.isChecking {
                                    ProgressView().tint(.white)
                                } else {
                                    Text("Activate License Key")
                                        .font(.system(size: 16, weight: .bold))
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .liquidGlassCapsule(active: !keyInput.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                        .disabled(license.isChecking || keyInput.trimmingCharacters(in: .whitespaces).isEmpty)

                        if !license.status.licenseKey.isEmpty {
                            HStack(spacing: 10) {
                                Button {
                                    UIPasteboard.general.string = license.status.licenseKey
                                    copiedToast = true
                                    Task {
                                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                                        copiedToast = false
                                    }
                                } label: {
                                    Label(copiedToast ? "Copied!" : "Copy Key", systemImage: "doc.on.doc")
                                        .font(.caption.bold())
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 9)
                                        .liquidGlassCapsule()
                                }

                                Button {
                                    Task {
                                        if await license.checkStatusManually() {
                                            onActivated()
                                        } else {
                                        }
                                    }
                                } label: {
                                    Label("Check Status", systemImage: "arrow.clockwise")
                                        .font(.caption.bold())
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 9)
                                        .liquidGlassCapsule()
                                }
                                .disabled(license.isChecking)
                            }
                        }
                    }
                    .padding(18)
                    .liquidGlassCard(cornerRadius: 22)
                    .padding(.horizontal, 20)

                    Spacer(minLength: 40)
                }
                .foregroundStyle(.white)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .onAppear {
            if keyInput.isEmpty && !license.status.licenseKey.isEmpty && !license.status.isExpiredOrRevoked {
                keyInput = license.status.licenseKey
            }
        }
    }

    private func triggerActivate() {
        let trimmed = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !license.isChecking, !trimmed.isEmpty else { return }
        Task {
            if await license.activate(rawKey: trimmed) {
                onActivated()
            } else {
            }
        }
    }
}

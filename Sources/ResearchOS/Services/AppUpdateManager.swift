import Foundation
import CryptoKit
import Observation
import AppKit

struct AppReleaseManifest: Codable, Equatable {
    let version: String
    let build: String
    let minimumOS: String?
    let notes: String?
    let file: String
    let sha256: String
    let signature: String
    let size: Int?
    let publishedAt: String?
    /// 旧清单没有 keyID，解码时为 nil，并仅允许走受限的 V1 兼容验证。
    let keyID: String?

    init(
        keyID: String?,
        version: String,
        build: String,
        minimumOS: String?,
        notes: String?,
        file: String,
        sha256: String,
        signature: String,
        size: Int?,
        publishedAt: String?
    ) {
        self.keyID = keyID
        self.version = version
        self.build = build
        self.minimumOS = minimumOS
        self.notes = notes
        self.file = file
        self.sha256 = sha256
        self.signature = signature
        self.size = size
        self.publishedAt = publishedAt
    }

    /// 保留原有成员构造参数顺序，避免既有调用点和测试因新增字段失效。
    init(
        version: String,
        build: String,
        minimumOS: String?,
        notes: String?,
        file: String,
        sha256: String,
        signature: String,
        size: Int?,
        publishedAt: String?,
        keyID: String? = nil
    ) {
        self.init(
            keyID: keyID,
            version: version,
            build: build,
            minimumOS: minimumOS,
            notes: notes,
            file: file,
            sha256: sha256,
            signature: signature,
            size: size,
            publishedAt: publishedAt
        )
    }
}

nonisolated struct AppReleaseSigner {
    static let releaseV1KeyID = "release-v1"

    private let publicKeys: [String: Curve25519.Signing.PublicKey]

    init(publicKeyData: Data) throws {
        try self.init(publicKeys: [Self.releaseV1KeyID: publicKeyData])
    }

    init(publicKeys: [String: Data]) throws {
        guard !publicKeys.isEmpty else { throw AppUpdateError.invalidSignature }
        var parsed: [String: Curve25519.Signing.PublicKey] = [:]
        for (keyID, data) in publicKeys {
            guard !keyID.isEmpty,
                  keyID.range(of: #"^[A-Za-z0-9._-]{1,64}$"#, options: .regularExpression) != nil,
                  data.count == 32 else {
                throw AppUpdateError.invalidSignature
            }
            parsed[keyID] = try Curve25519.Signing.PublicKey(rawRepresentation: data)
        }
        self.publicKeys = parsed
    }

    func verify(_ manifest: AppReleaseManifest) throws {
        guard let signature = Data(base64Encoded: manifest.signature) else {
            throw AppUpdateError.invalidSignature
        }

        if let keyID = manifest.keyID {
            guard let key = publicKeys[keyID] else {
                throw AppUpdateError.unknownKeyID
            }
            let v2Payload = AppUpdateManager.v2SignaturePayload(manifest, keyID: keyID)
            if key.isValidSignature(signature, for: v2Payload) {
                return
            }
        } else {
            guard publicKeys[Self.releaseV1KeyID] != nil else {
                throw AppUpdateError.unknownKeyID
            }
        }

        // 过渡期只允许无 keyID 或显式 release-v1 的清单使用旧 V1 payload。
        // 其他受信任的新 keyID 不得降级到不绑定 keyID 的签名格式。
        if manifest.keyID == nil || manifest.keyID == Self.releaseV1KeyID,
           let legacyKey = publicKeys[Self.releaseV1KeyID],
           legacyKey.isValidSignature(signature, for: AppUpdateManager.v1SignaturePayload(manifest)) {
            return
        }

        throw AppUpdateError.invalidSignature
    }
}

enum AppUpdateError: LocalizedError {
    case invalidFeed
    case invalidSignature
    case unknownKeyID
    case checksumMismatch
    case sizeMismatch
    case downloadTooLarge
    case unsupportedArchive
    case archiveRejected(String)
    case installFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidFeed: "更新清单无效或地址不可用。"
        case .invalidSignature: "更新包签名不受信任，已停止安装。"
        case .unknownKeyID: "更新清单使用未知或已停用的签名密钥，已停止安装。"
        case .checksumMismatch: "更新包 SHA-256 校验失败，请重新下载。"
        case .sizeMismatch: "更新包大小与已签名清单不一致，已停止安装。"
        case .downloadTooLarge: "更新包超过 300MB 上限，已停止下载。"
        case .unsupportedArchive: "目前仅支持 Aetheris ZIP 更新包。"
        case .archiveRejected(let reason): "更新 ZIP 安全校验失败：\(reason)"
        case .installFailed(let message): "无法安装更新：\(message)"
        }
    }
}

struct AppUpdateConfiguration: Equatable {
    var allowsCustomFeed: Bool
    /// 仅允许测试下调下载上限；任何配置都不能超过正式的 300MB 硬上限。
    var maximumDownloadBytes: Int64
    /// 测试可隔离 Application Support；生产保持 nil。
    var applicationSupportDirectory: URL?

    init(
        allowsCustomFeed: Bool? = nil,
        maximumDownloadBytes: Int64? = nil,
        applicationSupportDirectory: URL? = nil
    ) {
        if let allowsCustomFeed {
            self.allowsCustomFeed = allowsCustomFeed
        } else {
            #if DEBUG
            self.allowsCustomFeed = true
            #else
            self.allowsCustomFeed = false
            #endif
        }
        self.maximumDownloadBytes = maximumDownloadBytes ?? AppUpdateManager.maximumDownloadBytes
        self.applicationSupportDirectory = applicationSupportDirectory
    }
}

@MainActor
@Observable
final class AppUpdateManager {
    typealias Configuration = AppUpdateConfiguration

    var feedURLString: String {
        get { allowsCustomFeed ? customFeedURLString : officialFeedURLString }
        set {
            guard allowsCustomFeed else { return }
            customFeedURLString = newValue
        }
    }

    var state: State = .idle
    var downloadProgress: Double = 0
    /// 静默检查是否发现了新版本（用于全局提示条；手动检查不依赖它）。
    var silentUpdateAvailable = false
    /// 最近一次检查是否走了登录账号通道；未登录或账号通道不可用时退回公开清单。
    private(set) var lastCheckUsedAccountChannel = false
    var currentVersion: String {
        bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }
    var currentBuildNumber: String {
        bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    }
    var allowsCustomFeed: Bool { configuration.allowsCustomFeed }
    /// Info.plist 中的原始通道（stable/beta/dev）。
    let channel: String
    /// 服务端 /v2/updates/check 只接受 stable/beta；dev 构建按 beta 预发布通道处理。
    var apiChannel: String { channel == "stable" ? "stable" : "beta" }

    private var customFeedURLString: String
    private let officialFeedURLString: String
    private let bundle: Bundle
    private let session: URLSession
    private let signer: AppReleaseSigner?
    private let defaults: UserDefaults
    private let configuration: AppUpdateConfiguration
    private let downloadLimit: Int64
    private let updateAPIBaseURL: URL?
    private let accountTokenProvider: (@MainActor () async -> String?)?
    private var authenticatedDownloadBaseURL: URL?

    static let autoCheckKey = "LabCrewAutoCheckUpdates"
    static let lastCheckKey = "LabCrewLastUpdateCheck"
    static let skippedBuildKey = "LabCrewSkippedUpdateBuild"
    static let feedURLKey = "LabCrewUpdateFeedURL"
    static let checkInterval: TimeInterval = 24 * 60 * 60
    nonisolated static let maximumDownloadBytes: Int64 = 300 * 1024 * 1024
    nonisolated static let maximumManifestBytes = 1024 * 1024

    enum State: Equatable {
        case idle
        case checking
        case available(AppReleaseManifest)
        case downloading(Double)
        case ready(URL, AppReleaseManifest)
        case upToDate
        case failed(String)
    }

    static let defaultFeedURL = "https://aetheris-updates.pages.dev/stable/manifest.json"
    static let releasePausedInfoKey = "AetherisReleasePaused"
    static let updateChannelInfoKey = "AetherisUpdateChannel"
    static let expectedBundleIDInfoKey = "CFBundleIdentifier"
    static let officialUpdateHost = "aetheris-updates.pages.dev"

    private static let dedicatedUpdateSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpAdditionalHeaders = [:]
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    /// 内测阶段不检查、不提示、不下载更新。正式发布时在 Info.plist 设为 false。
    static var isReleasePaused: Bool {
        Bundle.main.object(forInfoDictionaryKey: releasePausedInfoKey) as? Bool ?? true
    }

    private let releasePaused: Bool

    init(
        session: URLSession? = nil,
        signer: AppReleaseSigner? = nil,
        bundle: Bundle = .main,
        defaults: UserDefaults = .standard,
        releasePaused: Bool? = nil,
        configuration: AppUpdateConfiguration = AppUpdateConfiguration(),
        allowsCustomFeed: Bool? = nil,
        maximumDownloadBytes: Int64? = nil,
        updateAPIBaseURL: URL? = nil,
        accountTokenProvider: (@MainActor () async -> String?)? = nil
    ) {
        var resolvedConfiguration = configuration
        if let allowsCustomFeed {
            resolvedConfiguration.allowsCustomFeed = allowsCustomFeed
        }
        if let maximumDownloadBytes {
            resolvedConfiguration.maximumDownloadBytes = maximumDownloadBytes
        }
        self.bundle = bundle
        self.defaults = defaults
        self.configuration = resolvedConfiguration
        self.downloadLimit = max(1, min(resolvedConfiguration.maximumDownloadBytes, Self.maximumDownloadBytes))
        self.releasePaused = releasePaused
            ?? (bundle.object(forInfoDictionaryKey: Self.releasePausedInfoKey) as? Bool)
            ?? true

        let channel = bundle.object(forInfoDictionaryKey: Self.updateChannelInfoKey) as? String ?? "stable"
        let safeChannel = channel.range(of: #"^[A-Za-z0-9_-]{1,32}$"#, options: .regularExpression) != nil
            ? channel
            : "stable"
        self.channel = safeChannel
        officialFeedURLString = "https://\(Self.officialUpdateHost)/\(safeChannel)/manifest.json"
        // Release 始终锁定官方云端 origin；Debug 可指向本地 Worker 做联调。
        self.updateAPIBaseURL = updateAPIBaseURL.flatMap {
            try? ConnectionPolicy.validateCloudBaseURL($0.absoluteString)
        }
        self.accountTokenProvider = accountTokenProvider

        if resolvedConfiguration.allowsCustomFeed {
            let bundledFeed = bundle.object(forInfoDictionaryKey: "LabCrewUpdateFeedURL") as? String
            let fallback = bundledFeed ?? officialFeedURLString
            if let stored = defaults.string(forKey: Self.feedURLKey),
               !Self.shouldMigrateLegacyFeed(stored) {
                customFeedURLString = stored
            } else {
                customFeedURLString = fallback
                defaults.set(fallback, forKey: Self.feedURLKey)
            }
        } else {
            // Release 不读取也不持久化偏好中的任意 feed，避免被普通偏好覆盖。
            customFeedURLString = officialFeedURLString
        }

        self.session = Self.sanitizedUpdateSession(from: session)
        if let signer {
            self.signer = signer
        } else if let entries = bundle.object(forInfoDictionaryKey: "AetherisUpdatePublicKeys") as? [String: String] {
            var keys: [String: Data] = [:]
            for (keyID, encoded) in entries {
                if let data = Data(base64Encoded: encoded), data.count == 32 {
                    keys[keyID] = data
                }
            }
            self.signer = try? AppReleaseSigner(publicKeys: keys)
        } else if let raw = bundle.object(forInfoDictionaryKey: "LabCrewUpdatePublicKey") as? String,
                  let data = Data(base64Encoded: raw), data.count == 32 {
            self.signer = try? AppReleaseSigner(publicKeyData: data)
        } else {
            self.signer = nil
        }
    }

    /// 生产入口：已登录时使用账号鉴权的 stable/beta 通道检查，未登录时自动
    /// 退回公开清单。测试与无账号场景仍可直接使用 `AppUpdateManager()`。
    static func makeDefault() -> AppUpdateManager {
        AppUpdateManager(
            updateAPIBaseURL: ConnectionPolicy.officialCloudURL,
            accountTokenProvider: {
                try? await CloudSessionCoordinator.shared.validAccessToken()
            }
        )
    }

    private static func sanitizedUpdateSession(from session: URLSession?) -> URLSession {
        guard let session else { return dedicatedUpdateSession }
        let configuration = (session.configuration.copy() as? URLSessionConfiguration)
            ?? URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        if let headers = configuration.httpAdditionalHeaders {
            configuration.httpAdditionalHeaders = headers.filter { name, _ in
                guard let name = name as? String else { return false }
                return !isSensitiveCredentialHeader(name)
            }
        }
        return URLSession(configuration: configuration)
    }

    nonisolated static func isSensitiveCredentialHeader(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower.contains("authorization")
            || lower.contains("api-key")
            || lower.contains("cookie")
            || lower.contains("signature")
    }

    static func shouldMigrateLegacyFeed(_ value: String) -> Bool {
        let lower = value.lowercased()
        if lower.contains("192.168.") || lower.contains("127.0.0.1")
            || lower.contains("localhost") || lower.contains("update.aetheris.app") {
            return true
        }
        // 根目录旧清单已撤回；必须迁移到 stable/dev 通道，不能继续请求 410。
        return lower.contains("aetheris-updates.pages.dev/manifest.json")
    }

    func checkForUpdates() async {
        guard !releasePaused else {
            state = .idle
            return
        }
        await performCheck(silent: false)
    }

    // MARK: 自动检查调度

    var automaticallyChecks: Bool {
        get { defaults.object(forKey: Self.autoCheckKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Self.autoCheckKey) }
    }

    var lastSuccessfulCheck: Date? {
        get { defaults.object(forKey: Self.lastCheckKey) as? Date }
        set { defaults.set(newValue, forKey: Self.lastCheckKey) }
    }

    var skippedBuild: String? {
        get { defaults.string(forKey: Self.skippedBuildKey) }
        set { defaults.set(newValue, forKey: Self.skippedBuildKey) }
    }

    func shouldAutomaticallyCheck(now: Date = Date()) -> Bool {
        guard !releasePaused, automaticallyChecks else { return false }
        guard let last = lastSuccessfulCheck else { return true }
        return now.timeIntervalSince(last) >= Self.checkInterval
    }

    func isSkipped(_ manifest: AppReleaseManifest) -> Bool {
        skippedBuild == manifest.build
    }

    func skip(_ manifest: AppReleaseManifest) {
        skippedBuild = manifest.build
        silentUpdateAvailable = false
        state = .idle
    }

    /// 启动后调用：24h 一次，任何失败都保持安静。
    func checkAutomaticallyIfNeeded(now: Date = Date()) async {
        guard shouldAutomaticallyCheck(now: now) else { return }
        await performCheck(silent: true)
    }

    private func performCheck(silent: Bool) async {
        let feedURL: URL
        do {
            feedURL = try resolvedFeedURL()
        } catch {
            if !silent { state = .failed(AppUpdateError.invalidFeed.localizedDescription) }
            return
        }

        if allowsCustomFeed {
            defaults.set(feedURLString, forKey: Self.feedURLKey)
        }
        if !silent { state = .checking }

        if await performAuthenticatedCheck(silent: silent) { return }
        await performPublicFeedCheck(feedURL: feedURL, silent: silent)
    }

    /// 登录后优先走带账号鉴权的通道检查；未登录、令牌失效或端点不可用时
    /// 返回 false，由调用方退回公开清单（签名与版本校验完全一致）。
    private func performAuthenticatedCheck(silent: Bool) async -> Bool {
        guard let baseURL = updateAPIBaseURL,
              let tokenProvider = accountTokenProvider,
              let token = await tokenProvider(),
              !token.isEmpty,
              var components = URLComponents(
                url: baseURL.appendingPathComponent("v2/updates/check"),
                resolvingAgainstBaseURL: false
              ) else {
            return false
        }
        components.queryItems = [
            URLQueryItem(name: "channel", value: apiChannel),
            URLQueryItem(name: "currentVersion", value: currentVersion),
            URLQueryItem(name: "build", value: currentBuildNumber),
        ]
        guard let endpoint = components.url,
              let apiOrigin = try? ConnectionPolicy.origin(from: baseURL),
              (try? ConnectionPolicy.origin(from: endpoint)) == apiOrigin,
              let bearer = Self.credentialValue(token) else {
            return false
        }

        do {
            var request = URLRequest(url: endpoint)
            request.httpMethod = "GET"
            request.timeoutInterval = 20
            request.httpShouldHandleCookies = false
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("Aetheris/0.7.0 (macOS)", forHTTPHeaderField: "User-Agent")
            request.setValue(bearer, forHTTPHeaderField: "Authorization")
            let data = try await fetchManifestData(request: request, requireAPIOrigin: true)
            let response = try JSONDecoder().decode(AppUpdateCheckResponse.self, from: data)
            authenticatedDownloadBaseURL = nil
            lastCheckUsedAccountChannel = true
            guard let manifest = response.manifest else {
                // 通道尚未发布任何清单时，继续尝试公开清单，避免 dev/beta
                // 构建因账号通道为空而完全看不到更新。
                guard response.latestVersion != nil else {
                    lastCheckUsedAccountChannel = false
                    return false
                }
                lastSuccessfulCheck = Date()
                silentUpdateAvailable = false
                state = .upToDate
                return true
            }
            try Self.validateManifest(manifest)
            // 账号通道只负责选择清单，签名/校验和/大小/降级判断仍在本地执行。
            try verifySignature(manifest)
            authenticatedDownloadBaseURL = baseURL
            lastSuccessfulCheck = Date()
            if isNewer(manifest) {
                if silent && isSkipped(manifest) {
                    silentUpdateAvailable = false
                    state = .idle
                    return true
                }
                silentUpdateAvailable = silent
                state = .available(manifest)
            } else {
                silentUpdateAvailable = false
                state = .upToDate
            }
            return true
        } catch {
            authenticatedDownloadBaseURL = nil
            lastCheckUsedAccountChannel = false
            return false
        }
    }

    private func performPublicFeedCheck(feedURL: URL, silent: Bool) async {
        authenticatedDownloadBaseURL = nil
        lastCheckUsedAccountChannel = false
        do {
            let data = try await fetchManifest(from: feedURL)
            let manifest = try JSONDecoder().decode(AppReleaseManifest.self, from: data)
            try Self.validateManifest(manifest)
            try verifySignature(manifest)
            lastSuccessfulCheck = Date()
            if isNewer(manifest) {
                if silent && isSkipped(manifest) {
                    silentUpdateAvailable = false
                    state = .idle
                    return
                }
                silentUpdateAvailable = silent
                state = .available(manifest)
            } else {
                silentUpdateAvailable = false
                state = .upToDate
            }
        } catch {
            // 不展示 URLSession 的原始错误，因为其中可能包含 URL userinfo。
            if !silent {
                state = .failed(Self.safeErrorMessage(error, fallback: AppUpdateError.invalidFeed.localizedDescription))
            }
        }
    }

    func downloadAndVerify(_ manifest: AppReleaseManifest) async {
        guard !releasePaused else {
            state = .failed("内测阶段不提供更新下载。")
            return
        }

        do {
            try Self.validateManifest(manifest)
            try verifySignature(manifest)
        } catch {
            state = .failed(Self.safeErrorMessage(error, fallback: AppUpdateError.invalidFeed.localizedDescription))
            return
        }

        guard isNewer(manifest) else {
            state = .failed("该清单 build 未高于当前 build，已阻止下载、降级或重复安装。")
            return
        }
        guard let expectedSize = manifest.size,
              Int64(expectedSize) <= downloadLimit else {
            state = .failed(AppUpdateError.downloadTooLarge.localizedDescription)
            return
        }
        guard let target = await downloadTarget(for: manifest),
              Self.isAllowedUpdateURL(target.url, allowLoopbackHTTP: allowsCustomFeed),
              !target.requiresAPIOrigin || isValidAPIUpdateURL(target.url) else {
            state = .failed(AppUpdateError.invalidFeed.localizedDescription)
            return
        }

        state = .downloading(0)
        downloadProgress = 0
        let temporaryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("Aetheris-download-\(UUID().uuidString).zip")
        var keepTemporaryFile = false
        do {
            var request = URLRequest(url: target.url)
            request.httpShouldHandleCookies = false
            request.cachePolicy = .reloadIgnoringLocalCacheData
            if let authorization = target.authorization {
                request.setValue(authorization, forHTTPHeaderField: "Authorization")
            }
            let delegate = UpdateRedirectDelegate(allowCrossOrigin: true, allowLoopbackHTTP: allowsCustomFeed)
            let (bytes, response) = try await session.bytes(for: request, delegate: delegate)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let finalURL = response.url ?? request.url,
                  Self.isAllowedUpdateURL(finalURL, allowLoopbackHTTP: allowsCustomFeed),
                  !target.requiresAPIOrigin || isValidAPIUpdateURL(finalURL) else {
                throw AppUpdateError.invalidFeed
            }

            let expectedLength = http.expectedContentLength
            if expectedLength > downloadLimit {
                bytes.task.cancel()
                throw AppUpdateError.downloadTooLarge
            }
            if expectedLength > 0, expectedLength != Int64(expectedSize) {
                throw AppUpdateError.sizeMismatch
            }

            FileManager.default.createFile(atPath: temporaryURL.path, contents: nil)
            let handle = try FileHandle(forWritingTo: temporaryURL)
            defer { try? handle.close() }
            var received: Int64 = 0
            var buffer = Data()
            for try await byte in bytes {
                buffer.append(byte)
                if received + Int64(buffer.count) > downloadLimit {
                    bytes.task.cancel()
                    throw AppUpdateError.downloadTooLarge
                }
                if received + Int64(buffer.count) > Int64(expectedSize) {
                    bytes.task.cancel()
                    throw AppUpdateError.sizeMismatch
                }
                if buffer.count >= 262_144 {
                    try handle.write(contentsOf: buffer)
                    received += Int64(buffer.count)
                    buffer.removeAll(keepingCapacity: true)
                    if expectedLength > 0 {
                        downloadProgress = min(1, Double(received) / Double(expectedLength))
                        state = .downloading(downloadProgress)
                    }
                }
            }
            if !buffer.isEmpty {
                try handle.write(contentsOf: buffer)
                received += Int64(buffer.count)
            }
            try handle.synchronize()
            try handle.close()
            state = .downloading(1)
            guard received == Int64(expectedSize) else {
                throw AppUpdateError.sizeMismatch
            }
            let digest = try sha256(of: temporaryURL)
            guard digest.lowercased() == manifest.sha256.lowercased() else {
                throw AppUpdateError.checksumMismatch
            }
            try verifySignature(manifest)
            let dataDirectory = bundle.object(forInfoDictionaryKey: "AetherisDataDirectory") as? String ?? "Aetheris"
            let supportRoot = configuration.applicationSupportDirectory
                ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            let directory = supportRoot
                .appendingPathComponent(dataDirectory, isDirectory: true)
                .appendingPathComponent("updates", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let destination = directory.appendingPathComponent("Aetheris-\(manifest.version).zip")
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: temporaryURL, to: destination)
            keepTemporaryFile = true
            state = .ready(destination, manifest)
        } catch {
            state = .failed(Self.safeErrorMessage(error, fallback: "更新下载失败，请稍后重试。"))
        }
        if !keepTemporaryFile {
            try? FileManager.default.removeItem(at: temporaryURL)
        }
    }

    func installAndRestart(archiveURL: URL) throws {
        guard case .ready(let verifiedURL, let manifest) = state,
              verifiedURL.standardizedFileURL == archiveURL.standardizedFileURL,
              isNewer(manifest) else {
            throw AppUpdateError.installFailed("没有经过验证且高于当前 build 的更新可安装。")
        }

        try Self.validateManifest(manifest)
        try verifySignature(manifest)
        let archiveValues = try archiveURL.resourceValues(forKeys: [
            .isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey,
        ])
        guard archiveValues.isSymbolicLink != true,
              archiveValues.isRegularFile == true,
              archiveValues.fileSize == manifest.size else {
            throw AppUpdateError.installFailed("更新包不是普通文件或大小不一致")
        }
        let digest = try sha256(of: archiveURL)
        guard digest.lowercased() == manifest.sha256.lowercased() else {
            throw AppUpdateError.checksumMismatch
        }

        // 必须在创建 staging、运行 ditto 和替换安装目标之前拒绝恶意归档。
        try UpdateArchiveSecurityValidator.validate(url: archiveURL)

        let fileManager = FileManager.default
        let staging = fileManager.temporaryDirectory
            .appendingPathComponent("Aetheris-update-\(UUID().uuidString)", isDirectory: true)
        var transferStagingToInstaller = false
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer {
            if !transferStagingToInstaller {
                try? fileManager.removeItem(at: staging)
            }
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", archiveURL.path, staging.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw AppUpdateError.installFailed("无法解压更新包")
        }
        try validateExtractedTree(at: staging)

        let extractedApp = staging.appendingPathComponent("Aetheris.app")
        let legacyApp = staging.appendingPathComponent("LabCrew.app")
        let executable = extractedApp.appendingPathComponent("Contents/MacOS/ResearchOS")
        guard fileManager.fileExists(atPath: extractedApp.path) || fileManager.fileExists(atPath: legacyApp.path),
              fileManager.isExecutableFile(atPath: executable.path) || fileManager.isExecutableFile(atPath: legacyApp.appendingPathComponent("Contents/MacOS/ResearchOS").path) else {
            throw AppUpdateError.installFailed("更新包中缺少完整的 Aetheris.app 可执行文件")
        }

        let currentApp = bundle.bundleURL.standardizedFileURL
        let expectedIdentifier = bundle.bundleIdentifier ?? ""
        let incomingBundle = fileManager.fileExists(atPath: extractedApp.path) ? extractedApp : legacyApp
        let incomingInfo = incomingBundle.appendingPathComponent("Contents/Info.plist")
        let incomingPlist = NSDictionary(contentsOf: incomingInfo)
        let incomingIdentifier = incomingPlist?["CFBundleIdentifier"] as? String
        guard !expectedIdentifier.isEmpty, incomingIdentifier == expectedIdentifier else {
            throw AppUpdateError.installFailed("更新包与当前版本通道或 Bundle ID 不匹配，已停止安装。")
        }
        guard currentApp.pathExtension == "app",
              ["Aetheris.app", "Aetheris Dev.app", "LabCrew.app"].contains(currentApp.lastPathComponent),
              currentApp.path != "/",
              fileManager.isWritableFile(atPath: currentApp.deletingLastPathComponent().path) else {
            throw AppUpdateError.installFailed("当前 App 路径不适合自动替换。请把 Aetheris 移到“应用程序”文件夹后重试。")
        }
        let destination = currentApp.deletingLastPathComponent()
            .appendingPathComponent("Aetheris-updated-\(UUID().uuidString).app")
        try? fileManager.removeItem(at: destination)
        try fileManager.copyItem(at: incomingBundle, to: destination)

        let script = """
        #!/bin/zsh
        set -e
        CURRENT=\(shellQuote(currentApp.path))
        UPDATED=\(shellQuote(destination.path))
        APP_EXECUTABLE="$CURRENT/Contents/MacOS/ResearchOS"
        for i in {1..150}; do
          RUNNING=$(/usr/bin/pgrep -f "^$APP_EXECUTABLE\\$" 2>/dev/null || true)
          if [[ -z "$RUNNING" ]]; then break; fi
          sleep 0.1
        done
        if /usr/bin/pgrep -f "^$APP_EXECUTABLE\\$" >/dev/null 2>&1; then
          echo "Aetheris did not terminate; update aborted." >&2
          exit 1
        fi
        rm -rf "$CURRENT"
        mv "$UPDATED" "$CURRENT"
        open "$CURRENT"
        sleep 1
        rm -rf \(shellQuote(staging.path))
        """
        let scriptURL = staging.appendingPathComponent("install.sh")
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

        let installer = Process()
        installer.executableURL = URL(fileURLWithPath: "/bin/zsh")
        installer.arguments = [scriptURL.path]
        try installer.run()
        transferStagingToInstaller = true
        NSApp.terminate(nil)
    }

    private func validateExtractedTree(at staging: URL) throws {
        let fileManager = FileManager.default
        let root = staging.resolvingSymlinksInPath().standardizedFileURL.path
        guard let enumerator = fileManager.enumerator(
            at: staging,
            includingPropertiesForKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey, .fileSizeKey],
            options: []
        ) else {
            throw AppUpdateError.archiveRejected("无法读取解压目录")
        }

        var totalSize: UInt64 = 0
        for case let entry as URL in enumerator {
            let values = try entry.resourceValues(forKeys: [
                .isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey, .fileSizeKey,
            ])
            guard values.isSymbolicLink != true else {
                throw AppUpdateError.archiveRejected("解压结果包含符号链接")
            }
            if values.isRegularFile == true {
                let size = UInt64(values.fileSize ?? 0)
                guard size <= UpdateArchiveSecurityValidator.defaultMaxUncompressedFileBytes else {
                    throw AppUpdateError.archiveRejected("解压后的单文件超过 2GB")
                }
                totalSize = try UpdateArchiveSecurityValidator.addSizes(totalSize, size)
                guard totalSize <= UpdateArchiveSecurityValidator.defaultMaxUncompressedTotalBytes else {
                    throw AppUpdateError.archiveRejected("解压后的总大小超过 2GB")
                }
            } else if values.isDirectory != true {
                throw AppUpdateError.archiveRejected("解压结果包含特殊文件")
            }

            let resolved = entry.resolvingSymlinksInPath().standardizedFileURL.path
            guard resolved == root || resolved.hasPrefix(root + "/") else {
                throw AppUpdateError.archiveRejected("解压结果逃逸更新目录")
            }
        }
    }

    private func fetchManifest(from url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalCacheData
        return try await fetchManifestData(request: request, requireAPIOrigin: false)
    }

    private func fetchManifestData(request: URLRequest, requireAPIOrigin: Bool) async throws -> Data {
        let delegate = UpdateRedirectDelegate(allowCrossOrigin: false, allowLoopbackHTTP: allowsCustomFeed)
        let (bytes, response) = try await session.bytes(for: request, delegate: delegate)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let finalURL = response.url ?? request.url,
              Self.isAllowedUpdateURL(finalURL, allowLoopbackHTTP: allowsCustomFeed),
              !requireAPIOrigin || isValidAPIUpdateURL(finalURL) else {
            throw AppUpdateError.invalidFeed
        }
        if http.expectedContentLength > Self.maximumManifestBytes {
            bytes.task.cancel()
            throw AppUpdateError.invalidFeed
        }

        var data = Data()
        for try await byte in bytes {
            if data.count >= Self.maximumManifestBytes {
                bytes.task.cancel()
                throw AppUpdateError.invalidFeed
            }
            data.append(byte)
        }
        return data
    }

    /// 账号通道检查成功后，下载走 `/v2/updates/download/<channel>/<file>` 并携带
    /// Bearer；否则退回公开清单所在目录的相对地址，不附加任何凭证。
    private func downloadTarget(for manifest: AppReleaseManifest) async -> DownloadTarget? {
        if let baseURL = authenticatedDownloadBaseURL,
           let tokenProvider = accountTokenProvider,
           let token = await tokenProvider(),
           !token.isEmpty,
           let bearer = Self.credentialValue(token),
           var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) {
            let basePath = components.path.hasSuffix("/")
                ? String(components.path.dropLast())
                : components.path
            components.path = "\(basePath)/v2/updates/download/\(apiChannel)/\(manifest.file)"
            if let url = components.url {
                return DownloadTarget(url: url, authorization: bearer, requiresAPIOrigin: true)
            }
        }
        guard let feedURL = try? resolvedFeedURL(),
              let fileURL = URL(string: manifest.file, relativeTo: feedURL.deletingLastPathComponent())?.standardized else {
            return nil
        }
        return DownloadTarget(url: fileURL, authorization: nil, requiresAPIOrigin: false)
    }

    private func isValidAPIUpdateURL(_ url: URL) -> Bool {
        guard let baseURL = updateAPIBaseURL,
              let expected = try? ConnectionPolicy.origin(from: baseURL),
              let actual = try? ConnectionPolicy.origin(from: url) else {
            return false
        }
        return expected == actual
    }

    private nonisolated static func credentialValue(_ token: String) -> String? {
        guard (try? ConnectionPolicy.validateCredentialHeaderValue(token)) != nil else { return nil }
        return "Bearer \(token)"
    }

    private func resolvedFeedURL() throws -> URL {
        let raw = allowsCustomFeed ? feedURLString : officialFeedURLString
        guard let url = URL(string: raw),
              Self.isAllowedUpdateURL(url, allowLoopbackHTTP: allowsCustomFeed) else {
            throw AppUpdateError.invalidFeed
        }
        if !allowsCustomFeed {
            guard raw == officialFeedURLString,
                  url.host?.lowercased() == Self.officialUpdateHost,
                  url.scheme?.lowercased() == "https" else {
                throw AppUpdateError.invalidFeed
            }
        }
        return url
    }

    private func verifySignature(_ manifest: AppReleaseManifest) throws {
        guard let signer else { throw AppUpdateError.invalidSignature }
        try signer.verify(manifest)
    }

    nonisolated static func signaturePayload(_ manifest: AppReleaseManifest) -> Data {
        if let keyID = manifest.keyID {
            return v2SignaturePayload(manifest, keyID: keyID)
        }
        return v1SignaturePayload(manifest)
    }

    nonisolated static func v1SignaturePayload(_ manifest: AppReleaseManifest) -> Data {
        let text = [
            "LabCrewReleaseV1",
            manifest.version,
            manifest.build,
            manifest.file,
            manifest.sha256.lowercased(),
            String(manifest.size ?? 0),
        ].joined(separator: "\n")
        return Data(text.utf8)
    }

    nonisolated static func v2SignaturePayload(_ manifest: AppReleaseManifest, keyID: String) -> Data {
        let text = [
            "AetherisReleaseV2",
            keyID,
            manifest.version,
            manifest.build,
            manifest.file,
            manifest.sha256.lowercased(),
            String(manifest.size ?? 0),
        ].joined(separator: "\n")
        return Data(text.utf8)
    }

    nonisolated static func validateManifest(_ manifest: AppReleaseManifest) throws {
        guard !manifest.version.isEmpty,
              manifest.version.utf8.count <= 128,
              manifest.version.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil,
              manifest.version != ".",
              manifest.version != "..",
              isValidBuildNumber(manifest.build),
              !manifest.sha256.isEmpty,
              manifest.sha256.range(of: #"^[0-9a-fA-F]{64}$"#, options: .regularExpression) != nil,
              let size = manifest.size,
              size > 0,
              isSafeRelativeFile(manifest.file) else {
            throw AppUpdateError.invalidFeed
        }
        guard Int64(size) <= maximumDownloadBytes else {
            throw AppUpdateError.downloadTooLarge
        }
    }

    nonisolated static func isValidBuildNumber(_ build: String) -> Bool {
        guard !build.isEmpty,
              build.allSatisfy({ $0.unicodeScalars.count == 1 && $0.isASCII && $0.isNumber }) else {
            return false
        }
        return compareBuildNumbers(build, "0") == .orderedDescending
    }

    nonisolated static func compareBuildNumbers(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let left = normalizedBuildNumber(lhs)
        let right = normalizedBuildNumber(rhs)
        if left.count != right.count {
            return left.count < right.count ? .orderedAscending : .orderedDescending
        }
        if left == right { return .orderedSame }
        return left.lexicographicallyPrecedes(right) ? .orderedAscending : .orderedDescending
    }

    private nonisolated static func normalizedBuildNumber(_ build: String) -> String {
        let normalized = build.drop(while: { $0 == "0" })
        return normalized.isEmpty ? "0" : String(normalized)
    }

    nonisolated static func isAllowedUpdateURL(_ url: URL, allowLoopbackHTTP: Bool) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              let host = url.host?.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased(),
              !host.isEmpty,
              url.user == nil,
              url.password == nil,
              url.fragment == nil else {
            return false
        }
        if scheme == "https" { return true }
        if scheme == "http", allowLoopbackHTTP, isLoopbackHost(host) { return true }
        return false
    }

    private nonisolated static func isLoopbackHost(_ host: String) -> Bool {
        host == "localhost" || host == "::1" || host.hasPrefix("127.")
    }

    private static func safeErrorMessage(_ error: Error, fallback: String) -> String {
        if let updateError = error as? AppUpdateError {
            return updateError.localizedDescription
        }
        return fallback
    }

    private func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty {
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func isNewer(_ manifest: AppReleaseManifest) -> Bool {
        let currentBuild = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        guard Self.isValidBuildNumber(manifest.build), Self.isValidBuildNumber(currentBuild) else {
            return false
        }
        // build 必须严格递增；同时保留版本不得降级的约束。
        let versionComparison = manifest.version.compare(
            currentVersion,
            options: .numeric,
            range: nil,
            locale: Locale(identifier: "en_US_POSIX")
        )
        guard versionComparison != .orderedAscending else { return false }
        return Self.compareBuildNumbers(manifest.build, currentBuild) == .orderedDescending
    }

    nonisolated static func isSafeRelativeFile(_ file: String) -> Bool {
        guard !file.isEmpty, !file.hasPrefix("/"), !file.contains("\\"), !file.contains("%"),
              !file.unicodeScalars.contains(where: { $0.value == 0 || $0.value < 0x20 || $0.value == 0x7f }) else {
            return false
        }
        guard let components = URLComponents(string: file),
              components.scheme == nil,
              components.host == nil,
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil else { return false }
        let parts = file.split(separator: "/", omittingEmptySubsequences: false)
        return parts.allSatisfy { $0 != ".." && $0 != "." && !$0.isEmpty }
    }

    private func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

private struct DownloadTarget {
    let url: URL
    let authorization: String?
    let requiresAPIOrigin: Bool
}

private struct AppUpdateCheckResponse: Decodable {
    let updateAvailable: Bool
    let channel: String?
    let latestVersion: String?
    let latestBuild: String?
    let manifest: AppReleaseManifest?
}

private final class UpdateRedirectDelegate: NSObject, URLSessionTaskDelegate {
    private let allowCrossOrigin: Bool
    private let allowLoopbackHTTP: Bool

    init(allowCrossOrigin: Bool, allowLoopbackHTTP: Bool) {
        self.allowCrossOrigin = allowCrossOrigin
        self.allowLoopbackHTTP = allowLoopbackHTTP
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let url = request.url,
              AppUpdateManager.isAllowedUpdateURL(url, allowLoopbackHTTP: allowLoopbackHTTP) else {
            completionHandler(nil)
            return
        }

        if !allowCrossOrigin {
            // 清单固定地址，不跟随重定向，避免把清单信任边界转移到其他 origin。
            completionHandler(nil)
            return
        }

        if let sourceURL = task.originalRequest?.url, Self.sameOrigin(sourceURL, url) {
            completionHandler(request)
            return
        }

        // 跨 origin 下载仅允许 HTTPS，并重建请求以丢弃任何既有授权/Cookie/设备头。
        guard url.scheme?.lowercased() == "https" else {
            completionHandler(nil)
            return
        }
        var sanitized = URLRequest(url: url)
        sanitized.httpShouldHandleCookies = false
        sanitized.cachePolicy = .reloadIgnoringLocalCacheData
        completionHandler(sanitized)
    }

    private static func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        guard let left = URLComponents(url: lhs, resolvingAgainstBaseURL: false),
              let right = URLComponents(url: rhs, resolvingAgainstBaseURL: false),
              let leftHost = left.host?.lowercased(),
              let rightHost = right.host?.lowercased() else { return false }
        let leftScheme = left.scheme?.lowercased()
        let rightScheme = right.scheme?.lowercased()
        let leftPort = left.port ?? (leftScheme == "https" ? 443 : 80)
        let rightPort = right.port ?? (rightScheme == "https" ? 443 : 80)
        return leftScheme == rightScheme && leftHost == rightHost && leftPort == rightPort
    }
}

/// 在 ditto 前检查 ZIP 中央目录，而不是仅检查文件名字符串。
struct UpdateArchiveSecurityValidator {
    static let defaultMaxEntries = 10_000
    static let defaultMaxUncompressedFileBytes: UInt64 = 2 * 1024 * 1024 * 1024
    static let defaultMaxUncompressedTotalBytes: UInt64 = 2 * 1024 * 1024 * 1024

    struct Limits {
        var maxEntries: Int
        var maxUncompressedFileBytes: UInt64
        var maxUncompressedTotalBytes: UInt64
        var maxArchiveBytes: UInt64

        init(
            maxEntries: Int = UpdateArchiveSecurityValidator.defaultMaxEntries,
            maxUncompressedFileBytes: UInt64 = UpdateArchiveSecurityValidator.defaultMaxUncompressedFileBytes,
            maxUncompressedTotalBytes: UInt64 = UpdateArchiveSecurityValidator.defaultMaxUncompressedTotalBytes,
            maxArchiveBytes: UInt64 = UInt64(AppUpdateManager.maximumDownloadBytes)
        ) {
            self.maxEntries = maxEntries
            self.maxUncompressedFileBytes = maxUncompressedFileBytes
            self.maxUncompressedTotalBytes = maxUncompressedTotalBytes
            self.maxArchiveBytes = maxArchiveBytes
        }
    }

    private struct LocalVerification {
        let localOffset: Int
        let dataEnd: Int
    }

    static func validate(url: URL, limits: Limits = Limits()) throws {
        let data = try Data(contentsOf: url, options: [.mappedIfSafe])
        try validate(data: data, limits: limits)
    }

    static func validate(data: Data, limits: Limits = Limits()) throws {
        guard !data.isEmpty, data.count <= limits.maxArchiveBytes else {
            try reject("档案为空或超过下载上限")
        }

        let eocdOffset = try findEOCD(in: data)
        let diskNumber = try uint16(data, at: eocdOffset + 4)
        let centralDisk = try uint16(data, at: eocdOffset + 6)
        let entriesOnDisk = try uint16(data, at: eocdOffset + 8)
        let entryCount = try uint16(data, at: eocdOffset + 10)
        let centralSize32 = try uint32(data, at: eocdOffset + 12)
        let centralOffset32 = try uint32(data, at: eocdOffset + 16)

        guard diskNumber == 0, centralDisk == 0, entriesOnDisk == entryCount else {
            try reject("不支持分卷 ZIP")
        }
        guard entryCount > 0 else { try reject("空档案") }
        guard entryCount <= limits.maxEntries else { try reject("条目数量异常") }
        guard entryCount != UInt16.max,
              centralSize32 != UInt32.max,
              centralOffset32 != UInt32.max else {
            try reject("不支持 ZIP64")
        }
        if eocdOffset >= 20,
           (try? uint32(data, at: eocdOffset - 20)) == 0x0706_4b50 {
            try reject("不支持 ZIP64")
        }

        let centralOffset = Int(centralOffset32)
        let centralSize = Int(centralSize32)
        let centralEnd: Int
        do {
            centralEnd = try checkedAdd(centralOffset, centralSize, limit: eocdOffset)
        } catch {
            try reject("中央目录偏移异常")
        }
        guard centralOffset >= 0, centralSize >= 46, centralEnd == eocdOffset else {
            try reject("中央目录不完整或存在 ZIP64/异常偏移")
        }

        var cursor = centralOffset
        var seenPaths = Set<String>()
        var localRecords: [LocalVerification] = []
        localRecords.reserveCapacity(Int(entryCount))
        var totalUncompressed: UInt64 = 0

        for _ in 0..<Int(entryCount) {
            guard cursor <= centralEnd - 46,
                  try uint32(data, at: cursor) == 0x0201_4b50 else {
                try reject("中央目录记录损坏")
            }

            let flags = try uint16(data, at: cursor + 8)
            let method = try uint16(data, at: cursor + 10)
            let compressed32 = try uint32(data, at: cursor + 20)
            let uncompressed32 = try uint32(data, at: cursor + 24)
            let nameLength = Int(try uint16(data, at: cursor + 28))
            let extraLength = Int(try uint16(data, at: cursor + 30))
            let commentLength = Int(try uint16(data, at: cursor + 32))
            let externalAttributes = try uint32(data, at: cursor + 38)
            let localOffset32 = try uint32(data, at: cursor + 42)

            // 加密位、强加密位和加密中央目录位均拒绝。
            guard flags & 0x2041 == 0 else { try reject("不支持加密 ZIP") }
            guard method == 0 || method == 8 else { try reject("不支持的压缩方式") }
            guard compressed32 != UInt32.max, uncompressed32 != UInt32.max,
                  localOffset32 != UInt32.max else {
                try reject("不支持 ZIP64")
            }

            let nameStart = cursor + 46
            let extraStart = nameStart + nameLength
            let commentStart = extraStart + extraLength
            let nextCursor = commentStart + commentLength
            guard nameStart >= cursor,
                  extraStart >= nameStart,
                  commentStart >= extraStart,
                  nextCursor >= commentStart,
                  nextCursor <= centralEnd else {
                try reject("条目长度异常")
            }

            let nameData = data.subdata(in: nameStart..<extraStart)
            guard let rawName = String(data: nameData, encoding: .utf8) else {
                try reject("条目名称不是有效 UTF-8")
            }
            let normalizedPath = try validatePath(rawName)

            var extraCursor = extraStart
            let extraEnd = commentStart
            while extraCursor < extraEnd {
                guard extraCursor <= extraEnd - 4 else { try reject("扩展字段损坏") }
                let fieldID = try uint16(data, at: extraCursor)
                let fieldSize = Int(try uint16(data, at: extraCursor + 2))
                let fieldEnd = extraCursor + 4 + fieldSize
                guard fieldEnd <= extraEnd else { try reject("扩展字段长度异常") }
                if fieldID == 0x0001 { try reject("不支持 ZIP64 扩展") }
                extraCursor = fieldEnd
            }

            let mode = (externalAttributes >> 16) & 0xffff
            let fileType = mode & 0o170000
            if fileType != 0 && fileType != 0o100000 && fileType != 0o040000 {
                try reject("包含符号链接或特殊文件")
            }
            let isDirectoryName = rawName.hasSuffix("/")
            if isDirectoryName && fileType == 0o100000 {
                try reject("目录条目的 Unix 类型不一致")
            }
            if fileType == 0o040000 && !isDirectoryName {
                try reject("目录条目名称异常")
            }
            if isDirectoryName && uncompressed32 != 0 {
                try reject("目录条目声明了非零数据大小")
            }

            let compressed = UInt64(compressed32)
            let uncompressed = UInt64(uncompressed32)
            if method == 0 && compressed != uncompressed {
                try reject("stored 条目声明大小不一致")
            }
            guard uncompressed <= limits.maxUncompressedFileBytes else {
                try reject("单文件解压大小超过 2GB")
            }
            totalUncompressed = try addSizes(totalUncompressed, uncompressed)
            guard totalUncompressed <= limits.maxUncompressedTotalBytes else {
                try reject("总解压大小超过 2GB")
            }

            let duplicateKey = normalizedPath.precomposedStringWithCanonicalMapping.lowercased()
            guard seenPaths.insert(duplicateKey).inserted else {
                try reject("包含重复或规范化后冲突的路径")
            }

            let localOffset = Int(localOffset32)
            guard localOffset >= 0, localOffset + 30 <= centralOffset,
                  try uint32(data, at: localOffset) == 0x0403_4b50 else {
                try reject("本地文件头偏移异常")
            }
            let localFlags = try uint16(data, at: localOffset + 6)
            let localMethod = try uint16(data, at: localOffset + 8)
            let localCompressedSize = try uint32(data, at: localOffset + 18)
            let localUncompressedSize = try uint32(data, at: localOffset + 22)
            let localNameLength = Int(try uint16(data, at: localOffset + 26))
            let localExtraLength = Int(try uint16(data, at: localOffset + 28))
            guard localFlags == flags,
                  localMethod == method,
                  localCompressedSize == compressed32 || flags & 0x0008 != 0,
                  localUncompressedSize == uncompressed32 || flags & 0x0008 != 0 else {
                try reject("本地文件头与中央目录属性不一致")
            }
            let localNameStart = localOffset + 30
            let localExtraStart = localNameStart + localNameLength
            let dataStart = localExtraStart + localExtraLength
            guard localNameStart >= localOffset,
                  localExtraStart >= localNameStart,
                  dataStart >= localExtraStart,
                  dataStart <= centralOffset,
                  localNameStart + localNameLength <= centralOffset,
                  data.subdata(in: localNameStart..<(localNameStart + localNameLength)) == nameData else {
                try reject("本地文件头与中央目录路径不一致")
            }
            var localExtraCursor = localExtraStart
            while localExtraCursor < dataStart {
                guard localExtraCursor <= dataStart - 4 else { try reject("本地扩展字段损坏") }
                let fieldID = try uint16(data, at: localExtraCursor)
                let fieldSize = Int(try uint16(data, at: localExtraCursor + 2))
                let fieldEnd = localExtraCursor + 4 + fieldSize
                guard fieldEnd <= dataStart else { try reject("本地扩展字段长度异常") }
                if fieldID == 0x0001 { try reject("不支持 ZIP64 扩展") }
                localExtraCursor = fieldEnd
            }
            let dataEnd = dataStart + Int(compressed)
            guard dataEnd >= dataStart, dataEnd <= centralOffset else {
                try reject("压缩数据超出档案范围")
            }
            localRecords.append(LocalVerification(localOffset: localOffset, dataEnd: dataEnd))
            cursor = nextCursor
        }
        guard cursor == centralEnd else { try reject("中央目录长度与条目数不一致") }

        let sortedRecords = localRecords.sorted { $0.localOffset < $1.localOffset }
        var previousDataEnd = 0
        var previousLocalOffset = -1
        for record in sortedRecords {
            guard record.localOffset != previousLocalOffset,
                  record.localOffset >= previousDataEnd else {
                try reject("条目本地数据重叠或重复")
            }
            previousDataEnd = record.dataEnd
            previousLocalOffset = record.localOffset
        }
    }

    static func addSizes(_ lhs: UInt64, _ rhs: UInt64) throws -> UInt64 {
        let (result, overflow) = lhs.addingReportingOverflow(rhs)
        guard !overflow else { throw AppUpdateError.archiveRejected("声明大小溢出") }
        return result
    }

    private static func validatePath(_ name: String) throws -> String {
        guard !name.isEmpty else { try reject("空路径") }
        guard !name.hasPrefix("/") else { try reject("绝对路径") }
        guard !name.contains("\\") else { try reject("反斜杠路径") }
        guard name.range(of: #"^[A-Za-z]:"#, options: .regularExpression) == nil else {
            try reject("Windows 驱动器绝对路径")
        }
        guard !name.unicodeScalars.contains(where: { $0.value == 0 || $0.value < 0x20 || $0.value == 0x7f }) else {
            try reject("路径包含控制字符")
        }

        var path = name
        if path.hasSuffix("/") { path.removeLast() }
        guard !path.isEmpty else { try reject("根目录条目无效") }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            try reject("包含空路径段、. 或 ..")
        }
        return path
    }

    private static func findEOCD(in data: Data) throws -> Int {
        guard data.count >= 22 else { try reject("过短或无法解析") }
        let earliest = max(0, data.count - 22 - 65_535)
        var offset = data.count - 22
        while offset >= earliest {
            if (try? uint32(data, at: offset)) == 0x0605_4b50 {
                let commentLength = Int(try uint16(data, at: offset + 20))
                if offset + 22 + commentLength == data.count {
                    return offset
                }
            }
            if offset == 0 { break }
            offset -= 1
        }
        try reject("找不到 EOCD，可能是 ZIP64 或损坏档案")
    }

    private static func uint16(_ data: Data, at offset: Int) throws -> UInt16 {
        try readInteger(data, at: offset, as: UInt16.self)
    }

    private static func uint32(_ data: Data, at offset: Int) throws -> UInt32 {
        try readInteger(data, at: offset, as: UInt32.self)
    }

    private static func readInteger<T: FixedWidthInteger>(_ data: Data, at offset: Int, as type: T.Type) throws -> T {
        guard offset >= 0, offset <= data.count - MemoryLayout<T>.size else {
            throw AppUpdateError.archiveRejected("ZIP 字段越界")
        }
        let value = data.withUnsafeBytes { bytes in
            bytes.loadUnaligned(fromByteOffset: offset, as: T.self)
        }
        return T(littleEndian: value)
    }

    private static func checkedAdd(_ lhs: Int, _ rhs: Int, limit: Int) throws -> Int {
        let (result, overflow) = lhs.addingReportingOverflow(rhs)
        guard !overflow, result <= limit else {
            throw AppUpdateError.archiveRejected("ZIP 偏移溢出")
        }
        return result
    }

    private static func reject(_ reason: String) throws -> Never {
        throw AppUpdateError.archiveRejected(reason)
    }
}

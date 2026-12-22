import Foundation
import Observation

enum CloudSessionState: Equatable {
    case signedOut
    case restoring
    case signedIn
    /// Network, clock, disk or Keychain failure without proof that the
    /// session was revoked. Existing credentials are retained.
    case unavailable(String)
    case needsReauthentication(String)
}

enum CloudSessionCoordinatorError: LocalizedError {
    case notSignedIn
    case invalidResponse
    case refreshReplayDetected
    case server(String)

    var errorDescription: String? {
        switch self {
        case .notSignedIn: "请先登录 Aetheris 云端账户。"
        case .invalidResponse: "云端会话响应无效，请重新登录。"
        case .refreshReplayDetected: "检测到刷新令牌被重复使用，为保护账户已吊销会话，请重新登录。"
        case .server(let message): message
        }
    }
}

struct CloudDeviceRecord: Codable, Identifiable, Equatable {
    let id: String
    let name: String?
    let platform: String?
    let createdAt: String?
    let lastUsedAt: String?
    let current: Bool?
    let revokedAt: String?
}

/// Shared account/session state. All UI and model clients must use
/// `validAccessToken()` rather than reading the session file directly.
@MainActor
@Observable
final class CloudSessionCoordinator {
    static let shared = CloudSessionCoordinator()

    private(set) var user: CloudUser?
    private(set) var state: CloudSessionState = .signedOut
    private(set) var isBusy = false
    private(set) var message: String?
    private(set) var lastError: String?
    private(set) var devices: [CloudDeviceRecord] = []
    private(set) var passwordUpgradeRequired = false

    let baseURL: URL
    private let sessions: CloudSessionStore
    private let identityStore: CloudDeviceIdentityStore
    private let urlSession: URLSession
    private var credentials: CloudSessionCredentials?
    private var identity: CloudDeviceIdentity?
    private var refreshTask: Task<String, Error>?

    init(
        baseURL: URL? = nil,
        sessionStore: CloudSessionStore? = nil,
        identityStore: CloudDeviceIdentityStore? = nil,
        urlSession: URLSession = ConnectionPolicy.credentialedAPISession
    ) {
        self.baseURL = baseURL ?? (try? ConnectionPolicy.validateCloudBaseURL(
            UserDefaults.standard.string(forKey: "AetherisCloudBaseURL")
        )) ?? ConnectionPolicy.officialCloudURL
        self.sessions = sessionStore ?? CloudSessionStore()
        self.identityStore = identityStore ?? CloudDeviceIdentityStore()
        self.urlSession = urlSession
    }

    var isSignedIn: Bool { user != nil && credentials?.compatibilityAccessToken != nil }

    var credits: Int { user?.credits ?? 0 }
    var currentDeviceID: String? { identity?.deviceID.uuidString.lowercased() }

    // MARK: Restore / authentication

    func restore() async {
        guard !isBusy else { return }
        state = .restoring
        do {
            if let legacy = try sessions.migrateLegacyIfNeeded() {
                credentials = legacy
            } else {
                credentials = try sessions.read()
            }
            guard credentials?.compatibilityAccessToken != nil else {
                credentials = nil
                user = nil
                state = .signedOut
                return
            }
            let deviceIdentity = try identityStore.loadOrCreate()
            identity = deviceIdentity
            if credentials?.refreshToken == nil, credentials?.legacyToken != nil {
                try await exchangeLegacySession(identity: deviceIdentity)
            }
            if sessions.isAbsoluteExpired(credentials ?? CloudSessionCredentials()) {
                throw AetherisCloudError.unauthorized
            }
            try await fetchMe()
            state = .signedIn
        } catch let error as AetherisCloudError {
            if error.isTerminalAuthenticationFailure {
                signOutLocally(deleteIdentity: true)
            } else {
                lastError = SecurityRedactor.redact(error.localizedDescription)
                state = .unavailable(lastError ?? "")
            }
        } catch CloudSessionStoreError.legacyPlaintextPresent {
            lastError = "旧会话格式需要迁移，但当前文件无法识别。请重新登录；不会自动删除原文件。"
            state = .needsReauthentication(lastError ?? "")
        } catch {
            // Disk/Keychain/network failures are not proof of revocation.
            lastError = SecurityRedactor.redact(error.localizedDescription)
            state = .unavailable(lastError ?? "")
        }
    }

    func register(email: String, password: String, displayName: String?, inviteToken: String = "") async {
        await authenticate(path: "/v2/auth/register", body: [
            "email": normalizedEmail(email),
            "password": password,
            "displayName": displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            "inviteToken": inviteToken,
        ], requiresInvite: true)
    }

    func login(email: String, password: String) async {
        await authenticate(path: "/v2/auth/login", body: [
            "email": normalizedEmail(email),
            "password": password,
        ], requiresInvite: false)
    }

    private func authenticate(path: String, body: [String: String], requiresInvite: Bool) async {
        guard !isBusy else { return }
        if requiresInvite && body["inviteToken"]?.isEmpty == true {
            lastError = "请输入内测邀请码。"
            return
        }
        isBusy = true
        lastError = nil
        message = nil
        defer { isBusy = false }
        do {
            let identity = try identityStore.loadOrCreate()
            var payload = body
            payload["deviceID"] = identity.deviceID.uuidString.lowercased()
            payload["deviceName"] = Host.current().localizedName ?? "Mac"
            payload["platform"] = "macOS"
            payload["publicKey"] = identity.publicKeyBase64URL
            let request = try makeRequest(path: path, method: "POST", body: payload, bearer: nil, sign: false)
            let (data, response) = try await urlSession.data(for: request)
            let http = try Self.validate(response)
            guard (200..<300).contains(http.statusCode) else {
                throw try Self.httpError(status: http.statusCode, data: data)
            }
            let decoded = try JSONDecoder.cloud.decode(CloudAuthResponseV2.self, from: data)
            guard let user = decoded.user,
                  let access = decoded.accessToken ?? decoded.token,
                  let refresh = decoded.refreshToken else {
                throw CloudSessionCoordinatorError.invalidResponse
            }
            let now = Date()
            let credentials = CloudSessionCredentials(
                accessToken: access,
                refreshToken: refresh,
                deviceID: identity.deviceID.uuidString.lowercased(),
                accessExpiresAt: decoded.accessExpiresAt ?? now.addingTimeInterval(15 * 60),
                refreshExpiresAt: decoded.refreshExpiresAt ?? now.addingTimeInterval(30 * 24 * 3600),
                absoluteExpiresAt: decoded.sessionExpiresAt ?? now.addingTimeInterval(90 * 24 * 3600),
                legacyToken: nil
            )
            try sessions.save(credentials)
            self.identity = identity
            self.credentials = credentials
            self.user = decoded.user
            self.passwordUpgradeRequired = decoded.passwordUpgradeRequired ?? false
            self.state = .signedIn
            self.message = "已登录 Aetheris 云端"
        } catch {
            lastError = SecurityRedactor.redact(error.localizedDescription)
        }
    }

    private func exchangeLegacySession(identity: CloudDeviceIdentity) async throws {
        guard let legacy = credentials?.legacyToken else { return }
        let body: [String: String] = [
            "legacyToken": legacy,
            "deviceID": identity.deviceID.uuidString.lowercased(),
            "deviceName": Host.current().localizedName ?? "Mac",
            "platform": "macOS",
            "publicKey": identity.publicKeyBase64URL,
        ]
        let request = try makeRequest(
            path: "/v2/auth/device-exchange", method: "POST", body: body,
            bearer: nil, sign: false
        )
        let (data, response) = try await urlSession.data(for: request)
        let http = try Self.validate(response)
        guard (200..<300).contains(http.statusCode) else {
            throw try Self.httpError(status: http.statusCode, data: data)
        }
        let decoded = try JSONDecoder.cloud.decode(CloudAuthResponseV2.self, from: data)
        guard let access = decoded.accessToken ?? decoded.token,
              let refresh = decoded.refreshToken else {
            throw CloudSessionCoordinatorError.invalidResponse
        }
        let now = Date()
        let updated = CloudSessionCredentials(
            accessToken: access,
            refreshToken: refresh,
            deviceID: identity.deviceID.uuidString.lowercased(),
            accessExpiresAt: decoded.accessExpiresAt ?? now.addingTimeInterval(15 * 60),
            refreshExpiresAt: decoded.refreshExpiresAt ?? now.addingTimeInterval(30 * 24 * 3600),
            absoluteExpiresAt: decoded.sessionExpiresAt ?? now.addingTimeInterval(90 * 24 * 3600),
            legacyToken: nil
        )
        try sessions.save(updated)
        credentials = updated
        user = decoded.user
        passwordUpgradeRequired = decoded.passwordUpgradeRequired ?? true
    }

    // MARK: Access tokens / single-flight refresh

    func validAccessToken() async throws -> String {
        // 启动时 restore() 可能尚未完成；模型调用（尤其 Mission 路由器）
        // 不能因此把磁盘上仍有效的会话误判成未登录。这里只做本地读取，
        // 不触发 fetchMe；需要刷新时再走单飞刷新。
        if credentials == nil {
            if let legacy = try? sessions.migrateLegacyIfNeeded() {
                credentials = legacy
            } else {
                credentials = try? sessions.read()
            }
        }
        if let token = credentials?.accessToken {
            if let expires = credentials?.accessExpiresAt, expires.timeIntervalSinceNow <= 30 {
                return try await refreshingAccessToken()
            }
            return token
        }
        if let legacy = credentials?.legacyToken { return legacy }
        throw AetherisCloudError.unauthorized
    }

    private func refreshingAccessToken() async throws -> String {
        if let refreshTask { return try await refreshTask.value }
        guard let refresh = credentials?.refreshToken,
              let identity else {
            throw AetherisCloudError.unauthorized
        }
        let task = Task { [weak self] () async throws -> String in
            guard let self else { throw CloudSessionCoordinatorError.notSignedIn }
            return try await self.performRefresh(refreshToken: refresh, identity: identity)
        }
        refreshTask = task
        defer { refreshTask = nil }
        do {
            return try await task.value
        } catch let error as AetherisCloudError {
            if error.code == "refresh_reuse_detected" {
                await handleReplayOrRevocation(CloudSessionCoordinatorError.refreshReplayDetected)
            }
            throw error
        } catch let error as CloudSessionCoordinatorError {
            if case .refreshReplayDetected = error { await handleReplayOrRevocation(error) }
            throw error
        } catch {
            throw error
        }
    }

    private func performRefresh(refreshToken: String, identity: CloudDeviceIdentity) async throws -> String {
        let body = ["refreshToken": refreshToken]
        let request = try makeRequest(
            path: "/v2/auth/refresh", method: "POST", body: body,
            bearer: credentials?.accessToken, sign: true, identity: identity
        )
        let (data, response) = try await urlSession.data(for: request)
        let http = try Self.validate(response)
        if http.statusCode == 401 {
            let error = try Self.httpError(status: http.statusCode, data: data)
            if error.code == "refresh_reuse_detected" {
                throw CloudSessionCoordinatorError.refreshReplayDetected
            }
            throw error
        }
        guard (200..<300).contains(http.statusCode) else {
            throw try Self.httpError(status: http.statusCode, data: data)
        }
        let decoded = try JSONDecoder.cloud.decode(CloudAuthResponseV2.self, from: data)
        guard let access = decoded.accessToken ?? decoded.token,
              let newRefresh = decoded.refreshToken else {
            throw CloudSessionCoordinatorError.invalidResponse
        }
        let now = Date()
        let updated = CloudSessionCredentials(
            accessToken: access,
            refreshToken: newRefresh,
            deviceID: identity.deviceID.uuidString.lowercased(),
            accessExpiresAt: decoded.accessExpiresAt ?? now.addingTimeInterval(15 * 60),
            refreshExpiresAt: decoded.refreshExpiresAt ?? now.addingTimeInterval(30 * 24 * 3600),
            absoluteExpiresAt: decoded.sessionExpiresAt ?? credentials?.absoluteExpiresAt,
            legacyToken: nil
        )
        try sessions.save(updated)
        credentials = updated
        if let user = decoded.user { self.user = user }
        return access
    }

    private func handleReplayOrRevocation(_ error: Error) async {
        lastError = SecurityRedactor.redact(error.localizedDescription)
        state = .needsReauthentication(lastError ?? "")
        signOutLocally(deleteIdentity: true)
    }

    func authenticatedRequest(path: String, method: String = "GET", body: [String: Any]? = nil, sign: Bool = false) async throws -> URLRequest {
        let token = try await validAccessToken()
        let data = try body.map { try JSONSerialization.data(withJSONObject: $0) }
        var request = try makeRequest(
            path: path, method: method, rawBody: data,
            bearer: token, sign: sign, identity: identity
        )
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return request
    }

    // MARK: Logout / devices / account deletion

    func logout() async {
        if let refresh = credentials?.refreshToken, let identity {
            let body = ["refreshToken": refresh]
            if let request = try? makeRequest(
                path: "/v2/auth/logout", method: "POST", body: body,
                bearer: credentials?.accessToken, sign: true, identity: identity
            ) {
                _ = try? await urlSession.data(for: request)
            }
        } else if let token = credentials?.compatibilityAccessToken {
            var request = try? makeRequest(path: "/v1/auth/logout", method: "POST", body: Optional<[String: String]>.none, bearer: token, sign: false)
            request?.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if let request { _ = try? await urlSession.data(for: request) }
        }
        signOutLocally(deleteIdentity: true)
    }

    func fetchDevices() async throws {
        let request = try await authenticatedRequest(path: "/v2/devices")
        let (data, response) = try await urlSession.data(for: request)
        let http = try Self.validate(response)
        guard (200..<300).contains(http.statusCode) else {
            throw try Self.httpError(status: http.statusCode, data: data)
        }
        struct Response: Decodable { let devices: [CloudDeviceRecord] }
        devices = try JSONDecoder.cloud.decode(Response.self, from: data).devices
    }

    func revokeDevice(_ deviceID: String) async throws {
        let request = try await authenticatedRequest(
            path: "/v2/devices/\(deviceID)/revoke", method: "POST",
            body: ["deviceID": deviceID], sign: true
        )
        let (data, response) = try await urlSession.data(for: request)
        let http = try Self.validate(response)
        guard (200..<300).contains(http.statusCode) else {
            throw try Self.httpError(status: http.statusCode, data: data)
        }
        devices.removeAll { $0.id == deviceID }
    }

    func logoutAllDevices() async throws {
        let request = try await authenticatedRequest(
            path: "/v2/auth/logout-all", method: "POST", body: [:], sign: true
        )
        let (data, response) = try await urlSession.data(for: request)
        let http = try Self.validate(response)
        guard (200..<300).contains(http.statusCode) else {
            throw try Self.httpError(status: http.statusCode, data: data)
        }
        signOutLocally(deleteIdentity: true)
    }

    func deleteAccount(password: String) async throws {
        isBusy = true
        lastError = nil
        defer { isBusy = false }
        let request = try await authenticatedRequest(
            path: "/v2/account", method: "DELETE",
            body: ["password": password], sign: true
        )
        let (data, response) = try await urlSession.data(for: request)
        let http = try Self.validate(response)
        guard (200..<300).contains(http.statusCode) else {
            throw try Self.httpError(status: http.statusCode, data: data)
        }
        signOutLocally(deleteIdentity: true)
    }

    func presentError(_ error: Error) {
        lastError = SecurityRedactor.redact(error.localizedDescription)
    }

    func refreshCredits() async {
        guard credentials != nil else { return }
        do { try await fetchMe() } catch { lastError = SecurityRedactor.redact(error.localizedDescription) }
    }

    private func fetchMe() async throws {
        let token = try await validAccessToken()
        let path = "/v2/auth/me"
        let request = try makeRequest(path: path, method: "GET", body: Optional<[String: String]>.none, bearer: token, sign: false)
        let (data, response) = try await urlSession.data(for: request)
        let http = try Self.validate(response)
        if http.statusCode == 401 { throw AetherisCloudError.unauthorized }
        guard (200..<300).contains(http.statusCode) else {
            throw try Self.httpError(status: http.statusCode, data: data)
        }
        struct MeResponse: Decodable { let user: CloudUser }
        user = try JSONDecoder.cloud.decode(MeResponse.self, from: data).user
    }

    private func signOutLocally(deleteIdentity: Bool) {
        credentials = nil
        user = nil
        devices = []
        state = .signedOut
        do {
            try sessions.delete(includingDevicePrivateKey: deleteIdentity)
            if deleteIdentity { try identityStore.reset() }
        } catch {
            lastError = SecurityRedactor.redact(error.localizedDescription)
        }
        identity = deleteIdentity ? nil : identity
    }

    // MARK: Request construction

    private func makeRequest(
        path: String,
        method: String,
        body: [String: String]?,
        bearer: String?,
        sign: Bool,
        identity: CloudDeviceIdentity? = nil
    ) throws -> URLRequest {
        let data = try body.map { try JSONEncoder().encode($0) }
        return try makeRequest(path: path, method: method, rawBody: data, bearer: bearer, sign: sign, identity: identity)
    }

    private func makeRequest(
        path: String,
        method: String,
        rawBody: Data?,
        bearer: String?,
        sign: Bool,
        identity: CloudDeviceIdentity? = nil
    ) throws -> URLRequest {
        guard path.hasPrefix("/"), !path.contains("?"), !path.contains("#") else {
            throw CloudSessionCoordinatorError.invalidResponse
        }
        let url = baseURL.appendingPathComponent(path)
        _ = try ConnectionPolicy.origin(from: url)
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Aetheris/0.7.0 (macOS)", forHTTPHeaderField: "User-Agent")
        if let rawBody {
            request.httpBody = rawBody
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let bearer {
            try ConnectionPolicy.validateCredentialHeaderValue(bearer)
            request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        }
        if sign {
            guard let identity else { throw CloudSessionCoordinatorError.notSignedIn }
            let timestamp = Int64(Date().timeIntervalSince1970)
            let nonce = CloudDeviceAuth.randomNonce()
            let headers = try identity.authorizationHeaders(
                method: method, path: path, timestamp: timestamp, nonce: nonce, body: rawBody ?? Data()
            )
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        }
        return request
    }

    private func normalizedEmail(_ email: String) -> String {
        email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    nonisolated static func validate(_ response: URLResponse) throws -> HTTPURLResponse {
        guard let http = response as? HTTPURLResponse else { throw AetherisCloudError.invalidResponse }
        return http
    }

    nonisolated static func httpError(status: Int, data: Data) throws -> AetherisCloudError {
        let envelope = try? JSONDecoder().decode(CloudErrorEnvelope.self, from: data)
        let message = envelope?.error?.message ?? HTTPURLResponse.localizedString(forStatusCode: status)
        let code = envelope?.error?.code
        if status == 401, code == nil { return .unauthorized }
        return .http(status, message, code: code)
    }
}

private struct CloudAuthResponseV2: Decodable {
    let accessToken: String?
    let refreshToken: String?
    let token: String?
    let expiresAt: Date?
    let accessExpiresAt: Date?
    let refreshExpiresAt: Date?
    let sessionExpiresAt: Date?
    let user: CloudUser?
    let device: CloudDeviceRecord?
    let passwordUpgradeRequired: Bool?
}

private extension JSONDecoder {
    static var cloud: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            if let date = ISO8601DateFormatter().date(from: value) { return date }
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = fractional.date(from: value) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid ISO8601 date")
        }
        return decoder
    }
}

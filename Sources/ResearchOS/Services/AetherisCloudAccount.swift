import Foundation

struct CloudUser: Codable, Equatable {
    var id: String
    var email: String
    var displayName: String?
    var credits: Int
    var createdAt: String?
}

struct CloudErrorEnvelope: Codable {
    struct Detail: Codable { var code: String?; var message: String? }
    var error: Detail?
}

enum AetherisCloudError: LocalizedError, Equatable {
    case invalidConfiguration(String)
    case invalidResponse
    case http(Int, String, code: String?)
    case unauthorized

    var errorDescription: String? {
        switch self {
        case .invalidConfiguration(let message): message
        case .invalidResponse: "云端返回了无法识别的响应。"
        case .http(let status, let message, _): "云端请求失败（\(status)）：\(message)"
        case .unauthorized: "登录已失效，请重新登录。"
        }
    }

    var code: String? {
        if case .http(_, _, let code) = self { return code }
        if case .unauthorized = self { return "unauthorized" }
        return nil
    }

    /// Clock skew, transient signature/nonce failures and server 5xx must not
    /// destroy a recoverable session. Only explicit credential/device/family
    /// invalidation is terminal.
    var isTerminalAuthenticationFailure: Bool {
        guard case .http(let status, _, let code) = self else {
            if case .unauthorized = self { return true }
            return false
        }
        let terminalCodes: Set<String> = [
            "unauthorized", "invalid_credentials", "invalid_refresh_token",
            "refresh_reuse_detected", "session_expired", "device_revoked",
            "account_disabled", "legacy_sessions_disabled",
            "legacy_session_already_exchanged", "legacy_account_migration_required",
        ]
        if let code, terminalCodes.contains(code) { return true }
        guard status == 401 || status == 403 else { return false }
        return code == nil && status == 401
    }

    static func == (lhs: AetherisCloudError, rhs: AetherisCloudError) -> Bool {
        switch (lhs, rhs) {
        case (.invalidResponse, .invalidResponse), (.unauthorized, .unauthorized): true
        case (.invalidConfiguration(let a), .invalidConfiguration(let b)): a == b
        case (.http(let s1, let m1, let c1), .http(let s2, let m2, let c2)):
            s1 == s2 && m1 == m2 && c1 == c2
        default: false
        }
    }
}

/// Compatibility name retained for existing SwiftUI call sites. New code
/// should depend on `CloudSessionCoordinator` directly.
typealias AetherisCloudAccount = CloudSessionCoordinator

extension CloudSessionCoordinator {
    nonisolated static var defaultBaseURL: URL { ConnectionPolicy.officialCloudURL }

    var baseURLForDiagnostics: URL { baseURL }

    func fetchModelCatalog(session: URLSession = .shared) async throws -> [CloudModelDescriptor] {
        // 模型目录是公开能力，不依赖账户登录；跟随当前云端 API origin。
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/models"))
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Aetheris/0.7.0 (macOS)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        let http = try Self.validate(response)
        guard (200..<300).contains(http.statusCode) else {
            throw try Self.httpError(status: http.statusCode, data: data)
        }
        struct ModelCatalogResponse: Codable { var data: [CloudModelDescriptor] }
        return try JSONDecoder().decode(ModelCatalogResponse.self, from: data).data
    }
}

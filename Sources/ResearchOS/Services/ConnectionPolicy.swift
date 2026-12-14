import Foundation
import Darwin

enum ConnectionEnvironment: Equatable {
    case debug
    case release

    static var current: ConnectionEnvironment {
        #if DEBUG
        .debug
        #else
        .release
        #endif
    }
}

enum ConnectionTarget: Equatable {
    case model
    case account
    case update
    case download
    case generic
}

/// Scheme/host/port only. Paths and credentials never participate in origin
/// comparisons, and the default ports are normalized away.
struct ConnectionOrigin: Hashable, CustomStringConvertible {
    let scheme: String
    let host: String
    let port: Int?

    init?(url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              let host = Self.normalizedHost(components.host) else {
            return nil
        }
        guard scheme == "https" || scheme == "http" else { return nil }
        if let explicitPort = components.port, !(1...65_535).contains(explicitPort) {
            return nil
        }
        let defaultPort = scheme == "https" ? 443 : 80
        if let port = components.port, port != defaultPort {
            self.port = port
        } else {
            self.port = nil
        }
        self.scheme = scheme
        self.host = host
    }

    init?(rawValue: String) {
        guard let url = URL(string: rawValue) else { return nil }
        self.init(url: url)
    }

    var description: String {
        let renderedHost = host.contains(":") ? "[\(host)]" : host
        if let port {
            return "\(scheme)://\(renderedHost):\(port)"
        }
        return "\(scheme)://\(renderedHost)"
    }

    private static func normalizedHost(_ rawHost: String?) -> String? {
        guard var host = rawHost?.lowercased(), !host.isEmpty else { return nil }
        if host.hasPrefix("["), host.hasSuffix("]") {
            host.removeFirst()
            host.removeLast()
        }
        if host.hasSuffix("."), host != "." { host.removeLast() }
        guard !host.isEmpty,
              !host.contains("%"),
              host.unicodeScalars.allSatisfy({ !$0.properties.isWhitespace && !CharacterSet.controlCharacters.contains($0) }) else {
            return nil
        }
        return host
    }
}

enum ConnectionPolicyError: LocalizedError, Equatable {
    case invalidURL
    case unsupportedScheme
    case insecureHTTP
    case invalidPort
    case userInfoNotAllowed
    case queryNotAllowed
    case fragmentNotAllowed
    case controlCharacter
    case customEndpointNotAllowed
    case invalidCredentialHeader
    case redirectRejected
    case downgradeRejected

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            "连接地址无效，请检查主机、端口和 URL 格式。"
        case .unsupportedScheme:
            "仅支持 HTTPS，以及真实 loopback 主机上的 HTTP。"
        case .insecureHTTP:
            "公网连接必须使用 HTTPS；只有 localhost 和 127.0.0.0/8、::1 可使用明文 HTTP。"
        case .invalidPort:
            "连接端口无效；有效端口范围为 1–65535。"
        case .userInfoNotAllowed:
            "连接 URL 不能内嵌用户名或密码；请使用独立的凭据字段。"
        case .queryNotAllowed:
            "Base URL 不能包含查询参数。"
        case .fragmentNotAllowed:
            "连接 URL 不能包含 fragment。"
        case .controlCharacter:
            "连接地址或请求头包含不允许的控制字符。"
        case .customEndpointNotAllowed:
            "Release 版本只能使用官方 Aetheris 云端 origin；自定义端点仅可在 Debug 测试中使用。"
        case .invalidCredentialHeader:
            "凭据包含换行、控制字符或超过长度限制，已阻止发送。"
        case .redirectRejected:
            "重定向跨出了当前 origin，已按连接策略阻止。"
        case .downgradeRejected:
            "已阻止 HTTPS 到 HTTP 的重定向降级。"
        }
    }
}

enum ConnectionPolicy {
    static let officialCloudURL = URL(string: "https://aetheris-api.pages.dev")!
    static let officialCloudOrigin = ConnectionOrigin(url: officialCloudURL)!
    static let maximumURLLength = 8_192
    static let maximumCredentialHeaderLength = 16_384

    static let credentialedAPISession: URLSession = makeSession(
        configuration: .default,
        redirectMode: .denyAll
    )

    /// Headers that must never cross an origin boundary or survive a TLS
    /// downgrade. Matching is case-insensitive.
    static let credentialHeaderNames: Set<String> = [
        "authorization",
        "proxy-authorization",
        "x-api-key",
        "api-key",
        "api_key",
        "apikey",
        "x-auth-token",
        "x-access-token",
        "x-refresh-token",
        "cookie",
        "cookie2",
        "set-cookie",
        "x-aetheris-signature",
        "x-aetheris-device",
        "x-aetheris-device-id",
        "x-aetheris-device-key",
        "x-aetheris-device-signature",
        "x-aetheris-timestamp",
        "x-aetheris-nonce",
        "x-aetheris-session"
    ]

    static func origin(from url: URL) throws -> ConnectionOrigin {
        guard let origin = ConnectionOrigin(url: url) else {
            throw ConnectionPolicyError.invalidURL
        }
        return origin
    }

    static func origin(from rawValue: String) throws -> ConnectionOrigin {
        // Origin is intentionally scheme/host/port only: paths, queries and
        // fragments do not identify a security boundary. Full request URLs are
        // still checked by `validate` before use.
        guard !containsControlCharacter(rawValue),
              let components = URLComponents(string: rawValue),
              components.user == nil,
              components.password == nil,
              let url = components.url else {
            throw ConnectionPolicyError.invalidURL
        }
        return try origin(from: url)
    }

    @discardableResult
    static func validate(
        _ rawValue: String,
        target: ConnectionTarget = .model,
        environment: ConnectionEnvironment = .current,
        allowsQuery: Bool = false,
        allowsLoopbackHTTP: Bool? = nil,
        requiresOfficialCloud: Bool? = nil
    ) throws -> URL {
        guard !rawValue.isEmpty, rawValue.count <= maximumURLLength else {
            throw ConnectionPolicyError.invalidURL
        }
        // Check before trimming so a trailing newline cannot disappear quietly.
        guard !containsControlCharacter(rawValue) else {
            throw ConnectionPolicyError.controlCharacter
        }
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty,
              value.unicodeScalars.allSatisfy({ !$0.properties.isWhitespace }) else {
            throw ConnectionPolicyError.invalidURL
        }
        if !allowsQuery, value.contains("?") {
            throw ConnectionPolicyError.queryNotAllowed
        }
        if value.contains("#") {
            throw ConnectionPolicyError.fragmentNotAllowed
        }

        guard let components = URLComponents(string: value),
              let scheme = components.scheme?.lowercased(),
              let host = components.host,
              !host.isEmpty,
              let url = components.url else {
            throw ConnectionPolicyError.invalidURL
        }
        guard components.user == nil, components.password == nil else {
            throw ConnectionPolicyError.userInfoNotAllowed
        }
        if components.fragment != nil {
            throw ConnectionPolicyError.fragmentNotAllowed
        }
        if !allowsQuery, components.query != nil {
            throw ConnectionPolicyError.queryNotAllowed
        }
        if let port = components.port, !(1...65_535).contains(port) {
            throw ConnectionPolicyError.invalidPort
        }
        guard !containsControlCharacter(components.path),
              !containsControlCharacter(components.host ?? "") else {
            throw ConnectionPolicyError.controlCharacter
        }
        if let query = components.query, containsControlCharacter(query) {
            throw ConnectionPolicyError.controlCharacter
        }

        _ = try origin(from: url)
        let loopback = isLoopback(host)
        let allowHTTP = allowsLoopbackHTTP ?? (target != .update && target != .download)
        if scheme == "http" {
            guard loopback, allowHTTP else {
                throw ConnectionPolicyError.insecureHTTP
            }
        } else if scheme != "https" {
            throw ConnectionPolicyError.unsupportedScheme
        }

        let lockOfficialCloud = requiresOfficialCloud ?? (target == .account && environment == .release)
        if lockOfficialCloud {
            let requestOrigin = try origin(from: url)
            guard requestOrigin == officialCloudOrigin else {
                throw ConnectionPolicyError.customEndpointNotAllowed
            }
        }
        return url
    }

    static func validateCloudBaseURL(
        _ rawValue: String?,
        environment: ConnectionEnvironment = .current
    ) throws -> URL {
        if environment == .release {
            // A普通偏好设置 cannot redirect the release account client. Ignore
            // the override entirely instead of failing closed on stale debug
            // preferences left in the same defaults domain.
            return officialCloudURL
        }
        guard let rawValue, !rawValue.isEmpty else { return officialCloudURL }
        return try validate(
            rawValue,
            target: .account,
            environment: environment,
            allowsQuery: false,
            allowsLoopbackHTTP: true,
            requiresOfficialCloud: false
        )
    }

    static func validateCloudModelBaseURL(
        _ rawValue: String,
        environment: ConnectionEnvironment = .current
    ) throws -> URL {
        let url = try validate(
            rawValue,
            target: .model,
            environment: environment,
            allowsQuery: false,
            allowsLoopbackHTTP: true,
            requiresOfficialCloud: false
        )
        if environment == .release {
            guard try origin(from: url) == officialCloudOrigin else {
                throw ConnectionPolicyError.customEndpointNotAllowed
            }
        }
        return url
    }

    /// Returns true only for literal loopback hosts. DNS names such as
    /// localhost.example.com and non-loopback 127-like spellings are rejected.
    static func isLoopback(_ host: String) -> Bool {
        var normalized = host.lowercased()
        if normalized.hasPrefix("["), normalized.hasSuffix("]") {
            normalized.removeFirst()
            normalized.removeLast()
        }
        if normalized.hasSuffix("."), normalized != "." { normalized.removeLast() }
        if normalized == "localhost" { return true }
        guard !normalized.contains("%") else { return false }

        if normalized.contains(":") {
            var address = in6_addr()
            return inet_pton(AF_INET6, normalized, &address) == 1 &&
                withUnsafeBytes(of: &address) { bytes in
                    let values = bytes.bindMemory(to: UInt8.self)
                    return values[0..<15].allSatisfy { $0 == 0 } && values[15] == 1
                }
        }

        var address = in_addr()
        guard inet_pton(AF_INET, normalized, &address) == 1 else { return false }
        return withUnsafeBytes(of: &address) { bytes in
            bytes.bindMemory(to: UInt8.self)[0] == 127
        }
    }

    static func validateCredentialHeaderValue(_ value: String) throws {
        guard value.count <= maximumCredentialHeaderLength,
              !containsControlCharacter(value) else {
            throw ConnectionPolicyError.invalidCredentialHeader
        }
    }

    static func stripCredentialHeaders(from request: inout URLRequest) {
        guard let fields = request.allHTTPHeaderFields else { return }
        for name in fields.keys where credentialHeaderNames.contains(name.lowercased()) {
            request.setValue(nil, forHTTPHeaderField: name)
        }
    }

    static func strippingCredentialHeaders(from request: URLRequest) -> URLRequest {
        var copy = request
        stripCredentialHeaders(from: &copy)
        return copy
    }

    enum RedirectMode: Equatable {
        case denyAll
        case sameOrigin
        case sanitizeCrossOrigin
    }

    /// Validates and adapts a redirect proposal. `.denyAll` is the safe default
    /// for account/model API traffic. Download clients may opt into
    /// `.sanitizeCrossOrigin`; signed download queries are allowed.
    static func prepareRedirect(
        from originalRequest: URLRequest,
        to proposedRequest: URLRequest,
        mode: RedirectMode
    ) throws -> URLRequest {
        guard let sourceURL = originalRequest.url,
              let targetURL = proposedRequest.url else {
            throw ConnectionPolicyError.redirectRejected
        }
        let sourceOrigin = try origin(from: sourceURL)
        let proposedOrigin = try origin(from: targetURL)
        if sourceOrigin.scheme == "https", proposedOrigin.scheme == "http" {
            throw ConnectionPolicyError.downgradeRejected
        }
        let target = try validate(
            targetURL.absoluteString,
            target: .generic,
            environment: .debug,
            allowsQuery: true,
            allowsLoopbackHTTP: true,
            requiresOfficialCloud: false
        )
        let targetOrigin = try origin(from: target)

        // A URLSession proposal can be a fresh request with only URL/method
        // populated. Rebuild the inherited header set explicitly, never for
        // hop-by-hop or body framing fields and never overwriting fields the
        // proposal explicitly set.
        var merged = proposedRequest
        merged.url = target
        for (name, value) in originalRequest.allHTTPHeaderFields ?? [:]
        where shouldInheritRedirectHeader(name) &&
            merged.value(forHTTPHeaderField: name) == nil {
            merged.setValue(value, forHTTPHeaderField: name)
        }

        switch mode {
        case .denyAll:
            throw ConnectionPolicyError.redirectRejected
        case .sameOrigin:
            guard sourceOrigin == targetOrigin else {
                throw ConnectionPolicyError.redirectRejected
            }
            return merged
        case .sanitizeCrossOrigin:
            if sourceOrigin == targetOrigin { return merged }
            // Cross-origin downloads must remain on HTTPS even when the target
            // would otherwise be a permitted loopback HTTP URL.
            guard targetOrigin.scheme == "https" else {
                throw ConnectionPolicyError.insecureHTTP
            }
            stripCredentialHeaders(from: &merged)
            return merged
        }
    }

    private static func shouldInheritRedirectHeader(_ name: String) -> Bool {
        let ignored: Set<String> = [
            "host",
            "content-length",
            "connection",
            "proxy-connection",
            "transfer-encoding",
            "upgrade",
            "keep-alive",
            "te",
            "trailer"
        ]
        return !ignored.contains(name.lowercased())
    }

    static func makeSession(
        configuration: URLSessionConfiguration = .ephemeral,
        redirectMode: RedirectMode
    ) -> URLSession {
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        let delegate = SecureRedirectDelegate(mode: redirectMode)
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    private static func containsControlCharacter(_ value: String) -> Bool {
        value.unicodeScalars.contains { scalar in
            CharacterSet.controlCharacters.contains(scalar) ||
                scalar.value == 0x2028 || scalar.value == 0x2029
        }
    }
}

final class SecureRedirectDelegate: NSObject, URLSessionTaskDelegate {
    private let mode: ConnectionPolicy.RedirectMode

    init(mode: ConnectionPolicy.RedirectMode) {
        self.mode = mode
        super.init()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let source = task.currentRequest ?? task.originalRequest else {
            completionHandler(nil)
            return
        }
        do {
            completionHandler(try ConnectionPolicy.prepareRedirect(
                from: source,
                to: request,
                mode: mode
            ))
        } catch {
            // Cancelling the redirect is deliberate; do not log URL/user info.
            completionHandler(nil)
        }
    }
}

/// Centralized display/log sanitization. Callers must still avoid passing
/// request/response bodies in the first place; this is the last line of defense
/// for errors and diagnostic strings.
enum SecurityRedactor {
    static let defaultMaximumLength = 1_000

    static func redact(
        _ message: String,
        knownSecrets: [String] = [],
        maximumLength: Int = defaultMaximumLength
    ) -> String {
        guard maximumLength > 0 else { return "" }
        var result = message

        for secret in knownSecrets where !secret.isEmpty {
            // Literal replacement avoids regex escaping edge cases and never
            // interprets an arbitrary known secret as a regular expression.
            result = result.replacingOccurrences(of: secret, with: "[REDACTED]")
        }

        // If a developer ever introduces an invalid expression, fail closed:
        // returning the original input here would leak every secret field.
        guard let rules = compiledRules else {
            return "[REDACTED_INTERNAL_CONFIGURATION_ERROR]"
        }
        for rule in rules {
            let range = NSRange(result.startIndex..., in: result)
            result = rule.expression.stringByReplacingMatches(
                in: result,
                range: range,
                withTemplate: rule.template
            )
        }

        result = escapingControls(result)
        return limitLength(result, maximumLength: maximumLength)
    }

    struct RedactionPatternSpec {
        let name: String
        let pattern: String
        let template: String
    }

    private struct CompiledRedactionRule {
        let name: String
        let expression: NSRegularExpression
        let template: String
    }

    /// Called by tests so an invalid expression cannot silently ship.
    static func validatePatterns() throws {
        _ = try compilePatterns()
    }

    private static let patternSpecs: [RedactionPatternSpec] = [
        RedactionPatternSpec(
            name: "private-key",
            pattern: #"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----"#,
            template: "[REDACTED_PRIVATE_KEY]"
        ),
        RedactionPatternSpec(
            name: "bearer",
            pattern: #"(?i)\bBearer\s+[^\s,;\"'}]+"#,
            template: "Bearer [REDACTED]"
        ),
        RedactionPatternSpec(
            name: "jwt",
            pattern: #"\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b"#,
            template: "[REDACTED_JWT]"
        ),
        RedactionPatternSpec(
            name: "cookie-header",
            pattern: #"(?im)((?:set-cookie|cookie)\s*:\s*)[^\r\n]*"#,
            template: "$1[REDACTED]"
        ),
        RedactionPatternSpec(
            name: "password-line",
            pattern: #"(?im)((?:["']?(?:password|passwd|pwd)["']?\s*[:=]\s*["']?))[^\r\n]*"#,
            template: "$1[REDACTED]"
        ),
        RedactionPatternSpec(
            name: "token-fields",
            pattern: #"(?i)(["']?(?:refresh[_\s-]?token|access[_\s-]?token|id[_\s-]?token|auth[_\s-]?token|token)["']?\s*[:=]\s*["']?)([^\s"',;&]+)"#,
            template: "$1[REDACTED]"
        ),
        RedactionPatternSpec(
            name: "api-key-and-authorization-fields",
            pattern: #"(?i)(["']?(?:authorization|proxy-authorization|x-api-key|api[_\s-]?key|apikey|secret)["']?\s*[:=]\s*["']?)([^\s"',;&]+)"#,
            template: "$1[REDACTED]"
        ),
        RedactionPatternSpec(
            name: "aetheris-device-fields",
            pattern: #"(?i)(["']?x-aetheris-(?:signature|device|device-id|device-signature|timestamp|nonce|session)["']?\s*[:=]\s*["']?)([^\s"',;&]+)"#,
            template: "$1[REDACTED]"
        ),
        RedactionPatternSpec(
            name: "url-query-secrets",
            pattern: #"(?i)([?&](?:key|api_key|apikey|api-key|token|access_token|refresh_token|password|secret|signature)=)([^&\s\"'}]+)"#,
            template: "$1[REDACTED]"
        )
    ]

    private static func compilePatterns() throws -> [CompiledRedactionRule] {
        try patternSpecs.map { spec in
            let expression = try NSRegularExpression(pattern: spec.pattern)
            return CompiledRedactionRule(
                name: spec.name,
                expression: expression,
                template: spec.template
            )
        }
    }

    private static let compiledRules = try? compilePatterns()

    private static func escapingControls(_ value: String) -> String {
        var output = ""
        output.reserveCapacity(value.unicodeScalars.count)
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\n": output += "\\n"
            case "\r": output += "\\r"
            case "\t": output += "\\t"
            case "\u{8}": output += "\\b"
            case "\u{12}": output += "\\f"
            default:
                if CharacterSet.controlCharacters.contains(scalar) ||
                    scalar.value == 0x2028 || scalar.value == 0x2029 {
                    output += String(format: "\\u%04x", scalar.value)
                } else {
                    output.unicodeScalars.append(scalar)
                }
            }
        }
        return output
    }

    private static func limitLength(_ value: String, maximumLength: Int) -> String {
        guard value.count > maximumLength else { return value }
        let suffix = "…[TRUNCATED]"
        if maximumLength <= suffix.count {
            return String(value.prefix(maximumLength))
        }
        let prefix = String(value.prefix(maximumLength - suffix.count))
        return prefix + suffix
    }
}

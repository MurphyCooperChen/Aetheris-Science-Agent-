import Foundation
import WebKit

enum BrowserAddressCategory: String, Equatable, Sendable {
    case invalid
    case publicInternet
    case loopback
    case privateNetwork
    case linkLocal
    case metadata
    case unspecified
    case reserved
    case uniqueLocal
    case hostnameWithoutIPLiteral
}

struct BrowserIPInfo: Equatable, Sendable {
    let family: String
    let category: BrowserAddressCategory
    let isIPv4Mapped: Bool
}

enum BrowserURLPolicyError: LocalizedError, Equatable {
    case empty
    case invalid
    case unsupportedScheme(String)
    case missingTaskDirectory
    case fileOutsideTaskDirectory
    case remoteFileHost
    case fileNavigationFromWebContent

    var errorDescription: String? {
        switch self {
        case .empty:
            "网址不能为空。"
        case .invalid:
            "网址无效，请输入完整的 http(s) 地址或任务目录内的 file 地址。"
        case .unsupportedScheme(let scheme):
            "不允许打开 \(scheme) 链接；仅支持 http、https 和任务目录内的 file。"
        case .missingTaskDirectory:
            "当前没有任务目录，不能打开本地文件。"
        case .fileOutsideTaskDirectory:
            "只允许打开当前任务目录内的文件，已拒绝该 file 地址。"
        case .remoteFileHost:
            "不允许访问远程主机上的 file 地址。"
        case .fileNavigationFromWebContent:
            "网页内容不能导航或嵌入本地 file 地址。"
        }
    }
}

enum NavigationNetworkPolicyError: LocalizedError, Equatable {
    case invalidTarget
    case invalidDuration
    case blocked(host: String, category: BrowserAddressCategory)

    var errorDescription: String? {
        switch self {
        case .invalidTarget:
            "临时网络例外只适用于有效的 http(s) 主机和端口。"
        case .invalidDuration:
            "临时网络例外的有效期必须在 1 秒到 15 分钟之间。"
        case .blocked(let host, let category):
            "已阻止访问私网或保留地址 \(host)（\(category.rawValue)）。只有用户明确授权的目标主机、端口和发起站点可在有效期内访问。WebKit 仍可能无法拦截部分 WebSocket、DNS rebinding 或重定向。"
        }
    }
}

struct BrowserSiteOrigin: Hashable, Sendable {
    let scheme: String
    let host: String
    let port: Int

    init(scheme: String, host: String, port: Int) {
        self.scheme = scheme
        self.host = host
        self.port = port
    }

    init?(url: URL) {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let rawHost = url.host,
              !rawHost.isEmpty else { return nil }
        self.scheme = scheme
        self.host = BrowserURLPolicy.canonicalHost(rawHost)
        self.port = url.port ?? (scheme == "https" ? 443 : 80)
    }

    init?(securityOrigin: WKSecurityOrigin?) {
        guard let securityOrigin else { return nil }
        let origin = securityOrigin
        let scheme = origin.protocol.lowercased()
        if scheme == "file" {
            self.scheme = scheme
            self.host = ""
            self.port = 0
            return
        }
        guard scheme == "http" || scheme == "https", !origin.host.isEmpty else { return nil }
        self.scheme = scheme
        self.host = BrowserURLPolicy.canonicalHost(origin.host)
        self.port = origin.port > 0 ? origin.port : (scheme == "https" ? 443 : 80)
    }

    var canonical: String {
        let renderedHost = host.contains(":") ? "[\(host)]" : host
        return "\(scheme)://\(renderedHost):\(port)"
    }
}

struct BrowserNetworkException: Equatable, Sendable {
    let id: UUID
    let targetHost: String
    let targetPort: Int
    let sourceOrigin: BrowserSiteOrigin
    let expiresAt: Date
}

/// In-memory, fail-closed network exceptions. Nothing here is persisted: a new
/// policy, an app restart, mission change or explicit revoke restores denial.
struct NavigationNetworkPolicy {
    static let defaultDuration: TimeInterval = 300
    static let maximumDuration: TimeInterval = 900

    private var exceptions: [BrowserNetworkException] = []
    private let now: () -> Date

    init(now: @escaping () -> Date = Date.init) {
        self.now = now
    }

    var activeExceptions: [BrowserNetworkException] {
        exceptions.filter { $0.expiresAt > now() }
    }

    mutating func pruneExpired() {
        let current = now()
        exceptions.removeAll { $0.expiresAt <= current }
    }

    @discardableResult
    mutating func authorize(
        target url: URL,
        sourceOrigin: BrowserSiteOrigin? = nil,
        duration: TimeInterval = NavigationNetworkPolicy.defaultDuration
    ) throws -> UUID {
        guard duration >= 1, duration <= Self.maximumDuration else {
            throw NavigationNetworkPolicyError.invalidDuration
        }
        guard let origin = BrowserSiteOrigin(url: url),
              let host = url.host.map(BrowserURLPolicy.canonicalHost),
              !host.isEmpty else {
            throw NavigationNetworkPolicyError.invalidTarget
        }
        let source = sourceOrigin ?? origin
        let id = UUID()
        exceptions.append(BrowserNetworkException(
            id: id,
            targetHost: host,
            targetPort: origin.port,
            sourceOrigin: source,
            expiresAt: now().addingTimeInterval(duration)
        ))
        return id
    }

    mutating func revoke(id: UUID) {
        exceptions.removeAll { $0.id == id }
    }

    mutating func revokeAll() {
        exceptions.removeAll()
    }

    func validate(
        _ url: URL,
        sourceOrigin: BrowserSiteOrigin? = nil,
        isMainFrame: Bool = true
    ) throws {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let rawHost = url.host,
              !rawHost.isEmpty else {
            throw NavigationNetworkPolicyError.invalidTarget
        }

        let host = BrowserURLPolicy.canonicalHost(rawHost)
        let category = BrowserURLPolicy.addressClass(forHost: host)
        guard category != .publicInternet, category != .hostnameWithoutIPLiteral else {
            return
        }

        guard let target = BrowserSiteOrigin(url: url) else {
            throw NavigationNetworkPolicyError.invalidTarget
        }
        // Direct browser loads have no initiating frame. Treat them as
        // target-origin loads; cross-origin redirects/subresources must present
        // their actual source origin and therefore match a narrower grant.
        let effectiveSource = sourceOrigin ?? (isMainFrame ? target : nil)
        let current = now()
        let allowed = exceptions.contains { exception in
            exception.targetHost == host
                && exception.targetPort == target.port
                && exception.sourceOrigin == effectiveSource
                && exception.expiresAt > current
        }
        guard allowed else {
            throw NavigationNetworkPolicyError.blocked(host: host, category: category)
        }
    }

    func allows(_ url: URL, sourceOrigin: BrowserSiteOrigin? = nil, isMainFrame: Bool = true) -> Bool {
        (try? validate(url, sourceOrigin: sourceOrigin, isMainFrame: isMainFrame)) != nil
    }
}

enum BrowserPrivateNetworkContentRules {
    /// WebKit content rules are a best-effort resource filter. They cannot bind
    /// an exception to the full source scheme/port and do not cover every
    /// WebSocket or DNS-resolution path; the navigation policy remains primary.
    static let protectionLimitations = """
    仅能可靠识别 URL 中的 IP 字面量与 localhost；无法防止 DNS rebinding，\
    WebKit 也未向导航代理暴露所有子资源、WebSocket 和最终连接 IP。\
    内容规则中的来源限制最多使用站点 host，不能完整校验 scheme/端口。
    """

    static func json(exceptions: [BrowserNetworkException] = []) throws -> String {
        var triggers: [[String: Any]] = []
        let resourceTypes = ["image", "style-sheet", "script", "font", "raw", "media", "svg-document"]
        for pattern in blockedHostPatterns {
            triggers.append([
                "action": ["type": "block"],
                "trigger": [
                    "url-filter": pattern,
                    "resource-type": resourceTypes,
                ],
            ])
        }

        for exception in exceptions where exception.expiresAt > Date() {
            let hostPattern = NSRegularExpression.escapedPattern(for: exception.targetHost)
            let portPattern: String
            if exception.targetPort == 80 {
                portPattern = "(?::80)?"
            } else if exception.targetPort == 443 {
                portPattern = "(?::443)?"
            } else {
                portPattern = ":\(exception.targetPort)"
            }
            let filter = "^https?://(?:[^/@]*@)?\(hostPattern)\(portPattern)(?:[/?#]|$)"
            var trigger: [String: Any] = [
                "url-filter": filter,
                "resource-type": resourceTypes,
            ]
            // if-domain cannot encode scheme or port. It only narrows the
            // exception at the content-rule layer, never widens navigation.
            if !exception.sourceOrigin.host.isEmpty {
                trigger["if-domain"] = [exception.sourceOrigin.host]
            }
            triggers.append([
                "action": ["type": "ignore-previous-rules"],
                "trigger": trigger,
            ])
        }

        let data = try JSONSerialization.data(withJSONObject: triggers, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    private static let blockedHostPatterns = [
        "^https?://(?:[^/@]*@)?localhost(?::\\d+)?(?:[/?#]|$)",
        "^https?://(?:[^/@]*@)?127(?:\\.\\d{1,3}){3}(?::\\d+)?(?:[/?#]|$)",
        "^https?://(?:[^/@]*@)?10(?:\\.\\d{1,3}){3}(?::\\d+)?(?:[/?#]|$)",
        "^https?://(?:[^/@]*@)?192\\.168(?:\\.\\d{1,3}){2}(?::\\d+)?(?:[/?#]|$)",
        "^https?://(?:[^/@]*@)?172\\.(?:1[6-9]|2\\d|3[01])(?:\\.\\d{1,3}){2}(?::\\d+)?(?:[/?#]|$)",
        "^https?://(?:[^/@]*@)?169\\.254(?:\\.\\d{1,3}){2}(?::\\d+)?(?:[/?#]|$)",
        "^https?://(?:[^/@]*@)?0\\.0\\.0\\.0(?::\\d+)?(?:[/?#]|$)",
        "^https?://(?:[^/@]*@)?100\\.(?:6[4-9]|[7-9]\\d|1[01]\\d|12[0-7])(?:\\.\\d{1,3}){2}(?::\\d+)?(?:[/?#]|$)",
        "^https?://(?:[^/@]*@)?\\[::1\\](?::\\d+)?(?:[/?#]|$)",
        "^https?://(?:[^/@]*@)?\\[(?:fc|fd)[0-9a-f:]*\\](?::\\d+)?(?:[/?#]|$)",
        "^https?://(?:[^/@]*@)?\\[fe[89ab][0-9a-f]:[0-9a-f:]*\\](?::\\d+)?(?:[/?#]|$)",
    ]
}

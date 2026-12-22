import Foundation

/// 通用网页搜索：不依赖额外 API Key，优先使用 Bing 的公开 RSS 结果。
/// 学术检索仍走 `LiteratureSearchClient`（Crossref/PubMed），两者互补。
/// 所有结果只包含公开标题、链接与摘要；不抓取 Cookie 或登录态页面。
struct WebSearchResult: Equatable {
    let title: String
    let url: URL
    let snippet: String
}

enum WebSearchError: LocalizedError {
    case invalidQuery
    case unavailable(String)

    var errorDescription: String? {
        switch self {
        case .invalidQuery: "搜索词不能为空。"
        case .unavailable(let message): "网页搜索暂不可用：\(message)"
        }
    }
}

struct WebSearchClient {
    var session: URLSession = .shared
    var maxResults: Int = 8
    /// 中国大陆网络下 www.bing.com 可能被重置；cn.bing.com 通常可直连。
    var endpoints: [URL] = [
        URL(string: "https://cn.bing.com/search")!,
        URL(string: "https://www.bing.com/search")!,
    ]

    /// 暴露给旧循环与 Codex 新循环共用的工具声明，避免两条执行链能力不一致。
    static let toolDefinition = ModelToolDefinition(
        name: "web_search",
        description: "全网公开网页搜索（无需 API Key），返回标题、链接和摘要。用于文献以外的通用资料、机构页面、标准、新闻与技术资料；学术题录优先用 literature_search。需要阅读正文或操作知网等网站时，再用 browser_navigate/browser_snapshot。",
        parametersJSON: #"{"type":"object","properties":{"query":{"type":"string","maxLength":500,"description":"搜索关键词，建议具体并包含年份/机构/主题"},"count":{"type":"integer","minimum":1,"maximum":10,"default":6}},"required":["query"],"additionalProperties":false}"#
    )

    func search(query: String) async throws -> [WebSearchResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 500 else { throw WebSearchError.invalidQuery }
        let queryItems = [
            URLQueryItem(name: "q", value: trimmed),
            URLQueryItem(name: "format", value: "rss"),
            URLQueryItem(name: "count", value: String(min(maxResults, 15))),
            URLQueryItem(name: "setlang", value: "zh-hans"),
        ]
        var lastError = "搜索服务未响应"
        for endpoint in endpoints {
            guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else { continue }
            components.queryItems = queryItems
            guard let url = components.url else { continue }
            var request = URLRequest(url: url)
            request.timeoutInterval = 15
            request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
            request.setValue("application/rss+xml, application/xml, text/xml", forHTTPHeaderField: "Accept")

            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    lastError = "HTTP \(status)"
                    continue
                }
                let results = BingRSSParser.parse(data: data)
                if results.isEmpty {
                    lastError = "没有返回可解析的结果"
                    continue
                }
                return Array(results.prefix(maxResults))
            } catch {
                lastError = error.localizedDescription
            }
        }
        throw WebSearchError.unavailable("\(lastError)。可改用 browser_navigate 直接打开百度、知网或目标网站。")
    }
}

/// 极简 RSS 解析，仅读取 item/title/link/description，避免引入第三方依赖。
enum BingRSSParser {
    static func parse(data: Data) -> [WebSearchResult] {
        let parser = RSSParserDelegate()
        let xml = XMLParser(data: data)
        xml.delegate = parser
        xml.shouldProcessNamespaces = false
        xml.parse()
        return parser.items
    }
}

private final class RSSParserDelegate: NSObject, XMLParserDelegate {
    var items: [WebSearchResult] = []
    private var insideItem = false
    private var currentElement = ""
    private var title = ""
    private var link = ""
    private var descriptionText = ""

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        let name = elementName.lowercased()
        if name == "item" {
            insideItem = true
            title = ""; link = ""; descriptionText = ""
        }
        guard insideItem else { return }
        currentElement = name
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard insideItem else { return }
        switch currentElement {
        case "title": title += string
        case "link": link += string
        case "description": descriptionText += string
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        guard insideItem,
              let text = String(data: CDATABlock, encoding: .utf8) else { return }
        switch currentElement {
        case "title": title += text
        case "link": link += text
        case "description": descriptionText += text
        default: break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        guard elementName.lowercased() == "item", insideItem else { return }
        insideItem = false
        currentElement = ""
        let cleanTitle = Self.decodeHTML(title).trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSnippet = Self.decodeHTML(descriptionText)
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: link.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              !cleanTitle.isEmpty else { return }
        items.append(WebSearchResult(title: cleanTitle, url: url, snippet: String(cleanSnippet.prefix(600))))
    }

    private static func decodeHTML(_ text: String) -> String {
        guard let data = text.data(using: .utf8) else { return text }
        let options: [NSAttributedString.DocumentReadingOptionKey: Any] = [
            .documentType: NSAttributedString.DocumentType.html,
            .characterEncoding: String.Encoding.utf8.rawValue,
        ]
        if let attributed = try? NSAttributedString(data: data, options: options, documentAttributes: nil) {
            return attributed.string
        }
        return text
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
    }
}

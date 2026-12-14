import Foundation

struct LiteratureReference: Codable, Equatable, Identifiable {
    var id: UUID
    var title: String
    var authors: String
    var year: String
    var doi: String
    var venue: String
    var url: String
    var abstract: String

    init(
        id: UUID = UUID(),
        title: String,
        authors: String = "",
        year: String = "",
        doi: String = "",
        venue: String = "",
        url: String = "",
        abstract: String = ""
    ) {
        self.id = id
        self.title = title
        self.authors = authors
        self.year = year
        self.doi = doi
        self.venue = venue
        self.url = url
        self.abstract = abstract
    }

    var citationLine: String {
        var parts = [authors, year, title]
        if !venue.isEmpty { parts.append(venue) }
        if !doi.isEmpty { parts.append("DOI: \(doi)") }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

enum LiteratureSearchError: LocalizedError, Equatable {
    case invalidQuery(String)
    case http(Int)
    case invalidResponse
    case responseTooLarge
    case forbiddenRedirect
    case rateLimited(TimeInterval)

    var errorDescription: String? {
        switch self {
        case .invalidQuery(let message): "文献查询无效：\(message)"
        case .http(let status): "Crossref 请求失败（HTTP \(status)）。请稍后重试或检查网络。"
        case .invalidResponse: "Crossref 返回了无法解析的文献数据。"
        case .responseTooLarge: "Crossref 响应超过 4 MB，已停止读取。"
        case .forbiddenRedirect: "Crossref 重定向到了非允许主机，已拒绝。"
        case .rateLimited(let seconds): "Crossref 请求过于频繁，建议 \(Int(seconds)) 秒后重试。"
        }
    }
}

@MainActor
final class LiteratureSearchClient: NSObject, URLSessionTaskDelegate {
    private let session: URLSession
    private let maxResponseBytes = 4_000_000
    private let mailto = "research@aetheris.app"

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 20
            configuration.timeoutIntervalForResource = 25
            configuration.httpAdditionalHeaders = [
                "User-Agent": "Aetheris/0.6 (research workspace; https://aetheris.app; mailto:research@aetheris.app)"
            ]
            self.session = URLSession(configuration: configuration)
        }
        super.init()
    }

    func search(query: String, maxResults: Int = 8) async throws -> [LiteratureReference] {
        let cleaned = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.count <= 500 else {
            throw LiteratureSearchError.invalidQuery("查询词需为 1–500 字符")
        }
        guard (1...20).contains(maxResults) else {
            throw LiteratureSearchError.invalidQuery("返回条数需为 1–20")
        }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.crossref.org"
        components.path = "/works"
        components.queryItems = [
            URLQueryItem(name: "query", value: cleaned),
            URLQueryItem(name: "rows", value: String(maxResults)),
            URLQueryItem(name: "select", value: "DOI,title,author,published,issued,container-title,URL,abstract"),
            URLQueryItem(name: "mailto", value: mailto),
        ]
        guard let url = components.url else { throw LiteratureSearchError.invalidQuery("无法构造请求") }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (bytes, response) = try await session.bytes(for: request, delegate: self)
        guard let http = response as? HTTPURLResponse else { throw LiteratureSearchError.invalidResponse }
        if http.statusCode == 429 || http.statusCode >= 500 {
            let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
            throw LiteratureSearchError.rateLimited(retryAfter ?? 3)
        }
        guard (200..<300).contains(http.statusCode) else { throw LiteratureSearchError.http(http.statusCode) }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > maxResponseBytes { throw LiteratureSearchError.responseTooLarge }
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = object["message"] as? [String: Any],
              let items = message["items"] as? [[String: Any]] else {
            throw LiteratureSearchError.invalidResponse
        }
        return Self.normalize(items, maxResults: maxResults)
    }

    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let url = request.url,
              url.scheme == "https",
              url.host?.lowercased() == "api.crossref.org",
              url.path == "/works" else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    static func normalize(_ items: [[String: Any]], maxResults: Int) -> [LiteratureReference] {
        var seenDOI = Set<String>()
        var seenTitle = Set<String>()
        var results: [LiteratureReference] = []
        for item in items {
            let title = plainText(firstString(item["title"]))
            let doi = plainText(item["DOI"] as? String).lowercased()
            let titleKey = normalizedTitle(title)
            guard !title.isEmpty else { continue }
            if !doi.isEmpty {
                guard !seenDOI.contains(doi) else { continue }
                seenDOI.insert(doi)
            }
            // Deduplicate by DOI and normalized title. Missing DOI records
            // still participate in title deduplication.
            if !titleKey.isEmpty {
                guard !seenTitle.contains(titleKey) else { continue }
                seenTitle.insert(titleKey)
            }

            let authors = (item["author"] as? [[String: Any]] ?? []).prefix(8).map { author in
                let given = plainText(author["given"] as? String)
                let family = plainText(author["family"] as? String)
                return [given, family].filter { !$0.isEmpty }.joined(separator: " ")
            }.filter { !$0.isEmpty }.joined(separator: ", ")
            let venue = plainText(firstString(item["container-title"]))
            let year = publicationYear(item)
            let rawURL = plainText(item["URL"] as? String)
            let url = URL(string: rawURL).flatMap { value in
                (value.scheme == "https" || value.scheme == "http") ? value.absoluteString : ""
            } ?? (doi.isEmpty ? "" : "https://doi.org/\(doi)")
            let abstract = plainText(item["abstract"] as? String)
            results.append(LiteratureReference(
                title: title, authors: authors, year: year, doi: doi,
                venue: venue, url: url, abstract: abstract
            ))
            if results.count >= maxResults { break }
        }
        return results
    }

    private static func firstString(_ value: Any?) -> String {
        if let text = value as? String { return text }
        if let list = value as? [String] { return list.first ?? "" }
        return ""
    }

    private static func publicationYear(_ item: [String: Any]) -> String {
        for key in ["published", "issued"] {
            if let date = item[key] as? [String: Any],
               let parts = date["date-parts"] as? [[Int]],
               let year = parts.first?.first {
                return String(year)
            }
        }
        return ""
    }

    private static func normalizedTitle(_ title: String) -> String {
        title.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty && $0 != "and" }
            .joined()
    }

    static func plainText(_ raw: String?) -> String {
        guard var text = raw else { return "" }
        let entities: [String: String] = [
            "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"",
            "&#39;": "'", "&apos;": "'", "&nbsp;": " ",
        ]
        for (entity, value) in entities {
            text = text.replacingOccurrences(of: entity, with: value)
        }
        text = decodeNumericEntities(in: text, pattern: "&#([0-9]+);", radix: 10)
        text = decodeNumericEntities(in: text, pattern: "&#[xX]([0-9a-fA-F]+);", radix: 16)
        // Decode first so escaped markup such as &lt;b&gt; is removed too.
        text = text.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        return text.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static func decodeNumericEntities(in text: String, pattern: String, radix: Int) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        let matches = regex.matches(in: text, range: range)
        var result = text
        for match in matches.reversed() where match.numberOfRanges == 2 {
            guard let codeRange = Range(match.range(at: 1), in: result),
                  let code = Int(result[codeRange], radix: radix),
                  let scalar = UnicodeScalar(code),
                  let fullRange = Range(match.range, in: result) else { continue }
            result.replaceSubrange(fullRange, with: String(scalar))
        }
        return result
    }
}

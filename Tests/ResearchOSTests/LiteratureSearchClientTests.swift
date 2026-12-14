import XCTest
@testable import ResearchOS

@MainActor
final class LiteratureSearchClientTests: XCTestCase {
    override func tearDown() {
        LiteratureMockProtocol.reset()
        super.tearDown()
    }

    func testNormalizesAndDeduplicatesReferences() async throws {
        let items: [[String: Any]] = [
            [
                "DOI": "10.1002/ABC",
                "title": ["<i>Perovskite</i> &amp; catalysis"],
                "author": [["given": "Ada", "family": "Lovelace"], ["given": "Alan", "family": "Turing"]],
                "published": ["date-parts": [[2026, 2, 1]]],
                "container-title": ["Journal of Tests"],
                "URL": "https://api.crossref.org/works/10.1002/ABC",
                "abstract": "<p>An abstract &#39;quoted&#39;</p>",
            ],
            [
                "DOI": "10.1002/abc",
                "title": ["Duplicate DOI"],
            ],
            [
                "title": ["Perovskite and catalysis"],
                "author": [["family": "Duplicate Title"]],
            ],
            [
                "DOI": "10.1002/other",
                "title": ["Other"],
                "issued": ["date-parts": [[2024]]],
            ],
        ]
        let normalized = LiteratureSearchClient.normalize(items, maxResults: 8)
        XCTAssertEqual(normalized.count, 2)
        XCTAssertEqual(normalized.first?.title, "Perovskite & catalysis")
        XCTAssertEqual(normalized.first?.authors, "Ada Lovelace, Alan Turing")
        XCTAssertEqual(normalized.first?.year, "2026")
        XCTAssertEqual(normalized.first?.doi, "10.1002/abc")
        XCTAssertEqual(normalized.first?.abstract, "An abstract 'quoted'")
        XCTAssertEqual(normalized.last?.year, "2024")
    }

    func testSearchBuildsAllowedRequestAndParsesResponse() async throws {
        LiteratureMockProtocol.handler = { request in
            XCTAssertEqual(request.url?.scheme, "https")
            XCTAssertEqual(request.url?.host, "api.crossref.org")
            XCTAssertEqual(request.url?.path, "/works")
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
            XCTAssertEqual(components?.queryItems?.first(where: { $0.name == "query" })?.value, "perovskite stability")
            let data = try JSONSerialization.data(withJSONObject: [
                "message": ["items": [["DOI": "10.1/x", "title": ["A &lt;b&gt;Title&lt;/b&gt;"]]]]
            ])
            return try Self.response(request, status: 200, data: data)
        }
        let client = makeClient()
        let results = try await client.search(query: "perovskite stability", maxResults: 3)
        XCTAssertEqual(results.first?.title, "A Title")
        XCTAssertEqual(results.first?.doi, "10.1/x")
    }

    func testRedirectsAreLimitedToCrossrefWorks() async throws {
        let client = makeClient()
        func allows(_ url: String) -> Bool {
            var allowed = false
            client.urlSession(
                URLSession.shared,
                task: URLSessionTask(),
                willPerformHTTPRedirection: HTTPURLResponse(),
                newRequest: URLRequest(url: URL(string: url)!)
            ) { request in
                allowed = request != nil
            }
            return allowed
        }
        XCTAssertTrue(allows("https://api.crossref.org/works"))
        XCTAssertFalse(allows("https://api.crossref.org/works/10.1/x"))
        XCTAssertFalse(allows("https://api.crossref.org/other"))
        XCTAssertFalse(allows("https://example.com/works"))
        XCTAssertFalse(allows("http://api.crossref.org/works"))
    }

    func testInvalidQueryDoesNotSendRequest() async throws {
        LiteratureMockProtocol.handler = { _ in
            XCTFail("Request should not be sent")
            throw URLError(.badURL)
        }
        let client = makeClient()
        do {
            _ = try await client.search(query: "   ")
            XCTFail("Expected invalid query")
        } catch let error as LiteratureSearchError {
            guard case .invalidQuery = error else { return XCTFail("Wrong error") }
        }
        do {
            _ = try await client.search(query: String(repeating: "x", count: 501))
            XCTFail("Expected long query failure")
        } catch let error as LiteratureSearchError {
            guard case .invalidQuery = error else { return XCTFail("Wrong error") }
        }
    }

    func testHTTPAndInvalidJSONErrorsAreExplicit() async throws {
        LiteratureMockProtocol.handler = { request in
            try Self.response(request, status: 429, data: Data())
        }
        let client = makeClient()
        do {
            _ = try await client.search(query: "test")
            XCTFail("Expected HTTP error")
        } catch let error as LiteratureSearchError {
            if case .rateLimited = error { } else {
                XCTAssertEqual(error, .http(429))
            }
        }
        LiteratureMockProtocol.handler = { request in
            try Self.response(request, status: 200, data: Data("not json".utf8))
        }
        do {
            _ = try await client.search(query: "test")
            XCTFail("Expected invalid response")
        } catch let error as LiteratureSearchError {
            XCTAssertEqual(error, .invalidResponse)
        }
    }

    private func makeClient() -> LiteratureSearchClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LiteratureMockProtocol.self]
        return LiteratureSearchClient(session: URLSession(configuration: configuration))
    }

    private static func response(_ request: URLRequest, status: Int, data: Data) throws -> (HTTPURLResponse, Data) {
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        return (response, data)
    }
}

private final class LiteratureMockProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var _handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))? {
        get { lock.lock(); defer { lock.unlock() }; return _handler }
        set { lock.lock(); _handler = newValue; lock.unlock() }
    }

    static func reset() {
        lock.lock(); _handler = nil; lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

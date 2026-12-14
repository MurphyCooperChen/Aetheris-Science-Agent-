import XCTest
@testable import ResearchOS

@MainActor
final class CloudLegacyExchangeTests: XCTestCase {
    private var root: URL!
    private var vault: InMemoryExchangeCredentialVault!
    private var defaults: UserDefaults!
    private var defaultsSuiteName: String!
    private var sessions: CloudSessionStore!
    private var identityStore: CloudDeviceIdentityStore!
    private var urlSession: URLSession!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cloud-exchange-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        vault = InMemoryExchangeCredentialVault()
        defaultsSuiteName = "CloudLegacyExchangeTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsSuiteName)
        let directory = root.appendingPathComponent("ApplicationSupport", isDirectory: true)
        sessions = CloudSessionStore(directoryURL: directory, keychain: vault)
        identityStore = CloudDeviceIdentityStore(keychain: vault, defaults: defaults)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ExchangeStubURLProtocol.self]
        urlSession = URLSession(configuration: configuration)
        ExchangeStubURLProtocol.reset()
    }

    override func tearDownWithError() throws {
        urlSession.finishTasksAndInvalidate()
        if let defaultsSuiteName {
            defaults.removePersistentDomain(forName: defaultsSuiteName)
        }
        if let root { try? FileManager.default.removeItem(at: root) }
        ExchangeStubURLProtocol.reset()
        urlSession = nil
        identityStore = nil
        sessions = nil
        defaults = nil
        vault = nil
        root = nil
    }

    func testSuccessfulRestoreExchangesLegacyTokenAndPersistsOnlyNewCredentials() async throws {
        try saveLegacySession()
        let now = Date()
        ExchangeStubURLProtocol.handler = { request in
            if request.url?.path == "/v2/auth/device-exchange" {
                let body = try XCTUnwrap(self.requestJSON(request))
                XCTAssertEqual(body["legacyToken"] as? String, "legacy-token-synthetic")
                XCTAssertNotNil(body["publicKey"])
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                return try self.jsonResponse(request, status: 200, object: [
                    "accessToken": "at-new-access",
                    "refreshToken": "rt-new-refresh",
                    "tokenType": "Bearer",
                    "expiresIn": 900,
                    "expiresAt": ISO8601DateFormatter().string(from: now.addingTimeInterval(900)),
                    "refreshExpiresAt": ISO8601DateFormatter().string(from: now.addingTimeInterval(86_400)),
                    "sessionExpiresAt": ISO8601DateFormatter().string(from: now.addingTimeInterval(90 * 86_400)),
                    "passwordUpgradeRequired": true,
                    "user": self.userJSON(),
                ])
            }
            XCTAssertEqual(request.url?.path, "/v2/auth/me")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer at-new-access")
            return try self.jsonResponse(request, status: 200, object: ["user": self.userJSON()])
        }
        let coordinator = makeCoordinator()

        await coordinator.restore()

        XCTAssertEqual(coordinator.state, .signedIn)
        XCTAssertEqual(coordinator.user?.id, "user-1")
        let stored = try XCTUnwrap(sessions.read())
        XCTAssertEqual(stored.accessToken, "at-new-access")
        XCTAssertEqual(stored.refreshToken, "rt-new-refresh")
        XCTAssertNil(stored.legacyToken)
        let requests = ExchangeStubURLProtocol.requests
        XCTAssertEqual(requests.map(\.url?.path), ["/v2/auth/device-exchange", "/v2/auth/me"])
        let disk = try Data(contentsOf: sessions.sessionFileURL)
        XCTAssertFalse(String(data: disk, encoding: .utf8)?.contains("legacy-token-synthetic") ?? true)
    }

    func testTemporaryExchangeFailureKeepsLegacyTokenButDoesNotClaimSignedIn() async throws {
        try saveLegacySession()
        ExchangeStubURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/v2/auth/device-exchange")
            return try self.jsonResponse(request, status: 500, object: [
                "error": ["code": "internal_error", "message": "temporary"],
            ])
        }
        let coordinator = makeCoordinator()

        await coordinator.restore()

        guard case .needsReauthentication = coordinator.state else {
            return XCTFail("Expected retryable restore state, got \(coordinator.state)")
        }
        XCTAssertNil(coordinator.user)
        let stored = try XCTUnwrap(sessions.read())
        XCTAssertEqual(stored.legacyToken, "legacy-token-synthetic")
        XCTAssertNil(stored.accessToken)
        XCTAssertNil(stored.refreshToken)
    }

    func testTerminalAlreadyExchangedErrorSignsOutAndDeletesLocalCredentials() async throws {
        try saveLegacySession()
        ExchangeStubURLProtocol.handler = { request in
            try self.jsonResponse(request, status: 401, object: [
                "error": [
                    "code": "legacy_session_already_exchanged",
                    "message": "already exchanged",
                ],
            ])
        }
        let coordinator = makeCoordinator()

        await coordinator.restore()

        XCTAssertEqual(coordinator.state, .signedOut)
        XCTAssertNil(coordinator.user)
        XCTAssertNil(try sessions.read())
    }

    private func makeCoordinator() -> CloudSessionCoordinator {
        CloudSessionCoordinator(
            baseURL: URL(string: "https://aetheris-api.pages.dev")!,
            sessionStore: sessions,
            identityStore: identityStore,
            urlSession: urlSession
        )
    }

    private func saveLegacySession() throws {
        try sessions.save(CloudSessionCredentials(
            accessToken: nil,
            refreshToken: nil,
            deviceID: nil,
            accessExpiresAt: nil,
            refreshExpiresAt: nil,
            absoluteExpiresAt: Date().addingTimeInterval(86_400),
            legacyToken: "legacy-token-synthetic"
        ))
    }

    private func userJSON() -> [String: Any] {
        [
            "id": "user-1", "email": "legacy@example.com",
            "displayName": "Legacy", "credits": 11,
        ]
    }

    private func requestJSON(_ request: URLRequest) throws -> [String: Any] {
        let data: Data
        if let body = request.httpBody {
            data = body
        } else if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var mutable = Data()
            let bufferSize = 16_384
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
            defer { buffer.deallocate() }
            while stream.hasBytesAvailable {
                let count = stream.read(buffer, maxLength: bufferSize)
                if count > 0 { mutable.append(buffer, count: count) } else { break }
            }
            data = mutable
        } else {
            XCTFail("Missing HTTP body")
            throw NSError(domain: "CloudLegacyExchangeTests", code: 1)
        }
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func jsonResponse(
        _ request: URLRequest,
        status: Int,
        object: [String: Any]
    ) throws -> (HTTPURLResponse, Data) {
        let response = try XCTUnwrap(HTTPURLResponse(
            url: try XCTUnwrap(request.url),
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        ))
        return (response, try JSONSerialization.data(withJSONObject: object))
    }
}

@MainActor
private final class InMemoryExchangeCredentialVault: CredentialVault {
    var secrets: [CredentialReference: Data] = [:]

    func readSecret(_ reference: CredentialReference) throws -> Data? {
        secrets[reference]
    }

    func saveSecret(_ data: Data, for reference: CredentialReference) throws {
        secrets[reference] = data
    }

    func deleteSecret(_ reference: CredentialReference) throws {
        secrets.removeValue(forKey: reference)
    }
}

private final class ExchangeStubURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var _handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    private static var _requests: [URLRequest] = []

    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))? {
        get { lock.lock(); defer { lock.unlock() }; return _handler }
        set { lock.lock(); defer { lock.unlock() }; _handler = newValue }
    }

    static var requests: [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return _requests
    }

    static func reset() {
        lock.lock(); defer { lock.unlock() }
        _handler = nil
        _requests = []
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self._requests.append(request)
        let handler = Self._handler
        Self.lock.unlock()
        do {
            guard let handler else { throw NSError(domain: "ExchangeStub", code: 1) }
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

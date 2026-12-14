import XCTest
@testable import ResearchOS

final class ConnectionPolicyTests: XCTestCase {
    func testModelURLAllowsHTTPSAndLiteralLoopbackHTTP() throws {
        let allowed = [
            "https://api.example.com/v1",
            "https://api.example.com:443/v1",
            "http://localhost:11434/v1",
            "http://127.0.0.1:8080/v1",
            "http://127.0.0.2:11434/v1",
            "http://127.255.255.255/v1",
            "http://[::1]:11434/v1"
        ]
        for raw in allowed {
            XCTAssertNoThrow(try ModelEndpointPolicy.validate(baseURL: raw), raw)
        }
        XCTAssertTrue(ConnectionPolicy.isLoopback("localhost."))
        XCTAssertTrue(ConnectionPolicy.isLoopback("127.0.0.1"))
        XCTAssertTrue(ConnectionPolicy.isLoopback("::1"))
        XCTAssertFalse(ConnectionPolicy.isLoopback("localhost.example.com"))
        XCTAssertFalse(ConnectionPolicy.isLoopback("127.0.0.1.example.com"))
        XCTAssertFalse(ConnectionPolicy.isLoopback("127.1"))
        XCTAssertFalse(ConnectionPolicy.isLoopback("::2"))
        XCTAssertFalse(ConnectionPolicy.isLoopback("fe80::1%lo0"))
    }

    func testRejectsInsecureMalformedAndCredentialBearingURLs() {
        let rejected = [
            "http://api.example.com/v1",
            "ftp://api.example.com/v1",
            "file:///tmp/model",
            "javascript:alert(1)",
            "https://user:password@api.example.com/v1",
            "https://user@api.example.com/v1",
            "https://api.example.com/v1?api_key=secret",
            "https://api.example.com/v1#fragment",
            "https://api.example.com:0/v1",
            "https://api.example.com:65536/v1",
            "https://api.example.com:bad/v1",
            "https://api.example.com/v1\nAuthorization: Bearer injected",
            "https://api.example.com/v1\r\nX-Injected: yes",
            "https://api.example.com /v1",
            "https:///v1",
            "https://[fe80::1%en0]/v1"
        ]
        for raw in rejected {
            XCTAssertThrowsError(try ModelEndpointPolicy.validate(baseURL: raw), raw)
        }
    }

    func testOriginNormalizesDefaultPortAndIPv6() throws {
        let first = try ConnectionPolicy.origin(from: "https://API.Example.com:443/v1?ignored=1")
        let second = try ConnectionPolicy.origin(from: "https://api.example.com/other")
        XCTAssertEqual(first, second)
        XCTAssertEqual(first.description, "https://api.example.com")
        XCTAssertEqual(
            try ConnectionPolicy.origin(from: "http://[::1]:80/v1").description,
            "http://[::1]"
        )
        XCTAssertNotEqual(
            try ConnectionPolicy.origin(from: "https://api.example.com"),
            try ConnectionPolicy.origin(from: "https://api.example.com:8443")
        )
        XCTAssertNotEqual(
            try ConnectionPolicy.origin(from: "https://api.example.com"),
            try ConnectionPolicy.origin(from: "http://api.example.com")
        )
    }

    func testReleaseLocksAccountAndCloudModelOrigins() throws {
        let official = "https://aetheris-api.pages.dev"
        XCTAssertEqual(
            try ConnectionPolicy.validateCloudBaseURL(official, environment: .release),
            ConnectionPolicy.officialCloudURL
        )
        // Stale debug overrides are ignored, not honored, in release.
        XCTAssertEqual(
            try ConnectionPolicy.validateCloudBaseURL("https://evil.example", environment: .release),
            ConnectionPolicy.officialCloudURL
        )
        XCTAssertThrowsError(try ConnectionPolicy.validateCloudModelBaseURL(
            "https://evil.example/v1/relay",
            environment: .release
        ))
        XCTAssertThrowsError(try ConnectionPolicy.validate(
            "https://evil.example",
            target: .account,
            environment: .release
        ))
        XCTAssertNoThrow(try ConnectionPolicy.validateCloudBaseURL(
            "http://127.0.0.1:8787",
            environment: .debug
        ))
    }

    func testCredentialHeaderControlCharactersAreRejected() {
        XCTAssertNoThrow(try ConnectionPolicy.validateCredentialHeaderValue("sk-test-safe"))
        XCTAssertThrowsError(try ConnectionPolicy.validateCredentialHeaderValue("sk-test\r\nX-Injected: yes"))
        XCTAssertThrowsError(try ConnectionPolicy.validateCredentialHeaderValue(String(repeating: "x", count: 20_000)))
    }

    func testSameOriginRedirectRetainsHeadersAndCrossOriginStripsAllCredentials() throws {
        let source = try XCTUnwrap(URL(string: "https://api.example.com/v1/chat"))
        let sameTarget = try XCTUnwrap(URL(string: "https://api.example.com/v1/next"))
        let crossTarget = try XCTUnwrap(URL(string: "https://cdn.example.net/download?token=allowed-in-url-for-download"))
        let original = credentialedRequest(url: source)

        let same = try ConnectionPolicy.prepareRedirect(from: original, to: URLRequest(url: sameTarget), mode: .sameOrigin)
        XCTAssertEqual(same.value(forHTTPHeaderField: "Authorization"), "Bearer secret-access")
        XCTAssertEqual(same.value(forHTTPHeaderField: "x-api-key"), "secret-api-key")
        XCTAssertEqual(same.value(forHTTPHeaderField: "X-Harmless"), "keep-me")

        let cross = try ConnectionPolicy.prepareRedirect(
            from: original,
            to: URLRequest(url: crossTarget),
            mode: .sanitizeCrossOrigin
        )
        assertNoCredentialHeaders(cross)
        XCTAssertEqual(cross.value(forHTTPHeaderField: "X-Harmless"), "keep-me")
        XCTAssertEqual(cross.url?.query, "token=allowed-in-url-for-download")

        XCTAssertThrowsError(try ConnectionPolicy.prepareRedirect(
            from: original,
            to: URLRequest(url: crossTarget),
            mode: .sameOrigin
        ))
        XCTAssertThrowsError(try ConnectionPolicy.prepareRedirect(
            from: original,
            to: URLRequest(url: sameTarget),
            mode: .denyAll
        ))
    }

    func testHTTPSDowngradeAndCrossOriginHTTPRedirectAreRejected() throws {
        let source = try XCTUnwrap(URL(string: "https://api.example.com/v1"))
        let downgrade = try XCTUnwrap(URL(string: "http://api.example.com/v1"))
        let loopback = try XCTUnwrap(URL(string: "http://127.0.0.1:8080/download"))
        let request = credentialedRequest(url: source)
        XCTAssertThrowsError(try ConnectionPolicy.prepareRedirect(
            from: request,
            to: URLRequest(url: downgrade),
            mode: .sanitizeCrossOrigin
        ))
        XCTAssertThrowsError(try ConnectionPolicy.prepareRedirect(
            from: request,
            to: URLRequest(url: loopback),
            mode: .sanitizeCrossOrigin
        ))
    }

    func testSecurityRedactorCoversKnownSecretsFieldsAndLogInjection() {
        XCTAssertNoThrow(try SecurityRedactor.validatePatterns())
        let dynamicSecret = "dynamic-secret-value-918273"
        let input = """
        password=correct horse battery staple
        refresh_token=refresh-secret access_token: access-secret
        Authorization: Bearer abc.def.ghi
        Cookie: session=cookie-secret; other=value
        x-api-key: header-key-secret
        known=\(dynamicSecret)
        first line\r\nsecond line\tend
        """
        let result = SecurityRedactor.redact(input, knownSecrets: [dynamicSecret], maximumLength: 4_000)
        for secret in [
            "correct horse battery staple",
            "refresh-secret",
            "access-secret",
            "abc.def.ghi",
            "cookie-secret",
            "header-key-secret",
            dynamicSecret
        ] {
            XCTAssertFalse(result.contains(secret), "secret survived: \(secret)")
        }
        XCTAssertFalse(result.contains("\r"))
        XCTAssertFalse(result.contains("\n"))
        XCTAssertTrue(result.contains("\\r\\n"))
        XCTAssertTrue(result.contains("[REDACTED]"))

        let limited = SecurityRedactor.redact(String(repeating: "正文不应无限记录", count: 500), maximumLength: 80)
        XCTAssertLessThanOrEqual(limited.count, 80)
        XCTAssertTrue(limited.hasSuffix("[TRUNCATED]"))
    }

    private func credentialedRequest(url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("Bearer secret-access", forHTTPHeaderField: "Authorization")
        request.setValue("secret-api-key", forHTTPHeaderField: "x-api-key")
        request.setValue("secret-other-key", forHTTPHeaderField: "api-key")
        request.setValue("secret-cookie", forHTTPHeaderField: "Cookie")
        request.setValue("signature", forHTTPHeaderField: "X-Aetheris-Signature")
        request.setValue("device", forHTTPHeaderField: "X-Aetheris-Device")
        request.setValue("timestamp", forHTTPHeaderField: "X-Aetheris-Timestamp")
        request.setValue("nonce", forHTTPHeaderField: "X-Aetheris-Nonce")
        request.setValue("keep-me", forHTTPHeaderField: "X-Harmless")
        return request
    }

    private func assertNoCredentialHeaders(_ request: URLRequest, file: StaticString = #filePath, line: UInt = #line) {
        let names = (request.allHTTPHeaderFields ?? [:]).keys
        for name in names where ConnectionPolicy.credentialHeaderNames.contains(name.lowercased()) {
            XCTFail("credential header survived: \(name)", file: file, line: line)
        }
    }
}

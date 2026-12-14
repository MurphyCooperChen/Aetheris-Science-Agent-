import XCTest
import CryptoKit
@testable import ResearchOS

@MainActor
final class AppUpdateManagerTests: XCTestCase {
    override func tearDown() {
        UpdateMockURLProtocol.reset()
        super.tearDown()
    }

    func testV2SignatureBindsKeyIDVersionFileChecksumAndSize() throws {
        let key = Curve25519.Signing.PrivateKey()
        let otherKey = Curve25519.Signing.PrivateKey()
        let signer = try AppReleaseSigner(publicKeys: [
            "release-v1": key.publicKey.rawRepresentation,
            "release-v2": otherKey.publicKey.rawRepresentation,
        ])
        let manifest = makeManifest(version: "0.4.1", build: "4", keyID: "release-v1")
        let signed = try sign(manifest, key: key)
        XCTAssertNoThrow(try signer.verify(signed))

        let tamperedVersion = replacing(signed, version: "9.9.9")
        XCTAssertThrowsError(try signer.verify(tamperedVersion))
        XCTAssertThrowsError(try signer.verify(replacing(signed, build: "100")))
        XCTAssertThrowsError(try signer.verify(replacing(signed, file: "other.zip")))
        XCTAssertThrowsError(try signer.verify(replacing(signed, sha256: String(repeating: "b", count: 64))))
        XCTAssertThrowsError(try signer.verify(replacing(signed, size: 123456)))

        let tamperedKeyID = replacing(signed, keyID: "release-v2")
        XCTAssertThrowsError(try signer.verify(tamperedKeyID))
        let removedKeyID = AppReleaseManifest(
            version: signed.version, build: signed.build, minimumOS: signed.minimumOS,
            notes: signed.notes, file: signed.file, sha256: signed.sha256,
            signature: signed.signature, size: signed.size, publishedAt: signed.publishedAt
        )
        XCTAssertThrowsError(try signer.verify(removedKeyID))

        let unknownKeyID = replacing(signed, keyID: "unknown-key")
        do {
            try signer.verify(unknownKeyID)
            XCTFail("unknown keyID must fail")
        } catch AppUpdateError.unknownKeyID {
            // expected
        }
    }

    func testV1CompatibilityOnlyWithoutKeyIDOrReleaseV1() throws {
        let key = Curve25519.Signing.PrivateKey()
        let backup = Curve25519.Signing.PrivateKey()
        let signer = try AppReleaseSigner(publicKeys: [
            "release-v1": key.publicKey.rawRepresentation,
            "release-v2": backup.publicKey.rawRepresentation,
        ])

        for keyID in [nil, "release-v1"] {
            let unsigned = makeManifest(version: "0.4.1", build: "4", keyID: keyID)
            let signature = try key.signature(for: AppUpdateManager.v1SignaturePayload(unsigned))
            let signed = replacing(
                unsigned,
                signature: signature.base64EncodedString()
            )
            XCTAssertNoThrow(try signer.verify(signed), "V1 should remain accepted for \(String(describing: keyID))")
        }

        let unsignedBackup = makeManifest(version: "0.4.1", build: "4", keyID: "release-v2")
        let v1Signature = try backup.signature(for: AppUpdateManager.v1SignaturePayload(unsignedBackup))
        let legacyBackup = replacing(unsignedBackup, signature: v1Signature.base64EncodedString())
        XCTAssertThrowsError(try signer.verify(legacyBackup), "non-V1 key must not accept keyless V1 payload")

        let keyless = makeManifest(version: "0.4.1", build: "4", keyID: nil)
        let v2SignatureForKeyless = try key.signature(
            for: AppUpdateManager.v2SignaturePayload(keyless, keyID: "release-v1")
        )
        let keylessButV2 = replacing(keyless, signature: v2SignatureForKeyless.base64EncodedString())
        XCTAssertThrowsError(try signer.verify(keylessButV2))
    }

    func testExistingPublicV1ManifestVerifiesWithBundledReleaseKey() throws {
        let bundledPublicKey = try XCTUnwrap(Data(
            base64Encoded: "/UiAfXbqR0msNBGHwUFSPjbBVW4EIjH4aK0UzmvaRjA="
        ))
        let signer = try AppReleaseSigner(publicKeys: ["release-v1": bundledPublicKey])
        let manifest = AppReleaseManifest(
            version: "0.4.3",
            build: "5",
            minimumOS: "14.0",
            notes: nil,
            file: "LabCrew-0.4.3.zip",
            sha256: "9a1796797fb67124b7747fa44edad34b1110804c8e31fae54bf4b4f67fd066c7",
            signature: "FCzI7BgXv20Uw0LbeoN9Yi87Llt3A6DqlHZ+wzy7hM+hlYZiYcm9mXUTcT9/Xz4NaH898RL6xBQfCHsMnZ/pBA==",
            size: 3_476_316,
            publishedAt: "2026-12-07T09:50:19Z"
        )
        XCTAssertNil(manifest.keyID)
        XCTAssertNoThrow(try signer.verify(manifest))
    }

    func testLegacyManifestWithoutKeyIDDecodesAsNil() throws {
        let json = """
        {"version":"0.4.3","build":"5","file":"LabCrew.zip","sha256":"\
        \(String(repeating: "a", count: 64))","signature":"c2ln","size":123}
        """
        let manifest = try JSONDecoder().decode(AppReleaseManifest.self, from: Data(json.utf8))
        XCTAssertNil(manifest.keyID)
    }

    func testRejectsWrongPublicKeyAndMalformedSignature() throws {
        let signingKey = Curve25519.Signing.PrivateKey()
        let attackerKey = Curve25519.Signing.PrivateKey()
        let signer = try AppReleaseSigner(publicKeyData: attackerKey.publicKey.rawRepresentation)
        let manifest = makeManifest(version: "0.4.1", build: "4", keyID: "release-v1")
        let signature = try signingKey.signature(for: AppUpdateManager.v2SignaturePayload(manifest, keyID: "release-v1"))
        let signed = replacing(manifest, signature: signature.base64EncodedString())
        XCTAssertThrowsError(try signer.verify(signed))
        XCTAssertThrowsError(try signer.verify(replacing(signed, signature: "not-base64")))
    }

    func testFeedVerifiesSignatureBeforeAvailableAndComparesBuild() async throws {
        let signingKey = Curve25519.Signing.PrivateKey()
        let signer = try AppReleaseSigner(publicKeyData: signingKey.publicKey.rawRepresentation)
        let bundle = try makeVersionBundle(version: "0.4.1", build: "3")
        let manager = makeManager(signer: signer, bundle: bundle)

        for build in ["2", "3"] {
            UpdateMockURLProtocol.handler = { request in
                let manifest = try self.signedManifest(version: "0.4.1", build: build, key: signingKey)
                return try Self.response(request, manifest)
            }
            await manager.checkForUpdates()
            XCTAssertEqual(manager.state, .upToDate, "build \(build) must not be offered")
        }

        UpdateMockURLProtocol.handler = { request in
            let manifest = try self.signedManifest(version: "0.4.1", build: "0004", key: signingKey)
            return try Self.response(request, manifest)
        }
        await manager.checkForUpdates()
        guard case .available(let available) = manager.state else {
            return XCTFail("Expected build 4 to be available")
        }
        XCTAssertEqual(available.build, "0004")
    }

    func testRejectsHighVersionWithSameOrLowerBuildAndVersionDowngrade() async throws {
        let signingKey = Curve25519.Signing.PrivateKey()
        let signer = try AppReleaseSigner(publicKeyData: signingKey.publicKey.rawRepresentation)
        let bundle = try makeVersionBundle(version: "1.0.0", build: "10")
        let manager = makeManager(signer: signer, bundle: bundle)

        for (version, build) in [("9.9.9", "10"), ("9.9.9", "9"), ("0.9.0", "11")] {
            UpdateMockURLProtocol.handler = { request in
                let manifest = try self.signedManifest(version: version, build: build, key: signingKey)
                return try Self.response(request, manifest)
            }
            await manager.checkForUpdates()
            XCTAssertEqual(manager.state, .upToDate, "\(version) build \(build) must be blocked")
        }
    }

    func testRejectsZeroNonNumericAndOversizedBuildBeforeSignatureTrust() async throws {
        let signingKey = Curve25519.Signing.PrivateKey()
        let signer = try AppReleaseSigner(publicKeyData: signingKey.publicKey.rawRepresentation)
        let bundle = try makeVersionBundle(version: "1.0.0", build: "10")
        let manager = makeManager(signer: signer, bundle: bundle)

        for build in ["0", "000", "-1", "3x", "1.2", ""] {
            let manifest = makeManifest(version: "2.0.0", build: build, keyID: "release-v1")
            UpdateMockURLProtocol.handler = { request in
                try Self.response(request, manifest)
            }
            await manager.checkForUpdates()
            guard case .failed = manager.state else {
                return XCTFail("Invalid build \(build) should fail")
            }
        }

        let pathVersion = makeManifest(version: "../../outside", build: "99", keyID: "release-v1")
        UpdateMockURLProtocol.handler = { request in
            try Self.response(request, pathVersion)
        }
        await manager.checkForUpdates()
        guard case .failed = manager.state else {
            return XCTFail("version used as a filename must reject path separators")
        }
    }

    func testInstallAndDownloadRefuseReplayBeforeNetworkOrStaging() async throws {
        let signingKey = Curve25519.Signing.PrivateKey()
        let signer = try AppReleaseSigner(publicKeyData: signingKey.publicKey.rawRepresentation)
        let bundle = try makeVersionBundle(version: "1.0.0", build: "10")
        let manager = makeManager(signer: signer, bundle: bundle)
        let old = try signedManifest(version: "9.0.0", build: "10", key: signingKey)

        await manager.downloadAndVerify(old)
        guard case .failed(let message) = manager.state else {
            return XCTFail("same build download must fail")
        }
        XCTAssertTrue(message.contains("build"))

        let archive = FileManager.default.temporaryDirectory.appendingPathComponent("unused-\(UUID().uuidString).zip")
        manager.state = .ready(archive, old)
        XCTAssertThrowsError(try manager.installAndRestart(archiveURL: archive))
    }

    func testRejectsTamperedFeedBeforeShowingUpdate() async throws {
        let attackerKey = Curve25519.Signing.PrivateKey()
        let signer = try AppReleaseSigner(publicKeyData: attackerKey.publicKey.rawRepresentation)
        let bundle = try makeVersionBundle(version: "0.4.1", build: "3")
        let manager = makeManager(signer: signer, bundle: bundle)

        UpdateMockURLProtocol.handler = { request in
            let manifest = self.makeManifest(version: "9.9.9", build: "99", signature: "invalid")
            return try Self.response(request, manifest)
        }
        await manager.checkForUpdates()
        guard case .failed(let message) = manager.state else {
            return XCTFail("Expected signature failure")
        }
        XCTAssertTrue(message.contains("签名"))
    }

    func testManifestSizeAndOversizedManifestAreRejectedImmediately() async throws {
        let signingKey = Curve25519.Signing.PrivateKey()
        let signer = try AppReleaseSigner(publicKeyData: signingKey.publicKey.rawRepresentation)
        let bundle = try makeVersionBundle(version: "0.4.1", build: "3")
        let manager = makeManager(signer: signer, bundle: bundle)
        let tooLarge = makeManifest(
            version: "9.9.9", build: "99", keyID: "release-v1", size: Int(AppUpdateManager.maximumDownloadBytes + 1)
        )
        await manager.downloadAndVerify(tooLarge)
        guard case .failed(let message) = manager.state else {
            return XCTFail("oversized declared package must fail")
        }
        XCTAssertTrue(message.contains("300MB"))

        UpdateMockURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": String(AppUpdateManager.maximumManifestBytes + 1)]
            )!
            return (response, Data(repeating: 0x7b, count: AppUpdateManager.maximumManifestBytes + 1))
        }
        await manager.checkForUpdates()
        guard case .failed = manager.state else {
            return XCTFail("oversized manifest must fail")
        }
    }

    func testOversizedContentLengthAndStreamCancelAndRemoveTemporaryFile() async throws {
        let signingKey = Curve25519.Signing.PrivateKey()
        let signer = try AppReleaseSigner(publicKeyData: signingKey.publicKey.rawRepresentation)
        let bundle = try makeVersionBundle(version: "0.4.1", build: "3")
        let configuration = AppUpdateConfiguration(allowsCustomFeed: true, maximumDownloadBytes: 1024)
        let manager = makeManager(signer: signer, bundle: bundle, configuration: configuration)
        let manifest = try signedManifest(
            version: "0.4.1", build: "4", key: signingKey, size: 1024, sha256: String(repeating: "a", count: 64)
        )

        UpdateMockURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": "2048"]
            )!
            return (response, Data(repeating: 0, count: 2048))
        }
        await manager.downloadAndVerify(manifest)
        guard case .failed(let lengthMessage) = manager.state else {
            return XCTFail("Content-Length over limit must fail")
        }
        XCTAssertTrue(lengthMessage.contains("300MB"))

        UpdateMockURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": "1024"]
            )!
            return (response, Data(repeating: 0, count: 1025))
        }
        let before = try temporaryDownloadFiles()
        await manager.downloadAndVerify(manifest)
        guard case .failed(let streamMessage) = manager.state else {
            return XCTFail("stream over limit must fail")
        }
        XCTAssertTrue(streamMessage.contains("300MB"))
        let after = try temporaryDownloadFiles()
        XCTAssertEqual(before, after, "temporary downloads must be removed after cancellation")
    }

    func testReleaseConfigurationIgnoresStoredArbitraryFeed() async throws {
        let signingKey = Curve25519.Signing.PrivateKey()
        let signer = try AppReleaseSigner(publicKeyData: signingKey.publicKey.rawRepresentation)
        let bundle = try makeVersionBundle(version: "0.4.1", build: "3")
        let defaults = UserDefaults(suiteName: "update.release.feed.\(UUID().uuidString)")!
        defaults.set("https://evil.example.test/manifest.json", forKey: AppUpdateManager.feedURLKey)
        let configuration = AppUpdateConfiguration(allowsCustomFeed: false)
        let manager = makeManager(signer: signer, bundle: bundle, defaults: defaults, configuration: configuration)
        let official = "https://aetheris-updates.pages.dev/stable/manifest.json"
        XCTAssertEqual(manager.feedURLString, official)
        manager.feedURLString = "http://127.0.0.1:18795/manifest.json"
        XCTAssertEqual(manager.feedURLString, official)

        var requestedURL: URL?
        UpdateMockURLProtocol.handler = { request in
            requestedURL = request.url
            let manifest = try self.signedManifest(version: "0.4.1", build: "4", key: signingKey)
            return try Self.response(request, manifest)
        }
        await manager.checkForUpdates()
        XCTAssertEqual(requestedURL?.absoluteString, official)
        guard case .available = manager.state else {
            return XCTFail("official signed manifest should be accepted")
        }
    }

    func testUpdateSessionHeaderFilterRecognizesCredentials() {
        XCTAssertTrue(AppUpdateManager.isSensitiveCredentialHeader("Authorization"))
        XCTAssertTrue(AppUpdateManager.isSensitiveCredentialHeader("x-api-key"))
        XCTAssertTrue(AppUpdateManager.isSensitiveCredentialHeader("Cookie"))
        XCTAssertTrue(AppUpdateManager.isSensitiveCredentialHeader("X-Device-Signature"))
        XCTAssertFalse(AppUpdateManager.isSensitiveCredentialHeader("User-Agent"))
    }

    func testURLPolicyRejectsCredentialsAndPublicHTTP() {
        XCTAssertFalse(AppUpdateManager.isAllowedUpdateURL(
            URL(string: "https://user:secret@aetheris-updates.pages.dev/manifest.json")!,
            allowLoopbackHTTP: true
        ))
        XCTAssertFalse(AppUpdateManager.isAllowedUpdateURL(
            URL(string: "http://evil.example.test/manifest.json")!,
            allowLoopbackHTTP: true
        ))
        XCTAssertTrue(AppUpdateManager.isAllowedUpdateURL(
            URL(string: "http://127.0.0.1:18795/manifest.json")!,
            allowLoopbackHTTP: true
        ))
        XCTAssertFalse(AppUpdateManager.isAllowedUpdateURL(
            URL(string: "http://127.0.0.1:18795/manifest.json")!,
            allowLoopbackHTTP: false
        ))
    }

    func testUpdateFilePathsMustStayRelative() {
        XCTAssertTrue(AppUpdateManager.isSafeRelativeFile("LabCrew-0.4.2.zip"))
        XCTAssertTrue(AppUpdateManager.isSafeRelativeFile("packages/LabCrew.zip"))
        XCTAssertFalse(AppUpdateManager.isSafeRelativeFile("../secret.zip"))
        XCTAssertFalse(AppUpdateManager.isSafeRelativeFile("/tmp/secret.zip"))
        XCTAssertFalse(AppUpdateManager.isSafeRelativeFile("https://evil.example.com/LabCrew.zip"))
        XCTAssertFalse(AppUpdateManager.isSafeRelativeFile(""))
        XCTAssertFalse(AppUpdateManager.isSafeRelativeFile("a//b.zip"))
        XCTAssertFalse(AppUpdateManager.isSafeRelativeFile("a/./b.zip"))
        XCTAssertFalse(AppUpdateManager.isSafeRelativeFile("a\\b.zip"))
        XCTAssertFalse(AppUpdateManager.isSafeRelativeFile("%2e%2e/secret.zip"))
    }

    func testSuccessfulDownloadAndChecksumFailure() async throws {
        let signingKey = Curve25519.Signing.PrivateKey()
        let signer = try AppReleaseSigner(publicKeyData: signingKey.publicKey.rawRepresentation)
        let bundle = try makeVersionBundle(version: "1.0.0", build: "3")
        let support = FileManager.default.temporaryDirectory
            .appendingPathComponent("update-support-\(UUID().uuidString)", isDirectory: true)
        let configuration = AppUpdateConfiguration(allowsCustomFeed: true, applicationSupportDirectory: support)
        let manager = makeManager(signer: signer, bundle: bundle, configuration: configuration)
        let payload = Data("small signed update payload".utf8)
        let digest = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let manifest = try signedManifest(
            version: "1.0.0", build: "4", key: signingKey, size: payload.count, sha256: digest
        )

        UpdateMockURLProtocol.handler = { request in
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": String(payload.count)]
            )!
            return (response, payload)
        }
        await manager.downloadAndVerify(manifest)
        guard case .ready(let archive, let readyManifest) = manager.state else {
            return XCTFail("valid small package should reach ready, actual \(manager.state)")
        }
        XCTAssertEqual(readyManifest, manifest)
        XCTAssertTrue(FileManager.default.fileExists(atPath: archive.path))

        let wrongDigestManifest = try signedManifest(
            version: "1.0.0", build: "5", key: signingKey, size: payload.count,
            sha256: String(repeating: "b", count: 64)
        )
        await manager.downloadAndVerify(wrongDigestManifest)
        guard case .failed(let message) = manager.state else {
            return XCTFail("checksum mismatch must fail")
        }
        XCTAssertTrue(message.contains("SHA-256"))

        let wrongSizeManifest = try signedManifest(
            version: "1.0.0", build: "6", key: signingKey, size: payload.count + 1, sha256: digest
        )
        await manager.downloadAndVerify(wrongSizeManifest)
        guard case .failed(let sizeMessage) = manager.state else {
            return XCTFail("signed but incorrect package size must fail")
        }
        XCTAssertTrue(sizeMessage.contains("大小"))
        try? FileManager.default.removeItem(at: support)
    }

    func testManifestRedirectIsRejected() async throws {
        let signingKey = Curve25519.Signing.PrivateKey()
        let signer = try AppReleaseSigner(publicKeyData: signingKey.publicKey.rawRepresentation)
        let bundle = try makeVersionBundle(version: "1.0.0", build: "3")
        let manager = makeManager(signer: signer, bundle: bundle)
        var requestCount = 0
        UpdateMockURLProtocol.handler = { request in
            requestCount += 1
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 302, httpVersion: "HTTP/1.1",
                headerFields: ["Location": "https://evil.example.test/manifest.json"]
            )!
            return (response, Data())
        }
        await manager.checkForUpdates()
        guard case .failed = manager.state else {
            return XCTFail("manifest redirect must not be followed")
        }
        XCTAssertEqual(requestCount, 1)
    }

    func testCrossOriginDownloadRedirectStripsCredentialHeaders() async throws {
        let signingKey = Curve25519.Signing.PrivateKey()
        let signer = try AppReleaseSigner(publicKeyData: signingKey.publicKey.rawRepresentation)
        let bundle = try makeVersionBundle(version: "1.0.0", build: "3")
        let support = FileManager.default.temporaryDirectory
            .appendingPathComponent("redirect-support-\(UUID().uuidString)", isDirectory: true)
        let configuration = AppUpdateConfiguration(allowsCustomFeed: true, applicationSupportDirectory: support)
        let sensitiveHeaders: [AnyHashable: Any] = [
            "Authorization": "Bearer secret",
            "x-api-key": "secret-key",
            "Cookie": "session=secret",
            "X-Device-Signature": "secret-signature",
        ]
        let manager = makeManager(
            signer: signer, bundle: bundle, configuration: configuration, additionalHeaders: sensitiveHeaders
        )
        let payload = Data("redirected package".utf8)
        let digest = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let manifest = try signedManifest(
            version: "1.0.0", build: "4", key: signingKey, size: payload.count, sha256: digest
        )
        var redirectedRequest: URLRequest?
        UpdateMockURLProtocol.handler = { request in
            if request.url?.host == "127.0.0.1" {
                let response = HTTPURLResponse(
                    url: request.url!, statusCode: 302, httpVersion: "HTTP/1.1",
                    headerFields: ["Location": "https://cdn.example.test/package.zip"]
                )!
                return (response, Data())
            }
            redirectedRequest = request
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": String(payload.count)]
            )!
            return (response, payload)
        }

        await manager.downloadAndVerify(manifest)
        guard case .ready = manager.state else {
            return XCTFail("sanitized HTTPS download redirect should succeed: \(manager.state)")
        }
        let headers = try XCTUnwrap(redirectedRequest?.allHTTPHeaderFields)
        for name in ["Authorization", "x-api-key", "Cookie", "X-Device-Signature"] {
            XCTAssertNil(headers[name], "\(name) must not cross origins")
        }
        try? FileManager.default.removeItem(at: support)
    }

    func testAuthenticatedCheckSendsBearerAndUsesAccountChannel() async throws {
        let signingKey = Curve25519.Signing.PrivateKey()
        let signer = try AppReleaseSigner(publicKeyData: signingKey.publicKey.rawRepresentation)
        let bundle = try makeVersionBundle(version: "1.0.0", build: "3")
        let token = "at_\(String(repeating: "a", count: 43))"
        let manager = makeManager(
            signer: signer,
            bundle: bundle,
            updateAPIBaseURL: URL(string: "https://aetheris-api.pages.dev"),
            tokenProvider: { token }
        )
        var captured: URLRequest?
        UpdateMockURLProtocol.handler = { request in
            captured = request
            let manifest = try self.signedManifest(version: "1.1.0", build: "4", key: signingKey)
            return try Self.jsonResponse(request, UpdateCheckEnvelope(
                updateAvailable: true,
                channel: "stable",
                latestVersion: "1.1.0",
                latestBuild: "4",
                manifest: manifest
            ))
        }

        await manager.checkForUpdates()
        guard case .available(let available) = manager.state else {
            return XCTFail("authenticated channel should offer 1.1.0, actual \(manager.state)")
        }
        XCTAssertEqual(available.build, "4")
        XCTAssertTrue(manager.lastCheckUsedAccountChannel)
        XCTAssertEqual(captured?.value(forHTTPHeaderField: "Authorization"), "Bearer \(token)")
        let components = try XCTUnwrap(URLComponents(url: try XCTUnwrap(captured?.url), resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.path, "/v2/updates/check")
        XCTAssertEqual(components.queryItems?.first { $0.name == "channel" }?.value, "stable")
        XCTAssertEqual(components.queryItems?.first { $0.name == "currentVersion" }?.value, "1.0.0")
        XCTAssertEqual(components.queryItems?.first { $0.name == "build" }?.value, "3")
    }

    func testBetaChannelMapsToAuthenticatedBetaCheck() async throws {
        let signingKey = Curve25519.Signing.PrivateKey()
        let signer = try AppReleaseSigner(publicKeyData: signingKey.publicKey.rawRepresentation)
        let bundle = try makeVersionBundle(version: "1.0.0", build: "3", channel: "beta")
        let manager = makeManager(
            signer: signer,
            bundle: bundle,
            updateAPIBaseURL: URL(string: "https://aetheris-api.pages.dev"),
            tokenProvider: { "at_\(String(repeating: "b", count: 43))" }
        )
        var requestedChannel: String?
        UpdateMockURLProtocol.handler = { request in
            let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)
            requestedChannel = components?.queryItems?.first { $0.name == "channel" }?.value
            let manifest = try self.signedManifest(version: "2.0.0", build: "20", key: signingKey)
            return try Self.jsonResponse(request, UpdateCheckEnvelope(
                updateAvailable: true,
                channel: "beta",
                latestVersion: "2.0.0",
                latestBuild: "20",
                manifest: manifest
            ))
        }

        await manager.checkForUpdates()
        XCTAssertEqual(manager.channel, "beta")
        XCTAssertEqual(requestedChannel, "beta")
        guard case .available = manager.state else {
            return XCTFail("beta channel should offer 2.0.0, actual \(manager.state)")
        }
    }

    func testSignedOutFallsBackToPublicFeed() async throws {
        let signingKey = Curve25519.Signing.PrivateKey()
        let signer = try AppReleaseSigner(publicKeyData: signingKey.publicKey.rawRepresentation)
        let bundle = try makeVersionBundle(version: "1.0.0", build: "3")
        let manager = makeManager(
            signer: signer,
            bundle: bundle,
            updateAPIBaseURL: URL(string: "https://aetheris-api.pages.dev"),
            tokenProvider: { nil }
        )
        var requestedURL: URL?
        UpdateMockURLProtocol.handler = { request in
            requestedURL = request.url
            let manifest = try self.signedManifest(version: "1.1.0", build: "4", key: signingKey)
            return try Self.response(request, manifest)
        }

        await manager.checkForUpdates()
        XCTAssertFalse(manager.lastCheckUsedAccountChannel)
        XCTAssertEqual(requestedURL?.host, AppUpdateManager.officialUpdateHost)
        XCTAssertNil(UpdateMockURLProtocol.lastRequest?.value(forHTTPHeaderField: "Authorization"))
        guard case .available = manager.state else {
            return XCTFail("public signed manifest should still be accepted")
        }
    }

    func testEmptyAccountChannelFallsBackToPublicFeed() async throws {
        let signingKey = Curve25519.Signing.PrivateKey()
        let signer = try AppReleaseSigner(publicKeyData: signingKey.publicKey.rawRepresentation)
        let bundle = try makeVersionBundle(version: "1.0.0", build: "3", channel: "dev")
        let manager = makeManager(
            signer: signer,
            bundle: bundle,
            updateAPIBaseURL: URL(string: "https://aetheris-api.pages.dev"),
            tokenProvider: { "at_\(String(repeating: "f", count: 43))" }
        )
        var paths: [String] = []
        UpdateMockURLProtocol.handler = { request in
            let path = request.url?.path ?? ""
            paths.append(path)
            if path == "/v2/updates/check" {
                return try Self.jsonResponse(request, EmptyUpdateCheckEnvelope(
                    updateAvailable: false,
                    channel: "beta",
                    latestVersion: nil,
                    latestBuild: nil,
                    manifest: nil
                ))
            }
            let manifest = try self.signedManifest(version: "1.1.0", build: "4", key: signingKey)
            return try Self.response(request, manifest)
        }

        await manager.checkForUpdates()
        XCTAssertEqual(paths, ["/v2/updates/check", "/dev/manifest.json"])
        XCTAssertFalse(manager.lastCheckUsedAccountChannel)
        guard case .available = manager.state else {
            return XCTFail("empty account channel should fall back to the public dev feed")
        }
    }

    func testAuthenticatedEndpointFailureFallsBackToPublicFeed() async throws {
        let signingKey = Curve25519.Signing.PrivateKey()
        let signer = try AppReleaseSigner(publicKeyData: signingKey.publicKey.rawRepresentation)
        let bundle = try makeVersionBundle(version: "1.0.0", build: "3")
        let manager = makeManager(
            signer: signer,
            bundle: bundle,
            updateAPIBaseURL: URL(string: "https://aetheris-api.pages.dev"),
            tokenProvider: { "at_\(String(repeating: "c", count: 43))" }
        )
        var paths: [String] = []
        UpdateMockURLProtocol.handler = { request in
            let path = request.url?.path ?? ""
            paths.append(path)
            if path == "/v2/updates/check" {
                let response = HTTPURLResponse(
                    url: request.url!, statusCode: 503, httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                )!
                return (response, Data(#"{"error":{"code":"temporarily_unavailable"}}"#.utf8))
            }
            let manifest = try self.signedManifest(version: "1.1.0", build: "4", key: signingKey)
            return try Self.response(request, manifest)
        }

        await manager.checkForUpdates()
        XCTAssertEqual(paths, ["/v2/updates/check", "/stable/manifest.json"])
        XCTAssertFalse(manager.lastCheckUsedAccountChannel)
        guard case .available = manager.state else {
            return XCTFail("fallback public feed should still offer 1.1.0")
        }
    }

    func testAuthenticatedManifestStillRequiresValidSignature() async throws {
        let signingKey = Curve25519.Signing.PrivateKey()
        let signer = try AppReleaseSigner(publicKeyData: signingKey.publicKey.rawRepresentation)
        let bundle = try makeVersionBundle(version: "1.0.0", build: "3")
        let manager = makeManager(
            signer: signer,
            bundle: bundle,
            updateAPIBaseURL: URL(string: "https://aetheris-api.pages.dev"),
            tokenProvider: { "at_\(String(repeating: "d", count: 43))" }
        )
        UpdateMockURLProtocol.handler = { request in
            if request.url?.path == "/v2/updates/check" {
                let tampered = self.makeManifest(version: "9.9.9", build: "99", signature: "invalid")
                return try Self.jsonResponse(request, UpdateCheckEnvelope(
                    updateAvailable: true,
                    channel: "stable",
                    latestVersion: "9.9.9",
                    latestBuild: "99",
                    manifest: tampered
                ))
            }
            let tampered = self.makeManifest(version: "9.9.9", build: "99", signature: "invalid")
            return try Self.response(request, tampered)
        }

        await manager.checkForUpdates()
        guard case .failed(let message) = manager.state else {
            return XCTFail("invalid signature must not be trusted, actual \(manager.state)")
        }
        XCTAssertTrue(message.contains("签名"))
    }

    func testAuthenticatedDownloadSendsBearerAndKeepsChecksumVerification() async throws {
        let signingKey = Curve25519.Signing.PrivateKey()
        let signer = try AppReleaseSigner(publicKeyData: signingKey.publicKey.rawRepresentation)
        let bundle = try makeVersionBundle(version: "1.0.0", build: "3")
        let token = "at_\(String(repeating: "e", count: 43))"
        let support = FileManager.default.temporaryDirectory
            .appendingPathComponent("update-auth-support-\(UUID().uuidString)", isDirectory: true)
        let configuration = AppUpdateConfiguration(
            allowsCustomFeed: true, applicationSupportDirectory: support
        )
        let manager = makeManager(
            signer: signer,
            bundle: bundle,
            configuration: configuration,
            updateAPIBaseURL: URL(string: "https://aetheris-api.pages.dev"),
            tokenProvider: { token }
        )
        let payload = Data("authenticated update payload".utf8)
        let digest = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let manifest = try signedManifest(
            version: "1.1.0", build: "4", key: signingKey, size: payload.count, sha256: digest
        )
        var downloadRequest: URLRequest?
        UpdateMockURLProtocol.handler = { request in
            if request.url?.path == "/v2/updates/check" {
                return try Self.jsonResponse(request, UpdateCheckEnvelope(
                    updateAvailable: true,
                    channel: "stable",
                    latestVersion: "1.1.0",
                    latestBuild: "4",
                    manifest: manifest
                ))
            }
            downloadRequest = request
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": String(payload.count)]
            )!
            return (response, payload)
        }

        await manager.checkForUpdates()
        guard case .available = manager.state else {
            return XCTFail("authenticated check should offer the update")
        }
        await manager.downloadAndVerify(manifest)
        guard case .ready = manager.state else {
            return XCTFail("authenticated download should verify, actual \(manager.state)")
        }
        XCTAssertEqual(downloadRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer \(token)")
        let components = try XCTUnwrap(URLComponents(
            url: try XCTUnwrap(downloadRequest?.url), resolvingAgainstBaseURL: false
        ))
        XCTAssertEqual(components.path, "/v2/updates/download/stable/\(manifest.file)")
        try? FileManager.default.removeItem(at: support)
    }

    private func makeManager(
        signer: AppReleaseSigner,
        bundle: Bundle,
        defaults: UserDefaults? = nil,
        configuration: AppUpdateConfiguration = AppUpdateConfiguration(allowsCustomFeed: true),
        additionalHeaders: [AnyHashable: Any]? = nil,
        updateAPIBaseURL: URL? = nil,
        tokenProvider: (@MainActor () async -> String?)? = nil
    ) -> AppUpdateManager {
        let protocolClass = UpdateMockURLProtocol.self
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [protocolClass]
        sessionConfiguration.httpAdditionalHeaders = additionalHeaders
        let session = URLSession(configuration: sessionConfiguration)
        let actualDefaults = defaults ?? UserDefaults(suiteName: "update.tests.\(UUID().uuidString)")!
        return AppUpdateManager(
            session: session,
            signer: signer,
            bundle: bundle,
            defaults: actualDefaults,
            releasePaused: false,
            configuration: configuration,
            updateAPIBaseURL: updateAPIBaseURL,
            accountTokenProvider: tokenProvider
        )
    }

    private func signedManifest(
        version: String,
        build: String,
        key: Curve25519.Signing.PrivateKey,
        size: Int = 12345,
        sha256: String = String(repeating: "a", count: 64)
    ) throws -> AppReleaseManifest {
        let unsigned = makeManifest(
            version: version, build: build, keyID: "release-v1", size: size, sha256: sha256
        )
        return try sign(unsigned, key: key)
    }

    private func sign(
        _ manifest: AppReleaseManifest,
        key: Curve25519.Signing.PrivateKey
    ) throws -> AppReleaseManifest {
        let payload: Data
        if let keyID = manifest.keyID {
            payload = AppUpdateManager.v2SignaturePayload(manifest, keyID: keyID)
        } else {
            payload = AppUpdateManager.v1SignaturePayload(manifest)
        }
        let signature = try key.signature(for: payload).base64EncodedString()
        return replacing(manifest, signature: signature)
    }

    private func replacing(
        _ manifest: AppReleaseManifest,
        version: String? = nil,
        build: String? = nil,
        keyID: String? = nil,
        signature: String? = nil,
        size: Int? = nil,
        file: String? = nil,
        sha256: String? = nil
    ) -> AppReleaseManifest {
        AppReleaseManifest(
            keyID: keyID ?? manifest.keyID,
            version: version ?? manifest.version,
            build: build ?? manifest.build,
            minimumOS: manifest.minimumOS,
            notes: manifest.notes,
            file: file ?? manifest.file,
            sha256: sha256 ?? manifest.sha256,
            signature: signature ?? manifest.signature,
            size: size ?? manifest.size,
            publishedAt: manifest.publishedAt
        )
    }

    private func makeManifest(
        version: String,
        build: String = "99",
        signature: String = "",
        keyID: String? = "release-v1",
        size: Int? = 12345,
        sha256: String = String(repeating: "a", count: 64)
    ) -> AppReleaseManifest {
        AppReleaseManifest(
            keyID: keyID,
            version: version,
            build: build,
            minimumOS: "14.0",
            notes: nil,
            file: "LabCrew-\(version).zip",
            sha256: sha256,
            signature: signature,
            size: size,
            publishedAt: nil
        )
    }

    private func makeVersionBundle(version: String, build: String, channel: String? = nil) throws -> Bundle {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LabCrew-version-bundle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let plist = directory.appendingPathComponent("Info.plist")
        var values: [String: Any] = [
            "CFBundleShortVersionString": version,
            "CFBundleVersion": build,
            "CFBundleIdentifier": "local.aetheris.desktop.dev",
        ]
        if let channel { values["AetherisUpdateChannel"] = channel }
        let data = try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
        try data.write(to: plist)
        return try XCTUnwrap(Bundle(url: directory))
    }

    private func temporaryDownloadFiles() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
            .filter { $0.hasPrefix("Aetheris-download-") }
            .sorted()
    }

    private static func response(_ request: URLRequest, _ manifest: AppReleaseManifest) throws -> (HTTPURLResponse, Data) {
        try jsonResponse(request, manifest)
    }

    private static func jsonResponse<T: Encodable>(_ request: URLRequest, _ value: T) throws -> (HTTPURLResponse, Data) {
        let data = try JSONEncoder().encode(value)
        let response = HTTPURLResponse(
            url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json", "Content-Length": String(data.count)]
        )!
        return (response, data)
    }
}

private struct UpdateCheckEnvelope: Encodable {
    let updateAvailable: Bool
    let channel: String
    let latestVersion: String
    let latestBuild: String
    let manifest: AppReleaseManifest
}

private struct EmptyUpdateCheckEnvelope: Encodable {
    let updateAvailable: Bool
    let channel: String
    let latestVersion: String?
    let latestBuild: String?
    let manifest: AppReleaseManifest?
}

private final class UpdateMockURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var _handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?
    private static var _lastRequest: URLRequest?

    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))? {
        get { lock.lock(); defer { lock.unlock() }; return _handler }
        set { lock.lock(); _handler = newValue; lock.unlock() }
    }

    static var lastRequest: URLRequest? {
        lock.lock()
        defer { lock.unlock() }
        return _lastRequest
    }

    static func reset() {
        lock.lock()
        _handler = nil
        _lastRequest = nil
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self._lastRequest = request
        Self.lock.unlock()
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

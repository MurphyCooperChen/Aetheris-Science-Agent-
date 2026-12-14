import XCTest
import CryptoKit
@testable import ResearchOS

@MainActor
final class CloudSessionStoreTests: XCTestCase {
    private var root: URL!
    private var keychain: InMemorySessionCredentialVault!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cloud-session-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        keychain = InMemorySessionCredentialVault()
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
        root = nil
        keychain = nil
    }

    func testEncryptedRoundTripPermissionsAndNoPlaintext() throws {
        let store = makeStore()
        let credentials = sampleCredentials()
        try store.save(credentials)

        let loaded = try XCTUnwrap(store.read())
        XCTAssertEqual(loaded, credentials)
        let data = try Data(contentsOf: store.sessionFileURL)
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertFalse(text.contains("access-secret"))
        XCTAssertFalse(text.contains("refresh-secret"))
        XCTAssertFalse(text.contains("legacy-secret"))
        XCTAssertTrue(text.contains(CloudSessionStore.format))
        XCTAssertTrue(text.contains("\"keyID\""))
        XCTAssertTrue(text.contains("\"nonce\""))
        XCTAssertTrue(text.contains("\"ciphertext\""))
        XCTAssertTrue(text.contains("\"tag\""))
        XCTAssertEqual(try posixPermissions(store.sessionFileURL), 0o600)
        XCTAssertEqual(try posixPermissions(root), 0o700)
        XCTAssertEqual(keychain.secrets[.cloudSessionMasterKey]?.count, 32)
        XCTAssertNil(keychain.valuesContaining("access-secret"))
        XCTAssertNil(keychain.valuesContaining("refresh-secret"))
    }

    func testWrongKeyTamperedCiphertextNonceTagAADAndUnknownVersionFail() throws {
        let store = makeStore()
        try store.save(sampleCredentials())
        let originalData = try Data(contentsOf: store.sessionFileURL)
        let original = try JSONDecoder().decode(CloudSessionStore.Envelope.self, from: originalData)
        let key = SymmetricKey(data: try XCTUnwrap(keychain.secrets[.cloudSessionMasterKey]))

        var wrongAAD = CloudSessionStore.additionalData(keyID: original.keyID)
        wrongAAD.append(Data("other".utf8))
        XCTAssertThrowsError(try CloudSessionStore.open(original, key: key, aad: wrongAAD))

        let wrongKeyBytes = Data(repeating: 7, count: 32)
        let wrongKey = SymmetricKey(data: wrongKeyBytes)
        XCTAssertThrowsError(try CloudSessionStore.open(
            original,
            key: wrongKey,
            aad: CloudSessionStore.additionalData(keyID: original.keyID)
        ))

        var badCiphertext = original
        var ciphertext = try XCTUnwrap(Data(base64Encoded: original.ciphertext))
        ciphertext[0] ^= 1
        badCiphertext.ciphertext = ciphertext.base64EncodedString()
        XCTAssertThrowsError(try CloudSessionStore.open(
            badCiphertext,
            key: key,
            aad: CloudSessionStore.additionalData(keyID: original.keyID)
        ))

        var badNonce = original
        var nonce = try XCTUnwrap(Data(base64Encoded: original.nonce))
        nonce[0] ^= 1
        badNonce.nonce = nonce.base64EncodedString()
        XCTAssertThrowsError(try CloudSessionStore.open(
            badNonce,
            key: key,
            aad: CloudSessionStore.additionalData(keyID: original.keyID)
        ))

        var badTag = original
        var tag = try XCTUnwrap(Data(base64Encoded: original.tag))
        tag[0] ^= 1
        badTag.tag = tag.base64EncodedString()
        XCTAssertThrowsError(try CloudSessionStore.open(
            badTag,
            key: key,
            aad: CloudSessionStore.additionalData(keyID: original.keyID)
        ))

        var unknownVersion = original
        unknownVersion.version = 999
        try writeEnvelope(unknownVersion)
        XCTAssertThrowsError(try store.read()) { error in
            XCTAssertEqual(error as? CloudSessionStoreError, .unknownVersion)
        }

        try Data("not an envelope".utf8).write(to: store.sessionFileURL, options: .atomic)
        XCTAssertThrowsError(try store.read()) { error in
            XCTAssertEqual(error as? CloudSessionStoreError, .legacyPlaintextPresent)
        }
    }

    func testWrongKeychainKeyDoesNotFallBackToPlaintextOrOverwrite() throws {
        let store = makeStore()
        try store.save(sampleCredentials())
        let before = try Data(contentsOf: store.sessionFileURL)
        keychain.secrets[.cloudSessionMasterKey] = Data(repeating: 9, count: 32)

        XCTAssertThrowsError(try store.read()) { error in
            XCTAssertEqual(error as? CloudSessionStoreError, .decryptionFailed)
        }
        XCTAssertThrowsError(try store.save(self.sampleCredentials(access: "replacement")))
        XCTAssertEqual(try Data(contentsOf: store.sessionFileURL), before)
    }

    func testSymlinkHardLinkNonRegularOversizeAndMalformedEnvelopeAreRejected() throws {
        let store = makeStore()
        let directory = store.sessionFileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let target = root.appendingPathComponent("outside-target")
        try Data("outside".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: store.sessionFileURL, withDestinationURL: target)
        XCTAssertThrowsError(try store.read()) { error in
            XCTAssertEqual(error as? CloudSessionStoreError, .notRegularFile)
        }
        try FileManager.default.removeItem(at: store.sessionFileURL)

        try Data("hard-linked".utf8).write(to: target)
        try FileManager.default.linkItem(at: target, to: store.sessionFileURL)
        XCTAssertThrowsError(try store.read()) { error in
            XCTAssertEqual(error as? CloudSessionStoreError, .hardLinkedFile)
        }
        try FileManager.default.removeItem(at: store.sessionFileURL)

        try Data(repeating: 0x41, count: CloudSessionStore.maximumFileSize + 1).write(to: store.sessionFileURL)
        XCTAssertThrowsError(try store.read()) { error in
            XCTAssertEqual(error as? CloudSessionStoreError, .fileTooLarge)
        }
        try FileManager.default.removeItem(at: store.sessionFileURL)

        let truncated = Data(#"{"format":"aetheris.account-session","version":1,"keyID":"#.utf8)
        try truncated.write(to: store.sessionFileURL)
        XCTAssertThrowsError(try store.read())
    }

    func testPermissionsAreRepairedAndDirectorySymlinkRejected() throws {
        let store = makeStore()
        try store.save(sampleCredentials())
        let directory = store.sessionFileURL.deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: store.sessionFileURL.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
        _ = try store.read()
        XCTAssertEqual(try posixPermissions(store.sessionFileURL), 0o600)
        XCTAssertEqual(try posixPermissions(directory), 0o700)

        let other = root.deletingLastPathComponent().appendingPathComponent("session-link-target-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: other) }
        let linkedDirectory = root.appendingPathComponent("linked-session-dir")
        try FileManager.default.createSymbolicLink(at: linkedDirectory, withDestinationURL: other)
        let linkedStore = CloudSessionStore(directoryURL: linkedDirectory, keychain: keychain)
        XCTAssertThrowsError(try linkedStore.read()) { error in
            XCTAssertEqual(error as? CloudSessionStoreError, .directoryUnsafe)
        }
    }

    func testLegacyPlaintextMigrationPreservesFileOnFailureAndDeletesOnlyAfterCommit() throws {
        let store = makeStore()
        let directory = store.sessionFileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let legacy = "legacy-plaintext-secret"
        try Data(legacy.utf8).write(to: store.sessionFileURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: store.sessionFileURL.path)

        XCTAssertThrowsError(try store.read()) { error in
            XCTAssertEqual(error as? CloudSessionStoreError, .legacyPlaintextPresent)
        }

        struct InjectedFailure: Error {}
        let failingStore = makeStore(beforeReplace: { throw InjectedFailure() })
        XCTAssertThrowsError(try failingStore.migrateLegacyIfNeeded())
        XCTAssertEqual(String(data: try Data(contentsOf: store.sessionFileURL), encoding: .utf8), legacy)
        XCTAssertEqual(keychain.secrets[.cloudSessionMasterKey]?.count, 32)

        let migrated = try XCTUnwrap(try store.migrateLegacyIfNeeded())
        XCTAssertEqual(migrated.legacyToken, legacy)
        XCTAssertNil(migrated.accessToken)
        let disk = try Data(contentsOf: store.sessionFileURL)
        XCTAssertFalse(String(data: disk, encoding: .utf8)?.contains(legacy) ?? true)
        XCTAssertEqual(try store.read(), migrated)
        XCTAssertEqual(try posixPermissions(store.sessionFileURL), 0o600)
        let temporaryFiles = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasPrefix(".account-session.tmp-") }
        XCTAssertTrue(temporaryFiles.isEmpty)
    }

    func testKeychainFailureDuringFirstSaveLeavesLegacyPlaintextUntouched() throws {
        let store = makeStore()
        let directory = store.sessionFileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let legacy = "legacy-token-must-survive"
        try Data(legacy.utf8).write(to: store.sessionFileURL)
        keychain.failSaves = true

        XCTAssertThrowsError(try store.migrateLegacyIfNeeded())
        XCTAssertEqual(String(data: try Data(contentsOf: store.sessionFileURL), encoding: .utf8), legacy)
    }

    func testFailedReplacementPreservesPreviousCiphertext() throws {
        let store = makeStore()
        let original = sampleCredentials(access: "original-access")
        try store.save(original)
        let before = try Data(contentsOf: store.sessionFileURL)

        struct InjectedFailure: Error {}
        let failingStore = makeStore(beforeReplace: { throw InjectedFailure() })
        XCTAssertThrowsError(try failingStore.save(self.sampleCredentials(access: "new-access")))
        XCTAssertEqual(try Data(contentsOf: store.sessionFileURL), before)
        XCTAssertEqual(try store.read(), original)
    }

    func testDeleteRemovesFileAndBothIndependentSecrets() throws {
        let store = makeStore()
        try store.save(sampleCredentials())
        try keychain.saveSecret(Data(repeating: 3, count: 32), for: .deviceSigningPrivateKey)
        try store.delete()
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.sessionFileURL.path))
        XCTAssertNil(keychain.secrets[.cloudSessionMasterKey])
        XCTAssertNil(keychain.secrets[.deviceSigningPrivateKey])
    }

    private func makeStore(beforeReplace: (() throws -> Void)? = nil) -> CloudSessionStore {
        let directory = root.appendingPathComponent("ApplicationSupport", isDirectory: true)
        return CloudSessionStore(
            directoryURL: directory,
            keychain: keychain,
            random: DeterministicSessionRandom(),
            clock: FixedSessionClock(),
            beforeReplace: beforeReplace
        )
    }

    private func sampleCredentials(access: String = "access-secret") -> CloudSessionCredentials {
        CloudSessionCredentials(
            accessToken: access,
            refreshToken: "refresh-secret",
            deviceID: "device-test",
            accessExpiresAt: Date(timeIntervalSince1970: 1_800_000_000),
            refreshExpiresAt: Date(timeIntervalSince1970: 1_800_100_000),
            absoluteExpiresAt: Date(timeIntervalSince1970: 1_800_200_000),
            legacyToken: "legacy-secret"
        )
    }

    private func writeEnvelope(_ envelope: CloudSessionStore.Envelope) throws {
        let data = try JSONEncoder().encode(envelope)
        try data.write(to: storeURL, options: .atomic)
    }

    private var storeURL: URL {
        root.appendingPathComponent("ApplicationSupport/account-session")
    }

    private func posixPermissions(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try XCTUnwrap(attributes[.posixPermissions] as? Int) & 0o777
    }
}

@MainActor
private final class InMemorySessionCredentialVault: CredentialVault {
    var secrets: [CredentialReference: Data] = [:]
    var failSaves = false

    func readSecret(_ reference: CredentialReference) throws -> Data? {
        secrets[reference]
    }

    func saveSecret(_ data: Data, for reference: CredentialReference) throws {
        if failSaves { throw CloudSessionStoreError.writeFailed }
        secrets[reference] = data
    }

    func deleteSecret(_ reference: CredentialReference) throws {
        secrets.removeValue(forKey: reference)
    }

    func valuesContaining(_ string: String) -> Data? {
        secrets.values.first { String(data: $0, encoding: .utf8)?.contains(string) == true }
    }
}

private struct DeterministicSessionRandom: CloudSessionRandomProviding {
    func randomData(count: Int) throws -> Data {
        Data((0..<count).map { UInt8(($0 * 31 + count) & 0xff) })
    }
}

private struct FixedSessionClock: CloudSessionTimeProviding {
    var currentDate: Date { Date(timeIntervalSince1970: 1_700_000_000) }
}

import XCTest
@testable import ResearchOS

@MainActor
final class ModelCredentialOriginTests: XCTestCase {
    private var root: URL!
    private var keychain: OriginTestKeychain!
    private var store: AgentStore!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("model-origin-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        keychain = OriginTestKeychain()
        store = AgentStore(storageDirectory: root, keychain: keychain)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
        store = nil
        root = nil
        keychain = nil
    }

    func testOriginChangeLocksOldKeyUntilNewKeyOrExplicitConfirmation() throws {
        let original = ModelProfile(
            name: "Provider",
            provider: .openAICompatible,
            baseURL: "https://old.example.com/v1",
            modelID: "model"
        )
        try store.addProfile(original, apiKey: "old-secret")
        XCTAssertEqual(try store.apiKey(for: original), "old-secret")
        XCTAssertEqual(store.snapshot.profiles.first?.credentialOrigin, "https://old.example.com")

        var changed = original
        changed.baseURL = "https://new.example.com/v1"
        XCTAssertThrowsError(try store.updateProfile(changed, apiKey: nil)) { error in
            guard case .credentialOriginChanged(let previous, let current) = error as? AgentStoreError else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(previous, "https://old.example.com")
            XCTAssertEqual(current, "https://new.example.com")
        }
        XCTAssertEqual(store.snapshot.profiles.first?.baseURL, original.baseURL)
        XCTAssertEqual(try store.apiKey(for: original), "old-secret")
        XCTAssertThrowsError(try store.apiKey(for: changed)) { error in
            XCTAssertEqual(error as? AgentStoreError, .credentialOriginUntrusted)
        }
        XCTAssertFalse(try store.hasAPIKey(for: changed))

        // Entering a new key is explicit consent for the new origin and replaces
        // rather than forwarding the old secret.
        try store.updateProfile(changed, apiKey: "new-secret")
        XCTAssertEqual(try store.apiKey(for: changed), "new-secret")
        XCTAssertEqual(store.snapshot.profiles.first?.credentialOrigin, "https://new.example.com")

        var portChanged = changed
        portChanged.baseURL = "https://new.example.com:8443/v1"
        XCTAssertThrowsError(try store.updateProfile(portChanged, apiKey: nil))
        try store.updateProfile(portChanged, apiKey: nil, confirmOriginChange: true)
        XCTAssertEqual(try store.apiKey(for: portChanged), "new-secret")
        XCTAssertEqual(store.snapshot.profiles.first?.credentialOrigin, "https://new.example.com:8443")
    }

    func testDefaultPortAndPathOnlyChangesDoNotInvalidateKey() throws {
        let original = ModelProfile(
            name: "Provider",
            provider: .openAICompatible,
            baseURL: "https://api.example.com/v1",
            modelID: "model"
        )
        try store.addProfile(original, apiKey: "secret")
        var changed = original
        changed.baseURL = "https://API.example.com:443/v2"
        XCTAssertNoThrow(try store.updateProfile(changed, apiKey: nil))
        XCTAssertEqual(try store.apiKey(for: changed), "secret")
    }

    func testLegacyProfileUsesPersistedURLAsInitialTrustThenBindsIt() throws {
        let original = ModelProfile(
            name: "Legacy",
            provider: .openAICompatible,
            baseURL: "https://legacy.example.com/v1",
            modelID: "model"
        )
        try store.addProfile(original, apiKey: "legacy-secret")
        store.snapshot.profiles[0].credentialOrigin = nil
        try store.saveProfiles() // Simulate JSON saved before origin metadata existed.

        var changed = original
        changed.baseURL = "https://attacker.example/v1"
        XCTAssertThrowsError(try store.apiKey(for: changed))
        XCTAssertNil(store.snapshot.profiles.first?.credentialOrigin, "rejected read must not establish a new origin")

        XCTAssertEqual(try store.apiKey(for: original), "legacy-secret")
        XCTAssertNil(store.snapshot.profiles.first?.credentialOrigin)
        try store.updateProfile(original, apiKey: nil) // First explicit save binds legacy trust.
        XCTAssertEqual(store.snapshot.profiles.first?.credentialOrigin, "https://legacy.example.com")
        XCTAssertThrowsError(try store.apiKey(for: changed))
    }

    func testBlankReplacementDoesNotEraseExistingKeyOrConsent() throws {
        let original = ModelProfile(
            name: "Provider",
            provider: .openAICompatible,
            baseURL: "https://api.example.com/v1",
            modelID: "model"
        )
        try store.addProfile(original, apiKey: "secret")
        try store.updateProfile(original, apiKey: "")
        XCTAssertEqual(try store.apiKey(for: original), "secret")
        XCTAssertEqual(store.snapshot.profiles.first?.credentialOrigin, "https://api.example.com")
    }

    func testRemoveAllKeysContinuesAfterFailureAndThrowsInsteadOfReportingSuccess() throws {
        let first = ModelProfile(name: "First", provider: .openAICompatible, baseURL: "https://first.example.com/v1", modelID: "one")
        let second = ModelProfile(name: "Second", provider: .openAICompatible, baseURL: "https://second.example.com/v1", modelID: "two")
        try store.addProfile(first, apiKey: "first-secret")
        try store.addProfile(second, apiKey: "second-secret")
        keychain.failDeleteIDs = [first.id]

        XCTAssertThrowsError(try store.removeAllAPIKeys())
        XCTAssertNotNil(keychain.values[first.id])
        XCTAssertNil(keychain.values[second.id])
        XCTAssertNil(store.snapshot.profiles.first(where: { $0.id == second.id })?.credentialOrigin)
    }

    func testPresenceAndBlankProfileSaveDoNotReadSecretBytes() throws {
        let original = ModelProfile(
            name: "Provider", provider: .openAICompatible,
            baseURL: "https://api.example.com/v1", modelID: "model"
        )
        try store.addProfile(original, apiKey: "secret")
        keychain.readCount = 0
        keychain.hasCount = 0

        XCTAssertTrue(try store.hasAPIKey(for: original))
        XCTAssertTrue(try store.hasAPIKey(for: original))
        XCTAssertEqual(keychain.hasCount, 1, "同一 origin 的存在性状态也应在内存复用")
        XCTAssertEqual(keychain.readCount, 0, "设置页只查存在性，不得解密密钥")

        var renamed = original
        renamed.name = "Renamed"
        try store.updateProfile(renamed, apiKey: "")
        XCTAssertEqual(keychain.readCount, 0, "留空保存普通设置不得读回并重写密钥")
        XCTAssertEqual(keychain.values[original.id], "secret")

        _ = try store.apiKey(for: renamed)
        XCTAssertEqual(keychain.readCount, 1)
        _ = try store.apiKey(for: renamed)
        XCTAssertEqual(keychain.readCount, 1, "同一 origin 的本次运行应复用已验证的内存密钥")
    }

    func testRemovingKeyClearsOriginBindingAndKeepsProfile() throws {
        let original = ModelProfile(
            name: "Provider",
            provider: .openAICompatible,
            baseURL: "https://api.example.com/v1",
            modelID: "model"
        )
        try store.addProfile(original, apiKey: "secret")
        try store.removeAPIKey(for: original)
        XCTAssertFalse(try store.hasAPIKey(for: original))
        XCTAssertNil(store.snapshot.profiles.first?.credentialOrigin)
        XCTAssertEqual(store.snapshot.profiles.first?.id, original.id)
    }
}

@MainActor
private final class OriginTestKeychain: AgentKeychainStoring {
    var values: [UUID: String] = [:]
    var failDeleteIDs: Set<UUID> = []
    var readCount = 0
    var hasCount = 0

    func save(_ value: String, for profileID: UUID) throws {
        if value.isEmpty { values.removeValue(forKey: profileID) } else { values[profileID] = value }
    }

    func read(for profileID: UUID) throws -> String? {
        readCount += 1
        return values[profileID]
    }

    func hasSecret(for profileID: UUID) throws -> Bool {
        hasCount += 1
        return values[profileID]?.isEmpty == false
    }

    func delete(for profileID: UUID) throws {
        if failDeleteIDs.contains(profileID) {
            throw NSError(domain: "OriginTestKeychain", code: 1)
        }
        values.removeValue(forKey: profileID)
    }
}


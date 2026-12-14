import Foundation

/// Independent Keychain item identities. Do not add references for raw cloud
/// account bearer tokens: those belong in the encrypted session file.
struct CredentialReference: Hashable {
    let service: String
    let account: String

    init(service: String, account: String) {
        self.service = service
        self.account = account
    }

    static let cloudSessionMasterKey = CredentialReference(
        service: "local.researchos.cloud-session",
        account: "account-session-master-key-v1"
    )

    static let deviceSigningPrivateKey = CredentialReference(
        service: "local.researchos.device-identity",
        account: "device-signing-private-key-v1"
    )
}

@MainActor
protocol CredentialVault: AnyObject {
    func readSecret(_ reference: CredentialReference) throws -> Data?
    func saveSecret(_ data: Data, for reference: CredentialReference) throws
    func deleteSecret(_ reference: CredentialReference) throws
}

extension CredentialVault {
    func readString(for reference: CredentialReference) throws -> String? {
        guard let data = try readSecret(reference) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func saveString(_ value: String, for reference: CredentialReference) throws {
        guard let data = value.data(using: .utf8) else {
            throw KeychainError.invalidSecretData
        }
        try saveSecret(data, for: reference)
    }
}

extension KeychainStore: CredentialVault {}

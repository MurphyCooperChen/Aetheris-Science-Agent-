import Foundation
import Security

@MainActor
protocol AgentKeychainStoring {
    func save(_ value: String, for profileID: UUID) throws
    func read(for profileID: UUID) throws -> String?
    /// Presence metadata only. Implementations must not return secret data.
    func hasSecret(for profileID: UUID) throws -> Bool
    func delete(for profileID: UUID) throws
}

@MainActor
final class KeychainStore: AgentKeychainStoring {
    static let shared = KeychainStore()
    private init() {}
    private static let service = "local.researchos.agent"
    /// Process-lifetime plaintext cache for successful reads only. Save and
    /// delete invalidate entries; OSStatus errors are never cached.
    private var readCache: [UUID: String] = [:]

    func save(_ value: String, for profileID: UUID) throws {
        guard !value.isEmpty else {
            try delete(for: profileID)
            return
        }
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: profileID.uuidString
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(item as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw KeychainError.osStatus(addStatus) }
        } else if status != errSecSuccess {
            throw KeychainError.osStatus(status)
        }
        readCache[profileID] = value
    }

    func read(for profileID: UUID) throws -> String? {
        if let cached = readCache[profileID] { return cached }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: profileID.uuidString,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else {
            throw KeychainError.osStatus(status)
        }
        readCache[profileID] = value
        return value
    }

    func hasSecret(for profileID: UUID) throws -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: profileID.uuidString,
            // Attributes avoid requesting/decrypting kSecValueData. This is
            // only a presence check for the settings UI, not a secret read.
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess, result is [String: Any] else {
            throw KeychainError.osStatus(status)
        }
        return true
    }

    func delete(for profileID: UUID) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: profileID.uuidString
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.osStatus(status)
        }
        readCache.removeValue(forKey: profileID)
    }

    // MARK: Independent secrets (session master key / device signing key)

    func readSecret(_ reference: CredentialReference) throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: reference.service,
            kSecAttrAccount as String: reference.account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw KeychainError.osStatus(status)
        }
        return data
    }

    func saveSecret(_ data: Data, for reference: CredentialReference) throws {
        guard !data.isEmpty else {
            throw KeychainError.invalidSecretData
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: reference.service,
            kSecAttrAccount as String: reference.account
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(item as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw KeychainError.osStatus(addStatus) }
        } else if status != errSecSuccess {
            throw KeychainError.osStatus(status)
        }
    }

    func deleteSecret(_ reference: CredentialReference) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: reference.service,
            kSecAttrAccount as String: reference.account
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.osStatus(status)
        }
    }
}

enum KeychainError: LocalizedError {
    case osStatus(OSStatus)
    case invalidSecretData

    var errorDescription: String? {
        switch self {
        case .osStatus(let status):
            "无法访问钥匙串（错误码 \(status)）。请检查钥匙串访问权限后重试。"
        case .invalidSecretData:
            "钥匙串秘密数据无效，已停止继续操作。"
        }
    }
}

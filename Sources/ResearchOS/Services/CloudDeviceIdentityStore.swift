import Foundation
import CryptoKit

@MainActor
final class CloudDeviceIdentityStore {
    private let keychain: any CredentialVault
    private let defaults: UserDefaults
    private let deviceIDKey = "AetherisCloudDeviceID"

    init(keychain: any CredentialVault = KeychainStore.shared, defaults: UserDefaults = .standard) {
        self.keychain = keychain
        self.defaults = defaults
    }

    func loadOrCreate() throws -> CloudDeviceIdentity {
        if let data = try keychain.readSecret(.deviceSigningPrivateKey) {
            let deviceID = try existingDeviceID() ?? {
                let newID = UUID()
                defaults.set(newID.uuidString, forKey: deviceIDKey)
                return newID
            }()
            return try CloudDeviceIdentity(deviceID: deviceID, rawPrivateKey: data)
        }

        let identity = CloudDeviceIdentity()
        try keychain.saveSecret(identity.rawPrivateKey, for: .deviceSigningPrivateKey)
        defaults.set(identity.deviceID.uuidString, forKey: deviceIDKey)
        return identity
    }

    func existingDeviceID() throws -> UUID? {
        guard let raw = defaults.string(forKey: deviceIDKey), !raw.isEmpty else { return nil }
        guard let id = UUID(uuidString: raw) else {
            throw CloudDeviceIdentityStoreError.invalidDeviceID
        }
        return id
    }

    func reset() throws {
        try keychain.deleteSecret(.deviceSigningPrivateKey)
        defaults.removeObject(forKey: deviceIDKey)
    }
}

enum CloudDeviceIdentityStoreError: LocalizedError {
    case invalidDeviceID

    var errorDescription: String? {
        switch self {
        case .invalidDeviceID: "本机设备标识无效，请重新登录以生成新的设备身份。"
        }
    }
}

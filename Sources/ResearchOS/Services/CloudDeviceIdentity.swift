import Foundation
import CryptoKit
import Security

/// Stable device identity used only for Aetheris Cloud proof-of-possession.
/// The private key is persisted separately by the session coordinator.
nonisolated struct CloudDeviceIdentity {
    let deviceID: UUID
    let privateKey: P256.Signing.PrivateKey

    init(deviceID: UUID = UUID(), privateKey: P256.Signing.PrivateKey = P256.Signing.PrivateKey()) {
        self.deviceID = deviceID
        self.privateKey = privateKey
    }

    init(deviceID: UUID, rawPrivateKey: Data) throws {
        self.deviceID = deviceID
        privateKey = try P256.Signing.PrivateKey(rawRepresentation: rawPrivateKey)
    }

    var rawPrivateKey: Data { privateKey.rawRepresentation }

    /// Uncompressed SEC1 point: 0x04 || X || Y, exactly 65 bytes.
    var publicKeyData: Data { privateKey.publicKey.x963Representation }
    var publicKeyBase64URL: String { Base64URL.encode(publicKeyData) }

    func signature(
        method: String,
        path: String,
        query: String = "",
        timestamp: Int64,
        nonce: String,
        body: Data
    ) throws -> Data {
        let canonical = try CloudDeviceAuth.canonicalData(
            deviceID: deviceID,
            method: method,
            path: path,
            query: query,
            timestamp: timestamp,
            nonce: nonce,
            body: body
        )
        let signature = try privateKey.signature(for: canonical)
        // WebCrypto ECDSA uses IEEE P1363 r || s. CryptoKit's rawRepresentation
        // is the fixed-width 64-byte form; DER is deliberately not sent.
        return signature.rawRepresentation
    }

    func authorizationHeaders(
        method: String,
        path: String,
        query: String = "",
        timestamp: Int64,
        nonce: String,
        body: Data
    ) throws -> [String: String] {
        let signature = try signature(
            method: method,
            path: path,
            query: query,
            timestamp: timestamp,
            nonce: nonce,
            body: body
        )
        return [
            CloudDeviceAuth.Header.device: deviceID.uuidString.lowercased(),
            CloudDeviceAuth.Header.timestamp: String(timestamp),
            CloudDeviceAuth.Header.nonce: nonce,
            CloudDeviceAuth.Header.signature: Base64URL.encode(signature),
        ]
    }
}

enum CloudDeviceAuth {
    enum Header {
        static let device = "X-Aetheris-Device"
        static let timestamp = "X-Aetheris-Timestamp"
        static let nonce = "X-Aetheris-Nonce"
        static let signature = "X-Aetheris-Signature"
        static let all = [device, timestamp, nonce, signature]
    }

    static let version = "AETHERIS-DEVICE-AUTH-V1"
    static let timestampTolerance: TimeInterval = 300

    static func canonicalData(
        deviceID: UUID,
        method: String,
        path: String,
        query: String = "",
        timestamp: Int64,
        nonce: String,
        body: Data
    ) throws -> Data {
        let normalizedMethod = method.uppercased()
        guard normalizedMethod == method || !method.isEmpty else {
            throw CloudDeviceAuthError.invalidMethod
        }
        guard path.hasPrefix("/"), !path.contains("\n"), !path.contains("\r") else {
            throw CloudDeviceAuthError.invalidPath
        }
        guard !nonce.isEmpty, nonce.count <= 128,
              nonce.range(of: #"^[A-Za-z0-9._:-]{16,128}$"#, options: .regularExpression) != nil else {
            throw CloudDeviceAuthError.invalidNonce
        }
        let bodyHash = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
        // PATH and QUERY are separate newline-delimited fields. An empty query
        // is therefore unambiguous and cannot be folded into the path.
        let lines = [
            version,
            deviceID.uuidString.lowercased(),
            normalizedMethod,
            path,
            query,
            String(timestamp),
            nonce,
            bodyHash,
        ]
        guard let data = lines.joined(separator: "\n").data(using: .utf8) else {
            throw CloudDeviceAuthError.invalidCanonicalRequest
        }
        return data
    }

    static func randomNonce() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess, "Failed to generate device-auth nonce")
        return Data(bytes).map { String(format: "%02x", $0) }.joined()
    }
}

enum CloudDeviceAuthError: LocalizedError {
    case invalidMethod
    case invalidPath
    case invalidNonce
    case invalidCanonicalRequest

    var errorDescription: String? {
        switch self {
        case .invalidMethod: "设备签名请求方法无效。"
        case .invalidPath: "设备签名路径无效。"
        case .invalidNonce: "设备签名随机数无效。"
        case .invalidCanonicalRequest: "无法构造设备签名请求。"
        }
    }
}

enum Base64URL {
    static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ value: String) -> Data? {
        var base64 = value
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder != 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: base64)
    }
}

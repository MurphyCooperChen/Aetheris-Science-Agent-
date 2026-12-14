import XCTest
import CryptoKit
@testable import ResearchOS

final class CloudDeviceIdentityTests: XCTestCase {
    private let deviceID = UUID(uuidString: "11111111-2222-4333-8444-555555555555")!
    private let timestamp: Int64 = 1_765_700_000
    private let nonce = "0123456789abcdef0123456789abcdef"
    private let body = Data(#"{"model":"test","messages":[]}"#.utf8)

    private func makeIdentity() throws -> CloudDeviceIdentity {
        try CloudDeviceIdentity(
            deviceID: deviceID,
            rawPrivateKey: Data(repeating: 0x42, count: 32)
        )
    }

    func testCanonicalRequestHasStableByteFormat() throws {
        let data = try CloudDeviceAuth.canonicalData(
            deviceID: deviceID,
            method: "POST",
            path: "/v2/auth/refresh",
            timestamp: timestamp,
            nonce: nonce,
            body: body
        )
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(hash, "d30f82c966ac5eab1dcb1c6134e8b56a0e89fb4c849ed96392388dd306a9ef6a")
    }

    func testSignatureIsP1363AndVerifiedByRegisteredPublicKey() throws {
        let identity = try makeIdentity()
        let signature = try identity.signature(
            method: "POST",
            path: "/v2/auth/refresh",
            timestamp: timestamp,
            nonce: nonce,
            body: body
        )
        XCTAssertEqual(signature.count, 64)
        let canonical = try CloudDeviceAuth.canonicalData(
            deviceID: deviceID,
            method: "POST",
            path: "/v2/auth/refresh",
            timestamp: timestamp,
            nonce: nonce,
            body: body
        )
        XCTAssertTrue(try identity.privateKey.publicKey.isValidSignature(
            P256.Signing.ECDSASignature(rawRepresentation: signature),
            for: canonical
        ))
        XCTAssertEqual(identity.publicKeyData.count, 65)
        XCTAssertEqual(identity.publicKeyData.first, 0x04)
        XCTAssertNotNil(Base64URL.decode(identity.publicKeyBase64URL))
        XCTAssertFalse(identity.publicKeyBase64URL.contains("="))
    }

    func testEverySignedFieldChangesCanonicalRequest() throws {
        let base = try CloudDeviceAuth.canonicalData(
            deviceID: deviceID, method: "POST", path: "/v2/auth/refresh",
            timestamp: timestamp, nonce: nonce, body: body
        )
        let variants = [
            try CloudDeviceAuth.canonicalData(
                deviceID: UUID(), method: "POST", path: "/v2/auth/refresh",
                timestamp: timestamp, nonce: nonce, body: body
            ),
            try CloudDeviceAuth.canonicalData(
                deviceID: deviceID, method: "GET", path: "/v2/auth/refresh",
                timestamp: timestamp, nonce: nonce, body: body
            ),
            try CloudDeviceAuth.canonicalData(
                deviceID: deviceID, method: "POST", path: "/v2/auth/logout",
                timestamp: timestamp, nonce: nonce, body: body
            ),
            try CloudDeviceAuth.canonicalData(
                deviceID: deviceID, method: "POST", path: "/v2/auth/refresh", query: "x=1",
                timestamp: timestamp, nonce: nonce, body: body
            ),
            try CloudDeviceAuth.canonicalData(
                deviceID: deviceID, method: "POST", path: "/v2/auth/refresh",
                timestamp: timestamp + 1, nonce: nonce, body: body
            ),
            try CloudDeviceAuth.canonicalData(
                deviceID: deviceID, method: "POST", path: "/v2/auth/refresh",
                timestamp: timestamp, nonce: nonce + "00", body: body
            ),
            try CloudDeviceAuth.canonicalData(
                deviceID: deviceID, method: "POST", path: "/v2/auth/refresh",
                timestamp: timestamp, nonce: nonce, body: Data(body + [0x20])
            ),
        ]
        for variant in variants { XCTAssertNotEqual(base, variant) }
    }

    func testRejectsMalformedNonceAndPath() {
        XCTAssertThrowsError(try CloudDeviceAuth.canonicalData(
            deviceID: deviceID, method: "POST", path: "/refresh",
            timestamp: timestamp, nonce: "short", body: body
        ))
        XCTAssertThrowsError(try CloudDeviceAuth.canonicalData(
            deviceID: deviceID, method: "POST", path: "/refresh\nX-Injected: 1",
            timestamp: timestamp, nonce: nonce, body: body
        ))
    }
}

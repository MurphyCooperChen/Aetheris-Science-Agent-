import XCTest
@testable import ResearchOS

@MainActor
final class CloudAuthenticationErrorTests: XCTestCase {
    func testTerminalCredentialFailures() {
        let codes = [
            "unauthorized", "invalid_refresh_token", "refresh_reuse_detected",
            "session_expired", "device_revoked", "account_disabled",
            "legacy_sessions_disabled", "legacy_session_already_exchanged",
            "legacy_account_migration_required",
        ]
        for code in codes {
            let error = AetherisCloudError.http(401, "test", code: code)
            XCTAssertTrue(error.isTerminalAuthenticationFailure, code)
        }
        XCTAssertTrue(AetherisCloudError.unauthorized.isTerminalAuthenticationFailure)
    }

    func testRecoverableSignatureAndServerFailuresDoNotRevokeLocalSession() {
        for code in ["device_timestamp_expired", "device_nonce_replayed", "device_signature_invalid"] {
            let error = AetherisCloudError.http(401, "test", code: code)
            XCTAssertFalse(error.isTerminalAuthenticationFailure, code)
        }
        let server = AetherisCloudError.http(500, "temporary", code: "internal_error")
        XCTAssertFalse(server.isTerminalAuthenticationFailure)
        XCTAssertFalse(AetherisCloudError.invalidResponse.isTerminalAuthenticationFailure)
        XCTAssertFalse(AetherisCloudError.invalidConfiguration("test").isTerminalAuthenticationFailure)
    }

    func testHTTPErrorPreservesServerCodeForReuseDetection() throws {
        let data = Data(#"{"error":{"code":"refresh_reuse_detected","message":"reuse"}}"#.utf8)
        let error = try AetherisCloudAccount.httpError(status: 401, data: data)
        XCTAssertEqual(error.code, "refresh_reuse_detected")
        XCTAssertTrue(error.isTerminalAuthenticationFailure)
    }

    func testBare401RemainsUnauthorized() throws {
        let error = try AetherisCloudAccount.httpError(status: 401, data: Data())
        XCTAssertEqual(error, .unauthorized)
        XCTAssertTrue(error.isTerminalAuthenticationFailure)
    }
}

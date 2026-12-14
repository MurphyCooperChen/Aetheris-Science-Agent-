import XCTest
@testable import ResearchOS

@MainActor
final class UpdateScheduleTests: XCTestCase {
    func makeDefaults() -> UserDefaults {
        let suite = "labcrew.update.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    func makeManager(defaults: UserDefaults) -> AppUpdateManager {
        // 测试 bundle 没有更新公钥；签名校验会在解析前被触发，
        // 调度类用例只验证 shouldAutomaticallyCheck 与跳过逻辑，不发起真实请求。
        AppUpdateManager(defaults: defaults, releasePaused: false)
    }

    func testAutomaticCheckIntervalAndSwitch() {
        let defaults = makeDefaults()
        let manager = makeManager(defaults: defaults)
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        XCTAssertTrue(manager.shouldAutomaticallyCheck(now: now), "从未检查应立即检查")
        manager.lastSuccessfulCheck = now
        XCTAssertFalse(manager.shouldAutomaticallyCheck(now: now.addingTimeInterval(23 * 3600)))
        XCTAssertTrue(manager.shouldAutomaticallyCheck(now: now.addingTimeInterval(24 * 3600)))

        manager.automaticallyChecks = false
        XCTAssertFalse(manager.shouldAutomaticallyCheck(now: now.addingTimeInterval(48 * 3600)))
    }

    func testWithdrawnRootFeedMigratesToChannelFeed() {
        XCTAssertTrue(AppUpdateManager.shouldMigrateLegacyFeed("https://aetheris-updates.pages.dev/manifest.json"))
        XCTAssertFalse(AppUpdateManager.shouldMigrateLegacyFeed("https://aetheris-updates.pages.dev/stable/manifest.json"))
        XCTAssertFalse(AppUpdateManager.shouldMigrateLegacyFeed("https://aetheris-updates.pages.dev/dev/manifest.json"))
    }

    func testReleasePauseDisablesAutomaticAndManualChecks() async {
        let defaults = makeDefaults()
        let manager = AppUpdateManager(defaults: defaults, releasePaused: true)
        XCTAssertFalse(manager.shouldAutomaticallyCheck(), "内测暂停发布时不得自动检查")
        await manager.checkForUpdates()
        XCTAssertEqual(manager.state, .idle)
        XCTAssertNil(manager.lastSuccessfulCheck)
    }

    func testSkippedBuildOnlySuppressesThatBuild() throws {
        let defaults = makeDefaults()
        let manager = makeManager(defaults: defaults)
        let manifest = AppReleaseManifest(
            version: "9.9.9", build: "100", minimumOS: "14.0", notes: nil,
            file: "LabCrew-9.9.9.zip", sha256: String(repeating: "a", count: 64),
            signature: "sig", size: 10, publishedAt: nil
        )
        XCTAssertFalse(manager.isSkipped(manifest))
        manager.skip(manifest)
        XCTAssertTrue(manager.isSkipped(manifest))
        XCTAssertFalse(manager.silentUpdateAvailable)

        let newer = AppReleaseManifest(
            version: "10.0.0", build: "101", minimumOS: "14.0", notes: nil,
            file: "LabCrew-10.zip", sha256: String(repeating: "b", count: 64),
            signature: "sig", size: 10, publishedAt: nil
        )
        XCTAssertFalse(manager.isSkipped(newer))
    }

    func testSilentFailureDoesNotSurfaceErrorOrUpdateLastCheck() async throws {
        let defaults = makeDefaults()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FailingUpdateProtocol.self]
        let session = URLSession(configuration: configuration)
        let manager = AppUpdateManager(session: session, defaults: defaults, releasePaused: false)
        manager.feedURLString = "http://127.0.0.1:9/updates/manifest.json"

        await manager.checkAutomaticallyIfNeeded()
        XCTAssertEqual(manager.state, .idle, "静默失败必须保持 idle，不展示错误")
        XCTAssertNil(manager.lastSuccessfulCheck)

        await manager.checkForUpdates()
        if case .failed = manager.state {
            // 手动检查必须显示失败原因。
        } else {
            XCTFail("手动检查失败后应为 failed，实际 \(manager.state)")
        }
    }
}

private final class FailingUpdateProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
    }
    override func stopLoading() {}
}

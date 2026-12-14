import XCTest
@testable import ResearchOS

final class PrivacyRoutingPolicyTests: XCTestCase {
    private func profile(_ provider: ModelProvider) -> ModelProfile {
        ModelProfile(name: provider.displayName, provider: provider, modelID: "test-model")
    }

    func testPolicyAllowsExpectedProviders() {
        let cloud = profile(.aetherisCloud)
        let direct = profile(.openAICompatible)
        let anthropic = profile(.anthropic)

        XCTAssertTrue(ModelRoutingPolicy.selectedProvider.allows(cloud))
        XCTAssertTrue(ModelRoutingPolicy.selectedProvider.allows(direct))
        XCTAssertFalse(ModelRoutingPolicy.directOnly.allows(cloud))
        XCTAssertTrue(ModelRoutingPolicy.directOnly.allows(direct))
        XCTAssertTrue(ModelRoutingPolicy.directOnly.allows(anthropic))
        XCTAssertTrue(ModelRoutingPolicy.cloudOnly.allows(cloud))
        XCTAssertFalse(ModelRoutingPolicy.cloudOnly.allows(direct))
        XCTAssertFalse(ModelRoutingPolicy.cloudOnly.allows(anthropic))
    }

    func testLegacyWorkspaceSettingsDecodeSecureUsefulDefaults() throws {
        let data = Data("""
        {"appearance":"system"}
        """.utf8)
        let settings = try JSONDecoder().decode(WorkspaceSettings.self, from: data)
        XCTAssertEqual(settings.modelRoutingPolicy, .selectedProvider)
        XCTAssertTrue(settings.requiresNewOriginConfirmation)
    }

    func testRoutingPolicyRoundTrip() throws {
        var settings = WorkspaceSettings()
        settings.modelRoutingPolicy = .directOnly
        settings.requiresNewOriginConfirmation = false
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(WorkspaceSettings.self, from: data)
        XCTAssertEqual(decoded.modelRoutingPolicy, .directOnly)
        XCTAssertFalse(decoded.requiresNewOriginConfirmation)
    }

    @MainActor
    func testRouterSkipsForcedProfileDisallowedByPolicy() {
        let cloud = profile(.aetherisCloud)
        let direct = profile(.openAICompatible)
        let task = MissionTask(title: "test", kind: .writing, instruction: "test")
        var forcedTask = task
        forcedTask.forcedProfileID = cloud.id

        let router = ModelRouter(
            profiles: [cloud, direct],
            preferredProfileID: cloud.id,
            routingPolicy: .directOnly
        )
        XCTAssertNil(router.profile(for: forcedTask), "明确选择被禁止的模型时不得静默切换到其他服务商")
        let automatic = ModelRouter(profiles: [cloud, direct], routingPolicy: .directOnly)
            .profile(for: task)
        XCTAssertEqual(automatic?.id, direct.id)
        XCTAssertNil(ModelRouter(profiles: [cloud], routingPolicy: .directOnly).profile(for: task))
    }
}

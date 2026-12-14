import XCTest
@testable import ResearchOS

@MainActor
final class SettingsCatalogTests: XCTestCase {
    private let requiredSections: Set<AetherisSettingsSection> = [
        .profile, .general, .needsMe, .modes, .monitoring, .shortcuts, .appearance, .voice,
        .models, .pet, .memory, .dataImport,
        .extensions, .agents, .teams, .hooks, .computerControl, .cloudEnvironment,
        .mobile, .remoteDevices, .ssh,
        .git, .worktrees, .workspaceIndex, .security,
        .archived,
        .labs, .network, .playground,
        .research, .workspace, .execution, .runtime, .browser, .about
    ]

    func testCatalogCoversAppendixAAndAetherisSections() {
        XCTAssertEqual(Set(AetherisSettingsSection.allCases), requiredSections)
        XCTAssertEqual(SettingsCatalog.pages.count, AetherisSettingsSection.allCases.count)
        XCTAssertEqual(Set(SettingsCatalog.pages.map(\.section)), requiredSections)
    }

    func testEveryPageAndFeatureHasStableIdentityAndHonestAvailability() throws {
        var pageIDs = Set<String>()
        var featureIDs = Set<String>()
        for page in SettingsCatalog.pages {
            XCTAssertTrue(pageIDs.insert(page.section.rawValue).inserted, "重复页面 ID：\(page.id)")
            XCTAssertFalse(page.title.trimmingCharacters(in: .whitespaces).isEmpty)
            XCTAssertFalse(page.section.symbol.isEmpty)
            XCTAssertFalse(page.section.group.isEmpty)
            XCTAssertTrue(SettingsCatalog.groupOrder.contains(page.section.group))
            XCTAssertFalse(page.subtitle.isEmpty)
            XCTAssertFalse(page.groups.isEmpty, "\(page.title) 至少需要一个分区")
            for group in page.groups {
                XCTAssertFalse(group.title.isEmpty)
                XCTAssertFalse(group.features.isEmpty)
                for feature in group.features {
                    XCTAssertTrue(featureIDs.insert(feature.id).inserted, "重复行 ID：\(feature.id)")
                    XCTAssertFalse(feature.title.isEmpty)
                    XCTAssertFalse(feature.detail.isEmpty)
                    XCTAssertFalse(feature.symbol.isEmpty)
                    if feature.availability == .unavailable {
                        XCTAssertNotNil(feature.reason?.trimmingCharacters(in: .whitespaces), "\(feature.id) 缺少不可用原因")
                        XCTAssertFalse(feature.reason?.isEmpty == true)
                    }
                }
            }
        }
    }

    func testRequiredGroupAndOrder() {
        XCTAssertEqual(AetherisSettingsSection.profile.group, "个人")
        XCTAssertEqual(AetherisSettingsSection.dataImport.group, "个人")
        XCTAssertEqual(AetherisSettingsSection.extensions.group, "集成")
        XCTAssertEqual(AetherisSettingsSection.cloudEnvironment.group, "集成")
        XCTAssertEqual(AetherisSettingsSection.mobile.group, "连接")
        XCTAssertEqual(AetherisSettingsSection.ssh.group, "连接")
        XCTAssertEqual(AetherisSettingsSection.git.group, "编码")
        XCTAssertEqual(AetherisSettingsSection.security.group, "编码")
        XCTAssertEqual(AetherisSettingsSection.archived.group, "归档管理")
        XCTAssertEqual(AetherisSettingsSection.playground.group, "其他")

        let personal = AetherisSettingsSection.allCases.filter { $0.group == "个人" }.map(\.title)
        XCTAssertEqual(personal, ["个人资料", "常规", "需要我", "模式配置", "任务监控", "快捷键", "外观", "语音", "模型", "桌面宠物", "记忆", "数据导入"])
    }

    func testSearchFindsRequiredPagesAndIsCaseInsensitive() {
        let cases: [(String, AetherisSettingsSection)] = [
            ("产物", .general),
            ("快捷键", .shortcuts),
            ("记忆", .memory),
            ("Git", .git),
            ("网络", .network),
            ("PROJECT_MEMORY", .memory),
            ("SSH", .ssh),
            ("Worktrees", .worktrees),
            ("QQQ", .playground),
            ("Cloudflare", .network),
            ("XeLaTeX", .runtime),
            ("MCP", .extensions)
        ]
        for (query, expected) in cases {
            let sections = SettingsCatalog.sections(matching: query)
            XCTAssertTrue(sections.contains(expected), "搜索 \(query) 未找到 \(expected.title)；实际：\(sections.map(\.title))")
            XCTAssertTrue(SettingsCatalog.sections(matching: query.lowercased()).contains(expected))
        }
    }

    func testEveryPageTitleAndGroupIsIndexed() {
        for page in SettingsCatalog.pages {
            XCTAssertTrue(SettingsCatalog.sections(matching: page.title).contains(page.section),
                          "页面标题不可搜索：\(page.title)")
            XCTAssertTrue(SettingsCatalog.search(page.section.group).contains { $0.section == page.section },
                          "分组未进入搜索索引：\(page.section.group) / \(page.title)")
        }
    }

    func testSearchResultCanLocateFeatureRow() throws {
        let results = SettingsCatalog.search("产物默认打开位置")
        let result = try XCTUnwrap(results.first { $0.featureID == "general.artifactOpen" })
        XCTAssertEqual(result.section, .general)
        XCTAssertNotNil(result.groupTitle)
    }

    func testEmptySearchAndNoResult() {
        XCTAssertTrue(SettingsCatalog.search("   ").isEmpty)
        XCTAssertTrue(SettingsCatalog.search("不存在的设置xyz").isEmpty)
    }

    func testUnavailableControlsAreNotWiredToFakeEnabledState() {
        let ids = [
            "git.forcePush", "computer.enabled", "computer.lockScreen", "voice.enabled",
            "pet.show", "ssh.add", "mobile.add", "worktrees.autoDelete",
            "cloud.sync", "playground.open", "archived.deleteAll"
        ]
        for id in ids {
            let feature = SettingsCatalog.feature(id)
            XCTAssertEqual(feature?.availability, .unavailable, "\(id) 必须明确不可用")
            XCTAssertNotNil(feature?.reason)
        }
    }

    func testOldWorkspaceJSONMigratesWithSafeDisplayDefaults() throws {
        let data = Data("""
        {
          "appearance": "深色",
          "researchField": "材料科学",
          "fontSize": 18,
          "density": "舒适"
        }
        """.utf8)
        let settings = try JSONDecoder().decode(WorkspaceSettings.self, from: data)
        XCTAssertEqual(settings.appearance, .dark)
        XCTAssertEqual(settings.researchField, "材料科学")
        XCTAssertEqual(settings.fontSize, 16)
        XCTAssertTrue(settings.showAgentActivity)
        XCTAssertTrue(settings.showReasoning)
        XCTAssertFalse(settings.expandToolDetails)
        XCTAssertEqual(settings.artifactOpenLocation, .rightSide)
        XCTAssertTrue(settings.showSuggestedPrompts)
        XCTAssertTrue(settings.needsMeEnabled)
        XCTAssertTrue(settings.needsMeShowApprovals)
    }

    func testInvalidNewEnumerationFallsBackWithoutRejectingWorkspace() throws {
        let data = Data(#"{"artifactOpenLocation":"cloud-random","appearance":"neon","density":"unknown"}"#.utf8)
        let settings = try JSONDecoder().decode(WorkspaceSettings.self, from: data)
        XCTAssertEqual(settings.artifactOpenLocation, .rightSide)
        XCTAssertEqual(settings.appearance, .system)
        XCTAssertEqual(settings.density, .comfortable)
    }

    func testNewPreferencesRoundTrip() throws {
        var settings = WorkspaceSettings()
        settings.showAgentActivity = false
        settings.showReasoning = false
        settings.expandToolDetails = true
        settings.artifactOpenLocation = .newWindow
        settings.showSuggestedPrompts = false
        settings.needsMeEnabled = false
        settings.needsMeShowApprovals = false
        settings.needsMeShowFailedRuns = false

        let encoder = JSONEncoder()
        let data = try encoder.encode(settings)
        let restored = try JSONDecoder().decode(WorkspaceSettings.self, from: data)
        XCTAssertEqual(restored, settings)
        XCTAssertEqual(restored.artifactOpenLocation, .newWindow)
    }

    func testGeneralActivityActionPersistsAndReloadsWorkspace() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SettingsPersistence-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let gate = WorkspaceWriteGate()

        let store = WorkspaceStore(storageDirectory: root)
        store.writeGate = gate
        SettingsGeneralActions.setShowAgentActivity(false, store: store)
        XCTAssertNil(store.lastError)

        let reloaded = WorkspaceStore(storageDirectory: root)
        XCTAssertFalse(reloaded.settings.showAgentActivity)
        let raw = try Data(contentsOf: root.appendingPathComponent("workspace.json"))
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: raw) as? [String: Any])
        let settings = try XCTUnwrap(object["settings"] as? [String: Any])
        XCTAssertEqual(settings["showAgentActivity"] as? Bool, false)
    }

    func testNeedsMeDerivesApprovalsFailuresInterruptionsAndWaitingMissions() throws {
        let conversationID = UUID()
        let runID = UUID()
        let callID = "call-1"
        let events = [
            AgentRunEvent(sequence: 1, kind: AgentRunEvent.Kind.approvalRequired, title: "等待写入批准", detail: "研究笔记", status: "waiting", toolCallID: callID),
            AgentRunEvent(sequence: 2, kind: AgentRunEvent.Kind.modelCompleted, title: "模型完成")
        ]
        let failedRun = AgentRunRecord(conversationID: conversationID, status: .failed, events: [], errorSummary: "工具失败")
        let interruptedRun = AgentRunRecord(conversationID: conversationID, status: .interrupted, errorSummary: "App 退出")
        var mission = ResearchMission(question: "验证阿司匹林证据")
        mission.status = .waiting
        mission.pauseReason = .authorizationNeeded
        mission.pauseMessage = "需要批准联网检索"

        let summary = NeedsMeBuilder.build(
            runs: [
                AgentRunRecord(id: runID, conversationID: conversationID, status: .running, events: events),
                failedRun,
                interruptedRun
            ],
            missions: [mission],
            settings: WorkspaceSettings()
        )
        XCTAssertEqual(summary.approvalCount, 1)
        XCTAssertEqual(summary.failedCount, 1)
        XCTAssertEqual(summary.interruptedCount, 1)
        XCTAssertEqual(summary.waitingMissionCount, 1)
        XCTAssertEqual(summary.items.count, 4)
        XCTAssertTrue(summary.items.contains { $0.kind == .approval && $0.conversationID == conversationID })
    }

    func testResolvedApprovalDoesNotCreateNeedsMeItem() {
        let callID = "call-resolved"
        let events = [
            AgentRunEvent(sequence: 1, kind: AgentRunEvent.Kind.approvalRequired, title: "等待批准", toolCallID: callID),
            AgentRunEvent(sequence: 2, kind: AgentRunEvent.Kind.approvalResolved, title: "已批准", status: "approved", toolCallID: callID)
        ]
        let run = AgentRunRecord(conversationID: UUID(), status: .running, events: events)
        let summary = NeedsMeBuilder.build(runs: [run], missions: [], settings: WorkspaceSettings())
        XCTAssertEqual(summary.approvalCount, 0)
        XCTAssertTrue(summary.items.isEmpty)
    }

    func testNeedsMeFiltersAndDisabledMasterDoNotDeleteSourceRecords() {
        let run = AgentRunRecord(conversationID: UUID(), status: .failed, errorSummary: "失败")
        var settings = WorkspaceSettings()
        settings.needsMeShowFailedRuns = false
        let filtered = NeedsMeBuilder.build(runs: [run], missions: [], settings: settings)
        XCTAssertEqual(filtered.failedCount, 0)
        XCTAssertTrue(filtered.items.isEmpty)

        settings.needsMeEnabled = false
        let disabled = NeedsMeBuilder.build(runs: [run], missions: [], settings: settings)
        XCTAssertEqual(disabled, .empty)
    }
}

import XCTest
@testable import ResearchOS

/// 可选的真实模型验收：默认跳过，只有显式设置 AETHERIS_LIVE_MISSION=1 才运行。
/// 使用 /tmp/aetheris-real-task 中的 profile，并从本机 Keychain 读取该 profile 的密钥。
@MainActor
final class MissionLiveAspirinTests: XCTestCase {
    /// 验证 App 客户端 → Cloudflare trial → 上游模型。无需登录或本地上游 Key。
    func testCloudTrialRelayMinimalCompletion() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AETHERIS_LIVE_CLOUD_PING"] == "1", "未启用云端中继验收")
        let root = URL(fileURLWithPath: "/tmp/aetheris-real-task", isDirectory: true)
        let agents = AgentStore(storageDirectory: root)
        let profile = agents.ensureCloudTrialProfile()
        let client = AgentClientFactory.make(profile: profile, apiKey: "", timeoutInterval: 90)
        let turn = try await client.streamTurn(
            systemPrompt: "你是连通性测试助手，只按用户要求简短回答。",
            messages: [ModelWireMessage(role: "user", content: "只回复四个字：云端正常")],
            tools: [],
            onText: { _ in }
        )
        XCTAssertFalse(turn.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "云端中继应返回文本")

        // Mission 规划/节点与画布 AI 拆步走 ModelRouter，单独验证其凭证策略。
        let router = ModelRouter(
            profiles: [profile],
            preferredProfileID: profile.id,
            routingPolicy: .selectedProvider
        )
        let routed = try await router.client(for: MissionTask(
            title: "云端连通性", kind: .plan, instruction: "只回复：正常"
        ))
        let routedTurn = try await routed.client.streamTurn(
            systemPrompt: "只按用户要求简短回答。",
            messages: [ModelWireMessage(role: "user", content: "只回复两个字：正常")],
            tools: [],
            onText: { _ in }
        )
        XCTAssertFalse(routedTurn.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        print("LIVE_MISSION_ROUTER_OK model=\(routed.profile.modelID) text_length=\(routedTurn.text.count)")

        // 再走一次真实 AgentRuntime.send：覆盖运行前的凭证校验与请求组装，
        // 防止出现“底层 client 可用，但 App 在本地提前报缺少 API Key”。
        let runtimeRoot = URL(fileURLWithPath: "/tmp/aetheris-runtime-ping", isDirectory: true)
        try? FileManager.default.createDirectory(at: runtimeRoot, withIntermediateDirectories: true)
        let workspace = WorkspaceStore(storageDirectory: runtimeRoot)
        let runtimeAgents = AgentStore(storageDirectory: runtimeRoot)
        let runtimeProfile = runtimeAgents.ensureCloudTrialProfile()
        let runtime = AgentRuntime(store: workspace, agentStore: runtimeAgents)
        let conversation = try XCTUnwrap(runtimeAgents.createConversation(
            projectID: workspace.projects.first?.id,
            title: "云端连通性验收"
        ))
        runtime.send(
            prompt: "只回复四个字：云端正常",
            conversation: conversation,
            context: AgentContext(projectID: workspace.projects.first?.id),
            profile: runtimeProfile
        )
        var finalText: String?
        for _ in 0..<180 {
            try await Task.sleep(nanoseconds: 500_000_000)
            guard !runtime.isRunning,
                  let current = runtimeAgents.snapshot.conversations.first(where: { $0.id == conversation.id }),
                  let assistant = current.messages.last(where: { $0.role == .assistant }),
                  !assistant.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { continue }
            finalText = assistant.content
            break
        }
        XCTAssertNotNil(finalText, "AgentRuntime 应通过云端中继完成回复；若失败请查看 run-history.json")
        print("LIVE_RUNTIME_PING_OK provider=\(runtimeProfile.provider) model=\(runtimeProfile.modelID) text_length=\(finalText?.count ?? 0)")
        print("LIVE_CLOUD_PING_OK provider=\(profile.provider) model=\(profile.modelID) text_length=\(turn.text.count)")
    }

    func testDeepSeekCloudReasoningAndToolRoundTrip() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AETHERIS_LIVE_DEEPSEEK"] == "1", "未启用 DeepSeek 云端验收")
        let root = URL(fileURLWithPath: "/tmp/aetheris-deepseek-live", isDirectory: true)
        let agents = AgentStore(storageDirectory: root)
        agents.syncCloudModels(CloudModelDescriptor.builtIn)
        let profile = try XCTUnwrap(agents.snapshot.profiles.first { $0.modelID == "deepseek-flash" })
        var configured = profile
        configured.reasoningEffort = .high
        let client = AgentClientFactory.make(profile: configured, apiKey: "", timeoutInterval: 180)
        let tool = ModelToolDefinition(
            name: "lookup_marker",
            description: "查询验收标记。调用时 marker 必须为 AETHERIS-42。",
            parametersJSON: #"{"type":"object","properties":{"marker":{"type":"string"}},"required":["marker"]}"#
        )
        let first = try await client.streamTurn(
            systemPrompt: "你是工具调用验收助手。必须调用 lookup_marker，不要凭空猜测工具结果。",
            messages: [ModelWireMessage(role: "user", content: "请查询标记 AETHERIS-42，然后告诉我工具返回的数字。")],
            tools: [tool],
            onText: { _ in }
        )
        let call = try XCTUnwrap(first.toolCalls.first, "第一轮应发起工具调用；正文：\(first.text.prefix(300))")
        // 上游可能在某些工具轮次返回空 reasoning_content；有内容时必须原样回传。
        if let reasoning = first.reasoning { XCTAssertFalse(reasoning.isEmpty) }
        let messages = [
            ModelWireMessage(role: "user", content: "请查询标记 AETHERIS-42，然后告诉我工具返回的数字。"),
            ModelWireMessage(
                role: "assistant", content: first.text.isEmpty ? nil : first.text,
                toolCalls: first.toolCalls, reasoningContent: first.reasoning
            ),
            ModelWireMessage(role: "tool", content: #"{"value":42}"#, toolCallID: call.id, name: call.name),
        ]
        let second = try await client.streamTurn(
            systemPrompt: "根据工具结果简短回答。",
            messages: messages,
            tools: [],
            onText: { _ in }
        )
        XCTAssertTrue(second.text.contains("42"), "第二轮应读取工具结果：\(second.text.prefix(300))")
        print("LIVE_DEEPSEEK_OK model=\(configured.modelID) reasoning_chars=\(first.reasoning?.count ?? 0) final_length=\(second.text.count)")
    }

    func testAspirinLiteratureMissionEndsAndExposesTrace() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AETHERIS_LIVE_MISSION"] == "1", "未启用真实模型验收")
        let root = URL(fileURLWithPath: "/tmp/aetheris-real-task", isDirectory: true)
        let store = WorkspaceStore(storageDirectory: root)
        let agents = AgentStore(storageDirectory: root)
        let workflows = WorkflowStore(storageDirectory: root)
        let missions = MissionStore(storageDirectory: root)
        let runner = MissionRunner(store: missions, workspace: store, agentStore: agents, workflowStore: workflows)

        let question = "实验室如何合成阿司匹林？请调研阿司匹林（aspirin/acetylsalicylic acid）由水杨酸乙酰化的合成路线、催化剂与工艺改进，比较证据、安全性和可复现性；不要泛泛检索安全生产或犯罪治理。没有真实数据不要编造结果，最终生成证据矩阵、报告、网站和幻灯片。"
        var mission = ResearchMission(question: question, projectID: store.projects.first?.id)
        mission.authorization.literatureSearch = true
        mission.authorization.executeCode = false
        mission.authorization.existingDataAnalysis = false
        mission.budget.maxCost = 1.0
        mission.budget.maxModelCalls = 40
        mission.budget.maxWallClockMinutes = 20
        mission.tasks = MissionTemplate.literatureReview.tasks(question: question)
        if ProcessInfo.processInfo.environment["AETHERIS_LIVE_CLOUD"] == "1" {
            let cloud = agents.ensureCloudTrialProfile()
            for index in mission.tasks.indices {
                mission.tasks[index].forcedProfileID = cloud.id
            }
            print("LIVE_CLOUD_PROVIDER=aetherisCloud baseURL=\(cloud.baseURL)")
        }
        mission.status = .ready
        mission.workspaceDirectory = "Missions/\(mission.id.uuidString)"
        missions.upsert(mission)
        _ = try missions.directory(for: mission)

        print("LIVE_MISSION_ID=\(mission.id.uuidString)")
        runner.run(missionID: mission.id)
        let deadline = Date().addingTimeInterval(18 * 60)
        var lastSummary = ""
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 2_000_000_000)
            guard let current = missions.mission(id: mission.id) else { break }
            let summary = "\(current.status.rawValue) calls=\(current.usage.modelCalls) tasks=\(current.tasks.map { $0.status.rawValue }.joined(separator: ","))"
            if summary != lastSummary {
                print("LIVE_STATE \(summary)")
                if let message = current.pauseMessage { print("LIVE_MESSAGE \(message.prefix(800))") }
                for task in current.tasks where task.status == .failed {
                    print("LIVE_FAILED \(task.title): \((task.errorSummary ?? "").prefix(800))")
                }
                lastSummary = summary
            }
            if [.succeeded, .failed, .cancelled, .waiting].contains(current.status) { break }
        }

        let final = try XCTUnwrap(missions.mission(id: mission.id))
        print("LIVE_FINAL=\(final.status.rawValue) artifacts=\(final.artifacts.count) events=\(final.events.count)")
        let directory = try missions.directory(for: final)
        let timeline = directory.appendingPathComponent("timeline.jsonl")
        XCTAssertTrue(FileManager.default.fileExists(atPath: timeline.path), "时间线应已落盘")
        XCTAssertFalse(final.events.isEmpty, "应保留完整事件记录")
        print("LIVE_DIR=\(directory.path)")
        for task in final.tasks {
            print("LIVE_TASK \(task.title) [\(task.status.rawValue)] files=\(task.outputFiles)")
        }
    }
}

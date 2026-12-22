import XCTest
@testable import ResearchOS

// MARK: - 规划解析 / DAG

final class MissionPlannerTests: XCTestCase {
    func testParserMapsAliasesAndDependencies() throws {
        let text = """
        规划如下：
        ```json
        {"tasks":[
          {"id":"t1","title":"检索","type":"search","instruction":"找文献","dependsOn":[]},
          {"id":"t2","title":"证据","kind":"synthesis","task":"交叉核验","dependsOn":["t1"]},
          {"id":"t3","title":"绘图","kind":"plot","description":"画图","dependencies":["t1"]},
          {"id":"t4","title":"交付","kind":"ppt","instruction":"生成幻灯片","dependsOn":["t2","t3"]}
        ]}
        ```
        """
        let draft = try XCTUnwrap(MissionPlanParser.parse(text))
        XCTAssertEqual(draft.tasks.count, 4)
        XCTAssertEqual(draft.tasks[0].kind, .literatureSearch)
        XCTAssertEqual(draft.tasks[1].kind, .evidenceSynthesis)
        XCTAssertEqual(draft.tasks[2].kind, .makeFigure)
        XCTAssertEqual(draft.tasks[3].kind, .slides)
        XCTAssertEqual(draft.tasks[1].dependsOn, [draft.tasks[0].id])
        XCTAssertEqual(Set(draft.tasks[3].dependsOn), [draft.tasks[1].id, draft.tasks[2].id])
        XCTAssertTrue(MissionGraphBuilder.validate(draft.tasks).isEmpty)

        let levels = MissionGraphBuilder.levels(draft.tasks)
        XCTAssertEqual(levels.count, 3)
        XCTAssertEqual(levels[0].map(\.clientTaskID), ["t1"])
        XCTAssertEqual(Set(levels[1].map(\.clientTaskID)), ["t2", "t3"])
        XCTAssertEqual(levels[2].map(\.clientTaskID), ["t4"])
        XCTAssertEqual(MissionGraphBuilder.workflowKind(for: .dataAnalysis), "mission_code")
        XCTAssertEqual(MissionGraphBuilder.workflowKind(for: .latex), "mission_export")
    }

    func testParserRejectsUnknownDependencyAndInvalidJSON() {
        let broken = #"{"tasks":[{"id":"a","title":"A","instruction":"x","dependsOn":["missing"]}]}"#
        XCTAssertNil(MissionPlanParser.parse(broken))
        XCTAssertNil(MissionPlanParser.parse("not json"))
        XCTAssertNil(MissionPlanParser.parse(#"{"tasks":[]}"#))
    }

    func testCycleAndMissingDependencyAreDetected() {
        let a = MissionTask(clientTaskID: "a", title: "A", kind: .generic, instruction: "a")
        var b = MissionTask(clientTaskID: "b", title: "B", kind: .generic, instruction: "b")
        b.dependsOn = [a.id]
        var cyclicA = a
        cyclicA.dependsOn = [b.id]

        XCTAssertTrue(MissionGraphBuilder.hasCycle([cyclicA, b]))
        XCTAssertFalse(MissionGraphBuilder.validate([cyclicA, b]).isEmpty)

        var orphan = a
        orphan.dependsOn = [UUID()]
        let issues = MissionGraphBuilder.validate([orphan])
        XCTAssertTrue(issues.contains { $0.message.contains("不存在") })
    }

    @MainActor
    func testWorkflowNodesHaveSeparateIdentityAndPortCompatibleEdges() throws {
        let search = MissionTask(title: "检索", kind: .literatureSearch, instruction: "找文献")
        let evidence = MissionTask(title: "证据", kind: .evidenceSynthesis, instruction: "综合", dependsOn: [search.id])
        let code = MissionTask(title: "分析", kind: .dataAnalysis, instruction: "计算", dependsOn: [search.id, evidence.id])
        let export = MissionTask(title: "报告", kind: .report, instruction: "导出", dependsOn: [evidence.id, code.id])
        var mission = ResearchMission(question: "测试", projectID: nil)
        mission.tasks = [search, evidence, code, export]
        let registry = WorkflowNodeRegistry()
        MissionNodes.register(on: registry)
        let workflow = MissionGraphBuilder.makeWorkflow(mission: mission, registry: registry)

        XCTAssertEqual(workflow.nodes.count, 6, "报告阶段拆为正文/导出，另有独立的清单汇总节点")
        XCTAssertEqual(Set(workflow.nodes.map(\.id)).intersection([search.id, evidence.id, code.id, export.id]).count, 0)
        XCTAssertEqual(Set(workflow.nodes.compactMap(\.missionTaskID)), Set([search.id, evidence.id, code.id, export.id]))
        XCTAssertEqual(workflow.nodes.filter { $0.missionTaskID == export.id }.count, 1)
        XCTAssertTrue(workflow.nodes.contains { $0.kind == "mission_export" && $0.missionTaskID == nil })
        XCTAssertTrue(workflow.nodes.contains { $0.kind == "mission_manifest" && $0.missionTaskID == nil })
        XCTAssertGreaterThanOrEqual(workflow.edges.count, 4)
        for edge in workflow.edges {
            let source = try XCTUnwrap(workflow.node(edge.sourceNodeID))
            let target = try XCTUnwrap(workflow.node(edge.targetNodeID))
            let output = try XCTUnwrap(source.outputs.first { $0.id == edge.sourcePortID })
            let input = try XCTUnwrap(target.inputs.first { $0.id == edge.targetPortID })
            XCTAssertTrue(input.kind.accepts(output.kind), "\(source.title) -> \(target.title)")
        }
        let xs = Dictionary(uniqueKeysWithValues: workflow.nodes.compactMap { node -> (UUID, Double)? in
            guard let taskID = node.missionTaskID else { return nil }
            return (taskID, node.x)
        })
        XCTAssertLessThan(try XCTUnwrap(xs[search.id]), try XCTUnwrap(xs[evidence.id]))
        XCTAssertLessThan(try XCTUnwrap(xs[evidence.id]), try XCTUnwrap(xs[code.id]))
        XCTAssertLessThan(try XCTUnwrap(xs[code.id]), try XCTUnwrap(xs[export.id]))
        XCTAssertFalse(workflow.nodes.contains { $0.x == 60 && $0.y == 60 && $0.id != workflow.nodes.first?.id })

        let reportWriting = try XCTUnwrap(workflow.nodes.first { $0.missionTaskID == export.id })
        let reportExport = try XCTUnwrap(workflow.nodes.first { $0.kind == "mission_export" })
        let manifest = try XCTUnwrap(workflow.nodes.first { $0.kind == "mission_manifest" })
        XCTAssertLessThan(reportWriting.x, reportExport.x)
        XCTAssertLessThan(reportExport.x, manifest.x)
        XCTAssertTrue(workflow.edges.contains { $0.sourceNodeID == reportExport.id && $0.targetNodeID == manifest.id })
    }

    @MainActor
    func testLegacyMissionWithoutDependenciesIsConnectedAndLaidOut() throws {
        let search = MissionTask(title: "检索", kind: .literatureSearch, instruction: "找文献")
        let evidence = MissionTask(title: "证据", kind: .evidenceSynthesis, instruction: "综合")
        var mission = ResearchMission(question: "测试", projectID: nil)
        mission.tasks = [search, evidence]
        let registry = WorkflowNodeRegistry()
        MissionNodes.register(on: registry)
        let first = try XCTUnwrap(registry.definition(for: "literature_search")?.makeNode(x: 60, y: 60))
        let second = try XCTUnwrap(registry.definition(for: "mission_evidence")?.makeNode(x: 60, y: 60))
        var source = first
        source.id = search.id
        source.title = search.title
        var target = second
        target.id = evidence.id
        target.title = evidence.title
        let legacy = ResearchWorkflow(nodes: [source, target], edges: [])
        let repaired = MissionGraphBuilder.repairedWorkflow(legacy, mission: mission)
        XCTAssertFalse(repaired.edges.isEmpty)
        XCTAssertLessThan(try XCTUnwrap(repaired.node(search.id)).x,
                          try XCTUnwrap(repaired.node(evidence.id)).x)
    }

    @MainActor
    func testExpandedMissionGraphPassesValidationWithoutProject() throws {
        let search = MissionTask(title: "检索", kind: .literatureSearch, instruction: "找文献")
        let evidence = MissionTask(title: "证据", kind: .evidenceSynthesis, instruction: "综合", dependsOn: [search.id])
        let report = MissionTask(title: "报告", kind: .report, instruction: "撰写", dependsOn: [evidence.id])
        var mission = ResearchMission(question: "测试", projectID: nil)
        mission.tasks = [search, evidence, report]
        let registry = WorkflowNodeRegistry()
        MissionNodes.register(on: registry)
        let workflow = MissionGraphBuilder.makeWorkflow(mission: mission, registry: registry)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = WorkspaceStore(storageDirectory: root)
        let validator = WorkflowValidator(registry: registry, store: workspace)
        let issues = validator.validate(workflow, requiresProject: false)
        XCTAssertTrue(issues.isEmpty, issues.map(\.message).joined(separator: "；"))
    }

    func testResearchModeDoesNotTurnSimpleChatIntoMission() {
        XCTAssertFalse(ResearchMissionTrigger.shouldStart(
            mode: "chat", text: "调研一下阿司匹林的合成路线",
            messageCount: 0, hasMission: false, hasResources: false
        ))
        XCTAssertFalse(ResearchMissionTrigger.shouldStart(
            mode: "research", text: "你好，这个是什么意思？",
            messageCount: 0, hasMission: false, hasResources: false
        ))
        XCTAssertFalse(ResearchMissionTrigger.shouldStart(
            mode: "research", text: "请解释一下这段代码为什么报错。",
            messageCount: 2, hasMission: false, hasResources: false
        ))
        XCTAssertTrue(ResearchMissionTrigger.shouldStart(
            mode: "research", text: "调研阿司匹林近年的绿色合成路线，比较证据并给出参考文献。",
            messageCount: 0, hasMission: false, hasResources: false
        ))
        XCTAssertTrue(ResearchMissionTrigger.shouldStart(
            mode: "research", text: "请围绕这个课题完成系统文献综述并生成研究报告。",
            messageCount: 0, hasMission: false, hasResources: false
        ))
        XCTAssertFalse(ResearchMissionTrigger.shouldStart(
            mode: "research", text: "继续说明第二点。",
            messageCount: 4, hasMission: true, hasResources: false
        ))
        XCTAssertTrue(ResearchMissionTrigger.shouldStart(
            mode: "research", text: "/research 比较三种催化剂并给出证据",
            messageCount: 0, hasMission: false, hasResources: false
        ))
    }

    func testDirectToolOperationsAndLongOrdinaryChatDoNotAutostartMission() {
        let first = "请在同一个任务里依次执行两条 shell 命令，不要合并：先执行 echo aetheris-first-ok，再执行 echo aetheris-second-ok。两条都必须实际运行，然后把两行输出原样告诉我。不要读写任何文件。"
        XCTAssertFalse(ResearchMissionTrigger.shouldStart(
            mode: "research", text: first, messageCount: 0, hasMission: false, hasResources: false
        ))
        let second = "分两次调用 shell 工具，第一次运行 echo aetheris-first-ok，第二次运行 echo aetheris-second-ok，最后告诉我两行输出。"
        XCTAssertFalse(ResearchMissionTrigger.shouldStart(
            mode: "research", text: second, messageCount: 0, hasMission: false, hasResources: false
        ))
        let longOrdinary = String(repeating: "请把这段普通说明处理得清楚一些，", count: 7) + "最后给出简短结论。"
        XCTAssertGreaterThanOrEqual(longOrdinary.count, 110)
        XCTAssertFalse(ResearchMissionTrigger.shouldStart(
            mode: "research", text: longOrdinary, messageCount: 0, hasMission: false, hasResources: false
        ))
        XCTAssertTrue(ResearchMissionTrigger.shouldStart(
            mode: "research", text: "请调研阿司匹林合成路线并比较证据，最后给出参考文献。",
            messageCount: 0, hasMission: false, hasResources: false
        ))
    }

    func testEvidenceOnlySelectionStillExportsEvidence() {
        let selection = MissionDeliverableSelection(items: [])
        XCTAssertEqual(selection.exportKinds, ["evidence"])
    }

    func testDeliverableSelectionControlsExportKinds() {
        let defaults = MissionDeliverableSelection()
        XCTAssertTrue(defaults.exportKinds.contains("evidence"), "证据链必须始终生成")
        XCTAssertTrue(defaults.exportKinds.contains("web") == false)
        XCTAssertTrue(defaults.exportKinds.contains("pptx") == false)
        var custom = MissionDeliverableSelection(items: [.website, .slides, .codeAndData])
        XCTAssertTrue(custom.exportKinds.contains("evidence"), "即使不选报告，证据链仍保留")
        XCTAssertTrue(custom.exportKinds.contains("web"))
        XCTAssertTrue(custom.exportKinds.contains("pptx"))
        XCTAssertTrue(custom.exportKinds.contains("codeData"))
        XCTAssertFalse(custom.exportKinds.contains("markdown"))
    }

    func testFilteringRemovedDeliveryBranchRewiresDependencies() throws {
        let evidence = MissionTask(clientTaskID: "evidence", title: "证据", kind: .evidenceSynthesis, instruction: "综合")
        let writing = MissionTask(clientTaskID: "writing", title: "撰写", kind: .writing, instruction: "成文", dependsOn: [evidence.id])
        let website = MissionTask(clientTaskID: "web", title: "网页", kind: .website, instruction: "建站", dependsOn: [writing.id, evidence.id])
        let slides = MissionTask(clientTaskID: "slides", title: "幻灯片", kind: .slides, instruction: "PPT", dependsOn: [website.id])
        let tasks = [evidence, writing, website, slides]
        var selection = MissionDeliverableSelection()
        selection.items = [.report]
        let filtered = MissionGraphBuilder.filtering(tasks, deliverables: selection)
        XCTAssertEqual(filtered.map(\.clientTaskID), ["evidence", "writing"])
        XCTAssertEqual(filtered.first(where: { $0.id == writing.id })?.dependsOn, [evidence.id])
        XCTAssertTrue(MissionGraphBuilder.validate(filtered).isEmpty)

        selection.items = [.website]
        let webOnly = MissionGraphBuilder.filtering(tasks, deliverables: selection)
        let webTask = try XCTUnwrap(webOnly.first { $0.kind == .website })
        XCTAssertEqual(Set(webTask.dependsOn), [writing.id, evidence.id])
        XCTAssertFalse(webOnly.contains { $0.kind == .slides })
    }

    func testEvidenceChainIsInsertedWhenPlannerOmitsIt() throws {
        let search = MissionTask(clientTaskID: "s", title: "检索", kind: .literatureSearch, instruction: "找资料")
        let report = MissionTask(clientTaskID: "r", title: "报告", kind: .report, instruction: "写报告", dependsOn: [search.id])
        let result = MissionGraphBuilder.ensuringEvidenceChain([search, report])
        let evidence = try XCTUnwrap(result.first { $0.kind == .evidenceSynthesis })
        XCTAssertEqual(evidence.dependsOn, [search.id])
        XCTAssertEqual(Set(result.first { $0.id == report.id }?.dependsOn ?? []), [search.id, evidence.id])
        XCTAssertTrue(MissionGraphBuilder.validate(result).isEmpty)
        XCTAssertEqual(MissionGraphBuilder.ensuringEvidenceChain(result).count, result.count)
    }

    @MainActor
    func testTemplatesProduceValidGraphs() {
        for template in MissionTemplate.allCases {
            let tasks = template.tasks(question: "交叉学科问题")
            XCTAssertGreaterThanOrEqual(tasks.count, 4, template.rawValue)
            XCTAssertTrue(MissionGraphBuilder.validate(tasks).isEmpty, template.rawValue)
            XCTAssertFalse(MissionGraphBuilder.levels(tasks).isEmpty)
        }
    }
}

// MARK: - 模型路由与预算

@MainActor
final class MissionRouterTests: XCTestCase {
    private func profile(
        _ name: String,
        capabilities: [ModelCapability],
        inputCost: Double?,
        enabled: Bool = true,
        createdAt: Date = Date(timeIntervalSince1970: 1_700_000_000)
    ) -> ModelProfile {
        var p = ModelProfile(name: name, provider: .openAICompatible, modelID: name, createdAt: createdAt)
        p.capabilities = capabilities
        p.inputCostPerMillion = inputCost
        p.outputCostPerMillion = inputCost.map { $0 * 3 }
        p.isEnabled = enabled
        return p
    }

    func testRoutesToCheapestCapableEnabledProfile() {
        let cheapCoder = profile("cheap-coder", capabilities: [.coding], inputCost: 0.2)
        let writer = profile("writer", capabilities: [.writing], inputCost: 0.1)
        let expensiveCoder = profile("expensive-coder", capabilities: [.coding, .reasoning], inputCost: 2)
        let router = ModelRouter(profiles: [expensiveCoder, writer, cheapCoder])
        let task = MissionTask(title: "写代码", kind: .code, instruction: "run")

        XCTAssertEqual(router.profile(for: task)?.name, "cheap-coder")

        var forced = task
        forced.forcedProfileID = expensiveCoder.id
        XCTAssertEqual(router.profile(for: forced)?.name, "expensive-coder")
    }

    func testDisabledProfileFallsBackAndUnknownCostSortsLast() {
        let disabled = profile("disabled", capabilities: [.coding], inputCost: 0.01, enabled: false)
        let unknown = profile("unknown", capabilities: [.coding], inputCost: nil)
        let known = profile("known", capabilities: [.coding], inputCost: 0.5)
        let router = ModelRouter(profiles: [disabled, unknown, known])
        let task = MissionTask(title: "分析", kind: .dataAnalysis, instruction: "x")
        XCTAssertEqual(router.profile(for: task)?.name, "known")

        let unknownOnly = ModelRouter(profiles: [disabled, unknown])
        XCTAssertEqual(unknownOnly.profile(for: task)?.name, "unknown")
    }

    func testBudgetGuardsCallsButNotLocalEstimatedCost() {
        let budget = MissionBudget(maxCost: 0.01, maxModelCalls: 2)
        let router = ModelRouter(profiles: [])
        var usage = MissionUsage(modelCalls: 2)
        XCTAssertThrowsError(try router.assertCanSpend(usage, budget: budget))

        usage = MissionUsage(modelCalls: 0, estimatedCost: 100)
        XCTAssertNoThrow(try router.assertCanSpend(usage, budget: budget))

        let collector = MissionUsageCollector(budget: budget)
        XCTAssertNoThrow(try collector.beforeCall())
        let p = profile("p", capabilities: [.writing], inputCost: 1)
        collector.record(profile: p, inputCharacters: 3_000_000, outputCharacters: 300_000)
        XCTAssertEqual(collector.usage.modelCalls, 1)
        XCTAssertGreaterThan(collector.usage.estimatedCost, 1)
        XCTAssertNoThrow(try collector.beforeCall(), "估算成本不再是停止条件")
        collector.record(profile: p, inputCharacters: 1, outputCharacters: 1)
        XCTAssertThrowsError(try collector.beforeCall(), "仍受模型调用次数安全上限约束")
    }
}

// MARK: - 证据矩阵

final class EvidenceMatrixTests: XCTestCase {
    func testParseClassifiesSupportAndFiltersUnknownSources() throws {
        let sources = [
            EvidenceSource(id: "a", title: "A", kind: "crossref"),
            EvidenceSource(id: "b", title: "B", kind: "crossref")
        ]
        let text = """
        ```json
        {"items":[
          {"claim":"主张一","sourceIDs":["a","b"],"stance":"support","detail":"一致"},
          {"claim":"主张二","sources":["a"],"stance":"neutral"},
          {"claim":"主张三","sourceIDs":["ghost"]},
          {"claim":"","sourceIDs":["a"]}
        ]}
        ```
        """
        let matrix = EvidenceMatrixBuilder.parse(text, fallbackSources: sources)
        XCTAssertEqual(matrix.items.count, 3)
        XCTAssertEqual(matrix.items[0].status, "cross_supported")
        XCTAssertEqual(matrix.items[1].status, "single_source")
        XCTAssertEqual(matrix.items[2].status, "unverified")
        XCTAssertEqual(matrix.pendingCount, 2)
        XCTAssertEqual(matrix.verifiedReferences.count, 2)

        let markdown = matrix.markdown()
        XCTAssertTrue(markdown.contains("主张一"))
        XCTAssertTrue(markdown.contains("参考文献"))
    }

    func testMergeDeduplicatesSourcesAndClaims() {
        let a = EvidenceSource(id: "a", title: "A", kind: "x")
        let b = EvidenceSource(id: "b", title: "B", kind: "x")
        let item = EvidenceItem(claim: "same", sourceIDs: ["a"], stance: "support", status: "single_source", detail: "")
        let lhs = EvidenceMatrix(sources: [a], items: [item])
        let rhs = EvidenceMatrix(
            sources: [a, b],
            items: [item, EvidenceItem(claim: "new", sourceIDs: ["b"], stance: "against", status: "single_source", detail: "")]
        )
        let merged = EvidenceMatrixBuilder.merge(lhs, rhs)
        XCTAssertEqual(merged.sources.count, 2)
        XCTAssertEqual(merged.items.count, 2)
    }
}

// MARK: - Mission 持久化与目录隔离

@MainActor
final class MissionWorkspaceSelectionTests: XCTestCase {
    func testMainAndSideConversationBothRestoreMission() {
        let mainID = UUID(), sideID = UUID(), otherID = UUID()
        var mission = ResearchMission(question: "q")
        mission.conversationID = mainID
        mission.sideConversationID = sideID
        let other = ResearchMission(question: "other")
        let missions = [mission, other]

        XCTAssertEqual(MissionWorkspaceSelection.missionID(forConversationID: mainID, in: missions), mission.id)
        XCTAssertEqual(MissionWorkspaceSelection.missionID(forConversationID: sideID, in: missions), mission.id)
        XCTAssertNil(MissionWorkspaceSelection.missionID(forConversationID: otherID, in: missions))
        XCTAssertNil(MissionWorkspaceSelection.missionID(forConversationID: nil, in: missions))
        XCTAssertTrue(MissionWorkspaceSelection.isSideConversation(sideID, of: mission))
        XCTAssertFalse(MissionWorkspaceSelection.isSideConversation(mainID, of: mission))
    }
}

final class MissionCodeChangesLoaderTests: XCTestCase {
    func testLoadsOnlyMissionConversationDiffsAndRecordedPatchFiles() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mission-changes-\(UUID().uuidString)", isDirectory: true)
        let changes = root.appendingPathComponent("changes", isDirectory: true)
        try FileManager.default.createDirectory(at: changes, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("--- a/code.py\n+++ b/code.py\n@@\n-old\n+new\n".utf8)
            .write(to: changes.appendingPathComponent("analysis.diff"))
        try Data("not a diff".utf8).write(to: changes.appendingPathComponent("notes.txt"))

        let mainID = UUID(), sideID = UUID(), unrelatedID = UUID()
        var mission = ResearchMission(question: "q")
        mission.conversationID = mainID
        mission.sideConversationID = sideID
        let change = AgentFileChange(
            relativePath: "code/from-agent.py",
            operation: .update,
            before: "old",
            after: "new",
            unifiedDiff: "--- a/code/from-agent.py\n+++ b/code/from-agent.py\n@@\n-old\n+new\n",
            beforeSHA256: nil,
            afterSHA256: nil
        )
        var message = AgentMessage(role: .assistant, content: "")
        message.toolCalls = [AgentToolCall(
            id: "call-1", name: "apply_patch", argumentsJSON: "{}",
            status: .completed, fileChanges: [change]
        )]
        var main = AgentConversation(title: "main")
        main.id = mainID
        main.messages = [message]
        var unrelated = AgentConversation(title: "other")
        unrelated.id = unrelatedID
        unrelated.messages = [message]

        let records = MissionCodeChangesLoader.load(
            directory: root,
            conversations: [main, unrelated],
            mission: mission
        )
        XCTAssertEqual(records.count, 2)
        XCTAssertTrue(records.contains { $0.title == "修改 · code/from-agent.py" })
        XCTAssertTrue(records.contains { $0.title == "analysis.diff" })
        XCTAssertFalse(records.contains { $0.detail == "notes.txt" })
    }
}

@MainActor
final class MissionStoreTests: XCTestCase {
    private var roots: [URL] = []

    override func tearDown() {
        for root in roots { try? FileManager.default.removeItem(at: root) }
        roots.removeAll()
        super.tearDown()
    }

    private func makeStore() throws -> (MissionStore, URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aetheris-mission-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        roots.append(root)
        return (MissionStore(storageDirectory: root), root)
    }

    func testEachMissionGetsIndependentWorkspaceAndTimeline() throws {
        let (store, _) = try makeStore()
        let first = ResearchMission(question: "第一个任务")
        let second = ResearchMission(question: "第二个任务")
        store.upsert(first)
        store.upsert(second)

        let firstDirectory = try store.directory(for: first)
        let secondDirectory = try store.directory(for: second)
        XCTAssertNotEqual(firstDirectory, secondDirectory)
        XCTAssertEqual(firstDirectory.lastPathComponent, first.id.uuidString)
        for name in ["input", "data", "code", "figures", "report", "slides", "browser", "chat", "changes", "terminal"] {
            var isDirectory: ObjCBool = false
            XCTAssertTrue(FileManager.default.fileExists(atPath: firstDirectory.appendingPathComponent(name).path, isDirectory: &isDirectory))
            XCTAssertTrue(isDirectory.boolValue)
        }

        store.appendEvent("test", title: "密钥检查", detail: "Authorization: Bearer abcdefgh12345678", taskID: nil, to: first.id)
        let event = try XCTUnwrap(store.mission(id: first.id)?.events.last)
        XCTAssertFalse(event.detail.contains("abcdefgh12345678"))
        XCTAssertTrue(event.detail.contains("[REDACTED]"))

        store.saveTimeline(for: store.mission(id: first.id)!)
        let timeline = try String(contentsOf: firstDirectory.appendingPathComponent("timeline.jsonl"))
        XCTAssertTrue(timeline.contains("密钥检查"))
        XCTAssertFalse(timeline.contains("abcdefgh12345678"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: secondDirectory.appendingPathComponent("timeline.jsonl").path))
    }

    func testCorruptMissionFileIsIsolated() throws {
        let (_, root) = try makeStore()
        let file = root.appendingPathComponent("missions.json")
        try Data("{ broken".utf8).write(to: file)

        let reloaded = MissionStore(storageDirectory: root)
        XCTAssertTrue(reloaded.missions.isEmpty)
        let files = try FileManager.default.contentsOfDirectory(atPath: root.path)
        XCTAssertFalse(files.contains("missions.json"))
        XCTAssertTrue(files.contains { $0.hasPrefix("missions-corrupt-") && $0.hasSuffix(".json") })
    }

    func testFailedQuarantineBlocksSaveSoOriginalBytesSurvive() throws {
        // Review P2-3: when the corrupt archive cannot be moved aside (name
        // collision), a later save must not overwrite the recoverable bytes
        // with an empty list.
        let (_, root) = try makeStore()
        let file = root.appendingPathComponent("missions.json")
        let original = Data("{ broken but recoverable".utf8)
        try original.write(to: file)

        // Occupy every plausible quarantine target name around "now" so the
        // moveItem inside MissionStore.load() fails deterministically.
        let formatter = ISO8601DateFormatter()
        for offset in -2...5 {
            let date = Date().addingTimeInterval(TimeInterval(offset))
            let name = "missions-corrupt-\(formatter.string(from: date)).json"
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent(name),
                withIntermediateDirectories: true
            )
        }

        let store = MissionStore(storageDirectory: root)
        XCTAssertNotNil(store.lastError)
        XCTAssertTrue(store.lastError?.contains("暂停写入") == true, "必须明确提示已暂停写入")

        store.upsert(ResearchMission(question: "不应写盘"))
        XCTAssertEqual(try Data(contentsOf: file), original, "原始损坏文件必须原样保留")
    }
}

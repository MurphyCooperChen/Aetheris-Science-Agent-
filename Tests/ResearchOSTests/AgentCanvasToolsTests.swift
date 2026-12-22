import XCTest
@testable import ResearchOS

@MainActor
final class AgentCanvasToolsTests: XCTestCase {
    private var roots: [URL] = []

    override func tearDown() {
        roots.forEach { try? FileManager.default.removeItem(at: $0) }
        roots = []
        super.tearDown()
    }

    private func makeFixture(
        nodes: [WorkflowNode]? = nil,
        edges: [WorkflowEdge] = []
    ) throws -> (URL, WorkflowStore, ResearchWorkflow, WorkflowNode, WorkflowNode) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aetheris-canvas-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        roots.append(root)
        let store = WorkflowStore(storageDirectory: root)
        store.writeGate = WorkspaceWriteGate()
        let registry = WorkflowNodeRegistry()
        let source = try XCTUnwrap(registry.definition(for: "text_input")).makeNode(x: 40, y: 80)
        let agent = try XCTUnwrap(registry.definition(for: "agent_analysis")).makeNode(x: 340, y: 80)
        var workflow = try XCTUnwrap(store.createWorkflow(name: "画布测试", projectID: UUID()))
        workflow.nodes = nodes ?? [source, agent]
        workflow.edges = edges
        workflow.groups = [WorkflowGroup(title: "保留分组", nodeIDs: [source.id], tint: "blue")]
        workflow.annotations = [WorkflowAnnotation(text: "保留注释", x: 20, y: 300, width: 200)]
        workflow.viewport = WorkflowViewport(scale: 0.61, offsetX: 17, offsetY: 29)
        store.upsert(workflow)
        return (root, store, workflow, source, agent)
    }

    private func tools(_ store: WorkflowStore, workflow: ResearchWorkflow) -> AgentCanvasTools {
        AgentCanvasTools(store: store, workflowID: workflow.id, registry: WorkflowNodeRegistry())
    }

    private func fileData(_ root: URL) throws -> Data {
        try Data(contentsOf: root.appendingPathComponent("workflows.json"))
    }

    func testDescribeAndReadNodeIncludeDependenciesRunStateAndRelativeArtifacts() throws {
        let source = WorkflowNodeRegistry().definition(for: "text_input")!.makeNode(x: 10, y: 20)
        let agent = WorkflowNodeRegistry().definition(for: "agent_analysis")!.makeNode(x: 300, y: 20)
        let edge = WorkflowEdge(
            sourceNodeID: source.id, sourcePortID: "text",
            targetNodeID: agent.id, targetPortID: "documents"
        )
        let (root, store, workflow, _, _) = try makeFixture(nodes: [source, agent], edges: [edge])
        let run = WorkflowRun(workflow: workflow, status: .failed, nodeStates: [
            WorkflowNodeRunState(
                nodeID: agent.id,
                status: .failed,
                detail: "分析中断",
                inputs: ["documents": WorkflowValue(payload: .markdown("上游文本"))],
                outputs: [
                    "report": WorkflowValue(
                        payload: .fileRefs([WorkflowFileRef(relativePath: "report.md", fileName: "report.md", byteCount: 42)])
                    )
                ],
                log: ["第一行", "第二行"],
                error: "测试错误"
            )
        ], error: "1 个节点失败")
        store.recordRun(run)

        let canvas = tools(store, workflow: workflow)
        let described = try canvas.describe()
        XCTAssertTrue(described.contains(workflow.id.uuidString))
        XCTAssertTrue(described.contains(source.title))
        XCTAssertTrue(described.contains("documents"))
        XCTAssertTrue(described.contains(edge.sourcePortID))
        XCTAssertTrue(described.contains("failed"))
        XCTAssertFalse(described.contains(root.path), "不得泄漏绝对路径")

        let readByTitle = try canvas.readNode(idOrName: agent.title)
        XCTAssertTrue(readByTitle.contains("测试错误"))
        XCTAssertTrue(readByTitle.contains("第二行"))
        XCTAssertTrue(readByTitle.contains("Artifacts/\(run.id.uuidString)/report.md"), readByTitle)
        XCTAssertTrue(readByTitle.contains("incoming_edges"))
        XCTAssertTrue(readByTitle.contains("上游文本"))
        XCTAssertFalse(readByTitle.contains(root.path))

        XCTAssertThrowsError(try canvas.readNode(idOrName: "不存在节点")) { error in
            XCTAssertEqual(error as? AgentCanvasError, .unknownNode("不存在节点"))
        }
    }

    func testDescribeIsBoundedForLargeNodeLogsAndValues() throws {
        let (_, store, workflow, source, _) = try makeFixture()
        let longText = String(repeating: "长", count: 20_000)
        let run = WorkflowRun(workflow: workflow, status: .succeeded, nodeStates: [
            WorkflowNodeRunState(nodeID: source.id, status: .succeeded, outputs: [
                "text": WorkflowValue(payload: .markdown(longText))
            ], log: Array(repeating: String(repeating: "日志", count: 1_000), count: 100))
        ])
        store.recordRun(run)
        let canvas = AgentCanvasTools(store: store, workflowID: workflow.id, maxOutputCharacters: 4_000)
        let result = try canvas.readNode(idOrName: source.id.uuidString)
        XCTAssertLessThanOrEqual(result.count, 4_100)
        XCTAssertTrue(result.contains("截断") || result.contains("truncated"))
    }

    func testProposalValidatesNodesPortsDuplicateInputsAndCyclesWithoutWriting() throws {
        let (root, store, workflow, source, agent) = try makeFixture()
        let canvas = tools(store, workflow: workflow)

        XCTAssertThrowsError(try canvas.proposeChanges([
            "nodes": [["kind": "not_registered", "title": "非法"]]
        ], toolCallID: "bad-type")) { error in
            guard case .unregisteredNodeType = error as? AgentCanvasError else {
                return XCTFail("应为未注册类型：\(error)")
            }
        }

        XCTAssertThrowsError(try canvas.proposeChanges([
            "edges": [[
                "source_node_id": source.id.uuidString, "source_port": "missing",
                "target_node_id": agent.id.uuidString, "target_port": "documents"
            ]]
        ], toolCallID: "bad-port")) { error in
            guard case .missingPort = error as? AgentCanvasError else { return XCTFail("应为端口错误：\(error)") }
        }

        XCTAssertThrowsError(try canvas.proposeChanges([
            "edges": [[
                "source_node_id": source.id.uuidString, "source_port": "text",
                "target_node_id": agent.id.uuidString, "target_port": "citations"
            ]]
        ], toolCallID: "bad-type")) { error in
            guard case .portTypeMismatch = error as? AgentCanvasError else { return XCTFail("应为类型错误：\(error)") }
        }

        let secondSource = try XCTUnwrap(WorkflowNodeRegistry().definition(for: "text_input")).makeNode(x: 40, y: 300)
        var twoInputs = workflow
        twoInputs.nodes = [source, agent, secondSource]
        store.upsert(twoInputs)
        let canvas2 = tools(store, workflow: twoInputs)
        _ = try canvas2.proposeChanges([
            "edges": [[
                "source_node_id": source.id.uuidString, "source_port": "text",
                "target_node_id": agent.id.uuidString, "target_port": "documents"
            ]]
        ], toolCallID: "first")
        // documents 允许多连接；改用只允许单连接的 report 端口验证重复输入。
        let report = WorkflowNodeRegistry().definition(for: "report_output")!.makeNode(x: 650, y: 80)
        var withReport = twoInputs
        withReport.nodes.append(report)
        store.upsert(withReport)
        let canvas3 = tools(store, workflow: withReport)
        let edge: [String: Any] = [
            "source_node_id": agent.id.uuidString, "source_port": "report",
            "target_node_id": report.id.uuidString, "target_port": "report"
        ]
        let first = try canvas3.proposeChanges(["edges": [edge]], toolCallID: "first-report")
        try canvas3.commit(first)
        XCTAssertThrowsError(try canvas3.proposeChanges(["edges": [edge]], toolCallID: "duplicate")) { error in
            // 相同边 ID 已存在时先被幂等/唯一校验拒绝；换成显式新 ID 验证端口独占。
            if case .duplicateEdgeID = error as? AgentCanvasError { return }
            guard case .duplicateInputConnection = error as? AgentCanvasError else {
                return XCTFail("应为重复输入或重复边：\(error)")
            }
        }
        var secondEdge = edge
        secondEdge["id"] = UUID().uuidString
        XCTAssertThrowsError(try canvas3.proposeChanges(["edges": [secondEdge]], toolCallID: "second-report")) { error in
            guard case .duplicateInputConnection = error as? AgentCanvasError else {
                return XCTFail("应为重复输入：\(error)")
            }
        }

        let a = WorkflowNodeRegistry().definition(for: "agent_analysis")!.makeNode(x: 0, y: 0)
        let b = WorkflowNodeRegistry().definition(for: "agent_analysis")!.makeNode(x: 300, y: 0)
        var cyclicWorkflow = workflow
        cyclicWorkflow.nodes = [a, b]
        cyclicWorkflow.edges = []
        store.upsert(cyclicWorkflow)
        let beforeRejectedCycle = try fileData(root)
        let cyclicCanvas = tools(store, workflow: cyclicWorkflow)
        XCTAssertThrowsError(try cyclicCanvas.proposeChanges([
            "edges": [
                ["source_node_id": a.id.uuidString, "source_port": "report",
                 "target_node_id": b.id.uuidString, "target_port": "documents"],
                ["source_node_id": b.id.uuidString, "source_port": "report",
                 "target_node_id": a.id.uuidString, "target_port": "documents"]
            ]
        ], toolCallID: "cycle")) { error in
            XCTAssertEqual(error as? AgentCanvasError, .cycle)
        }

        XCTAssertEqual(try fileData(root), beforeRejectedCycle, "被拒绝的环路提案不得改变磁盘")
    }

    func testProposalDoesNotWriteAndCommitPreservesLayoutThenReloadsIdempotently() throws {
        let (root, store, workflow, source, agent) = try makeFixture()
        let canvas = tools(store, workflow: workflow)
        let beforeData = try fileData(root)
        let newNodeID = UUID()
        let proposal = try canvas.proposeChanges([
            "nodes": [[
                "id": newNodeID.uuidString,
                "kind": "report_output",
                "title": "Agent 生成报告",
                "x": 680,
                "y": 120,
                "parameters": ["title": "提案报告"]
            ]],
            "update_nodes": [[
                "id": source.id.uuidString,
                "title": "更新后的输入",
                "x": 55,
                "parameters": ["text": "新的文本"]
            ]],
            "edges": [[
                "source_node_id": agent.id.uuidString, "source_port": "report",
                "target_node_id": newNodeID.uuidString, "target_port": "report"
            ]]
        ], toolCallID: "call-1", planStepID: "step-1")

        XCTAssertEqual(proposal.toolCallID, "call-1")
        XCTAssertEqual(proposal.planStepID, "step-1")
        XCTAssertEqual(proposal.operations.count, 3)
        XCTAssertEqual(try fileData(root), beforeData, "proposal 本身不得落盘")
        XCTAssertEqual(store.selectedWorkflow?.nodes.count, 2)

        let message = try canvas.commit(proposal)
        XCTAssertTrue(message.contains("已提交"))
        let saved = try XCTUnwrap(store.snapshot.workflows.first { $0.id == workflow.id })
        XCTAssertEqual(saved.nodes.count, 3)
        XCTAssertEqual(saved.node(source.id)?.title, "更新后的输入")
        XCTAssertEqual(saved.node(source.id)?.x, 55)
        XCTAssertEqual(saved.node(newNodeID)?.parameters["title"], .string("提案报告"))
        XCTAssertEqual(saved.groups, workflow.groups)
        XCTAssertEqual(saved.annotations, workflow.annotations)
        XCTAssertEqual(saved.viewport, workflow.viewport)
        XCTAssertEqual(saved.version, workflow.version + 1)
        XCTAssertEqual(saved.edges.count, 1)

        let committedUpdatedAt = saved.updatedAt
        let committedData = try fileData(root)
        let secondMessage = try canvas.commit(proposal)
        XCTAssertTrue(secondMessage.contains("已提交"))
        XCTAssertEqual(store.selectedWorkflow?.updatedAt, committedUpdatedAt)
        XCTAssertEqual(try fileData(root), committedData, "重复提交不得再次写盘")

        let reloaded = WorkflowStore(storageDirectory: root)
        let reloadedWorkflow = try XCTUnwrap(reloaded.workflowForTesting(id: workflow.id))
        XCTAssertEqual(reloadedWorkflow.nodes.count, 3)
        XCTAssertEqual(reloadedWorkflow.version, workflow.version + 1)
    }

    func testWorkflowSelectionRequiresExplicitCanvasAndRejectsMismatch() throws {
        let emptyRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("aetheris-empty-canvas-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyRoot, withIntermediateDirectories: true)
        roots.append(emptyRoot)
        let emptyStore = WorkflowStore(storageDirectory: emptyRoot)
        XCTAssertThrowsError(try AgentCanvasTools(store: emptyStore).describe()) { error in
            XCTAssertEqual(error as? AgentCanvasError, .noWorkflow)
        }

        let (root, store, _, _, _) = try makeFixture()
        _ = try XCTUnwrap(store.createWorkflow(name: "第二画布", projectID: UUID()))
        let url = root.appendingPathComponent("workflows.json")
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        object["selectedWorkflowID"] = NSNull()
        let data = try JSONSerialization.data(withJSONObject: object)
        try data.write(to: url, options: .atomic)
        let reloaded = WorkflowStore(storageDirectory: root)
        XCTAssertNil(reloaded.snapshot.selectedWorkflowID)
        XCTAssertEqual(reloaded.snapshot.workflows.count, 2)
        let ambiguous = AgentCanvasTools(store: reloaded, workflowID: nil)
        XCTAssertThrowsError(try ambiguous.describe()) { error in
            XCTAssertEqual(error as? AgentCanvasError, .workflowSelectionRequired)
        }
    }

    func testFixedWorkflowRejectsOtherWorkflowID() throws {
        let (_, store, first, _, _) = try makeFixture()
        let second = try XCTUnwrap(store.createWorkflow(name: "第二画布", projectID: UUID()))
        let fixed = AgentCanvasTools(store: store, workflowID: first.id)
        XCTAssertThrowsError(try fixed.proposeChanges([
            "workflow_id": second.id.uuidString,
            "nodes": [["kind": "text_input", "title": "错误画布"]]
        ], toolCallID: "mismatch")) { error in
            guard case .invalidArguments(let message) = error as? AgentCanvasError else {
                return XCTFail("应为画布错配：\(error)")
            }
            XCTAssertTrue(message.contains("不一致"))
        }
        XCTAssertNil(store.snapshot.workflows.first(where: { $0.id == second.id })?.nodes.first { $0.title == "错误画布" })
    }

    func testCommitRejectsExternalModificationAndSuspendedGate() throws {
        let (_, store, workflow, source, _) = try makeFixture()
        let canvas = tools(store, workflow: workflow)
        let proposal = try canvas.proposeChanges([
            "update_nodes": [["id": source.id.uuidString, "title": "提案标题"]]
        ], toolCallID: "stale")

        var external = try XCTUnwrap(store.selectedWorkflow)
        external.name = "外部修改"
        store.upsert(external)
        XCTAssertThrowsError(try canvas.commit(proposal)) { error in
            XCTAssertEqual(error as? AgentCanvasError, .externalModification)
        }
        XCTAssertEqual(store.selectedWorkflow?.name, "外部修改")
        XCTAssertEqual(store.nodeTitleForTesting(source.id), source.title)

        let fresh = try canvas.proposeChanges([
            "update_nodes": [["id": source.id.uuidString, "title": "新提案"]]
        ], toolCallID: "fresh")
        store.writeGate?.suspend()
        XCTAssertThrowsError(try canvas.commit(fresh)) { error in
            guard case .storeUnavailable = error as? AgentCanvasError else {
                return XCTFail("应为写门错误：\(error)")
            }
        }
        XCTAssertEqual(store.nodeTitleForTesting(source.id), source.title)
    }

    func testSaveFailureLeavesGraphAndDiskUnchangedAndCanRetrySameProposal() throws {
        let (root, store, workflow, source, _) = try makeFixture()
        let canvas = tools(store, workflow: workflow)
        let beforeData = try fileData(root)
        let proposal = try canvas.proposeChanges([
            "update_nodes": [["id": source.id.uuidString, "title": "不应保存"]]
        ], toolCallID: "io-failure", planStepID: "io-step")

        store.saveFailure = WorkspaceStoreError.persistence("模拟磁盘失败")
        XCTAssertThrowsError(try canvas.commit(proposal)) { error in
            guard case .storeUnavailable = error as? AgentCanvasError else {
                return XCTFail("应为保存错误：\(error)")
            }
        }
        XCTAssertEqual(store.nodeTitleForTesting(source.id), source.title)
        XCTAssertEqual(try fileData(root), beforeData)

        store.saveFailure = nil
        XCTAssertNoThrow(try canvas.commit(proposal))
        XCTAssertEqual(store.nodeTitleForTesting(source.id), "不应保存")
    }

    func testSamePlanStepCannotCommitDifferentChanges() throws {
        let (_, store, workflow, source, agent) = try makeFixture()
        let canvas = tools(store, workflow: workflow)
        let first = try canvas.proposeChanges([
            "update_nodes": [["id": source.id.uuidString, "title": "第一步"]]
        ], toolCallID: "call-a", planStepID: "plan-1")
        try canvas.commit(first)

        var current = try XCTUnwrap(store.selectedWorkflow)
        current.version += 1
        // 构造基于当前版本的第二份合法提案，绕过过期检查以验证 planStep 冲突优先。
        let second = try canvas.proposeChanges([
            "update_nodes": [["id": agent.id.uuidString, "title": "另一修改"]]
        ], toolCallID: "call-b", planStepID: "plan-1")
        _ = current
        XCTAssertThrowsError(try canvas.commit(second)) { error in
            guard case .planStepConflict = error as? AgentCanvasError else {
                return XCTFail("应为 planStep 冲突：\(error)")
            }
        }
    }

    func testCommitLedgerSurvivesRestartAndRejectsDifferentOperationForSameStep() throws {
        let (root, store, workflow, source, agent) = try makeFixture()
        let firstCanvas = AgentCanvasTools(store: store, workflowID: workflow.id)
        let first = try firstCanvas.proposeChanges([
            "update_nodes": [["id": source.id.uuidString, "title": "持久步骤标题"]]
        ], toolCallID: "persist-a", planStepID: "persisted-step")
        try firstCanvas.commit(first)
        let ordinary = try firstCanvas.proposeChanges([
            "update_nodes": [["id": agent.id.uuidString, "title": "普通提案也持久化"]]
        ], toolCallID: "persist-ordinary")
        try firstCanvas.commit(ordinary)

        let committedWorkflows = try fileData(root)
        let ledgerURL = root.appendingPathComponent(".labcrew/canvas-commit-ledger.json")
        let committedLedger = try Data(contentsOf: ledgerURL)
        let attributes = try FileManager.default.attributesOfItem(atPath: ledgerURL.path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)

        let reopenedStore = WorkflowStore(storageDirectory: root)
        let reopenedCanvas = AgentCanvasTools(store: reopenedStore, workflowID: workflow.id)
        XCTAssertNoThrow(try reopenedCanvas.commit(first))
        XCTAssertNoThrow(try reopenedCanvas.commit(ordinary))
        XCTAssertEqual(try fileData(root), committedWorkflows, "重启后重复 proposal 不得再次写画布")
        XCTAssertEqual(try Data(contentsOf: ledgerURL), committedLedger, "幂等命中不得重写 ledger")

        let agentTitleBeforeConflict = reopenedStore.selectedWorkflow?.node(agent.id)?.title
        let second = try reopenedCanvas.proposeChanges([
            "update_nodes": [["id": agent.id.uuidString, "title": "同一步骤的不同操作"]]
        ], toolCallID: "persist-b", planStepID: "persisted-step")
        XCTAssertThrowsError(try reopenedCanvas.commit(second)) { error in
            XCTAssertEqual(error as? AgentCanvasError, .planStepConflict("persisted-step"))
        }
        XCTAssertEqual(reopenedStore.selectedWorkflow?.node(agent.id)?.title, agentTitleBeforeConflict)
        XCTAssertEqual(try fileData(root), committedWorkflows)
    }

    func testCorruptLedgerIsQuarantinedAndCommitFailsClosedUntilReopen() throws {
        let (root, store, workflow, source, _) = try makeFixture()
        let ledgerURL = root.appendingPathComponent(".labcrew/canvas-commit-ledger.json")
        try Data("not-json".utf8).write(to: ledgerURL)
        let ledger = AgentCanvasCommitLedger(store: store)
        let canvas = AgentCanvasTools(store: store, workflowID: workflow.id, ledger: ledger)
        let proposal = try canvas.proposeChanges([
            "update_nodes": [["id": source.id.uuidString, "title": "损坏 ledger 不应写入"]]
        ], toolCallID: "corrupt-ledger", planStepID: "corrupt-step")
        let before = try fileData(root)

        XCTAssertThrowsError(try canvas.commit(proposal)) { error in
            guard case .ledgerUnavailable(let message) = error as? AgentCanvasError else {
                return XCTFail("应为 ledger fail-closed：\(error)")
            }
            XCTAssertTrue(message.contains("隔离"), message)
        }
        XCTAssertEqual(store.selectedWorkflow?.node(source.id)?.title, source.title)
        XCTAssertEqual(try fileData(root), before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ledgerURL.path))
        let quarantines = try FileManager.default.contentsOfDirectory(
            at: ledgerURL.deletingLastPathComponent(), includingPropertiesForKeys: nil
        ).filter { $0.lastPathComponent.hasPrefix("canvas-commit-ledger-corrupt-") }
        XCTAssertEqual(quarantines.count, 1)

        let reopenedLedger = AgentCanvasCommitLedger(store: store)
        let reopenedCanvas = AgentCanvasTools(store: store, workflowID: workflow.id, ledger: reopenedLedger)
        XCTAssertNoThrow(try reopenedCanvas.commit(proposal), "重新打开后应允许基于原快照恢复")
        XCTAssertEqual(store.selectedWorkflow?.node(source.id)?.title, "损坏 ledger 不应写入")
    }

    func testLedgerRejectsInvalidAndCaseDuplicateProposalUUIDWithoutCrashing() throws {
        let cases: [[String: String]] = [
            ["not-a-uuid": "fingerprint"],
            {
                let id = UUID()
                return [id.uuidString: "first", id.uuidString.lowercased(): "second"]
            }()
        ]
        for (index, proposals) in cases.enumerated() {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("aetheris-ledger-invalid-\(index)-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            roots.append(root)
            let store = WorkflowStore(storageDirectory: root)
            _ = store.createWorkflow(name: "损坏 UUID", projectID: UUID())
            let directory = root.appendingPathComponent(".labcrew", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let ledgerURL = directory.appendingPathComponent("canvas-commit-ledger.json")
            let data = try JSONEncoder().encode(AgentCanvasLedgerSnapshot(byProposal: proposals))
            try data.write(to: ledgerURL)

            let ledger = AgentCanvasCommitLedger(store: store)
            XCTAssertThrowsError(try ledger.proposalFingerprint(UUID())) { error in
                guard case .ledgerUnavailable(let message) = error as? AgentCanvasError else {
                    return XCTFail("应为隔离后的 ledgerUnavailable：\(error)")
                }
                XCTAssertTrue(message.contains("隔离"), message)
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: ledgerURL.path))
            let quarantines = try FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil
            ).filter { $0.lastPathComponent.hasPrefix("canvas-commit-ledger-corrupt-") }
            XCTAssertEqual(quarantines.count, 1)
        }
    }

    func testLedgerRejectsSymlinkedMetadataDirectoryOnLoad() throws {
        let (root, store, workflow, _, _) = try makeFixture()
        let external = FileManager.default.temporaryDirectory
            .appendingPathComponent("aetheris-ledger-external-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
        roots.append(external)
        let externalLedger = external.appendingPathComponent("canvas-commit-ledger.json")
        try JSONEncoder().encode(AgentCanvasLedgerSnapshot()).write(to: externalLedger)

        let metadata = root.appendingPathComponent(".labcrew", isDirectory: true)
        if FileManager.default.fileExists(atPath: metadata.path) {
            try FileManager.default.removeItem(at: metadata)
        }
        try FileManager.default.createSymbolicLink(at: metadata, withDestinationURL: external)

        let ledger = AgentCanvasCommitLedger(store: store)
        XCTAssertThrowsError(try ledger.proposalFingerprint(UUID())) { error in
            guard case .ledgerUnavailable(let message) = error as? AgentCanvasError else {
                return XCTFail("应拒绝符号链接 metadata：\(error)")
            }
            XCTAssertTrue(message.contains("符号链接"), message)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: externalLedger.path), "不得移动或修改链接目标")
        XCTAssertNotNil(store.workflowForTesting(id: workflow.id))
    }

    func testLedgerPersistenceFailureRollsBackGraphAndSameProposalCanRetry() throws {
        let (root, store, workflow, source, _) = try makeFixture()
        let ledger = AgentCanvasCommitLedger(store: store)
        let canvas = AgentCanvasTools(store: store, workflowID: workflow.id, ledger: ledger)
        let proposal = try canvas.proposeChanges([
            "update_nodes": [["id": source.id.uuidString, "title": "ledger 失败应回滚"]]
        ], toolCallID: "ledger-write-failure", planStepID: "retry-step")
        let before = try fileData(root)
        ledger.saveFailure = WorkspaceStoreError.persistence("模拟 ledger 磁盘失败")

        XCTAssertThrowsError(try canvas.commit(proposal)) { error in
            guard case .ledgerUnavailable = error as? AgentCanvasError else {
                return XCTFail("应为 ledger 写入失败：\(error)")
            }
        }
        XCTAssertEqual(store.selectedWorkflow?.version, workflow.version)
        XCTAssertEqual(store.selectedWorkflow?.node(source.id)?.title, source.title)
        XCTAssertEqual(try fileData(root), before)

        ledger.saveFailure = nil
        XCTAssertNoThrow(try canvas.commit(proposal))
        XCTAssertEqual(store.selectedWorkflow?.version, workflow.version + 1)
        XCTAssertEqual(store.selectedWorkflow?.node(source.id)?.title, "ledger 失败应回滚")
        let reopened = AgentCanvasCommitLedger(store: store)
        XCTAssertNotNil(try reopened.proposalFingerprint(proposal.id))
    }

    func testStaleProposalRecordAfterFailedLedgerRemovalDoesNotSkipRetry() throws {
        let (_, store, workflow, source, _) = try makeFixture()
        let ledger = AgentCanvasCommitLedger(store: store)
        let canvas = AgentCanvasTools(store: store, workflowID: workflow.id, ledger: ledger)
        let proposal = try canvas.proposeChanges([
            "update_nodes": [["id": source.id.uuidString, "title": "陈旧记录不能阻止重试"]]
        ], toolCallID: "stale-proposal", planStepID: "stale-step")
        try canvas.commit(proposal)

        ledger.saveFailure = WorkspaceStoreError.persistence("模拟删除 ledger 失败")
        XCTAssertThrowsError(try canvas.rollbackCommit(proposal, previous: workflow)) { error in
            guard case .ledgerUnavailable = error as? AgentCanvasError else {
                return XCTFail("应报告 ledger 删除失败：\(error)")
            }
        }
        XCTAssertEqual(store.selectedWorkflow?.version, workflow.version, "即使 ledger 删除失败也必须回滚图")
        XCTAssertEqual(store.selectedWorkflow?.node(source.id)?.title, source.title)

        ledger.saveFailure = nil
        XCTAssertNoThrow(try canvas.commit(proposal), "陈旧 proposal/step 记录不得在旧图上直接返回已提交")
        XCTAssertEqual(store.selectedWorkflow?.node(source.id)?.title, "陈旧记录不能阻止重试")
        XCTAssertEqual(store.selectedWorkflow?.version, workflow.version + 1)
    }

    func testCoupledRollbackRemovesDurableLedgerAndAllowsRecommit() throws {
        let (_, store, workflow, source, _) = try makeFixture()
        let ledger = AgentCanvasCommitLedger(store: store)
        let canvas = AgentCanvasTools(store: store, workflowID: workflow.id, ledger: ledger)
        let proposal = try canvas.proposeChanges([
            "update_nodes": [["id": source.id.uuidString, "title": "映射失败后回滚"]]
        ], toolCallID: "coupled-rollback", planStepID: "mapping-step")
        try canvas.commit(proposal)
        XCTAssertNoThrow(try canvas.rollbackCommit(proposal, previous: workflow))
        XCTAssertNil(try ledger.proposalFingerprint(proposal.id))
        XCTAssertNil(try ledger.planStepFingerprint("\(workflow.id.uuidString)|mapping-step"))

        XCTAssertNoThrow(try canvas.commit(proposal))
        XCTAssertEqual(store.selectedWorkflow?.node(source.id)?.title, "映射失败后回滚")
        let reopened = AgentCanvasCommitLedger(store: store)
        XCTAssertNotNil(try reopened.proposalFingerprint(proposal.id))
    }
}

private extension WorkflowStore {
    func workflowForTesting(id: UUID) -> ResearchWorkflow? {
        snapshot.workflows.first { $0.id == id }
    }

    func nodeTitleForTesting(_ id: UUID) -> String? {
        selectedWorkflow?.node(id)?.title
    }
}

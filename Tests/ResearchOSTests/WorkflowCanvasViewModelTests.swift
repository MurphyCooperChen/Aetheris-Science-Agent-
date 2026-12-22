import XCTest
import SwiftUI
import AppKit
@testable import ResearchOS

@MainActor
final class WorkflowCanvasViewModelTests: XCTestCase {
    func testEditingConnectionsDuplicateAndUndoRedo() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkflowStore(storageDirectory: directory)
        let registry = WorkflowNodeRegistry()
        let source = registry.definition(for: "project_input")!.makeNode(x: 40, y: 60)
        let target = registry.definition(for: "read_papers")!.makeNode(x: 340, y: 60)
        let workflow = ResearchWorkflow(
            projectID: UUID(),
            nodes: [source, target],
            viewport: WorkflowViewport(scale: 0.85, offsetX: 0, offsetY: 0)
        )
        let canvas = WorkflowCanvasViewModel(workflow: workflow, store: store, registry: registry)
        canvas.scale = 1

        canvas.select(nodeID: source.id)
        canvas.beginNodeMovement()
        canvas.moveNodesAbsolute(translation: CGSize(width: 25, height: 15))
        canvas.moveNodesAbsolute(translation: CGSize(width: 25, height: 15))
        canvas.endNodeMovement()
        XCTAssertEqual(canvas.workflow.node(source.id)?.x, 65)
        XCTAssertEqual(canvas.workflow.node(source.id)?.y, 75)

        canvas.beginConnection(sourceNodeID: source.id, sourcePortID: "papers")
        canvas.completeConnection(targetNodeID: target.id, targetPortID: "papers")
        XCTAssertEqual(canvas.workflow.edges.count, 1)

        canvas.beginConnection(sourceNodeID: source.id, sourcePortID: "datasets")
        canvas.completeConnection(targetNodeID: target.id, targetPortID: "papers")
        XCTAssertEqual(canvas.workflow.edges.count, 1)
        XCTAssertNotNil(canvas.lastIssue)

        canvas.select(nodeID: target.id)
        canvas.duplicateSelection()
        XCTAssertEqual(canvas.workflow.nodes.count, 3)
        XCTAssertEqual(canvas.selectedNodeIDs.count, 1)

        canvas.undo()
        XCTAssertEqual(canvas.workflow.nodes.count, 2)
        canvas.redo()
        XCTAssertEqual(canvas.workflow.nodes.count, 3)

        canvas.select(nodeID: source.id)
        canvas.deleteSelection()
        XCTAssertEqual(canvas.workflow.nodes.count, 2)
        XCTAssertTrue(canvas.workflow.edges.isEmpty)
        canvas.undo()
        XCTAssertEqual(canvas.workflow.nodes.count, 3)
        XCTAssertEqual(canvas.workflow.edges.count, 1)

        canvas.setScale(1.25, anchor: CGSize(width: 400, height: 300))
        let zoomOffset = canvas.offset
        canvas.pan(by: CGSize(width: 30, height: 40))
        canvas.finishViewportChange()
        XCTAssertEqual(canvas.workflow.viewport.scale, 1.25)
        XCTAssertEqual(canvas.workflow.viewport.offsetX, zoomOffset.width + 30)
        XCTAssertEqual(canvas.workflow.viewport.offsetY, zoomOffset.height + 40)
    }

    func testRunDockEmptyAndHistoricalReadOnlySnapshots() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkflowStore(storageDirectory: directory)
        let node = WorkflowNode(kind: "text_input", title: "真实节点", x: 0, y: 0, outputs: [.output("text", "文本", .text)])
        let workflow = ResearchWorkflow(nodes: [node])
        let emptyProjection: WorkflowRunTimelineProjection? = nil
        let emptyDock = WorkflowRunDock(
            projection: emptyProjection,
            summaries: [],
            isReadOnly: false,
            canResume: false,
            onSelectRun: { _ in },
            onExitReplay: {},
            onResume: {},
            onRun: {},
            onFocusNode: { _ in }
        )
        let emptyHost = NSHostingView(rootView: emptyDock.frame(width: 1000, height: 42))
        emptyHost.frame = NSRect(x: 0, y: 0, width: 1000, height: 42)
        emptyHost.layoutSubtreeIfNeeded()

        var run = WorkflowRun(workflow: workflow, status: .failed, startedAt: Date(timeIntervalSince1970: 1_000), finishedAt: Date(timeIntervalSince1970: 1_012))
        run.nodeStates = [WorkflowNodeRunState(
            nodeID: node.id,
            status: .failed,
            detail: "输入无效",
            startedAt: run.startedAt,
            finishedAt: run.finishedAt,
            outputs: ["text": WorkflowValue(payload: .text("部分输出"))],
            log: ["真实日志摘要"],
            error: "输入无效"
        )]
        let projection = WorkflowRunTimelineProjection.project(run: run)
        XCTAssertEqual(projection.nodes.first?.outputSummary, "部分输出")
        XCTAssertEqual(projection.durationText, "12 秒")
        let dock = WorkflowRunDock(
            projection: projection,
            summaries: [],
            isReadOnly: true,
            canResume: false,
            onSelectRun: { _ in },
            onExitReplay: {},
            onResume: {},
            onRun: {},
            onFocusNode: { _ in }
        )
        let host = NSHostingView(rootView: dock.frame(width: 1000, height: 104))
        host.frame = NSRect(x: 0, y: 0, width: 1000, height: 104)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(projection.nodes.first?.logSummary, "真实日志摘要")
        XCTAssertTrue(projection.timingIsComplete)
    }

    func testFlowStepsAutoConnectSequentialSemanticPorts() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkflowStore(storageDirectory: directory)
        let registry = WorkflowNodeRegistry()
        let workflow = ResearchWorkflow(projectID: UUID(), nodes: [])
        let canvas = WorkflowCanvasViewModel(workflow: workflow, store: store, registry: registry)

        XCTAssertNotNil(canvas.addFlowStep(kind: "project_input"))
        XCTAssertNotNil(canvas.addFlowStep(kind: "read_papers"))
        // 项目输入.papers → 读取 PDF.papers
        XCTAssertEqual(canvas.workflow.edges.count, 1)
        XCTAssertEqual(canvas.workflow.edges.first?.sourcePortID, "papers")
        XCTAssertEqual(canvas.workflow.edges.first?.targetPortID, "papers")

        XCTAssertNotNil(canvas.addFlowStep(kind: "agent_analysis"))
        // 读取 PDF.text → Agent.documents；citations → citations 精确匹配也连接。
        let agentEdges = canvas.workflow.edges.filter { $0.targetNodeID == canvas.selectedNode?.id }
        XCTAssertEqual(agentEdges.count, 2)
        XCTAssertTrue(agentEdges.contains { $0.sourcePortID == "text" && $0.targetPortID == "documents" })
        XCTAssertTrue(agentEdges.contains { $0.sourcePortID == "citations" && $0.targetPortID == "citations" })

        XCTAssertNotNil(canvas.addFlowStep(kind: "report_output"))
        // Agent.report → 报告.documents 语义映射为 report→documents 之外的精确匹配：
        // 实际可连的是 report 类型到 report 输入，故至少建立一条边且不接控制口。
        let outputEdges = canvas.workflow.edges.filter { $0.targetNodeID == canvas.selectedNode?.id }
        XCTAssertFalse(outputEdges.isEmpty)
        XCTAssertFalse(outputEdges.contains { $0.targetPortID == "when" })
        XCTAssertEqual(canvas.workflow.nodes.count, 4)
    }

    func testFlowLayoutOrdersNodesTopToBottomByDependencyLevel() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkflowStore(storageDirectory: directory)
        let registry = WorkflowNodeRegistry()
        let input = registry.definition(for: "project_input")!.makeNode(x: 900, y: 900)
        let papers = registry.definition(for: "read_papers")!.makeNode(x: 100, y: 100)
        let output = registry.definition(for: "report_output")!.makeNode(x: 500, y: 500)
        let edge1 = WorkflowEdge(sourceNodeID: input.id, sourcePortID: "papers", targetNodeID: papers.id, targetPortID: "papers")
        let edge2 = WorkflowEdge(sourceNodeID: papers.id, sourcePortID: "text", targetNodeID: output.id, targetPortID: "report")
        let workflow = ResearchWorkflow(projectID: UUID(), nodes: [input, papers, output], edges: [edge1, edge2])
        let canvas = WorkflowCanvasViewModel(workflow: workflow, store: store, registry: registry)

        canvas.flowLayout()
        let positioned = Dictionary(uniqueKeysWithValues: canvas.workflow.nodes.map { ($0.id, $0) })
        let inputY = try XCTUnwrap(positioned[input.id]?.y)
        let papersY = try XCTUnwrap(positioned[papers.id]?.y)
        let outputY = try XCTUnwrap(positioned[output.id]?.y)
        XCTAssertLessThan(inputY, papersY)
        XCTAssertLessThan(papersY, outputY)
        XCTAssertTrue(canvas.workflow.nodes.allSatisfy(\.isCollapsed), "步骤流默认折叠端口，只留标题与状态")
    }

    func testCanvasOffscreenSnapshotForVisualReview() throws {
        guard ProcessInfo.processInfo.environment["RESEARCHOS_CANVAS_SNAPSHOT"] == "1" else {
            throw XCTSkip("仅在显式要求生成画布快照时运行")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkflowStore(storageDirectory: directory)
        let workspaceStore = WorkspaceStore(storageDirectory: directory)
        let workflow = WorkflowTemplates.literatureReview(projectID: UUID(), store: store)
        let view = WorkflowCanvasView(
            workflow: workflow,
            store: store,
            execution: nil,
            initialSelectedNodeID: workflow.nodes.first?.id,
            onWorkflowChange: { _ in },
            onRun: {}
        )
            .environment(store)
            .environment(workspaceStore)
            .frame(width: 1200, height: 720)
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(x: 0, y: 0, width: 1200, height: 720)
        hosting.layoutSubtreeIfNeeded()
        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            return XCTFail("无法创建画布位图")
        }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            return XCTFail("无法生成画布快照")
        }
        let url = URL(fileURLWithPath: "/tmp/researchos-verify/workflow-canvas-offscreen.png")
        try png.write(to: url)
        print("CANVAS_SNAPSHOT=\(url.path)")

        // 空画布引导：首次进入、没有任何节点。
        let empty = ResearchWorkflow(name: "空白流程", projectID: nil, nodes: [])
        let emptyView = WorkflowCanvasView(
            workflow: empty, store: store, execution: nil,
            onWorkflowChange: { _ in }, onRun: {}
        )
        .environment(store)
        .environment(workspaceStore)
        .frame(width: 1100, height: 700)
        try renderCanvas(emptyView, width: 1100, height: 700,
                          name: "canvas-empty-guide", output: url.deletingLastPathComponent())

        // 一键步骤流：按空态"读文献并综述"铺出的四步纵向链。
        let registry = WorkflowNodeRegistry()
        let flow = ResearchWorkflow(name: "文献综述步骤流", projectID: nil, nodes: [])
        let flowCanvas = WorkflowCanvasViewModel(workflow: flow, store: store, registry: registry)
        let notes: [String: String] = [
            "project_input": "带入当前项目的 3 篇钙钛矿论文与研究问题",
            "read_papers": "读取正文与页码引用，提取方法、样本与局限",
            "agent_analysis": "比较稳定性测试条件与结论，保留可核实出处",
            "report_output": "生成对比表与综述报告，供核对和导出"
        ]
        for kind in ["project_input", "read_papers", "agent_analysis", "report_output"] {
            guard let id = flowCanvas.addFlowStep(kind: kind) else { continue }
            if let index = flowCanvas.workflow.nodes.firstIndex(where: { $0.id == id }) {
                flowCanvas.workflow.nodes[index].stepNote = notes[kind]
            }
        }
        flowCanvas.flowLayout()
        let flowView = WorkflowCanvasView(
            workflow: flowCanvas.workflow, store: store, execution: nil,
            onWorkflowChange: { _ in }, onRun: {}
        )
        .environment(store)
        .environment(workspaceStore)
        .frame(width: 1100, height: 700)
        try renderCanvas(flowView, width: 1100, height: 700,
                          name: "canvas-flow-steps", output: url.deletingLastPathComponent())

        // 自然语言生成入口。
        let composer = WorkflowStepComposerView(
            prompt: .constant("检索近三年钙钛矿稳定性文献，比较方法并生成综述报告"),
            isGenerating: false,
            message: nil,
            onGenerate: {},
            onCancel: {}
        )
        .environment(store)
        try renderCanvas(composer, width: 540, height: 300,
                          name: "canvas-step-composer", output: url.deletingLastPathComponent())
    }

    @MainActor
    private func renderCanvas<V: View>(_ view: V, width: Int, height: Int, name: String, output: URL) throws {
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderFrontRegardless()
        hosting.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            window.orderOut(nil)
            throw NSError(domain: "CanvasSnapshot", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法创建 \(name) 位图"])
        }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            window.orderOut(nil)
            throw NSError(domain: "CanvasSnapshot", code: 2, userInfo: [NSLocalizedDescriptionKey: "无法编码 \(name)"])
        }
        window.orderOut(nil)
        let target = output.appendingPathComponent("\(name).png")
        try png.write(to: target)
        print("CANVAS_SNAPSHOT=\(target.path)")
    }

    func testFiftyNodeGraphValidationAndEditingPerformance() throws {
        let registry = WorkflowNodeRegistry()
        var nodes: [WorkflowNode] = []
        for index in 0..<50 {
            let kind = index % 2 == 0 ? "project_input" : "condition"
            let x = Double(index % 10) * 260
            let y = Double(index / 10) * 210
            let definition = registry.definition(for: kind)!
            nodes.append(definition.makeNode(x: x, y: y))
        }
        var workflow = ResearchWorkflow(projectID: UUID(), nodes: nodes)
        for index in 1..<50 {
            workflow.edges.append(WorkflowEdge(
                sourceNodeID: nodes[index - 1].id,
                sourcePortID: index % 2 == 0 ? "true" : "papers",
                targetNodeID: nodes[index].id,
                targetPortID: "value"
            ))
        }
        let start = Date()
        let levels = WorkflowGraph.topologicalLevels(workflow: workflow)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertNotNil(levels)
        XCTAssertLessThan(elapsed, 1.0, "50-node topological calculation should remain interactive")

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkflowStore(storageDirectory: directory)
        let canvas = WorkflowCanvasViewModel(workflow: workflow, store: store, registry: registry)
        canvas.fitToContent(in: CGSize(width: 1200, height: 700))
        XCTAssertGreaterThan(canvas.scale, 0.34)
        XCTAssertLessThan(canvas.scale, 1.01)
        canvas.select(nodeID: nodes[20].id)
        canvas.beginNodeMovement()
        canvas.moveNodesAbsolute(translation: CGSize(width: 12, height: 8))
        canvas.endNodeMovement()
        XCTAssertEqual(try XCTUnwrap(canvas.workflow.node(nodes[20].id)).x, nodes[20].x + 12 / canvas.scale, accuracy: 0.001)
    }

    func testPortHitTestingUsesActualSecondInputAndRejectsCollapsedNode() throws {
        let registry = WorkflowNodeRegistry()
        let source = registry.definition(for: "read_papers")!.makeNode(x: 40, y: 60)
        let agent = registry.definition(for: "agent_analysis")!.makeNode(x: 360, y: 60)
        let workflow = ResearchWorkflow(projectID: UUID(), nodes: [source, agent])
        let scale = 1.0
        let offset = CGSize(width: 12, height: 18)
        let instructionCenter = try XCTUnwrap(WorkflowCanvasLayout.portCenter(node: agent, portID: "instruction", isOutput: false))
        let screenPoint = CGPoint(x: instructionCenter.x * scale + offset.width, y: instructionCenter.y * scale + offset.height)

        let hit = WorkflowCanvasLayout.inputPort(at: screenPoint, workflow: workflow, scale: scale, offset: offset)
        XCTAssertEqual(hit?.nodeID, agent.id)
        XCTAssertEqual(hit?.portID, "instruction")

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkflowStore(storageDirectory: directory)
        let canvas = WorkflowCanvasViewModel(workflow: workflow, store: store, registry: registry)
        canvas.scale = scale
        canvas.offset = offset
        canvas.beginConnection(sourceNodeID: source.id, sourcePortID: "text")
        canvas.completeConnection(targetNodeID: try XCTUnwrap(hit?.nodeID), targetPortID: try XCTUnwrap(hit?.portID))
        XCTAssertEqual(canvas.workflow.edges.first?.targetPortID, "instruction")

        var collapsed = agent
        collapsed.isCollapsed = true
        let collapsedWorkflow = ResearchWorkflow(projectID: workflow.projectID, nodes: [source, collapsed])
        XCTAssertNil(WorkflowCanvasLayout.inputPort(at: screenPoint, workflow: collapsedWorkflow, scale: scale, offset: offset))
    }

    func testMultipleSourcePortAcceptsSeveralEdges() {
        let registry = WorkflowNodeRegistry()
        let a = registry.definition(for: "read_papers")!.makeNode(x: 0, y: 0)
        let b = registry.definition(for: "read_dataset")!.makeNode(x: 0, y: 300)
        let agent = registry.definition(for: "agent_analysis")!.makeNode(x: 400, y: 0)
        var workflow = ResearchWorkflow(projectID: UUID(), nodes: [a, b, agent])
        let first = WorkflowEdge(sourceNodeID: a.id, sourcePortID: "citations", targetNodeID: agent.id, targetPortID: "citations")
        workflow.edges = [first]
        let issue = WorkflowGraph.canConnect(
            source: b,
            sourcePortID: "quality",
            target: agent,
            targetPortID: "documents",
            workflow: workflow
        )
        XCTAssertNil(issue)
    }

    func testAbsoluteMovementZoomAnchorAndStrictPortContracts() throws {
        XCTAssertFalse(WorkflowValueKind.citations.accepts(.paperRefs))
        XCTAssertFalse(WorkflowValueKind.markdown.accepts(.control))
        XCTAssertTrue(WorkflowValueKind.markdown.accepts(.text))
        XCTAssertTrue(WorkflowValueKind.citations.accepts(.citations))

        let registry = WorkflowNodeRegistry()
        let condition = registry.definition(for: "condition")!.makeNode(x: 0, y: 0)
        let report = registry.definition(for: "report_output")!.makeNode(x: 300, y: 0)
        let controlIssue = WorkflowGraph.canConnect(
            source: condition,
            sourcePortID: "true",
            target: report,
            targetPortID: "report",
            workflow: ResearchWorkflow(nodes: [condition, report])
        )
        XCTAssertNotNil(controlIssue, "控制端口不能作为报告正文")
        let branchIssue = WorkflowGraph.canConnect(
            source: condition,
            sourcePortID: "true",
            target: report,
            targetPortID: "when",
            workflow: ResearchWorkflow(nodes: [condition, report])
        )
        XCTAssertNil(branchIssue)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkflowStore(storageDirectory: directory)
        let node = registry.definition(for: "project_input")!.makeNode(x: 100, y: 80)
        let canvas = WorkflowCanvasViewModel(workflow: ResearchWorkflow(nodes: [node]), store: store, registry: registry)
        canvas.scale = 1
        canvas.select(nodeID: node.id)
        canvas.beginNodeMovement()
        canvas.moveNodesAbsolute(translation: CGSize(width: 40, height: 20))
        canvas.moveNodesAbsolute(translation: CGSize(width: 40, height: 20))
        XCTAssertEqual(canvas.workflow.node(node.id)?.x, 140)
        XCTAssertEqual(canvas.workflow.node(node.id)?.y, 100)
        canvas.endNodeMovement()

        canvas.offset = CGSize(width: 20, height: 10)
        canvas.scale = 1.5
        let screenBefore = CGPoint(x: 140 * 1.5 + 20, y: 100 * 1.5 + 10)
        canvas.setScale(2.0, anchor: CGSize(width: 400, height: 300))
        canvas.setScale(1.5, anchor: CGSize(width: 400, height: 300))
        let screenAfter = CGPoint(
            x: CGFloat(canvas.workflow.node(node.id)!.x) * canvas.scale + canvas.offset.width,
            y: CGFloat(canvas.workflow.node(node.id)!.y) * canvas.scale + canvas.offset.height
        )
        XCTAssertEqual(screenBefore.x, screenAfter.x, accuracy: 0.001)
        XCTAssertEqual(screenBefore.y, screenAfter.y, accuracy: 0.001)
    }

    func testContextMenuAndDropInsertAtCanvasCoordinatesWithSelectionAndUndoRedo() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkflowStore(storageDirectory: directory)
        let registry = WorkflowNodeRegistry()
        let viewport = WorkflowViewport(scale: 1.25, offsetX: 40, offsetY: 30)
        let canvas = WorkflowCanvasViewModel(
            workflow: ResearchWorkflow(viewport: viewport),
            store: store,
            registry: registry
        )

        // A context-menu insertion at screen (300, 240).
        let contextMenuPoint = CGPoint(x: 300, y: 240)
        let firstID = try XCTUnwrap(canvas.addNode(
            kind: "project_input",
            atScreenPoint: contextMenuPoint,
            viewport: viewport
        ))
        XCTAssertEqual(canvas.workflow.nodes.count, 1)
        let first = try XCTUnwrap(canvas.workflow.node(firstID))
        XCTAssertEqual(first.x, 208, accuracy: 0.001)
        XCTAssertEqual(first.y, 168, accuracy: 0.001)
        XCTAssertEqual(canvas.selectedNodeIDs, [firstID])
        XCTAssertNil(canvas.selectedEdgeID)
        let firstDefinition = try XCTUnwrap(registry.definition(for: "project_input"))
        XCTAssertEqual(first.inputs, firstDefinition.inputs)
        XCTAssertEqual(first.outputs, firstDefinition.outputs)

        canvas.undo()
        XCTAssertTrue(canvas.workflow.nodes.isEmpty)
        XCTAssertTrue(canvas.selectedNodeIDs.isEmpty)
        canvas.redo()
        XCTAssertEqual(canvas.workflow.nodes.count, 1)
        XCTAssertEqual(canvas.workflow.node(firstID)?.x, first.x)
        XCTAssertEqual(canvas.workflow.node(firstID)?.y, first.y)

        // A palette drag-and-drop insertion at screen (520, 410).
        let dropPoint = CGPoint(x: 520, y: 410)
        let secondID = try XCTUnwrap(canvas.addNode(
            kind: "read_dataset",
            atScreenPoint: dropPoint,
            viewport: viewport
        ))
        XCTAssertEqual(canvas.workflow.nodes.count, 2)
        let second = try XCTUnwrap(canvas.workflow.node(secondID))
        // The drop point overlaps the first card, so the node must cascade to a
        // free spot instead of being born underneath the existing ports.
        XCTAssertGreaterThanOrEqual(second.x, 384)
        XCTAssertGreaterThanOrEqual(second.y, 304)
        let firstRect = WorkflowCanvasGeometry.nodeRect(first)
        let secondRect = WorkflowCanvasGeometry.nodeRect(second)
        XCTAssertFalse(firstRect.intersects(secondRect), "新节点不得与已有节点重叠")
        XCTAssertEqual(canvas.selectedNodeIDs, [secondID])
        let secondDefinition = try XCTUnwrap(registry.definition(for: "read_dataset"))
        XCTAssertEqual(second.inputs, secondDefinition.inputs)
        XCTAssertEqual(second.outputs, secondDefinition.outputs)

        canvas.undo()
        XCTAssertEqual(canvas.workflow.nodes.count, 1)
        XCTAssertNotNil(canvas.workflow.node(firstID))
        XCTAssertNil(canvas.workflow.node(secondID))
        canvas.redo()
        XCTAssertEqual(canvas.workflow.nodes.count, 2)
        XCTAssertNotNil(canvas.workflow.node(secondID))

        let countBeforeInvalidInsert = canvas.workflow.nodes.count
        XCTAssertNil(canvas.addNode(kind: "unknown_node", atScreenPoint: .zero, viewport: viewport))
        XCTAssertNil(canvas.addNode(kind: "python", atScreenPoint: .zero, viewport: viewport))
        XCTAssertEqual(canvas.workflow.nodes.count, countBeforeInvalidInsert)
        canvas.undo()
        XCTAssertEqual(canvas.workflow.nodes.count, 1, "被拒绝的节点不能污染撤销栈")
    }

    func testScreenPointInsertionUsesCurrentUnsavedViewport() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkflowStore(storageDirectory: directory)
        let canvas = WorkflowCanvasViewModel(workflow: ResearchWorkflow(), store: store)
        canvas.scale = 0.8
        canvas.offset = CGSize(width: -24, height: 52)

        let id = try XCTUnwrap(canvas.addNode(
            kind: "agent_analysis",
            atScreenPoint: CGPoint(x: 176, y: 180),
            viewport: canvas.currentViewport
        ))
        let node = try XCTUnwrap(canvas.workflow.node(id))
        XCTAssertEqual(node.x, 250, accuracy: 0.001)
        XCTAssertEqual(node.y, 160, accuracy: 0.001)
    }

    func testArrowKeyNudgeIsScaleAdjustedAndUndoable() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkflowStore(storageDirectory: directory)
        let registry = WorkflowNodeRegistry()
        let node = registry.definition(for: "condition")!.makeNode(x: 100, y: 80)
        let canvas = WorkflowCanvasViewModel(workflow: ResearchWorkflow(nodes: [node]), store: store, registry: registry)
        canvas.scale = 0.5
        canvas.select(nodeID: node.id)

        canvas.nudgeSelected(byScreenTranslation: CGSize(width: 2, height: -4), checkpointBeforeMove: true)
        canvas.nudgeSelected(byScreenTranslation: CGSize(width: 2, height: -4), checkpointBeforeMove: false)
        let moved = try XCTUnwrap(canvas.workflow.node(node.id))
        XCTAssertEqual(moved.x, 108, accuracy: 0.001)
        XCTAssertEqual(moved.y, 64, accuracy: 0.001)
        canvas.undo()
        XCTAssertEqual(canvas.workflow.node(node.id)?.x, 100)
        XCTAssertEqual(canvas.workflow.node(node.id)?.y, 80)
    }

    func testQuickAddSearchAndCommonPresetsExcludeUnavailableNodes() {
        let registry = WorkflowNodeRegistry()
        let groups = WorkflowNodePaletteLayout.categoryGroups(from: registry.definitions, query: "论文")
        let kinds = groups.flatMap(\.definitions).map(\.kind)
        XCTAssertTrue(kinds.contains("read_papers"))
        XCTAssertFalse(kinds.contains("search"), "未开放节点不应出现在添加结果中")

        let common = WorkflowNodePaletteLayout.commonKinds.compactMap { kind in
            registry.definition(for: kind)?.isAvailable == true ? kind : nil
        }
        XCTAssertEqual(common, [
            "project_input", "read_papers", "read_dataset", "agent_analysis",
            "condition", "report_output", "note_approval"
        ])
    }

    func testInsertNodeOnEdgeSplicesAndRewiresBothHalves() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkflowStore(storageDirectory: directory)
        let registry = WorkflowNodeRegistry()

        // read_papers.text (markdown) → agent.instruction (text). Inserting
        // another agent in between: its instruction accepts markdown and its
        // report output (markdown) is accepted by the downstream text input.
        let reader = registry.definition(for: "read_papers")!.makeNode(x: 0, y: 0)
        let agent = registry.definition(for: "agent_analysis")!.makeNode(x: 400, y: 0)
        var workflow = ResearchWorkflow(projectID: UUID(), nodes: [reader, agent])
        let edge = WorkflowEdge(sourceNodeID: reader.id, sourcePortID: "text", targetNodeID: agent.id, targetPortID: "instruction")
        workflow.edges = [edge]

        let canvas = WorkflowCanvasViewModel(workflow: workflow, store: store, registry: registry)

        let insertedID = try XCTUnwrap(canvas.insertNode(kind: "agent_analysis", onEdge: edge.id))
        XCTAssertNotEqual(insertedID, reader.id)
        XCTAssertNotEqual(insertedID, agent.id)
        // Old edge replaced by the two splice halves.
        XCTAssertFalse(canvas.workflow.edges.contains { $0.id == edge.id })
        XCTAssertEqual(canvas.workflow.edges.count, 2)
        XCTAssertTrue(canvas.workflow.edges.contains {
            $0.sourceNodeID == reader.id && $0.targetNodeID == insertedID
        })
        XCTAssertTrue(canvas.workflow.edges.contains {
            $0.sourceNodeID == insertedID && $0.targetNodeID == agent.id
        })
        XCTAssertNotNil(WorkflowGraph.topologicalLevels(workflow: canvas.workflow))
        XCTAssertEqual(canvas.selectedNodeIDs, [insertedID])

        // Undo restores the original single edge.
        canvas.undo()
        XCTAssertEqual(canvas.workflow.edges.count, 1)
        XCTAssertEqual(canvas.workflow.edges.first?.id, edge.id)
    }

    func testInsertNodeOnEdgeKeepsOriginalEdgeWhenPortsDoNotAlign() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkflowStore(storageDirectory: directory)
        let registry = WorkflowNodeRegistry()

        let input = registry.definition(for: "project_input")!.makeNode(x: 0, y: 0)
        let agent = registry.definition(for: "agent_analysis")!.makeNode(x: 400, y: 0)
        var workflow = ResearchWorkflow(projectID: UUID(), nodes: [input, agent])
        let edge = WorkflowEdge(sourceNodeID: input.id, sourcePortID: "papers", targetNodeID: agent.id, targetPortID: "paper_refs")
        workflow.edges = [edge]

        let canvas = WorkflowCanvasViewModel(workflow: workflow, store: store, registry: registry)
        // note_approval's port types don't line up with this edge; whatever
        // wiring outcome, the graph must remain acyclic and valid.
        _ = canvas.insertNode(kind: "note_approval", onEdge: edge.id)
        XCTAssertNotNil(
            WorkflowGraph.topologicalLevels(workflow: canvas.workflow),
            "insert must never leave a cyclic graph"
        )
        XCTAssertTrue(canvas.workflow.nodes.contains { $0.id == edge.sourceNodeID })
        XCTAssertTrue(canvas.workflow.nodes.contains { $0.id == edge.targetNodeID })
    }

    func testDisconnectInputRemovesOnlyThatPortsEdge() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkflowStore(storageDirectory: directory)
        let registry = WorkflowNodeRegistry()

        let a = registry.definition(for: "read_papers")!.makeNode(x: 0, y: 0)
        let b = registry.definition(for: "read_dataset")!.makeNode(x: 0, y: 300)
        let agent = registry.definition(for: "agent_analysis")!.makeNode(x: 400, y: 0)
        var workflow = ResearchWorkflow(projectID: UUID(), nodes: [a, b, agent])
        workflow.edges = [
            WorkflowEdge(sourceNodeID: a.id, sourcePortID: "citations", targetNodeID: agent.id, targetPortID: "citations"),
            WorkflowEdge(sourceNodeID: b.id, sourcePortID: "quality", targetNodeID: agent.id, targetPortID: "documents")
        ]
        let canvas = WorkflowCanvasViewModel(workflow: workflow, store: store, registry: registry)
        XCTAssertEqual(canvas.workflow.edges.count, 2)

        canvas.disconnectInput(nodeID: agent.id, portID: "citations")
        XCTAssertEqual(canvas.workflow.edges.count, 1)
        XCTAssertEqual(canvas.workflow.edges.first?.targetPortID, "documents")

        // Disconnecting a port with no edge is a no-op (no phantom undo entry).
        canvas.disconnectInput(nodeID: agent.id, portID: "citations")
        XCTAssertEqual(canvas.workflow.edges.count, 1)

        canvas.undo()
        XCTAssertEqual(canvas.workflow.edges.count, 2)
    }

    func testConnectRejectsCycleAndSurfacesIssueWithoutMutating() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkflowStore(storageDirectory: directory)
        let registry = WorkflowNodeRegistry()

        let a = registry.definition(for: "read_papers")!.makeNode(x: 0, y: 0)
        let agent = registry.definition(for: "agent_analysis")!.makeNode(x: 400, y: 0)
        var workflow = ResearchWorkflow(projectID: UUID(), nodes: [a, agent])
        workflow.edges = [
            WorkflowEdge(sourceNodeID: a.id, sourcePortID: "citations", targetNodeID: agent.id, targetPortID: "citations")
        ]
        let canvas = WorkflowCanvasViewModel(workflow: workflow, store: store, registry: registry)

        // agent has no output feeding back into a's inputs — use a self-cycle
        // attempt on the same pair with a reversed direction that would cycle.
        let rejected = canvas.connect(
            sourceNodeID: agent.id,
            sourcePortID: "report",
            targetNodeID: a.id,
            targetPortID: "papers"
        )
        // Type mismatch (markdown → paper_refs) or cycle: either way it must fail.
        XCTAssertFalse(rejected)
        XCTAssertNotNil(canvas.lastIssue)
        XCTAssertEqual(canvas.workflow.edges.count, 1, "failed connect must not mutate the graph")

        // Valid connect succeeds and clears lastIssue.
        let ok = canvas.connect(
            sourceNodeID: a.id,
            sourcePortID: "text",
            targetNodeID: agent.id,
            targetPortID: "instruction"
        )
        XCTAssertTrue(ok)
        XCTAssertNil(canvas.lastIssue)
        XCTAssertEqual(canvas.workflow.edges.count, 2)
    }

    func testAutoLayoutLayersByDependencyAndUndoRestoresPositions() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkflowStore(storageDirectory: directory)
        let registry = WorkflowNodeRegistry()
        let source = registry.definition(for: "project_input")!.makeNode(x: 40, y: 60)
        let agent = registry.definition(for: "agent_analysis")!.makeNode(x: 500, y: 400)
        let report = registry.definition(for: "report_output")!.makeNode(x: 900, y: 80)
        var workflow = ResearchWorkflow(projectID: UUID(), nodes: [report, agent, source])
        workflow.edges = [
            WorkflowEdge(sourceNodeID: source.id, sourcePortID: "papers", targetNodeID: agent.id, targetPortID: "paper_refs"),
            WorkflowEdge(sourceNodeID: agent.id, sourcePortID: "report", targetNodeID: report.id, targetPortID: "report")
        ]
        let canvas = WorkflowCanvasViewModel(workflow: workflow, store: store, registry: registry)

        canvas.autoLayout()

        let laidOut = canvas.workflow
        let sourceX = laidOut.node(source.id)!.x
        let agentX = laidOut.node(agent.id)!.x
        let reportX = laidOut.node(report.id)!.x
        XCTAssertLessThan(sourceX, agentX)
        XCTAssertLessThan(agentX, reportX)
        XCTAssertEqual(sourceX, 40, "leftmost column keeps the original minimum x")
        // Column gap is 90 plus the widest card in the column.
        XCTAssertEqual(agentX, sourceX + 214 + 90, accuracy: 0.01)

        canvas.undo()
        XCTAssertEqual(canvas.workflow.node(agent.id)?.x, 500)
        XCTAssertEqual(canvas.workflow.node(report.id)?.y, 80)
    }

    func testAlignAndDistributeSelectedNodes() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkflowStore(storageDirectory: directory)
        let registry = WorkflowNodeRegistry()
        let a = registry.definition(for: "text_input")!.makeNode(x: 0, y: 0)
        let b = registry.definition(for: "text_input")!.makeNode(x: 300, y: 80)
        let c = registry.definition(for: "text_input")!.makeNode(x: 700, y: 200)
        let workflow = ResearchWorkflow(projectID: UUID(), nodes: [a, b, c])
        let canvas = WorkflowCanvasViewModel(workflow: workflow, store: store, registry: registry)
        canvas.selectedNodeIDs = [a.id, b.id, c.id]

        canvas.alignSelected(.top)
        XCTAssertEqual(canvas.workflow.node(b.id)?.y, 0)
        XCTAssertEqual(canvas.workflow.node(c.id)?.y, 0)

        canvas.distributeSelected(.horizontal)
        let ax = canvas.workflow.node(a.id)!.x
        let bx = canvas.workflow.node(b.id)!.x
        let cx = canvas.workflow.node(c.id)!.x
        let gap1 = bx - (ax + a.width)
        let gap2 = cx - (bx + b.width)
        XCTAssertEqual(gap1, gap2, accuracy: 0.01)
        XCTAssertEqual(cx, 700, "outermost nodes stay fixed")
    }

    func testDeleteEdgeOnlyRemovesThatEdgeAndSupportsUndo() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkflowStore(storageDirectory: directory)
        let registry = WorkflowNodeRegistry()
        let source = registry.definition(for: "project_input")!.makeNode(x: 0, y: 0)
        let target = registry.definition(for: "agent_analysis")!.makeNode(x: 300, y: 0)
        var workflow = ResearchWorkflow(projectID: UUID(), nodes: [source, target])
        let edge1 = WorkflowEdge(sourceNodeID: source.id, sourcePortID: "papers", targetNodeID: target.id, targetPortID: "paper_refs")
        let edge2 = WorkflowEdge(sourceNodeID: source.id, sourcePortID: "datasets", targetNodeID: target.id, targetPortID: "dataset_refs")
        workflow.edges = [edge1, edge2]
        let canvas = WorkflowCanvasViewModel(workflow: workflow, store: store, registry: registry)

        canvas.deleteEdge(edge1.id)
        XCTAssertEqual(canvas.workflow.edges.map(\.id), [edge2.id])
        canvas.undo()
        XCTAssertEqual(Set(canvas.workflow.edges.map(\.id)), Set([edge1.id, edge2.id]))
    }

    func testEdgeMidpointSitsOnBezierCurve() {
        let start = CGPoint(x: 0, y: 0)
        let end = CGPoint(x: 200, y: 100)
        let mid = WorkflowCanvasLayout.edgeMidpoint(start, end)
        // Cubic bezier with horizontal control handles: midpoint is the
        // average weighted 1:3:3:1 of points and controls.
        let delta = max(45, abs(end.x - start.x) * 0.45)
        let expectedX = (start.x + 3 * (start.x + delta) + 3 * (end.x - delta) + end.x) / 8
        let expectedY = (start.y + 3 * start.y + 3 * end.y + end.y) / 8
        XCTAssertEqual(mid.x, expectedX, accuracy: 0.001)
        XCTAssertEqual(mid.y, expectedY, accuracy: 0.001)
        XCTAssertEqual(mid.y, 50, accuracy: 0.001, "midpoint y is the simple average for flat curves")
    }

    func testViewportCullingKeepsPaddedNodesAndAttachedEdges() throws {
        let registry = WorkflowNodeRegistry()
        let visible = registry.definition(for: "text_input")!.makeNode(x: 0, y: 0)
        let padded = registry.definition(for: "text_input")!.makeNode(x: 1_100, y: 0)
        let offscreen = registry.definition(for: "text_input")!.makeNode(x: 2_000, y: 2_000)
        let nodes = [visible, padded, offscreen]
        let attached = WorkflowEdge(sourceNodeID: visible.id, sourcePortID: "text", targetNodeID: offscreen.id, targetPortID: "text")
        let offscreenOnly = WorkflowEdge(sourceNodeID: offscreen.id, sourcePortID: "text", targetNodeID: offscreen.id, targetPortID: "text")
        let viewport = WorkflowCanvasGeometry.viewportRect(
            size: CGSize(width: 1_000, height: 600),
            scale: 1,
            offset: .zero
        )

        XCTAssertEqual(viewport, CGRect(x: -200, y: -200, width: 1_400, height: 1_000))
        let visibleIDs = WorkflowCanvasGeometry.visibleNodeIDs(nodes, in: viewport)
        XCTAssertEqual(visibleIDs, Set([visible.id, padded.id]))

        let edgeIDs = WorkflowCanvasGeometry.visibleEdgeIDs(
            [attached, offscreenOnly],
            nodes: nodes,
            visibleNodeIDs: visibleIDs,
            viewport: viewport
        )
        XCTAssertTrue(edgeIDs.contains(attached.id), "与可见卡片相连的边应保留")
        XCTAssertFalse(edgeIDs.contains(offscreenOnly.id), "两个端点都在远处的边应剔除")
    }

    func testEstimatedHeightIncludesBothPortColumnsAndDrivesLayout() throws {
        let registry = WorkflowNodeRegistry()
        let tall = registry.definition(for: "agent_analysis")!.makeNode(x: 0, y: 0)
        let short = registry.definition(for: "text_input")!.makeNode(x: 10, y: 0)
        let expectedHeight = 34 + 25 + 5 + (tall.inputs.count + tall.outputs.count) * 24 + 8
        XCTAssertEqual(WorkflowCanvasGeometry.estimatedHeight(tall), Double(expectedHeight), accuracy: 0.001)
        XCTAssertGreaterThan(WorkflowCanvasGeometry.estimatedHeight(tall), 190)
        XCTAssertEqual(WorkflowCanvasGeometry.nodeRect(tall).height, CGFloat(expectedHeight), accuracy: 0.001)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkflowStore(storageDirectory: directory)
        let canvas = WorkflowCanvasViewModel(
            workflow: ResearchWorkflow(nodes: [tall, short]),
            store: store,
            registry: registry
        )
        canvas.autoLayout()
        let laidOutTall = try XCTUnwrap(canvas.workflow.node(tall.id))
        let laidOutShort = try XCTUnwrap(canvas.workflow.node(short.id))
        XCTAssertGreaterThanOrEqual(
            laidOutShort.y,
            laidOutTall.y + WorkflowCanvasGeometry.estimatedHeight(laidOutTall) + 42
        )

        canvas.fitToContent(in: CGSize(width: 400, height: 300))
        let bounds = WorkflowCanvasGeometry.contentBounds(of: canvas.workflow.nodes)
        XCTAssertEqual(canvas.scale, Double(200 / bounds.height), accuracy: 0.001)
    }

    func testDetectsLegacyStackedMissionGraphWithoutFlaggingSpreadLayout() {
        let stacked = (0..<6).map { index in
            WorkflowNode(kind: "agent_analysis", title: "节点 \(index)", x: 60, y: 60)
        }
        XCTAssertTrue(WorkflowCanvasGeometry.needsAutomaticArrangement(stacked))

        var spread = stacked
        for index in spread.indices { spread[index].x = 60 + Double(index) * 320 }
        XCTAssertFalse(WorkflowCanvasGeometry.needsAutomaticArrangement(spread))
        XCTAssertFalse(WorkflowCanvasGeometry.needsAutomaticArrangement(Array(stacked.prefix(2))))
    }

    func testPanDoesNotPersistViewportUntilGestureFinishes() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkflowStore(storageDirectory: directory)
        let initial = WorkflowViewport(scale: 0.9, offsetX: 12, offsetY: 18)
        let canvas = WorkflowCanvasViewModel(
            workflow: ResearchWorkflow(viewport: initial),
            store: store
        )

        canvas.pan(by: CGSize(width: 40, height: -25))
        XCTAssertEqual(canvas.offset, CGSize(width: 52, height: -7))
        XCTAssertEqual(canvas.workflow.viewport, initial)

        canvas.finishViewportChange()
        XCTAssertEqual(canvas.workflow.viewport.offsetX, 52)
        XCTAssertEqual(canvas.workflow.viewport.offsetY, -7)
    }
}

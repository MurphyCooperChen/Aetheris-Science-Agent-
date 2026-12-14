import XCTest
@testable import ResearchOS

@MainActor
final class AgentContextPacketTests: XCTestCase {
    func testOnlyExplicitResourcesAreMarkedSelected() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(storageDirectory: directory)
        let project = try XCTUnwrap(store.projects.first)
        let selected = Paper(
            title: "已选论文", authors: "作者", year: "2026", venue: "Test",
            doi: "", tags: [], status: .unread, notes: "", fileName: "a.pdf", projectID: project.id
        )
        let unselected = Paper(
            title: "未选论文", authors: "作者", year: "2026", venue: "Test",
            doi: "", tags: [], status: .unread, notes: "", fileName: "b.pdf", projectID: project.id
        )
        store.papers = [selected, unselected]

        let packet = AgentContextBuilder.make(
            context: AgentContext(projectID: project.id, paperIDs: [selected.id]),
            prompt: "比较方法",
            store: store,
            conversationID: UUID()
        )
        let resources = try XCTUnwrap(packet.block("resources.papers"))
        XCTAssertEqual(resources.access, .selected)
        XCTAssertTrue(resources.content.contains(selected.title))
        XCTAssertFalse(resources.content.contains(unselected.title))
        XCTAssertEqual(packet.block("user.request")?.content, "比较方法")
        XCTAssertTrue(packet.systemPrompt.contains("<context-block id=\"system.rules\""))
        XCTAssertTrue(packet.userMessage.contains("<context-block id=\"user.request\""))
        XCTAssertTrue(packet.reads.isEmpty)
    }

    func testCanvasReferenceIsIsolatedAndTruncated() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(storageDirectory: directory)
        let nodeA = UUID(), nodeB = UUID(), workflow = UUID(), run = UUID()
        let referenceA = CanvasContextReference(
            title: "节点 A 报告",
            content: String(repeating: "A-", count: 3_000),
            source: AgentContextSource(workflowID: workflow, nodeID: nodeA, runID: run, portID: "report"),
            characterLimit: 500
        )
        let packet = AgentContextBuilder.make(
            context: AgentContext(canvasReferences: [referenceA]),
            prompt: "只分析 A",
            store: store
        )
        let block = try XCTUnwrap(packet.block("canvas.reference.1"))
        XCTAssertTrue(block.truncated)
        XCTAssertLessThan(block.content.count, 1_300)
        XCTAssertEqual(block.source?.nodeID, nodeA)
        XCTAssertNotEqual(block.source?.nodeID, nodeB)
        XCTAssertFalse(block.content.contains("节点 B 的秘密"))
        XCTAssertTrue(packet.truncated)
    }

    func testCanvasReferenceOnlyContainsSelectedPortAndFileLocator() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(storageDirectory: directory)
        let nodeA = UUID(), nodeB = UUID(), run = UUID(), workflow = UUID()
        let file = WorkflowFileRef(relativePath: "Runs/r1/report.md", fileName: "report.md", byteCount: 42)
        let valueA = WorkflowValue(payload: .fileRefs([file]))
        let referenceA = CanvasReferenceBuilder.make(
            title: "节点 A · file",
            value: valueA,
            source: AgentContextSource(workflowID: workflow, nodeID: nodeA, runID: run, portID: "file")
        )
        let referenceB = CanvasContextReference(
            title: "节点 B · report",
            content: "不应出现的 B 正文",
            source: AgentContextSource(nodeID: nodeB, portID: "report")
        )
        let packet = AgentContextBuilder.make(
            context: AgentContext(canvasReferences: [referenceA]),
            prompt: "只分析 A",
            store: store
        )
        let block = try XCTUnwrap(packet.block("canvas.reference.1"))
        XCTAssertEqual(block.source?.nodeID, nodeA)
        XCTAssertEqual(block.source?.portID, "file")
        XCTAssertTrue(block.content.contains(file.relativePath))
        XCTAssertTrue(block.content.contains("未注入二进制或未读取文件的完整内容"))
        XCTAssertFalse(packet.systemPrompt.contains(referenceB.content))
        XCTAssertEqual(packet.blocks.filter { $0.kind == "canvas-reference" }.count, 1)
    }

    func testSecretsAreRedactedFromTransportAndPersistedPacket() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(storageDirectory: directory)
        let secret = "sk-supersecret123456789"
        let packet = AgentContextBuilder.make(
            context: AgentContext(canvasReferences: [
                CanvasContextReference(
                    title: "含密钥节点",
                    content: "Authorization: Bearer abcdefghijklmnop \(secret)",
                    source: AgentContextSource(nodeID: UUID(), portID: "report")
                )
            ]),
            prompt: "请不要记录 \(secret)",
            store: store
        )
        let encoded = try JSONEncoder().encode(packet)
        let serialized = String(decoding: encoded, as: UTF8.self)
        XCTAssertFalse(serialized.contains(secret))
        XCTAssertFalse(serialized.contains("abcdefghijklmnop"))
        XCTAssertFalse(packet.systemPrompt.contains(secret))
        XCTAssertFalse(packet.userMessage.contains(secret))
        XCTAssertTrue(packet.userMessage.contains("[REDACTED]"))
    }

    func testDeterministicBlockOrderAndActualReadAppend() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(storageDirectory: directory)
        let context = AgentContext(paperIDs: [UUID()], datasetIDs: [UUID()])
        let first = AgentContextBuilder.make(context: context, prompt: "问题", store: store)
        let second = AgentContextBuilder.make(context: context, prompt: "问题", store: store)
        XCTAssertEqual(first.blocks.map(\.id), second.blocks.map(\.id))

        var packet = first
        let paper = UUID()
        packet.reads.append(AgentContextRead(
            toolCallID: "call-1", title: "已读取论文 · 第 2 页", detail: "真实摘录",
            source: AgentContextSource(paperID: paper, locator: "第 2 页")
        ))
        XCTAssertEqual(packet.reads.first?.source?.paperID, paper)
        XCTAssertEqual(packet.reads.first?.source?.locator, "第 2 页")
        XCTAssertFalse(packet.block("resources.papers")?.access == .read)
    }
}

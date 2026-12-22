import XCTest
import PDFKit
@testable import ResearchOS

@MainActor
final class AgentRuntimeTests: XCTestCase {
    func testToolLoopApprovesNoteAndPersistsArtifact() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(store.projects.first?.id)
        let originalNotes = try XCTUnwrap(store.projects.first?.notes)
        let runtime = AgentRuntime(store: store, agentStore: agentStore)
        let conversation = try XCTUnwrap(agentStore.createConversation(projectID: projectID))
        let context = AgentContext(projectID: projectID)

        let client = ScriptedModelClient(turns: [
            ModelTurn(text: "我先读取项目。", toolCalls: [
                ModelWireToolCall(id: "call-1", name: "list_project_resources", argumentsJSON: "{}")
            ]),
            ModelTurn(text: "现在生成草稿。", toolCalls: [
                ModelWireToolCall(
                    id: "call-2",
                    name: "propose_research_note",
                    argumentsJSON: try! String(
                        data: JSONSerialization.data(withJSONObject: [
                            "title": "方法对照",
                            "content": "## 结论\n保留原始笔记。"
                        ]),
                        encoding: .utf8
                    )!
                )
            ]),
            ModelTurn(text: "已按确认结果处理。", toolCalls: [])
        ])

        runtime.send(
            prompt: "整理研究方法",
            conversation: conversation,
            context: context,
            profile: ModelProfile(name: "Test", provider: .openAICompatible),
            client: client
        )

        try await waitUntil { runtime.pendingApproval != nil }
        let approval = try XCTUnwrap(runtime.pendingApproval)
        XCTAssertEqual(approval.noteTitle, "方法对照")
        runtime.resolveApproval(approved: true)
        try await waitUntil { !runtime.isRunning }

        XCTAssertNil(runtime.errorMessage)
        XCTAssertEqual(client.requestCount, 3)
        XCTAssertEqual(agentStore.snapshot.artifacts.count, 1)
        let expectedAppend = "\n\n## 方法对照\n\n## 结论\n保留原始笔记。\n"
        XCTAssertEqual(store.projects.first?.notes, originalNotes + expectedAppend)
        XCTAssertEqual(agentStore.snapshot.artifacts.first?.content, "## 结论\n保留原始笔记。")
        XCTAssertEqual(agentStore.snapshot.audit.first?.action, "agent_turn_completed")

        let reloaded = AgentStore(storageDirectory: directory)
        XCTAssertEqual(reloaded.snapshot.conversations.first?.messages.count, conversation.messages.count + 6)
        XCTAssertEqual(reloaded.snapshot.artifacts.first?.title, "方法对照")
    }

    func testAutomaticApprovalWritesNoteWithoutSuspending() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(store.projects.first?.id)
        let runtime = AgentRuntime(store: store, agentStore: agentStore)
        runtime.approvalMode = "automatic"
        let conversation = try XCTUnwrap(agentStore.createConversation(projectID: projectID))
        let client = ScriptedModelClient(turns: [
            ModelTurn(text: "生成草稿", toolCalls: [
                ModelWireToolCall(
                    id: "auto-note-call", name: "propose_research_note",
                    argumentsJSON: #"{"title":"自动笔记","content":"自动审批内容"}"#
                )
            ]),
            ModelTurn(text: "已保存", toolCalls: []),
        ])
        runtime.send(
            prompt: "整理结论", conversation: conversation,
            context: AgentContext(projectID: projectID),
            profile: ModelProfile(name: "Test", provider: .openAICompatible), client: client
        )
        try await waitUntil { !runtime.isRunning }
        XCTAssertNil(runtime.pendingApproval)
        XCTAssertNil(runtime.errorMessage)
        XCTAssertEqual(agentStore.snapshot.artifacts.count, 1)
        XCTAssertTrue(store.projects.first?.notes.contains("自动审批内容") == true)
    }

    func testRunHistoryTracksModelToolApprovalAndCompletion() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let history = AgentRunHistoryStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(store.projects.first?.id)
        let runtime = AgentRuntime(store: store, agentStore: agentStore, runHistory: history)
        let conversation = try XCTUnwrap(agentStore.createConversation(projectID: projectID))
        let client = ScriptedModelClient(turns: [
            ModelTurn(text: "读取资源", toolCalls: [
                ModelWireToolCall(id: "history-call", name: "list_project_resources", argumentsJSON: "{}")
            ], reasoning: "先盘点资料。"),
            ModelTurn(text: "完成", toolCalls: [])
        ])
        runtime.send(
            prompt: "检查运行轨迹",
            conversation: conversation,
            context: AgentContext(projectID: projectID),
            profile: ModelProfile(name: "Test", provider: .openAICompatible, modelID: "test-model"),
            client: client
        )
        try await waitUntil { !runtime.isRunning }

        let record = try XCTUnwrap(history.runs(for: conversation.id).first)
        XCTAssertEqual(record.status, .succeeded)
        let kinds = record.sortedEvents.map(\.kind)
        XCTAssertTrue(kinds.contains(AgentRunEvent.Kind.runStarted))
        XCTAssertTrue(kinds.contains(AgentRunEvent.Kind.reasoning))
        XCTAssertTrue(kinds.contains(AgentRunEvent.Kind.toolStarted))
        XCTAssertTrue(kinds.contains(AgentRunEvent.Kind.toolCompleted))
        XCTAssertTrue(kinds.contains(AgentRunEvent.Kind.runCompleted))
        XCTAssertEqual(record.events.first { $0.kind == AgentRunEvent.Kind.reasoning }?.detail, "先盘点资料。")
        XCTAssertEqual(record.events.first { $0.kind == AgentRunEvent.Kind.toolCompleted }?.toolCallID, "history-call")
        XCTAssertNotNil(record.events.first { $0.kind == AgentRunEvent.Kind.modelCompleted }?.duration)
    }

    func testRejectedNoteDoesNotWrite() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(store.projects.first?.id)
        let originalNotes = store.projects.first?.notes
        let runtime = AgentRuntime(store: store, agentStore: agentStore)
        let conversation = try XCTUnwrap(agentStore.createConversation(projectID: projectID))

        let client = ScriptedModelClient(turns: [
            ModelTurn(text: "草稿", toolCalls: [
                ModelWireToolCall(
                    id: "write-1",
                    name: "propose_research_note",
                    argumentsJSON: #"{"title":"不应保存","content":"秘密内容"}"#
                )
            ]),
            ModelTurn(text: "用户拒绝，因此未保存。", toolCalls: [])
        ])

        runtime.send(
            prompt: "写笔记",
            conversation: conversation,
            context: AgentContext(projectID: projectID),
            profile: ModelProfile(name: "Test", provider: .anthropic),
            client: client
        )
        try await waitUntil { runtime.pendingApproval != nil }
        runtime.resolveApproval(approved: false)
        try await waitUntil { !runtime.isRunning }

        XCTAssertEqual(store.projects.first?.notes, originalNotes)
        XCTAssertTrue(agentStore.snapshot.artifacts.isEmpty)
        XCTAssertTrue(agentStore.snapshot.audit.contains { $0.action == "write_note_rejected" && $0.approved == false })
    }

    func testFileWriteRequiresApprovalEvenInAutomaticMode() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(storageDirectory: directory)
        store.writeGate = WorkspaceWriteGate()
        let agentStore = AgentStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(store.projects.first?.id)
        let runtime = AgentRuntime(store: store, agentStore: agentStore)
        runtime.approvalMode = "automatic"
        let conversation = try XCTUnwrap(agentStore.createConversation(projectID: projectID))
        let client = ScriptedModelClient(turns: [
            ModelTurn(text: "写文件", toolCalls: [
                ModelWireToolCall(id: "file-call", name: "write_file", argumentsJSON: #"{"path":"outputs/hello.md","content":"hello"}"#)
            ]),
            ModelTurn(text: "已处理", toolCalls: [])
        ])
        runtime.send(
            prompt: "创建文件", conversation: conversation,
            context: AgentContext(projectID: projectID),
            profile: ModelProfile(name: "Test", provider: .openAICompatible), client: client
        )
        try await waitUntil { runtime.pendingApproval != nil }
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("outputs/hello.md").path))
        let approval = try XCTUnwrap(runtime.pendingApproval)
        XCTAssertEqual(approval.kind, .fileWrite)
        XCTAssertTrue(runtime.resolveApproval(
            conversationID: conversation.id, toolCallID: "file-call",
            approvalID: approval.id, approved: true
        ))
        try await waitUntil { !runtime.isRunning }
        XCTAssertEqual(try String(contentsOf: directory.appendingPathComponent("outputs/hello.md"), encoding: .utf8), "hello")
        let saved = try XCTUnwrap(agentStore.snapshot.conversations.first?.messages.flatMap(\.toolCalls).first { $0.id == "file-call" })
        XCTAssertEqual(saved.fileChanges.count, 1)
        XCTAssertEqual(saved.fileChanges.first?.relativePath, "outputs/hello.md")
    }

    func testDangerousPatchCannotApproveWithoutSecondConfirmation() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(storageDirectory: directory)
        store.writeGate = WorkspaceWriteGate()
        let agentStore = AgentStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(store.projects.first?.id)
        let target = directory.appendingPathComponent("note.txt")
        try "old\n".write(to: target, atomically: true, encoding: .utf8)
        let runtime = AgentRuntime(store: store, agentStore: agentStore)
        let conversation = try XCTUnwrap(agentStore.createConversation(projectID: projectID))
        let patch = "@@\n-old\n+new\n"
        let arguments = try String(data: JSONSerialization.data(withJSONObject: ["path": "note.txt", "patch": patch]), encoding: .utf8)!
        let client = ScriptedModelClient(turns: [
            ModelTurn(text: "补丁", toolCalls: [ModelWireToolCall(id: "patch-call", name: "apply_patch", argumentsJSON: arguments)]),
            ModelTurn(text: "完成", toolCalls: [])
        ])
        runtime.send(
            prompt: "修改", conversation: conversation,
            context: AgentContext(projectID: projectID),
            profile: ModelProfile(name: "Test", provider: .openAICompatible), client: client
        )
        try await waitUntil { runtime.pendingApproval != nil }
        let approval = try XCTUnwrap(runtime.pendingApproval)
        XCTAssertTrue(approval.requiresDangerousConfirmation)
        XCTAssertFalse(runtime.resolveApproval(
            conversationID: conversation.id, toolCallID: "patch-call",
            approvalID: approval.id, approved: true, dangerousConfirmed: false
        ))
        XCTAssertNotNil(runtime.pendingApproval, "缺少二次确认时原审批必须保持悬挂")
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "old\n")
        XCTAssertTrue(runtime.resolveApproval(
            conversationID: conversation.id, toolCallID: "patch-call",
            approvalID: approval.id, approved: true, dangerousConfirmed: true
        ))
        try await waitUntil { !runtime.isRunning }
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "new\n")
    }

    func testPermissionDeniedWriteNeverProposesOrWritesAndIsAudited() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(storageDirectory: directory)
        store.writeGate = WorkspaceWriteGate()
        var permissions = store.settings.agentPermissions
        AgentPermissionEngine.updateRule(
            capability: .writeFile, scope: .workspace, path: "", decision: .deny,
            settings: &permissions
        )
        store.settings.agentPermissions = permissions
        let agentStore = AgentStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(store.projects.first?.id)
        let conversation = try XCTUnwrap(agentStore.createConversation(projectID: projectID))
        let runtime = AgentRuntime(store: store, agentStore: agentStore)
        let client = ScriptedModelClient(turns: [
            ModelTurn(text: "写入", toolCalls: [
                ModelWireToolCall(id: "deny-write", name: "write_file", argumentsJSON: #"{"path":"outputs/blocked.md","content":"must-not-write"}"#)
            ]),
            ModelTurn(text: "已停止", toolCalls: [])
        ])

        runtime.send(
            prompt: "写文件", conversation: conversation,
            context: AgentContext(projectID: projectID),
            profile: ModelProfile(name: "Test", provider: .openAICompatible), client: client
        )
        try await waitUntil { !runtime.isRunning }
        XCTAssertNil(runtime.pendingApproval)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("outputs/blocked.md").path))
        let saved = try XCTUnwrap(agentStore.snapshot.conversations.first)
        let toolMessage = saved.messages.last { $0.role == .tool && $0.toolCallID == "deny-write" }
        XCTAssertTrue(toolMessage?.content.contains("权限矩阵禁止") == true)
        let event = try XCTUnwrap(store.settings.agentPermissions.auditEvents.last)
        XCTAssertEqual(event.decision, .deny)
        XCTAssertEqual(event.conversationID, conversation.id)
        XCTAssertEqual(event.toolCallID, "deny-write")
        XCTAssertNil(event.approvalID)
    }

    func testReadAskSuspendsBeforeContentIsReturnedAndRejectionRedactsIt() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(storageDirectory: directory)
        store.writeGate = WorkspaceWriteGate()
        let secret = directory.appendingPathComponent("private.txt")
        try "SECRET-CONTENT".write(to: secret, atomically: true, encoding: .utf8)
        var permissions = store.settings.agentPermissions
        AgentPermissionEngine.updateRule(
            capability: .readFile, scope: .workspace, path: "", decision: .ask,
            settings: &permissions
        )
        store.settings.agentPermissions = permissions
        let agentStore = AgentStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(store.projects.first?.id)
        let conversation = try XCTUnwrap(agentStore.createConversation(projectID: projectID))
        let runtime = AgentRuntime(store: store, agentStore: agentStore)
        let client = ScriptedModelClient(turns: [
            ModelTurn(text: "读取", toolCalls: [
                ModelWireToolCall(id: "read-ask", name: "read_file", argumentsJSON: #"{"path":"private.txt"}"#)
            ]),
            ModelTurn(text: "未读取", toolCalls: [])
        ])

        runtime.send(
            prompt: "读取文件", conversation: conversation,
            context: AgentContext(projectID: projectID),
            profile: ModelProfile(name: "Test", provider: .openAICompatible), client: client
        )
        try await waitUntil { runtime.pendingApproval?.kind == .readFile }
        let approval = try XCTUnwrap(runtime.pendingApproval)
        XCTAssertEqual(approval.action?.kind, .readFile)
        XCTAssertFalse(agentStore.snapshot.conversations.contains { $0.messages.contains { $0.content.contains("SECRET-CONTENT") } })
        XCTAssertTrue(runtime.resolveApproval(
            conversationID: conversation.id, toolCallID: "read-ask",
            approvalID: approval.id, approved: false
        ))
        try await waitUntil { !runtime.isRunning }
        let saved = try XCTUnwrap(agentStore.snapshot.conversations.first)
        XCTAssertFalse(saved.messages.contains { $0.content.contains("SECRET-CONTENT") })
        XCTAssertEqual(store.settings.agentPermissions.auditEvents.last?.approvalID, approval.id)
        XCTAssertEqual(store.settings.agentPermissions.auditEvents.last?.decision, .deny)
    }

    func testPDFReadingRequiresSelectedPaper() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(storageDirectory: directory)
        let tools = ResearchToolRegistry(store: store)
        let paperID = UUID()

        await XCTAssertThrowsErrorAsync {
            _ = try await tools.execute(
                name: "read_paper",
                argumentsJSON: #"{"paper_id":"\#(paperID.uuidString)"}"#,
                context: AgentContext(projectID: nil, paperIDs: [])
            )
        }
    }

    func testPDFExtractionReturnsPageCitation() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let papersDirectory = directory.appendingPathComponent("Papers", isDirectory: true)
        try FileManager.default.createDirectory(at: papersDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = WorkspaceStore(storageDirectory: directory)
        let paperID = UUID()
        let pdfURL = papersDirectory.appendingPathComponent("\(paperID.uuidString)-methods.pdf")
        let printView = NSTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 300))
        printView.string = "Evidence: multimodal alignment improves retrieval."
        let printInfo = NSPrintInfo()
        printInfo.paperSize = NSSize(width: 600, height: 400)
        printInfo.jobDisposition = .save
        printInfo.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = pdfURL
        let operation = NSPrintOperation(view: printView, printInfo: printInfo)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        operation.run()

        store.papers = [Paper(
            id: paperID,
            title: "Methods Paper",
            authors: "Researcher",
            year: "2026",
            venue: "",
            doi: "",
            tags: [],
            status: .reading,
            notes: "",
            fileName: pdfURL.lastPathComponent
        )]
        let tools = ResearchToolRegistry(store: store)
        let result = try await tools.execute(
            name: "read_paper",
            argumentsJSON: #"{"paper_id":"\#(paperID.uuidString)"}"#,
            context: AgentContext(projectID: nil, paperIDs: [paperID])
        )
        XCTAssertTrue(result.content.contains("第 1 页"))
        XCTAssertEqual(result.citations.first?.locator, "第 1 页")
    }

    func testCitationURLRoundTripIncludesPageAndLocator() throws {
        let paperID = UUID()
        let url = try XCTUnwrap(CitationRenderer.citationURL(id: paperID.uuidString, locator: "第 12 页"))
        let target = try XCTUnwrap(CitationRenderer.parse(url))
        XCTAssertEqual(target.paperID, paperID)
        XCTAssertEqual(target.page, 12)
        XCTAssertEqual(target.locator, "第 12 页")
        XCTAssertNil(CitationRenderer.parse(URL(string: "https://example.com/citation")!))
    }

    func testProjectCannotReadAnotherSelectedProject() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(storageDirectory: directory)
        let tools = ResearchToolRegistry(store: store)
        let selectedID = try XCTUnwrap(store.projects.first?.id)
        let otherID = try XCTUnwrap(store.projects.last?.id)
        guard selectedID != otherID else {
            throw XCTSkip("需要两个演示项目")
        }

        await XCTAssertThrowsErrorAsync {
            _ = try await tools.execute(
                name: "read_project_notes",
                argumentsJSON: #"{"project_id":"\#(otherID.uuidString)"}"#,
                context: AgentContext(projectID: selectedID)
            )
        }

        let result = try await tools.execute(
            name: "read_project_notes",
            argumentsJSON: "{}",
            context: AgentContext(projectID: selectedID)
        )
        XCTAssertTrue(result.content.contains(store.projects.first(where: { $0.id == selectedID })?.name ?? ""))
    }

    func testConcurrentConversationsKeepApprovalsAndStreamsIsolated() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(store.projects.first?.id)
        let runtime = AgentRuntime(store: store, agentStore: agentStore)
        let first = try XCTUnwrap(agentStore.createConversation(projectID: projectID))
        let second = try XCTUnwrap(agentStore.createConversation(projectID: projectID))

        let firstClient = ScriptedModelClient(turns: [
            ModelTurn(text: "第一路草稿", toolCalls: [
                ModelWireToolCall(id: "write-first", name: "propose_research_note", argumentsJSON: #"{"title":"第一条","content":"内容一"}"#)
            ]),
            ModelTurn(text: "第一路完成", toolCalls: [])
        ])
        let secondClient = ScriptedModelClient(turns: [
            ModelTurn(text: "第二路草稿", toolCalls: [
                ModelWireToolCall(id: "write-second", name: "propose_research_note", argumentsJSON: #"{"title":"第二条","content":"内容二"}"#)
            ]),
            ModelTurn(text: "第二路完成", toolCalls: [])
        ])

        runtime.send(prompt: "任务一", conversation: first, context: AgentContext(projectID: projectID), profile: ModelProfile(name: "Test", provider: .openAICompatible), client: firstClient)
        runtime.send(prompt: "任务二", conversation: second, context: AgentContext(projectID: projectID), profile: ModelProfile(name: "Test", provider: .openAICompatible), client: secondClient)

        try await waitUntil {
            runtime.state(for: first.id)?.pendingApproval != nil &&
            runtime.state(for: second.id)?.pendingApproval != nil
        }
        let firstRequest = try XCTUnwrap(runtime.state(for: first.id)?.pendingApproval)
        let secondRequest = try XCTUnwrap(runtime.state(for: second.id)?.pendingApproval)
        XCTAssertEqual(firstRequest.noteTitle, "第一条")
        XCTAssertEqual(secondRequest.noteTitle, "第二条")

        XCTAssertFalse(runtime.resolveApproval(conversationID: first.id, toolCallID: secondRequest.toolCallID, approved: true))
        XCTAssertFalse(runtime.resolveApproval(conversationID: second.id, toolCallID: firstRequest.toolCallID, approved: true))
        XCTAssertFalse(runtime.resolveApproval(
            conversationID: first.id,
            toolCallID: firstRequest.toolCallID,
            approvalID: UUID(),
            approved: true
        ))
        XCTAssertNotNil(runtime.state(for: first.id)?.pendingApproval)
        XCTAssertNotNil(runtime.state(for: second.id)?.pendingApproval)

        XCTAssertTrue(runtime.resolveApproval(
            conversationID: first.id,
            toolCallID: firstRequest.toolCallID,
            approved: true
        ))
        XCTAssertTrue(runtime.state(for: first.id)?.isResolvingApproval == true)
        XCTAssertNil(runtime.state(for: first.id)?.pendingApproval)
        XCTAssertEqual(runtime.state(for: first.id)?.resolvingDecision, true)
        XCTAssertFalse(runtime.resolveApproval(
            conversationID: first.id,
            toolCallID: firstRequest.toolCallID,
            approved: false
        ))

        try await waitUntil { !(runtime.state(for: first.id)?.isRunning ?? true) }
        XCTAssertNil(runtime.state(for: first.id)?.activeApproval)
        XCTAssertFalse(runtime.resolveApproval(
            conversationID: first.id,
            toolCallID: firstRequest.toolCallID,
            approved: false
        ))
        XCTAssertNotNil(runtime.state(for: second.id)?.pendingApproval)
        XCTAssertTrue(runtime.state(for: second.id)?.isRunning == true)

        XCTAssertTrue(runtime.resolveApproval(
            conversationID: second.id,
            toolCallID: secondRequest.toolCallID,
            approved: false
        ))
        XCTAssertTrue(runtime.state(for: second.id)?.isResolvingApproval == true)
        XCTAssertFalse(runtime.resolveApproval(
            conversationID: second.id,
            toolCallID: secondRequest.toolCallID,
            approved: true
        ))
        try await waitUntil { !(runtime.state(for: second.id)?.isRunning ?? true) }
        XCTAssertEqual(agentStore.snapshot.artifacts.count, 1)
        XCTAssertTrue(store.projects.first?.notes.contains("第一条") ?? false)
        XCTAssertFalse(store.projects.first?.notes.contains("第二条") ?? true)

        let savedFirst = try XCTUnwrap(agentStore.snapshot.conversations.first { $0.id == first.id })
        let firstCall = savedFirst.messages.flatMap(\.toolCalls).first { $0.id == firstRequest.toolCallID }
        XCTAssertEqual(firstCall?.status, .completed)
        XCTAssertTrue(firstCall?.result?.contains("第一条") == true)
        XCTAssertTrue(savedFirst.messages.contains {
            $0.role == .tool && $0.toolCallID == firstRequest.toolCallID && $0.toolName == "propose_research_note"
        })
        XCTAssertTrue(agentStore.snapshot.audit.contains { event in
            event.action == "write_note_approved" &&
            event.approved == true &&
            event.detail.contains(first.id.uuidString) &&
            event.detail.contains(firstRequest.toolCallID)
        })
        let savedSecond = try XCTUnwrap(agentStore.snapshot.conversations.first { $0.id == second.id })
        let secondCall = savedSecond.messages.flatMap(\.toolCalls).first { $0.id == secondRequest.toolCallID }
        XCTAssertEqual(secondCall?.status, .rejected)
        XCTAssertTrue(agentStore.snapshot.audit.contains { event in
            event.action == "write_note_rejected" &&
            event.approved == false &&
            event.detail.contains(second.id.uuidString) &&
            event.detail.contains(secondRequest.toolCallID)
        })
    }

    func testSequentialApprovalsInSameConversationAreIndependentAndOneShot() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(store.projects.first?.id)
        let originalNotes = try XCTUnwrap(store.projects.first?.notes)
        let runtime = AgentRuntime(store: store, agentStore: agentStore)
        let conversation = try XCTUnwrap(agentStore.createConversation(projectID: projectID))

        let client = ScriptedModelClient(turns: [
            ModelTurn(text: "两份草稿", toolCalls: [
                ModelWireToolCall(id: "sequential-a", name: "propose_research_note", argumentsJSON: #"{"title":"顺序甲","content":"只写甲"}"#),
                ModelWireToolCall(id: "sequential-b", name: "propose_research_note", argumentsJSON: #"{"title":"顺序乙","content":"拒绝乙"}"#)
            ]),
            ModelTurn(text: "已完成", toolCalls: [])
        ])
        runtime.send(
            prompt: "连续生成两份草稿",
            conversation: conversation,
            context: AgentContext(projectID: projectID),
            profile: ModelProfile(name: "Test", provider: .openAICompatible),
            client: client
        )

        try await waitUntil { runtime.state(for: conversation.id)?.pendingApproval?.toolCallID == "sequential-a" }
        XCTAssertTrue(runtime.resolveApproval(conversationID: conversation.id, toolCallID: "sequential-a", approved: true))
        XCTAssertFalse(runtime.resolveApproval(conversationID: conversation.id, toolCallID: "sequential-a", approved: true))

        try await waitUntil { runtime.state(for: conversation.id)?.pendingApproval?.toolCallID == "sequential-b" }
        XCTAssertNil(runtime.state(for: conversation.id)?.resolvingApproval)
        XCTAssertTrue(runtime.resolveApproval(conversationID: conversation.id, toolCallID: "sequential-b", approved: false))
        try await waitUntil { !(runtime.state(for: conversation.id)?.isRunning ?? true) }

        let notes = try XCTUnwrap(store.projects.first?.notes)
        XCTAssertTrue(notes.contains("顺序甲"))
        XCTAssertFalse(notes.contains("顺序乙"))
        XCTAssertTrue(notes.hasPrefix(originalNotes))
        XCTAssertEqual(agentStore.snapshot.artifacts.count, 1)
        let saved = try XCTUnwrap(agentStore.snapshot.conversations.first { $0.id == conversation.id })
        let calls = saved.messages.flatMap(\.toolCalls)
        XCTAssertEqual(calls.first { $0.id == "sequential-a" }?.status, .completed)
        XCTAssertEqual(calls.first { $0.id == "sequential-b" }?.status, .rejected)
        XCTAssertEqual(agentStore.snapshot.audit.filter { $0.action == "write_note_approved" }.count, 1)
        XCTAssertEqual(agentStore.snapshot.audit.filter { $0.action == "write_note_rejected" }.count, 1)
    }

    func testApprovedWriteDoesNotFallBackWhenTargetProjectWasDeleted() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let targetProjectID = try XCTUnwrap(store.projects.first?.id)
        let otherProjectID = store.projects.count > 1
            ? try XCTUnwrap(store.projects.last?.id)
            : store.addProject(name: "其他项目", field: "测试", summary: "不应被写入")
        XCTAssertNotEqual(targetProjectID, otherProjectID)
        let otherNotes = try XCTUnwrap(store.projects.first { $0.id == otherProjectID }?.notes)
        let runtime = AgentRuntime(store: store, agentStore: agentStore)
        let conversation = try XCTUnwrap(agentStore.createConversation(projectID: targetProjectID))
        let client = ScriptedModelClient(turns: [
            ModelTurn(text: "草稿", toolCalls: [
                ModelWireToolCall(id: "deleted-target-write", name: "propose_research_note", argumentsJSON: #"{"title":"目标已删除","content":"不得写到其他项目"}"#)
            ]),
            ModelTurn(text: "写入失败", toolCalls: [])
        ])
        runtime.send(
            prompt: "写笔记",
            conversation: conversation,
            context: AgentContext(projectID: targetProjectID),
            profile: ModelProfile(name: "Test", provider: .openAICompatible),
            client: client
        )
        try await waitUntil { runtime.state(for: conversation.id)?.pendingApproval != nil }

        try store.deleteProject(id: targetProjectID)
        let approval = try XCTUnwrap(runtime.state(for: conversation.id)?.pendingApproval)
        XCTAssertTrue(runtime.resolveApproval(
            conversationID: conversation.id,
            toolCallID: approval.toolCallID,
            approvalID: approval.id,
            approved: true
        ))
        try await waitUntil { !(runtime.state(for: conversation.id)?.isRunning ?? true) }

        XCTAssertEqual(store.projects.first { $0.id == otherProjectID }?.notes, otherNotes)
        XCTAssertTrue(agentStore.snapshot.artifacts.isEmpty)
        let saved = try XCTUnwrap(agentStore.snapshot.conversations.first { $0.id == conversation.id })
        let call = saved.messages.flatMap(\.toolCalls).first { $0.id == approval.toolCallID }
        XCTAssertEqual(call?.status, .failed)
        XCTAssertTrue(call?.result?.contains("没有写入其他项目") == true)
        XCTAssertTrue(agentStore.snapshot.audit.contains { $0.action == "write_note_failed" && $0.approved == true })
    }

    func testCancellationReleasesOnlyTargetApprovalAndPreventsWrite() async throws {
        let fixture = try await makeTwoConversationApprovalFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let runtime = fixture.runtime
        let first = fixture.first.id
        let second = fixture.second.id
        let originalNotes = fixture.originalNotes

        runtime.cancel(conversationID: first)
        XCTAssertNil(runtime.state(for: first)?.pendingApproval)
        XCTAssertNil(runtime.state(for: first)?.resolvingApproval)
        XCTAssertNotNil(runtime.state(for: second)?.pendingApproval)
        XCTAssertFalse(runtime.resolveApproval(conversationID: first, toolCallID: fixture.firstCallID, approved: true))
        try await waitUntil { !(runtime.state(for: first)?.isRunning ?? true) }

        XCTAssertEqual(fixture.store.projects.first?.notes, originalNotes)
        XCTAssertFalse(fixture.store.projects.first?.notes.contains("取消甲") ?? true)

        // Workspace-wide cleanup must release every remaining request.
        let secondState = try XCTUnwrap(runtime.state(for: second))
        runtime.cancelAll()
        XCTAssertTrue(runtime.pendingApprovals.isEmpty)
        XCTAssertNil(secondState.pendingApproval)
        try await waitUntil { !secondState.isRunning }
        XCTAssertNil(runtime.state(for: second))
        XCTAssertTrue(runtime.pendingApprovals.isEmpty)
        XCTAssertEqual(fixture.agentStore.snapshot.artifacts.count, 0)
        XCTAssertEqual(fixture.store.projects.first?.notes, originalNotes)
    }

    func testDiscardConversationReleasesPendingAndRemovesRuntimeState() async throws {
        let fixture = try await makeTwoConversationApprovalFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let runtime = fixture.runtime
        let first = fixture.first.id
        let second = fixture.second.id

        let state = try XCTUnwrap(runtime.state(for: first))
        runtime.discardConversation(first)
        fixture.agentStore.deleteConversation(id: first)

        XCTAssertNil(runtime.state(for: first))
        XCTAssertTrue(runtime.pendingApprovals.allSatisfy { $0.conversationID != first })
        XCTAssertFalse(runtime.resolveApproval(conversationID: first, toolCallID: fixture.firstCallID, approved: true))
        try await waitUntil { !state.isRunning }
        XCTAssertFalse(state.isRunning)
        XCTAssertFalse(fixture.agentStore.snapshot.conversations.contains { $0.id == first })
        XCTAssertEqual(fixture.agentStore.snapshot.artifacts.count, 0)
        XCTAssertEqual(fixture.store.projects.first?.notes, fixture.originalNotes)

        runtime.cancel(conversationID: second)
        try await waitUntil { !(runtime.state(for: second)?.isRunning ?? true) }
    }

    func testConversationApprovalPersistenceFailureDoesNotReportArtifactSuccess() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(store.projects.first?.id)
        let originalNotes = try XCTUnwrap(store.projects.first?.notes)
        let runtime = AgentRuntime(store: store, agentStore: agentStore)
        let conversation = try XCTUnwrap(agentStore.createConversation(projectID: projectID))
        let client = ScriptedModelClient(turns: [
            ModelTurn(text: "等待批准", toolCalls: [
                ModelWireToolCall(id: "conversation-save-failure", name: "propose_research_note", argumentsJSON: #"{"title":"对话保存失败","content":"不得显示成功"}"#)
            ]),
            ModelTurn(text: "不应继续", toolCalls: [])
        ])
        runtime.send(
            prompt: "写笔记",
            conversation: conversation,
            context: AgentContext(projectID: projectID),
            profile: ModelProfile(name: "Test", provider: .openAICompatible),
            client: client
        )
        try await waitUntil { runtime.pendingApproval != nil }
        store.saveFailure = WorkspaceStoreError.persistence("模拟磁盘写入失败")
        runtime.resolveApproval(approved: true)
        try await waitUntil { !runtime.isRunning }

        XCTAssertEqual(store.projects.first?.notes, originalNotes)
        XCTAssertTrue(agentStore.snapshot.artifacts.isEmpty)
        XCTAssertFalse(agentStore.snapshot.audit.contains { $0.action == "write_note_approved" })
        XCTAssertTrue(agentStore.snapshot.audit.contains { $0.action == "write_note_failed" })
        let saved = try XCTUnwrap(agentStore.snapshot.conversations.first { $0.id == conversation.id })
        let call = saved.messages.flatMap(\.toolCalls).first { $0.id == "conversation-save-failure" }
        XCTAssertEqual(call?.status, .failed)
        XCTAssertTrue(call?.result?.contains("笔记保存失败") == true)
        XCTAssertEqual(client.requestCount, 2)
    }

    func testSuspendedWorkspaceStopsLateApprovedConversationWriteAndPersistence() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let gate = WorkspaceWriteGate()
        store.writeGate = gate
        agentStore.writeGate = gate
        let projectID = try XCTUnwrap(store.projects.first?.id)
        let originalNotes = try XCTUnwrap(store.projects.first?.notes)
        let runtime = AgentRuntime(store: store, agentStore: agentStore)
        let conversation = try XCTUnwrap(agentStore.createConversation(projectID: projectID))
        let client = ScriptedModelClient(turns: [
            ModelTurn(text: "等待批准", toolCalls: [
                ModelWireToolCall(
                    id: "stale-conversation-write",
                    name: "propose_research_note",
                    argumentsJSON: #"{"title":"旧工作区迟到写入","content":"不得落盘"}"#
                )
            ]),
            ModelTurn(text: "不应继续请求模型", toolCalls: [])
        ])
        runtime.send(
            prompt: "整理笔记",
            conversation: conversation,
            context: AgentContext(projectID: projectID),
            profile: ModelProfile(name: "Test", provider: .openAICompatible),
            client: client
        )
        try await waitUntil { runtime.state(for: conversation.id)?.pendingApproval != nil }
        let workspaceDataBefore = try Data(contentsOf: directory.appendingPathComponent("workspace.json"))
        let agentDataBefore = try Data(contentsOf: directory.appendingPathComponent("agent-workspace.json"))

        gate.suspend()

        // A late click on a stale approval cannot resume its continuation.
        let pending = try XCTUnwrap(runtime.state(for: conversation.id)?.pendingApproval)
        XCTAssertFalse(runtime.resolveApproval(
            conversationID: conversation.id,
            toolCallID: pending.toolCallID,
            approvalID: pending.id,
            approved: true
        ))

        // Workspace teardown releases the waiting run with a rejection. The
        // late result must not mutate the old project or persist old messages.
        let runState = try XCTUnwrap(runtime.state(for: conversation.id))
        runtime.cancelAll()
        try await waitUntil { !runState.isRunning }
        try await Task.sleep(nanoseconds: 80_000_000)

        XCTAssertEqual(store.projects.first?.notes, originalNotes)
        XCTAssertTrue(agentStore.snapshot.artifacts.isEmpty)
        XCTAssertEqual(client.requestCount, 1)
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("workspace.json")), workspaceDataBefore)
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("agent-workspace.json")), agentDataBefore)
    }

    func testForkTruncatesAtOwningUserTurnAndRegenerateDoesNotDuplicatePrompt() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(store.projects.first?.id)
        let runtime = AgentRuntime(store: store, agentStore: agentStore)
        let original = try XCTUnwrap(agentStore.createConversation(projectID: projectID, title: "分支测试"))
        let context = AgentContext(projectID: projectID)
        let profile = ModelProfile(name: "Test", provider: .openAICompatible)

        let firstClient = ScriptedModelClient(turns: [
            ModelTurn(text: "第一条回复", toolCalls: []),
            ModelTurn(text: "第二条回复", toolCalls: [])
        ])
        runtime.send(prompt: "第一个问题", conversation: original, context: context, profile: profile, client: firstClient)
        try await waitUntil { firstClient.requestCount == 1 && runtime.state(for: original.id)?.isRunning == false }
        var current = try XCTUnwrap(agentStore.snapshot.conversations.first { $0.id == original.id })
        runtime.send(prompt: "第二个问题", conversation: current, context: context, profile: profile, client: firstClient)
        try await waitUntil { firstClient.requestCount == 2 && runtime.state(for: original.id)?.isRunning == false }

        current = try XCTUnwrap(agentStore.snapshot.conversations.first { $0.id == original.id })
        XCTAssertEqual(current.messages.filter { $0.role == .user }.count, 2)
        let secondReply = try XCTUnwrap(current.messages.last { $0.role == .assistant && $0.content == "第二条回复" })
        let originalMessageIDs = Set(current.messages.map(\.id))

        let branch = try XCTUnwrap(agentStore.forkConversation(id: original.id, atMessageID: secondReply.id))
        XCTAssertEqual(branch.title, "分支测试 · 分支")
        XCTAssertEqual(branch.projectID, projectID)
        XCTAssertEqual(branch.messages.count, 3, "two prior messages plus the second user prompt")
        XCTAssertEqual(branch.messages.map(\.role), [.user, .assistant, .user])
        XCTAssertEqual(branch.messages.last?.content, "第二个问题")
        XCTAssertTrue(Set(branch.messages.map(\.id)).isDisjoint(with: originalMessageIDs))

        // Source is untouched and still contains the discarded second reply.
        let sourceAfterFork = try XCTUnwrap(agentStore.snapshot.conversations.first { $0.id == original.id })
        XCTAssertEqual(sourceAfterFork.messages.count, current.messages.count)
        XCTAssertTrue(sourceAfterFork.messages.contains { $0.id == secondReply.id })

        let regenClient = ScriptedModelClient(turns: [ModelTurn(text: "第二条的新回复", toolCalls: [])])
        runtime.regenerate(conversation: branch, context: context, profile: profile, client: regenClient)
        try await waitUntil { regenClient.requestCount == 1 && runtime.state(for: branch.id)?.isRunning == false }

        let regenerated = try XCTUnwrap(agentStore.snapshot.conversations.first { $0.id == branch.id })
        XCTAssertEqual(regenerated.messages.filter { $0.role == .user }.count, 2)
        XCTAssertEqual(regenerated.messages.filter { $0.role == .assistant && $0.content == "第二条的新回复" }.count, 1)
        XCTAssertEqual(regenerated.messages.last?.content, "第二条的新回复")
    }

    func testForkWithoutUserTurnReturnsNil() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let agentStore = AgentStore(storageDirectory: directory)
        var conversation = try XCTUnwrap(agentStore.createConversation(projectID: nil, title: "无用户消息"))
        conversation.messages = [AgentMessage(role: .assistant, content: "孤立回复")]
        agentStore.update(conversation)
        let messageID = try XCTUnwrap(conversation.messages.first?.id)
        XCTAssertNil(agentStore.forkConversation(id: conversation.id, atMessageID: messageID))
    }

    private struct TwoApprovalFixture {
        let directory: URL
        let runtime: AgentRuntime
        let store: WorkspaceStore
        let agentStore: AgentStore
        let first: AgentConversation
        let second: AgentConversation
        let firstCallID: String
        let secondCallID: String
        let originalNotes: String
    }

    private func makeTwoConversationApprovalFixture() async throws -> TwoApprovalFixture {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        // The fixture owns cleanup through the lifetime of the test's stores;
        // using a temporary directory also avoids touching real workspaces.
        let store = WorkspaceStore(storageDirectory: directory)
        let agentStore = AgentStore(storageDirectory: directory)
        let projectID = try XCTUnwrap(store.projects.first?.id)
        let originalNotes = try XCTUnwrap(store.projects.first?.notes)
        let runtime = AgentRuntime(store: store, agentStore: agentStore)
        let first = try XCTUnwrap(agentStore.createConversation(projectID: projectID))
        let second = try XCTUnwrap(agentStore.createConversation(projectID: projectID))

        let firstClient = ScriptedModelClient(turns: [
            ModelTurn(text: "取消前的草稿", toolCalls: [
                ModelWireToolCall(id: "cancel-first", name: "propose_research_note", argumentsJSON: #"{"title":"取消甲","content":"不应写入甲"}"#)
            ]),
            ModelTurn(text: "不应继续", toolCalls: [])
        ])
        let secondClient = ScriptedModelClient(turns: [
            ModelTurn(text: "取消前的草稿", toolCalls: [
                ModelWireToolCall(id: "cancel-second", name: "propose_research_note", argumentsJSON: #"{"title":"取消乙","content":"不应写入乙"}"#)
            ]),
            ModelTurn(text: "不应继续", toolCalls: [])
        ])
        runtime.send(prompt: "任务一", conversation: first, context: AgentContext(projectID: projectID), profile: ModelProfile(name: "Test", provider: .openAICompatible), client: firstClient)
        runtime.send(prompt: "任务二", conversation: second, context: AgentContext(projectID: projectID), profile: ModelProfile(name: "Test", provider: .openAICompatible), client: secondClient)
        try await waitUntil {
            runtime.state(for: first.id)?.pendingApproval != nil &&
            runtime.state(for: second.id)?.pendingApproval != nil
        }
        return TwoApprovalFixture(
            directory: directory,
            runtime: runtime,
            store: store,
            agentStore: agentStore,
            first: first,
            second: second,
            firstCallID: "cancel-first",
            secondCallID: "cancel-second",
            originalNotes: originalNotes
        )
    }

    func testCanvasProposalRejectionAndCancellationNeverWrite() async throws {
        for cancel in [false, true] {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("aetheris-canvas-runtime-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let store = WorkspaceStore(storageDirectory: directory)
            let agentStore = AgentStore(storageDirectory: directory)
            let workflowStore = WorkflowStore(storageDirectory: directory)
            workflowStore.writeGate = WorkspaceWriteGate()
            let projectID = try XCTUnwrap(store.projects.first?.id)
            var graph = try XCTUnwrap(workflowStore.createWorkflow(name: "拒绝测试", projectID: projectID))
            graph.nodes = []
            workflowStore.upsert(graph)
            let beforeData = try Data(contentsOf: directory.appendingPathComponent("workflows.json"))
            let beforeVersion = workflowStore.selectedWorkflow?.version

            let runtime = AgentRuntime(store: store, agentStore: agentStore, workflowStore: workflowStore)
            runtime.activeWorkflowID = graph.id
            let conversation = try XCTUnwrap(agentStore.createConversation(projectID: projectID))
            let callID = cancel ? "canvas-cancel" : "canvas-reject"
            let client = ScriptedModelClient(turns: [
                ModelTurn(text: "提案", toolCalls: [
                    ModelWireToolCall(
                        id: callID, name: "canvas_propose",
                        argumentsJSON: #"{"nodes":[{"kind":"text_input","title":"不应写入"}]}"#
                    )
                ]),
                ModelTurn(text: "已处理", toolCalls: [])
            ])
            runtime.send(
                prompt: "修改画布", conversation: conversation,
                context: AgentContext(projectID: projectID),
                profile: ModelProfile(name: "Test", provider: .openAICompatible), client: client
            )
            try await waitUntil { runtime.pendingApproval?.toolCallID == callID }
            if cancel {
                runtime.cancel(conversationID: conversation.id)
            } else {
                let approval = try XCTUnwrap(runtime.pendingApproval)
                XCTAssertTrue(runtime.resolveApproval(
                    conversationID: conversation.id, toolCallID: callID,
                    approvalID: approval.id, approved: false
                ))
            }
            try await waitUntil { !runtime.isRunning }

            XCTAssertEqual(workflowStore.selectedWorkflow?.version, beforeVersion)
            XCTAssertTrue(workflowStore.selectedWorkflow?.nodes.isEmpty == true)
            XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("workflows.json")), beforeData)
            let toolCall = agentStore.snapshot.conversations.first?
                .messages.flatMap(\.toolCalls).first { $0.id == callID }
            XCTAssertEqual(toolCall?.status, .rejected)
            XCTAssertTrue(toolCall?.result?.contains("画布未修改") == true)
        }
    }

    private func waitUntil(_ condition: @MainActor () -> Bool, timeout: TimeInterval = 3) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(condition(), "Condition not met before timeout")
    }
}

@MainActor
private final class ScriptedModelClient: AgentModelClient {
    let turns: [ModelTurn]
    private(set) var requestCount = 0

    init(turns: [ModelTurn]) {
        self.turns = turns
    }

    func streamTurn(
        systemPrompt: String,
        messages: [ModelWireMessage],
        tools: [ModelToolDefinition],
        onText: @escaping @MainActor (String) -> Void
    ) async throws -> ModelTurn {
        let index = requestCount
        requestCount += 1
        XCTAssertLessThan(index, turns.count)
        let turn = turns[index]
        if !turn.text.isEmpty { onText(turn.text) }
        return turn
    }
}

func XCTAssertThrowsErrorAsync(
    _ expression: @escaping () async throws -> Void,
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    do {
        try await expression()
        XCTFail("Expected error", file: file, line: line)
    } catch {}
}

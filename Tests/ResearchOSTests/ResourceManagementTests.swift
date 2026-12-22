import XCTest
@testable import ResearchOS

@MainActor
final class ResourceManagementTests: XCTestCase {
    func testBlankNamesAreRejectedWithoutCreatingObjects() throws {
        let root = temporaryDirectory()
        defer { remove(root) }
        let agent = AgentStore(storageDirectory: root)
        let workflows = WorkflowStore(storageDirectory: root)
        let store = WorkspaceStore(storageDirectory: root)
        let projectID = try XCTUnwrap(store.projects.first?.id)
        let taskCount = store.projects.first?.tasks.count ?? 0

        XCTAssertNil(agent.createConversation(projectID: nil, title: "  \n\t "))
        XCTAssertNil(workflows.createWorkflow(name: "", projectID: nil))
        store.addTask(title: "   ", to: projectID)

        XCTAssertTrue(agent.snapshot.conversations.isEmpty)
        XCTAssertTrue(workflows.snapshot.workflows.isEmpty)
        XCTAssertEqual(store.projects.first?.tasks.count, taskCount)
    }

    func testConversationRenameMoveDuplicateDeleteOnlyAffectsTarget() throws {
        let root = temporaryDirectory()
        defer { remove(root) }
        let agent = AgentStore(storageDirectory: root)
        let first = try XCTUnwrap(agent.createConversation(projectID: nil, title: "最初名称"))
        let second = try XCTUnwrap(agent.createConversation(projectID: nil, title: "保留名称"))
        let projectID = UUID()

        agent.renameConversation(id: first.id, title: "  新的研究问题  ")
        agent.moveConversation(id: first.id, projectID: projectID)

        XCTAssertEqual(agent.snapshot.conversations.first { $0.id == first.id }?.title, "新的研究问题")
        XCTAssertEqual(agent.snapshot.conversations.first { $0.id == first.id }?.projectID, projectID)
        XCTAssertEqual(agent.snapshot.conversations.first { $0.id == second.id }?.title, "保留名称")
        XCTAssertNil(agent.snapshot.conversations.first { $0.id == second.id }?.projectID)

        let copy = try XCTUnwrap(agent.duplicateConversation(id: first.id))
        XCTAssertNotEqual(copy.id, first.id)
        XCTAssertEqual(copy.projectID, projectID)
        XCTAssertEqual(agent.snapshot.conversations.count, 3)

        agent.deleteConversation(id: second.id)
        XCTAssertNil(agent.snapshot.conversations.first { $0.id == second.id })
        XCTAssertNotNil(agent.snapshot.conversations.first { $0.id == first.id })

        let reloaded = AgentStore(storageDirectory: root)
        XCTAssertEqual(reloaded.snapshot.conversations.first { $0.id == first.id }?.title, "新的研究问题")
        XCTAssertEqual(reloaded.snapshot.conversations.first { $0.id == first.id }?.projectID, projectID)
        XCTAssertNil(reloaded.snapshot.conversations.first { $0.id == second.id })
    }

    func testCloudTrialProfileIsValidPersistedAndNotDuplicated() throws {
        let root = temporaryDirectory()
        defer { remove(root) }
        let agent = AgentStore(storageDirectory: root)
        let profile = agent.ensureCloudTrialProfile()
        XCTAssertEqual(profile.provider, .aetherisCloud)
        XCTAssertEqual(profile.modelID, "mimo-v2.6-flash")
        XCTAssertTrue(profile.isEnabled)
        XCTAssertEqual(agent.selectedProfile?.id, profile.id)

        let reloaded = AgentStore(storageDirectory: root)
        let second = reloaded.ensureCloudTrialProfile()
        XCTAssertEqual(second.id, profile.id)
        XCTAssertEqual(reloaded.snapshot.profiles.filter { $0.provider == .aetherisCloud }.count, 1)
    }

    func testCloudCatalogSyncKeepsStableProfilesAndReasoningSelection() throws {
        let root = temporaryDirectory()
        defer { remove(root) }
        let agent = AgentStore(storageDirectory: root)
        agent.syncCloudModels(CloudModelDescriptor.builtIn)
        let mimoPro = try XCTUnwrap(agent.snapshot.profiles.first { $0.modelID == "mimo-v2.6-pro" })
        XCTAssertEqual(mimoPro.displayName, "MiMo V2.6 Pro")
        XCTAssertEqual(mimoPro.reasoningKind, .some(.none))
        XCTAssertEqual(mimoPro.contextWindowTokens, 1_000_000)
        XCTAssertFalse(mimoPro.supportsReasoning)
        let deepseek = try XCTUnwrap(agent.snapshot.profiles.first { $0.modelID == "deepseek-v4-pro" })
        XCTAssertEqual(deepseek.reasoningKind, .deepseek)
        XCTAssertEqual(deepseek.reasoningEffort, .high)
        agent.selectProfile(deepseek.id)
        agent.updateReasoningEffort(.max, for: deepseek)

        agent.syncCloudModels(CloudModelDescriptor.builtIn)
        XCTAssertEqual(agent.snapshot.profiles.filter { $0.provider == .aetherisCloud }.count, 4)
        let reloaded = AgentStore(storageDirectory: root)
        let updated = try XCTUnwrap(reloaded.selectedProfile)
        XCTAssertEqual(updated.id, deepseek.id)
        XCTAssertEqual(updated.reasoningEffort, .max)
        XCTAssertEqual(updated.displayName, "DeepSeek V4 Pro")
    }

    func testWorkflowRenameMoveAndDeleteOnlyAffectsTarget() throws {
        let root = temporaryDirectory()
        defer { remove(root) }
        let store = WorkflowStore(storageDirectory: root)
        let first = try XCTUnwrap(store.createWorkflow(name: "原始流程", projectID: nil))
        let second = try XCTUnwrap(store.createWorkflow(name: "另一个流程", projectID: nil))
        let projectID = UUID()

        store.renameWorkflow(id: first.id, name: "  文献证据链  ")
        store.moveWorkflow(id: first.id, projectID: projectID)

        XCTAssertEqual(store.snapshot.workflows.first { $0.id == first.id }?.name, "文献证据链")
        XCTAssertEqual(store.snapshot.workflows.first { $0.id == first.id }?.projectID, projectID)
        XCTAssertEqual(store.snapshot.workflows.first { $0.id == second.id }?.name, "另一个流程")

        store.delete(id: second.id)
        XCTAssertNil(store.snapshot.workflows.first { $0.id == second.id })
        XCTAssertNotNil(store.snapshot.workflows.first { $0.id == first.id })

        let reloaded = WorkflowStore(storageDirectory: root)
        XCTAssertEqual(reloaded.snapshot.workflows.first { $0.id == first.id }?.name, "文献证据链")
        XCTAssertEqual(reloaded.snapshot.workflows.first { $0.id == first.id }?.projectID, projectID)
    }

    func testProjectRenameRejectsBlankAndSettingsPersist() throws {
        let root = temporaryDirectory()
        defer { remove(root) }
        let store = WorkspaceStore(storageDirectory: root)
        let id = try XCTUnwrap(store.projects.first?.id)
        let original = try XCTUnwrap(store.projects.first?.name)

        store.renameProject(id: id, name: "   ")
        XCTAssertEqual(store.projects.first { $0.id == id }?.name, original)
        store.renameProject(id: id, name: "  催化材料研究  ")
        store.settings.appearance = .light
        store.settings.researchField = "化学"
        store.settings.density = .compact
        store.settings.fontSize = 13.5
        store.save()

        let reloaded = WorkspaceStore(storageDirectory: root)
        XCTAssertEqual(reloaded.projects.first { $0.id == id }?.name, "催化材料研究")
        XCTAssertEqual(reloaded.settings.appearance, .light)
        XCTAssertEqual(reloaded.settings.researchField, "化学")
        XCTAssertEqual(reloaded.settings.density, .compact)
        XCTAssertEqual(reloaded.settings.fontSize, 13.5)
    }

    func testSuspendedWorkspaceGateBlocksLateWritesAndRunArtifacts() throws {
        let root = temporaryDirectory()
        defer { remove(root) }
        let gate = WorkspaceWriteGate()
        let store = WorkspaceStore(storageDirectory: root)
        let agent = AgentStore(storageDirectory: root)
        let workflows = WorkflowStore(storageDirectory: root)
        store.writeGate = gate
        agent.writeGate = gate
        workflows.writeGate = gate

        let projectID = try XCTUnwrap(store.projects.first?.id)
        let conversation = try XCTUnwrap(agent.createConversation(projectID: projectID, title: "切换前对话"))
        let workflow = try XCTUnwrap(workflows.createWorkflow(name: "切换前流程", projectID: projectID))
        let beforeWorkspace = try Data(contentsOf: root.appendingPathComponent("workspace.json"))
        let beforeAgent = try Data(contentsOf: root.appendingPathComponent("agent-workspace.json"))
        let beforeWorkflows = try Data(contentsOf: root.appendingPathComponent("workflows.json"))

        gate.suspend()
        store.renameProject(id: projectID, name: "不应写入")
        agent.renameConversation(id: conversation.id, title: "不应写入")
        workflows.renameWorkflow(id: workflow.id, name: "不应写入")
        XCTAssertThrowsError(try agent.saveProfiles())
        XCTAssertThrowsError(try workflows.runDirectory(for: UUID()))
        let run = WorkflowRun(workflow: workflow, status: .succeeded)
        workflows.recordRun(run)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Runs/\(run.id.uuidString).json").path))
        let values = WorkflowValueStore(directory: root.appendingPathComponent("Artifacts/late", isDirectory: true), writeGate: gate)
        XCTAssertThrowsError(try values.saveText("late result", title: "late", ext: "md"))

        let paper = Paper(title: "待删除", authors: "", year: "", venue: "", doi: "", tags: [], status: .unread, notes: "", fileName: nil)
        store.papers = [paper]
        XCTAssertThrowsError(try store.deletePaper(id: paper.id))
        XCTAssertEqual(store.papers.count, 1)
        let dataset = ResearchDataset(name: "待删除", fileName: "missing.csv", headers: [], rowCount: 0, preview: [], projectID: nil)
        store.datasets = [dataset]
        XCTAssertThrowsError(try store.deleteDataset(id: dataset.id))
        XCTAssertEqual(store.datasets.count, 1)
        XCTAssertThrowsError(try store.resetWorkspace())
        XCTAssertFalse(store.projects.isEmpty)
        let profile = ModelProfile(name: "不应删除", provider: .openAICompatible, modelID: "test")
        agent.snapshot.profiles = [profile]
        agent.deleteProfile(profile)
        XCTAssertEqual(agent.snapshot.profiles.count, 1)

        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("workspace.json")), beforeWorkspace)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("agent-workspace.json")), beforeAgent)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("workflows.json")), beforeWorkflows)
        let reloaded = WorkspaceStore(storageDirectory: root)
        XCTAssertNotEqual(reloaded.projects.first?.name, "不应写入")
    }

    func testSharedProjectDeleteDetachesOnlyTargetResources() throws {
        let root = temporaryDirectory()
        defer { remove(root) }
        let store = WorkspaceStore(storageDirectory: root)
        let agent = AgentStore(storageDirectory: root)
        let workflows = WorkflowStore(storageDirectory: root)
        let target = try XCTUnwrap(store.projects.first)
        let other = try XCTUnwrap(store.projects.last)
        let conversation = try XCTUnwrap(agent.createConversation(projectID: target.id, title: "目标对话"))
        let otherConversation = try XCTUnwrap(agent.createConversation(projectID: other.id, title: "其他对话"))
        let workflow = try XCTUnwrap(workflows.createWorkflow(name: "目标流程", projectID: target.id))
        let otherWorkflow = try XCTUnwrap(workflows.createWorkflow(name: "其他流程", projectID: other.id))
        let targetPaper = Paper(title: "目标论文", authors: "", year: "", venue: "", doi: "", tags: [], status: .unread, notes: "", fileName: nil, projectID: target.id)
        let otherPaper = Paper(title: "其他论文", authors: "", year: "", venue: "", doi: "", tags: [], status: .unread, notes: "", fileName: nil, projectID: other.id)
        let targetDataset = ResearchDataset(name: "目标数据", fileName: "target.csv", headers: [], rowCount: 0, preview: [], projectID: target.id)
        let otherDataset = ResearchDataset(name: "其他数据", fileName: "other.csv", headers: [], rowCount: 0, preview: [], projectID: other.id)
        store.papers = [targetPaper, otherPaper]
        store.datasets = [targetDataset, otherDataset]

        try WorkspaceProjectActions.deleteProject(id: target.id, store: store, agentStore: agent, workflowStore: workflows)

        XCTAssertNil(store.projects.first { $0.id == target.id })
        XCTAssertNil(agent.snapshot.conversations.first { $0.id == conversation.id }?.projectID)
        XCTAssertNil(workflows.snapshot.workflows.first { $0.id == workflow.id }?.projectID)
        XCTAssertNil(store.papers.first { $0.id == targetPaper.id }?.projectID)
        XCTAssertNil(store.datasets.first { $0.id == targetDataset.id }?.projectID)
        XCTAssertEqual(store.papers.first { $0.id == targetPaper.id }?.title, "目标论文")
        XCTAssertEqual(store.datasets.first { $0.id == targetDataset.id }?.name, "目标数据")
        XCTAssertEqual(agent.snapshot.conversations.first { $0.id == otherConversation.id }?.projectID, other.id)
        XCTAssertEqual(workflows.snapshot.workflows.first { $0.id == otherWorkflow.id }?.projectID, other.id)
        XCTAssertEqual(store.papers.first { $0.id == otherPaper.id }?.projectID, other.id)
        XCTAssertEqual(store.datasets.first { $0.id == otherDataset.id }?.projectID, other.id)

        let reloaded = WorkspaceStore(storageDirectory: root)
        XCTAssertNil(reloaded.papers.first { $0.id == targetPaper.id }?.projectID)
        XCTAssertNil(reloaded.datasets.first { $0.id == targetDataset.id }?.projectID)
    }

    func testSuspendedWorkspaceBlocksPaperReimportBeforeCopy() throws {
        let root = temporaryDirectory()
        let sourceDirectory = temporaryDirectory()
        defer { remove(root); remove(sourceDirectory) }
        let store = WorkspaceStore(storageDirectory: root)
        let paper = Paper(title: "已有条目", authors: "", year: "", venue: "", doi: "", tags: [], status: .unread, notes: "", fileName: nil)
        store.papers = [paper]
        let source = sourceDirectory.appendingPathComponent("replacement.pdf")
        try Data("pdf replacement".utf8).write(to: source)
        let gate = WorkspaceWriteGate()
        gate.suspend()
        store.writeGate = gate

        XCTAssertThrowsError(try store.reimportPaperPDF(id: paper.id, from: source)) { error in
            XCTAssertEqual(error as? WorkspaceStoreError, .inactive)
        }
        XCTAssertNil(store.papers.first?.fileName)
        let papersDirectory = root.appendingPathComponent("Papers", isDirectory: true)
        let copies = try FileManager.default.contentsOfDirectory(atPath: papersDirectory.path)
        XCTAssertTrue(copies.isEmpty)
    }

    func testPaperReimportSaveFailureRestoresReferenceAndRemovesCopy() throws {
        let root = temporaryDirectory()
        let sourceDirectory = temporaryDirectory()
        defer { remove(root); remove(sourceDirectory) }
        let store = WorkspaceStore(storageDirectory: root)
        let oldReference = "Papers/original.pdf"
        let paper = Paper(title: "已有条目", authors: "", year: "", venue: "", doi: "", tags: [], status: .unread, notes: "", fileName: oldReference)
        store.papers = [paper]
        let source = sourceDirectory.appendingPathComponent("replacement.pdf")
        try Data("new pdf".utf8).write(to: source)
        store.saveFailure = NSError(domain: "LabCrewTestPersistence", code: 14)

        XCTAssertThrowsError(try store.reimportPaperPDF(id: paper.id, from: source))
        XCTAssertEqual(store.papers.first?.fileName, oldReference)
        let papersDirectory = root.appendingPathComponent("Papers", isDirectory: true)
        let copies = try FileManager.default.contentsOfDirectory(atPath: papersDirectory.path)
        XCTAssertTrue(copies.isEmpty, "失败的新副本应清理，实际：\(copies)")
    }

    func testImportAndDeletePropagatePersistenceFailureWithoutFileLoss() throws {
        let root = temporaryDirectory()
        let sourceDirectory = temporaryDirectory()
        defer { remove(root); remove(sourceDirectory) }
        let store = WorkspaceStore(storageDirectory: root)
        let source = sourceDirectory.appendingPathComponent("new.pdf")
        try Data("new pdf".utf8).write(to: source)
        store.saveFailure = WorkspaceStoreError.persistence("模拟保存失败")

        XCTAssertThrowsError(try store.importPaper(from: source, projectID: nil))
        XCTAssertTrue(store.papers.isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Papers").path).isEmpty)

        store.saveFailure = nil
        let paper = try store.importPaper(from: source, projectID: nil)
        let copiedURL = try XCTUnwrap(store.paperFileURL(paper))
        XCTAssertTrue(FileManager.default.fileExists(atPath: copiedURL.path))
        store.saveFailure = WorkspaceStoreError.persistence("模拟删除保存失败")
        XCTAssertThrowsError(try store.deletePaper(id: paper.id))
        XCTAssertEqual(store.papers.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: copiedURL.path))
    }

    func testResetPersistenceFailureRestoresSnapshotAndKeepsFiles() throws {
        let root = temporaryDirectory()
        let sourceDirectory = temporaryDirectory()
        defer { remove(root); remove(sourceDirectory) }
        let store = WorkspaceStore(storageDirectory: root)
        let source = sourceDirectory.appendingPathComponent("reset.pdf")
        try Data("reset pdf".utf8).write(to: source)
        let paper = try store.importPaper(from: source, projectID: nil)
        let copiedURL = try XCTUnwrap(store.paperFileURL(paper))
        let projectIDs = store.projects.map(\.id)
        store.settings.appearance = .light
        store.saveFailure = WorkspaceStoreError.persistence("模拟重置保存失败")

        XCTAssertThrowsError(try store.resetWorkspace())
        XCTAssertEqual(store.papers.map(\.id), [paper.id])
        XCTAssertEqual(store.projects.map(\.id), projectIDs)
        XCTAssertEqual(store.settings.appearance, .light)
        XCTAssertTrue(FileManager.default.fileExists(atPath: copiedURL.path))

        store.saveFailure = nil
        try store.resetWorkspace()
        XCTAssertTrue(store.papers.isEmpty)
        XCTAssertEqual(store.projects.count, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copiedURL.path))
    }

    func testProjectDeleteSaveFailureDoesNotDetachOtherStores() throws {
        let root = temporaryDirectory()
        defer { remove(root) }
        let store = WorkspaceStore(storageDirectory: root)
        let agent = AgentStore(storageDirectory: root)
        let workflows = WorkflowStore(storageDirectory: root)
        let project = try XCTUnwrap(store.projects.first)
        let conversation = try XCTUnwrap(agent.createConversation(projectID: project.id, title: "保留归属"))
        let workflow = try XCTUnwrap(workflows.createWorkflow(name: "保留归属", projectID: project.id))
        store.saveFailure = WorkspaceStoreError.persistence("模拟项目删除失败")

        XCTAssertThrowsError(try WorkspaceProjectActions.deleteProject(id: project.id, store: store, agentStore: agent, workflowStore: workflows))
        XCTAssertTrue(store.projects.contains { $0.id == project.id })
        XCTAssertEqual(agent.snapshot.conversations.first { $0.id == conversation.id }?.projectID, project.id)
        XCTAssertEqual(workflows.snapshot.workflows.first { $0.id == workflow.id }?.projectID, project.id)
    }

    func testWorkflowDetachFailureCompensatesProjectAndConversations() throws {
        let root = temporaryDirectory()
        defer { remove(root) }
        let store = WorkspaceStore(storageDirectory: root)
        let agent = AgentStore(storageDirectory: root)
        let workflows = WorkflowStore(storageDirectory: root)
        let project = try XCTUnwrap(store.projects.first)
        let conversation = try XCTUnwrap(agent.createConversation(projectID: project.id, title: "应恢复归属"))
        let workflow = try XCTUnwrap(workflows.createWorkflow(name: "触发失败", projectID: project.id))
        workflows.saveFailure = WorkspaceStoreError.persistence("模拟工作流解绑失败")

        XCTAssertThrowsError(try WorkspaceProjectActions.deleteProject(id: project.id, store: store, agentStore: agent, workflowStore: workflows))
        XCTAssertTrue(store.projects.contains { $0.id == project.id })
        XCTAssertEqual(agent.snapshot.conversations.first { $0.id == conversation.id }?.projectID, project.id)
        XCTAssertEqual(workflows.snapshot.workflows.first { $0.id == workflow.id }?.projectID, project.id)
    }

    func testProfileSaveFailureRollsBackKeychainAndSnapshot() throws {
        let root = temporaryDirectory()
        defer { remove(root) }
        let keychain = InMemoryKeychain()
        let agent = AgentStore(storageDirectory: root, keychain: keychain)
        let profile = ModelProfile(name: "测试服务", provider: .openAICompatible, baseURL: "https://example.com/v1", modelID: "model")
        let gate = WorkspaceWriteGate()
        gate.suspend()
        agent.writeGate = gate

        XCTAssertThrowsError(try agent.addProfile(profile, apiKey: "secret"))
        XCTAssertNil(keychain.values[profile.id])
        XCTAssertTrue(agent.snapshot.profiles.isEmpty)
        XCTAssertNil(agent.snapshot.selectedProfileID)
    }

    func testAPIKeyPresenceAndRemovalKeepModelProfile() throws {
        let root = temporaryDirectory()
        defer { remove(root) }
        let keychain = InMemoryKeychain()
        let agent = AgentStore(storageDirectory: root, keychain: keychain)
        let profile = ModelProfile(name: "测试服务", provider: .openAICompatible, baseURL: "https://example.com/v1", modelID: "model")
        try agent.addProfile(profile, apiKey: "secret")

        XCTAssertTrue(try agent.hasAPIKey(for: profile))
        XCTAssertEqual(try agent.apiKey(for: profile), "secret")
        try agent.removeAPIKey(for: profile)
        XCTAssertFalse(try agent.hasAPIKey(for: profile))
        XCTAssertEqual(agent.snapshot.profiles.map(\.id), [profile.id])
        XCTAssertEqual(agent.snapshot.profiles.first?.modelID, "model")
    }

    func testNewSettingsDecodeFromOlderSnapshot() throws {
        let root = temporaryDirectory()
        defer { remove(root) }
        let json = """
        {"version":1,"projects":[],"papers":[],"datasets":[],"settings":{"appearance":"深色","workspaceName":"旧工作区","interfaceVersion":1}}
        """
        try Data(json.utf8).write(to: root.appendingPathComponent("workspace.json"))
        let store = WorkspaceStore(storageDirectory: root)
        XCTAssertEqual(store.settings.appearance, .dark)
        XCTAssertEqual(store.settings.workspaceName, "旧工作区")
        XCTAssertEqual(store.settings.researchField, "交叉学科")
        XCTAssertEqual(store.settings.density, .comfortable)
        XCTAssertEqual(store.settings.fontSize, 12)
    }
}

@MainActor
private final class InMemoryKeychain: AgentKeychainStoring {
    var values: [UUID: String] = [:]

    func save(_ value: String, for profileID: UUID) throws {
        if value.isEmpty { values.removeValue(forKey: profileID) } else { values[profileID] = value }
    }

    func read(for profileID: UUID) throws -> String? { values[profileID] }

    func hasSecret(for profileID: UUID) throws -> Bool { values[profileID]?.isEmpty == false }

    func delete(for profileID: UUID) throws { values.removeValue(forKey: profileID) }
}

func temporaryDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("labcrew-resources-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func remove(_ url: URL) {
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    do {
        try FileManager.default.removeItem(at: url)
    } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == 4 {
        // The sandbox can recycle a temporary directory before defer runs.
    } catch {
        print("Test cleanup warning for \(url.path): \(error)")
    }
}

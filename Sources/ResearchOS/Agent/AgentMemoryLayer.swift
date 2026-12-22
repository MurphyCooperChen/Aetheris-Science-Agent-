import Foundation
import Darwin

// MARK: - Models

enum AgentMemoryScope: String, Codable, CaseIterable, Equatable {
    case global
    case project
    case mission

    var title: String {
        switch self {
        case .global: "全局"
        case .project: "项目"
        case .mission: "任务"
        }
    }
}

enum AgentMemoryProposalType: String, Codable, CaseIterable, Equatable {
    case user
    case feedback
    case project
    case reference
}

struct AgentMemoryTarget: Codable, Equatable {
    var scope: AgentMemoryScope
    var missionID: UUID?

    static let project = AgentMemoryTarget(scope: .project)

    static func mission(_ id: UUID) -> AgentMemoryTarget {
        AgentMemoryTarget(scope: .mission, missionID: id)
    }

    init(scope: AgentMemoryScope, missionID: UUID? = nil) {
        self.scope = scope
        self.missionID = missionID
    }

    init(from decoder: Decoder) throws {
        if let container = try? decoder.container(keyedBy: CodingKeys.self) {
            scope = try container.decodeIfPresent(AgentMemoryScope.self, forKey: .scope) ?? .project
            missionID = try container.decodeIfPresent(UUID.self, forKey: .missionID)
        } else {
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            scope = AgentMemoryScope(rawValue: raw) ?? .project
            missionID = nil
        }
    }
}

struct AgentMemoryProposal: Identifiable, Codable, Equatable {
    enum Status: String, Codable, Equatable {
        case pending
        case approved
        case rejected
    }

    typealias Target = AgentMemoryTarget
    typealias Kind = AgentMemoryProposalType

    var id: UUID
    var type: AgentMemoryProposalType
    var summary: String
    var detail: String
    var target: AgentMemoryTarget
    var sourceConversationID: UUID?
    var createdAt: Date
    var status: Status

    init(
        id: UUID = UUID(),
        type: AgentMemoryProposalType = .project,
        summary: String,
        detail: String = "",
        target: AgentMemoryTarget = .project,
        sourceConversationID: UUID? = nil,
        createdAt: Date = Date(),
        status: Status = .pending
    ) {
        self.id = id
        self.type = type
        self.summary = summary
        self.detail = detail
        self.target = target
        self.sourceConversationID = sourceConversationID
        self.createdAt = createdAt
        self.status = status
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        type = try c.decodeIfPresent(AgentMemoryProposalType.self, forKey: .type) ?? .project
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        detail = try c.decodeIfPresent(String.self, forKey: .detail) ?? ""
        target = try c.decodeIfPresent(AgentMemoryTarget.self, forKey: .target) ?? .project
        sourceConversationID = try c.decodeIfPresent(UUID.self, forKey: .sourceConversationID)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        status = try c.decodeIfPresent(Status.self, forKey: .status) ?? .pending
    }
}

struct AgentMemoryLayerContext: Equatable {
    struct Block: Equatable {
        var scope: AgentMemoryScope
        var relativePath: String
        var content: String
        var truncated: Bool
    }

    var text: String
    var blocks: [Block]
    var truncated: Bool
    var characterCount: Int { text.count }
}

struct AgentMemoryToolResult: Equatable {
    var content: String
    var proposal: AgentMemoryProposal?
}

enum AgentMemoryError: LocalizedError, Equatable {
    case invalidPath(String)
    case pathEscapesRoot(String)
    case notFound(String)
    case notRegularFile(String)
    case invalidTarget
    case invalidProposal(String)
    case proposalNotFound(UUID)
    case alreadyDecided(UUID)
    case writeGateInactive
    case persistence(String)
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case .invalidPath(let p): "记忆路径无效：\(p)"
        case .pathEscapesRoot(let p): "记忆路径越界或经符号链接逃逸，已拒绝：\(p)"
        case .notFound(let p): "记忆主题不存在：\(p)"
        case .notRegularFile(let p): "记忆主题不是普通文件：\(p)"
        case .invalidTarget: "记忆提案只能指向项目或当前任务，任务目标必须带 UUID"
        case .invalidProposal(let m): "记忆提案无效：\(m)"
        case .proposalNotFound(let id): "找不到记忆提案：\(id.uuidString)"
        case .alreadyDecided(let id): "记忆提案已处理：\(id.uuidString)"
        case .writeGateInactive: "工作区写入闸门未激活，不能批准记忆提案"
        case .persistence(let m): "记忆提案存储失败：\(m)"
        case .unreadable(let p): "记忆文件无法读取：\(p)"
        }
    }
}

// MARK: - Layer

/// 三层记忆：全局 AGENTS.md → 项目 PROJECT_MEMORY.md → 任务 MEMORY.md。
/// 只读取三个正式索引/摘要文件，不递归预载 notes；正文按需通过 readTopic 读取。
/// 敏感信息应由调用方在 propose 前脱敏，本层不扫描、不记录密钥。
@MainActor
final class AgentMemoryLayer {
    static let defaultCharacterBudget = 12_000
    static let globalFileName = "AGENTS.md"
    static let projectFileName = "PROJECT_MEMORY.md"
    static let missionFileName = "MEMORY.md"
    static let pendingDirectoryName = ".aetheris-memory"
    static let pendingFileName = "proposals.json"
    static let indexBegin = "<!-- aetheris:memory:index:begin -->"
    static let indexEnd = "<!-- aetheris:memory:index:end -->"
    static let manualSectionMarker = "## 手工补充"

    let globalRoot: URL
    let workspaceRoot: URL
    let missionID: UUID?
    let characterBudget: Int
    let writeGate: WorkspaceWriteGate

    private let fileManager = FileManager.default
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    private var records: [UUID: AgentMemoryProposal] = [:]
    private var loadFailure: AgentMemoryError?

    init(
        workspaceRoot: URL,
        missionID: UUID? = nil,
        globalRoot: URL? = nil,
        writeGate: WorkspaceWriteGate? = nil,
        characterBudget: Int = 12_000
    ) {
        self.workspaceRoot = workspaceRoot.standardizedFileURL
        self.missionID = missionID
        self.globalRoot = (globalRoot ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".aetheris", isDirectory: true)).standardizedFileURL
        self.writeGate = writeGate ?? WorkspaceWriteGate()
        self.characterBudget = max(0, characterBudget)
        loadRecords()
    }

    convenience init(
        projectRoot: URL,
        missionID: UUID? = nil,
        globalRoot: URL? = nil,
        writeGate: WorkspaceWriteGate? = nil,
        characterBudget: Int = 12_000
    ) {
        self.init(
            workspaceRoot: projectRoot, missionID: missionID, globalRoot: globalRoot,
            writeGate: writeGate, characterBudget: characterBudget
        )
    }

    // MARK: Read

    /// 旧目录或缺文件时返回空上下文，不创建目录、不抛错。
    func loadContext(includingProject: Bool = true) -> AgentMemoryLayerContext {
        var text = ""
        var blocks: [AgentMemoryLayerContext.Block] = []
        var truncated = false
        let specs: [(AgentMemoryScope, String)] = [
            (.global, Self.globalFileName),
            (.project, Self.projectFileName),
            (.mission, Self.missionFileName)
        ]

        for (scope, name) in specs where includingProject || scope != .project {
            guard let content = try? readMainFile(name, scope: scope),
                  !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let separator = text.isEmpty ? "" : "\n\n"
            let remaining = characterBudget - text.count - separator.count
            guard remaining > 0 else {
                truncated = true
                continue
            }
            let header = "### \(scope.title)记忆 · \(name)\n"
            let rendered = renderSection(content, header: header, limit: remaining)
            if rendered.truncated { truncated = true }
            guard !rendered.text.isEmpty else {
                truncated = true
                continue
            }
            text += separator + rendered.text
            blocks.append(.init(
                scope: scope, relativePath: name, content: rendered.text,
                truncated: rendered.truncated
            ))
        }
        return AgentMemoryLayerContext(text: text, blocks: blocks, truncated: truncated)
    }

    func contextText() -> String {
        loadContext().text
    }

    func contextBlock(projectID: UUID? = nil) -> AgentContextBlock {
        let context = loadContext()
        return AgentContextBlock(
            id: "agent.memory.layers",
            title: "全局 / 项目 / 任务记忆索引",
            kind: "memory",
            content: context.text,
            access: context.text.isEmpty ? .omitted : .injected,
            source: AgentContextSource(projectID: projectID, locator: "AGENTS.md → PROJECT_MEMORY.md → MEMORY.md"),
            truncated: context.truncated
        )
    }

    /// 按需读取某个记忆层中的主题。默认项目层；路径必须是该层根内的相对路径。
    func readTopic(
        relativePath: String,
        scope: AgentMemoryScope = .project,
        maxCharacters: Int = 100_000
    ) throws -> String {
        let url = try resolveReadFile(relativePath, scope: scope)
        // 模型可按需读取的主题只能是记忆索引或 notes/ 下的 Markdown/文本，
        // 不能借项目层根目录读取 workspace.json、账号会话或其他内部状态。
        let normalized = relativePath.replacingOccurrences(of: "\\", with: "/")
        let allowedMainFiles: Set<String> = [Self.globalFileName, Self.projectFileName, Self.missionFileName]
        let isTopic = normalized.hasPrefix("notes/") && !normalized.hasSuffix("/")
        guard isTopic || allowedMainFiles.contains(normalized) else {
            throw AgentMemoryError.pathEscapesRoot("只允许读取记忆索引或 notes/ 下的主题：\(relativePath)")
        }
        if isTopic {
            guard ["md", "markdown", "txt"].contains(url.pathExtension.lowercased()) else {
                throw AgentMemoryError.notRegularFile("记忆主题只允许 Markdown/TXT：\(relativePath)")
            }
        }
        let attributes = try? fileManager.attributesOfItem(atPath: url.path)
        if let size = attributes?[.size] as? NSNumber, size.intValue > 2_000_000 {
            throw AgentMemoryError.unreadable("超过 2MB 读取上限")
        }
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else {
            throw AgentMemoryError.unreadable(relativePath)
        }
        guard text.count > maxCharacters else { return text }
        return String(text.prefix(max(0, maxCharacters))) + "\n…[主题内容已截断]"
    }

    // MARK: Proposals

    var pendingProposals: [AgentMemoryProposal] {
        records.values.filter { $0.status == .pending }.sorted { $0.createdAt < $1.createdAt }
    }

    var allProposals: [AgentMemoryProposal] {
        records.values.sorted { $0.createdAt < $1.createdAt }
    }

    @discardableResult
    func propose(_ proposal: AgentMemoryProposal) throws -> AgentMemoryProposal {
        if let loadFailure { throw loadFailure }
        let summary = proposal.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !summary.isEmpty else {
            throw AgentMemoryError.invalidProposal("summary 不能为空")
        }
        guard summary.count <= 1_000, proposal.detail.count <= 100_000 else {
            throw AgentMemoryError.invalidProposal("summary 最多 1000 字符，detail 最多 100000 字符")
        }
        try validateTarget(proposal.target)
        var pending = proposal
        pending.status = .pending
        pending.summary = summary
        records[pending.id] = pending
        try persistRecords()
        return pending
    }

    @discardableResult
    func approve(id proposalID: UUID) throws -> AgentMemoryProposal {
        try writeGateActive()
        if let loadFailure { throw loadFailure }
        guard var proposal = records[proposalID] else {
            throw AgentMemoryError.proposalNotFound(proposalID)
        }
        guard proposal.status == .pending else {
            throw AgentMemoryError.alreadyDecided(proposalID)
        }
        try validateTarget(proposal.target)

        let fileName = proposal.target.scope == .mission ? Self.missionFileName : Self.projectFileName
        let targetMissionID = proposal.target.missionID
        let indexExists = fileManager.fileExists(atPath: try rootURL(
            for: proposal.target.scope, missionID: targetMissionID
        ).appendingPathComponent(fileName).path)
        let indexURL = try indexExists
            ? resolveReadFile(fileName, scope: proposal.target.scope, missionID: targetMissionID)
            : resolveWritableFile(fileName, scope: proposal.target.scope, missionID: targetMissionID)
        let previous = indexExists ? (try String(contentsOf: indexURL, encoding: .utf8)) : ""
        let detailReference = "notes/memory-\(proposal.id.uuidString).md"
        let detailURL = try resolveWritableFile(
            detailReference, scope: proposal.target.scope, missionID: targetMissionID
        )
        guard !fileManager.fileExists(atPath: detailURL.path) else {
            throw AgentMemoryError.persistence("提案详情文件已存在，拒绝覆盖")
        }

        let detail = """
        # \(proposal.summary)

        - 类型：\(proposal.type.rawValue)
        - 提案：\(proposal.id.uuidString)
        - 来源会话：\(proposal.sourceConversationID?.uuidString ?? "未提供")
        - 创建时间：\(ISO8601DateFormatter().string(from: proposal.createdAt))

        \(proposal.detail)
        """
        try writeAtomically(Data(detail.utf8), to: detailURL, createDirectories: true)

        let entry = "- [\(proposal.type.rawValue)] \(singleLine(proposal.summary)) · [详情](\(detailReference))"
        let updated = updatingIndex(previous: previous, entry: entry)
        do {
            let resolvedIndex = try resolveWritableFile(
                fileName, scope: proposal.target.scope, missionID: targetMissionID
            )
            try writeAtomically(Data(updated.utf8), to: resolvedIndex, createDirectories: false)
        } catch {
            try? fileManager.removeItem(at: detailURL)
            throw error
        }

        proposal.status = .approved
        records[proposal.id] = proposal
        try persistRecords()
        return proposal
    }

    @discardableResult
    func approve(_ proposalID: UUID) throws -> AgentMemoryProposal {
        try approve(id: proposalID)
    }

    @discardableResult
    func approve(_ proposal: AgentMemoryProposal) throws -> AgentMemoryProposal {
        try approve(id: proposal.id)
    }

    @discardableResult
    func approve(proposalID: UUID) throws -> AgentMemoryProposal {
        try approve(id: proposalID)
    }

    @discardableResult
    func reject(id proposalID: UUID) throws -> AgentMemoryProposal {
        if let loadFailure { throw loadFailure }
        guard var proposal = records[proposalID] else {
            throw AgentMemoryError.proposalNotFound(proposalID)
        }
        guard proposal.status == .pending else {
            throw AgentMemoryError.alreadyDecided(proposalID)
        }
        proposal.status = .rejected
        records[proposal.id] = proposal
        try persistRecords()
        return proposal
    }

    @discardableResult
    func reject(_ proposalID: UUID) throws -> AgentMemoryProposal {
        try reject(id: proposalID)
    }

    @discardableResult
    func reject(_ proposal: AgentMemoryProposal) throws -> AgentMemoryProposal {
        try reject(id: proposal.id)
    }

    @discardableResult
    func reject(proposalID: UUID) throws -> AgentMemoryProposal {
        try reject(id: proposalID)
    }

    // MARK: Registry-facing suggestion

    static var toolDefinitions: [ModelToolDefinition] {
        [
            ModelToolDefinition(
                name: "memory_read_topic",
                description: "按需读取全局、项目或当前任务记忆中的主题；不会预载 notes 全文。",
                parametersJSON: #"{"type":"object","properties":{"path":{"type":"string"},"scope":{"type":"string","enum":["global","project","mission"],"default":"project"}},"required":["path"],"additionalProperties":false}"#
            ),
            ModelToolDefinition(
                name: "propose_memory",
                description: "暂存一条记忆提案；必须经用户批准后才写入正式记忆，不会直接修改 AGENTS.md、PROJECT_MEMORY.md 或 MEMORY.md。",
                parametersJSON: #"{"type":"object","properties":{"type":{"type":"string","enum":["user","feedback","project","reference"]},"summary":{"type":"string"},"detail":{"type":"string"},"target":{"type":"string","enum":["project","mission"]},"mission_id":{"type":"string"}},"required":["summary","detail"],"additionalProperties":false}"#
            )
        ]
    }

    /// 可在 ResearchToolRegistry 的 switch 中接入；批准/拒绝仍由用户界面调用。
    func executeTool(
        name: String,
        argumentsJSON: String,
        context: AgentContext? = nil
    ) throws -> AgentMemoryToolResult {
        let arguments = try parseArguments(argumentsJSON)
        switch name {
        case "memory_read_topic":
            let path = try requiredString(arguments, keys: ["path", "relative_path"])
            let scope = try scope(from: arguments["scope"], allowGlobal: true)
            return AgentMemoryToolResult(content: try readTopic(relativePath: path, scope: scope))
        case "propose_memory":
            let type = AgentMemoryProposalType(rawValue: arguments["type"] as? String ?? "project") ?? .project
            let summary = try requiredString(arguments, keys: ["summary"])
            let detail = arguments["detail"] as? String ?? ""
            let target = try target(from: arguments, context: context)
            let conversationID = context?.packet?.conversationID
                ?? (arguments["source_conversation_id"] as? String).flatMap(UUID.init(uuidString:))
            let proposal = try propose(AgentMemoryProposal(
                type: type, summary: summary, detail: detail, target: target,
                sourceConversationID: conversationID
            ))
            return AgentMemoryToolResult(
                content: "记忆提案 \(proposal.id.uuidString) 已暂存，尚未写入正式文件；需用户批准。",
                proposal: proposal
            )
        default:
            throw ResearchToolError.unknownTool(name)
        }
    }

    func execute(
        name: String,
        argumentsJSON: String,
        context: AgentContext? = nil
    ) async throws -> AgentMemoryToolResult {
        try executeTool(name: name, argumentsJSON: argumentsJSON, context: context)
    }

    // MARK: Index preservation

    private func updatingIndex(previous: String, entry: String) -> String {
        if let endRange = previous.range(of: Self.indexEnd) {
            return previous.replacingCharacters(
                in: endRange,
                with: entry + "\n" + Self.indexEnd
            )
        }

        let block = """
        \(Self.indexBegin)
        ## Agent 记忆索引

        \(entry)
        \(Self.indexEnd)
        """
        if let manualRange = previous.range(of: Self.manualSectionMarker) {
            let prefix = String(previous[..<manualRange.lowerBound])
            let manual = String(previous[manualRange.lowerBound...])
            return prefix + block + "\n\n" + manual
        }
        if previous.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "# 记忆索引\n\n" + block + "\n"
        }
        return previous + "\n\n" + block + "\n"
    }

    private func renderSection(_ content: String, header: String, limit: Int) -> (text: String, truncated: Bool) {
        guard content.count + header.count <= limit else {
            let marker = "\n…[已截断；完整主题可用 memory_read_topic 按需读取]"
            if header.count + marker.count >= limit {
                return (String(header.prefix(max(0, limit))), true)
            }
            let available = limit - header.count - marker.count
            return (header + String(content.prefix(max(0, available))) + marker, true)
        }
        return (header + content, false)
    }

    private func singleLine(_ text: String) -> String {
        text.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
    }

    // MARK: Proposal persistence

    private var pendingStoreURL: URL {
        workspaceRoot
            .appendingPathComponent(Self.pendingDirectoryName, isDirectory: true)
            .appendingPathComponent(Self.pendingFileName)
    }

    private func loadRecords() {
        guard fileManager.fileExists(atPath: workspaceRoot.path) else { return }
        do {
            let root = try canonicalRoot(.project, create: false)
            let url = root.appendingPathComponent(Self.pendingDirectoryName)
                .appendingPathComponent(Self.pendingFileName)
            guard fileManager.fileExists(atPath: url.path) else { return }
            let resolved = try resolveReadFile(
                Self.pendingDirectoryName + "/" + Self.pendingFileName,
                scope: .project, allowHidden: true
            )
            let data = try Data(contentsOf: resolved)
            let values = try decoder.decode([AgentMemoryProposal].self, from: data)
            records = Dictionary(uniqueKeysWithValues: values.map { ($0.id, $0) })
        } catch let error as AgentMemoryError {
            if case .notFound = error { return }
            loadFailure = error
        } catch {
            loadFailure = .persistence(error.localizedDescription)
        }
    }

    private func persistRecords() throws {
        do {
            _ = try canonicalRoot(.project, create: true)
            let url = try resolveWritableFile(
                Self.pendingDirectoryName + "/" + Self.pendingFileName,
                scope: .project, allowHidden: true
            )
            let values = records.values.sorted { $0.createdAt < $1.createdAt }
            let data = try encoder.encode(values)
            try writeAtomically(data, to: url, createDirectories: true)
        } catch let error as AgentMemoryError {
            throw error
        } catch {
            throw AgentMemoryError.persistence(error.localizedDescription)
        }
    }

    private func validateTarget(_ target: AgentMemoryTarget) throws {
        switch target.scope {
        case .project:
            guard target.missionID == nil else { throw AgentMemoryError.invalidTarget }
        case .mission:
            guard target.missionID != nil else { throw AgentMemoryError.invalidTarget }
        case .global:
            throw AgentMemoryError.invalidTarget
        }
    }

    private func writeGateActive() throws {
        guard writeGate.isActive else { throw AgentMemoryError.writeGateInactive }
    }

    // MARK: Canonical paths

    private func rootURL(for scope: AgentMemoryScope, missionID explicitMissionID: UUID? = nil) throws -> URL {
        switch scope {
        case .global:
            return globalRoot
        case .project:
            return workspaceRoot
        case .mission:
            guard let id = explicitMissionID ?? missionID else { throw AgentMemoryError.invalidTarget }
            return workspaceRoot.appendingPathComponent("Missions", isDirectory: true)
                .appendingPathComponent(id.uuidString, isDirectory: true)
        }
    }

    private func canonicalRoot(
        _ scope: AgentMemoryScope,
        create: Bool,
        missionID explicitMissionID: UUID? = nil
    ) throws -> URL {
        let url = try rootURL(for: scope, missionID: explicitMissionID)
        if create && !fileManager.fileExists(atPath: url.path) {
            try fileManager.createDirectory(at: url, withIntermediateDirectories: true)
        }
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
            throw AgentMemoryError.pathEscapesRoot(url.path)
        }
        guard let resolved = realpath(url.path, nil) else {
            throw AgentMemoryError.pathEscapesRoot(url.path)
        }
        defer { free(resolved) }
        let canonical = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
        if scope == .mission {
            let project = try canonicalRoot(.project, create: create)
            guard isWithin(canonical.path, root: project.path) else {
                throw AgentMemoryError.pathEscapesRoot(canonical.path)
            }
        }
        return canonical
    }

    private func readMainFile(_ name: String, scope: AgentMemoryScope) throws -> String? {
        let url = try resolveReadFile(name, scope: scope)
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return text
    }

    private func resolveReadFile(
        _ reference: String,
        scope: AgentMemoryScope,
        missionID: UUID? = nil,
        allowHidden: Bool = false
    ) throws -> URL {
        try resolve(reference, scope: scope, missionID: missionID, allowMissing: false, allowHidden: allowHidden)
    }

    private func resolveWritableFile(
        _ reference: String,
        scope: AgentMemoryScope,
        missionID: UUID? = nil,
        allowHidden: Bool = false
    ) throws -> URL {
        try resolve(reference, scope: scope, missionID: missionID, allowMissing: true, allowHidden: allowHidden)
    }

    private func resolve(
        _ reference: String,
        scope: AgentMemoryScope,
        missionID: UUID?,
        allowMissing: Bool,
        allowHidden: Bool
    ) throws -> URL {
        let root = try canonicalRoot(scope, create: allowMissing, missionID: missionID)
        let logicalRoot = try rootURL(for: scope, missionID: missionID).standardizedFileURL
        let normalized = reference.replacingOccurrences(of: "\\", with: "/")
        let parts = normalized.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !reference.isEmpty, !normalized.hasPrefix("/"), !normalized.hasPrefix("~"),
              !parts.isEmpty, parts.allSatisfy({ part in
                  !part.isEmpty && part != "." && part != ".." &&
                  (allowHidden || !part.hasPrefix(".") || part == Self.pendingDirectoryName)
              }) else {
            throw AgentMemoryError.invalidPath(reference)
        }

        let candidate = logicalRoot.appendingPathComponent(parts.joined(separator: "/")).standardizedFileURL
        guard isWithin(candidate.path, root: logicalRoot.path) else {
            throw AgentMemoryError.pathEscapesRoot(reference)
        }

        if fileManager.fileExists(atPath: candidate.path) {
            var info = stat()
            guard lstat(candidate.path, &info) == 0 else {
                throw AgentMemoryError.unreadable(reference)
            }
            guard (info.st_mode & S_IFMT) == S_IFREG else {
                throw AgentMemoryError.notRegularFile(reference)
            }
            guard let resolved = realpath(candidate.path, nil) else {
                throw AgentMemoryError.pathEscapesRoot(reference)
            }
            defer { free(resolved) }
            let canonical = String(cString: resolved)
            guard isWithin(canonical, root: root.path) else {
                throw AgentMemoryError.pathEscapesRoot(reference)
            }
            return URL(fileURLWithPath: canonical)
        }

        guard allowMissing else { throw AgentMemoryError.notFound(reference) }
        try validateNearestParent(of: candidate, root: root)
        return candidate
    }

    private func validateNearestParent(of url: URL, root: URL) throws {
        var parent = url.deletingLastPathComponent()
        while !fileManager.fileExists(atPath: parent.path),
              parent.path != parent.deletingLastPathComponent().path {
            parent.deleteLastPathComponent()
        }
        guard let resolved = realpath(parent.path, nil) else {
            throw AgentMemoryError.pathEscapesRoot(parent.path)
        }
        defer { free(resolved) }
        let canonical = String(cString: resolved)
        guard isWithin(canonical, root: root.path) else {
            throw AgentMemoryError.pathEscapesRoot(parent.path)
        }
    }

    private func isWithin(_ path: String, root: String) -> Bool {
        if root == "/" { return path.hasPrefix("/") }
        return path == root || path.hasPrefix(root + "/")
    }

    private func writeAtomically(_ data: Data, to url: URL, createDirectories: Bool) throws {
        do {
            if createDirectories {
                try fileManager.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true
                )
            }
            try data.write(to: url, options: .atomic)
            try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            throw AgentMemoryError.persistence(error.localizedDescription)
        }
    }

    // MARK: Tool JSON

    private func parseArguments(_ json: String) throws -> [String: Any] {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ResearchToolError.invalidArguments("参数必须是 JSON 对象")
        }
        return object
    }

    private func requiredString(_ arguments: [String: Any], keys: [String]) throws -> String {
        for key in keys {
            if let value = arguments[key] as? String, !value.isEmpty { return value }
        }
        throw ResearchToolError.invalidArguments("缺少参数：\(keys.joined(separator: "/"))")
    }

    private func scope(from value: Any?, allowGlobal: Bool) throws -> AgentMemoryScope {
        let raw = value as? String ?? AgentMemoryScope.project.rawValue
        guard let scope = AgentMemoryScope(rawValue: raw), allowGlobal || scope != .global else {
            throw ResearchToolError.invalidArguments("无效的记忆 scope：\(raw)")
        }
        return scope
    }

    private func target(from arguments: [String: Any], context: AgentContext?) throws -> AgentMemoryTarget {
        let raw = arguments["target"] as? String ?? AgentMemoryScope.project.rawValue
        if raw == AgentMemoryScope.project.rawValue { return .project }
        guard raw == AgentMemoryScope.mission.rawValue else {
            throw ResearchToolError.invalidArguments("target 只能是 project 或 mission")
        }
        let id = (arguments["mission_id"] as? String).flatMap(UUID.init(uuidString:)) ?? missionID
        guard let id else { throw AgentMemoryError.invalidTarget }
        return .mission(id)
    }
}

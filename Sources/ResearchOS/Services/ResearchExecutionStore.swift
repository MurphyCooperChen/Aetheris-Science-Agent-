import Foundation

struct ResearchExecutionRecord: Codable, Identifiable, Equatable {
    let id: UUID
    var operation: String
    var title: String
    var status: ResearchExecutionStatus
    var inputSummary: String
    var inputReference: String?
    var scriptVersion: String?
    var scriptSHA256: String?
    var runtimeVersion: String?
    var requestedAt: Date
    var startedAt: Date?
    var finishedAt: Date?
    var exitCode: Int32?
    var duration: TimeInterval?
    var outputTruncated: Bool
    var log: String?
    var errorMessage: String?
    /// Paths relative to the workspace root, never absolute.
    var artifacts: [String]
    var conversationID: UUID?
    var workflowID: UUID?
    var nodeID: UUID?
    var attemptID: String?

    init(
        id: UUID = UUID(),
        operation: String,
        title: String,
        inputSummary: String,
        inputReference: String? = nil,
        conversationID: UUID? = nil,
        workflowID: UUID? = nil,
        nodeID: UUID? = nil,
        attemptID: String? = nil
    ) {
        self.id = id
        self.operation = operation
        self.title = title
        self.status = .awaitingApproval
        self.inputSummary = inputSummary
        self.inputReference = inputReference
        self.scriptVersion = nil
        self.scriptSHA256 = nil
        self.runtimeVersion = nil
        self.requestedAt = Date()
        self.startedAt = nil
        self.finishedAt = nil
        self.exitCode = nil
        self.duration = nil
        self.outputTruncated = false
        self.log = nil
        self.errorMessage = nil
        self.artifacts = []
        self.conversationID = conversationID
        self.workflowID = workflowID
        self.nodeID = nodeID
        self.attemptID = attemptID
    }
}

private struct ResearchExecutionSnapshot: Codable {
    var version: Int = 1
    var records: [ResearchExecutionRecord] = []
}

@MainActor
final class ResearchExecutionStore {
    private(set) var records: [ResearchExecutionRecord] = []
    private let root: URL
    private let paths: WorkspacePaths
    private let indexURL: URL
    private let fileManager = FileManager.default
    var writeGate: WorkspaceWriteGate?

    init(root: URL, paths: WorkspacePaths, writeGate: WorkspaceWriteGate? = nil) {
        self.root = root
        self.paths = paths
        self.writeGate = writeGate
        indexURL = paths.runs.appendingPathComponent("executions.json")
        load()
    }

    func record(id: UUID) -> ResearchExecutionRecord? {
        records.first { $0.id == id }
    }

    @discardableResult
    func create(
        operation: ResearchScriptOperation,
        title: String? = nil,
        inputSummary: String,
        inputReference: String? = nil,
        conversationID: UUID? = nil,
        workflowID: UUID? = nil,
        nodeID: UUID? = nil,
        attemptID: String? = nil,
        scriptSHA256: String? = nil,
        runtimeVersion: String? = nil
    ) throws -> ResearchExecutionRecord {
        try validateWritable()
        mergeLatestRecordsFromDisk()
        var record = ResearchExecutionRecord(
            operation: operation.rawValue,
            title: title ?? operation.displayName,
            inputSummary: inputSummary,
            inputReference: inputReference,
            conversationID: conversationID,
            workflowID: workflowID,
            nodeID: nodeID,
            attemptID: attemptID
        )
        record.scriptVersion = operation.version
        record.scriptSHA256 = scriptSHA256
        record.runtimeVersion = runtimeVersion
        records.insert(record, at: 0)
        try persist()
        return record
    }

    func createLiterature(
        query: String,
        conversationID: UUID? = nil,
        workflowID: UUID? = nil,
        nodeID: UUID? = nil,
        attemptID: String? = nil
    ) throws -> ResearchExecutionRecord {
        try validateWritable()
        mergeLatestRecordsFromDisk()
        var record = ResearchExecutionRecord(
            operation: "literature_search",
            title: "Crossref 文献检索",
            inputSummary: query,
            conversationID: conversationID,
            workflowID: workflowID,
            nodeID: nodeID,
            attemptID: attemptID
        )
        record.scriptVersion = "crossref-v1"
        records.insert(record, at: 0)
        try persist()
        return record
    }

    @discardableResult
    func markRunning(id: UUID) throws -> Bool {
        var didTransition = false
        try update(id: id) { record in
            guard record.status == .awaitingApproval else { return }
            didTransition = true
            record.status = .running
            record.startedAt = Date()
            record.finishedAt = nil
            record.errorMessage = nil
        }
        return didTransition
    }

    func finish(
        id: UUID,
        result: ResearchProcessResult,
        artifacts: [String] = [],
        errorMessage: String? = nil
    ) throws {
        try update(id: id) { record in
            // A cancellation/denial is terminal. Late process callbacks must
            // not rewrite it as success or append artifacts.
            guard record.status == .running else { return }
            record.status = result.status
            record.exitCode = result.exitCode
            record.duration = result.duration
            record.finishedAt = Date()
            record.outputTruncated = result.outputTruncated
            record.log = Self.clip(result.combinedLog)
            record.errorMessage = errorMessage
            record.artifacts = Self.uniquePaths(record.artifacts + artifacts)
        }
    }

    func finishLiterature(
        id: UUID,
        status: ResearchExecutionStatus,
        duration: TimeInterval,
        resultSummary: String?,
        log: String?,
        artifacts: [String] = [],
        errorMessage: String? = nil
    ) throws {
        try update(id: id) { record in
            guard record.status == .running else { return }
            record.status = status
            record.duration = duration
            record.finishedAt = Date()
            record.log = log.map { Self.clip($0) }
            record.errorMessage = errorMessage
            if let resultSummary {
                record.inputSummary += "\n" + Self.clip(resultSummary, limit: 4_000)
            }
            record.artifacts = Self.uniquePaths(record.artifacts + artifacts)
        }
    }

    func insertCompleted(_ record: ResearchExecutionRecord) throws {
        try validateWritable()
        mergeLatestRecordsFromDisk()
        guard !records.contains(where: { $0.id == record.id }) else { return }
        records.insert(record, at: 0)
        try persist()
    }

    func deny(id: UUID, reason: String) throws {
        try update(id: id) { record in
            guard record.status == .awaitingApproval else { return }
            record.status = .denied
            record.finishedAt = Date()
            record.errorMessage = reason
        }
    }

    func cancel(id: UUID, reason: String = "任务已取消") throws {
        try update(id: id) { record in
            guard !record.status.isTerminal else { return }
            record.status = .cancelled
            record.finishedAt = Date()
            record.errorMessage = reason
        }
    }

    func timeout(id: UUID, reason: String) throws {
        try update(id: id) { record in
            guard !record.status.isTerminal else { return }
            record.status = .timedOut
            record.finishedAt = Date()
            record.errorMessage = reason
        }
    }

    /// Validates and returns the future output location without creating it.
    /// Call `directory(for:)` only after approval/start.
    func outputDirectory(for id: UUID) throws -> URL {
        try validateWritable()
        try paths.validateResourceRoots()
        let executionRoot = paths.artifacts.appendingPathComponent("Executions", isDirectory: true)
        var info = stat()
        if lstat(executionRoot.path, &info) == 0 {
            guard (info.st_mode & S_IFMT) == S_IFDIR else {
                throw WorkspaceStoreError.persistence("执行产物根目录不是普通文件夹")
            }
        }
        try paths.validateRootIdentity()
        return executionRoot.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    func directory(for id: UUID) throws -> URL {
        let directory = try outputDirectory(for: id)
        let executionRoot = directory.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: executionRoot.path) {
            try fileManager.createDirectory(at: executionRoot, withIntermediateDirectories: false)
        }
        var rootInfo = stat()
        guard lstat(executionRoot.path, &rootInfo) == 0,
              (rootInfo.st_mode & S_IFMT) == S_IFDIR else {
            throw WorkspaceStoreError.persistence("执行产物根目录不是普通文件夹")
        }
        if !fileManager.fileExists(atPath: directory.path) {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: false)
        }
        guard lstat(directory.path, &rootInfo) == 0,
              (rootInfo.st_mode & S_IFMT) == S_IFDIR else {
            throw WorkspaceStoreError.persistence("执行目录不是普通文件夹")
        }
        try paths.validateRootIdentity()
        return directory
    }

    /// Creates or reopens an execution directory relative to a root descriptor.
    /// The returned descriptor remains anchored even if path components are
    /// replaced after approval.
    func openDirectory(for id: UUID) throws -> Int32 {
        try validateWritable()
        let rootFD = try paths.openResourceDirectory(paths.artifacts)
        var info = stat()
        guard fstat(rootFD, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
            close(rootFD)
            throw WorkspaceStoreError.persistence("执行产物根目录无效")
        }
        let executionRootName = "Executions"
        if fstatat(rootFD, executionRootName, &info, 0) == 0 {
            guard (info.st_mode & S_IFMT) == S_IFDIR else {
                close(rootFD)
                throw WorkspaceStoreError.persistence("执行产物根目录不是普通文件夹")
            }
        } else if errno == ENOENT {
            guard mkdirat(rootFD, executionRootName, 0o755) == 0 else {
                close(rootFD)
                throw WorkspaceStoreError.persistence("无法创建执行产物根目录")
            }
        } else {
            close(rootFD)
            throw WorkspaceStoreError.persistence("无法检查执行产物根目录")
        }
        let executionsFD = openat(rootFD, executionRootName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        close(rootFD)
        guard executionsFD >= 0 else { throw WorkspaceStoreError.persistence("无法打开执行产物根目录") }
        let name = id.uuidString
        if mkdirat(executionsFD, name, 0o755) != 0 && errno != EEXIST {
            close(executionsFD)
            throw WorkspaceStoreError.persistence("无法创建执行目录")
        }
        let directoryFD = openat(executionsFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        close(executionsFD)
        guard directoryFD >= 0 else { throw WorkspaceStoreError.persistence("执行目录不是普通文件夹") }
        guard fstat(directoryFD, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
            close(directoryFD)
            throw WorkspaceStoreError.persistence("执行目录无效")
        }
        try paths.validateRootIdentity()
        return directoryFD
    }

    /// Writes a fixed allowlisted artifact through an anchored directory FD.
    func writeArtifact(
        named name: String,
        data: Data,
        directoryFD: Int32,
        executionID: UUID
    ) throws -> String {
        guard ["dataset-analysis.json", "dataset-analysis.md",
               "numeric-distributions.png", "molecular-descriptors.json",
               "literature-search.json", "literature-search.md"].contains(name),
           !name.contains("/") else {
            throw WorkspaceError.unsafePath(name)
        }
        try validateWritable()
        // Existing entries are not overwritten: O_EXCL also prevents a
        // pre-placed hard link from truncating a file outside the workspace.
        let flags = O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW
        let fd = openat(directoryFD, name, flags, 0o644)
        guard fd >= 0 else { throw WorkspaceError.unsafePath(name) }
        defer { close(fd) }
        var offset = 0
        try data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            while offset < data.count {
                let written = Darwin.write(fd, base.advanced(by: offset), data.count - offset)
                if written <= 0 { throw WorkspaceStoreError.persistence("写入执行产物失败") }
                offset += written
            }
        }
        fsync(fd)
        return "Artifacts/Executions/\(executionID.uuidString)/\(name)"
    }

    func relativePath(for url: URL) throws -> String {
        try paths.relativeResourcePath(for: url)
    }

    func artifactURL(relativePath: String) throws -> URL {
        guard !relativePath.hasPrefix("/"),
              !relativePath.split(separator: "/").contains("..") else {
            throw WorkspaceError.unsafePath(relativePath)
        }
        let url = root.appendingPathComponent(relativePath)
        let resolved = try paths.resolveResource(relativePath, in: paths.artifacts)
        let artifactsRoot = URL(fileURLWithPath: try realpathRequired(paths.artifacts.path))
        guard resolved.path.hasPrefix(artifactsRoot.path + "/") else {
            throw WorkspaceError.unsafePath(relativePath)
        }
        return resolved
    }

    private func update(id: UUID, mutate: (inout ResearchExecutionRecord) -> Void) throws {
        try validateWritable()
        mergeLatestRecordsFromDisk()
        guard let index = records.firstIndex(where: { $0.id == id }) else {
            throw WorkspaceStoreError.persistence("执行记录不存在")
        }
        var updated = records[index]
        mutate(&updated)
        records[index] = updated
        try persist()
    }

    private func realpathRequired(_ path: String) throws -> String {
        guard let result = realpath(path, nil) else { throw WorkspaceError.unsafePath(path) }
        defer { free(result) }
        return String(cString: result)
    }

    private func validateWritable() throws {
        guard writeGate?.isActive != false else { throw WorkspaceStoreError.inactive }
        try paths.validateRootIdentity()
    }

    private func persist() throws {
        try validateWritable()
        try paths.validateResourceRoots()
        let snapshot = ResearchExecutionSnapshot(records: Array(records.prefix(300)))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(snapshot)
        try data.write(to: indexURL, options: .atomic)
        try paths.validateRootIdentity()
    }

    private func load() {
        guard (try? paths.validateRootIdentity()) != nil,
              let data = try? Data(contentsOf: indexURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        records = (try? decoder.decode(ResearchExecutionSnapshot.self, from: data).records) ?? []
    }

    /// Workflow and Agent may each own a store instance. Merge by ID instead
    /// of letting one instance overwrite the other's pending executions.
    private func mergeLatestRecordsFromDisk() {
        guard let data = try? Data(contentsOf: indexURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let diskRecords = try? decoder.decode(ResearchExecutionSnapshot.self, from: data).records else { return }
        var merged = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        for record in diskRecords {
            if let current = merged[record.id] {
                let currentFinish = current.finishedAt ?? .distantPast
                let diskFinish = record.finishedAt ?? .distantPast
                if diskFinish > currentFinish || (record.status.isTerminal && !current.status.isTerminal) {
                    merged[record.id] = record
                }
            } else {
                merged[record.id] = record
            }
        }
        records = Array(merged.values).sorted { $0.requestedAt > $1.requestedAt }
    }

    private static func uniquePaths(_ paths: [String]) -> [String] {
        var seen = Set<String>()
        return paths.filter { seen.insert($0).inserted }
    }

    private static func clip(_ text: String, limit: Int = 12_000) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit)) + "\n[输出已截断]"
    }
}

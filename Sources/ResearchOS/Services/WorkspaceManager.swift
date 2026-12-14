import Foundation
import Observation
import AppKit
import Darwin

struct WorkspaceRecent: Codable, Identifiable, Equatable {
    var id: URL { url }
    let url: URL
    var name: String
    var lastOpened: Date
}

struct WorkspaceMigrationPreview: Equatable {
    var sourceURL: URL
    var destinationURL: URL
    var projectCount: Int
    var paperCount: Int
    var datasetCount: Int
    var conversationCount: Int
    var workflowCount: Int
    var fileCount: Int
    var estimatedBytes: Int64
}

enum WorkspaceError: LocalizedError {
    case invalidFolder(String)
    case unsafePath(String)
    case migration(String)
    case missingWorkspace

    var errorDescription: String? {
        switch self {
        case .invalidFolder(let message): "无效工作区：\(message)"
        case .unsafePath(let path): "路径超出当前工作区允许范围：\(path)"
        case .migration(let message): "旧数据迁移失败：\(message)"
        case .missingWorkspace: "请先选择一个工作区文件夹。"
        }
    }
}

@MainActor
final class WorkspaceWriteGate {
    private(set) var isActive = true

    func suspend() {
        isActive = false
    }
}

struct WorkspacePaths {
    let root: URL
    let papers: URL
    let datasets: URL
    let runs: URL
    let artifacts: URL
    let exports: URL
    let metadata: URL

    static let markerFileName = "workspace.json"
    private let rootDevice: dev_t
    private let rootInode: ino_t

    init(root: URL, createDirectories: Bool = true) throws {
        self.root = root.standardizedFileURL
        papers = root.appendingPathComponent("Papers", isDirectory: true)
        datasets = root.appendingPathComponent("Datasets", isDirectory: true)
        runs = root.appendingPathComponent("Runs", isDirectory: true)
        artifacts = root.appendingPathComponent("Artifacts", isDirectory: true)
        exports = root.appendingPathComponent("Exports", isDirectory: true)
        metadata = root.appendingPathComponent(".labcrew", isDirectory: true)
        if createDirectories {
            try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
        }
        var rootInfo = stat()
        guard lstat(self.root.path, &rootInfo) == 0, (rootInfo.st_mode & S_IFMT) == S_IFDIR else {
            throw WorkspaceError.invalidFolder("工作区根目录不存在或是符号链接")
        }
        rootDevice = rootInfo.st_dev
        rootInode = rootInfo.st_ino
        guard createDirectories else { return }
        for directory in [papers, datasets, runs, artifacts, exports, metadata] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try validateResourceRoots()
    }

    func validateRootIdentity() throws {
        var info = stat()
        guard lstat(root.path, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFDIR,
              info.st_dev == rootDevice,
              info.st_ino == rootInode else {
            throw WorkspaceStoreError.inactive
        }
    }

    func validateResourceRoots() throws {
        try validateRootIdentity()
        // Use lstat rather than cached URL resource values: a directory can be
        // replaced by a symlink after workspace opening.
        for directory in [papers, datasets, runs, artifacts, exports, metadata] {
            var info = stat()
            guard lstat(directory.path, &info) == 0,
                  (info.st_mode & S_IFMT) == S_IFDIR else {
                throw WorkspaceError.unsafePath(directory.lastPathComponent)
            }
        }
    }

    func resolveResource(_ reference: String, in directory: URL) throws -> URL {
        try validateRootIdentity()
        guard !reference.isEmpty,
              !reference.hasPrefix("/"),
              !reference.split(separator: "/").contains("..") else {
            throw WorkspaceError.unsafePath(reference)
        }
        let standardizedRoot = root.standardizedFileURL
        let standardizedDirectory = directory.standardizedFileURL
        guard standardizedDirectory.path.hasPrefix(standardizedRoot.path + "/") else {
            throw WorkspaceError.unsafePath(directory.lastPathComponent)
        }
        var directoryInfo = stat()
        guard lstat(standardizedDirectory.path, &directoryInfo) == 0,
              (directoryInfo.st_mode & S_IFMT) == S_IFDIR else {
            throw WorkspaceError.unsafePath(directory.lastPathComponent)
        }
        let candidate: URL
        if reference.contains("/") {
            candidate = root.appendingPathComponent(reference)
        } else {
            candidate = directory.appendingPathComponent(reference)
        }
        guard let resolvedPath = realpath(candidate.path, nil) else {
            throw WorkspaceError.unsafePath(reference)
        }
        defer { free(resolvedPath) }
        let resolved = URL(fileURLWithPath: String(cString: resolvedPath))
        let rootPath = try realpathRequired(standardizedRoot.path)
        let directoryPath = try realpathRequired(standardizedDirectory.path)
        guard resolved.path != directoryPath,
              resolved.path.hasPrefix(directoryPath + "/"),
              resolved.path.hasPrefix(rootPath + "/") else {
            throw WorkspaceError.unsafePath(reference)
        }
        return resolved
    }

    /// Opens a top-level resource directory relative to a verified root FD.
    /// Replacing the resource directory or any parent after this call cannot
    /// redirect later `openat` operations.
    func openResourceDirectory(_ directory: URL) throws -> Int32 {
        try validateRootIdentity()
        let name = directory.lastPathComponent
        guard directory.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL,
              [papers.lastPathComponent, datasets.lastPathComponent, runs.lastPathComponent,
               artifacts.lastPathComponent, exports.lastPathComponent, metadata.lastPathComponent].contains(name) else {
            throw WorkspaceError.unsafePath(name)
        }
        let rootFD = try openVerifiedRootDescriptor()
        let fd = openat(rootFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        close(rootFD)
        guard fd >= 0 else { throw WorkspaceError.unsafePath(name) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
            close(fd)
            throw WorkspaceError.unsafePath(name)
        }
        return fd
    }

    /// Reads an authorized regular resource through O_NOFOLLOW descriptors.
    /// The returned bytes are a stable snapshot for one execution, so later
    /// path replacement or in-place changes cannot alter what was approved.
    func readResourceData(_ reference: String, in directory: URL, maxBytes: Int) throws -> Data {
        try validateRootIdentity()
        let parts = reference.split(separator: "/").map(String.init)
        guard !parts.isEmpty,
              !reference.hasPrefix("/"),
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw WorkspaceError.unsafePath(reference)
        }
        let directoryName = directory.lastPathComponent
        let components = parts.count == 1 ? [directoryName] + parts : parts
        guard components.first == directoryName else { throw WorkspaceError.unsafePath(reference) }

        let rootFD = try openVerifiedRootDescriptor()
        var descriptors = [rootFD]
        defer { descriptors.forEach { close($0) } }
        var current = rootFD
        for (index, component) in components.enumerated() {
            let isFile = index == components.count - 1
            var flags = O_RDONLY | O_NOFOLLOW
            if !isFile { flags |= O_DIRECTORY }
            let next = openat(current, component, flags)
            guard next >= 0 else { throw WorkspaceError.unsafePath(reference) }
            descriptors.append(next)
            current = next
        }
        var info = stat()
        guard fstat(current, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw WorkspaceError.unsafePath(reference)
        }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = Darwin.read(current, &buffer, buffer.count)
            if count == 0 { break }
            if count < 0 { throw WorkspaceError.unsafePath(reference) }
            if data.count + count > maxBytes {
                throw WorkspaceStoreError.persistence("数据集超过 \(maxBytes / 1_000_000) MB 的执行上限")
            }
            data.append(buffer, count: count)
        }
        return data
    }

    private func openVerifiedRootDescriptor() throws -> Int32 {
        let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw WorkspaceStoreError.inactive }
        var info = stat()
        guard fstat(fd, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFDIR,
              info.st_dev == rootDevice,
              info.st_ino == rootInode else {
            close(fd)
            throw WorkspaceStoreError.inactive
        }
        return fd
    }

    func resolveResourceDirectoryForDeletion(_ directory: URL) throws -> String {
        try realpathRequired(directory.standardizedFileURL.path)
    }

    private func realpathRequired(_ path: String) throws -> String {
        guard let result = realpath(path, nil) else { throw WorkspaceError.unsafePath(path) }
        defer { free(result) }
        return String(cString: result)
    }

    func relativeResourcePathForStorage(_ url: URL) -> String {
        (try? relativeResourcePath(for: url)) ?? url.lastPathComponent
    }

    func relativeResourcePath(for url: URL) throws -> String {
        let rootPath = root.resolvingSymlinksInPath().path
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        guard resolved.path.hasPrefix(rootPath + "/") else {
            throw WorkspaceError.unsafePath(url.path)
        }
        return String(resolved.path.dropFirst(rootPath.count + 1))
    }
}

@MainActor
@Observable
final class WorkspaceManager {
    private(set) var rootURL: URL?
    private(set) var recent: [WorkspaceRecent] = []
    var lastError: String?

    private let fileManager = FileManager.default
    private let recentsURL: URL
    private let legacySupportURL: URL

    init(applicationSupportDirectory: URL? = nil, legacySupportDirectory: URL? = nil) {
        let appSupport = applicationSupportDirectory ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dataDirectory = Bundle.main.object(forInfoDictionaryKey: "AetherisDataDirectory") as? String ?? "Aetheris"
        let library = appSupport.appendingPathComponent(dataDirectory, isDirectory: true)
        try? fileManager.createDirectory(at: library, withIntermediateDirectories: true)
        recentsURL = library.appendingPathComponent("recent-workspaces.json")
        legacySupportURL = legacySupportDirectory ?? appSupport.appendingPathComponent("ResearchOS", isDirectory: true)
        loadRecents()
    }

    func restoreFromEnvironment() -> URL? {
        if let path = ProcessInfo.processInfo.environment["RESEARCHOS_STORAGE"] ??
            ProcessInfo.processInfo.environment["LABCREW_STORAGE"] {
            return try? open(url: URL(fileURLWithPath: path))
        }
        if let last = recent.first(where: { fileManager.fileExists(atPath: $0.url.path) }) {
            return try? open(url: last.url)
        }
        if let defaultPath = Bundle.main.object(forInfoDictionaryKey: "AetherisDefaultWorkspace") as? String,
           !defaultPath.isEmpty {
            let expanded = (defaultPath as NSString).expandingTildeInPath
            return try? open(url: URL(fileURLWithPath: expanded, isDirectory: true))
        }
        return nil
    }

    @discardableResult
    func open(url: URL) throws -> URL {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw WorkspaceError.invalidFolder("所选位置不是文件夹")
        }
        let paths = try WorkspacePaths(root: url)
        let marker = paths.metadata.appendingPathComponent(WorkspacePaths.markerFileName)
        if !fileManager.fileExists(atPath: marker.path) {
            try Data("{\n  \"schemaVersion\": 1,\n  \"application\": \"Aetheris\"\n}\n".utf8).write(to: marker, options: .atomic)
        }
        rootURL = paths.root
        remember(paths.root)
        return paths.root
    }

    func chooseWorkspaceURL() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选择工作区"
        panel.message = "选择一个文件夹保存 Aetheris 的资料、会话、工作流和运行产物。"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            lastError = WorkspaceError.invalidFolder("所选位置不是文件夹").localizedDescription
            return nil
        }
        return url.standardizedFileURL
    }

    func chooseWorkspace() -> URL? {
        guard let url = chooseWorkspaceURL() else { return nil }
        do {
            return try open(url: url)
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    func removeRecent(_ item: WorkspaceRecent) {
        recent.removeAll { $0.id == item.id }
        saveRecents()
    }

    func revealInFinder() {
        guard let rootURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([rootURL])
    }

    var legacyDataExists: Bool {
        fileManager.fileExists(atPath: legacySupportURL.appendingPathComponent("workspace.json").path) ||
        fileManager.fileExists(atPath: legacySupportURL.appendingPathComponent("agent-workspace.json").path) ||
        fileManager.fileExists(atPath: legacySupportURL.appendingPathComponent("workflows.json").path)
    }

    func migrationPreview(destination: URL) throws -> WorkspaceMigrationPreview {
        let source = legacySupportURL
        var projects = 0, papers = 0, datasets = 0, conversations = 0, workflows = 0
        var files = 0, bytes: Int64 = 0

        if fileManager.fileExists(atPath: source.appendingPathComponent("workspace.json").path) {
            let data = try Data(contentsOf: source.appendingPathComponent("workspace.json"))
            let snapshot = try WorkspaceJSON.decoder.decode(WorkspaceSnapshot.self, from: data)
            projects = snapshot.projects.count
            papers = snapshot.papers.count
            datasets = snapshot.datasets.count
        }
        if fileManager.fileExists(atPath: source.appendingPathComponent("agent-workspace.json").path) {
            let data = try Data(contentsOf: source.appendingPathComponent("agent-workspace.json"))
            let snapshot = try JSONDecoder.labCrewISO8601.decode(AgentStateSnapshot.self, from: data)
            conversations = snapshot.conversations.count
        }
        if fileManager.fileExists(atPath: source.appendingPathComponent("workflows.json").path) {
            let data = try Data(contentsOf: source.appendingPathComponent("workflows.json"))
            let snapshot = try WorkflowJSON.makeDecoder().decode(WorkflowStateSnapshot.self, from: data)
            workflows = snapshot.workflows.count
        }

        let plannedFiles = try migrationFilePlan(source: source)
        files = plannedFiles.count
        bytes = plannedFiles.reduce(into: 0) { total, url in
            let values = try? url.resourceValues(forKeys: [.fileSizeKey])
            total += Int64(values?.fileSize ?? 0)
        }
        return WorkspaceMigrationPreview(
            sourceURL: source,
            destinationURL: destination,
            projectCount: projects,
            paperCount: papers,
            datasetCount: datasets,
            conversationCount: conversations,
            workflowCount: workflows,
            fileCount: files,
            estimatedBytes: bytes
        )
    }

    func migrateLegacy(preview: WorkspaceMigrationPreview) throws -> URL {
        let destination = preview.destinationURL
        let source = preview.sourceURL
        let plannedFiles = try migrationFilePlan(source: source)
        guard plannedFiles.count == preview.fileCount else {
            throw WorkspaceError.migration("源数据在预览后发生变化，请返回重新计算迁移预览")
        }
        let paths = try WorkspacePaths(root: destination)
        var verifiedFileCount = 0
        let mapping: [(String, String)] = migrationJSONFiles
        for (sourceName, targetName) in mapping {
            let sourceURL = source.appendingPathComponent(sourceName)
            guard fileManager.fileExists(atPath: sourceURL.path) else { continue }
            let target = paths.root.appendingPathComponent(targetName)
            if fileManager.fileExists(atPath: target.path) {
                throw WorkspaceError.migration("目标已有 \(targetName)，为避免覆盖请选择空文件夹")
            }
            try fileManager.copyItem(at: sourceURL, to: target)
            try verifyRegularFileCopy(source: sourceURL, destination: target)
            try verifyMigratedJSON(at: target)
            verifiedFileCount += 1
        }
        for directory in migrationResourceDirectories {
            let sourceDirectory = source.appendingPathComponent(directory, isDirectory: true)
            guard fileManager.fileExists(atPath: sourceDirectory.path) else { continue }
            let targetDirectory: URL
            switch directory {
            case "WorkflowRuns": targetDirectory = paths.runs
            case "WorkflowArtifacts": targetDirectory = paths.artifacts
            default: targetDirectory = paths.root.appendingPathComponent(directory, isDirectory: true)
            }
            verifiedFileCount += try copyContents(of: sourceDirectory, to: targetDirectory)
        }
        try normalizeMigratedResourceReferences(paths: paths)

        let manifest = MigrationManifest(
            migratedAt: Date(),
            source: source.path,
            destination: paths.root.path,
            projectCount: preview.projectCount,
            paperCount: preview.paperCount,
            datasetCount: preview.datasetCount,
            conversationCount: preview.conversationCount,
            workflowCount: preview.workflowCount,
            verifiedFiles: verifiedFileCount
        )
        let data = try JSONEncoder.labCrewISO8601.encode(manifest)
        try data.write(to: paths.metadata.appendingPathComponent("migration.json"), options: .atomic)
        rootURL = paths.root
        remember(paths.root)
        return paths.root
    }

    private var migrationJSONFiles: [(String, String)] {
        [
            ("workspace.json", "workspace.json"),
            ("agent-workspace.json", "agent-workspace.json"),
            ("workflows.json", "workflows.json")
        ]
    }

    private var migrationResourceDirectories: [String] {
        ["Papers", "Datasets", "WorkflowRuns", "WorkflowArtifacts"]
    }

    /// Only files that migrateLegacy actually copies belong in the preview.
    /// The returned URLs are regular files in the three JSON snapshots or the
    /// four supported resource directories, including nested files.
    private func migrationFilePlan(source: URL) throws -> [URL] {
        var urls: [URL] = []
        for (sourceName, _) in migrationJSONFiles {
            let url = source.appendingPathComponent(sourceName)
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true || (values?.isRegularFile == false && fileManager.fileExists(atPath: url.path)) {
                throw WorkspaceError.migration("快照 \(sourceName) 必须是普通 JSON 文件，不能是链接、目录或其他特殊文件")
            }
            if values?.isRegularFile == true { urls.append(url) }
        }
        for directory in migrationResourceDirectories {
            let directoryURL = source.appendingPathComponent(directory, isDirectory: true)
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: directoryURL.path, isDirectory: &isDirectory) else { continue }
            let directoryValues = try directoryURL.resourceValues(forKeys: [.isSymbolicLinkKey])
            if directoryValues.isSymbolicLink == true {
                throw WorkspaceError.migration("资源目录 \(directory) 不能是符号链接")
            }
            guard isDirectory.boolValue,
                  let enumerator = fileManager.enumerator(
                    at: directoryURL,
                    includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                    options: []
                  ) else { continue }
            for case let url as URL in enumerator {
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                if values.isSymbolicLink == true {
                    if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                        enumerator.skipDescendants()
                    }
                    continue
                }
                if values.isRegularFile == true { urls.append(url) }
            }
        }
        return urls
    }

    @discardableResult
    private func copyContents(of source: URL, to destination: URL) throws -> Int {
        try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
        guard let enumerator = fileManager.enumerator(
            at: source,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey],
            options: []
        ) else { return 0 }
        var count = 0
        let sourcePath = source.resolvingSymlinksInPath().path
        for case let item as URL in enumerator {
            let values = try item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey])
            if values.isSymbolicLink == true {
                if values.isDirectory == true { enumerator.skipDescendants() }
                continue
            }
            let itemPath = item.resolvingSymlinksInPath().path
            let relative = itemPath.replacingOccurrences(of: sourcePath + "/", with: "")
            guard !relative.hasPrefix("/"), relative != itemPath else {
                throw WorkspaceError.migration("无法计算迁移文件的相对路径：\(item.lastPathComponent)")
            }
            let target = destination.appendingPathComponent(relative)
            if values.isDirectory == true {
                try fileManager.createDirectory(at: target, withIntermediateDirectories: true)
                continue
            }
            guard values.isRegularFile == true else { continue }
            if fileManager.fileExists(atPath: target.path) {
                throw WorkspaceError.migration("文件冲突：\(item.lastPathComponent)")
            }
            try fileManager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fileManager.copyItem(at: item, to: target)
            try verifyRegularFileCopy(source: item, destination: target)
            count += 1
        }
        return count
    }

    private func normalizeMigratedResourceReferences(paths: WorkspacePaths) throws {
        let workspaceURL = paths.root.appendingPathComponent("workspace.json")
        guard fileManager.fileExists(atPath: workspaceURL.path) else { return }
        let data = try Data(contentsOf: workspaceURL)
        var snapshot = try WorkspaceJSON.decoder.decode(WorkspaceSnapshot.self, from: data)
        var changed = false

        for index in snapshot.papers.indices {
            guard let reference = snapshot.papers[index].fileName else { continue }
            if let resolved = migratedResourceURL(reference, directory: paths.papers, root: paths.root) {
                let normalized = paths.relativeResourcePathForStorage(resolved)
                if normalized != reference {
                    snapshot.papers[index].fileName = normalized
                    changed = true
                }
            }
        }
        for index in snapshot.datasets.indices {
            let reference = snapshot.datasets[index].fileName
            if let resolved = migratedResourceURL(reference, directory: paths.datasets, root: paths.root) {
                let normalized = paths.relativeResourcePathForStorage(resolved)
                if normalized != reference {
                    snapshot.datasets[index].fileName = normalized
                    changed = true
                }
            }
        }
        guard changed else { return }
        let encoder = WorkspaceJSON.encoder
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let updated = try encoder.encode(snapshot)
        try updated.write(to: workspaceURL, options: .atomic)
    }

    private func migratedResourceURL(_ reference: String, directory: URL, root: URL) -> URL? {
        let trimmed = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("/") else { return nil }
        let candidates = [
            root.appendingPathComponent(trimmed),
            directory.appendingPathComponent(trimmed)
        ]
        for candidate in candidates {
            let standardized = candidate.standardizedFileURL
            if FileManager.default.fileExists(atPath: standardized.path) {
                return standardized
            }
        }
        return nil
    }

    private func verifyRegularFileCopy(source: URL, destination: URL) throws {
        let sourceSize = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize
        let targetSize = try destination.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard sourceSize == targetSize else {
            throw WorkspaceError.migration("文件大小校验失败：\(source.lastPathComponent)")
        }
    }

    private func verifyMigratedJSON(at url: URL) throws {
        let data = try Data(contentsOf: url)
        switch url.lastPathComponent {
        case "workspace.json":
            _ = try WorkspaceJSON.decoder.decode(WorkspaceSnapshot.self, from: data)
        case "agent-workspace.json":
            _ = try JSONDecoder.labCrewISO8601.decode(AgentStateSnapshot.self, from: data)
        case "workflows.json":
            _ = try WorkflowJSON.makeDecoder().decode(WorkflowStateSnapshot.self, from: data)
        default:
            break
        }
    }

    private func loadRecents() {
        guard let data = try? Data(contentsOf: recentsURL),
              let items = try? JSONDecoder.labCrewISO8601.decode([WorkspaceRecent].self, from: data) else { return }
        recent = items
    }

    private func remember(_ url: URL) {
        let item = WorkspaceRecent(url: url, name: url.lastPathComponent, lastOpened: Date())
        recent.removeAll { $0.url == url }
        recent.insert(item, at: 0)
        recent = Array(recent.prefix(12))
        saveRecents()
    }

    private func saveRecents() {
        guard let data = try? JSONEncoder.labCrewISO8601.encode(recent) else { return }
        try? data.write(to: recentsURL, options: .atomic)
    }
}

private struct MigrationManifest: Codable {
    let migratedAt: Date
    let source: String
    let destination: String
    let projectCount: Int
    let paperCount: Int
    let datasetCount: Int
    let conversationCount: Int
    let workflowCount: Int
    let verifiedFiles: Int
}

extension JSONDecoder {
    static var labCrewISO8601: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

extension JSONEncoder {
    static var labCrewISO8601: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

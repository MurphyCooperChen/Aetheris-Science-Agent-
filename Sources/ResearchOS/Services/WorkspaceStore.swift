import Foundation
import Observation
import AppKit
import Darwin

enum WorkspaceStoreError: LocalizedError, Equatable {
    case inactive
    case missingPaper
    case persistence(String)

    var errorDescription: String? {
        switch self {
        case .inactive: "当前工作区已切换，旧会话不再写入文件。"
        case .missingPaper: "找不到要重新导入 PDF 的论文条目。"
        case .persistence(let message): message
        }
    }
}

@MainActor
enum WorkspaceProjectActions {
    static func deleteProject(
        id: UUID,
        store: WorkspaceStore,
        agentStore: AgentStore,
        workflowStore: WorkflowStore
    ) throws {
        try store.deleteProject(id: id)
        var detachedConversations: [UUID: UUID?] = [:]
        var detachedWorkflows: [UUID: UUID?] = [:]
        do {
            detachedConversations = try agentStore.detachConversations(from: id)
            detachedWorkflows = try workflowStore.detachWorkflows(from: id)
        } catch {
            // Best-effort compensation across the three independent JSON
            // stores. If compensation itself fails, surface that explicitly;
            // do not present the deletion as fully successful.
            var compensationError: Error?
            do { try store.restoreDeletedProject(id: id) } catch { compensationError = error }
            do { try agentStore.restoreConversationProjectIDs(detachedConversations) } catch { compensationError = error }
            do { try workflowStore.restoreWorkflowProjectIDs(detachedWorkflows) } catch { compensationError = error }
            if let compensationError {
                throw WorkspaceStoreError.persistence("项目删除未完成，且回滚失败：\(compensationError.localizedDescription)")
            }
            throw error
        }
    }
}

@MainActor
@Observable
final class WorkspaceStore {
    var projects: [ResearchProject] = []
    var papers: [Paper] = []
    var datasets: [ResearchDataset] = []
    var settings = WorkspaceSettings()
    var lastError: String?

    let supportDirectory: URL
    let paths: WorkspacePaths
    var writeGate: WorkspaceWriteGate?
    /// Test-only persistence seam for critical write/rollback paths.
    var saveFailure: Error?
    private var initializationError: String?
    private var lastDeletedProjectSnapshot: (project: ResearchProject, papers: [Paper], datasets: [ResearchDataset])?
    private let papersDirectory: URL
    private let datasetsDirectory: URL
    private let snapshotURL: URL
    private let fileManager = FileManager.default

    init(storageDirectory: URL? = nil) {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        supportDirectory = storageDirectory ?? base.appendingPathComponent("ResearchOS", isDirectory: true)
        do {
            paths = try WorkspacePaths(root: supportDirectory)
        } catch {
            // Keep the object alive in a degraded, read-only state. Workspace
            // opening validates before constructing a session; this fallback
            // protects tests and any direct store creation from fatal crashes.
            do {
                paths = try WorkspacePaths(root: supportDirectory, createDirectories: false)
            } catch {
                fatalError("无法确定工作区路径：\(error.localizedDescription)")
            }
            initializationError = error.localizedDescription
        }
        papersDirectory = paths.papers
        datasetsDirectory = paths.datasets
        snapshotURL = supportDirectory.appendingPathComponent("workspace.json")

        do {
            if let initializationError { throw WorkspaceError.unsafePath(initializationError) }
            try load()
        } catch {
            lastError = "无法初始化工作区：\(error.localizedDescription)"
            if initializationError == nil && fileManager.fileExists(atPath: snapshotURL.path) {
                quarantineCorruptSnapshot()
            }
        }
    }

    private func quarantineCorruptSnapshot() {
        guard fileManager.fileExists(atPath: snapshotURL.path) else { return }
        let formatter = ISO8601DateFormatter()
        let target = snapshotURL.deletingLastPathComponent()
            .appendingPathComponent("workspace-corrupt-\(formatter.string(from: Date())).json")
        try? fileManager.moveItem(at: snapshotURL, to: target)
    }

    func load() throws {
        guard fileManager.fileExists(atPath: snapshotURL.path) else {
            settings.workspaceName = supportDirectory.lastPathComponent
            seedWelcomeContent()
            save()
            return
        }
        let data = try Data(contentsOf: snapshotURL)
        let snapshot = try WorkspaceJSON.decoder.decode(WorkspaceSnapshot.self, from: data)
        projects = snapshot.projects
        papers = snapshot.papers
        datasets = snapshot.datasets
        settings = snapshot.settings
        if settings.workspaceName == "科研工作区" || settings.workspaceName.isEmpty {
            settings.workspaceName = supportDirectory.lastPathComponent
        }
        if settings.interfaceVersion < 3 {
            if settings.interfaceVersion < 2 {
                settings.showsDesktopGrid = false
                settings.showsDesktopWidgets = false
            }
            settings.interfaceVersion = 3
            save()
        }
    }

    func save() {
        do {
            try saveOrThrow()
        } catch {
            lastError = "无法保存工作区：\(error.localizedDescription)"
        }
    }

    /// Critical mutations use this result to avoid reporting a write as
    /// successful when the JSON snapshot could not be persisted.
    func saveOrThrow() throws {
        guard writeGate?.isActive != false else { throw WorkspaceStoreError.inactive }
        try paths.validateRootIdentity()
        if let initializationError { throw WorkspaceStoreError.persistence(initializationError) }
        try paths.validateResourceRoots()
        if let saveFailure { throw saveFailure }
        let snapshot = WorkspaceSnapshot(
            projects: projects,
            papers: papers,
            datasets: datasets,
            settings: settings
        )
        do {
            let encoder = WorkspaceJSON.encoder
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(snapshot)
            try data.write(to: snapshotURL, options: .atomic)
            lastError = nil
        } catch {
            let message = "无法保存工作区：\(error.localizedDescription)"
            lastError = message
            throw WorkspaceStoreError.persistence(message)
        }
    }

    func report(_ error: Error) {
        lastError = error.localizedDescription
    }

    @discardableResult
    func addProject(name: String, field: String, summary: String) -> UUID {
        let project = ResearchProject(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            field: field.trimmingCharacters(in: .whitespacesAndNewlines),
            summary: summary.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        projects.insert(project, at: 0)
        save()
        return project.id
    }

    func renameProject(id: UUID, name: String) {
        guard let index = projects.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        projects[index].name = trimmed
        projects[index].updatedAt = Date()
        save()
    }

    func deleteProject(id: UUID) throws {
        guard writeGate?.isActive != false else { throw WorkspaceStoreError.inactive }
        let previousProjects = projects
        let previousPapers = papers
        let previousDatasets = datasets
        if let project = projects.first(where: { $0.id == id }) {
            lastDeletedProjectSnapshot = (project, papers, datasets)
        }
        projects.removeAll { $0.id == id }
        for index in papers.indices where papers[index].projectID == id {
            papers[index].projectID = nil
        }
        for index in datasets.indices where datasets[index].projectID == id {
            datasets[index].projectID = nil
        }
        do {
            try saveOrThrow()
        } catch {
            projects = previousProjects
            papers = previousPapers
            datasets = previousDatasets
            throw error
        }
    }

    func restoreDeletedProject(id: UUID) throws {
        guard let snapshot = lastDeletedProjectSnapshot, snapshot.project.id == id else {
            throw WorkspaceStoreError.persistence("没有可恢复的项目删除快照")
        }
        projects.removeAll { $0.id == id }
        projects.insert(snapshot.project, at: 0)
        papers = snapshot.papers
        datasets = snapshot.datasets
        try saveOrThrow()
        lastDeletedProjectSnapshot = nil
    }

    func setResearchField(_ field: String, forProjectID id: UUID?) {
        guard let id, let index = projects.firstIndex(where: { $0.id == id }) else { return }
        projects[index].field = field
        projects[index].updatedAt = Date()
        save()
    }

    func addTask(title: String, to projectID: UUID) {
        guard let index = projects.firstIndex(where: { $0.id == projectID }),
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        projects[index].tasks.append(ResearchTask(title: title))
        projects[index].updatedAt = Date()
        save()
    }

    func toggleTask(_ taskID: UUID, in projectID: UUID) {
        guard let projectIndex = projects.firstIndex(where: { $0.id == projectID }),
              let taskIndex = projects[projectIndex].tasks.firstIndex(where: { $0.id == taskID }) else { return }
        projects[projectIndex].tasks[taskIndex].isDone.toggle()
        projects[projectIndex].updatedAt = Date()
        save()
    }

    func importPaper(from sourceURL: URL, projectID: UUID?) throws -> Paper {
        guard writeGate?.isActive != false else { throw WorkspaceStoreError.inactive }
        try validateResourceRoots()
        let accessing = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessing { sourceURL.stopAccessingSecurityScopedResource() }
        }

        let id = UUID()
        let safeName = Self.sanitizedFileName(sourceURL.lastPathComponent)
        let fileName = try copyIntoResourceDirectory(
            from: sourceURL,
            preferredName: "\(id.uuidString)-\(safeName)",
            directory: papersDirectory
        )

        let baseTitle = sourceURL.deletingPathExtension().lastPathComponent
        let paper = Paper(
            id: id,
            title: baseTitle,
            authors: "",
            year: "",
            venue: "",
            doi: "",
            tags: [],
            status: .unread,
            notes: "",
            fileName: fileName,
            projectID: projectID,
            addedAt: Date()
        )
        papers.insert(paper, at: 0)
        do {
            try saveOrThrow()
        } catch {
            papers.removeAll { $0.id == id }
            try? removeResourceReference(fileName, in: papersDirectory)
            throw error
        }
        return paper
    }

    /// Imports Crossref citations into a project's literature library with
    /// Zotero-style deduplication: exact DOI match first, then normalized
    /// title + year. Returns how many entries were actually added.
    @discardableResult
    func importLiterature(_ items: [LiteratureReference], projectID: UUID?) throws -> (added: Int, skipped: Int) {
        guard writeGate?.isActive != false else { throw WorkspaceStoreError.inactive }
        var added = 0
        var skipped = 0
        var insertedIDs: [UUID] = []
        for item in items {
            let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else {
                skipped += 1
                continue
            }
            let doi = item.doi.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let isDuplicate = papers.contains { existing in
                if !doi.isEmpty, !existing.doi.isEmpty, existing.doi.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == doi {
                    return true
                }
                guard !item.year.isEmpty, existing.year == item.year else { return false }
                return Self.normalizedTitle(existing.title) == Self.normalizedTitle(title)
            }
            if isDuplicate {
                skipped += 1
                continue
            }
            let paper = Paper(
                title: title,
                authors: item.authors,
                year: item.year,
                venue: item.venue,
                doi: item.doi,
                tags: ["Crossref"],
                status: .unread,
                notes: item.url.isEmpty ? "" : "来源：\(item.url)",
                projectID: projectID
            )
            papers.insert(paper, at: 0)
            insertedIDs.append(paper.id)
            added += 1
        }
        if added > 0 {
            do {
                try saveOrThrow()
            } catch {
                papers.removeAll { insertedIDs.contains($0.id) }
                throw error
            }
        }
        return (added, skipped)
    }

    private static func normalizedTitle(_ title: String) -> String {
        title.lowercased()
            .replacingOccurrences(of: "[^\\p{Han}a-z0-9]+", with: "", options: .regularExpression)
    }

    /// Replaces only the PDF of an existing bibliographic entry. The new copy
    /// is created before the old reference changes; callers should surface
    /// failures and leave the entry untouched.
    func reimportPaperPDF(id: UUID, from sourceURL: URL) throws {
        guard writeGate?.isActive != false else { throw WorkspaceStoreError.inactive }
        guard let index = papers.firstIndex(where: { $0.id == id }) else {
            throw WorkspaceStoreError.missingPaper
        }
        let accessing = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessing { sourceURL.stopAccessingSecurityScopedResource() }
        }
        let safeName = Self.sanitizedFileName(sourceURL.lastPathComponent)
        let fileName = try copyIntoResourceDirectory(
            from: sourceURL,
            preferredName: "\(id.uuidString)-\(safeName)",
            directory: papersDirectory
        )
        let previousReference = papers[index].fileName
        papers[index].fileName = fileName
        do {
            try saveOrThrow()
        } catch {
            papers[index].fileName = previousReference
            try? removeResourceReference(fileName, in: papersDirectory)
            throw error
        }
    }

    func paperFileURL(_ paper: Paper) -> URL? {
        guard let fileName = paper.fileName, !fileName.isEmpty else { return nil }
        return try? paths.resolveResource(fileName, in: papersDirectory)
    }

    func deletePaper(id: UUID) throws {
        guard writeGate?.isActive != false else { throw WorkspaceStoreError.inactive }
        guard let index = papers.firstIndex(where: { $0.id == id }) else { return }
        let paper = papers[index]
        let previous = papers
        papers.remove(at: index)
        do {
            try saveOrThrow()
        } catch {
            papers = previous
            throw error
        }
        if let reference = paper.fileName {
            // The bibliographic record is already durably removed. A missing
            // or undeletable attachment is reported, not used to resurrect a
            // record that no longer exists in workspace.json.
            do {
                try removeResourceReference(reference, in: papersDirectory)
            } catch {
                report(error)
            }
        }
    }

    func importDataset(from sourceURL: URL, projectID: UUID?) throws -> ResearchDataset {
        guard writeGate?.isActive != false else { throw WorkspaceStoreError.inactive }
        try validateResourceRoots()
        let accessing = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessing { sourceURL.stopAccessingSecurityScopedResource() }
        }

        let table = try CSVParser.parse(url: sourceURL)
        let id = UUID()
        let safeName = Self.sanitizedFileName(sourceURL.lastPathComponent)
        let fileName = try copyIntoResourceDirectory(
            from: sourceURL,
            preferredName: "\(id.uuidString)-\(safeName)",
            directory: datasetsDirectory
        )

        let dataset = ResearchDataset(
            id: id,
            name: sourceURL.deletingPathExtension().lastPathComponent,
            fileName: fileName,
            headers: table.headers,
            rowCount: table.rows.count,
            preview: Array(table.rows.prefix(50)),
            projectID: projectID,
            addedAt: Date()
        )
        datasets.insert(dataset, at: 0)
        do {
            try saveOrThrow()
        } catch {
            datasets.removeAll { $0.id == id }
            try? removeResourceReference(fileName, in: datasetsDirectory)
            throw error
        }
        return dataset
    }

    func datasetFileURL(_ dataset: ResearchDataset) -> URL {
        (try? paths.resolveResource(dataset.fileName, in: datasetsDirectory)) ??
            datasetsDirectory.appendingPathComponent(UUID().uuidString + ".unavailable")
    }

    func fullTable(for dataset: ResearchDataset) throws -> DataTable {
        try CSVParser.parse(url: datasetFileURL(dataset))
    }

    func deleteDataset(id: UUID) throws {
        guard writeGate?.isActive != false else { throw WorkspaceStoreError.inactive }
        guard let index = datasets.firstIndex(where: { $0.id == id }) else { return }
        let dataset = datasets[index]
        let previous = datasets
        datasets.remove(at: index)
        do {
            try saveOrThrow()
        } catch {
            datasets = previous
            throw error
        }
        do {
            try removeResourceReference(dataset.fileName, in: datasetsDirectory)
        } catch {
            report(error)
        }
    }

    func revealDataDirectory() {
        NSWorkspace.shared.open(supportDirectory)
    }

    private func validateResourceRoots() throws {
        try paths.validateResourceRoots()
    }

    /// Opens a verified resource directory without following a final symlink.
    /// Operations relative to this descriptor cannot be redirected by swapping
    /// the path after validation.
    private func openResourceDirectory(_ directory: URL) throws -> Int32 {
        try validateResourceRoots()
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw WorkspaceError.unsafePath(directory.lastPathComponent) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
            close(fd)
            throw WorkspaceError.unsafePath(directory.lastPathComponent)
        }
        return fd
    }

    private func copyIntoResourceDirectory(from sourceURL: URL, preferredName: String, directory: URL) throws -> String {
        let fd = try openResourceDirectory(directory)
        defer { close(fd) }
        let sourceData = try Data(contentsOf: sourceURL)
        let base = Self.sanitizedFileName(preferredName) as NSString
        let nameBase = base.deletingPathExtension
        let pathExtension = base.pathExtension
        var targetName = base.lastPathComponent
        var targetFD: Int32 = -1
        for index in 1...999 {
            let candidate = index == 1 ? targetName : "\(nameBase)-\(index).\(pathExtension)"
            let opened = openat(fd, candidate, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
            if opened >= 0 {
                targetFD = opened
                targetName = candidate
                break
            }
            if errno != EEXIST { throw WorkspaceError.unsafePath(candidate) }
        }
        guard targetFD >= 0 else { throw WorkspaceError.unsafePath(targetName) }
        var writeError: Error?
        sourceData.withUnsafeBytes { buffer in
            guard let baseAddress = buffer.baseAddress else { return }
            var remaining = buffer.count
            var offset = 0
            while remaining > 0 {
                let written = Darwin.write(targetFD, baseAddress.advanced(by: offset), remaining)
                if written < 0 {
                    writeError = WorkspaceStoreError.persistence("无法写入资料副本：\(String(cString: strerror(errno)))")
                    break
                }
                if written == 0 {
                    writeError = WorkspaceStoreError.persistence("资料副本写入中断")
                    break
                }
                remaining -= written
                offset += written
            }
        }
        close(targetFD)
        if let writeError {
            unlinkat(fd, targetName, 0)
            throw writeError
        }
        return "\(directory.lastPathComponent)/\(targetName)"
    }

    private func removeResourceReference(_ reference: String, in directory: URL) throws {
        let fd = try openResourceDirectory(directory)
        defer { close(fd) }
        let resolved = try paths.resolveResource(reference, in: directory)
        let directoryPath = try paths.resolveResourceDirectoryForDeletion(directory)
        guard resolved.path.hasPrefix(directoryPath + "/") else { throw WorkspaceError.unsafePath(reference) }
        let relative = String(resolved.path.dropFirst(directoryPath.count + 1))
        let components = relative.split(separator: "/").map(String.init)
        guard let lastName = components.last, !lastName.isEmpty else { throw WorkspaceError.unsafePath(reference) }
        var parentFD = fd
        for component in components.dropLast() {
            let next = openat(parentFD, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard next >= 0 else { throw WorkspaceError.unsafePath(reference) }
            if parentFD != fd { close(parentFD) }
            parentFD = next
        }
        defer { if parentFD != fd { close(parentFD) } }
        guard unlinkat(parentFD, lastName, 0) == 0 || errno == ENOENT else {
            throw WorkspaceError.unsafePath(reference)
        }
    }

    private static func sanitizedFileName(_ name: String) -> String {
        let illegal = CharacterSet(charactersIn: "/\\:\0")
        let cleaned = name.components(separatedBy: illegal).joined(separator: "-")
        return cleaned.isEmpty ? "attachment" : cleaned
    }

    private func uniqueDestination(in directory: URL, preferred: String) -> URL {
        let base = (preferred as NSString).deletingPathExtension
        let ext = (preferred as NSString).pathExtension
        var candidate = directory.appendingPathComponent(preferred)
        var index = 2
        while fileManager.fileExists(atPath: candidate.path) {
            let name = ext.isEmpty ? "\(base)-\(index)" : "\(base)-\(index).\(ext)"
            candidate = directory.appendingPathComponent(name)
            index += 1
        }
        return candidate
    }

    func resetWorkspace() throws {
        guard writeGate?.isActive != false else { throw WorkspaceStoreError.inactive }
        try paths.validateResourceRoots()
        let oldPapers = papers
        let oldDatasets = datasets
        let oldProjects = projects
        let oldSettings = settings
        projects = []
        papers = []
        datasets = []
        settings = WorkspaceSettings()
        seedWelcomeContent()
        do {
            try saveOrThrow()
        } catch {
            projects = oldProjects
            papers = oldPapers
            datasets = oldDatasets
            settings = oldSettings
            throw error
        }
        var failedAttachments: [String] = []
        for paper in oldPapers where paper.fileName != nil {
            if let reference = paper.fileName {
                do {
                    try removeResourceReference(reference, in: papersDirectory)
                } catch {
                    failedAttachments.append(reference)
                }
            }
        }
        for dataset in oldDatasets {
            do {
                try removeResourceReference(dataset.fileName, in: datasetsDirectory)
            } catch {
                failedAttachments.append(dataset.fileName)
            }
        }
        if !failedAttachments.isEmpty {
            lastError = "工作区快照已重置，但 \(failedAttachments.count) 个附件未能删除，可稍后在访达中手动清理。"
        }
    }

    private func seedWelcomeContent(includeSamplePaper: Bool = false) {
        let first = ResearchProject(
            name: "我的第一个研究课题",
            field: "研究方向",
            summary: "在这里记录研究问题、实验计划与阶段性结论。可在项目中拆分任务，并关联文献和数据。",
            status: .active,
            tasks: [
                ResearchTask(title: "明确研究问题与评价指标", isDone: true),
                ResearchTask(title: "建立文献检索与阅读清单"),
                ResearchTask(title: "整理第一份实验数据")
            ],
            notes: "从一个清晰的问题开始。\n\n所有内容仅保存在这台 Mac 的本地工作区。"
        )
        let second = ResearchProject(
            name: "可复现实验流程",
            field: "方法与工具",
            summary: "把原始数据、处理步骤、图表与结论放在同一个课题上下文中。",
            status: .paused,
            tasks: [
                ResearchTask(title: "固定数据版本与字段字典", isDone: true),
                ResearchTask(title: "记录清洗规则和分析参数")
            ]
        )
        projects = [first, second]
        papers = includeSamplePaper ? [
            Paper(
                title: "欢迎使用 Aetheris（示例条目）",
                authors: "LabCrew",
                year: "2026",
                venue: "本地工作区",
                doi: "",
                tags: ["入门"],
                status: .reading,
                notes: "在文献库中导入 PDF 后，可在这里记录阅读笔记。此条目仅用于展示，不包含 PDF。"
            )
        ] : []
    }
}

enum WorkspaceJSON {
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(timestampFormatter.string(from: date))
        }
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            if let date = timestampFormatter.date(from: value) { return date }
            if let date = legacyFormatter.date(from: value) { return date }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "无法识别日期：\(value)"
            )
        }
        return decoder
    }()

    private static let timestampFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let legacyFormatter = ISO8601DateFormatter()
}

enum CSVParser {
    static func parse(url: URL) throws -> DataTable {
        var text: String
        do {
            text = try String(contentsOf: url, encoding: .utf8)
        } catch {
            let gbEncoding = CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            )
            guard let decoded = try? String(
                contentsOf: url,
                encoding: String.Encoding(rawValue: gbEncoding)
            ) else {
                throw CSVError.encoding
            }
            text = decoded
        }

        var firstLine = text.components(separatedBy: .newlines).first ?? ""
        if firstLine.hasPrefix("\u{FEFF}") { firstLine.removeFirst() }
        let delimiter = preferredDelimiter(in: firstLine)
        let records = parse(text: text, delimiter: delimiter)
            .filter { row in row.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty } }
        guard let first = records.first else { throw CSVError.empty }

        let headers = first.enumerated().map { index, value in
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "列 \(index + 1)" : trimmed
        }
        let rows = records.dropFirst().map { record -> [String] in
            (0..<headers.count).map { index in
                index < record.count ? record[index].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            }
        }
        return DataTable(headers: headers, rows: rows)
    }

    private static func preferredDelimiter(in line: String) -> Character {
        let candidates: [Character] = [",", "\t", ";"]
        var best: Character = ","
        var highest = 0
        for candidate in candidates {
            let count = line.reduce(into: 0) { if $1 == candidate { $0 += 1 } }
            if count > highest {
                highest = count
                best = candidate
            }
        }
        return best
    }

    private static func parse(text: String, delimiter: Character) -> [[String]] {
        let characters = Array(text)
        var records: [[String]] = []
        var field = ""
        var row: [String] = []
        var inQuotes = false
        var index = 0

        while index < characters.count {
            let character = characters[index]

            if character == "\"" {
                if inQuotes, index + 1 < characters.count, characters[index + 1] == "\"" {
                    field.append("\"")
                    index += 2
                    continue
                }
                inQuotes.toggle()
                index += 1
                continue
            }

            if !inQuotes && character == delimiter {
                row.append(field)
                field = ""
            } else if !inQuotes && (character == "\n" || character == "\r") {
                if character == "\r", index + 1 < characters.count, characters[index + 1] == "\n" {
                    index += 1
                }
                row.append(field)
                records.append(row)
                row = []
                field = ""
            } else {
                field.append(character)
            }
            index += 1
        }

        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            records.append(row)
        }
        return records
    }
}

enum CSVError: LocalizedError {
    case encoding
    case empty

    var errorDescription: String? {
        switch self {
        case .encoding: "无法识别 CSV 编码，请另存为 UTF-8 后重试。"
        case .empty: "文件中没有可读取的表格内容。"
        }
    }
}

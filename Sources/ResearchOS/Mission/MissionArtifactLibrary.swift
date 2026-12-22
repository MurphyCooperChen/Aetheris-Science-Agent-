import Foundation

struct MissionFileFingerprint: Equatable, Codable {
    var size: Int
    var modifiedAt: Date?
}

enum MissionArtifactLibrary {
    static let ignoredFileNames: Set<String> = [".DS_Store"]
    static let ignoredSuffixes = [".lock", ".tmp", ".partial", "~"]

    static func category(relativePath: String, kind: String = "") -> MissionArtifactCategory {
        let path = relativePath.lowercased()
        let name = URL(fileURLWithPath: path).lastPathComponent
        let ext = kind.lowercased().isEmpty ? URL(fileURLWithPath: path).pathExtension.lowercased() : kind.lowercased()

        if name == "manifest.json" || name == "timeline.jsonl" || name == "evidence.json"
            || name == "project_memory.md" || path.hasPrefix("logs/") || ext == "log" {
            return .audit
        }
        if ["png", "jpg", "jpeg", "gif", "heic", "svg", "pdf"] .contains(ext) && ext != "pdf" {
            return .figure
        }
        if ["pptx", "ppt", "key", "html", "htm", "webloc"].contains(ext) {
            return .slidesWebsite
        }
        if ["csv", "tsv", "xlsx", "xls", "json", "jsonl", "xml", "parquet", "sqlite", "db"].contains(ext) {
            if name == "deck.json" { return .slidesWebsite }
            return .evidenceData
        }
        if ["zip", "tar", "gz", "dmg"].contains(ext) {
            return .codeArchive
        }
        if ["py", "swift", "js", "ts", "sh", "ipynb", "r", "m"].contains(ext) {
            return .codeArchive
        }
        if ["pdf", "doc", "docx", "rtf", "rtfd", "md", "markdown", "tex", "txt", "pages"].contains(ext) {
            if name.contains("evidence") || name.contains("matrix") { return .evidenceData }
            return .reportDocument
        }
        return .other
    }

    static func isPrimary(relativePath: String, category: MissionArtifactCategory) -> Bool {
        let path = relativePath.lowercased()
        let name = URL(fileURLWithPath: path).lastPathComponent
        if ["report/report.pdf", "report/report.html", "report/report.docx",
            "slides/research-deck.pptx", "web/index.html"].contains(path) { return true }
        if name == "research-deck.pptx" || name == "research report.pdf" { return true }
        return false
    }

    static func displayName(for relativePath: String) -> String {
        let path = relativePath.lowercased()
        let name = URL(fileURLWithPath: relativePath).lastPathComponent
        switch path {
        case "report/report.pdf": return "研究报告 PDF"
        case "report/report.html": return "研究报告 HTML"
        case "report/report.md": return "研究报告 Markdown"
        case "report/report.tex": return "LaTeX 报告源文件"
        case "report/evidence.md": return "证据矩阵"
        case "evidence.json": return "主张—证据数据"
        case "manifest.json": return "交付清单"
        case "timeline.jsonl": return "执行时间线"
        case "slides/research-deck.pptx": return "研究幻灯片"
        case "slides/deck.json": return "幻灯片内容"
        case "web/index.html": return "研究网站"
        case "code/reproducibility.zip": return "复现材料包"
        case "PROJECT_MEMORY.md": return "任务接力记忆"
        default: return name
        }
    }

    static func sort(_ artifacts: [MissionArtifact]) -> [MissionArtifact] {
        artifacts.sorted { lhs, rhs in
            if lhs.isPrimary != rhs.isPrimary { return lhs.isPrimary && !rhs.isPrimary }
            if lhs.category.sortOrder != rhs.category.sortOrder {
                return lhs.category.sortOrder < rhs.category.sortOrder
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    static func grouped(_ artifacts: [MissionArtifact]) -> [(category: MissionArtifactCategory, items: [MissionArtifact])] {
        let groups = Dictionary(grouping: sort(artifacts), by: \.category)
        return MissionArtifactCategory.allCases.compactMap { category in
            guard let items = groups[category], !items.isEmpty else { return nil }
            return (category, items)
        }
    }

    /// Returns a URL only when it remains inside the mission directory. A
    /// missing file is allowed here so the UI can show a specific missing
    /// state; an existing symlink is resolved and checked.
    static func secureURL(relativePath: String, directory: URL) -> URL? {
        guard !relativePath.isEmpty else { return nil }
        let root = directory.standardizedFileURL
        let rootPath = root.path
        let components = URLComponents(string: relativePath)
        if components?.scheme != nil || relativePath.hasPrefix("/") { return nil }
        let url = root.appendingPathComponent(relativePath).standardizedFileURL
        guard url.path == rootPath || url.path.hasPrefix(rootPath + "/") else { return nil }
        guard !relativePath.split(separator: "/").contains("..") else { return nil }
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            let resolved = url.resolvingSymlinksInPath().standardizedFileURL
            let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL
            guard resolved.path.hasPrefix(resolvedRoot.path + "/") else { return nil }
            return resolved
        }
        return url
    }

    static func workspaceArtifactURL(relativePath: String, workspaceRoot: URL) -> URL? {
        guard relativePath.hasPrefix("Artifacts/"),
              !relativePath.split(separator: "/").contains(".."),
              !relativePath.hasPrefix("/") else { return nil }
        let artifactsRoot = workspaceRoot.appendingPathComponent("Artifacts", isDirectory: true)
        let root = artifactsRoot.standardizedFileURL
        let url = workspaceRoot.appendingPathComponent(relativePath).standardizedFileURL
        guard url.path.hasPrefix(root.path + "/") else { return nil }
        if FileManager.default.fileExists(atPath: url.path) {
            let resolved = url.resolvingSymlinksInPath()
            guard resolved.path.hasPrefix(root.resolvingSymlinksInPath().path + "/") else { return nil }
            return resolved
        }
        return url
    }

    static func workspaceArtifacts(for message: AgentMessage, workspaceRoot: URL?) -> [MissionArtifact] {
        workspaceArtifacts(for: [message], workspaceRoot: workspaceRoot)
    }

    static func workspaceArtifacts(for messages: [AgentMessage], workspaceRoot: URL?) -> [MissionArtifact] {
        guard let workspaceRoot else { return [] }
        let paths = messages.flatMap { $0.toolCalls.flatMap(\.artifactPaths) }
        var seen = Set<String>()
        return paths.compactMap { path in
            guard !seen.contains(path),
                  workspaceArtifactURL(relativePath: path, workspaceRoot: workspaceRoot) != nil else { return nil }
            seen.insert(path)
            let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
            let category = category(relativePath: path, kind: ext)
            let size = try? workspaceArtifactURL(relativePath: path, workspaceRoot: workspaceRoot)?
                .resourceValues(forKeys: [.fileSizeKey]).fileSize
            return MissionArtifact(
                name: displayName(for: path),
                relativePath: path,
                kind: ext,
                size: size ?? nil,
                category: category
            )
        }
    }

    static func exists(_ artifact: MissionArtifact, directory: URL) -> Bool {
        guard let url = secureURL(relativePath: artifact.relativePath, directory: directory) else { return false }
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    static func turnID(forAssistantMessageID assistantID: UUID, in messages: [AgentMessage]) -> UUID? {
        guard let index = messages.firstIndex(where: { $0.id == assistantID }) else { return nil }
        for message in messages[..<index].reversed() where message.role == .user {
            return message.id
        }
        return nil
    }

    static func latestTurnID(in messages: [AgentMessage]) -> UUID? {
        messages.last(where: { $0.role == .user })?.id
    }

    static func artifacts(
        for turnID: UUID?,
        conversationID: UUID?,
        runID: UUID? = nil,
        resultMessageID: UUID? = nil,
        in mission: ResearchMission,
        includeUnattached: Bool = false
    ) -> [MissionArtifact] {
        // A result receipt owns its exact run. This prevents a retry from
        // repeating the previous run's files on the new assistant message.
        if let resultMessageID {
            let exact = mission.artifacts.filter { $0.sourceMessageID == resultMessageID }
            if !exact.isEmpty { return deduped(exact) }
        }
        if let runID {
            let runArtifacts = mission.artifacts.filter { $0.missionRunID == runID }
            if !runArtifacts.isEmpty { return deduped(runArtifacts) }
        }
        guard let turnID else {
            return includeUnattached ? deduped(mission.artifacts.filter { $0.sourceTurnID == nil && $0.missionRunID == nil }) : []
        }
        return deduped(mission.artifacts.filter { artifact in
            if let artifactTurn = artifact.sourceTurnID {
                return artifactTurn == turnID
            }
            if artifact.conversationID == conversationID, let sourceMessage = artifact.sourceMessageID,
               sourceMessage == turnID { return true }
            return includeUnattached && artifact.sourceTurnID == nil
        })
    }

    static func versions(of artifact: MissionArtifact, in mission: ResearchMission) -> [MissionArtifact] {
        let logical = artifact.logicalPath ?? artifact.relativePath
        return mission.artifacts.filter { ($0.logicalPath ?? $0.relativePath) == logical }
            .sorted { lhs, rhs in
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
                return lhs.id.uuidString > rhs.id.uuidString
            }
    }

    private static func deduped(_ artifacts: [MissionArtifact]) -> [MissionArtifact] {
        var seen = Set<String>()
        return artifacts.filter { seen.insert($0.relativePath).inserted }
    }

    // MARK: - Directory reconciliation

    static func snapshot(directory: URL) -> [String: MissionFileFingerprint] {
        let fm = FileManager.default
        let root = directory.standardizedFileURL
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsPackageDescendants]
        ) else { return [:] }
        var result: [String: MissionFileFingerprint] = [:]
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
            if values?.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            guard values?.isRegularFile == true else { continue }
            let relative = url.standardizedFileURL.path.replacingOccurrences(of: root.path + "/", with: "")
            guard shouldTrack(relative) else { continue }
            result[relative] = MissionFileFingerprint(
                size: values?.fileSize ?? 0,
                modifiedAt: values?.contentModificationDate
            )
        }
        return result
    }

    static func shouldTrack(_ relativePath: String) -> Bool {
        let name = URL(fileURLWithPath: relativePath).lastPathComponent
        if ignoredFileNames.contains(name) { return false }
        if ignoredSuffixes.contains(where: { name.lowercased().hasSuffix($0) }) { return false }
        return true
    }

    static func reconcile(
        directory: URL,
        baseline: [String: MissionFileFingerprint],
        existing: [MissionArtifact],
        conversationID: UUID?,
        sourceTurnID: UUID?,
        missionRunID: UUID? = nil
    ) -> [MissionArtifact] {
        let current = snapshot(directory: directory)
        let registered = Set(existing.filter { $0.missionRunID == missionRunID }.map(\.relativePath))
        var added: [MissionArtifact] = []
        for (path, fingerprint) in current {
            guard !registered.contains(path) else { continue }
            if let before = baseline[path], before == fingerprint { continue }
            let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
            let category = category(relativePath: path, kind: ext)
            added.append(MissionArtifact(
                name: displayName(for: path),
                relativePath: path,
                kind: ext,
                missionRunID: missionRunID,
                size: fingerprint.size,
                conversationID: conversationID,
                sourceTurnID: sourceTurnID,
                isPrimary: isPrimary(relativePath: path, category: category),
                category: category,
                logicalPath: path
            ))
        }
        return sort(added)
    }
}

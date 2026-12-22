import Foundation

enum GlobalSearchKind: String, CaseIterable, Identifiable {
    case conversation, mission, paper, workflow, artifact, file

    var id: String { rawValue }
    var title: String {
        switch self {
        case .conversation: "对话"
        case .mission: "研究任务"
        case .paper: "论文"
        case .workflow: "工作流"
        case .artifact: "产物"
        case .file: "文件"
        }
    }

    var symbol: String {
        switch self {
        case .conversation: "bubble.left.and.text.bubble.right"
        case .mission: "target"
        case .paper: "doc.text"
        case .workflow: "point.3.connected.trianglepath.dotted"
        case .artifact: "shippingbox"
        case .file: "doc"
        }
    }
}

struct GlobalSearchResult: Identifiable, Equatable {
    let id: String
    let kind: GlobalSearchKind
    let objectID: UUID?
    let title: String
    let detail: String
    var fileURL: URL?
    var artifact: MissionArtifact?
    var missionDirectory: URL?
}

enum GlobalSearchModel {
    static let excludedDirectoryNames: Set<String> = [
        ".build", ".git", ".labcrew", ".codex", ".ssh", "DerivedData",
        "CodexRuntime", "Missions", "node_modules", ".venv", "venv",
        "__pycache__", "dist"
    ]

    static func search(
        query raw: String,
        conversations: [AgentConversation],
        missions: [ResearchMission],
        papers: [ResearchPaper],
        workflows: [ResearchWorkflow],
        workspaceRoot: URL?,
        includeFiles: Bool = true,
        limitPerGroup: Int = 30
    ) -> [GlobalSearchResult] {
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, limitPerGroup > 0 else { return [] }
        var groups: [[GlobalSearchResult]] = []

        var conversationResults: [GlobalSearchResult] = []
        for conversation in conversations {
            let messages = conversation.messages.suffix(300)
            let matching = messages.reversed().first { message in
                message.content.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
            if conversation.title.localizedCaseInsensitiveContains(query) || matching != nil {
                let snippet = matching?.content
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? "标题匹配"
                conversationResults.append(GlobalSearchResult(
                    id: "conversation:\(conversation.id)", kind: .conversation, objectID: conversation.id,
                    title: conversation.title, detail: String(snippet.prefix(180))
                ))
            }
        }
        groups.append(Array(conversationResults.prefix(limitPerGroup)))

        var missionResults: [GlobalSearchResult] = []
        for mission in missions {
            let text = mission.question + " " + mission.tasks.map(\.title).joined(separator: " ")
            guard text.localizedCaseInsensitiveContains(query) else { continue }
            missionResults.append(GlobalSearchResult(
                id: "mission:\(mission.id)", kind: .mission, objectID: mission.id,
                title: mission.question, detail: "\(mission.status.displayName) · \(mission.artifacts.count) 个产物"
            ))
        }
        groups.append(Array(missionResults.prefix(limitPerGroup)))

        let paperResults = papers.filter { paper in
            let text = [paper.title, paper.workingTitle, paper.field, paper.hypotheses.map(\.statement).joined(separator: " ")].joined(separator: " ")
            return text.localizedCaseInsensitiveContains(query)
        }.prefix(limitPerGroup).map { paper in
            GlobalSearchResult(
                id: "paper:\(paper.id)", kind: .paper, objectID: paper.id,
                title: paper.title.isEmpty ? "未命名论文" : paper.title,
                detail: "\(paper.currentStage.title) · \(paper.status.displayName)"
            )
        }
        groups.append(Array(paperResults))

        let workflowResults = workflows.filter { $0.name.localizedCaseInsensitiveContains(query) }
            .prefix(limitPerGroup).map { workflow in
                GlobalSearchResult(
                    id: "workflow:\(workflow.id)", kind: .workflow, objectID: workflow.id,
                    title: workflow.name, detail: "\(workflow.nodes.count) 个节点"
                )
            }
        groups.append(Array(workflowResults))

        var artifactResults: [GlobalSearchResult] = []
        for mission in missions {
            let directory = workspaceRoot?
                .appendingPathComponent("Missions", isDirectory: true)
                .appendingPathComponent(mission.id.uuidString, isDirectory: true)
            for artifact in mission.artifacts where artifact.name.localizedCaseInsensitiveContains(query) || artifact.relativePath.localizedCaseInsensitiveContains(query) {
                artifactResults.append(GlobalSearchResult(
                    id: "artifact:\(artifact.id)", kind: .artifact, objectID: mission.id,
                    title: artifact.name, detail: "\(mission.question) · \(artifact.relativePath)",
                    artifact: artifact, missionDirectory: directory
                ))
            }
        }
        groups.append(Array(artifactResults.prefix(limitPerGroup)))

        if includeFiles, let workspaceRoot {
            groups.append(searchFiles(query: query, root: workspaceRoot, limit: limitPerGroup))
        }

        return groups.flatMap { $0 }
    }

    /// HTML preview must not gain access to the whole workspace merely because
    /// a matching file was found there. Keep the established resource directory
    /// when possible; otherwise allow only the file's immediate directory.
    static func previewRoot(for url: URL, workspaceRoot: URL?) -> URL {
        let file = url.standardizedFileURL
        guard let root = workspaceRoot?.standardizedFileURL else {
            return file.deletingLastPathComponent()
        }
        let rootPath = root.path
        guard file.path.hasPrefix(rootPath + "/") else {
            return file.deletingLastPathComponent()
        }
        let relative = String(file.path.dropFirst(rootPath.count + 1))
        if let first = relative.split(separator: "/").first.map(String.init),
           ["Papers", "Datasets", "Artifacts", "Exports"].contains(first) {
            return root.appendingPathComponent(first, isDirectory: true)
        }
        return file.deletingLastPathComponent()
    }

    static func isSensitiveFileName(_ name: String) -> Bool {
        let lower = name.lowercased()
        if [".env", ".dev.vars", "credentials.json", "auth.json"].contains(lower) { return true }
        if lower.hasPrefix(".env.") { return true }
        let tokens = ["secret", "credential", "api-key", "apikey", "access-token", "private-key"]
        return tokens.contains { lower.contains($0) }
    }

    private static func searchFiles(query: String, root: URL, limit: Int) -> [GlobalSearchResult] {
        let fm = FileManager.default
        // /var is a symlink to /private/var on macOS. Enumerated URLs use the
        // resolved path, so relativize against the same representation.
        let root = root.resolvingSymlinksInPath().standardizedFileURL
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey],
            options: [.skipsPackageDescendants]
        ) else { return [] }
        var files: [GlobalSearchResult] = []
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            if values?.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            if excludedDirectoryNames.contains(url.lastPathComponent) {
                enumerator.skipDescendants()
                continue
            }
            guard values?.isRegularFile == true else { continue }
            let name = url.lastPathComponent
            guard !isSensitiveFileName(name),
                  name.localizedCaseInsensitiveContains(query) else { continue }
            let resolvedPath = url.resolvingSymlinksInPath().standardizedFileURL.path
            let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
            let relative: String
            if resolvedPath.hasPrefix(rootPath) {
                relative = String(resolvedPath.dropFirst(rootPath.count))
            } else {
                relative = url.lastPathComponent
            }
            files.append(GlobalSearchResult(
                id: "file:\(relative)", kind: .file,
                objectID: nil,
                title: name, detail: relative, fileURL: url
            ))
            if files.count >= limit { break }
        }
        return files
    }
}

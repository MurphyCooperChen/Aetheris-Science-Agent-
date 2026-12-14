import Foundation
import CryptoKit

// MARK: - File changes and approvals

struct AgentFileChange: Equatable, Codable, Identifiable {
    enum Operation: String, Codable {
        case create, update, delete
        /// Compatibility alias for callers using the approval-action name.
        static var write: Operation { .create }
        var title: String {
            switch self {
            case .create: "新建"
            case .update: "修改"
            case .delete: "删除"
            }
        }
    }

    var relativePath: String
    var operation: Operation
    var before: String
    var after: String
    var unifiedDiff: String
    var beforeSHA256: String?
    var afterSHA256: String?
    var isDestructive: Bool { operation == .delete }
    var id: String {
        "\(relativePath)|\(operation.rawValue)|\(beforeSHA256 ?? "")|\(afterSHA256 ?? "")"
    }
}

struct AgentWorkspaceToolProposal: Equatable {
    enum Kind: Equatable {
        case fileChange(AgentFileChange)
        case command(AgentCommandProposal)
    }

    let toolCallID: String
    let kind: Kind
    let summary: String
    let targetPath: String?
    var dangerous: Bool

    var auditAction: String {
        switch kind {
        case .fileChange(let change):
            switch change.operation {
            case .create: "workspace_create_approved"
            case .update: "workspace_update_approved"
            case .delete: "workspace_delete_approved"
            }
        case .command: "workspace_command_approved"
        }
    }

    var auditTitle: String {
        switch kind {
        case .fileChange(let change):
            switch change.operation {
            case .create: "写入工作区文件"
            case .update: "应用工作区补丁"
            case .delete: "删除工作区文件"
            }
        case .command: "执行受限命令"
        }
    }
}

extension AgentWorkspaceToolProposal {
    var reviewText: String {
        switch kind {
        case .fileChange(let change):
            return """
            \(change.operation.title)：\(change.relativePath)
            修改前 SHA-256：\(change.beforeSHA256 ?? "（新文件）")
            修改后 SHA-256：\(change.afterSHA256 ?? "（删除）")

            \(change.unifiedDiff)
            """
        case .command(let command):
            return """
            命令（argv，不经过 shell）：
            \(command.command.joined(separator: " "))

            工作目录：工作区根目录
            超时：\(Int(command.timeout)) 秒
            网络：禁止
            环境：最小固定环境；无密钥、无交互终端
            """
        }
    }
}

extension AgentWorkspaceToolProposal.Kind {
    var fileChangePath: String {
        if case .fileChange(let change) = self { return change.relativePath }
        return "workspace_file"
    }

    var command: AgentCommandProposal? {
        if case .command(let command) = self { return command }
        return nil
    }
}

struct AgentCommandProposal: Equatable {
    var command: [String]
    var workingDirectory: String
    var timeout: TimeInterval
    var networkAllowed: Bool
    var summary: String
}

struct AgentWorkspaceToolOutput {
    var result: ResearchToolResult
    var proposal: AgentWorkspaceToolProposal?
}

// MARK: - Workspace file tools

/// All paths are workspace-relative. No operation follows a symlink that
/// escapes the workspace, and internal stores are reserved for their own
/// versioned stores. Writes only produce proposals until Runtime commits them
/// after the existing conversation/tool/approval validation.
@MainActor
struct AgentWorkspaceTools {
    let rootURL: URL
    var writeGate: WorkspaceWriteGate?
    var maxReadBytes = 512_000
    var maxResults = 200

    static let reservedFiles: Set<String> = [
        "workspace.json", "agent-workspace.json", "papers.json", "missions.json",
        "workflows.json", "run-history.json", "recent-workspaces.json"
    ]
    static let reservedDirectories: Set<String> = [
        ".labcrew", "Papers", "Datasets", "Missions", "WorkflowRuns", "Runs"
    ]

    func listDirectory(arguments: [String: Any]) throws -> String {
        let directory = try resolveDirectory(arguments["path"] as? String ?? ".", mustExist: true)
        let values = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        )
        let rows = try values.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .prefix(maxResults)
            .map { url -> String in
                let resource = try url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .isSymbolicLinkKey])
                let suffix = resource.isDirectory == true ? "/" : ""
                let size = resource.fileSize.map { " · \($0) bytes" } ?? ""
                let link = resource.isSymbolicLink == true ? " · symlink" : ""
                return "- \(url.lastPathComponent)\(suffix)\(size)\(link)"
            }
        let relative = relativePath(directory)
        return "目录：\(relative)\n" + (rows.isEmpty ? "（空目录）" : rows.joined(separator: "\n"))
    }

    func readFile(arguments: [String: Any]) throws -> String {
        let file = try resolveFile(arguments["path"] as? String ?? "", mustExist: true)
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else { throw ResearchToolError.invalidArguments("只能读取普通文件") }
        let size = values.fileSize ?? 0
        guard size <= maxReadBytes else {
            return "文件 \(relativePath(file)) 大小 \(size) bytes，超过单次文本读取上限 \(maxReadBytes) bytes。请使用 grep 缩小范围，或让用户在应用内打开；未返回文件内容。"
        }
        let data = try Data(contentsOf: file)
        if isBinary(data) {
            return "文件 \(relativePath(file)) 是二进制文件（\(size) bytes，SHA-256 \(sha256(data))）。当前 read_file 只返回元数据，不会把二进制内容伪造成文本。"
        }
        guard let text = String(data: data, encoding: .utf8) else {
            return "文件 \(relativePath(file)) 不是 UTF-8 文本。仅返回元数据：\(size) bytes，SHA-256 \(sha256(data))。"
        }
        let startLine = max(1, arguments["start_line"] as? Int ?? 1)
        let maxLines = min(2_000, max(1, arguments["max_lines"] as? Int ?? 400))
        let lines = text.components(separatedBy: "\n")
        let start = startLine - 1
        guard start < lines.count else {
            return "\(relativePath(file)) 共 \(lines.count) 行；请求从第 \(startLine) 行开始，超出范围。"
        }
        let selected = lines[start..<min(lines.count, start + maxLines)]
        let numbered = selected.enumerated().map { index, line in
            String(format: "%6d\t%@", startLine + index, line)
        }.joined(separator: "\n")
        let endLine = startLine + selected.count - 1
        return "\(relativePath(file)) · 第 \(startLine)–\(endLine) 行 / 共 \(lines.count) 行\n\(numbered)"
    }

    func glob(arguments: [String: Any]) throws -> String {
        let pattern = arguments["pattern"] as? String ?? ""
        guard !pattern.isEmpty, pattern.count <= 500 else {
            throw ResearchToolError.invalidArguments("glob 的 pattern 不能为空且不得超过 500 字符")
        }
        let root = try resolveDirectory(arguments["path"] as? String ?? ".", mustExist: true)
        let regex = try globRegex(pattern)
        let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        )
        var matches: [String] = []
        while let url = enumerator?.nextObject() as? URL {
            try ensureNotEscaping(url)
            if url.hasDirectoryPath { continue }
            let relative = relativePath(url, relativeTo: root)
            if regex.firstMatch(in: relative, range: NSRange(relative.startIndex..., in: relative)) != nil {
                matches.append(relative)
                if matches.count >= maxResults { break }
            }
        }
        return matches.isEmpty ? "没有匹配 \(pattern) 的文件。" : matches.prefix(maxResults).joined(separator: "\n")
    }

    func grep(arguments: [String: Any]) throws -> String {
        let pattern = arguments["pattern"] as? String ?? ""
        guard !pattern.isEmpty, pattern.count <= 500 else {
            throw ResearchToolError.invalidArguments("grep 的 pattern 不能为空")
        }
        let root = try resolveDirectory(arguments["path"] as? String ?? ".", mustExist: true)
        let regex = try NSRegularExpression(pattern: pattern, options: [])
        let filePattern = arguments["glob"] as? String
        let fileRegex = try filePattern.map { try globRegex($0) }
        let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        )
        var output: [String] = []
        var filesSearched = 0
        while let url = enumerator?.nextObject() as? URL {
            try ensureNotEscaping(url)
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true, (values.fileSize ?? 0) <= maxReadBytes else { continue }
            let searchRelative = relativePath(url, relativeTo: root)
            if let fileRegex, fileRegex.firstMatch(in: searchRelative, range: NSRange(searchRelative.startIndex..., in: searchRelative)) == nil {
                continue
            }
            let relative = relativePath(url)
            guard let data = try? Data(contentsOf: url), !isBinary(data),
                  let text = String(data: data, encoding: .utf8) else { continue }
            filesSearched += 1
            for (index, line) in text.components(separatedBy: "\n").enumerated() {
                let range = NSRange(line.startIndex..., in: line)
                guard regex.firstMatch(in: line, range: range) != nil else { continue }
                output.append("\(relative):\(index + 1):\(line.prefix(500))")
                if output.count >= maxResults {
                    return output.joined(separator: "\n") + "\n[达到 \(maxResults) 条匹配上限，请缩小 pattern/path。]"
                }
            }
        }
        return output.isEmpty ? "在 \(filesSearched) 个文本文件中没有匹配。" : output.joined(separator: "\n")
    }

    func proposeWrite(path: String, content: String, callID: String) throws -> AgentWorkspaceToolProposal {
        let target = try resolveWritableFile(path, allowMissing: true)
        let before = (try? String(contentsOf: target, encoding: .utf8)) ?? ""
        let existed = FileManager.default.fileExists(atPath: target.path)
        if existed {
            let data = try Data(contentsOf: target)
            guard !isBinary(data) else { throw ResearchToolError.notAuthorized("不能用 write_file 覆盖二进制文件") }
        }
        let change = makeChange(path: relativePath(target), operation: existed ? .update : .create, before: before, after: content)
        return AgentWorkspaceToolProposal(
            toolCallID: callID,
            kind: .fileChange(change),
            summary: "\(change.operation.title) \(change.relativePath)（\(before.count) → \(content.count) 字符）",
            targetPath: change.relativePath,
            dangerous: false
        )
    }

    func proposePatch(path: String, patch: String, callID: String) throws -> AgentWorkspaceToolProposal {
        let target = try resolveWritableFile(path, allowMissing: false)
        let before = try String(contentsOf: target, encoding: .utf8)
        let after = try UnifiedPatchApplier.apply(patch, to: before, path: relativePath(target))
        guard after != before else { throw ResearchToolError.invalidArguments("补丁没有产生任何变化") }
        let change = makeChange(path: relativePath(target), operation: .update, before: before, after: after)
        return AgentWorkspaceToolProposal(
            toolCallID: callID, kind: .fileChange(change),
            summary: "应用补丁到 \(change.relativePath)", targetPath: change.relativePath, dangerous: false
        )
    }

    func proposeDelete(path: String, callID: String) throws -> AgentWorkspaceToolProposal {
        let target = try resolveWritableFile(path, allowMissing: false)
        let data = try Data(contentsOf: target)
        guard !isBinary(data), let before = String(data: data, encoding: .utf8) else {
            throw ResearchToolError.notAuthorized("二进制文件删除请在 Finder 中确认，当前工具只处理可预览文本")
        }
        let change = makeChange(path: relativePath(target), operation: .delete, before: before, after: "")
        return AgentWorkspaceToolProposal(
            toolCallID: callID, kind: .fileChange(change),
            summary: "删除 \(change.relativePath)；这是危险操作，需要二次确认",
            targetPath: change.relativePath, dangerous: true
        )
    }

    /// Re-hashes the approved before-content immediately before writing.
    func commit(_ change: AgentFileChange, approvalID: UUID) throws -> String {
        try ensureWorkspaceActive()
        let target = try resolveWritableFile(change.relativePath, allowMissing: change.operation == .create)
        let current = (try? Data(contentsOf: target)) ?? Data()
        let currentHash = current.isEmpty ? nil : sha256(current)
        guard currentHash == change.beforeSHA256 else {
            throw ResearchToolError.notAuthorized("文件在审批后已被外部修改；为避免覆盖，本次写入已中止，请重新读取并生成变更")
        }
        let fm = FileManager.default
        switch change.operation {
        case .delete:
            try fm.removeItem(at: target)
        case .create, .update:
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(change.after.utf8).write(to: target, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        }
        return "已按审批 \(approvalID.uuidString.prefix(8)) 完成 \(change.operation.title) \(change.relativePath)。"
    }

    // MARK: Path validation

    func resolveDirectory(_ reference: String, mustExist: Bool) throws -> URL {
        let root = rootURL.standardizedFileURL
        let url = URL(fileURLWithPath: reference, relativeTo: root).standardizedFileURL
        try ensureWithinRoot(url)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            if mustExist { throw ResearchToolError.invalidArguments("目录不存在：\(reference)") }
            return url
        }
        guard isDirectory.boolValue else { throw ResearchToolError.invalidArguments("不是目录：\(reference)") }
        try ensureNotEscaping(url)
        return url
    }

    private func resolveFile(_ reference: String, mustExist: Bool) throws -> URL {
        guard !reference.isEmpty else { throw ResearchToolError.invalidArguments("path 不能为空") }
        let url = try resolveDirectory(".", mustExist: true)
            .appendingPathComponent(reference).standardizedFileURL
        try ensureWithinRoot(url)
        if mustExist {
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw ResearchToolError.invalidArguments("文件不存在：\(reference)")
            }
            try ensureNotEscaping(url)
        }
        return url
    }

    private func resolveWritableFile(_ reference: String, allowMissing: Bool) throws -> URL {
        let normalized = reference.replacingOccurrences(of: "\\", with: "/")
        let parts = normalized.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !normalized.hasPrefix("/"), !parts.contains(".."), !parts.isEmpty,
              !parts.contains(where: { $0.isEmpty || $0 == "." }) else {
            throw ResearchToolError.notAuthorized("只允许工作区内的规范相对路径，禁止绝对路径、.. 和空路径段")
        }
        guard !Self.reservedFiles.contains(parts[0]),
              !Self.reservedDirectories.contains(parts[0]) else {
            throw ResearchToolError.notAuthorized("内部状态目录/文件只能由 Aetheris 的版本化 Store 修改，不能通过通用文件工具写入：\(parts[0])")
        }
        let target = try resolveFile(reference, mustExist: !allowMissing)
        if FileManager.default.fileExists(atPath: target.path) {
            try ensureNotEscaping(target)
        } else {
            try ensureParentNotEscaping(for: target)
        }
        try ensureWorkspaceActive()
        return target
    }

    private func ensureWithinRoot(_ url: URL) throws {
        let root = rootURL.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard path == root || path.hasPrefix(root + "/") else {
            throw ResearchToolError.notAuthorized("路径逃逸工作区，已拒绝：\(path)")
        }
    }

    private func ensureNotEscaping(_ url: URL) throws {
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        try ensureWithinRoot(resolved)
    }

    private func ensureParentNotEscaping(for url: URL) throws {
        var parent = url.deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: parent.path), parent.path != parent.deletingLastPathComponent().path {
            parent.deleteLastPathComponent()
        }
        try ensureNotEscaping(parent)
    }

    private func ensureWorkspaceActive() throws {
        // AgentRuntime performs the live gate check as well. This hook keeps
        // commits from being called by another owner without a root.
        guard !rootURL.path.isEmpty, writeGate?.isActive != false else { throw WorkspaceStoreError.inactive }
    }

    private func relativePath(_ url: URL, relativeTo base: URL? = nil) -> String {
        let root = (base ?? rootURL).standardizedFileURL.path
        let path = url.standardizedFileURL.path
        if path == root { return "." }
        return path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : url.lastPathComponent
    }

    private func makeChange(path: String, operation: AgentFileChange.Operation, before: String, after: String) -> AgentFileChange {
        let beforeData = Data(before.utf8)
        let afterData = Data(after.utf8)
        return AgentFileChange(
            relativePath: path,
            operation: operation,
            before: before,
            after: after,
            unifiedDiff: UnifiedPatchApplier.diff(path: path, before: before, after: after),
            beforeSHA256: before.isEmpty ? nil : sha256(beforeData),
            afterSHA256: after.isEmpty ? nil : sha256(afterData)
        )
    }

    private func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func isBinary(_ data: Data) -> Bool {
        data.prefix(8_192).contains(0)
    }

    private func globRegex(_ pattern: String) throws -> NSRegularExpression {
        var expression = "^"
        for scalar in pattern {
            switch scalar {
            case "*": expression += "[^/]*"
            case "?": expression += "[^/]"
            case "[": expression += "["
            case "]": expression += "]"
            case ".", "+", "(", ")", "{", "}", "^", "$", "|", "\\":
                expression += "\\" + String(scalar)
            default: expression.append(scalar)
            }
        }
        expression += "$"
        return try NSRegularExpression(pattern: expression)
    }
}

// MARK: - Unified diff / patch

enum UnifiedPatchApplier {
    static func diff(path: String, before: String, after: String) -> String {
        let oldLines = before.components(separatedBy: "\n")
        let newLines = after.components(separatedBy: "\n")
        let common = longestCommonSubsequence(oldLines, newLines)
        var lines = ["--- a/\(path)", "+++ b/\(path)", "@@"]
        var oldIndex = 0, newIndex = 0
        for match in common {
            while oldIndex < match.0 {
                lines.append("-\(oldLines[oldIndex])"); oldIndex += 1
            }
            while newIndex < match.1 {
                lines.append("+\(newLines[newIndex])"); newIndex += 1
            }
            lines.append(" \(oldLines[match.0])")
            oldIndex += 1; newIndex += 1
        }
        while oldIndex < oldLines.count { lines.append("-\(oldLines[oldIndex])"); oldIndex += 1 }
        while newIndex < newLines.count { lines.append("+\(newLines[newIndex])"); newIndex += 1 }
        if lines.count == 3 { lines.append("（无文本差异）") }
        return lines.joined(separator: "\n")
    }

    /// Supports the concise @@ hunk subset emitted by common coding agents.
    /// Each hunk must match its context and removed lines exactly once at or
    /// after the previous hunk; fuzzy offsets and context-free global replacement
    /// are intentionally rejected.
    static func apply(_ patch: String, to source: String, path: String) throws -> String {
        let patchLines = patch.components(separatedBy: "\n")
        guard patchLines.contains(where: { $0.hasPrefix("@@") }) else {
            throw ResearchToolError.invalidArguments("apply_patch 需要至少一个 @@ 片段")
        }
        var sourceLines = source.components(separatedBy: "\n")
        var hunks: [[String]] = []
        var current: [String]?
        for line in patchLines {
            if line.hasPrefix("@@") {
                if let current { hunks.append(current) }
                current = []
            } else if current != nil {
                if line.hasPrefix("--- ") || line.hasPrefix("+++ ") { continue }
                current?.append(line)
            }
        }
        if let current { hunks.append(current) }
        var searchStart = 0
        for hunk in hunks {
            let old = hunk.filter { $0.hasPrefix(" ") || $0.hasPrefix("-") }.map { String($0.dropFirst()) }
            let replacement = hunk.filter { $0.hasPrefix(" ") || $0.hasPrefix("+") }.map { String($0.dropFirst()) }
            guard !old.isEmpty else { throw ResearchToolError.invalidArguments("空的补丁片段不能安全定位") }
            var found: Int?
            if searchStart <= sourceLines.count - old.count {
                for index in searchStart...(sourceLines.count - old.count) where Array(sourceLines[index..<index + old.count]) == old {
                    found = index
                    break
                }
            }
            guard let index = found else {
                throw ResearchToolError.invalidArguments("补丁上下文与 \(path) 当前内容不匹配；请重新 read_file 后生成精确补丁")
            }
            sourceLines.replaceSubrange(index..<index + old.count, with: replacement)
            searchStart = index + replacement.count
        }
        return sourceLines.joined(separator: "\n")
    }

    private static func longestCommonSubsequence(_ a: [String], _ b: [String]) -> [(Int, Int)] {
        guard a.count <= 4_000, b.count <= 4_000 else { return [] }
        var lengths = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                lengths[i][j] = a[i] == b[j] ? lengths[i + 1][j + 1] + 1 : max(lengths[i + 1][j], lengths[i][j + 1])
            }
        }
        var result: [(Int, Int)] = []
        var i = 0, j = 0
        while i < a.count, j < b.count {
            if a[i] == b[j] { result.append((i, j)); i += 1; j += 1 }
            else if lengths[i + 1][j] >= lengths[i][j + 1] { i += 1 }
            else { j += 1 }
        }
        return result
    }
}

import Foundation

/// 不持有审批状态、可在后台并发执行的工作区只读接口。
/// 所有路径仍逐次 realpath 校验，不因为“只读”允许逃逸或读取保留 Store 之外的位置。
struct AgentWorkspaceReadTools: Sendable {
    let rootURL: URL
    var maxReadBytes: Int = 512_000
    var maxResults: Int = AgentToolCatalog.maximumSearchResults

    func listDirectory(arguments: [String: Any]) throws -> String {
        let directory = try resolveDirectory(arguments["path"] as? String ?? ".", mustExist: true)
        let values = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        )
        let sorted = values.sorted { lhs, rhs in
            let lhsName = (try? lhs.resourceValues(forKeys: [.nameKey]).name) ?? lhs.lastPathComponent
            let rhsName = (try? rhs.resourceValues(forKeys: [.nameKey]).name) ?? rhs.lastPathComponent
            return lhsName.localizedStandardCompare(rhsName) == .orderedAscending
        }
        let rows = try sorted.prefix(maxResults).map { url -> String in
            let resource = try url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .isSymbolicLinkKey])
            let suffix = resource.isDirectory == true ? "/" : ""
            let size = resource.fileSize.map { " · \($0) bytes" } ?? ""
            let link = resource.isSymbolicLink == true ? " · symlink" : ""
            return "- \(url.lastPathComponent)\(suffix)\(size)\(link)"
        }
        let relative = relativePath(directory)
        let omission = sorted.count > maxResults
            ? "\n[仅显示前 \(maxResults) 项，共 \(sorted.count) 项；请用 path 进入子目录。]"
            : ""
        return "目录：\(relative)\n" + (rows.isEmpty ? "（空目录）" : rows.joined(separator: "\n")) + omission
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
            return "文件 \(relativePath(file)) 是二进制文件（\(size) bytes）。read_file 只返回元数据，不会把二进制内容伪造成文本。"
        }
        guard let text = String(data: data, encoding: .utf8) else {
            return "文件 \(relativePath(file)) 不是 UTF-8 文本。仅返回元数据：\(size) bytes。"
        }
        let startLine = max(1, arguments["start_line"] as? Int ?? 1)
        let maxLines = min(2_000, max(1, arguments["max_lines"] as? Int ?? 400))
        let lines = text.components(separatedBy: "\n")
        let start = startLine - 1
        guard start < lines.count else {
            return AgentObservationBudget.outOfRange(kind: "起始行", requested: startLine, total: lines.count, unit: "行")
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
        if matches.isEmpty {
            return AgentObservationBudget.emptyState("没有匹配 \(pattern) 的文件")
        }
        return matches.joined(separator: "\n")
            + (matches.count >= maxResults ? "\n[达到 \(maxResults) 条匹配上限，可能还有更多结果；请细化 pattern/path。]" : "")
    }

    func grep(arguments: [String: Any]) throws -> String {
        let pattern = arguments["pattern"] as? String ?? ""
        guard !pattern.isEmpty, pattern.count <= 500 else {
            throw ResearchToolError.invalidArguments("grep 的 pattern 不能为空")
        }
        let root = try resolveDirectory(arguments["path"] as? String ?? ".", mustExist: true)
        let regex = try NSRegularExpression(pattern: pattern)
        let fileRegex = try (arguments["glob"] as? String).map { try globRegex($0) }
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
                    return output.joined(separator: "\n") + "\n[达到 \(maxResults) 条匹配上限，可能还有更多结果；请缩小 pattern/path。]"
                }
            }
        }
        return output.isEmpty
            ? AgentObservationBudget.emptyState("在 \(filesSearched) 个文本文件中没有匹配；二进制和超过 \(maxReadBytes) bytes 的文件未纳入搜索")
            : output.joined(separator: "\n")
    }

    private func resolveDirectory(_ reference: String, mustExist: Bool) throws -> URL {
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

    private func ensureWithinRoot(_ url: URL) throws {
        let root = rootURL.resolvingSymlinksInPath().standardizedFileURL.path
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        guard path == root || path.hasPrefix(root + "/") else {
            throw ResearchToolError.notAuthorized("路径逃逸工作区，已拒绝：\(path)")
        }
        // MCP/通用只读同样不能直接读取内部账号、会话与密钥文件。
        let relative = path == root ? "" : String(path.dropFirst(root.count + 1))
        let first = relative.split(separator: "/").first.map(String.init) ?? ""
        let reservedFiles: Set<String> = [
            "agent-workspace.json", "papers.json", "missions.json",
            "workflows.json", "run-history.json", "recent-workspaces.json",
            "account-session", "cloud-session", "credentials.json"
        ]
        let reservedDirectories: Set<String> = [
            ".aetheris", ".ssh", "Secrets", "CloudSession"
        ]
        if reservedFiles.contains(first) || reservedDirectories.contains(first) {
            throw ResearchToolError.notAuthorized("内部账号、会话与状态文件不能通过通用只读工具访问：\(first)")
        }
    }

    private func ensureNotEscaping(_ url: URL) throws {
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        try ensureWithinRoot(resolved)
    }

    private func relativePath(_ url: URL, relativeTo base: URL? = nil) -> String {
        let root = (base ?? rootURL).standardizedFileURL.path
        let path = url.standardizedFileURL.path
        if path == root { return "." }
        return path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : url.lastPathComponent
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

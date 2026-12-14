import Foundation

struct MissionFileNode: Identifiable, Equatable {
    let id: String
    let name: String
    let relativePath: String
    let isDirectory: Bool
    let size: Int?
    let modifiedAt: Date?
    var children: [MissionFileNode] = []

    var fileExtension: String {
        URL(fileURLWithPath: name).pathExtension.lowercased()
    }
}

struct MissionFileBrowserSnapshot: Equatable {
    var nodes: [MissionFileNode] = []
    var fileCount = 0
    var truncated = false
    var errorMessage: String?

    func flatten(query: String = "") -> [MissionFileNode] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Self.flatten(nodes) }
        return Self.flatten(nodes).filter { node in
            !node.isDirectory && (
                node.name.localizedCaseInsensitiveContains(trimmed)
                || node.relativePath.localizedCaseInsensitiveContains(trimmed)
            )
        }
    }

    private static func flatten(_ nodes: [MissionFileNode]) -> [MissionFileNode] {
        nodes.flatMap { node in
            [node] + flatten(node.children)
        }
    }
}

enum MissionFileBrowserLoader {
    static let fileLimit = 5_000

    static func load(root: URL, fileManager: FileManager = .default) -> MissionFileBrowserSnapshot {
        // Foundation represents temporary directories as /var/... while
        // resolving symlinks yields /private/var/... . Normalize the root once
        // so descendant-relative path comparisons use the same representation.
        // Child symlinks remain skipped below and are never traversed/read.
        let root = root.standardizedFileURL.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return MissionFileBrowserSnapshot(errorMessage: "任务目录不存在或已被移动。")
        }
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey, .nameKey],
            options: [.skipsPackageDescendants]
        ) else {
            return MissionFileBrowserSnapshot(errorMessage: "无法读取任务目录。")
        }

        var entries: [(parent: String, node: MissionFileNode)] = []
        var count = 0
        var truncated = false
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
            if values?.isSymbolicLink == true {
                if values?.isDirectory == true { enumerator.skipDescendants() }
                continue
            }
            let relative = url.standardizedFileURL.path.replacingOccurrences(of: root.path + "/", with: "")
            guard !relative.isEmpty, !relative.split(separator: "/").contains("..") else { continue }
            let isDir = values?.isDirectory == true
            if !isDir {
                guard values?.isRegularFile == true else { continue }
                count += 1
                if count > fileLimit {
                    truncated = true
                    enumerator.skipDescendants()
                    break
                }
            }
            let parent = URL(fileURLWithPath: relative).deletingLastPathComponent().relativePath
            let normalizedParent = parent == "." ? "" : parent
            entries.append((normalizedParent, MissionFileNode(
                id: relative,
                name: url.lastPathComponent,
                relativePath: relative,
                isDirectory: isDir,
                size: values?.fileSize,
                modifiedAt: values?.contentModificationDate
            )))
        }

        var childrenByParent: [String: [MissionFileNode]] = [:]
        for entry in entries { childrenByParent[entry.parent, default: []].append(entry.node) }
        func build(_ parent: String) -> [MissionFileNode] {
            (childrenByParent[parent] ?? []).sorted { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }.map { node in
                var copy = node
                if node.isDirectory { copy.children = build(node.relativePath) }
                return copy
            }
        }
        return MissionFileBrowserSnapshot(
            nodes: build(""),
            fileCount: min(count, fileLimit),
            truncated: truncated,
            errorMessage: nil
        )
    }

    static func url(for node: MissionFileNode, root: URL) -> URL? {
        MissionArtifactLibrary.secureURL(relativePath: node.relativePath, directory: root)
    }
}

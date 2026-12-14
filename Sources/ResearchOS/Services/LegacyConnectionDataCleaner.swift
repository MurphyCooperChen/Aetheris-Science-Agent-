import Foundation
import Darwin

struct LegacyConnectionDataItem: Identifiable, Equatable {
    let id: String
    let directoryName: String
    let url: URL
    let fileCount: Int
    let byteCount: Int64

    var summary: String {
        "\(directoryName)/control-plane · \(fileCount) 个文件 · \(ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file))"
    }
}

enum LegacyConnectionDataCleanerError: LocalizedError {
    case invalidPath
    case unsafeDirectory
    case deletionFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidPath: "旧连接数据路径无效。"
        case .unsafeDirectory: "旧连接数据目录是链接、已被替换或不在允许的 App 数据目录内，已停止清理。"
        case .deletionFailed(let message): "旧连接数据清理未完成：\(message)"
        }
    }
}

/// Discovers and removes only the legacy Node control-plane directory. Router
/// files lived on the router and are intentionally outside this local cleaner.
enum LegacyConnectionDataCleaner {
    static let allowedDataDirectoryNames = ["Aetheris", "LabCrew", "ResearchOS"]
    static let directoryName = "control-plane"

    static func preview(applicationSupportDirectory: URL? = nil) -> [LegacyConnectionDataItem] {
        let support = applicationSupportDirectory ?? defaultApplicationSupport()
        var items: [LegacyConnectionDataItem] = []
        for name in allowedDataDirectoryNames {
            let directory = support
                .appendingPathComponent(name, isDirectory: true)
                .appendingPathComponent(directoryName, isDirectory: true)
            guard isSafeDirectory(directory, expectedDataDirectory: name, support: support) else { continue }
            let stats = directoryStats(directory)
            items.append(LegacyConnectionDataItem(
                id: name,
                directoryName: name,
                url: directory,
                fileCount: stats.files,
                byteCount: stats.bytes
            ))
        }
        return items.sorted { $0.directoryName < $1.directoryName }
    }

    /// The caller must present the exact preview and obtain explicit approval.
    /// Re-discovery here prevents a stale preview from authorizing another path.
    static func remove(_ item: LegacyConnectionDataItem, applicationSupportDirectory: URL? = nil) throws {
        let support = applicationSupportDirectory ?? defaultApplicationSupport()
        guard allowedDataDirectoryNames.contains(item.directoryName),
              item.url == support.appendingPathComponent(item.directoryName, isDirectory: true)
                  .appendingPathComponent(directoryName, isDirectory: true) else {
            throw LegacyConnectionDataCleanerError.invalidPath
        }
        guard isSafeDirectory(item.url, expectedDataDirectory: item.directoryName, support: support) else {
            throw LegacyConnectionDataCleanerError.unsafeDirectory
        }

        let quarantine = item.url.deletingLastPathComponent()
            .appendingPathComponent(".control-plane.cleanup-\(UUID().uuidString)", isDirectory: true)
        // rename is atomic within the parent. If the original was replaced after
        // validation, the worst case is quarantining that entry, not following a
        // symlink or recursively deleting an arbitrary target. The parent is
        // expected to be user-only; callers still surface any removal failure.
        guard rename(item.url.path, quarantine.path) == 0 else {
            throw LegacyConnectionDataCleanerError.deletionFailed(String(cString: strerror(errno)))
        }
        do {
            try FileManager.default.removeItem(at: quarantine)
        } catch {
            throw LegacyConnectionDataCleanerError.deletionFailed(
                "目录已隔离为 \(quarantine.lastPathComponent)，但未能完全删除：\(error.localizedDescription)"
            )
        }
    }

    private static func defaultApplicationSupport() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    private static func isSafeDirectory(_ url: URL, expectedDataDirectory: String, support: URL) -> Bool {
        let path = url.path
        var status = stat()
        guard lstat(path, &status) == 0,
              (status.st_mode & S_IFMT) == S_IFDIR,
              (status.st_mode & S_IFLNK) == 0 else { return false }
        guard let resolved = realpath(path, nil) else { return false }
        defer { free(resolved) }
        let resolvedPath = String(cString: resolved)
        let expected = support
            .appendingPathComponent(expectedDataDirectory, isDirectory: true)
            .appendingPathComponent(directoryName, isDirectory: true)
            .standardizedFileURL.path
        guard let expectedResolved = realpath(expected, nil) else { return false }
        defer { free(expectedResolved) }
        return resolvedPath == String(cString: expectedResolved)
    }

    private static func directoryStats(_ directory: URL) -> (files: Int, bytes: Int64) {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsPackageDescendants]
        ) else { return (0, 0) }
        var files = 0
        var bytes: Int64 = 0
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else { continue }
            files += 1
            bytes += Int64(values.fileSize ?? 0)
        }
        return (files, bytes)
    }
}

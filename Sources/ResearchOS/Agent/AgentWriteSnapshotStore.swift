import Foundation
import CryptoKit

struct AgentWriteSnapshot: Identifiable, Codable, Equatable {
    var id: UUID
    var relativePath: String
    var beforeSHA256: String?
    var afterSHA256: String?
    var createdAt: Date
    var toolCallID: String?
    var byteCount: Int
}

enum AgentWriteSnapshotError: LocalizedError, Equatable {
    case invalidPath
    case fileTooLarge
    case notText
    case hashMismatch
    case snapshotMissing
    case unsafeStorage

    var errorDescription: String? {
        switch self {
        case .invalidPath: "快照路径无效。"
        case .fileTooLarge: "文件超过 2 MB，未创建自动写入快照。"
        case .notText: "仅普通文本可创建自动写入快照。"
        case .hashMismatch: "目标文件在快照后又发生变化；为避免覆盖新改动，已停止恢复。"
        case .snapshotMissing: "找不到快照原文。"
        case .unsafeStorage: "快照存储目录不安全。"
        }
    }
}

/// Protected recovery copies for automatic workspace text edits. This store
/// lives under `.labcrew`, which generic Agent file tools cannot write.
@MainActor
final class AgentWriteSnapshotStore {
    static let maximumFileBytes = 2 * 1024 * 1024
    static let maximumSnapshotCount = 50
    static let maximumTotalBytes = 50 * 1024 * 1024

    private let rootURL: URL
    private let directoryURL: URL
    private let fileManager = FileManager.default

    init(supportDirectory: URL) {
        rootURL = supportDirectory
        directoryURL = supportDirectory
            .appendingPathComponent(".labcrew", isDirectory: true)
            .appendingPathComponent("agent-write-snapshots", isDirectory: true)
    }

    func snapshots() -> [AgentWriteSnapshot] {
        let urls = (try? fileManager.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil)) ?? []
        return urls.compactMap { url in
            guard url.pathExtension == "json",
                  let data = try? Data(contentsOf: url),
                  let record = try? JSONDecoder.snapshots.decode(AgentWriteSnapshot.self, from: data) else { return nil }
            return record
        }.sorted { $0.createdAt > $1.createdAt }
    }

    @discardableResult
    func createSnapshot(for change: AgentFileChange, toolCallID: String?) throws -> AgentWriteSnapshot {
        guard change.operation == .update else {
            throw AgentWriteSnapshotError.invalidPath
        }
        let relativePath = try safeRelativePath(change.relativePath)
        let target = rootURL.appendingPathComponent(relativePath)
        let data = try Data(contentsOf: target)
        guard data.count <= Self.maximumFileBytes else { throw AgentWriteSnapshotError.fileTooLarge }
        guard let before = String(data: data, encoding: .utf8) else { throw AgentWriteSnapshotError.notText }
        let currentHash = Self.sha256(data)
        if let expected = change.beforeSHA256, expected != currentHash {
            throw AgentWriteSnapshotError.hashMismatch
        }
        guard before == change.before else { throw AgentWriteSnapshotError.hashMismatch }
        try prepareDirectory()

        let id = UUID()
        let record = AgentWriteSnapshot(
            id: id,
            relativePath: relativePath,
            beforeSHA256: currentHash,
            afterSHA256: change.afterSHA256,
            createdAt: Date(),
            toolCallID: toolCallID,
            byteCount: data.count
        )
        let blobURL = directoryURL.appendingPathComponent("\(id.uuidString).before")
        try data.write(to: blobURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: blobURL.path)
        let metadataURL = directoryURL.appendingPathComponent("\(id.uuidString).json")
        try JSONEncoder.snapshots.encode(record).write(to: metadataURL, options: .atomic)
        try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: metadataURL.path)
        pruneIfNeeded()
        return record
    }

    /// Restore only when the current file still matches the post-edit hash.
    func restore(_ snapshot: AgentWriteSnapshot) throws {
        let relativePath = try safeRelativePath(snapshot.relativePath)
        let target = rootURL.appendingPathComponent(relativePath)
        let current = try Data(contentsOf: target)
        if let after = snapshot.afterSHA256, Self.sha256(current) != after {
            throw AgentWriteSnapshotError.hashMismatch
        }
        let blobURL = directoryURL.appendingPathComponent("\(snapshot.id.uuidString).before")
        guard let original = try? Data(contentsOf: blobURL) else {
            throw AgentWriteSnapshotError.snapshotMissing
        }
        if let before = snapshot.beforeSHA256, Self.sha256(original) != before {
            throw AgentWriteSnapshotError.hashMismatch
        }
        try original.write(to: target, options: .atomic)
    }

    private func prepareDirectory() throws {
        let root = rootURL.standardizedFileURL.resolvingSymlinksInPath()
        let labcrew = root.appendingPathComponent(".labcrew", isDirectory: true)
        for directory in [labcrew, directoryURL] {
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: directory.path, isDirectory: &isDirectory) {
                guard isDirectory.boolValue else { throw AgentWriteSnapshotError.unsafeStorage }
                let attributes = try? fileManager.attributesOfItem(atPath: directory.path)
                guard attributes?[.type] as? FileAttributeType == .typeDirectory else {
                    throw AgentWriteSnapshotError.unsafeStorage
                }
                let resolved = directory.resolvingSymlinksInPath().standardizedFileURL.path
                guard resolved == root.path || resolved.hasPrefix(root.path + "/") else {
                    throw AgentWriteSnapshotError.unsafeStorage
                }
            } else {
                try fileManager.createDirectory(at: directory, withIntermediateDirectories: false)
            }
        }
        try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directoryURL.path)
    }

    private func safeRelativePath(_ path: String) throws -> String {
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        let parts = normalized.split(separator: "/", omittingEmptySubsequences: false)
        guard !normalized.hasPrefix("/"), !parts.contains(".."),
              !parts.isEmpty, !parts.contains(where: { $0.isEmpty || $0 == "." }) else {
            throw AgentWriteSnapshotError.invalidPath
        }
        return parts.map(String.init).joined(separator: "/")
    }

    private func pruneIfNeeded() {
        var records = snapshots().sorted {
            if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
            let lhsAttributes = try? fileManager.attributesOfItem(atPath: directoryURL.appendingPathComponent("\($0.id.uuidString).json").path)
            let rhsAttributes = try? fileManager.attributesOfItem(atPath: directoryURL.appendingPathComponent("\($1.id.uuidString).json").path)
            let lhsDate = lhsAttributes?[.creationDate] as? Date
            let rhsDate = rhsAttributes?[.creationDate] as? Date
            if let lhsDate, let rhsDate, lhsDate != rhsDate { return lhsDate < rhsDate }
            return $0.id.uuidString < $1.id.uuidString
        }
        var total = records.reduce(0) { $0 + $1.byteCount }
        while records.count > Self.maximumSnapshotCount || total > Self.maximumTotalBytes {
            guard let oldest = records.first else { break }
            try? fileManager.removeItem(at: directoryURL.appendingPathComponent("\(oldest.id.uuidString).before"))
            try? fileManager.removeItem(at: directoryURL.appendingPathComponent("\(oldest.id.uuidString).json"))
            total -= oldest.byteCount
            records.removeFirst()
        }
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

private extension JSONEncoder {
    static var snapshots: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(AgentWriteSnapshotDateCoding.fractional.string(from: date))
        }
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}

private extension JSONDecoder {
    static var snapshots: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            if let date = AgentWriteSnapshotDateCoding.fractional.date(from: value) { return date }
            if let date = AgentWriteSnapshotDateCoding.legacy.date(from: value) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid snapshot date")
        }
        return decoder
    }
}

private enum AgentWriteSnapshotDateCoding {
    static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    static let legacy: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
}

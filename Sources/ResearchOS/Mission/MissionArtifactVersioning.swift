import Foundation
import CryptoKit

enum MissionArtifactVersionError: LocalizedError, Equatable {
    case invalidLogicalPath
    case sourceMissing
    case destinationExists
    case readFailed
    case frozenOrProtected

    var errorDescription: String? {
        switch self {
        case .invalidLogicalPath: "产物路径无效或超出任务目录。"
        case .sourceMissing: "要恢复的版本文件已不存在。"
        case .destinationExists: "新的版本文件已存在，已停止覆盖。"
        case .readFailed: "无法读取或校验待恢复文件。"
        case .frozenOrProtected: "冻结、原始数据或证据文件不能通过版本回滚覆盖。"
        }
    }
}

struct MissionArtifactRestoreResult: Equatable {
    let artifact: MissionArtifact
    let relativePath: String
}

struct MissionArtifactVersionRequest: Identifiable, Equatable {
    var id: UUID { artifact.id }
    let mission: ResearchMission
    let artifact: MissionArtifact
}

struct MissionArtifactVersionComparison: Equatable {
    var previousText: String
    var currentText: String
    var addedLines: Int
    var removedLines: Int
    var previousLabel: String
    var currentLabel: String
}

enum MissionArtifactVersioning {
    private static let textExtensions: Set<String> = [
        "md", "txt", "json", "jsonl", "csv", "tsv", "py", "swift", "js", "ts",
        "sh", "tex", "html", "htm", "css", "yml", "yaml", "xml", "log", "r", "m"
    ]

    static func compare(
        previous: MissionArtifact,
        current: MissionArtifact,
        directory: URL,
        maxBytes: Int = 1_048_576
    ) throws -> MissionArtifactVersionComparison {
        guard textExtensions.contains(URL(fileURLWithPath: previous.relativePath).pathExtension.lowercased()),
              textExtensions.contains(URL(fileURLWithPath: current.relativePath).pathExtension.lowercased()) else {
            throw MissionArtifactVersionError.readFailed
        }
        guard let previousURL = MissionArtifactLibrary.secureURL(relativePath: previous.relativePath, directory: directory),
              let currentURL = MissionArtifactLibrary.secureURL(relativePath: current.relativePath, directory: directory),
              let previousData = try? Data(contentsOf: previousURL),
              let currentData = try? Data(contentsOf: currentURL),
              previousData.count <= maxBytes, currentData.count <= maxBytes,
              let previousText = String(data: previousData, encoding: .utf8),
              let currentText = String(data: currentData, encoding: .utf8) else {
            throw MissionArtifactVersionError.readFailed
        }
        let oldLines = previousText.components(separatedBy: .newlines)
        let newLines = currentText.components(separatedBy: .newlines)
        let difference = newLines.difference(from: oldLines)
        var inserted = 0, removed = 0
        for change in difference {
            switch change {
            case .insert: inserted += 1
            case .remove: removed += 1
            }
        }
        return MissionArtifactVersionComparison(
            previousText: previousText,
            currentText: currentText,
            addedLines: inserted,
            removedLines: removed,
            previousLabel: previous.relativePath,
            currentLabel: current.relativePath
        )
    }

    /// Creates a new file instead of overwriting any historical artifact. The
    /// new record points at the source version and retains the logical path.
    static func restore(
        _ source: MissionArtifact,
        in mission: inout ResearchMission,
        directory: URL,
        reason: String,
        actor: String = "作者",
        now: Date = Date(),
        fileManager: FileManager = .default
    ) throws -> MissionArtifactRestoreResult {
        let trimmedReason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedReason.count >= 2 else { throw MissionArtifactVersionError.readFailed }
        let logical = source.logicalPath ?? source.relativePath
        guard isMutableDeliverable(logical, category: source.category) else {
            throw MissionArtifactVersionError.frozenOrProtected
        }
        guard let sourceURL = MissionArtifactLibrary.secureURL(relativePath: source.relativePath, directory: directory),
              fileManager.fileExists(atPath: sourceURL.path) else {
            throw MissionArtifactVersionError.sourceMissing
        }
        let destinationRelative = nextVersionPath(for: logical, in: mission, directory: directory, fileManager: fileManager)
        guard let destinationURL = MissionArtifactLibrary.secureURL(relativePath: destinationRelative, directory: directory) else {
            throw MissionArtifactVersionError.invalidLogicalPath
        }
        let data: Data
        do { data = try Data(contentsOf: sourceURL) } catch { throw MissionArtifactVersionError.readFailed }
        do {
            try fileManager.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: destinationURL, options: [.atomic])
        } catch {
            throw MissionArtifactVersionError.readFailed
        }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let artifact = MissionArtifact(
            name: source.name,
            relativePath: destinationRelative,
            kind: source.kind,
            taskID: source.taskID,
            missionRunID: mission.lastRunID,
            size: data.count,
            sha256: digest,
            createdAt: now,
            conversationID: source.conversationID,
            sourceTurnID: source.sourceTurnID,
            sourceMessageID: source.sourceMessageID,
            isPrimary: source.isPrimary,
            category: source.category,
            logicalPath: logical,
            restoredFromVersionID: source.id
        )
        mission.artifacts.append(artifact)
        mission.events.append(MissionEvent(
            date: now,
            kind: "artifact_version_restored",
            title: "已创建恢复版本：\(source.name)",
            // Reason and actor are user-authored. Never embed arbitrary paths
            // or pasted credentials in the audit stream.
            detail: "操作者：\(actor)；原因：\(trimmedReason.prefix(500))；来源版本：\(source.id.uuidString.prefix(8))；新版本：\(destinationRelative)",
            taskID: source.taskID
        ))
        return MissionArtifactRestoreResult(artifact: artifact, relativePath: destinationRelative)
    }

    /// Copies current-path deliverables before a new run can overwrite them.
    /// The existing record is pointed at the immutable archive; if the run
    /// leaves the original bytes untouched, finishRunSnapshots reverts it.
    static func beginRunSnapshots(
        mission: inout ResearchMission,
        directory: URL,
        runID: UUID,
        fileManager: FileManager = .default
    ) -> [UUID: String] {
        var snapshots: [UUID: String] = [:]
        var skippedTooLarge: [String] = []
        for index in mission.artifacts.indices {
            let artifact = mission.artifacts[index]
            let logical = artifact.logicalPath ?? artifact.relativePath
            guard artifact.relativePath == logical,
                  isMutableDeliverable(logical, category: artifact.category),
                  let source = MissionArtifactLibrary.secureURL(relativePath: logical, directory: directory),
                  let values = try? source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true else { continue }
            guard (values.fileSize ?? 0) <= 20_000_000 else {
                // Large deliverables (exports, image sets) skip archiving; the
                // run may overwrite them. Never do that silently — record it so
                // the version panel's missing history is explainable.
                skippedTooLarge.append(logical)
                continue
            }
            let ext = source.pathExtension
            let archive = "versions/\(runID.uuidString)/\(artifact.id.uuidString)\(ext.isEmpty ? "" : "." + ext)"
            guard let destination = MissionArtifactLibrary.secureURL(relativePath: archive, directory: directory) else { continue }
            do {
                try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fileManager.fileExists(atPath: destination.path) {
                    try fileManager.removeItem(at: destination)
                }
                try fileManager.copyItem(at: source, to: destination)
                mission.artifacts[index].relativePath = archive
                snapshots[artifact.id] = archive
            } catch {
                // If archiving fails, leave the original linkage untouched and
                // continue the run rather than blocking all research.
                try? fileManager.removeItem(at: destination)
            }
        }
        if !skippedTooLarge.isEmpty {
            mission.events.append(MissionEvent(
                kind: "snapshot_skipped_too_large",
                title: "部分产物未做运行前快照",
                detail: "以下交付物超过 20 MB 快照上限，本轮运行若改写同路径将不保留旧版本："
                    + skippedTooLarge.prefix(10).joined(separator: "、"),
                taskID: nil
            ))
            if mission.events.count > 2_000 {
                mission.events.removeFirst(mission.events.count - 2_000)
            }
        }
        return snapshots
    }

    static func finishRunSnapshots(
        mission: inout ResearchMission,
        directory: URL,
        snapshots: [UUID: String],
        fileManager: FileManager = .default
    ) {
        for (artifactID, archivePath) in snapshots {
            guard let index = mission.artifacts.firstIndex(where: { $0.id == artifactID }),
                  let archived = MissionArtifactLibrary.secureURL(relativePath: archivePath, directory: directory) else { continue }
            let logical = mission.artifacts[index].logicalPath ?? mission.artifacts[index].relativePath
            let original = MissionArtifactLibrary.secureURL(relativePath: logical, directory: directory)
            if let original,
               let originalData = try? Data(contentsOf: original),
               let archivedData = try? Data(contentsOf: archived),
               originalData == archivedData {
                mission.artifacts[index].relativePath = logical
                try? fileManager.removeItem(at: archived)
            }
            // Changed or deleted original: the record keeps pointing at the
            // archived bytes and remains selectable in the version sheet.
        }
    }

    static func isMutableDeliverable(_ path: String, category: MissionArtifactCategory) -> Bool {
        let lower = path.lowercased()
        if category == .audit { return false }
        if lower.hasPrefix("data/raw") || lower.hasPrefix("evidence/") || lower.hasPrefix("frozen/") { return false }
        if lower.contains("/raw/") || lower.contains("/frozen/") { return false }
        return true
    }

    static func nextVersionPath(
        for logical: String,
        in mission: ResearchMission,
        directory: URL? = nil,
        fileManager: FileManager = .default
    ) -> String {
        let ns = logical as NSString
        let parent = ns.deletingLastPathComponent
        let ext = ns.pathExtension
        let base = (ns.deletingPathExtension as NSString).lastPathComponent
        let prefix = parent.isEmpty ? "" : parent + "/"
        var index = mission.artifacts.filter { ($0.logicalPath ?? $0.relativePath) == logical }.count + 1
        while true {
            let candidate = "\(prefix)\(base)-v\(index)-restored.\(ext.isEmpty ? "txt" : ext)"
            let registered = mission.artifacts.contains { $0.relativePath == candidate }
            let existsOnDisk = directory.flatMap {
                MissionArtifactLibrary.secureURL(relativePath: candidate, directory: $0)
                    .map { fileManager.fileExists(atPath: $0.path) }
            } ?? false
            if !registered && !existsOnDisk { return candidate }
            index += 1
        }
    }
}

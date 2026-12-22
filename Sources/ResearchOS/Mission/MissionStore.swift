import Foundation
import Observation

@MainActor
@Observable
final class MissionStore {
    private(set) var missions: [ResearchMission] = []
    var lastError: String?
    /// Set when the on-disk archive could not be read AND quarantined. Any
    /// subsequent save would overwrite the recoverable original bytes, so the
    /// save gate refuses to write until the operator resolves the archive.
    private var loadFailed = false

    private let fileURL: URL
    private let directoryRoot: URL
    private let fileManager = FileManager.default
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    init(storageDirectory: URL) {
        fileURL = storageDirectory.appendingPathComponent("missions.json")
        directoryRoot = storageDirectory.appendingPathComponent("Missions", isDirectory: true)
        try? fileManager.createDirectory(at: directoryRoot, withIntermediateDirectories: true)
        load()
    }

    func mission(id: UUID?) -> ResearchMission? {
        guard let id else { return nil }
        return missions.first { $0.id == id }
    }

    func upsert(_ mission: ResearchMission) {
        var value = mission
        value.updatedAt = Date()
        if let index = missions.firstIndex(where: { $0.id == mission.id }) {
            missions[index] = value
        } else {
            missions.insert(value, at: 0)
        }
        save()
    }

    func appendEvent(_ kind: String, title: String, detail: String = "", taskID: UUID?, to missionID: UUID) {
        guard var mission = mission(id: missionID) else { return }
        let cleanDetail = AgentEventSanitizer.sanitize(detail, limit: 4_000).text
        mission.events.append(MissionEvent(kind: kind, title: title, detail: cleanDetail, taskID: taskID))
        if mission.events.count > 2_000 { mission.events.removeFirst(mission.events.count - 2_000) }
        upsert(mission)
        saveTimeline(for: mission)
    }

    func delete(_ mission: ResearchMission) {
        missions.removeAll { $0.id == mission.id }
        save()
    }

    /// Mission 工作目录：Missions/<id>/，内部包含研究数据与右侧各栏状态。
    func directory(for mission: ResearchMission) throws -> URL {
        let directory = directoryRoot.appendingPathComponent(mission.id.uuidString, isDirectory: true)
            .standardizedFileURL
        guard directory.path.hasPrefix(directoryRoot.standardizedFileURL.path + "/") else {
            throw MissionError.invalidDirectory
        }
        let subdirectories = [
            "input", "data", "code", "figures", "models", "web", "report", "slides", "logs",
            "files", "browser", "chat", "changes", "terminal"
        ]
        for name in subdirectories {
            try fileManager.createDirectory(at: directory.appendingPathComponent(name, isDirectory: true), withIntermediateDirectories: true)
        }
        return directory
    }

    func runLogURL(for mission: ResearchMission, task: MissionTask) throws -> URL {
        try directory(for: mission)
            .appendingPathComponent("logs", isDirectory: true)
            .appendingPathComponent("\(task.id.uuidString).jsonl")
    }

    func saveTimeline(for mission: ResearchMission) {
        guard let directory = try? directory(for: mission) else { return }
        let lines = mission.events.map { event -> String in
            let object: [String: Any] = [
                "date": ISO8601DateFormatter().string(from: event.date),
                "kind": event.kind,
                "title": event.title,
                "detail": event.detail,
                "taskID": event.taskID?.uuidString ?? NSNull()
            ]
            guard let data = try? JSONSerialization.data(withJSONObject: object),
                  let text = String(data: data, encoding: .utf8) else { return "" }
            return text
        }.filter { !$0.isEmpty }.joined(separator: "\n")
        try? lines.write(to: directory.appendingPathComponent("timeline.jsonl"), atomically: true, encoding: .utf8)
    }

    private func load() {
        guard fileManager.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL) else { return }
        do {
            missions = try decoder.decode([ResearchMission].self, from: data)
        } catch {
            lastError = "无法读取 Mission 列表：\(error.localizedDescription)"
            let target = fileURL.deletingLastPathComponent()
                .appendingPathComponent("missions-corrupt-\(ISO8601DateFormatter().string(from: Date())).json")
            do {
                try fileManager.moveItem(at: fileURL, to: target)
            } catch {
                // Quarantine failed (name collision or permissions): the only
                // copy of the data is still at fileURL. Block saves so a later
                // upsert cannot overwrite it with an empty list.
                loadFailed = true
                lastError = "无法读取且未能隔离 Mission 列表，已暂停写入以保护原文件：\(error.localizedDescription)"
            }
        }
    }

    private func save() {
        guard !loadFailed else { return }
        do {
            let data = try encoder.encode(missions)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            lastError = "无法保存 Mission：\(error.localizedDescription)"
        }
    }
}

enum MissionError: LocalizedError {
    case invalidDirectory, invalidPlan(String), budgetExceeded(String), unauthorized(String), executionFailed(String), exportFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidDirectory: "Mission 目录无效"
        case .invalidPlan(let message): "研究任务图无效：\(message)"
        case .budgetExceeded(let message): message
        case .unauthorized(let message): message
        case .executionFailed(let message), .exportFailed(let message): message
        }
    }
}

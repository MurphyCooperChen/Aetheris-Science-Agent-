import Foundation
import Observation

enum AgentRunStatus: String, Codable, Equatable {
    case running
    case succeeded
    case failed
    case cancelled
    case interrupted
    case unknown

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = AgentRunStatus(rawValue: raw) ?? .unknown
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    var displayName: String {
        switch self {
        case .running: "运行中"
        case .succeeded: "已完成"
        case .failed: "失败"
        case .cancelled: "已取消"
        case .interrupted: "已中断"
        case .unknown: "未知状态"
        }
    }

    var isTerminal: Bool { self != .running }
}

struct AgentRunEvent: Identifiable, Codable, Equatable {
    var id: UUID
    var sequence: Int
    var date: Date
    /// Stored as a raw string so a newer event kind cannot make old logs unreadable.
    var kind: String
    var title: String
    var detail: String
    var status: String
    var toolCallID: String?
    var duration: TimeInterval?
    var attempt: Int?
    var truncated: Bool
    /// P5 trajectory 字段：计划步骤下标、Thought、工具名、毫秒耗时、错误分类、token 估算。
    var planIndex: Int?
    var thought: String?
    var tool: String?
    var durationMS: Int?
    var errorKind: String?
    var tokens: AgentRunTokenUsage?
    var compaction: AgentCompactionTimeline?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        sequence = try c.decodeIfPresent(Int.self, forKey: .sequence) ?? 0
        date = try c.decodeIfPresent(Date.self, forKey: .date) ?? Date()
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "unknown"
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? "历史事件"
        detail = try c.decodeIfPresent(String.self, forKey: .detail) ?? ""
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "info"
        toolCallID = try c.decodeIfPresent(String.self, forKey: .toolCallID)
        duration = try c.decodeIfPresent(TimeInterval.self, forKey: .duration)
        attempt = try c.decodeIfPresent(Int.self, forKey: .attempt)
        truncated = try c.decodeIfPresent(Bool.self, forKey: .truncated) ?? false
        planIndex = try c.decodeIfPresent(Int.self, forKey: .planIndex)
        thought = try c.decodeIfPresent(String.self, forKey: .thought)
        tool = try c.decodeIfPresent(String.self, forKey: .tool)
        durationMS = try c.decodeIfPresent(Int.self, forKey: .durationMS)
        errorKind = try c.decodeIfPresent(String.self, forKey: .errorKind)
        tokens = try c.decodeIfPresent(AgentRunTokenUsage.self, forKey: .tokens)
        compaction = try c.decodeIfPresent(AgentCompactionTimeline.self, forKey: .compaction)
    }

    init(
        id: UUID = UUID(),
        sequence: Int = 0,
        date: Date = Date(),
        kind: String,
        title: String,
        detail: String = "",
        status: String = "info",
        toolCallID: String? = nil,
        duration: TimeInterval? = nil,
        attempt: Int? = nil,
        truncated: Bool = false,
        planIndex: Int? = nil,
        thought: String? = nil,
        tool: String? = nil,
        durationMS: Int? = nil,
        errorKind: String? = nil,
        tokens: AgentRunTokenUsage? = nil,
        compaction: AgentCompactionTimeline? = nil
    ) {
        self.id = id
        self.sequence = sequence
        self.date = date
        self.kind = kind
        self.title = title
        self.detail = detail
        self.status = status
        self.toolCallID = toolCallID
        self.duration = duration
        self.attempt = attempt
        self.truncated = truncated
        self.planIndex = planIndex
        self.thought = thought
        self.tool = tool
        self.durationMS = durationMS
        self.errorKind = errorKind
        self.tokens = tokens
        self.compaction = compaction
    }

    enum Kind {
        static let runStarted = "run_started"
        static let modelStarted = "model_started"
        static let reasoning = "reasoning"
        static let modelCompleted = "model_completed"
        static let toolStarted = "tool_started"
        static let toolCompleted = "tool_completed"
        static let approvalRequired = "approval_required"
        static let approvalResolved = "approval_resolved"
        static let artifactSaved = "artifact_saved"
        static let context = "context"
        static let error = "error"
        static let cancelled = "cancelled"
        static let runCompleted = "run_completed"
        static let compaction = "compaction"
    }
}

/// trajectory 错误分类（写入 timeline 的 error_kind）。
enum AgentRunErrorKind {
    static let permissionDenied = "permission_denied"
    static let userRejected = "user_rejected"
    static let toolError = "tool_error"
    static let modelError = "model_error"
    static let cancelled = "cancelled"
    static let budgetExceeded = "budget_exceeded"
    static let contextOverflow = "context_overflow"
    static let compactionFailed = "compaction_failed"
    static let compactionNoReduction = "compaction_no_reduction"
    static let possibleTaskLoss = "possible_task_loss"

    static func tool(_ status: ToolCallStatus) -> String? {
        switch status {
        case .failed: return toolError
        case .rejected: return userRejected
        default: return nil
        }
    }
}

struct AgentRunRecord: Identifiable, Codable, Equatable {
    var id: UUID
    var conversationID: UUID
    var projectID: UUID?
    var profileID: UUID?
    var modelID: String
    var startedAt: Date
    var finishedAt: Date?
    var status: AgentRunStatus
    var events: [AgentRunEvent]
    var contextPacketID: UUID?
    var contextPacket: AgentContextPacket?
    var errorSummary: String?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        conversationID = try c.decode(UUID.self, forKey: .conversationID)
        projectID = try c.decodeIfPresent(UUID.self, forKey: .projectID)
        profileID = try c.decodeIfPresent(UUID.self, forKey: .profileID)
        modelID = try c.decodeIfPresent(String.self, forKey: .modelID) ?? ""
        startedAt = try c.decodeIfPresent(Date.self, forKey: .startedAt) ?? Date()
        finishedAt = try c.decodeIfPresent(Date.self, forKey: .finishedAt)
        status = try c.decodeIfPresent(AgentRunStatus.self, forKey: .status) ?? .unknown
        events = try c.decodeIfPresent([AgentRunEvent].self, forKey: .events) ?? []
        contextPacketID = try c.decodeIfPresent(UUID.self, forKey: .contextPacketID)
        contextPacket = try c.decodeIfPresent(AgentContextPacket.self, forKey: .contextPacket)
        errorSummary = try c.decodeIfPresent(String.self, forKey: .errorSummary)
    }

    init(
        id: UUID = UUID(),
        conversationID: UUID,
        projectID: UUID? = nil,
        profileID: UUID? = nil,
        modelID: String = "",
        startedAt: Date = Date(),
        finishedAt: Date? = nil,
        status: AgentRunStatus = .running,
        events: [AgentRunEvent] = [],
        contextPacketID: UUID? = nil,
        contextPacket: AgentContextPacket? = nil,
        errorSummary: String? = nil
    ) {
        self.id = id
        self.conversationID = conversationID
        self.projectID = projectID
        self.profileID = profileID
        self.modelID = modelID
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.status = status
        self.events = events
        self.contextPacketID = contextPacketID
        self.contextPacket = contextPacket
        self.errorSummary = errorSummary
    }

    var sortedEvents: [AgentRunEvent] {
        events.sorted { lhs, rhs in
            if lhs.sequence == rhs.sequence { return lhs.date < rhs.date }
            return lhs.sequence < rhs.sequence
        }
    }
}

private struct AgentRunHistorySnapshot: Codable {
    var version: Int = 1
    var runs: [AgentRunRecord] = []
}

@MainActor
@Observable
final class AgentRunHistoryStore {
    private(set) var runs: [AgentRunRecord] = []
    private(set) var lastError: String?

    private let fileURL: URL
    private let runsDirectory: URL
    private let fileManager: FileManager
    private let maxRunCount: Int
    var writeGate: WorkspaceWriteGate?

    init(storageDirectory: URL, maxRunCount: Int = 120) {
        fileManager = .default
        self.maxRunCount = maxRunCount
        let runsDirectory = storageDirectory.appendingPathComponent("Runs", isDirectory: true)
        self.runsDirectory = runsDirectory
        try? fileManager.createDirectory(at: runsDirectory, withIntermediateDirectories: true)
        fileURL = runsDirectory.appendingPathComponent("agent-runs.json")
        load()
    }

    func runs(for conversationID: UUID) -> [AgentRunRecord] {
        runs.filter { $0.conversationID == conversationID }.sorted { $0.startedAt > $1.startedAt }
    }

    func run(id: UUID) -> AgentRunRecord? {
        runs.first { $0.id == id }
    }

    @discardableResult
    func beginRun(
        id: UUID = UUID(),
        conversationID: UUID,
        projectID: UUID?,
        profileID: UUID?,
        modelID: String
    ) -> AgentRunRecord {
        let record = AgentRunRecord(
            id: id,
            conversationID: conversationID,
            projectID: projectID,
            profileID: profileID,
            modelID: modelID
        )
        runs.insert(record, at: 0)
        if runs.count > maxRunCount { runs = Array(runs.prefix(maxRunCount)) }
        persist()
        return record
    }

    func append(
        _ kind: String,
        title: String,
        detail: String = "",
        status: String = "info",
        to runID: UUID,
        toolCallID: String? = nil,
        duration: TimeInterval? = nil,
        attempt: Int? = nil,
        secrets: [String] = [],
        planIndex: Int? = nil,
        thought: String? = nil,
        tool: String? = nil,
        durationMS: Int? = nil,
        errorKind: String? = nil,
        tokens: AgentRunTokenUsage? = nil,
        compaction: AgentCompactionTimeline? = nil
    ) {
        guard let index = runs.firstIndex(where: { $0.id == runID }) else { return }
        let clean = AgentEventSanitizer.sanitize(detail, secrets: secrets)
        let sequence = (runs[index].events.map(\.sequence).max() ?? 0) + 1
        let cleanThought = thought.map {
            AgentEventSanitizer.sanitize($0, secrets: secrets, limit: 800).text
        }
        let event = AgentRunEvent(
            sequence: sequence,
            kind: kind,
            title: AgentEventSanitizer.sanitize(title, secrets: secrets, limit: 240).text,
            detail: clean.text,
            status: status,
            toolCallID: toolCallID,
            duration: duration,
            attempt: attempt,
            truncated: clean.truncated,
            planIndex: planIndex,
            thought: cleanThought,
            tool: tool,
            durationMS: durationMS,
            errorKind: errorKind,
            tokens: tokens,
            compaction: compaction
        )
        runs[index].events.append(event)
        persist()
        appendTimeline(event, runID: runID)
    }

    /// P5：每个 run 独立 trajectory（Runs/<runID>/timeline.jsonl），
    /// 与 Mission 的 timeline.jsonl 同构但互不影响。
    func timelineURL(for runID: UUID) -> URL {
        runsDirectory
            .appendingPathComponent(runID.uuidString, isDirectory: true)
            .appendingPathComponent("timeline.jsonl")
    }

    private func appendTimeline(_ event: AgentRunEvent, runID: UUID) {
        guard writeGate?.isActive != false else { return }
        let directory = runsDirectory.appendingPathComponent(runID.uuidString, isDirectory: true)
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        var object: [String: Any] = [
            "run_id": runID.uuidString,
            "seq": event.sequence,
            "date": ISO8601DateFormatter().string(from: event.date),
            "kind": event.kind,
            "title": event.title,
            "detail": event.detail,
            "status": event.status
        ]
        if let toolCallID = event.toolCallID { object["tool_call_id"] = toolCallID }
        if let planIndex = event.planIndex { object["plan_index"] = planIndex }
        if let thought = event.thought, !thought.isEmpty { object["thought"] = thought }
        if let tool = event.tool { object["tool"] = tool }
        if let durationMS = event.durationMS { object["duration_ms"] = durationMS }
        if let errorKind = event.errorKind { object["error_kind"] = errorKind }
        if let tokens = event.tokens {
            object["tokens"] = ["in": tokens.input, "out": tokens.output, "estimated": tokens.estimated]
        }
        if let compaction = event.compaction {
            var payload: [String: Any] = [
                "kind": compaction.kind,
                "threshold": compaction.threshold,
                "tokens_before": compaction.tokensBefore,
                "tokens_after": compaction.tokensAfter
            ]
            if let tailMessages = compaction.tailMessages { payload["tail_messages"] = tailMessages }
            if let failed = compaction.failed { payload["failed"] = failed }
            object["compaction"] = payload
        }
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        var line = String(decoding: data, as: UTF8.self)
        line += "\n"
        let url = timelineURL(for: runID)
        if let handle = FileHandle(forWritingAtPath: url.path) {
            defer { try? handle.close() }
            do {
                try handle.seekToEnd()
                try handle.write(contentsOf: Data(line.utf8))
            } catch {
                return
            }
        } else {
            try? Data(line.utf8).write(to: url, options: .atomic)
        }
    }

    func updateContext(_ packet: AgentContextPacket, for runID: UUID) {
        guard let index = runs.firstIndex(where: { $0.id == runID }) else { return }
        runs[index].contextPacket = packet.redactingSecrets()
        runs[index].contextPacketID = packet.id
        persist()
    }

    func appendRead(_ read: AgentContextRead, to runID: UUID) {
        guard let index = runs.firstIndex(where: { $0.id == runID }),
              runs[index].contextPacket != nil else { return }
        runs[index].contextPacket?.reads.append(
            read.redactingSecrets()
        )
        persist()
    }

    func finish(
        _ runID: UUID,
        status: AgentRunStatus,
        errorSummary: String? = nil,
        secrets: [String] = []
    ) {
        guard let index = runs.firstIndex(where: { $0.id == runID }) else { return }
        runs[index].status = status
        runs[index].finishedAt = Date()
        if let errorSummary {
            let clean = AgentEventSanitizer.sanitize(errorSummary, secrets: secrets)
            runs[index].errorSummary = clean.text
        }
        persist()
    }

    func markInterruptedRuns() {
        var changed = false
        for index in runs.indices where !runs[index].status.isTerminal {
            runs[index].status = .interrupted
            runs[index].finishedAt = runs[index].finishedAt ?? Date()
            if (runs[index].errorSummary ?? "").isEmpty {
                runs[index].errorSummary = "App 退出或重启导致运行中断"
            }
            changed = true
        }
        if changed { persist() }
    }

    /// 该会话最近一次运行是否为异常中断（取消/失败不算）。
    func latestInterruptedRun(for conversationID: UUID) -> AgentRunRecord? {
        guard let latest = runs(for: conversationID).first,
              latest.status == .interrupted,
              !dismissedInterruptedRunIDs.contains(latest.id) else { return nil }
        return latest
    }

    /// 用户关闭横幅后不再提示；运行记录本身仍保留。
    func dismissInterruptedRun(_ runID: UUID) {
        dismissedInterruptedRunIDs.insert(runID)
    }

    private var dismissedInterruptedRunIDs: Set<UUID> {
        get {
            let raw = UserDefaults.standard.stringArray(forKey: "LabCrewDismissedInterruptedRuns") ?? []
            return Set(raw.compactMap(UUID.init(uuidString:)))
        }
        set {
            UserDefaults.standard.set(newValue.map(\.uuidString), forKey: "LabCrewDismissedInterruptedRuns")
        }
    }

    func flush() {
        persist()
    }

    private func load() {
        guard fileManager.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            let snapshot = try decoder.decode(AgentRunHistorySnapshot.self, from: data)
            runs = snapshot.runs
        } catch {
            // Preserve a readable history even if one run from a newer build
            // has an incompatible structural field.
            if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let rawRuns = object["runs"] as? [[String: Any]] {
                runs = rawRuns.compactMap { raw in
                    guard let item = try? JSONSerialization.data(withJSONObject: raw),
                          let record = try? decoder.decode(AgentRunRecord.self, from: item) else { return nil }
                    return record
                }
                lastError = "部分无法识别的运行记录已跳过"
            } else {
                lastError = "无法读取 Agent 运行记录：\(error.localizedDescription)"
            }
        }
    }

    private func persist() {
        guard writeGate?.isActive != false else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(AgentRunHistorySnapshot(runs: runs))
            try data.write(to: fileURL, options: .atomic)
            lastError = nil
        } catch {
            lastError = "无法保存 Agent 运行记录：\(error.localizedDescription)"
        }
    }
}

enum AgentEventSanitizer {
    static let defaultLimit = 1_600

    static func sanitize(_ text: String, secrets: [String] = [], limit: Int = defaultLimit) -> (text: String, truncated: Bool) {
        var result = text
        for secret in secrets where secret.count >= 4 {
            result = result.replacingOccurrences(of: secret, with: "[REDACTED]")
        }
        result = result.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        let patterns = [
            #"(?i)(authorization\s*[:=]\s*)(?:bearer\s+)?[^\s,;\"}]+"#,
            #"(?i)\bBearer\s+[A-Za-z0-9._~+/=-]{8,}"#,
            #"\bsk-[A-Za-z0-9_-]{8,}"#,
            #"(?i)((?:api[_-]?key|x-api-key)\s*[:=]\s*)[^\s,;\"}]+"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "$1[REDACTED]")
        }
        let maximum = max(120, limit)
        if result.count > maximum {
            let prefix = result.prefix(maximum)
            return (String(prefix) + "\n…[已截断]", true)
        }
        return (result, false)
    }
}

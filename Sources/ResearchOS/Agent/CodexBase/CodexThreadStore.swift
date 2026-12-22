import Foundation

// MARK: - Rollout 记录

/// rollout 单条记录（对照 `codex-rs/core/src/rollout.rs` 的 JSONL 落盘）：
/// 每行一个 JSON 对象 `{"timestamp": "...", "payload": {...}}`。
/// payload 覆盖线程/轮次/物品事件（CodexEvent）与用户输入（resume 后重建完整历史）。
struct CodexRolloutRecord: Codable, Equatable {
    enum Payload: Codable, Equatable {
        case event(CodexEvent)
        case userPrompt(String)
    }

    var timestamp: Date
    var payload: Payload

    init(timestamp: Date = Date(), payload: Payload) {
        self.timestamp = timestamp
        self.payload = payload
    }
}

// MARK: - Thread 存储

enum CodexThreadStoreError: LocalizedError, Equatable {
    case invalidThreadID(String)
    case ioFailure(String)

    var errorDescription: String? {
        switch self {
        case .invalidThreadID(let id):
            return "非法的 thread ID（仅允许字母、数字与连字符）：\(id)"
        case .ioFailure(let message):
            return "会话存储读写失败：\(message)"
        }
    }
}

/// 会话 rollout 存储（FR-1）：JSONL 落盘、分页回放、resume 事件重建、fork 分叉。
/// 目录位于工作区内 `.codex-threads/`（已列入 AgentWorkspaceTools.reservedDirectories 防写）。
/// 语义对照 `codex-rs/core/src/rollout.rs` 与 `session/rollout_reconstruction.rs`。
final class CodexThreadStore: @unchecked Sendable {
    static let directoryName = ".codex-threads"

    private let directory: URL
    private let lock = NSLock()
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init(directory: URL) throws {
        self.directory = directory
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        self.encoder = encoder
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// 工作区默认位置：`<root>/.codex-threads`。
    static func standard(rootURL: URL) throws -> CodexThreadStore {
        try CodexThreadStore(directory: rootURL.appendingPathComponent(directoryName, isDirectory: true))
    }

    // MARK: 写入

    /// 追加一条记录（行式 flush，进程崩溃最多丢最后一行）。
    func append(threadID: String, record: CodexRolloutRecord) throws {
        let url = try fileURL(threadID)
        lock.lock()
        defer { lock.unlock() }
        do {
            var data = try encoder.encode(record)
            data.append(0x0A)
            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(atPath: url.path, contents: nil)
            }
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } catch let error as CodexThreadStoreError {
            throw error
        } catch {
            throw CodexThreadStoreError.ioFailure(error.localizedDescription)
        }
    }

    /// 记录用户输入（resume 后重建对话历史用）。
    func recordUserPrompt(threadID: String, text: String, at: Date = Date()) throws {
        try append(threadID: threadID, record: CodexRolloutRecord(
            timestamp: at,
            payload: .userPrompt(text)
        ))
    }

    // MARK: 回放

    /// 分页读取记录：offset 从 0 起，limit nil 读到末尾（FR-1 分页回放）。
    func records(threadID: String, offset: Int = 0, limit: Int? = nil) throws -> [CodexRolloutRecord] {
        let url = try fileURL(threadID)
        lock.lock()
        defer { lock.unlock() }
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        do {
            let content = try String(contentsOf: url, encoding: .utf8)
            var lines = content.split(separator: "\n", omittingEmptySubsequences: true)
            guard offset < lines.count else { return [] }
            lines = Array(lines.suffix(from: offset))
            if let limit, lines.count > limit {
                lines = Array(lines.prefix(limit))
            }
            return try lines.map { line in
                guard let data = line.data(using: .utf8) else {
                    throw CodexThreadStoreError.ioFailure("rollout 行不是 UTF-8")
                }
                return try decoder.decode(CodexRolloutRecord.self, from: data)
            }
        } catch let error as CodexThreadStoreError {
            throw error
        } catch {
            throw CodexThreadStoreError.ioFailure(error.localizedDescription)
        }
    }

    /// resume：还原该 thread 的全部事件序列（对照 rollout_reconstruction 重建入口）。
    func events(threadID: String) throws -> [CodexEvent] {
        try records(threadID: threadID).compactMap { record in
            if case .event(let event) = record.payload { return event }
            return nil
        }
    }

    /// resume：还原用户输入序列。
    func userPrompts(threadID: String) throws -> [String] {
        try records(threadID: threadID).compactMap { record in
            if case .userPrompt(let text) = record.payload { return text }
            return nil
        }
    }

    // MARK: fork / 列表

    /// fork：历史分叉——把源 thread 的 rollout 完整复制为新 thread（此后互不影响）。
    func fork(from sourceID: String, to targetID: String) throws {
        let source = try fileURL(sourceID)
        let target = try fileURL(targetID)
        lock.lock()
        defer { lock.unlock() }
        guard FileManager.default.fileExists(atPath: source.path) else {
            throw CodexThreadStoreError.ioFailure("源会话不存在：\(sourceID)")
        }
        do {
            if FileManager.default.fileExists(atPath: target.path) {
                try FileManager.default.removeItem(at: target)
            }
            try FileManager.default.copyItem(at: source, to: target)
        } catch {
            throw CodexThreadStoreError.ioFailure(error.localizedDescription)
        }
    }

    func exists(threadID: String) -> Bool {
        let url = (try? fileURL(threadID)) ?? directory.appendingPathComponent("invalid")
        return FileManager.default.fileExists(atPath: url.path)
    }

    /// 列出已落盘的 thread ID（按文件名）。
    func threadIDs() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [] }
        return items
            .filter { $0.hasSuffix(".jsonl") }
            .map { String($0.dropLast(".jsonl".count)) }
            .sorted()
    }

    // MARK: 路径护栏

    private func fileURL(_ threadID: String) throws -> URL {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        guard !threadID.isEmpty,
              threadID.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              threadID != ".", threadID != ".." else {
            throw CodexThreadStoreError.invalidThreadID(threadID)
        }
        return directory.appendingPathComponent(threadID + ".jsonl")
    }
}

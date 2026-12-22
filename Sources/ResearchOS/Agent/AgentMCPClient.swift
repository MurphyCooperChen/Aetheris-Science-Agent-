import Foundation

struct AgentMCPToolDescriptor: Equatable, Sendable {
    var name: String
    var description: String
    var inputSchemaJSON: String
}

enum AgentMCPClientError: LocalizedError, Equatable {
    case invalidResponse
    case server(String)
    case timeout
    case processExited(Int32)

    var errorDescription: String? {
        switch self {
        case .invalidResponse: "MCP server 返回了无法识别的响应"
        case .server(let message): "MCP server 错误：\(message)"
        case .timeout: "MCP 请求超时"
        case .processExited(let code): "MCP server 已退出（代码 \(code)）"
        }
    }
}

/// 仅连接 Aetheris 自己的只读 MCP 子进程。不执行 shell，不接受用户配置的任意命令。
actor AgentMCPClient {
    private let executableURL: URL
    private let workspaceURL: URL
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var buffer = Data()
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<[String: Any], Error>] = [:]
    private var timeouts: [Int: Task<Void, Never>] = [:]
    private var readTask: Task<Void, Never>?
    private var terminationObserver: NSObjectProtocol?
    private let timeoutScheduler: (TimeInterval, @escaping @Sendable () async -> Void) -> Task<Void, Never>

    init(
        executableURL: URL,
        workspaceURL: URL,
        timeoutScheduler: ((TimeInterval, @escaping @Sendable () async -> Void) -> Task<Void, Never>)? = nil
    ) {
        self.executableURL = executableURL
        self.workspaceURL = workspaceURL
        self.timeoutScheduler = timeoutScheduler ?? { seconds, action in
            Task {
                try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
                guard !Task.isCancelled else { return }
                await action()
            }
        }
    }

    func start() async throws {
        guard process == nil else { return }
        let process = Process()
        process.executableURL = executableURL
        process.arguments = ["--mcp-research", "--workspace", workspaceURL.path]
        process.environment = ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { terminated in
            let pid = terminated.processIdentifier
            Task { await self.processDidExit(pid: pid) }
        }
        try process.run()
        let pid = process.processIdentifier
        terminationObserver = NotificationCenter.default.addObserver(
            forName: Process.didTerminateNotification,
            object: process,
            queue: .main
        ) { [weak self] _ in
            Task { await self?.processDidExit(pid: pid) }
        }
        self.process = process
        self.input = input.fileHandleForWriting
        self.output = output.fileHandleForReading
        readTask = Task { [weak self] in
            guard let self else { return }
            let handle = output.fileHandleForReading
            while !Task.isCancelled {
                let data = handle.availableData
                if data.isEmpty {
                    await self.stdoutDidReachEOF()
                    break
                }
                await self.consume(data)
            }
        }
        _ = try await request(method: "initialize", params: [
            "protocolVersion": AgentMCPRequestHandler.protocolVersion,
            "capabilities": [:],
            "clientInfo": ["name": "aetheris", "version": "1.0"]
        ])
        try await notify(method: "notifications/initialized")
    }

    func listTools() async throws -> [AgentMCPToolDescriptor] {
        let result = try await request(method: "tools/list", params: [:])
        guard let tools = result["tools"] as? [[String: Any]] else { throw AgentMCPClientError.invalidResponse }
        return try tools.map { tool in
            guard let name = tool["name"] as? String,
                  let description = tool["description"] as? String,
                  let schema = tool["inputSchema"] else { throw AgentMCPClientError.invalidResponse }
            let data = try JSONSerialization.data(withJSONObject: schema)
            let json = String(data: data, encoding: .utf8) ?? "{}"
            return AgentMCPToolDescriptor(name: name, description: description, inputSchemaJSON: json)
        }
    }

    func callTool(name: String, arguments: [String: Any]) async throws -> String {
        let result = try await request(method: "tools/call", params: ["name": name, "arguments": arguments])
        if let isError = result["isError"] as? Bool, isError {
            let text = Self.textContent(result)
            throw AgentMCPClientError.server(text)
        }
        return Self.textContent(result)
    }

    func stop() {
        readTask?.cancel()
        readTask = nil
        if let terminationObserver { NotificationCenter.default.removeObserver(terminationObserver) }
        terminationObserver = nil
        let runningProcess = process
        process = nil
        timeouts.values.forEach { $0.cancel() }
        timeouts.removeAll()
        let continuations = pending.values
        pending.removeAll()
        continuations.forEach { $0.resume(throwing: AgentMCPClientError.processExited(-1)) }
        input?.closeFile()
        runningProcess?.terminate()
        input = nil
        output = nil
    }

    private func notify(method: String) async throws {
        let object: [String: Any] = ["jsonrpc": "2.0", "method": method]
        let data = try JSONSerialization.data(withJSONObject: object)
        input?.write(data)
        input?.write(Data([0x0A]))
    }

    private func request(method: String, params: [String: Any], timeout: TimeInterval = 20) async throws -> [String: Any] {
        guard process?.isRunning == true else { throw AgentMCPClientError.processExited(-1) }
        let id = nextID
        nextID += 1
        let object: [String: Any] = [
            "jsonrpc": "2.0", "id": id, "method": method, "params": params
        ]
        let data = try JSONSerialization.data(withJSONObject: object)
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            timeouts[id] = timeoutScheduler(timeout) { [weak self] in
                await self?.timeOut(id: id)
            }
            input?.write(data)
            input?.write(Data([0x0A]))
        }
    }

    private func timeOut(id: Int) {
        guard let continuation = pending.removeValue(forKey: id) else { return }
        timeouts.removeValue(forKey: id)?.cancel()
        continuation.resume(throwing: AgentMCPClientError.timeout)
    }

    private func processDidExit(pid: Int32) {
        guard process?.processIdentifier == pid else { return }
        let status = process?.isRunning == false ? process?.terminationStatus ?? -1 : -1
        timeouts.values.forEach { $0.cancel() }
        timeouts.removeAll()
        pending.values.forEach { $0.resume(throwing: AgentMCPClientError.processExited(status)) }
        pending.removeAll()
        process = nil
    }

    private func stdoutDidReachEOF() {
        // EOF can arrive before Process reports termination. Let the
        // termination handler provide the authoritative exit status; the
        // request timeout remains as a fallback if the handler is delayed.
        if let process, !process.isRunning {
            processDidExit(pid: process.processIdentifier)
        }
    }

    private func consume(_ data: Data) {
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<newline)
            buffer.removeSubrange(buffer.startIndex...newline)
            guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let id = object["id"] as? Int,
                  let continuation = pending.removeValue(forKey: id) else { continue }
            timeouts.removeValue(forKey: id)?.cancel()
            if let error = object["error"] as? [String: Any] {
                continuation.resume(throwing: AgentMCPClientError.server(error["message"] as? String ?? "未知错误"))
            } else if let result = object["result"] as? [String: Any] {
                continuation.resume(returning: result)
            } else {
                continuation.resume(throwing: AgentMCPClientError.invalidResponse)
            }
        }
    }

    private static func textContent(_ result: [String: Any]) -> String {
        let content = result["content"] as? [[String: Any]] ?? []
        return content.compactMap { $0["text"] as? String }.joined(separator: "\n")
    }
}

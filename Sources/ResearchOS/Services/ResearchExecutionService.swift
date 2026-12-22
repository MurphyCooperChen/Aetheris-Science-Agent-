import Foundation
import CryptoKit
import Darwin

enum ResearchExecutionStatus: String, Codable, Equatable {
    case awaitingApproval
    case running
    case succeeded
    case failed
    case timedOut
    case cancelled
    case denied

    var isTerminal: Bool {
        switch self {
        case .awaitingApproval, .running: false
        default: true
        }
    }

    var displayName: String {
        switch self {
        case .awaitingApproval: "等待批准"
        case .running: "正在执行"
        case .succeeded: "已完成"
        case .failed: "执行失败"
        case .timedOut: "已超时"
        case .cancelled: "已取消"
        case .denied: "已拒绝"
        }
    }
}

struct ResearchProcessResult: Equatable {
    let status: ResearchExecutionStatus
    let exitCode: Int32?
    let standardOutput: String
    let standardError: String
    let outputTruncated: Bool
    let duration: TimeInterval

    var combinedLog: String {
        [standardOutput, standardError]
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}

enum ResearchExecutionError: LocalizedError, Equatable {
    case invalidConfiguration(String)
    case scriptMissing(String)
    case pythonUnavailable(String)
    case startFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidConfiguration(let message): "执行配置无效：\(message)"
        case .scriptMissing(let operation): "缺少内置分析脚本：\(operation)。请重新构建 Aetheris。"
        case .pythonUnavailable(let message): "无法启动 Python：\(message)"
        case .startFailed(let message): "无法启动执行进程：\(message)"
        }
    }
}

enum ResearchScriptOperation: String, Codable, CaseIterable {
    case csvAnalysis = "csv_analysis"
    case chemistryDescriptors = "chemistry_descriptors"

    var scriptName: String {
        switch self {
        case .csvAnalysis: "analyze_dataset.py"
        case .chemistryDescriptors: "molecular_descriptors.py"
        }
    }

    var version: String { "2" }

    var displayName: String {
        switch self {
        case .csvAnalysis: "数据集统计分析"
        case .chemistryDescriptors: "分子描述符计算"
        }
    }
}

struct PythonRuntime: Equatable {
    var executable: URL?
    var pythonVersion: String?
    var rdkitVersion: String?
    var pythonAvailable: Bool
    var detectionMessage: String?

    var rdkitAvailable: Bool { rdkitVersion != nil }

    var headline: String {
        guard pythonAvailable else { return "Python 不可用" }
        let python = pythonVersion.map { "Python \($0)" } ?? "Python 可用"
        if let rdkitVersion { return "\(python) · RDKit \(rdkitVersion)" }
        return "\(python) · 未检测到 RDKit"
    }
}

@MainActor
protocol ResearchProcessRunning: AnyObject {
    func run(
        executable: URL,
        arguments: [String],
        workingDirectory: URL?,
        timeout: TimeInterval,
        outputLimit: Int,
        standardInput: Data?
    ) async throws -> ResearchProcessResult
}

@MainActor
final class ResearchProcessRunner: ResearchProcessRunning {
    func run(
        executable: URL,
        arguments: [String],
        workingDirectory: URL? = nil,
        timeout: TimeInterval = 60,
        outputLimit: Int = 32_000,
        standardInput: Data? = nil
    ) async throws -> ResearchProcessResult {
        guard timeout > 0, timeout <= TimeInterval(WorkflowNodePolicy.maxTimeout) else {
            throw ResearchExecutionError.invalidConfiguration("超时必须在 0–\(WorkflowNodePolicy.maxTimeout) 秒之间")
        }
        guard outputLimit > 0, outputLimit <= 16_000_000 else {
            throw ResearchExecutionError.invalidConfiguration("输出上限无效")
        }
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw ResearchExecutionError.startFailed("\(executable.lastPathComponent) 不存在或不可执行")
        }

        let started = Date()
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = workingDirectory
        process.environment = Self.sanitizedEnvironment(workingDirectory: workingDirectory)

        let stdout = Pipe()
        let stderr = Pipe()
        let stdin = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = stdin
        let outCollector = PipeCollector(fileHandle: stdout.fileHandleForReading, limit: outputLimit)
        let errCollector = PipeCollector(fileHandle: stderr.fileHandleForReading, limit: outputLimit)
        outCollector.start()
        errCollector.start()

        let control = ProcessControl(
            process: process,
            stdout: outCollector,
            stderr: errCollector,
            started: started
        )

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                control.install(continuation: continuation)
                process.terminationHandler = { process in
                    control.finish(exitCode: process.terminationStatus)
                }
                do {
                    try process.run()
                    if let standardInput {
                        try stdin.fileHandleForWriting.write(contentsOf: standardInput)
                    }
                    try? stdin.fileHandleForWriting.close()
                    control.attach(pid: process.processIdentifier)
                    let timeoutTask = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                        guard !Task.isCancelled else { return }
                        control.timeout()
                    }
                    control.attach(timeoutTask: timeoutTask)
                } catch {
                    control.fail(error)
                }
            }
        } onCancel: {
            control.cancel()
        }
    }

    private static func sanitizedEnvironment(workingDirectory: URL?) -> [String: String] {
        var environment: [String: String] = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "PYTHONIOENCODING": "utf-8",
            "PYTHONUNBUFFERED": "1",
            "PYTHONDONTWRITEBYTECODE": "1",
            "LC_ALL": "en_US.UTF-8",
            // 明确告知脚本处于应用托管的非交互执行环境，不要自行打开
            // Terminal/iTerm 或请求图形终端；日志由应用内任务面板收集。
            "AETHERIS_MANAGED_EXECUTION": "1",
            "TERM": "dumb",
        ]
        environment["HOME"] = FileManager.default.homeDirectoryForCurrentUser.path
        if let workingDirectory {
            environment["TMPDIR"] = workingDirectory.path
        }
        return environment
    }
}

private final class PipeCollector: @unchecked Sendable {
    private let handle: FileHandle
    private let lock = NSLock()
    private let eofGroup = DispatchGroup()
    private let limit: Int
    private var data = Data()
    private var didExceedLimit = false

    init(fileHandle: FileHandle, limit: Int) {
        handle = fileHandle
        self.limit = limit
        eofGroup.enter()
    }

    func start() {
        Thread.detachNewThread { [weak self] in
            guard let self else { return }
            defer { self.eofGroup.leave() }
            while true {
                let chunk = self.handle.readData(ofLength: 16_384)
                if chunk.isEmpty { break }
                self.append(chunk)
            }
        }
    }

    func waitForEOF() {
        _ = eofGroup.wait(timeout: .now() + 1)
    }

    private func append(_ chunk: Data) {
        lock.lock()
        let remaining = max(0, limit - data.count)
        if remaining > 0 { data.append(chunk.prefix(remaining)) }
        if chunk.count > remaining { didExceedLimit = true }
        lock.unlock()
    }

    func snapshot() -> (text: String, truncated: Bool) {
        lock.lock()
        let data = data
        let truncated = didExceedLimit
        lock.unlock()
        return (String(decoding: data, as: UTF8.self), truncated)
    }
}

private final class ProcessControl: @unchecked Sendable {
    private let process: Process
    private let stdout: PipeCollector
    private let stderr: PipeCollector
    private let started: Date
    private let lock = NSLock()
    private var continuation: CheckedContinuation<ResearchProcessResult, Error>?
    private var timeoutTask: Task<Void, Never>?
    private var isFinished = false
    private var didTimeout = false
    private var didCancel = false
    private var pid: pid_t?

    init(process: Process, stdout: PipeCollector, stderr: PipeCollector, started: Date) {
        self.process = process
        self.stdout = stdout
        self.stderr = stderr
        self.started = started
    }

    func install(continuation: CheckedContinuation<ResearchProcessResult, Error>) {
        lock.lock()
        if isFinished {
            lock.unlock()
            continuation.resume(throwing: ResearchExecutionError.startFailed("进程启动失败"))
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func attach(pid: pid_t) {
        lock.lock()
        self.pid = pid
        let cancelled = didCancel
        lock.unlock()
        // The child pid is a fresh process-group id. Failure to create the
        // group is safe because direct pid termination remains a fallback.
        setpgid(pid, pid)
        if cancelled { terminate() }
    }

    func attach(timeoutTask: Task<Void, Never>) {
        lock.lock()
        if isFinished {
            lock.unlock()
            timeoutTask.cancel()
            return
        }
        self.timeoutTask = timeoutTask
        lock.unlock()
    }

    func timeout() {
        lock.lock()
        guard !isFinished, !didCancel else { lock.unlock(); return }
        didTimeout = true
        lock.unlock()
        terminate()
    }

    func cancel() {
        lock.lock()
        guard !isFinished else { lock.unlock(); return }
        didCancel = true
        lock.unlock()
        terminate()
    }

    private func terminate() {
        lock.lock()
        let pid = self.pid
        lock.unlock()
        guard let pid else { return }
        if pid > 0 { kill(-pid, SIGKILL) }
        kill(pid, SIGKILL)
    }

    func fail(_ error: Error) {
        lock.lock()
        guard !isFinished else { lock.unlock(); return }
        isFinished = true
        let continuation = self.continuation
        self.continuation = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        lock.unlock()
        continuation?.resume(throwing: error)
    }

    func finish(exitCode: Int32) {
        lock.lock()
        guard !isFinished else { lock.unlock(); return }
        isFinished = true
        let didTimeout = self.didTimeout
        let didCancel = self.didCancel
        let continuation = self.continuation
        self.continuation = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        lock.unlock()

        let status: ResearchExecutionStatus
        if didCancel { status = .cancelled }
        else if didTimeout { status = .timedOut }
        else if exitCode == 0 { status = .succeeded }
        else { status = .failed }
        stdout.waitForEOF()
        stderr.waitForEOF()
        let out = stdout.snapshot()
        let err = stderr.snapshot()
        let result = ResearchProcessResult(
            status: status,
            exitCode: exitCode,
            standardOutput: out.text,
            standardError: err.text,
            outputTruncated: out.truncated || err.truncated,
            duration: Date().timeIntervalSince(started)
        )
        continuation?.resume(returning: result)
    }
}

@MainActor
final class PythonRuntimeDetector {
    typealias ProbeRunner = ResearchProcessRunning

    private let runner: ProbeRunner
    private let candidates: [URL]
    private var cachedRuntime: PythonRuntime?
    private var cacheDate: Date?

    init(
        runner: ProbeRunner? = nil,
        candidates: [URL] = [
            URL(fileURLWithPath: "/usr/bin/python3"),
            URL(fileURLWithPath: "/opt/homebrew/bin/python3"),
        ]
    ) {
        self.runner = runner ?? ResearchProcessRunner()
        self.candidates = candidates
    }

    func detect(forceRefresh: Bool = false) async -> PythonRuntime {
        if !forceRefresh,
           let cachedRuntime,
           let cacheDate,
           Date().timeIntervalSince(cacheDate) < 60 {
            return cachedRuntime
        }
        var firstPython: PythonRuntime?
        var errors: [String] = []
        for candidate in candidates {
            guard FileManager.default.isExecutableFile(atPath: candidate.path) else { continue }
            do {
                let result = try await runner.run(
                    executable: candidate,
                    arguments: ["-c", Self.probeScript],
                    workingDirectory: nil,
                    timeout: 10,
                    outputLimit: 16_000,
                    standardInput: nil
                )
                guard result.status == .succeeded else {
                    errors.append("\(candidate.lastPathComponent): \(result.combinedLog.prefix(200))")
                    continue
                }
                guard let probe = Self.parseProbe(result.standardOutput) else {
                    errors.append("\(candidate.lastPathComponent): 无法解析版本信息")
                    continue
                }
                let runtime = PythonRuntime(
                    executable: candidate,
                    pythonVersion: probe.python,
                    rdkitVersion: probe.rdkit,
                    pythonAvailable: true,
                    detectionMessage: probe.rdkit == nil ? "CSV 分析可使用；分子描述符需要 RDKit。" : nil
                )
                if probe.rdkit != nil {
                    cachedRuntime = runtime
                    cacheDate = Date()
                    return runtime
                }
                if firstPython == nil { firstPython = runtime }
            } catch {
                errors.append(ModelErrorSanitizer.displayMessage(for: error))
            }
        }
        let runtime: PythonRuntime
        if let firstPython {
            runtime = firstPython
        } else {
            runtime = PythonRuntime(
                executable: nil,
                pythonVersion: nil,
                rdkitVersion: nil,
                pythonAvailable: false,
                detectionMessage: errors.isEmpty ? "未找到 python3。" : errors.joined(separator: "；")
            )
        }
        cachedRuntime = runtime
        cacheDate = Date()
        return runtime
    }

    nonisolated static func parseProbe(_ output: String) -> (python: String, rdkit: String?)? {
        guard let line = output.split(whereSeparator: \.isNewline).last,
              let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let python = object["python"] as? String else { return nil }
        let rdkit = object["rdkit"] as? String
        return (python, rdkit?.isEmpty == false ? rdkit : nil)
    }

    private static let probeScript = #"""
import json, sys
try:
    import rdkit
    rdkit_version = getattr(rdkit, "__version__", "unknown")
except Exception:
    rdkit_version = None
print(json.dumps({"python": sys.version.split()[0], "rdkit": rdkit_version}))
"""#
}

@MainActor
protocol ResearchExecutionOperations: AnyObject {
    func detectRuntime() async -> PythonRuntime
    func scriptSHA256(for operation: ResearchScriptOperation) throws -> String
    func runFixed(
        operation: ResearchScriptOperation,
        arguments: [String],
        workingDirectory: URL?,
        timeout: TimeInterval,
        outputLimit: Int,
        standardInput: Data?
    ) async throws -> ResearchProcessResult
}

extension ResearchExecutionOperations {
    func runFixed(
        operation: ResearchScriptOperation,
        arguments: [String],
        workingDirectory: URL?,
        timeout: TimeInterval = 60,
        outputLimit: Int = 32_000,
        standardInput: Data? = nil
    ) async throws -> ResearchProcessResult {
        try await runFixed(
            operation: operation,
            arguments: arguments,
            workingDirectory: workingDirectory,
            timeout: timeout,
            outputLimit: outputLimit,
            standardInput: standardInput
        )
    }
}

@MainActor
final class ResearchExecutionService: ResearchExecutionOperations {
    private let runner: ResearchProcessRunning
    private let runtimeDetector: PythonRuntimeDetector
    private let scriptRoot: URL?

    init(runner: ResearchProcessRunning? = nil, scriptRoot: URL? = nil) {
        let processRunner = runner ?? ResearchProcessRunner()
        self.runner = processRunner
        self.scriptRoot = scriptRoot
        runtimeDetector = PythonRuntimeDetector(runner: processRunner)
    }

    func detectRuntime() async -> PythonRuntime {
        await runtimeDetector.detect()
    }

    func scriptURL(for operation: ResearchScriptOperation) throws -> URL {
        let manager = FileManager.default
        if let scriptRoot {
            let url = scriptRoot.appendingPathComponent(operation.scriptName)
            guard manager.fileExists(atPath: url.path) else {
                throw ResearchExecutionError.scriptMissing(operation.rawValue)
            }
            return url
        }
        var candidates: [URL] = []
        if let resources = Bundle.main.resourceURL {
            candidates.append(resources.appendingPathComponent("ExecutionScripts", isDirectory: true))
        }
        if let resources = Bundle(for: ResearchExecutionService.self).resourceURL {
            candidates.append(resources.appendingPathComponent("ExecutionScripts", isDirectory: true))
        }
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("ExecutionScripts", isDirectory: true)
        candidates.append(source)
        for directory in candidates {
            let url = directory.appendingPathComponent(operation.scriptName)
            if manager.fileExists(atPath: url.path) { return url }
        }
        throw ResearchExecutionError.scriptMissing(operation.rawValue)
    }

    func scriptSHA256(for operation: ResearchScriptOperation) throws -> String {
        let url = try scriptURL(for: operation)
        let data = try Data(contentsOf: url)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Arguments are constructed only by the reviewed CSV/chemistry adapters.
    /// Model-facing tools cannot supply an executable, script or environment.
    func runFixed(
        operation: ResearchScriptOperation,
        arguments: [String],
        workingDirectory: URL? = nil,
        timeout: TimeInterval = 60,
        outputLimit: Int = 32_000,
        standardInput: Data? = nil
    ) async throws -> ResearchProcessResult {
        let runtime = await detectRuntime()
        guard let executable = runtime.executable, runtime.pythonAvailable else {
            throw ResearchExecutionError.pythonUnavailable(runtime.detectionMessage ?? "未找到 Python")
        }
        let script = try scriptURL(for: operation)
        return try await runner.run(
            executable: executable,
            arguments: [script.path] + arguments,
            workingDirectory: workingDirectory,
            timeout: timeout,
            outputLimit: outputLimit,
            standardInput: standardInput
        )
    }
}


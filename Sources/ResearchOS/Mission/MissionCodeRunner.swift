import Foundation
import CryptoKit
import Darwin

enum MissionCodeRunnerError: LocalizedError, Equatable {
    case sandboxUnavailable
    case pythonUnavailable
    case invalidRequest(String)
    case executionFailed(String)

    var errorDescription: String? {
        switch self {
        case .sandboxUnavailable:
            "/usr/bin/sandbox-exec 不存在；拒绝在无沙箱状态下执行代码。"
        case .pythonUnavailable:
            "未找到可用的 Python 解释器（优先 /opt/homebrew/bin/python3，其次 /usr/bin/python3）。"
        case .invalidRequest(let message):
            "代码执行请求无效：\(message)"
        case .executionFailed(let message):
            "代码进程启动/等待失败：\(message)"
        }
    }
}

/// Executes model-generated Python in a macOS sandbox.
///
/// The request supplies no arguments or environment: both are fixed here.
/// `logRelativePath` points at the stdout log; stderr is its sibling
/// `<taskID>.stderr.log`.
enum MissionCodeRunner {
    static let outputLimit = 1_048_576

    private static let sandboxExecutable = "/usr/bin/sandbox-exec"
    private static let pythonCandidates = [
        "/opt/homebrew/bin/python3",
        "/usr/local/bin/python3",
        "/Library/Developer/CommandLineTools/usr/bin/python3",
        "/usr/bin/python3",
    ]

    static func run(
        _ request: MissionCodeRequest,
        authorizedReadDirectories: [URL] = []
    ) async throws -> MissionCodeResult {
        let box = RequestBox(value: request)
        let authorizedDirectories = authorizedReadDirectories
        let result = try await Task.detached(priority: .userInitiated) {
            try ResultBox(value: execute(box.value, authorizedReadDirectories: authorizedDirectories))
        }.value
        return result.value
    }

    private static func execute(
        _ request: MissionCodeRequest,
        authorizedReadDirectories: [URL]
    ) throws -> MissionCodeResult {
        let fileManager = FileManager.default
        guard fileManager.isExecutableFile(atPath: sandboxExecutable) else {
            throw MissionCodeRunnerError.sandboxUnavailable
        }
        guard let python = pythonCandidates.first(where: {
            fileManager.isExecutableFile(atPath: $0)
        }) else {
            throw MissionCodeRunnerError.pythonUnavailable
        }
        guard request.timeout.isFinite, request.timeout > 0 else {
            throw MissionCodeRunnerError.invalidRequest("timeout 必须是有限正数")
        }

        let mission = URL(fileURLWithPath: request.missionDirectory.path, isDirectory: true)
            .standardizedFileURL
        guard !mission.path.isEmpty, mission.path != "/" else {
            throw MissionCodeRunnerError.invalidRequest("Mission 目录无效")
        }

        let codeDirectory = mission.appendingPathComponent("code", isDirectory: true)
        let logsDirectory = mission.appendingPathComponent("logs", isDirectory: true)
        let temporaryDirectory = logsDirectory.appendingPathComponent("tmp", isDirectory: true)
        let matplotlibDirectory = temporaryDirectory.appendingPathComponent("matplotlib", isDirectory: true)
        try fileManager.createDirectory(at: codeDirectory, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: logsDirectory, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: matplotlibDirectory, withIntermediateDirectories: true)

        let safeName = sanitizedName(request.suggestedName)
        let codeFileName = "\(request.taskID.uuidString.lowercased())-\(safeName).py"
        let codeURL = codeDirectory.appendingPathComponent(codeFileName)
        let stdoutURL = logsDirectory.appendingPathComponent(
            "\(request.taskID.uuidString.lowercased()).stdout.log"
        )
        let stderrURL = logsDirectory.appendingPathComponent(
            "\(request.taskID.uuidString.lowercased()).stderr.log"
        )

        let codeData = Data(request.code.utf8)
        try codeData.write(to: codeURL, options: .atomic)
        try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: codeURL.path)
        let codeSHA256 = SHA256.hash(data: codeData).map { String(format: "%02x", $0) }.joined()

        let environment = makeEnvironment(
            mission: mission,
            temporaryDirectory: temporaryDirectory,
            matplotlibDirectory: matplotlibDirectory
        )
        let readAuthorization = try validatedReadDirectories(
            authorizedReadDirectories,
            mission: mission
        )
        let profile = sandboxProfile(
            missionPath: mission.path,
            canonicalMissionPath: canonicalPath(mission.path),
            authorizedReadDirectories: readAuthorization.standard,
            canonicalAuthorizedReadDirectories: readAuthorization.real,
            runtimeReadPaths: runtimeReadPaths(forPython: python),
            allowNetwork: request.allowNetwork
        )

        let codeRelativePath = relativePath(codeURL, from: mission)
        let stdoutRelativePath = relativePath(stdoutURL, from: mission)
        let stderrRelativePath = relativePath(stderrURL, from: mission)
        let baseline = try snapshot(mission: mission)

        let startedAt = Date()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        let stdoutCollector = try PipeCollector(
            readHandle: stdoutPipe.fileHandleForReading,
            logURL: stdoutURL,
            limit: outputLimit
        )
        let stderrCollector = try PipeCollector(
            readHandle: stderrPipe.fileHandleForReading,
            logURL: stderrURL,
            limit: outputLimit
        )
        stdoutCollector.start()
        stderrCollector.start()

        let outcome: ProcessOutcome
        do {
            outcome = try spawnAndWait(
                executable: sandboxExecutable,
                arguments: ["-p", profile, python, "-B", codeURL.path],
                environment: environment,
                workingDirectory: mission,
                timeout: request.timeout,
                stdoutPipe: stdoutPipe,
                stderrPipe: stderrPipe
            )
        } catch {
            stdoutCollector.cancel()
            stderrCollector.cancel()
            throw error
        }

        _ = stdoutCollector.waitForEOF(timeout: 2)
        _ = stderrCollector.waitForEOF(timeout: 2)
        let stdout = stdoutCollector.finish(note: nil)
        let stderr = stderrCollector.finish(note: outcome.timeoutNote)

        let current = try snapshot(mission: mission)
        let excluded: Set<String> = [
            codeRelativePath,
            stdoutRelativePath,
            stderrRelativePath,
        ]
        let produced = current.compactMap { path, signature -> String? in
            if excluded.contains(path) { return nil }
            if let old = baseline[path], old == signature { return nil }
            return path
        }.sorted()

        return MissionCodeResult(
            exitCode: outcome.exitCode,
            stdout: stdout,
            stderr: stderr,
            startedAt: startedAt,
            finishedAt: Date(),
            codeSHA256: codeSHA256,
            logRelativePath: stdoutRelativePath,
            producedRelativePaths: produced,
            environment: environment
        )
    }

    private static func sanitizedName(_ suggested: String) -> String {
        let lastComponent = (suggested as NSString).lastPathComponent
        let illegal = CharacterSet(charactersIn: "/\\:\0")
            .union(.newlines)
            .union(.controlCharacters)
        let cleaned = lastComponent.unicodeScalars.map { scalar -> Character in
            illegal.contains(scalar) ? "-" : Character(scalar)
        }
        var name = String(cleaned)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if name.lowercased().hasSuffix(".py") {
            name.removeLast(3)
        }
        if name.isEmpty || name == "." || name == ".." {
            name = "script"
        }
        if name.count > 80 {
            name = String(name.prefix(80))
        }
        return name
    }

    private static func makeEnvironment(
        mission: URL,
        temporaryDirectory: URL,
        matplotlibDirectory: URL
    ) -> [String: String] {
        [
            "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": mission.path,
            "TMPDIR": temporaryDirectory.path,
            "MPLCONFIGDIR": matplotlibDirectory.path,
            "XDG_CACHE_HOME": temporaryDirectory.appendingPathComponent("cache", isDirectory: true).path,
            "PYTHONIOENCODING": "utf-8",
            "PYTHONUNBUFFERED": "1",
            "PYTHONDONTWRITEBYTECODE": "1",
            "LC_ALL": "en_US.UTF-8",
            "LANG": "en_US.UTF-8",
        ]
    }

    private static func validatedReadDirectories(
        _ directories: [URL],
        mission: URL
    ) throws -> (standard: [String], real: [String]) {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let missionRoot = canonicalPath(mission.path) ?? mission.path
        var standard: [String] = []
        var real: [String] = []

        for directory in directories {
            let candidate = directory.standardizedFileURL
            var isDirectory: ObjCBool = false
            guard candidate.isFileURL,
                  FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else {
                throw MissionCodeRunnerError.invalidRequest("额外读取目录必须是已存在的本地目录")
            }
            guard let resolved = canonicalPath(candidate.path) else {
                throw MissionCodeRunnerError.invalidRequest("无法解析额外读取目录的真实路径")
            }
            guard !MissionSandboxProfile.isBroadUserRoot(candidate.path, home: home),
                  !MissionSandboxProfile.isBroadUserRoot(resolved, home: canonicalPath(home) ?? home),
                  resolved != "/" else {
                throw MissionCodeRunnerError.invalidRequest("拒绝把整个用户目录或 home 作为额外读取范围")
            }
            // Runtime/system roots are already read-only. Do not let an import
            // turn a broad system root into a writable or redundant grant.
            if MissionSandboxProfile.runtimeReadPaths.contains(where: {
                MissionSandboxProfile.isPath(resolved, within: $0) && $0 == resolved
            }) || resolved == "/Users" {
                throw MissionCodeRunnerError.invalidRequest("额外读取目录范围过宽")
            }
            if !MissionSandboxProfile.isPath(resolved, within: missionRoot) {
                standard.append(candidate.path)
                real.append(resolved)
            }
        }
        return (standard, real)
    }

    private static func runtimeReadPaths(forPython python: String) -> [String] {
        var paths: [String] = []
        if let resolved = canonicalPath(python) {
            let executableDirectory = URL(fileURLWithPath: resolved).deletingLastPathComponent().path
            paths.append(executableDirectory)
            paths.append(URL(fileURLWithPath: python).deletingLastPathComponent().path)
            var cursor = URL(fileURLWithPath: resolved).deletingLastPathComponent()
            for _ in 0..<8 {
                let path = cursor.path
                let versionsDirectory = cursor.deletingLastPathComponent().lastPathComponent
                if versionsDirectory == "Versions",
                   path.contains("/Python.framework/") || path.contains("/Python3.framework/"),
                   cursor.lastPathComponent.first?.isNumber == true {
                    paths.append(path)
                    break
                }
                if path.hasSuffix("/Cellar/python@3.11")
                    || path.hasSuffix("/Cellar/python@3.12")
                    || path.hasSuffix("/Cellar/python@3.13")
                    || path.hasSuffix("/Cellar/python@3.14") {
                    paths.append(path)
                    break
                }
                cursor.deleteLastPathComponent()
            }
        }
        if python.hasPrefix("/opt/homebrew/") {
            paths.append("/opt/homebrew/lib")
        }
        if python.hasPrefix("/usr/local/") {
            paths.append("/usr/local/lib")
        }
        return paths
    }

    private static func sandboxProfile(
        missionPath: String,
        canonicalMissionPath: String?,
        authorizedReadDirectories: [String],
        canonicalAuthorizedReadDirectories: [String],
        runtimeReadPaths: [String],
        allowNetwork: Bool
    ) -> String {
        MissionSandboxProfile.make(.init(
            missionPath: missionPath,
            canonicalMissionPath: canonicalMissionPath,
            authorizedReadDirectories: authorizedReadDirectories,
            canonicalAuthorizedReadDirectories: canonicalAuthorizedReadDirectories,
            runtimeReadPaths: runtimeReadPaths,
            allowNetwork: allowNetwork
        ))
    }

    private static func canonicalPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func relativePath(_ url: URL, from mission: URL) -> String {
        let base = mission.path.hasSuffix("/") ? mission.path : mission.path + "/"
        let path = url.standardizedFileURL.path
        if path.hasPrefix(base) {
            return String(path.dropFirst(base.count))
        }
        return url.lastPathComponent
    }

    private static func spawnAndWait(
        executable: String,
        arguments: [String],
        environment: [String: String],
        workingDirectory: URL,
        timeout: TimeInterval,
        stdoutPipe: Pipe,
        stderrPipe: Pipe
    ) throws -> ProcessOutcome {
        let stdoutRead = stdoutPipe.fileHandleForReading.fileDescriptor
        let stdoutWrite = stdoutPipe.fileHandleForWriting.fileDescriptor
        let stderrRead = stderrPipe.fileHandleForReading.fileDescriptor
        let stderrWrite = stderrPipe.fileHandleForWriting.fileDescriptor

        var fileActions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fileActions)
        defer { posix_spawn_file_actions_destroy(&fileActions) }

        posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&fileActions, stdoutWrite, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&fileActions, stderrWrite, STDERR_FILENO)
        posix_spawn_file_actions_addclose(&fileActions, stdoutRead)
        posix_spawn_file_actions_addclose(&fileActions, stdoutWrite)
        posix_spawn_file_actions_addclose(&fileActions, stderrRead)
        posix_spawn_file_actions_addclose(&fileActions, stderrWrite)
        posix_spawn_file_actions_addchdir_np(&fileActions, workingDirectory.path)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP))
        posix_spawnattr_setpgroup(&attributes, 0)

        let argvStrings = [executable] + arguments
        var argv: [UnsafeMutablePointer<CChar>?] = argvStrings.map { strdup($0) }
        defer { argv.compactMap { $0 }.forEach { free($0) } }
        argv.append(nil)

        var envp: [UnsafeMutablePointer<CChar>?] = environment
            .sorted { $0.key < $1.key }
            .map { strdup("\($0.key)=\($0.value)") }
        defer { envp.compactMap { $0 }.forEach { free($0) } }
        envp.append(nil)

        var pid: pid_t = 0
        let spawnStatus = posix_spawn(
            &pid,
            executable,
            &fileActions,
            &attributes,
            &argv,
            &envp
        )
        stdoutPipe.fileHandleForWriting.closeFile()
        stderrPipe.fileHandleForWriting.closeFile()
        guard spawnStatus == 0 else {
            throw MissionCodeRunnerError.executionFailed(
                String(cString: strerror(spawnStatus))
            )
        }

        let processStarted = Date()
        var waitStatus: Int32 = 0
        var timedOut = false
        while true {
            let waited = waitpid(pid, &waitStatus, WNOHANG)
            if waited == pid { break }
            if waited < 0 {
                if errno == EINTR { continue }
                kill(-pid, SIGKILL)
                kill(pid, SIGKILL)
                throw MissionCodeRunnerError.executionFailed("waitpid 失败：\(errnoString())")
            }
            if Date().timeIntervalSince(processStarted) >= timeout {
                timedOut = true
                kill(-pid, SIGKILL)
                kill(pid, SIGKILL)
                while waitpid(pid, &waitStatus, 0) < 0 && errno == EINTR {}
                break
            }
            usleep(20_000)
        }

        if timedOut {
            return ProcessOutcome(
                exitCode: -9,
                timeoutNote: "\n[MissionCodeRunner] 超时（\(timeout) 秒）；已向进程组发送 SIGKILL，exitCode=-9。\n"
            )
        }

        return ProcessOutcome(exitCode: exitCode(fromWaitStatus: waitStatus), timeoutNote: nil)
    }

    private static func exitCode(fromWaitStatus status: Int32) -> Int32 {
        if (status & 0x7f) == 0 {
            return (status >> 8) & 0xff
        }
        let signal = status & 0x7f
        return 128 + signal
    }

    private static func errnoString() -> String {
        String(cString: strerror(errno))
    }

    private static func snapshot(mission: URL) throws -> [String: FileSignature] {
        let resolvedPath = canonicalPath(mission.path)
        let resolvedMission = URL(fileURLWithPath: resolvedPath ?? mission.path, isDirectory: true)
        guard let enumerator = FileManager.default.enumerator(
            at: resolvedMission,
            includingPropertiesForKeys: nil,
            options: []
        ) else {
            throw MissionCodeRunnerError.executionFailed("无法遍历 Mission 目录")
        }
        let basePath = resolvedMission.path.hasSuffix("/")
            ? resolvedMission.path
            : resolvedMission.path + "/"
        var result: [String: FileSignature] = [:]
        for case let url as URL in enumerator {
            guard url.path.hasPrefix(basePath) else { continue }
            let relative = String(url.path.dropFirst(basePath.count))
            var info = stat()
            guard lstat(url.path, &info) == 0 else { continue }
            let fileType = info.st_mode & S_IFMT
            guard fileType != S_IFDIR else { continue }
            result[relative] = FileSignature(
                size: info.st_size,
                mode: info.st_mode,
                modifiedSeconds: info.st_mtimespec.tv_sec,
                modifiedNanoseconds: info.st_mtimespec.tv_nsec,
                changedSeconds: info.st_ctimespec.tv_sec,
                changedNanoseconds: info.st_ctimespec.tv_nsec
            )
        }
        return result
    }
}

private struct ProcessOutcome {
    let exitCode: Int32
    let timeoutNote: String?
}

private struct FileSignature: Equatable {
    let size: off_t
    let mode: mode_t
    let modifiedSeconds: time_t
    let modifiedNanoseconds: Int
    let changedSeconds: time_t
    let changedNanoseconds: Int
}

private final class PipeCollector: @unchecked Sendable {
    private let readHandle: FileHandle
    private let logHandle: FileHandle
    private let limit: Int
    private let lock = NSLock()
    private let eofGroup = DispatchGroup()
    private var data = Data()
    private var exceededLimit = false
    private var finalized = false

    init(readHandle: FileHandle, logURL: URL, limit: Int) throws {
        self.readHandle = readHandle
        FileManager.default.createFile(atPath: logURL.path, contents: Data())
        logHandle = try FileHandle(forWritingTo: logURL)
        try logHandle.truncate(atOffset: 0)
        try logHandle.seek(toOffset: 0)
        self.limit = limit
        eofGroup.enter()
    }

    func start() {
        Thread.detachNewThread { [weak self] in
            guard let self else { return }
            defer { self.eofGroup.leave() }
            while true {
                let chunk = self.readHandle.readData(ofLength: 16_384)
                if chunk.isEmpty { break }
                self.consume(chunk)
            }
        }
    }

    func waitForEOF(timeout seconds: TimeInterval) -> Bool {
        let result = eofGroup.wait(timeout: .now() + .milliseconds(Int(seconds * 1000)))
        return result == .success
    }

    func cancel() {
        lock.lock()
        finalized = true
        lock.unlock()
        try? readHandle.close()
        try? logHandle.close()
    }

    private func consume(_ chunk: Data) {
        lock.lock()
        defer { lock.unlock() }
        guard !finalized else { return }
        let remaining = max(0, limit - data.count)
        if remaining > 0 {
            let accepted = chunk.prefix(remaining)
            data.append(accepted)
            try? logHandle.write(contentsOf: accepted)
        }
        if chunk.count > remaining {
            exceededLimit = true
        }
    }

    func finish(note: String?) -> String {
        lock.lock()
        defer { lock.unlock() }
        guard !finalized else {
            return String(decoding: data, as: UTF8.self)
        }

        var annotation = note ?? ""
        if exceededLimit {
            annotation += "\n[MissionCodeRunner: output truncated at \(limit) bytes]\n"
        }
        var suffix = Data(annotation.utf8)
        if data.count + suffix.count > limit, !exceededLimit {
            exceededLimit = true
            annotation += "\n[MissionCodeRunner: output truncated at \(limit) bytes]\n"
            suffix = Data(annotation.utf8)
        }
        if suffix.count > limit {
            suffix = suffix.suffix(limit)
        }
        let prefixLength = max(0, limit - suffix.count)
        if data.count > prefixLength {
            data.count = prefixLength
        }
        data.append(suffix)

        finalized = true
        try? logHandle.truncate(atOffset: 0)
        try? logHandle.seek(toOffset: 0)
        try? logHandle.write(contentsOf: data)
        try? logHandle.synchronize()
        try? logHandle.close()
        try? readHandle.close()
        return String(decoding: data, as: UTF8.self)
    }
}

private struct RequestBox: @unchecked Sendable {
    let value: MissionCodeRequest
}

private struct ResultBox: @unchecked Sendable {
    let value: MissionCodeResult
}

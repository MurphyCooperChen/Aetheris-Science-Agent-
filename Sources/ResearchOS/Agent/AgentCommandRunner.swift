import Foundation
import Darwin

/// Restricted command execution for ordinary Agent conversations. This is not
/// a PTY and does not install dependencies. The command is an argv array (no
/// shell interpretation), runs inside the same sandbox profile as Mission
/// Python helpers, starts with an empty interactive environment, and is
/// cancelled as a process group on timeout.
enum AgentCommandRunner {
    static let outputLimit = 256_000
    static let allowedExecutables = [
        "/bin/ls", "/bin/cat", "/bin/pwd", "/bin/echo", "/bin/mkdir", "/bin/rm",
        "/bin/cp", "/bin/mv", "/usr/bin/grep", "/usr/bin/find", "/usr/bin/head",
        "/usr/bin/tail", "/usr/bin/wc", "/usr/bin/sort", "/usr/bin/uniq",
        "/usr/bin/diff", "/usr/bin/git", "/usr/bin/python3",
        "/opt/homebrew/bin/python3", "/usr/local/bin/python3"
    ]

    struct Result: Equatable {
        var exitCode: Int32
        var stdout: String
        var stderr: String
        var timedOut: Bool
        var duration: TimeInterval
    }

    static func validate(command: [String]) throws -> String {
        guard !command.isEmpty, command.count <= 64 else {
            throw ResearchToolError.invalidArguments("command 必须是非空 argv 数组，最多 64 项；不要传入一整段 shell 脚本")
        }
        let executable = command[0]
        let resolved = allowedExecutables.first { $0 == executable }
            ?? allowedExecutables.first { URL(fileURLWithPath: $0).lastPathComponent == executable && !executable.contains("/") }
        guard let resolved else {
            throw ResearchToolError.notAuthorized("可执行文件不在受限白名单中：\(executable)。本次不实现依赖安装或任意 shell。")
        }
        guard FileManager.default.isExecutableFile(atPath: resolved) else {
            throw ResearchToolError.invalidArguments("可执行文件不存在：\(resolved)")
        }
        let arguments = Array(command.dropFirst())
        guard arguments.allSatisfy({ $0.count <= 8_192 }),
              !arguments.contains(where: { $0.contains("\0") || $0.contains("\n") && executable.hasSuffix("python3") }) else {
            throw ResearchToolError.invalidArguments("命令参数包含无效字符或超长内容")
        }
        if resolved.hasSuffix("/git") {
            let readOnly: Set<String> = ["status", "diff", "log", "show", "rev-parse", "ls-files"]
            guard let subcommand = arguments.first, readOnly.contains(subcommand) else {
                throw ResearchToolError.notAuthorized("本批 Git 仅允许 status/diff/log/show/rev-parse/ls-files；写入、提交、回滚和 push 尚未开放")
            }
        }
        if resolved.hasSuffix("/find") {
            // `-o` is find's OR expression, not an output option. Execute and
            // write primitives must all be denied; checking only -fprint
            // would leave -exec/-delete as easy whitelist bypasses.
            let forbidden: Set<String> = [
                "--exec", "-exec", "-execdir", "-ok", "-okdir", "-delete",
                "-fprint", "-fprint0", "-fprintf", "-fls",
            ]
            if arguments.contains(where: { argument in
                let token = argument.split(separator: "=", maxSplits: 1).first.map(String.init) ?? argument
                return forbidden.contains(token)
            }) {
                throw ResearchToolError.notAuthorized("find 仅允许只读表达式；-exec/-ok/-delete/-fprint 等执行或写文件参数被禁止")
            }
        }
        if resolved.hasSuffix("/git") {
            let lowered = arguments.map { $0.lowercased() }
            if lowered.contains("--ext-diff") || lowered.contains("--textconv") ||
                lowered.contains(where: { $0 == "--output" || $0.hasPrefix("--output=") }) {
                throw ResearchToolError.notAuthorized("Git 只读命令不得调用外部 diff/textconv 或写入输出文件")
            }
        }
        return resolved
    }

    static func isDestructive(_ command: [String]) -> Bool {
        guard let executable = command.first else { return true }
        let name = URL(fileURLWithPath: executable).lastPathComponent
        if ["rm", "mv", "cp", "mkdir"].contains(name) { return true }
        if name.contains("python") { return true }
        if name == "git" { return false }
        return command.dropFirst().contains { ["--output", "-o", ">", ">>"].contains($0) }
    }

    static func run(
        command: [String],
        root: URL,
        timeout: TimeInterval,
        networkAllowed: Bool = false
    ) async throws -> Result {
        let executable = try validate(command: command)
        guard timeout >= 1, timeout <= 120, timeout.isFinite else {
            throw ResearchToolError.invalidArguments("timeout_seconds 必须在 1...120 之间")
        }
        let rootPath = root.standardizedFileURL.path
        let canonical = realpathString(rootPath) ?? rootPath
        guard rootPath != "/", !MissionSandboxProfile.isBroadUserRoot(rootPath, home: FileManager.default.homeDirectoryForCurrentUser.path) else {
            throw ResearchToolError.notAuthorized("拒绝在整个用户目录或根目录运行命令；请选择具体工作区")
        }
        let protected = AgentWorkspaceTools.reservedFiles.map { rootPath + "/" + $0 }
            + AgentWorkspaceTools.reservedDirectories.map { rootPath + "/" + $0 }
        let profile = MissionSandboxProfile.make(.init(
            missionPath: rootPath,
            canonicalMissionPath: canonical,
            protectedWritePaths: protected,
            allowNetwork: networkAllowed
        ))
        let argv = ["/usr/bin/sandbox-exec", "-p", profile, executable] + Array(command.dropFirst())
        let environment = [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin",
            "HOME": rootPath,
            "TMPDIR": rootPath + "/.agent-tmp",
            "PYTHONIOENCODING": "utf-8",
            "PYTHONDONTWRITEBYTECODE": "1",
            "LC_ALL": "en_US.UTF-8"
        ]
        try? FileManager.default.createDirectory(at: root.appendingPathComponent(".agent-tmp", isDirectory: true), withIntermediateDirectories: true)
        let started = Date()
        return try await Task.detached(priority: .userInitiated) {
            try spawn(argv: argv, environment: environment, cwd: root, timeout: timeout, started: started)
        }.value
    }

    private static func spawn(
        argv: [String], environment: [String: String], cwd: URL,
        timeout: TimeInterval, started: Date
    ) throws -> Result {
        let stdoutPipe = Pipe(), stderrPipe = Pipe()
        let stdout = OutputCollector(handle: stdoutPipe.fileHandleForReading, limit: outputLimit)
        let stderr = OutputCollector(handle: stderrPipe.fileHandleForReading, limit: outputLimit)
        stdout.start(); stderr.start()

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, stdoutPipe.fileHandleForWriting.fileDescriptor, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&actions, stderrPipe.fileHandleForWriting.fileDescriptor, STDERR_FILENO)
        posix_spawn_file_actions_addclose(&actions, stdoutPipe.fileHandleForReading.fileDescriptor)
        posix_spawn_file_actions_addclose(&actions, stdoutPipe.fileHandleForWriting.fileDescriptor)
        posix_spawn_file_actions_addclose(&actions, stderrPipe.fileHandleForReading.fileDescriptor)
        posix_spawn_file_actions_addclose(&actions, stderrPipe.fileHandleForWriting.fileDescriptor)
        posix_spawn_file_actions_addchdir_np(&actions, cwd.path)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP))
        posix_spawnattr_setpgroup(&attributes, 0)

        var argvStrings = argv.map { strdup($0) }
        defer { argvStrings.compactMap { $0 }.forEach { free($0) } }
        argvStrings.append(nil)
        var envStrings = environment.sorted { $0.key < $1.key }.map { strdup("\($0.key)=\($0.value)") }
        defer { envStrings.compactMap { $0 }.forEach { free($0) } }
        envStrings.append(nil)

        var pid: pid_t = 0
        let spawnStatus = posix_spawn(&pid, argv[0], &actions, &attributes, &argvStrings, &envStrings)
        stdoutPipe.fileHandleForWriting.closeFile()
        stderrPipe.fileHandleForWriting.closeFile()
        guard spawnStatus == 0 else {
            stdout.cancel(); stderr.cancel()
            throw ResearchToolError.executionFailed(String(cString: strerror(spawnStatus)))
        }

        let deadline = Date().addingTimeInterval(timeout)
        var status: Int32 = 0
        var timedOut = false
        while waitpid(pid, &status, WNOHANG) == 0 {
            if Date() >= deadline {
                timedOut = true
                kill(-pid, SIGTERM)
                usleep(250_000)
                kill(-pid, SIGKILL)
                break
            }
            usleep(50_000)
        }
        if timedOut {
            for _ in 0..<40 where waitpid(pid, &status, WNOHANG) == 0 { usleep(50_000) }
            if waitpid(pid, &status, WNOHANG) == 0 { kill(pid, SIGKILL); waitpid(pid, &status, 0) }
        }
        _ = waitpid(pid, &status, 0)
        Thread.sleep(forTimeInterval: 0.05)
        let out = stdout.finish(), err = stderr.finish()
        let code: Int32
        if timedOut { code = 124 }
        else if (status & 0x7f) == 0 { code = (status >> 8) & 0xff }
        else if (status & 0x7f) != 0x7f { code = 128 + (status & 0x7f) }
        else { code = -1 }
        return Result(exitCode: code, stdout: out, stderr: err, timedOut: timedOut, duration: Date().timeIntervalSince(started))
    }

    private static func realpathString(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

private final class OutputCollector: @unchecked Sendable {
    private let handle: FileHandle
    private let limit: Int
    private let lock = NSLock()
    private var data = Data()
    private var truncated = false
    private var source: DispatchSourceRead?

    init(handle: FileHandle, limit: Int) {
        self.handle = handle
        self.limit = limit
    }

    func start() {
        let source = DispatchSource.makeReadSource(fileDescriptor: handle.fileDescriptor, queue: .global(qos: .userInitiated))
        source.setEventHandler { [weak self] in
            guard let self else { return }
            let chunk = self.handle.readData(ofLength: 16_384)
            guard !chunk.isEmpty else { return }
            self.lock.lock()
            let remaining = self.limit - self.data.count
            if remaining > 0 { self.data.append(chunk.prefix(remaining)) }
            if chunk.count > remaining { self.truncated = true }
            self.lock.unlock()
        }
        source.setCancelHandler { [weak self] in try? self?.handle.close() }
        self.source = source
        source.resume()
    }

    func finish() -> String {
        source?.cancel()
        source = nil
        lock.lock()
        let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        let suffix = truncated ? "\n[输出超过 \(limit) bytes，已截断]" : ""
        lock.unlock()
        return text + suffix
    }

    func cancel() { source?.cancel(); source = nil }
}

import Foundation
import Darwin

// MARK: - 取消标志

/// 工具调用取消 → 杀死进程组。独立于 Task 的取消传播（detached 任务不继承取消）。
private final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flagged = false

    func set() {
        lock.lock()
        flagged = true
        lock.unlock()
    }

    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return flagged
    }
}

// MARK: - 输出采集

/// 增量输出采集器（对照 codex-rs/core/src/unified_exec/output.rs 的 CapturedStream）。
/// - 单一合并流（stdout+stderr dup 到同一管道，等价 PTY 合并行为）；
/// - 有界：达到 limit 后停止追加并标记截断；
/// - 按字节偏移做增量读取，且持有未完成的 UTF-8 尾部，保证任意快照边界都是合法字符边界。
final class CodexOutputCollector: @unchecked Sendable {
    private let handle: FileHandle
    private let limit: Int
    private let lock = NSLock()
    private var data = Data()
    private var pending = Data()
    private var truncated = false
    private var source: DispatchSourceRead?

    init(handle: FileHandle, limit: Int) {
        self.handle = handle
        self.limit = max(1_000, limit)
    }

    func start() {
        let source = DispatchSource.makeReadSource(
            fileDescriptor: handle.fileDescriptor,
            queue: .global(qos: .userInitiated)
        )
        source.setEventHandler { [weak self] in self?.pump() }
        let handle = self.handle
        source.setCancelHandler { try? handle.close() }
        self.source = source
        source.resume()
    }

    private func pump() {
        let chunk = handle.readData(ofLength: 16_384)
        guard !chunk.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        guard !truncated else { return }
        var bytes = pending + chunk
        pending = Data()
        if let cut = Self.incompleteTailStart(bytes) {
            pending = bytes[cut...]
            bytes = bytes.prefix(cut)
        }
        let room = limit - data.count
        if bytes.count > room {
            if room > 0 { data.append(bytes.prefix(room)) }
            truncated = true
            pending = Data()
        } else {
            data.append(bytes)
        }
    }

    /// 返回不完整 UTF-8 序列的起始下标；完整则返回 nil。
    private static func incompleteTailStart(_ bytes: Data) -> Int? {
        let count = bytes.count
        guard count > 0 else { return nil }
        var index = count - 1
        var continuations = 0
        while index >= 0, (bytes[index] & 0xC0) == 0x80 {
            index -= 1
            continuations += 1
            if continuations > 3 { return nil }
        }
        guard index >= 0 else { return nil }
        let lead = bytes[index]
        let expected: Int
        if lead & 0x80 == 0 {
            expected = 1
        } else if lead & 0xE0 == 0xC0 {
            expected = 2
        } else if lead & 0xF0 == 0xE0 {
            expected = 3
        } else if lead & 0xF8 == 0xF0 {
            expected = 4
        } else {
            return nil
        }
        let actual = count - index
        return actual < expected ? index : nil
    }

    var byteCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return data.count
    }

    func text(fromByte offset: Int) -> String {
        lock.lock()
        defer { lock.unlock() }
        guard offset <= data.count else { return "" }
        let slice = data.subdata(in: offset..<data.count)
        var text = String(decoding: slice, as: UTF8.self)
        if truncated {
            text += "\n[输出超过 \(limit) bytes，已截断]"
        }
        return text
    }

    func finish() {
        source?.cancel()
        source = nil
    }

    deinit {
        source?.cancel()
    }
}

// MARK: - 统一 exec 会话

/// exec_command / write_stdin 的进程会话管理（对照 codex-rs/core/src/unified_exec/）。
/// - 命令以 `shell -c cmd` 执行，包在 sandbox-exec 工作区沙箱中（网络禁止、写限工作区）；
/// - yield_time_ms 内未退出 → 返回 session_id，进程保留，由 write_stdin 续传 stdin 并继续收集输出；
/// - 会话有绝对生存期，到期自动杀死；宿主释放时杀死全部会话；调用被取消时杀死进程组。
final class CodexUnifiedExec: @unchecked Sendable {
    static let sessionLifetime: TimeInterval = 600

    enum Outcome {
        case finished(Finished)
        case running(sessionID: Int, output: String, wallTime: TimeInterval)

        struct Finished {
            var exitCode: Int32
            var output: String
            var wallTime: TimeInterval
            /// 被会话生存期终止时的毫秒数。
            var timeoutMs: Int?
            var cancelled: Bool
        }
    }

    private struct Session {
        var pid: pid_t
        var stdin: FileHandle
        var collector: CodexOutputCollector
        var deliveredBytes: Int
        var deadline: Date
    }

    private struct SpawnResult {
        var pid: pid_t = 0
        var exited = false
        var exitCode: Int32 = -1
        var cancelled = false
        var yieldExpired = false
        var spawnErrno: Int32 = 0
    }

    private let lock = NSLock()
    private var sessions: [Int: Session] = [:]
    private var nextSessionID = 1
    /// waitpid 可能来自轮询线程与到期清理线程；串行化避免重复 reap（Review P1-7）。
    private static let reapLock = NSLock()

    init() {
        // 写入已退出子进程的 stdin 不得杀死本进程；FileHandle.write 依赖 SIGPIPE 被忽略。
        signal(SIGPIPE, SIG_IGN)
    }

    deinit {
        killAll()
    }

    // MARK: start

    func start(
        cmd: String,
        workdir: URL,
        profile: String?,
        shell: String,
        yieldTimeMs: Int,
        maxOutputTokens: Int
    ) async -> Outcome {
        let yield = min(max(yieldTimeMs, 250), 30_000)
        let limit = min(256_000, max(4_000, maxOutputTokens * 4))
        let tmp = workdir.appendingPathComponent(".agent-tmp", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        let stdinPipe = Pipe()
        let outputPipe = Pipe()
        let collector = CodexOutputCollector(
            handle: outputPipe.fileHandleForReading,
            limit: limit
        )
        collector.start()
        let stdinWrite = stdinPipe.fileHandleForWriting
        let started = Date()
        let flag = CancelFlag()
        let yieldDeadline = started.addingTimeInterval(TimeInterval(yield) / 1_000)

        let result = await withTaskCancellationHandler(operation: {
            await Task.detached(priority: .userInitiated) { () -> SpawnResult in
                // profile == nil（danger-full-access）时不包装 sandbox-exec。
                let argv = profile.map {
                    ["/usr/bin/sandbox-exec", "-p", $0, shell, "-c", cmd]
                } ?? [shell, "-c", cmd]
                return Self.spawnWait(
                    argv: argv,
                    environment: Self.environment(home: workdir.path),
                    cwd: workdir,
                    stdinRead: stdinPipe.fileHandleForReading.fileDescriptor,
                    stdinWrite: stdinWrite.fileDescriptor,
                    outRead: outputPipe.fileHandleForReading.fileDescriptor,
                    outWrite: outputPipe.fileHandleForWriting.fileDescriptor,
                    yieldDeadline: yieldDeadline,
                    flag: flag
                )
            }.value
        }, onCancel: {
            flag.set()
        })

        // 父进程关闭子进程侧副本；stdinWrite 与 outRead 留给会话。
        stdinPipe.fileHandleForReading.closeFile()
        outputPipe.fileHandleForWriting.closeFile()

        if result.spawnErrno != 0 {
            collector.finish()
            stdinWrite.closeFile()
            let message = String(cString: strerror(result.spawnErrno))
            return .finished(.init(
                exitCode: -1,
                output: "exec_command failed: \(message)",
                wallTime: Date().timeIntervalSince(started),
                timeoutMs: nil,
                cancelled: false
            ))
        }

        if result.exited {
            try? await Task.sleep(nanoseconds: 50_000_000)
            stdinWrite.closeFile()
            collector.finish()
            return .finished(.init(
                exitCode: result.exitCode,
                output: collector.text(fromByte: 0),
                wallTime: Date().timeIntervalSince(started),
                timeoutMs: nil,
                cancelled: result.cancelled
            ))
        }

        // yield 到期，进程仍在运行 → 建立会话。
        let id = register(
            pid: result.pid,
            stdin: stdinWrite,
            collector: collector,
            started: started
        )
        return .running(
            sessionID: id,
            output: collector.text(fromByte: 0),
            wallTime: Date().timeIntervalSince(started)
        )
    }

    // MARK: write_stdin

    /// 续传会话。返回 nil 表示会话不存在或已过期。
    func write(sessionID: Int, chars: String, yieldTimeMs: Int) async -> Outcome? {
        guard let session = peek(sessionID: sessionID) else { return nil }
        let now = Date()
        if now >= session.deadline {
            terminate(sessionID: sessionID)
            let delta = session.collector.text(fromByte: session.deliveredBytes)
            return .finished(.init(
                exitCode: 124,
                output: delta,
                wallTime: CodexUnifiedExec.sessionLifetime,
                timeoutMs: Int(CodexUnifiedExec.sessionLifetime * 1_000),
                cancelled: false
            ))
        }

        if !chars.isEmpty {
            try? session.stdin.write(contentsOf: Data(chars.utf8))
        }

        let yield: Int
        if chars.isEmpty {
            yield = min(max(yieldTimeMs > 0 ? yieldTimeMs : 5_000, 5_000), 300_000)
        } else {
            yield = min(max(yieldTimeMs > 0 ? yieldTimeMs : 250, 250), 30_000)
        }
        let callStart = Date()
        let flag = CancelFlag()
        let yieldDeadline = callStart.addingTimeInterval(TimeInterval(yield) / 1_000)

        let result = await withTaskCancellationHandler(operation: {
            await Task.detached(priority: .userInitiated) { () -> SpawnResult in
                Self.waitOnly(
                    pid: session.pid,
                    yieldDeadline: yieldDeadline,
                    flag: flag
                )
            }.value
        }, onCancel: {
            flag.set()
        })
        let wallTime = Date().timeIntervalSince(callStart)

        if result.exited {
            try? await Task.sleep(nanoseconds: 50_000_000)
            let delta = session.collector.text(fromByte: session.deliveredBytes)
            // 原子接管：若到期清理已 remove/close，则不重复关闭。
            if let owned = takeSession(sessionID: sessionID) {
                owned.stdin.closeFile()
                owned.collector.finish()
            }
            return .finished(.init(
                exitCode: result.exitCode,
                output: delta,
                wallTime: wallTime,
                timeoutMs: nil,
                cancelled: result.cancelled
            ))
        }

        updateDelivered(sessionID: sessionID, bytes: session.collector.byteCount)
        return .running(
            sessionID: sessionID,
            output: session.collector.text(fromByte: session.deliveredBytes),
            wallTime: wallTime
        )
    }

    // MARK: 会话管理

    private func register(pid: pid_t, stdin: FileHandle, collector: CodexOutputCollector, started: Date) -> Int {
        lock.lock()
        defer { lock.unlock() }
        let id = nextSessionID
        nextSessionID += 1
        sessions[id] = Session(
            pid: pid,
            stdin: stdin,
            collector: collector,
            deliveredBytes: collector.byteCount,
            deadline: started.addingTimeInterval(CodexUnifiedExec.sessionLifetime)
        )
        // 到期自动清理，避免无人轮询的会话成为孤儿进程。
        let lifetime = CodexUnifiedExec.sessionLifetime
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(lifetime * 1_000_000_000))
            self?.expireIfNeeded(sessionID: id)
        }
        return id
    }

    private func peek(sessionID: Int) -> Session? {
        lock.lock()
        defer { lock.unlock() }
        return sessions[sessionID]
    }

    private func updateDelivered(sessionID: Int, bytes: Int) {
        lock.lock()
        defer { lock.unlock() }
        sessions[sessionID]?.deliveredBytes = bytes
    }

    /// 原子移除并返回会话；nil 表示已被其他线程（到期清理/另一等待者）接管。
    private func takeSession(sessionID: Int) -> Session? {
        lock.lock()
        defer { lock.unlock() }
        return sessions.removeValue(forKey: sessionID)
    }

    private func expireIfNeeded(sessionID: Int) {
        guard let session = peek(sessionID: sessionID) else { return }
        guard Date() >= session.deadline else { return }
        terminate(sessionID: sessionID)
    }

    /// 会话生存期到点：原子接管后杀进程组、收尸、关闭句柄。
    private func terminate(sessionID: Int) {
        guard let session = takeSession(sessionID: sessionID) else { return }
        kill(-session.pid, SIGKILL)
        var status: Int32 = 0
        for _ in 0..<40 where Self.waitPid(session.pid, &status, WNOHANG) == 0 {
            usleep(25_000)
        }
        _ = Self.waitPid(session.pid, &status, WNOHANG)
        session.stdin.closeFile()
        session.collector.finish()
    }

    func killAll() {
        lock.lock()
        let all = sessions
        sessions = [:]
        lock.unlock()
        for (_, session) in all {
            kill(-session.pid, SIGKILL)
            var status: Int32 = 0
            _ = Self.waitPid(session.pid, &status, WNOHANG)
            session.stdin.closeFile()
            session.collector.finish()
        }
    }

    /// 串行 waitpid：返回 pid / 0 / -1（ECHILD 表示已被其他等待者回收）。
    private static func waitPid(_ pid: pid_t, _ status: UnsafeMutablePointer<Int32>, _ options: Int32) -> pid_t {
        reapLock.lock()
        defer { reapLock.unlock() }
        return waitpid(pid, status, options)
    }

    // MARK: spawn / wait

    private static func spawnWait(
        argv: [String],
        environment: [String: String],
        cwd: URL,
        stdinRead: Int32,
        stdinWrite: Int32,
        outRead: Int32,
        outWrite: Int32,
        yieldDeadline: Date,
        flag: CancelFlag
    ) -> SpawnResult {
        var result = SpawnResult()

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, stdinRead, STDIN_FILENO)
        posix_spawn_file_actions_adddup2(&actions, outWrite, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&actions, outWrite, STDERR_FILENO)
        // 子进程不得持有本端多余句柄，否则读端永远等不到 EOF。
        for fd in Set([stdinRead, stdinWrite, outRead, outWrite]) where fd > 2 {
            posix_spawn_file_actions_addclose(&actions, fd)
        }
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
        guard spawnStatus == 0 else {
            result.spawnErrno = spawnStatus
            return result
        }
        result.pid = pid
        return waitLoop(pid: pid, yieldDeadline: yieldDeadline, flag: flag, result: result)
    }

    private static func waitOnly(pid: pid_t, yieldDeadline: Date, flag: CancelFlag) -> SpawnResult {
        var result = SpawnResult(pid: pid)
        return waitLoop(pid: pid, yieldDeadline: yieldDeadline, flag: flag, result: result)
    }

    private static func waitLoop(pid: pid_t, yieldDeadline: Date, flag: CancelFlag, result: SpawnResult) -> SpawnResult {
        var result = result
        var status: Int32 = 0
        while true {
            let waited = waitPid(pid, &status, WNOHANG)
            if waited == pid {
                result.exited = true
                if (status & 0x7f) == 0 {
                    result.exitCode = (status >> 8) & 0xff
                } else if (status & 0x7f) != 0x7f {
                    result.exitCode = 128 + (status & 0x7f)
                } else {
                    result.exitCode = -1
                }
                return result
            }
            if waited == -1 {
                // ECHILD：已被到期清理/另一等待者回收，按结束返回，避免空转到 yield。
                result.exited = true
                result.exitCode = -1
                return result
            }
            if flag.isSet {
                kill(-pid, SIGKILL)
                _ = waitPid(pid, &status, 0)
                result.exited = true
                result.exitCode = 130
                result.cancelled = true
                return result
            }
            if Date() >= yieldDeadline {
                result.yieldExpired = true
                return result
            }
            usleep(20_000)
        }
    }

    private static func environment(home: String) -> [String: String] {
        [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin",
            "HOME": home,
            "TMPDIR": home + "/.agent-tmp",
            "SHELL": "/bin/sh",
            "PYTHONIOENCODING": "utf-8",
            "PYTHONDONTWRITEBYTECODE": "1",
            "LC_ALL": "en_US.UTF-8",
        ]
    }
}

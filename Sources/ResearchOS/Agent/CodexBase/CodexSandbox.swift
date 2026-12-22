import Foundation

/// Seatbelt 三档沙箱 profile（FR-4，对照 `SandboxPolicy` 与 s2-sandbox-results.json 期望）：
/// - `read-only`：全局可读、全局禁写、禁网络 → s2 readonly-write-denied / readonly-read-temp-marker；
/// - `workspace-write`：写限工作区（保护内部 Store）、禁网络 → s2 workspace-write-cwd-allowed /
///   workspace-write-outside-denied / network-loopback-listener-probe；
/// - `danger-full-access`：不包装 sandbox-exec（profile = nil），与 approvalPolicy=never 组合即 full access。
enum CodexSandbox {
    enum Error: LocalizedError {
        case unsafeRoot(String)

        var errorDescription: String? {
            switch self {
            case .unsafeRoot(let path):
                return "拒绝在根目录或整个用户目录下启用工作区沙箱：\(path)"
            }
        }
    }

    /// 返回 sandbox-exec 的 profile；仅 danger-full-access 返回 nil（不沙箱）。
    /// 非 danger 档遇到不安全的根目录抛错（不静默降级为无沙箱）。
    static func profile(mode: CodexSandboxMode, root: URL) throws -> String? {
        switch mode {
        case .dangerFullAccess:
            return nil
        case .readOnly:
            return readOnlyProfile()
        case .workspaceWrite:
            return try workspaceWriteProfile(root: root)
        }
    }

    // MARK: describe

    /// 审批卡/环境注入展示的档位说明。
    static func describe(_ mode: CodexSandboxMode) -> String {
        switch mode {
        case .readOnly: return "read-only（全局只读，禁止网络）"
        case .workspaceWrite: return "workspace-write（仅工作区内可写，禁止网络）"
        case .dangerFullAccess: return "danger-full-access（无沙箱限制）"
        }
    }

    // MARK: read-only

    /// 全局读 + 全局禁写 + 禁网络。
    /// 对照 s2：子进程可跑（echo/pwd exit 0）、写工作区文件 Operation not permitted、
    /// 可读工作区外 /tmp 标记文件。语义对照 codex-rs SandboxPolicy::ReadOnly（network_access=false）。
    static func readOnlyProfile() -> String {
        """
        (version 1)
        (deny default)
        (import "system.sb")
        (allow mach-bootstrap)
        (allow syscall*)
        (deny network*)
        (allow process*)
        (allow process-exec)
        (allow sysctl*)
        (allow mach*)
        (allow ipc*)
        (allow file-read* file-test-existence file-map-executable)
        (allow file-read-metadata)
        """
    }

    // MARK: workspace-write

    /// 与 AgentCommandRunner 同源的 workspace-write：读 system+工作区、写工作区
    /// （扣内部 Store 保护路径）、禁网络。宽根（/、用户主目录）拒绝而非降级。
    static func workspaceWriteProfile(root: URL) throws -> String {
        let rootPath = root.standardizedFileURL.path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard rootPath != "/", !MissionSandboxProfile.isBroadUserRoot(rootPath, home: home) else {
            throw Error.unsafeRoot(rootPath)
        }
        let canonical = canonicalPath(rootPath) ?? rootPath
        let protected = AgentWorkspaceTools.reservedFiles.map { rootPath + "/" + $0 }
            + AgentWorkspaceTools.reservedDirectories.map { rootPath + "/" + $0 }
        return MissionSandboxProfile.make(.init(
            missionPath: rootPath,
            canonicalMissionPath: canonical,
            protectedWritePaths: protected,
            allowNetwork: false
        ))
    }

    private static func canonicalPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

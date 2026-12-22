import Foundation

/// Pure profile construction for Python helper processes. No rule grants
/// `file-read*` globally. User directories appear only after the runner has
/// canonicalized and validated the mission or an explicit import directory.
enum MissionSandboxProfile {
    static let runtimeReadPaths = [
        "/usr/lib",
        "/usr/share",
        "/usr/bin",
        "/usr/sbin",
        "/usr/libexec",
        "/bin",
        "/sbin",
        "/System/Library",
        "/Library/Apple/System/Library",
        "/Library/Developer/CommandLineTools",
        "/Applications/Xcode-beta.app/Contents/Developer/usr/bin",
        "/Applications/Xcode-beta.app/Contents/Developer/Library/Frameworks/Python3.framework",
        "/Applications/Xcode-beta.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/lib",
        "/Library/Frameworks/Python.framework",
        "/private/etc",
        "/private/var/db/timezone",
        "/private/var/db/dyld",
        // macOS 的 /bin/sh -> /private/var/select/sh -> /bin/bash。
        // 只放行 /bin 时 shell 启动会报 "Error opening /private/var/select/sh"。
        "/private/var/select",
    ]

    static let runtimeReadLiterals = [
        "/",
        "/dev/null",
        "/dev/zero",
        "/dev/random",
        "/dev/urandom",
        "/dev/autofs_nowait",
        "/private/etc/passwd",
        "/private/etc/master.passwd",
        "/private/etc/protocols",
        "/private/etc/services",
        "/private/var/select/sh",
    ]

    struct Configuration: Equatable, Sendable {
        var missionPath: String
        var canonicalMissionPath: String?
        var authorizedReadDirectories: [String] = []
        var canonicalAuthorizedReadDirectories: [String] = []
        var runtimeReadPaths: [String] = []
        var protectedWritePaths: [String] = []
        var allowNetwork: Bool
    }

    static func make(_ configuration: Configuration) -> String {
        let missionPaths = unique([
            configuration.missionPath,
            configuration.canonicalMissionPath,
        ].compactMap { $0 })
        let userReadPaths = unique(
            missionPaths
                + configuration.authorizedReadDirectories
                + configuration.canonicalAuthorizedReadDirectories
        )
        let runtimePaths = unique(runtimeReadPaths + configuration.runtimeReadPaths)
        let runtimeRules = runtimePaths
            .map { "(subpath \(quote($0)))" }
        let runtimeLiteralRules = unique(runtimeReadLiterals)
            .map { "(literal \(quote($0)))" }
        let userReadRules = userReadPaths
            .map { "(subpath \(quote($0)))" }
        // realpath(3), getcwd(3), and dyld inspect each path component before
        // reaching an allowed subpath. `subpath` does not grant metadata on
        // the parent directory itself. Grant only stat/readlink metadata on
        // ancestors, never directory listing or file-read-data there.
        let metadataAncestors = metadataAncestorPaths(for: runtimePaths + userReadPaths + runtimeReadLiterals)
            .map { "(literal \(quote($0)))" }
        let writeRules = missionPaths
            .map { "(subpath \(quote($0)))" }
        let protectedWriteRules = unique(configuration.protectedWritePaths)
            .map { "(deny file-write* (subpath \(quote($0))))" }
        let networkRule = configuration.allowNetwork
            ? "(allow network*)"
            : "(deny network*)"

        return """
        (version 1)
        (deny default)
        (import "system.sb")
        (allow mach-bootstrap)
        (allow syscall*)
        \(networkRule)
        (allow process*)
        (allow process-exec)
        (allow sysctl*)
        (allow mach*)
        (allow ipc*)
        (allow file-read* file-test-existence file-map-executable
          \(joined(runtimeRules + runtimeLiteralRules + userReadRules)))
        (allow file-read-metadata
          \(joined(metadataAncestors)))
        (allow file-write*
          \(joined(writeRules)))
        \(protectedWriteRules.joined(separator: "\n"))
        """
    }

    static func metadataAncestorPaths(for paths: [String]) -> [String] {
        var ancestors = Set<String>()
        for value in paths {
            guard value.hasPrefix("/"), !value.isEmpty else { continue }
            var cursor = URL(fileURLWithPath: value, isDirectory: true)
                .standardizedFileURL
                .path
            while cursor != "/" {
                cursor = URL(fileURLWithPath: cursor, isDirectory: true)
                    .deletingLastPathComponent()
                    .path
                ancestors.insert(cursor)
            }
        }
        return ancestors.sorted()
    }

    static func isPath(_ path: String, within root: String) -> Bool {
        let normalizedRoot = root.hasSuffix("/") && root != "/" ? String(root.dropLast()) : root
        if normalizedRoot == "/" { return path.hasPrefix("/") }
        return path == normalizedRoot || path.hasPrefix(normalizedRoot + "/")
    }

    /// Broad home roots cannot be used as an "explicit import". A precise
    /// subdirectory chosen by the caller may be authorized read-only.
    static func isBroadUserRoot(_ path: String, home: String) -> Bool {
        let normalized = path.hasSuffix("/") && path != "/" ? String(path.dropLast()) : path
        if normalized == "/" || normalized == "/Users" || normalized == home { return true }
        if normalized.hasPrefix("/Users/") {
            let components = normalized.split(separator: "/", omittingEmptySubsequences: true)
            // /Users/<name> and its Documents/Desktop/Downloads roots.
            if components.count == 2 { return true }
            if components.count == 3,
               ["Documents", "Desktop", "Downloads"].contains(String(components[2])) {
                return true
            }
        }
        let homeURL = URL(fileURLWithPath: home, isDirectory: true)
        for name in ["Documents", "Desktop", "Downloads"] {
            if normalized == homeURL.appendingPathComponent(name).path { return true }
        }
        return false
    }

    private static func joined(_ rules: [String]) -> String {
        rules.joined(separator: "\n      ")
    }

    private static func unique(_ paths: [String]) -> [String] {
        var seen = Set<String>()
        return paths.filter { path in
            guard !path.isEmpty, path != "", seen.insert(path).inserted else { return false }
            return true
        }
    }

    private static func quote(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
        return "\"\(escaped)\""
    }
}

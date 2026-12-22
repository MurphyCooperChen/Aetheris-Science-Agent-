import XCTest
import Darwin
@testable import ResearchOS

@MainActor
final class MissionSandboxTests: XCTestCase {
    private var temporaryMissions: [URL] = []

    override func tearDown() {
        for mission in temporaryMissions {
            try? FileManager.default.removeItem(at: mission)
        }
        temporaryMissions.removeAll()
        super.tearDown()
    }

    func testPythonWritesMissionFileAndReturnsMetadata() async throws {
        let mission = try makeMission()
        let taskID = UUID()
        setenv("OPENAI_API_KEY", "r4-must-not-leak", 1)
        defer { unsetenv("OPENAI_API_KEY") }
        let code = """
        from pathlib import Path
        p = Path("figures/sandbox-ok.txt")
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text("ok", encoding="utf-8")
        import os
        print("SANDBOX_OK")
        print("SECRET_PRESENT=" + str("OPENAI_API_KEY" in os.environ))
        """

        let result = try await run(
            code,
            mission: mission,
            taskID: taskID,
            suggestedName: "ok.py"
        )

        XCTAssertEqual(result.exitCode, 0, result.stderr)
        XCTAssertTrue(result.stdout.contains("SANDBOX_OK"), result.stdout)
        XCTAssertTrue(
            result.producedRelativePaths.contains("figures/sandbox-ok.txt"),
            "produced=\(result.producedRelativePaths); mission=\(mission.path)"
        )
        XCTAssertEqual(
            try String(contentsOf: mission.appendingPathComponent("figures/sandbox-ok.txt")),
            "ok"
        )
        XCTAssertEqual(result.codeSHA256.count, 64)
        XCTAssertEqual(result.logRelativePath, "logs/\(taskID.uuidString.lowercased()).stdout.log")
        XCTAssertEqual(result.environment["HOME"], mission.path)
        XCTAssertEqual(result.environment["TMPDIR"], mission.appendingPathComponent("logs/tmp").path)
        XCTAssertEqual(
            result.environment["MPLCONFIGDIR"],
            mission.appendingPathComponent("logs/tmp/matplotlib").path
        )
        XCTAssertNil(result.environment["OPENAI_API_KEY"])
        XCTAssertTrue(result.stdout.contains("SECRET_PRESENT=False"), result.stdout)
        XCTAssertFalse(result.startedAt > result.finishedAt)

        let stdoutLog = try String(
            contentsOf: mission.appendingPathComponent(result.logRelativePath),
            encoding: .utf8
        )
        XCTAssertTrue(stdoutLog.contains("SANDBOX_OK"))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: mission.appendingPathComponent("logs/\(taskID.uuidString.lowercased()).stderr.log").path
        ))
    }

    func testWriteToRealHomeIsDenied() async throws {
        let mission = try makeMission()
        let destination = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("mission-sandbox-denied-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: destination) }

        let result = try await run(
            """
            from pathlib import Path
            Path(\(pythonLiteral(destination.path))).write_text("must not escape", encoding="utf-8")
            """,
            mission: mission,
            suggestedName: "home-escape.py"
        )

        XCTAssertNotEqual(result.exitCode, 0)
        XCTAssertTrue(result.stderr.contains("Permission denied") || result.stderr.contains("Operation not permitted"), result.stderr)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testProfileHasNoGlobalReadOrWholeHomeGrant() throws {
        let mission = URL(fileURLWithPath: "/tmp/example-mission", isDirectory: true)
        let profile = MissionSandboxProfile.make(.init(
            missionPath: mission.path,
            canonicalMissionPath: "/private/tmp/example-mission",
            allowNetwork: false
        ))
        XCTAssertFalse(profile.contains("(allow file-read*)"))
        XCTAssertFalse(profile.contains("(allow file-read*)\n"))
        XCTAssertTrue(profile.contains("(deny network*)"))
        XCTAssertFalse(profile.contains("(allow network*)"))
        XCTAssertFalse(profile.contains("(subpath \"/Users\")"))
        XCTAssertFalse(profile.contains("(subpath \"/\" )"))
        XCTAssertTrue(profile.contains("(subpath \"/tmp/example-mission\")"))
        // /bin/sh -> /private/var/select/sh -> /bin/bash；缺少该可读路径时
        // 真实命令会打印 "Error opening /private/var/select/sh: Operation not permitted"。
        XCTAssertTrue(profile.contains("(subpath \"/private/var/select\")"))
        XCTAssertTrue(profile.contains("(literal \"/private/var/select/sh\")"))

        let home = "/Users/test-user"
        XCTAssertTrue(MissionSandboxProfile.isBroadUserRoot(home, home: home))
        XCTAssertTrue(MissionSandboxProfile.isBroadUserRoot("\(home)/Documents", home: home))
        XCTAssertTrue(MissionSandboxProfile.isBroadUserRoot("\(home)/Desktop", home: home))
        XCTAssertTrue(MissionSandboxProfile.isBroadUserRoot("\(home)/Downloads", home: home))
        XCTAssertFalse(MissionSandboxProfile.isBroadUserRoot("\(home)/ResearchImport", home: home))
    }

    func testRuntimeAncestorsReceiveMetadataOnly() throws {
        let ancestors = MissionSandboxProfile.metadataAncestorPaths(for: [
            "/Library/Developer/CommandLineTools",
            "/private/tmp/example-mission",
        ])
        XCTAssertTrue(ancestors.contains("/Library"))
        XCTAssertTrue(ancestors.contains("/Library/Developer"))
        XCTAssertTrue(ancestors.contains("/private/tmp"))
        XCTAssertFalse(ancestors.contains("/Library/Developer/CommandLineTools"))
        XCTAssertFalse(ancestors.contains("/private/tmp/example-mission"))

        let profile = MissionSandboxProfile.make(.init(
            missionPath: "/tmp/example-mission",
            canonicalMissionPath: "/private/tmp/example-mission",
            allowNetwork: false
        ))
        XCTAssertTrue(profile.contains("(allow file-read-metadata"))
        XCTAssertTrue(profile.contains("(literal \"/Library\")"))
        XCTAssertFalse(profile.contains("(allow file-read*\n      (subpath \"/Library\")"))
        XCTAssertFalse(profile.contains("(subpath \"/Users\")"))
    }

    func testUnauthorizedExternalFileReadIsDenied() async throws {
        let parent = try makeMission()
        let mission = parent.appendingPathComponent("mission", isDirectory: true)
        let external = parent.appendingPathComponent("external", isDirectory: true)
        try FileManager.default.createDirectory(at: mission, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
        let secret = external.appendingPathComponent("synthetic-secret.txt")
        try Data("must-not-read".utf8).write(to: secret)

        let result = try await run(
            """
            from pathlib import Path
            print(Path(\(pythonLiteral(secret.path))).read_text(encoding="utf-8"))
            """,
            mission: mission,
            suggestedName: "read-denied.py"
        )
        XCTAssertNotEqual(result.exitCode, 0, result.stdout)
        XCTAssertTrue(result.stderr.contains("Permission denied") || result.stderr.contains("Operation not permitted"), result.stderr)
        XCTAssertFalse(result.stdout.contains("must-not-read"))
    }

    func testExplicitImportDirectoryIsReadOnlyButMissionRemainsWritable() async throws {
        let parent = try makeMission()
        let mission = parent.appendingPathComponent("mission", isDirectory: true)
        let external = parent.appendingPathComponent("approved-import", isDirectory: true)
        try FileManager.default.createDirectory(at: mission, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
        let input = external.appendingPathComponent("input.txt")
        try Data("approved-input".utf8).write(to: input)

        let readResult = try await run(
            """
            from pathlib import Path
            print(Path(\(pythonLiteral(input.path))).read_text(encoding="utf-8"))
            Path("task-output.txt").write_text("mission-write-ok", encoding="utf-8")
            """,
            mission: mission,
            suggestedName: "approved-read.py",
            authorizedReadDirectories: [external]
        )
        XCTAssertEqual(readResult.exitCode, 0, readResult.stderr)
        XCTAssertTrue(readResult.stdout.contains("approved-input"))
        XCTAssertEqual(
            try String(contentsOf: mission.appendingPathComponent("task-output.txt"), encoding: .utf8),
            "mission-write-ok"
        )

        let writeResult = try await run(
            """
            from pathlib import Path
            Path(\(pythonLiteral(external.appendingPathComponent("escape.txt").path))).write_text("must-not-write", encoding="utf-8")
            """,
            mission: mission,
            suggestedName: "approved-read-write.py",
            authorizedReadDirectories: [external]
        )
        XCTAssertNotEqual(writeResult.exitCode, 0)
        XCTAssertTrue(writeResult.stderr.contains("Permission denied") || writeResult.stderr.contains("Operation not permitted"), writeResult.stderr)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: external.appendingPathComponent("escape.txt").path
        ))
    }

    func testLoopbackNetworkIsDeniedByDefault() async throws {
        let mission = try makeMission()

        let result = try await run(
            """
            import urllib.request
            urllib.request.urlopen("http://127.0.0.1:9/", timeout=2).read()
            """,
            mission: mission,
            suggestedName: "network-denied.py",
            timeout: 10
        )

        XCTAssertNotEqual(result.exitCode, 0)
        XCTAssertFalse(result.stderr.isEmpty)
    }

    func testTimeoutKillsWholeProcessGroupAndReturns() async throws {
        let mission = try makeMission()
        let started = Date()

        let result = try await run(
            """
            import os
            import pathlib
            import time
            pathlib.Path("pgid.txt").write_text(str(os.getpgrp()), encoding="utf-8")
            time.sleep(5)
            pathlib.Path("late.txt").write_text("late", encoding="utf-8")
            """,
            mission: mission,
            suggestedName: "sleepy.py",
            timeout: 0.5
        )
        let elapsed = Date().timeIntervalSince(started)

        XCTAssertEqual(result.exitCode, -9)
        XCTAssertTrue(result.stderr.contains("超时"), result.stderr)
        XCTAssertLessThan(elapsed, 5)

        let pgidURL = mission.appendingPathComponent("pgid.txt")
        guard let pgidText = try? String(contentsOf: pgidURL, encoding: .utf8),
              let pgid = pid_t(pgidText.trimmingCharacters(in: .whitespacesAndNewlines)),
              pgid > 1 else {
            return XCTFail("未能取得子进程组 ID；stderr=\(result.stderr)")
        }

        var stillExists = processGroupExists(pgid)
        for _ in 0..<100 where stillExists {
            usleep(50_000)
            stillExists = processGroupExists(pgid)
        }
        XCTAssertFalse(stillExists, "进程组 \(pgid) 在超时后仍存在")
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: mission.appendingPathComponent("late.txt").path
        ))
    }

    func testLargeOutputIsCappedAndMarkedTruncated() async throws {
        let mission = try makeMission()

        let result = try await run(
            """
            import sys
            sys.stdout.write("o" * (2 * 1024 * 1024))
            sys.stderr.write("e" * (2 * 1024 * 1024))
            """,
            mission: mission,
            suggestedName: "large-output.py",
            timeout: 10
        )

        XCTAssertEqual(result.exitCode, 0, result.stderr)
        XCTAssertLessThanOrEqual(result.stdout.utf8.count, MissionCodeRunner.outputLimit)
        XCTAssertLessThanOrEqual(result.stderr.utf8.count, MissionCodeRunner.outputLimit)
        XCTAssertTrue(result.stdout.contains("truncated"))
        XCTAssertTrue(result.stderr.contains("truncated"))
    }

    private func makeMission() throws -> URL {
        let mission = FileManager.default.temporaryDirectory
            .appendingPathComponent("MissionSandboxTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: mission, withIntermediateDirectories: true)
        temporaryMissions.append(mission)
        return mission
    }

    private func run(
        _ code: String,
        mission: URL,
        taskID: UUID = UUID(),
        suggestedName: String,
        timeout: TimeInterval = 10,
        allowNetwork: Bool = false,
        authorizedReadDirectories: [URL] = []
    ) async throws -> MissionCodeResult {
        let request = MissionCodeRequest(
            missionDirectory: mission,
            taskID: taskID,
            code: code,
            suggestedName: suggestedName,
            timeout: timeout,
            allowNetwork: allowNetwork
        )
        return try await MissionCodeRunner.run(
            request,
            authorizedReadDirectories: authorizedReadDirectories
        )
    }

    private func pythonLiteral(_ value: String) -> String {
        let data = try! JSONEncoder().encode(value)
        // JSON allows `\/`; Python keeps that unknown escape as a backslash.
        // The remaining JSON string escapes are also valid Python escapes.
        return String(data: data, encoding: .utf8)!
            .replacingOccurrences(of: "\\/", with: "/")
    }

    private func processGroupExists(_ pgid: pid_t) -> Bool {
        if kill(-pgid, 0) == 0 { return true }
        return errno == EPERM
    }
}

import XCTest
@testable import ResearchOS

@MainActor
final class ResearchExecutionServiceTests: XCTestCase {
    private var temporaryDirectories: [URL] = []

    override func tearDown() {
        for url in temporaryDirectories {
            try? FileManager.default.removeItem(at: url)
        }
        super.tearDown()
    }

    func testProcessArgumentsEnvironmentAndExitCodeAreExact() async throws {
        let directory = try makeTemporaryDirectory()
        let script = directory.appendingPathComponent("probe args.py")
        try writePythonScript("""
        import os, sys
        print("|".join(sys.argv[1:]))
        print("TOKEN_PRESENT=" + str("SECRET_TOKEN" in os.environ), file=sys.stderr)
        sys.exit(7)
        """, to: script)
        setenv("SECRET_TOKEN", "must-not-leak", 1)
        defer { unsetenv("SECRET_TOKEN") }

        let result = try await ResearchProcessRunner().run(
            executable: URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: [script.path, "plain", "two words", "$(touch should-not-run); echo injected"],
            workingDirectory: directory,
            timeout: 10,
            outputLimit: 16_000
        )
        XCTAssertEqual(result.status, .failed)
        XCTAssertEqual(result.exitCode, 7)
        XCTAssertTrue(result.standardOutput.contains("two words|$(touch should-not-run); echo injected"))
        XCTAssertFalse(result.standardOutput.contains("should-not-run\n"))
        XCTAssertTrue(result.standardError.contains("TOKEN_PRESENT=False"))
    }

    func testOutputIsBoundedAndMarkedTruncated() async throws {
        let directory = try makeTemporaryDirectory()
        let script = directory.appendingPathComponent("large_output.py")
        try writePythonScript("""
        import sys
        sys.stdout.write("x" * 20000)
        sys.stderr.write("e" * 20000)
        """, to: script)
        let result = try await ResearchProcessRunner().run(
            executable: URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: [script.path],
            timeout: 10,
            outputLimit: 1_024
        )
        XCTAssertEqual(result.status, .succeeded)
        XCTAssertTrue(result.outputTruncated)
        XCTAssertLessThanOrEqual(result.standardOutput.count, 1_024)
        XCTAssertLessThanOrEqual(result.standardError.count, 1_024)
    }

    func testTimeoutTerminatesProcessAndReturnsTimedOut() async throws {
        let directory = try makeTemporaryDirectory()
        let marker = directory.appendingPathComponent("survived.txt")
        let script = directory.appendingPathComponent("sleepy.py")
        try writePythonScript("""
        import time, pathlib
        time.sleep(30)
        pathlib.Path(r"\(marker.path)").write_text("late")
        """, to: script)
        let started = Date()
        let result = try await ResearchProcessRunner().run(
            executable: URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: [script.path],
            workingDirectory: directory,
            timeout: 0.4,
            outputLimit: 4_096
        )
        XCTAssertEqual(result.status, .timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    func testCancellationEndsExecutionPromptly() async throws {
        let directory = try makeTemporaryDirectory()
        let script = directory.appendingPathComponent("cancel.py")
        try writePythonScript("import time; time.sleep(30)", to: script)
        let task = Task {
            try await ResearchProcessRunner().run(
                executable: URL(fileURLWithPath: "/usr/bin/python3"),
                arguments: [script.path],
                timeout: 30,
                outputLimit: 4_096
            )
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        task.cancel()
        let result = try await task.value
        XCTAssertEqual(result.status, .cancelled)
    }

    func testRuntimeDetectionDistinguishesMissingRDKit() async {
        let runner = MockProcessRunner()
        runner.result = ResearchProcessResult(
            status: .succeeded, exitCode: 0,
            standardOutput: #"{"python":"3.9.6","rdkit":null}"#,
            standardError: "", outputTruncated: false, duration: 0.1
        )
        let detector = PythonRuntimeDetector(
            runner: runner,
            candidates: [URL(fileURLWithPath: "/usr/bin/python3")]
        )
        let runtime = await detector.detect()
        XCTAssertTrue(runtime.pythonAvailable)
        XCTAssertEqual(runtime.pythonVersion, "3.9.6")
        XCTAssertFalse(runtime.rdkitAvailable)
        XCTAssertNotNil(runtime.executable)
    }

    func testRuntimeDetectionReportsExecutableFailure() async {
        let runner = MockProcessRunner()
        runner.error = ResearchExecutionError.startFailed("permission denied")
        let detector = PythonRuntimeDetector(
            runner: runner,
            candidates: [URL(fileURLWithPath: "/usr/bin/python3")]
        )
        let runtime = await detector.detect()
        XCTAssertFalse(runtime.pythonAvailable)
        XCTAssertNil(runtime.executable)
        XCTAssertTrue(runtime.detectionMessage?.contains("permission denied") == true)
    }

    func testScriptLookupUsesReviewedOperationNamesOnly() throws {
        let directory = try makeTemporaryDirectory()
        let script = directory.appendingPathComponent("analyze_dataset.py")
        try writePythonScript("print('ok')", to: script)
        let service = ResearchExecutionService(scriptRoot: directory)
        XCTAssertEqual(try service.scriptURL(for: .csvAnalysis).lastPathComponent, "analyze_dataset.py")
        XCTAssertEqual(try service.scriptSHA256(for: .csvAnalysis).count, 64)
        XCTAssertThrowsError(try service.scriptURL(for: .chemistryDescriptors))
    }

    private func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("LabCrewExecutionTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        temporaryDirectories.append(url)
        return url
    }

    private func writePythonScript(_ source: String, to url: URL) throws {
        try source.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }
}

@MainActor
private final class MockProcessRunner: ResearchProcessRunning {
    var result: ResearchProcessResult?
    var error: Error?

    func run(
        executable: URL,
        arguments: [String],
        workingDirectory: URL?,
        timeout: TimeInterval,
        outputLimit: Int,
        standardInput: Data?
    ) async throws -> ResearchProcessResult {
        if let error { throw error }
        return result ?? ResearchProcessResult(
            status: .failed, exitCode: 1, standardOutput: "", standardError: "no mock",
            outputTruncated: false, duration: 0
        )
    }
}

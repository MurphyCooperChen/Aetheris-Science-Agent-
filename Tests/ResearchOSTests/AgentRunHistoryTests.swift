import XCTest
@testable import ResearchOS

@MainActor
final class AgentRunHistoryTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("labcrew-run-history-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testEventsPersistInSequenceAndReload() throws {
        let store = AgentRunHistoryStore(storageDirectory: directory)
        let conversation = UUID()
        let run = store.beginRun(conversationID: conversation, projectID: nil, profileID: nil, modelID: "test-model")
        store.append(AgentRunEvent.Kind.modelStarted, title: "模型请求", to: run.id)
        store.append(AgentRunEvent.Kind.toolStarted, title: "读取论文", detail: "第 3 页", to: run.id, toolCallID: "call-1")
        store.finish(run.id, status: .succeeded)

        let reloaded = AgentRunHistoryStore(storageDirectory: directory)
        let records = reloaded.runs(for: conversation)
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?.status, .succeeded)
        XCTAssertEqual(records.first?.sortedEvents.map(\.sequence), [1, 2])
        XCTAssertEqual(records.first?.events.last?.toolCallID, "call-1")
        XCTAssertNotNil(records.first?.finishedAt)
    }

    func testUnknownStatusAndMissingOptionalFieldsDecode() throws {
        let json = """
        {"id":"\(UUID().uuidString)","conversationID":"\(UUID().uuidString)","status":"future-status","events":[{"kind":"future-event"}]}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let record = try decoder.decode(AgentRunRecord.self, from: Data(json.utf8))
        XCTAssertEqual(record.status, .unknown)
        XCTAssertEqual(record.modelID, "")
        XCTAssertEqual(record.events.first?.kind, "future-event")
        XCTAssertEqual(record.events.first?.status, "info")
        XCTAssertNotNil(record.events.first?.id)
    }

    func testSanitizerRedactsSecretsAndTruncates() throws {
        let secret = "explicit-secret-value"
        let text = """
        Authorization: Bearer abcdefghijklmnop
        sk-1234567890abcdef
        api_key=another-sensitive-value
        \(secret)
        \(String(repeating: "很长的工具输出", count: 100))
        """
        let result = AgentEventSanitizer.sanitize(text, secrets: [secret], limit: 160)
        XCTAssertFalse(result.text.contains("abcdefghijklmnop"))
        XCTAssertFalse(result.text.contains("sk-1234567890abcdef"))
        XCTAssertFalse(result.text.contains("another-sensitive-value"))
        XCTAssertFalse(result.text.contains(secret))
        XCTAssertTrue(result.text.contains("[REDACTED]"))
        XCTAssertTrue(result.truncated)
        XCTAssertTrue(result.text.contains("已截断"))

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let store = AgentRunHistoryStore(storageDirectory: directory)
        let run = store.beginRun(conversationID: UUID(), projectID: nil, profileID: nil, modelID: "m")
        store.append(AgentRunEvent.Kind.error, title: "请求失败", detail: text, to: run.id, secrets: [secret])
        let disk = try Data(contentsOf: directory.appendingPathComponent("Runs/agent-runs.json"))
        let serialized = String(decoding: disk, as: UTF8.self)
        XCTAssertFalse(serialized.contains(secret))
        XCTAssertFalse(serialized.contains("sk-1234567890abcdef"))
        _ = encoder
    }

    func testInterruptedRunsAreMarkedOnce() {
        let store = AgentRunHistoryStore(storageDirectory: directory)
        let run = store.beginRun(conversationID: UUID(), projectID: nil, profileID: nil, modelID: "m")
        store.markInterruptedRuns()
        XCTAssertEqual(store.run(id: run.id)?.status, .interrupted)
        XCTAssertNotNil(store.run(id: run.id)?.finishedAt)
        store.markInterruptedRuns()
        XCTAssertEqual(store.run(id: run.id)?.status, .interrupted)
    }
}

import XCTest
@testable import ResearchOS

final class AgentToolLoopGuardTests: XCTestCase {
    func testThirdIdenticalCallIsBlockedAndDifferentArgumentsAllowed() {
        var guardLoop = AgentToolLoopGuard(maximumIdenticalCalls: 3)
        XCTAssertFalse(guardLoop.shouldBlock(name: "read_file", argumentsJSON: #"{"path":"a"}"#))
        XCTAssertFalse(guardLoop.shouldBlock(name: "read_file", argumentsJSON: #"{"path":"a"}"#))
        XCTAssertTrue(guardLoop.shouldBlock(name: "read_file", argumentsJSON: #"{"path":"a"}"#))
        XCTAssertFalse(guardLoop.shouldBlock(name: "read_file", argumentsJSON: #"{"path":"b"}"#))
        XCTAssertFalse(guardLoop.shouldBlock(name: "grep", argumentsJSON: #"{"path":"a"}"#))
    }

    func testErrorFoldingAndResetAreSessionScoped() {
        var guardLoop = AgentToolLoopGuard()
        XCTAssertFalse(guardLoop.shouldFoldError(tool: "grep", kind: "invalid_arguments"))
        XCTAssertTrue(guardLoop.shouldFoldError(tool: "grep", kind: "invalid_arguments"))
        XCTAssertFalse(guardLoop.shouldFoldError(tool: "read_file", kind: "invalid_arguments"))
        guardLoop.reset()
        XCTAssertFalse(guardLoop.shouldFoldError(tool: "grep", kind: "invalid_arguments"))
    }
}

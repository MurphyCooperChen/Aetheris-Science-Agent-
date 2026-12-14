import XCTest
@testable import ResearchOS

@MainActor
final class AgentTeamTests: XCTestCase {
    func testLegacySnapshotWithoutTeamFieldsDecodes() throws {
        let legacy = """
        {
          "version": 1,
          "conversations": [{
            "id": "\(UUID().uuidString)",
            "title": "旧对话",
            "paperIDs": [],
            "datasetIDs": [],
            "messages": [{
              "id": "\(UUID().uuidString)",
              "role": "assistant",
              "content": "旧回复",
              "createdAt": "2026-12-01T00:00:00Z",
              "toolCalls": []
            }],
            "citations": [],
            "createdAt": "2026-12-01T00:00:00Z",
            "updatedAt": "2026-12-01T00:00:00Z"
          }],
          "profiles": [],
          "artifacts": [],
          "audit": []
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let snapshot = try decoder.decode(AgentStateSnapshot.self, from: Data(legacy.utf8))
        XCTAssertEqual(snapshot.conversations.count, 1)
        XCTAssertEqual(snapshot.conversations.first?.messages.first?.content, "旧回复")
        XCTAssertNil(snapshot.conversations.first?.teamID)
        XCTAssertNil(snapshot.conversations.first?.messages.first?.authorName)
        XCTAssertTrue(snapshot.teams.isEmpty)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(snapshot)
        let reloaded = try decoder.decode(AgentStateSnapshot.self, from: data)
        XCTAssertEqual(reloaded.conversations, snapshot.conversations)
    }

    func testTeamConversationAndAuthorRoundTrip() throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let store = AgentStore(storageDirectory: directory)
        let team = try XCTUnwrap(store.createTeam(
            name: "调研小组",
            members: AgentTeamPresets.memberPresets() + [AgentTeamMember(name: "召集人", rolePrompt: "协调", isConvenor: true)]
        ))
        let conversation = try XCTUnwrap(store.createTeamConversation(team: team, projectID: nil))

        var message = AgentMessage(role: .assistant, content: "检索完成")
        message.authorID = team.specialists.first?.id
        message.authorName = team.specialists.first?.name
        message.authorRole = "成员"
        var updated = conversation
        updated.messages.append(message)
        store.update(updated)

        let reloaded = AgentStore(storageDirectory: directory)
        let loadedTeam = try XCTUnwrap(reloaded.team(id: team.id))
        XCTAssertEqual(loadedTeam.members.count, 4)
        let loadedConversation = try XCTUnwrap(reloaded.snapshot.conversations.first { $0.id == conversation.id })
        XCTAssertEqual(loadedConversation.teamID, team.id)
        XCTAssertEqual(loadedConversation.teamName, "调研小组")
        XCTAssertEqual(loadedConversation.messages.last?.authorName, "文献调研员")
    }

    func testDeleteTeamKeepsConversationHistory() throws {
        let directory = temporaryDirectory()
        defer { remove(directory) }
        let store = AgentStore(storageDirectory: directory)
        let team = try XCTUnwrap(store.createTeam(name: "临时组", members: AgentTeamPresets.memberPresets()))
        let conversation = try XCTUnwrap(store.createTeamConversation(team: team, projectID: nil))

        store.deleteTeam(id: team.id)
        XCTAssertTrue(store.snapshot.teams.isEmpty)
        let loaded = try XCTUnwrap(store.snapshot.conversations.first { $0.id == conversation.id })
        XCTAssertNil(loaded.teamID)
        XCTAssertEqual(loaded.teamName, "临时组")
    }

    func testMentionParserPrefersLongestNameAndIgnoresEmail() throws {
        let convenor = AgentTeamMember(name: "召集人", rolePrompt: "", isConvenor: true)
        let short = AgentTeamMember(name: "调研员", rolePrompt: "")
        let long = AgentTeamMember(name: "文献调研员", rolePrompt: "")
        let team = AgentTeam(name: "组", members: [convenor, short, long])

        let mentions = TeamMentionParser.mentions(in: "@文献调研员 请查一下", team: team)
        XCTAssertEqual(mentions.map(\.memberID), [long.id])

        let multiple = TeamMentionParser.mentions(in: "@调研员 和 @文献调研员 一起看", team: team)
        XCTAssertEqual(Set(multiple.map(\.memberID)), [short.id, long.id])

        let email = TeamMentionParser.mentions(in: "联系 foo@调研员 谢谢", team: team)
        XCTAssertTrue(email.isEmpty)

        let unknown = TeamMentionParser.mentions(in: "@不存在的人 你好", team: team)
        XCTAssertTrue(unknown.isEmpty)
    }

    func testPlanParserHandlesFenceLimitsAndInvalidMembers() throws {
        let team = AgentTeamPresets.makeDefault()
        let researcher = try XCTUnwrap(team.member(named: "文献调研员"))

        let fenced = """
        计划如下：
        ```json
        {"steps":[{"member":"文献调研员","task":"检索近年综述"}]}
        ```
        """
        let steps = try XCTUnwrap(TeamPlanParser.parse(fenced, team: team))
        XCTAssertEqual(steps.count, 1)
        XCTAssertEqual(steps.first?.memberID, researcher.id)

        let five = """
        {"steps":[
          {"memberName":"文献调研员","task":"1"},
          {"memberName":"数据分析员","task":"2"},
          {"memberName":"撰稿人","task":"3"},
          {"memberName":"文献调研员","task":"4"},
          {"memberName":"数据分析员","task":"5"}
        ]}
        """
        XCTAssertEqual(TeamPlanParser.parse(five, team: team)?.count, 4)

        let unknown = #"{"steps":[{"memberName":"陌生人","task":"x"}]}"#
        XCTAssertNil(TeamPlanParser.parse(unknown, team: team))
        XCTAssertNil(TeamPlanParser.parse("我直接回答，不需要 JSON", team: team))
        XCTAssertNil(TeamPlanParser.parse(#"{"steps":[{"memberName":"文献调研员","task":""}]}"#, team: team))
    }
}

// MARK: - 测试辅助

@MainActor
func waitForCondition(_ condition: @MainActor () -> Bool, timeout: TimeInterval = 5) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() && Date() < deadline {
        try await Task.sleep(nanoseconds: 50_000_000)
    }
    XCTAssertTrue(condition(), "等待条件超时")
}

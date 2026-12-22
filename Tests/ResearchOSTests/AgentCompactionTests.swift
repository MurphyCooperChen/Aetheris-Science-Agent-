import XCTest
@testable import ResearchOS

final class AgentCompactionTests: XCTestCase {
    func testThresholdsUseFullContextWindowAndInjectableRatios() {
        let policy = AgentCompactionPolicy()
        XCTAssertEqual(policy.contextWindowTokens, 64_000)
        XCTAssertEqual(policy.microcompactThresholdCharacters, 134_400)
        XCTAssertEqual(policy.fullCompactThresholdCharacters, 159_360)
        XCTAssertEqual(policy.forcedCompactThresholdCharacters, 182_400)
        XCTAssertEqual(policy.recentTailCharacterBudget, 52_500)

        let custom = AgentCompactionPolicy(
            contextWindowTokens: 10_000,
            microcompactRatio: 0.6,
            fullCompactRatio: 0.8,
            forcedCompactRatio: 0.95,
            recentTailTokenBudget: 1_000
        )
        XCTAssertEqual(custom.microcompactThresholdCharacters, 18_000)
        XCTAssertEqual(custom.fullCompactThresholdCharacters, 24_000)
        XCTAssertEqual(custom.level(forCharacterCount: 18_000), .microcompact)
        XCTAssertEqual(custom.level(forCharacterCount: 24_000), .fullCompact)
        XCTAssertEqual(custom.level(forCharacterCount: 28_500), .forcedCompact)
        XCTAssertEqual(custom.level(forCharacterCount: 10), .none)

        let profile = ModelProfile(
            name: "DeepSeek",
            provider: .openAICompatible,
            modelID: "deepseek-v4-pro"
        )
        XCTAssertEqual(AgentCompactionPolicy(modelProfile: profile).contextWindowTokens, 128_000)
    }

    func testMicrocompactFoldsOnlyOldToolResultsAndPreservesRecentAndProse() {
        let assistant = AgentMessage(role: .assistant, content: "保留正文")
        let tools = (0..<6).map { index in
            AgentMessage(
                role: .tool,
                content: String(repeating: "tool-output-\(index)-", count: 100),
                toolCallID: "call-\(index)",
                toolName: "read_file"
            )
        }
        let user = AgentMessage(role: .user, content: "用户约束必须保留")
        let original = [assistant] + tools + [user]

        let compacted = AgentCompaction.microcompact(messages: original, keepRecentToolResults: 4)

        XCTAssertEqual(compacted.count, original.count)
        XCTAssertEqual(compacted[0], assistant)
        XCTAssertEqual(compacted.last, user)
        XCTAssertTrue(compacted[1].content.hasPrefix(AgentCompaction.foldedToolResultPrefix))
        XCTAssertTrue(compacted[2].content.hasPrefix(AgentCompaction.foldedToolResultPrefix))
        XCTAssertEqual(compacted[1].toolCallID, "call-0")
        XCTAssertEqual(compacted[1].toolName, "read_file")
        XCTAssertEqual(compacted[3...6].map(\.content), tools[2...5].map(\.content))
        XCTAssertEqual(original[1].content, tools[0].content, "不得修改原消息值")

        let twice = AgentCompaction.microcompact(messages: compacted, keepRecentToolResults: 4)
        XCTAssertEqual(twice, compacted, "重复微压缩应幂等")
    }

    func testUserMessagesAreDeterministicallyMergedVerbatim() throws {
        let first = "请逐字保留：仅使用 CSV，不要改写我的数据。\n第二行"
        let second = "继续，但不要执行写入。"
        let original = [
            AgentMessage(role: .user, content: first),
            AgentMessage(role: .tool, content: String(repeating: "大段旧结果", count: 2_000)),
            AgentMessage(role: .assistant, content: "收到"),
            AgentMessage(role: .user, content: second)
        ]
        let modelSummary = AgentConversationSummary(
            intent: "处理数据",
            userMessagesVerbatim: ["模型补充的原话"],
            currentWork: "分析 CSV"
        )

        let result = try AgentCompaction.buildCompactedMessages(
            original: original,
            summary: modelSummary,
            recentTail: []
        )

        XCTAssertEqual(result.first?.role, .user)
        let handoff = try XCTUnwrap(result.first?.content)
        XCTAssertTrue(handoff.hasPrefix(AgentCompaction.handoffPrefix))
        XCTAssertTrue(handoff.contains(first))
        XCTAssertTrue(handoff.contains(second))
        XCTAssertTrue(handoff.contains("模型补充的原话"))
        XCTAssertTrue(handoff.contains("## 硬约束（逐字保留）"))
        XCTAssertEqual(result.count, 1)
    }

    func testSummaryJSONParsingToleratesFenceSnakeCaseAndMissingOptionalFields() throws {
        let raw = """
        <analysis>草稿应被忽略</analysis>
        ```json
        {
          "intent": "验证解析",
          "constraints": ["不要联网"],
          "key_concepts": ["A", "B"],
          "files": [{"path": "Sources/A.swift", "role": "实现", "snippet": "let a = 1"}],
          "errors_and_fixes": ["旧错误 -> 已修复"],
          "pending_tasks": ["补测试"],
          "current_work": "编写解析",
          "next_step": "运行验证"
        }
        ```
        """

        let summary = try AgentConversationSummary.parse(raw)
        XCTAssertEqual(summary.intent, "验证解析")
        XCTAssertEqual(summary.constraints, ["不要联网"])
        XCTAssertEqual(summary.keyConcepts, ["A", "B"])
        XCTAssertEqual(summary.files.first?.path, "Sources/A.swift")
        XCTAssertEqual(summary.files.first?.snippet, "let a = 1")
        XCTAssertEqual(summary.errorsAndFixes, ["旧错误 -> 已修复"])
        XCTAssertEqual(summary.pendingTasks, ["补测试"])
        XCTAssertEqual(summary.currentWork, "编写解析")
        XCTAssertEqual(summary.nextStep, "运行验证")
        XCTAssertTrue(summary.decisions.isEmpty)
        XCTAssertTrue(summary.discoveries.isEmpty)
        XCTAssertTrue(summary.userMessagesVerbatim.isEmpty)
        XCTAssertNoThrow(try summary.validate())
        XCTAssertTrue(summary.renderedMarkdown.contains("Sources/A.swift"))

        let legacy = try AgentConversationSummary.parse(
            #"{"intent":"旧会话","current_work":"兼容缺失字段"}"#
        )
        XCTAssertEqual(legacy.currentWork, "兼容缺失字段")
        XCTAssertEqual(legacy.constraints, [])
        XCTAssertEqual(legacy.files, [])
        XCTAssertEqual(legacy.nextStep, "")
    }

    func testInvalidOrIncompleteSummaryDoesNotReplaceHistory() {
        let original = [AgentMessage(role: .user, content: String(repeating: "历史", count: 5_000))]
        let empty = AgentConversationSummary()
        XCTAssertThrowsError(try AgentCompaction.buildCompactedMessages(
            original: original, summary: empty, recentTail: []
        )) { error in
            XCTAssertEqual(error as? AgentCompactionError, .emptySummary)
        }

        let missingIntent = AgentConversationSummary(currentWork: "正在做")
        XCTAssertThrowsError(try AgentCompaction.buildCompactedMessages(
            original: original, summary: missingIntent, recentTail: []
        )) { error in
            XCTAssertEqual(error as? AgentCompactionError, .missingIntent)
        }

        let missingWork = AgentConversationSummary(intent: "完成任务")
        XCTAssertThrowsError(try AgentCompaction.buildCompactedMessages(
            original: original, summary: missingWork, recentTail: []
        )) { error in
            XCTAssertEqual(error as? AgentCompactionError, .missingCurrentWork)
        }

        XCTAssertThrowsError(try AgentConversationSummary.parse("not json")) { error in
            guard case .invalidJSON? = error as? AgentCompactionError else {
                return XCTFail("应为 invalidJSON，实际 \(error)")
            }
        }
        XCTAssertTrue(AgentCompactionPolicy().shouldDisableAfterFailure)
        XCTAssertTrue(AgentCompaction.shouldDisableAfterFailure(AgentCompactionError.missingIntent))
        XCTAssertFalse(AgentCompaction.shouldDisableAfterFailure(AgentCompactionError.invalidTail("测试")))
    }

    func testTailStartingAtToolResultKeepsWholeAssistantToolGroup() throws {
        let callA = AgentToolCall(id: "call-a", name: "read_file", argumentsJSON: "{}")
        let callB = AgentToolCall(id: "call-b", name: "read_file", argumentsJSON: "{}")
        let original = [
            AgentMessage(role: .user, content: "最早问题"),
            AgentMessage(role: .tool, content: String(repeating: "旧工具大结果", count: 2_000), toolCallID: "old", toolName: "old"),
            AgentMessage(role: .assistant, content: "", toolCalls: [callA, callB]),
            AgentMessage(role: .tool, content: String(repeating: "A", count: 100), toolCallID: "call-a", toolName: "read_file"),
            AgentMessage(role: .tool, content: String(repeating: "B", count: 100), toolCallID: "call-b", toolName: "read_file")
        ]
        let summary = AgentConversationSummary(intent: "保留调用", currentWork: "读取文件")
        let tail = Array(original[3...4])

        let result = try AgentCompaction.buildCompactedMessages(
            original: original,
            summary: summary,
            recentTail: tail
        )

        XCTAssertEqual(result.count, 4, "交接消息 + 完整 assistant 调用 + 两条工具结果")
        XCTAssertEqual(result[1].id, original[2].id)
        XCTAssertEqual(result[2].toolCallID, "call-a")
        XCTAssertEqual(result[3].toolCallID, "call-b")
        XCTAssertFalse(result.contains { $0.content.contains("旧工具大结果") })
    }

    func testTailStartingAtLastToolResultExtendsBackToAssistant() throws {
        let callA = AgentToolCall(id: "call-a", name: "read_file", argumentsJSON: "{}")
        let callB = AgentToolCall(id: "call-b", name: "read_file", argumentsJSON: "{}")
        let original = [
            AgentMessage(role: .user, content: "最早问题"),
            AgentMessage(role: .tool, content: String(repeating: "旧工具大结果", count: 2_000), toolCallID: "old"),
            AgentMessage(role: .assistant, content: "", toolCalls: [callA, callB]),
            AgentMessage(role: .tool, content: "A", toolCallID: "call-a"),
            AgentMessage(role: .tool, content: String(repeating: "B", count: 100), toolCallID: "call-b")
        ]
        let summary = AgentConversationSummary(intent: "保留调用", currentWork: "读取文件")

        let result = try AgentCompaction.buildCompactedMessages(
            original: original,
            summary: summary,
            recentTail: [original[4]]
        )

        XCTAssertEqual(result.count, 4, "必须向前扩展到完整 assistant 调用组，不能留下孤儿结果")
        XCTAssertEqual(result[1].id, original[2].id)
        XCTAssertEqual(result[2].toolCallID, "call-a")
        XCTAssertEqual(result[3].toolCallID, "call-b")
    }

    func testInvalidTailIsRejected() {
        let original = [
            AgentMessage(role: .user, content: String(repeating: "a", count: 5_000)),
            AgentMessage(role: .assistant, content: String(repeating: "b", count: 5_000))
        ]
        let summary = AgentConversationSummary(intent: "意图", currentWork: "工作")
        XCTAssertThrowsError(try AgentCompaction.buildCompactedMessages(
            original: original,
            summary: summary,
            recentTail: [original[0]]
        )) { error in
            XCTAssertEqual(error as? AgentCompactionError, .invalidTail("必须是连续且完整的后缀"))
        }
    }

    func testFullCompactionShrinksAndDoesNotMutateOriginal() throws {
        let original = (0..<20).flatMap { index -> [AgentMessage] in
            [
                AgentMessage(role: .user, content: "用户问题 \(index)：必须保留约束 \(index)"),
                AgentMessage(role: .assistant, content: "助手回答 \(index)"),
                AgentMessage(role: .tool, content: String(repeating: "工具输出 \(index)", count: 500), toolCallID: "call-\(index)")
            ]
        }
        let before = AgentCompaction.estimatedCharacterCount(of: original)
        let summary = AgentConversationSummary(
            intent: "完成长任务",
            constraints: ["不要写入"],
            pendingTasks: ["整理结果"],
            currentWork: "汇总",
            nextStep: "给出结论"
        )

        let result = try AgentCompaction.buildCompactedMessages(
            original: original,
            summary: summary,
            recentTail: 0
        )
        let after = AgentCompaction.estimatedCharacterCount(of: result)

        XCTAssertLessThan(after, before)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0].role, .user)
        XCTAssertTrue(result[0].content.contains("用户问题 0：必须保留约束 0"))
        XCTAssertEqual(original.count, 60)
        XCTAssertTrue(original.contains { $0.content.contains("工具输出 19") })
    }

    func testCompactionThatDoesNotShrinkFailsInsteadOfUsingBadHandoff() {
        let original = [AgentMessage(role: .user, content: "短消息")]
        let summary = AgentConversationSummary(intent: "意图", currentWork: "工作")

        XCTAssertThrowsError(try AgentCompaction.buildCompactedMessages(
            original: original,
            summary: summary,
            recentTail: []
        )) { error in
            guard case .noCharacterReduction(let before, let after)? = error as? AgentCompactionError else {
                return XCTFail("应为 noCharacterReduction，实际 \(error)")
            }
            XCTAssertLessThan(before, after)
        }
    }

    func testSummarySupportsCamelCaseAndStringScalarArrays() throws {
        let summary = try AgentConversationSummary.parse(
            """
            {"intent":"i","keyConcepts":"only-one","errorsAndFixes":"fixed",
             "userMessagesVerbatim":"原话","pendingTasks":"todo",
             "currentWorkCamel":"work","nextStepCamel":"next",
             "files":[{"filePath":"a.swift","purpose":"p"}]}
            """
        )
        XCTAssertEqual(summary.keyConcepts, ["only-one"])
        XCTAssertEqual(summary.errorsAndFixes, ["fixed"])
        XCTAssertEqual(summary.userMessagesVerbatim, ["原话"])
        XCTAssertEqual(summary.pendingTasks, ["todo"])
        XCTAssertEqual(summary.currentWork, "work")
        XCTAssertEqual(summary.nextStep, "next")
        XCTAssertEqual(summary.files.first?.path, "a.swift")
        XCTAssertEqual(summary.files.first?.role, "p")
    }
}

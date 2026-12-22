import Foundation

struct AgentToolBatchResult: Sendable {
    var callID: String
    var name: String
    var resultText: String
    var failed: Bool
    var duration: TimeInterval
}

/// 只执行无需审批、无 UI 状态的工作区只读工具。
/// 其他工具由 Runtime 保持原有串行路径，避免把审批/写入放入并发 TaskGroup。
enum AgentParallelToolRunner {
    static let supportedTools: Set<String> = ["read_file", "list_dir", "glob", "grep"]

    static func run(
        _ calls: [ModelWireToolCall],
        rootURL: URL,
        maxConcurrency: Int = 3
    ) async -> [AgentToolBatchResult] {
        let reader = AgentWorkspaceReadTools(rootURL: rootURL)
        return await run(calls, maxConcurrency: maxConcurrency) { call in
            let start = Date()
            let arguments = (try? JSONSerialization.jsonObject(with: Data(call.argumentsJSON.utf8))) as? [String: Any] ?? [:]
            do {
                let text: String
                switch call.name {
                case "read_file": text = try reader.readFile(arguments: arguments)
                case "list_dir": text = try reader.listDirectory(arguments: arguments)
                case "glob": text = try reader.glob(arguments: arguments)
                case "grep": text = try reader.grep(arguments: arguments)
                default: throw ResearchToolError.unknownTool(call.name)
                }
                let clipped = AgentObservationBudget.clip(
                    text,
                    limit: AgentToolCatalog.resultLimit(for: call.name),
                    toolName: call.name
                ).text
                return AgentToolBatchResult(
                    callID: call.id, name: call.name, resultText: clipped,
                    failed: false, duration: Date().timeIntervalSince(start)
                )
            } catch {
                return AgentToolBatchResult(
                    callID: call.id,
                    name: call.name,
                    resultText: "工具执行失败：\(error.localizedDescription)",
                    failed: true,
                    duration: Date().timeIntervalSince(start)
                )
            }
        }
    }

    /// 可注入执行器用于验证调度并发度；生产使用上面的只读文件实现。
    static func run(
        _ calls: [ModelWireToolCall],
        maxConcurrency: Int = 3,
        operation: @escaping @Sendable (ModelWireToolCall) async -> AgentToolBatchResult
    ) async -> [AgentToolBatchResult] {
        guard !calls.isEmpty else { return [] }
        let limit = max(1, min(8, maxConcurrency))
        return await withTaskGroup(of: AgentToolBatchResult.self) { group in
            var iterator = calls.makeIterator()
            var running = 0
            var results: [AgentToolBatchResult] = []

            func add(_ call: ModelWireToolCall) {
                running += 1
                group.addTask { await operation(call) }
            }

            while running < limit, let call = iterator.next() { add(call) }
            while let result = await group.next() {
                running -= 1
                results.append(result)
                if let call = iterator.next() { add(call) }
            }
            return results
        }
    }
}

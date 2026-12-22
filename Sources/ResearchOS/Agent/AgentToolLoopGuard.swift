import Foundation

/// 会话内工具循环防护。只统计完全相同的调用，避免误伤重复读取不同分页。
struct AgentToolLoopGuard: Equatable {
    var maximumIdenticalCalls: Int
    private var fingerprints: [String: Int] = [:]
    private var errorKinds: Set<String> = []

    init(maximumIdenticalCalls: Int = 3) {
        self.maximumIdenticalCalls = max(2, maximumIdenticalCalls)
    }

    mutating func shouldBlock(name: String, argumentsJSON: String) -> Bool {
        let key = name + "\n" + argumentsJSON
        let count = (fingerprints[key] ?? 0) + 1
        fingerprints[key] = count
        return count >= maximumIdenticalCalls
    }

    /// 同类错误只保留首条全文事件；后续事件由调用方标注重复次数。
    mutating func shouldFoldError(tool: String, kind: String) -> Bool {
        let key = tool + "|" + kind
        if errorKinds.contains(key) { return true }
        errorKinds.insert(key)
        return false
    }

    mutating func reset() {
        fingerprints.removeAll()
        errorKinds.removeAll()
    }
}

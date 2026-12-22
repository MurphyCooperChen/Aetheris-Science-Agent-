import Foundation

/// Codex `*** Begin Patch` 结构化补丁的解析结果。
/// 语义对照 `codex-rs/apply-patch/src/parser.rs` 的文法：
/// `begin_patch hunk+ end_patch`，hunk 为 Add/Update/Delete，Update 可带 Move to。
enum CodexPatchParser {
    struct Operation: Equatable {
        enum Kind: String, Equatable {
            case add
            case update
            case delete
        }

        var kind: Kind
        var path: String
        /// Add：`+` 前缀行（已去掉前缀）；Update：`@@` hunk 文本行。
        var body: [String] = []
        /// Update hunk 内的 `*** Move to: ` 目标路径。
        var moveTo: String?
    }

    private static let beginMarker = "*** Begin Patch"
    private static let endMarker = "*** End Patch"
    private static let addPrefix = "*** Add File: "
    private static let deletePrefix = "*** Delete File: "
    private static let updatePrefix = "*** Update File: "
    private static let movePrefix = "*** Move to: "

    static func parse(_ text: String) throws -> [Operation] {
        var lines = text.components(separatedBy: "\n")
        while let last = lines.last, last.isEmpty {
            lines.removeLast()
        }
        guard lines.first == beginMarker else {
            throw ResearchToolError.invalidArguments(
                "The first line of the patch must be '\(beginMarker)'"
            )
        }
        guard lines.last == endMarker else {
            throw ResearchToolError.invalidArguments(
                "The last line of the patch must be '\(endMarker)'"
            )
        }
        guard lines.count >= 3 else {
            throw ResearchToolError.invalidArguments("Patch must contain at least one file operation")
        }

        var operations: [Operation] = []
        var index = 1
        let bodyEnd = lines.count - 1
        while index < bodyEnd {
            let line = lines[index]
            if line.hasPrefix(addPrefix) {
                var body: [String] = []
                index += 1
                while index < bodyEnd, !lines[index].hasPrefix("*** ") {
                    let content = lines[index]
                    guard content.hasPrefix("+") else {
                        throw ResearchToolError.invalidArguments(
                            "Every line in an Add File section must start with '+'"
                        )
                    }
                    body.append(String(content.dropFirst()))
                    index += 1
                }
                guard !body.isEmpty else {
                    throw ResearchToolError.invalidArguments("Add File section must contain at least one line")
                }
                operations.append(Operation(kind: .add, path: String(line.dropFirst(addPrefix.count)), body: body))
            } else if line.hasPrefix(deletePrefix) {
                operations.append(Operation(
                    kind: .delete,
                    path: String(line.dropFirst(deletePrefix.count))
                ))
                index += 1
            } else if line.hasPrefix(updatePrefix) {
                var body: [String] = []
                var moveTo: String?
                index += 1
                while index < bodyEnd {
                    let content = lines[index]
                    if content.hasPrefix(movePrefix) {
                        moveTo = String(content.dropFirst(movePrefix.count))
                        index += 1
                        continue
                    }
                    if content.hasPrefix("*** ") { break }
                    body.append(content)
                    index += 1
                }
                operations.append(Operation(
                    kind: .update,
                    path: String(line.dropFirst(updatePrefix.count)),
                    body: body,
                    moveTo: moveTo
                ))
            } else {
                throw ResearchToolError.invalidArguments(
                    "Expected a patch section (Add/Update/Delete File), got: \(line)"
                )
            }
        }
        guard !operations.isEmpty else {
            throw ResearchToolError.invalidArguments("Patch must contain at least one file operation")
        }
        return operations
    }
}

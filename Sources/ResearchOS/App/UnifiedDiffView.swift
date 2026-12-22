import SwiftUI

/// 行级 unified diff 的数据模型与解析器。渲染见 `UnifiedDiffView`。
enum UnifiedDiffParser {
    enum Kind: Equatable {
        case context
        case added
        case removed
        case hunkHeader
        case meta
    }

    struct Line: Identifiable, Equatable {
        let id: Int
        let kind: Kind
        let oldNumber: Int?
        let newNumber: Int?
        let text: String
    }

    struct Hunk: Identifiable, Equatable {
        let id: Int
        let header: String
        let lines: [Line]
    }

    /// 解析 unified diff 文本。同时容忍 `UnifiedPatchApplier.diff` 产出的
    /// 裸 `@@` 头（无行号范围）与标准 `@@ -a,b +c,d @@` 头。
    static func parse(_ diff: String) -> [Hunk] {
        var hunks: [Hunk] = []
        var currentHeader: String?
        var currentLines: [Line] = []
        var lineID = 0
        var oldNumber: Int?
        var newNumber: Int?

        func flush() {
            guard let header = currentHeader else { return }
            hunks.append(Hunk(id: hunks.count, header: header, lines: currentLines))
            currentHeader = nil
            currentLines = []
        }

        for raw in diff.components(separatedBy: "\n") {
            if raw.hasPrefix("--- ") || raw.hasPrefix("+++ ") {
                continue
            }
            if raw.hasPrefix("@@") {
                flush()
                currentHeader = raw
                let (oldStart, newStart) = hunkStarts(from: raw)
                oldNumber = oldStart
                newNumber = newStart
                continue
            }
            guard currentHeader != nil else { continue }
            let kind: Kind
            var oldLine: Int?
            var newLine: Int?
            if raw.hasPrefix("+") {
                kind = .added
                newLine = newNumber
                newNumber = newNumber.map { $0 + 1 }
            } else if raw.hasPrefix("-") {
                kind = .removed
                oldLine = oldNumber
                oldNumber = oldNumber.map { $0 + 1 }
            } else if raw.hasPrefix("\\") {
                // "\ No newline at end of file"
                kind = .meta
            } else {
                kind = .context
                oldLine = oldNumber
                newLine = newNumber
                oldNumber = oldNumber.map { $0 + 1 }
                newNumber = newNumber.map { $0 + 1 }
            }
            let text = raw.isEmpty ? "" : String(raw.dropFirst())
            currentLines.append(Line(
                id: lineID, kind: kind, oldNumber: oldLine, newNumber: newLine, text: text
            ))
            lineID += 1
        }
        flush()
        return hunks
    }

    /// 两个完整文本按行对比，生成单个 hunk 的行级序列。
    /// 与 `MissionArtifactVersioning.compare` 使用同一套 CollectionDifference
    /// 语义，保证摘要计数与渲染一致。
    static func lineDiff(previous: String, current: String) -> [Hunk] {
        let oldLines = previous.components(separatedBy: "\n")
        let newLines = current.components(separatedBy: "\n")
        let difference = newLines.difference(from: oldLines)
        let removedOffsets = Set(
            difference.removals.compactMap { change -> Int? in
                if case .remove(let offset, _, _) = change { return offset }
                return nil
            }
        )
        let insertedOffsets = Set(
            difference.insertions.compactMap { change -> Int? in
                if case .insert(let offset, _, _) = change { return offset }
                return nil
            }
        )

        var lines: [Line] = []
        var oldIndex = 0
        var newIndex = 0
        while oldIndex < oldLines.count || newIndex < newLines.count {
            if oldIndex < oldLines.count, removedOffsets.contains(oldIndex) {
                lines.append(Line(
                    id: lines.count, kind: .removed,
                    oldNumber: oldIndex + 1, newNumber: nil,
                    text: oldLines[oldIndex]
                ))
                oldIndex += 1
            } else if newIndex < newLines.count, insertedOffsets.contains(newIndex) {
                lines.append(Line(
                    id: lines.count, kind: .added,
                    oldNumber: nil, newNumber: newIndex + 1,
                    text: newLines[newIndex]
                ))
                newIndex += 1
            } else if oldIndex < oldLines.count, newIndex < newLines.count {
                lines.append(Line(
                    id: lines.count, kind: .context,
                    oldNumber: oldIndex + 1, newNumber: newIndex + 1,
                    text: oldLines[oldIndex]
                ))
                oldIndex += 1
                newIndex += 1
            } else if oldIndex < oldLines.count {
                lines.append(Line(
                    id: lines.count, kind: .removed,
                    oldNumber: oldIndex + 1, newNumber: nil,
                    text: oldLines[oldIndex]
                ))
                oldIndex += 1
            } else {
                lines.append(Line(
                    id: lines.count, kind: .added,
                    oldNumber: nil, newNumber: newIndex + 1,
                    text: newLines[newIndex]
                ))
                newIndex += 1
            }
        }
        guard lines.contains(where: { $0.kind == .added || $0.kind == .removed }) else {
            return []
        }
        return [Hunk(id: 0, header: "@@", lines: lines)]
    }

    private static func hunkStarts(from header: String) -> (Int?, Int?) {
        // "@@ -12,3 +14,5 @@ ..." 或裸 "@@"
        guard header.count > 4 else { return (nil, nil) }
        let body = header.dropFirst(2)
        guard let plusRange = body.range(of: " +") else { return (nil, nil) }
        // 两段都以 '-' / '+' 开头，先去掉符号再取起始行号。
        let oldPart = body[body.startIndex..<plusRange.lowerBound]
            .trimmingCharacters(in: CharacterSet(charactersIn: " -"))
        let newPart = body[plusRange.upperBound...]
            .prefix(while: { $0 != " " && $0 != "@" })
            .trimmingCharacters(in: CharacterSet(charactersIn: " +"))
        return (Int(oldPart.split(separator: ",").first ?? ""), Int(newPart.split(separator: ",").first ?? ""))
    }
}

/// 行级 diff 渲染：±行着色、新旧行号、hunk 头，长行横向滚动。
struct UnifiedDiffView: View {
    let hunks: [UnifiedDiffParser.Hunk]
    var showLineNumbers = true
    var baseFontSize: CGFloat = 9

    init(diff: String, showLineNumbers: Bool = true, baseFontSize: CGFloat = 9) {
        self.hunks = UnifiedDiffParser.parse(diff)
        self.showLineNumbers = showLineNumbers
        self.baseFontSize = baseFontSize
    }

    init(previous: String, current: String, showLineNumbers: Bool = true, baseFontSize: CGFloat = 9) {
        self.hunks = UnifiedDiffParser.lineDiff(previous: previous, current: current)
        self.showLineNumbers = showLineNumbers
        self.baseFontSize = baseFontSize
    }

    var body: some View {
        if hunks.isEmpty || hunks.allSatisfy({ $0.lines.isEmpty }) {
            Text("（无文本差异）")
                .font(.system(size: baseFontSize, design: .monospaced))
                .foregroundStyle(CodexTheme.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
        } else {
            ScrollView([.vertical, .horizontal]) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(hunks) { hunk in
                        Text(hunk.header)
                            .font(.system(size: baseFontSize, weight: .semibold, design: .monospaced))
                            .foregroundStyle(CodexTheme.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(CodexTheme.faintFill)
                        ForEach(hunk.lines) { line in
                            row(line)
                        }
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    private func row(_ line: UnifiedDiffParser.Line) -> some View {
        HStack(spacing: 0) {
            if showLineNumbers {
                Text(line.oldNumber.map(String.init) ?? "")
                    .frame(width: 34, alignment: .trailing)
                Text(line.newNumber.map(String.init) ?? "")
                    .frame(width: 34, alignment: .trailing)
            }
            Text(symbol(for: line.kind))
                .frame(width: 14, alignment: .center)
            Text(line.text.isEmpty ? " " : line.text)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .font(.system(size: baseFontSize, design: .monospaced))
        .foregroundStyle(foreground(for: line.kind))
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background(for: line.kind))
    }

    private func symbol(for kind: UnifiedDiffParser.Kind) -> String {
        switch kind {
        case .added: "+"
        case .removed: "-"
        case .context, .hunkHeader, .meta: " "
        }
    }

    private func foreground(for kind: UnifiedDiffParser.Kind) -> Color {
        switch kind {
        case .added: CodexTheme.green
        case .removed: CodexTheme.orange
        case .meta: CodexTheme.tertiary
        default: CodexTheme.text
        }
    }

    private func background(for kind: UnifiedDiffParser.Kind) -> Color {
        switch kind {
        case .added: CodexTheme.green.opacity(0.12)
        case .removed: CodexTheme.orange.opacity(0.12)
        default: Color.clear
        }
    }
}

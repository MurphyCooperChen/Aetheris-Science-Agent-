import Foundation
import Carbon

enum MissionExporter {
    private static let fileManager = FileManager.default

    // MARK: - Public entry

    static func exportAll(
        _ content: MissionExportContent,
        missionDirectory: URL,
        formats: Set<String>? = nil
    ) async throws -> [MissionExportResult] {
        func enabled(_ kind: String) -> Bool { formats == nil || formats?.contains(kind) == true }
        let root = missionDirectory.standardizedFileURL
        let reportEnabled = ["markdown", "html", "tex", "pdf"].contains { enabled($0) }
        let slidesEnabled = enabled("pptx") || enabled("slides") || enabled("keynote")
        var directories = ["code"]
        if reportEnabled { directories.append(contentsOf: ["report", "report/assets"]) }
        if enabled("web") { directories.append(contentsOf: ["web", "web/assets"]) }
        if slidesEnabled { directories.append(contentsOf: ["slides", "slides/assets"]) }
        do {
            try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
            for relative in directories {
                try fileManager.createDirectory(
                    at: root.appendingPathComponent(relative, isDirectory: true),
                    withIntermediateDirectories: true
                )
            }
        } catch {
            throw MissionExportError.failed("无法创建交付目录：\(error.localizedDescription)")
        }

        let figures = prepareFigures(
            content.figureRelativePaths,
            root: root,
            includeReport: reportEnabled,
            includeWeb: enabled("web"),
            includeSlides: slidesEnabled
        )
        let figureMap = Dictionary(figures.flatMap { figure in
            [(figure.originalPath, figure), (figure.sourcePath, figure)]
        }, uniquingKeysWith: { first, _ in first })

        var results: [MissionExportResult] = []

        // Markdown 是最基础的交付物，但写入失败也不阻止其余格式尽力导出。
        if enabled("markdown") {
        do {
            let markdown = renderMarkdown(content, figureMap: figureMap)
            try write(markdown, to: root.appendingPathComponent("report/report.md"))
            results.append(MissionExportResult(
                relativePath: "report/report.md",
                kind: "markdown",
                detail: "Markdown 报告，含封面目录及实际提供的摘要、正文、证据表与参考文献"
            ))
        } catch {
            results.append(failure("markdown", "report/report.md", error))
        }
        }

        if enabled("html") {
        do {
            let html = renderReportHTML(content, root: root, figureMap: figureMap)
            try write(html, to: root.appendingPathComponent("report/report.html"))
            results.append(MissionExportResult(
                relativePath: "report/report.html",
                kind: "html",
                detail: "自包含 HTML；CSS 与图片均已内嵌，无外部资源依赖"
            ))
        } catch {
            results.append(failure("html", "report/report.html", error))
        }
        }

        let pdfAvailable: Bool
        if enabled("tex") || enabled("pdf") {
        do {
            let tex = renderTeX(content, figures: figures, figureMap: figureMap)
            let texURL = root.appendingPathComponent("report/report.tex")
            try write(tex, to: texURL)
            let compilation = compilePDF(reportDirectory: root.appendingPathComponent("report", isDirectory: true))
            switch compilation {
            case .success(let detail):
                pdfAvailable = true
                results.append(MissionExportResult(
                    relativePath: "report/report.tex",
                    kind: "tex",
                    detail: "XeLaTeX 源文件；\(detail)"
                ))
                results.append(MissionExportResult(
                    relativePath: "report/report.pdf",
                    kind: "pdf",
                    detail: detail
                ))
            case .failure(let message):
                pdfAvailable = false
                results.append(MissionExportResult(
                    relativePath: "report/report.tex",
                    kind: "tex",
                    detail: "TeX 已保留；PDF 未编译：\(message)"
                ))
            }
        } catch {
            pdfAvailable = false
            results.append(failure("tex", "report/report.tex", error))
        }
        } else { pdfAvailable = false }

        if enabled("web") {
        do {
            let web = renderWebHTML(
                content, figures: figures, figureMap: figureMap,
                pdfAvailable: pdfAvailable, formats: formats
            )
            try write(web, to: root.appendingPathComponent("web/index.html"))
            results.append(MissionExportResult(
                relativePath: "web/index.html",
                kind: "web",
                detail: "静态网站与本地 assets，可直接通过 file:// 打开"
            ))
        } catch {
            results.append(failure("web", "web/index.html", error))
        }
        }

        if enabled("pptx") || enabled("slides") {
        // PPTX 是关键交付格式：脚本或 python-pptx 失败必须向上抛出。
        try exportSlides(content, figures: figures, root: root)
        results.append(MissionExportResult(
            relativePath: "slides/research-deck.pptx",
            kind: "pptx",
            detail: "可编辑研究汇报；每页含来源备注，生成脚本位于 code/export_slides.py"
        ))
        }

        if enabled("keynote") {
        let keynote = exportKeynote(root: root)
        results.append(keynote)
        }

        if enabled("evidence") {
            let evidenceURL = root.appendingPathComponent("evidence.json")
            if fileManager.fileExists(atPath: evidenceURL.path) {
                results.append(MissionExportResult(
                    relativePath: "evidence.json",
                    kind: "evidence",
                    detail: "主张—来源—核验状态矩阵（JSON）"
                ))
            } else if !content.evidenceMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                do {
                    let markdownURL = root.appendingPathComponent("report/evidence.md")
                    if !fileManager.fileExists(atPath: markdownURL.deletingLastPathComponent().path) {
                        try fileManager.createDirectory(at: markdownURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    }
                    try write(content.evidenceMarkdown, to: markdownURL)
                    results.append(MissionExportResult(
                        relativePath: "report/evidence.md",
                        kind: "evidence",
                        detail: "主张—来源—核验状态矩阵（Markdown）"
                    ))
                } catch {
                    results.append(failure("evidence", "report/evidence.md", error))
                }
            }
        }

        return results.sorted { lhs, rhs in
            let order = ["markdown": 0, "html": 1, "tex": 2, "pdf": 3, "web": 4, "pptx": 5, "keynote": 6]
            let left = order[lhs.kind] ?? 99
            let right = order[rhs.kind] ?? 99
            return left == right ? lhs.relativePath < rhs.relativePath : left < right
        }
    }

    // MARK: - Figure handling

    private struct ExportedFigure {
        let originalPath: String
        let sourcePath: String
        let assetName: String
        let mimeType: String
        let texIncludable: Bool
    }

    private static func prepareFigures(
        _ paths: [String],
        root: URL,
        includeReport: Bool = true,
        includeWeb: Bool = true,
        includeSlides: Bool = true
    ) -> [ExportedFigure] {
        var output: [ExportedFigure] = []
        for (index, relativePath) in paths.enumerated() {
            guard let source = resolveMissionFile(relativePath, root: root),
                  let data = try? Data(contentsOf: source), !data.isEmpty else {
                continue
            }

            let pathExtension = source.pathExtension.lowercased()
            let allowedExtensions = ["png", "jpg", "jpeg", "gif", "webp", "svg", "pdf"]
            let safeExtension = allowedExtensions.contains(pathExtension) ? pathExtension : "png"
            let assetName = String(format: "figure-%02d.%@", index + 1, safeExtension)
            let reportAsset = root.appendingPathComponent("report/assets", isDirectory: true)
                .appendingPathComponent(assetName)
            let webAsset = root.appendingPathComponent("web/assets", isDirectory: true)
                .appendingPathComponent(assetName)
            let slideAsset = root.appendingPathComponent("slides/assets", isDirectory: true)
                .appendingPathComponent(assetName)

            do {
                if includeReport { try data.write(to: reportAsset, options: .atomic) }
                if includeWeb { try data.write(to: webAsset, options: .atomic) }
                if includeSlides { try data.write(to: slideAsset, options: .atomic) }
            } catch {
                continue
            }

            let mime: String
            switch safeExtension {
            case "jpg", "jpeg": mime = "image/jpeg"
            case "gif": mime = "image/gif"
            case "webp": mime = "image/webp"
            case "svg": mime = "image/svg+xml"
            default: mime = "image/png"
            }
            let texExtensions: Set<String> = ["png", "jpg", "jpeg", "pdf"]
            output.append(ExportedFigure(
                originalPath: relativePath,
                sourcePath: source.standardizedFileURL.path,
                assetName: assetName,
                mimeType: mime,
                texIncludable: texExtensions.contains(safeExtension)
            ))
        }
        return output
    }

    private static func resolveMissionFile(_ relativePath: String, root: URL) -> URL? {
        guard !relativePath.isEmpty else { return nil }
        let url: URL
        if relativePath.hasPrefix("/") {
            url = URL(fileURLWithPath: relativePath)
        } else {
            url = root.appendingPathComponent(relativePath)
        }
        let standardized = url.standardizedFileURL
        let rootPath = root.standardizedFileURL.path
        guard standardized.path == rootPath || standardized.path.hasPrefix(rootPath + "/") else {
            return nil
        }
        return fileManager.isReadableFile(atPath: standardized.path) ? standardized : nil
    }

    private static func figure(for path: String, figures: [String: ExportedFigure]) -> ExportedFigure? {
        guard !path.isEmpty else { return nil }
        if let direct = figures[path] { return direct }
        let normalized = path.replacingOccurrences(of: "./", with: "")
        guard !normalized.isEmpty else { return nil }
        if let direct = figures[normalized] { return direct }
        return figures.first(where: { key, _ in
            key.hasSuffix("/" + normalized)
        })?.value
    }

    private static func dataURI(for figure: ExportedFigure, root: URL) -> String? {
        let url = root.appendingPathComponent("report/assets", isDirectory: true)
            .appendingPathComponent(figure.assetName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return "data:\(figure.mimeType);base64,\(data.base64EncodedString())"
    }

    // MARK: - Report structure

    private struct ReportSection {
        let id: String
        let title: String
        let markdown: String
        let headingLevels: [Int]
        let localHeadingNumbers: [String]
        let headingTitles: [String]
        let documentTitleIndex: Int?
        var chapterNumber: String?

        func headingNumber(at index: Int) -> String {
            guard id != "abstract", !localHeadingNumbers[index].isEmpty else { return "" }
            guard let chapterNumber else { return localHeadingNumbers[index] }
            return chapterNumber + "." + localHeadingNumbers[index]
        }
    }

    private struct ReportOutlineEntry {
        let id: String
        let level: Int
        let title: String
        let number: String
    }

    private struct PreparedReport {
        let sections: [ReportSection]
        let includesFigures: Bool
        let outline: [ReportOutlineEntry]
    }

    private static func prepareReport(_ content: MissionExportContent) -> PreparedReport {
        let abstract = makeReportSection(id: "abstract", title: "摘要", markdown: content.abstract)
        let body = makeReportSection(id: "body", title: "研究正文", markdown: content.markdownBody)
        let evidence = makeReportSection(id: "evidence", title: "证据矩阵", markdown: content.evidenceMarkdown)
        let references = makeReportSection(id: "references", title: "参考文献", markdown: content.referencesMarkdown)
        let includesFigures = !content.figureRelativePaths.isEmpty
        var sections = [abstract, body, evidence, references].compactMap { $0 }
        var chapter = 0
        for index in sections.indices where sections[index].id != "abstract" {
            chapter += 1
            sections[index].chapterNumber = String(chapter)
        }
        var outline = sections.flatMap { section -> [ReportOutlineEntry] in
            let root = [ReportOutlineEntry(
                id: section.id,
                level: 2,
                title: section.title,
                number: section.chapterNumber ?? ""
            )]
            let children = section.headingTitles.indices.compactMap { index -> ReportOutlineEntry? in
                guard index != section.documentTitleIndex else { return nil }
                return ReportOutlineEntry(
                    id: "\(section.id)-heading-\(index)",
                    level: min(6, section.headingLevels[index] + 2),
                    title: section.headingTitles[index],
                    number: section.headingNumber(at: index)
                )
            }
            return root + children
        }
        if includesFigures {
            chapter += 1
            outline.append(ReportOutlineEntry(id: "figures", level: 2, title: "图表", number: String(chapter)))
        }
        return PreparedReport(sections: sections, includesFigures: includesFigures, outline: outline)
    }

    private static func makeReportSection(id: String, title: String, markdown: String) -> ReportSection? {
        let normalized = pruneEmptyHeadings(in: normalizeReportHeadings(markdown), duplicateTitle: title)
        guard hasRenderableContent(normalized) else { return nil }
        let blocks = parseBlocks(normalized)
        let sourceHeadings = blocks.compactMap { block -> (level: Int, text: String)? in
            if case .heading(let level, let text) = block { return (level, text) }
            return nil
        }
        let firstContentBlock = blocks.first { block in
            if case .rule = block { return false }
            return true
        }
        let documentTitleIndex: Int?
        if case .heading(1, _) = firstContentBlock {
            documentTitleIndex = 0
        } else {
            documentTitleIndex = nil
        }
        let shallowest = sourceHeadings.enumerated().compactMap { index, heading in
            index == documentTitleIndex ? nil : heading.level
        }.min() ?? sourceHeadings.map(\.level).min() ?? 1
        var levels: [Int: Int] = [:]
        var previousLevel = 0
        var numbers: [String] = []
        var normalizedLevels: [Int] = []
        for (index, heading) in sourceHeadings.enumerated() {
            if index == documentTitleIndex {
                normalizedLevels.append(1)
                numbers.append("")
                previousLevel = 0
                levels.removeAll()
                continue
            }
            let proposed = max(1, heading.level - shallowest + 1)
            let level = previousLevel == 0 ? 1 : min(proposed, previousLevel + 1)
            previousLevel = level
            normalizedLevels.append(level)
            levels[level, default: 0] += 1
            if level < 6 {
                for deeper in (level + 1)...6 { levels[deeper] = 0 }
            }
            numbers.append((1...level).compactMap { levels[$0] }.map(String.init).joined(separator: "."))
        }
        return ReportSection(
            id: id,
            title: title,
            markdown: normalized,
            headingLevels: normalizedLevels,
            localHeadingNumbers: numbers,
            headingTitles: sourceHeadings.map { plainHeadingText($0.text) },
            documentTitleIndex: documentTitleIndex
        )
    }

    private static func hasRenderableContent(_ markdown: String) -> Bool {
        parseBlocks(markdown).contains { block in
            switch block {
            case .heading, .rule:
                return false
            case .paragraph(let text), .code(let text):
                return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            case .unorderedList(let items), .orderedList(let items):
                return items.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            case .quote(let lines):
                return lines.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            case .table(_, let rows):
                return rows.contains { row in
                    row.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                }
            }
        }
    }

    /// Removes source numbering such as “一、”, “（二）”, “2.1” and “2.1.1”.
    /// Code fences are left untouched. The operation is idempotent.
    static func normalizeReportHeadings(_ markdown: String) -> String {
        let lines = normalizedLines(from: markdown) { line in
            guard let heading = parseHeading(line) else { return line }
            let title = stripHeadingNumbering(heading.text)
            return String(repeating: "#", count: heading.level) + " " + title
        }
        return lines.joined(separator: "\n")
    }

    private static func normalizedLines(from markdown: String, transform: (String) -> String) -> [String] {
        let normalizedNewlines = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var inCodeFence = false
        return normalizedNewlines.components(separatedBy: "\n").map { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                inCodeFence.toggle()
                return line
            }
            guard !inCodeFence else { return line }
            return transform(line)
        }
    }

    private static func stripHeadingNumbering(_ text: String) -> String {
        let patterns = [
            #"^\s*第\s*[一二三四五六七八九十百千万零〇两0-9]+\s*[章节部分篇]\s*[：:、.．]?\s*"#,
            #"^\s*[（(]\s*(?:[一二三四五六七八九十百千万零〇两0-9]+(?:\.\d+)*|\d+(?:\.\d+)*)\s*[）)]\s*"#,
            #"^\s*[一二三四五六七八九十百千万零〇两]+\s*[、.．]\s*"#,
            #"^\s*\d+\.\d+(?:\.\d+)*(?:\s*[、.．)]\s*|\s+|(?=\p{Han}))"#,
            #"^\s*\d+\s*[、.．)]\s*"#,
            #"^\s*\d{1,2}\s+(?=\S)"#,
            #"^\s*\d+(?:\.\d+)+\s*$"#
        ]
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for _ in 0..<3 {
            var changed = false
            for pattern in patterns {
                let updated = regexReplace(pattern, in: value, template: "")
                if updated != value {
                    value = updated.trimmingCharacters(in: .whitespaces)
                    changed = true
                    break
                }
            }
            if !changed { break }
        }
        return value
    }

    private static func pruneEmptyHeadings(in markdown: String, duplicateTitle: String?) -> String {
        let lines = markdown.components(separatedBy: "\n")
        guard !lines.isEmpty else { return markdown }
        var headings: [(index: Int, level: Int, text: String)] = []
        var meaningful = Array(repeating: false, count: lines.count)
        var tableHeaders = Set<Int>()
        if lines.count > 1 {
            for index in 0..<(lines.count - 1) where parseTable(lines[index], lines[index + 1]) != nil {
                tableHeaders.insert(index)
            }
        }
        var inCodeFence = false

        for (index, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                inCodeFence.toggle()
                continue
            }
            if inCodeFence {
                meaningful[index] = !trimmed.isEmpty
                continue
            }
            if let heading = parseHeading(line) {
                headings.append((index, heading.level, heading.text))
                continue
            }
            if trimmed.isEmpty || isHorizontalRule(trimmed) || isTableSeparatorLine(trimmed) || tableHeaders.contains(index) {
                continue
            }
            meaningful[index] = true
        }

        var removed = Set<Int>()
        for (position, heading) in headings.enumerated() {
            if heading.text.isEmpty || heading.text == duplicateTitle {
                removed.insert(heading.index)
            }
            var end = lines.count
            if position + 1 < headings.count {
                for next in headings[(position + 1)...] where next.level <= heading.level {
                    end = next.index
                    break
                }
            }
            let hasContent = end > heading.index + 1 && meaningful[(heading.index + 1)..<end].contains(true)
            if !hasContent { removed.insert(heading.index) }
        }
        guard !removed.isEmpty else { return markdown }
        return lines.enumerated()
            .filter { index, _ in !removed.contains(index) }
            .map(\.element)
            .joined(separator: "\n")
    }

    private static func isTableSeparatorLine(_ text: String) -> Bool {
        guard text.contains("|") else { return false }
        let cells = splitTableRow(text)
        return !cells.isEmpty && cells.allSatisfy { cell in
            let compact = cell.replacingOccurrences(of: " ", with: "")
            return compact.count >= 3 && compact.allSatisfy { $0 == "-" || $0 == ":" }
        }
    }

    private static func numberedMarkdownBody(_ section: ReportSection) -> String {
        var headingIndex = 0
        return normalizedLines(from: section.markdown) { line in
            guard let heading = parseHeading(line) else { return line }
            defer { headingIndex += 1 }
            let level = min(6, section.headingLevels[headingIndex] + 2)
            let number = section.headingNumber(at: headingIndex)
            let prefix = number.isEmpty ? "" : number + " "
            return String(repeating: "#", count: level) + " " + prefix + heading.text
        }.joined(separator: "\n")
    }

    private static func plainHeadingText(_ text: String) -> String {
        stripMarkdownLinks(text.replacingOccurrences(of: "![", with: "["))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func reportGenerationDate() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }

    private static func renderMarkdown(_ content: MissionExportContent, figureMap: [String: ExportedFigure]) -> String {
        let report = prepareReport(content)
        var lines: [String] = [
            "# \(content.title)",
            "",
            "生成日期：\(reportGenerationDate())",
            ""
        ]

        if !report.outline.isEmpty {
            lines.append(contentsOf: ["## 目录", ""])
            for entry in report.outline {
                let indentation = String(repeating: "  ", count: max(0, entry.level - 2))
                let number = entry.number.isEmpty ? "" : entry.number + " "
                lines.append("\(indentation)- \(number)\(entry.title)")
            }
            lines.append("")
        }

        for section in report.sections {
            lines.append(contentsOf: ["## \(section.title)", ""])
            let body = numberedMarkdownBody(section)
            lines.append(contentsOf: [body, ""])
        }

        if report.includesFigures {
            let chapter = report.outline.last(where: { $0.id == "figures" })?.number ?? ""
            lines.append(contentsOf: ["## \(chapter) 图表", ""])
            for (index, path) in content.figureRelativePaths.enumerated() {
                let location: String
                if let figure = figure(for: path, figures: figureMap) {
                    location = "assets/\(figure.assetName)"
                } else {
                    location = path
                }
                lines.append("![图 \(index + 1)](\(location))")
                lines.append("")
            }
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }

    // MARK: - Tiny Markdown parser (plain text is always retained)

    private enum MarkdownBlock {
        case heading(Int, String)
        case paragraph(String)
        case unorderedList([String])
        case orderedList([String])
        case quote([String])
        case code(String)
        case table([String], [[String]])
        case rule
    }

    private static func parseBlocks(_ markdown: String) -> [MarkdownBlock] {
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        var blocks: [MarkdownBlock] = []
        var index = 0

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                index += 1
                continue
            }

            if trimmed.hasPrefix("```") {
                index += 1
                var code: [String] = []
                while index < lines.count && !lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    code.append(lines[index])
                    index += 1
                }
                if index < lines.count { index += 1 }
                blocks.append(.code(code.joined(separator: "\n")))
                continue
            }

            if let heading = parseHeading(line) {
                blocks.append(.heading(heading.level, heading.text))
                index += 1
                continue
            }

            if isHorizontalRule(trimmed) {
                blocks.append(.rule)
                index += 1
                continue
            }

            if index + 1 < lines.count,
               let table = parseTable(lines[index], lines[index + 1]) {
                var rows: [[String]] = []
                index += 2
                while index < lines.count {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    if candidate.isEmpty || !candidate.contains("|") { break }
                    rows.append(splitTableRow(lines[index]))
                    index += 1
                }
                blocks.append(.table(table, rows))
                continue
            }

            if let item = listItem(line) {
                var items: [String] = []
                let ordered = item.ordered
                while index < lines.count, let next = listItem(lines[index]), next.ordered == ordered {
                    items.append(next.text)
                    index += 1
                }
                blocks.append(ordered ? .orderedList(items) : .unorderedList(items))
                continue
            }

            if trimmed.hasPrefix(">") {
                var quotes: [String] = []
                while index < lines.count {
                    let value = lines[index].trimmingCharacters(in: .whitespaces)
                    guard value.hasPrefix(">") else { break }
                    quotes.append(String(value.dropFirst().drop(while: { $0 == " " })))
                    index += 1
                }
                blocks.append(.quote(quotes))
                continue
            }

            var paragraph: [String] = []
            while index < lines.count {
                let current = lines[index]
                let currentTrimmed = current.trimmingCharacters(in: .whitespaces)
                if currentTrimmed.isEmpty || parseHeading(current) != nil ||
                    currentTrimmed.hasPrefix("```") || listItem(current) != nil ||
                    currentTrimmed.hasPrefix(">") || isHorizontalRule(currentTrimmed) {
                    break
                }
                paragraph.append(current.trimmedTrailingWhitespace())
                index += 1
            }
            if paragraph.isEmpty {
                index += 1
            } else {
                blocks.append(.paragraph(paragraph.joined(separator: "\n")))
            }
        }
        return blocks
    }

    private static func parseHeading(_ line: String) -> (level: Int, text: String)? {
        var level = 0
        for character in line {
            if character == "#" { level += 1 } else { break }
        }
        guard (1...6).contains(level) else { return nil }
        let start = line.index(line.startIndex, offsetBy: level)
        guard start < line.endIndex, line[start] == " " || line[start] == "\t" else { return nil }
        let text = line[start...].trimmingCharacters(in: .whitespaces)
        return (level, text)
    }

    private static func isHorizontalRule(_ text: String) -> Bool {
        let compact = text.replacingOccurrences(of: " ", with: "")
        return compact == "---" || compact == "***" || compact == "___"
    }

    private static func listItem(_ line: String) -> (ordered: Bool, text: String)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
            return (false, String(trimmed.dropFirst(2)))
        }
        let ns = trimmed as NSString
        let pattern = #"^\d+[.)]\s+(.+)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges > 1 else { return nil }
        return (true, ns.substring(with: match.range(at: 1)))
    }

    private static func parseTable(_ first: String, _ second: String) -> [String]? {
        guard first.contains("|"), second.contains("-") else { return nil }
        let separatorCells = splitTableRow(second)
        guard !separatorCells.isEmpty else { return nil }
        let valid = separatorCells.allSatisfy { cell in
            let compact = cell.replacingOccurrences(of: " ", with: "")
            return compact.count >= 3 && compact.allSatisfy { $0 == "-" || $0 == ":" }
        }
        guard valid else { return nil }
        return splitTableRow(first)
    }

    private static func splitTableRow(_ line: String) -> [String] {
        var value = line.trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("|") { value.removeFirst() }
        if value.hasSuffix("|") { value.removeLast() }
        return value.components(separatedBy: "|").map {
            $0.trimmingCharacters(in: .whitespaces)
                .replacingOccurrences(of: "\\|", with: "|")
        }
    }

    // MARK: - HTML

    private static func renderReportHTML(
        _ content: MissionExportContent,
        root: URL,
        figureMap: [String: ExportedFigure]
    ) -> String {
        let report = prepareReport(content)
        var sections: [String] = [reportCover(title: content.title, date: reportGenerationDate()), reportTableOfContents(report.outline)]
        sections.append(contentsOf: report.sections.map {
            renderSectionHTML($0, figureMap: figureMap, root: root)
        })

        if report.includesFigures {
            var gallery = "<section id=\"figures\" class=\"report-section chapter\"><h2><span class=\"heading-number\">\(report.outline.last(where: { $0.id == "figures" })?.number ?? "")</span>图表</h2><div class=\"figure-grid\">"
            for (index, path) in content.figureRelativePaths.enumerated() {
                if let figure = figure(for: path, figures: figureMap),
                   let uri = dataURI(for: figure, root: root) {
                    gallery += "<figure><img src=\"\(uri)\" alt=\"图 \(index + 1)\"><figcaption>图 \(index + 1) · \(escapeHTML(path))</figcaption></figure>"
                } else {
                    gallery += "<p class=\"notice\">图 \(index + 1) 无法读取：\(escapeHTML(path))</p>"
                }
            }
            gallery += "</div></section>"
            sections.append(gallery)
        }
        return htmlDocument(title: content.title, body: sections.joined(separator: "\n"))
    }

    private static func renderWebHTML(
        _ content: MissionExportContent,
        figures: [ExportedFigure],
        figureMap: [String: ExportedFigure],
        pdfAvailable: Bool,
        formats: Set<String>? = nil
    ) -> String {
        func available(_ kind: String) -> Bool { formats == nil || formats?.contains(kind) == true }
        let report = prepareReport(content)
        var sections: [String] = []
        sections.append("<header class=\"web-hero\"><p class=\"kicker\">MISSION RESEARCH DOSSIER</p><h1>\(escapeHTML(content.title))</h1><p>可追溯的研究摘要、证据、图表与参考资料。</p></header>")
        var downloads: [String] = []
        if available("html") { downloads.append("<a class=\"button\" href=\"../report/report.html\">阅读完整报告</a>") }
        if available("markdown") { downloads.append("<a class=\"button\" href=\"../report/report.md\">Markdown</a>") }
        if available("tex") { downloads.append("<a class=\"button\" href=\"../report/report.tex\">LaTeX</a>") }
        if available("pdf") {
            downloads.append(pdfAvailable
                ? "<a class=\"button\" href=\"../report/report.pdf\">PDF</a>"
                : "<span class=\"button disabled\">PDF 未编译</span>")
        }
        if available("pptx") { downloads.append("<a class=\"button\" href=\"../slides/research-deck.pptx\">下载 PPTX</a>") }
        let downloadsHTML = downloads.isEmpty ? "" : "<section class=\"downloads\" aria-label=\"交付物下载\">\(downloads.joined(separator: "\n"))</section>"
        sections.append(downloadsHTML)
        sections.append(contentsOf: report.sections.map {
            renderSectionHTML($0, figureMap: figureMap, root: nil, webAssets: true)
        })

        if report.includesFigures {
            var figuresHTML = "<section id=\"figures\" class=\"report-section\"><h2>研究图表</h2><div class=\"figure-grid\">"
            for (index, figure) in figures.enumerated() {
                figuresHTML += "<figure><img src=\"assets/\(escapeHTML(figure.assetName))\" alt=\"研究图表 \(index + 1)\"><figcaption>图 \(index + 1)</figcaption></figure>"
            }
            figuresHTML += "</div></section>"
            sections.append(figuresHTML)
        }
        let navigation = webNavigation(report.outline)
        return htmlDocument(title: content.title, body: sections.joined(separator: "\n"), navigation: navigation)
    }

    private static func reportCover(title: String, date: String) -> String {
        """
        <header class="report-cover">
          <div class="cover-mark">AETHERIS · RESEARCH</div>
          <p class="kicker">研究交付报告</p>
          <h1>\(escapeHTML(title))</h1>
          <div class="cover-rule" aria-hidden="true"></div>
          <dl class="cover-meta"><div><dt>生成日期</dt><dd><time datetime="\(date)">\(date)</time></dd></div></dl>
          <p class="cover-note">内容依据已提供的研究材料整理；证据状态、引文与数值以正文及来源记录为准。</p>
        </header>
        """
    }

    private static func reportTableOfContents(_ outline: [ReportOutlineEntry]) -> String {
        guard !outline.isEmpty else { return "" }
        let entries = outline.map { entry in
            let number = entry.number.isEmpty ? "" : "<span class=\"toc-number\">\(escapeHTML(entry.number))</span>"
            return "<a class=\"toc-entry toc-level-\(entry.level)\" href=\"#\(entry.id)\">\(number)<span>\(escapeHTML(entry.title))</span></a>"
        }.joined(separator: "\n")
        return "<nav id=\"toc\" class=\"report-toc\" aria-label=\"目录\"><h2>目录</h2><div class=\"toc-list\">\(entries)</div></nav>"
    }

    private static func webNavigation(_ outline: [ReportOutlineEntry]) -> String {
        let roots = outline.filter { $0.level == 2 }
        guard !roots.isEmpty else { return "" }
        return "<nav class=\"web-nav\" aria-label=\"报告章节\">" + roots.map {
            "<a href=\"#\($0.id)\">\(escapeHTML($0.title))</a>"
        }.joined() + "</nav>"
    }

    private static func renderSectionHTML(
        _ section: ReportSection,
        figureMap: [String: ExportedFigure],
        root: URL?,
        webAssets: Bool = false
    ) -> String {
        let number = section.chapterNumber.map { "<span class=\"heading-number\">\($0)</span>" } ?? ""
        let chapterClass = section.id == "abstract" ? "abstract-section" : "chapter"
        let body = renderMarkdownHTML(
            section.markdown,
            figureMap: figureMap,
            root: root,
            webAssets: webAssets,
            section: section
        )
        return "<section id=\"\(section.id)\" class=\"report-section \(chapterClass)\"><h2>\(number)\(escapeHTML(section.title))</h2>\(body)</section>"
    }

    private static func htmlDocument(title: String, body: String, navigation: String = "") -> String {
        """
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(escapeHTML(title))</title>
        <style>
        :root{color-scheme:light;--ink:#172033;--muted:#64748b;--line:#d8e0e8;--accent:#0f766e;--soft:#f3f7f6;--paper:#fff;--bg:#edf1f4}
        *{box-sizing:border-box}html{scroll-behavior:smooth;scroll-padding-top:72px}body{margin:0;background:var(--bg);color:var(--ink);font-family:-apple-system,BlinkMacSystemFont,"PingFang SC","Hiragino Sans GB","Microsoft YaHei",sans-serif;line-height:1.8;font-size:16px;font-feature-settings:"kern" 1}
        main{max-width:980px;margin:0 auto;padding:40px 48px 80px;background:var(--paper);min-height:100vh;box-shadow:0 0 40px rgba(15,23,42,.07)}
        a{color:var(--accent)}p{margin:.7em 0;orphans:3;widows:3}h1,h2,h3,h4,h5,h6{line-height:1.4;color:#12213a;break-after:avoid;page-break-after:avoid}h2{font-size:25px;margin:2.2em 0 .8em;padding-bottom:.35em;border-bottom:2px solid var(--accent)}h3{font-size:20px;margin:1.8em 0 .6em}h4{font-size:17px;margin:1.5em 0 .5em}h5,h6{font-size:16px}.heading-number{display:inline-block;min-width:2.6em;color:var(--accent);font-variant-numeric:tabular-nums}
        .kicker{letter-spacing:.16em;color:var(--accent);font-size:12px;font-weight:700;text-transform:uppercase;margin:0 0 16px}.report-cover{min-height:640px;padding:72px 36px 48px;display:flex;flex-direction:column;justify-content:center;position:relative;border-bottom:1px solid var(--line)}.cover-mark{position:absolute;top:24px;left:36px;color:var(--muted);font-size:11px;letter-spacing:.16em}.report-cover h1{font-size:clamp(32px,5vw,46px);line-height:1.3;margin:0;max-width:760px;letter-spacing:-.02em}.cover-rule{width:72px;height:4px;background:var(--accent);margin:32px 0}.cover-meta{margin:0 0 28px}.cover-meta>div{display:flex;gap:16px}.cover-meta dt{color:var(--muted);min-width:5em}.cover-meta dd{margin:0;font-variant-numeric:tabular-nums}.cover-note{max-width:620px;color:var(--muted);font-size:13px;line-height:1.8}
        .report-toc{padding:40px 12px 28px;border-bottom:1px solid var(--line)}.report-toc h2{margin-top:0}.toc-list{display:flex;flex-direction:column;gap:2px}.toc-entry{display:flex;gap:10px;padding:5px 0;color:var(--ink);text-decoration:none;line-height:1.5}.toc-entry:hover{color:var(--accent)}.toc-number{min-width:3.2em;color:var(--accent);font-variant-numeric:tabular-nums}.toc-level-2{font-weight:700;margin-top:8px}.toc-level-3{padding-left:1.4em;font-size:14px}.toc-level-4{padding-left:2.8em;font-size:14px;color:#475569}.toc-level-5,.toc-level-6{padding-left:4.2em;font-size:13px;color:var(--muted)}
        .web-nav{position:sticky;top:0;z-index:3;display:flex;gap:20px;flex-wrap:wrap;padding:12px 0;margin-bottom:24px;background:rgba(255,255,255,.97);border-bottom:1px solid var(--line)}.web-nav a{text-decoration:none;font-weight:600;font-size:14px}.web-hero{padding:36px 0 12px}.web-hero h1{font-size:clamp(30px,5vw,44px);line-height:1.3}.downloads{display:flex;gap:12px;flex-wrap:wrap;margin:24px 0 36px}.button{display:inline-block;padding:9px 16px;border-radius:8px;background:var(--accent);color:#fff;text-decoration:none;font-weight:600;font-size:14px}.button.disabled{background:#94a3b8;cursor:default}
        strong{font-weight:700}blockquote{margin:20px 0;padding:12px 20px;border-left:4px solid var(--accent);background:var(--soft);color:#334155}blockquote p{margin:4px 0}code{font-family:"SFMono-Regular",Consolas,"Liberation Mono",monospace;background:#edf2f5;padding:2px 5px;border-radius:4px;font-size:.9em;overflow-wrap:anywhere}pre{background:#101c2e;color:#e2e8f0;padding:18px 20px;border-radius:10px;line-height:1.6;white-space:pre-wrap;overflow-wrap:anywhere;word-break:break-word;break-inside:auto}pre code{background:none;color:inherit;padding:0;font-size:13px;white-space:pre-wrap;overflow-wrap:anywhere}.url{color:#475569;font-size:.9em;overflow-wrap:anywhere;word-break:break-all}
        .table-wrap{max-width:100%;overflow-x:auto;margin:18px 0;border:1px solid var(--line);border-radius:8px}table{border-collapse:collapse;width:100%;font-size:13px;line-height:1.6;background:#fff;table-layout:auto}th,td{border-bottom:1px solid var(--line);padding:9px 11px;text-align:left;vertical-align:top;overflow-wrap:anywhere;word-break:break-word}th{background:var(--soft);font-weight:700}thead{display:table-header-group}tr{break-inside:avoid;page-break-inside:avoid}tr:last-child td{border-bottom:0}
        img{max-width:100%;max-height:620px;object-fit:contain;height:auto;display:block;margin:0 auto}figure{margin:0 0 24px;padding:16px;background:#f8fafc;border:1px solid var(--line);border-radius:10px;break-inside:avoid}.figure-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(280px,1fr));gap:20px}figcaption{color:var(--muted);font-size:13px;margin-top:10px;text-align:center;overflow-wrap:anywhere}.notice{color:var(--muted);background:var(--soft);padding:12px 16px;border-radius:8px}hr{border:0;border-top:1px solid var(--line);margin:32px 0}ul,ol{padding-left:1.6em}li{margin:6px 0}p,li,dd{overflow-wrap:anywhere}
        @media(max-width:640px){main{padding:22px 18px 52px}.report-cover{min-height:520px;padding:64px 8px 32px}.cover-mark{left:8px}h2{font-size:22px}h3{font-size:18px}.figure-grid{grid-template-columns:1fr}.toc-level-4{padding-left:1.8em}.toc-level-5,.toc-level-6{padding-left:2.4em}}
        @page{size:A4;margin:18mm 16mm 18mm}
        @media print{html{scroll-padding-top:0}body{background:#fff;color:#000;font-size:10.5pt;line-height:1.65}main{max-width:none;margin:0;padding:0;box-shadow:none}.web-nav,.downloads{display:none}.report-cover{min-height:245mm;height:245mm;padding:30mm 12mm 20mm;break-after:page;page-break-after:always;border-bottom:0}.cover-mark{top:8mm;left:12mm}.report-cover h1{font-size:28pt}.report-toc{padding:0;border-bottom:0;break-after:page;page-break-after:always}.report-toc h2{margin-top:0}.toc-entry{padding:2px 0}.chapter{break-before:page;page-break-before:always}.report-section h2:first-child{margin-top:0}h2{font-size:17pt}h3{font-size:13.5pt}h4{font-size:11.5pt}a{color:inherit;text-decoration:none}.table-wrap{overflow:visible;border-radius:0}table{font-size:8.5pt}th,td{padding:5px 6px}pre{background:#f5f7f9;color:#172033;border:1px solid #cbd5e1;padding:10px;border-radius:0;font-size:8.5pt}code{background:transparent}pre code{color:inherit}figure{padding:8px;break-inside:avoid}img{max-height:150mm}.figure-grid{display:block}.figure-grid figure{margin-bottom:12mm}.notice{border:1px solid #cbd5e1;background:#fff}.heading-number{min-width:2.2em}.toc-entry{color:#000}}
        </style>
        </head>
        <body><main>\(navigation)\(body)</main></body>
        </html>
        """
    }

    private static func renderMarkdownHTML(
        _ markdown: String,
        figureMap: [String: ExportedFigure],
        root: URL?,
        webAssets: Bool = false,
        section: ReportSection? = nil
    ) -> String {
        var output: [String] = []
        var headingIndex = 0
        for block in parseBlocks(markdown) {
            switch block {
            case .heading(let level, let text):
                let mappedLevel: Int
                if let levels = section?.headingLevels, levels.indices.contains(headingIndex) {
                    mappedLevel = levels[headingIndex]
                } else {
                    mappedLevel = level
                }
                let isDocumentTitle = headingIndex == section?.documentTitleIndex
                let tag = min(mappedLevel + 2, 6)
                let titleClass = isDocumentTitle ? " class=\"source-document-title\"" : ""
                let anchor = section.map { " id=\"\($0.id)-heading-\(headingIndex)\"" } ?? ""
                let number = section?.headingNumber(at: headingIndex) ?? ""
                let numberHTML = number.isEmpty ? "" : "<span class=\"heading-number\">\(escapeHTML(number))</span>"
                output.append("<h\(tag)\(titleClass)\(anchor)>\(numberHTML)\(renderInlineHTML(text, figureMap: figureMap, root: root, webAssets: webAssets))</h\(tag)>")
                headingIndex += 1
            case .paragraph(let text):
                output.append("<p>\(renderInlineHTML(text, figureMap: figureMap, root: root, webAssets: webAssets))</p>")
            case .unorderedList(let items):
                output.append("<ul>" + items.map { "<li>\(renderInlineHTML($0, figureMap: figureMap, root: root, webAssets: webAssets))</li>" }.joined() + "</ul>")
            case .orderedList(let items):
                output.append("<ol>" + items.map { "<li>\(renderInlineHTML($0, figureMap: figureMap, root: root, webAssets: webAssets))</li>" }.joined() + "</ol>")
            case .quote(let lines):
                output.append("<blockquote>" + lines.map { "<p>\(renderInlineHTML($0, figureMap: figureMap, root: root, webAssets: webAssets))</p>" }.joined() + "</blockquote>")
            case .code(let code):
                output.append("<pre><code>\(escapeHTML(code))</code></pre>")
            case .table(let headers, let rows):
                let columnCount = max(headers.count, rows.map(\.count).max() ?? 0)
                let paddedHeaders = headers + Array(repeating: "", count: max(0, columnCount - headers.count))
                let head = paddedHeaders.map { "<th>\(renderInlineHTML($0, figureMap: figureMap, root: root, webAssets: webAssets))</th>" }.joined()
                let body = rows.map { row in
                    "<tr>" + (0..<columnCount).map { index in
                        let value = index < row.count ? row[index] : ""
                        return "<td>\(renderInlineHTML(value, figureMap: figureMap, root: root, webAssets: webAssets))</td>"
                    }.joined() + "</tr>"
                }.joined()
                output.append("<div class=\"table-wrap\"><table><thead><tr>\(head)</tr></thead><tbody>\(body)</tbody></table></div>")
            case .rule:
                output.append("<hr>")
            }
        }
        return output.joined(separator: "\n")
    }

    private static func renderInlineHTML(
        _ text: String,
        figureMap: [String: ExportedFigure],
        root: URL?,
        webAssets: Bool
    ) -> String {
        let ns = text as NSString
        let pattern = #"!\[([^\]]*)\]\(([^)\s]+)(?:\s+[\"'][^\"']*[\"'])?\)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return renderTextHTML(text)
        }
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return renderTextHTML(text) }

        var result = ""
        var location = 0
        for match in matches {
            result += renderTextHTML(ns.substring(with: NSRange(location: location, length: match.range.location - location)))
            let alt = match.numberOfRanges > 1 ? ns.substring(with: match.range(at: 1)) : "图表"
            let path = match.numberOfRanges > 2 ? ns.substring(with: match.range(at: 2)) : ""
            if let figure = figure(for: path, figures: figureMap) {
                if webAssets {
                    result += "<img src=\"assets/\(escapeHTML(figure.assetName))\" alt=\"\(escapeHTML(alt))\">"
                } else if let root, let uri = dataURI(for: figure, root: root) {
                    result += "<img src=\"\(uri)\" alt=\"\(escapeHTML(alt))\">"
                } else {
                    result += escapeHTML(alt)
                }
            } else {
                result += escapeHTML(alt)
            }
            location = match.range.location + match.range.length
        }
        result += renderTextHTML(ns.substring(from: location))
        return result
    }

    private static func renderTextHTML(_ text: String) -> String {
        var value = escapeHTML(text)
        // Links are intentionally rendered as text, never as http(s) resource hrefs.
        if let linkRegex = try? NSRegularExpression(pattern: #"\[([^\]]+)\]\(([^)]+)\)"#) {
            let ns = value as NSString
            value = linkRegex.stringByReplacingMatches(
                in: value,
                range: NSRange(location: 0, length: ns.length),
                withTemplate: "$1 <span class=\"url\">$2</span>"
            )
        }
        value = regexReplace(#"`([^`]+)`"#, in: value, template: "<code>$1</code>")
        value = regexReplace(#"\*\*([^*]+)\*\*"#, in: value, template: "<strong>$1</strong>")
        return value.replacingOccurrences(of: "\n", with: "\n")
    }

    private static func regexReplace(_ pattern: String, in text: String, template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }

    private static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    // MARK: - LaTeX

    private static func renderTeX(
        _ content: MissionExportContent,
        figures: [ExportedFigure],
        figureMap: [String: ExportedFigure]
    ) -> String {
        let report = prepareReport(content)
        let date = reportGenerationDate()
        let titleLength = content.title.count
        let titleFontSize = titleLength > 34 ? 20 : (titleLength > 24 ? 22 : (titleLength > 18 ? 24 : 27))
        let titleLeading = Int((Double(titleFontSize) * 1.35).rounded())
        var lines: [String] = []
        lines.append(#"""
        \documentclass[11pt,a4paper]{article}
        \usepackage{xeCJK}
        \setCJKmainfont{PingFang SC}
        \setCJKsansfont{PingFang SC}
        \setCJKmonofont{PingFang SC}
        \setmainfont{Times New Roman}
        \setmonofont{Menlo}
        \usepackage[a4paper,top=2.5cm,bottom=2.5cm,left=2.4cm,right=2.2cm,headheight=14pt,headsep=0.8cm,footskip=1.1cm]{geometry}
        \usepackage{graphicx}
        \usepackage{longtable}
        \usepackage{array}
        \usepackage{calc}
        \usepackage{xcolor}
        \usepackage{listings}
        \usepackage{fancyhdr}
        \usepackage{titlesec}
        \usepackage{needspace}
        \usepackage{hyperref}
        \usepackage{xurl}
        \definecolor{ReportInk}{HTML}{172033}
        \definecolor{ReportMuted}{HTML}{64748B}
        \definecolor{ReportAccent}{HTML}{0F766E}
        \definecolor{ReportRule}{HTML}{D8E0E8}
        \hypersetup{hidelinks,pdftitle={PLACEHOLDER_TITLE},pdfsubject={Research report}}
        \setlength{\parindent}{2em}
        \setlength{\parskip}{0.45em plus 0.15em minus 0.08em}
        \setlength{\emergencystretch}{3em}
        \exhyphenpenalty=50
        \hyphenpenalty=100
        \clubpenalty=10000
        \widowpenalty=10000
        \displaywidowpenalty=10000
        \linespread{1.35}
        \setlength{\arrayrulewidth}{0.4pt}
        \renewcommand{\arraystretch}{1.35}
        \renewcommand{\contentsname}{目录}
        \setcounter{tocdepth}{3}
        \setcounter{secnumdepth}{-2}
        \titleformat{\section}{\Needspace{6\baselineskip}\Large\bfseries\color{ReportInk}}{\thesection}{0pt}{}
        \titleformat{\subsection}{\Needspace{5\baselineskip}\large\bfseries\color{ReportInk}}{\thesubsection}{0pt}{}
        \titleformat{\subsubsection}{\Needspace{4\baselineskip}\normalsize\bfseries\color{ReportInk}}{\thesubsubsection}{0pt}{}
        \titleformat{\paragraph}[block]{\Needspace{3\baselineskip}\normalsize\bfseries\color{ReportInk}}{\theparagraph}{0pt}{}
        \titleformat{\subparagraph}[block]{\Needspace{3\baselineskip}\normalsize\bfseries\color{ReportMuted}}{\thesubparagraph}{0pt}{}
        \titlespacing*{\section}{0pt}{0.8em}{0.7em}
        \titlespacing*{\subsection}{0pt}{1.35em}{0.5em}
        \titlespacing*{\subsubsection}{0pt}{1.1em}{0.4em}
        \titlespacing*{\paragraph}{0pt}{0.9em}{0.35em}
        \pagestyle{fancy}
        \fancyhf{}
        \fancyhead[L]{\small\color{ReportMuted}AETHERIS · 研究报告}
        \fancyhead[R]{\small\color{ReportMuted}研究交付}
        \fancyfoot[C]{\small\color{ReportMuted}\thepage}
        \renewcommand{\headrulewidth}{0.4pt}
        \renewcommand{\footrulewidth}{0pt}
        \fancypagestyle{plain}{\fancyhf{}\fancyfoot[C]{\small\color{ReportMuted}\thepage}\renewcommand{\headrulewidth}{0pt}}
        \lstset{basicstyle=\ttfamily\small,breaklines=true,breakatwhitespace=false,breakindent=0pt,frame=single,framerule=0.4pt,rulecolor=\color{ReportRule},backgroundcolor=\color{gray!4},columns=fullflexible,keepspaces=true,showstringspaces=false,extendedchars=true}
        \newlength{\reporttablewidth}
        \begin{document}
        \begin{titlepage}
        \thispagestyle{empty}
        \vspace*{2.0cm}
        {\color{ReportAccent}\rule{2.4cm}{3pt}\par}
        \vspace{1.5cm}
        {\color{ReportAccent}\small\bfseries AETHERIS · RESEARCH REPORT\par}
        \vspace{0.8cm}
        {\noindent\fontsize{PLACEHOLDER_TITLE_SIZE}{PLACEHOLDER_TITLE_LEADING}\selectfont\bfseries\color{ReportInk}PLACEHOLDER_TITLE\par}
        \vfill
        {\color{ReportMuted}\large 研究交付报告\par}
        \vspace{0.5cm}
        {\color{ReportMuted}生成日期：PLACEHOLDER_DATE\par}
        \vspace{1.2cm}
        {\color{ReportMuted}\small 内容依据已提供的研究材料整理；证据状态、引文与数值以正文及来源记录为准。\par}
        \end{titlepage}
        \pagenumbering{Roman}
        \tableofcontents
        \clearpage
        \pagenumbering{arabic}
        """#)
        let escapedTitle = escapeTeX(content.title)
        lines[0] = lines[0]
            .replacingOccurrences(of: "PLACEHOLDER_TITLE_SIZE", with: String(titleFontSize))
            .replacingOccurrences(of: "PLACEHOLDER_TITLE_LEADING", with: String(titleLeading))
            .replacingOccurrences(of: "PLACEHOLDER_TITLE", with: escapedTitle)
            .replacingOccurrences(of: "PLACEHOLDER_DATE", with: date)

        for (index, section) in report.sections.enumerated() {
            if index > 0 { lines.append("\\clearpage") }
            let numberPrefix = section.chapterNumber.map { $0 + " " } ?? ""
            let title = numberPrefix + section.title
            let tocNumber = section.chapterNumber ?? ""
            lines.append("\\phantomsection")
            if tocNumber.isEmpty {
                lines.append("\\addcontentsline{toc}{section}{\(escapeTeX(section.title))}")
            } else {
                lines.append("\\addcontentsline{toc}{section}{\\numberline{\(tocNumber)}\(escapeTeX(section.title))}")
            }
            lines.append("\\section*{\(escapeTeX(title))}")
            lines.append(renderMarkdownTeX(section.markdown, figureMap: figureMap, section: section))
        }

        let includable = figures.filter(\.texIncludable)
        if report.includesFigures {
            if !report.sections.isEmpty { lines.append("\\clearpage") }
            let chapter = report.outline.last(where: { $0.id == "figures" })?.number ?? ""
            lines.append("\\addcontentsline{toc}{section}{\\numberline{\(chapter)}图表}")
            lines.append("\\section*{\(chapter) 图表}")
            if includable.isEmpty {
                lines.append("所列图片无法嵌入当前 PDF；请参见同目录 HTML 或 Markdown 报告中的图片与说明。")
            }
            for (index, figure) in includable.enumerated() {
                lines.append("\\begin{figure}[htbp]")
                lines.append("\\centering")
                lines.append("\\includegraphics[width=0.82\\textwidth,height=0.62\\textheight,keepaspectratio]{assets/\(figure.assetName)}")
                lines.append("\\caption{图 \(index + 1)}")
                lines.append("\\end{figure}")
            }
        }
        lines.append("\\end{document}")
        return lines.joined(separator: "\n\n") + "\n"
    }

    private static func renderMarkdownTeX(
        _ markdown: String,
        figureMap: [String: ExportedFigure],
        section: ReportSection? = nil
    ) -> String {
        var output: [String] = []
        var headingIndex = 0
        for block in parseBlocks(markdown) {
            switch block {
            case .heading(let level, let text):
                let mappedLevel: Int
                if let levels = section?.headingLevels, levels.indices.contains(headingIndex) {
                    mappedLevel = levels[headingIndex]
                } else {
                    mappedLevel = level
                }
                let isDocumentTitle = headingIndex == section?.documentTitleIndex
                let command: String
                let tocLevel: String?
                if isDocumentTitle {
                    command = "subsection"
                    tocLevel = nil
                } else {
                switch mappedLevel {
                case 1: command = "subsection"; tocLevel = "subsection"
                case 2: command = "subsubsection"; tocLevel = "subsubsection"
                case 3: command = "paragraph"; tocLevel = nil
                case 4: command = "subparagraph"; tocLevel = nil
                default: command = "subparagraph"; tocLevel = nil
                }
                }
                let number = section?.headingNumber(at: headingIndex) ?? ""
                let title = (number.isEmpty ? "" : number + " ") + renderInlineTeX(text, figureMap: figureMap)
                if let tocLevel, !number.isEmpty {
                    output.append("\\addcontentsline{toc}{\(tocLevel)}{\\numberline{\(number)}\(renderInlineTeX(text, figureMap: figureMap))}")
                }
                output.append("\\\(command)*{\(title)}")
                headingIndex += 1
            case .paragraph(let text):
                output.append(renderInlineTeX(text, figureMap: figureMap))
            case .unorderedList(let items):
                output.append("\\begin{itemize}")
                output.append(contentsOf: items.map { "\\item \(renderInlineTeX($0, figureMap: figureMap))" })
                output.append("\\end{itemize}")
            case .orderedList(let items):
                output.append("\\begin{enumerate}")
                output.append(contentsOf: items.map { "\\item \(renderInlineTeX($0, figureMap: figureMap))" })
                output.append("\\end{enumerate}")
            case .quote(let quoteLines):
                output.append("\\begin{quote}")
                output.append(contentsOf: quoteLines.map { renderInlineTeX($0, figureMap: figureMap) })
                output.append("\\end{quote}")
            case .code(let code):
                output.append("\\begin{lstlisting}")
                output.append(code)
                output.append("\\end{lstlisting}")
            case .table(let headers, let rows):
                let count = max(headers.count, rows.map(\.count).max() ?? 0, 1)
                let paddedHeaders = headers + Array(repeating: "", count: max(0, count - headers.count))
                let weights = teXColumnWeights(headers: paddedHeaders, rows: rows, count: count)
                var allocatedWeight = 0
                let minimumWeight = min(100, 10_000 / max(count, 1))
                let columns = weights.enumerated().map { index, weight in
                    let numerator = index == weights.count - 1
                        ? max(minimumWeight, 10_000 - allocatedWeight)
                        : max(minimumWeight, Int((weight * 10_000).rounded()))
                    allocatedWeight += numerator
                    return ">{\\raggedright\\arraybackslash}p{\\dimexpr\\reporttablewidth*\(numerator)/10000\\relax}"
                }.joined(separator: "|")
                let tableFont = count >= 5 ? "\\footnotesize" : "\\small"
                let columnSpacing = count >= 5 ? 3 : 4
                let tableStretch = count >= 5 ? 1.18 : 1.3
                output.append("\\begingroup\(tableFont)\\renewcommand{\\arraystretch}{\(tableStretch)}\\setlength{\\tabcolsep}{\(columnSpacing)pt}")
                output.append("\\setlength{\\reporttablewidth}{\\dimexpr\\textwidth-2\\tabcolsep*\(count)-\\arrayrulewidth*\(count + 1)\\relax}")
                output.append("\\begin{longtable}{|\(columns)|}")
                output.append("\\hline")
                let headerRow = paddedHeaders.map { renderInlineTeX($0, figureMap: figureMap) }.joined(separator: " & ")
                output.append(headerRow + " \\\\ \\hline")
                output.append("\\endfirsthead")
                output.append("\\multicolumn{\(count)}{l}{\\small 续表}\\\\")
                output.append(headerRow + " \\\\ \\hline")
                output.append("\\endhead")
                output.append("\\hline")
                output.append("\\endfoot")
                for row in rows {
                    let cells = (0..<count).map { index -> String in
                        index < row.count ? renderInlineTeX(row[index], figureMap: figureMap) : ""
                    }
                    output.append(cells.joined(separator: " & ") + " \\\\ \\hline")
                }
                output.append("\\end{longtable}")
                output.append("\\endgroup")
            case .rule:
                output.append("\\par\\noindent\\rule{\\textwidth}{0.4pt}")
            }
        }
        return output.joined(separator: "\n\n")
    }

    private static func teXColumnWeights(headers: [String], rows: [[String]], count: Int) -> [Double] {
        var lengths = Array(repeating: 10.0, count: count)
        var minimums = Array(repeating: 0.0, count: count)
        // A4 text width is about 465pt. Reserve enough room for short status
        // words so they cannot spill into the neighbouring cell before
        // proportional allocation; wide tables use \footnotesize.
        let characterWidth = count >= 5 ? 4.0 : 4.6
        let columnSeparation = count >= 5 ? 6.0 : 8.0
        let availableWidth = max(180.0, 465.0 - columnSeparation * Double(count))
        for index in 0..<count {
            let headerLength = index < headers.count ? headers[index].count : 0
            let rowLength = rows.map { $0.count > index ? $0[index].count : 0 }.max() ?? 0
            lengths[index] = Double(min(72, max(8, max(headerLength, min(rowLength, 72)))))

            let values = ([headers[index]] + rows.compactMap { $0.count > index ? $0[index] : nil })
            let longestToken = values
                .flatMap { $0.components(separatedBy: CharacterSet(charactersIn: " \t\r\n/\\:_-.，,；;（）()[]{}")) }
                .map(\.count)
                .max() ?? 1
            let neededPoints = Double(min(24, max(2, longestToken))) * characterWidth + 10
            minimums[index] = min(0.24, neededPoints / availableWidth)
        }

        // Very wide tables cannot honour every minimum on one page. Keep the
        // proportions finite; long CJK prose still wraps character by character.
        let minimumTotal = minimums.reduce(0, +)
        if minimumTotal > 0.82 {
            let scale = 0.82 / minimumTotal
            minimums = minimums.map { $0 * scale }
        }
        let reserved = minimums.reduce(0, +)
        let remaining = max(0.08, 1 - reserved)
        let total = lengths.reduce(0, +)
        guard total > 0 else { return Array(repeating: 1.0 / Double(count), count: count) }
        return (0..<count).map { index in
            minimums[index] + remaining * lengths[index] / total
        }
    }

    private static func renderInlineTeX(_ text: String, figureMap: [String: ExportedFigure]) -> String {
        let ns = text as NSString
        let pattern = #"!\[([^\]]*)\]\(([^)\s]+)(?:\s+[\"'][^\"']*[\"'])?\)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return escapeTeX(typographicTeXQuotes(stripMarkdownLinks(text)), allowLineBreaks: true)
        }
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else {
            return escapeTeX(typographicTeXQuotes(stripMarkdownLinks(text)), allowLineBreaks: true)
        }

        var output = ""
        var location = 0
        for match in matches {
            let before = ns.substring(with: NSRange(location: location, length: match.range.location - location))
            output += escapeTeX(typographicTeXQuotes(stripMarkdownLinks(before)), allowLineBreaks: true)
            let path = match.numberOfRanges > 2 ? ns.substring(with: match.range(at: 2)) : ""
            if let figure = figure(for: path, figures: figureMap), figure.texIncludable {
                output.append("\\par\\includegraphics[width=0.7\\textwidth,height=0.45\\textheight,keepaspectratio]{assets/\(figure.assetName)}\\par")
            } else if match.numberOfRanges > 1 {
                output += escapeTeX(ns.substring(with: match.range(at: 1)))
            }
            location = match.range.location + match.range.length
        }
        output += escapeTeX(typographicTeXQuotes(stripMarkdownLinks(ns.substring(from: location))), allowLineBreaks: true)
        return output
    }

    private static func typographicTeXQuotes(_ text: String) -> String {
        var output = ""
        var opening = true
        for character in text {
            if character == "\"" {
                output.append(opening ? "“" : "”")
                opening.toggle()
            } else {
                output.append(character)
            }
        }
        return output
    }

    private static func stripMarkdownLinks(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"\[([^\]]+)\]\(([^)]+)\)"#) else {
            return text.replacingOccurrences(of: "**", with: "")
        }
        let range = NSRange(location: 0, length: (text as NSString).length)
        let value = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "$1（$2）")
        return value
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
    }

    private static func escapeTeX(_ text: String, allowLineBreaks: Bool = false) -> String {
        var output = ""
        var asciiIdentifierLength = 0
        let breakAfter: Set<Character> = ["/", ":", ";", "=", ",", ".", "-", "_", "?", "&", "#"]
        for character in text {
            switch character {
            case "\\": output += "\\textbackslash{}"
            case "&": output += "\\&"
            case "%": output += "\\%"
            case "$": output += "\\$"
            case "#": output += "\\#"
            case "_": output += "\\_"
            case "{": output += "\\{"
            case "}": output += "\\}"
            case "~": output += "\\textasciitilde{}"
            case "^": output += "\\textasciicircum{}"
            case "<": output += "\\textless{}"
            case ">": output += "\\textgreater{}"
            default: output.append(character)
            }
            guard allowLineBreaks else { continue }
            if character.isASCII && character.isLetter || character.isASCII && character.isNumber {
                asciiIdentifierLength += 1
            } else if character.isWhitespace || breakAfter.contains(character) {
                asciiIdentifierLength = 0
            }
            if breakAfter.contains(character) {
                output += "\\allowbreak{}"
            } else if asciiIdentifierLength >= 18 {
                output += "\\allowbreak{}"
                asciiIdentifierLength = 0
            }
        }
        return output
    }

    private enum PDFCompilation {
        case success(String)
        case failure(String)
    }

    private static func compilePDF(reportDirectory: URL) -> PDFCompilation {
        let pdfURL = reportDirectory.appendingPathComponent("report.pdf")
        try? fileManager.removeItem(at: pdfURL)

        let executable: URL
        let fixed = URL(fileURLWithPath: "/Library/TeX/texbin/xelatex")
        if fileManager.isExecutableFile(atPath: fixed.path) {
            executable = fixed
        } else {
            executable = URL(fileURLWithPath: "/usr/bin/env")
        }
        let prefix = fileManager.isExecutableFile(atPath: fixed.path) ? [] : ["xelatex"]
        let arguments = prefix + ["-interaction=nonstopmode", "-halt-on-error", "report.tex"]

        var first: ProcessResult
        do {
            first = try runProcess(executable: executable, arguments: arguments, currentDirectory: reportDirectory)
        } catch {
            return .failure("无法启动 xelatex（\(error.localizedDescription)）；可检查 /Library/TeX/texbin 或 PATH")
        }
        // 第二遍用于稳定目录、引用与交叉引用；第一遍失败时也保留第二次日志。
        let second = try? runProcess(executable: executable, arguments: arguments, currentDirectory: reportDirectory)

        let secondStatus = second?.exitCode ?? -1
        if first.exitCode == 0, secondStatus == 0,
           let handle = try? FileHandle(forReadingFrom: pdfURL) {
            let header = try? handle.read(upToCount: 4)
            try? handle.close()
            if header == Data("%PDF".utf8) {
                return .success("XeLaTeX 已编译两遍并生成 PDF")
            }
        }

        try? fileManager.removeItem(at: pdfURL)
        let logURL = reportDirectory.appendingPathComponent("report.log")
        let log = try? String(contentsOf: logURL, encoding: .utf8)
        let diagnostics = tail(
            [second?.stderr ?? "", second?.stdout ?? "", first.stderr, first.stdout, log ?? ""]
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .joined(separator: "\n"),
            limit: 1_400
        )
        if diagnostics.isEmpty {
            return .failure("xelatex 退出码 \(first.exitCode)/\(secondStatus)，未生成有效 report.pdf")
        }
        return .failure("xelatex 退出码 \(first.exitCode)/\(secondStatus)；\(diagnostics)")
    }

    // MARK: - PPTX (fixed script, JSON-only model data)

    private struct DeckJSON: Encodable {
        let title: String
        let abstract: String
        let markdownBody: String
        let evidenceMarkdown: String
        let referencesMarkdown: String
        let keyMetrics: [MetricJSON]
        let figures: [FigureJSON]
    }

    private struct MetricJSON: Encodable {
        let name: String
        let value: String
    }

    private struct FigureJSON: Encodable {
        let path: String
        let caption: String
    }

    private static func exportSlides(_ content: MissionExportContent, figures: [ExportedFigure], root: URL) throws {
        let codeURL = root.appendingPathComponent("code/export_slides.py")
        let deckURL = root.appendingPathComponent("slides/deck.json")
        let pptxURL = root.appendingPathComponent("slides/research-deck.pptx")

        do {
            try fixedSlidesScript.write(to: codeURL, atomically: true, encoding: .utf8)
            let deck = DeckJSON(
                title: content.title,
                abstract: content.abstract,
                markdownBody: content.markdownBody,
                evidenceMarkdown: content.evidenceMarkdown,
                referencesMarkdown: content.referencesMarkdown,
                keyMetrics: content.keyMetrics.map { MetricJSON(name: $0.0, value: $0.1) },
                figures: figures.map { FigureJSON(path: "assets/\($0.assetName)", caption: "研究图表") }
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let data = try encoder.encode(deck)
            try data.write(to: deckURL, options: .atomic)
            try? fileManager.removeItem(at: pptxURL)
        } catch {
            throw MissionExportError.failed("PPTX 准备失败：\(error.localizedDescription)")
        }

        var candidates: [URL] = []
        let homebrew = URL(fileURLWithPath: "/opt/homebrew/bin/python3")
        let system = URL(fileURLWithPath: "/usr/bin/python3")
        if fileManager.isExecutableFile(atPath: homebrew.path) { candidates.append(homebrew) }
        if fileManager.isExecutableFile(atPath: system.path) { candidates.append(system) }
        if candidates.isEmpty { candidates.append(URL(fileURLWithPath: "/usr/bin/env")) }

        var errors: [String] = []
        for executable in candidates {
            let arguments = executable.path == "/usr/bin/env"
                ? ["python3", codeURL.path, deckURL.path, pptxURL.path]
                : [codeURL.path, deckURL.path, pptxURL.path]
            do {
                let process = try runProcess(executable: executable, arguments: arguments, currentDirectory: root)
                if process.exitCode == 0 && fileManager.fileExists(atPath: pptxURL.path) {
                    return
                }
                let message = tail(process.stderr.isEmpty ? process.stdout : process.stderr, limit: 1_600)
                errors.append("\(executable.path): exit \(process.exitCode)\n\(message)")
            } catch {
                errors.append("\(executable.path): \(error.localizedDescription)")
            }
        }
        throw MissionExportError.failed("PPTX 生成失败：\(tail(errors.joined(separator: "\n"), limit: 2_400))")
    }

    private static let fixedSlidesScript = ##"""
#!/usr/bin/env python3
"""Generate a research deck from the JSON path supplied as argv[1]."""
import json
import re
import sys
from pathlib import Path

from pptx import Presentation
from pptx.util import Inches, Pt
from pptx.dml.color import RGBColor
from pptx.enum.text import PP_ALIGN
from PIL import Image

FONT = "PingFang SC"
INK = RGBColor(23, 32, 51)
MUTED = RGBColor(100, 116, 139)
ACCENT = RGBColor(15, 118, 110)
SOFT = RGBColor(244, 248, 247)


def clean_markdown(text):
    text = re.sub(r"!\[([^\]]*)\]\([^)]*\)", r"\1", text or "")
    text = re.sub(r"\[([^\]]+)\]\(([^)]+)\)", r"\1（\2）", text)
    text = text.replace("**", "").replace("`", "")
    text = re.sub(r"^#{1,6}\s*", "", text, flags=re.MULTILINE)
    text = re.sub(r"^\s*(?:[-*+]|\d+[.)])\s+", "", text, flags=re.MULTILINE)
    text = re.sub(r"^\s*>\s?", "", text, flags=re.MULTILINE)
    return text.strip()


def lines_from(text, limit=12):
    cleaned = clean_markdown(text)
    result = []
    in_code = False
    for raw in cleaned.splitlines():
        line = raw.strip()
        if line.startswith("```"):
            in_code = not in_code
            continue
        if in_code or not line or re.fullmatch(r"[\s|:\-]+", line):
            continue
        if line.startswith("|") and line.endswith("|"):
            line = line.strip("|").replace("|", " · ")
        result.append(line)
        if len(result) >= limit:
            break
    return result


def extract_section(text, keywords):
    source = (text or "").splitlines()
    for index, line in enumerate(source):
        match = re.match(r"^(#{1,6})\s+(.+)$", line.strip())
        if not match:
            continue
        heading = match.group(2).lower()
        if any(keyword in heading for keyword in keywords):
            level = len(match.group(1))
            collected = []
            for following in source[index + 1:]:
                next_heading = re.match(r"^(#{1,6})\s+", following.strip())
                if next_heading and len(next_heading.group(1)) <= level:
                    break
                collected.append(following)
            return "\n".join(collected)
    return ""


def set_title(slide, text, subtitle=None):
    box = slide.shapes.add_textbox(Inches(0.65), Inches(0.42), Inches(12.0), Inches(0.85))
    frame = box.text_frame
    frame.clear()
    paragraph = frame.paragraphs[0]
    paragraph.text = text
    paragraph.font.name = FONT
    paragraph.font.size = Pt(30)
    paragraph.font.bold = True
    paragraph.font.color.rgb = INK
    if subtitle:
        caption = slide.shapes.add_textbox(Inches(0.68), Inches(1.18), Inches(11.8), Inches(0.35))
        p = caption.text_frame.paragraphs[0]
        p.text = subtitle
        p.font.name = FONT
        p.font.size = Pt(12)
        p.font.color.rgb = MUTED


def add_bullets(slide, items, left, top, width, height, size=19):
    box = slide.shapes.add_textbox(left, top, width, height)
    frame = box.text_frame
    frame.clear()
    frame.word_wrap = True
    for index, item in enumerate(items):
        paragraph = frame.paragraphs[0] if index == 0 else frame.add_paragraph()
        paragraph.text = str(item)
        paragraph.font.name = FONT
        paragraph.font.size = Pt(size)
        paragraph.font.color.rgb = INK
        paragraph.space_after = Pt(10)
        paragraph.level = 0


def add_note(slide, text):
    slide.notes_slide.notes_text_frame.text = text


def add_figure(slide, path):
    max_width = Inches(10.8)
    max_height = Inches(4.85)
    with Image.open(path) as image:
        width, height = image.size
    ratio = width / max(height, 1)
    box_ratio = max_width / max_height
    if ratio > box_ratio:
        picture_width = max_width
        picture_height = int(max_width / ratio)
    else:
        picture_height = max_height
        picture_width = int(max_height * ratio)
    left = int((13.333 * 914400 - picture_width) / 2)
    top = Inches(1.55) + int((max_height - picture_height) / 2)
    slide.shapes.add_picture(str(path), left, top, width=picture_width, height=picture_height)


def main():
    if len(sys.argv) != 3:
        raise SystemExit("usage: export_slides.py deck.json output.pptx")
    deck_path = Path(sys.argv[1]).resolve()
    output_path = Path(sys.argv[2]).resolve()
    with deck_path.open("r", encoding="utf-8") as handle:
        data = json.load(handle)

    prs = Presentation()
    prs.slide_width = Inches(13.333)
    prs.slide_height = Inches(7.5)
    blank = prs.slide_layouts[6]

    slide = prs.slides.add_slide(blank)
    set_title(slide, data.get("title", "研究报告"))
    accent = slide.shapes.add_shape(1, Inches(0.7), Inches(1.55), Inches(1.2), Inches(0.08))
    accent.fill.solid()
    accent.fill.fore_color.rgb = ACCENT
    accent.line.fill.background()
    add_bullets(slide, ["摘要 · 关键指标 · 研究图表 · 参考文献与限制"], Inches(0.72), Inches(2.1), Inches(11.5), Inches(2.0), 24)
    add_note(slide, "来源说明：标题来自 deck.json；完整摘要、证据与参考文献见随附研究报告。")

    slide = prs.slides.add_slide(blank)
    set_title(slide, "摘要", "研究问题、方法与主要结论的概览")
    abstract = clean_markdown(data.get("abstract", "")) or "摘要内容见研究报告。"
    if len(abstract) > 1100:
        abstract = abstract[:1100] + "……（完整摘要见报告）"
    add_bullets(slide, [abstract], Inches(0.72), Inches(1.55), Inches(11.9), Inches(5.3), 21)
    add_note(slide, "来源说明：本页文字来自 deck.json 的 abstract 字段，仅做截断和 Markdown 符号清理。")

    slide = prs.slides.add_slide(blank)
    set_title(slide, "关键指标与结论", "数字与结论均应结合报告中的证据和上下文理解")
    metrics = data.get("keyMetrics", [])[:5]
    metric_lines = [f"{item.get('name', '指标')}：{item.get('value', '')}" for item in metrics]
    conclusion_text = extract_section(data.get("markdownBody", ""), ["结论", "结果", "发现", "conclusion", "results"])
    conclusions = lines_from(conclusion_text or data.get("markdownBody", ""), limit=5)
    conclusions = [item[:220] for item in conclusions[:4]] or ["详细结论与论证见研究报告。"]
    if metric_lines:
        add_bullets(slide, metric_lines, Inches(0.72), Inches(1.6), Inches(3.65), Inches(4.9), 20)
        add_bullets(slide, conclusions, Inches(4.65), Inches(1.6), Inches(7.95), Inches(5.1), 18)
    else:
        add_bullets(slide, conclusions, Inches(0.72), Inches(1.6), Inches(11.8), Inches(5.1), 20)
    add_note(slide, "来源说明：指标来自 deck.json 的 keyMetrics；结论提取自 markdownBody 的结论/结果章节或正文，未生成新的事实。")

    figures = data.get("figures", [])
    for index, figure in enumerate(figures[:3]):
        image_path = deck_path.parent / figure.get("path", "")
        if not image_path.is_file():
            continue
        slide = prs.slides.add_slide(blank)
        set_title(slide, f"研究图表 {index + 1}", "原始图片与完整图注见报告及 web/assets")
        try:
            add_figure(slide, image_path)
        except Exception as error:
            add_bullets(slide, [f"图表无法嵌入：{error}"], Inches(0.8), Inches(2.0), Inches(11.5), Inches(2.0), 18)
        add_note(slide, f"来源说明：图片来自 deck.json figures 第 {index + 1} 项，文件为 Mission 图表的本地副本；数据与制图上下文见研究报告。")

    slide = prs.slides.add_slide(blank)
    set_title(slide, "参考文献与限制", "可追溯来源与适用边界")
    references = lines_from(data.get("referencesMarkdown", ""), limit=8)
    references = [item[:190] for item in references] or ["完整参考文献见 report/report.md 与 report/report.html。"]
    limitation_text = extract_section(data.get("markdownBody", ""), ["限制", "局限", "不足", "limitation"])
    limitations = lines_from(limitation_text, limit=5)
    if not limitations:
        limitations = ["本页仅摘录限制章节；单来源、待核实及推断性结论需结合证据矩阵审慎使用。"]
    add_bullets(slide, references, Inches(0.72), Inches(1.58), Inches(7.35), Inches(5.35), 14)
    add_bullets(slide, limitations, Inches(8.35), Inches(1.58), Inches(4.25), Inches(5.2), 15)
    add_note(slide, "来源说明：参考资料来自 referencesMarkdown；限制来自 markdownBody 的限制/局限章节。未核验条目的证据状态以报告证据矩阵为准。")

    prs.core_properties.title = data.get("title", "研究报告")
    prs.core_properties.subject = "Mission research delivery"
    output_path.parent.mkdir(parents=True, exist_ok=True)
    prs.save(str(output_path))
    print(f"saved {len(prs.slides)} slides to {output_path}")


if __name__ == "__main__":
    main()
"""##

    // MARK: - Keynote

    private static func exportKeynote(root: URL) -> MissionExportResult {
        let keynoteApp = URL(fileURLWithPath: "/Applications/Keynote.app")
        guard fileManager.fileExists(atPath: keynoteApp.path) else {
            return MissionExportResult(
                relativePath: "",
                kind: "keynote",
                detail: "Keynote 未安装，已跳过 .key；PPTX 可直接用 Keynote 打开"
            )
        }

        let pptxURL = root.appendingPathComponent("slides/research-deck.pptx")
        let keyURL = root.appendingPathComponent("slides/research-deck.key")
        try? fileManager.removeItem(at: keyURL)

        let source = """
        on run argv
            if (count of argv) < 2 then error "Missing Keynote export paths"
            set pptxPath to item 1 of argv
            set keyPath to item 2 of argv
            tell application "Keynote"
                activate
                set theDocument to open POSIX file pptxPath
                delay 1
                export theDocument to POSIX file keyPath as Keynote
                close theDocument saving no
            end tell
            return keyPath
        end run
        """

        guard let script = NSAppleScript(source: source) else {
            return MissionExportResult(relativePath: "", kind: "keynote", detail: "Keynote 导出失败：无法创建固定 AppleScript")
        }

        var errorDictionary: NSDictionary?
        let arguments = NSAppleEventDescriptor.list()
        // NSAppleEventDescriptor list indices are one-based: [pptxPath, keyPath].
        arguments.insert(NSAppleEventDescriptor(string: pptxURL.path), at: 1)
        arguments.insert(NSAppleEventDescriptor(string: keyURL.path), at: 2)

        let event = NSAppleEventDescriptor.appleEvent(
            withEventClass: AEEventClass(kASAppleScriptSuite),
            eventID: AEEventID(kASSubroutineEvent),
            targetDescriptor: nil,
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        event.setParam(NSAppleEventDescriptor(string: "run"), forKeyword: AEKeyword(keyASSubroutineName))
        event.setParam(arguments, forKeyword: AEKeyword(keyDirectObject))
        _ = script.executeAppleEvent(event, error: &errorDictionary)

        if errorDictionary != nil || !fileManager.fileExists(atPath: keyURL.path) {
            let message = (errorDictionary?[NSAppleScript.errorMessage] as? String)
                ?? (errorDictionary?[NSAppleScript.errorNumber] as? String)
                ?? "未生成 .key 文件"
            return MissionExportResult(relativePath: "", kind: "keynote", detail: "Keynote 导出失败：\(message)；PPTX 已保留")
        }
        return MissionExportResult(
            relativePath: "slides/research-deck.key",
            kind: "keynote",
            detail: "已通过 Keynote 导出可编辑 .key"
        )
    }

    // MARK: - Process and file utilities

    private struct ProcessResult {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    private static func runProcess(executable: URL, arguments: [String], currentDirectory: URL) throws -> ProcessResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = currentDirectory
        var environment = ProcessInfo.processInfo.environment
        let existingPath = environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        environment["PATH"] = existingPath + ":/Library/TeX/texbin:/opt/homebrew/bin"
        process.environment = environment

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        try process.run()

        let group = DispatchGroup()
        var stdoutData = Data()
        var stderrData = Data()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        process.waitUntilExit()
        group.wait()
        return ProcessResult(
            exitCode: process.terminationStatus,
            stdout: String(data: stdoutData, encoding: .utf8) ?? "",
            stderr: String(data: stderrData, encoding: .utf8) ?? ""
        )
    }

    private static func write(_ text: String, to url: URL) throws {
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private static func failure(_ kind: String, _ path: String, _ error: Error) -> MissionExportResult {
        MissionExportResult(relativePath: path, kind: kind, detail: "\(path) 导出失败：\(error.localizedDescription)")
    }

    private static func tail(_ text: String, limit: Int) -> String {
        let collapsed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard collapsed.count > limit else { return collapsed }
        return "…" + collapsed.suffix(limit)
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }

    func trimmedTrailingWhitespace() -> String {
        var value = self
        while let last = value.last, last == " " || last == "\t" {
            value.removeLast()
        }
        return value
    }
}


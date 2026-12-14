import Foundation
import AppKit
import UniformTypeIdentifiers

// MARK: - Markdown parsing

enum MarkdownBlock: Equatable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case listItem(ordered: Bool, text: String)
    case quote(String)
    case code(lang: String, code: String)
    case rule
}

enum MarkdownParser {
    static func parse(_ markdown: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var quote: [String] = []
        var codeLines: [String]?
        var codeLang = ""

        func flushParagraph() {
            if !paragraph.isEmpty {
                blocks.append(.paragraph(paragraph.joined(separator: " ")))
                paragraph = []
            }
        }
        func flushQuote() {
            if !quote.isEmpty {
                blocks.append(.quote(quote.joined(separator: " ")))
                quote = []
            }
        }

        for rawLine in markdown.components(separatedBy: .newlines) {
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
            if var fence = codeLines {
                if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    blocks.append(.code(lang: codeLang, code: fence.joined(separator: "\n")))
                    codeLines = nil
                } else {
                    fence.append(line)
                    codeLines = fence
                }
                continue
            }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                flushParagraph()
                flushQuote()
                codeLang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                codeLines = []
                continue
            }
            if trimmed.isEmpty {
                flushParagraph()
                flushQuote()
                continue
            }
            if let heading = matchHeading(trimmed) {
                flushParagraph()
                flushQuote()
                blocks.append(.heading(level: heading.level, text: heading.text))
                continue
            }
            if matchRule(trimmed) {
                flushParagraph()
                flushQuote()
                blocks.append(.rule)
                continue
            }
            if let item = matchListItem(trimmed) {
                flushParagraph()
                flushQuote()
                blocks.append(.listItem(ordered: item.ordered, text: item.text))
                continue
            }
            if trimmed.hasPrefix(">") {
                flushParagraph()
                quote.append(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces))
                continue
            }
            flushQuote()
            paragraph.append(trimmed)
        }
        flushParagraph()
        flushQuote()
        if let leftover = codeLines {
            blocks.append(.code(lang: codeLang, code: leftover.joined(separator: "\n")))
        }
        return blocks
    }

    private static func matchHeading(_ line: String) -> (level: Int, text: String)? {
        guard let regex = try? NSRegularExpression(pattern: "^(#{1,6})\\s+(.*)$") else { return nil }
        let ns = line as NSString
        let range = NSRange(location: 0, length: ns.length)
        guard let match = regex.firstMatch(in: line, range: range) else { return nil }
        let level = ns.substring(with: match.range(at: 1)).count
        let text = ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces)
        return (level, text)
    }

    private static func matchRule(_ line: String) -> Bool {
        line.range(of: "^(-{3,}|\\*{3,}|_{3,})$", options: .regularExpression) != nil
    }

    private static func matchListItem(_ line: String) -> (ordered: Bool, text: String)? {
        guard let regex = try? NSRegularExpression(pattern: "^(?:(\\d{1,3})[.)]|[-*+])\\s+(.*)$") else { return nil }
        let ns = line as NSString
        guard let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let ordered = match.range(at: 1).location != NSNotFound
        return (ordered, ns.substring(with: match.range(at: 2)))
    }
}

// MARK: - Inline runs

enum InlineRun: Equatable {
    case text(String)
    case strong(String)
    case emphasis(String)
    case code(String)
    case link(text: String, url: String)
}

enum MarkdownInline {
    static func parse(_ text: String) -> [InlineRun] {
        let pattern = "\\*\\*(.+?)\\*\\*|`([^`]+)`|\\[([^\\]]+)\\]\\(([^)\\s]+)\\)|(?<!\\*)\\*([^*\\n]+)\\*(?!\\*)"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else {
            return [.text(text)]
        }
        let ns = text as NSString
        var runs: [InlineRun] = []
        var lastLocation = 0
        regex.enumerateMatches(in: text, options: [], range: NSRange(location: 0, length: ns.length)) { match, _, _ in
            guard let match else { return }
            if match.range.location > lastLocation {
                runs.append(.text(ns.substring(with: NSRange(location: lastLocation, length: match.range.location - lastLocation))))
            }
            let strong = match.range(at: 1)
            let code = match.range(at: 2)
            let linkText = match.range(at: 3)
            let linkURL = match.range(at: 4)
            let emphasis = match.range(at: 5)
            if strong.location != NSNotFound {
                runs.append(.strong(ns.substring(with: strong)))
            } else if code.location != NSNotFound {
                runs.append(.code(ns.substring(with: code)))
            } else if linkText.location != NSNotFound, linkURL.location != NSNotFound {
                runs.append(.link(text: ns.substring(with: linkText), url: ns.substring(with: linkURL)))
            } else if emphasis.location != NSNotFound {
                runs.append(.emphasis(ns.substring(with: emphasis)))
            }
            lastLocation = NSMaxRange(match.range)
        }
        if lastLocation < ns.length {
            runs.append(.text(ns.substring(from: lastLocation)))
        }
        return runs.isEmpty ? [.text(text)] : runs
    }
}

// MARK: - HTML export

enum MarkdownHTMLRenderer {
    static func render(markdown: String, title: String) -> String {
        let blocks = MarkdownParser.parse(markdown)
        var body = ""
        var index = 0
        while index < blocks.count {
            let block = blocks[index]
            switch block {
            case .heading(let level, let text):
                let h = min(max(level, 1), 6)
                body += "<h\(h)>\(escape(inlineToHTML(text)))</h\(h)>\n"
            case .paragraph(let text):
                body += "<p>\(inlineToHTML(text))</p>\n"
            case .listItem(let ordered, let text):
                let tag = ordered ? "ol" : "ul"
                body += "<\(tag)>\n"
                while index < blocks.count, case .listItem(let sameOrdered, let itemText) = blocks[index], sameOrdered == ordered {
                    body += "<li>\(inlineToHTML(itemText))</li>\n"
                    index += 1
                }
                body += "</\(tag)>\n"
                continue
            case .quote(let text):
                body += "<blockquote>\(inlineToHTML(text))</blockquote>\n"
            case .code(_, let code):
                body += "<pre><code>\(escape(code))</code></pre>\n"
            case .rule:
                body += "<hr>\n"
            }
            index += 1
        }
        return """
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(escape(title))</title>
        <style>
        :root { color-scheme: light dark; }
        body { font-family: -apple-system, "PingFang SC", "Helvetica Neue", sans-serif;
               line-height: 1.75; margin: 0; padding: 40px 20px; }
        main { max-width: 760px; margin: 0 auto; }
        h1 { font-size: 1.7em; border-bottom: 1px solid rgba(128,128,128,.35); padding-bottom: .3em; }
        h2 { font-size: 1.35em; margin-top: 1.6em; }
        h3 { font-size: 1.15em; }
        code { font-family: ui-monospace, "SF Mono", Menlo, monospace; font-size: .92em;
               background: rgba(128,128,128,.14); padding: .12em .35em; border-radius: 4px; }
        pre { background: rgba(128,128,128,.12); padding: 14px; border-radius: 8px; overflow-x: auto; }
        pre code { background: none; padding: 0; }
        blockquote { border-left: 3px solid rgba(128,128,128,.5); margin: 0;
                     padding: .1em 0 .1em 1em; color: rgba(128,128,128,.95); }
        hr { border: none; border-top: 1px solid rgba(128,128,128,.35); margin: 1.6em 0; }
        a { color: #3B82F6; }
        li { margin: .25em 0; }
        </style>
        </head>
        <body>
        <main>
        <h1>\(escape(title))</h1>
        \(body)
        </main>
        </body>
        </html>
        """
    }

    private static func inlineToHTML(_ text: String) -> String {
        MarkdownInline.parse(text).map { run in
            switch run {
            case .text(let value): escape(value)
            case .strong(let value): "<strong>\(escape(value))</strong>"
            case .emphasis(let value): "<em>\(escape(value))</em>"
            case .code(let value): "<code>\(escape(value))</code>"
            case .link(let text, let url): "<a href=\"\(escape(url))\">\(escape(text))</a>"
            }
        }.joined()
    }

    private static func escape(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

// MARK: - PDF export

enum MarkdownPDFRenderer {
    static let pageWidth: CGFloat = 595.28
    static let pageHeight: CGFloat = 841.89
    static let marginX: CGFloat = 54
    static let marginTop: CGFloat = 60
    static let marginBottom: CGFloat = 56

    // Explicit grayscale colors: adaptive system colors would flip to white
    // text when the app runs in dark mode, producing an invisible PDF.
    static let bodyText = NSColor(white: 0.12, alpha: 1)
    static let secondaryText = NSColor(white: 0.45, alpha: 1)
    static let ruleColor = NSColor(white: 0.75, alpha: 1)
    static let codeBackground = NSColor(white: 0.93, alpha: 1)
    static let linkColor = NSColor(calibratedRed: 0.13, green: 0.4, blue: 0.8, alpha: 1)

    enum RenderError: LocalizedError {
        case emptyDocument

        var errorDescription: String? {
            switch self {
            case .emptyDocument: "文档没有可导出的内容"
            }
        }
    }

    static func render(markdown: String, title: String) throws -> Data {
        guard !MarkdownParser.parse(markdown).isEmpty else { throw RenderError.emptyDocument }
        let attributed = buildAttributed(title: title, markdown: markdown)
        guard attributed.length > 0 else { throw RenderError.emptyDocument }

        let storage = NSTextStorage(attributedString: attributed)
        let manager = NSLayoutManager()
        storage.addLayoutManager(manager)

        let contentWidth = pageWidth - marginX * 2
        let contentHeight = pageHeight - marginTop - marginBottom

        let mutable = NSMutableData()
        guard let consumer = CGDataConsumer(data: mutable) else {
            throw RenderError.emptyDocument
        }
        var mediaBox = CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight)
        guard let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw RenderError.emptyDocument
        }

        var pageIndex = 0
        var safety = 0
        while safety < 10_000 {
            safety += 1
            let container = NSTextContainer(size: CGSize(width: contentWidth, height: contentHeight))
            container.lineFragmentPadding = 0
            manager.addTextContainer(container)
            let glyphRange = manager.glyphRange(for: container)
            if glyphRange.length == 0 {
                if pageIndex == 0 {
                    // Should not happen (guarded above), but never emit an
                    // empty document.
                    break
                }
                break
            }

            context.beginPDFPage(nil)
            let nsContext = NSGraphicsContext(cgContext: context, flipped: true)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nsContext
            manager.drawGlyphs(forGlyphRange: glyphRange, at: CGPoint(x: marginX, y: marginTop))
            drawPageNumber(pageIndex + 1, context: nsContext)
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
            pageIndex += 1
        }
        context.closePDF()
        return mutable as Data
    }

    private static func drawPageNumber(_ number: Int, context: NSGraphicsContext) {
        let text = "第 \(number) 页" as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 9),
            .foregroundColor: secondaryText,
        ]
        let size = text.size(withAttributes: attributes)
        text.draw(
            at: CGPoint(x: (pageWidth - size.width) / 2, y: pageHeight - marginBottom + 22),
            withAttributes: attributes
        )
    }

    private static func buildAttributed(title: String, markdown: String) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let titleStyle = NSMutableParagraphStyle()
        titleStyle.minimumLineHeight = 27
        titleStyle.paragraphSpacing = 4
        result.append(NSAttributedString(string: title, attributes: [
            .font: NSFont.boldSystemFont(ofSize: 20),
            .paragraphStyle: titleStyle,
        ]))
        let dateStyle = NSMutableParagraphStyle()
        dateStyle.paragraphSpacing = 14
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        result.append(NSAttributedString(string: "由 Aetheris 导出 · \(formatter.string(from: Date()))", attributes: [
            .font: NSFont.systemFont(ofSize: 9.5),
            .foregroundColor: secondaryText,
            .paragraphStyle: dateStyle,
        ]))

        var orderedIndex = 0
        var previousWasList = false
        for block in MarkdownParser.parse(markdown) {
            switch block {
            case .heading(let level, let text):
                previousWasList = false
                let size: CGFloat = level <= 1 ? 16 : (level == 2 ? 14 : (level == 3 ? 12.5 : 11.5))
                let style = NSMutableParagraphStyle()
                style.minimumLineHeight = size * 1.45
                style.paragraphSpacingBefore = level <= 2 ? 12 : 8
                style.paragraphSpacing = 6
                let attributed = NSMutableAttributedString(
                    string: text,
                    attributes: [.font: NSFont.boldSystemFont(ofSize: size), .paragraphStyle: style]
                )
                applyInline(to: attributed, baseFont: NSFont.boldSystemFont(ofSize: size), baseColor: bodyText)
                result.append(attributed)
                result.append(NSAttributedString(string: "\n"))
            case .paragraph(let text):
                previousWasList = false
                let style = NSMutableParagraphStyle()
                style.minimumLineHeight = 16.5
                style.paragraphSpacing = 7
                let attributed = NSMutableAttributedString(
                    string: text,
                    attributes: [.font: NSFont.systemFont(ofSize: 11), .paragraphStyle: style]
                )
                applyInline(to: attributed, baseFont: NSFont.systemFont(ofSize: 11), baseColor: bodyText)
                result.append(attributed)
                result.append(NSAttributedString(string: "\n"))
            case .listItem(let ordered, let text):
                if !previousWasList { orderedIndex = 0 }
                previousWasList = true
                orderedIndex += 1
                let prefix = ordered ? "\(orderedIndex). " : "• "
                let style = NSMutableParagraphStyle()
                style.minimumLineHeight = 16
                style.paragraphSpacing = 3
                style.headIndent = 18
                style.firstLineHeadIndent = 0
                let attributed = NSMutableAttributedString(
                    string: prefix + text,
                    attributes: [.font: NSFont.systemFont(ofSize: 11), .paragraphStyle: style]
                )
                applyInline(to: attributed, baseFont: NSFont.systemFont(ofSize: 11), baseColor: bodyText)
                result.append(attributed)
                result.append(NSAttributedString(string: "\n"))
            case .quote(let text):
                previousWasList = false
                let style = NSMutableParagraphStyle()
                style.minimumLineHeight = 16
                style.paragraphSpacing = 7
                style.headIndent = 14
                style.firstLineHeadIndent = 14
                let attributed = NSMutableAttributedString(
                    string: text,
                    attributes: [
                        .font: italicVariant(of: NSFont.systemFont(ofSize: 11)),
                        .foregroundColor: secondaryText,
                        .paragraphStyle: style,
                    ]
                )
                applyInline(to: attributed, baseFont: NSFont.systemFont(ofSize: 11), baseColor: secondaryText)
                result.append(attributed)
                result.append(NSAttributedString(string: "\n"))
            case .code(_, let code):
                previousWasList = false
                let style = NSMutableParagraphStyle()
                style.minimumLineHeight = 14.5
                style.paragraphSpacing = 9
                style.headIndent = 8
                style.firstLineHeadIndent = 8
                result.append(NSAttributedString(string: code, attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 9.5, weight: .regular),
                    .backgroundColor: codeBackground,
                    .paragraphStyle: style,
                ]))
                result.append(NSAttributedString(string: "\n"))
            case .rule:
                previousWasList = false
                let style = NSMutableParagraphStyle()
                style.paragraphSpacingBefore = 6
                style.paragraphSpacing = 6
                result.append(NSAttributedString(string: String(repeating: "—", count: 46), attributes: [
                    .font: NSFont.systemFont(ofSize: 9),
                    .foregroundColor: ruleColor,
                    .paragraphStyle: style,
                ]))
                result.append(NSAttributedString(string: "\n"))
            }
        }
        return result
    }

    /// Replaces plain-text ranges of an already-built attributed string with
    /// inline-styled runs (bold / italic / code / links), preserving the
    /// paragraph style of the base attributes.
    private static func applyInline(to attributed: NSMutableAttributedString, baseFont: NSFont, baseColor: NSColor) {
        guard attributed.length > 0 else { return }
        let baseStyle = attributed.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        var replacement = NSMutableAttributedString()
        let plain = attributed.string
        for run in MarkdownInline.parse(plain) {
            switch run {
            case .text(let value):
                replacement.append(NSAttributedString(string: value))
            case .strong(let value):
                replacement.append(NSAttributedString(string: value, attributes: [
                    .font: boldVariant(of: baseFont),
                ]))
            case .emphasis(let value):
                replacement.append(NSAttributedString(string: value, attributes: [
                    .font: italicVariant(of: baseFont),
                ]))
            case .code(let value):
                replacement.append(NSAttributedString(string: value, attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: baseFont.pointSize - 1, weight: .regular),
                    .backgroundColor: codeBackground,
                ]))
            case .link(let text, let url):
                replacement.append(NSAttributedString(string: text, attributes: [
                    .foregroundColor: linkColor,
                    .link: URL(string: url) as Any,
                ]))
            }
        }
        let fullRange = NSRange(location: 0, length: replacement.length)
        guard fullRange.length > 0 else { return }
        replacement.enumerateAttribute(.font, in: fullRange) { value, range, _ in
            if value == nil {
                replacement.addAttribute(.font, value: baseFont, range: range)
            }
        }
        replacement.enumerateAttribute(.foregroundColor, in: fullRange) { value, range, _ in
            if value == nil {
                replacement.addAttribute(.foregroundColor, value: baseColor, range: range)
            }
        }
        if let baseStyle {
            replacement.addAttribute(.paragraphStyle, value: baseStyle, range: fullRange)
        }
        attributed.setAttributedString(replacement)
    }

    private static func boldVariant(of font: NSFont) -> NSFont {
        variant(of: font, trait: .bold)
    }

    private static func italicVariant(of font: NSFont) -> NSFont {
        variant(of: font, trait: .italic)
    }

    private static func variant(of font: NSFont, trait: NSFontDescriptor.SymbolicTraits) -> NSFont {
        let descriptor = font.fontDescriptor.withSymbolicTraits(trait)
        return NSFont(descriptor: descriptor, size: font.pointSize) ?? font
    }
}

// MARK: - Retrosynthesis roadmap

struct RetrosynthesisRoadmap: Equatable {
    struct Step: Equatable {
        var title: String
        var condition: String?
    }

    var steps: [Step]
}

enum RoadmapParser {
    /// Extracts an arrow chain (`A → B（条件） → C`) from markdown. Lines inside
    /// a ```roadmap fence are always considered; elsewhere only lines that
    /// contain an arrow are used.
    static func parse(markdown: String) -> RetrosynthesisRoadmap? {
        var candidateLines: [String] = []
        var inFence = false
        var fenceIsRoadmap = false
        for raw in markdown.components(separatedBy: .newlines) {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inFence {
                    inFence = false
                } else {
                    inFence = true
                    fenceIsRoadmap = trimmed.lowercased().contains("roadmap")
                }
                continue
            }
            if inFence {
                if fenceIsRoadmap { candidateLines.append(trimmed) }
                continue
            }
            candidateLines.append(trimmed)
        }

        var steps: [RetrosynthesisRoadmap.Step] = []
        for line in candidateLines where !line.isEmpty {
            guard line.contains("→") || line.contains("->") || line.contains("⇒") else { continue }
            var cleaned = line.replacingOccurrences(
                of: "^\\s*(?:[-*+] |\\d{1,3}[.)] )",
                with: "",
                options: .regularExpression
            )
            cleaned = cleaned.replacingOccurrences(of: "->", with: "→")
            cleaned = cleaned.replacingOccurrences(of: "⇒", with: "→")
            let segments = cleaned
                .components(separatedBy: "→")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard segments.count >= 2 else { continue }

            for (index, segment) in segments.enumerated() {
                let (title, condition) = splitCondition(segment)
                let normalized = normalize(title)
                if let last = steps.last, normalize(last.title) == normalized {
                    if last.condition == nil, index > 0, let condition {
                        steps[steps.count - 1].condition = condition
                    }
                    continue
                }
                steps.append(RetrosynthesisRoadmap.Step(
                    title: title,
                    condition: index == 0 ? nil : condition
                ))
            }
        }
        return steps.count >= 2 ? RetrosynthesisRoadmap(steps: steps) : nil
    }

    private static func splitCondition(_ segment: String) -> (String, String?) {
        guard let regex = try? NSRegularExpression(pattern: "^(.*?)\\s*[（(]([^）)]{1,160})[）)]\\s*$") else {
            return (segment, nil)
        }
        let ns = segment as NSString
        guard let match = regex.firstMatch(in: segment, range: NSRange(location: 0, length: ns.length)),
              match.range(at: 1).location != NSNotFound else {
            return (segment, nil)
        }
        let title = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
        let condition = ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces)
        if title.isEmpty { return (segment, nil) }
        return (title, condition.isEmpty ? nil : condition)
    }

    private static func normalize(_ text: String) -> String {
        text.lowercased()
            .replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "。.、,，:：;；"))
    }
}

enum RoadmapPDFRenderer {
    static let pageWidth: CGFloat = 595.28
    static let pageHeight: CGFloat = 841.89
    static let marginX: CGFloat = 54
    static let marginTop: CGFloat = 56
    static let marginBottom: CGFloat = 56

    // Explicit colors so dark-mode system colors never invert the PDF.
    static let boxFill = NSColor(white: 0.97, alpha: 1)
    static let boxStroke = NSColor(white: 0.75, alpha: 1)
    static let bodyText = NSColor(white: 0.12, alpha: 1)
    static let secondaryText = NSColor(white: 0.45, alpha: 1)

    static func render(_ roadmap: RetrosynthesisRoadmap, title: String) throws -> Data {
        guard !roadmap.steps.isEmpty else { throw MarkdownPDFRenderer.RenderError.emptyDocument }

        let boxWidth = pageWidth - marginX * 2
        let centerX = pageWidth / 2
        let boxFont = NSFont.systemFont(ofSize: 11)
        let conditionFont = NSFont.systemFont(ofSize: 9)
        let titleFont = NSFont.boldSystemFont(ofSize: 18)

        struct LaidOut {
            var step: RetrosynthesisRoadmap.Step
            var height: CGFloat
            var conditionHeight: CGFloat
        }
        let laidOut: [LaidOut] = roadmap.steps.map { step in
            let textRect = (step.title as NSString).boundingRect(
                with: CGSize(width: boxWidth - 28, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin],
                attributes: [.font: boxFont]
            )
            let conditionHeight: CGFloat
            if let condition = step.condition {
                conditionHeight = (condition as NSString).boundingRect(
                    with: CGSize(width: boxWidth * 0.62, height: .greatestFiniteMagnitude),
                    options: [.usesLineFragmentOrigin],
                    attributes: [.font: conditionFont]
                ).height
            } else {
                conditionHeight = 0
            }
            return LaidOut(
                step: step,
                height: max(40, ceil(textRect.height) + 22),
                conditionHeight: conditionHeight
            )
        }

        let mutable = NSMutableData()
        guard let consumer = CGDataConsumer(data: mutable) else {
            throw MarkdownPDFRenderer.RenderError.emptyDocument
        }
        var mediaBox = CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight)
        guard let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw MarkdownPDFRenderer.RenderError.emptyDocument
        }

        let titleDate = DateFormatter()
        titleDate.dateFormat = "yyyy-MM-dd HH:mm"

        var y = marginTop
        var pageIndex = 0
        var index = 0
        var previousOnSamePage = false

        func beginPage() {
            context.beginPDFPage(nil)
            let nsContext = NSGraphicsContext(cgContext: context, flipped: true)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nsContext
            if pageIndex == 0 {
                (title as NSString).draw(at: CGPoint(x: marginX, y: y), withAttributes: [
                    .font: titleFont,
                    .foregroundColor: bodyText,
                ])
                y += 30
                ("逆合成路线图 · \(titleDate.string(from: Date()))" as NSString).draw(
                    at: CGPoint(x: marginX, y: y),
                    withAttributes: [
                        .font: NSFont.systemFont(ofSize: 9.5),
                        .foregroundColor: secondaryText,
                    ]
                )
                y += 24
            }
        }

        func endPage() {
            ("第 \(pageIndex + 1) 页" as NSString).draw(
                at: CGPoint(x: (pageWidth - 40) / 2, y: pageHeight - marginBottom + 22),
                withAttributes: [
                    .font: NSFont.systemFont(ofSize: 9),
                    .foregroundColor: secondaryText,
                ]
            )
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
            pageIndex += 1
        }

        beginPage()
        while index < laidOut.count {
            let item = laidOut[index]
            let maxBoxHeight = pageHeight - marginTop - marginBottom - 40
            let boxHeight = min(item.height, maxBoxHeight)
            let gap: CGFloat = item.conditionHeight > 0 ? max(52, item.conditionHeight + 24) : 46
            let needsGap = previousOnSamePage && index > 0
            let required = boxHeight + (needsGap ? gap : 0)

            if y + required > pageHeight - marginBottom {
                endPage()
                beginPage()
                y = marginTop
                previousOnSamePage = false
                if pageIndex > 500 { break }
                continue
            }

            if needsGap {
                let arrowTop = y
                let arrowBottom = y + gap
                drawArrow(
                    from: CGPoint(x: centerX, y: arrowTop),
                    to: CGPoint(x: centerX, y: arrowBottom - 4),
                    condition: item.step.condition,
                    conditionFont: conditionFont,
                    availableWidth: boxWidth * 0.62
                )
                y += gap
            }

            let boxRect = CGRect(x: marginX, y: y, width: boxWidth, height: boxHeight)
            let path = NSBezierPath(roundedRect: boxRect, xRadius: 8, yRadius: 8)
            boxFill.setFill()
            path.fill()
            boxStroke.setStroke()
            path.lineWidth = 1
            path.stroke()

            let textRect = CGRect(
                x: boxRect.minX + 14,
                y: boxRect.minY + 9,
                width: boxWidth - 28,
                height: boxHeight - 18
            )
            (item.step.title as NSString).draw(
                with: textRect,
                options: [.usesLineFragmentOrigin],
                attributes: [.font: boxFont, .foregroundColor: bodyText]
            )

            y += boxHeight
            previousOnSamePage = true
            index += 1
        }
        endPage()
        context.closePDF()
        return mutable as Data
    }

    private static func drawArrow(
        from start: CGPoint,
        to end: CGPoint,
        condition: String?,
        conditionFont: NSFont,
        availableWidth: CGFloat
    ) {
        secondaryText.setStroke()
        let line = NSBezierPath()
        line.move(to: start)
        line.line(to: CGPoint(x: end.x, y: end.y - 6))
        line.lineWidth = 1.6
        line.stroke()

        let head = NSBezierPath()
        head.move(to: CGPoint(x: end.x, y: end.y))
        head.line(to: CGPoint(x: end.x - 5, y: end.y - 9))
        head.line(to: CGPoint(x: end.x + 5, y: end.y - 9))
        head.close()
        secondaryText.setFill()
        head.fill()

        if let condition {
            let midY = (start.y + end.y) / 2
            let height = (condition as NSString).boundingRect(
                with: CGSize(width: availableWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin],
                attributes: [.font: conditionFont]
            ).height
            let rect = CGRect(
                x: end.x + 12,
                y: midY - height / 2,
                width: availableWidth,
                height: height + 4
            )
            (condition as NSString).draw(
                with: rect,
                options: [.usesLineFragmentOrigin],
                attributes: [
                    .font: conditionFont,
                    .foregroundColor: secondaryText,
                ]
            )
        }
    }
}

// MARK: - Save panel helpers

enum ResearchExport {
    static func save(_ data: Data, suggestedName: String, types: [UTType], message: String) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = types
        panel.nameFieldStringValue = suggestedName
        panel.message = message
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            presentError("导出失败：\(error.localizedDescription)")
            return nil
        }
    }

    static func chooseDirectory(message: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "选择导出位置"
        panel.message = message
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    static func presentError(_ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "无法导出"
        alert.informativeText = message
        alert.runModal()
    }

    static func presentInfo(_ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "导出完成"
        alert.informativeText = message
        alert.runModal()
    }
}

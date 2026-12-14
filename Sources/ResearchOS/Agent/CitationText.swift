import SwiftUI
import PDFKit

struct CitationTarget: Equatable, Identifiable {
    var paperID: UUID
    var page: Int?
    var locator: String?

    var id: String { "\(paperID.uuidString)-\(locator ?? page.map(String.init) ?? "locator")" }
}

enum CitationRenderer {
    static func pageNumber(from locator: String) -> Int? {
        let patterns = [
            #"第\s*(\d+)\s*页"#,
            #"(?i)\bpage\s*(\d+)\b"#,
            #"(?i)^pp?\.?\s*(\d+)\b"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(
                    in: locator,
                    range: NSRange(location: 0, length: (locator as NSString).length)
                  ),
                  match.numberOfRanges > 1 else { continue }
            let value = (locator as NSString).substring(with: match.range(at: 1))
            if let page = Int(value) { return page }
        }
        return nil
    }

    static func citationURL(id: String, locator: String) -> URL? {
        var components = URLComponents()
        components.scheme = "researchos"
        components.host = "citation"
        components.path = "/\(id)"
        var queryItems = [URLQueryItem(name: "locator", value: locator)]
        if let page = pageNumber(from: locator) {
            queryItems.append(URLQueryItem(name: "page", value: String(page)))
        }
        components.queryItems = queryItems
        return components.url
    }

    static func parse(_ url: URL) -> CitationTarget? {
        guard url.scheme == "researchos", url.host == "citation" else { return nil }
        let idString = url.lastPathComponent
        guard let paperID = UUID(uuidString: idString) else { return nil }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let queryItems = components?.queryItems
        let page = queryItems?.first(where: { $0.name == "page" })?.value.flatMap(Int.init)
        let locator = queryItems?.first(where: { $0.name == "locator" })?.value
        return CitationTarget(paperID: paperID, page: page, locator: locator)
    }

    @MainActor
    static func attributed(_ text: String, papers: [Paper]) -> AttributedString {
        let pattern = #"\[citation:([0-9A-Fa-f-]{36}):([^\]]+)\]"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return (try? AttributedString(markdown: text)) ?? AttributedString(text)
        }
        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        var result = AttributedString()
        var location = 0

        for match in matches {
            if match.range.location > location {
                let chunk = nsText.substring(with: NSRange(location: location, length: match.range.location - location))
                result.append(markdown(chunk))
            }
            let id = nsText.substring(with: match.range(at: 1))
            let locator = nsText.substring(with: match.range(at: 2))
            let index = papers.firstIndex { $0.id.uuidString.lowercased() == id.lowercased() }
            let label = "[\(index.map { "\($0 + 1)" } ?? "引用") · \(locator)]"
            var citation = AttributedString(label)
            citation.foregroundColor = CodexTheme.accent
            citation.font = .caption2.weight(.semibold)
            citation.link = citationURL(id: id, locator: locator)
            result.append(citation)
            location = match.range.location + match.range.length
        }
        if location < nsText.length {
            result.append(markdown(nsText.substring(from: location)))
        }
        return result
    }

    private static func markdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}

struct CitationText: View {
    let text: String
    let papers: [Paper]

    var body: some View {
        Text(CitationRenderer.attributed(text, papers: papers))
            .textSelection(.enabled)
            .lineSpacing(4)
    }
}

struct CitationReaderView: View {
    @Environment(WorkspaceStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    let target: CitationTarget
    @State private var document: PDFDocument?

    private var paper: Paper? {
        store.papers.first { $0.id == target.paperID }
    }

    private var resolvedPage: Int? {
        guard let document, document.pageCount > 0 else { return target.page }
        guard let requested = target.page else { return nil }
        return min(max(requested, 1), document.pageCount)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "doc.richtext.fill")
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(paper?.title ?? "找不到论文")
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                    if let locator = target.locator {
                        Text("引用位置：\(locator)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if let document {
                    if let resolvedPage {
                        Text("第 \(resolvedPage) / \(document.pageCount) 页")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else {
                        Text("\(document.pageCount) 页")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Button("完成") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(14)
            Divider()

            if let paper, let fileURL = store.paperFileURL(paper) {
                if let document {
                    CitationPDFView(document: document, page: resolvedPage)
                } else {
                    ContentUnavailableView(
                        "无法读取 PDF",
                        systemImage: "exclamationmark.triangle",
                        description: Text("文件可能已被移动或损坏：\(fileURL.lastPathComponent)")
                    )
                }
            } else if paper != nil {
                ContentUnavailableView(
                    "该条目没有 PDF 全文",
                    systemImage: "doc.text",
                    description: Text("当前只有题录信息，无法跳转到原文页码。可在“项目 / 文献 / 数据管理”中导入 PDF。")
                )
            } else {
                ContentUnavailableView(
                    "找不到引用对应的论文",
                    systemImage: "questionmark.folder",
                    description: Text("论文记录可能已被删除。引用文字仍保留在会话中。")
                )
            }

            if let document, let requested = target.page, requested > document.pageCount {
                Divider()
                Label("引用页码 \(requested) 超出文档范围，已打开第 \(document.pageCount) 页。", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(10)
            }
        }
        .frame(width: 860, height: 680)
        .background(Color(nsColor: .windowBackgroundColor))
        .task(id: target.paperID) {
            document = nil
            guard let paper, let url = store.paperFileURL(paper) else { return }
            document = PDFDocument(url: url)
        }
    }
}

private struct CitationPDFView: NSViewRepresentable {
    let document: PDFDocument
    let page: Int?

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> PDFView {
        let pdfView = PDFView()
        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.backgroundColor = .textBackgroundColor
        pdfView.document = document
        return pdfView
    }

    func updateNSView(_ pdfView: PDFView, context: Context) {
        if pdfView.document !== document {
            pdfView.document = document
            context.coordinator.lastPage = nil
        }
        guard let page, context.coordinator.lastPage != page else { return }
        if let pdfPage = document.page(at: page - 1) {
            pdfView.go(to: pdfPage)
            context.coordinator.lastPage = page
        }
    }

    final class Coordinator {
        var lastPage: Int?
    }
}

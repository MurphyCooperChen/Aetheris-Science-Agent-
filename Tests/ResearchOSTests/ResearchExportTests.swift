import XCTest
@testable import ResearchOS

final class ResearchExportTests: XCTestCase {
    private let sampleMarkdown = """
    # AI 在有机合成领域的研究与进展

    ## 背景

    这是**加粗**与*斜体*与 `inline code` 的段落，参考 [文献](https://example.com/paper)。

    - 第一条要点
    - 第二条要点

    1. 有序第一步
    2. 有序第二步

    > 引用段落

    ```python
    print("hello")
    ```

    ---

    ## 逆合成路线

    ```roadmap
    1. 水杨酸 → 阿司匹林（乙酸酐，浓硫酸催化）
    2. 阿司匹林 → 目标分子
    ```

    水杨酸 + 乙酸酐 → 阿司匹林（浓硫酸，75℃） → 乙酰水杨酸酯
    """

    func testMarkdownParserProducesBlocks() {
        let blocks = MarkdownParser.parse(sampleMarkdown)
        XCTAssertTrue(blocks.contains(.heading(level: 1, text: "AI 在有机合成领域的研究与进展")))
        XCTAssertTrue(blocks.contains(where: {
            if case .listItem(let ordered, let text) = $0 { return !ordered && text.contains("第一条要点") }
            return false
        }))
        XCTAssertTrue(blocks.contains(where: {
            if case .listItem(let ordered, _) = $0 { return ordered }
            return false
        }))
        XCTAssertTrue(blocks.contains(where: {
            if case .quote = $0 { return true }
            return false
        }))
        XCTAssertTrue(blocks.contains(where: {
            if case .code(_, let code) = $0 { return code.contains("hello") }
            return false
        }))
        XCTAssertTrue(blocks.contains(.rule))
    }

    func testInlineParserSplitsStyles() {
        let runs = MarkdownInline.parse("含 **粗体** 和 `代码` 和 [链接](https://a.b/c) 的句子")
        XCTAssertTrue(runs.contains(.strong("粗体")))
        XCTAssertTrue(runs.contains(.code("代码")))
        XCTAssertTrue(runs.contains(.link(text: "链接", url: "https://a.b/c")))
    }

    func testHTMLRendererEmitsStyledDocument() {
        let html = MarkdownHTMLRenderer.render(markdown: sampleMarkdown, title: "测试报告")
        XCTAssertTrue(html.contains("<!DOCTYPE html>"))
        XCTAssertTrue(html.contains("<h1>测试报告</h1>"))
        XCTAssertTrue(html.contains("<strong>加粗</strong>"))
        XCTAssertTrue(html.contains("<a href=\"https://example.com/paper\">"))
        XCTAssertTrue(html.contains("<pre><code>"))
    }

    func testHTMLRendererEscapesHTML() {
        let html = MarkdownHTMLRenderer.render(markdown: "危险 <script>alert(1)</script>", title: "t")
        XCTAssertFalse(html.contains("<script>alert(1)</script>"))
        XCTAssertTrue(html.contains("&lt;script&gt;"))
    }

    func testPDFRendererProducesReadableDocument() throws {
        var long = sampleMarkdown
        for index in 0..<80 {
            long += "\n\n第 \(index) 段正文，用于制造分页，验证多页 PDF 渲染稳定。"
        }
        let data = try MarkdownPDFRenderer.render(markdown: long, title: "分页测试")
        XCTAssertGreaterThan(data.count, 1_000)
        let document = try pdfPageCount(data)
        XCTAssertGreaterThanOrEqual(document, 2, "长文档必须分页")
    }

    func testPDFRendererRejectsEmptyDocument() {
        XCTAssertThrowsError(try MarkdownPDFRenderer.render(markdown: "   \n\n  ", title: "空"))
    }

    func testRoadmapParserExtractsChainWithConditions() throws {
        let markdown = """
        路线如下：

        - 水杨酸 → 乙酰水杨酸（乙酸酐，浓硫酸）
        - 乙酰水杨酸 → 阿司匹林（脱水缩合）
        """
        let roadmap = try XCTUnwrap(RoadmapParser.parse(markdown: markdown))
        XCTAssertEqual(roadmap.steps.count, 3)
        XCTAssertEqual(roadmap.steps.first?.title, "水杨酸")
        XCTAssertEqual(roadmap.steps.last?.title, "阿司匹林")
        XCTAssertEqual(roadmap.steps[1].condition, "乙酸酐，浓硫酸")
    }

    func testRoadmapParserRequiresArrowChain() {
        XCTAssertNil(RoadmapParser.parse(markdown: "这是一段没有路线的普通报告文字。"))
    }

    func testRoadmapPDFRenderProducesDocument() throws {
        let roadmap = RetrosynthesisRoadmap(steps: [
            .init(title: "水杨酸", condition: nil),
            .init(title: "乙酰水杨酸中间体", condition: "乙酸酐，浓硫酸催化，75℃"),
            .init(title: "阿司匹林（目标产物）", condition: "控制温度避免水解"),
        ])
        let data = try RoadmapPDFRenderer.render(roadmap, title: "阿司匹林逆合成")
        XCTAssertGreaterThan(data.count, 500)
        let pages = try pdfPageCount(data)
        XCTAssertGreaterThanOrEqual(pages, 1)
    }

    private func pdfPageCount(_ data: Data) throws -> Int {
        let provider = try XCTUnwrap(CGDataProvider(data: data as CFData))
        let document = try XCTUnwrap(CGPDFDocument(provider))
        return document.numberOfPages
    }
}

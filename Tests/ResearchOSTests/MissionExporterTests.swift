import XCTest
@testable import ResearchOS

final class MissionExporterTests: XCTestCase {
    func testExportAllCreatesOfflineReportWebsiteAndSlides() async throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("MissionExporterTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }

        let figuresDirectory = root.appendingPathComponent("figures", isDirectory: true)
        try fileManager.createDirectory(at: figuresDirectory, withIntermediateDirectories: true)
        let pngBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
        let pngData = try XCTUnwrap(Data(base64Encoded: pngBase64))
        try pngData.write(to: figuresDirectory.appendingPathComponent("figure-1.png"))

        let content = MissionExportContent(
            title: "中文研究 & 特殊字符测试：100% _完成",
            abstract: "这是中文摘要，包含 & 百分号 100% 与下划线 snake_case。",
            markdownBody: """
            ## 方法

            使用样本 A_B 与方法 C&D，覆盖 100% 的测试条件。

            - 第一项：数据清洗
            - 第二项：统计分析

            ## 结果

            | 指标 | 数值 |
            | --- | ---: |
            | 准确率 | 95% |
            | 样本量 | 42 |

            ```text
            result = A_B & C  # 100%
            ```

            ## 限制

            本测试仅验证导出流程，不构成研究结论。
            """,
            evidenceMarkdown: """
            | 主张 | 来源 | 状态 |
            | --- | --- | --- |
            | A&B 有效 | DOI:10.1000/test_1 | 单一来源，待核实 |
            """,
            referencesMarkdown: "[1] 作者甲 & 作者乙. 测试研究_2026. DOI:10.1000/test_1",
            figureRelativePaths: ["figures/figure-1.png"],
            keyMetrics: [("准确率", "95%"), ("样本数", "42")]
        )

        let results = try await MissionExporter.exportAll(content, missionDirectory: root)
        let byKind = Dictionary(results.map { ($0.kind, $0) }, uniquingKeysWith: { first, _ in first })

        for kind in ["markdown", "html", "tex", "web", "pptx", "keynote"] {
            XCTAssertNotNil(byKind[kind], "缺少 \(kind) 结果：\(results)")
        }

        let markdownURL = root.appendingPathComponent("report/report.md")
        let htmlURL = root.appendingPathComponent("report/report.html")
        let texURL = root.appendingPathComponent("report/report.tex")
        let webURL = root.appendingPathComponent("web/index.html")
        let pptxURL = root.appendingPathComponent("slides/research-deck.pptx")
        let scriptURL = root.appendingPathComponent("code/export_slides.py")
        let deckURL = root.appendingPathComponent("slides/deck.json")

        for url in [markdownURL, htmlURL, texURL, webURL, pptxURL, scriptURL, deckURL] {
            XCTAssertTrue(fileManager.fileExists(atPath: url.path), "文件不存在：\(url.path)")
        }
        XCTAssertGreaterThan(try pptxURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0, 10_000)

        let markdown = try String(contentsOf: markdownURL, encoding: .utf8)
        XCTAssertTrue(markdown.contains(content.title))
        XCTAssertTrue(markdown.contains("证据矩阵"))
        XCTAssertTrue(markdown.contains("参考文献"))

        let html = try String(contentsOf: htmlURL, encoding: .utf8)
        XCTAssertTrue(html.contains("data:image/png;base64,"))
        XCTAssertFalse(html.lowercased().contains("src=\"http"))
        XCTAssertFalse(html.lowercased().contains("cdn"))
        XCTAssertFalse(html.contains("href=\"http"))
        XCTAssertTrue(html.contains("中文摘要"))
        XCTAssertTrue(html.contains("<table>"))

        let web = try String(contentsOf: webURL, encoding: .utf8)
        XCTAssertTrue(web.contains("../report/report.md"))
        XCTAssertTrue(web.contains("../slides/research-deck.pptx"))
        XCTAssertTrue(web.contains("assets/figure-01.png"))
        XCTAssertTrue(fileManager.fileExists(atPath: root.appendingPathComponent("web/assets/figure-01.png").path))

        let tex = try String(contentsOf: texURL, encoding: .utf8)
        XCTAssertTrue(tex.contains("\\end{document}"))
        XCTAssertTrue(tex.contains("\\setCJKmainfont{PingFang SC}"))
        XCTAssertTrue(tex.contains("\\&"))
        XCTAssertTrue(tex.contains("\\%"))
        XCTAssertTrue(tex.contains("\\_"))
        XCTAssertTrue(tex.contains("includegraphics[width=0.82\\textwidth,height=0.62\\textheight,keepaspectratio]"))

        let pptxCheck = try verifyPPTX(at: pptxURL)
        XCTAssertEqual(pptxCheck.exitCode, 0, "python-pptx 校验失败：\(pptxCheck.stderr)\n\(pptxCheck.stdout)")
        XCTAssertTrue(pptxCheck.stdout.contains("slides="), pptxCheck.stdout)
        if let count = Int(pptxCheck.stdout.components(separatedBy: "slides=").last?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "") {
            XCTAssertGreaterThanOrEqual(count, 4)
        } else {
            XCTFail("无法解析 PPTX 页数：\(pptxCheck.stdout)")
        }

        let pdfURL = root.appendingPathComponent("report/report.pdf")
        if fileManager.fileExists(atPath: pdfURL.path) {
            XCTAssertNotNil(byKind["pdf"])
            XCTAssertGreaterThan(try pdfURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0, 1_000)
            print("R4_TEST_PDF=generated \(byKind["pdf"]?.detail ?? "")")
        } else {
            XCTAssertNil(byKind["pdf"])
            XCTAssertTrue(byKind["tex"]?.detail.contains("PDF 未编译") == true)
            print("R4_TEST_PDF=not_compiled \(byKind["tex"]?.detail ?? "")")
        }

        let keynote = try XCTUnwrap(byKind["keynote"])
        if !fileManager.fileExists(atPath: "/Applications/Keynote.app") {
            XCTAssertEqual(keynote.relativePath, "")
            XCTAssertEqual(keynote.detail, "Keynote 未安装，已跳过 .key；PPTX 可直接用 Keynote 打开")
            XCTAssertFalse(fileManager.fileExists(atPath: root.appendingPathComponent("slides/research-deck.key").path))
            print("R4_TEST_KEYNOTE=unavailable")
        } else {
            print("R4_TEST_KEYNOTE=\(keynote.relativePath.isEmpty ? "failed" : "generated") \(keynote.detail)")
        }
    }

    func testNormalizeReportHeadingsRemovesNestedSourceNumbersIdempotently() {
        let source = """
        # 2.1.1 保留研究内容
        ## 一、方法
        ### 2.1方法细节
        #### （二）更深层说明
        ##### 第三章 章节标题

        ```text
        ## 一、代码中的内容不得修改
        # 2.1 keep this literal
        ```
        """

        let normalized = MissionExporter.normalizeReportHeadings(source)
        XCTAssertTrue(normalized.contains("# 保留研究内容"))
        XCTAssertTrue(normalized.contains("## 方法"))
        XCTAssertTrue(normalized.contains("### 方法细节"))
        XCTAssertTrue(normalized.contains("#### 更深层说明"))
        XCTAssertTrue(normalized.contains("##### 章节标题"))
        XCTAssertTrue(normalized.contains("## 一、代码中的内容不得修改"))
        XCTAssertTrue(normalized.contains("# 2.1 keep this literal"))
        XCTAssertEqual(normalized, MissionExporter.normalizeReportHeadings(normalized))
        XCTAssertFalse(normalized.contains("1.1 一、"))
        XCTAssertFalse(normalized.contains("1.2.1 2.1"))
    }

    func testReportStructureEscapingLongDOIWideTableAndCode() async throws {
        let doi = "10.1234567890/abcdefghijklmnopqrstuvwxyz.with_a-very-long-suffix.2026"
        let content = MissionExportContent(
            title: "结构 & 特殊字符 <研究>",
            abstract: "摘要保留 100% 的事实与 A_B 标记。",
            markdownBody: """
            # 综述主标题

            ## 一、方法

            方法正文包含 A_B、C&D、100% 与 <风险>，DOI:\(doi)。

            ### 2.1 子项 A

            子项 A 的研究内容。

            #### 2.1.1 更深内容

            更深层级的内容必须保留。

            ## 二、结果

            结果正文保持原值 42。

            ### 3.1 子项 B

            | 主张 | 来源 | 状态 | 数值 | 备注 |
            | --- | --- | --- | --- | --- |
            | 长表格内容需要换行 | \(doi) | cross_supported | 95% | 这是第五列，用于验证宽表不会被截断 |
            | 第二行 | 10.1000/test | single_source | 42 | 保留 |

            ```text
            result = A_B & C  # 100%
            very_long_identifier_without_spaces_should_wrap
            ```
            """,
            evidenceMarkdown: """
            | 主张 | 来源 | 核验状态 |
            | --- | --- | --- |
            | 证据 A&B | \(doi) | 待核实 |
            """,
            referencesMarkdown: "[1] 作者甲 & 作者乙. 测试研究. DOI:\(doi)",
            figureRelativePaths: [],
            keyMetrics: []
        )

        let exported = try await exportReportSources(content)
        let markdown = exported.markdown
        let html = exported.html
        let tex = exported.tex

        XCTAssertTrue(markdown.contains("## 目录"))
        XCTAssertTrue(markdown.contains("### 1.1 方法"))
        XCTAssertTrue(markdown.contains("#### 1.1.1 子项 A"))
        XCTAssertTrue(markdown.contains("##### 1.1.1.1 更深内容"))
        XCTAssertTrue(markdown.contains("### 1.2 结果"))
        XCTAssertTrue(markdown.contains("#### 1.2.1 子项 B"))
        XCTAssertTrue(markdown.contains("更深层级的内容必须保留"))
        XCTAssertTrue(markdown.contains("result = A_B & C"))

        XCTAssertTrue(html.contains("<header class=\"report-cover\">"))
        XCTAssertTrue(html.contains("<nav id=\"toc\""))
        XCTAssertTrue(html.contains("@page{size:A4"))
        XCTAssertTrue(html.contains("@media print"))
        XCTAssertTrue(html.contains("class=\"toc-entry toc-level-3\" href=\"#body-heading-1\""))
        XCTAssertTrue(html.contains("<span class=\"heading-number\">1.1</span>方法"))
        XCTAssertTrue(html.contains("<span class=\"heading-number\">1.1.1</span>子项 A"))
        XCTAssertTrue(html.contains("&lt;风险&gt;"))
        XCTAssertTrue(html.contains("A_B"))
        XCTAssertTrue(html.contains("&amp;"))
        XCTAssertTrue(html.contains("class=\"table-wrap\""))
        XCTAssertTrue(html.contains("<thead>"))
        XCTAssertTrue(html.contains("overflow-wrap:anywhere"))
        XCTAssertTrue(html.contains("white-space:pre-wrap"))
        XCTAssertFalse(html.contains("src=\"http"))
        XCTAssertFalse(html.contains("href=\"http"))
        XCTAssertFalse(html.lowercased().contains("cdn"))

        XCTAssertTrue(tex.contains("\\begin{titlepage}"))
        XCTAssertTrue(tex.contains("\\tableofcontents"))
        XCTAssertTrue(tex.contains("\\usepackage{fancyhdr}"))
        XCTAssertTrue(tex.contains("\\usepackage{titlesec}"))
        XCTAssertTrue(tex.contains("\\usepackage{xurl}"))
        XCTAssertTrue(tex.contains("\\pagestyle{fancy}"))
        XCTAssertTrue(tex.contains("\\widowpenalty=10000"))
        XCTAssertTrue(tex.contains("\\section*{1 研究正文}"))
        XCTAssertTrue(tex.contains("\\subsection*{1.1 方法}"))
        XCTAssertTrue(tex.contains("\\subsubsection*{1.1.1 子项 A}"))
        XCTAssertTrue(tex.contains("\\numberline{1.1}方法"))
        XCTAssertFalse(tex.contains("1.1 一、"))
        XCTAssertFalse(tex.contains("1.2.1 2.1"))
        XCTAssertTrue(tex.contains("\\textless{}风险\\textgreater{}"))
        XCTAssertTrue(tex.contains("A\\_\\allowbreak{}B"))
        XCTAssertTrue(tex.contains("100\\%"))
        XCTAssertTrue(tex.contains("\\allowbreak{}"))
        XCTAssertTrue(tex.contains("\\begin{longtable}"))
        XCTAssertTrue(tex.contains("\\endfirsthead"))
        XCTAssertTrue(tex.contains("\\endhead"))
        XCTAssertTrue(tex.contains("\\dimexpr\\reporttablewidth"))
        XCTAssertTrue(tex.contains("breaklines=true"))
        XCTAssertTrue(tex.contains("very_long_identifier_without_spaces_should_wrap"))
        XCTAssertTrue(tex.contains("\\end{document}"))
    }

    func testEmptySectionsEmptyHeadingsAndHeaderOnlyTablesAreOmitted() async throws {
        let content = MissionExportContent(
            title: "空章节过滤测试",
            abstract: " \n## 摘要\n ",
            markdownBody: """
            ## 空章节

            ### 同样为空

            ---

            ## 有内容的章节

            这段研究内容必须保留。

            ## 仅空表

            | 主张 | 来源 |
            | --- | --- |
            """,
            evidenceMarkdown: """
            ## 证据矩阵

            | 主张 | 来源 | 状态 |
            | --- | --- | --- |
            """,
            referencesMarkdown: " \n ",
            figureRelativePaths: [],
            keyMetrics: []
        )

        let exported = try await exportReportSources(content)
        let markdown = exported.markdown
        let html = exported.html
        let tex = exported.tex

        XCTAssertFalse(markdown.contains("## 摘要"))
        XCTAssertFalse(markdown.contains("## 证据矩阵"))
        XCTAssertFalse(markdown.contains("## 参考文献"))
        XCTAssertFalse(markdown.contains("- 空章节"))
        XCTAssertFalse(markdown.contains("空章节\n"))
        XCTAssertFalse(markdown.contains("同样为空"))
        XCTAssertFalse(markdown.contains("仅空表"))
        XCTAssertTrue(markdown.contains("有内容的章节"))
        XCTAssertTrue(markdown.contains("这段研究内容必须保留"))

        XCTAssertFalse(html.contains("id=\"abstract\""))
        XCTAssertFalse(html.contains("id=\"evidence\""))
        XCTAssertFalse(html.contains("id=\"references\""))
        XCTAssertFalse(html.contains(">空章节<"))
        XCTAssertFalse(html.contains(">同样为空<"))
        XCTAssertFalse(html.contains(">仅空表<"))
        XCTAssertTrue(html.contains("有内容的章节"))
        XCTAssertTrue(html.contains("这段研究内容必须保留"))

        XCTAssertFalse(tex.contains("\\section*{摘要}"))
        XCTAssertFalse(tex.contains("\\section*{证据矩阵}"))
        XCTAssertFalse(tex.contains("\\section*{参考文献}"))
        XCTAssertFalse(tex.contains("\\subsection*{空章节}"))
        XCTAssertFalse(tex.contains("\\subsubsection*{空章节}"))
        XCTAssertFalse(tex.contains("同样为空"))
        XCTAssertFalse(tex.contains("仅空表"))
        XCTAssertTrue(tex.contains("有内容的章节"))
        XCTAssertTrue(tex.contains("这段研究内容必须保留"))
    }

    private func exportReportSources(
        _ content: MissionExportContent
    ) async throws -> (markdown: String, html: String, tex: String) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MissionExporterStructureTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try await MissionExporter.exportAll(
            content,
            missionDirectory: root,
            formats: ["markdown", "html", "tex"]
        )
        return (
            try String(contentsOf: root.appendingPathComponent("report/report.md"), encoding: .utf8),
            try String(contentsOf: root.appendingPathComponent("report/report.html"), encoding: .utf8),
            try String(contentsOf: root.appendingPathComponent("report/report.tex"), encoding: .utf8)
        )
    }

    private func verifyPPTX(at url: URL) throws -> (exitCode: Int32, stdout: String, stderr: String) {
        let python = FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/python3")
            ? URL(fileURLWithPath: "/opt/homebrew/bin/python3")
            : URL(fileURLWithPath: "/usr/bin/python3")
        let process = Process()
        process.executableURL = python
        process.arguments = [
            "-c",
            "import sys; from pptx import Presentation; p=Presentation(sys.argv[1]); assert len(p.slides) >= 4; assert all(s.has_notes_slide for s in p.slides); print('slides=%d' % len(p.slides))",
            url.path
        ]
        let output = Pipe()
        let error = Pipe()
        process.standardOutput = output
        process.standardError = error
        try process.run()
        let outputData = output.fileHandleForReading.readDataToEndOfFile()
        let errorData = error.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (
            process.terminationStatus,
            String(data: outputData, encoding: .utf8) ?? "",
            String(data: errorData, encoding: .utf8) ?? ""
        )
    }
}

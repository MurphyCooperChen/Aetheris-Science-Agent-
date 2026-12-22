import XCTest
@testable import ResearchOS

final class AppCommandAndWebSearchTests: XCTestCase {

    // MARK: - 一句话本地命令

    func testAppearanceCommands() {
        XCTAssertEqual(AppCommand.parse("把界面调成深色"), .setAppearance("dark"))
        XCTAssertEqual(AppCommand.parse("换成浅色模式"), .setAppearance("light"))
        XCTAssertEqual(AppCommand.parse("外观跟随系统"), .setAppearance("system"))
        XCTAssertEqual(AppCommand.parse("set dark mode"), .setAppearance("dark"))
    }

    func testNavigationCommands() {
        XCTAssertEqual(AppCommand.parse("打开画布"), .showCanvas)
        XCTAssertEqual(AppCommand.parse("回到对话"), .showChat)
        XCTAssertEqual(AppCommand.parse("打开文件"), .showFiles)
        XCTAssertEqual(AppCommand.parse("打开论文库"), .showPapers)
        XCTAssertEqual(AppCommand.parse("打开设置"), .showSettings)
        XCTAssertEqual(AppCommand.parse("隐藏侧栏"), .toggleSidebar)
    }

    func testModelCommands() {
        XCTAssertEqual(AppCommand.parse("切换到 DeepSeek Flash"), .selectModel(name: "deepseek-flash"))
        XCTAssertEqual(AppCommand.parse("模型换成 mimo"), .selectModel(name: "mimo-v2.6-flash"))
        XCTAssertEqual(AppCommand.parse("切换到 MiMo V2.6 Pro"), .selectModel(name: "mimo-v2.6-pro"))
        XCTAssertEqual(AppCommand.parse("使用 deepseek-v4-pro 模型"), .selectModel(name: "deepseek-v4-pro"))
    }

    func testProjectRenameKeepsQuotedName() {
        XCTAssertEqual(
            AppCommand.parse("把项目重命名为「化工分离设计」"),
            .renameProject(name: "化工分离设计")
        )
    }

    func testWorkflowCommands() {
        XCTAssertEqual(
            AppCommand.parse("根据这段话生成流程：先检索文献，再做数据分析"),
            .generateWorkflow(prompt: "先检索文献，再做数据分析")
        )
        XCTAssertEqual(AppCommand.parse("在画布加一步文献检索"), .addWorkflowStep(kind: "literature_search"))
    }

    func testStartResearchCommandExtractsQuestion() {
        XCTAssertEqual(
            AppCommand.parse("帮我研究锂离子电池回收的最新进展"),
            .startResearch(question: "锂离子电池回收的最新进展")
        )
        XCTAssertEqual(
            AppCommand.parse("开始研究一下化工流程优化"),
            .startResearch(question: "化工流程优化")
        )
        XCTAssertNil(AppCommand.parse("开始研究"))
    }

    func testOrdinaryResearchQuestionIsNotACommand() {
        XCTAssertNil(AppCommand.parse("锂离子电池回收目前有哪些最新进展？"))
        XCTAssertNil(AppCommand.parse("这篇论文的实验方法有什么问题？"))
        XCTAssertNil(AppCommand.parse("请把这段数据整理成表格"))
        XCTAssertNil(AppCommand.parse("帮我搜一下知网里关于化工流程的文献"))
        XCTAssertNil(AppCommand.parse("用 DeepSeek 分析这组数据并生成报告"))
    }

    // MARK: - Bing RSS 解析

    func testParsesRSSItemsAndStripsHTML() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0"><channel><title>Bing</title>
        <item>
          <title><![CDATA[化工 <b>流程</b> 设计]]></title>
          <link>https://example.com/a?x=1&amp;y=2</link>
          <description><![CDATA[摘要 &amp; 细节，<b>重要</b>]]></description>
        </item>
        <item>
          <title>不安全链接</title>
          <link>javascript:alert(1)</link>
          <description>应被丢弃</description>
        </item>
        </channel></rss>
        """
        let results = BingRSSParser.parse(data: Data(xml.utf8))
        XCTAssertEqual(results.count, 1)
        let first = try XCTUnwrap(results.first)
        XCTAssertEqual(first.title, "化工 流程 设计")
        XCTAssertEqual(first.url.absoluteString, "https://example.com/a?x=1&y=2")
        XCTAssertTrue(first.snippet.contains("摘要 & 细节"))
        XCTAssertFalse(first.snippet.contains("<b>"))
    }

    func testRejectsInvalidQuery() async {
        var client = WebSearchClient()
        client.session = URLSession(configuration: .ephemeral)
        do {
            _ = try await client.search(query: "   ")
            XCTFail("空搜索词应报错")
        } catch let error as WebSearchError {
            guard case .invalidQuery = error else {
                return XCTFail("应为 invalidQuery，实际 \(error)")
            }
        } catch {
            XCTFail("错误类型不符：\(error)")
        }
    }
}

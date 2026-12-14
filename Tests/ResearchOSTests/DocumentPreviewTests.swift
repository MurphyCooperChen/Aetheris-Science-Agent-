import XCTest
import AppKit
import PDFKit
@testable import ResearchOS

final class DocumentPreviewTests: XCTestCase {
    private var temporaryDirectory: URL!
    private var missionDirectory: URL!
    private var outsideDirectory: URL!

    override func setUpWithError() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("ResearchOS-DocumentPreview-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        temporaryDirectory = base
        missionDirectory = base.appendingPathComponent("mission", isDirectory: true)
        outsideDirectory = base.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: missionDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let temporaryDirectory {
            try? FileManager.default.removeItem(at: temporaryDirectory)
        }
        temporaryDirectory = nil
        missionDirectory = nil
        outsideDirectory = nil
    }

    // MARK: Classification

    func testFormatClassificationMatrix() {
        let cases: [(String, DocumentPreviewFormat)] = [
            ("pdf", .pdf),
            ("csv", .csv),
            ("tsv", .tsv),
            ("md", .markdown),
            ("txt", .text),
            ("json", .json),
            ("py", .sourceCode),
            ("log", .log),
            ("png", .image),
            ("jpg", .image),
            ("jpeg", .image),
            ("gif", .image),
            ("heic", .image),
            ("svg", .svg),
            ("html", .html),
            ("htm", .html),
            ("docx", .office),
            ("xlsx", .office),
            ("pptx", .office),
            ("rtf", .rtf),
            ("rtfd", .rtf),
            ("pages", .iWork),
            ("numbers", .iWork),
            ("key", .iWork),
            ("mov", .media),
            ("unknown-fixture", .unsupported)
        ]

        for (ext, expected) in cases {
            XCTAssertEqual(
                DocumentPreviewClassifier.format(forExtension: ext),
                expected,
                "Unexpected classification for .\(ext)"
            )
        }

        XCTAssertEqual(DocumentPreviewClassifier.kind(forExtension: "PDF"), .pdf)
        XCTAssertEqual(DocumentPreviewClassifier.kind(forExtension: "csv"), .table)
        XCTAssertEqual(DocumentPreviewClassifier.kind(forExtension: "json"), .text)
        XCTAssertEqual(DocumentPreviewClassifier.kind(forExtension: "png"), .image)
        XCTAssertEqual(DocumentPreviewClassifier.kind(forExtension: "html"), .html)
        XCTAssertEqual(DocumentPreviewClassifier.kind(forExtension: "docx"), .quickLook)
        XCTAssertEqual(DocumentPreviewClassifier.kind(forExtension: "unknown-fixture"), .unsupported)
    }

    func testSevenPreviewRoutesLoadExpectedPayloads() throws {
        let pdfURL = missionDirectory.appendingPathComponent("report.pdf")
        let pdfView = NSView(frame: NSRect(x: 0, y: 0, width: 120, height: 80))
        let pdfData = pdfView.dataWithPDF(inside: pdfView.bounds)
        try pdfData.write(to: pdfURL)

        let csvURL = try write("name,value\nalpha,1\n", name: "data.csv")
        let textURL = try write("# Heading\n\nselectable text\n", name: "notes.md")
        let imageURL = try makePNG(name: "pixel.png")
        let htmlURL = try write("<!doctype html><title>Local</title>", name: "report.html")
        // Empty placeholders deliberately prove routing without requiring a
        // real Word/Excel/PowerPoint fixture or invoking QuickLook.
        let officeURL = try write("", name: "placeholder.docx")
        let unsupportedURL = try write("binary", name: "artifact.unknown-fixture")

        assertReady(pdfURL) { payload in
            if case .pdf(let document) = payload {
                XCTAssertGreaterThan(document.pageCount, 0)
            } else {
                XCTFail("Expected PDF payload, got \(payload)")
            }
        }
        assertReady(csvURL) { payload in
            guard case .table(let table) = payload else {
                return XCTFail("Expected table payload")
            }
            XCTAssertEqual(table.headers, ["name", "value"])
            XCTAssertEqual(table.rows.first?.cells, ["alpha", "1"])
        }
        assertReady(textURL) { payload in
            guard case .text(let text) = payload else {
                return XCTFail("Expected text payload")
            }
            XCTAssertTrue(text.text.contains("selectable text"))
        }
        assertReady(imageURL) { payload in
            guard case .image(let image) = payload else {
                return XCTFail("Expected image payload")
            }
            XCTAssertGreaterThan(image.size.width, 0)
        }
        assertReady(htmlURL) { payload in
            guard case .web(let resolved) = payload else {
                return XCTFail("Expected restricted web payload")
            }
            XCTAssertEqual(resolved.lastPathComponent, "report.html")
        }
        assertReady(officeURL) { payload in
            guard case .quickLook = payload else {
                return XCTFail("Expected QuickLook payload")
            }
            XCTAssertEqual(
                payload.footerMessage,
                "仅文件预览，不代表 Agent 已提取正文或可引用。"
            )
        }
        assertReady(unsupportedURL) { payload in
            guard case .unsupported = payload else {
                return XCTFail("Expected unsupported payload")
            }
        }
    }

    func testOfficeAndIWorkFormatsCarryExtractionDisclaimer() throws {
        for ext in ["docx", "xlsx", "pptx", "rtf", "pages", "numbers", "key"] {
            let url = try write("", name: "placeholder.\(ext)")
            let result = DocumentPreviewLoader.load(url: url, allowedRoots: [missionDirectory])
            guard case .ready(_, let payload) = result else {
                return XCTFail("Expected validated QuickLook route for .\(ext): \(result)")
            }
            XCTAssertEqual(payload.footerMessage, "仅文件预览，不代表 Agent 已提取正文或可引用。", ext)
        }
    }

    // MARK: CSV and text limits

    func testCSVDisplaysHeaderAndOnlyFirst100DataRowsWithTruncation() throws {
        var csv = "id,value\n"
        for index in 0..<105 {
            csv += "\(index),value-\(index)\n"
        }
        let url = try write(csv, name: "large.csv")
        let result = DocumentPreviewLoader.load(url: url, allowedRoots: [missionDirectory])

        guard case .ready(_, .table(let table)) = result else {
            return XCTFail("Expected table, got \(result)")
        }
        XCTAssertEqual(table.headers, ["id", "value"])
        XCTAssertEqual(table.rows.count, 100)
        XCTAssertEqual(table.rows.first?.cells.first, "0")
        XCTAssertEqual(table.rows.last?.cells.first, "99")
        XCTAssertTrue(table.hasMoreRows)
        XCTAssertFalse(table.byteTruncated)
        XCTAssertTrue(table.truncationMessage?.contains("前 100 条数据行") == true)
    }

    func testCSVHandlesQuotedCommasNewlinesBOMAndTSV() throws {
        let csv = "\u{FEFF}name,note\n\"Smith, Jane\",\"line one\nline two\"\n"
        let csvURL = try write(csv, name: "quoted.csv")
        let csvResult = DocumentPreviewLoader.load(url: csvURL, allowedRoots: [missionDirectory])
        guard case .ready(_, .table(let csvTable)) = csvResult else {
            return XCTFail("Expected CSV table")
        }
        XCTAssertEqual(csvTable.headers.first, "name")
        XCTAssertEqual(csvTable.rows.first?.cells, ["Smith, Jane", "line one\nline two"])

        let tsvURL = try write("name\tnote\nalpha\tbeta\n", name: "data.tsv")
        let tsvResult = DocumentPreviewLoader.load(url: tsvURL, allowedRoots: [missionDirectory])
        guard case .ready(_, .table(let tsvTable)) = tsvResult else {
            return XCTFail("Expected TSV table")
        }
        XCTAssertEqual(tsvTable.headers, ["name", "note"])
        XCTAssertEqual(tsvTable.rows.first?.cells, ["alpha", "beta"])
    }

    func testCSVByteCapOnlyReadsPrefixAndReportsTruncation() throws {
        let content = "id,value\n" + (0..<500).map { "\($0),a-long-value-\($0)\n" }.joined()
        let url = try write(content, name: "byte-limited.csv")
        let limits = DocumentPreviewLimits(
            maxTableBytes: 48,
            maxFileBytes: 1_048_576
        )
        let result = DocumentPreviewLoader.load(
            url: url,
            allowedRoots: [missionDirectory],
            limits: limits
        )

        guard case .ready(_, .table(let table)) = result else {
            return XCTFail("Expected prefix table")
        }
        XCTAssertLessThanOrEqual(table.bytesRead, 48)
        XCTAssertTrue(table.byteTruncated)
        XCTAssertTrue(table.truncationMessage?.contains("其余字节未读取") == true)
    }

    func testLongTextReadsOnlyPrefixAndDoesNotExposeTail() throws {
        let prefix = String(repeating: "A", count: 128)
        let secretTail = "TAIL_MUST_NOT_BE_READ"
        let url = try write(prefix + secretTail, name: "large.log")
        let limits = DocumentPreviewLimits(
            maxTextBytes: 64,
            maxFileBytes: 1_048_576
        )
        let result = DocumentPreviewLoader.load(
            url: url,
            allowedRoots: [missionDirectory],
            limits: limits
        )

        guard case .ready(_, .text(let text)) = result else {
            return XCTFail("Expected text prefix")
        }
        XCTAssertTrue(text.wasTruncated)
        XCTAssertLessThanOrEqual(text.bytesRead, 64)
        XCTAssertFalse(text.text.contains(secretTail))
        XCTAssertTrue(text.text.hasPrefix(String(repeating: "A", count: 64)))
        XCTAssertEqual(
            DocumentPreviewPayload.text(text).footerMessage?.contains("仅显示前"),
            true
        )
    }

    func testFileAboveHardSizeLimitReturnsTooLargeInsteadOfReading() throws {
        let url = try write(String(repeating: "x", count: 512), name: "huge.txt")
        let limits = DocumentPreviewLimits(
            maxTextBytes: 64,
            maxFileBytes: 128
        )
        let result = DocumentPreviewLoader.load(
            url: url,
            allowedRoots: [missionDirectory],
            limits: limits
        )

        guard case .failure(.tooLarge(let size, let limit), let info) = result else {
            return XCTFail("Expected explicit tooLarge failure, got \(result)")
        }
        XCTAssertEqual(size, 512)
        XCTAssertEqual(limit, 128)
        XCTAssertNotNil(info)
    }

    // MARK: Path security

    func testNoAllowedRootDeniesEvenExistingFile() throws {
        let url = try write("secret", name: "notes.txt")
        XCTAssertThrowsError(try DocumentPreviewSecurity.validate(url: url, allowedRoots: [])) { error in
            XCTAssertEqual(error as? DocumentPreviewError, .noAllowedRoot)
        }
        let result = DocumentPreviewLoader.load(url: url, allowedRoots: [])
        guard case .failure(.noAllowedRoot, nil) = result else {
            return XCTFail("Expected default-deny result")
        }
    }

    func testDotDotEscapeAndAbsoluteOutsidePathAreRejectedWithoutReading() throws {
        let outsideURL = try write("OUTSIDE_SECRET", name: "outside-secret.txt", in: outsideDirectory)
        let dotDotURL = missionDirectory
            .appendingPathComponent("../outside/outside-secret.txt")
            .standardizedFileURL

        for candidate in [dotDotURL, outsideURL] {
            XCTAssertThrowsError(
                try DocumentPreviewSecurity.validate(url: candidate, allowedRoots: [missionDirectory])
            ) { error in
                XCTAssertEqual(error as? DocumentPreviewError, .outsideAllowedRoot, candidate.path)
            }
            let result = DocumentPreviewLoader.load(url: candidate, allowedRoots: [missionDirectory])
            guard case .failure(.outsideAllowedRoot, nil) = result else {
                return XCTFail("Expected outside root rejection for \(candidate.path): \(result)")
            }
        }
    }

    func testSiblingDirectoryWithRootNamePrefixIsNotContained() {
        let root = "/tmp/research/mission"
        XCTAssertTrue(DocumentPreviewSecurity.isContained(root + "/report.pdf", in: root))
        XCTAssertTrue(DocumentPreviewSecurity.isContained(root, in: root))
        XCTAssertFalse(DocumentPreviewSecurity.isContained(root + "-evil/secret.txt", in: root))
        XCTAssertFalse(DocumentPreviewSecurity.isContained("/tmp/research/mission-evil/secret.txt", in: root))
    }

    func testSymlinkReplacementPointingOutsideIsRejected() throws {
        let outsideURL = try write("OUTSIDE_SECRET", name: "secret.txt", in: outsideDirectory)
        let linkURL = missionDirectory.appendingPathComponent("replacement.txt")
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: outsideURL)

        XCTAssertThrowsError(
            try DocumentPreviewSecurity.validate(url: linkURL, allowedRoots: [missionDirectory])
        ) { error in
            XCTAssertEqual(error as? DocumentPreviewError, .outsideAllowedRoot)
        }
        let result = DocumentPreviewLoader.load(url: linkURL, allowedRoots: [missionDirectory])
        guard case .failure(.outsideAllowedRoot, nil) = result else {
            return XCTFail("Expected symlink escape rejection")
        }
    }

    func testInternalSymlinkAndNormalFileResolveInsideRoot() throws {
        let original = try write("inside", name: "original.txt")
        let link = missionDirectory.appendingPathComponent("alias.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: original)

        let validated = try DocumentPreviewSecurity.validate(url: link, allowedRoots: [missionDirectory])
        XCTAssertEqual(validated.url.standardizedFileURL, original.resolvingSymlinksInPath())

        // Toolbar actions revalidate the resolved URL. This must also work
        // when the temporary directory itself is reached through /var ->
        // /private/var or another allowed-root spelling difference.
        let revalidated = try DocumentPreviewSecurity.validate(
            url: validated.url,
            allowedRoots: [missionDirectory]
        )
        XCTAssertEqual(revalidated.url, validated.url)
    }

    func testMissingFileReturnsExplicitError() throws {
        let missing = missionDirectory.appendingPathComponent("moved-deleted.pdf")
        let result = DocumentPreviewLoader.load(url: missing, allowedRoots: [missionDirectory])
        guard case .failure(.missing, nil) = result else {
            return XCTFail("Expected missing error, got \(result)")
        }
    }

    func testInvalidAllowedRootIsRejected() throws {
        // The candidate is lexically below the invalid root; root validation
        // must fail closed before any attempt to resolve/read the candidate.
        let rootFile = try write("not a directory", name: "root-file")
        let candidate = rootFile.appendingPathComponent("notes.txt")
        XCTAssertThrowsError(
            try DocumentPreviewSecurity.validate(url: candidate, allowedRoots: [rootFile])
        ) { error in
            XCTAssertEqual(error as? DocumentPreviewError, .invalidAllowedRoot)
        }
    }

    // MARK: HTML restrictions

    func testHTMLNavigationAllowsOnlyCustomLocalScheme() throws {
        let fileURL = missionDirectory.appendingPathComponent("report with spaces.html")
        let webURL = DocumentHTMLSecurity.webURL(for: fileURL)
        XCTAssertEqual(webURL.scheme, DocumentHTMLSecurity.scheme)
        XCTAssertEqual(DocumentHTMLSecurity.fileURL(from: webURL)?.path, fileURL.path)
        XCTAssertTrue(DocumentHTMLSecurity.isAllowedNavigation(webURL))

        XCTAssertFalse(DocumentHTMLSecurity.isAllowedNavigation(URL(string: "https://example.com")!))
        XCTAssertFalse(DocumentHTMLSecurity.isAllowedNavigation(URL(string: "http://127.0.0.1:8080")!))
        XCTAssertFalse(DocumentHTMLSecurity.isAllowedNavigation(fileURL))
        XCTAssertFalse(DocumentHTMLSecurity.isAllowedNavigation(URL(string: "\(DocumentHTMLSecurity.scheme)://other/resource")!))
    }

    func testHTMLCSPDisablesScriptsRemoteConnectionsFramesAndForms() {
        let csp = DocumentHTMLSecurity.contentSecurityPolicy
        XCTAssertTrue(csp.contains("default-src 'none'"))
        XCTAssertTrue(csp.contains("script-src 'none'"))
        XCTAssertTrue(csp.contains("connect-src 'none'"))
        XCTAssertTrue(csp.contains("frame-src 'none'"))
        XCTAssertTrue(csp.contains("object-src 'none'"))
        XCTAssertTrue(csp.contains("form-action 'none'"))
        XCTAssertFalse(csp.contains("http://"))
        XCTAssertFalse(csp.contains("https://"))
    }

    func testHTMLResourceOutsideRootFailsValidation() throws {
        let outside = try write("remote-like secret", name: "secret.css", in: outsideDirectory)
        XCTAssertThrowsError(
            try DocumentPreviewSecurity.validate(url: outside, allowedRoots: [missionDirectory])
        )
    }

    // MARK: Helpers

    private func write(
        _ content: String,
        name: String,
        in directory: URL? = nil
    ) throws -> URL {
        let url = (directory ?? missionDirectory).appendingPathComponent(name)
        try Data(content.utf8).write(to: url, options: .atomic)
        return url
    }

    private func makePNG(name: String) throws -> URL {
        let pixel: [UInt8] = [255, 0, 0, 255]
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 1,
            pixelsHigh: 1,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 4,
            bitsPerPixel: 32
        )!
        memcpy(rep.bitmapData, pixel, pixel.count)
        let data = rep.representation(using: .png, properties: [:])!
        let url = missionDirectory.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func assertReady(
        _ url: URL,
        file: StaticString = #filePath,
        line: UInt = #line,
        inspect: (DocumentPreviewPayload) -> Void
    ) {
        let result = DocumentPreviewLoader.load(url: url, allowedRoots: [missionDirectory])
        guard case .ready(_, let payload) = result else {
            XCTFail("Expected ready for \(url.lastPathComponent), got \(result)", file: file, line: line)
            return
        }
        inspect(payload)
    }
}

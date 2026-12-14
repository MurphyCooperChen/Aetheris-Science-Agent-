import SwiftUI
import AppKit
import PDFKit
import QuickLookUI
import WebKit
import UniformTypeIdentifiers
import Darwin

// MARK: - Public integration API

/// Actions performed by the preview. `nil` closures use the corresponding
/// system action. All file-opening actions receive the resolved, validated URL.
struct DocumentPreviewActions {
    var openExternally: ((URL) -> Void)?
    var revealInFinder: ((URL) -> Void)?
    var copyPath: ((URL) -> Void)?

    init(
        openExternally: ((URL) -> Void)? = nil,
        revealInFinder: ((URL) -> Void)? = nil,
        copyPath: ((URL) -> Void)? = nil
    ) {
        self.openExternally = openExternally
        self.revealInFinder = revealInFinder
        self.copyPath = copyPath
    }
}

/// Byte and row limits for embedded previews. Text and delimited files show a
/// prefix when they exceed their preview budget; files above `maxFileBytes`
/// fall back to an explicit error instead of being read by this component.
struct DocumentPreviewLimits: Equatable {
    var maxTextBytes: Int
    var maxTableBytes: Int
    var maxTableRows: Int
    var maxImageBytes: Int
    var maxHTMLBytes: Int
    var maxFileBytes: Int

    init(
        maxTextBytes: Int = 1_048_576,
        maxTableBytes: Int = 2_097_152,
        maxTableRows: Int = 100,
        maxImageBytes: Int = 64 * 1_048_576,
        maxHTMLBytes: Int = 4 * 1_048_576,
        maxFileBytes: Int = 128 * 1_048_576
    ) {
        self.maxTextBytes = max(1, maxTextBytes)
        self.maxTableBytes = max(1, maxTableBytes)
        // One hundred data rows, plus the header, satisfy the FR-2 minimum.
        self.maxTableRows = min(100, max(1, maxTableRows))
        self.maxImageBytes = max(1, maxImageBytes)
        self.maxHTMLBytes = max(1, maxHTMLBytes)
        self.maxFileBytes = max(1, maxFileBytes)
    }

    static let `default` = DocumentPreviewLimits()
}

/// Reusable, read-only document preview.
///
/// Security default: an empty `allowedRoots` array denies every file. The
/// integration must pass the mission directory, workspace resource roots, or
/// another deliberately narrow directory. Both lexical normalization and the
/// resolved real path are checked, and the final file is checked again when
/// opened for prefix reading.
struct DocumentPreviewView: View {
    let url: URL?
    let allowedRoots: [URL]
    let actions: DocumentPreviewActions
    let limits: DocumentPreviewLimits
    let showsToolbar: Bool

    @State private var phase: DocumentPreviewPhase = .loading

    init(
        url: URL?,
        allowedRoots: [URL] = [],
        actions: DocumentPreviewActions = DocumentPreviewActions(),
        limits: DocumentPreviewLimits = .default,
        showsToolbar: Bool = true
    ) {
        self.url = url
        self.allowedRoots = allowedRoots
        self.actions = actions
        self.limits = limits
        self.showsToolbar = showsToolbar
    }

    /// Convenience overload for a single mission/workspace root. Passing `nil`
    /// is intentionally equivalent to no allowed root and therefore denies
    /// file access.
    init(
        url: URL?,
        allowedRoot: URL?,
        actions: DocumentPreviewActions = DocumentPreviewActions(),
        limits: DocumentPreviewLimits = .default,
        showsToolbar: Bool = true
    ) {
        self.init(
            url: url,
            allowedRoots: allowedRoot.map { [$0] } ?? [],
            actions: actions,
            limits: limits,
            showsToolbar: showsToolbar
        )
    }

    private var taskIdentity: String {
        let roots = allowedRoots.map(\.path).joined(separator: "\n")
        return [
            url?.absoluteString ?? "",
            roots,
            String(limits.maxTextBytes),
            String(limits.maxTableBytes),
            String(limits.maxTableRows),
            String(limits.maxImageBytes),
            String(limits.maxHTMLBytes),
            String(limits.maxFileBytes)
        ].joined(separator: "|")
    }

    var body: some View {
        VStack(spacing: 0) {
            if showsToolbar {
                toolbar
                Divider()
            }

            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .textBackgroundColor))

            if let footerMessage {
                Divider()
                footer(footerMessage)
            }
        }
        .task(id: taskIdentity) { await reload() }
    }

    private var toolbar: some View {
        HStack(spacing: 9) {
            Image(systemName: (url.map { DocumentPreviewClassifier.kind(for: $0) } ?? .unsupported).symbol)
                .foregroundStyle(.secondary)
                .frame(width: 20)

            Text(url?.lastPathComponent ?? "未选择文件")
                .font(.callout.weight(.medium))
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 8)

            Button("外部打开") { openExternally() }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!canOpenExternally)
                .help(canOpenExternally ? "使用系统默认 App 打开" : "文件缺失、越界或无法安全校验，不能外部打开")

            Button { revealInFinder() } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(.borderless)
            .help(validatedInfo == nil ? "文件尚未通过目录安全校验" : "在 Finder 中显示")
            .accessibilityLabel("在 Finder 中显示")
            .disabled(validatedInfo == nil)

            Button { copyPath() } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .help(validatedInfo == nil ? "文件尚未通过目录安全校验" : "复制文件路径")
            .accessibilityLabel("复制文件路径")
            .disabled(validatedInfo == nil)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 44)
        .background(.bar)
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .loading:
            ProgressView("正在校验并读取预览…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)

        case .loaded(_, let payload):
            loadedContent(payload)

        case .failed(let error, let info):
            DocumentPreviewFallback(
                url: url,
                format: url.map { DocumentPreviewClassifier.format(for: $0) } ?? .unsupported,
                info: info,
                message: error.localizedDescription,
                isError: true,
                canOpenExternally: info != nil,
                onOpen: info == nil ? nil : { openExternally() },
                onReveal: info == nil ? nil : { revealInFinder() },
                onCopy: info == nil ? nil : { copyPath() }
            )
        }
    }

    @ViewBuilder
    private func loadedContent(_ payload: DocumentPreviewPayload) -> some View {
        switch payload {
        case .pdf(let document):
            DocumentPDFPane(document: document)

        case .table(let table):
            DocumentTablePreview(table: table)

        case .text(let text):
            DocumentTextPreview(text: text.text)

        case .image(let image):
            DocumentImagePreview(image: image)

        case .web(let fileURL):
            DocumentWebPane(fileURL: fileURL, allowedRoots: allowedRoots, limits: limits)

        case .quickLook(let fileURL):
            DocumentQuickLookPreview(url: fileURL)

        case .unsupported:
            DocumentPreviewFallback(
                url: url,
                format: url.map { DocumentPreviewClassifier.format(for: $0) } ?? .unsupported,
                info: loadedInfo,
                message: "此文件类型暂不支持内嵌预览。可使用系统默认 App 打开。",
                isError: false,
                canOpenExternally: true,
                onOpen: { openExternally() },
                onReveal: { revealInFinder() },
                onCopy: { copyPath() }
            )
        }
    }

    private var loadedInfo: DocumentPreviewFileInfo? {
        if case .loaded(let info, _) = phase { return info }
        return nil
    }

    private var validatedInfo: DocumentPreviewFileInfo? {
        switch phase {
        case .loaded(let info, _):
            return info
        case .failed(_, let info):
            return info
        case .loading:
            return nil
        }
    }

    private var footerMessage: String? {
        switch phase {
        case .loaded(_, let payload):
            return payload.footerMessage
        case .failed:
            return nil
        default:
            return nil
        }
    }

    private func footer(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: "info.circle")
                .foregroundStyle(.secondary)
                .padding(.top, 1)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var canOpenExternally: Bool {
        switch phase {
        case .loaded:
            return true
        case .failed(_, let info):
            return info != nil
        case .loading:
            return false
        }
    }

    private func reload() async {
        phase = .loading
        guard let url else {
            phase = .failed(.missingURL, nil)
            return
        }

        let roots = allowedRoots
        let previewLimits = limits
        let result = await Task.detached(priority: .userInitiated) {
            DocumentPreviewLoader.load(url: url, allowedRoots: roots, limits: previewLimits)
        }.value

        guard !Task.isCancelled else { return }
        switch result {
        case .ready(let info, let payload):
            phase = .loaded(info, payload)
        case .failure(let error, let info):
            phase = .failed(error, info)
        }
    }

    private func openExternally() {
        guard let url else { return }
        let candidate = loadedInfo?.url ?? url
        do {
            // User-initiated external opening is still revalidated so a path
            // replaced after the preview was loaded cannot silently escape.
            let validated = try DocumentPreviewSecurity.validate(
                url: candidate,
                allowedRoots: allowedRoots
            )
            if let action = actions.openExternally {
                action(validated.url)
            } else {
                NSWorkspace.shared.open(validated.url)
            }
        } catch let error as DocumentPreviewError {
            phase = .failed(error, nil)
        } catch {
            phase = .failed(.unreadable(error.localizedDescription), nil)
        }
    }

    private func revalidateUserAction() -> URL? {
        guard let original = validatedInfo?.url else { return nil }
        do {
            return try DocumentPreviewSecurity.validate(url: original, allowedRoots: allowedRoots).url
        } catch {
            if let previewError = error as? DocumentPreviewError {
                phase = .failed(previewError, nil)
            }
            return nil
        }
    }

    private func revealInFinder() {
        guard let candidate = revalidateUserAction() else { return }
        if let action = actions.revealInFinder {
            action(candidate)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([candidate])
        }
    }

    private func copyPath() {
        guard let candidate = revalidateUserAction() else { return }
        if let action = actions.copyPath {
            action(candidate)
        } else {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(candidate.path, forType: .string)
        }
    }
}

// MARK: - Classification

enum DocumentPreviewKind: String, Equatable {
    case pdf
    case table
    case text
    case image
    case html
    case quickLook
    case unsupported

    var symbol: String {
        switch self {
        case .pdf: "doc.richtext"
        case .table: "tablecells"
        case .text: "doc.text"
        case .image: "photo"
        case .html: "globe"
        case .quickLook: "doc.viewfinder"
        case .unsupported: "doc"
        }
    }
}

enum DocumentPreviewFormat: String, Equatable {
    case pdf
    case csv
    case tsv
    case markdown
    case json
    case sourceCode
    case log
    case text
    case image
    case svg
    case html
    case office
    case rtf
    case iWork
    case media
    case quickLook
    case unsupported

    var kind: DocumentPreviewKind {
        switch self {
        case .pdf: .pdf
        case .csv, .tsv: .table
        case .markdown, .json, .sourceCode, .log, .text: .text
        case .image, .svg: .image
        case .html: .html
        case .office, .rtf, .iWork, .media, .quickLook: .quickLook
        case .unsupported: .unsupported
        }
    }

    var displayName: String {
        switch self {
        case .pdf: "PDF 文稿"
        case .csv: "CSV 表格"
        case .tsv: "TSV 表格"
        case .markdown: "Markdown 文稿"
        case .json: "JSON 数据"
        case .sourceCode: "源代码"
        case .log: "日志"
        case .text: "纯文本"
        case .image: "图片"
        case .svg: "SVG 图片"
        case .html: "本地 HTML"
        case .office: "Office 文档"
        case .rtf: "RTF 文稿"
        case .iWork: "iWork 文稿"
        case .media: "音视频"
        case .quickLook: "QuickLook 预览"
        case .unsupported: "未知或不支持的文件"
        }
    }
}

enum DocumentPreviewClassifier {
    static func kind(for url: URL) -> DocumentPreviewKind {
        kind(forExtension: url.pathExtension)
    }

    static func kind(forExtension pathExtension: String) -> DocumentPreviewKind {
        format(forExtension: pathExtension).kind
    }

    static func format(for url: URL) -> DocumentPreviewFormat {
        format(forExtension: url.pathExtension)
    }

    static func format(forExtension pathExtension: String) -> DocumentPreviewFormat {
        let ext = pathExtension
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: ".", with: "")

        switch ext {
        case "pdf": return .pdf
        case "csv": return .csv
        case "tsv", "tab": return .tsv
        case "md", "markdown", "mdown", "mkd": return .markdown
        case "json", "jsonl", "ndjson": return .json
        case "log": return .log
        case "txt", "text", "rst", "tex", "bib": return .text
        case "swift", "m", "mm", "h", "c", "cc", "cpp", "cxx", "hpp", "hxx",
             "rs", "go", "py", "rb", "java", "kt", "kts", "js", "jsx", "ts",
             "tsx", "css", "scss", "sass", "less", "vue", "svelte", "sh",
             "bash", "zsh", "fish", "sql", "r", "yaml", "yml", "toml", "ini",
             "cfg", "conf", "xml", "plist", "gradle", "php", "lua", "dart":
            return .sourceCode
        case "png", "jpg", "jpeg", "gif", "heic", "heif", "tif", "tiff",
             "bmp", "webp", "ico", "avif":
            return .image
        case "svg": return .svg
        case "html", "htm", "xhtml": return .html
        case "doc", "docx", "dot", "dotx", "xls", "xlsx", "xlsm", "xlsb",
             "ppt", "pptx", "pps", "ppsx", "potx", "odt", "ods", "odp":
            return .office
        case "rtf", "rtfd": return .rtf
        case "pages", "numbers", "key": return .iWork
        case "mp3", "wav", "aiff", "aac", "m4a", "flac", "mp4", "mov", "m4v",
             "avi", "mkv", "webm":
            return .media
        case "epub", "zip", "tar", "gz": return .quickLook
        default:
            break
        }

        guard let type = UTType(filenameExtension: ext) else { return .unsupported }
        if type.conforms(to: .pdf) { return .pdf }
        if type.conforms(to: .html) { return .html }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .json) { return .json }
        if type.conforms(to: .sourceCode) { return .sourceCode }
        if type.conforms(to: .plainText) { return .text }
        if type.conforms(to: .rtf) { return .rtf }
        if type.conforms(to: .spreadsheet) || type.conforms(to: .presentation) {
            return .office
        }
        if let wordProcessing = UTType("public.word-processing"),
           type.conforms(to: wordProcessing) {
            return .office
        }
        // Never fall back to `.data` for word processing: every file conforms
        // to data and would otherwise be misclassified as Office.
        if type.conforms(to: .movie) || type.conforms(to: .audio) { return .media }
        return .unsupported
    }
}

// MARK: - Path validation and bounded IO

struct DocumentPreviewFileInfo: Equatable {
    let url: URL
    let size: Int64
    let modifiedAt: Date?
    let isPackage: Bool

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    var formattedModifiedDate: String? {
        guard let modifiedAt else { return nil }
        return modifiedAt.formatted(date: .abbreviated, time: .shortened)
    }
}

enum DocumentPreviewError: LocalizedError, Equatable {
    case missingURL
    case nonFileURL
    case noAllowedRoot
    case invalidAllowedRoot
    case outsideAllowedRoot
    case missing
    case notAFile
    case packageValidationFailed
    case unreadable(String)
    case fileChanged
    case tooLarge(size: Int64, limit: Int)
    case emptyCSV
    case invalidPDF
    case invalidImage

    var errorDescription: String? {
        switch self {
        case .missingURL:
            "没有可预览的文件路径。"
        case .nonFileURL:
            "只允许预览本地文件。"
        case .noAllowedRoot:
            "未指定允许预览的目录；为保护任务文件，已拒绝读取。"
        case .invalidAllowedRoot:
            "允许预览的目录不存在或不是文件夹。"
        case .outsideAllowedRoot:
            "文件不在允许目录内，或符号链接指向了目录之外，已拒绝预览。"
        case .missing:
            "文件已移动或删除，无法预览。"
        case .notAFile:
            "该路径不是可预览的文件。"
        case .packageValidationFailed:
            "文档包中存在无法校验或越界的内容，已拒绝预览。"
        case .unreadable(let message):
            "无法读取文件：\(message)"
        case .fileChanged:
            "文件在读取前发生变化，请重新选择后再试。"
        case .tooLarge(let size, let limit):
            "文件过大（\(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))），超过内嵌读取上限 \(ByteCountFormatter.string(fromByteCount: Int64(limit), countStyle: .file))。请使用外部 App 打开。"
        case .emptyCSV:
            "表格为空或没有可识别的数据行。"
        case .invalidPDF:
            "PDF 无法解析，可能已损坏或不是有效 PDF。"
        case .invalidImage:
            "图片无法解码，可能已损坏或格式不受支持。"
        }
    }
}

struct ValidatedDocument {
    let url: URL
    let device: dev_t
    let inode: ino_t
    let size: Int64
    let modifiedAt: Date?
    let isPackage: Bool

    var fileInfo: DocumentPreviewFileInfo {
        DocumentPreviewFileInfo(
            url: url,
            size: size,
            modifiedAt: modifiedAt,
            isPackage: isPackage
        )
    }
}

enum DocumentPreviewSecurity {
    private static let packageExtensions: Set<String> = ["rtfd", "pages", "numbers", "key"]
    private static let maximumPackageEntries = 50_000

    /// Normalizes the input, checks its standardized path against every root,
    /// resolves symlinks, and checks the real path again. No ancestor directory
    /// is implicitly trusted.
    static func validate(url: URL, allowedRoots: [URL]) throws -> ValidatedDocument {
        guard url.isFileURL else { throw DocumentPreviewError.nonFileURL }
        guard !allowedRoots.isEmpty else { throw DocumentPreviewError.noAllowedRoot }

        let standardized = url.standardizedFileURL
        var resolvedRoots: [String] = []
        for root in allowedRoots {
            if let resolved = try? realpath(root.standardizedFileURL.path) {
                var rootInfo = Darwin.stat()
                if stat(resolved, &rootInfo) == 0,
                   (rootInfo.st_mode & S_IFMT) == S_IFDIR {
                    resolvedRoots.append(resolved)
                }
            }
        }
        guard !resolvedRoots.isEmpty else { throw DocumentPreviewError.invalidAllowedRoot }

        // Include both spellings of a root. On macOS, /var is commonly a
        // symlink to /private/var; a URL returned by the first validation has
        // the resolved spelling and must remain valid for user actions.
        let lexicalRoots = allowedRoots.map { $0.standardizedFileURL.path } + resolvedRoots
        guard lexicalRoots.contains(where: { isContained(standardized.path, in: $0) }) else {
            throw DocumentPreviewError.outsideAllowedRoot
        }

        let resolvedPath = try realpath(standardized.path)
        guard resolvedRoots.contains(where: { isContained(resolvedPath, in: $0) }) else {
            throw DocumentPreviewError.outsideAllowedRoot
        }

        var info = Darwin.stat()
        guard stat(resolvedPath, &info) == 0 else {
            throw DocumentPreviewError.unreadable(String(cString: strerror(errno)))
        }

        let fileType = info.st_mode & S_IFMT
        let isDirectory = fileType == S_IFDIR
        if isDirectory {
            let ext = standardized.pathExtension.lowercased()
            guard packageExtensions.contains(ext) else { throw DocumentPreviewError.notAFile }
            try validatePackage(atPath: resolvedPath, allowedRoots: resolvedRoots)
        } else {
            guard fileType == S_IFREG else { throw DocumentPreviewError.notAFile }
        }

        let modifiedAt = Date(
            timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec) +
                TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000
        )
        return ValidatedDocument(
            url: URL(fileURLWithPath: resolvedPath),
            device: info.st_dev,
            inode: info.st_ino,
            size: Int64(info.st_size),
            modifiedAt: modifiedAt,
            isPackage: isDirectory
        )
    }

    static func isContained(_ path: String, in root: String) -> Bool {
        guard !path.isEmpty, !root.isEmpty else { return false }
        let normalizedRoot: String
        if root == "/" {
            normalizedRoot = "/"
        } else if root.hasSuffix("/") {
            normalizedRoot = String(root.dropLast())
        } else {
            normalizedRoot = root
        }

        if normalizedRoot == "/" { return path.hasPrefix("/") }
        return path == normalizedRoot || path.hasPrefix(normalizedRoot + "/")
    }

    private static func realpath(_ path: String) throws -> String {
        errno = 0
        guard let result = Darwin.realpath(path, nil) else {
            if errno == ENOENT || errno == ENOTDIR {
                throw DocumentPreviewError.missing
            }
            if errno == EACCES || errno == EPERM {
                throw DocumentPreviewError.unreadable("没有访问权限")
            }
            throw DocumentPreviewError.unreadable(String(cString: strerror(errno)))
        }
        defer { free(result) }
        return String(cString: result)
    }

    private static func validatePackage(atPath path: String, allowedRoots: [String]) throws {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil) else {
            throw DocumentPreviewError.packageValidationFailed
        }

        var count = 0
        for case let item as URL in enumerator {
            count += 1
            guard count <= maximumPackageEntries else {
                throw DocumentPreviewError.packageValidationFailed
            }
            guard let resolved = try? realpath(item.path),
                  allowedRoots.contains(where: { isContained(resolved, in: $0) }) else {
                throw DocumentPreviewError.packageValidationFailed
            }
        }
    }
}

private struct PrefixReadResult {
    let data: Data
    let currentSize: Int64

    var wasTruncated: Bool { Int64(data.count) < currentSize }
}

private enum DocumentPreviewIO {
    static func readPrefix(_ document: ValidatedDocument, limit: Int) throws -> PrefixReadResult {
        guard !document.isPackage else { throw DocumentPreviewError.notAFile }
        let fd = open(document.url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else {
            if errno == ENOENT { throw DocumentPreviewError.missing }
            if errno == ELOOP { throw DocumentPreviewError.outsideAllowedRoot }
            throw DocumentPreviewError.unreadable(String(cString: strerror(errno)))
        }
        defer { close(fd) }

        var info = Darwin.stat()
        guard fstat(fd, &info) == 0 else {
            throw DocumentPreviewError.unreadable(String(cString: strerror(errno)))
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else { throw DocumentPreviewError.notAFile }
        guard info.st_dev == document.device, info.st_ino == document.inode else {
            throw DocumentPreviewError.fileChanged
        }

        // O_NOFOLLOW protects the final component; F_GETPATH also detects a
        // parent directory replaced with a symlink between realpath and open.
        var openedPathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &openedPathBuffer) != -1 else {
            throw DocumentPreviewError.fileChanged
        }
        let openedPath = String(cString: openedPathBuffer)
        guard openedPath == document.url.path else {
            throw DocumentPreviewError.outsideAllowedRoot
        }

        let byteLimit = max(0, limit)
        var data = Data()
        data.reserveCapacity(min(byteLimit, 64 * 1024))
        var buffer = [UInt8](repeating: 0, count: 32 * 1024)

        while data.count < byteLimit {
            let wanted = min(buffer.count, byteLimit - data.count)
            let bytesRead = read(fd, &buffer, wanted)
            if bytesRead > 0 {
                data.append(buffer, count: bytesRead)
            } else if bytesRead == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                throw DocumentPreviewError.unreadable(String(cString: strerror(errno)))
            }
        }
        return PrefixReadResult(data: data, currentSize: Int64(info.st_size))
    }
}

// MARK: - Loading and bounded parsing

struct DocumentTextContent: Equatable {
    let text: String
    let bytesRead: Int
    let fileSize: Int64
    let wasTruncated: Bool
}

struct DocumentPreviewTableRow: Identifiable, Equatable {
    let id: Int
    let cells: [String]
}

struct DocumentPreviewTable: Equatable {
    let headers: [String]
    let rows: [DocumentPreviewTableRow]
    let hasMoreRows: Bool
    let byteTruncated: Bool
    let bytesRead: Int
    let fileSize: Int64

    var truncationMessage: String? {
        var messages: [String] = []
        if hasMoreRows {
            messages.append("仅显示表头及前 \(rows.count) 条数据行，后续记录未展开。")
        }
        if byteTruncated {
            messages.append("表格超过读取上限，仅解析已读取的 \(ByteCountFormatter.string(fromByteCount: Int64(bytesRead), countStyle: .file))，其余字节未读取。")
        }
        return messages.isEmpty ? nil : messages.joined(separator: " ")
    }
}

enum DocumentPreviewPayload {
    case pdf(PDFDocument)
    case table(DocumentPreviewTable)
    case text(DocumentTextContent)
    case image(NSImage)
    case web(URL)
    case quickLook(URL)
    case unsupported

    var footerMessage: String? {
        switch self {
        case .table(let table):
            return table.truncationMessage
        case .text(let content) where content.wasTruncated:
            return "文本超过预览上限，仅显示前 \(ByteCountFormatter.string(fromByteCount: Int64(content.bytesRead), countStyle: .file))；完整文件仍可通过外部 App 打开。"
        case .quickLook:
            return "仅文件预览，不代表 Agent 已提取正文或可引用。"
        default:
            return nil
        }
    }
}

private enum DocumentPreviewPhase {
    case loading
    case loaded(DocumentPreviewFileInfo, DocumentPreviewPayload)
    case failed(DocumentPreviewError, DocumentPreviewFileInfo?)
}

enum DocumentPreviewLoadResult {
    case ready(DocumentPreviewFileInfo, DocumentPreviewPayload)
    case failure(DocumentPreviewError, DocumentPreviewFileInfo?)
}

enum DocumentPreviewLoader {
    static func load(
        url: URL,
        allowedRoots: [URL],
        limits: DocumentPreviewLimits = .default
    ) -> DocumentPreviewLoadResult {
        let kind = DocumentPreviewClassifier.kind(for: url)
        let validated: ValidatedDocument
        do {
            validated = try DocumentPreviewSecurity.validate(url: url, allowedRoots: allowedRoots)
        } catch let error as DocumentPreviewError {
            return .failure(error, nil)
        } catch {
            return .failure(.unreadable(error.localizedDescription), nil)
        }

        let info = validated.fileInfo
        do {
            switch kind {
            case .unsupported:
                return .ready(info, .unsupported)

            case .quickLook:
                if validated.size > limits.maxFileBytes {
                    throw DocumentPreviewError.tooLarge(size: validated.size, limit: limits.maxFileBytes)
                }
                return .ready(info, .quickLook(validated.url))

            case .pdf:
                if validated.size > limits.maxFileBytes {
                    throw DocumentPreviewError.tooLarge(size: validated.size, limit: limits.maxFileBytes)
                }
                let result = try DocumentPreviewIO.readPrefix(validated, limit: limits.maxFileBytes)
                guard let document = PDFDocument(data: result.data) else {
                    throw DocumentPreviewError.invalidPDF
                }
                return .ready(info, .pdf(document))

            case .text:
                if validated.size > limits.maxFileBytes {
                    throw DocumentPreviewError.tooLarge(size: validated.size, limit: limits.maxFileBytes)
                }
                let result = try DocumentPreviewIO.readPrefix(validated, limit: limits.maxTextBytes)
                let text = DocumentPreviewTextDecoder.decode(result.data, truncated: result.wasTruncated)
                return .ready(info, .text(DocumentTextContent(
                    text: text,
                    bytesRead: result.data.count,
                    fileSize: result.currentSize,
                    wasTruncated: result.wasTruncated
                )))

            case .table:
                if validated.size > limits.maxFileBytes {
                    throw DocumentPreviewError.tooLarge(size: validated.size, limit: limits.maxFileBytes)
                }
                let result = try DocumentPreviewIO.readPrefix(validated, limit: limits.maxTableBytes)
                let delimiter = DocumentPreviewCSV.delimiter(for: url.pathExtension, data: result.data)
                let table = DocumentPreviewCSV.parse(
                    data: result.data,
                    delimiter: delimiter,
                    maxDataRows: limits.maxTableRows,
                    byteTruncated: result.wasTruncated,
                    fileSize: result.currentSize
                )
                guard !table.headers.isEmpty else { throw DocumentPreviewError.emptyCSV }
                return .ready(info, .table(table))

            case .image:
                if url.pathExtension.lowercased() == "svg" {
                    if validated.size > limits.maxHTMLBytes {
                        throw DocumentPreviewError.tooLarge(size: validated.size, limit: limits.maxHTMLBytes)
                    }
                    return .ready(info, .web(validated.url))
                }
                if validated.size > limits.maxImageBytes {
                    throw DocumentPreviewError.tooLarge(size: validated.size, limit: limits.maxImageBytes)
                }
                let result = try DocumentPreviewIO.readPrefix(validated, limit: limits.maxImageBytes)
                guard let image = NSImage(data: result.data) else {
                    throw DocumentPreviewError.invalidImage
                }
                return .ready(info, .image(image))

            case .html:
                if validated.size > limits.maxHTMLBytes {
                    throw DocumentPreviewError.tooLarge(size: validated.size, limit: limits.maxHTMLBytes)
                }
                return .ready(info, .web(validated.url))
            }
        } catch let error as DocumentPreviewError {
            return .failure(error, info)
        } catch {
            return .failure(.unreadable(error.localizedDescription), info)
        }
    }
}

enum DocumentPreviewTextDecoder {
    static func decode(_ data: Data, truncated: Bool) -> String {
        if let decoded = validUTF8Prefix(data, allowTrailingIncomplete: truncated) {
            return decoded
        }

        let gbEncoding = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
        if let decoded = String(data: data, encoding: String.Encoding(rawValue: gbEncoding)) {
            return decoded
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func validUTF8Prefix(_ data: Data, allowTrailingIncomplete: Bool) -> String? {
        if let text = String(data: data, encoding: .utf8) { return text }
        guard allowTrailingIncomplete, !data.isEmpty else { return nil }
        // A byte cap can cut through one UTF-8 sequence. Try only the final
        // three bytes rather than weakening validation for the whole file.
        for removed in 1...min(3, data.count - 1) {
            let prefix = data.prefix(data.count - removed)
            if let text = String(data: prefix, encoding: .utf8) { return text }
        }
        return nil
    }
}

enum DocumentPreviewCSV {
    static func delimiter(for pathExtension: String, data: Data) -> UInt8 {
        let ext = pathExtension.lowercased()
        if ext == "tsv" || ext == "tab" { return 9 }

        let firstLine = data.prefix(8_192).prefix { $0 != 10 && $0 != 13 }
        var comma = 0
        var semicolon = 0
        var tab = 0
        for byte in firstLine {
            switch byte {
            case 44: comma += 1
            case 59: semicolon += 1
            case 9: tab += 1
            default: break
            }
        }
        if tab > max(comma, semicolon) { return 9 }
        return semicolon > comma ? 59 : 44
    }

    static func parse(
        data: Data,
        delimiter: UInt8,
        maxDataRows: Int,
        byteTruncated: Bool = false,
        fileSize: Int64 = 0
    ) -> DocumentPreviewTable {
        let rowLimit = min(100, max(1, maxDataRows))
        // Keep one extra record to prove that more rows exist.
        let maximumRecords = rowLimit + 2
        let bytes = [UInt8](data)
        var records: [[String]] = []
        var row: [Data] = []
        var field = Data()
        var inQuotes = false
        var index = 0

        func finishRecord() {
            row.append(field)
            field = Data()
            let decoded = row.map { value -> String in
                String(data: value, encoding: .utf8) ?? String(decoding: value, as: UTF8.self)
            }
            row = []
            if decoded.contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                records.append(decoded)
            }
        }

        while index < bytes.count {
            let byte = bytes[index]
            if inQuotes {
                if byte == 34 {
                    if index + 1 < bytes.count, bytes[index + 1] == 34 {
                        field.append(34)
                        index += 2
                        continue
                    }
                    inQuotes = false
                } else {
                    field.append(byte)
                }
                index += 1
                continue
            }

            switch byte {
            case 34 where field.isEmpty:
                inQuotes = true
                index += 1
            case delimiter:
                row.append(field)
                field = Data()
                index += 1
            case 10, 13:
                finishRecord()
                if byte == 13, index + 1 < bytes.count, bytes[index + 1] == 10 {
                    index += 2
                } else {
                    index += 1
                }
            default:
                field.append(byte)
                index += 1
            }

            if records.count >= maximumRecords { break }
        }

        if records.count < maximumRecords, !field.isEmpty || !row.isEmpty {
            finishRecord()
        }

        guard let rawHeaders = records.first else {
            return DocumentPreviewTable(
                headers: [],
                rows: [],
                hasMoreRows: false,
                byteTruncated: byteTruncated,
                bytesRead: data.count,
                fileSize: fileSize
            )
        }

        let headers = rawHeaders.enumerated().map { index, value in
            var trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if index == 0, trimmed.hasPrefix("\u{FEFF}") {
                trimmed.removeFirst()
                trimmed = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return trimmed.isEmpty ? "列 \(index + 1)" : trimmed
        }
        let candidateRows = records.dropFirst().prefix(rowLimit)
        let rows = candidateRows.enumerated().map { rowIndex, values in
            DocumentPreviewTableRow(
                id: rowIndex,
                cells: (0..<headers.count).map { columnIndex in
                    guard columnIndex < values.count else { return "" }
                    return values[columnIndex].trimmingCharacters(in: .whitespacesAndNewlines)
                }
            )
        }
        let hasMoreRows = records.count > candidateRows.count + 1
        return DocumentPreviewTable(
            headers: headers,
            rows: rows,
            hasMoreRows: hasMoreRows,
            byteTruncated: byteTruncated,
            bytesRead: data.count,
            fileSize: fileSize
        )
    }
}

// MARK: - SwiftUI rendering

private struct DocumentTextPreview: View {
    let text: String

    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            Text(text.isEmpty ? "空文件" : text)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
        }
        .background(Color(nsColor: .textBackgroundColor))
    }
}

private struct DocumentTablePreview: View {
    let table: DocumentPreviewTable

    private let rowWidth: CGFloat = 190
    private let numberWidth: CGFloat = 46

    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 0) {
                    Text("#")
                        .frame(width: numberWidth - 12, alignment: .trailing)
                        .padding(.trailing, 12)
                    ForEach(Array(table.headers.enumerated()), id: \.offset) { _, header in
                        Text(header)
                            .frame(width: rowWidth, alignment: .leading)
                            .padding(.horizontal, 10)
                    }
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.10))

                ForEach(table.rows) { row in
                    HStack(alignment: .top, spacing: 0) {
                        Text("\(row.id + 1)")
                            .foregroundStyle(.tertiary)
                            .frame(width: numberWidth - 12, alignment: .trailing)
                            .padding(.trailing, 12)

                        ForEach(Array(table.headers.enumerated()), id: \.offset) { column, _ in
                            let value = column < row.cells.count ? row.cells[column] : ""
                            Text(value)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .help(value)
                                .frame(width: rowWidth, alignment: .leading)
                                .padding(.horizontal, 10)
                        }
                    }
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(.vertical, 6)
                    .background(row.id.isMultiple(of: 2) ? Color.primary.opacity(0.025) : .clear)

                    Divider().opacity(0.35)
                }
            }
            .padding(.bottom, 12)
        }
        .background(Color(nsColor: .textBackgroundColor))
    }
}

private struct DocumentImagePreview: NSViewRepresentable {
    let image: NSImage

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.imageScaling = .scaleProportionallyUpOrDown
        view.imageAlignment = .alignCenter
        view.imageFrameStyle = .none
        view.animates = true
        view.allowsCutCopyPaste = false
        view.isEditable = false
        view.image = image
        return view
    }

    func updateNSView(_ nsView: NSImageView, context: Context) {
        if nsView.image !== image { nsView.image = image }
    }
}

private final class PDFViewBridge {
    weak var view: PDFView?

    func zoomIn() {
        guard let view else { return }
        view.scaleFactor = min(8.0, view.scaleFactor * 1.25)
    }

    func zoomOut() {
        guard let view else { return }
        view.scaleFactor = max(0.25, view.scaleFactor / 1.25)
    }

    func fit() {
        guard let view else { return }
        view.autoScales = true
        view.scaleFactor = view.scaleFactorForSizeToFit
    }

    func previousPage() {
        guard let view, let document = view.document, let current = view.currentPage else { return }
        let index = document.index(for: current)
        guard index > 0, let page = document.page(at: index - 1) else { return }
        view.go(to: page)
    }

    func nextPage() {
        guard let view, let document = view.document, let current = view.currentPage else { return }
        let index = document.index(for: current)
        guard index + 1 < document.pageCount, let page = document.page(at: index + 1) else { return }
        view.go(to: page)
    }
}

private struct DocumentPDFPane: View {
    let document: PDFDocument
    @State private var pageNumber = 1
    @State private var pageCount = 1
    @State private var bridge = PDFViewBridge()

    var body: some View {
        VStack(spacing: 0) {
            DocumentPDFKitView(
                document: document,
                bridge: bridge,
                pageNumber: $pageNumber,
                pageCount: $pageCount
            )

            Divider()
            HStack(spacing: 10) {
                Button { bridge.previousPage() } label: { Image(systemName: "chevron.up") }
                    .help("上一页")
                    .accessibilityLabel("PDF 上一页")
                Text("\(pageNumber) / \(pageCount)")
                    .font(.caption.monospacedDigit())
                    .frame(minWidth: 58)
                Button { bridge.nextPage() } label: { Image(systemName: "chevron.down") }
                    .help("下一页")
                    .accessibilityLabel("PDF 下一页")

                Divider().frame(height: 16)

                Button { bridge.zoomOut() } label: { Image(systemName: "minus.magnifyingglass") }
                    .help("缩小")
                    .accessibilityLabel("PDF 缩小")
                Button { bridge.zoomIn() } label: { Image(systemName: "plus.magnifyingglass") }
                    .help("放大")
                    .accessibilityLabel("PDF 放大")
                Button("适应窗口") { bridge.fit() }
                    .buttonStyle(.borderless)
                    .font(.caption)
                Spacer()
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(.bar)
        }
        .onAppear { pageCount = max(1, document.pageCount) }
    }
}

private struct DocumentPDFKitView: NSViewRepresentable {
    let document: PDFDocument
    let bridge: PDFViewBridge
    @Binding var pageNumber: Int
    @Binding var pageCount: Int

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.backgroundColor = .textBackgroundColor
        view.document = document
        bridge.view = view
        context.coordinator.observe(view)
        DispatchQueue.main.async { context.coordinator.syncPage() }
        return view
    }

    func updateNSView(_ pdfView: PDFView, context: Context) {
        context.coordinator.parent = self
        if pdfView.document !== document {
            pdfView.document = document
            DispatchQueue.main.async { context.coordinator.syncPage() }
        }
        bridge.view = pdfView
    }

    static func dismantleNSView(_ nsView: PDFView, coordinator: Coordinator) {
        coordinator.stopObserving()
    }

    final class Coordinator: NSObject {
        var parent: DocumentPDFKitView
        private var observers: [NSObjectProtocol] = []

        init(parent: DocumentPDFKitView) { self.parent = parent }

        func observe(_ view: PDFView) {
            stopObserving()
            let center = NotificationCenter.default
            observers = [
                center.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) { [weak self] _ in
                    self?.syncPage()
                },
                center.addObserver(forName: .PDFViewDocumentChanged, object: view, queue: .main) { [weak self] _ in
                    self?.syncPage()
                }
            ]
        }

        func stopObserving() {
            observers.forEach { NotificationCenter.default.removeObserver($0) }
            observers.removeAll()
        }

        func syncPage() {
            guard let view = parent.bridge.view else { return }
            let count = max(1, view.document?.pageCount ?? 1)
            let page: Int
            if let current = view.currentPage, let document = view.document {
                page = document.index(for: current) + 1
            } else {
                page = 1
            }
            parent.pageCount = count
            parent.pageNumber = min(count, max(1, page))
        }
    }
}

private struct DocumentQuickLookPreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        if let view = QLPreviewView(frame: .zero, style: .normal) {
            view.shouldCloseWithWindow = false
            view.autostarts = false
            view.previewItem = DocumentQuickLookItem(url: url)
            return view
        }
        // The initializer is imported as optional on some macOS SDKs. A
        // zero-size valid instance is preferable to trapping; updateNSView
        // can still attach the item after AppKit lays the view out.
        let fallback = QLPreviewView(frame: .zero) ?? QLPreviewView()
        fallback.previewItem = DocumentQuickLookItem(url: url)
        return fallback
    }

    func updateNSView(_ previewView: QLPreviewView, context: Context) {
        if (previewView.previewItem as? DocumentQuickLookItem)?.url != url {
            previewView.previewItem = DocumentQuickLookItem(url: url)
        }
    }

    static func dismantleNSView(_ previewView: QLPreviewView, coordinator: ()) {
        previewView.previewItem = nil
        previewView.close()
    }
}

private final class DocumentQuickLookItem: NSObject, QLPreviewItem {
    let url: URL

    init(url: URL) { self.url = url }

    var previewItemURL: URL? { url }
    var previewItemTitle: String? { url.lastPathComponent }
}

private struct DocumentPreviewFallback: View {
    let url: URL?
    let format: DocumentPreviewFormat
    let info: DocumentPreviewFileInfo?
    let message: String
    let isError: Bool
    let canOpenExternally: Bool
    let onOpen: (() -> Void)?
    let onReveal: (() -> Void)?
    let onCopy: (() -> Void)?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top, spacing: 18) {
                    Image(systemName: isError ? "exclamationmark.triangle" : format.kind.symbol)
                        .font(.system(size: 46, weight: .light))
                        .foregroundStyle(isError ? Color.orange : Color.secondary)
                        .frame(width: 72, height: 72)

                    VStack(alignment: .leading, spacing: 6) {
                        Text(url?.lastPathComponent ?? "未选择文件")
                            .font(.title3.weight(.semibold))
                            .lineLimit(3)
                        Text(format.displayName)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Text(message)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                HStack(spacing: 10) {
                    if let onOpen, canOpenExternally {
                        Button("使用系统默认 App 打开", action: onOpen)
                            .buttonStyle(.borderedProminent)
                    }
                    if let onReveal {
                        Button("在 Finder 显示", action: onReveal)
                            .buttonStyle(.bordered)
                    }
                    if let onCopy {
                        Button("复制路径", action: onCopy)
                            .buttonStyle(.bordered)
                    }
                }

                Divider()

                LazyVGrid(
                    columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                    alignment: .leading,
                    spacing: 14
                ) {
                    metadataField("位置", info?.url.path ?? url?.path)
                    metadataField("大小", info?.formattedSize)
                    metadataField("修改时间", info?.formattedModifiedDate)
                    if info?.isPackage == true {
                        metadataField("类型", "文档包")
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func metadataField(_ label: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text(label)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.caption)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

// MARK: - Restricted local HTML / SVG

enum DocumentHTMLSecurity {
    static let scheme = "researchos-local-preview"
    static let host = "allowed-file"

    static let contentSecurityPolicy = [
        "default-src 'none'",
        "img-src 'self' data:",
        "style-src 'self' 'unsafe-inline'",
        "font-src 'self' data:",
        "media-src 'self' data:",
        "script-src 'none'",
        "connect-src 'none'",
        "frame-src 'none'",
        "object-src 'none'",
        "base-uri 'none'",
        "form-action 'none'"
    ].joined(separator: "; ")

    static func webURL(for fileURL: URL) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.path = fileURL.standardizedFileURL.path
        return components.url ?? URL(string: "\(scheme)://\(host)/")!
    }

    static func fileURL(from webURL: URL) -> URL? {
        guard webURL.scheme == scheme, webURL.host == host else { return nil }
        return URL(fileURLWithPath: webURL.path)
    }

    static func isAllowedNavigation(_ url: URL) -> Bool {
        url.scheme == scheme && url.host == host
    }
}

private struct DocumentWebPane: View {
    let fileURL: URL
    let allowedRoots: [URL]
    let limits: DocumentPreviewLimits
    @State private var navigationMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            DocumentWebView(
                fileURL: fileURL,
                allowedRoots: allowedRoots,
                limits: limits,
                navigationMessage: $navigationMessage
            )
            if let navigationMessage {
                Divider()
                HStack(spacing: 7) {
                    Image(systemName: "hand.raised")
                    Text(navigationMessage)
                        .font(.caption)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("关闭提示") { self.navigationMessage = nil }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(.bar)
            }
        }
    }
}

private struct DocumentWebView: NSViewRepresentable {
    let fileURL: URL
    let allowedRoots: [URL]
    let limits: DocumentPreviewLimits
    @Binding var navigationMessage: String?

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.suppressesIncrementalRendering = false
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.allowsAirPlayForMediaPlayback = false

        let handler = DocumentPreviewSchemeHandler(allowedRoots: allowedRoots, limits: limits)
        configuration.setURLSchemeHandler(handler, forURLScheme: DocumentHTMLSecurity.scheme)
        context.coordinator.schemeHandler = handler

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsLinkPreview = false
        // Unstyled HTML uses the system light document canvas and black text.
        // A transparent/dark WebKit background makes that default text
        // unreadable in dark mode; page CSS remains authoritative.
        webView.setValue(true, forKey: "drawsBackground")
        webView.underPageBackgroundColor = .white
        context.coordinator.loadedURL = fileURL
        webView.load(URLRequest(url: DocumentHTMLSecurity.webURL(for: fileURL)))
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.schemeHandler?.allowedRoots = allowedRoots
        if context.coordinator.loadedURL != fileURL {
            context.coordinator.loadedURL = fileURL
            navigationMessage = nil
            webView.load(URLRequest(url: DocumentHTMLSecurity.webURL(for: fileURL)))
        }
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        coordinator.schemeHandler = nil
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var parent: DocumentWebView
        var schemeHandler: DocumentPreviewSchemeHandler?
        var loadedURL: URL?

        init(parent: DocumentWebView) { self.parent = parent }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url,
                  DocumentHTMLSecurity.isAllowedNavigation(url) else {
                parent.navigationMessage = "已阻止远程或越界导航；仅允许访问允许目录内的本地资源。"
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse,
            decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
        ) {
            guard let url = navigationResponse.response.url,
                  DocumentHTMLSecurity.isAllowedNavigation(url) else {
                parent.navigationMessage = "已阻止远程资源响应。"
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            parent.navigationMessage = "已阻止 HTML 打开新窗口或远程页面。"
            return nil
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            parent.navigationMessage = "本地页面加载失败：\(error.localizedDescription)"
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: Error
        ) {
            // Cancelled remote navigations already have a clearer message.
            if (error as NSError).code != NSURLErrorCancelled {
                parent.navigationMessage = "本地页面加载失败：\(error.localizedDescription)"
            }
        }
    }
}

private final class DocumentPreviewSchemeHandler: NSObject, WKURLSchemeHandler {
    var allowedRoots: [URL]
    let limits: DocumentPreviewLimits
    private let queue = DispatchQueue(label: "com.researchos.preview-resources", qos: .userInitiated)
    private let lock = NSLock()
    private var cancelledTasks = Set<ObjectIdentifier>()

    init(allowedRoots: [URL], limits: DocumentPreviewLimits) {
        self.allowedRoots = allowedRoots
        self.limits = limits
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let requestURL = urlSchemeTask.request.url,
              DocumentHTMLSecurity.isAllowedNavigation(requestURL),
              let fileURL = DocumentHTMLSecurity.fileURL(from: requestURL) else {
            fail(urlSchemeTask, error: DocumentPreviewError.outsideAllowedRoot)
            return
        }

        let roots = allowedRoots
        let previewLimits = limits
        queue.async { [weak self] in
            guard let self else { return }
            do {
                let validated = try DocumentPreviewSecurity.validate(url: fileURL, allowedRoots: roots)
                let ext = validated.url.pathExtension.lowercased()
                let limit: Int
                if ["html", "htm", "xhtml", "svg"].contains(ext) {
                    limit = min(previewLimits.maxHTMLBytes, previewLimits.maxFileBytes)
                } else if ["css", "js", "json", "txt"].contains(ext) {
                    limit = min(previewLimits.maxTextBytes, previewLimits.maxFileBytes)
                } else {
                    limit = min(previewLimits.maxImageBytes, previewLimits.maxFileBytes)
                }
                guard validated.size <= limit else {
                    throw DocumentPreviewError.tooLarge(size: validated.size, limit: limit)
                }
                let result = try DocumentPreviewIO.readPrefix(validated, limit: limit)
                let data = result.data
                let mimeType = Self.mimeType(for: ext)
                var headers = [
                    "Content-Type": mimeType,
                    "Content-Length": String(data.count),
                    "Cache-Control": "no-store"
                ]
                if ["html", "htm", "xhtml", "svg"].contains(ext) {
                    headers["Content-Security-Policy"] = DocumentHTMLSecurity.contentSecurityPolicy
                }
                guard let response = HTTPURLResponse(
                    url: requestURL,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: headers
                ) else {
                    throw DocumentPreviewError.unreadable("无法构造本地资源响应")
                }
                self.send(urlSchemeTask) {
                    urlSchemeTask.didReceive(response)
                    urlSchemeTask.didReceive(data)
                    urlSchemeTask.didFinish()
                }
            } catch {
                self.send(urlSchemeTask) {
                    urlSchemeTask.didFailWithError(error)
                }
            }
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        lock.lock()
        cancelledTasks.insert(ObjectIdentifier(urlSchemeTask as AnyObject))
        lock.unlock()
    }

    private func send(_ task: WKURLSchemeTask, block: @escaping () -> Void) {
        let identifier = ObjectIdentifier(task as AnyObject)
        lock.lock()
        let cancelled = cancelledTasks.contains(identifier)
        lock.unlock()
        guard !cancelled else { return }
        DispatchQueue.main.async {
            self.lock.lock()
            let stillActive = !self.cancelledTasks.contains(identifier)
            self.lock.unlock()
            if stillActive { block() }
        }
    }

    private func fail(_ task: WKURLSchemeTask, error: Error) {
        send(task) { task.didFailWithError(error) }
    }

    private static func mimeType(for ext: String) -> String {
        switch ext {
        case "html", "htm", "xhtml": return "text/html; charset=utf-8"
        case "svg": return "image/svg+xml"
        case "css": return "text/css; charset=utf-8"
        case "js": return "text/javascript; charset=utf-8"
        case "json": return "application/json; charset=utf-8"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "heic": return "image/heic"
        case "heif": return "image/heif"
        case "tif", "tiff": return "image/tiff"
        case "bmp": return "image/bmp"
        case "ico": return "image/x-icon"
        case "avif": return "image/avif"
        case "woff": return "font/woff"
        case "woff2": return "font/woff2"
        case "ttf": return "font/ttf"
        case "otf": return "font/otf"
        default:
            if let type = UTType(filenameExtension: ext), let mime = type.preferredMIMEType {
                return mime
            }
            return "application/octet-stream"
        }
    }
}

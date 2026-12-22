import SwiftUI
import AppKit

struct MissionFileBrowserView: View {
    let root: URL
    let mission: ResearchMission?
    let store: MissionStore?
    var onOpenArtifact: ((MissionArtifact, URL) -> Void)?

    @State private var mode: Mode = .artifacts
    @State private var snapshot = MissionFileBrowserSnapshot()
    @State private var query = ""
    @State private var category: MissionArtifactCategory?
    @State private var selectedURL: URL?
    @State private var copiedFeedback: String?
    @State private var showingCleanup = false
    @State private var cleanupCandidates: [String] = []
    @State private var cleanupConfirmed = false

    enum Mode: String, CaseIterable {
        case artifacts = "产物"
        case files = "全部文件"
    }

    private var artifacts: [MissionArtifact] {
        guard let mission else { return [] }
        var values = mission.artifacts
        if let category { values = values.filter { $0.category == category } }
        if !query.isEmpty {
            values = values.filter {
                $0.name.localizedCaseInsensitiveContains(query)
                    || $0.relativePath.localizedCaseInsensitiveContains(query)
                    || $0.category.title.localizedCaseInsensitiveContains(query)
            }
        }
        return MissionArtifactLibrary.sort(values)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                if selectedURL != nil {
                    Button {
                        withAnimation(.easeOut(duration: 0.12)) { selectedURL = nil }
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .buttonStyle(.plain)
                    .help("返回文件列表")
                }
                Picker("", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 150)
                Spacer()
                if mode == .files, !cleanupCandidates.isEmpty {
                    Button("清理临时文件") { showingCleanup = true }
                        .font(.system(size: 9))
                        .help("只预览并删除 tmp/.tmp 下的临时锁文件")
                }
                Button { reload() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.plain)
                    .help("刷新文件")
            }
            .padding(.horizontal, 12)
            .frame(height: 38)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 9)).foregroundStyle(CodexTheme.tertiary)
                TextField(mode == .artifacts ? "搜索产物名称、路径或类型" : "搜索全部文件", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 10))
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).font(.system(size: 9)).foregroundStyle(CodexTheme.tertiary)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(CodexTheme.input, in: RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).stroke(CodexTheme.border) }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            if let selectedURL {
                previewPane(url: selectedURL)
            } else if mode == .artifacts {
                categoryFilter
                artifactList
            } else {
                fileList
            }
        }
        .onAppear { reload() }
        .sheet(isPresented: $showingCleanup) {
            VStack(alignment: .leading, spacing: 12) {
                Text("清理本任务的临时文件？")
                    .font(.system(size: 15, weight: .semibold))
                Text("仅下列 tmp/.tmp 目录中的 .tmp/.temp/.lock 文件会被删除；报告、原始数据、证据、代码和用户修改不在候选范围内。删除后不可恢复。")
                    .font(.system(size: 10))
                    .foregroundStyle(CodexTheme.secondary)
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(cleanupCandidates, id: \.self) { path in
                            Text(path).font(.system(size: 9, design: .monospaced))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 150)
                .padding(8)
                .background(CodexTheme.input, in: RoundedRectangle(cornerRadius: 7))
                Toggle("我确认只删除上面列出的临时文件", isOn: $cleanupConfirmed)
                    .font(.system(size: 10))
                HStack {
                    Spacer()
                    Button("取消") { showingCleanup = false }
                        .keyboardShortcut(.cancelAction)
                    Button("删除 \(cleanupCandidates.count) 个临时文件", role: .destructive) {
                        deleteCleanupCandidates()
                    }
                    .disabled(!cleanupConfirmed)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)
            .frame(width: 520)
        }
        .onChange(of: root) { _, _ in
            selectedURL = nil
            reload()
        }
    }

    private func previewPane(url: URL) -> some View {
        DocumentPreviewView(
            url: url,
            allowedRoot: root,
            actions: DocumentPreviewActions(
                openExternally: { NSWorkspace.shared.open($0) },
                revealInFinder: { NSWorkspace.shared.activateFileViewerSelecting([$0]) },
                copyPath: { url in
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url.path, forType: .string)
                    copiedFeedback = "已复制 \(url.lastPathComponent)"
                }
            )
        )
    }

    private var categoryFilter: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                filterChip(title: "全部", selected: category == nil) { category = nil }
                ForEach(MissionArtifactCategory.allCases) { item in
                    if let mission, mission.artifacts.contains(where: { $0.category == item }) {
                        filterChip(title: item.title, selected: category == item) {
                            category = category == item ? nil : item
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
    }

    private func filterChip(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 8.5))
                .padding(.horizontal, 7).frame(height: 22)
                .foregroundStyle(selected ? CodexTheme.text : CodexTheme.secondary)
                .background(selected ? CodexTheme.selected : CodexTheme.faintFill, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var artifactList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                if artifacts.isEmpty {
                    empty("暂无匹配产物", detail: "任务生成并登记的报告、证据、数据、幻灯片和审计文件会显示在这里。")
                }
                ForEach(MissionArtifactLibrary.grouped(artifacts), id: \.category) { group in
                    Text(group.category.title)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(CodexTheme.tertiary)
                        .padding(.top, 5)
                    ForEach(group.items) { artifact in
                        artifactRow(artifact)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 16)
        }
    }

    private func artifactRow(_ artifact: MissionArtifact) -> some View {
        let url = MissionArtifactLibrary.secureURL(relativePath: artifact.relativePath, directory: root)
        let exists = url.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        return MissionFileRow(
            icon: artifact.category.symbol,
            title: artifact.name,
            subtitle: exists ? artifact.relativePath : "文件已移动或删除 · \(artifact.relativePath)",
            detail: artifact.size.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) },
            exists: exists,
            onPreview: {
                if let url, exists {
                    selectedURL = url
                    onOpenArtifact?(artifact, root)
                }
            },
            onOpen: { if let url, exists { NSWorkspace.shared.open(url) } },
            onReveal: { if let url, exists { NSWorkspace.shared.activateFileViewerSelecting([url]) } },
            onCopy: { copy(url?.path) }
        )
        .contextMenu {
            Button("应用内预览") { if let url, exists { selectedURL = url } }
            Button("使用默认 App 打开") { if let url, exists { NSWorkspace.shared.open(url) } }
            Button("在 Finder 中显示") { if let url, exists { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
            Button("复制路径") { copy(url?.path) }
        }
    }

    private var fileList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                if let error = snapshot.errorMessage {
                    empty("无法读取文件", detail: error)
                } else if snapshot.nodes.isEmpty {
                    empty("任务目录为空", detail: "生成的代码、报告、数据和日志会出现在这里。")
                } else if !query.isEmpty {
                    ForEach(snapshot.flatten(query: query)) { node in fileRow(node, depth: 0) }
                } else {
                    ForEach(snapshot.nodes) { node in treeRow(node, depth: 0) }
                }
                if snapshot.truncated {
                    Text("文件数量较多，仅显示前 \(MissionFileBrowserLoader.fileLimit) 个；请用搜索或 Finder 查看其余文件。")
                        .font(.system(size: 9)).foregroundStyle(CodexTheme.orange).padding(10)
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 16)
        }
    }

    private func treeRow(_ node: MissionFileNode, depth: Int) -> some View {
        MissionFileTreeRow(
            node: node,
            depth: depth,
            root: root,
            query: query,
            onPreview: { url in selectedURL = url },
            onCopy: copy
        )
    }

    private func fileRow(_ node: MissionFileNode, depth: Int) -> some View {
        let url = MissionFileBrowserLoader.url(for: node, root: root)
        let exists = url.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        return MissionFileRow(
            icon: node.isDirectory ? "folder" : icon(for: node.fileExtension),
            title: node.name,
            subtitle: query.isEmpty ? nil : node.relativePath,
            detail: node.size.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) },
            exists: exists || node.isDirectory,
            canPreview: !node.isDirectory,
            onPreview: {
                guard !node.isDirectory, let url else { return }
                selectedURL = url
            },
            onOpen: { if let url { NSWorkspace.shared.open(url) } },
            onReveal: { if let url { NSWorkspace.shared.activateFileViewerSelecting([url]) } },
            onCopy: { copy(url?.path) }
        )
        .padding(.leading, CGFloat(depth) * 10)
    }

    private func icon(for ext: String) -> String {
        switch ext {
        case "pdf": "doc.richtext"
        case "csv", "tsv", "xlsx", "json": "tablecells"
        case "png", "jpg", "jpeg", "gif", "heic", "svg": "photo"
        case "html", "htm": "globe"
        case "py", "js", "swift", "sh", "tex": "chevron.left.forwardslash.chevron.right"
        case "pptx", "key": "rectangle.on.rectangle"
        case "zip": "doc.zipper"
        default: "doc.text"
        }
    }

    private func empty(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(CodexTheme.secondary)
            Text(detail).font(.system(size: 9.5)).foregroundStyle(CodexTheme.tertiary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }

    private func reload() {
        snapshot = MissionFileBrowserLoader.load(root: root)
        let registered = Set((mission?.artifacts ?? []).map(\.relativePath))
        cleanupCandidates = InterruptCleanupPolicy.removablePaths(
            from: snapshot.flatten().filter { !$0.isDirectory }.map(\.relativePath),
            protectedPaths: registered
        )
    }

    private func deleteCleanupCandidates() {
        let protected = Set((mission?.artifacts ?? []).map(\.relativePath))
        let approved = InterruptCleanupPolicy.removablePaths(from: cleanupCandidates, protectedPaths: protected)
        var deleted: [String] = []
        var failures: [String] = []
        for path in approved {
            guard let url = MissionArtifactLibrary.secureURL(relativePath: path, directory: root) else {
                failures.append(path)
                continue
            }
            do {
                try FileManager.default.removeItem(at: url)
                deleted.append(path)
            } catch {
                failures.append(path)
            }
        }
        if let mission, var updated = store?.mission(id: mission.id) {
            updated.events.append(MissionEvent(
                kind: "temporary_files_cleaned",
                title: "清理临时文件",
                detail: "已删除：\(deleted.joined(separator: "\n"))\n失败：\(failures.joined(separator: "\n"))",
                taskID: nil
            ))
            store?.upsert(updated)
            store?.saveTimeline(for: updated)
        }
        cleanupConfirmed = false
        showingCleanup = false
        reload()
    }

    private func copy(_ path: String?) {
        guard let path else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
        copiedFeedback = "已复制路径"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copiedFeedback = nil }
    }
}

struct MissionFileTreeRow: View {
    let node: MissionFileNode
    let depth: Int
    let root: URL
    let query: String
    let onPreview: (URL) -> Void
    let onCopy: (String?) -> Void

    var body: some View {
        if node.isDirectory {
            DisclosureGroup {
                ForEach(node.children) { child in
                    MissionFileTreeRow(
                        node: child,
                        depth: depth + 1,
                        root: root,
                        query: query,
                        onPreview: onPreview,
                        onCopy: onCopy
                    )
                }
            } label: {
                row
            }
        } else {
            row
        }
    }

    private var row: some View {
        let url = MissionFileBrowserLoader.url(for: node, root: root)
        let exists = url.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        return MissionFileRow(
            icon: node.isDirectory ? "folder" : "doc.text",
            title: node.name,
            subtitle: query.isEmpty ? nil : node.relativePath,
            detail: node.size.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) },
            exists: exists || node.isDirectory,
            canPreview: !node.isDirectory,
            onPreview: { if !node.isDirectory, let url { onPreview(url) } },
            onOpen: { if let url { NSWorkspace.shared.open(url) } },
            onReveal: { if let url { NSWorkspace.shared.activateFileViewerSelecting([url]) } },
            onCopy: { onCopy(url?.path) }
        )
        .padding(.leading, CGFloat(depth) * 10)
    }
}

private struct MissionFileRow: View {
    let icon: String
    let title: String
    let subtitle: String?
    let detail: String?
    let exists: Bool
    var canPreview = true
    let onPreview: () -> Void
    let onOpen: () -> Void
    let onReveal: () -> Void
    let onCopy: () -> Void

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: icon).font(.system(size: 10)).foregroundStyle(CodexTheme.secondary).frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 10)).lineLimit(1)
                if let subtitle {
                    Text(subtitle).font(.system(size: 8, design: .monospaced))
                        .foregroundStyle(exists ? CodexTheme.tertiary : .red).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
            if let detail { Text(detail).font(.system(size: 8)).foregroundStyle(CodexTheme.tertiary) }
            if exists {
                if canPreview {
                    Button(action: onPreview) {
                        Image(systemName: "eye")
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).font(.system(size: 9)).help("预览")
                }
                Button(action: onReveal) {
                    Image(systemName: "folder")
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).font(.system(size: 9)).help("在 Finder 中显示")
            }
        }
        .foregroundStyle(CodexTheme.secondary)
        .padding(.horizontal, 7)
        .frame(minHeight: 32)
        .background(CodexTheme.faintFill, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: onOpen)
        .contextMenu {
            Button("预览", action: onPreview).disabled(!exists || !canPreview)
            Button("打开", action: onOpen).disabled(!exists)
            Button("在 Finder 中显示", action: onReveal).disabled(!exists)
            Button("复制路径", action: onCopy)
        }
    }
}

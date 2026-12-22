import SwiftUI
import AppKit

enum WorkspaceFileCategory: String, CaseIterable, Identifiable {
    case all, literature, dataset, artifact

    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: "全部"
        case .literature: "文献"
        case .dataset: "数据"
        case .artifact: "任务产物"
        }
    }
}

struct WorkspaceFileItem: Identifiable, Equatable {
    let id: String
    let title: String
    let subtitle: String
    let detail: String?
    let url: URL?
    let allowedRoot: URL?
    let exists: Bool
    let category: WorkspaceFileCategory
    var badge: String?
    var missionID: UUID?
    var projectName: String?

    init(
        id: String,
        title: String,
        subtitle: String,
        detail: String? = nil,
        url: URL?,
        allowedRoot: URL?,
        exists: Bool? = nil,
        category: WorkspaceFileCategory = .artifact,
        badge: String? = nil,
        missionID: UUID? = nil,
        projectName: String? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.detail = detail
        self.url = url
        self.allowedRoot = allowedRoot
        let fileExists = url.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        self.exists = exists ?? fileExists
        self.category = category
        self.badge = badge
        self.missionID = missionID
        self.projectName = projectName
    }
}

enum WorkspaceFileBrowserModel {
    static func filter(
        _ items: [WorkspaceFileItem],
        query: String,
        category: WorkspaceFileCategory
    ) -> [WorkspaceFileItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return items.filter { item in
            guard category == .all || item.category == category else { return false }
            guard !trimmed.isEmpty else { return true }
            return item.title.localizedCaseInsensitiveContains(trimmed)
                || item.subtitle.localizedCaseInsensitiveContains(trimmed)
                || item.projectName?.localizedCaseInsensitiveContains(trimmed) == true
        }
    }

    static func neighborID(in items: [WorkspaceFileItem], currentID: String?, forward: Bool) -> String? {
        guard !items.isEmpty else { return nil }
        guard let currentID, let index = items.firstIndex(where: { $0.id == currentID }) else {
            return items.first?.id
        }
        let next = forward ? min(items.count - 1, index + 1) : max(0, index - 1)
        return items[next].id
    }
}

struct WorkspaceFileBrowserView: View {
    let papers: [Paper]
    let datasets: [ResearchDataset]
    let artifacts: [WorkspaceFileItem]
    let projectName: (UUID?) -> String?
    let paperURL: (Paper) -> URL?
    let datasetURL: (ResearchDataset) -> URL
    var onImport: () -> Void = {}
    var onOpenMission: (UUID) -> Void = { _ in }

    @State private var query = ""
    @State private var category: WorkspaceFileCategory = .all
    @State private var selectedID: String?

    private var items: [WorkspaceFileItem] {
        let literature = papers.map { paper -> WorkspaceFileItem in
            let url = paperURL(paper)
            return WorkspaceFileItem(
                id: "paper:\(paper.id.uuidString)",
                title: paper.title.isEmpty ? "未命名文献" : paper.title,
                subtitle: [paper.authors, paper.year, paper.fileName].compactMap { value in
                    guard let value, !value.isEmpty else { return nil }
                    return value
                }.joined(separator: " · "),
                url: url,
                allowedRoot: url?.deletingLastPathComponent(),
                category: .literature,
                badge: paper.status.rawValue,
                projectName: projectName(paper.projectID)
            )
        }
        let data = datasets.map { dataset -> WorkspaceFileItem in
            let url = datasetURL(dataset)
            return WorkspaceFileItem(
                id: "dataset:\(dataset.id.uuidString)",
                title: dataset.name,
                subtitle: "\(dataset.fileName) · \(dataset.rowCount) 行 · \(dataset.headers.count) 列",
                url: url,
                allowedRoot: url.deletingLastPathComponent(),
                category: .dataset,
                projectName: projectName(dataset.projectID)
            )
        }
        return literature + data + artifacts
    }

    private var filtered: [WorkspaceFileItem] {
        WorkspaceFileBrowserModel.filter(items, query: query, category: category)
    }

    private var selected: WorkspaceFileItem? {
        guard let selectedID else { return nil }
        return filtered.first { $0.id == selectedID }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(CodexTheme.border)
            HStack(spacing: 0) {
                listPane
                    .frame(width: 330)
                Divider().overlay(CodexTheme.border)
                detailPane
            }
        }
        .background(CodexTheme.background)
        .onAppear { selectFirstIfNeeded() }
        .onChange(of: filtered.map(\.id)) { _, ids in
            if let selectedID, ids.contains(selectedID) { return }
            selectedID = ids.first
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text("资料与文件")
                .font(.system(size: 13, weight: .semibold))
            Text("\(items.count) 个条目")
                .font(.system(size: 9))
                .foregroundStyle(CodexTheme.tertiary)
            Spacer()
            Button(action: { moveSelection(forward: false) }) {
                Image(systemName: "chevron.up")
            }
            .disabled(filtered.isEmpty)
            .help("上一个文件")
            Button(action: { moveSelection(forward: true) }) {
                Image(systemName: "chevron.down")
            }
            .disabled(filtered.isEmpty)
            .help("下一个文件")
            Button("导入 / 管理资料", action: onImport)
                .controlSize(.small)
        }
        .buttonStyle(.plain)
        .font(.system(size: 10))
        .padding(.horizontal, 16)
        .frame(height: 48)
    }

    private var listPane: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 9))
                    .foregroundStyle(CodexTheme.tertiary)
                TextField("搜索名称、路径或项目", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 10))
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 9))
                    .foregroundStyle(CodexTheme.tertiary)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 29)
            .background(CodexTheme.input, in: RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).stroke(CodexTheme.border) }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(WorkspaceFileCategory.allCases) { item in
                        Button {
                            category = item
                            selectedID = nil
                        } label: {
                            Text(item.title)
                                .font(.system(size: 8.5))
                                .padding(.horizontal, 8)
                                .frame(height: 23)
                                .foregroundStyle(category == item ? CodexTheme.text : CodexTheme.secondary)
                                .background(category == item ? CodexTheme.selected : CodexTheme.faintFill, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if filtered.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    Text(items.isEmpty ? "还没有可预览的资料" : "没有匹配的文件")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(CodexTheme.secondary)
                    Text(items.isEmpty
                         ? "导入 PDF 或 CSV/TSV，或运行研究任务后，在这里快速查看原件与产物。"
                         : "换一个关键词或分类；内部配置、密钥和构建目录不会出现在这里。")
                        .font(.system(size: 9.5))
                        .foregroundStyle(CodexTheme.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("导入资料", action: onImport)
                        .font(.system(size: 10))
                        .padding(.top, 3)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(filtered) { item in
                            row(item)
                        }
                    }
                    .padding(.bottom, 14)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
    }

    private func row(_ item: WorkspaceFileItem) -> some View {
        Button { selectedID = item.id } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: symbol(for: item))
                    .font(.system(size: 11))
                    .foregroundStyle(item.exists ? CodexTheme.secondary : CodexTheme.tertiary)
                    .frame(width: 17, height: 18)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.system(size: 10, weight: selectedID == item.id ? .medium : .regular))
                        .lineLimit(1)
                    Text(item.subtitle)
                        .font(.system(size: 8, design: .monospaced))
                        .foregroundStyle(item.exists ? CodexTheme.tertiary : .red)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    HStack(spacing: 5) {
                        Text(categoryTitle(item.category))
                        if let projectName = item.projectName { Text(projectName) }
                        if let badge = item.badge { Text(badge) }
                        if let detail = item.detail { Text(detail) }
                    }
                    .font(.system(size: 7.5))
                    .foregroundStyle(CodexTheme.tertiary)
                    .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background(selectedID == item.id ? CodexTheme.selected : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("workspace.file.\(item.id)")
    }

    @ViewBuilder
    private var detailPane: some View {
        if let selected, selected.exists, let url = selected.url {
            VStack(spacing: 0) {
                if selected.missionID != nil {
                    HStack {
                        Label("研究任务产物", systemImage: "shippingbox")
                            .font(.system(size: 9))
                            .foregroundStyle(CodexTheme.tertiary)
                        Spacer()
                        if let missionID = selected.missionID {
                            Button("在任务文件中查看") { onOpenMission(missionID) }
                                .font(.system(size: 9))
                        }
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 32)
                    Divider()
                }
                DocumentPreviewView(
                    url: url,
                    allowedRoot: selected.allowedRoot,
                    actions: DocumentPreviewActions(
                        openExternally: { NSWorkspace.shared.open($0) },
                        revealInFinder: { NSWorkspace.shared.activateFileViewerSelecting([$0]) },
                        copyPath: { url in
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(url.path, forType: .string)
                        }
                    )
                )
            }
        } else if let selected {
            VStack(alignment: .leading, spacing: 9) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 22))
                    .foregroundStyle(CodexTheme.orange)
                Text("文件已移动、删除，或不在允许的资源目录中")
                    .font(.system(size: 12, weight: .medium))
                Text(selected.subtitle)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(CodexTheme.tertiary)
                    .textSelection(.enabled)
                Text("原始研究记录仍保留。可在资料管理中重新导入，或到对应任务目录查找其他产物。")
                    .font(.system(size: 10))
                    .foregroundStyle(CodexTheme.secondary)
                    .frame(maxWidth: 420, alignment: .leading)
                HStack {
                    Button("导入 / 管理资料", action: onImport)
                    if let url = selected.url {
                        Button("在 Finder 中显示所在文件夹") {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        }
                    }
                }
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .padding(30)
        } else {
            VStack(spacing: 8) {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 26))
                    .foregroundStyle(CodexTheme.tertiary)
                Text("选择左侧文件以预览")
                    .font(.system(size: 11))
                    .foregroundStyle(CodexTheme.secondary)
                Text("PDF、Markdown、CSV、图片与文本可直接预览；其他格式使用系统 App 打开。")
                    .font(.system(size: 9))
                    .foregroundStyle(CodexTheme.tertiary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func selectFirstIfNeeded() {
        if selectedID == nil || !filtered.contains(where: { $0.id == selectedID }) {
            selectedID = filtered.first?.id
        }
    }

    private func moveSelection(forward: Bool) {
        selectedID = WorkspaceFileBrowserModel.neighborID(in: filtered, currentID: selectedID, forward: forward)
    }

    private func symbol(for item: WorkspaceFileItem) -> String {
        switch item.category {
        case .literature: "books.vertical"
        case .dataset: "tablecells"
        case .artifact: item.url.map { DocumentPreviewClassifier.kind(for: $0).symbol } ?? "doc"
        case .all: "doc"
        }
    }

    private func categoryTitle(_ category: WorkspaceFileCategory) -> String {
        switch category {
        case .literature: "文献"
        case .dataset: "数据"
        case .artifact: "产物"
        case .all: "文件"
        }
    }
}

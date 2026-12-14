import SwiftUI
import AppKit

extension Notification.Name {
    static let researchOSPreviewMissionArtifact = Notification.Name("ResearchOSPreviewMissionArtifact")
    static let researchOSShowMissionArtifacts = Notification.Name("ResearchOSShowMissionArtifacts")
}

struct MissionArtifactPreviewRequest: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    let root: URL
    let title: String

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id
    }
}

struct SavedResearchNotesSection: View {
    let notes: [AgentArtifact]
    @State private var copiedID: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(notes) { note in
                HStack(spacing: 8) {
                    Image(systemName: "note.text.badge.checkmark")
                        .foregroundStyle(CodexTheme.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(note.title).font(.system(size: 10.5, weight: .medium))
                        Text("已保存到项目笔记 · \(note.status)")
                            .font(.system(size: 8.5))
                            .foregroundStyle(CodexTheme.tertiary)
                    }
                    Spacer()
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(note.content, forType: .string)
                        copiedID = note.id
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                            if copiedID == note.id { copiedID = nil }
                        }
                    } label: {
                        Image(systemName: copiedID == note.id ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(.plain)
                    .help("复制笔记正文")
                }
                .foregroundStyle(CodexTheme.secondary)
                .padding(.horizontal, 9)
                .frame(minHeight: 38)
                .background(CodexTheme.faintFill, in: RoundedRectangle(cornerRadius: 7))
                .overlay { RoundedRectangle(cornerRadius: 7).stroke(CodexTheme.border) }
            }
        }
    }
}

struct MissionArtifactTurnSection: View {
    let artifacts: [MissionArtifact]
    let directory: URL?
    /// Workspace root for ordinary Agent tool artifacts (`Artifacts/...`).
    var workspaceRoot: URL?
    var title = "本轮产物"
    var onPreview: ((MissionArtifact, URL) -> Void)?

    @State private var showAll = false
    @State private var showAudit = false
    @State private var query = ""
    @State private var copiedPath: String?

    private var sorted: [MissionArtifact] { MissionArtifactLibrary.sort(artifacts) }
    private var primary: [MissionArtifact] { sorted.filter(\.isPrimary) }
    private var audit: [MissionArtifact] { sorted.filter { $0.category == .audit } }
    private var other: [MissionArtifact] { sorted.filter { !$0.isPrimary && $0.category != .audit } }

    private var filteredAll: [MissionArtifact] {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return sorted }
        return sorted.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || $0.relativePath.localizedCaseInsensitiveContains(query)
                || $0.category.title.localizedCaseInsensitiveContains(query)
        }
    }

    private var collapsedPreview: [MissionArtifact] {
        Array((primary + other).prefix(4))
    }

    var body: some View {
        if !artifacts.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Image(systemName: "shippingbox")
                        .font(.system(size: 10))
                        .foregroundStyle(CodexTheme.secondary)
                    Text("\(title) · \(artifacts.count)")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(CodexTheme.secondary)
                    Spacer()
                    Button {
                        showAll.toggle()
                    } label: {
                        Text(showAll ? "收起完整清单" : "查看全部 \(artifacts.count) 个文件")
                            .frame(minHeight: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 9))
                    .foregroundStyle(CodexTheme.accent)
                    .accessibilityLabel(showAll ? "收起完整产物清单" : "查看全部 \(artifacts.count) 个文件")
                    .accessibilityValue(showAll ? "expanded" : "collapsed")
                    .accessibilityIdentifier("artifact-toggle-all")
                }

                if showAll {
                    TextField("筛选本轮文件…", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 9.5))
                        .padding(.horizontal, 8)
                        .frame(height: 27)
                        .background(CodexTheme.input, in: RoundedRectangle(cornerRadius: 6))
                        .overlay { RoundedRectangle(cornerRadius: 6).stroke(CodexTheme.border) }

                    ForEach(MissionArtifactLibrary.grouped(filteredAll), id: \.category) { group in
                        Text(group.category.title)
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(CodexTheme.tertiary)
                            .padding(.top, 3)
                        ForEach(group.items) { artifact in
                            row(artifact)
                        }
                    }
                    if filteredAll.isEmpty {
                        Text("没有匹配的文件。")
                            .font(.system(size: 9.5))
                            .foregroundStyle(CodexTheme.tertiary)
                    }
                } else {
                    ForEach(collapsedPreview) { artifact in
                        row(artifact)
                    }
                    if (primary + other).count > collapsedPreview.count {
                        Text("另有 \((primary + other).count - collapsedPreview.count) 个数据、图表或代码文件，可在完整清单中查看。")
                            .font(.system(size: 8.5))
                            .foregroundStyle(CodexTheme.tertiary)
                    }
                    if !audit.isEmpty {
                        Button {
                            withAnimation(.easeOut(duration: 0.12)) { showAudit.toggle() }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: showAudit ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 7))
                                Text("审计与清单（\(audit.count)）")
                                    .font(.system(size: 9))
                                Spacer()
                            }
                            .foregroundStyle(CodexTheme.tertiary)
                            .frame(minHeight: 24)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if showAudit {
                            ForEach(audit) { row($0, compact: true) }
                        }
                    }
                }
                if let copiedPath {
                    Text("已复制 \(copiedPath)")
                        .font(.system(size: 8))
                        .foregroundStyle(CodexTheme.green)
                        .lineLimit(1)
                }
            }
            .padding(10)
            .background(CodexTheme.faintFill, in: RoundedRectangle(cornerRadius: 9))
            .overlay { RoundedRectangle(cornerRadius: 9).stroke(CodexTheme.border) }
        }
    }

    private func resolve(_ artifact: MissionArtifact) -> URL? {
        if artifact.relativePath.hasPrefix("Artifacts/"), let workspaceRoot,
           let url = MissionArtifactLibrary.workspaceArtifactURL(relativePath: artifact.relativePath, workspaceRoot: workspaceRoot) {
            return url
        }
        return directory.flatMap {
            MissionArtifactLibrary.secureURL(relativePath: artifact.relativePath, directory: $0)
        }
    }

    @ViewBuilder
    private func row(_ artifact: MissionArtifact, compact: Bool = false) -> some View {
        let url = resolve(artifact)
        let exists = url.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        HStack(spacing: 8) {
            Image(systemName: artifact.category.symbol)
                .font(.system(size: compact ? 9 : 11))
                .foregroundStyle(artifact.isPrimary ? CodexTheme.accent : CodexTheme.secondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(artifact.name)
                        .font(.system(size: compact ? 9.5 : 10.5, weight: artifact.isPrimary ? .medium : .regular))
                        .lineLimit(1)
                    if artifact.isPrimary {
                        Text("主交付")
                            .font(.system(size: 7.5, weight: .medium))
                            .foregroundStyle(CodexTheme.accent)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(CodexTheme.selected, in: Capsule())
                    }
                }
                Text(exists ? artifact.relativePath : "文件已移动或删除 · \(artifact.relativePath)")
                    .font(.system(size: 8, design: .monospaced))
                    .foregroundStyle(exists ? CodexTheme.tertiary : .red)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 2)
            if let size = artifact.size, exists {
                Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                    .font(.system(size: 8))
                    .foregroundStyle(CodexTheme.tertiary)
            }
            if let url, exists {
                Button {
                    let root = artifact.relativePath.hasPrefix("Artifacts/") ? workspaceRoot : directory
                    if let root {
                        onPreview?(artifact, root)
                    } else {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Image(systemName: "eye")
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .help("应用内预览")
                .buttonStyle(.plain)
                .font(.system(size: 9.5))
                .accessibilityLabel("预览 \(artifact.name)")
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } label: {
                    Image(systemName: "folder")
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .help("在 Finder 中显示")
                .buttonStyle(.plain)
                .font(.system(size: 9.5))
                .accessibilityLabel("在 Finder 中显示 \(artifact.name)")
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url.path, forType: .string)
                    copiedPath = artifact.name
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                        if copiedPath == artifact.name { copiedPath = nil }
                    }
                } label: {
                    Image(systemName: "link")
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .help("复制完整路径")
                .buttonStyle(.plain)
                .font(.system(size: 9.5))
                .accessibilityLabel("复制 \(artifact.name) 的完整路径")
                Button {
                    NSWorkspace.shared.open(url)
                } label: {
                    Image(systemName: "arrow.up.right.square")
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .help("使用系统默认 App 打开")
                .buttonStyle(.plain)
                .font(.system(size: 9.5))
                .accessibilityLabel("用系统默认 App 打开 \(artifact.name)")
            }
        }
        .foregroundStyle(CodexTheme.secondary)
        .padding(.horizontal, 7)
        .frame(minHeight: compact ? 27 : 34)
        .background(CodexTheme.subtleFill.opacity(0.55), in: RoundedRectangle(cornerRadius: 6))
        .contextMenu {
            if let url, exists {
                Button("打开") { NSWorkspace.shared.open(url) }
                Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                Button("复制路径") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url.path, forType: .string)
                }
            }
        }
    }
}

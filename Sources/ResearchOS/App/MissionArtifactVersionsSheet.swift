import SwiftUI
import AppKit

struct MissionArtifactVersionsSheet: View {
    let mission: ResearchMission
    let artifact: MissionArtifact
    let directory: URL?
    var onRestore: ((MissionArtifact, String) -> Error?)?
    var onPreview: ((MissionArtifact) -> Void)?
    var onDismiss: () -> Void = {}

    @State private var selectedID: UUID?
    @State private var reason = ""
    @State private var errorMessage: String?
    @State private var comparison: MissionArtifactVersionComparison?
    @State private var comparisonMode: ComparisonMode = .line

    private enum ComparisonMode { case line, sideBySide }

    private var versions: [MissionArtifact] {
        MissionArtifactLibrary.versions(of: artifact, in: mission)
    }

    private var selected: MissionArtifact? {
        guard let selectedID else { return versions.first }
        return versions.first { $0.id == selectedID }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("版本与恢复 · \(artifact.name)")
                        .font(.system(size: 14, weight: .semibold))
                    Text("恢复会复制所选文件为一个新版本，不覆盖历史文件；原始数据、证据和审计不可回滚。")
                        .font(.system(size: 9.5))
                        .foregroundStyle(CodexTheme.secondary)
                }
                Spacer()
                Button("完成", action: onDismiss)
                    .keyboardShortcut(.escape, modifiers: [])
            }
            .padding(16)
            Divider()
            HStack(spacing: 0) {
                ScrollView {
                    LazyVStack(spacing: 5) {
                        ForEach(versions) { version in
                            Button { selectedID = version.id } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(version.createdAt.formatted(date: .abbreviated, time: .shortened))
                                            .font(.system(size: 10, weight: .medium))
                                        Spacer()
                                        if version.id == versions.first?.id { Text("最新登记") }
                                    }
                                    Text(version.relativePath)
                                        .font(.system(size: 8, design: .monospaced))
                                        .lineLimit(2)
                                    if let source = version.restoredFromVersionID {
                                        Text("恢复自 \(source.uuidString.prefix(8))")
                                    }
                                }
                                .font(.system(size: 8.5))
                                .foregroundStyle(CodexTheme.secondary)
                                .padding(8)
                                .background(selected?.id == version.id ? CodexTheme.selected : CodexTheme.faintFill, in: RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(12)
                }
                .frame(width: 280)
                Divider()
                detail
            }
        }
        .frame(width: 760, height: 500)
        .background(CodexTheme.background)
        .onAppear { selectedID = versions.first?.id }
    }

    @ViewBuilder
    private var detail: some View {
        if let selected, let directory {
            let url = MissionArtifactLibrary.secureURL(relativePath: selected.relativePath, directory: directory)
            let exists = url.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
            VStack(alignment: .leading, spacing: 12) {
                Text("版本详情")
                    .font(.system(size: 12, weight: .semibold))
                LabeledContent("路径", value: selected.relativePath)
                LabeledContent("大小", value: selected.size.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? "未知")
                LabeledContent("SHA-256", value: selected.sha256.map { String($0.prefix(20)) + "…" } ?? "未记录")
                LabeledContent("run", value: selected.missionRunID?.uuidString.prefix(8).description ?? "旧产物")
                Text(exists ? "文件存在，可预览或恢复为新的版本。" : "该版本的原文件已缺失，不能作为恢复来源。")
                    .font(.system(size: 9.5))
                    .foregroundStyle(exists ? CodexTheme.secondary : .red)
                HStack {
                    Button("预览此版本") { onPreview?(selected) }
                        .disabled(!exists)
                    if let url, exists {
                        Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    }
                    if let previous = versions.first(where: { $0.id != selected.id }) {
                        Button("与上一版比较") { compare(previous: previous, current: selected) }
                    }
                }
                if let comparison {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text("差异摘要：+\(comparison.addedLines) 行 / -\(comparison.removedLines) 行")
                                .font(.system(size: 9.5, weight: .medium))
                            Spacer()
                            Picker("", selection: $comparisonMode) {
                                Text("行级对比").tag(ComparisonMode.line)
                                Text("双栏全文").tag(ComparisonMode.sideBySide)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: 170)
                        }
                        switch comparisonMode {
                        case .line:
                            UnifiedDiffView(
                                previous: comparison.previousText,
                                current: comparison.currentText
                            )
                            .frame(height: 160)
                            .background(CodexTheme.input, in: RoundedRectangle(cornerRadius: 5))
                        case .sideBySide:
                            HStack(spacing: 8) {
                                versionTextPane("上一版", comparison.previousText)
                                versionTextPane("所选版本", comparison.currentText)
                            }
                        }
                    }
                }
                Divider()
                Text("恢复原因（至少 2 个字，会写入任务审计）")
                    .font(.system(size: 9.5, weight: .medium))
                TextField("例如：恢复到补充图表前的报告版本", text: $reason)
                    .textFieldStyle(.roundedBorder)
                if let errorMessage {
                    Text(errorMessage).font(.system(size: 9)).foregroundStyle(.red)
                }
                Button("恢复为新版本") {
                    do {
                        guard reason.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2 else {
                            errorMessage = "请填写恢复原因。"
                            return
                        }
                        if let failure = onRestore?(selected, reason) {
                            errorMessage = failure.localizedDescription
                        } else {
                            reason = ""
                            errorMessage = nil
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!exists || !MissionArtifactVersioning.isMutableDeliverable(selected.relativePath, category: selected.category))
                Text("不会覆盖当前文件；恢复后会在产物清单中生成一条新记录。")
                    .font(.system(size: 8.5))
                    .foregroundStyle(CodexTheme.tertiary)
                Spacer()
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text("任务目录不可用，无法核对版本文件。")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func versionTextPane(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 8.5, weight: .semibold))
            ScrollView {
                Text(String(text.prefix(20_000)))
                    .font(.system(size: 8, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 120)
            .padding(6)
            .background(CodexTheme.input, in: RoundedRectangle(cornerRadius: 5))
        }
    }

    private func compare(previous: MissionArtifact, current: MissionArtifact) {
        guard let directory else { return }
        do {
            comparison = try MissionArtifactVersioning.compare(
                previous: previous,
                current: current,
                directory: directory
            )
            errorMessage = nil
        } catch {
            comparison = nil
            errorMessage = "此格式无法比较正文，或文件超过 1 MB / 已缺失。可分别预览原文件。"
        }
    }
}

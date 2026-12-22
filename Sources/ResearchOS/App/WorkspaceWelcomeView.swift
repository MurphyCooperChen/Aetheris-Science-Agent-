import SwiftUI

struct WorkspaceWelcomeView: View {
    @Bindable var manager: WorkspaceManager
    let onOpen: (URL) -> Void

    @State private var migrationPreview: WorkspaceMigrationPreview?
    @State private var showingMigrationConfirmation = false
    @State private var pendingDestination: URL?

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [CodexTheme.sidebar, CodexTheme.background],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            VStack(alignment: .leading, spacing: 26) {
                HStack(spacing: 11) {
                    Image(systemName: "atom")
                        .font(.system(size: 27, weight: .light))
                        .frame(width: 48, height: 48)
                        .background(CodexTheme.hover, in: RoundedRectangle(cornerRadius: 13))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("AETHERIS").font(.system(size: 23, weight: .semibold, design: .rounded))
                        Text("科研 Agent 工作台").font(.system(size: 11)).foregroundStyle(CodexTheme.secondary)
                    }
                }

                VStack(alignment: .leading, spacing: 9) {
                    Text("先选择一个研究工作区")
                        .font(.system(size: 25, weight: .medium))
                    Text("资料、对话、工作流、运行记录与产物都会保存在这个文件夹中。你可以随时移动、备份或切换它。")
                        .font(.system(size: 12))
                        .foregroundStyle(CodexTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 560)
                }

                HStack(spacing: 10) {
                    Button("选择文件夹…") { chooseFolder() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    if manager.legacyDataExists {
                        Button("从旧版数据迁移…") { chooseMigrationDestination() }
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                    }
                }

                if !manager.recent.isEmpty {
                    VStack(alignment: .leading, spacing: 7) {
                        CodexSectionLabel(text: "最近工作区")
                        ForEach(manager.recent.prefix(5)) { item in
                            Button { onOpen(item.url) } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "folder")
                                        .frame(width: 18)
                                        .foregroundStyle(CodexTheme.secondary)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.name).font(.system(size: 12, weight: .medium))
                                        Text(item.url.path).font(.system(size: 9.5)).foregroundStyle(CodexTheme.tertiary).lineLimit(1)
                                    }
                                    Spacer()
                                    Image(systemName: "arrow.right").font(.system(size: 10)).foregroundStyle(CodexTheme.tertiary)
                                }
                                .padding(.horizontal, 12)
                                .frame(height: 48)
                                .background(CodexTheme.raised.opacity(0.72), in: RoundedRectangle(cornerRadius: 8))
                                .overlay { RoundedRectangle(cornerRadius: 8).stroke(CodexTheme.border) }
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("从最近列表移除") { manager.removeRecent(item) }
                            }
                        }
                    }
                    .frame(maxWidth: 680)
                }

                if let error = manager.lastError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(CodexTheme.orange)
                }

                Text("本地模型 API Key 仅保存在 macOS 钥匙串，不写入工作区。选择 Aetheris 云端通道时，模型请求经 Cloudflare 中继发送；研究文件仍保存在本机，不会自动云同步。")
                    .font(.system(size: 9.5))
                    .foregroundStyle(CodexTheme.tertiary)
                    .frame(maxWidth: 650, alignment: .leading)
            }
            .padding(54)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .preferredColorScheme(nil)
        .confirmationDialog(
            "确认复制旧版数据？",
            isPresented: $showingMigrationConfirmation,
            titleVisibility: .visible
        ) {
            Button("复制并打开新工作区") {
                guard let preview = migrationPreview else { return }
                do {
                    let url = try manager.migrateLegacy(preview: preview)
                    onOpen(url)
                } catch {
                    manager.lastError = error.localizedDescription
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            if let preview = migrationPreview {
                Text("项目 \(preview.projectCount) · 论文 \(preview.paperCount) · 数据集 \(preview.datasetCount) · 对话 \(preview.conversationCount) · 工作流 \(preview.workflowCount)\n共 \(preview.fileCount) 个文件，约 \(ByteCountFormatter.string(fromByteCount: preview.estimatedBytes, countStyle: .file))。\n旧目录不会被删除；目标文件夹中的同名数据不会被覆盖。")
            }
        }
    }

    private func chooseFolder() {
        if let url = manager.chooseWorkspace() { onOpen(url) }
    }

    private func chooseMigrationDestination() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "选择迁移目标"
        panel.message = "建议选择一个空文件夹；旧数据只会复制，不会删除。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            migrationPreview = try manager.migrationPreview(destination: url)
            pendingDestination = url
            showingMigrationConfirmation = true
        } catch {
            manager.lastError = error.localizedDescription
        }
    }
}

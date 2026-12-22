import SwiftUI
import AppKit

struct ArtifactPreviewSheet: View {
    @Binding var request: MissionArtifactPreviewRequest?
    var neighbors: [MissionArtifactPreviewRequest] = []
    var onSelectNeighbor: ((MissionArtifactPreviewRequest) -> Void)?

    @State private var copied = false

    private var index: Int? {
        guard let request else { return nil }
        return neighbors.firstIndex(where: { $0.url == request.url })
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Text(request?.title ?? "文件预览")
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                if let index, !neighbors.isEmpty {
                    Text("\(index + 1)/\(neighbors.count)")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(CodexTheme.tertiary)
                }
                Spacer()
                if let index, !neighbors.isEmpty {
                    Button { move(-1) } label: { Image(systemName: "chevron.up") }
                        .disabled(index == 0)
                        .help("上一个文件")
                    Button { move(1) } label: { Image(systemName: "chevron.down") }
                        .disabled(index == neighbors.count - 1)
                        .help("下一个文件")
                }
                if let url = request?.url {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(url.path, forType: .string)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
                    } label: {
                        Image(systemName: copied ? "checkmark" : "link")
                    }
                    .help("复制完整路径")
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    } label: { Image(systemName: "folder") }
                        .help("在 Finder 中显示")
                    Button { NSWorkspace.shared.open(url) } label: {
                        Image(systemName: "arrow.up.right.square")
                    }
                    .help("使用系统默认 App 打开")
                }
                Button("完成") { request = nil }
                    .keyboardShortcut(.escape, modifiers: [])
            }
            .buttonStyle(.plain)
            .font(.system(size: 10))
            .padding(.horizontal, 14)
            .frame(height: 44)
            Divider()
            if let request {
                DocumentPreviewView(
                    url: request.url,
                    allowedRoot: request.root,
                    actions: DocumentPreviewActions(
                        openExternally: { NSWorkspace.shared.open($0) },
                        revealInFinder: { NSWorkspace.shared.activateFileViewerSelecting([$0]) },
                        copyPath: { url in
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(url.path, forType: .string)
                        }
                    )
                )
                .id(request.id)
            } else {
                Text("未选择文件")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 820, minHeight: 600)
    }

    private func move(_ offset: Int) {
        guard let index else { return }
        let next = index + offset
        guard neighbors.indices.contains(next) else { return }
        let item = neighbors[next]
        if let onSelectNeighbor {
            onSelectNeighbor(item)
        } else {
            request = item
        }
    }
}

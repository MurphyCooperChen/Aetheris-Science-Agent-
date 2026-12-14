import SwiftUI
import AppKit

struct FinderQuickLookOverlay: View {
    let item: FinderItem
    let onClose: () -> Void
    let onOpen: () -> Void

    @Environment(WorkspaceStore.self) private var store

    private var allowedRoots: [URL] {
        [store.paths.papers, store.paths.datasets]
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color.black.opacity(0.30)
                    .ignoresSafeArea()
                    .onTapGesture(perform: onClose)

                VStack(spacing: 0) {
                    header
                    Divider()
                    DocumentPreviewView(
                        url: item.fileURL,
                        allowedRoots: allowedRoots,
                        actions: DocumentPreviewActions(
                            openExternally: { _ in onOpen() },
                            revealInFinder: { url in
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            },
                            copyPath: { url in
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(url.path, forType: .string)
                            }
                        )
                    )
                }
                .frame(
                    width: min(860, max(420, proxy.size.width - 40)),
                    height: min(600, max(300, proxy.size.height - 40))
                )
                .background(.regularMaterial)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.white.opacity(0.16), lineWidth: 0.8)
                }
                .shadow(color: .black.opacity(0.35), radius: 28, y: 14)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            FinderItemIcon(item: item, size: 28)

            Text(item.name)
                .font(.callout.weight(.semibold))
                .lineLimit(1)

            Spacer()

            if item.fileURL == nil {
                Button("打开") {
                    onOpen()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.borderless)
            .help("关闭快速查看（Esc）")
            .keyboardShortcut(.escape, modifiers: [])
        }
        .padding(.horizontal, 14)
        .frame(height: 46)
        .background(.bar)
    }
}

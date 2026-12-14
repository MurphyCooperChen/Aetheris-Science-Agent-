import SwiftUI

struct DesktopWindowView: View {
    let window: DesktopWindow
    @Environment(WindowManager.self) private var windows
    @Environment(WorkspaceStore.self) private var store
    @State private var dragStart: CGRect?
    @State private var resizeStart: CGRect?
    @State private var isHoveringControls = false

    private var isFocused: Bool {
        windows.focusedWindow?.id == window.id
    }

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            Divider()
            appContent
        }
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(isFocused ? Color.white.opacity(0.22) : Color.white.opacity(0.10), lineWidth: 1)
        }
        .shadow(color: .black.opacity(isFocused ? 0.38 : 0.22), radius: isFocused ? 30 : 16, y: isFocused ? 14 : 8)
        .overlay(alignment: .bottomTrailing) {
            if !window.isMaximized {
                Image(systemName: "arrow.down.right")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .padding(6)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture()
                            .onChanged { value in
                                if resizeStart == nil { resizeStart = window.frame }
                                if let resizeStart {
                                    windows.resize(id: window.id, from: resizeStart, translation: value.translation)
                                }
                            }
                            .onEnded { _ in resizeStart = nil }
                    )
            }
        }
        .frame(width: window.frame.width, height: window.frame.height)
        .position(x: window.frame.midX, y: window.frame.midY)
        .zIndex(Double(window.zIndex))
        .opacity(window.minimized ? 0 : 1)
        .scaleEffect(window.minimized ? 0.72 : 1, anchor: .bottom)
        .allowsHitTesting(!window.minimized)
        .onTapGesture { windows.bringToFront(id: window.id) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(window.app.displayName)
    }

    private var titleBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                WindowTrafficLight(kind: .close, showGlyph: isHoveringControls) {
                    windows.close(id: window.id)
                }
                WindowTrafficLight(kind: .minimize, showGlyph: isHoveringControls) {
                    windows.minimize(id: window.id)
                }
                WindowTrafficLight(kind: .zoom, showGlyph: isHoveringControls) {
                    windows.toggleMaximize(id: window.id)
                }
            }
            .opacity(isFocused ? 1 : 0.72)

            Spacer()

            HStack(spacing: 7) {
                Image(systemName: window.app.symbol)
                    .font(.caption)
                    .foregroundStyle(window.app.tint)
                Text(window.app.displayName)
                    .font(.caption.weight(.semibold))
                if isFocused {
                    Circle()
                        .fill(window.app.tint)
                        .frame(width: 5, height: 5)
                }
            }
            .foregroundStyle(.secondary)

            Spacer()

            Color.clear
                .frame(width: 44, height: 16)
        }
        .padding(.horizontal, 14)
        .frame(height: 42)
        .background(.bar)
        .contentShape(Rectangle())
        .onHover { isHoveringControls = $0 }
        .gesture(
            DragGesture(minimumDistance: 2)
                .onChanged { value in
                    if dragStart == nil {
                        dragStart = window.frame
                        windows.bringToFront(id: window.id)
                    }
                    if let dragStart {
                        windows.move(id: window.id, from: dragStart, translation: value.translation)
                    }
                }
                .onEnded { _ in dragStart = nil }
        )
        .onTapGesture(count: 2) {
            windows.toggleMaximize(id: window.id)
        }
    }

    @ViewBuilder
    private var appContent: some View {
        switch window.app {
        case .finder: FinderApp()
        case .home: HomeApp()
        case .projects: ProjectsApp()
        case .library: LibraryApp()
        case .data: DataApp()
        case .guide: GuideApp()
        case .settings: SettingsApp()
        }
    }
}

import SwiftUI

struct DesktopShell: View {
    @Environment(WorkspaceStore.self) private var store
    @Environment(WindowManager.self) private var windows
    @State private var hasOpenedInitialWindow = false
    @State private var hasEnteredNativeFullScreen = false

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                DesktopBackground()

                VStack(spacing: 0) {
                    DesktopMenuBar()
                    Spacer()
                }
                .zIndex(180_000)

                HStack {
                    if store.settings.showsDesktopWidgets {
                        DesktopWidgets()
                            .padding(.leading, 24)
                    }
                    Spacer()
                    DesktopIcons(apps: [.projects, .library, .data, .guide])
                        .padding(.trailing, 24)
                }
                .padding(.top, 24)

                if windows.windows.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "macwindow")
                            .font(.system(size: 38, weight: .light))
                        Text("桌面")
                            .font(.title3.weight(.medium))
                        Text("从 Dock 或启动台打开应用")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Button("打开访达") { windows.open(.finder) }
                            .buttonStyle(.bordered)
                    }
                    .foregroundStyle(.secondary)
                    .padding(28)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
                    .padding(.top, 72)
                }

                ForEach(windows.windows) { window in
                    DesktopWindowView(window: window)
                }

                VStack {
                    Spacer()
                    DockView()
                        .padding(.bottom, 12)
                }
                .zIndex(150_000)

                if windows.isSearchVisible {
                    SpotlightSearchView()
                        .transition(.opacity.combined(with: .scale(scale: 0.985, anchor: .top)))
                        .zIndex(200_000)
                }

                if windows.isLaunchpadVisible {
                    LaunchpadView()
                        .transition(.opacity)
                        .zIndex(190_000)
                }

                if windows.isMissionControlVisible {
                    MissionControlView()
                        .transition(.opacity.combined(with: .scale(scale: 1.02)))
                        .zIndex(195_000)
                }

                if let panel = windows.activePanel {
                    ZStack(alignment: .topTrailing) {
                        Color.black.opacity(0.001)
                            .ignoresSafeArea()
                            .onTapGesture { windows.activePanel = nil }
                        Group {
                            switch panel {
                            case .controlCenter: ControlCenterPanel()
                            case .notifications: NotificationCenterPanel()
                            }
                        }
                        .padding(.top, 38)
                        .padding(.trailing, 12)
                    }
                    .zIndex(210_000)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .onAppear {
                windows.updateViewport(geometry.size)
                if !hasEnteredNativeFullScreen {
                    hasEnteredNativeFullScreen = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        if let nativeWindow = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.contentView != nil }),
                           !nativeWindow.styleMask.contains(.fullScreen) {
                            nativeWindow.toggleFullScreen(nil)
                        }
                    }
                }
                guard !hasOpenedInitialWindow else { return }
                hasOpenedInitialWindow = true
                windows.open(.finder)
                applyPreviewStateIfNeeded()
            }
            .onChange(of: geometry.size) { _, size in
                windows.updateViewport(size)
            }
        }
        .frame(minWidth: 900, minHeight: 600)
        .toolbar(.hidden, for: .windowToolbar)
        .onKeyPress(.escape) {
            if windows.activePanel != nil {
                windows.activePanel = nil
                return .handled
            }
            if windows.isSearchVisible {
                windows.isSearchVisible = false
                return .handled
            }
            if windows.isLaunchpadVisible {
                windows.isLaunchpadVisible = false
                return .handled
            }
            if windows.isMissionControlVisible {
                windows.hideMissionControl()
                return .handled
            }
            return .ignored
        }
        .preferredColorScheme(preferredColorScheme)
        .alert("工作区提示", isPresented: Binding(
            get: { store.lastError != nil },
            set: { if !$0 { store.lastError = nil } }
        )) {
            Button("好") { store.lastError = nil }
        } message: {
            Text(store.lastError ?? "未知错误")
        }
    }

    private func applyPreviewStateIfNeeded() {
        let mode = ProcessInfo.processInfo.environment["RESEARCHOS_PREVIEW"]
        if mode == "control" { windows.activePanel = .controlCenter }
        if mode == "notifications" { windows.activePanel = .notifications }
        if mode == "mission" { windows.showMissionControl() }
        if mode == "search" { windows.showSearch() }
        if mode == "launchpad" { windows.showLaunchpad() }
    }

    private var preferredColorScheme: ColorScheme? {
        switch store.settings.appearance {
        case .system: nil
        case .dark: .dark
        case .light: .light
        }
    }
}

private struct DockView: View {
    @Environment(WindowManager.self) private var windows
    @State private var hoveredApp: AppID?

    private let apps: [AppID] = [.finder, .home, .projects, .library, .data, .guide, .settings]

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            ForEach(apps) { app in
                dockButton(app)
            }

            Divider()
                .frame(height: 44)
                .padding(.horizontal, 4)
                .padding(.bottom, 8)

            Button {
                windows.showLaunchpad()
            } label: {
                VStack(spacing: 3) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(.regularMaterial)
                            .frame(width: 44, height: 44)
                            .overlay {
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .stroke(.primary.opacity(0.14))
                            }
                        Image(systemName: "square.grid.3x3.fill")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                    Circle()
                        .fill(.clear)
                        .frame(width: 4, height: 4)
                }
                .frame(width: 50, height: 58)
            }
            .buttonStyle(.plain)
            .help("启动台")
            .accessibilityLabel("启动台")
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 5)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(.white.opacity(0.16))
        }
        .shadow(color: .black.opacity(0.25), radius: 18, y: 10)
    }

    private func dockButton(_ app: AppID) -> some View {
        let window = windows.windows.first { $0.app == app }
        return Button {
            if let window {
                if window.minimized {
                    windows.restore(id: window.id)
                } else {
                    windows.bringToFront(id: window.id)
                }
            } else {
                windows.open(app)
            }
        } label: {
            VStack(spacing: 3) {
                AppIcon(app: app, size: hoveredApp == app ? 50 : 44)
                Circle()
                    .fill(windows.isRunning(app) ? Color.primary.opacity(0.75) : .clear)
                    .frame(width: 4, height: 4)
            }
            .frame(width: 52, height: 58)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.spring(response: 0.22, dampingFraction: 0.82)) {
                hoveredApp = hovering ? app : nil
            }
        }
        .help(app.displayName)
        .accessibilityLabel(app.displayName)
        .contextMenu {
            if let window {
                Button(window.minimized ? "恢复\(app.displayName)" : "前置\(app.displayName)") {
                    windows.restore(id: window.id)
                }
                Button(window.minimized ? "取消最小化" : "最小化") {
                    windows.toggleMinimize(id: window.id)
                }
                Button("关闭窗口") { windows.close(id: window.id) }
                Divider()
            }
            Button("打开\(app.displayName)") { windows.open(app) }
        }
    }
}

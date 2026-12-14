import SwiftUI
import AppKit

struct DesktopNotification: Identifiable {
    let id = UUID()
    var app: AppID
    var title: String
    var message: String
    var time: Date
}

extension DesktopNotification {
    static let samples: [DesktopNotification] = [
        DesktopNotification(
            app: .guide,
            title: "Aetheris 使用手册",
            message: "新增控制中心、调度中心和 Finder 显示方式说明。",
            time: Date().addingTimeInterval(-120)
        )
    ]
}

struct DesktopMenuBar: View {
    @Environment(WorkspaceStore.self) private var store
    @Environment(WindowManager.self) private var windows

    private var focusedApp: AppID {
        windows.focusedWindow?.app ?? .finder
    }

    var body: some View {
        HStack(spacing: 0) {
            appleMenu
            Text(focusedApp.displayName)
                .font(.caption.weight(.semibold))
                .padding(.leading, 4)
                .padding(.trailing, 14)

            fileMenu
            editMenu
            viewMenu
            windowMenu
            helpMenu

            Spacer(minLength: 8)

            HStack(spacing: 14) {
                Button {
                    windows.showMissionControl()
                } label: {
                    Image(systemName: "rectangle.3.group")
                }
                .help("调度中心")
                .accessibilityLabel("调度中心")

                Button {
                    windows.showSearch()
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .help("聚焦搜索 (⌘K)")
                .accessibilityLabel("搜索")

                Button {
                    windows.togglePanel(.controlCenter)
                } label: {
                    Image(systemName: "switch.2")
                }
                .help("控制中心")
                .accessibilityLabel("控制中心")

                Button {
                    windows.togglePanel(.notifications)
                } label: {
                    Image(systemName: "calendar")
                }
                .help("通知中心与日历")
                .accessibilityLabel("通知中心与日历")

                TimelineView(.periodic(from: .now, by: 20)) { context in
                    HStack(spacing: 6) {
                        Text(context.date, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day())
                        Text(context.date, format: .dateTime.hour().minute())
                    }
                    .font(.caption)
                }
            }
            .buttonStyle(.plain)
            .font(.caption)
            .foregroundStyle(.primary.opacity(0.9))
            .padding(.trailing, 14)
        }
        .font(.caption)
        .frame(height: 30)
        .background(.ultraThinMaterial.opacity(0.82))
        .overlay(alignment: .bottom) {
            Divider().opacity(0.22)
        }
    }

    private var appleMenu: some View {
        Menu {
            Button("关于本机") {
                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/System Information.app"))
            }
            Divider()
            Button("系统设置…") {
                AppDelegate.revealSystemChrome()
                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
            }
            Button("显示系统菜单栏与 Dock") {
                AppDelegate.revealSystemChrome()
            }
            Button("恢复沉浸桌面") {
                AppDelegate.restoreImmersiveChrome()
            }
            Button("App Store…") {
                if let url = URL(string: "macappstore://") { NSWorkspace.shared.open(url) }
            }
            Divider()
            Button("最近使用的项目") {}
            Divider()
            Button("强制退出…") {}
                .disabled(true)
            Divider()
            Button("睡眠") {}
                .disabled(true)
            Button("重新启动…") {}
                .disabled(true)
            Button("关机…") {}
                .disabled(true)
            Divider()
            Button("锁定屏幕") {
                AppActions.sendSystemSelector(NSSelectorFromString("lockScreen:"))
            }
            Button("退出登录…") {}
                .disabled(true)
        } label: {
            Image(systemName: "apple.logo")
                .font(.system(size: 13, weight: .medium))
                .frame(width: 30, height: 22)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.leading, 6)
        .accessibilityLabel("苹果菜单")
    }

    private var fileMenu: some View {
        Menu("文件") {
            Button("新建研究项目") { windows.wantsNewProject = true; windows.open(.projects) }
            Button("打开文件…") { AppActions.openFile(store: store, windows: windows) }
                .keyboardShortcut("o", modifiers: .command)
            Divider()
            Button("关闭窗口") { windows.closeFocusedWindow() }
                .keyboardShortcut("w", modifiers: .command)
            Button("关闭全部窗口") { windows.closeAllWindows() }
                .keyboardShortcut("w", modifiers: [.command, .option])
            Divider()
            Button("存储") { store.save() }
                .keyboardShortcut("s", modifiers: .command)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private var editMenu: some View {
        Menu("编辑") {
            Button("撤销") { AppActions.sendSystemSelector(NSSelectorFromString("undo:")) }
                .keyboardShortcut("z", modifiers: .command)
            Button("重做") { AppActions.sendSystemSelector(NSSelectorFromString("redo:")) }
                .keyboardShortcut("z", modifiers: [.command, .shift])
            Divider()
            Button("剪切") { AppActions.sendSystemSelector(NSSelectorFromString("cut:")) }
                .keyboardShortcut("x", modifiers: .command)
            Button("拷贝") { AppActions.sendSystemSelector(NSSelectorFromString("copy:")) }
                .keyboardShortcut("c", modifiers: .command)
            Button("粘贴") { AppActions.sendSystemSelector(NSSelectorFromString("paste:")) }
                .keyboardShortcut("v", modifiers: .command)
            Button("全选") { AppActions.sendSystemSelector(NSSelectorFromString("selectAll:")) }
                .keyboardShortcut("a", modifiers: .command)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private var viewMenu: some View {
        Menu("显示") {
            Button("聚焦搜索") { windows.showSearch() }
                .keyboardShortcut("k", modifiers: .command)
            Button("启动台") { windows.showLaunchpad() }
            Button("窗口概览") { windows.showMissionControl() }
            Divider()
            ForEach(Array(AppID.allCases.enumerated()), id: \.element.id) { index, app in
                Button(app.displayName) { windows.open(app) }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private var windowMenu: some View {
        Menu("窗口") {
            Button("最小化") { windows.minimizeFocusedWindow() }
                .keyboardShortcut("m", modifiers: .command)
            Button("全部最小化") { windows.minimizeAll() }
                .keyboardShortcut("m", modifiers: [.command, .option])
            Button("缩放") { windows.zoomFocusedWindow() }
            Divider()
            Button("下一个窗口") { windows.cycleWindows() }
                .keyboardShortcut("`", modifiers: .command)
            ForEach(windows.windows) { window in
                Button(window.app.displayName) { windows.restore(id: window.id) }
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private var helpMenu: some View {
        Menu("帮助") {
            Button("Aetheris 使用手册") { windows.openGuide() }
                .keyboardShortcut("?", modifiers: [.command, .shift])
            Button("键盘快捷键") { windows.openGuide(anchor: "shortcuts") }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

struct ControlCenterPanel: View {
    @Environment(WindowManager.self) private var windows
    @State private var wifi = true
    @State private var bluetooth = false
    @State private var airdrop = false
    @State private var focus = false
    @State private var brightness = 0.72
    @State private var volume = 0.45

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("控制中心")
                    .font(.headline)
                Spacer()
                Text("模拟状态")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                VStack(spacing: 10) {
                    controlToggle(title: "无线局域网", symbol: "wifi", isOn: $wifi, tint: .blue)
                    controlToggle(title: "蓝牙", symbol: "bolt.horizontal.fill", isOn: $bluetooth, tint: .blue)
                    controlToggle(title: "隔空投送", symbol: "airdrop", isOn: $airdrop, tint: .blue)
                }
                .frame(maxWidth: .infinity)

                VStack(spacing: 10) {
                    controlToggle(title: "专注模式", symbol: "moon.fill", isOn: $focus, tint: .indigo)
                    Button {
                        windows.open(.settings)
                        windows.activePanel = nil
                    } label: {
                        Label("显示器与声音设置", systemImage: "slider.horizontal.3")
                            .font(.caption)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                }
                .frame(maxWidth: .infinity)
            }

            sliderControl(title: "显示器亮度", symbol: "sun.max.fill", value: $brightness)
            sliderControl(title: "声音", symbol: "speaker.wave.2.fill", value: $volume)

            Text("这里的开关和滑块仅控制 Aetheris 的界面状态，不会修改真实 Mac 的 Wi‑Fi、蓝牙、亮度或音量。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 340)
        .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(.white.opacity(0.16))
        }
        .shadow(color: .black.opacity(0.3), radius: 24, y: 12)
    }

    private func controlToggle(title: String, symbol: String, isOn: Binding<Bool>, tint: Color) -> some View {
        Button {
            withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) { isOn.wrappedValue.toggle() }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: symbol)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isOn.wrappedValue ? .white : .secondary)
                    .frame(width: 26, height: 26)
                    .background(isOn.wrappedValue ? tint : Color(nsColor: .quaternaryLabelColor), in: Circle())
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.caption.weight(.medium))
                    Text(isOn.wrappedValue ? "打开" : "关闭")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(isOn.wrappedValue ? "打开" : "关闭")
    }

    private func sliderControl(title: String, symbol: String, value: Binding<Double>) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.caption)
                Slider(value: value, in: 0...1)
                    .tint(.white)
            }
        }
    }
}

struct NotificationCenterPanel: View {
    @Environment(WindowManager.self) private var windows

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("通知中心")
                    .font(.headline)
                Spacer()
                if !windows.notifications.isEmpty {
                    Button("清除") { windows.clearNotifications() }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
            }

            TimelineView(.periodic(from: .now, by: 60)) { context in
                VStack(alignment: .leading, spacing: 4) {
                    Text(context.date, format: .dateTime.weekday(.wide))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(context.date, format: .dateTime.month(.wide).day())
                        .font(.title3.weight(.semibold))
                    Text(context.date, format: .dateTime.hour().minute())
                        .font(.system(size: 40, weight: .light, design: .rounded))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            }

            if windows.notifications.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "bell.slash")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("没有新通知")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                ForEach(windows.notifications) { notification in
                    Button {
                        windows.open(notification.app)
                        windows.activePanel = nil
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            AppIcon(app: notification.app, size: 32)
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(notification.title).font(.caption.weight(.semibold))
                                    Spacer()
                                    Text(notification.time, style: .relative)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Text(notification.message)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(3)
                            }
                        }
                        .padding(12)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("移除通知") { windows.dismissNotification(id: notification.id) }
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 330)
        .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(.white.opacity(0.16))
        }
        .shadow(color: .black.opacity(0.3), radius: 24, y: 12)
    }
}

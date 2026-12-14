import SwiftUI

struct MissionControlView: View {
    @Environment(WorkspaceStore.self) private var store
    @Environment(WindowManager.self) private var windows

    var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .ignoresSafeArea()
                .onTapGesture { windows.hideMissionControl() }

            VStack(spacing: 28) {
                spacesBar
                windowGrid
                Text("点按窗口前往 · Esc 退出 · 顶部可添加桌面空间")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 48)
            .padding(.top, 56)
            .padding(.bottom, 40)
        }
        .onKeyPress(.escape) {
            windows.hideMissionControl()
            return .handled
        }
    }

    private var spacesBar: some View {
        HStack(spacing: 12) {
            ForEach(Array(windows.spaces.enumerated()), id: \.element.id) { index, space in
                Button {
                    windows.selectSpace(index)
                } label: {
                    VStack(spacing: 6) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8)
                                .fill(.regularMaterial)
                            Image(systemName: "menubar.rectangle")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                        }
                        .frame(width: 116, height: 68)
                        .overlay {
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(index == windows.currentSpaceIndex ? Color.white : Color.white.opacity(0.16),
                                        lineWidth: index == windows.currentSpaceIndex ? 2 : 1)
                        }
                        Text(space.name)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            }

            Button {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { windows.addSpace() }
            } label: {
                Image(systemName: "plus.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("添加桌面空间")
            .accessibilityLabel("添加桌面空间")
        }
    }

    private var windowGrid: some View {
        Group {
            if windows.windows.isEmpty {
                VStack(spacing: 16) {
                    Image(systemName: "rectangle.stack")
                        .font(.system(size: 52, weight: .light))
                        .foregroundStyle(.secondary)
                    Text("没有打开的窗口")
                        .font(.title3.weight(.medium))
                    Text("从 Dock 或启动台打开一个应用，窗口会出现在这里。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button("打开访达") {
                        windows.open(.finder)
                        windows.hideMissionControl()
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: 24)], spacing: 24) {
                    ForEach(windows.windows) { window in
                        Button {
                            windows.restore(id: window.id)
                            windows.hideMissionControl()
                        } label: {
                            VStack(spacing: 10) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 12)
                                        .fill(Color(nsColor: .windowBackgroundColor))
                                    VStack(spacing: 12) {
                                        Image(systemName: window.app.symbol)
                                            .font(.system(size: 44, weight: .light))
                                            .foregroundStyle(window.app.tint)
                                        Text(window.app.subtitle)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .multilineTextAlignment(.center)
                                            .padding(.horizontal)
                                    }
                                    if window.minimized {
                                        VStack {
                                            Spacer()
                                            Text("已最小化")
                                                .font(.caption2)
                                                .padding(6)
                                                .background(.thinMaterial, in: Capsule())
                                                .padding(8)
                                        }
                                    }
                                }
                                .aspectRatio(16 / 10, contentMode: .fit)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 12)
                                        .stroke(.white.opacity(0.18), lineWidth: 1)
                                }
                                .shadow(color: .black.opacity(0.28), radius: 16, y: 8)

                                Label(window.app.displayName, systemImage: window.app.symbol)
                                    .font(.callout.weight(.medium))
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: 1080)
            }
        }
    }
}

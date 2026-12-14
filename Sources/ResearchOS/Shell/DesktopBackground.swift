import SwiftUI
import AppKit

struct DesktopBackground: View {
    @Environment(WorkspaceStore.self) private var store
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            if let wallpaper = DesktopBackground.systemWallpaper() {
                Image(nsImage: wallpaper)
                    .resizable()
                    .scaledToFill()
            } else {
                LinearGradient(
                    colors: colorScheme == .dark
                        ? [Color(nsColor: .windowBackgroundColor), Color(nsColor: .underPageBackgroundColor)]
                        : [Color(nsColor: .windowBackgroundColor), Color(nsColor: .controlBackgroundColor)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }

            Color.black.opacity(colorScheme == .dark ? 0.10 : 0.04)

            if store.settings.showsDesktopGrid {
                Canvas { context, size in
                    let spacing: CGFloat = 32
                    var path = Path()
                    var x: CGFloat = 0
                    while x <= size.width {
                        path.move(to: CGPoint(x: x, y: 0))
                        path.addLine(to: CGPoint(x: x, y: size.height))
                        x += spacing
                    }
                    var y: CGFloat = 0
                    while y <= size.height {
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: size.width, y: y))
                        y += spacing
                    }
                    context.stroke(
                        path,
                        with: .color(.white.opacity(colorScheme == .dark ? 0.035 : 0.055)),
                        lineWidth: 0.5
                    )
                }
            }
        }
        .ignoresSafeArea()
    }

    private static func systemWallpaper() -> NSImage? {
        let workspace = NSWorkspace.shared
        guard let screen = NSScreen.main,
              let url = workspace.desktopImageURL(for: screen),
              let image = NSImage(contentsOf: url) else { return nil }
        return image
    }
}

struct DesktopWidgets: View {
    @Environment(WorkspaceStore.self) private var store
    @Environment(WindowManager.self) private var windows

    private var activeProject: ResearchProject? {
        store.projects.first { $0.status == .active }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.date, format: .dateTime.weekday(.wide).month(.wide).day())
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(context.date, format: .dateTime.hour().minute())
                        .font(.system(size: 40, weight: .light, design: .default))
                        .monospacedDigit()
                }
            }

            if let project = activeProject {
                Button {
                    windows.openProject(id: project.id)
                } label: {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("当前课题", systemImage: "folder")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text(project.name)
                            .font(.headline)
                            .lineLimit(2)
                        ProgressView(value: project.completion)
                        Text("\(project.tasks.filter(\.isDone).count)/\(project.tasks.count) 项任务已完成")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(16)
                    .frame(width: 240, alignment: .leading)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .frame(width: 256, alignment: .leading)
    }
}

struct DesktopIcons: View {
    let apps: [AppID]
    @Environment(WindowManager.self) private var windows

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            ForEach(apps) { app in
                Button {
                    windows.open(app)
                } label: {
                    VStack(spacing: 6) {
                        AppIcon(app: app, size: 52)
                        Text(app.displayName)
                            .font(.caption)
                            .lineLimit(1)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 4))
                            .foregroundStyle(.white)
                    }
                    .frame(width: 88)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

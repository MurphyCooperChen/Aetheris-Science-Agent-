import SwiftUI

struct AppIcon: View {
    let app: AppID
    var size: CGFloat = 44
    var useFullColor = true

    var body: some View {
        ZStack {
            if app == .finder && useFullColor {
                RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(red: 0.30, green: 0.72, blue: 0.98), Color(red: 0.12, green: 0.43, blue: 0.88)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                FinderFaceMark(size: size)
            } else {
                RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .overlay {
                        RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                            .fill(.regularMaterial)
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                            .stroke(.primary.opacity(0.16), lineWidth: 0.7)
                    }

                Image(systemName: app.symbol)
                    .font(.system(size: size * 0.46, weight: .regular))
                    .foregroundStyle(app == .settings ? Color.secondary : app.tint)
            }
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.16), radius: size * 0.08, y: size * 0.04)
        .accessibilityLabel(app.displayName)
    }
}

private struct FinderFaceMark: View {
    let size: CGFloat

    var body: some View {
        VStack(spacing: size * 0.09) {
            HStack(spacing: size * 0.17) {
                Capsule().fill(.white).frame(width: size * 0.075, height: size * 0.17)
                Capsule().fill(.white).frame(width: size * 0.075, height: size * 0.17)
            }
            Path { path in
                path.move(to: CGPoint(x: size * 0.29, y: size * 0.59))
                path.addQuadCurve(
                    to: CGPoint(x: size * 0.71, y: size * 0.59),
                    control: CGPoint(x: size * 0.50, y: size * 0.78)
                )
            }
            .stroke(.white, style: StrokeStyle(lineWidth: size * 0.055, lineCap: .round))
        }
        .offset(y: -size * 0.02)
    }
}

struct ResearchEmptyState: View {
    let symbol: String
    let title: String
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: symbol)
                .font(.system(size: 42, weight: .light))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.title3.weight(.semibold))
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }
}

struct StatTile: View {
    let title: String
    let value: String
    let symbol: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: symbol)
                    .foregroundStyle(tint)
                Spacer()
            }
            Text(value)
                .font(.system(size: 30, weight: .semibold, design: .rounded))
                .contentTransition(.numericText())
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(.white.opacity(0.08))
        }
    }
}

struct SectionHeading: View {
    let title: String
    var detail: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.headline)
            Spacer()
            if let detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct TagBadge: View {
    let text: String
    var tint: Color = .accentColor

    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(tint.opacity(0.13), in: Capsule())
            .foregroundStyle(tint)
    }
}

struct SidebarRow: View {
    let title: String
    var symbol: String?
    var count: Int?
    var isSelected: Bool = false

    var body: some View {
        HStack(spacing: 8) {
            if let symbol {
                Image(systemName: symbol)
                    .frame(width: 18)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            }
            Text(title)
                .lineLimit(1)
            Spacer(minLength: 4)
            if let count {
                Text("\(count)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .contentShape(Rectangle())
    }
}

struct WindowTrafficLight: View {
    enum Kind {
        case close, minimize, zoom

        var color: Color {
            switch self {
            case .close: Color(red: 1.0, green: 0.37, blue: 0.34)
            case .minimize: Color(red: 0.98, green: 0.73, blue: 0.23)
            case .zoom: Color(red: 0.20, green: 0.78, blue: 0.35)
            }
        }

        var symbol: String {
            switch self {
            case .close: "xmark"
            case .minimize: "minus"
            case .zoom: "arrow.up.left.and.arrow.down.right"
            }
        }

        var accessibilityName: String {
            switch self {
            case .close: "关闭窗口"
            case .minimize: "最小化窗口"
            case .zoom: "缩放窗口"
            }
        }
    }

    let kind: Kind
    let showGlyph: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(kind.color)
                    .overlay { Circle().stroke(.black.opacity(0.12), lineWidth: 0.5) }
                    .frame(width: 12, height: 12)
                Image(systemName: kind.symbol)
                    .font(.system(size: kind == .zoom ? 5.5 : 6.5, weight: .heavy))
                    .foregroundStyle(.black.opacity(0.55))
                    .opacity(showGlyph ? 1 : 0)
            }
            .frame(width: 16, height: 16)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(kind.accessibilityName)
    }
}

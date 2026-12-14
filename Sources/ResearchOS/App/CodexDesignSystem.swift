import SwiftUI

private struct AetherisFontSizeKey: EnvironmentKey {
    static let defaultValue: Double = 12
}

private struct AetherisReduceMotionKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var labCrewFontSize: Double {
        get { self[AetherisFontSizeKey.self] }
        set { self[AetherisFontSizeKey.self] = newValue }
    }

    var labCrewReduceMotion: Bool {
        get { self[AetherisReduceMotionKey.self] }
        set { self[AetherisReduceMotionKey.self] = newValue }
    }
}

struct CodexSidebarButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.82 : 1)
    }
}

struct CodexSidebarRow: ViewModifier {
    let isSelected: Bool
    let depth: CGFloat
    var compact: Bool = false
    var secondarySelection: Bool = false

    @Environment(\.labCrewFontSize) private var fontSize
    @Environment(\.labCrewReduceMotion) private var reduceMotion
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .font(.system(size: max(10.5, fontSize + (depth > 0 ? -0.5 : 0))))
            .foregroundStyle(isSelected ? CodexTheme.selectedText : (isHovered ? CodexTheme.text : CodexTheme.secondary))
            .padding(.leading, 8 + depth)
            .padding(.trailing, 6)
            .frame(maxWidth: .infinity, minHeight: compact ? 28 : 32, alignment: .leading)
            .background(backgroundColor, in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                if isSelected && !secondarySelection {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(CodexTheme.accent.opacity(0.22), lineWidth: 0.5)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 6))
            .onHover { hovering in
                if !compact && !reduceMotion {
                    withAnimation(.easeOut(duration: 0.1)) { isHovered = hovering }
                } else {
                    isHovered = hovering
                }
            }
    }

    private var backgroundColor: Color {
        if isSelected { return secondarySelection ? CodexTheme.selectedWeak : CodexTheme.selected }
        if isHovered { return CodexTheme.hover }
        return .clear
    }
}

extension View {
    func codexSidebarRow(
        selected: Bool = false,
        depth: CGFloat = 0,
        compact: Bool = false,
        secondarySelection: Bool = false
    ) -> some View {
        modifier(CodexSidebarRow(
            isSelected: selected, depth: depth, compact: compact,
            secondarySelection: secondarySelection
        ))
    }

    func codexCard(padding: CGFloat = 11) -> some View {
        self
            .padding(padding)
            .background(CodexTheme.raised, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .stroke(CodexTheme.border)
            }
    }
}

struct CodexButton: View {
    enum Style {
        case secondary
        case primary
        case ghost
    }

    let title: String
    var systemImage: String?
    var style: Style = .secondary
    var compact = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: compact ? 10 : 11, weight: .medium))
                }
                Text(title)
                    .font(.system(size: compact ? 10.5 : 11.5, weight: style == .primary ? .semibold : .regular))
            }
            .foregroundManageable(style == .primary ? CodexTheme.background : CodexTheme.text)
            .padding(.horizontal, compact ? 9 : 13)
            .frame(height: compact ? 27 : 31)
            .background(background, in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                if style == .secondary {
                    RoundedRectangle(cornerRadius: 6).stroke(CodexTheme.strongBorder)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var background: Color {
        switch style {
        case .primary: CodexTheme.text
        case .secondary: CodexTheme.input
        case .ghost: .clear
        }
    }
}

private extension View {
    @ViewBuilder
    func foregroundManageable(_ color: Color) -> some View {
        foregroundStyle(color)
    }
}

struct CodexIconButton: View {
    let systemImage: String
    var help: String?
    var size: CGFloat = 27
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(CodexTheme.secondary)
                .frame(width: max(28, size), height: max(28, size))
                .background(CodexTheme.raised.opacity(0.72), in: RoundedRectangle(cornerRadius: 6))
                .overlay {
                    RoundedRectangle(cornerRadius: 6).stroke(CodexTheme.border)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help ?? "")
    }
}

struct CodexSectionLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .tracking(0.4)
            .foregroundStyle(CodexTheme.tertiary)
            .textCase(.uppercase)
    }
}

extension Text {
    @MainActor
    func codexSectionLabel() -> some View {
        font(.system(size: 10, weight: .medium))
            .tracking(0.4)
            .foregroundStyle(CodexTheme.tertiary)
            .textCase(.uppercase)
    }
}

struct CodexEmptyPanel: View {
    let symbol: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(CodexTheme.tertiary)
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(CodexTheme.secondary)
            Text(message)
                .font(.system(size: 10.5))
                .foregroundStyle(CodexTheme.tertiary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 22)
        .padding(.vertical, 34)
    }
}

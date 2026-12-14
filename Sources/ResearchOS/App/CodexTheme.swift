import SwiftUI
import AppKit
import Observation

@MainActor
@Observable
final class AetherisThemeStore {
    static let shared = AetherisThemeStore()
    var settings = WorkspaceSettings()
}

@MainActor
enum CodexTheme {
    static func update(settings: WorkspaceSettings) {
        AetherisThemeStore.shared.settings = settings
    }

    private static func color(_ keyPath: KeyPath<ThemePalette, String>, fallback: NSColor) -> Color {
        // Resolve the palette lazily for the drawing appearance. A fixed
        // sRGB color keeps stale dark values on long-lived subviews when the
        // system appearance changes underneath SwiftUI.
        Color(nsColor: NSColor(name: nil) { appearance in
            let settings = AetherisThemeStore.shared.settings
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let palette = dark ? settings.customTheme.dark : settings.customTheme.light
            let contrast = settings.customTheme.contrast
            let base = nsColor(hex: palette[keyPath: keyPath])
                ?? resolved(fallback, for: appearance)
            if keyPath == \.secondaryText {
                let primary = resolved(nsColor(hex: palette.text) ?? .textColor, for: appearance)
                var adjusted = base
                if contrast >= 1 {
                    adjusted = blend(base, primary, amount: (contrast - 1) * 1.8)
                } else {
                    let background = resolved(nsColor(hex: palette.background) ?? .windowBackgroundColor, for: appearance)
                    adjusted = blend(base, background, amount: (1 - contrast) * 0.55)
                }
                let backgrounds = [palette.background, palette.sidebar, palette.inspector]
                    .compactMap(nsColor(hex:))
                let surface = mostDemandingSurface(backgrounds, for: appearance)
                return ensuringContrast(adjusted, background: surface, minimum: 5.0, dark: dark)
            }
            if keyPath == \.border {
                let multiplier = max(0, 1 + (contrast - 1) * 1.8)
                return base.withAlphaComponent(min(1, max(0, base.alphaComponent * multiplier)))
            }
            return base
        })
    }

    private static var isDarkAppearance: Bool {
        switch AetherisThemeStore.shared.settings.appearance {
        case .dark: true
        case .light: false
        case .system:
            NSApplication.shared.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
    }

    static var background: Color { color(\.background, fallback: NSColor(red: 0.102, green: 0.098, blue: 0.098, alpha: 1)) }
    static var sidebar: Color { color(\.sidebar, fallback: NSColor(white: 0.16, alpha: 1)) }
    static var inspector: Color { color(\.inspector, fallback: NSColor(white: 0.11, alpha: 1)) }
    static var raised: Color { color(\.raised, fallback: NSColor(white: 0.15, alpha: 1)) }
    static var input: Color { color(\.input, fallback: NSColor(white: 0.15, alpha: 1)) }
    static var text: Color { color(\.text, fallback: .labelColor) }
    static var secondary: Color { color(\.secondaryText, fallback: .secondaryLabelColor) }
    static var border: Color { color(\.border, fallback: NSColor.separatorColor) }

    // Tertiary captions stay quieter than secondary text, but remain at or
    // above the same small-text contrast floor after compositing.
    static var tertiary: Color { secondary.opacity(0.92) }
    static var strongBorder: Color { border.opacity(1.65) }
    static var selected: Color { accent.opacity(isDarkAppearance ? 0.24 : 0.16) }
    static var selectedWeak: Color { accent.opacity(isDarkAppearance ? 0.12 : 0.075) }
    static var selectedText: Color { isDarkAppearance ? Color.white : text }
    static var hover: Color { primaryOverlay.opacity(isDarkAppearance ? 0.085 : 0.045) }
    static var subtleFill: Color { primaryOverlay.opacity(isDarkAppearance ? 0.055 : 0.028) }
    static var faintFill: Color { primaryOverlay.opacity(isDarkAppearance ? 0.028 : 0.016) }
    static var pressedFill: Color { primaryOverlay.opacity(isDarkAppearance ? 0.14 : 0.075) }
    private static var primaryOverlay: Color { isDarkAppearance ? Color.white : Color.black }

    static var accent: Color {
        Color(hex: AetherisThemeStore.shared.settings.customTheme.accent) ?? .accentColor
    }

    static var green: Color { dynamic(dark: NSColor(red: 0.47, green: 0.72, blue: 0.53, alpha: 1), light: NSColor(red: 0.20, green: 0.45, blue: 0.27, alpha: 1)) }
    static var orange: Color { dynamic(dark: NSColor(red: 0.84, green: 0.64, blue: 0.42, alpha: 1), light: NSColor(red: 0.62, green: 0.36, blue: 0.13, alpha: 1)) }
    static var blue: Color { dynamic(dark: NSColor(red: 0.55, green: 0.66, blue: 0.79, alpha: 1), light: NSColor(red: 0.25, green: 0.43, blue: 0.62, alpha: 1)) }
    static var purple: Color { dynamic(dark: NSColor(red: 0.70, green: 0.60, blue: 0.78, alpha: 1), light: NSColor(red: 0.46, green: 0.32, blue: 0.58, alpha: 1)) }

    static let sidebarWidth: CGFloat = 236
    static let inspectorWidth: CGFloat = 312
    static let topBarHeight: CGFloat = 52
    static let cornerRadius: CGFloat = 8

    static func accent(named name: String) -> Color {
        if name == AetherisThemeStore.shared.settings.accentName { return accent }
        return switch name {
        case "雾蓝": Color(hex: "#78A6C8") ?? blue
        case "苔绿": Color(hex: "#7FA985") ?? green
        case "陶橙": Color(hex: "#D09A68") ?? orange
        case "暮紫": purple
        default: text
        }
    }

    private static func nsColor(hex: String) -> NSColor? {
        guard let color = Color(hex: hex) else { return nil }
        return NSColor(color)
    }

    private static func resolved(_ color: NSColor, for appearance: NSAppearance) -> NSColor {
        var result: NSColor?
        appearance.performAsCurrentDrawingAppearance {
            result = color.usingColorSpace(.sRGB)
        }
        return result ?? color
    }

    private static func blend(_ first: NSColor, _ second: NSColor, amount: Double) -> NSColor {
        guard let a = first.usingColorSpace(.sRGB),
              let b = second.usingColorSpace(.sRGB) else { return first }
        let t = min(1, max(0, amount))
        return NSColor(
            srgbRed: a.redComponent * (1 - t) + b.redComponent * t,
            green: a.greenComponent * (1 - t) + b.greenComponent * t,
            blue: a.blueComponent * (1 - t) + b.blueComponent * t,
            alpha: 1
        )
    }

    private static func mostDemandingSurface(_ colors: [NSColor], for appearance: NSAppearance) -> NSColor {
        let resolvedColors = colors.map { resolved($0, for: appearance) }
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            // Lighter surfaces reduce contrast for light text.
            return resolvedColors.max(by: { relativeLuminance($0) < relativeLuminance($1) })
                ?? NSColor(white: 0.15, alpha: 1)
        }
        // Darker surfaces reduce contrast for dark text.
        return resolvedColors.min(by: { relativeLuminance($0) < relativeLuminance($1) })
            ?? NSColor(white: 0.95, alpha: 1)
    }

    private static func ensuringContrast(_ color: NSColor, background: NSColor, minimum: Double, dark: Bool) -> NSColor {
        guard let foreground = color.usingColorSpace(.sRGB),
              let surface = background.usingColorSpace(.sRGB) else { return color }
        if contrastRatio(foreground, surface) >= minimum { return foreground }
        let target = dark ? NSColor.white : NSColor.black
        var low = 0.0
        var high = 1.0
        var result = foreground
        // Binary search avoids blindly over-brightening all secondary text.
        for _ in 0..<18 {
            let mid = (low + high) / 2
            let candidate = blend(foreground, target, amount: mid)
            if contrastRatio(candidate, surface) >= minimum {
                high = mid
                result = candidate
            } else {
                low = mid
            }
        }
        return result
    }

    static func contrastRatio(_ first: NSColor, _ second: NSColor) -> Double {
        guard let a = first.usingColorSpace(.sRGB), let b = second.usingColorSpace(.sRGB) else { return 1 }
        let l1 = relativeLuminance(a)
        let l2 = relativeLuminance(b)
        let lighter = max(l1, l2)
        let darker = min(l1, l2)
        return (lighter + 0.05) / (darker + 0.05)
    }

    private static func relativeLuminance(_ color: NSColor) -> Double {
        func linearize(_ component: CGFloat) -> Double {
            let value = Double(component)
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(color.redComponent)
            + 0.7152 * linearize(color.greenComponent)
            + 0.0722 * linearize(color.blueComponent)
    }

    private static func dynamic(dark: NSColor, light: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }
}

extension Color {
    init?(hex: String) {
        var value = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("#") { value.removeFirst() }
        guard value.count == 6 || value.count == 8,
              let number = UInt64(value, radix: 16) else { return nil }
        let r, g, b, a: Double
        if value.count == 8 {
            r = Double((number >> 24) & 0xFF) / 255
            g = Double((number >> 16) & 0xFF) / 255
            b = Double((number >> 8) & 0xFF) / 255
            a = Double(number & 0xFF) / 255
        } else {
            r = Double((number >> 16) & 0xFF) / 255
            g = Double((number >> 8) & 0xFF) / 255
            b = Double(number & 0xFF) / 255
            a = 1
        }
        self.init(.sRGB, red: r, green: g, blue: b, opacity: a)
    }

    var hexString: String? {
        let ns = NSColor(self).usingColorSpace(.sRGB)
        guard let ns else { return nil }
        if ns.alphaComponent < 0.999 {
            return String(
                format: "#%02X%02X%02X%02X",
                Int(round(ns.redComponent * 255)), Int(round(ns.greenComponent * 255)),
                Int(round(ns.blueComponent * 255)), Int(round(ns.alphaComponent * 255))
            )
        }
        return String(format: "#%02X%02X%02X", Int(round(ns.redComponent * 255)), Int(round(ns.greenComponent * 255)), Int(round(ns.blueComponent * 255)))
    }
}

private struct AetherisThemeRefreshKey: EnvironmentKey {
    static let defaultValue: Int = 0
}

extension EnvironmentValues {
    var labCrewThemeRefresh: Int {
        get { self[AetherisThemeRefreshKey.self] }
        set { self[AetherisThemeRefreshKey.self] = newValue }
    }
}

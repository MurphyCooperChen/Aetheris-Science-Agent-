import XCTest
import SwiftUI
@testable import ResearchOS

final class ThemeSettingsTests: XCTestCase {
    func testLegacyAccentMigratesToCustomTheme() throws {
        let json = """
        {"appearance":"深色","accentName":"雾蓝","fontSize":12}
        """
        let settings = try JSONDecoder().decode(WorkspaceSettings.self, from: Data(json.utf8))
        XCTAssertEqual(settings.customTheme.presetID, "雾蓝")
        XCTAssertEqual(settings.customTheme.accent, "#7F9DB9")
        XCTAssertEqual(settings.appearance, .dark)
    }

    func testThemeRoundTripAndColorValidation() throws {
        var settings = WorkspaceSettings()
        settings.customTheme = CustomTheme.presets.first(where: { $0.presetID == "ocean" }) ?? .default
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(WorkspaceSettings.self, from: data)
        XCTAssertEqual(decoded.customTheme, settings.customTheme)
        XCTAssertEqual(Color(hex: "#78A6C8")?.hexString, "#78A6C8")
        XCTAssertNil(Color(hex: "not-a-color"))
        XCTAssertNil(Color(hex: "#12345"))
    }

    func testOutOfRangeContrastAndFontAreClamped() throws {
        let json = """
        {"fontSize":99,"customTheme":{"presetID":"custom","accent":"#FFFFFF","contrast":9,"dark":{"background":"#000000","sidebar":"#111111","inspector":"#111111","raised":"#222222","input":"#222222","text":"#FFFFFF","secondaryText":"#CCCCCC","border":"#FFFFFF20"},"light":{"background":"#FFFFFF","sidebar":"#EEEEEE","inspector":"#FAFAFA","raised":"#F0F0F0","input":"#FFFFFF","text":"#000000","secondaryText":"#333333","border":"#00000020"}}}
        """
        let settings = try JSONDecoder().decode(WorkspaceSettings.self, from: Data(json.utf8))
        XCTAssertEqual(settings.fontSize, 16)
        XCTAssertEqual(settings.customTheme.contrast, 1.2)
    }

    func testInvalidCustomThemeFallsBackToLegacyAccent() throws {
        let json = """
        {"accentName":"陶橙","customTheme":{"presetID":"broken","accent":"#NOT_A_COLOR","contrast":1,"dark":{"background":"#000000","sidebar":"#111111","inspector":"#111111","raised":"#222222","input":"#222222","text":"#FFFFFF","secondaryText":"#CCCCCC","border":"#FFFFFF20"},"light":{"background":"#FFFFFF","sidebar":"#EEEEEE","inspector":"#FAFAFA","raised":"#F0F0F0","input":"#FFFFFF","text":"#000000","secondaryText":"#333333","border":"#00000020"}}}
        """
        let settings = try JSONDecoder().decode(WorkspaceSettings.self, from: Data(json.utf8))
        XCTAssertEqual(settings.customTheme.accent, "#D39A66")
        XCTAssertNotEqual(settings.customTheme.presetID, "broken")
    }

    func testMalformedThemeDoesNotRejectWorkspaceSettings() throws {
        let json = """
        {"accentName":"苔绿","customTheme":{"presetID":"broken","accent":42,"dark":{},"light":{}}}
        """
        let settings = try JSONDecoder().decode(WorkspaceSettings.self, from: Data(json.utf8))
        XCTAssertEqual(settings.customTheme.accent, "#78A884")
        XCTAssertEqual(settings.customTheme.dark.background, ThemePalette.graphiteDark.background)
    }

    func testPresetsHaveUniqueIDsAndValidColors() {
        XCTAssertEqual(Set(CustomTheme.presets.map(\.presetID)).count, CustomTheme.presets.count)
        for preset in CustomTheme.presets {
            XCTAssertNotNil(Color(hex: preset.accent), preset.presetID)
            for palette in [preset.dark, preset.light] {
                XCTAssertNotNil(Color(hex: palette.background))
                XCTAssertNotNil(Color(hex: palette.sidebar))
                XCTAssertNotNil(Color(hex: palette.inspector))
                XCTAssertNotNil(Color(hex: palette.raised))
                XCTAssertNotNil(Color(hex: palette.input))
                XCTAssertNotNil(Color(hex: palette.text))
                XCTAssertNotNil(Color(hex: palette.secondaryText))
                XCTAssertNotNil(Color(hex: palette.border))
            }
        }
    }

    @MainActor
    func testThemeColorsResolveForEachAppearanceFromSameSettings() {
        let settings = WorkspaceSettings()
        CodexTheme.update(settings: settings)
        let light = NSAppearance(named: .aqua)!
        let dark = NSAppearance(named: .darkAqua)!

        let lightText = resolvedHex(CodexTheme.text, appearance: light)
        let darkText = resolvedHex(CodexTheme.text, appearance: dark)
        XCTAssertEqual(lightText, settings.customTheme.light.text.uppercased())
        XCTAssertEqual(darkText, settings.customTheme.dark.text.uppercased())
        XCTAssertNotEqual(lightText, darkText)

        let lightBackground = resolvedHex(CodexTheme.background, appearance: light)
        let darkBackground = resolvedHex(CodexTheme.background, appearance: dark)
        XCTAssertEqual(lightBackground, settings.customTheme.light.background.uppercased())
        XCTAssertEqual(darkBackground, settings.customTheme.dark.background.uppercased())
    }

    @MainActor
    func testEveryPresetSecondaryTextMeetsSmallTextContrastOnAllShellSurfaces() {
        let darkAppearance = NSAppearance(named: .darkAqua)!
        let lightAppearance = NSAppearance(named: .aqua)!
        for preset in CustomTheme.presets {
            var settings = WorkspaceSettings()
            settings.customTheme = preset
            CodexTheme.update(settings: settings)
            for (appearance, palette) in [(darkAppearance, preset.dark), (lightAppearance, preset.light)] {
                for backgroundHex in [palette.background, palette.sidebar, palette.inspector] {
                    guard let background = resolvedNSColor(NSColor(Color(hex: backgroundHex)!), appearance: appearance),
                          let foreground = resolvedNSColor(NSColor(CodexTheme.secondary), appearance: appearance) else {
                        return XCTFail("无法解析 \(preset.presetID) 的颜色")
                    }
                    let ratio = CodexTheme.contrastRatio(foreground, background)
                    XCTAssertGreaterThanOrEqual(ratio, 5.0, "\(preset.presetID) \(backgroundHex) contrast=\(ratio)")
                }
            }
        }
    }

    @MainActor
    func testVSCodeDarkPresetUsesNeutralSurfacesAndBrightText() throws {
        let preset = try XCTUnwrap(CustomTheme.presets.first { $0.presetID == "vscode-dark" })
        XCTAssertEqual(preset.dark.background, "#1E1E1E")
        XCTAssertEqual(preset.dark.sidebar, "#252526")
        XCTAssertEqual(preset.dark.text, "#F5F5F5")
        XCTAssertEqual(CustomTheme().presetName, "石墨")
        var settings = WorkspaceSettings()
        settings.customTheme = preset
        CodexTheme.update(settings: settings)
        let appearance = NSAppearance(named: .darkAqua)!
        let secondary = try XCTUnwrap(resolvedNSColor(NSColor(CodexTheme.secondary), appearance: appearance))
        let background = try XCTUnwrap(resolvedNSColor(NSColor(CodexTheme.background), appearance: appearance))
        XCTAssertGreaterThanOrEqual(CodexTheme.contrastRatio(secondary, background), 7.0)
    }

    private func resolvedHex(_ color: Color, appearance: NSAppearance) -> String? {
        resolvedNSColor(NSColor(color), appearance: appearance).flatMap { Color(nsColor: $0).hexString }
    }

    private func resolvedNSColor(_ color: NSColor, appearance: NSAppearance) -> NSColor? {
        var resolved: NSColor?
        appearance.performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.sRGB)
        }
        return resolved
    }
}

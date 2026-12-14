import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ThemeStudioView: View {
    @Binding var settings: WorkspaceSettings
    @State private var editingMode: AppearanceMode = .dark
    @State private var showingImporter = false
    @State private var message: String?

    private var palettePath: WritableKeyPath<CustomTheme, ThemePalette> {
        editingMode == .light ? \.light : \.dark
    }

    private var accentHex: Binding<String> {
        Binding {
            settings.customTheme.accent
        } set: { value in
            guard settings.customTheme.accent != value else { return }
            settings.customTheme.accent = value
            if Color(hex: value) != nil {
                settings.customTheme.presetID = "custom"
            }
        }
    }

    private var contrast: Binding<Double> {
        Binding {
            settings.customTheme.contrast
        } set: { value in
            settings.customTheme.contrast = value
            settings.customTheme.presetID = "custom"
        }
    }

    private func paletteHex(_ keyPath: WritableKeyPath<ThemePalette, String>) -> Binding<String> {
        let path = palettePath.appending(path: keyPath)
        return Binding {
            settings.customTheme[keyPath: path]
        } set: { value in
            guard settings.customTheme[keyPath: path] != value else { return }
            settings.customTheme[keyPath: path] = value
            if Color(hex: value) != nil {
                settings.customTheme.presetID = "custom"
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("主题工作室")
                        .font(.system(size: 12, weight: .semibold))
                    Text("颜色立即应用到当前工作区；导入只读取主题 JSON，不执行任何内容。")
                        .font(.system(size: 10))
                        .foregroundStyle(CodexTheme.tertiary)
                }
                Spacer()
                Button("导入…") { showingImporter = true }
                Button("导出…") { exportTheme() }
                Button("恢复默认") { settings.customTheme = .default }
            }

            presetGrid

            HStack(alignment: .top, spacing: 22) {
                VStack(alignment: .leading, spacing: 12) {
                    LabeledContent("强调色") {
                        HStack(spacing: 8) {
                            ColorPicker("强调色", hex: accentHex)
                                .labelsHidden()
                            Text(settings.customTheme.accent.uppercased())
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(CodexTheme.secondary)
                                .frame(width: 72, alignment: .trailing)
                        }
                    }
                    LabeledContent("对比度") {
                        HStack(spacing: 8) {
                            Slider(value: contrast, in: 0.85...1.18, step: 0.01)
                                .frame(width: 150)
                            Text("\(Int(settings.customTheme.contrast * 100))%")
                                .font(.system(size: 9.5, design: .monospaced))
                                .frame(width: 38)
                        }
                    }
                    Picker("编辑调色板", selection: $editingMode) {
                        Text("深色").tag(AppearanceMode.dark)
                        Text("浅色").tag(AppearanceMode.light)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 180)

                    paletteEditor
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                themePreview
                    .frame(width: 310, height: 238)
            }

            if let message {
                Text(message)
                    .font(.system(size: 10))
                    .foregroundStyle(CodexTheme.secondary)
            }
        }
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            importTheme(result)
        }
    }

    private var presetGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 8)], spacing: 8) {
            ForEach(CustomTheme.presets, id: \.presetID) { preset in
                Button {
                    settings.customTheme = preset
                    settings.accentName = preset.presetName
                } label: {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(Color(hex: preset.dark.sidebar) ?? .gray)
                            RoundedRectangle(cornerRadius: 3)
                                .fill(Color(hex: preset.dark.background) ?? .black)
                            RoundedRectangle(cornerRadius: 3)
                                .fill(Color(hex: preset.accent) ?? .accentColor)
                        }
                        .frame(height: 28)
                        Text(preset.presetName)
                            .font(.system(size: 10, weight: .medium))
                            .lineLimit(1)
                    }
                    .padding(8)
                    .background(CodexTheme.subtleFill, in: RoundedRectangle(cornerRadius: 7))
                    .overlay {
                        RoundedRectangle(cornerRadius: 7)
                            .stroke(settings.customTheme.presetID == preset.presetID ? CodexTheme.accent : CodexTheme.border)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var paletteEditor: some View {
        VStack(spacing: 8) {
            colorRow("主背景", keyPath: \.background)
            colorRow("侧栏", keyPath: \.sidebar)
            colorRow("检查器", keyPath: \.inspector)
            colorRow("卡片 / 凸起", keyPath: \.raised)
            colorRow("输入框", keyPath: \.input)
            colorRow("主文字", keyPath: \.text)
            colorRow("次要文字", keyPath: \.secondaryText)
            colorRow("分隔线", keyPath: \.border)
        }
    }

    private func colorRow(_ title: String, keyPath: WritableKeyPath<ThemePalette, String>) -> some View {
        let hex = paletteHex(keyPath)
        return HStack {
            Text(title)
                .font(.system(size: 10.5))
                .foregroundStyle(CodexTheme.secondary)
                .frame(width: 82, alignment: .leading)
            ColorPicker(title, hex: hex)
                .labelsHidden()
            TextField("#RRGGBB", text: hex)
                .font(.system(size: 9.5, design: .monospaced))
                .textFieldStyle(.roundedBorder)
                .frame(width: 104)
            Spacer()
        }
    }

    private var themePreview: some View {
        let p = editingMode == .light ? settings.customTheme.light : settings.customTheme.dark
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    Circle().fill(Color(hex: settings.customTheme.accent) ?? .accentColor).frame(width: 8, height: 8)
                    previewLine(width: 64, color: p.secondaryText)
                    previewLine(width: 78, color: p.secondaryText)
                    RoundedRectangle(cornerRadius: 4)
                        .fill((Color(hex: settings.customTheme.accent) ?? .accentColor).opacity(0.22))
                        .frame(height: 22)
                        .overlay(alignment: .leading) {
                            previewLine(width: 52, color: p.text).padding(.leading, 7)
                        }
                    Spacer()
                    previewLine(width: 70, color: p.secondaryText)
                }
                .padding(10)
                .frame(width: 82)
                .frame(maxHeight: .infinity)
                .background(Color(hex: p.sidebar))

                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        previewLine(width: 84, color: p.text)
                        Spacer()
                        RoundedRectangle(cornerRadius: 4).fill(Color(hex: p.raised) ?? .gray).frame(width: 54, height: 18)
                    }
                    RoundedRectangle(cornerRadius: 7)
                        .fill(Color(hex: p.raised) ?? .gray)
                        .frame(height: 62)
                        .overlay(alignment: .topLeading) {
                            VStack(alignment: .leading, spacing: 6) {
                                previewLine(width: 90, color: p.text)
                                previewLine(width: 142, color: p.secondaryText)
                                previewLine(width: 118, color: p.secondaryText)
                            }
                            .padding(10)
                        }
                    HStack {
                        Text("批准一次")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(Color(hex: p.background) ?? .black)
                            .padding(.horizontal, 9)
                            .frame(height: 22)
                            .background(Color(hex: p.text) ?? .white, in: RoundedRectangle(cornerRadius: 5))
                        Spacer()
                    }
                    Spacer()
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color(hex: p.input) ?? .gray)
                        .frame(height: 42)
                        .overlay(alignment: .topLeading) {
                            previewLine(width: 110, color: p.secondaryText).padding(10)
                        }
                }
                .padding(11)
                .background(Color(hex: p.background))

                VStack(alignment: .leading, spacing: 7) {
                    previewLine(width: 36, color: p.text)
                    RoundedRectangle(cornerRadius: 5).fill(Color(hex: p.raised) ?? .gray).frame(height: 38)
                    RoundedRectangle(cornerRadius: 5).fill(Color(hex: p.raised) ?? .gray).frame(height: 38)
                    Spacer()
                }
                .padding(9)
                .frame(width: 66)
                .background(Color(hex: p.inspector))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10).stroke(CodexTheme.strongBorder)
        }
        .accessibilityLabel("主题实时预览")
    }

    private func previewLine(width: CGFloat, color: String) -> some View {
        RoundedRectangle(cornerRadius: 2)
            .fill(Color(hex: color) ?? .secondary)
            .opacity(0.62)
            .frame(width: width, height: 5)
    }

    private func exportTheme() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Aetheris-Theme-\(settings.customTheme.presetID).json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(settings.customTheme).write(to: url, options: .atomic)
            message = "主题已导出。"
        } catch {
            message = "导出失败：\(error.localizedDescription)"
        }
    }

    private func importTheme(_ result: Result<[URL], Error>) {
        do {
            guard let url = try result.get().first else { return }
            guard url.startAccessingSecurityScopedResource() else { return }
            defer { url.stopAccessingSecurityScopedResource() }
            let data = try Data(contentsOf: url)
            var theme = try JSONDecoder().decode(CustomTheme.self, from: data)
            guard theme.hasValidColors, theme.contrast.isFinite else {
                message = "无法导入：主题文件包含无效的颜色值。"
                return
            }
            theme.contrast = min(1.18, max(0.85, theme.contrast))
            theme.presetID = "custom"
            settings.customTheme = theme
            message = "主题已导入并应用。"
        } catch {
            message = "无法导入：主题文件格式或颜色值无效。"
        }
    }

}

private extension ColorPicker where Label == Text {
    init(_ title: String, hex: Binding<String>) {
        let binding = Binding<Color>(
            get: { Color(hex: hex.wrappedValue) ?? .gray },
            set: { color in
                if let value = color.hexString { hex.wrappedValue = value }
            }
        )
        self.init(title, selection: binding, supportsOpacity: true)
    }
}

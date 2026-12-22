import SwiftUI
import AppKit
import ApplicationServices
import CoreGraphics
import CryptoKit

/// Shared Qoder-inspired row primitives. Every non-executable control carries
/// its reason in the row and through its accessibility help text.
struct SettingsPageScaffold<Content: View>: View {
    let section: AetherisSettingsSection
    let subtitle: String
    @ViewBuilder let content: Content

    var body: some View {
        SettingsScrollPage(section: section, subtitle: subtitle) {
            content
        }
    }
}

private struct SettingsFocusFeatureKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    var settingsFocusFeatureID: String? {
        get { self[SettingsFocusFeatureKey.self] }
        set { self[SettingsFocusFeatureKey.self] = newValue }
    }
}

struct SettingsScrollPage<Content: View>: View {
    let section: AetherisSettingsSection
    let subtitle: String
    var showsHeader: Bool = true
    @ViewBuilder let content: Content
    @Environment(\.settingsFocusFeatureID) private var focusFeatureID

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if showsHeader {
                        SettingsPageHeader(title: section.title, subtitle: subtitle)
                    }
                    content
                }
                .frame(maxWidth: 790, alignment: .leading)
                .padding(.horizontal, 30)
                .padding(.top, 28)
                .padding(.bottom, 42)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.automatic)
            .onAppear { scrollToFocus(proxy) }
            .onChange(of: focusFeatureID) { _, _ in scrollToFocus(proxy) }
        }
    }

    private func scrollToFocus(_ proxy: ScrollViewProxy) {
        guard let focusFeatureID else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            withAnimation(.easeOut(duration: 0.16)) {
                proxy.scrollTo(focusFeatureID, anchor: .center)
            }
        }
    }
}

struct SettingsPageHeader: View {
    let title: String
    let subtitle: String
    var trailing: AnyView? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 7) {
                Text(title)
                    .font(.system(size: 23, weight: .semibold))
                    .foregroundStyle(CodexTheme.text)
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(CodexTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(2)
            }
            Spacer(minLength: 12)
            if let trailing { trailing }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SettingsGroupCard<Content: View>: View {
    let title: String
    var content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(CodexTheme.text)
                .padding(.leading, 2)
            VStack(spacing: 0) {
                content
            }
            .background(CodexTheme.subtleFill, in: RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .stroke(CodexTheme.border)
            }
        }
    }
}

struct SettingsRow<Accessory: View>: View {
    let icon: String
    let title: String
    let detail: String
    var badge: String? = nil
    var availability: SettingsAvailability = .readOnly
    var reason: String? = nil
    var showsDivider: Bool = true
    @ViewBuilder var accessory: Accessory

    init(
        feature: SettingsFeature,
        badge: String? = nil,
        showsDivider: Bool = true,
        @ViewBuilder accessory: () -> Accessory
    ) {
        icon = feature.symbol
        title = feature.title
        detail = feature.detail
        availability = feature.availability
        reason = feature.reason
        self.badge = badge
        self.showsDivider = showsDivider
        self.accessory = accessory()
    }

    init(
        icon: String,
        title: String,
        detail: String,
        badge: String? = nil,
        availability: SettingsAvailability = .readOnly,
        reason: String? = nil,
        showsDivider: Bool = true,
        @ViewBuilder accessory: () -> Accessory
    ) {
        self.icon = icon
        self.title = title
        self.detail = detail
        self.badge = badge
        self.availability = availability
        self.reason = reason
        self.showsDivider = showsDivider
        self.accessory = accessory()
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(CodexTheme.secondary)
                    .frame(width: 29, height: 29)
                    .background(CodexTheme.faintFill, in: RoundedRectangle(cornerRadius: 7))
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 7) {
                        Text(title)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(CodexTheme.text)
                        if let badge {
                            SettingsBadge(text: badge, kind: badge == "New" ? .new : .beta)
                        }
                        if availability == .unavailable {
                            Text("当前不可用")
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(CodexTheme.tertiary)
                                .padding(.horizontal, 6)
                                .frame(height: 17)
                                .background(CodexTheme.faintFill, in: Capsule())
                        }
                    }
                    Text(detail)
                        .font(.system(size: 10.5))
                        .foregroundStyle(CodexTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .lineSpacing(2)
                    if availability == .unavailable, let reason, !reason.isEmpty {
                        Label(reason, systemImage: "lock.circle")
                            .font(.system(size: 9.5))
                            .foregroundStyle(CodexTheme.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 1)
                    }
                }
                Spacer(minLength: 16)
                accessory
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.top, 2)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .contentShape(Rectangle())
            .opacity(availability == .unavailable ? 0.82 : 1)
            if showsDivider {
                Divider()
                    .overlay(CodexTheme.border.opacity(0.65))
                    .padding(.leading, 55)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityHint(availability == .unavailable ? (reason ?? "当前版本不支持该能力。") : "")
        .help(reason ?? "")
    }
}

struct SettingsSwitch: View {
    @Binding var isOn: Bool
    var accessibilityName: String = "开关"

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule()
                    .fill(isOn ? CodexTheme.accent : CodexTheme.strongBorder.opacity(0.55))
                Circle()
                    .fill(Color.white)
                    .shadow(color: .black.opacity(0.12), radius: 1, y: 0.5)
                    .padding(2)
            }
            .frame(width: 38, height: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityName)
        .accessibilityValue(isOn ? "1" : "0")
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
    }
}

struct SettingsBadge: View {
    enum Kind { case beta, new }
    let text: String
    let kind: Kind

    var body: some View {
        Text(text)
            .font(.system(size: 8.5, weight: .semibold))
            .foregroundStyle(kind == .beta ? CodexTheme.blue : CodexTheme.green)
            .padding(.horizontal, 6)
            .frame(height: 17)
            .background((kind == .beta ? CodexTheme.blue : CodexTheme.green).opacity(0.12), in: Capsule())
    }
}

struct SettingsEmptyState: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .light))
                .foregroundStyle(CodexTheme.tertiary)
                .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(CodexTheme.text)
                Text(detail)
                    .font(.system(size: 10.5))
                    .foregroundStyle(CodexTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SettingsStatCard: View {
    let value: String
    let title: String

    var body: some View {
        VStack(spacing: 7) {
            Text(value)
                .font(.system(size: 24, weight: .medium, design: .rounded))
                .foregroundStyle(CodexTheme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(title)
                .font(.system(size: 10))
                .foregroundStyle(CodexTheme.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
    }
}

struct SettingsUnavailableToggle: View {
    let reason: String
    @State private var off = false

    var body: some View {
        Toggle("", isOn: $off)
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .disabled(true)
            .help(reason)
            .accessibilityLabel("不可用：\(reason)")
    }
}

struct SettingsUnavailableButton: View {
    let title: String
    let reason: String

    var body: some View {
        Button(title) {}
            .controlSize(.small)
            .disabled(true)
            .help(reason)
            .accessibilityLabel("\(title)（当前不可用：\(reason)）")
    }
}

struct SettingsUnavailablePicker: View {
    let title: String
    let reason: String

    var body: some View {
        Picker("", selection: .constant(title)) {
            Text(title).tag(title)
        }
        .labelsHidden()
        .frame(width: 142)
        .controlSize(.small)
        .disabled(true)
        .help(reason)
        .accessibilityLabel("不可用：\(reason)")
    }
}

struct SettingsReadOnlyValue: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, design: .monospaced))
            .foregroundStyle(CodexTheme.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .help(text)
    }
}

struct SettingsCopyButton: View {
    let text: String
    var title = "复制"

    var body: some View {
        Button(title) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        .controlSize(.small)
    }
}

@MainActor
enum SettingsDiagnostics {
    static func reportText(store: WorkspaceStore, account: CloudSessionCoordinator?) -> String {
        let runsURL = store.supportDirectory.appendingPathComponent("Runs/agent-runs.json")
        let runCount = (try? Data(contentsOf: runsURL)).flatMap { data -> Int? in
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            return (object["runs"] as? [Any])?.count
        } ?? 0
        let pathDigest = SHA256.hash(data: Data(store.supportDirectory.path.utf8))
            .prefix(12).map { String(format: "%02x", $0) }.joined()
        let redactedBaseURL = account.map { Self.redactedOrigin($0.baseURL) } ?? "未加载"
        return """
        Aetheris 诊断信息（不含 API Key、会话令牌、研究正文或工作区路径）
        版本：\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "未知")
        工作区指纹：\(pathDigest)
        项目：\(store.projects.count)；论文：\(store.papers.count)；数据集：\(store.datasets.count)
        Agent 运行记录：\(runCount)
        云端账户：\(account?.isSignedIn == true ? "已登录" : "未登录/本地模式")
        模型中继：\(redactedBaseURL)
        系统：\(ProcessInfo.processInfo.operatingSystemVersionString)
        """
    }

    private static func redactedOrigin(_ url: URL) -> String {
        guard let origin = try? ConnectionPolicy.origin(from: url) else { return "[INVALID_URL]" }
        return origin.description
    }

    static func openNotificationSettings() {
        openSystemSettings("com.apple.Notifications-Settings")
    }

    static func openPrivacySettings(_ pane: String) {
        openSystemSettings("com.apple.preference.security?Privacy_\(pane)")
    }

    private static func openSystemSettings(_ destination: String) {
        let candidates = [
            "x-apple.systempreferences:\(destination)",
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?\(destination)",
        ]
        for value in candidates {
            if let url = URL(string: value), NSWorkspace.shared.open(url) { return }
        }
    }

    static func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

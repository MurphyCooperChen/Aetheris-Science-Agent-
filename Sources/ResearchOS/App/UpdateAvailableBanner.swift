import SwiftUI

/// 启动静默检查发现新版本后的全局提示条。
struct UpdateAvailableBanner: View {
    let manifest: AppReleaseManifest
    let onDownload: () -> Void
    let onLater: () -> Void
    let onSkip: () -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 14))
                .foregroundStyle(CodexTheme.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text("发现新版本 Aetheris \(manifest.version)（build \(manifest.build)）")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(CodexTheme.text)
                if let notes = manifest.notes, !notes.isEmpty {
                    Text(notes)
                        .font(.system(size: 10))
                        .foregroundStyle(CodexTheme.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Button("下载并校验", action: onDownload)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            Button("稍后", action: onLater)
                .buttonStyle(.plain)
                .font(.system(size: 10.5))
                .foregroundStyle(CodexTheme.secondary)
            Menu {
                Button("跳过此版本", action: onSkip)
                Button("查看更新设置", action: onOpenSettings)
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton)
            .frame(width: 22)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(CodexTheme.subtleFill)
        .overlay(alignment: .bottom) { Divider().overlay(CodexTheme.border) }
    }
}

/// 下载校验完成后的安装条 / 下载失败提示。
struct UpdateReadyBanner: View {
    let version: String
    let onInstall: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.seal.fill")
                .foregroundStyle(CodexTheme.green)
            Text("Aetheris \(version) 已下载并通过签名与 SHA-256 校验")
                .font(.system(size: 11, weight: .medium))
            Spacer()
            Button("安装并重启", action: onInstall)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            Button("稍后", action: onDismiss)
                .buttonStyle(.plain)
                .font(.system(size: 10.5))
                .foregroundStyle(CodexTheme.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(CodexTheme.subtleFill)
        .overlay(alignment: .bottom) { Divider().overlay(CodexTheme.border) }
    }
}

struct UpdateFailureBanner: View {
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(CodexTheme.orange)
            Text("更新下载或校验失败：\(message)")
                .font(.system(size: 10.5))
                .lineLimit(1)
            Spacer()
            Button("知道了", action: onDismiss)
                .buttonStyle(.plain)
                .font(.system(size: 10.5))
                .foregroundStyle(CodexTheme.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(CodexTheme.subtleFill)
        .overlay(alignment: .bottom) { Divider().overlay(CodexTheme.border) }
    }
}

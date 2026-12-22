import SwiftUI
import AppKit

/// A signed minimumSupportedBuild floor blocks interactive work. It does not
/// delete data or bypass signature/hash verification; the user can still quit
/// and inspect update details before installing.
struct ForcedUpdateBlockingView: View {
    let manifest: AppReleaseManifest
    @Bindable var updateManager: AppUpdateManager

    var body: some View {
        ZStack {
            CodexTheme.background.opacity(0.94)
            VStack(alignment: .leading, spacing: 14) {
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(CodexTheme.orange)
                Text("需要更新后才能继续")
                    .font(.system(size: 20, weight: .semibold))
                Text("当前版本低于本次发布要求的最低兼容 build \(manifest.minimumSupportedBuild ?? "")。为避免读写不兼容的工作区数据，请更新到 Aetheris \(manifest.version)。")
                    .font(.system(size: 11))
                    .foregroundStyle(CodexTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("你的论文、任务、文献与原始文件不会因更新被删除。更新包仍须通过 Ed25519 签名、SHA-256、大小与归档安全校验。")
                    .font(.system(size: 9.5))
                    .foregroundStyle(CodexTheme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)

                switch updateManager.state {
                case .downloading(let progress):
                    ProgressView(value: progress) { Text("正在下载并校验更新") }
                case .ready(let archive, let verified):
                    Button("安装已校验更新并重启") {
                        do { try updateManager.installAndRestart(archiveURL: archive) }
                        catch { updateManager.state = .failed(error.localizedDescription) }
                    }
                    .buttonStyle(.borderedProminent)
                    Text("已验证版本 \(verified.version)；安装会退出并重新打开 App。")
                        .font(.system(size: 9))
                        .foregroundStyle(CodexTheme.tertiary)
                case .failed(let message):
                    Text(message)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                    actions
                default:
                    actions
                }

                HStack {
                    Button("退出 Aetheris") { NSApp.terminate(nil) }
                        .buttonStyle(.plain)
                        .font(.system(size: 10))
                        .foregroundStyle(CodexTheme.secondary)
                    Spacer()
                }
                .padding(.top, 4)
            }
            .padding(28)
            .frame(width: 500)
            .background(CodexTheme.sidebar, in: RoundedRectangle(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14).stroke(CodexTheme.border) }
            .shadow(radius: 30)
        }
    }

    private var actions: some View {
        HStack(spacing: 10) {
            Button("下载并校验更新") {
                Task { await updateManager.downloadAndVerify(manifest) }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            Button("重新检查") {
                Task { await updateManager.checkForUpdates() }
            }
            .controlSize(.large)
        }
    }
}

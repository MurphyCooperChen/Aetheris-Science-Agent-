import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
enum AppActions {
    static func showAbout() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Aetheris",
            .applicationVersion: "0.3.0",
            .credits: NSAttributedString(
                string: "一个遵循 macOS 操作习惯的本地科研工作空间。",
                attributes: [.font: NSFont.systemFont(ofSize: 11)]
            )
        ])
    }

    static func openFile(store: WorkspaceStore, windows: WindowManager) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf, .commaSeparatedText, .tabSeparatedText, .plainText]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = "打开 PDF、CSV 或 TSV，Aetheris 会将其复制到当前工作区"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }

        var openedPaper = false
        var openedDataset = false
        for url in panel.urls {
            do {
                if url.conforms(to: .pdf) {
                    _ = try store.importPaper(from: url, projectID: nil)
                    openedPaper = true
                } else {
                    _ = try store.importDataset(from: url, projectID: nil)
                    openedDataset = true
                }
            } catch {
                store.report(error)
            }
        }
        if openedPaper { windows.open(.library) }
        if openedDataset { windows.open(.data) }
    }

    static func toggleNativeFullScreen() {
        NSApp.keyWindow?.toggleFullScreen(nil)
    }

    static func sendSystemSelector(_ selector: Selector) {
        NSApp.sendAction(selector, to: nil, from: nil)
    }

    static func openHIG() {
        if let url = URL(string: "https://developer.apple.com/design/human-interface-guidelines/macos") {
            NSWorkspace.shared.open(url)
        }
    }

    static func showKeyboardShortcuts(windows: WindowManager) {
        windows.openGuide(anchor: "shortcuts")
    }
}

private extension URL {
    func conforms(to type: UTType) -> Bool {
        guard let values = try? resourceValues(forKeys: [.contentTypeKey]),
              let contentType = values.contentType else {
            return pathExtension.lowercased() == "pdf"
        }
        return contentType.conforms(to: type)
    }
}

extension Notification.Name {
    static let researchOSNewProject = Notification.Name("ResearchOSNewProject")
}

import SwiftUI
import Observation

enum MenuBarPanel: String {
    case controlCenter
    case notifications
}

struct DesktopSpace: Identifiable, Equatable {
    let id: UUID
    var name: String

    init(name: String) {
        id = UUID()
        self.name = name
    }
}

struct DesktopWindow: Identifiable {
    let id: UUID
    let app: AppID
    var frame: CGRect
    var zIndex: Int
    var minimized: Bool = false
    var isMaximized: Bool = false
    var previousFrame: CGRect?

    init(app: AppID, frame: CGRect, zIndex: Int) {
        id = UUID()
        self.app = app
        self.frame = frame
        self.zIndex = zIndex
    }
}

@MainActor
@Observable
final class WindowManager {
    var windows: [DesktopWindow] = []
    var viewportSize: CGSize = .zero
    var focusProjectID: UUID?
    var focusPaperID: UUID?
    var focusDatasetID: UUID?
    var isSearchVisible = false
    var isLaunchpadVisible = false
    var isAboutVisible = false
    var guideAnchor: String?
    var wantsNewProject = false
    var activePanel: MenuBarPanel?
    var isMissionControlVisible = false
    var spaces: [DesktopSpace] = [DesktopSpace(name: "桌面 1")]
    var currentSpaceIndex = 0
    var notifications: [DesktopNotification] = DesktopNotification.samples

    var currentSpace: DesktopSpace? {
        guard spaces.indices.contains(currentSpaceIndex) else { return nil }
        return spaces[currentSpaceIndex]
    }

    private var topZ = 10

    var focusedWindow: DesktopWindow? {
        windows.filter { !$0.minimized }.max { $0.zIndex < $1.zIndex }
    }

    func open(_ app: AppID) {
        if let index = windows.firstIndex(where: { $0.app == app }) {
            windows[index].minimized = false
            bringToFront(id: windows[index].id)
            return
        }

        topZ += 1
        let size = app.defaultSize
        let width = min(size.width, max(560, viewportSize.width - 32))
        let height = min(size.height, max(400, viewportSize.height - 120))
        let visibleHeight = max(400, viewportSize.height - 144)
        let cascade = CGFloat(windows.count % 5) * 24
        let x = max(16, (viewportSize.width - width) / 2 + cascade - 48)
        let y = max(56, 48 + (visibleHeight - height) / 2 + cascade)
        let frame = CGRect(x: x, y: y, width: width, height: height)
        windows.append(DesktopWindow(app: app, frame: frame, zIndex: topZ))
        clampAllWindows()
    }

    func openProject(id: UUID) {
        focusProjectID = id
        open(.projects)
    }

    func openPaper(id: UUID) {
        focusPaperID = id
        open(.library)
    }

    func openDataset(id: UUID) {
        focusDatasetID = id
        open(.data)
    }

    func close(id: UUID) {
        windows.removeAll { $0.id == id }
    }

    func closeFocusedWindow() {
        guard let id = focusedWindow?.id else { return }
        close(id: id)
    }

    func closeAllWindows() {
        windows.removeAll()
    }

    func minimizeFocusedWindow() {
        guard let id = focusedWindow?.id else { return }
        minimize(id: id)
    }

    func minimizeAll() {
        for window in windows where !window.minimized {
            minimize(id: window.id)
        }
    }

    func zoomFocusedWindow() {
        guard let id = focusedWindow?.id else { return }
        toggleMaximize(id: id)
    }

    func cycleWindows() {
        let visible = windows.filter { !$0.minimized }.sorted { $0.zIndex < $1.zIndex }
        guard let first = visible.first else {
            if let minimized = windows.first { restore(id: minimized.id) }
            return
        }
        if visible.count == 1 {
            bringToFront(id: first.id)
        } else if let focused = focusedWindow,
                  let index = visible.firstIndex(where: { $0.id == focused.id }) {
            let next = visible[(index + 1) % visible.count]
            bringToFront(id: next.id)
        }
    }

    func showSearch() {
        isLaunchpadVisible = false
        isSearchVisible = true
        activePanel = nil
        isMissionControlVisible = false
    }

    func showLaunchpad() {
        isSearchVisible = false
        isLaunchpadVisible = true
        activePanel = nil
        isMissionControlVisible = false
    }

    func togglePanel(_ panel: MenuBarPanel) {
        activePanel = activePanel == panel ? nil : panel
        isSearchVisible = false
        isLaunchpadVisible = false
        isMissionControlVisible = false
    }

    func showMissionControl() {
        isMissionControlVisible = true
        activePanel = nil
        isSearchVisible = false
        isLaunchpadVisible = false
    }

    func hideMissionControl() {
        isMissionControlVisible = false
    }

    func addSpace() {
        spaces.append(DesktopSpace(name: "桌面 \(spaces.count + 1)"))
        currentSpaceIndex = spaces.count - 1
    }

    func selectSpace(_ index: Int) {
        guard spaces.indices.contains(index) else { return }
        currentSpaceIndex = index
        hideMissionControl()
    }

    func dismissNotification(id: UUID) {
        notifications.removeAll { $0.id == id }
    }

    func clearNotifications() {
        notifications.removeAll()
    }

    func openGuide(anchor: String? = nil) {
        guideAnchor = anchor
        open(.guide)
    }

    func minimize(id: UUID) {
        guard let index = windows.firstIndex(where: { $0.id == id }) else { return }
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
            windows[index].minimized = true
        }
    }

    func restore(id: UUID) {
        guard let index = windows.firstIndex(where: { $0.id == id }) else { return }
        windows[index].minimized = false
        bringToFront(id: id)
    }

    func toggleMinimize(id: UUID) {
        guard let window = windows.first(where: { $0.id == id }) else { return }
        if window.minimized { restore(id: id) } else { minimize(id: id) }
    }

    func bringToFront(id: UUID) {
        guard let index = windows.firstIndex(where: { $0.id == id }) else { return }
        topZ += 1
        windows[index].zIndex = topZ
    }

    func move(id: UUID, from initialFrame: CGRect, translation: CGSize) {
        guard let index = windows.firstIndex(where: { $0.id == id }),
              !windows[index].isMaximized else { return }
        var frame = initialFrame
        frame.origin.x += translation.width
        frame.origin.y += translation.height
        frame.origin.x = min(max(8, frame.origin.x), max(8, viewportSize.width - 80))
        frame.origin.y = min(max(48, frame.origin.y), max(48, viewportSize.height - 140))
        windows[index].frame = frame
    }

    func resize(id: UUID, from initialFrame: CGRect, translation: CGSize) {
        guard let index = windows.firstIndex(where: { $0.id == id }),
              !windows[index].isMaximized else { return }
        let minimumWidth: CGFloat = 620
        let minimumHeight: CGFloat = 420
        var frame = initialFrame
        frame.size.width = min(
            max(minimumWidth, initialFrame.width + translation.width),
            max(minimumWidth, viewportSize.width - frame.origin.x - 16)
        )
        frame.size.height = min(
            max(minimumHeight, initialFrame.height + translation.height),
            max(minimumHeight, viewportSize.height - frame.origin.y - 104)
        )
        windows[index].frame = frame
    }

    func toggleMaximize(id: UUID) {
        guard let index = windows.firstIndex(where: { $0.id == id }) else { return }
        if windows[index].isMaximized, let previous = windows[index].previousFrame {
            windows[index].frame = previous
            windows[index].previousFrame = nil
            windows[index].isMaximized = false
        } else {
            windows[index].previousFrame = windows[index].frame
            windows[index].isMaximized = true
            windows[index].frame = CGRect(
                x: 12,
                y: 52,
                width: max(640, viewportSize.width - 24),
                height: max(420, viewportSize.height - 164)
            )
        }
        bringToFront(id: id)
    }

    func updateViewport(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        viewportSize = size
        clampAllWindows()
    }

    func isRunning(_ app: AppID) -> Bool {
        windows.contains { $0.app == app }
    }

    func isMinimized(_ app: AppID) -> Bool {
        windows.first(where: { $0.app == app })?.minimized ?? false
    }

    private func clampAllWindows() {
        for index in windows.indices {
            var frame = windows[index].frame
            frame.size.width = min(frame.width, max(560, viewportSize.width - 24))
            frame.size.height = min(frame.height, max(400, viewportSize.height - 140))
            frame.origin.x = min(max(12, frame.origin.x), max(12, viewportSize.width - frame.width - 12))
            frame.origin.y = min(max(52, frame.origin.y), max(52, viewportSize.height - frame.height - 104))
            windows[index].frame = frame
        }
    }
}

import SwiftUI

enum AppID: String, Codable, CaseIterable, Identifiable {
    case finder
    case home
    case projects
    case library
    case data
    case guide
    case settings

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .finder: "访达"
        case .home: "研究总览"
        case .projects: "科研项目"
        case .library: "文献库"
        case .data: "数据台"
        case .guide: "使用手册"
        case .settings: "系统设置"
        }
    }

    var symbol: String {
        switch self {
        case .finder: "macwindow.on.rectangle"
        case .home: "house.fill"
        case .projects: "folder.fill"
        case .library: "books.vertical.fill"
        case .data: "tablecells.fill"
        case .guide: "book.closed.fill"
        case .settings: "gearshape.fill"
        }
    }

    var subtitle: String {
        switch self {
        case .finder: "浏览项目、文献与数据文件"
        case .home: "今天的研究进展"
        case .projects: "课题、任务与实验笔记"
        case .library: "论文、阅读与知识关联"
        case .data: "表格检查、统计与可视化"
        case .guide: "操作逻辑、快捷键与设计准则"
        case .settings: "外观、数据与隐私"
        }
    }

    var defaultSize: CGSize {
        switch self {
        case .finder: CGSize(width: 860, height: 560)
        case .home: CGSize(width: 900, height: 600)
        case .projects: CGSize(width: 980, height: 640)
        case .library: CGSize(width: 1040, height: 660)
        case .data: CGSize(width: 1040, height: 650)
        case .guide: CGSize(width: 900, height: 620)
        case .settings: CGSize(width: 720, height: 540)
        }
    }

    var tint: Color {
        switch self {
        case .finder: Color(red: 0.20, green: 0.55, blue: 0.95)
        case .home: .accentColor
        case .projects: Color(red: 0.95, green: 0.62, blue: 0.20)
        case .library: Color(red: 0.20, green: 0.68, blue: 0.55)
        case .data: Color(red: 0.58, green: 0.42, blue: 0.92)
        case .guide: Color(red: 0.95, green: 0.36, blue: 0.42)
        case .settings: Color(nsColor: .systemGray)
        }
    }
}

import Foundation

/// 剪贴板界面样式，可在「设置」中切换；主窗口与快捷键浮窗统一采用
enum ClipboardStyle: String, CaseIterable, Identifiable {
    case list = "list"
    case grid = "grid"
    case compact = "compact"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .list: return "列表"
        case .grid: return "卡片网格"
        case .compact: return "紧凑"
        }
    }
}

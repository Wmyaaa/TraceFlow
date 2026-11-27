import Foundation

enum ClipType: String, Codable, CaseIterable {
    case text
    case link
    case file
    case image
    case unknown

    var label: String {
        switch self {
        case .text: return "文本"
        case .link: return "链接"
        case .file: return "文件"
        case .image: return "图片"
        case .unknown: return "其他"
        }
    }
}

struct ClipItem: Identifiable, Codable, Equatable {
    let id: UUID
    let type: ClipType
    let content: String        // 文本内容 / 链接 / 文件路径(多行)
    let sourceApp: String      // 来源软件，未知时为 "未知"
    let createdAt: Date
    var userTags: [String]
    var isFavorite: Bool

    /// 类型标签 + 来源标签 + 自定义标签，统一参与检索/筛选
    var allTags: [String] {
        var t = [type.label, sourceApp]
        t.append(contentsOf: userTags)
        return t
    }
}

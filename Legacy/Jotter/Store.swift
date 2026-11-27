import Foundation
import Combine

/// 剪贴板数据本地存储（JSON 文件，无第三方依赖）
final class Store: ObservableObject {
    @Published var items: [ClipItem] = []
    @Published var selectedTags: Set<String> = []
    @Published var searchText: String = ""

    private let fileURL: URL

    init() {
        let dir = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Jotter", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.fileURL = dir.appendingPathComponent("clips.json")
        load()
    }

    func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        if let decoded = try? JSONDecoder().decode([ClipItem].self, from: data) {
            items = decoded
        }
    }

    func save() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    /// 新增条目（按内容+类型去重，最多保留 500 条）
    func add(_ item: ClipItem) {
        if items.contains(where: { $0.content == item.content && $0.type == item.type }) { return }
        items.insert(item, at: 0)
        if items.count > 500 { items = Array(items.prefix(500)) }
        save()
    }

    func toggleFavorite(_ item: ClipItem) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[idx].isFavorite.toggle()
        save()
    }

    func delete(_ item: ClipItem) {
        items.removeAll { $0.id == item.id }
        save()
    }

    func addUserTag(_ tag: String, to item: ClipItem) {
        let tag = tag.trimmingCharacters(in: .whitespaces)
        guard !tag.isEmpty else { return }
        guard let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        if !items[idx].userTags.contains(tag) {
            items[idx].userTags.append(tag)
            save()
        }
    }

    /// 标签筛选(与关系) + 关键词搜索
    var filteredItems: [ClipItem] {
        items.filter { item in
            let matchesTag = selectedTags.isEmpty ||
                selectedTags.allSatisfy { item.allTags.contains($0) }
            let matchesSearch = searchText.isEmpty ||
                item.content.localizedCaseInsensitiveContains(searchText) ||
                item.sourceApp.localizedCaseInsensitiveContains(searchText) ||
                item.userTags.contains(where: { $0.localizedCaseInsensitiveContains(searchText) })
            return matchesTag && matchesSearch
        }
    }

    var allTags: [String] {
        Array(Set(items.flatMap { $0.allTags })).sorted()
    }
}

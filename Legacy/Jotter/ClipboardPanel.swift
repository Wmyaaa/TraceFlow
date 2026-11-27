import SwiftUI

/// 复制一条记录到系统剪贴板（文件类型写 URL，文本/链接写字符串）
func copyClipItem(_ item: ClipItem) {
    let pb = NSPasteboard.general
    pb.clearContents()
    if item.type == .file {
        let urls = item.content.components(separatedBy: "\n")
            .filter { !$0.isEmpty }
            .map { URL(fileURLWithPath: $0) }
        pb.writeObjects(urls as [NSPasteboardWriting])
    } else {
        pb.setString(item.content, forType: .string)
    }
}

/// 剪贴板面板：搜索 + 标签筛选 + 内容列表（样式可在设置中切换）
struct ClipboardPanel: View {
    @EnvironmentObject var store: Store
    @AppStorage("clipboardStyle") private var styleRaw: String = ClipboardStyle.list.rawValue

    private var style: ClipboardStyle { ClipboardStyle(rawValue: styleRaw) ?? .list }

    var body: some View {
        let _ = dlog("[ClipboardPanel] body style=\(styleRaw)")
        VStack(spacing: 0) {
            // 全局搜索
            HStack {
                Image(systemName: "magnifyingglass").foregroundColor(.secondary)
                TextField("全局搜索剪贴板…", text: $store.searchText)
                    .textFieldStyle(.plain)
            }
            .padding(8)
            .background(Color(NSColor.textBackgroundColor))

            // 标签筛选
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(store.allTags, id: \.self) { tag in
                        TagChip(label: tag, selected: store.selectedTags.contains(tag)) {
                            if store.selectedTags.contains(tag) {
                                store.selectedTags.remove(tag)
                            } else {
                                store.selectedTags.insert(tag)
                            }
                        }
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 6)
            }
            .background(Color(NSColor.windowBackgroundColor))

            Divider()

            switch style {
            case .list:
                List(store.filteredItems) { item in
                    ClipRow(item: item)
                }
                .listStyle(.inset)
            case .grid:
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 10)], spacing: 10) {
                        ForEach(store.filteredItems) { item in
                            ClipCard(item: item)
                        }
                    }
                    .padding(10)
                }
            case .compact:
                List(store.filteredItems) { item in
                    CompactRow(item: item)
                }
                .listStyle(.plain)
            }
        }
    }
}

struct TagChip: View {
    let label: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.caption)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(selected ? Color.accentColor : Color(NSColor.controlBackgroundColor))
                .foregroundColor(selected ? .white : .primary)
                .cornerRadius(10)
        }
        .buttonStyle(.plain)
    }
}

/// 添加自定义标签的弹窗（列表/卡片共用）
struct TagPopover: View {
    @EnvironmentObject var store: Store
    @Environment(\.presentationMode) private var presentationMode
    let item: ClipItem
    @State private var tagText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("添加标签").font(.headline)
            TextField("标签名", text: $tagText)
                .textFieldStyle(.roundedBorder)
            Button("确定") {
                if !tagText.isEmpty {
                    store.addUserTag(tagText, to: item)
                    tagText = ""
                    presentationMode.wrappedValue.dismiss()
                }
            }
        }
        .padding()
        .frame(width: 200)
    }
}

// MARK: - 列表样式

struct ClipRow: View {
    @EnvironmentObject var store: Store
    let item: ClipItem
    @State private var showTagInput = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(item.type.label)
                    .font(.caption2)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.15))
                    .foregroundColor(.accentColor)
                    .cornerRadius(6)
                Text(item.sourceApp)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                Spacer()
                Button(action: { store.toggleFavorite(item) }) {
                    Image(systemName: item.isFavorite ? "star.fill" : "star")
                        .foregroundColor(item.isFavorite ? .yellow : .gray)
                }
                .buttonStyle(.plain)
            }

            Text(item.content.prefix(140))
                .font(.system(size: 12))
                .lineLimit(3)
                .help(item.content)

            HStack(spacing: 6) {
                ForEach(item.userTags, id: \.self) { t in
                    Text("#\(t)").font(.caption2).foregroundColor(.accentColor)
                }
                Button(action: { showTagInput = true }) {
                    Image(systemName: "plus.circle")
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showTagInput) {
                    TagPopover(item: item)
                }
                Spacer()
                Button("复制") { copyClipItem(item) }
                    .buttonStyle(.plain)
                    .font(.caption)
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - 卡片网格样式

struct ClipCard: View {
    @EnvironmentObject var store: Store
    let item: ClipItem
    @State private var showTagInput = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(item.type.label)
                    .font(.caption2)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.15))
                    .foregroundColor(.accentColor)
                    .cornerRadius(6)
                Text(item.sourceApp).font(.caption2).foregroundColor(.secondary)
                Spacer()
                Button(action: { store.toggleFavorite(item) }) {
                    Image(systemName: item.isFavorite ? "star.fill" : "star")
                        .foregroundColor(item.isFavorite ? .yellow : .gray)
                }
                .buttonStyle(.plain)
            }
            Text(item.content.prefix(120))
                .font(.system(size: 12))
                .lineLimit(4)
                .help(item.content)
            HStack(spacing: 6) {
                ForEach(item.userTags, id: \.self) { t in
                    Text("#\(t)").font(.caption2).foregroundColor(.accentColor)
                }
                Button(action: { showTagInput = true }) { Image(systemName: "plus.circle") }
                    .buttonStyle(.plain)
                    .popover(isPresented: $showTagInput) { TagPopover(item: item) }
                Spacer()
                Button("复制") { copyClipItem(item) }
                    .buttonStyle(.plain).font(.caption)
            }
        }
        .padding(10)
        .background(Color(NSColor.controlBackgroundColor))
        .cornerRadius(10)
    }
}

// MARK: - 紧凑样式

struct CompactRow: View {
    @EnvironmentObject var store: Store
    let item: ClipItem

    var body: some View {
        HStack(spacing: 8) {
            Text(item.type.label)
                .font(.caption2)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Color.accentColor.opacity(0.15))
                .foregroundColor(.accentColor)
                .cornerRadius(6)
            Text(item.sourceApp)
                .font(.caption2)
                .foregroundColor(.secondary)
                .frame(width: 70, alignment: .leading)
            Text(item.content.prefix(48))
                .lineLimit(1)
                .font(.system(size: 12))
            Spacer()
            Button(action: { store.toggleFavorite(item) }) {
                Image(systemName: item.isFavorite ? "star.fill" : "star")
                    .foregroundColor(item.isFavorite ? .yellow : .gray)
            }
            .buttonStyle(.plain)
            Button("复制") { copyClipItem(item) }
                .buttonStyle(.plain)
                .font(.caption)
        }
        .padding(.vertical, 2)
    }
}

import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct EditorView: View {
    @Binding var text: String
    @EnvironmentObject var store: Store
    @State private var showPicker = false
    @State private var docName: String = "未命名.txt"
    @State private var dirty = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(docName).font(.headline)
                if dirty { Text("●").foregroundColor(.red) }
                Spacer()
                Button("引用剪贴板") { showPicker = true }
                Button("打开…") { open() }
                Button("保存") { save() }
            }
            .padding(8)
            .background(Color(NSColor.windowBackgroundColor))

            Divider()

            TextEditor(text: $text)
                .font(.system(size: 13, design: .monospaced))
                .padding(8)
                .onChange(of: text) { _ in dirty = true }
                .popover(isPresented: $showPicker) {
                    ClipPicker(onPick: { item in
                        insert(item)
                        showPicker = false
                    })
                    .frame(width: 440, height: 380)
                }
        }
    }

    /// 在编辑器内插入带来源标注的引用
    func insert(_ item: ClipItem) {
        let ref = "\n// 引用 · 来源: \(item.sourceApp) · 类型: \(item.type.label)\n\(item.content)\n"
        text.append(ref)
        dirty = true
    }

    func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = docName
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
                docName = url.lastPathComponent
                dirty = false
            } catch {
                print("保存失败: \(error)")
            }
        }
    }

    func open() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            if let s = try? String(contentsOf: url, encoding: .utf8) {
                text = s
                docName = url.lastPathComponent
                dirty = false
            }
        }
    }
}

/// 剪贴板引用选择器
struct ClipPicker: View {
    @EnvironmentObject var store: Store
    let onPick: (ClipItem) -> Void
    @State private var search = ""

    var list: [ClipItem] {
        store.items.filter { item in
            search.isEmpty ||
            item.content.localizedCaseInsensitiveContains(search) ||
            item.sourceApp.localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            TextField("搜索…", text: $search)
                .textFieldStyle(.roundedBorder)
                .padding(8)
            List(list) { item in
                Button(action: { onPick(item) }) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(item.type.label).font(.caption2)
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(Color.accentColor.opacity(0.15))
                                .foregroundColor(.accentColor).cornerRadius(4)
                            Text(item.sourceApp).font(.caption2).foregroundColor(.secondary)
                        }
                        Text(item.content.prefix(80))
                            .lineLimit(2).font(.caption)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

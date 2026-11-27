import Foundation
import SwiftUI
import AppKit
import CoreServices

// MARK: - 文件图标（按类型着色，对齐设计稿）

func fileGlyph(for name: String) -> (symbol: String, color: Color) {
    let ext = (name as NSString).pathExtension.lowercased()
    switch ext {
    case "md", "markdown": return ("doc.text", Color(red: 0xC6 / 255, green: 0x78 / 255, blue: 0xDD / 255))
    case "txt", "log": return ("doc.plaintext", Color(red: 0xE5 / 255, green: 0xC0 / 255, blue: 0x7B / 255))
    case "json", "yml", "yaml", "conf", "config": return ("curlybraces", Color(red: 0x61 / 255, green: 0xAF / 255, blue: 0xEF / 255))
    case "js", "ts", "jsx", "tsx", "mjs": return ("chevron.left.forwardslash.chevron.right", Color(red: 0xE5 / 255, green: 0xC0 / 255, blue: 0x7B / 255))
    case "swift": return ("swift", Color.orange)
    case "py", "sh", "zsh", "bash": return ("terminal", Color(red: 0x98 / 255, green: 0xC3 / 255, blue: 0x79 / 255))
    case "tfflow": return ("point.topleft.down.curvedto.point.bottomright.up", Color(red: 0x38 / 255, green: 0xBD / 255, blue: 0xF8 / 255))
    default: return ("doc.text", Color(white: 0.62))
    }
}

func languageName(for name: String) -> String {
    let ext = (name as NSString).pathExtension.lowercased()
    switch ext {
    case "md", "markdown": return "Markdown"
    case "txt", "log": return "Plain Text"
    case "json": return "JSON"
    case "yml", "yaml": return "YAML"
    case "js": return "JavaScript"
    case "ts": return "TypeScript"
    case "jsx": return "JSX"
    case "tsx": return "TSX"
    case "swift": return "Swift"
    case "py": return "Python"
    case "sh", "zsh", "bash": return "Shell"
    case "css": return "CSS"
    case "html": return "HTML"
    case "tfflow": return "Flowchart"
    default: return "Text"
    }
}

// MARK: - 通知（文件操作 → 文件树）

extension Notification.Name {
    /// 磁盘上的工作区内容发生变化（新建 / 重命名 / 删除），文件树需要重新扫描
    static let tfWorkspaceChanged = Notification.Name("tf.workspaceChanged")
    /// 在文件树中展开并显示某个文件（object 为 URL）
    static let tfRevealInTree = Notification.Name("tf.revealInTree")
}

// MARK: - 文件树节点

struct FileNode: Identifiable {
    let id: String          // 使用 url.path 作为稳定标识
    let name: String
    let url: URL
    let isDirectory: Bool
    var children: [FileNode]?
}

struct FileRow: Identifiable {
    let node: FileNode
    let level: Int
    var id: String { node.id }
}

// MARK: - 工作区目录监听（FSEvents，递归；防抖后通知刷新）

final class WorkspaceWatcher {
    private var stream: FSEventStreamRef?
    private var pending: DispatchWorkItem?
    private let onChange: () -> Void
    private(set) var path: String?

    init(onChange: @escaping () -> Void) { self.onChange = onChange }

    func start(path: String) {
        if self.path == path, stream != nil { return }
        stop()
        var context = FSEventStreamContext(version: 0,
                                           info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info = info else { return }
            Unmanaged<WorkspaceWatcher>.fromOpaque(info).takeUnretainedValue().schedule()
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
        guard let created = FSEventStreamCreate(nil, callback, &context, [path] as CFArray,
                                                FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                                                0.3, flags) else { return }
        FSEventStreamSetDispatchQueue(created, DispatchQueue.main)
        FSEventStreamStart(created)
        stream = created
        self.path = path
    }

    func stop() {
        pending?.cancel()
        pending = nil
        if let current = stream {
            FSEventStreamStop(current)
            FSEventStreamInvalidate(current)
            FSEventStreamRelease(current)
        }
        stream = nil
        path = nil
    }

    fileprivate func schedule() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.onChange() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    deinit { stop() }
}

// MARK: - 工作区文件树存储

final class FileTreeStore: ObservableObject {
    @Published var workspaceURL: URL?
    @Published var root: FileNode?
    /// 已展开的目录（以 url.path 标识）；根目录加载后默认展开
    @Published var expanded: Set<String> = []
    /// 多选（以 url.path 标识）；⌘ 点击切换、⇧ 点击连选
    @Published var selection: Set<String> = []
    private var selectionAnchor: String?
    private var scanGeneration = 0
    private lazy var watcher = WorkspaceWatcher { [weak self] in self?.reload() }

    static let workspaceKey = "tf.workspacePath"
    private let maxDepth = 5
    private let maxChildren = 1000

    private var observers: [NSObjectProtocol] = []

    init() {
        if let url = restoredWorkspace() {
            load(url: url)
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: .tfWorkspaceChanged, object: nil, queue: .main) { [weak self] _ in
                self?.reload()
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: .tfRevealInTree, object: nil, queue: .main) { [weak self] note in
                if let url = note.object as? URL { self?.reveal(url) }
        })
    }

    deinit {
        watcher.stop()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    /// 重新扫描当前工作区（展开状态保留）
    func reload() {
        if let url = workspaceURL { load(url: url) }
    }

    /// 展开某个文件的所有上级目录
    func reveal(_ url: URL) {
        guard let rootPath = workspaceURL?.path, !rootPath.isEmpty else { return }
        var path = url.deletingLastPathComponent().path
        while path.hasPrefix(rootPath) {
            expanded.insert(path)
            if path == rootPath { break }
            path = (path as NSString).deletingLastPathComponent
        }
    }

    func load(url: URL) {
        workspaceURL = url
        UserDefaults.standard.set(url.path, forKey: Self.workspaceKey)
        watcher.start(path: url.path)
        scanGeneration += 1
        let generation = scanGeneration
        let target = url
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let scanned = self.scan(url: target, depth: 0)
            DispatchQueue.main.async {
                // 更晚发起的扫描已经覆盖本次结果
                guard generation == self.scanGeneration else { return }
                self.root = scanned
                self.expanded.insert(scanned.id)
                self.pruneSelection()
            }
        }
    }

    // MARK: 多选

    private func pruneSelection() {
        guard !selection.isEmpty else { return }
        let alive = Set(visibleRows().map { $0.id })
        selection = selection.intersection(alive)
        if let anchor = selectionAnchor, !alive.contains(anchor) { selectionAnchor = nil }
    }

    func selectOnly(_ id: String) {
        selection = [id]
        selectionAnchor = id
    }

    func toggleSelection(_ id: String) {
        if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
        selectionAnchor = id
    }

    /// ⇧ 连选：锚点到当前行之间（按可见顺序）全部选中
    func extendSelection(to id: String) {
        let rows = visibleRows().map { $0.id }
        guard let anchor = selectionAnchor, let from = rows.firstIndex(of: anchor),
              let to = rows.firstIndex(of: id) else {
            selectOnly(id)
            return
        }
        selection = Set(rows[min(from, to)...max(from, to)])
    }

    func selectAllVisible() {
        selection = Set(visibleRows().dropFirst().map { $0.id })
    }

    func clearSelection() {
        selection = []
        selectionAnchor = nil
    }

    /// 选中项对应的 URL；若某目录与其子项同时被选中，只保留目录，且不包含工作区根目录
    func selectedURLs() -> [URL] {
        let rootID = root?.id
        let rows = visibleRows().filter { selection.contains($0.id) && $0.id != rootID }
        let dirs = rows.filter { $0.node.isDirectory }.map { $0.node.url.path + "/" }
        return rows.filter { row in
            !dirs.contains { row.node.url.path.hasPrefix($0) }
        }.map { $0.node.url }
    }

    func toggle(_ id: String) {
        if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
    }

    /// 按展开状态拍平后的可见行
    func visibleRows() -> [FileRow] {
        guard let root = root else { return [] }
        var rows: [FileRow] = []
        func walk(_ node: FileNode, _ level: Int) {
            rows.append(FileRow(node: node, level: level))
            if node.isDirectory, expanded.contains(node.id), let kids = node.children {
                for kid in kids { walk(kid, level + 1) }
            }
        }
        walk(root, 0)
        return rows
    }

    private func scan(url: URL, depth: Int) -> FileNode {
        let isDir = isDirectory(url)
        var children: [FileNode]? = nil
        if isDir && depth < maxDepth {
            let contents = (try? FileManager.default.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles])) ?? []
            let sorted = contents.sorted {
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            }
            children = sorted.prefix(maxChildren).map { scan(url: $0, depth: depth + 1) }
        }
        let name = url.lastPathComponent.isEmpty ? "/" : url.lastPathComponent
        return FileNode(id: url.path, name: name, url: url,
                        isDirectory: isDir, children: children)
    }

    private func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        return isDir.boolValue
    }

    private func restoredWorkspace() -> URL? {
        guard let path = UserDefaults.standard.string(forKey: Self.workspaceKey) else { return nil }
        let url = URL(fileURLWithPath: path)
        return FileManager.default.fileExists(atPath: path) ? url : nil
    }
}

// MARK: - 文件树视图（对齐设计稿：w-48 / #181818 / 13px / 选中 white/10 / 悬停 white/5）

struct FileTreeView: View {
    @ObservedObject var tree: FileTreeStore
    /// 当前激活标签对应的文件路径（用于选中高亮）
    var activePath: String?
    let tabs: EditorTabs
    let onOpenFile: (URL) -> Void
    let onOpenFolder: () -> Void

    @State private var headerHover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if tree.root != nil {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(tree.visibleRows()) { row in
                            FileRowView(row: row,
                                        isActive: !row.node.isDirectory && row.node.url.path == activePath,
                                        isSelected: tree.selection.contains(row.id),
                                        onTap: { handleTap(row.node) })
                                .contextMenu { rowMenu(for: row) }
                        }
                    }
                    .padding(.top, 4)
                }
                // 在空白处右键：对工作区根目录操作
                .contextMenu { blankMenu }
                .onDeleteCommand {
                    let urls = tree.selectedURLs()
                    if !urls.isEmpty { FileActions.trashMany(urls: urls, tabs: tabs) }
                }
            } else {
                emptyState
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(TF.chromeBG)
        .overlay(alignment: .trailing) {
            Rectangle().fill(TF.hairline).frame(width: 1)
        }
    }

    // MARK: 右键菜单

    @ViewBuilder
    private func rowMenu(for row: FileRow) -> some View {
        let node = row.node
        let isRoot = row.level == 0
        let targetDir = node.isDirectory ? node.url : node.url.deletingLastPathComponent()
        let batch = tree.selection.count > 1 && tree.selection.contains(node.id)

        if batch {
            let urls = tree.selectedURLs()
            let files = urls.filter { !FileActions.isDirectoryURL($0) }
            if !files.isEmpty {
                Button("打开所选 \(files.count) 个文件") { files.forEach { onOpenFile($0) } }
            }
            Button("复制所选路径") {
                FileActions.copyToPasteboard(urls.map { $0.path }.joined(separator: "\n"))
            }
            Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting(urls) }
            Divider()
            Button("移到废纸篓（\(urls.count) 项）…") { FileActions.trashMany(urls: urls, tabs: tabs) }
            Divider()
            Button("取消选择") { tree.clearSelection() }
        } else if node.isDirectory {
            Button(tree.expanded.contains(node.id) ? "折叠" : "展开") { tree.toggle(node.id) }
        } else {
            Button("打开") { onOpenFile(node.url) }
            Button("用默认应用打开") { FileActions.openWithDefaultApp(node.url) }
        }
        if !batch {
        Divider()
        Button("新建文件…") { FileActions.newFile(in: targetDir, tabs: tabs) }
        Button("新建文件夹…") { FileActions.newFolder(in: targetDir) }
        Divider()
        Button("在访达中显示") { FileActions.revealInFinder(node.url) }
        if node.isDirectory {
            Button("在终端中打开") { FileActions.openInTerminal(node.url) }
        }
        Divider()
        Button("复制路径") { FileActions.copyToPasteboard(node.url.path) }
        Button("复制相对路径") {
            FileActions.copyToPasteboard(FileActions.relativePath(of: node.url, root: tree.workspaceURL))
        }
        Button("复制文件名") { FileActions.copyToPasteboard(node.name) }
        if !isRoot {
            Divider()
            Button("重命名…") { FileActions.rename(url: node.url, tabs: tabs) }
            if !node.isDirectory {
                Button("另存为…") { FileActions.saveAs(url: node.url, tabs: tabs) }
                Button("创建副本") { FileActions.duplicate(url: node.url) }
            }
            Button("移到废纸篓…") { FileActions.trash(url: node.url, tabs: tabs) }
        }
        if node.isDirectory {
            Divider()
            Button("刷新") { tree.reload() }
        }
        Divider()
        Button("全选") { tree.selectAllVisible() }
        }
    }

    @ViewBuilder
    private var blankMenu: some View {
        if let root = tree.workspaceURL {
            Button("新建文件…") { FileActions.newFile(in: root, tabs: tabs) }
            Button("新建文件夹…") { FileActions.newFolder(in: root) }
            Divider()
            Button("在访达中显示工作区") { FileActions.revealInFinder(root) }
            Button("刷新") { tree.reload() }
            Divider()
            Button("全选") { tree.selectAllVisible() }
            if !tree.selection.isEmpty { Button("取消选择") { tree.clearSelection() } }
        }
    }

    private func handleTap(_ node: FileNode) {
        let flags = NSEvent.modifierFlags
        if flags.contains(.shift) {
            tree.extendSelection(to: node.id)
            return
        }
        if flags.contains(.command) {
            tree.toggleSelection(node.id)
            return
        }
        tree.selectOnly(node.id)
        if node.isDirectory {
            tree.toggle(node.id)
        } else {
            onOpenFile(node.url)
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text("TRACEFLOW")
                .font(.system(size: 11, weight: .bold))
                .tracking(1.1)
                .foregroundColor(TF.inkSubtle)
            Spacer()
            // 设计稿标题行没有按钮；悬停时才浮现「打开文件夹」，平时保持纯净
            Button(action: onOpenFolder) {
                Image(systemName: "folder.badge.plus").font(.system(size: 11))
            }
            .buttonStyle(.plain)
            .foregroundColor(TF.inkSubtle)
            .opacity(headerHover ? 1 : 0)
            .help("打开文件夹")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .padding(.top, 8)
        .contentShape(Rectangle())
        .onHover { headerHover = $0 }
        .animation(.easeInOut(duration: 0.15), value: headerHover)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "folder").font(.title2).foregroundColor(TF.inkFaint)
            Text("尚未打开文件夹").font(.system(size: 12)).foregroundColor(TF.inkSubtle)
            Button("打开文件夹", action: onOpenFolder).font(.system(size: 12))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct FileRowView: View {
    let row: FileRow
    let isActive: Bool
    var isSelected: Bool = false
    let onTap: () -> Void

    @State private var hovering = false

    private var textColor: Color {
        if isActive || isSelected { return TF.inkStrong }
        return row.node.isDirectory ? TF.inkMuted : TF.inkSubtle
    }

    private var background: Color {
        if isSelected { return Color(hex: 0x3B82F6).opacity(0.22) }
        if isActive { return TF.surfaceActive }
        return hovering ? TF.surfaceHover : Color.clear
    }

    var body: some View {
        HStack(spacing: 8) {
            icon
                .frame(width: 16, alignment: .center)
            Text(row.node.name)
                .font(.system(size: 13))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .foregroundColor(textColor)
        .padding(.leading, 16 + CGFloat(row.level) * 16)
        .padding(.trailing, 16)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(perform: onTap)
    }

    @ViewBuilder
    private var icon: some View {
        if row.node.isDirectory {
            Image(systemName: "folder.fill")
                .font(.system(size: 13))
                .foregroundColor(TF.inkSubtle)
        } else {
            let glyph = fileGlyph(for: row.node.name)
            Image(systemName: glyph.symbol)
                .font(.system(size: 12))
                .foregroundColor(glyph.color)
        }
    }
}


// MARK: - 文件操作（文件树与标签页右键菜单共用）

enum FileActions {

    // MARK: 系统集成

    static func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    static func openWithDefaultApp(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    static func openInTerminal(_ directory: URL) {
        let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        NSWorkspace.shared.open([directory],
                                withApplicationAt: terminal,
                                configuration: NSWorkspace.OpenConfiguration(),
                                completionHandler: nil)
    }

    static func copyToPasteboard(_ string: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(string, forType: .string)
    }

    /// 相对工作区根目录的路径；不在工作区内时返回绝对路径
    static func relativePath(of url: URL, root: URL?) -> String {
        guard let root = root, url.path.hasPrefix(root.path + "/") else { return url.path }
        return String(url.path.dropFirst(root.path.count + 1))
    }

    // MARK: 对话框

    static func showError(_ text: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = text
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    static func confirm(title: String, message: String, okTitle: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: okTitle)
        alert.addButton(withTitle: "取消")
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// 带输入框的对话框；返回输入内容，取消返回 nil。selectBaseName 时只选中不含扩展名的部分
    static func prompt(title: String, message: String, initial: String,
                       okTitle: String, selectBaseName: Bool) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: okTitle)
        alert.addButton(withTitle: "取消")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = initial
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        if selectBaseName {
            let baseLength = ((initial as NSString).deletingPathExtension as NSString).length
            DispatchQueue.main.async {
                field.currentEditor()?.selectedRange = NSRange(location: 0, length: baseLength)
            }
        }
        return alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
    }

    // MARK: 名称校验

    private static func isValidName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains(":")
    }

    private static func uniqueURL(in directory: URL, name: String) -> URL {
        let ns = name as NSString
        let ext = ns.pathExtension
        let base = ns.deletingPathExtension
        var candidate = directory.appendingPathComponent(name)
        var index = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            let next = ext.isEmpty ? "\(base) \(index)" : "\(base) \(index).\(ext)"
            candidate = directory.appendingPathComponent(next)
            index += 1
        }
        return candidate
    }

    static func isDirectoryURL(_ url: URL) -> Bool { isDirectory(url) }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        return isDir.boolValue
    }

    private static func notifyChanged() {
        NotificationCenter.default.post(name: .tfWorkspaceChanged, object: nil)
    }

    // MARK: 文件操作

    @discardableResult
    static func rename(url: URL, tabs: EditorTabs) -> Bool {
        let directory = isDirectory(url)
        guard let input = prompt(title: directory ? "重命名文件夹" : "重命名文件",
                                 message: "输入新的名称",
                                 initial: url.lastPathComponent,
                                 okTitle: "重命名",
                                 selectBaseName: !directory) else { return false }
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name != url.lastPathComponent else { return false }
        guard isValidName(name) else {
            showError("名称无效：不能为空，也不能包含 / 或 :")
            return false
        }
        let destination = url.deletingLastPathComponent().appendingPathComponent(name)
        let caseOnly = destination.path.lowercased() == url.path.lowercased()
        if !caseOnly && FileManager.default.fileExists(atPath: destination.path) {
            showError("已存在同名的文件或文件夹")
            return false
        }
        do {
            try FileManager.default.moveItem(at: url, to: destination)
        } catch {
            showError("重命名失败：\(error.localizedDescription)")
            return false
        }
        tabs.fileMoved(from: url, to: destination)
        notifyChanged()
        return true
    }

    static func saveAs(url: URL, tabs: EditorTabs) {
        if let openSession = tabs.sessions.first(where: { $0.file.url.standardizedFileURL == url.standardizedFileURL }) {
            tabs.saveAs(openSession)
            notifyChanged()
            return
        }
        guard let destination = EditorSession.runSavePanel(suggested: url.lastPathComponent) else { return }
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.copyItem(at: url, to: destination)
            notifyChanged()
        } catch {
            showError("另存为失败：\(error.localizedDescription)")
        }
    }

    static func duplicate(url: URL) {
        let ns = url.lastPathComponent as NSString
        let ext = ns.pathExtension
        let base = ns.deletingPathExtension
        let name = ext.isEmpty ? "\(base) 副本" : "\(base) 副本.\(ext)"
        let destination = uniqueURL(in: url.deletingLastPathComponent(), name: name)
        do {
            try FileManager.default.copyItem(at: url, to: destination)
        } catch {
            showError("创建副本失败：\(error.localizedDescription)")
            return
        }
        notifyChanged()
    }

    static func trash(url: URL, tabs: EditorTabs) {
        let prefix = url.path + "/"
        let hasUnsaved = tabs.sessions.contains {
            $0.isDirty && ($0.file.url.path == url.path || $0.file.url.path.hasPrefix(prefix))
        }
        let ok = confirm(title: "将「\(url.lastPathComponent)」移到废纸篓？",
                         message: hasUnsaved ? "其中有未保存的修改，移入废纸篓后将丢失。"
                                             : "之后可以在访达的废纸篓中恢复。",
                         okTitle: "移到废纸篓")
        guard ok else { return }
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        } catch {
            showError("移到废纸篓失败：\(error.localizedDescription)")
            return
        }
        tabs.discard(under: url)
        notifyChanged()
    }

    /// 批量移到废纸篓：一次确认；个别失败时汇总报告
    static func trashMany(urls: [URL], tabs: EditorTabs) {
        guard !urls.isEmpty else { return }
        let unsaved = tabs.sessions.filter { session in
            session.isDirty && urls.contains { session.file.url.path == $0.path
                || session.file.url.path.hasPrefix($0.path + "/") }
        }.count
        let names = urls.prefix(5).map { "· " + $0.lastPathComponent }.joined(separator: "\n")
            + (urls.count > 5 ? "\n…等 \(urls.count) 项" : "")
        let ok = confirm(title: "将所选 \(urls.count) 项移到废纸篓？",
                         message: names + (unsaved > 0 ? "\n\n其中有 \(unsaved) 个文档存在未保存的修改，移入废纸篓后将丢失。"
                                                      : "\n\n之后可以在访达的废纸篓中恢复。"),
                         okTitle: "移到废纸篓")
        guard ok else { return }
        var failed: [String] = []
        for url in urls {
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                tabs.discard(under: url)
            } catch {
                failed.append(url.lastPathComponent)
            }
        }
        notifyChanged()
        if !failed.isEmpty { showError("以下项目移到废纸篓失败：\(failed.joined(separator: "、"))") }
    }

    static func newFile(in directory: URL, tabs: EditorTabs) {
        guard let input = prompt(title: "新建文件",
                                 message: "在「\(directory.lastPathComponent)」中创建",
                                 initial: "未命名.md",
                                 okTitle: "创建",
                                 selectBaseName: true) else { return }
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidName(name) else {
            showError("名称无效：不能为空，也不能包含 / 或 :")
            return
        }
        let url = directory.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: url.path) {
            showError("已存在同名的文件或文件夹")
            return
        }
        guard FileManager.default.createFile(atPath: url.path, contents: Data()) else {
            showError("无法创建文件")
            return
        }
        notifyChanged()
        NotificationCenter.default.post(name: .tfRevealInTree, object: url)
        tabs.open(url: url)
    }

    static func newFolder(in directory: URL) {
        guard let input = prompt(title: "新建文件夹",
                                 message: "在「\(directory.lastPathComponent)」中创建",
                                 initial: "新建文件夹",
                                 okTitle: "创建",
                                 selectBaseName: false) else { return }
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidName(name) else {
            showError("名称无效：不能为空，也不能包含 / 或 :")
            return
        }
        let url = directory.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: url.path) {
            showError("已存在同名的文件或文件夹")
            return
        }
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        } catch {
            showError("创建文件夹失败：\(error.localizedDescription)")
            return
        }
        notifyChanged()
        NotificationCenter.default.post(name: .tfRevealInTree, object: url)
    }
}

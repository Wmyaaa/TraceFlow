import Foundation
import SwiftUI
import AppKit
import CoreServices

// MARK: - 文件图标（按类型着色，并支持用户按路径自定义图标与颜色）

struct CustomFileIcon: Codable, Equatable {
    var symbol: String
    var colorHex: UInt32
}

func fileGlyph(for name: String) -> (symbol: String, color: Color) {
    let ext = (name as NSString).pathExtension.lowercased()
    switch ext {
    case "md", "markdown": return ("doc.text", Color(red: 0xC6 / 255, green: 0x78 / 255, blue: 0xDD / 255))
    case "txt", "log": return ("doc.plaintext", Color(red: 0xE5 / 255, green: 0xC0 / 255, blue: 0x7B / 255))
    case "json", "yml", "yaml", "conf", "config", "toml", "ini": return ("curlybraces", Color(red: 0x61 / 255, green: 0xAF / 255, blue: 0xEF / 255))
    case "js", "ts", "jsx", "tsx", "mjs", "vue": return ("chevron.left.forwardslash.chevron.right", Color(red: 0xE5 / 255, green: 0xC0 / 255, blue: 0x7B / 255))
    case "swift": return ("swift", Color.orange)
    case "java", "kt", "scala": return ("cup.and.saucer.fill", Color(red: 0xE0 / 255, green: 0x6C / 255, blue: 0x75 / 255))
    case "py", "sh", "zsh", "bash": return ("terminal", Color(red: 0x98 / 255, green: 0xC3 / 255, blue: 0x79 / 255))
    case "sql": return ("cylinder.split.1x2", Color(red: 0x56 / 255, green: 0xB6 / 255, blue: 0xC2 / 255))
    case "html", "htm", "xml", "svg": return ("globe", Color(red: 0xE0 / 255, green: 0x6C / 255, blue: 0x75 / 255))
    case "css", "scss", "less": return ("paintbrush", Color(red: 0x61 / 255, green: 0xAF / 255, blue: 0xEF / 255))
    case "png", "jpg", "jpeg", "gif", "webp", "heic": return ("photo", Color(red: 0x98 / 255, green: 0xC3 / 255, blue: 0x79 / 255))
    case "pdf": return ("doc.richtext", Color(red: 0xE0 / 255, green: 0x6C / 255, blue: 0x75 / 255))
    case "zip", "tar", "gz", "7z", "rar": return ("archivebox", Color(red: 0xD1 / 255, green: 0x9A / 255, blue: 0x66 / 255))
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
    case "java": return "Java"
    case "py": return "Python"
    case "sh", "zsh", "bash": return "Shell"
    case "sql": return "SQL"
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
    let isWorkspaceRoot: Bool
    var id: String { node.id }
}

// MARK: - 工作区目录监听（FSEvents，支持同时监听多个工作区目录，防抖后通知刷新）

final class WorkspaceWatcher {
    private var stream: FSEventStreamRef?
    private var pending: DispatchWorkItem?
    private let onChange: () -> Void
    private(set) var paths: [String] = []

    init(onChange: @escaping () -> Void) { self.onChange = onChange }

    func start(paths: [String]) {
        let normalized = paths.filter { !$0.isEmpty }
        if self.paths == normalized, (normalized.isEmpty || stream != nil) { return }
        stop()
        guard !normalized.isEmpty else { return }
        var context = FSEventStreamContext(version: 0,
                                           info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info = info else { return }
            Unmanaged<WorkspaceWatcher>.fromOpaque(info).takeUnretainedValue().schedule()
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
        guard let created = FSEventStreamCreate(nil, callback, &context, normalized as CFArray,
                                                FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                                                0.3, flags) else { return }
        FSEventStreamSetDispatchQueue(created, DispatchQueue.main)
        FSEventStreamStart(created)
        stream = created
        self.paths = normalized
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
        paths = []
    }

    fileprivate func schedule() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.onChange() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    deinit { stop() }
}

// MARK: - 多工作区文件树存储（支持多文件夹加载 + 自定义图标持久化）

final class FileTreeStore: ObservableObject {
    @Published var workspaceURLs: [URL] = []
    @Published var roots: [FileNode] = []
    /// 已展开的目录（以 url.path 标识）；工作区根目录加载后默认展开
    @Published var expanded: Set<String> = []
    /// 多选（以 url.path 标识）；⌘ 点击切换、⇧ 点击连选
    @Published var selection: Set<String> = []
    /// 用户自定义的文件夹/文件图标（key 为 standardizedFileURL.path）
    @Published var customIcons: [String: CustomFileIcon] = [:]

    /// 主工作区（第一个已加载的工作文件夹），兼容单工作区调用方
    var workspaceURL: URL? { workspaceURLs.first }
    var root: FileNode? { roots.first }

    private var selectionAnchor: String?
    private var scanGeneration = 0
    private lazy var watcher = WorkspaceWatcher { [weak self] in self?.reload() }

    static let workspaceKey = "tf.workspacePath"
    static let workspacePathsKey = "tf.workspacePaths"
    static let customIconsKey = "tf.workspaceCustomIcons"
    private let maxDepth = 5
    private let maxChildren = 1000

    private var observers: [NSObjectProtocol] = []

    init() {
        customIcons = Self.loadCustomIcons()
        let restored = restoredWorkspaces()
        if !restored.isEmpty {
            workspaceURLs = restored
            reload()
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

    // MARK: 自定义图标

    func customIcon(for url: URL) -> CustomFileIcon? {
        customIcons[url.standardizedFileURL.path]
    }

    func setCustomIcon(_ icon: CustomFileIcon?, for url: URL) {
        let key = url.standardizedFileURL.path
        if let icon {
            customIcons[key] = icon
        } else {
            customIcons.removeValue(forKey: key)
        }
        saveCustomIcons()
    }

    private func saveCustomIcons() {
        if let data = try? JSONEncoder().encode(customIcons) {
            UserDefaults.standard.set(data, forKey: Self.customIconsKey)
        }
    }

    private static func loadCustomIcons() -> [String: CustomFileIcon] {
        guard let data = UserDefaults.standard.data(forKey: Self.customIconsKey),
              let decoded = try? JSONDecoder().decode([String: CustomFileIcon].self, from: data) else {
            return [:]
        }
        return decoded
    }

    // MARK: 多工作区管理

    /// 重新扫描所有已加载的工作区文件夹（保留各自的展开状态）
    func reload() {
        let targets = workspaceURLs.filter { FileManager.default.fileExists(atPath: $0.path) }
        if targets.count != workspaceURLs.count {
            workspaceURLs = targets
            persistWorkspaces()
        }
        guard !targets.isEmpty else {
            watcher.stop()
            roots = []
            return
        }
        watcher.start(paths: targets.map(\.path))
        scanGeneration += 1
        let generation = scanGeneration
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let scanned = targets.map { self.scan(url: $0, depth: 0) }
            DispatchQueue.main.async {
                guard generation == self.scanGeneration else { return }
                let oldRootIDs = Set(self.roots.map(\.id))
                self.roots = scanned
                for node in scanned where !oldRootIDs.contains(node.id) {
                    self.expanded.insert(node.id)
                }
                self.pruneSelection()
            }
        }
    }

    /// 添加一个或多个工作文件夹（已存在则自动展开，不覆盖其他工作文件夹）
    func addWorkspaces(_ urls: [URL]) {
        var added = false
        for raw in urls {
            let std = raw.standardizedFileURL
            guard isDirectory(std) else { continue }
            if !workspaceURLs.contains(where: { $0.standardizedFileURL.path == std.path }) {
                workspaceURLs.append(std)
                expanded.insert(std.path)
                added = true
            } else {
                expanded.insert(std.path)
            }
        }
        if added {
            persistWorkspaces()
            reload()
        }
    }

    /// 兼容旧接口：添加单个工作文件夹
    func load(url: URL) {
        addWorkspaces([url])
    }

    /// 移除指定工作文件夹
    func removeWorkspace(url: URL) {
        let targetPath = url.standardizedFileURL.path
        workspaceURLs.removeAll { $0.standardizedFileURL.path == targetPath }
        roots.removeAll { $0.url.standardizedFileURL.path == targetPath }
        expanded = expanded.filter { !$0.hasPrefix(targetPath) }
        persistWorkspaces()
        if workspaceURLs.isEmpty {
            watcher.stop()
            selection.removeAll()
            selectionAnchor = nil
        } else {
            watcher.start(paths: workspaceURLs.map(\.path))
            pruneSelection()
        }
    }

    /// 关闭全部工作区并清除默认工作区记忆
    func closeWorkspace() {
        watcher.stop()
        scanGeneration += 1
        workspaceURLs.removeAll()
        roots.removeAll()
        expanded.removeAll()
        selection.removeAll()
        selectionAnchor = nil
        UserDefaults.standard.removeObject(forKey: Self.workspacePathsKey)
        UserDefaults.standard.removeObject(forKey: Self.workspaceKey)
    }

    /// 查找指定文件所属的工作区根目录
    func workspaceRoot(for url: URL) -> URL? {
        let path = url.standardizedFileURL.path
        return workspaceURLs.first { root in
            let rp = root.standardizedFileURL.path
            return path == rp || path.hasPrefix(rp + "/")
        }
    }

    /// 展开某个文件的所有上级目录
    func reveal(_ url: URL) {
        guard let root = workspaceRoot(for: url) else { return }
        let rootPath = root.standardizedFileURL.path
        var path = url.deletingLastPathComponent().standardizedFileURL.path
        while path.hasPrefix(rootPath) {
            expanded.insert(path)
            if path == rootPath { break }
            path = (path as NSString).deletingLastPathComponent
        }
    }

    private func persistWorkspaces() {
        let paths = workspaceURLs.map(\.path)
        if paths.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.workspacePathsKey)
            UserDefaults.standard.removeObject(forKey: Self.workspaceKey)
        } else {
            UserDefaults.standard.set(paths, forKey: Self.workspacePathsKey)
            UserDefaults.standard.set(paths[0], forKey: Self.workspaceKey)
        }
    }

    private func restoredWorkspaces() -> [URL] {
        let fm = FileManager.default
        if let saved = UserDefaults.standard.stringArray(forKey: Self.workspacePathsKey) {
            return saved.compactMap { path in
                fm.fileExists(atPath: path) ? URL(fileURLWithPath: path) : nil
            }
        }
        if let legacy = UserDefaults.standard.string(forKey: Self.workspaceKey),
           fm.fileExists(atPath: legacy) {
            return [URL(fileURLWithPath: legacy)]
        }
        return []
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
        selection = Set(visibleRows().filter { !$0.isWorkspaceRoot }.map { $0.id })
    }

    func clearSelection() {
        selection = []
        selectionAnchor = nil
    }

    /// 选中项对应的 URL；若某目录与其子项同时被选中，只保留目录，且不包含工作区根目录
    func selectedURLs() -> [URL] {
        let rootIDs = Set(roots.map(\.id))
        let rows = visibleRows().filter { selection.contains($0.id) && !rootIDs.contains($0.id) }
        let dirs = rows.filter { $0.node.isDirectory }.map { $0.node.url.path + "/" }
        return rows.filter { row in
            !dirs.contains { row.node.url.path.hasPrefix($0) }
        }.map { $0.node.url }
    }

    func toggle(_ id: String) {
        if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
    }

    /// 按展开状态拍平后的可见行（支持多个工作文件夹依次排列）
    func visibleRows() -> [FileRow] {
        guard !roots.isEmpty else { return [] }
        var rows: [FileRow] = []
        func walk(_ node: FileNode, _ level: Int, isRoot: Bool) {
            rows.append(FileRow(node: node, level: level, isWorkspaceRoot: isRoot))
            if node.isDirectory, expanded.contains(node.id), let kids = node.children {
                for kid in kids { walk(kid, level + 1, isRoot: false) }
            }
        }
        for r in roots {
            walk(r, 0, isRoot: true)
        }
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
            let sorted = contents.sorted { a, b in
                let aDir = (try? a.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                let bDir = (try? b.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if aDir != bDir { return aDir }
                return a.lastPathComponent.localizedStandardCompare(b.lastPathComponent) == .orderedAscending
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
}

// MARK: - 图标编辑目标

private struct IconEditTarget: Identifiable {
    let url: URL
    let name: String
    let isDirectory: Bool
    var id: String { url.path }
}

// MARK: - 文件树视图（多工作区 + 展开/折叠状态图标 + 自定义图标）

struct FileTreeView: View {
    @ObservedObject var tree: FileTreeStore
    /// 当前激活标签对应的文件路径（用于选中高亮）
    var activePath: String?
    let tabs: EditorTabs
    let onOpenFile: (URL) -> Void
    let onOpenFolder: () -> Void
    var onCloseWorkspace: (() -> Void)? = nil
    var onRemoveWorkspace: ((URL) -> Void)? = nil

    @State private var headerHover = false
    @State private var iconEditTarget: IconEditTarget? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if !tree.roots.isEmpty {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(tree.visibleRows()) { row in
                            FileRowView(
                                row: row,
                                isExpanded: tree.expanded.contains(row.id),
                                isActive: !row.node.isDirectory && row.node.url.path == activePath,
                                isSelected: tree.selection.contains(row.id),
                                customIcon: tree.customIcon(for: row.node.url),
                                onTap: { handleTap(row.node) },
                                onRemoveRoot: row.isWorkspaceRoot ? {
                                    if let onRemoveWorkspace {
                                        onRemoveWorkspace(row.node.url)
                                    } else {
                                        tree.removeWorkspace(url: row.node.url)
                                    }
                                } : nil
                            )
                            .contextMenu { rowMenu(for: row) }
                        }
                    }
                    .padding(.top, 4)
                    .padding(.bottom, 12)
                }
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
        .sheet(item: $iconEditTarget) { target in
            WorkspaceIconPickerSheet(
                name: target.name,
                isDirectory: target.isDirectory,
                initial: tree.customIcon(for: target.url),
                onApply: { picked in
                    tree.setCustomIcon(picked, for: target.url)
                    iconEditTarget = nil
                },
                onCancel: { iconEditTarget = nil }
            )
        }
    }

    // MARK: 右键菜单

    @ViewBuilder
    private func rowMenu(for row: FileRow) -> some View {
        let node = row.node
        let isRoot = row.isWorkspaceRoot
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
            Button("修改图标…") {
                iconEditTarget = IconEditTarget(url: node.url, name: node.name, isDirectory: node.isDirectory)
            }
            if tree.customIcon(for: node.url) != nil {
                Button("恢复默认图标") { tree.setCustomIcon(nil, for: node.url) }
            }
            Divider()
            Button("在访达中显示") { FileActions.revealInFinder(node.url) }
            if node.isDirectory {
                Button("在终端中打开") { FileActions.openInTerminal(node.url) }
            }
            Divider()
            Button("复制路径") { FileActions.copyToPasteboard(node.url.path) }
            Button("复制相对路径") {
                let root = tree.workspaceRoot(for: node.url) ?? tree.workspaceURL
                FileActions.copyToPasteboard(FileActions.relativePath(of: node.url, root: root))
            }
            Button("复制文件名") { FileActions.copyToPasteboard(node.name) }
            if isRoot {
                Divider()
                Button("添加工作文件夹…", action: onOpenFolder)
                Button("从工作区移除") {
                    if let onRemoveWorkspace {
                        onRemoveWorkspace(node.url)
                    } else {
                        tree.removeWorkspace(url: node.url)
                    }
                }
            } else {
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
        Button("添加工作文件夹…", action: onOpenFolder)
        if let root = tree.workspaceURL {
            Divider()
            Button("新建文件…") { FileActions.newFile(in: root, tabs: tabs) }
            Button("新建文件夹…") { FileActions.newFolder(in: root) }
            Divider()
            Button("在访达中显示主工作区") { FileActions.revealInFinder(root) }
            Button("刷新全部工作区") { tree.reload() }
            if let onCloseWorkspace {
                Divider()
                Button("关闭全部工作区", action: onCloseWorkspace)
            }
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
            Text(tree.workspaceURLs.count > 1 ? "工作区 (\(tree.workspaceURLs.count))" : "工作区")
                .font(.system(size: 11, weight: .bold))
                .tracking(0.8)
                .foregroundColor(TF.inkSubtle)
            Spacer()
            Button(action: onOpenFolder) {
                Image(systemName: "folder.badge.plus")
                    .font(.system(size: 11.5))
                    .foregroundColor(headerHover ? TF.inkStrong : TF.inkSubtle)
            }
            .buttonStyle(.plain)
            .help("添加工作文件夹（支持同时加载多个文件夹）")
            if !tree.workspaceURLs.isEmpty, let onCloseWorkspace {
                Button(action: onCloseWorkspace) {
                    Image(systemName: "xmark.circle")
                        .font(.system(size: 11.5))
                        .foregroundColor(headerHover ? TF.inkStrong : TF.inkSubtle)
                }
                .buttonStyle(.plain)
                .help("关闭全部工作区")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .padding(.top, 8)
        .contentShape(Rectangle())
        .onHover { headerHover = $0 }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "folder").font(.title2).foregroundColor(TF.inkFaint)
            Text("尚未添加工作文件夹").font(.system(size: 12)).foregroundColor(TF.inkSubtle)
            Button("添加工作文件夹", action: onOpenFolder).font(.system(size: 12))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct FileRowView: View {
    let row: FileRow
    let isExpanded: Bool
    let isActive: Bool
    var isSelected: Bool = false
    var customIcon: CustomFileIcon? = nil
    let onTap: () -> Void
    var onRemoveRoot: (() -> Void)? = nil

    @State private var hovering = false

    private var textColor: Color {
        if row.isWorkspaceRoot || isActive || isSelected { return TF.inkStrong }
        return row.node.isDirectory ? TF.ink : TF.inkMuted
    }

    private var background: Color {
        if isSelected { return Color(hex: 0x3B82F6).opacity(0.22) }
        if isActive { return TF.surfaceActive }
        if hovering { return TF.surfaceHover }
        return row.isWorkspaceRoot ? TF.surfaceHover.opacity(0.45) : Color.clear
    }

    /// 工作文件夹所在路径的精简展示（将主目录缩写为 ~）
    private var abbreviatedParentPath: String {
        let parent = row.node.url.deletingLastPathComponent().path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if parent == home { return "~" }
        if parent.hasPrefix(home + "/") {
            return "~" + parent.dropFirst(home.count)
        }
        return parent
    }

    var body: some View {
        HStack(spacing: 5) {
            // 文件夹展开/折叠箭头指示器
            if row.node.isDirectory {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundColor(isExpanded ? TF.inkMuted : TF.inkSubtle)
                    .frame(width: 10, alignment: .center)
            } else {
                Spacer().frame(width: 10)
            }

            icon
                .frame(width: 16, alignment: .center)

            if row.isWorkspaceRoot {
                Text(row.node.name)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(2)
                Text(abbreviatedParentPath)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(TF.inkSubtle)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .layoutPriority(1)
            } else {
                Text(row.node.name)
                    .font(.system(size: 12.5))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 4)

            if row.isWorkspaceRoot, hovering, let onRemoveRoot {
                Button(action: onRemoveRoot) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundColor(TF.inkSubtle)
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.plain)
                .help("从工作区移除")
            }
        }
        .foregroundColor(textColor)
        .padding(.leading, 10 + CGFloat(row.level) * 14)
        .padding(.trailing, 10)
        .padding(.vertical, row.isWorkspaceRoot ? 5.5 : 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background)
        .overlay(alignment: .top) {
            if row.isWorkspaceRoot {
                Rectangle().fill(TF.hairline).frame(height: 1)
            }
        }
        .contentShape(Rectangle())
        .help(row.isWorkspaceRoot ? row.node.url.path : row.node.name)
        .onHover { hovering = $0 }
        .onTapGesture(perform: onTap)
    }

    @ViewBuilder
    private var icon: some View {
        if let custom = customIcon {
            // 用户自定义图标：文件夹展开时全亮，折叠时微柔和
            let symbolName: String = {
                if row.node.isDirectory && custom.symbol == "folder" && isExpanded { return "folder.fill" }
                if row.node.isDirectory && custom.symbol == "folder.fill" && !isExpanded { return "folder" }
                return custom.symbol
            }()
            Image(systemName: symbolName)
                .font(.system(size: row.node.isDirectory ? 13 : 12))
                .foregroundColor(Color(hex: custom.colorHex).opacity(row.node.isDirectory && !isExpanded ? 0.78 : 1.0))
        } else if row.node.isDirectory {
            // 默认文件夹图标明确区分展开（实心带色）与折叠（空心线框）
            Image(systemName: isExpanded ? "folder.fill" : "folder")
                .font(.system(size: 13))
                .foregroundColor(isExpanded
                                 ? (row.isWorkspaceRoot ? TF.blue400 : TF.amber)
                                 : TF.inkSubtle)
        } else {
            let glyph = fileGlyph(for: row.node.name)
            Image(systemName: glyph.symbol)
                .font(.system(size: 12))
                .foregroundColor(glyph.color)
        }
    }
}

// MARK: - 图标自定义弹窗（支持文件夹 / 文件图标与配色选择）

private struct WorkspaceIconPickerSheet: View {
    let name: String
    let isDirectory: Bool
    let initial: CustomFileIcon?
    let onApply: (CustomFileIcon?) -> Void
    let onCancel: () -> Void

    @State private var selectedSymbol: String
    @State private var selectedColorHex: UInt32

    private static let folderSymbols: [String] = [
        "folder.fill", "folder", "folder.badge.gearshape", "folder.badge.person.crop",
        "tray.full.fill", "archivebox.fill", "books.vertical.fill", "briefcase.fill",
        "hammer.fill", "wrench.and.screwdriver.fill", "cpu", "externaldrive.fill",
        "star.fill", "bookmark.fill", "tag.fill", "cube.fill"
    ]

    private static let fileSymbols: [String] = [
        "doc.text.fill", "doc.plaintext", "curlybraces", "chevron.left.forwardslash.chevron.right",
        "terminal.fill", "swift", "book.fill", "note.text",
        "list.bullet.rectangle", "tablecells", "photo", "gearshape.fill",
        "key.fill", "lock.fill", "flame.fill", "bolt.fill"
    ]

    private static let colorSwatches: [(label: String, hex: UInt32)] = [
        ("蓝", 0x3B82F6),
        ("青", 0x06B6D4),
        ("绿", 0x22C55E),
        ("琥珀", 0xE5C07B),
        ("橙", 0xF97316),
        ("珊瑚", 0xF43F5E),
        ("紫", 0xA855F7),
        ("灰", 0x94A3B8)
    ]

    init(name: String, isDirectory: Bool, initial: CustomFileIcon?,
         onApply: @escaping (CustomFileIcon?) -> Void, onCancel: @escaping () -> Void) {
        self.name = name
        self.isDirectory = isDirectory
        self.initial = initial
        self.onApply = onApply
        self.onCancel = onCancel
        _selectedSymbol = State(initialValue: initial?.symbol ?? (isDirectory ? "folder.fill" : "doc.text.fill"))
        _selectedColorHex = State(initialValue: initial?.colorHex ?? 0x3B82F6)
    }

    var body: some View {
        let symbols = isDirectory ? Self.folderSymbols : Self.fileSymbols
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: selectedSymbol)
                    .font(.system(size: 20))
                    .foregroundColor(Color(hex: selectedColorHex))
                    .frame(width: 34, height: 34)
                    .background(Color(hex: selectedColorHex).opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(isDirectory ? "修改文件夹图标" : "修改文件图标")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(TF.inkStrong)
                    Text(name)
                        .font(.system(size: 11.5))
                        .foregroundColor(TF.inkSubtle)
                        .lineLimit(1)
                }
                Spacer()
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("选择图标")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(TF.inkSubtle)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 8), spacing: 6) {
                    ForEach(symbols, id: \.self) { sym in
                        let active = selectedSymbol == sym
                        Button { selectedSymbol = sym } label: {
                            Image(systemName: sym)
                                .font(.system(size: 14))
                                .foregroundColor(active ? Color(hex: selectedColorHex) : TF.inkMuted)
                                .frame(width: 34, height: 32)
                                .background(active ? Color(hex: selectedColorHex).opacity(0.18) : TF.surfaceHover)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .stroke(active ? Color(hex: selectedColorHex) : Color.clear, lineWidth: 1.2)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("选择颜色")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(TF.inkSubtle)
                HStack(spacing: 8) {
                    ForEach(Self.colorSwatches, id: \.hex) { sw in
                        let active = selectedColorHex == sw.hex
                        Button { selectedColorHex = sw.hex } label: {
                            Circle()
                                .fill(Color(hex: sw.hex))
                                .frame(width: 22, height: 22)
                                .overlay(
                                    Circle()
                                        .stroke(active ? TF.inkStrong : Color.clear, lineWidth: 2)
                                        .padding(-2)
                                )
                        }
                        .buttonStyle(.plain)
                        .help(sw.label)
                    }
                }
            }

            Divider()

            HStack {
                if initial != nil {
                    Button("恢复默认") { onApply(nil) }
                        .buttonStyle(.borderless)
                        .foregroundColor(TF.inkSubtle)
                }
                Spacer()
                Button("取消", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("应用") {
                    onApply(CustomFileIcon(symbol: selectedSymbol, colorHex: selectedColorHex))
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 340)
        .background(TF.editorBG)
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

import Foundation
import SwiftUI
import AppKit
import CoreServices
import UniformTypeIdentifiers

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
    case "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tiff", "tif", "bmp", "ico", "icns":
        return ("photo", Color(red: 0x98 / 255, green: 0xC3 / 255, blue: 0x79 / 255))
    case "mp4", "mov", "m4v", "3gp", "mkv", "avi", "flv", "wmv", "webm", "rmvb", "rm", "vob", "ogv":
        return ("film", Color(red: 0x61 / 255, green: 0xAF / 255, blue: 0xEF / 255))
    case "mp3", "m4a", "wav", "aiff", "aif", "aac", "flac", "caf", "m4r", "ogg", "opus", "wma", "ape":
        return ("waveform", Color(red: 0xC6 / 255, green: 0x78 / 255, blue: 0xDD / 255))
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
    /// 当前选中的激活工作区（新建文件默认落入该工作区）
    @Published var activeWorkspaceURL: URL? = nil
    @Published var roots: [FileNode] = []
    /// 已展开的目录（以 url.path 标识）；工作区根目录加载后默认展开
    @Published var expanded: Set<String> = []
    /// 多选（以 url.path 标识）；⌘ 点击切换、⇧ 点击连选
    @Published var selection: Set<String> = []
    /// 用户自定义的文件夹/文件图标（key 为 standardizedFileURL.path）
    @Published var customIcons: [String: CustomFileIcon] = [:]
    /// 拖拽悬停时的目标文件夹路径（用于高亮提示放置位置）
    @Published var dropTargetDirectoryPath: String? = nil
    /// 拖拽悬停时当前操作是否为「复制」（按住 ⌥ 复制，默认移动；外部拖入默认复制，按住 ⌘ 移动）
    @Published var dropIsCopy: Bool = false
    /// 文件树操作轻提示（如「已复制 3 项」「已移动 2 项」）
    @Published var statusMessage: String? = nil

    private var statusMessageWorkItem: DispatchWorkItem?

    /// 当前激活工作区（未指定时回退为第一个已加载的工作文件夹）
    var workspaceURL: URL? {
        if let active = activeWorkspaceURL,
           workspaceURLs.contains(where: { $0.standardizedFileURL.path == active.standardizedFileURL.path }) {
            return active
        }
        return workspaceURLs.first
    }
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
            if let savedActive = UserDefaults.standard.string(forKey: Self.workspaceKey),
               let matched = restored.first(where: { $0.standardizedFileURL.path == URL(fileURLWithPath: savedActive).standardizedFileURL.path }) {
                activeWorkspaceURL = matched
            } else {
                activeWorkspaceURL = restored.first
            }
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

    /// 判断某个工作区根目录是否为当前选中的激活工作区
    func isActiveWorkspace(_ url: URL) -> Bool {
        guard let active = workspaceURL else { return false }
        return active.standardizedFileURL.path == url.standardizedFileURL.path
    }

    /// 切换当前选中的激活工作区（传入工作区根目录或其下任意文件/目录均可）
    func setActiveWorkspace(_ url: URL) {
        let std = url.standardizedFileURL
        guard let root = workspaceRoot(for: std)
            ?? workspaceURLs.first(where: { $0.standardizedFileURL.path == std.path }) else { return }
        if activeWorkspaceURL?.standardizedFileURL.path != root.standardizedFileURL.path {
            activeWorkspaceURL = root
            persistWorkspaces()
        }
    }

    /// 添加一个或多个工作文件夹（已存在则自动展开并设为当前工作区，不覆盖其他工作文件夹）
    func addWorkspaces(_ urls: [URL]) {
        var added = false
        var lastTarget: URL? = nil
        for raw in urls {
            let std = raw.standardizedFileURL
            guard isDirectory(std) else { continue }
            lastTarget = std
            if !workspaceURLs.contains(where: { $0.standardizedFileURL.path == std.path }) {
                workspaceURLs.append(std)
                expanded.insert(std.path)
                added = true
            } else {
                expanded.insert(std.path)
            }
        }
        if let target = lastTarget {
            activeWorkspaceURL = target
        }
        if added {
            persistWorkspaces()
            reload()
        } else if lastTarget != nil {
            persistWorkspaces()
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
        if activeWorkspaceURL?.standardizedFileURL.path == targetPath {
            activeWorkspaceURL = workspaceURLs.first
        }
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
        activeWorkspaceURL = nil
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
            UserDefaults.standard.set(workspaceURL?.path ?? paths[0], forKey: Self.workspaceKey)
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

    func showTransientStatus(_ message: String) {
        statusMessageWorkItem?.cancel()
        statusMessage = message
        let item = DispatchWorkItem { [weak self] in
            self?.statusMessage = nil
        }
        statusMessageWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: item)
    }

    /// 键盘上下方向键移动或扩展连选（支持 ⇧ 连选）
    func moveSelectionStep(delta: Int, extend: Bool) {
        let rows = visibleRows()
        guard !rows.isEmpty else { return }
        let ids = rows.map(\.id)
        let currentIndex: Int
        if let anchor = selectionAnchor, let idx = ids.firstIndex(of: anchor) {
            currentIndex = idx
        } else if let firstSelected = ids.firstIndex(where: { selection.contains($0) }) {
            currentIndex = firstSelected
        } else {
            currentIndex = delta >= 0 ? -1 : rows.count
        }
        let nextIndex = max(0, min(rows.count - 1, currentIndex + delta))
        let targetRow = rows[nextIndex]
        setActiveWorkspace(targetRow.node.url)
        if extend {
            if selectionAnchor == nil {
                selectionAnchor = ids[max(0, min(rows.count - 1, currentIndex))]
            }
            guard let anchor = selectionAnchor, let from = ids.firstIndex(of: anchor) else {
                selectOnly(targetRow.id)
                return
            }
            selection = Set(ids[min(from, nextIndex)...max(from, nextIndex)])
            // 保持原 anchor 不变，更新移动游标为当前行
            selectionAnchor = anchor
        } else {
            selectOnly(targetRow.id)
        }
    }

    /// 解析粘贴或右键新建时的目标目录（选中文件夹则放进该文件夹，选中文件则放进其所在目录，否则放进当前工作区）
    func preferredTargetDirectory() -> URL? {
        let rows = visibleRows()
        if let primaryID = selectionAnchor ?? rows.first(where: { selection.contains($0.id) })?.id,
           let row = rows.first(where: { $0.id == primaryID }) {
            return row.node.isDirectory ? row.node.url : row.node.url.deletingLastPathComponent()
        }
        return workspaceURL
    }

    /// 在文件树中选中指定 URL 集合（用于拖移/复制粘贴完成后高亮新条目）
    func selectURLs(_ urls: [URL]) {
        let targetPaths = Set(urls.map { $0.standardizedFileURL.path })
        let matched = visibleRows()
            .filter { targetPaths.contains($0.node.url.standardizedFileURL.path) }
            .map(\.id)
        if !matched.isEmpty {
            selection = Set(matched)
            selectionAnchor = matched.first
        }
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

// MARK: - 内部多文件拖拽会话（支持多选文件一次性拖移/复制）

final class FileDragSession {
    static let shared = FileDragSession()
    var urls: [URL] = []
    var isActive: Bool { !urls.isEmpty }

    func begin(urls: [URL]) {
        self.urls = urls
    }

    func end() {
        self.urls = []
    }
}

// MARK: - 文件树键盘与剪贴板焦点桥接（聚焦文件树时响应 ⌘C / ⌘V / ⌥⌘V / ⌘A / 方向键 / ⌫）

private final class FileTreeKeyResponderNSView: NSView {
    var onCopy: (() -> Void)?
    var onPaste: ((_ moveInsteadOfCopy: Bool) -> Void)?
    var onSelectAll: (() -> Void)?
    var onDelete: (() -> Void)?
    var onOpenOrToggle: (() -> Void)?
    var onMoveSelection: ((_ delta: Int, _ extend: Bool) -> Void)?
    var onExpandOrCollapse: ((_ expand: Bool) -> Void)?
    var onClearSelection: (() -> Void)?
    var onFocusChange: ((Bool) -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocusChange?(true) }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { onFocusChange?(false) }
        return ok
    }

    @objc func copy(_ sender: Any?) {
        onCopy?()
    }

    @objc func paste(_ sender: Any?) {
        let move = NSEvent.modifierFlags.contains(.option)
        onPaste?(move)
    }

    @objc override func selectAll(_ sender: Any?) {
        onSelectAll?()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .intersection([.command, .option, .control, .shift])
        // ⌘C 复制选中文件
        if mods == .command && event.keyCode == 8 {
            onCopy?()
            return true
        }
        // ⌘V 粘贴文件 / ⌥⌘V 移动文件到此处
        if (mods == .command || mods == [.command, .option]) && event.keyCode == 9 {
            onPaste?(mods.contains(.option))
            return true
        }
        // ⌘A 全选文件
        if mods == .command && event.keyCode == 0 {
            onSelectAll?()
            return true
        }
        // ⌘⌫ 移到废纸篓
        if mods == .command && event.keyCode == 51 {
            onDelete?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .intersection([.command, .option, .control, .shift])
        switch event.keyCode {
        case 126: // ↑
            if mods.isEmpty || mods == .shift {
                onMoveSelection?(-1, mods.contains(.shift))
                return
            }
        case 125: // ↓
            if mods.isEmpty || mods == .shift {
                onMoveSelection?(1, mods.contains(.shift))
                return
            }
        case 123: // ← 折叠目录或跳至父目录
            if mods.isEmpty {
                onExpandOrCollapse?(false)
                return
            }
        case 124: // → 展开目录
            if mods.isEmpty {
                onExpandOrCollapse?(true)
                return
            }
        case 36, 76: // Return / Enter 打开文件或切换目录展开
            if mods.isEmpty {
                onOpenOrToggle?()
                return
            }
        case 51, 117: // Delete / Forward Delete
            if mods.isEmpty {
                onDelete?()
                return
            }
        case 53: // Esc 取消选择
            if mods.isEmpty {
                onClearSelection?()
                return
            }
        default:
            break
        }
        super.keyDown(with: event)
    }
}

private struct FileTreeKeyResponderRepresentable: NSViewRepresentable {
    let onAttach: (NSView) -> Void
    let onCopy: () -> Void
    let onPaste: (_ moveInsteadOfCopy: Bool) -> Void
    let onSelectAll: () -> Void
    let onDelete: () -> Void
    let onOpenOrToggle: () -> Void
    let onMoveSelection: (_ delta: Int, _ extend: Bool) -> Void
    let onExpandOrCollapse: (_ expand: Bool) -> Void
    let onClearSelection: () -> Void
    let onFocusChange: (Bool) -> Void

    func makeNSView(context: Context) -> FileTreeKeyResponderNSView {
        let v = FileTreeKeyResponderNSView(frame: .zero)
        updateCallbacks(on: v)
        DispatchQueue.main.async { onAttach(v) }
        return v
    }

    func updateNSView(_ nsView: FileTreeKeyResponderNSView, context: Context) {
        updateCallbacks(on: nsView)
    }

    private func updateCallbacks(on v: FileTreeKeyResponderNSView) {
        v.onCopy = onCopy
        v.onPaste = onPaste
        v.onSelectAll = onSelectAll
        v.onDelete = onDelete
        v.onOpenOrToggle = onOpenOrToggle
        v.onMoveSelection = onMoveSelection
        v.onExpandOrCollapse = onExpandOrCollapse
        v.onClearSelection = onClearSelection
        v.onFocusChange = onFocusChange
    }
}

// MARK: - 文件树拖放代理（支持工作区内移动/按住 ⌥ 复制、跨工作区拖移、访达拖入）

private final class FileTreeSpringExpandCoordinator {
    static let shared = FileTreeSpringExpandCoordinator()
    private var timer: DispatchWorkItem?
    private var pendingFolderID: String?

    func scheduleExpand(folderID: String, tree: FileTreeStore) {
        guard !tree.expanded.contains(folderID) else {
            cancel()
            return
        }
        if pendingFolderID == folderID { return }
        cancel()
        pendingFolderID = folderID
        let work = DispatchWorkItem { [weak tree] in
            guard let tree else { return }
            if tree.dropTargetDirectoryPath == folderID {
                tree.expanded.insert(folderID)
            }
        }
        timer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.65, execute: work)
    }

    func cancel() {
        timer?.cancel()
        timer = nil
        pendingFolderID = nil
    }
}

private struct FileTreeDropDelegate: DropDelegate {
    let targetDirectory: URL?
    let springFolderID: String?
    let tree: FileTreeStore
    let tabs: EditorTabs

    private func isCopyDrag() -> Bool {
        let flags = NSEvent.modifierFlags
        if FileDragSession.shared.isActive {
            // 工作区内拖移：默认移动，按住 Option (⌥) 复制（与 macOS 访达一致）
            return flags.contains(.option)
        } else {
            // 从访达等外部拖入：默认复制，按住 Command (⌘) 移动（与 macOS 访达一致）
            return !flags.contains(.command)
        }
    }

    func validateDrop(info: DropInfo) -> Bool {
        guard targetDirectory != nil else { return false }
        return FileDragSession.shared.isActive || info.hasItemsConforming(to: [.fileURL])
    }

    func dropEntered(info: DropInfo) {
        guard let dir = targetDirectory else { return }
        tree.dropTargetDirectoryPath = dir.standardizedFileURL.path
        tree.dropIsCopy = isCopyDrag()
        if let folderID = springFolderID {
            FileTreeSpringExpandCoordinator.shared.scheduleExpand(folderID: folderID, tree: tree)
        } else {
            FileTreeSpringExpandCoordinator.shared.cancel()
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard let dir = targetDirectory else { return DropProposal(operation: .forbidden) }
        tree.dropTargetDirectoryPath = dir.standardizedFileURL.path
        let copy = isCopyDrag()
        tree.dropIsCopy = copy
        return DropProposal(operation: copy ? .copy : .move)
    }

    func dropExited(info: DropInfo) {
        if let dir = targetDirectory,
           tree.dropTargetDirectoryPath == dir.standardizedFileURL.path {
            tree.dropTargetDirectoryPath = nil
        }
        FileTreeSpringExpandCoordinator.shared.cancel()
    }

    func performDrop(info: DropInfo) -> Bool {
        FileTreeSpringExpandCoordinator.shared.cancel()
        tree.dropTargetDirectoryPath = nil
        guard let destDir = targetDirectory else { return false }
        let isCopy = isCopyDrag()

        if FileDragSession.shared.isActive {
            let urls = FileDragSession.shared.urls
            FileDragSession.shared.end()
            guard !urls.isEmpty else { return false }
            DispatchQueue.main.async {
                FileActions.transferItems(urls: urls, toDirectory: destDir, isCopy: isCopy, tabs: tabs, tree: tree)
            }
            return true
        }

        let providers = info.itemProviders(for: [.fileURL])
        guard !providers.isEmpty else { return false }
        let group = DispatchGroup()
        let lock = NSLock()
        var collected: [URL] = []

        for provider in providers {
            group.enter()
            _ = provider.loadObject(ofClass: NSURL.self) { item, _ in
                defer { group.leave() }
                if let url = item as? URL, url.isFileURL {
                    lock.lock()
                    collected.append(url)
                    lock.unlock()
                }
            }
        }

        group.notify(queue: .main) {
            FileDragSession.shared.end()
            guard !collected.isEmpty else { return }
            FileActions.transferItems(urls: collected, toDirectory: destDir, isCopy: isCopy, tabs: tabs, tree: tree)
        }
        return true
    }
}

// MARK: - 文件树视图（多工作区 + 展开/折叠状态图标 + 自定义图标 + 拖拽移动/复制 + 剪贴板复制粘贴）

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
    @State private var keyResponderView: NSView? = nil
    @State private var isTreeFocused: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if let status = tree.statusMessage {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 10))
                    Text(status)
                        .font(.system(size: 10.5, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundColor(TF.blue400)
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(TF.blue500.opacity(0.12))
            }
            if !tree.roots.isEmpty {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(tree.visibleRows()) { row in
                            let rowDropDir = row.node.isDirectory ? row.node.url : row.node.url.deletingLastPathComponent()
                            let isDropHighlighted = tree.dropTargetDirectoryPath == row.node.url.standardizedFileURL.path
                            FileRowView(
                                row: row,
                                isExpanded: tree.expanded.contains(row.id),
                                isActive: !row.node.isDirectory && row.node.url.path == activePath,
                                isActiveWorkspace: row.isWorkspaceRoot && tree.isActiveWorkspace(row.node.url),
                                isSelected: tree.selection.contains(row.id),
                                isTreeFocused: isTreeFocused,
                                isDropTarget: isDropHighlighted,
                                dropIsCopy: tree.dropIsCopy,
                                customIcon: tree.customIcon(for: row.node.url),
                                onTap: {
                                    focusFileTree()
                                    handleTap(row.node)
                                },
                                onRemoveRoot: row.isWorkspaceRoot ? {
                                    if let onRemoveWorkspace {
                                        onRemoveWorkspace(row.node.url)
                                    } else {
                                        tree.removeWorkspace(url: row.node.url)
                                    }
                                } : nil
                            )
                            .if(!row.isWorkspaceRoot) { view in
                                view.onDrag {
                                    let dragURLs: [URL]
                                    if tree.selection.contains(row.id) {
                                        let selected = tree.selectedURLs()
                                        dragURLs = selected.isEmpty ? [row.node.url] : selected
                                    } else {
                                        tree.selectOnly(row.id)
                                        dragURLs = [row.node.url]
                                    }
                                    FileDragSession.shared.begin(urls: dragURLs)
                                    return NSItemProvider(object: row.node.url as NSURL)
                                }
                            }
                            .onDrop(
                                of: [.fileURL],
                                delegate: FileTreeDropDelegate(
                                    targetDirectory: rowDropDir,
                                    springFolderID: row.node.isDirectory ? row.id : nil,
                                    tree: tree,
                                    tabs: tabs
                                )
                            )
                            .contextMenu { rowMenu(for: row) }
                        }
                    }
                    .padding(.top, 4)
                    .padding(.bottom, 12)
                    .frame(maxWidth: .infinity, minHeight: 220, alignment: .topLeading)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        focusFileTree()
                        tree.clearSelection()
                    }
                }
                .onDrop(
                    of: [.fileURL],
                    delegate: FileTreeDropDelegate(
                        targetDirectory: tree.workspaceURL,
                        springFolderID: nil,
                        tree: tree,
                        tabs: tabs
                    )
                )
                .contextMenu { blankMenu }
                .overlay(alignment: .bottom) {
                    if let dropPath = tree.dropTargetDirectoryPath {
                        let folderName = (dropPath as NSString).lastPathComponent
                        HStack(spacing: 5) {
                            Image(systemName: tree.dropIsCopy ? "plus.square.on.square" : "arrow.right.doc.on.clipboard")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text("\(tree.dropIsCopy ? "复制到" : "移动到")「\(folderName)」")
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(TF.blue500))
                        .shadow(color: Color.black.opacity(0.35), radius: 6, y: 2)
                        .padding(.bottom, 10)
                        .allowsHitTesting(false)
                    }
                }
            } else {
                emptyState
                    .onDrop(
                        of: [.fileURL],
                        delegate: FileTreeDropDelegate(
                            targetDirectory: tree.workspaceURL,
                            springFolderID: nil,
                            tree: tree,
                            tabs: tabs
                        )
                    )
            }
        }
        .background(
            FileTreeKeyResponderRepresentable(
                onAttach: { keyResponderView = $0 },
                onCopy: { copySelectedItems() },
                onPaste: { moveInstead in pasteItemsFromClipboard(moveInstead: moveInstead) },
                onSelectAll: { tree.selectAllVisible() },
                onDelete: {
                    let urls = tree.selectedURLs()
                    if !urls.isEmpty { FileActions.trashMany(urls: urls, tabs: tabs) }
                },
                onOpenOrToggle: { openOrToggleSelected() },
                onMoveSelection: { delta, extend in tree.moveSelectionStep(delta: delta, extend: extend) },
                onExpandOrCollapse: { expand in handleLeftRightKey(expand: expand) },
                onClearSelection: { tree.clearSelection() },
                onFocusChange: { isTreeFocused = $0 }
            )
            .frame(width: 0, height: 0)
            .opacity(0)
        )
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

    private func focusFileTree() {
        if let v = keyResponderView, v.window?.firstResponder !== v {
            v.window?.makeFirstResponder(v)
        }
    }

    private func copySelectedItems() {
        let urls = tree.selectedURLs()
        guard !urls.isEmpty else { return }
        FileActions.copyFilesToPasteboard(urls)
        tree.showTransientStatus("已复制 \(urls.count) 项（⌘V 粘贴 · ⌥⌘V 移动）")
    }

    private func pasteItemsFromClipboard(moveInstead: Bool, into explicitDir: URL? = nil) {
        let clipURLs = FileActions.pasteboardFileURLs()
        guard !clipURLs.isEmpty else { return }
        guard let destDir = explicitDir ?? tree.preferredTargetDirectory() else { return }
        FileActions.transferItems(urls: clipURLs, toDirectory: destDir, isCopy: !moveInstead, tabs: tabs, tree: tree)
    }

    private func openOrToggleSelected() {
        let rows = tree.visibleRows()
        let selectedRows = rows.filter { tree.selection.contains($0.id) }
        guard !selectedRows.isEmpty else { return }
        if selectedRows.count == 1, let only = selectedRows.first {
            if only.node.isDirectory {
                tree.toggle(only.id)
            } else {
                onOpenFile(only.node.url)
            }
        } else {
            for r in selectedRows where !r.node.isDirectory {
                onOpenFile(r.node.url)
            }
        }
    }

    private func handleLeftRightKey(expand: Bool) {
        let rows = tree.visibleRows()
        guard let first = rows.first(where: { tree.selection.contains($0.id) }) else { return }
        if expand {
            if first.node.isDirectory {
                tree.expanded.insert(first.id)
            }
        } else {
            if first.node.isDirectory && tree.expanded.contains(first.id) {
                tree.expanded.remove(first.id)
            } else if !first.isWorkspaceRoot {
                let parentPath = first.node.url.deletingLastPathComponent().path
                if let parentRow = rows.first(where: { $0.node.url.path == parentPath }) {
                    tree.selectOnly(parentRow.id)
                }
            }
        }
    }

    // MARK: 右键菜单

    @ViewBuilder
    private func rowMenu(for row: FileRow) -> some View {
        let node = row.node
        let isRoot = row.isWorkspaceRoot
        let targetDir = node.isDirectory ? node.url : node.url.deletingLastPathComponent()
        let batch = tree.selection.count > 1 && tree.selection.contains(node.id)
        let clipboardFiles = FileActions.pasteboardFileURLs()

        if batch {
            let urls = tree.selectedURLs()
            let files = urls.filter { !FileActions.isDirectoryURL($0) }
            if !files.isEmpty {
                Button("打开所选 \(files.count) 个文件") { files.forEach { onOpenFile($0) } }
            }
            Button("复制所选 \(urls.count) 项") {
                FileActions.copyFilesToPasteboard(urls)
                tree.showTransientStatus("已复制 \(urls.count) 项")
            }
            if !clipboardFiles.isEmpty {
                Button("粘贴 \(clipboardFiles.count) 项到「\(targetDir.lastPathComponent)」") {
                    pasteItemsFromClipboard(moveInstead: false, into: targetDir)
                }
                Button("将 \(clipboardFiles.count) 项移动到「\(targetDir.lastPathComponent)」") {
                    pasteItemsFromClipboard(moveInstead: true, into: targetDir)
                }
            }
            Divider()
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
            if !isRoot {
                Button("复制「\(node.name)」") {
                    FileActions.copyFilesToPasteboard([node.url])
                    tree.showTransientStatus("已复制「\(node.name)」")
                }
            }
            if !clipboardFiles.isEmpty {
                Button("粘贴 \(clipboardFiles.count) 项到「\(targetDir.lastPathComponent)」") {
                    pasteItemsFromClipboard(moveInstead: false, into: targetDir)
                }
                Button("将 \(clipboardFiles.count) 项移动到「\(targetDir.lastPathComponent)」") {
                    pasteItemsFromClipboard(moveInstead: true, into: targetDir)
                }
            }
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
                Button(tree.isActiveWorkspace(node.url) ? "当前默认工作区 ✓" : "设为当前工作区（新建文件默认保存于此）") {
                    tree.setActiveWorkspace(node.url)
                }
                .disabled(tree.isActiveWorkspace(node.url))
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
        let clipboardFiles = FileActions.pasteboardFileURLs()
        Button("添加工作文件夹…", action: onOpenFolder)
        if let root = tree.workspaceURL {
            if !clipboardFiles.isEmpty {
                Divider()
                Button("粘贴 \(clipboardFiles.count) 项到「\(root.lastPathComponent)」") {
                    pasteItemsFromClipboard(moveInstead: false, into: root)
                }
                Button("将 \(clipboardFiles.count) 项移动到「\(root.lastPathComponent)」") {
                    pasteItemsFromClipboard(moveInstead: true, into: root)
                }
            }
            Divider()
            Button("新建文件…") { FileActions.newFile(in: root, tabs: tabs) }
            Button("新建文件夹…") { FileActions.newFolder(in: root) }
            Divider()
            Button("在访达中显示当前工作区") { FileActions.revealInFinder(root) }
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
        if flags.contains(.command) || flags.contains(.control) {
            tree.toggleSelection(node.id)
            return
        }
        tree.setActiveWorkspace(node.url)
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
            if tree.selection.count > 1 {
                Text("已选 \(tree.selection.count)")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(TF.blue400)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(TF.blue500.opacity(0.16)))
            }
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

private extension View {
    @ViewBuilder
    func `if`<Transform: View>(_ condition: Bool, transform: (Self) -> Transform) -> some View {
        if condition {
            transform(self)
        } else {
            self
        }
    }
}

private struct FileRowView: View {
    let row: FileRow
    let isExpanded: Bool
    let isActive: Bool
    var isActiveWorkspace: Bool = false
    var isSelected: Bool = false
    var isTreeFocused: Bool = false
    var isDropTarget: Bool = false
    var dropIsCopy: Bool = false
    var customIcon: CustomFileIcon? = nil
    let onTap: () -> Void
    var onRemoveRoot: (() -> Void)? = nil

    @State private var hovering = false

    private var textColor: Color {
        if isDropTarget || isActiveWorkspace || isActive || isSelected { return TF.inkStrong }
        if row.isWorkspaceRoot { return TF.ink }
        return row.node.isDirectory ? TF.ink : TF.inkMuted
    }

    private var background: Color {
        if isDropTarget { return TF.blue500.opacity(0.24) }
        if isSelected {
            return isTreeFocused ? Color(hex: 0x3B82F6).opacity(0.28) : Color(hex: 0x3B82F6).opacity(0.18)
        }
        if isActive { return TF.surfaceActive }
        if hovering { return TF.surfaceHover }
        if isActiveWorkspace { return TF.blue500.opacity(0.11) }
        return row.isWorkspaceRoot ? TF.surfaceHover.opacity(0.40) : Color.clear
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

            if isDropTarget && row.node.isDirectory {
                Text(dropIsCopy ? "复制" : "移入")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Capsule().fill(TF.blue500))
                    .fixedSize()
            } else if isActiveWorkspace {
                Text("当前")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundColor(TF.blue500)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Capsule().fill(TF.blue500.opacity(0.16)))
                    .fixedSize()
                    .help("当前选中的工作区：新建文件将默认保存在此工作区")
            }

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
        .overlay(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .stroke(isDropTarget ? TF.blue500 : Color.clear, lineWidth: 1.5)
                .padding(.horizontal, 3)
        )
        .overlay(alignment: .leading) {
            if isActiveWorkspace {
                Rectangle().fill(TF.blue500).frame(width: 3)
            }
        }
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
            // 默认文件夹图标明确区分：当前激活工作区（实心蓝色）、未选中工作区（柔和灰/线框）、子目录（琥珀色/线框）
            Image(systemName: isActiveWorkspace ? "folder.fill" : (isExpanded ? "folder.fill" : "folder"))
                .font(.system(size: 13))
                .foregroundColor(
                    isActiveWorkspace
                        ? TF.blue500
                        : (row.isWorkspaceRoot
                           ? (isExpanded ? TF.inkMuted : TF.inkSubtle)
                           : (isExpanded ? TF.amber : TF.inkSubtle))
                )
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

    // MARK: - 文件剪贴板与批量拖拽移动 / 复制

    /// 将一个或多个文件/文件夹写入系统剪贴板（兼容访达及其他 macOS 应用）
    static func copyFilesToPasteboard(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(urls as [NSURL])
    }

    /// 读取系统剪贴板中的有效本地文件 URL（兼容在 TraceFlow 内复制或从访达中复制的文件）
    static func pasteboardFileURLs() -> [URL] {
        let pb = NSPasteboard.general
        let objects = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return objects.filter { $0.isFileURL && FileManager.default.fileExists(atPath: $0.path) }
    }

    private static func copyName(for originalName: String) -> String {
        let ns = originalName as NSString
        let ext = ns.pathExtension
        let base = ns.deletingPathExtension
        return ext.isEmpty ? "\(base) 副本" : "\(base) 副本.\(ext)"
    }

    /// 批量移动或复制文件/文件夹到目标目录（支持防自我嵌套、同名冲突处理、自动同步已打开标签页路径）
    static func transferItems(urls: [URL],
                              toDirectory destDir: URL,
                              isCopy: Bool,
                              tabs: EditorTabs,
                              tree: FileTreeStore? = nil) {
        let fm = FileManager.default
        let stdDest = destDir.standardizedFileURL
        guard isDirectory(stdDest) else { return }

        // 去重并过滤父子包含关系（若同时选中目录及其子文件，只操作父目录）
        let uniqueInputs = Array(Set(urls.map(\.standardizedFileURL)))
        let dirPrefixes = uniqueInputs.filter { isDirectory($0) }.map { $0.path + "/" }
        let topURLs = uniqueInputs.filter { item in
            !dirPrefixes.contains { item.path.hasPrefix($0) }
        }
        guard !topURLs.isEmpty else { return }

        enum ConflictResolution { case ask, replaceAll, keepBothAll, skipAll }
        var conflictPolicy: ConflictResolution = .ask
        var placedURLs: [URL] = []
        var failed: [String] = []

        for src in topURLs {
            guard fm.fileExists(atPath: src.path) else { continue }

            // 防止将文件夹拖入自身或子目录中
            if isDirectory(src) && (stdDest.path == src.path || stdDest.path.hasPrefix(src.path + "/")) {
                showError("无法将「\(src.lastPathComponent)」\(isCopy ? "复制" : "移动")到其自身或子文件夹中。")
                continue
            }

            let sameParent = (src.deletingLastPathComponent().standardizedFileURL.path == stdDest.path)
            if !isCopy && sameParent {
                // 移动到当前所在目录，无需操作
                continue
            }

            var destination = stdDest.appendingPathComponent(src.lastPathComponent)

            if fm.fileExists(atPath: destination.path) {
                if isCopy && sameParent {
                    // 同一目录内复制粘贴（或按住 ⌥ 拖回原目录）：自动生成「文件名 副本」，与访达一致
                    destination = uniqueURL(in: stdDest, name: copyName(for: src.lastPathComponent))
                } else {
                    var action = conflictPolicy
                    if action == .ask {
                        let alert = NSAlert()
                        alert.alertStyle = .warning
                        alert.messageText = "目标位置已存在「\(src.lastPathComponent)」"
                        alert.informativeText = isCopy
                            ? "要替换现有项目，还是保留两者（自动重命名为副本）？"
                            : "要替换现有项目，还是跳过此项？"
                        alert.addButton(withTitle: "替换")
                        alert.addButton(withTitle: isCopy ? "保留两者" : "跳过")
                        alert.addButton(withTitle: "取消")
                        let resp = alert.runModal()
                        if resp == .alertFirstButtonReturn {
                            action = .replaceAll
                            conflictPolicy = .replaceAll
                        } else if resp == .alertSecondButtonReturn {
                            action = isCopy ? .keepBothAll : .skipAll
                            conflictPolicy = action
                        } else {
                            break
                        }
                    }

                    switch action {
                    case .replaceAll:
                        do {
                            try fm.trashItem(at: destination, resultingItemURL: nil)
                            tabs.discard(under: destination)
                        } catch {
                            failed.append(src.lastPathComponent)
                            continue
                        }
                    case .keepBothAll:
                        destination = uniqueURL(in: stdDest, name: copyName(for: src.lastPathComponent))
                    case .skipAll, .ask:
                        continue
                    }
                }
            }

            do {
                if isCopy {
                    try fm.copyItem(at: src, to: destination)
                } else {
                    try fm.moveItem(at: src, to: destination)
                    tabs.fileMoved(from: src, to: destination)
                }
                placedURLs.append(destination)
            } catch {
                failed.append(src.lastPathComponent)
            }
        }

        if !placedURLs.isEmpty {
            tree?.expanded.insert(stdDest.path)
            tree?.setActiveWorkspace(stdDest)
            notifyChanged()
            let verb = isCopy ? "复制" : "移动"
            tree?.showTransientStatus("已\(verb) \(placedURLs.count) 项到「\(stdDest.lastPathComponent)」")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                tree?.selectURLs(placedURLs)
            }
        }

        if !failed.isEmpty {
            showError("以下项目\(isCopy ? "复制" : "移动")失败：\(failed.joined(separator: "、"))")
        }
    }
}

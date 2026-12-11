import Foundation
import SwiftUI
import AppKit
import Combine

// MARK: - 标签页生命周期弹窗

/// 关闭标签页 / 关闭最后一个标签页时的确认弹窗，由 EditorWorkspace 统一呈现
enum TabLifecycleAlert: Identifiable {
    case unsaved(EditorSession)
    case lastTab
    /// 磁盘文件被外部修改，而本地有未保存修改
    case externalConflict(EditorSession)
    /// 批量关闭时有多个未保存文档
    case unsavedBatch([EditorSession])

    var id: String {
        switch self {
        case .unsaved(let session): return "unsaved-\(session.id)"
        case .lastTab: return "lastTab"
        case .externalConflict(let session): return "conflict-\(session.id)"
        case .unsavedBatch(let list): return "batch-\(list.map { $0.id }.joined(separator: ","))"
        }
    }

    var title: String {
        switch self {
        case .unsaved(let session):
            return session.isMissingOnDisk && !session.isDirty
                ? "「\(session.title)」已从磁盘删除，关闭前是否另存？"
                : "关闭「\(session.title)」前是否保存修改？"
        case .lastTab: return "关闭最后一个标签页"
        case .externalConflict(let session): return "「\(session.title)」已被其他程序修改"
        case .unsavedBatch(let list): return "有 \(list.count) 个文档存在未保存的修改"
        }
    }

    var message: String {
        switch self {
        case .unsaved(let session):
            return session.isMissingOnDisk ? "原文件已被删除或移走。如果不保存，编辑器中的内容将会丢失。"
                                           : "如果不保存，您的修改将会丢失。"
        case .lastTab: return "您希望保留空白页，还是直接关闭窗口？您可以在设置中修改此默认行为。"
        case .externalConflict: return "磁盘上的文件已经变化，而你在此之前已有未保存的修改。请选择如何处理。"
        case .unsavedBatch(let list):
            return list.prefix(5).map { "· " + $0.title }.joined(separator: "\n")
                + (list.count > 5 ? "\n…等 \(list.count) 个" : "")
        }
    }
}

// MARK: - 多标签页

final class EditorTabs: ObservableObject {
    @Published var sessions: [EditorSession] = []
    @Published var activeID: String? {
        didSet {
            guard oldValue != activeID else { return }
            for s in sessions where s.id != activeID {
                s.media?.pause()
            }
        }
    }
    @Published var workspaceURL: URL?
    @Published var alert: TabLifecycleAlert?
    /// 本地缓存的最近打开文件列表（避免在 SwiftUI App.body 中同步调用 NSDocumentController.recentDocumentURLs 阻塞主线程）
    @Published var recentFileURLs: [URL] = []
    private static let recentFilesKey = "tf.recentFilePaths"
    /// 统一对话框（外部修改冲突 / 替换确认 / 保存失败 / 启动恢复）；由 `.tfDialogHost(tabs)` 呈现
    let dialogs = DialogCenter()
    let store: Store
    private var sessionCancellables = Set<AnyCancellable>()
    /// 最近关闭的标签（⌘⇧T 恢复），最多 10 个
    private(set) var closedStack: [(url: URL, line: Int)] = []
    private var pendingBatchClean: [EditorSession] = []
    private var activationObserver: NSObjectProtocol?
    /// 会话 id → 当前草稿文件名；与上次写草稿时的 contentRevision / undo 深度，用于避免重复写
    private var draftNames: [String: String] = [:]
    private var draftMarks: [String: Int] = [:]
    private var recoveryCancellables = Set<AnyCancellable>()
    /// 上次启动异常退出并已恢复内容时为 true（界面可据此在状态栏提示）
    private(set) var recoveredFromCrash = false
    /// 启动时发现带草稿的异常退出快照，等待用户在对话框中选择恢复 / 丢弃
    private var pendingRecovery: SessionSnapshot?

    init(store: Store) {
        self.store = store
        self.workspaceURL = Self.restoredWorkspace()
        self.recentFileURLs = Self.loadRecentFiles()
        // 启动时自动创建初始文件：有工作区用工作区，否则用默认目录。
        // 绝不能在 init 阶段弹模态面板（NSSavePanel），否则会破坏启动流程、触发 state restoration 崩溃。
        if !restoreSessionIfNeeded() { openInitialDocument() }
        observeForRecovery()
        // 应用重新激活时比对 mtime / 大小：兜底原子替换式保存让监听失效的情况
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.sessions.forEach { $0.checkDisk() }
        }
    }

    func recordRecentFile(_ url: URL) {
        let std = url.standardizedFileURL
        var list = recentFileURLs.filter { $0.standardizedFileURL.path != std.path }
        list.insert(std, at: 0)
        if list.count > 12 { list = Array(list.prefix(12)) }
        recentFileURLs = list
        UserDefaults.standard.set(list.map(\.path), forKey: Self.recentFilesKey)
        DispatchQueue.global(qos: .utility).async {
            NSDocumentController.shared.noteNewRecentDocumentURL(std)
        }
    }

    func clearRecentFiles() {
        recentFileURLs.removeAll()
        UserDefaults.standard.removeObject(forKey: Self.recentFilesKey)
        DispatchQueue.global(qos: .utility).async {
            NSDocumentController.shared.clearRecentDocuments(nil)
        }
    }

    private static func loadRecentFiles() -> [URL] {
        let paths = UserDefaults.standard.stringArray(forKey: recentFilesKey) ?? []
        return paths.compactMap { p in
            FileManager.default.fileExists(atPath: p) ? URL(fileURLWithPath: p) : nil
        }
    }

    /// 启动无历史标签时的初始草稿（落在缓存目录，不自动在工作区里生成空文件）
    private func openInitialDocument() {
        let url = makePlainUntitledURL(in: AppPaths.documents, ext: nil)
        createIfNeeded(url)
        open(url: url, untitled: true)
    }

    /// 时间戳只精确到秒；同名时追加序号，保证每次新建都能得到一个新标签
    private func makeUntitledURL(ext: String) -> URL {
        let dir = workspaceURL ?? AppPaths.documents
        let stamp = DateFormatter.tfFile.string(from: Date())
        var candidate = dir.appendingPathComponent("未命名-\(stamp).\(ext)")
        var index = 2
        while FileManager.default.fileExists(atPath: candidate.path)
                || sessions.contains(where: { $0.file.url.path == candidate.path }) {
            candidate = dir.appendingPathComponent("未命名-\(stamp)-\(index).\(ext)")
            index += 1
        }
        return candidate
    }

    /// 生成「新建文本」文件名（有激活工作区时直接落在该工作区，否则落在缓存目录）
    private func makePlainUntitledURL(in dir: URL, ext: String?) -> URL {
        AppPaths.ensure()
        let suffix = ext.map { ".\($0)" } ?? ""
        var candidate = dir.appendingPathComponent("新建文本\(suffix)")
        var index = 2
        while FileManager.default.fileExists(atPath: candidate.path)
                || sessions.contains(where: { $0.file.url.path == candidate.path }) {
            candidate = dir.appendingPathComponent("新建文本 \(index)\(suffix)")
            index += 1
        }
        return candidate
    }

    private static func restoredWorkspace() -> URL? {
        guard let path = UserDefaults.standard.string(forKey: FileTreeStore.workspaceKey) else { return nil }
        let url = URL(fileURLWithPath: path)
        return FileManager.default.fileExists(atPath: path) ? url : nil
    }

    var active: EditorSession? { sessions.first { $0.id == activeID } }

    /// 标签栏「+」/ ⌘T 新建文件：有当前选中工作区时直接创建在该工作区中，否则创建在缓存目录
    func openNewUntitled() {
        if let dir = workspaceURL {
            let url = makePlainUntitledURL(in: dir, ext: "txt")
            createIfNeeded(url)
            NotificationCenter.default.post(name: .tfWorkspaceChanged, object: nil)
            open(url: url, untitled: false)
        } else {
            let url = makePlainUntitledURL(in: AppPaths.documents, ext: nil)
            createIfNeeded(url)
            open(url: url, untitled: true)
        }
    }

    /// 按指定后缀新建文件（供顶栏菜单、新建流程图等显式格式入口使用，默认落在当前选中工作区）
    func openNew(ext: String = "md") {
        let url = makeUntitledURL(ext: ext)
        createIfNeeded(url)
        if workspaceURL != nil {
            NotificationCenter.default.post(name: .tfWorkspaceChanged, object: nil)
        }
        open(url: url, untitled: workspaceURL == nil)
    }

    private func createIfNeeded(_ url: URL) {
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
    }

    func open(url: URL, untitled: Bool = false, allowPrompt: Bool = true) {
        if let existing = sessions.first(where: { $0.file.url.path == url.path }) {
            activeID = existing.id
            return
        }
        // 文件已不在磁盘上（文件树里的过期行等）：不要凭空建出一个空文件，改为刷新文件树
        if !untitled, !FileManager.default.fileExists(atPath: url.path) {
            NotificationCenter.default.post(name: .tfWorkspaceChanged, object: nil)
            if allowPrompt { FileActions.showError("「\(url.lastPathComponent)」已不存在，文件树已刷新。") }
            return
        }
        var session = EditorSession(url: url, store: store)
        if session.file.needsEncodingPrompt && !allowPrompt {
            // 启动恢复阶段不弹模态框：按只读降级方式打开，用户之后可在状态栏重新选择编码
            session = EditorSession(url: url, store: store, allowLossyReadOnly: true)
        } else if session.file.needsEncodingPrompt {
            let alert = NSAlert()
            alert.messageText = "无法自动识别「\(url.lastPathComponent)」的编码"
            alert.informativeText = "该文件既非严格 UTF-8 也非 GB18030。请选择解码方式，或以只读方式打开（内容可能不完整，不能保存）。"
            alert.addButton(withTitle: "按 GB18030 打开")
            alert.addButton(withTitle: "按 UTF-16 LE 打开")
            alert.addButton(withTitle: "只读方式打开")
            alert.addButton(withTitle: "取消")
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                session = EditorSession(url: url, store: store, forcedEncoding: .gb18030)
            case .alertSecondButtonReturn:
                session = EditorSession(url: url, store: store, forcedEncoding: .utf16LE)
            case .alertThirdButtonReturn:
                session = EditorSession(url: url, store: store, allowLossyReadOnly: true)
            default:
                return
            }
        }
        attach(session, untitled: untitled)
    }

    /// 登记新建好的会话（标签转发、磁盘监听、冲突回调）
    private func attach(_ session: EditorSession, untitled: Bool) {
        session.isUntitled = untitled
        session.externalConflictHandler = { [weak self] s in self?.presentExternalConflict(s) }
        session.dialogPresenter = { [weak self] spec in
            if let self = self { self.dialogs.present(spec) } else { DialogFallback.run(spec) }
        }
        session.startDiskWatching()
        if !untitled { recordRecentFile(session.file.url) }
        // 转发 session 的 @Published 变化（showOutline/showMinimap/...），
        // 触发 tabs.objectWillChange，从而刷新 EditorWorkspace 的条件渲染。
        session.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &sessionCancellables)
        sessions.append(session)
        activeID = session.id
    }

    /// 关闭标签页：有未保存修改时先询问，避免直接丢失内容
    func close(id: String) {
        guard let session = sessions.first(where: { $0.id == id }) else { return }
        if session.needsSavePrompt {
            alert = .unsaved(session)
            return
        }
        performClose(id: id)
    }

    /// 用户在「保存 / 不保存」中做出选择后继续关闭；「取消」只收起弹窗
    func resolveUnsavedClose(save: Bool) {
        guard case .unsaved(let session) = alert else { return }
        alert = nil
        // 延后一拍，避免与「最后一个标签页」弹窗在同一次渲染中相互抢占
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if save {
                session.save()
                // 未命名文档在保存面板中点了「取消」时仍是脏状态，保留该标签页
                if session.needsSavePrompt { return }
            }
            self.performClose(id: session.id)
        }
    }

    func dismissAlert() { alert = nil }

    /// 记住首次询问时用户的选择，后续按此偏好执行
    func chooseLastTabAction(_ action: LastTabAction) {
        let defaults = UserDefaults.standard
        defaults.set(action.rawValue, forKey: SettingsKey.actionOnLastTabClosed)
        defaults.set(true, forKey: SettingsKey.hasPromptedLastTabAction)
        alert = nil
        if action == .closeWindow {
            DispatchQueue.main.async { Self.closeMainWindow() }
        }
    }

    private func performClose(id: String) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        let closing = sessions[index]
        closing.media?.stop()
        closing.stopDiskWatching()
        if !closing.isUntitled, FileManager.default.fileExists(atPath: closing.file.url.path) {
            closedStack.append((closing.file.url, closing.cursors.first?.line ?? 0))
            if closedStack.count > 10 { closedStack.removeFirst() }
        }
        // 关闭未修改的空未命名文档：删除它在磁盘上占位的空文件（避免堆积）
        if closing.isUntitled, !closing.isDirty, closing.file.byteCount == 0 {
            try? FileManager.default.removeItem(at: closing.file.url)
        }
        if let name = draftNames[closing.id] {
            RecoveryStore.removeDraft(named: name)
            draftNames[closing.id] = nil
        }
        sessions.remove(at: index)
        if pendingRecovery == nil { persistSnapshot(cleanExit: false) }
        if activeID == id {
            // 选中相邻标签（优先右侧，已是最右则选左侧）
            activeID = sessions.isEmpty ? nil : sessions[min(index, sessions.count - 1)].id
        }
        guard sessions.isEmpty else { return }

        let defaults = UserDefaults.standard
        let raw = defaults.string(forKey: SettingsKey.actionOnLastTabClosed) ?? LastTabAction.prompt.rawValue
        switch LastTabAction(rawValue: raw) ?? .prompt {
        case .prompt:
            if !defaults.bool(forKey: SettingsKey.hasPromptedLastTabAction) {
                alert = .lastTab
            }
        case .blankPage:
            break // EditorWorkspace 会显示空白页
        case .closeWindow:
            DispatchQueue.main.async { Self.closeMainWindow() }
        }
    }

    // MARK: 批量关闭 / 文件变动

    /// 批量关闭：没有未保存修改的直接关闭；有修改的只对第一个弹出保存确认，其余保留
    private func closeBatch(_ targets: [EditorSession]) {
        let clean = targets.filter { !$0.needsSavePrompt }
        let dirty = targets.filter { $0.needsSavePrompt }
        for session in clean { performClose(id: session.id) }
        if dirty.count > 1 {
            alert = .unsavedBatch(dirty)
        } else if let first = dirty.first {
            close(id: first.id)
        }
    }

    /// 批量关闭弹窗：全部保存 / 全部不保存（取消只收起弹窗）
    func resolveBatchClose(save: Bool) {
        guard case .unsavedBatch(let list) = alert else { return }
        alert = nil
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            for session in list {
                if save {
                    session.save()
                    if session.needsSavePrompt { continue }   // 另存为面板被取消：保留该标签
                }
                self.performClose(id: session.id)
            }
        }
    }

    // MARK: 外部修改冲突（方案 7.1）

    /// 外部修改冲突：弹统一对话框（不再使用 TabLifecycleAlert.externalConflict）
    private func presentExternalConflict(_ session: EditorSession) {
        let spec = session.makeExternalConflictDialog(
            saveAs: { [weak self] in self?.applyConflictResolution(session, keepMine: true, saveAs: true) },
            reload: { [weak self] in self?.applyConflictResolution(session, keepMine: false, saveAs: false) },
            keepMine: { [weak self] in self?.applyConflictResolution(session, keepMine: true, saveAs: false) })
        dialogs.present(spec)
    }

    /// 旧的系统 alert 入口（TabLifecycleAlert.externalConflict 已不再被赋值，仅为兼容保留）
    func resolveExternalConflict(keepMine: Bool, saveAs: Bool = false) {
        guard case .externalConflict(let session) = alert else { return }
        alert = nil
        applyConflictResolution(session, keepMine: keepMine, saveAs: saveAs)
    }

    func applyConflictResolution(_ session: EditorSession, keepMine: Bool, saveAs: Bool) {
        if saveAs {
            DispatchQueue.main.async {
                if let url = EditorSession.runSavePanel(suggested: session.title) { session.save(to: url) }
            }
        } else if keepMine {
            session.keepLocalAfterConflict()
        } else {
            session.reloadFromDisk(silent: false)
        }
    }

    // MARK: 文件操作入口（方案 7.2）

    /// 全部保存：未命名文档会依次弹出保存面板
    func saveAll() {
        for session in sessions where session.needsSavePrompt { session.save() }
    }

    func saveActiveAs() {
        guard let session = active else { return }
        saveAs(session)
    }

    func saveAs(_ session: EditorSession) {
        if let url = session.runInteractiveSavePanel() {
            session.save(to: url)
        }
    }

    func reloadActiveFromDisk() {
        guard let session = active, !session.isUntitled else { return }
        if session.isDirty {
            let alert = NSAlert()
            alert.messageText = "从磁盘重新加载「\(session.title)」？"
            alert.informativeText = "当前文档存在未保存的修改，重新加载将丢弃这些修改。"
            alert.addButton(withTitle: "重新加载")
            alert.addButton(withTitle: "取消")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        session.reloadFromDisk(silent: false)
    }

    /// 打开文件面板（可多选）
    func openPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { open(url: url) }
    }

    /// ⌘⇧T：恢复最近关闭的标签（含光标行）
    func reopenLastClosed() {
        while let last = closedStack.popLast() {
            guard FileManager.default.fileExists(atPath: last.url.path) else { continue }
            open(url: last.url)
            active?.jump(to: last.line)
            return
        }
    }

    /// ⌃Tab / ⌃⇧Tab / ⌘⇧[ / ⌘⇧]：循环切换标签
    func selectAdjacent(forward: Bool) {
        guard sessions.count > 1, let current = sessions.firstIndex(where: { $0.id == activeID }) else { return }
        let next = (current + (forward ? 1 : sessions.count - 1)) % sessions.count
        activeID = sessions[next].id
    }

    /// ⌘1…9：切到第 n 个标签（⌘9 为最后一个，与浏览器一致）
    func select(number: Int) {
        guard !sessions.isEmpty else { return }
        let index = number >= 9 ? sessions.count - 1 : number - 1
        guard sessions.indices.contains(index) else { return }
        activeID = sessions[index].id
    }

    /// 拖动排序
    func moveTab(id: String, before targetID: String) {
        guard id != targetID,
              let from = sessions.firstIndex(where: { $0.id == id }),
              let to = sessions.firstIndex(where: { $0.id == targetID }) else { return }
        let item = sessions.remove(at: from)
        sessions.insert(item, at: to)
    }

    func closeOthers(keeping id: String) {
        closeBatch(sessions.filter { $0.id != id })
    }

    func closeToRight(of id: String) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        closeBatch(Array(sessions[(index + 1)...]))
    }

    func closeAll() {
        closeBatch(sessions)
    }

    /// 文件 / 文件夹在磁盘上被重命名或移动：更新相关标签与文档记录
    func fileMoved(from old: URL, to new: URL) {
        let oldPath = old.path
        for session in sessions {
            let path = session.file.url.path
            if path == oldPath {
                session.relocate(to: new)
            } else if path.hasPrefix(oldPath + "/") {
                session.relocate(to: URL(fileURLWithPath: new.path + String(path.dropFirst(oldPath.count))))
            }
        }
        store.relocateDocuments(from: old, to: new)
    }

    /// 文件 / 文件夹被移到废纸篓：直接移除相关标签（不再询问保存）
    func discard(under url: URL) {
        let prefix = url.path + "/"
        let ids = sessions
            .filter { $0.file.url.path == url.path || $0.file.url.path.hasPrefix(prefix) }
            .map { $0.id }
        for id in ids { performClose(id: id) }
    }

    // MARK: 会话恢复（方案 7.3）

    private func draftExists(_ tab: TabSnapshot) -> Bool {
        guard let name = tab.draftName else { return false }
        return FileManager.default.fileExists(atPath: RecoveryStore.draftURL(named: name).path)
    }

    /// 以草稿内容打开，再把会话指回原文件并标记为已修改
    private func restoreDraftTab(_ tab: TabSnapshot, name: String) {
        let original = URL(fileURLWithPath: tab.path)
        let isFlow = original.pathExtension.lowercased() == "tfflow"
        let session = EditorSession(url: RecoveryStore.draftURL(named: name), store: store, forceDiagram: isFlow)
        attach(session, untitled: tab.isUntitled)
        let recorded = tab.diskMtime.map { DiskSnapshot(exists: true, size: tab.diskSize ?? 0, mtime: $0) }
        session.adoptRecoveredDraft(originalURL: original, recorded: recorded, untitled: tab.isUntitled)
        store.relocateDocuments(from: RecoveryStore.draftURL(named: name), to: original)
        session.languageOverride = tab.languageOverride
        draftNames[session.id] = name
        restorePosition(session, tab)
    }

    /// 不带草稿内容地按原文件打开
    private func restorePlainTab(_ tab: TabSnapshot) {
        let original = URL(fileURLWithPath: tab.path)
        guard FileManager.default.fileExists(atPath: original.path) else { return }
        open(url: original, untitled: tab.isUntitled, allowPrompt: false)
        if let session = sessions.last, session.file.url.path == original.path {
            session.languageOverride = tab.languageOverride
            restorePosition(session, tab)
        }
    }

    /// 读取上次的快照并恢复标签。返回 true 表示已恢复（不再创建初始文档）。
    /// 异常退出且存在草稿时：无草稿的标签立即恢复，草稿部分等用户在对话框中选择（下一拍弹出）。
    private func restoreSessionIfNeeded() -> Bool {
        guard let snapshot = RecoveryStore.read(),
              RecoveryStore.shouldRestore(snapshot: snapshot, keepUnsaved: store.keepUnsavedOnQuit) else {
            RecoveryStore.pruneDrafts(keeping: [])
            return false
        }
        recoveredFromCrash = !snapshot.cleanExit
        let prompt = !snapshot.cleanExit && snapshot.tabs.contains { draftExists($0) }
        if prompt {
            pendingRecovery = snapshot
            for tab in snapshot.tabs where !draftExists(tab) { restorePlainTab(tab) }
            // 不得在 init 中同步弹窗：等下一个 runloop
            DispatchQueue.main.async { [weak self] in self?.presentRecoveryPrompt() }
            return true
        }
        var keptDrafts = Set<String>()
        for tab in snapshot.tabs {
            if let name = tab.draftName, draftExists(tab) {
                restoreDraftTab(tab, name: name)
                keptDrafts.insert(name)
            } else {
                restorePlainTab(tab)
            }
        }
        RecoveryStore.pruneDrafts(keeping: keptDrafts)
        guard !sessions.isEmpty else { return false }
        selectActiveAfterRestore(snapshot)
        return true
    }

    private func selectActiveAfterRestore(_ snapshot: SessionSnapshot) {
        if snapshot.tabs.indices.contains(snapshot.activeIndex),
           let active = sessions.first(where: { $0.file.url.path == snapshot.tabs[snapshot.activeIndex].path })
            ?? sessions.last {
            activeID = active.id
        }
        if recoveredFromCrash { active?.status = "已从上次异常退出中恢复" }
    }

    /// 按快照中的顺序重排（延后恢复的草稿标签是追加在后面的）
    private func sortSessionsToSnapshotOrder(_ snapshot: SessionSnapshot) {
        let order = snapshot.tabs.map { $0.path }
        let indexed = sessions.enumerated().map { pair -> (Int, Int, EditorSession) in
            (order.firstIndex(of: pair.element.file.url.path) ?? Int.max, pair.offset, pair.element)
        }
        sessions = indexed.sorted { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }.map { $0.2 }
    }

    private func presentRecoveryPrompt() {
        guard let snapshot = pendingRecovery else { return }
        let fm = FileManager.default
        var rows: [DialogRow] = []
        for tab in snapshot.tabs where draftExists(tab) {
            let original = URL(fileURLWithPath: tab.path)
            var changed = false
            if let mtime = tab.diskMtime {
                let now = DiskSnapshot.current(of: original)
                changed = !now.exists || now.mtime != mtime || now.size != (tab.diskSize ?? now.size)
            }
            if changed {
                rows.append(DialogRow(left: original.lastPathComponent, right: "磁盘文件已变化", rightIsWarning: true))
            } else {
                var right = "草稿"
                if let name = tab.draftName,
                   let date = (try? fm.attributesOfItem(atPath: RecoveryStore.draftURL(named: name).path))?[.modificationDate] as? Date {
                    right += " · " + DialogFormat.clock(date.timeIntervalSince1970)
                }
                rows.append(DialogRow(left: original.lastPathComponent, right: right))
            }
        }
        dialogs.present(DialogSpec.recovery(
            rows: rows,
            discard: { [weak self] in self?.finishRecovery(snapshot, restoreDrafts: false) },
            restore: { [weak self] in self?.finishRecovery(snapshot, restoreDrafts: true) }))
    }

    private func finishRecovery(_ snapshot: SessionSnapshot, restoreDrafts: Bool) {
        pendingRecovery = nil
        var keptDrafts = Set<String>()
        for tab in snapshot.tabs where draftExists(tab) {
            guard let name = tab.draftName else { continue }
            if restoreDrafts {
                restoreDraftTab(tab, name: name)
                keptDrafts.insert(name)
            } else {
                restorePlainTab(tab)
            }
        }
        RecoveryStore.pruneDrafts(keeping: keptDrafts)
        if sessions.isEmpty { openInitialDocument() }
        sortSessionsToSnapshotOrder(snapshot)
        selectActiveAfterRestore(snapshot)
        persistSnapshot(cleanExit: false)
    }

    private func restorePosition(_ session: EditorSession, _ tab: TabSnapshot) {
        let line = min(max(0, tab.line), max(0, session.file.lineCount - 1))
        session.setCaret(CursorPosition(line: line, column: max(0, tab.column)))
        session.scrollLine = min(max(0, tab.scrollLine), max(0, session.file.lineCount - 1))
        session.scrollToken += 1
    }

    /// 防抖写草稿 + 快照；应用失去焦点时立即写
    private func observeForRecovery() {
        objectWillChange
            .debounce(for: .seconds(2), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.flushRecovery() }
            .store(in: &recoveryCancellables)
        NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)
            .sink { [weak self] _ in self?.flushRecovery() }
            .store(in: &recoveryCancellables)
    }

    /// 单个草稿允许的最大文件大小：草稿在主线程同步写出，过大会卡界面
    static let draftSizeLimit = 64 * 1024 * 1024

    /// 把有未保存修改的标签写成草稿，并写出会话快照（崩溃恢复沿用同一机制）
    func flushRecovery() {
        if pendingRecovery != nil { return }   // 草稿尚待用户选择，不能覆盖快照
        RecoveryStore.ensure()
        for session in sessions {
            let id = session.id
            if session.isDirty {
                guard session.file.byteCount <= Self.draftSizeLimit,
                      !session.file.isReadOnlyIncomplete else { continue }
                let undoCount = session.diagram?.undoStack.count ?? session.undoStack.count
                let mark = session.contentRevision &* 31 &+ undoCount
                if draftMarks[id] == mark, draftNames[id] != nil { continue }
                let name = draftNames[id] ?? RecoveryStore.draftName(forDocument: session.documentID)
                do {
                    if let diag = session.diagram {
                        let data = try diag.serializeJSON()
                        try data.write(to: RecoveryStore.draftURL(named: name), options: .atomic)
                    } else {
                        try session.file.writeDraft(to: RecoveryStore.draftURL(named: name))
                    }
                    draftNames[id] = name
                    draftMarks[id] = mark
                } catch {
                    // 写草稿失败不打断编辑；下次防抖再试
                }
            } else if let name = draftNames[id] {
                RecoveryStore.removeDraft(named: name)
                draftNames[id] = nil
                draftMarks[id] = nil
            }
        }
        persistSnapshot(cleanExit: false)
    }

    func persistSnapshot(cleanExit: Bool) {
        let tabsSnapshot = sessions.map { session -> TabSnapshot in
            let caret = session.cursors.first ?? CursorPosition(line: 0, column: 0)
            let disk = session.diskSnapshot
            return TabSnapshot(path: session.file.url.path,
                               isUntitled: session.isUntitled,
                               line: caret.line, column: caret.column,
                               scrollLine: session.scrollLine,
                               draftName: session.isDirty ? draftNames[session.id] : nil,
                               diskMtime: disk.exists ? disk.mtime : nil,
                               diskSize: disk.exists ? disk.size : nil,
                               languageOverride: session.languageOverride)
        }
        let activeIndex = sessions.firstIndex(where: { $0.id == activeID }) ?? 0
        RecoveryStore.write(SessionSnapshot(tabs: tabsSnapshot, activeIndex: activeIndex,
                                            cleanExit: cleanExit, savedAt: Date().timeIntervalSince1970))
    }

    /// 退出前调用。保留未保存内容时先把草稿刷新到磁盘；否则清掉草稿。
    func prepareForTermination(keepUnsaved: Bool) {
        if pendingRecovery != nil { return }   // 用户未处理草稿就退出：保留原快照与草稿，下次再询问
        if keepUnsaved {
            flushRecovery()
        } else {
            RecoveryStore.pruneDrafts(keeping: [])
            draftNames.removeAll()
        }
        persistSnapshot(cleanExit: true)
    }

    /// 只关闭主窗口；App 继续后台驻留以保持剪贴板监听
    private static func closeMainWindow() {
        MainWindowManager.shared.closeMainWindow()
    }
}

extension DateFormatter {
    static let tfFile: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HHmmss"
        return f
    }()
}

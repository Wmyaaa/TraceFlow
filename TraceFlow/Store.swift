import Foundation
import SwiftUI
import Combine

/// 应用全局状态：条目、文档、血缘、筛选、容量配额、离线状态
final class Store: ObservableObject {
    
    @Published var clips: [ClipItem] = []
    @Published var totalClipCount: Int = 0
    @Published var isLoadingMoreClips: Bool = false
    static let clipPageSize: Int = 120
    @Published var documents: [DocumentInfo] = []
    @Published var edges: [LineageEdge] = []
    @Published var tags: [TagInfo] = []
    @Published var sourceApps: [SourceAppInfo] = []
    @Published var offlineIDs: Set<String> = []
    @Published var selectedClipID: String?
    @Published var selectedDocumentID: String?
    @Published var searchText: String = ""
    @Published var activeTagFilter: String?
    @Published var kindFilter: ClipKind?
    @Published var onlyFavorites: Bool = false
    @Published var isImportingHistory: Bool = false
    @Published var historyImportProgress: Double = 0
    @Published var historyImportStatus: String = ""
    @Published var lastImportSummary: HistoryImportSummary?
    @Published var lastImportError: String?
    @Published var isExportingBackup: Bool = false
    @Published var backupExportProgress: Double = 0
    @Published var backupExportStatus: String = ""
    @Published var lastBackupSummary: ClipboardBackupSummary?
    @Published var lastBackupError: String?
    
    @Published var capacityMode: CapacityMode {
        didSet { UserDefaults.standard.set(capacityMode.rawValue, forKey: SettingsKey.capacityMode); applyCapacity() }
    }
    @Published var capacityLimit: Int {
        didSet { UserDefaults.standard.set(capacityLimit, forKey: SettingsKey.capacityLimit); applyCapacity() }
    }
    
    @Published var showMinimap: Bool {
        didSet { UserDefaults.standard.set(showMinimap, forKey: SettingsKey.showMinimap) }
    }
    @Published var showInvisibles: Bool {
        didSet { UserDefaults.standard.set(showInvisibles, forKey: SettingsKey.showInvisibles) }
    }
    @Published var markdownPreview: Bool {
        didSet { UserDefaults.standard.set(markdownPreview, forKey: SettingsKey.markdownPreview) }
    }
    /// Markdown 预览随编辑操作行平行同步滚动（默认开启）
    @Published var markdownPreviewSync: Bool {
        didSet { UserDefaults.standard.set(markdownPreviewSync, forKey: SettingsKey.markdownPreviewSync) }
    }
    /// Home / End 是否移动光标到行首 / 行尾（默认沿用 macOS：滚动到文首 / 文末）
    @Published var homeEndMovesCursor: Bool {
        didSet { UserDefaults.standard.set(homeEndMovesCursor, forKey: SettingsKey.homeEndMovesCursor) }
    }
    /// 自动换行（默认开启）；关闭后横向滚动
    @Published var wordWrap: Bool {
        didSet { UserDefaults.standard.set(wordWrap, forKey: SettingsKey.wordWrap) }
    }
    @Published var showLineNumbers: Bool {
        didSet { UserDefaults.standard.set(showLineNumbers, forKey: SettingsKey.showLineNumbers) }
    }
    /// 退出时保留未保存内容，下次启动恢复（不弹保存确认）
    @Published var keepUnsavedOnQuit: Bool {
        didSet { UserDefaults.standard.set(keepUnsavedOnQuit, forKey: SettingsKey.keepUnsavedOnQuit) }
    }
    /// 保存时去除行尾空白（作为一次可撤销的编辑）
    @Published var trimTrailingOnSave: Bool {
        didSet { UserDefaults.standard.set(trimTrailingOnSave, forKey: SettingsKey.trimTrailingOnSave) }
    }
    /// 是否启用编辑器语法高亮配色
    @Published var enableSyntaxHighlight: Bool {
        didSet { UserDefaults.standard.set(enableSyntaxHighlight, forKey: SettingsKey.enableSyntaxHighlight) }
    }
    /// 编辑器语法配色方案（Atom One / VS Code / IntelliJ IDEA）
    @Published var editorColorScheme: EditorColorScheme {
        didSet { UserDefaults.standard.set(editorColorScheme.rawValue, forKey: SettingsKey.editorColorScheme) }
    }
    @Published var ensureTrailingNewline: Bool {
        didSet { UserDefaults.standard.set(ensureTrailingNewline, forKey: SettingsKey.ensureTrailingNewline) }
    }
    @Published var fontSize: CGFloat {
        didSet { UserDefaults.standard.set(Double(fontSize), forKey: SettingsKey.fontSize) }
    }
    @Published var wheelStep: Int {
        didSet { UserDefaults.standard.set(wheelStep, forKey: SettingsKey.wheelStep) }
    }
    @Published var cardWidth: Int {
        didSet {
            let clamped = ClipboardCardLayout.clamp(cardWidth)
            if clamped != cardWidth {
                cardWidth = clamped
                return
            }
            UserDefaults.standard.set(cardWidth, forKey: SettingsKey.cardWidth)
        }
    }
    @Published var storageDuration: StorageDuration {
        didSet {
            UserDefaults.standard.set(storageDuration.rawValue, forKey: SettingsKey.storageDuration)
            applyStorageDuration()
        }
    }
    @Published var wakeHotkey: HotKey {
        didSet {
            UserDefaults.standard.set(HotKey.encode(wakeHotkey), forKey: SettingsKey.wakeHotkey)
            HotkeyManager.shared.start()
        }
    }
    @Published var quickPasteHotkey: HotKey {
        didSet {
            UserDefaults.standard.set(HotKey.encode(quickPasteHotkey), forKey: SettingsKey.quickPasteHotkey)
            HotkeyManager.shared.start()
        }
    }
    private var isSyncingLaunchAtLogin = false
    @Published var launchAtLoginStatus: LaunchAtLoginStatus = .disabled
    @Published var launchAtLoginError: String? = nil
    @Published var launchAtLogin: Bool {
        didSet {
            guard !isSyncingLaunchAtLogin else { return }
            let result = LaunchAtLogin.setEnabled(launchAtLogin)
            launchAtLoginStatus = result.status
            launchAtLoginError = result.errorMessage
            let actualEnabled = (result.status == .enabled || result.status == .requiresApproval)
            UserDefaults.standard.set(actualEnabled, forKey: SettingsKey.launchAtLogin)
            if actualEnabled != launchAtLogin {
                isSyncingLaunchAtLogin = true
                launchAtLogin = actualEnabled
                isSyncingLaunchAtLogin = false
            }
        }
    }
    @Published var launchAtLoginSilently: Bool {
        didSet {
            UserDefaults.standard.set(launchAtLoginSilently, forKey: SettingsKey.launchAtLoginSilently)
        }
    }
    @Published var enableDiagnosticsLog: Bool {
        didSet {
            UserDefaults.standard.set(enableDiagnosticsLog, forKey: SettingsKey.enableDiagnosticsLog)
            tfLog("诊断日志开关变更: \(enableDiagnosticsLog)", category: "SYS")
        }
    }
    @Published var showMenuBarIcon: Bool {
        didSet {
            UserDefaults.standard.set(showMenuBarIcon, forKey: SettingsKey.showMenuBarIcon)
            StatusBarController.shared.apply(showMenuBarIcon)
        }
    }
    @Published var appThemeMode: AppThemeMode {
        didSet {
            UserDefaults.standard.set(appThemeMode.rawValue, forKey: SettingsKey.appThemeMode)
            // 设置 > 通用中修改主题时，覆盖剪贴板面板配色并恢复跟随全局
            UserDefaults.standard.set(appThemeMode.panelAppearanceRaw, forKey: SettingsKey.panelAppearance)
            UserDefaults.standard.set(true, forKey: SettingsKey.panelFollowGlobalTheme)
            DispatchQueue.main.async { [weak self] in
                self?.applyEffectiveAppAppearance()
            }
        }
    }
    @Published var diagramShowGrid: Bool { didSet { UserDefaults.standard.set(diagramShowGrid, forKey: SettingsKey.diagramShowGrid) } }
    @Published var diagramSnapToGrid: Bool { didSet { UserDefaults.standard.set(diagramSnapToGrid, forKey: SettingsKey.diagramSnapToGrid) } }
    @Published var diagramGridSize: Int { didSet { UserDefaults.standard.set(diagramGridSize, forKey: SettingsKey.diagramGridSize) } }
    @Published var diagramShowGuides: Bool { didSet { UserDefaults.standard.set(diagramShowGuides, forKey: SettingsKey.diagramShowGuides) } }
    @Published var diagramDefaultRouting: FlowEdgeRouting { didSet { UserDefaults.standard.set(diagramDefaultRouting.rawValue, forKey: SettingsKey.diagramDefaultRouting) } }
    @Published var diagramAutoLabelDecision: Bool { didSet { UserDefaults.standard.set(diagramAutoLabelDecision, forKey: SettingsKey.diagramAutoLabelDecision) } }
    @Published var diagramOptionADropMenu: Bool { didSet { UserDefaults.standard.set(diagramOptionADropMenu, forKey: SettingsKey.diagramOptionADropMenu) } }
    @Published var diagramExportScale: Int { didSet { UserDefaults.standard.set(diagramExportScale, forKey: SettingsKey.diagramExportScale) } }
    @Published var diagramExportBackground: Bool { didSet { UserDefaults.standard.set(diagramExportBackground, forKey: SettingsKey.diagramExportBackground) } }
    @Published var diagramKeyBindings: DiagramKeyBindings { didSet { UserDefaults.standard.set(diagramKeyBindings.encodeString(), forKey: SettingsKey.diagramKeyBindings) } }
    
    let db = Database.shared
    private var cancellables = Set<AnyCancellable>()
    private var systemAppearanceObserver: NSKeyValueObservation?
    
    init() {
        let defaults = UserDefaults.standard
        capacityMode = CapacityMode(rawValue: defaults.string(forKey: SettingsKey.capacityMode) ?? "") ?? .unlimited
        capacityLimit = defaults.integer(forKey: SettingsKey.capacityLimit) == 0
        ? 500 : defaults.integer(forKey: SettingsKey.capacityLimit)
        showMinimap = defaults.object(forKey: SettingsKey.showMinimap) as? Bool ?? true
        showInvisibles = defaults.object(forKey: SettingsKey.showInvisibles) as? Bool ?? false
        markdownPreview = defaults.object(forKey: SettingsKey.markdownPreview) as? Bool ?? false
        markdownPreviewSync = defaults.object(forKey: SettingsKey.markdownPreviewSync) as? Bool ?? true
        ensureTrailingNewline = defaults.object(forKey: SettingsKey.ensureTrailingNewline) as? Bool ?? false
        wordWrap = defaults.object(forKey: SettingsKey.wordWrap) as? Bool ?? true
        showLineNumbers = defaults.object(forKey: SettingsKey.showLineNumbers) as? Bool ?? true
        keepUnsavedOnQuit = defaults.object(forKey: SettingsKey.keepUnsavedOnQuit) as? Bool ?? false
        homeEndMovesCursor = defaults.object(forKey: SettingsKey.homeEndMovesCursor) as? Bool ?? false
        trimTrailingOnSave = defaults.object(forKey: SettingsKey.trimTrailingOnSave) as? Bool ?? false
        enableSyntaxHighlight = defaults.object(forKey: SettingsKey.enableSyntaxHighlight) as? Bool ?? true
        editorColorScheme = EditorColorScheme(rawValue: defaults.string(forKey: SettingsKey.editorColorScheme) ?? "") ?? .atomOne
        fontSize = CGFloat(defaults.object(forKey: SettingsKey.fontSize) as? Double ?? 13.5)
        let wheelStepValue = defaults.integer(forKey: SettingsKey.wheelStep)
        wheelStep = wheelStepValue == 0 ? 1 : wheelStepValue
        let savedCardWidth = defaults.integer(forKey: SettingsKey.cardWidth)
        cardWidth = savedCardWidth == 0 ? ClipboardCardLayout.defaultWidth : ClipboardCardLayout.clamp(savedCardWidth)
        storageDuration = StorageDuration(rawValue: defaults.string(forKey: SettingsKey.storageDuration) ?? "") ?? .days30
        wakeHotkey = HotKey.decode(defaults.string(forKey: SettingsKey.wakeHotkey)) ?? .defaultWake
        quickPasteHotkey = HotKey.decode(defaults.string(forKey: SettingsKey.quickPasteHotkey)) ?? .defaultQuickPaste
        let realLoginStatus = LaunchAtLogin.currentStatus
        launchAtLoginStatus = realLoginStatus
        launchAtLogin = (realLoginStatus == .enabled || realLoginStatus == .requiresApproval)
        launchAtLoginSilently = defaults.object(forKey: SettingsKey.launchAtLoginSilently) as? Bool ?? true
        enableDiagnosticsLog = defaults.object(forKey: SettingsKey.enableDiagnosticsLog) as? Bool ?? true
        showMenuBarIcon = defaults.object(forKey: SettingsKey.showMenuBarIcon) as? Bool ?? true
        let initialTheme = AppThemeMode(rawValue: defaults.string(forKey: SettingsKey.appThemeMode) ?? "") ?? .dark
        appThemeMode = initialTheme
        diagramShowGrid = defaults.object(forKey: SettingsKey.diagramShowGrid) as? Bool ?? true
        diagramSnapToGrid = defaults.object(forKey: SettingsKey.diagramSnapToGrid) as? Bool ?? true
        let savedGrid = defaults.integer(forKey: SettingsKey.diagramGridSize)
        diagramGridSize = savedGrid == 0 ? 20 : min(max(savedGrid, 10), 40)
        diagramShowGuides = defaults.object(forKey: SettingsKey.diagramShowGuides) as? Bool ?? true
        diagramDefaultRouting = FlowEdgeRouting(rawValue: defaults.string(forKey: SettingsKey.diagramDefaultRouting) ?? "") ?? .ortho
        diagramAutoLabelDecision = defaults.object(forKey: SettingsKey.diagramAutoLabelDecision) as? Bool ?? true
        diagramOptionADropMenu = defaults.object(forKey: SettingsKey.diagramOptionADropMenu) as? Bool ?? true
        let savedScale = defaults.integer(forKey: SettingsKey.diagramExportScale)
        diagramExportScale = [1, 2, 3].contains(savedScale) ? savedScale : 2
        diagramExportBackground = defaults.object(forKey: SettingsKey.diagramExportBackground) as? Bool ?? true
        diagramKeyBindings = DiagramKeyBindings.decode(from: defaults.string(forKey: SettingsKey.diagramKeyBindings))
        reload()
        refreshOfflineStatus()
        applyStorageDuration()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.setupSystemAppearanceObserver()
            self.applyEffectiveAppAppearance()
            self.logDiagnosticsSnapshot()
        }
    }
    
    // MARK: - 载入
    
    func reload() {
        let limit = max(Self.clipPageSize, clips.count)
        let loaded = db.fetchClips(limit: limit, offset: 0)
        let total = db.clipCount()
        let docs = db.fetchDocuments()
        let allEdges = db.fetchEdges()
        let allTags = db.allTags()
        let allApps = db.allSourceApps()
        DispatchQueue.main.async {
            self.clips = loaded
            self.totalClipCount = total
            self.documents = docs
            self.edges = allEdges
            self.tags = allTags
            self.sourceApps = allApps
            if self.selectedClipID == nil { self.selectedClipID = loaded.first?.id }
            tfLog("Store.reload completed: loaded=\(loaded.count), totalInDB=\(total)", category: "STORE")
        }
    }

    func reloadOnMain() {
        let limit = max(Self.clipPageSize, clips.count)
        clips = db.fetchClips(limit: limit, offset: 0)
        totalClipCount = db.clipCount()
        documents = db.fetchDocuments()
        edges = db.fetchEdges()
        tags = db.allTags()
        sourceApps = db.allSourceApps()
        tfLog("Store.reloadOnMain: loaded=\(clips.count), totalInDB=\(totalClipCount)", category: "STORE")
    }

    /// 真正的 SQLite 分页加载：滚动接近已加载末尾时按页追加，支持 19,000+ 条完整流畅浏览
    func loadMoreClips(batchSize: Int = Store.clipPageSize) {
        guard !isLoadingMoreClips else { return }
        if totalClipCount == 0 {
            totalClipCount = db.clipCount()
        }
        guard clips.count < totalClipCount else { return }
        isLoadingMoreClips = true
        let offset = clips.count
        let t0 = CFAbsoluteTimeGetCurrent()
        tfLog("loadMoreClips START: offset=\(offset), batch=\(batchSize), totalInDB=\(totalClipCount)", category: "CLIP-PAGE")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let more = self.db.fetchClips(limit: batchSize, offset: offset)
            let total = self.db.clipCount()
            let ms = String(format: "%.1f", (CFAbsoluteTimeGetCurrent() - t0) * 1000)
            DispatchQueue.main.async {
                self.totalClipCount = total
                let beforeCount = self.clips.count
                if !more.isEmpty {
                    let existing = Set(self.clips.map(\.id))
                    let fresh = more.filter { !existing.contains($0.id) }
                    if !fresh.isEmpty {
                        self.clips.append(contentsOf: fresh)
                    }
                }
                self.isLoadingMoreClips = false
                tfLog("loadMoreClips END: +\(self.clips.count - beforeCount) rows (loaded=\(self.clips.count)/\(total)) in \(ms)ms", category: "CLIP-PAGE")
            }
        }
    }

    /// 与 macOS 系统登录项状态同步（当用户在系统设置中手动开关登录项后实时刷新）
    func syncLaunchAtLoginStatus() {
        let status = LaunchAtLogin.currentStatus
        launchAtLoginStatus = status
        let actualEnabled = (status == .enabled || status == .requiresApproval)
        if launchAtLogin != actualEnabled {
            isSyncingLaunchAtLogin = true
            launchAtLogin = actualEnabled
            isSyncingLaunchAtLogin = false
            UserDefaults.standard.set(actualEnabled, forKey: SettingsKey.launchAtLogin)
        }
        if actualEnabled { launchAtLoginError = nil }
    }

    func logDiagnosticsSnapshot() {
        let dbTotal = db.clipCount()
        DiagnosticsLogger.shared.logSystemSnapshot(
            clipCount: dbTotal,
            loadedCount: clips.count,
            tagCount: tags.count,
            docCount: documents.count,
            edgeCount: edges.count,
            themeMode: appThemeMode.rawValue,
            wheelStep: wheelStep,
            cardWidth: cardWidth,
            capacityMode: "\(capacityMode.rawValue)(\(capacityLimit))",
            storageDuration: storageDuration.rawValue
        )
    }
    
    // MARK: - 剪贴板摄入
    
    func ingest(_ item: ClipItem, bookmark: Data?, tags: [String]) {
        db.insertClip(item, bookmark: bookmark, tags: tags)
        applyCapacity()
        applyStorageDuration()
        refreshOfflineStatus()
        reloadOnMain()
    }
    
    /// 从外部剪贴板数据库（如 Paste 2.db 或 TraceFlow 备份库）异步导入历史记录。
    /// 导入阶段不触发容量/保留时长淘汰，避免刚导入的旧历史立刻被自动清理。
    func importHistory(from url: URL, options: HistoryImportOptions) {
        guard !isImportingHistory else { return }
        isImportingHistory = true
        historyImportProgress = 0
        historyImportStatus = "正在读取 \(url.lastPathComponent)…"
        lastImportSummary = nil
        lastImportError = nil
        
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            do {
                let existingIDs = options.skipExisting ? self.db.existingClipIDs() : Set<String>()
                let parsed = try HistoryImporter.parseDatabase(
                    at: url,
                    options: options,
                    existingIDs: existingIDs,
                    onProgress: { done, total in
                        let progress = total > 0 ? Double(done) / Double(total) : 0
                        DispatchQueue.main.async {
                            self.historyImportProgress = progress * 0.9
                            self.historyImportStatus = "正在解析记录 \(done) / \(total)…"
                        }
                    }
                )
                DispatchQueue.main.async {
                    self.historyImportProgress = 0.92
                    self.historyImportStatus = "正在写入本地剪贴板数据库…"
                }
                let result = self.db.importClips(parsed.records, skipExisting: options.skipExisting)
                var finalSummary = parsed.summary
                finalSummary.importedCount = result.imported
                finalSummary.skippedDuplicateCount += result.skipped
                
                DispatchQueue.main.async {
                    self.historyImportProgress = 1.0
                    self.historyImportStatus = ""
                    self.isImportingHistory = false
                    self.lastImportSummary = finalSummary
                    if result.imported > 0 {
                        self.onlyFavorites = false
                        self.kindFilter = nil
                        self.activeTagFilter = nil
                        self.searchText = ""
                    }
                    self.reloadOnMain()
                    self.refreshOfflineStatus()
                    tfLog("importHistory finished: \(finalSummary.descriptionText)", category: "IMPORT")
                    self.logDiagnosticsSnapshot()
                }
            } catch {
                DispatchQueue.main.async {
                    self.isImportingHistory = false
                    self.historyImportProgress = 0
                    self.historyImportStatus = ""
                    self.lastImportError = error.localizedDescription
                }
            }
        }
    }
    
    /// 后台导出剪贴板完整迁移备份（.zip 迁移包或单文件 .sqlite 快照）
    func exportClipboardBackup(to url: URL, options: ClipboardBackupOptions) {
        guard !isExportingBackup else { return }
        isExportingBackup = true
        backupExportProgress = 0
        backupExportStatus = "正在准备导出…"
        lastBackupSummary = nil
        lastBackupError = nil
        
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            do {
                let summary = try HistoryImporter.exportBackup(
                    database: self.db,
                    to: url,
                    options: options,
                    onProgress: { progress, status in
                        DispatchQueue.main.async {
                            self.backupExportProgress = progress
                            self.backupExportStatus = status
                        }
                    }
                )
                DispatchQueue.main.async {
                    self.backupExportProgress = 1.0
                    self.backupExportStatus = ""
                    self.isExportingBackup = false
                    self.lastBackupSummary = summary
                }
            } catch {
                DispatchQueue.main.async {
                    self.isExportingBackup = false
                    self.backupExportProgress = 0
                    self.backupExportStatus = ""
                    self.lastBackupError = error.localizedDescription
                }
            }
        }
    }
    
    
    func applyCapacity() {
        guard capacityMode == .limited else { return }
        let victims = db.enforceCapacity(capacityLimit)
        let fm = FileManager.default
        for v in victims {
            if let m = v.media { try? fm.removeItem(at: AppPaths.mediaURL(m)) }
            if let t = v.thumb { try? fm.removeItem(at: AppPaths.thumbnailURL(t)) }
        }
    }
    
    /// 保留时长清理：删除过期条目（收藏优先保留），并清理其附件
    func applyStorageDuration() {
        guard let seconds = storageDuration.seconds else { return }
        let cutoff = Date().timeIntervalSince1970 - seconds
        let victims = db.enforceAge(cutoff)
        guard !victims.isEmpty else { return }
        let fm = FileManager.default
        for v in victims {
            if let m = v.media { try? fm.removeItem(at: AppPaths.mediaURL(m)) }
            if let t = v.thumb { try? fm.removeItem(at: AppPaths.thumbnailURL(t)) }
        }
        reloadOnMain()
    }
    
    // MARK: - 条目操作
    
    func addTag(_ tag: String, to id: String, color: TagColor = .blue) {
        let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard !trimmed.isEmpty else { return }
        db.addTag(trimmed, color: color, for: id)
        reloadOnMain()
    }
    
    func removeTag(_ tag: String, from id: String) {
        db.removeTag(tag, for: id)
        reloadOnMain()
    }
    
    // MARK: - 标签管理（设置中使用）
    
    func createTag(_ name: String, color: TagColor) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard !trimmed.isEmpty else { return }
        db.createTag(trimmed, color: color)
        reloadOnMain()
    }
    
    func renameTag(from old: String, to new: String) {
        db.renameTag(from: old, to: new)
        reloadOnMain()
    }
    
    func setTagColor(_ name: String, color: TagColor) {
        db.setTagColor(name, color: color)
        reloadOnMain()
    }
    
    func deleteTag(_ name: String) {
        db.deleteTag(name)
        reloadOnMain()
    }
    
    func tagColor(for name: String) -> TagColor {
        tags.first(where: { $0.name == name })?.color ?? .blue
    }
    
    func toggleFavorite(_ id: String) {
        guard let item = clips.first(where: { $0.id == id }) else { return }
        db.setFavorite(!item.isFavorite, for: id)
        reloadOnMain()
    }
    
    func deleteClip(_ id: String) {
        guard let item = clips.first(where: { $0.id == id }) else { return }
        let fm = FileManager.default
        if let m = item.mediaFile { try? fm.removeItem(at: AppPaths.mediaURL(m)) }
        if let t = item.thumbnailFile { try? fm.removeItem(at: AppPaths.thumbnailURL(t)) }
        ClipMediaPreviewCache.shared.invalidate(clipID: id)
        db.deleteClip(id: id)
        reloadOnMain()
    }
    
    // MARK: - 筛选
    
    var filteredClips: [ClipItem] {
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return clips.filter { item in
            if onlyFavorites && !item.isFavorite { return false }
            if let kind = kindFilter, item.kind != kind { return false }
            if let tag = activeTagFilter, !item.allTags.contains(tag) { return false }
            if !keyword.isEmpty && !item.searchable.contains(keyword) { return false }
            return true
        }
    }
    
    var availableTags: [String] {
        var set = Set(tags.map(\.name))
        for clip in clips { set.formUnion(clip.autoTags) }
        return set.sorted()
    }
    
    var selectedClip: ClipItem? { clips.first { $0.id == selectedClipID } }
    
    // MARK: - 文件书签 / 离线状态
    
    func resolvedURL(for item: ClipItem) -> URL? {
        if let data = db.bookmark(for: item.id) {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: data,
                                  options: [.withoutUI],
                                  relativeTo: nil,
                                  bookmarkDataIsStale: &stale) {
                return url
            }
        }
        if let path = item.primaryPath { return URL(fileURLWithPath: path) }
        return nil
    }
    
    func resolvedDocumentURL(for doc: DocumentInfo) -> URL? {
        if let data = db.documentBookmark(for: doc.id) {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: data, options: [.withoutUI],
                                  relativeTo: nil, bookmarkDataIsStale: &stale) { return url }
        }
        return URL(fileURLWithPath: doc.path)
    }
    
    func refreshOfflineStatus() {
        var offline = Set<String>()
        for item in clips where item.kind == .file || item.kind == .image {
            guard let url = resolvedURL(for: item) else { offline.insert(item.id); continue }
            if !FileManager.default.fileExists(atPath: url.path) { offline.insert(item.id) }
        }
        DispatchQueue.main.async { self.offlineIDs = offline }
    }
    
    // MARK: - 文档与血缘
    
    func registerDocument(url: URL, lineCount: Int, byteCount: Int) -> DocumentInfo {
        let existing = documents.first { $0.path == url.path }
        let doc = DocumentInfo(
            id: existing?.id ?? tfNewID(),
            title: url.lastPathComponent,
            path: url.path,
            createdAt: existing?.createdAt ?? Date(),
            updatedAt: Date(),
            lineCount: lineCount,
            byteCount: byteCount)
        let bookmark = (try? url.bookmarkData(options: [.withSecurityScope],
                                              includingResourceValuesForKeys: nil,
                                              relativeTo: nil))
        ?? (try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil))
        db.upsertDocument(doc, bookmark: bookmark)
        documents = db.fetchDocuments()
        return doc
    }
    
    /// 文件 / 文件夹重命名或移动后，同步文档记录的路径与标题（保持同一个 id，血缘关系不丢）
    func relocateDocuments(from old: URL, to new: URL) {
        let oldPath = old.path
        for doc in documents {
            var updated = doc
            if doc.path == oldPath {
                updated.path = new.path
            } else if doc.path.hasPrefix(oldPath + "/") {
                updated.path = new.path + String(doc.path.dropFirst(oldPath.count))
            } else {
                continue
            }
            updated.title = (updated.path as NSString).lastPathComponent
            updated.updatedAt = Date()
            db.upsertDocument(updated, bookmark: nil)
        }
        documents = db.fetchDocuments()
    }
    
    func bind(clipID: String, to documentID: String, type: RelationType, line: Int = 0, label: String = "") {
        db.addEdge(clipID: clipID, documentID: documentID, type: type, anchorID: label)
        if type == .reference {
            db.addAnchor(clipID: clipID, documentID: documentID, line: line, label: label)
        }
        edges = db.fetchEdges()
    }
    
    func edgesForSelectedClip() -> [LineageEdge] {
        guard let id = selectedClipID else { return [] }
        return edges.filter { $0.sourceID == id }
    }
    
    func clipIDsIn(document id: String) -> [String] { db.clipIDs(inDocument: id) }
    
    // MARK: - 图谱数据
    
    struct GraphNode: Identifiable, Hashable {
        var id: String
        var title: String
        var column: Int          // 0 源端 / 1 标签 / 2 文档
        var kind: String
        var clipID: String?
    }
    
    struct GraphLink: Hashable {
        var from: String
        var to: String
    }
    
    /// 三层拓扑：源数据产生端 → 标签体系 → 最终引用文档
    func graph(sourceLimit: Int = 14) -> (nodes: [GraphNode], links: [GraphLink]) {
        var nodes: [GraphNode] = []
        var links: [GraphLink] = []
        var seen = Set<String>()
        
        func add(_ node: GraphNode) {
            if !seen.contains(node.id) { seen.insert(node.id); nodes.append(node) }
        }
        
        let referenced = Set(edges.map(\.sourceID))
        let usedClips = clips.filter { referenced.contains($0.id) }.prefix(sourceLimit)
        
        var tagNodes = Set<String>()
        var docNodes = Set<String>()
        
        for clip in usedClips {
            let sourceID = "src:\(clip.sourceBundleID.isEmpty ? clip.sourceName : clip.sourceBundleID)"
            let clipID = "clip:\(clip.id)"
            add(GraphNode(id: sourceID, title: clip.sourceName.isEmpty ? "未知来源" : clip.sourceName,
                          column: 0, kind: "source"))
            add(GraphNode(id: clipID, title: clip.displayTitle.tfTruncate(18),
                          column: 0, kind: "clip", clipID: clip.id))
            links.append(GraphLink(from: sourceID, to: clipID))
            
            let relatedTags = clip.userTags.isEmpty ? [clip.kind.label] : clip.userTags
            for tag in relatedTags.prefix(3) {
                let tid = "tag:\(tag)"
                tagNodes.insert(tag)
                add(GraphNode(id: tid, title: "#\(tag)", column: 1, kind: "tag"))
                links.append(GraphLink(from: clipID, to: tid))
            }
            
            for edge in edges where edge.sourceID == clip.id {
                let did = "doc:\(edge.documentID)"
                guard let doc = documents.first(where: { $0.id == edge.documentID }) else { continue }
                docNodes.insert(edge.documentID)
                add(GraphNode(id: did, title: doc.title, column: 2, kind: "document"))
                for tag in relatedTags.prefix(3) {
                    links.append(GraphLink(from: "tag:\(tag)", to: did))
                }
            }
        }
        _ = tagNodes; _ = docNodes
        return (nodes, links)
    }
    
    
    private func setupSystemAppearanceObserver() {
        guard systemAppearanceObserver == nil else { return }
        systemAppearanceObserver = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            guard let self, self.appThemeMode == .system else { return }
            DispatchQueue.main.async {
                self.refreshWindowsForSystemAppearance()
            }
        }
    }
    
    func applyEffectiveAppAppearance() {
        NSApp.appearance = appThemeMode.nsAppearance
        refreshWindowsForSystemAppearance()
    }
    
    private func refreshWindowsForSystemAppearance() {
        let targetApp: NSAppearance? = {
            switch appThemeMode {
            case .light: return NSAppearance(named: .aqua)
            case .dark: return NSAppearance(named: .darkAqua)
            case .system: return nil
            }
        }()
        for win in NSApp.windows {
            win.appearance = targetApp
            if let root = win.contentView {
                root.needsDisplay = true
                root.layoutSubtreeIfNeeded()
            }
        }
        objectWillChange.send()
    }
}

import Foundation
import SwiftUI
import AppKit
import Combine

// MARK: - 编辑会话模型

struct CursorPosition: Hashable, Comparable {
    var line: Int
    var column: Int

    static func < (a: CursorPosition, b: CursorPosition) -> Bool {
        a.line != b.line ? a.line < b.line : a.column < b.column
    }
}

/// 一个选区：锚点 + 头部（光标）。anchor == head 时是单纯的光标。
/// preferredColumn 是上下移动时沿用的目标列，左右移动或点击时重置。
struct Selection: Hashable {
    var anchor: CursorPosition
    var head: CursorPosition
    var preferredColumn: Int? = nil

    init(anchor: CursorPosition, head: CursorPosition, preferredColumn: Int? = nil) {
        self.anchor = anchor
        self.head = head
        self.preferredColumn = preferredColumn
    }

    init(caret: CursorPosition) {
        self.anchor = caret
        self.head = caret
    }

    var isEmpty: Bool { anchor == head }
    var start: CursorPosition { min(anchor, head) }
    var end: CursorPosition { max(anchor, head) }
}

struct CompletionRequest: Identifiable {
    let id = tfNewID()
    var line: Int
    var column: Int
}

enum MoveDirection { case up, down, left, right }

/// 增量排版变更记录：驱动 TextCanvasView 对大文件做 O(变更行数) 原地增量更新，避免全量重排
enum LayoutDeltaStep {
    case replaceLine(Int)
    case insertLine(Int)
    case deleteLine(Int)
}

struct LayoutDeltaBatch {
    let targetContentRevision: Int
    let steps: [LayoutDeltaStep]
}

/// Markdown 预览平行对齐锚点（将编辑器中的操作行或可视顶行同步到右侧预览的对应视口高度）
struct PreviewSyncAnchor: Equatable {
    let docLine: Int
    let viewportY: CGFloat
}

// MARK: - 编辑操作（撤销 / 重做 / 格式变更）

struct EditAction {
    enum Kind: Equatable {
        case typing
        case backspace
        case newline
        case paste
        case replace
        case replaceAll
        case format
        case other
    }

    struct Step {
        enum Kind {
            case replaceLine(line: Int, before: String, after: String)
            case insertLine(line: Int, text: String)
            case deleteLine(line: Int, text: String)
            case setFormat(before: FileFormat, after: FileFormat)
        }
        let kind: Kind
    }

    let steps: [Step]
    let cursorsBefore: [CursorPosition]
    let cursorsAfter: [CursorPosition]
    let kind: Kind
    let timestamp: TimeInterval
    /// 撤销 / 重做时恢复的完整选区（缺省时只恢复光标）
    let selectionsBefore: [Selection]?
    let selectionsAfter: [Selection]?

    init(steps: [Step],
         cursorsBefore: [CursorPosition],
         cursorsAfter: [CursorPosition],
         kind: Kind = .other,
         timestamp: TimeInterval = Date().timeIntervalSinceReferenceDate,
         selectionsBefore: [Selection]? = nil,
         selectionsAfter: [Selection]? = nil) {
        self.steps = steps
        self.cursorsBefore = cursorsBefore
        self.cursorsAfter = cursorsAfter
        self.kind = kind
        self.timestamp = timestamp
        self.selectionsBefore = selectionsBefore
        self.selectionsAfter = selectionsAfter
    }
}

// MARK: - 保存失败（统一弹窗模型）

enum SaveFailureKind: Equatable {
    case readOnlyIncomplete
    case unencodable([UnencodableSample])
    case permissionDenied
    case diskFull
    case readOnlyVolume
    case other
}

enum SaveFailureChoice: Equatable {
    case cancel
    case retry
    case saveAs
    case saveAsUTF8
}

struct SaveFailure {
    let kind: SaveFailureKind
    let url: URL
    let detail: String

    var title: String { "无法保存「\(url.lastPathComponent)」" }

    var message: String {
        switch kind {
        case .readOnlyIncomplete:
            return detail
        case .unencodable(let samples):
            let preview = samples.prefix(5).map {
                "• 第 \($0.line + 1) 行第 \($0.column + 1) 列：「\($0.character)」"
            }.joined(separator: "\n")
            return "以下字符无法用当前编码写入：\n\(preview)\n文件未被修改，标签仍保持「已修改」。"
        case .permissionDenied:
            return "没有写入权限（文件或所在文件夹为只读）。文件未被修改，标签仍保持「已修改」。"
        case .diskFull:
            return "磁盘空间不足。文件未被修改，标签仍保持「已修改」。"
        case .readOnlyVolume:
            return "所在磁盘为只读。文件未被修改，标签仍保持「已修改」。"
        case .other:
            return "\(detail)\n文件未被修改，标签仍保持「已修改」。"
        }
    }

    var summary: String {
        switch kind {
        case .readOnlyIncomplete: return "内容不完整，禁止保存"
        case .unencodable: return "存在无法编码的字符"
        case .permissionDenied: return "没有写入权限"
        case .diskFull: return "磁盘空间不足"
        case .readOnlyVolume: return "磁盘为只读"
        case .other: return detail
        }
    }

    /// 该失败下可以提供给用户的选项（第一个为默认按钮）
    var choices: [(title: String, choice: SaveFailureChoice)] {
        switch kind {
        case .readOnlyIncomplete:
            return [("知道了", .cancel)]
        case .unencodable:
            return [("改存为 UTF-8", .saveAsUTF8), ("另存为…", .saveAs), ("取消", .cancel)]
        default:
            return [("重试", .retry), ("另存为…", .saveAs), ("取消", .cancel)]
        }
    }

    static func make(from error: Error, url: URL) -> SaveFailure {
        if let e = error as? LargeFileSaveError {
            switch e {
            case .readOnlyIncomplete:
                return SaveFailure(kind: .readOnlyIncomplete, url: url, detail: e.errorDescription ?? "")
            case .unencodableCharacters(let samples):
                return SaveFailure(kind: .unencodable(samples), url: url, detail: e.errorDescription ?? "")
            }
        }
        let ns = error as NSError
        var pairs: [(String, Int)] = [(ns.domain, ns.code)]
        if let u = ns.userInfo[NSUnderlyingErrorKey] as? NSError { pairs.append((u.domain, u.code)) }
        var kind: SaveFailureKind = .other
        for (domain, code) in pairs {
            if domain == NSPOSIXErrorDomain {
                if code == 13 || code == 1 { kind = .permissionDenied; break }   // EACCES / EPERM
                if code == 28 { kind = .diskFull; break }                        // ENOSPC
                if code == 30 { kind = .readOnlyVolume; break }                  // EROFS
            } else if domain == NSCocoaErrorDomain {
                if code == 513 { kind = .permissionDenied; break }               // fileWriteNoPermission
                if code == 640 { kind = .diskFull; break }                       // fileWriteOutOfSpace
                if code == 642 { kind = .readOnlyVolume; break }                 // fileWriteVolumeReadOnly
            }
        }
        return SaveFailure(kind: kind, url: url, detail: error.localizedDescription)
    }
}

// MARK: - 编辑会话

final class EditorSession: ObservableObject, Identifiable {
    let id = tfNewID()

    let file: LargeFile
    let documentID: String
    @Published var title: String
    /// 选区列表（文档顺序，重叠时合并）；所有变更都经过 setSelections
    @Published private(set) var selections: [Selection] = [Selection(caret: CursorPosition(line: 0, column: 0))]
    /// 光标位置（各选区的头部）。保留可写的适配层，内部统一走 setSelections。
    var cursors: [CursorPosition] {
        get { selections.map { $0.head } }
        set { setSelections(newValue.map { Selection(caret: $0) }) }
    }
    @Published var bracketMatch: BracketMatch?
    /// 缩进风格：打开时检测，状态栏可切换
    @Published var indentStyle = IndentStyle.default
    /// 视图写入的每页可视行数（供 PgUp / PgDn 使用）
    var pageLines = 30
    /// 为真时，下一次输入不得并入撤销栈顶（光标跳转 / 选区变化 / 撤销重做之后）
    private var coalesceBarrier = true
    @Published var isDirty = false
    /// 自上次保存以来新增 / 修改的行号集合（用于在行号栏绘制类似 Git 的绿色新增标记）
    @Published private(set) var addedLines: Set<Int> = []
    @Published private(set) var modifiedLines: Set<Int> = []
    /// 查找结果（最多保留前 5000 条用于面板与高亮；真实总数见 matchTotal）
    @Published var matches: [SearchMatch] = []
    @Published var matchTotal = 0
    /// 当前匹配：选区恰好等于某个匹配时才有值
    @Published var currentMatchIndex: Int? = nil
    @Published var isSearching = false
    @Published var searchOptions = SearchOptions()
    /// 「在选区内查找」的范围（开启开关时记录，之后不随选区变化）
    @Published var searchScope: SearchRange? = nil
    @Published var outline: [OutlineNode] = []
    @Published var query = ""
    @Published var replacement = ""
    /// 兼容旧接口：等价于 searchOptions.regex
    var useRegex: Bool {
        get { searchOptions.regex }
        set { searchOptions.regex = newValue }
    }
    @Published var status = "就绪"
    @Published var revision = 0
    /// 文档字数统计：有效字符、总字数（含可见/空白/换行/不可打印字符）
    @Published var charStats = DocumentCharacterStats()
    @Published var charStatsReady = false
    @Published var scrollLine = 0
    @Published var scrollToken = 0
    var scrollAnimated = false
    /// 直连画布的同步滚动通道（Minimap 快速拖动时直接驱动视口重绘，无需等待整棵 SwiftUI 视图树重排）
    var onDirectScroll: ((_ docLine: Int, _ animated: Bool) -> Void)? = nil
    /// 直连 Markdown 预览的平行对齐通道（不触发 SwiftUI 视图树重排）
    var onPreviewSync: ((PreviewSyncAnchor) -> Void)? = nil
    private(set) var lastPreviewSyncAnchor: PreviewSyncAnchor? = nil

    func emitPreviewSync(docLine: Int, viewportY: CGFloat) {
        let safeY = viewportY.isFinite ? max(0, viewportY) : 0
        let anchor = PreviewSyncAnchor(docLine: max(0, docLine), viewportY: safeY)
        lastPreviewSyncAnchor = anchor
        onPreviewSync?(anchor)
    }
    /// 最近几次内容变更的行级增量记录（供 TextCanvasView 原地增量更新软换行布局）
    private(set) var recentLayoutDeltas: [LayoutDeltaBatch] = []
    /// 大文件后台布局进度（0~1）；nil 表示未在加载
    @Published var loadProgress: Double? = nil
    @Published var completion: CompletionRequest?
    @Published var showPreview = false
    @Published var showOutline = false
    @Published var showMinimap = true

    // 阶段一：文件格式、编码告警、正则错误
    @Published var format: FileFormat
    @Published var encodingWarning: String? = nil
    @Published var searchError: String? = nil

    /// 全部替换后台计算状态
    @Published var isReplacing = false
    @Published var replaceProgress: Double? = nil
    /// 替换完成（含取消 / 放弃）后回调，主要供测试等待
    var onReplaceFinished: (() -> Void)?

    /// 文档内容修订号：仅在内容或格式变化时递增（光标移动不算），用于丢弃过期的后台计算结果
    private(set) var contentRevision = 0

    /// 可注入的保存失败 / 另存为交互（默认使用 NSAlert / NSSavePanel，测试中覆盖）
    var saveFailureHandler: ((SaveFailure) -> SaveFailureChoice)?
    var saveAsPanelHandler: (() -> URL?)?
    /// 统一对话框的呈现器（界面层由 EditorTabs 注入）；为 nil 时回落到 NSAlert（同步模态）
    var dialogPresenter: ((DialogSpec) -> Void)?

    func presentDialog(_ spec: DialogSpec) {
        if let presenter = dialogPresenter {
            presenter(spec)
        } else {
            DialogFallback.run(spec)
        }
    }

    /// 自上次保存以来被改动的行数（由撤销栈估算）；不可得时返回 nil
    var unsavedChangedLineCount: Int? {
        guard isDirty, savedReachable, undoStack.count > savedDepth else { return nil }
        var lines = Set<Int>()
        var budget = 200_000
        for action in undoStack[savedDepth...] {
            for step in action.steps {
                budget -= 1
                if budget < 0 { return nil }
                switch step.kind {
                case .replaceLine(let line, _, _): lines.insert(line)
                case .insertLine(let line, _): lines.insert(line)
                case .deleteLine(let line, _): lines.insert(line)
                case .setFormat: break
                }
            }
        }
        return lines.isEmpty ? nil : lines.count
    }

    private let asyncStateLock = NSLock()
    private var searchGeneration = 0
    private var replaceCancelled = false
    private var charStatsGeneration = 0
    private var charStatsWorkItem: DispatchWorkItem?

    weak var store: Store?

    /// 是否为「未命名」文档（内容在缓存，尚未选择磁盘保存位置）
    var isUntitled = false

    // MARK: 语法高亮（方案 8.2：携带行首状态 + 检查点）
    /// 手动指定的语言 id；nil 表示按扩展名推断
    @Published var languageOverride: String? = nil
    private(set) var highlight: HighlightState = HighlightState(spec: LanguageRegistry.all[0])

    var languageSpec: LanguageSpec {
        if let id = languageOverride, let spec = LanguageRegistry.spec(id: id) { return spec }
        return LanguageRegistry.spec(forExtension: file.url.pathExtension) ?? LanguageRegistry.all[0]
    }

    /// 语言变化或重新载入内容后重建高亮状态
    func rebuildHighlight() {
        highlight = HighlightState(spec: languageSpec)
        revision += 1
    }

    func highlightTokens(forLine line: Int, text: String) -> [HighlightToken] {
        guard !languageSpec.isPlainText else { return [] }
        let state = highlight
        if state.spec.id != languageSpec.id { rebuildHighlight() }
        return highlight.tokens(forLine: line, text: text,
                                lineProvider: { [file] in file.lineText(at: $0) },
                                maxScanLines: 2500)
    }

    // MARK: 磁盘同步（方案 7.1 / 7.4）
    @Published var diskStatus: DiskStatus = .inSync

    /// 是否已从磁盘消失（保留在标签里的已打开文件）
    var isMissingOnDisk: Bool { !isUntitled && diskStatus == .deleted }
    /// 关闭 / 退出前是否需要询问：媒体只读预览无需询问；文本/画板有未保存修改或原文件被删时询问
    var needsSavePrompt: Bool { !isMedia && (isDirty || isMissingOnDisk) }
    /// 文件在磁盘上不可写：标签显示锁图标，保存转为另存为
    @Published var isReadOnlyOnDisk = false
    var diskSnapshot = DiskSnapshot.missing
    var diskWatcher: DiskWatcher?
    /// 有未保存修改时磁盘文件又变了：由界面层弹出「保留我的修改 / 重新加载 / 另存为」
    var externalConflictHandler: ((EditorSession) -> Void)?

    private(set) var undoStack: [EditAction] = []
    private(set) var redoStack: [EditAction] = []
    private(set) var savedDepth = 0
    private(set) var savedReachable = true

    /// 流程图画板会话（仅 .tfflow 文件非 nil）
    @Published var diagram: DiagramSession? = nil
    var isDiagram: Bool { diagram != nil }
    private var diagramCancellable: AnyCancellable?

    /// 图片/音视频预览会话（仅媒体文件非 nil）
    @Published var media: MediaSession? = nil
    var isMedia: Bool { media != nil }
    var isTextDocument: Bool { !isDiagram && !isMedia }
    private var mediaCancellable: AnyCancellable?

    /// 撤销栈上限与大替换确认阈值（可在单元测试中覆盖）
    var maxUndoDepth = 1000
    var replaceAllUndoLineThreshold = 200_000

    init(url: URL, store: Store?, forcedEncoding: TextEncoding? = nil, allowLossyReadOnly: Bool = false, forceDiagram: Bool = false) {
        self.store = store
        let mediaKind = forceDiagram ? nil : MediaFileKind.classify(url: url)
        let ensureNewline = store?.ensureTrailingNewline ?? false
        let largeFile = LargeFile(url: url,
                                  forcedEncoding: forcedEncoding,
                                  allowLossyReadOnly: allowLossyReadOnly,
                                  ensureTrailingNewlineOnNew: ensureNewline,
                                  isBinaryPlaceholder: mediaKind != nil)
        self.file = largeFile
        self.format = largeFile.format
        self.title = url.lastPathComponent
        if let store = store {
            let doc = store.registerDocument(url: url,
                                             lineCount: largeFile.lineCount,
                                             byteCount: largeFile.byteCount)
            self.documentID = doc.id
            self.showMinimap = store.showMinimap
            self.showPreview = store.markdownPreview
        } else {
            self.documentID = tfNewID()
        }
        self.diskSnapshot = DiskSnapshot.current(of: url)

        if let mediaKind {
            self.isReadOnlyOnDisk = false
            let mediaSession = MediaSession(url: url, kind: mediaKind)
            self.media = mediaSession
            mediaSession.onURLChange = { [weak self] newURL in
                guard let self else { return }
                self.file.updateURL(newURL)
                self.file.refreshBinaryFileSize()
                self.title = newURL.lastPathComponent
                self.diskStatus = .inSync
                self.recordDiskSnapshot()
                self.diskWatcher?.stop()
                self.diskWatcher = nil
                self.startDiskWatching()
                self.revision += 1
            }
            self.mediaCancellable = mediaSession.objectWillChange.sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            return
        }

        self.outline = largeFile.outline()
        self.indentStyle = EditorSession.sampleIndentStyle(of: largeFile)

        self.isReadOnlyOnDisk = FileManager.default.fileExists(atPath: url.path)
            && !FileManager.default.isWritableFile(atPath: url.path)
        if largeFile.isReadOnlyIncomplete {
            self.encodingWarning = largeFile.openIssue
                ?? "无法自动识别文件编码，当前以只读降级模式打开（内容可能不完整，不能直接保存）；请在底部状态栏按指定编码重新打开。"
        } else {
            largeFile.validateFullUTF8InBackground { [weak self] in
                guard let self = self else { return }
                self.encodingWarning = "后台全文校验发现非法 UTF-8 字节序列，建议在底部状态栏按指定编码（如 GB18030）重新打开。"
                self.status = "检测到非法 UTF-8 序列"
            }
        }

        if largeFile.byteCount <= 262_144, let stats = largeFile.computeCharacterStats() {
            self.charStats = stats
            self.charStatsReady = true
        } else {
            self.scheduleCharStatsRecount(delay: 0)
        }

        if forceDiagram || url.pathExtension.lowercased() == "tfflow" {
            let rawData = try? Data(contentsOf: url)
            let diag = DiagramSession(data: rawData, documentID: self.documentID, store: store)
            self.diagram = diag
            diag.onMutation = { [weak self, weak diag] in
                guard let self = self, let diag = diag else { return }
                self.isDirty = diag.isDirty
                self.contentRevision += 1
                self.revision += 1
            }
            self.diagramCancellable = diag.objectWillChange.sink { [weak self] _ in
                self?.objectWillChange.send()
            }
        }
    }

    /// 取文件前 2000 行检测缩进风格
    private static func sampleIndentStyle(of file: LargeFile) -> IndentStyle {
        let count = min(file.lineCount, 2000)
        guard count > 0 else { return .default }
        return IndentStyle.detect(lines: (0..<count).map { file.lineText(at: $0) })
    }

    func detectIndent() {
        indentStyle = EditorSession.sampleIndentStyle(of: file)
    }

    private func index(in text: String, column: Int) -> String.Index {
        text.index(text.startIndex,
                   offsetBy: max(0, min(column, text.count)),
                   limitedBy: text.endIndex) ?? text.endIndex
    }

    // MARK: 统一修改入口（阶段一核心：应用 -> 入栈 -> 脏状态 -> revision）

    private func updateDirtyFlag() {
        isDirty = !(savedReachable && undoStack.count == savedDepth)
        if !isDirty {
            addedLines.removeAll()
            modifiedLines.removeAll()
        }
    }

    private func shiftLineSet(_ set: inout Set<Int>, insertingAt line: Int) {
        var next = Set<Int>()
        next.reserveCapacity(set.count + 1)
        for l in set { next.insert(l >= line ? l + 1 : l) }
        set = next
    }

    private func shiftLineSet(_ set: inout Set<Int>, deletingAt line: Int) {
        var next = Set<Int>()
        next.reserveCapacity(set.count)
        for l in set where l != line { next.insert(l > line ? l - 1 : l) }
        set = next
    }

    /// 所有会改变内容或文件格式的操作必须经由本方法，不再直接调用 LargeFile 写接口
    func commit(_ action: EditAction, clearUndo: Bool = false, statusMessage: String? = nil) {
        guard !action.steps.isEmpty else { return }
        // 是否并入栈顶：必须在 apply（会改选区）与清空 redo 之前判断
        let mergeTarget: EditAction? = clearUndo ? nil : coalescingTarget(for: action)
        let deltaSteps = apply(action, reverse: false)
        coalesceBarrier = false

        if clearUndo {
            undoStack.removeAll()
            redoStack.removeAll()
            savedReachable = false
        } else if let top = mergeTarget {
            // 并入栈顶：撤销栈深度不变，脏状态保持（栈顶本就未保存）
            undoStack[undoStack.count - 1] = EditorSession.merge(top, action)
        } else {
            // 若在撤销后产生新分叉，原先位于 redo 侧的保存点已不可达
            if undoStack.count < savedDepth {
                savedReachable = false
            }
            redoStack.removeAll()
            undoStack.append(action)
            if undoStack.count > maxUndoDepth {
                let overflow = undoStack.count - maxUndoDepth
                undoStack.removeFirst(overflow)
                savedDepth -= overflow
                if savedDepth < 0 {
                    savedDepth = 0
                    savedReachable = false
                }
            }
        }

        updateDirtyFlag()
        status = statusMessage ?? "有未保存的修改"
        contentRevision += 1
        recordLayoutDelta(deltaSteps)
        revision += 1
    }

    private func recordLayoutDelta(_ steps: [LayoutDeltaStep]?) {
        if let steps {
            recentLayoutDeltas.append(LayoutDeltaBatch(targetContentRevision: contentRevision, steps: steps))
            if recentLayoutDeltas.count > 24 {
                recentLayoutDeltas.removeFirst(recentLayoutDeltas.count - 24)
            }
        } else {
            recentLayoutDeltas.removeAll()
        }
    }

    // MARK: 撤销合并（方案 5.4）

    /// 合并间隔（秒，建议值，可调）
    var coalesceInterval: TimeInterval = 1.0

    private func coalescingTarget(for action: EditAction) -> EditAction? {
        guard action.kind == .typing || action.kind == .backspace,
              !coalesceBarrier,
              redoStack.isEmpty,
              let top = undoStack.last,
              top.kind == action.kind,
              // 栈顶若正是保存点则不能合并，否则保存点会被改写
              undoStack.count > savedDepth || !savedReachable,
              action.timestamp - top.timestamp < coalesceInterval,
              action.cursorsBefore == top.cursorsAfter else { return nil }
        // 只合并「纯单行替换」：行结构变化（换行、删行）一律断开
        func lines(_ a: EditAction) -> Set<Int>? {
            var set = Set<Int>()
            for step in a.steps {
                guard case .replaceLine(let line, _, _) = step.kind else { return nil }
                set.insert(line)
            }
            return set
        }
        guard let a = lines(top), let b = lines(action), a == b else { return nil }
        return top
    }

    private static func merge(_ top: EditAction, _ new: EditAction) -> EditAction {
        var order: [Int] = []
        var before: [Int: String] = [:]
        var after: [Int: String] = [:]
        for step in top.steps + new.steps {
            if case .replaceLine(let line, let b, let a) = step.kind {
                if before[line] == nil { before[line] = b; order.append(line) }
                after[line] = a
            }
        }
        let steps = order.map {
            EditAction.Step(kind: .replaceLine(line: $0, before: before[$0] ?? "", after: after[$0] ?? ""))
        }
        return EditAction(steps: steps,
                          cursorsBefore: top.cursorsBefore,
                          cursorsAfter: new.cursorsAfter,
                          kind: new.kind,
                          timestamp: new.timestamp,
                          selectionsBefore: top.selectionsBefore,
                          selectionsAfter: new.selectionsAfter)
    }

    // MARK: 撤销 / 重做

    func undo() {
        guard let action = undoStack.popLast() else { status = "没有可撤销的操作"; return }
        let deltaSteps = apply(action, reverse: true)
        redoStack.append(action)
        coalesceBarrier = true
        updateDirtyFlag()
        status = "已撤销"
        contentRevision += 1
        recordLayoutDelta(deltaSteps)
        revision += 1
    }

    func redo() {
        guard let action = redoStack.popLast() else { status = "没有可重做的操作"; return }
        let deltaSteps = apply(action, reverse: false)
        undoStack.append(action)
        coalesceBarrier = true
        updateDirtyFlag()
        status = "已重做"
        contentRevision += 1
        recordLayoutDelta(deltaSteps)
        revision += 1
    }

    @discardableResult
    private func apply(_ action: EditAction, reverse: Bool) -> [LayoutDeltaStep]? {
        let steps = reverse ? Array(action.steps.reversed()) : action.steps
        let trackDelta = steps.count <= 500
        var deltaSteps: [LayoutDeltaStep] = []
        if trackDelta { deltaSteps.reserveCapacity(steps.count) }
        var firstTouchedLine = Int.max
        var canIncrementalStats = charStatsReady && trackDelta
        var nextStats = charStats
        let eolDelta = DocumentCharacterStats.eolStats(for: format.eol)
        defer { if firstTouchedLine != Int.max { highlight.invalidate(fromLine: firstTouchedLine) } }
        for step in steps {
            switch step.kind {
            case .replaceLine(let line, let before, let after):
                firstTouchedLine = min(firstTouchedLine, line)
                let newText = reverse ? before : after
                let oldText = reverse ? after : before
                file.setLine(line, text: newText)
                if !addedLines.contains(line) { modifiedLines.insert(line) }
                if trackDelta { deltaSteps.append(.replaceLine(line)) }
                if canIncrementalStats {
                    nextStats.subtract(DocumentCharacterStats.measure(oldText))
                    nextStats.add(DocumentCharacterStats.measure(newText))
                }
            case .insertLine(let line, let text):
                firstTouchedLine = min(firstTouchedLine, line)
                if reverse {
                    let hadMultiple = file.lineCount > 1
                    file.deleteLine(at: line)
                    shiftLineSet(&addedLines, deletingAt: line)
                    shiftLineSet(&modifiedLines, deletingAt: line)
                    if trackDelta { deltaSteps.append(.deleteLine(line)) }
                    if canIncrementalStats {
                        nextStats.subtract(DocumentCharacterStats.measure(text))
                        if hadMultiple { nextStats.subtract(eolDelta) }
                    }
                } else {
                    file.insertLine(line, text: text)
                    shiftLineSet(&addedLines, insertingAt: line)
                    shiftLineSet(&modifiedLines, insertingAt: line)
                    addedLines.insert(line)
                    if trackDelta { deltaSteps.append(.insertLine(line)) }
                    if canIncrementalStats {
                        nextStats.add(DocumentCharacterStats.measure(text))
                        nextStats.add(eolDelta)
                    }
                }
            case .deleteLine(let line, let text):
                firstTouchedLine = min(firstTouchedLine, line)
                if reverse {
                    file.insertLine(line, text: text)
                    shiftLineSet(&addedLines, insertingAt: line)
                    shiftLineSet(&modifiedLines, insertingAt: line)
                    modifiedLines.insert(line)
                    if trackDelta { deltaSteps.append(.insertLine(line)) }
                    if canIncrementalStats {
                        nextStats.add(DocumentCharacterStats.measure(text))
                        nextStats.add(eolDelta)
                    }
                } else {
                    let hadMultiple = file.lineCount > 1
                    file.deleteLine(at: line)
                    shiftLineSet(&addedLines, deletingAt: line)
                    shiftLineSet(&modifiedLines, deletingAt: line)
                    if trackDelta { deltaSteps.append(.deleteLine(line)) }
                    if canIncrementalStats {
                        nextStats.subtract(DocumentCharacterStats.measure(text))
                        if hadMultiple { nextStats.subtract(eolDelta) }
                    }
                }
            case .setFormat(let before, let after):
                let target = reverse ? before : after
                file.setFormat(target)
                format = target
                canIncrementalStats = false
            }
        }
        if canIncrementalStats {
            charStats = nextStats
        } else {
            scheduleCharStatsRecount(delay: 0.15)
        }
        let restored: [Selection] = reverse
            ? (action.selectionsBefore ?? action.cursorsBefore.map { Selection(caret: $0) })
            : (action.selectionsAfter ?? action.cursorsAfter.map { Selection(caret: $0) })
        setSelections(restored, isEdit: true)
        return trackDelta ? deltaSteps : nil
    }

    private func nextCharStatsGeneration() -> Int {
        asyncStateLock.lock(); defer { asyncStateLock.unlock() }
        charStatsGeneration += 1
        return charStatsGeneration
    }

    private func isCurrentCharStatsGeneration(_ gen: Int) -> Bool {
        asyncStateLock.lock(); defer { asyncStateLock.unlock() }
        return charStatsGeneration == gen
    }

    /// 后台异步重新统计有效字符与总字数（防抖 + 取消旧任务，绝不阻塞主线程）
    func scheduleCharStatsRecount(delay: TimeInterval = 0.1) {
        charStatsWorkItem?.cancel()
        let gen = nextCharStatsGeneration()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            let startRev = self.contentRevision
            let fileRef = self.file
            DispatchQueue.global(qos: .utility).async { [weak self] in
                guard let self = self else { return }
                let computed = fileRef.computeCharacterStats { [weak self] in
                    guard let self = self else { return true }
                    return !self.isCurrentCharStatsGeneration(gen)
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, self.isCurrentCharStatsGeneration(gen) else { return }
                    guard let stats = computed, self.contentRevision == startRev else {
                        self.scheduleCharStatsRecount(delay: 0.2)
                        return
                    }
                    self.charStats = stats
                    self.charStatsReady = true
                }
            }
        }
        charStatsWorkItem = work
        if delay <= 0 {
            work.perform()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    func refreshOutline() {
        outline = file.outline()
    }

    // MARK: 选区（方案 5.1：每个光标自带选区）

    private static func normalize(_ input: [Selection]) -> [Selection] {
        guard !input.isEmpty else { return [Selection(caret: CursorPosition(line: 0, column: 0))] }
        let sorted = input.sorted { a, b in
            a.start != b.start ? a.start < b.start : a.end < b.end
        }
        var result: [Selection] = []
        for sel in sorted {
            guard var last = result.last else { result.append(sel); continue }
            if last.isEmpty && sel.isEmpty && last.head == sel.head { continue }       // 重复光标
            if sel.start < last.end {                                                  // 重叠：合并
                let start = last.start
                let end = max(last.end, sel.end)
                let forward = last.anchor <= last.head
                last.anchor = forward ? start : end
                last.head = forward ? end : start
                last.preferredColumn = nil
                result[result.count - 1] = last
            } else {
                result.append(sel)
            }
        }
        return result
    }

    /// 所有选区变更的唯一入口：规范化（排序、合并重叠）、限制行号、刷新括号匹配。
    /// isEdit 为真表示由 commit / undo / redo 引起，不打断撤销合并。
    func setSelections(_ new: [Selection], isEdit: Bool = false) {
        let maxLine = max(0, file.lineCount - 1)
        let clamped = new.map { sel -> Selection in
            var s = sel
            s.anchor.line = min(max(0, s.anchor.line), maxLine)
            s.head.line = min(max(0, s.head.line), maxLine)
            s.anchor.column = max(0, s.anchor.column)
            s.head.column = max(0, s.head.column)
            return s
        }
        selections = EditorSession.normalize(clamped)
        if !isEdit { coalesceBarrier = true }
        refreshBracketMatch()
        revision += 1
    }

    var hasSelection: Bool { selections.contains { !$0.isEmpty } }

    var selectionSummary: String? {
        if selections.count > 1 { return "\(selections.count) 个选区" }
        guard let sel = selections.first, !sel.isEmpty else { return nil }
        if sel.start.line == sel.end.line { return "已选 \(sel.end.column - sel.start.column) 字符" }
        return "已选 \(sel.end.line - sel.start.line + 1) 行"
    }

    func selectAll() {
        let lastLine = max(0, file.lineCount - 1)
        let endColumn = file.lineText(at: lastLine).count
        setSelections([Selection(anchor: CursorPosition(line: 0, column: 0),
                                 head: CursorPosition(line: lastLine, column: endColumn))])
    }

    /// 折叠所有选区到各自的光标
    func clearSelection() {
        setSelections(selections.map { Selection(caret: $0.head) })
    }

    /// 普通点击：单个光标
    func setCaret(_ position: CursorPosition) {
        setSelections([Selection(caret: position)])
    }

    /// Shift + 点击：保持第一个选区的锚点，头部移到新位置
    func extendSelection(to position: CursorPosition) {
        guard let first = selections.first else { setCaret(position); return }
        setSelections([Selection(anchor: first.anchor, head: position)])
    }

    /// 拖选
    func dragSelection(anchor: CursorPosition, head: CursorPosition) {
        setSelections([Selection(anchor: anchor, head: head)])
    }

    // MARK: 智能选词 / 多光标 / 列选择

    func wordRange(at position: CursorPosition) -> (start: CursorPosition, end: CursorPosition) {
        let text = file.lineText(at: position.line)
        let r = TextBoundaries.wordRange(in: text, at: position.column)
        return (CursorPosition(line: position.line, column: r.start),
                CursorPosition(line: position.line, column: r.end))
    }

    func selectWord(at position: CursorPosition) {
        let r = wordRange(at: position)
        setSelections([Selection(anchor: r.start, head: r.end)])
    }

    func selectLine(at position: CursorPosition) {
        let end = file.lineText(at: position.line).count
        setSelections([Selection(anchor: CursorPosition(line: position.line, column: 0),
                                 head: CursorPosition(line: position.line, column: end))])
    }

    /// Cmd + 点击：添加 / 移除光标
    func addCursor(at position: CursorPosition) {
        if let idx = selections.firstIndex(where: { $0.isEmpty && $0.head == position }) {
            if selections.count > 1 {
                var next = selections
                next.remove(at: idx)
                setSelections(next)
            }
        } else {
            setSelections(selections + [Selection(caret: position)])
        }
    }

    /// Option + 点击 / 拖拽：列选择。创建时就展开为每行一个选区，编辑代码里不再有列选择特例。
    func updateColumnSelection(anchor: CursorPosition, cursor: CursorPosition) {
        let first = min(anchor.line, cursor.line)
        let last = min(max(anchor.line, cursor.line), first + 5000)
        let left = min(anchor.column, cursor.column)
        let right = max(anchor.column, cursor.column)
        var result: [Selection] = []
        for line in first...last {
            let length = file.lineText(at: line).count
            let s = min(left, length)
            let e = min(right, length)
            result.append(Selection(anchor: CursorPosition(line: line, column: s),
                                    head: CursorPosition(line: line, column: e)))
        }
        setSelections(result)
    }

    func endColumnSelection() {
        // 列选择已展开为普通多选区，拖拽结束无需额外处理
    }

    private func text(in range: (start: CursorPosition, end: CursorPosition)) -> String {
        if range.start.line == range.end.line {
            let text = file.lineText(at: range.start.line)
            let s = index(in: text, column: range.start.column)
            let e = index(in: text, column: range.end.column)
            return String(text[s..<e])
        }
        var parts: [String] = []
        for line in range.start.line...range.end.line {
            let text = file.lineText(at: line)
            if line == range.start.line {
                parts.append(String(text[index(in: text, column: range.start.column)...]))
            } else if line == range.end.line {
                parts.append(String(text[..<index(in: text, column: range.end.column)]))
            } else {
                parts.append(text)
            }
        }
        return parts.joined(separator: "\n")
    }

    func selectNextOccurrence() {
        guard let first = selections.first else { return }
        let word: String
        if first.isEmpty {
            let r = wordRange(at: first.head)
            word = text(in: r)
            guard !word.isEmpty else { return }
            // 第一次 ⌘D：先选中光标所在的词
            setSelections(selections.map { sel in
                let wr = wordRange(at: sel.head)
                return Selection(anchor: wr.start, head: wr.end)
            })
            return
        } else {
            word = text(in: (first.start, first.end))
        }
        guard !word.isEmpty, !word.contains("\n") else { return }
        let lastSel = selections.last ?? first
        guard let found = findOccurrence(of: word, after: lastSel.end) else {
            status = "没有更多匹配"
            return
        }
        setSelections(selections + [Selection(anchor: found.start, head: found.end)])
    }

    func selectAllOccurrences() {
        guard let first = selections.first else { return }
        let word: String
        if first.isEmpty {
            word = text(in: wordRange(at: first.head))
        } else {
            word = text(in: (first.start, first.end))
        }
        guard !word.isEmpty, !word.contains("\n") else { return }
        let occurrences = allOccurrences(of: word)
        guard !occurrences.isEmpty else { return }
        setSelections(occurrences.map { Selection(anchor: $0.start, head: $0.end) })
    }

    private func findOccurrence(of word: String, after position: CursorPosition) -> (start: CursorPosition, end: CursorPosition)? {
        for line in position.line..<file.lineCount {
            let text = file.lineText(at: line)
            let startCol = (line == position.line) ? position.column : 0
            if startCol >= text.count { continue }
            let searchStart = index(in: text, column: startCol)
            if let r = text.range(of: word, options: [], range: searchStart..<text.endIndex) {
                let s = text.distance(from: text.startIndex, to: r.lowerBound)
                let e = text.distance(from: text.startIndex, to: r.upperBound)
                return (CursorPosition(line: line, column: s),
                        CursorPosition(line: line, column: e))
            }
        }
        return nil
    }

    private func allOccurrences(of word: String) -> [(start: CursorPosition, end: CursorPosition)] {
        var result: [(CursorPosition, CursorPosition)] = []
        for line in 0..<file.lineCount {
            let text = file.lineText(at: line)
            var searchStart = text.startIndex
            while searchStart < text.endIndex,
                  let r = text.range(of: word, options: [], range: searchStart..<text.endIndex) {
                let s = text.distance(from: text.startIndex, to: r.lowerBound)
                let e = text.distance(from: text.startIndex, to: r.upperBound)
                result.append((CursorPosition(line: line, column: s),
                               CursorPosition(line: line, column: e)))
                searchStart = r.upperBound
            }
        }
        return result
    }

    /// 所有非空选区的文本，按文档顺序用换行连接
    func selectedText() -> String {
        selections.filter { !$0.isEmpty }.map { text(in: ($0.start, $0.end)) }.joined(separator: "\n")
    }

    // MARK: 统一的「区间替换」引擎（所有编辑都归结为一组互不重叠的 TextEdit）

    struct TextEdit {
        var start: CursorPosition
        var end: CursorPosition
        var text: String
        /// 提交后光标相对「插入文本末尾」向左回退的字符数（成对括号把光标放在中间）
        var caretBack: Int = 0
    }

    /// 把一组升序、互不重叠的区间替换转成 EditAction 的步骤，并计算每个编辑结束后的光标位置。
    /// 从文档末尾的编辑开始处理，保证靠前的编辑所用的行号不受影响；同一行上的多个编辑自右向左，
    /// 后处理的编辑看到的是前一个编辑处理后的该行文本（working）。
    private func planTextEdits(_ edits: [TextEdit]) -> (steps: [EditAction.Step], carets: [CursorPosition]) {
        var steps: [EditAction.Step] = []
        var working: [Int: String] = [:]
        func lineText(_ line: Int) -> String { working[line] ?? file.lineText(at: line) }

        for e in edits.reversed() {
            let parts = e.text.components(separatedBy: "\n")
            let startText = lineText(e.start.line)
            let endText = lineText(e.end.line)
            let left = String(startText.prefix(e.start.column))
            let right = String(endText.dropFirst(e.end.column))
            let newFirst = parts.count == 1 ? (left + parts[0] + right) : (left + parts[0])
            steps.append(.init(kind: .replaceLine(line: e.start.line, before: startText, after: newFirst)))
            if e.end.line > e.start.line {
                for l in stride(from: e.end.line, to: e.start.line, by: -1) {
                    steps.append(.init(kind: .deleteLine(line: l, text: lineText(l))))
                }
            }
            if parts.count > 1 {
                for off in 1..<parts.count {
                    let isLast = (off == parts.count - 1)
                    steps.append(.init(kind: .insertLine(line: e.start.line + off,
                                                         text: isLast ? (parts[off] + right) : parts[off])))
                }
            }
            working[e.start.line] = newFirst
        }

        var carets: [CursorPosition] = []
        var shift = 0
        var lastOrig: CursorPosition?
        var lastFinal: CursorPosition?
        func mapStart(_ p: CursorPosition) -> CursorPosition {
            if let lo = lastOrig, let lf = lastFinal, p.line == lo.line {
                return CursorPosition(line: lf.line, column: lf.column + p.column - lo.column)
            }
            return CursorPosition(line: p.line + shift, column: p.column)
        }
        for e in edits {
            let parts = e.text.components(separatedBy: "\n")
            let fs = mapStart(e.start)
            let caret: CursorPosition = parts.count > 1
                ? CursorPosition(line: fs.line + parts.count - 1, column: parts[parts.count - 1].count)
                : CursorPosition(line: fs.line, column: fs.column + parts[0].count)
            carets.append(CursorPosition(line: caret.line, column: max(0, caret.column - e.caretBack)))
            lastOrig = e.end
            lastFinal = caret
            shift += (parts.count - 1) - (e.end.line - e.start.line)
        }
        return (steps, carets)
    }

    /// 旧文档中的位置经过这组编辑后在新文档中的位置（用于缩进、注释等需要保持选区的操作）
    private func mapPosition(_ p: CursorPosition, through edits: [TextEdit]) -> CursorPosition {
        var shift = 0
        var lastOrig: CursorPosition?
        var lastFinal: CursorPosition?
        func mapStart(_ q: CursorPosition) -> CursorPosition {
            if let lo = lastOrig, let lf = lastFinal, q.line == lo.line {
                return CursorPosition(line: lf.line, column: lf.column + q.column - lo.column)
            }
            return CursorPosition(line: q.line + shift, column: q.column)
        }
        for e in edits {
            if p <= e.start { return mapStart(p) }
            let parts = e.text.components(separatedBy: "\n")
            let fs = mapStart(e.start)
            let caret: CursorPosition = parts.count > 1
                ? CursorPosition(line: fs.line + parts.count - 1, column: parts[parts.count - 1].count)
                : CursorPosition(line: fs.line, column: fs.column + parts[0].count)
            if p < e.end { return caret }
            lastOrig = e.end
            lastFinal = caret
            shift += (parts.count - 1) - (e.end.line - e.start.line)
        }
        return mapStart(p)
    }

    /// 提交一组区间替换。selectionsAfter 为 nil 时，光标落在各编辑插入文本的末尾。
    private func commitEdits(_ rawEdits: [TextEdit],
                             kind: EditAction.Kind,
                             statusMessage: String? = nil,
                             selectionsAfter: (([CursorPosition]) -> [Selection])? = nil) {
        // 升序并丢弃空操作与重叠项
        var edits: [TextEdit] = []
        for e in rawEdits.sorted(by: { $0.start != $1.start ? $0.start < $1.start : $0.end < $1.end }) {
            if e.start == e.end && e.text.isEmpty { continue }
            if let last = edits.last, e.start < last.end { continue }
            edits.append(e)
        }
        guard !edits.isEmpty else { return }
        let plan = planTextEdits(edits)
        let after: [Selection] = selectionsAfter?(plan.carets) ?? plan.carets.map { Selection(caret: $0) }
        let action = EditAction(steps: plan.steps,
                                cursorsBefore: cursors,
                                cursorsAfter: after.map { $0.head },
                                kind: kind,
                                selectionsBefore: selections,
                                selectionsAfter: after)
        commit(action, statusMessage: statusMessage)
    }

    /// 用新的行数组替换 range 内的行（按行 diff 生成 replace / insert / delete 步骤）
    private func replaceLineBlock(_ range: Range<Int>, with newLines: [String], kind: EditAction.Kind,
                                  selectionsAfter: [Selection]? = nil, statusMessage: String? = nil) {
        let old = range.map { file.lineText(at: $0) }
        var target = newLines
        if target.isEmpty { target = [""] }
        var steps: [EditAction.Step] = []
        let common = min(old.count, target.count)
        for i in 0..<common where old[i] != target[i] {
            steps.append(.init(kind: .replaceLine(line: range.lowerBound + i, before: old[i], after: target[i])))
        }
        if target.count > old.count {
            for j in old.count..<target.count {
                steps.append(.init(kind: .insertLine(line: range.lowerBound + j, text: target[j])))
            }
        } else if old.count > target.count {
            for i in stride(from: old.count - 1, through: target.count, by: -1) {
                steps.append(.init(kind: .deleteLine(line: range.lowerBound + i, text: old[i])))
            }
        }
        guard !steps.isEmpty else { return }
        let after = selectionsAfter ?? selections
        commit(EditAction(steps: steps,
                          cursorsBefore: cursors,
                          cursorsAfter: after.map { $0.head },
                          kind: kind,
                          selectionsBefore: selections,
                          selectionsAfter: after),
               statusMessage: statusMessage)
    }

    // MARK: 文本编辑（所有选区同时处理）

    private func lineLength(_ line: Int) -> Int { file.lineText(at: line).count }

    private func character(at position: CursorPosition) -> Character? {
        let text = file.lineText(at: position.line)
        guard position.column >= 0, position.column < text.count else { return nil }
        return text[text.index(text.startIndex, offsetBy: position.column)]
    }

    private static let pairs: [Character: Character] = ["(": ")", "[": "]", "{": "}", "\"": "\"", "`": "`", "'": "'"]
    private static let closers: Set<Character> = [")", "]", "}", "\"", "`", "'"]

    private var fileExtension: String { file.url.pathExtension.lowercased() }
    private var isCodeLanguage: Bool { LanguageTable.isCode(ext: fileExtension) }

    private func isWordCharacter(_ ch: Character?) -> Bool {
        guard let ch = ch else { return false }
        return ch.isLetter || ch.isNumber || ch == "_"
    }

    func deleteSelection() {
        let edits = selections.filter { !$0.isEmpty }.map { TextEdit(start: $0.start, end: $0.end, text: "") }
        commitEdits(edits, kind: .backspace)
    }

    func insert(_ string: String, kind: EditAction.Kind = .typing) {
        guard !string.isEmpty else { return }
        let normalized = string.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var kind = kind
        if normalized.contains("\n") && kind == .typing { kind = .paste }

        if kind == .typing, normalized.count == 1, let ch = normalized.first, handleAutoPair(ch) { return }

        var texts = Array(repeating: normalized, count: selections.count)
        // 多光标粘贴：行数恰好等于光标数时，每个光标各得一行
        if kind == .paste, selections.count > 1 {
            let parts = normalized.components(separatedBy: "\n")
            if parts.count == selections.count { texts = parts }
        }
        var edits: [TextEdit] = []
        for (i, sel) in selections.enumerated() {
            edits.append(TextEdit(start: sel.start, end: sel.end, text: texts[i]))
        }
        commitEdits(edits, kind: kind)
    }

    /// 成对括号 / 引号：输入左括号补全、有选区时包裹、输入右括号时跳过。返回 true 表示已处理。
    private func handleAutoPair(_ ch: Character) -> Bool {
        let sels = selections
        let allEmpty = sels.allSatisfy { $0.isEmpty }
        let allFilled = sels.allSatisfy { !$0.isEmpty }

        // 1. 输入右括号 / 引号，且每个光标后面正好就是它：只移动光标
        if allEmpty, EditorSession.closers.contains(ch),
           sels.allSatisfy({ character(at: $0.head) == ch }) {
            setSelections(sels.map { Selection(caret: CursorPosition(line: $0.head.line, column: $0.head.column + 1)) })
            return true
        }
        guard let close = EditorSession.pairs[ch] else { return false }
        if ch == "'" && !isCodeLanguage { return false }
        let isQuote = (ch == close)

        // 2. 有选区：包裹（仅限单行选区，选区保持选中被包裹的内容）
        if allFilled, sels.allSatisfy({ $0.start.line == $0.end.line }) {
            let lengths = sels.map { $0.end.column - $0.start.column }
            let edits = sels.map { sel in
                TextEdit(start: sel.start, end: sel.end,
                         text: String(ch) + text(in: (sel.start, sel.end)) + String(close))
            }
            commitEdits(edits, kind: .other, selectionsAfter: { carets in
                carets.enumerated().map { i, caret in
                    Selection(anchor: CursorPosition(line: caret.line, column: caret.column - 1 - lengths[i]),
                              head: CursorPosition(line: caret.line, column: caret.column - 1))
                }
            })
            return true
        }

        // 3. 无选区：满足条件时补全成对符号，光标留在中间
        guard allEmpty else { return false }
        for sel in sels {
            let prev = sel.head.column > 0
                ? character(at: CursorPosition(line: sel.head.line, column: sel.head.column - 1)) : nil
            let next = character(at: sel.head)
            if isQuote {
                if isWordCharacter(prev) || isWordCharacter(next) { return false }
            } else if let next = next, !next.isWhitespace, !")]},;:.".contains(next) {
                return false
            }
        }
        let edits = sels.map {
            TextEdit(start: $0.head, end: $0.head, text: String(ch) + String(close), caretBack: 1)
        }
        commitEdits(edits, kind: .other)
        return true
    }

    /// 删除类命令的公共实现：非空选区直接删除；空选区由 emptyRange 给出要删除的区间
    private func deleteEach(kind: EditAction.Kind = .backspace,
                            emptyRange: (CursorPosition, String) -> (CursorPosition, CursorPosition)?) {
        var edits: [TextEdit] = []
        for sel in selections {
            if !sel.isEmpty {
                edits.append(TextEdit(start: sel.start, end: sel.end, text: ""))
            } else if let r = emptyRange(sel.head, file.lineText(at: sel.head.line)) {
                edits.append(TextEdit(start: r.0, end: r.1, text: ""))
            }
        }
        commitEdits(edits, kind: kind)
    }

    func deleteBackward() {
        deleteEach { pos, text in
            let count = text.count
            let col = min(pos.column, count)
            if col > 0 {
                // 血缘胶囊是原子单元：整体删除
                if let span = LineageAnchor.spans(in: text).first(where: { $0.start < col && col <= $0.end }) {
                    return (CursorPosition(line: pos.line, column: span.start),
                            CursorPosition(line: pos.line, column: span.end))
                }
                // 空配对中退格：同时删除两个
                let chars = Array(text)
                if col < count, let close = EditorSession.pairs[chars[col - 1]], chars[col] == close,
                   chars[col - 1] != "'" || isCodeLanguage {
                    return (CursorPosition(line: pos.line, column: col - 1),
                            CursorPosition(line: pos.line, column: col + 1))
                }
                return (CursorPosition(line: pos.line, column: col - 1), CursorPosition(line: pos.line, column: col))
            }
            if pos.line > 0 {
                return (CursorPosition(line: pos.line - 1, column: lineLength(pos.line - 1)),
                        CursorPosition(line: pos.line, column: 0))
            }
            return nil
        }
    }

    func deleteForward() {
        deleteEach(kind: .other) { pos, text in
            let count = text.count
            if pos.column < count {
                if let span = LineageAnchor.spans(in: text).first(where: { $0.start <= pos.column && pos.column < $0.end }) {
                    return (CursorPosition(line: pos.line, column: span.start),
                            CursorPosition(line: pos.line, column: span.end))
                }
                return (pos, CursorPosition(line: pos.line, column: pos.column + 1))
            }
            if pos.line + 1 < file.lineCount {
                return (CursorPosition(line: pos.line, column: count), CursorPosition(line: pos.line + 1, column: 0))
            }
            return nil
        }
    }

    /// ⌥⌫：删除前一个词；在行首则与上一行合并
    func deleteWordBackward() {
        deleteEach(kind: .other) { pos, text in
            let col = min(pos.column, text.count)
            if col == 0 {
                guard pos.line > 0 else { return nil }
                return (CursorPosition(line: pos.line - 1, column: lineLength(pos.line - 1)),
                        CursorPosition(line: pos.line, column: 0))
            }
            let target = snapColumn(TextBoundaries.previousWordStart(in: text, from: col), in: text, towardsStart: true)
            return (CursorPosition(line: pos.line, column: target), CursorPosition(line: pos.line, column: col))
        }
    }

    /// ⌥⌦：删除后一个词
    func deleteWordForward() {
        deleteEach(kind: .other) { pos, text in
            let count = text.count
            if pos.column >= count {
                guard pos.line + 1 < file.lineCount else { return nil }
                return (CursorPosition(line: pos.line, column: count), CursorPosition(line: pos.line + 1, column: 0))
            }
            let target = snapColumn(TextBoundaries.nextWordEnd(in: text, from: pos.column), in: text, towardsStart: false)
            return (pos, CursorPosition(line: pos.line, column: target))
        }
    }

    /// ⌘⌫：删除到行首；已在行首则与上一行合并
    func deleteToBeginningOfLine() {
        deleteEach(kind: .other) { pos, text in
            let col = min(pos.column, text.count)
            if col == 0 {
                guard pos.line > 0 else { return nil }
                return (CursorPosition(line: pos.line - 1, column: lineLength(pos.line - 1)),
                        CursorPosition(line: pos.line, column: 0))
            }
            return (CursorPosition(line: pos.line, column: 0), CursorPosition(line: pos.line, column: col))
        }
    }

    /// ⌃K：删除到行尾
    func deleteToEndOfLine() {
        deleteEach(kind: .other) { pos, text in
            let count = text.count
            if pos.column >= count {
                guard pos.line + 1 < file.lineCount else { return nil }
                return (CursorPosition(line: pos.line, column: count), CursorPosition(line: pos.line + 1, column: 0))
            }
            return (pos, CursorPosition(line: pos.line, column: count))
        }
    }

    /// 回车：保持当前行的前导缩进；编程语言里在 { [ ( 之后多缩一级
    func insertNewline() {
        var edits: [TextEdit] = []
        for sel in selections {
            let line = file.lineText(at: sel.start.line)
            let prefix = String(line.prefix(sel.start.column))
            var indent = String(prefix.prefix { $0 == " " || $0 == "\t" })
            if isCodeLanguage,
               let last = prefix.trimmingCharacters(in: .whitespaces).last,
               "{[(".contains(last) {
                indent += indentStyle.unit
            }
            edits.append(TextEdit(start: sel.start, end: sel.end, text: "\n" + indent))
        }
        commitEdits(edits, kind: .newline)
    }

    // MARK: 缩进与注释（方案 5.3）

    /// 选区覆盖的行号（升序去重）。多行选区的末端若落在行首（列 0），不含该行。
    private func selectedLines() -> [Int] {
        var set = Set<Int>()
        for sel in selections {
            var last = sel.end.line
            if !sel.isEmpty, sel.end.column == 0, sel.end.line > sel.start.line { last -= 1 }
            for l in sel.start.line...max(sel.start.line, last) { set.insert(l) }
        }
        return set.sorted()
    }

    /// 相邻行合并成块 [(首行, 末行)]
    private func lineGroups() -> [(first: Int, last: Int)] {
        var groups: [(first: Int, last: Int)] = []
        for l in selectedLines() {
            if let g = groups.last, g.last + 1 == l { groups[groups.count - 1].last = l }
            else { groups.append((l, l)) }
        }
        return groups
    }

    /// 把位置映射到编辑之后，保持每个选区的锚点和头部
    private func remapSelections(through edits: [TextEdit]) -> [Selection] {
        selections.map { sel in
            Selection(anchor: mapPosition(sel.anchor, through: edits), head: mapPosition(sel.head, through: edits))
        }
    }

    /// Tab：单行 / 无选区时插入到下一个制表位；存在多行选区时整行缩进
    func indent() {
        if selections.contains(where: { $0.start.line != $0.end.line }) {
            indentLines()
            return
        }
        let style = indentStyle
        let edits = selections.map { sel -> TextEdit in
            let text: String
            if style.useSpaces {
                let width = max(1, style.width)
                text = String(repeating: " ", count: width - (sel.start.column % width))
            } else {
                text = "\t"
            }
            return TextEdit(start: sel.start, end: sel.end, text: text)
        }
        commitEdits(edits, kind: .other)
    }

    private func indentLines() {
        let unit = indentStyle.unit
        var edits: [TextEdit] = []
        for l in selectedLines() where lineLength(l) > 0 {     // 空行不缩进
            edits.append(TextEdit(start: CursorPosition(line: l, column: 0),
                                  end: CursorPosition(line: l, column: 0), text: unit))
        }
        guard !edits.isEmpty else { return }
        let remapped = remapSelections(through: edits)
        commitEdits(edits, kind: .other, selectionsAfter: { _ in remapped })
    }

    /// ⇧Tab：每行删除行首最多一级缩进（一个 Tab 或至多 width 个空格）
    func outdent() {
        let width = max(1, indentStyle.width)
        var edits: [TextEdit] = []
        for l in selectedLines() {
            let text = file.lineText(at: l)
            var remove = 0
            if text.first == "\t" {
                remove = 1
            } else {
                for ch in text.prefix(width) { if ch == " " { remove += 1 } else { break } }
            }
            if remove > 0 {
                edits.append(TextEdit(start: CursorPosition(line: l, column: 0),
                                      end: CursorPosition(line: l, column: remove), text: ""))
            }
        }
        guard !edits.isEmpty else { return }
        let remapped = remapSelections(through: edits)
        commitEdits(edits, kind: .other, selectionsAfter: { _ in remapped })
    }

    /// ⌘/：切换行注释（无行注释的语言使用块注释逐行包裹）
    func toggleComment() {
        guard let syntax = LanguageTable.comment(forExtension: fileExtension) else {
            status = "该文件类型没有注释语法"
            return
        }
        func leadingWhitespace(_ s: String) -> Int { s.prefix { $0 == " " || $0 == "\t" }.count }
        let lines = selectedLines()
        let texts = lines.map { file.lineText(at: $0) }
        let nonBlank = lines.indices.filter { !texts[$0].trimmingCharacters(in: .whitespaces).isEmpty }
        guard !nonBlank.isEmpty else { return }

        var edits: [TextEdit] = []
        if let token = syntax.line {
            let allCommented = nonBlank.allSatisfy { texts[$0].dropFirst(leadingWhitespace(texts[$0])).hasPrefix(token) }
            if allCommented {
                for i in nonBlank {
                    let ws = leadingWhitespace(texts[i])
                    let afterToken = texts[i].dropFirst(ws + token.count)
                    let extra = afterToken.first == " " ? 1 : 0
                    edits.append(TextEdit(start: CursorPosition(line: lines[i], column: ws),
                                          end: CursorPosition(line: lines[i], column: ws + token.count + extra), text: ""))
                }
            } else {
                let minIndent = nonBlank.map { leadingWhitespace(texts[$0]) }.min() ?? 0
                for i in nonBlank {
                    let p = CursorPosition(line: lines[i], column: minIndent)
                    edits.append(TextEdit(start: p, end: p, text: token + " "))
                }
            }
        } else if let bs = syntax.blockStart, let be = syntax.blockEnd {
            let allWrapped = nonBlank.allSatisfy {
                let t = texts[$0].trimmingCharacters(in: .whitespaces)
                return t.hasPrefix(bs) && t.hasSuffix(be) && t.count >= bs.count + be.count
            }
            for i in nonBlank {
                let text = texts[i]
                let ws = leadingWhitespace(text)
                let trimmedEnd = TextTransforms.trimTrailingWhitespace(text).count
                if allWrapped {
                    let afterStart = text.dropFirst(ws + bs.count)
                    let extraStart = afterStart.first == " " ? 1 : 0
                    let beforeEnd = Array(text.prefix(trimmedEnd - be.count))
                    let extraEnd = (beforeEnd.last == " " && beforeEnd.count > ws + bs.count + extraStart) ? 1 : 0
                    edits.append(TextEdit(start: CursorPosition(line: lines[i], column: ws),
                                          end: CursorPosition(line: lines[i], column: ws + bs.count + extraStart), text: ""))
                    edits.append(TextEdit(start: CursorPosition(line: lines[i], column: trimmedEnd - be.count - extraEnd),
                                          end: CursorPosition(line: lines[i], column: trimmedEnd), text: ""))
                } else {
                    let s = CursorPosition(line: lines[i], column: ws)
                    let e = CursorPosition(line: lines[i], column: trimmedEnd)
                    edits.append(TextEdit(start: s, end: s, text: bs + " "))
                    edits.append(TextEdit(start: e, end: e, text: " " + be))
                }
            }
        }
        guard !edits.isEmpty else { return }
        let remapped = remapSelections(through: edits)
        commitEdits(edits, kind: .other, selectionsAfter: { _ in remapped })
    }

    // MARK: 行操作（作用于所有选区覆盖的行）

    /// ⌘⇧D：在每块选中行的下方复制一份，选区随之移到副本上
    func duplicateLine() {
        let groups = lineGroups()
        var edits: [TextEdit] = []
        for g in groups {
            let block = (g.first...g.last).map { file.lineText(at: $0) }
            let p = CursorPosition(line: g.last, column: lineLength(g.last))
            edits.append(TextEdit(start: p, end: p, text: "\n" + block.joined(separator: "\n")))
        }
        let sizes = groups.map { $0.last - $0.first + 1 }
        let shifted = selections.map { sel -> Selection in
            func shift(_ p: CursorPosition) -> CursorPosition {
                var add = 0
                for (k, g) in groups.enumerated() {
                    if p.line > g.last { add += sizes[k] }
                    else if p.line >= g.first { add += sizes[k]; break }
                }
                return CursorPosition(line: p.line + add, column: p.column)
            }
            return Selection(anchor: shift(sel.anchor), head: shift(sel.head))
        }
        commitEdits(edits, kind: .other, selectionsAfter: { _ in shifted })
    }

    /// ⌃⇧K：删除选中的行
    func deleteLines() {
        let groups = lineGroups()
        let total = file.lineCount
        var edits: [TextEdit] = []
        var removedBefore = 0
        var carets: [CursorPosition] = []
        var removedTotal = 0
        for g in groups { removedTotal += g.last - g.first + 1 }
        let remaining = max(1, total - removedTotal)
        for g in groups {
            if g.last + 1 < total {
                edits.append(TextEdit(start: CursorPosition(line: g.first, column: 0),
                                      end: CursorPosition(line: g.last + 1, column: 0), text: ""))
            } else if g.first > 0 {
                edits.append(TextEdit(start: CursorPosition(line: g.first - 1, column: lineLength(g.first - 1)),
                                      end: CursorPosition(line: g.last, column: lineLength(g.last)), text: ""))
            } else {
                edits.append(TextEdit(start: CursorPosition(line: 0, column: 0),
                                      end: CursorPosition(line: g.last, column: lineLength(g.last)), text: ""))
            }
            carets.append(CursorPosition(line: min(g.first - removedBefore, remaining - 1), column: 0))
            removedBefore += g.last - g.first + 1
        }
        commitEdits(edits, kind: .other, selectionsAfter: { _ in carets.map { Selection(caret: $0) } })
    }

    /// ⌘J：合并行。选区跨多行则合并其中所有行；去掉下一行的前导空白，合并处补一个空格
    /// （上一行末尾已是空白、或任一侧为空时不补）。
    func joinLine() {
        var edits: [TextEdit] = []
        var seen = Set<Int>()
        for sel in selections {
            let first = sel.start.line
            let last = (sel.start.line == sel.end.line) ? first + 1 : sel.end.line
            guard last > first else { continue }
            for l in first..<last where l + 1 < file.lineCount && seen.insert(l).inserted {
                let cur = file.lineText(at: l)
                let next = file.lineText(at: l + 1)
                let ws = next.prefix { $0 == " " || $0 == "\t" }.count
                let rest = next.dropFirst(ws)
                let needSpace = !cur.isEmpty && !rest.isEmpty && cur.last != " " && cur.last != "\t"
                edits.append(TextEdit(start: CursorPosition(line: l, column: cur.count),
                                      end: CursorPosition(line: l + 1, column: ws),
                                      text: needSpace ? " " : "",
                                      caretBack: needSpace ? 1 : 0))
            }
        }
        commitEdits(edits, kind: .other)
    }

    func moveLineUp() { moveLines(by: -1) }
    func moveLineDown() { moveLines(by: 1) }

    /// ⌥↑ / ⌥↓：选中的整块行整体上下移，选区随之移动
    private func moveLines(by delta: Int) {
        let groups = lineGroups()
        guard let firstGroup = groups.first, let lastGroup = groups.last else { return }
        let total = file.lineCount
        if delta < 0 && firstGroup.first == 0 { return }
        if delta > 0 && lastGroup.last >= total - 1 { return }
        let lo = max(0, firstGroup.first - (delta < 0 ? 1 : 0))
        let hi = min(total - 1, lastGroup.last + (delta > 0 ? 1 : 0))
        guard hi - lo <= 5000 else { status = "选区跨度过大，无法移动"; return }

        var lines = (lo...hi).map { file.lineText(at: $0) }
        // 每个块独立与相邻行交换；按移动方向的反方向处理，避免相互干扰
        let ordered = delta > 0 ? Array(groups.reversed()) : groups
        for g in ordered {
            let a = g.first - lo, b = g.last - lo
            if delta < 0 {
                let moved = lines.remove(at: a - 1)
                lines.insert(moved, at: b)
            } else {
                let moved = lines.remove(at: b + 1)
                lines.insert(moved, at: a)
            }
        }
        let shifted = selections.map {
            Selection(anchor: CursorPosition(line: $0.anchor.line + delta, column: $0.anchor.column),
                      head: CursorPosition(line: $0.head.line + delta, column: $0.head.column))
        }
        replaceLineBlock(lo..<(hi + 1), with: lines, kind: .other, selectionsAfter: shifted)
    }

    /// ⌘⏎ / ⌘⇧⏎：在每个选区所在行的下方 / 上方插入空行并保持缩进
    func insertLineBelow() { insertBlankLine(below: true) }
    func insertLineAbove() { insertBlankLine(below: false) }

    private func insertBlankLine(below: Bool) {
        var edits: [TextEdit] = []
        var seen = Set<Int>()
        for sel in selections {
            let line = below ? sel.end.line : sel.start.line
            guard seen.insert(line).inserted else { continue }
            let text = file.lineText(at: line)
            let indent = String(text.prefix { $0 == " " || $0 == "\t" })
            if below {
                let p = CursorPosition(line: line, column: text.count)
                edits.append(TextEdit(start: p, end: p, text: "\n" + indent))
            } else {
                let p = CursorPosition(line: line, column: 0)
                edits.append(TextEdit(start: p, end: p, text: indent + "\n"))
            }
        }
        if below {
            commitEdits(edits, kind: .newline)
        } else {
            // 在上方插入：光标回到新插入的空行末尾（缩进之后）
            commitEdits(edits, kind: .newline, selectionsAfter: { carets in
                carets.map { c in
                    let indentLen = edits.first.map { $0.text.count - 1 } ?? 0
                    return Selection(caret: CursorPosition(line: c.line - 1, column: max(0, indentLen)))
                }
            })
        }
    }

    /// 清除行尾空白：有选区时作用于选区所在行，否则作用于全文
    func trimTrailingWhitespace() {
        let range: Range<Int>
        if hasSelection {
            let lines = selectedLines()
            guard let f = lines.first, let l = lines.last else { return }
            range = f..<(l + 1)
        } else {
            range = 0..<file.lineCount
        }
        var steps: [EditAction.Step] = []
        for l in range {
            let before = file.lineText(at: l)
            let after = TextTransforms.trimTrailingWhitespace(before)
            if after != before { steps.append(.init(kind: .replaceLine(line: l, before: before, after: after))) }
        }
        guard !steps.isEmpty else { status = "没有可清除的行尾空白"; return }
        commit(EditAction(steps: steps, cursorsBefore: cursors, cursorsAfter: cursors, kind: .other,
                          selectionsBefore: selections, selectionsAfter: selections),
               statusMessage: "已清除 \(steps.count) 行的行尾空白")
    }

    /// 对选区所在行（无多行选区时为全文）应用整行变换：排序、去重、去空行、大小写等
    func applyLineTransform(_ transform: ([String]) -> [String], name: String) {
        let range: Range<Int>
        let lines = selectedLines()
        if hasSelection, let f = lines.first, let l = lines.last, l > f {
            range = f..<(l + 1)
        } else {
            range = 0..<file.lineCount
        }
        let old = range.map { file.lineText(at: $0) }
        let new = transform(old)
        guard new != old else { status = "\(name)：内容没有变化"; return }
        let maxLine = max(0, new.count - 1 + range.lowerBound)
        let after = selections.map { sel -> Selection in
            Selection(caret: CursorPosition(line: min(sel.head.line, maxLine), column: 0))
        }
        replaceLineBlock(range, with: new, kind: .other, selectionsAfter: after, statusMessage: "\(name)完成")
    }

    // MARK: 光标移动（方案 5.2）

    /// 光标落在血缘胶囊内部时吸附到胶囊边界（胶囊是列号敏感的原子单元）
    private func snapColumn(_ column: Int, in text: String, towardsStart: Bool) -> Int {
        guard LineageAnchor.hasAnchor(text),
              let span = LineageAnchor.spans(in: text).first(where: { $0.start < column && column < $0.end })
        else { return column }
        return towardsStart ? span.start : span.end
    }

    /// 让主光标所在行进入可视范围
    private func revealPrimaryHead() {
        guard let head = selections.first?.head else { return }
        let visible = max(4, pageLines)
        if head.line < scrollLine {
            scroll(to: head.line)
        } else if head.line > scrollLine + visible - 3 {
            scroll(to: max(0, head.line - visible + 4))
        }
    }

    private func moveEach(extend: Bool,
                          _ transform: (Selection) -> (head: CursorPosition, preferred: Int?)) {
        let next = selections.map { sel -> Selection in
            let r = transform(sel)
            return Selection(anchor: extend ? sel.anchor : r.head, head: r.head, preferredColumn: r.preferred)
        }
        setSelections(next)
        revealPrimaryHead()
    }

    func move(_ direction: MoveDirection, extend: Bool = false) {
        let last = file.lineCount - 1
        moveEach(extend: extend) { sel in
            let head = sel.head
            switch direction {
            case .up, .down:
                let up = (direction == .up)
                if (up && head.line == 0) || (!up && head.line >= last) {
                    // 到顶 / 到底后再按：移到文首 / 文末
                    return (CursorPosition(line: head.line, column: up ? 0 : lineLength(head.line)), nil)
                }
                let want = sel.preferredColumn ?? head.column
                let line = up ? head.line - 1 : head.line + 1
                return (CursorPosition(line: line, column: min(want, lineLength(line))), want)
            case .left:
                if !extend, !sel.isEmpty { return (sel.start, nil) }
                if head.column > 0 {
                    let text = file.lineText(at: head.line)
                    let col = snapColumn(min(head.column, text.count) - 1, in: text, towardsStart: true)
                    return (CursorPosition(line: head.line, column: col), nil)
                }
                if head.line > 0 {
                    return (CursorPosition(line: head.line - 1, column: lineLength(head.line - 1)), nil)
                }
                return (head, nil)
            case .right:
                if !extend, !sel.isEmpty { return (sel.end, nil) }
                let text = file.lineText(at: head.line)
                if head.column < text.count {
                    let col = snapColumn(head.column + 1, in: text, towardsStart: false)
                    return (CursorPosition(line: head.line, column: col), nil)
                }
                if head.line < last { return (CursorPosition(line: head.line + 1, column: 0), nil) }
                return (head, nil)
            }
        }
    }

    func moveExtend(_ direction: MoveDirection) { move(direction, extend: true) }

    func moveToLineStart(extend: Bool = false) {
        moveEach(extend: extend) { sel in (CursorPosition(line: sel.head.line, column: 0), nil) }
    }

    func moveToLineEnd(extend: Bool = false) {
        moveEach(extend: extend) { sel in
            (CursorPosition(line: sel.head.line, column: lineLength(sel.head.line)), nil)
        }
    }

    /// ⌥← / ⌥→：按词移动（中日韩由 CFStringTokenizer 分词）
    func moveWord(left: Bool, extend: Bool = false) {
        let last = file.lineCount - 1
        moveEach(extend: extend) { sel in
            let head = sel.head
            let text = file.lineText(at: head.line)
            if left {
                if head.column == 0 {
                    if head.line > 0 { return (CursorPosition(line: head.line - 1, column: lineLength(head.line - 1)), nil) }
                    return (head, nil)
                }
                let col = snapColumn(TextBoundaries.previousWordStart(in: text, from: head.column), in: text, towardsStart: true)
                return (CursorPosition(line: head.line, column: col), nil)
            }
            if head.column >= text.count {
                if head.line < last { return (CursorPosition(line: head.line + 1, column: 0), nil) }
                return (head, nil)
            }
            let col = snapColumn(TextBoundaries.nextWordEnd(in: text, from: head.column), in: text, towardsStart: false)
            return (CursorPosition(line: head.line, column: col), nil)
        }
    }

    func moveToDocumentStart(extend: Bool = false) {
        let target = CursorPosition(line: 0, column: 0)
        setSelections([Selection(anchor: extend ? (selections.first?.anchor ?? target) : target, head: target)])
        revealPrimaryHead()
    }

    func moveToDocumentEnd(extend: Bool = false) {
        let line = max(0, file.lineCount - 1)
        let target = CursorPosition(line: line, column: lineLength(line))
        setSelections([Selection(anchor: extend ? (selections.first?.anchor ?? target) : target, head: target)])
        revealPrimaryHead()
    }

    /// PgUp / PgDn：按页移动光标（行数由视图写入 pageLines）
    func movePage(up: Bool, extend: Bool = false) {
        let step = max(1, pageLines - 1)
        let last = file.lineCount - 1
        moveEach(extend: extend) { sel in
            let line = up ? max(0, sel.head.line - step) : min(last, sel.head.line + step)
            let want = sel.preferredColumn ?? sel.head.column
            return (CursorPosition(line: line, column: min(want, lineLength(line))), want)
        }
    }

    // MARK: 括号匹配（方案 5.5）

    struct BracketMatch: Equatable {
        var first: CursorPosition
        var second: CursorPosition?      // nil：未配对（绘制为红色）
    }

    /// 向上、向下最多扫描的行数，避免大文件卡顿（初始建议值，待压测确定）
    var bracketScanLimit = 5000

    private static let bracketPairs: [Character: Character] = ["(": ")", "[": "]", "{": "}"]
    private static let closingToOpening: [Character: Character] = [")": "(", "]": "[", "}": "{"]

    func refreshBracketMatch() {
        let found = computeBracketMatch()
        if found != bracketMatch { bracketMatch = found }
    }

    func computeBracketMatch() -> BracketMatch? {
        guard selections.count == 1, let sel = selections.first, sel.isEmpty else { return nil }
        let head = sel.head
        guard head.line < file.lineCount else { return nil }
        let chars = Array(file.lineText(at: head.line))
        var column: Int?
        if head.column < chars.count,
           EditorSession.bracketPairs[chars[head.column]] != nil || EditorSession.closingToOpening[chars[head.column]] != nil {
            column = head.column
        } else if head.column > 0, head.column - 1 < chars.count,
                  EditorSession.bracketPairs[chars[head.column - 1]] != nil
                    || EditorSession.closingToOpening[chars[head.column - 1]] != nil {
            column = head.column - 1
        }
        guard let col = column else { return nil }
        let here = CursorPosition(line: head.line, column: col)
        let ch = chars[col]

        if let close = EditorSession.bracketPairs[ch] {
            // 向后找配对的右括号
            var depth = 0
            let lastLine = min(file.lineCount - 1, head.line + bracketScanLimit)
            for line in head.line...lastLine {
                let text = line == head.line ? chars : Array(file.lineText(at: line))
                var i = line == head.line ? col : 0
                while i < text.count {
                    if text[i] == ch { depth += 1 }
                    else if text[i] == close {
                        depth -= 1
                        if depth == 0 { return BracketMatch(first: here, second: CursorPosition(line: line, column: i)) }
                    }
                    i += 1
                }
            }
            return lastLine >= file.lineCount - 1 ? BracketMatch(first: here, second: nil) : nil
        }
        guard let open = EditorSession.closingToOpening[ch] else { return nil }
        var depth = 0
        let firstLine = max(0, head.line - bracketScanLimit)
        for line in stride(from: head.line, through: firstLine, by: -1) {
            let text = line == head.line ? chars : Array(file.lineText(at: line))
            var i = line == head.line ? col : text.count - 1
            while i >= 0 {
                if text[i] == ch { depth += 1 }
                else if text[i] == open {
                    depth -= 1
                    if depth == 0 { return BracketMatch(first: CursorPosition(line: line, column: i), second: here) }
                }
                i -= 1
            }
        }
        return firstLine == 0 ? BracketMatch(first: here, second: nil) : nil
    }

    func jump(to line: Int) {
        let clamped = max(0, min(file.lineCount - 1, line))
        setSelections([Selection(caret: CursorPosition(line: clamped, column: 0))])
        scrollAnimated = false
        scrollLine = clamped
        scrollToken += 1
        onDirectScroll?(clamped, false)
        revision += 1
    }

    func scroll(to line: Int, animated: Bool = false) {
        let clamped = max(0, min(file.lineCount - 1, line))
        guard clamped != scrollLine else { return }
        scrollAnimated = animated
        scrollLine = clamped
        scrollToken += 1
        onDirectScroll?(clamped, animated)
    }

    // MARK: 搜索 / 替换（阶段一：单步撤销 + 大替换确认 + 纯文本字面量）

    private func currentSearchGeneration() -> Int {
        asyncStateLock.lock(); defer { asyncStateLock.unlock() }
        return searchGeneration
    }

    private func bumpSearchGeneration() -> Int {
        asyncStateLock.lock(); defer { asyncStateLock.unlock() }
        searchGeneration += 1
        return searchGeneration
    }

    private func makeMatcherReportingError() -> SearchMatcher? {
        do {
            let matcher = try SearchEngine.makeMatcher(query: query, replacement: replacement, options: searchOptions)
            searchError = nil
            return matcher
        } catch {
            searchError = error.localizedDescription
            status = "正则错误：\(error.localizedDescription)"
            return nil
        }
    }

    private func searchPos(_ p: CursorPosition) -> SearchPosition { SearchPosition(line: p.line, column: p.column) }
    private func cursorPos(_ p: SearchPosition) -> CursorPosition { CursorPosition(line: p.line, column: p.column) }

    /// 当前生效的范围限制（仅「在选区内」开启时）
    var activeScope: SearchRange? { searchOptions.inSelection ? searchScope : nil }

    /// 供画布视觉签名使用：搜索词、搜索选项、选区范围或匹配计数变化时立刻触发视口重绘
    var searchHighlightSignature: String {
        let scopeKey = activeScope.map { "\($0.start.line):\($0.start.column)-\($0.end.line):\($0.end.column)" } ?? ""
        let opt = searchOptions
        return "\(query)|\(opt.caseSensitive ? 1 : 0)\(opt.wholeWord ? 1 : 0)\(opt.regex ? 1 : 0)\(opt.inSelection ? 1 : 0)\(opt.multiline ? 1 : 0)|\(scopeKey)|\(matchTotal)|\(currentMatchIndex ?? -1)"
    }

    /// 开关「在选区内查找」：开启时把当前非空选区记为范围
    func setSearchInSelection(_ on: Bool) {
        searchOptions.inSelection = on
        if on {
            if let sel = selections.first(where: { !$0.isEmpty }) {
                searchScope = SearchRange(start: searchPos(sel.start), end: searchPos(sel.end))
            } else if searchScope == nil {
                searchOptions.inSelection = false
                status = "请先选中一段文本再使用「在选区内查找」"
            }
        } else {
            searchScope = nil
        }
        search()
    }

    /// ⌘F / ⌘E：用当前选区（单行）作为查找词
    func useSelectionForSearch() {
        guard let sel = selections.first, !sel.isEmpty, sel.start.line == sel.end.line else { return }
        let line = file.lineText(at: sel.start.line)
        let chars = Array(line)
        guard sel.end.column <= chars.count else { return }
        query = String(chars[sel.start.column..<sel.end.column])
    }

    func search() {
        let generation = bumpSearchGeneration()   // 新搜索使所有旧搜索作废
        guard !query.isEmpty else {
            searchError = nil
            matches = []
            matchTotal = 0
            currentMatchIndex = nil
            isSearching = false
            status = "就绪"
            revision += 1
            return
        }
        guard let matcher = makeMatcherReportingError() else {
            matches = []
            matchTotal = 0
            currentMatchIndex = nil
            isSearching = false
            revision += 1
            return
        }
        let scope = activeScope
        if searchOptions.multiline && file.byteCount > SearchEngine.multilineByteLimit {
            matches = []
            matchTotal = 0
            currentMatchIndex = nil
            status = "文件超过 50 MB，多行模式不可用，请关闭多行"
            revision += 1
            return
        }
        isSearching = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let result = SearchEngine.findAll(in: self.file, matcher: matcher, range: scope,
                                              shouldCancel: { [weak self] in
                                                  self?.currentSearchGeneration() != generation
                                              })
            DispatchQueue.main.async { [weak self] in
                guard let self = self, generation == self.currentSearchGeneration() else { return }
                self.isSearching = false
                if result.cancelled { return }
                self.matches = result.matches
                self.matchTotal = result.total
                self.refreshCurrentMatch()
                if result.total == 0 {
                    self.status = "无匹配"
                } else if result.truncated {
                    self.status = "找到 \(result.total) 处匹配（面板只列出前 \(result.matches.count) 条）"
                } else {
                    self.status = "找到 \(result.total) 处匹配"
                }
                self.revision += 1
            }
        }
    }

    /// 选区恰好等于某个匹配时，记录其序号（用于「第 x / N 个」与当前匹配高亮）
    func refreshCurrentMatch() {
        guard let sel = selections.first, !sel.isEmpty, selections.count == 1 else {
            currentMatchIndex = nil
            return
        }
        let s = searchPos(sel.start), e = searchPos(sel.end)
        currentMatchIndex = matches.firstIndex(where: { $0.start == s && $0.end == e })
    }

    /// 选中某个匹配并滚动到可见
    func select(match: SearchMatch) {
        setSelections([Selection(anchor: cursorPos(match.start), head: cursorPos(match.end))])
        scrollAnimated = false
        scrollLine = max(0, match.start.line - 3)
        scrollToken += 1
        onDirectScroll?(scrollLine, false)
        refreshCurrentMatch()
        revision += 1
    }

    /// ⌘G / ⌘⇧G / Enter / ⇧Enter：从当前选区之后（之前）查找下一处（上一处）
    func findNext(forward: Bool = true) {
        guard !query.isEmpty, let matcher = makeMatcherReportingError() else { revision += 1; return }
        let sel = selections.first ?? Selection(caret: CursorPosition(line: 0, column: 0))
        let from = searchPos(forward ? sel.end : sel.start)
        if let match = SearchEngine.nextMatch(in: file, matcher: matcher, from: from,
                                              forward: forward, range: activeScope) {
            select(match: match)
            if let i = currentMatchIndex { status = "第 \(i + 1) / \(matchTotal) 个" }
            else { status = "已定位到匹配" }
        } else {
            status = "无匹配"
            revision += 1
        }
    }

    /// 替换当前匹配并跳到下一个。当前没有选中匹配时，先定位到下一个（不替换）。
    func replaceCurrent() {
        guard !query.isEmpty, let matcher = makeMatcherReportingError() else { revision += 1; return }
        guard let sel = selections.first, !sel.isEmpty, selections.count == 1,
              let match = SearchEngine.nextMatch(in: file, matcher: matcher, from: searchPos(sel.start),
                                                 forward: true, range: activeScope),
              match.start == searchPos(sel.start), match.end == searchPos(sel.end),
              let edit = SearchEngine.replacementEdit(for: match, in: file, matcher: matcher) else {
            findNext(forward: true)
            return
        }
        commitEdits([TextEdit(start: cursorPos(edit.start), end: cursorPos(edit.end), text: edit.text)],
                    kind: .replaceAll, statusMessage: "已替换 1 处")
        // 范围随替换后长度变化而失效，保守起见重新搜索；光标停在替换文本末尾，随后找下一个
        if searchOptions.inSelection { searchOptions.inSelection = false; searchScope = nil }
        findNext(forward: true)
        search()
    }

    // MARK: 全部替换（后台计算 → 主线程一次性 commit）

    private func isReplaceCancelled() -> Bool {
        asyncStateLock.lock(); defer { asyncStateLock.unlock() }
        return replaceCancelled
    }

    private func setReplaceCancelled(_ value: Bool) {
        asyncStateLock.lock(); defer { asyncStateLock.unlock() }
        replaceCancelled = value
    }

    func cancelReplace() {
        guard isReplacing else { return }
        setReplaceCancelled(true)
        status = "正在取消替换…"
    }

    /// 界面入口：变更计划在后台线程计算，期间界面保持响应；
    /// 计算完成后若文档内容已变化则放弃本次替换（避免把过期计划套到新内容上）。
    func replaceAll(confirmLargeChange: ((Int) -> Bool)? = nil) {
        guard !isReplacing, !query.isEmpty else { return }
        guard let matcher = makeMatcherReportingError() else { revision += 1; return }
        let scope = activeScope
        let startRevision = contentRevision

        setReplaceCancelled(false)
        isReplacing = true
        replaceProgress = 0
        status = "正在计算替换…"

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let cancel: () -> Bool = { [weak self] in self?.isReplaceCancelled() ?? true }
            var linePlan: ReplaceAllPlan?
            var rangePlan: RangePlan?
            if matcher.options.multiline {
                rangePlan = SearchEngine.planReplaceRanges(in: self.file, matcher: matcher, range: scope,
                                                           shouldCancel: cancel)
            } else {
                linePlan = SearchEngine.planReplaceLines(in: self.file, matcher: matcher, range: scope,
                                                         shouldCancel: cancel,
                                                         progress: { [weak self] p in
                                                             DispatchQueue.main.async { self?.replaceProgress = p }
                                                         })
            }
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.isReplacing = false
                self.replaceProgress = nil
                let cancelled = (linePlan?.cancelled ?? false) || (rangePlan?.cancelled ?? false)
                if cancelled {
                    self.status = "已取消替换，文档未被修改"
                } else if self.contentRevision != startRevision {
                    self.status = "文档在替换计算期间已变化，已放弃本次替换，请重试"
                } else if let plan = linePlan {
                    self.applyReplacePlan(plan, confirmLargeChange: confirmLargeChange)
                } else if let plan = rangePlan {
                    self.applyRangePlan(plan, confirmLargeChange: confirmLargeChange)
                }
                self.revision += 1
                self.onReplaceFinished?()
            }
        }
    }

    /// 同步版本（测试与脚本使用，不会弹出后台状态）
    func replaceAllSynchronously(confirmLargeChange: ((Int) -> Bool)? = nil) {
        guard !query.isEmpty, let matcher = makeMatcherReportingError() else { return }
        if matcher.options.multiline {
            applyRangePlan(SearchEngine.planReplaceRanges(in: file, matcher: matcher, range: activeScope),
                           confirmLargeChange: confirmLargeChange)
        } else {
            applyReplacePlan(SearchEngine.planReplaceLines(in: file, matcher: matcher, range: activeScope),
                             confirmLargeChange: confirmLargeChange)
        }
    }

    /// 匹配数超过该值时，全部替换前先确认
    var replaceConfirmMatchThreshold = 1000

    /// 有 handler 时同步询问（测试 / 脚本）；否则弹统一对话框，用户确认后在 proceed 中提交。
    /// 提交前会校验文档内容未变化。
    private func requestReplaceConfirmation(matchCount: Int, lineCount: Int, willClearUndo: Bool,
                                            handler: ((Int) -> Bool)?,
                                            proceed: @escaping () -> Void) {
        if let handler = handler {
            if handler(willClearUndo ? lineCount : matchCount) { proceed() }
            return
        }
        let startRevision = contentRevision
        let guarded: () -> Void = { [weak self] in
            guard let self = self else { return }
            guard self.contentRevision == startRevision else {
                self.status = "文档已变化，已放弃本次替换，请重试"
                self.revision += 1
                return
            }
            proceed()
        }
        presentReplaceConfirmation(matchCount: matchCount, lineCount: lineCount, willClearUndo: willClearUndo,
                                   query: query, replacement: replacement, proceed: guarded)
    }

    private func presentReplaceConfirmation(matchCount: Int, lineCount: Int, willClearUndo: Bool,
                                            query: String, replacement: String,
                                            proceed: @escaping () -> Void) {
        let spec = DialogSpec.replaceConfirm(
            matchCount: matchCount, lineCount: lineCount, query: query, replacement: replacement,
            willClearUndo: willClearUndo, undoLineThreshold: replaceAllUndoLineThreshold,
            cancel: { [weak self] in
                self?.status = "已取消替换，文档未被修改"
                self?.revision += 1
            },
            saveCopy: { [weak self] in
                guard let self = self else { return }
                self.saveCopyBeforeReplace()
                self.presentReplaceConfirmation(matchCount: matchCount, lineCount: lineCount,
                                                willClearUndo: willClearUndo, query: query,
                                                replacement: replacement, proceed: proceed)
            },
            proceed: proceed)
        presentDialog(spec)
    }

    /// 把当前内容另存为副本（不改变会话的文件指向）
    private func saveCopyBeforeReplace() {
        let suggested = "副本-" + title
        let picked = (saveAsPanelHandler ?? { EditorSession.runSavePanel(suggested: suggested) })()
        guard let url = picked else { return }
        do {
            let fellBack = try file.writeDraft(to: url)
            status = "已另存副本：\(url.lastPathComponent)" + (fellBack ? "（含无法编码的字符，已改用 UTF-8）" : "")
        } catch {
            status = "另存副本失败：\(error.localizedDescription)"
        }
        revision += 1
    }

    private func applyReplacePlan(_ plan: ReplaceAllPlan, confirmLargeChange: ((Int) -> Bool)?) {
        if let err = plan.error {
            searchError = err
            status = "正则错误：\(err)"
            revision += 1
            return
        }
        searchError = nil
        guard !plan.changes.isEmpty else {
            status = "已替换 0 处"
            return
        }

        let willClearUndo = plan.changes.count > replaceAllUndoLineThreshold
        if willClearUndo || plan.matchCount > replaceConfirmMatchThreshold {
            requestReplaceConfirmation(matchCount: plan.matchCount, lineCount: plan.changes.count,
                                       willClearUndo: willClearUndo, handler: confirmLargeChange) { [weak self] in
                self?.commitReplacePlan(plan, willClearUndo: willClearUndo)
            }
            return
        }
        commitReplacePlan(plan, willClearUndo: willClearUndo)
    }

    private func commitReplacePlan(_ plan: ReplaceAllPlan, willClearUndo: Bool) {
        let steps = plan.changes.map {
            EditAction.Step(kind: .replaceLine(line: $0.line, before: $0.before, after: $0.after))
        }
        let action = EditAction(steps: steps,
                                cursorsBefore: cursors,
                                cursorsAfter: cursors,
                                kind: .replaceAll,
                                selectionsBefore: selections,
                                selectionsAfter: selections)
        commit(action, clearUndo: willClearUndo, statusMessage: "已替换 \(plan.matchCount) 处")
        search()
    }

    private func applyRangePlan(_ plan: RangePlan, confirmLargeChange: ((Int) -> Bool)?) {
        guard !plan.edits.isEmpty else {
            status = "已替换 0 处"
            return
        }
        if plan.matchCount > replaceConfirmMatchThreshold {
            requestReplaceConfirmation(matchCount: plan.matchCount, lineCount: plan.matchCount,
                                       willClearUndo: false, handler: confirmLargeChange) { [weak self] in
                self?.commitRangePlan(plan)
            }
            return
        }
        commitRangePlan(plan)
    }

    private func commitRangePlan(_ plan: RangePlan) {
        let edits = plan.edits.map {
            TextEdit(start: cursorPos($0.start), end: cursorPos($0.end), text: $0.text)
        }
        commitEdits(edits, kind: .replaceAll, statusMessage: "已替换 \(plan.matchCount) 处")
        search()
    }

    // MARK: 编码与换行符管理（区分「重新打开」与「转换保存」）

    func reopen(with encoding: TextEncoding, confirmDiscard: (() -> Bool)? = nil) {
        if isDirty {
            let ok: Bool
            if let handler = confirmDiscard {
                ok = handler()
            } else {
                let alert = NSAlert()
                alert.messageText = "按 \(encoding.label) 重新打开？"
                alert.informativeText = "当前文档存在未保存的修改，重新打开将丢弃这些修改。"
                alert.addButton(withTitle: "重新打开")
                alert.addButton(withTitle: "取消")
                ok = (alert.runModal() == .alertFirstButtonReturn)
            }
            guard ok else { return }
        }

        file.reopen(encoding: encoding)
        format = file.format
        encodingWarning = nil
        rebuildHighlight()
        undoStack.removeAll()
        redoStack.removeAll()
        savedDepth = 0
        savedReachable = true
        isDirty = false
        addedLines.removeAll()
        modifiedLines.removeAll()
        setSelections([Selection(caret: CursorPosition(line: 0, column: 0))])
        detectIndent()
        refreshOutline()
        status = "已按 \(format.encodingDisplay) 重新打开"
        recentLayoutDeltas.removeAll()
        contentRevision += 1
        scheduleCharStatsRecount(delay: 0.05)
        revision += 1
    }

    func convertEncoding(to encoding: TextEncoding, hasBOM: Bool) {
        var next = format
        next.encoding = encoding
        next.hasBOM = hasBOM && !encoding.bomBytes.isEmpty
        guard next != format else { return }
        let action = EditAction(
            steps: [.init(kind: .setFormat(before: format, after: next))],
            cursorsBefore: cursors,
            cursorsAfter: cursors,
            kind: .format
        )
        commit(action, statusMessage: "写入编码已设为 \(next.encodingDisplay)（保存后生效）")
    }

    func convertEOL(to eol: LineEnding) {
        var next = format
        next.eol = eol
        next.isMixedEOL = false
        guard next != format else { return }
        let action = EditAction(
            steps: [.init(kind: .setFormat(before: format, after: next))],
            cursorsBefore: cursors,
            cursorsAfter: cursors,
            kind: .format
        )
        commit(action, statusMessage: "换行符已统一为 \(eol.label)")
    }

    /// 将已有行首缩进整体转换为空格或 Tab（一次可撤销的编辑；同时把缩进方式设为目标方式）
    func convertIndentation(toSpaces: Bool) {
        let width = max(1, indentStyle.width)
        guard file.lineCount <= 200_000 else {
            status = "文件过大，未转换缩进（超过 20 万行）"
            return
        }
        var edits: [TextEdit] = []
        for l in 0..<file.lineCount {
            let text = file.lineText(at: l)
            let lead = text.prefix { $0 == " " || $0 == "\t" }
            guard !lead.isEmpty else { continue }
            var cols = 0
            for ch in lead {
                if ch == "\t" { cols = (cols / width + 1) * width } else { cols += 1 }
            }
            let target: String
            if toSpaces {
                target = String(repeating: " ", count: cols)
            } else {
                target = String(repeating: "\t", count: cols / width) + String(repeating: " ", count: cols % width)
            }
            if target != String(lead) {
                edits.append(TextEdit(start: CursorPosition(line: l, column: 0),
                                      end: CursorPosition(line: l, column: lead.count), text: target))
            }
        }
        indentStyle.useSpaces = toSpaces
        guard !edits.isEmpty else {
            status = toSpaces ? "缩进已是空格" : "缩进已是 Tab"
            return
        }
        let remapped = remapSelections(through: edits)
        commitEdits(edits, kind: .other, statusMessage: toSpaces ? "已将缩进转换为空格" : "已将缩进转换为 Tab",
                    selectionsAfter: { _ in remapped })
    }

    // MARK: 保存

    func save() {
        guard !isMedia else { return }
        if !isDiagram, store?.trimTrailingOnSave == true, !file.isReadOnlyIncomplete { trimTrailingWhitespace() }
        if isUntitled || isReadOnlyOnDisk || diskStatus == .deleted {
            if !isUntitled { status = isReadOnlyOnDisk ? "文件不可写，请选择另存为位置" : "原文件已不在磁盘上，请选择另存为位置" }
            guard let url = runInteractiveSavePanel(panelTitle: "保存文件") else { return }
            save(to: url)
        } else {
            save(to: file.url)
        }
    }

    /// 弹出带「保存格式」下拉选框的保存面板：自动按当前语言预填后缀，切换格式时实时更新文件名后缀
    func runInteractiveSavePanel(panelTitle: String = "另存为") -> URL? {
        let defaultExt: String = {
            if isDiagram { return "tfflow" }
            let existingExt = (title as NSString).pathExtension
            if !existingExt.isEmpty { return existingExt }
            return languageSpec.extensions.first ?? "txt"
        }()
        let baseName: String = {
            let ext = (title as NSString).pathExtension
            return ext.isEmpty ? title : (title as NSString).deletingPathExtension
        }()
        let suggested = defaultExt.isEmpty ? baseName : "\(baseName).\(defaultExt)"
        return EditorSession.runSavePanelWithFormat(title: panelTitle, suggested: suggested, defaultExtension: defaultExt)
    }

    /// 保存；失败时统一弹窗（原因 + 重试 / 另存为 / 取消），失败期间标签始终保持「已修改」
    func save(to url: URL) {
        guard !isMedia else { return }
        attemptSave(to: url, forceUTF8: false)
    }

    private func attemptSave(to url: URL, forceUTF8 startUTF8: Bool) {
        var target = url
        var forceUTF8 = startUTF8
        while true {
            do {
                if let diag = diagram {
                    let jsonData = try diag.serializeJSON()
                    try writeAtomicDiagramData(jsonData, to: target)
                    file.updateURL(target)
                    file.reopen(encoding: .utf8)
                    diag.markSaved()
                } else {
                    try file.save(to: target, forceUTF8: forceUTF8)
                }
                completeSaveSuccess()
                return
            } catch {
                let failure = SaveFailure.make(from: error, url: target)
                status = "保存失败：\(failure.summary)"
                revision += 1
                // 注入了同步 handler（测试）：保持原有的同步循环语义
                guard let handler = saveFailureHandler else {
                    presentSaveFailureDialog(failure, target: target, forceUTF8: forceUTF8)
                    return
                }
                switch handler(failure) {
                case .cancel:
                    return
                case .retry:
                    continue
                case .saveAsUTF8:
                    forceUTF8 = true
                case .saveAs:
                    let suggested = target.lastPathComponent
                    let picked = (saveAsPanelHandler ?? { EditorSession.runSavePanel(suggested: suggested) })()
                    if let picked = picked { target = picked }
                }
            }
        }
    }

    private func presentSaveFailureDialog(_ failure: SaveFailure, target: URL, forceUTF8: Bool) {
        var total = 0
        if case .unencodable(let samples) = failure.kind {
            let scanned = file.findUnencodableCharacters(targetEncoding: file.format.encoding, limit: 500)
            total = max(samples.count, scanned.count)
        }
        let spec = DialogSpec.saveFailure(failure, encodingLabel: file.format.encoding.label,
                                          totalUnencodable: total) { [weak self] choice in
            guard let self = self else { return }
            switch choice {
            case .cancel:
                break
            case .retry:
                self.attemptSave(to: target, forceUTF8: forceUTF8)
            case .saveAsUTF8:
                self.attemptSave(to: target, forceUTF8: true)
            case .saveAs:
                let suggested = target.lastPathComponent
                let picked = (self.saveAsPanelHandler ?? { EditorSession.runSavePanel(suggested: suggested) })()
                if let picked = picked {
                    self.attemptSave(to: picked, forceUTF8: forceUTF8)
                } else {
                    self.presentSaveFailureDialog(failure, target: target, forceUTF8: forceUTF8)
                }
            }
        }
        presentDialog(spec)
    }

    static func runSavePanel(suggested: String) -> URL? {
        let ext = (suggested as NSString).pathExtension
        return runSavePanelWithFormat(title: "另存为", suggested: suggested, defaultExtension: ext.isEmpty ? "txt" : ext)
    }

    static func runSavePanelWithFormat(title: String, suggested: String, defaultExtension: String) -> URL? {
        let panel = NSSavePanel()
        panel.title = title
        panel.nameFieldStringValue = suggested
        panel.canCreateDirectories = true
        if let wsPath = UserDefaults.standard.string(forKey: FileTreeStore.workspaceKey),
           FileManager.default.fileExists(atPath: wsPath) {
            panel.directoryURL = URL(fileURLWithPath: wsPath)
        }

        let formats: [(label: String, ext: String)] = [
            ("纯文本 (.txt)", "txt"),
            ("Markdown (.md)", "md"),
            ("JSON (.json)", "json"),
            ("HTML (.html)", "html"),
            ("Swift (.swift)", "swift"),
            ("JavaScript (.js)", "js"),
            ("TypeScript (.ts)", "ts"),
            ("Python (.py)", "py"),
            ("Java (.java)", "java"),
            ("Shell (.sh)", "sh"),
            ("SQL (.sql)", "sql"),
            ("YAML (.yml)", "yml"),
            ("CSS (.css)", "css"),
            ("程序流程图 (.tfflow)", "tfflow"),
            ("无后缀 / 自定义", "")
        ]

        let accessory = SaveFormatAccessoryView(panel: panel, formats: formats, initialExtension: defaultExtension)
        panel.accessoryView = accessory
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func writeAtomicDiagramData(_ data: Data, to target: URL) throws {
        let temp = target.deletingLastPathComponent()
            .appendingPathComponent(".\(target.lastPathComponent).tf-swap-\(UUID().uuidString)")
        try data.write(to: temp, options: .atomic)
        do {
            if FileManager.default.fileExists(atPath: target.path) {
                _ = try FileManager.default.replaceItemAt(target, withItemAt: temp)
            } else {
                try FileManager.default.moveItem(at: temp, to: target)
            }
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
    }

    private func completeSaveSuccess() {
        title = file.url.lastPathComponent
        isUntitled = false
        format = file.format
        encodingWarning = nil
        refreshOutline()
        savedDepth = undoStack.count
        savedReachable = true
        isDirty = false
        addedLines.removeAll()
        modifiedLines.removeAll()
        diskStatus = .inSync
        isReadOnlyOnDisk = false
        recordDiskSnapshot()
        startDiskWatching()
        _ = store?.registerDocument(url: file.url,
                                    lineCount: file.lineCount,
                                    byteCount: file.byteCount)
        scheduleCharStatsRecount(delay: 0.05)
        status = "已保存 · \(file.lineCount) 行 · \(format.encodingDisplay) · \(format.eol.label)"
        revision += 1
    }

    func relocate(to url: URL) {
        file.updateURL(url)
        file.refreshBinaryFileSize()
        title = url.lastPathComponent
        isUntitled = false
        isReadOnlyOnDisk = false
        media?.syncExternalRename(to: url)
        recordDiskSnapshot()
        diskWatcher?.stop()
        diskWatcher = nil
        startDiskWatching()
    }

    /// 用草稿内容打开后，把会话指回原文件并标记为已修改（方案 7.3）。
    /// 记录的磁盘快照与当前不一致时，走与外部修改相同的冲突流程。
    func adoptRecoveredDraft(originalURL: URL, recorded: DiskSnapshot?, untitled: Bool) {
        file.updateURL(originalURL)
        title = originalURL.lastPathComponent
        isUntitled = untitled
        savedReachable = false
        if let diag = diagram {
            diag.markRecoveredDirty()
            isDirty = diag.isDirty
        } else {
            updateDirtyFlag()
        }
        isReadOnlyOnDisk = FileManager.default.fileExists(atPath: originalURL.path)
            && !FileManager.default.isWritableFile(atPath: originalURL.path)
        diskSnapshot = recorded ?? DiskSnapshot.current(of: originalURL)
        status = "已恢复未保存的内容"
        revision += 1
        checkDisk()
    }

    // MARK: 外部修改检测（方案 7.1）

    func recordDiskSnapshot() {
        diskSnapshot = DiskSnapshot.current(of: file.url)
    }

    func startDiskWatching() {
        guard diskWatcher == nil else { return }
        let watcher = DiskWatcher(url: file.url) { [weak self] in self?.checkDisk() }
        diskWatcher = watcher
        watcher.start()
    }

    func stopDiskWatching() {
        diskWatcher?.stop()
        diskWatcher = nil
    }

    /// 文件监听事件、应用重新激活时调用：与上次记录的快照比对
    func checkDisk() {
        let now = DiskSnapshot.current(of: file.url)
        if now == diskSnapshot { return }
        if !now.exists {
            diskSnapshot = now
            if diskStatus != .deleted {
                diskStatus = .deleted
                status = "文件已在磁盘上被删除或移走，保存时将另存为"
                revision += 1
            }
            return
        }
        diskSnapshot = now
        if diskStatus == .deleted { diskStatus = .inSync }   // 文件又出现了
        if isDirty {
            diskStatus = .conflict
            externalConflictHandler?(self)
            revision += 1
        } else {
            reloadFromDisk(silent: true)
        }
    }

    /// 从磁盘重新加载。无未保存修改时保留光标与滚动位置；会清空撤销栈。
    func reloadFromDisk(silent: Bool) {
        if let media = media {
            file.refreshBinaryFileSize()
            media.reloadFromDisk()
            diskStatus = .inSync
            recordDiskSnapshot()
            status = silent ? "媒体文件已更新" : "已重新加载"
            revision += 1
            return
        }
        let previousSelections = selections
        let previousScroll = scrollLine
        file.reopen(encoding: file.format.encoding)
        format = file.format
        if let diag = diagram, let data = try? Data(contentsOf: file.url) {
            diag.reload(from: data)
        }
        encodingWarning = file.isReadOnlyIncomplete ? file.openIssue : nil
        undoStack.removeAll()
        redoStack.removeAll()
        savedDepth = 0
        savedReachable = true
        isDirty = false
        addedLines.removeAll()
        modifiedLines.removeAll()
        diskStatus = .inSync
        recordDiskSnapshot()
        isReadOnlyOnDisk = !FileManager.default.isWritableFile(atPath: file.url.path)
        let lastLine = max(0, file.lineCount - 1)
        let clamped = previousSelections.map { sel -> Selection in
            func clamp(_ p: CursorPosition) -> CursorPosition {
                let line = min(p.line, lastLine)
                return CursorPosition(line: line, column: min(p.column, file.lineText(at: line).count))
            }
            return Selection(anchor: clamp(sel.anchor), head: clamp(sel.head))
        }
        setSelections(clamped.isEmpty ? [Selection(caret: CursorPosition(line: 0, column: 0))] : clamped)
        scrollLine = min(previousScroll, lastLine)
        scrollToken += 1
        detectIndent()
        refreshOutline()
        rebuildHighlight()
        recentLayoutDeltas.removeAll()
        contentRevision += 1
        scheduleCharStatsRecount(delay: 0.05)
        status = silent ? "文件已被外部修改，已自动重新加载" : "已从磁盘重新加载"
        revision += 1
        if !search_isEmptyQuery { search() }
    }

    private var search_isEmptyQuery: Bool { query.isEmpty }

    /// 冲突弹窗里选「保留我的修改」：以后保存会覆盖磁盘上的外部修改
    func keepLocalAfterConflict() {
        diskStatus = .inSync
        status = "已保留你的修改；保存时将覆盖磁盘上的版本"
        revision += 1
    }

    // MARK: 数据血缘

    func insertAnchor(clip: ClipItem) {
        guard let request = completion else { return }
        let cursorsBefore = cursors
        let line = request.line
        let beforeText = file.lineText(at: line)
        var text = beforeText
        let at = index(in: text, column: request.column)
        if at > text.startIndex {
            let before = text.index(before: at)
            if text[before] == "@" { text.remove(at: before) }
        }
        let label = clip.displayTitle.tfTruncate(20) + (clip.userTags.first.map { " #\($0)" } ?? "")
        let anchor = LineageAnchor.make(clipID: clip.id, label: label, source: clip.sourceName)
        let insertAt = index(in: text, column: max(0, request.column - 1))
        text.insert(contentsOf: anchor, at: insertAt)
        let newCursor = [CursorPosition(line: line, column: max(0, request.column - 1) + anchor.count)]
        completion = nil
        store?.bind(clipID: clip.id, to: documentID, type: .reference,
                    line: line, label: label)
        commit(EditAction(steps: [.init(kind: .replaceLine(line: line, before: beforeText, after: text))],
                          cursorsBefore: cursorsBefore, cursorsAfter: newCursor, kind: .paste))
    }

    func pasteClip(_ clip: ClipItem) {
        insert(clip.plain, kind: .paste)
        store?.bind(clipID: clip.id, to: documentID, type: .paste,
                    line: cursors.first?.line ?? 0)
    }

    func insertReference(clip: ClipItem) {
        let label = clip.displayTitle.tfTruncate(20) + (clip.userTags.first.map { " #\($0)" } ?? "")
        insert(LineageAnchor.make(clipID: clip.id, label: label, source: clip.sourceName), kind: .paste)
        store?.bind(clipID: clip.id, to: documentID, type: .reference,
                    line: cursors.first?.line ?? 0, label: label)
    }
}

// MARK: - 文档类型

enum DocumentKind: String, CaseIterable, Identifiable {
    case markdown = "md"
    case plainText = "txt"
    case html = "html"
    case json = "json"
    case flowchart = "tfflow"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .markdown: return "Markdown (.md)"
        case .plainText: return "纯文本 (.txt)"
        case .html: return "HTML (.html)"
        case .json: return "JSON (.json)"
        case .flowchart: return "程序流程图 (.tfflow)"
        }
    }
}

/// NSSavePanel 底部「保存格式」下拉选框：切换格式时自动同步更新文件名后缀
private final class SaveFormatAccessoryView: NSView {
    private weak var panel: NSSavePanel?
    private let formats: [(label: String, ext: String)]
    private let popup: NSPopUpButton

    init(panel: NSSavePanel, formats: [(label: String, ext: String)], initialExtension: String) {
        self.panel = panel
        self.formats = formats
        self.popup = NSPopUpButton(frame: NSRect(x: 84, y: 8, width: 210, height: 26), pullsDown: false)
        super.init(frame: NSRect(x: 0, y: 0, width: 310, height: 42))

        let label = NSTextField(labelWithString: "保存格式：")
        label.frame = NSRect(x: 12, y: 12, width: 70, height: 18)
        label.font = NSFont.systemFont(ofSize: 12)
        addSubview(label)

        for item in formats {
            popup.addItem(withTitle: item.label)
        }
        let lower = initialExtension.lowercased()
        if let idx = formats.firstIndex(where: { $0.ext == lower }) {
            popup.selectItem(at: idx)
        } else {
            popup.selectItem(at: formats.count - 1)
        }
        popup.target = self
        popup.action = #selector(formatChanged(_:))
        addSubview(popup)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func formatChanged(_ sender: NSPopUpButton) {
        guard let panel = panel else { return }
        let idx = sender.indexOfSelectedItem
        guard formats.indices.contains(idx) else { return }
        let ext = formats[idx].ext
        let current = panel.nameFieldStringValue
        let base = (current as NSString).deletingPathExtension
        let stem = base.isEmpty ? "新建文本" : base
        panel.nameFieldStringValue = ext.isEmpty ? stem : "\(stem).\(ext)"
    }
}

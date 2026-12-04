import Foundation
import SwiftUI
import AppKit

// MARK: - 语法高亮配色（Atom One Dark）

struct SyntaxPalette {
    let text: NSColor
    let keyword: NSColor
    let string: NSColor
    let function: NSColor
    let comment: NSColor
    let number: NSColor
    let tag: NSColor

    static let atomOne = SyntaxPalette(
        text: TFNS.dynamic(dark: 0xABB2BF, light: 0x1F2937),
        keyword: TFNS.dynamic(dark: 0xC678DD, light: 0x9333EA),
        string: TFNS.dynamic(dark: 0x98C379, light: 0x15803D),
        function: TFNS.dynamic(dark: 0x61AFEF, light: 0x1D4ED8),
        comment: TFNS.dynamic(dark: 0x7D8696, light: 0x6B7280),
        number: TFNS.dynamic(dark: 0xD19A66, light: 0xB45309),
        tag: TFNS.dynamic(dark: 0xE06C75, light: 0xDC2626)
    )

    static let vsCode = SyntaxPalette(
        text: TFNS.dynamic(dark: 0xD4D4D4, light: 0x1E1E1E),
        keyword: TFNS.dynamic(dark: 0x569CD6, light: 0x0000FF),
        string: TFNS.dynamic(dark: 0xCE9178, light: 0xA31515),
        function: TFNS.dynamic(dark: 0xDCDCAA, light: 0x795E26),
        comment: TFNS.dynamic(dark: 0x6A9955, light: 0x008000),
        number: TFNS.dynamic(dark: 0xB5CEA8, light: 0x098658),
        tag: TFNS.dynamic(dark: 0x569CD6, light: 0x800000)
    )

    static let idea = SyntaxPalette(
        text: TFNS.dynamic(dark: 0xBCBEC4, light: 0x080808),
        keyword: TFNS.dynamic(dark: 0xCF8E6D, light: 0x0033B3),
        string: TFNS.dynamic(dark: 0x6AAB73, light: 0x067D17),
        function: TFNS.dynamic(dark: 0x56A8F5, light: 0x00627A),
        comment: TFNS.dynamic(dark: 0x7A7E85, light: 0x8C8C8C),
        number: TFNS.dynamic(dark: 0x2AACB8, light: 0x1750EB),
        tag: TFNS.dynamic(dark: 0xD5B778, light: 0x0033B3)
    )

    static func palette(for scheme: EditorColorScheme) -> SyntaxPalette {
        switch scheme {
        case .atomOne: return .atomOne
        case .vsCode: return .vsCode
        case .idea: return .idea
        }
    }
}

enum SyntaxColor {
    static let text = SyntaxPalette.atomOne.text
    static let keyword = SyntaxPalette.atomOne.keyword
    static let string = SyntaxPalette.atomOne.string
    static let function = SyntaxPalette.atomOne.function
    static let comment = SyntaxPalette.atomOne.comment
    static let number = SyntaxPalette.atomOne.number
    static let tag = SyntaxPalette.atomOne.tag
}

enum SyntaxRegex {
    static let comment = try! NSRegularExpression(pattern: "//[^\\n]*|/\\*[\\s\\S]*?\\*/")
    static let string = try! NSRegularExpression(pattern: "\"([^\"\\\\]|\\\\.)*\"|'([^'\\\\]|\\\\.)*'|`([^`\\\\]|\\\\.)*`")
    static let number = try! NSRegularExpression(pattern: "\\b\\d+(\\.\\d+)?\\b")
    static let keyword = try! NSRegularExpression(
        pattern: "\\b(const|let|var|function|return|import|from|export|if|else|for|while|do|switch|case|break|continue|new|class|extends|implements|interface|type|public|private|protected|static|async|await|try|catch|throw|finally|def|lambda|enum|struct|namespace|module|require|true|false|null|nil|undefined|this|self|in|of|and|or|not)\\b"
    )
    static let function = try! NSRegularExpression(pattern: "\\b\\w+(?=\\s*\\()")
}

/// 自绘虚拟滚动文本画布：只解码可视区域行，mmap 后端 + 行级覆盖层
/// 支持多光标、Markdown 高亮、血缘锚点 Hover、正则命中高亮、NSTextInputClient（中文输入）
struct LargeTextView: NSViewRepresentable {

    @ObservedObject var session: EditorSession
    @ObservedObject var store: Store
    var fontSize: CGFloat
    var onRightClick: (() -> Void)? = nil
    var onOpenFile: ((URL) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        // 设计稿 no-scrollbar：隐藏滚动条，滚动位置由 Minimap 呈现
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.drawsBackground = true
        scroll.backgroundColor = TFNS.editorBG
        scroll.autohidesScrollers = false
        scroll.contentView.postsBoundsChangedNotifications = true

        let canvas = TextCanvasView()
        canvas.session = session
        canvas.store = store
        canvas.fontSize = fontSize
        canvas.onRightClick = onRightClick
        canvas.onOpenFile = onOpenFile
        canvas.autoresizingMask = [.width]
        scroll.documentView = canvas
        canvas.updateSize()

        context.coordinator.scrollView = scroll
        context.coordinator.canvas = canvas
        context.coordinator.observeScroll(of: scroll)
        // 从画图标签或空白页切换到文本编辑时立即聚焦画布，无需再次点击即可输入
        DispatchQueue.main.async { [weak canvas] in
            guard let canvas, let win = canvas.window, win.isKeyWindow else { return }
            if !(win.firstResponder is NSTextView) {
                win.makeFirstResponder(canvas)
            }
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let canvas = scroll.documentView as? TextCanvasView else { return }
        // 切换文件标签页前，把未上屏的输入法待选文本保留到原文档并结束组合态，避免串入新标签
        let didSwitchSession = (canvas.session?.id != session.id)
        if let previous = canvas.session, previous.id != session.id {
            canvas.commitMarkedTextIfNeeded(into: previous)
        }
        canvas.session = session
        if didSwitchSession {
            DispatchQueue.main.async { [weak canvas] in
                guard let canvas, let win = canvas.window, win.isKeyWindow else { return }
                if !(win.firstResponder is NSTextView) {
                    win.makeFirstResponder(canvas)
                }
            }
        }
        canvas.store = store
        canvas.fontSize = fontSize
        canvas.onRightClick = onRightClick
        canvas.onOpenFile = onOpenFile
        // 不换行时需要横向滚动条；换行时保持设计稿的无滚动条样式
        let wantsHorizontal = !store.wordWrap
        if scroll.hasHorizontalScroller != wantsHorizontal {
            scroll.hasHorizontalScroller = wantsHorizontal
            scroll.autohidesScrollers = true
        }
        canvas.updateSize()
        canvas.ensureCaretVisibleHorizontally()
        canvas.needsDisplay = true
        context.coordinator.canvas = canvas
        context.coordinator.scrollView = scroll
        context.coordinator.syncScroll()
    }

    final class Coordinator {
        weak var scrollView: NSScrollView?
        weak var canvas: TextCanvasView?
        private var lastToken = -1
        private var lastSessionID: String? = nil
        private var scrollObserver: NSObjectProtocol?

        deinit {
            if let observer = scrollObserver { NotificationCenter.default.removeObserver(observer) }
        }

        /// 用户滚动（滚轮 / 触控板）时把顶部可见行同步给会话，让 Minimap 滑块跟随
        func observeScroll(of scroll: NSScrollView) {
            scrollObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scroll.contentView,
                queue: .main
            ) { [weak self] _ in
                guard let self = self, let clip = self.scrollView?.contentView else { return }
                self.canvas?.reportScroll(offsetY: clip.bounds.minY)
            }
        }

        func syncScroll() {
            guard let session = canvas?.session else { return }
            if lastSessionID != session.id {
                // 切换会话：重置滚动标记并回到顶部
                lastSessionID = session.id
                lastToken = -1
                if let clip = scrollView?.contentView {
                    clip.scroll(to: NSPoint(x: clip.bounds.minX, y: 0))
                    scrollView?.reflectScrolledClipView(clip)
                }
            }
            guard session.scrollToken != lastToken else { return }
            lastToken = session.scrollToken
            guard let clip = scrollView?.contentView else { return }
            let y = canvas?.visualY(forDocLine: session.scrollLine) ?? 0
            let target = NSPoint(x: clip.bounds.minX, y: max(0, y - 80))
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.1
                ctx.allowsImplicitAnimation = true
                clip.animator().scroll(to: target)
                scrollView?.reflectScrolledClipView(clip)
            }
        }
    }
}

// MARK: - 画布

final class TextCanvasView: NSView {
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = TFNS.editorBG.cgColor
            enclosingScrollView?.backgroundColor = TFNS.editorBG
        }
        needsDisplay = true
    }


    var session: EditorSession!
    var store: Store!
    var onRightClick: (() -> Void)?
    var onOpenFile: ((URL) -> Void)?

    /// 设计稿：text-[13.5px] leading-relaxed（行高 1.625）
    var fontSize: CGFloat = 13.5 {
        didSet {
            lineHeight = (fontSize * 1.625).rounded()
        }
    }
    var lineHeight: CGFloat = 22
    /// 行号栏宽度（w-12）；关闭行号时为 0
    var gutterWidth: CGFloat { (store?.showLineNumbers ?? true) ? 48 : 0 }
    /// 文本起点 x = 行号栏 48 + pl-1(4) + pl-3(12)
    var gutter: CGFloat { gutterWidth + 16 }
    /// 自动换行开关；关闭后每个文档行只占一个视觉行，画布按最长行加宽并横向滚动
    var wrapEnabled: Bool { store?.wordWrap ?? true }
    /// 不换行时估算的最长行宽度（见 updateLongestLine）
    var longestLineWidth: CGFloat = 0
    var lastEnsuredCaret: CursorPosition?

    // 血缘胶囊悬停 / 气泡
    var hoverPill: (docLine: Int, startCol: Int)?
    var hoverPillRect: NSRect = .zero
    var tooltipView: NSView?
    var pillIconImage: NSImage?
    var cachedNumberFont: NSFont?
    var cachedNumberFontSize: CGFloat = -1
    /// 文本在行内垂直居中的偏移
    var textYOffset: CGFloat = 1
    var markedText: String?
    var dragAnchor: CursorPosition?
    var columnDragAnchor: CursorPosition?

    // 软换行布局
    struct VisualLine {
        let docLine: Int
        let startCol: Int
        let endCol: Int
        let text: String
    }
    var visualLines: [VisualLine] = []
    private var layoutRevision: Int = -1
    private var layoutWidth: CGFloat = -1
    private var layoutMarkedDocLine: Int? = nil
    private var layoutMarkedCol: Int = -1
    private var layoutMarkedText: String = ""

    /// 当前正在进行的输入法待选组合词及其在文档行中的插入列
    var activeMarkedSpan: (docLine: Int, col: Int, text: String)? {
        guard let marked = markedText, !marked.isEmpty,
              let session = session,
              let firstCursor = session.cursors.first else { return nil }
        let lineLen = session.file.lineText(at: firstCursor.line).count
        let col = max(0, min(firstCursor.column, lineLen))
        return (firstCursor.line, col, marked)
    }

    /// 返回用于排版展示的行文本：若该行正处于输入法待选状态，则将待选词临时拼入光标处参与软换行
    private func displayLineText(for docLine: Int) -> String {
        let base = session?.file.lineText(at: docLine) ?? ""
        guard let m = activeMarkedSpan, m.docLine == docLine else { return base }
        let idx = base.index(base.startIndex, offsetBy: min(m.col, base.count))
        return String(base[..<idx]) + m.text + String(base[idx...])
    }
    private var charWidthCache: [Character: CGFloat] = [:]
    private var cachedFont: NSFont?
    private var cachedFontSize: CGFloat = -1
    var isLayouting = false
    private var layoutGeneration = 0
    private var layoutSessionID: String? = nil
    private var blinkTimer: Timer?
    private var resignKeyObserver: NSObjectProtocol?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let obs = resignKeyObserver {
            NotificationCenter.default.removeObserver(obs)
            resignKeyObserver = nil
        }
        if let win = window {
            resignKeyObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification,
                object: win,
                queue: .main
            ) { [weak self] _ in
                self?.commitMarkedTextIfNeeded()
            }
        }
    }

    override func resignFirstResponder() -> Bool {
        commitMarkedTextIfNeeded()
        return super.resignFirstResponder()
    }

    /// 切换标签页、失焦或离开窗口时，将当前待选字符直接保留到原文档并退出输入法组合态
    func commitMarkedTextIfNeeded(into targetSession: EditorSession? = nil) {
        guard let pending = markedText, !pending.isEmpty else {
            if markedText != nil {
                markedText = nil
                inputContext?.discardMarkedText()
            }
            return
        }
        let target = targetSession ?? session
        markedText = nil
        inputContext?.discardMarkedText()
        target?.insert(pending, kind: .paste)
        updateSize()
        needsDisplay = true
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    deinit {
        blinkTimer?.invalidate()
        if let obs = resignKeyObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    private func commonInit() {
        wantsLayer = true
        layer?.backgroundColor = TFNS.editorBG.cgColor
        registerForDraggedTypes([.fileURL])
        // 光标按 animate-pulse（2s 周期，不透明度 1 ↔ 0.5）呼吸；仅重绘光标 / 悬停胶囊所在的小矩形
        blinkTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    /// animate-pulse：0s=1.0 → 1s=0.5 → 2s=1.0
    func cursorAlpha() -> CGFloat {
        let t = ProcessInfo.processInfo.systemUptime.truncatingRemainder(dividingBy: 2.0)
        let phase = 0.5 - 0.5 * cos(2 * Double.pi * t / 2.0)
        return CGFloat(1.0 - 0.5 * phase)
    }

    private func tick() {
        guard let session = session, !isLayouting, !visualLines.isEmpty,
              let window = window, window.isKeyWindow else { return }
        let visible = visibleRect
        let activeMarked = activeMarkedSpan
        for (idx, cursor) in session.cursors.enumerated() {
            let displayCursor = (idx == 0 && activeMarked != nil && activeMarked!.docLine == cursor.line)
                ? CursorPosition(line: cursor.line, column: activeMarked!.col + activeMarked!.text.count)
                : cursor
            let vp = visualPosition(for: displayCursor)
            let rect = NSRect(x: vp.x - 3, y: CGFloat(vp.visualIndex) * lineHeight, width: 8, height: lineHeight)
            if rect.intersects(visible) { setNeedsDisplay(rect) }
        }
        if hoverPill != nil {
            setNeedsDisplay(hoverPillRect.insetBy(dx: -8, dy: -8))
        }
    }

    /// 由 Coordinator 在滚动时回调：记录顶部可见的文档行（供 Minimap 滑块使用）
    func reportScroll(offsetY: CGFloat) {
        guard let session = session, !visualLines.isEmpty else { return }
        let index = max(0, min(visualLines.count - 1, Int(offsetY / lineHeight)))
        let line = visualLines[index].docLine
        DispatchQueue.main.async {
            if session.scrollLine != line { session.scrollLine = line }
        }
    }

    // MARK: 拖拽打开文件

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                         options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.isEmpty ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                         options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { return false }
        for url in urls {
            onOpenFile?(url)
        }
        return true
    }

    func updateSize() {
        refreshLayout()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(frame.size.width - newSize.width) > 0.5
        super.setFrameSize(newSize)
        if widthChanged {
            refreshLayout()
            needsDisplay = true
        }
    }

    override func layout() {
        super.layout()
        refreshLayout()
    }

    private func refreshLayout() {
        guard session != nil else { return }
        rebuildLayoutIfNeeded()
        let available = enclosingScrollView?.contentSize.width ?? frame.width
        let height = CGFloat(max(1, visualLines.count)) * lineHeight + 300
        let contentWidth = wrapEnabled ? 0 : gutter + longestLineWidth + 48
        let target = NSSize(width: max(available, 100, contentWidth), height: height)
        if abs(frame.size.width - target.width) > 1 || abs(frame.size.height - target.height) > 1 {
            setFrameSize(target)
        }
    }

    // MARK: 列坐标换算（基于字体实际测量，与 draw 渲染同字体）

    /// 等宽字体实例（按字号缓存；字号变化时清空字符宽度缓存）
    func monoFont() -> NSFont {
        if let font = cachedFont, cachedFontSize == fontSize { return font }
        let font = TFFont.mono(fontSize)
        cachedFont = font
        cachedFontSize = fontSize
        charWidthCache.removeAll()
        // 行内垂直居中：(行高 - 字体自然行高) / 2
        let natural = ceil(font.ascender - font.descender + font.leading)
        textYOffset = max(0, ((lineHeight - natural) / 2).rounded())
        return font
    }

    /// 行号字体（text-[13px]，比正文小 0.5pt）
    func lineNumberFont() -> NSFont {
        if let font = cachedNumberFont, cachedNumberFontSize == fontSize { return font }
        let font = TFFont.mono(max(9, fontSize - 0.5))
        cachedNumberFont = font
        cachedNumberFontSize = fontSize
        return font
    }

    /// 单字符渲染宽度（缓存，避免每字符一次昂贵的字体测量）
    func charWidth(_ ch: Character) -> CGFloat {
        if let w = charWidthCache[ch] { return w }
        let w = (String(ch) as NSString).size(withAttributes: [.font: monoFont()]).width
        charWidthCache[ch] = w
        return w
    }

    /// 用编辑器字体测量文本实际渲染宽度（逐字符累加缓存宽度，正确处理中英文与字体回退）
    func measureWidth(_ text: String) -> CGFloat {
        var total: CGFloat = 0
        for ch in text { total += charWidth(ch) }
        return total
    }

    // MARK: 行内片段（普通文本 run 与血缘胶囊交替）

    struct Piece {
        let startCol: Int
        let endCol: Int
        let x: CGFloat
        let width: CGFloat
        /// 非 nil 表示这一段是血缘胶囊（整体占一个原子宽度）
        let span: LineageAnchor.Span?
    }

    func pillWidth(_ span: LineageAnchor.Span) -> CGFloat {
        PillMetric.width(title: span.title, tag: span.tag)
    }

    /// 把一行（视觉行）文本拆成 run / 胶囊片段，并给出各自相对行首的 x
    func pieces(of text: String) -> [Piece] {
        let spans = LineageAnchor.spans(in: text)
        let count = text.count
        guard !spans.isEmpty else {
            return [Piece(startCol: 0, endCol: count, x: 0, width: measureWidth(text), span: nil)]
        }
        let chars = Array(text)
        var result: [Piece] = []
        var col = 0
        var x: CGFloat = 0
        for span in spans {
            if span.start > col {
                let w = measureWidth(String(chars[col..<span.start]))
                result.append(Piece(startCol: col, endCol: span.start, x: x, width: w, span: nil))
                x += w
            }
            let pw = pillWidth(span)
            result.append(Piece(startCol: span.start, endCol: span.end, x: x, width: pw, span: span))
            x += pw
            col = span.end
        }
        if col < count {
            let w = measureWidth(String(chars[col..<count]))
            result.append(Piece(startCol: col, endCol: count, x: x, width: w, span: nil))
        }
        return result
    }

    /// 列号 -> x 偏移（相对行首）；光标落在胶囊内部时吸附到胶囊起点
    func xOffset(for column: Int, in text: String) -> CGFloat {
        guard column > 0 else { return 0 }
        let clamped = min(column, text.count)
        guard LineageAnchor.hasAnchor(text) else {
            return measureWidth(String(text.prefix(clamped)))
        }
        var endX: CGFloat = 0
        for piece in pieces(of: text) {
            if clamped <= piece.startCol { return piece.x }
            if clamped >= piece.endCol {
                endX = piece.x + piece.width
                continue
            }
            if piece.span != nil { return piece.x }
            let sub = String(text.dropFirst(piece.startCol).prefix(clamped - piece.startCol))
            return piece.x + measureWidth(sub)
        }
        return endX
    }

    /// x 偏移 -> 列号（普通文本：二分查找最近的字符边界）
    private func plainColumn(forX x: CGFloat, in text: String) -> Int {
        let chars = Array(text)
        guard !chars.isEmpty else { return 0 }
        var low = 0
        var high = chars.count
        while low < high {
            let mid = (low + high + 1) / 2
            if measureWidth(String(chars.prefix(mid))) <= x {
                low = mid
            } else {
                high = mid - 1
            }
        }
        return low
    }

    /// x 偏移 -> 列号；点击胶囊时按左右半区吸附到胶囊起点 / 终点
    func column(forX x: CGFloat, in text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        guard LineageAnchor.hasAnchor(text) else { return plainColumn(forX: x, in: text) }
        for piece in pieces(of: text) where x < piece.x + piece.width {
            if piece.span != nil {
                return x < piece.x + piece.width / 2 ? piece.startCol : piece.endCol
            }
            let sub = String(text.dropFirst(piece.startCol).prefix(piece.endCol - piece.startCol))
            return piece.startCol + plainColumn(forX: x - piece.x, in: sub)
        }
        return text.count
    }

    // MARK: 软换行布局

    /// 可用换行宽度（编辑区宽度 - 行号栏 - 边距）
    private var wrapWidth: CGFloat {
        // 不换行用 -2 作为布局缓存键，真正传给分行函数的是无限宽
        guard wrapEnabled else { return -2 }
        let available = enclosingScrollView?.contentSize.width ?? frame.width
        return max(40, available - gutter - 12)
    }

    /// 不换行时估算最长行宽度：ASCII 按 1 格，CJK 按 2 格（用 utf8 / utf16 长度估计，略偏大）
    func updateLongestLine() {
        guard !wrapEnabled else { longestLineWidth = 0; return }
        let cell = charWidth("0")
        var best = 0
        for vl in visualLines {
            let cells = min(vl.text.utf8.count, vl.text.utf16.count * 2)
            if cells > best { best = cells }
        }
        longestLineWidth = CGFloat(best) * cell
    }

    /// 不换行时光标移出可视区则横向滚动（行首 / 行尾输入、跳转后保证光标可见）
    func ensureCaretVisibleHorizontally() {
        guard !wrapEnabled, let session = session, let caret = session.cursors.first,
              caret != lastEnsuredCaret, !visualLines.isEmpty,
              let clip = enclosingScrollView?.contentView else { return }
        lastEnsuredCaret = caret
        let vp = visualPosition(for: caret)
        let visible = clip.bounds
        var targetX = visible.minX
        if vp.x < visible.minX + gutter + 8 {
            targetX = max(0, vp.x - gutter - 8)
        } else if vp.x > visible.maxX - 24 {
            targetX = vp.x - visible.width + 48
        }
        if abs(targetX - visible.minX) > 0.5 {
            clip.scroll(to: NSPoint(x: targetX, y: visible.minY))
            enclosingScrollView?.reflectScrolledClipView(clip)
        }
    }

    func rebuildLayoutIfNeeded() {
        guard let session = session else { return }
        // 会话切换（切换标签页）：布局缓存对旧会话失效，强制重建并作废旧会话的后台任务
        if layoutSessionID != session.id {
            layoutSessionID = session.id
            layoutWidth = -1
            layoutRevision = -1
            layoutMarkedDocLine = nil
            layoutMarkedCol = -1
            layoutMarkedText = ""
            visualLines.removeAll()
            isLayouting = false
            layoutGeneration += 1
            session.loadProgress = nil
            clearHoverPill()
        }
        let available = enclosingScrollView?.contentSize.width ?? frame.width
        // 首次布局且宽度尚未确定时跳过，等视图完成布局后再构建（避免用 40px 假宽度白跑）
        if available < 100 && layoutWidth < 0 { return }
        let w = wrapWidth
        let layoutMaxWidth: CGFloat = w < 0 ? CGFloat.greatestFiniteMagnitude : w
        let curMarked = activeMarkedSpan
        let markedChanged = (layoutMarkedDocLine != curMarked?.docLine)
            || (layoutMarkedCol != (curMarked?.col ?? -1))
            || (layoutMarkedText != (curMarked?.text ?? ""))

        // 布局宽度与文档 revision 未变时，若仅输入法待选文本变化，局部 O(1) 重排受影响行以支持实时软换行
        if abs(layoutWidth - w) < 1 && layoutRevision == session.revision {
            if markedChanged && !isLayouting && !visualLines.isEmpty {
                var dirtyDocLines: [Int] = []
                if let oldLine = layoutMarkedDocLine { dirtyDocLines.append(oldLine) }
                if let newLine = curMarked?.docLine, !dirtyDocLines.contains(newLine) { dirtyDocLines.append(newLine) }
                layoutMarkedDocLine = curMarked?.docLine
                layoutMarkedCol = curMarked?.col ?? -1
                layoutMarkedText = curMarked?.text ?? ""
                for docLine in dirtyDocLines.sorted(by: >) {
                    relayoutSingleDocLine(docLine, maxWidth: layoutMaxWidth)
                }
                updateLongestLine()
            }
            return
        }
        layoutWidth = w
        layoutRevision = session.revision
        layoutMarkedDocLine = curMarked?.docLine
        layoutMarkedCol = curMarked?.col ?? -1
        layoutMarkedText = curMarked?.text ?? ""
        let totalLines = session.file.lineCount
        if totalLines <= asyncLayoutThreshold {
            buildLayoutSync(maxWidth: layoutMaxWidth, totalLines: totalLines)
        } else {
            startAsyncLayout(maxWidth: layoutMaxWidth, totalLines: totalLines)
        }
    }

    /// 行数超过该阈值时启用后台异步布局并显示进度条
    private let asyncLayoutThreshold = 2000

    /// 同步构建视觉行（小文件）
    private func buildLayoutSync(maxWidth: CGFloat, totalLines: Int) {
        isLayouting = false
        var lines: [VisualLine] = []
        lines.reserveCapacity(totalLines)
        for line in 0..<totalLines {
            lines.append(contentsOf: makeVisualLines(for: displayLineText(for: line),
                                                     docLine: line, maxWidth: maxWidth))
        }
        if lines.isEmpty {
            lines.append(VisualLine(docLine: 0, startCol: 0, endCol: 0, text: ""))
        }
        visualLines = lines
        updateLongestLine()
        session?.loadProgress = nil
    }

    /// 局部重排单个文档行的视觉行（用于输入法待选词增减时的实时软换行，大文件也零卡顿）
    private func relayoutSingleDocLine(_ docLine: Int, maxWidth: CGFloat) {
        guard let session = session, docLine >= 0, docLine < session.file.lineCount else { return }
        let start = lowerBound(ofDocLine: docLine)
        guard start < visualLines.count, visualLines[start].docLine == docLine else { return }
        var end = start
        while end < visualLines.count, visualLines[end].docLine == docLine {
            end += 1
        }
        let replacement = makeVisualLines(for: displayLineText(for: docLine), docLine: docLine, maxWidth: maxWidth)
        visualLines.replaceSubrange(start..<end, with: replacement)
    }

    /// 后台异步构建视觉行（大文件），分批上报进度
    private func startAsyncLayout(maxWidth: CGFloat, totalLines: Int) {
        isLayouting = true
        layoutGeneration += 1
        let generation = layoutGeneration
        let targetSession = session
        _ = monoFont()  // 主线程预热字体缓存，避免跨线程竞争
        targetSession?.loadProgress = 0

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            var lines: [VisualLine] = []
            lines.reserveCapacity(totalLines)
            let batch = 512
            var lastReport = 0
            for line in 0..<totalLines {
                let text = targetSession?.file.lineText(at: line) ?? ""
                lines.append(contentsOf: self.makeVisualLines(for: text, docLine: line, maxWidth: maxWidth))
                if line - lastReport >= batch {
                    lastReport = line
                    let progress = Double(line + 1) / Double(max(1, totalLines))
                    let s = targetSession
                    DispatchQueue.main.async { [weak self] in
                        guard let self = self, self.layoutGeneration == generation else { return }
                        s?.loadProgress = progress
                    }
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.layoutGeneration == generation else { return }
                if lines.isEmpty {
                    lines.append(VisualLine(docLine: 0, startCol: 0, endCol: 0, text: ""))
                }
                self.visualLines = lines
                self.updateLongestLine()
                self.isLayouting = false
                targetSession?.loadProgress = nil
                self.updateSize()
                self.needsDisplay = true
            }
        }
    }

    /// 单行 -> 若干视觉行（软换行）；纯函数，线程安全。
    /// 第一遍用 Swift 优化迭代器 `for ch in text` 快速遍历（避免 Array 拷贝与 String 索引开销），
    /// 只记录换行列号；第二遍仅在换行点做切片。
    private func makeVisualLines(for text: String, docLine: Int, maxWidth: CGFloat) -> [VisualLine] {
        guard !text.isEmpty else {
            return [VisualLine(docLine: docLine, startCol: 0, endCol: 0, text: "")]
        }
        if LineageAnchor.hasAnchor(text) {
            return makeVisualLinesWithAnchors(for: text, docLine: docLine, maxWidth: maxWidth)
        }
        var breakCols: [Int] = []
        var segStartCol = 0
        var col = 0
        var width: CGFloat = 0
        for ch in text {
            let w = charWidth(ch)
            if width + w > maxWidth && col > segStartCol {
                breakCols.append(col)
                segStartCol = col
                width = w
            } else {
                width += w
            }
            col += 1
        }
        if breakCols.isEmpty {
            return [VisualLine(docLine: docLine, startCol: 0, endCol: col, text: text)]
        }
        var result: [VisualLine] = []
        result.reserveCapacity(breakCols.count + 1)
        var prevCol = 0
        var prevIndex = text.startIndex
        for b in breakCols {
            let idx = text.index(text.startIndex, offsetBy: b)
            result.append(VisualLine(docLine: docLine, startCol: prevCol, endCol: b,
                                     text: String(text[prevIndex..<idx])))
            prevCol = b
            prevIndex = idx
        }
        result.append(VisualLine(docLine: docLine, startCol: prevCol, endCol: col,
                                 text: String(text[prevIndex..<text.endIndex])))
        return result
    }

    /// 含血缘胶囊的行：胶囊整体作为不可拆分单元参与换行（宽度 = 胶囊宽度）
    private func makeVisualLinesWithAnchors(for text: String, docLine: Int, maxWidth: CGFloat) -> [VisualLine] {
        let chars = Array(text)
        var spanAt: [Int: LineageAnchor.Span] = [:]
        for span in LineageAnchor.spans(in: text) { spanAt[span.start] = span }

        var breakCols: [Int] = []
        var segStart = 0
        var col = 0
        var width: CGFloat = 0
        while col < chars.count {
            let unitCols: Int
            let w: CGFloat
            if let span = spanAt[col] {
                unitCols = max(1, span.end - span.start)
                w = pillWidth(span)
            } else {
                unitCols = 1
                w = charWidth(chars[col])
            }
            if width + w > maxWidth && col > segStart {
                breakCols.append(col)
                segStart = col
                width = w
            } else {
                width += w
            }
            col += unitCols
        }

        var result: [VisualLine] = []
        var prev = 0
        for b in breakCols {
            result.append(VisualLine(docLine: docLine, startCol: prev, endCol: b,
                                     text: String(chars[prev..<b])))
            prev = b
        }
        result.append(VisualLine(docLine: docLine, startCol: prev, endCol: chars.count,
                                 text: String(chars[prev..<chars.count])))
        return result
    }

    /// visualLines 按 docLine 升序：二分查找第一个 docLine >= line 的视觉行
    private func lowerBound(ofDocLine line: Int) -> Int {
        var lo = 0
        var hi = visualLines.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if visualLines[mid].docLine < line { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// 光标 -> 视觉行序号（column 落在 [startCol, endCol) 区间，行尾归入下一视觉行开头）
    func visualIndexOf(cursor: CursorPosition) -> Int {
        let start = lowerBound(ofDocLine: cursor.line)
        var i = start
        while i < visualLines.count, visualLines[i].docLine == cursor.line {
            let vl = visualLines[i]
            if cursor.column < vl.endCol { return i }
            if cursor.column == vl.endCol {
                if i + 1 < visualLines.count, visualLines[i + 1].docLine == cursor.line {
                    return i + 1
                }
                return i
            }
            i += 1
        }
        if start < visualLines.count, visualLines[start].docLine == cursor.line { return start }
        return 0
    }

    /// 光标 -> 视觉坐标
    func visualPosition(for cursor: CursorPosition) -> (visualIndex: Int, x: CGFloat) {
        let idx = visualIndexOf(cursor: cursor)
        let vl = visualLines[idx]
        let colInLine = max(0, min(cursor.column - vl.startCol, vl.text.count))
        return (idx, gutter + xOffset(for: colInLine, in: vl.text))
    }

    /// 文档行 -> 视觉 y 坐标（用于滚动定位）
    func visualY(forDocLine line: Int) -> CGFloat {
        rebuildLayoutIfNeeded()
        let idx = lowerBound(ofDocLine: line)
        if idx < visualLines.count { return CGFloat(idx) * lineHeight }
        return CGFloat(max(0, visualLines.count - 1)) * lineHeight
    }


    // MARK: NSView 重写入口（实现拆分于 LargeTextView+Drawing.swift 与 LargeTextView+Input.swift）

    override func draw(_ dirtyRect: NSRect) { drawCanvas(dirtyRect) }
    override func rightMouseDown(with event: NSEvent) { handleRightMouseDown(with: event) }
    override func mouseDown(with event: NSEvent) { handleMouseDown(with: event) }
    override func mouseDragged(with event: NSEvent) { handleMouseDragged(with: event) }
    override func mouseUp(with event: NSEvent) { handleMouseUp(with: event) }
    override func updateTrackingAreas() { super.updateTrackingAreas(); rebuildTrackingAreas() }
    override func resetCursorRects() { addCursorRect(visibleRect, cursor: .iBeam) }
    override func mouseExited(with event: NSEvent) { clearHoverPill() }
    override func mouseMoved(with event: NSEvent) { handleMouseMoved(with: event) }
    override func keyDown(with event: NSEvent) { handleKeyDown(with: event) }
    override func doCommand(by selector: Selector) {
        if !handleDoCommand(by: selector) { super.doCommand(by: selector) }
    }
    override func selectAll(_ sender: Any?) { handleSelectAll(sender) }
}

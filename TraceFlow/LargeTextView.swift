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

/// 逻辑行锚定 + 视口按需实时换行虚拟画布（Sublime Text 风格）：
/// - 绝不计算全文件软换行数组，单帧仅对当前屏幕可见的 ~35–60 行按需折行（< 0.2ms）
/// - 拖动窗口或侧边栏分栏条时 60/120fps 像素级实时换行缩进，顶部逻辑行稳固锚定
/// - Minimap 拖动、大文件编辑、光标移动均 O(可视行数) 即时响应，无白屏、无加载弹窗
struct LargeTextView: NSViewRepresentable {

    @ObservedObject var session: EditorSession
    @ObservedObject var store: Store
    var fontSize: CGFloat
    var onRightClick: (() -> Void)? = nil
    var onOpenFile: ((URL) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> TextCanvasView {
        let canvas = TextCanvasView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
        canvas.session = session
        canvas.store = store
        canvas.fontSize = fontSize
        canvas.onRightClick = onRightClick
        canvas.onOpenFile = onOpenFile
        canvas.bindDirectScroll(for: session)
        context.coordinator.canvas = canvas
        context.coordinator.lastSessionID = session.id

        // 从画图标签或空白页切换到文本编辑时立即聚焦画布，无需再次点击即可输入
        DispatchQueue.main.async { [weak canvas] in
            guard let canvas, let win = canvas.window, win.isKeyWindow else { return }
            if !(win.firstResponder is NSTextView) {
                win.makeFirstResponder(canvas)
            }
        }
        return canvas
    }

    func updateNSView(_ canvas: TextCanvasView, context: Context) {
        let didSwitchSession = (canvas.session?.id != session.id)
        if let previous = canvas.session, previous.id != session.id {
            canvas.commitMarkedTextIfNeeded(into: previous)
            previous.onDirectScroll = nil
        }
        canvas.session = session
        canvas.store = store
        canvas.fontSize = fontSize
        canvas.onRightClick = onRightClick
        canvas.onOpenFile = onOpenFile
        canvas.bindDirectScroll(for: session)
        context.coordinator.canvas = canvas

        if didSwitchSession {
            context.coordinator.lastSessionID = session.id
            context.coordinator.lastVisualSignature = ""
            canvas.handleSessionSwitch()
            DispatchQueue.main.async { [weak canvas] in
                guard let canvas, let win = canvas.window, win.isKeyWindow else { return }
                if !(win.firstResponder is NSTextView) {
                    win.makeFirstResponder(canvas)
                }
            }
        }

        canvas.rebuildLayoutIfNeeded()
        canvas.syncProgrammaticScrollIfNeeded()
        canvas.ensureCaretVisibleIfChanged()

        // 打开 Markdown 预览瞬间，立即同步一次当前操作行在编辑器中的视口高度
        if session.showPreview && !context.coordinator.lastPreviewVisible {
            canvas.emitCaretPreviewSync()
        }
        context.coordinator.lastPreviewVisible = session.showPreview

        // 仅在视觉状态真正发生变化时重绘当前视口，避免拖动 Minimap 或无关状态更新导致重复绘制
        let visualSignature = "\(session.id)|\(session.revision)|\(session.contentRevision)|\(session.searchHighlightSignature)|\(fontSize)|\(store.wordWrap)|\(store.showLineNumbers)|\(store.showInvisibles)|\(store.enableSyntaxHighlight)|\(store.editorColorScheme.rawValue)|\(store.appThemeMode.rawValue)"
        if visualSignature != context.coordinator.lastVisualSignature {
            context.coordinator.lastVisualSignature = visualSignature
            canvas.setNeedsDisplay(canvas.bounds)
        }
    }

    final class Coordinator {
        weak var canvas: TextCanvasView?
        var lastSessionID: String = ""
        var lastVisualSignature: String = ""
        var lastPreviewVisible: Bool = false
    }
}

// MARK: - 等宽字体度量快照（按宽度 O(1) 纯 ASCII 切段）

struct MonoMetrics {
    let asciiWidth: CGFloat
    let cjkWidth: CGFloat
    let tabWidth: CGFloat
    let maxAsciiCols: Int
}

// MARK: - 视口固定虚拟画布（逻辑行锚定 + 按需实时换行）

final class TextCanvasView: NSView {
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = TFNS.editorBG.cgColor
        }
        setNeedsDisplay(bounds)
    }

    var session: EditorSession!
    var store: Store!
    var onRightClick: (() -> Void)?
    var onOpenFile: ((URL) -> Void)?

    /// 设计稿：text-[13.5px] leading-relaxed（行高 1.625）
    var fontSize: CGFloat = 13.5 {
        didSet {
            let safeFont = fontSize.isFinite ? max(8, fontSize) : 13.5
            lineHeight = max(12, (safeFont * 1.625).rounded())
        }
    }
    var lineHeight: CGFloat = 22
    /// 行号栏宽度（w-12）；关闭行号时为 0
    var gutterWidth: CGFloat { (store?.showLineNumbers ?? true) ? 48 : 0 }
    /// 文本起点 x = 行号栏 48 + pl-1(4) + pl-3(12)
    var gutter: CGFloat { gutterWidth + 16 }
    /// 自动换行开关；关闭后每行不折行并启用水平滚动
    var wrapEnabled: Bool { store?.wordWrap ?? true }

    // MARK: 逻辑行视口锚点（Sublime Text 风格：三元组精准定位，彻底摆脱全文件像素高度表）
    struct ViewportAnchor: Comparable {
        var docLine: Int
        var subLine: Int
        var subPixelOffset: CGFloat

        static func < (lhs: ViewportAnchor, rhs: ViewportAnchor) -> Bool {
            if lhs.docLine != rhs.docLine { return lhs.docLine < rhs.docLine }
            if lhs.subLine != rhs.subLine { return lhs.subLine < rhs.subLine }
            return lhs.subPixelOffset < rhs.subPixelOffset
        }
    }

    struct CursorVisualKey: Hashable {
        let docLine: Int
        let subLine: Int
    }

    /// 当前可视区域内的一条已排版视觉行（y 直接为视图坐标系内的顶部像素）
    struct VisualLine {
        let docLine: Int
        let subLine: Int
        let isLastSubLine: Bool
        let startCol: Int
        let endCol: Int
        let text: String
        let y: CGFloat
    }

    var topDocLine: Int = 0
    var topSubLine: Int = 0
    var topSubPixelOffset: CGFloat = 0
    var scrollOffsetX: CGFloat = 0
    var longestLineWidth: CGFloat = 0
    var lastEnsuredCaret: CursorPosition?
    private var lastHandledScrollToken: Int = -1
    private let horizontalScroller = NSScroller(frame: .zero)
    /// 滚到文档最底部时保留的轻量留白（~2.5 行高度，不把末行滚到窗口顶边）
    private let bottomScrollPadding: CGFloat = 60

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

    // MARK: 轻量视口按需软换行缓存（仅缓存当前屏幕附近最多 ~512 行，resize / 编辑时微秒级清空）
    private var wrapCache: [Int: [(Int, Int)]] = [:]
    private let wrapCacheLimit = 512
    private var layoutSessionID: String? = nil
    private var layoutContentRevision: Int = -1
    private var layoutWidth: CGFloat = -1
    private var layoutFontSize: CGFloat = -1
    private var layoutWrapEnabled: Bool = true
    private var layoutMarkedDocLine: Int? = nil
    private var layoutMarkedCol: Int = -1
    private var layoutMarkedText: String = ""

    private let charWidthLock = NSLock()
    private var charWidthCache: [Character: CGFloat] = [:]
    private var cachedFont: NSFont?
    private var cachedFontSize: CGFloat = -1
    private var cachedAsciiWidth: CGFloat = 8.1
    private var cachedCJKWidth: CGFloat = 13.5
    private var cachedTabWidth: CGFloat = 32.4

    private var blinkTimer: Timer?
    private var resignKeyObserver: NSObjectProtocol?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    /// 安全的 CGFloat -> Int 转换：防御 CGRect.infinite / NaN / 越界浮点导致的 Swift 运行时崩溃
    func safeClampedInt(_ value: CGFloat, min lower: Int, max upper: Int) -> Int {
        guard lower <= upper else { return lower }
        guard value.isFinite else { return value.sign == .minus ? lower : upper }
        let lo = CGFloat(lower)
        let hi = CGFloat(upper)
        if value <= lo { return lower }
        if value >= hi { return upper }
        return Int(value)
    }

    var totalDocLines: Int {
        max(1, session?.file.lineCount ?? 1)
    }

    var safeLineHeight: CGFloat {
        max(12, lineHeight.isFinite ? lineHeight : 22)
    }

    var maxScrollX: CGFloat {
        guard !wrapEnabled else { return 0 }
        return max(0, gutter + longestLineWidth + 48 - bounds.width)
    }

    // MARK: - 按需单行软换行查询（绝不扫描全文件）

    /// 可用换行宽度（编辑区宽度 - 行号栏 - 边距）
    private var wrapWidth: CGFloat {
        guard wrapEnabled else { return -2 }
        return max(40, bounds.width - gutter - 12)
    }

    /// 同步缓存键；宽度 / 字号 / 换行开关 / 文档内容发生变化时仅清空极小的视口缓存（微秒级）
    func rebuildLayoutIfNeeded() {
        guard let session = session else { return }

        if layoutSessionID != session.id {
            layoutSessionID = session.id
            layoutWidth = -1
            layoutContentRevision = -1
            layoutFontSize = -1
            layoutWrapEnabled = wrapEnabled
            layoutMarkedDocLine = nil
            layoutMarkedCol = -1
            layoutMarkedText = ""
            wrapCache.removeAll(keepingCapacity: true)
            session.loadProgress = nil
            clearHoverPill()
        }

        let w = wrapWidth
        let curMarked = activeMarkedSpan
        let markedChanged = (layoutMarkedDocLine != curMarked?.docLine)
            || (layoutMarkedCol != (curMarked?.col ?? -1))
            || (layoutMarkedText != (curMarked?.text ?? ""))
        let widthChanged = abs(layoutWidth - w) >= 0.5
        let fontChanged = abs(layoutFontSize - fontSize) >= 0.01
        let wrapChanged = (layoutWrapEnabled != wrapEnabled)
        let contentChanged = (layoutContentRevision != session.contentRevision)

        if widthChanged || fontChanged || wrapChanged || contentChanged {
            wrapCache.removeAll(keepingCapacity: true)
            layoutWidth = w
            layoutFontSize = fontSize
            layoutWrapEnabled = wrapEnabled
            layoutContentRevision = session.contentRevision
            layoutMarkedDocLine = curMarked?.docLine
            layoutMarkedCol = curMarked?.col ?? -1
            layoutMarkedText = curMarked?.text ?? ""
            if !wrapEnabled && (wrapChanged || contentChanged || longestLineWidth <= 0) {
                sampleLongestLineWidth()
            }
            clampTopAnchorToBounds()
            return
        }

        if markedChanged {
            if let oldLine = layoutMarkedDocLine { wrapCache.removeValue(forKey: oldLine) }
            if let newLine = curMarked?.docLine { wrapCache.removeValue(forKey: newLine) }
            layoutMarkedDocLine = curMarked?.docLine
            layoutMarkedCol = curMarked?.col ?? -1
            layoutMarkedText = curMarked?.text ?? ""
            clampTopAnchorToBounds()
        }
    }

    /// 获取单个逻辑行在当前视口宽度下的软换行片段 [(startCol, endCol)]（O(1) 缓存命中）
    func segments(forDocLine docLine: Int) -> [(Int, Int)] {
        guard let session = session else { return [(0, 0)] }
        let safeDoc = max(0, min(totalDocLines - 1, docLine))
        if !wrapEnabled {
            let text = displayLineText(for: safeDoc)
            return [(0, text.count)]
        }
        if let cached = wrapCache[safeDoc] {
            return cached
        }
        if wrapCache.count >= wrapCacheLimit {
            wrapCache.removeAll(keepingCapacity: true)
        }
        let text = displayLineText(for: safeDoc)
        let w = wrapWidth
        let metrics = makeMonoMetrics(maxWidth: w)
        let segs = Self.wrapSegments(for: text, maxWidth: w, metrics: metrics,
                                     charWidthLookup: { self.charWidth($0) })
        wrapCache[safeDoc] = segs
        return segs
    }

    func subLineCount(forDocLine docLine: Int) -> Int {
        if !wrapEnabled { return 1 }
        return max(1, segments(forDocLine: docLine).count)
    }

    static func slice(_ text: String, startCol: Int, endCol: Int) -> String {
        if startCol <= 0 && endCol >= text.utf8.count {
            return text
        }
        // 纯 ASCII 快速路径：直接 O(1) 按 UTF-8 偏移切片
        if text.utf8.allSatisfy({ $0 < 0x80 }) {
            let len = text.utf8.count
            let s = max(0, min(startCol, len))
            let e = max(s, min(endCol, len))
            if s == 0 && e == len { return text }
            let startIdx = text.utf8.index(text.utf8.startIndex, offsetBy: s)
            let endIdx = text.utf8.index(startIdx, offsetBy: e - s)
            return String(text[startIdx..<endIdx])
        }
        let s = max(0, startCol)
        guard let startIdx = text.index(text.startIndex, offsetBy: s, limitedBy: text.endIndex) else { return "" }
        let e = max(s, endCol)
        let endIdx = text.index(startIdx, offsetBy: e - s, limitedBy: text.endIndex) ?? text.endIndex
        return String(text[startIdx..<endIdx])
    }

    /// 当前正在进行的输入法待选组合词及其在文档行中的插入列
    var activeMarkedSpan: (docLine: Int, col: Int, text: String)? {
        guard let marked = markedText, !marked.isEmpty,
              let session = session,
              let firstCursor = session.cursors.first else { return nil }
        let lineLen = session.file.lineText(at: firstCursor.line).count
        let col = max(0, min(firstCursor.column, lineLen))
        return (firstCursor.line, col, marked)
    }

    /// 返回用于排版展示的行文本：若该行正处于输入法待选状态，则将待选词临时拼入光标处参与实时软换行
    func displayLineText(for docLine: Int) -> String {
        let base = session?.file.lineText(at: docLine) ?? ""
        guard let m = activeMarkedSpan, m.docLine == docLine else { return base }
        let idx = base.index(base.startIndex, offsetBy: min(m.col, base.count))
        return String(base[..<idx]) + m.text + String(base[idx...])
    }

    // MARK: - 视口可见行枚举与坐标映射（仅触达屏幕内的 ~35–60 行）

    /// 生成与 `drawRect` 相交的所有可见视觉行（带精确视图坐标 y）
    func visibleVisualLines(in drawRect: NSRect) -> [VisualLine] {
        guard session != nil else { return [] }
        clampTopAnchorToBounds()
        let lh = safeLineHeight
        let total = totalDocLines
        let minY = drawRect.minY
        let maxY = drawRect.maxY

        var rows: [VisualLine] = []
        rows.reserveCapacity(safeClampedInt(ceil(drawRect.height / lh) + 2, min: 4, max: 256))

        var curDoc = topDocLine
        var curSub = topSubLine
        var y = -topSubPixelOffset

        while curDoc < total && y < maxY {
            let segs = segments(forDocLine: curDoc)
            let segCount = segs.count
            var cachedFull: String? = nil

            while curSub < segCount && y < maxY {
                if y + lh >= minY {
                    let full: String
                    if let existing = cachedFull {
                        full = existing
                    } else {
                        let loaded = displayLineText(for: curDoc)
                        cachedFull = loaded
                        full = loaded
                    }
                    let (s, e) = segs[curSub]
                    let piece = Self.slice(full, startCol: s, endCol: e)
                    rows.append(VisualLine(
                        docLine: curDoc,
                        subLine: curSub,
                        isLastSubLine: curSub == segCount - 1,
                        startCol: s,
                        endCol: e,
                        text: piece,
                        y: y
                    ))
                }
                y += lh
                curSub += 1
            }
            curDoc += 1
            curSub = 0
        }
        return rows
    }

    /// 视图坐标 viewY -> 命中的视觉行（供鼠标点击、拖拽选区、悬停胶囊使用）
    func visualLine(atViewY viewY: CGFloat) -> VisualLine {
        guard session != nil else {
            return VisualLine(docLine: 0, subLine: 0, isLastSubLine: true, startCol: 0, endCol: 0, text: "", y: 0)
        }
        clampTopAnchorToBounds()
        let lh = safeLineHeight
        let total = totalDocLines

        // 鼠标拖到视口顶边之上：从当前锚点向上回溯
        if viewY < -topSubPixelOffset {
            let stepsUp = safeClampedInt(ceil((-topSubPixelOffset - viewY) / lh), min: 1, max: 5000)
            var curDoc = topDocLine
            var curSub = topSubLine
            var rem = stepsUp
            while rem > 0 {
                if rem <= curSub {
                    curSub -= rem
                    rem = 0
                } else if curDoc > 0 {
                    rem -= (curSub + 1)
                    curDoc -= 1
                    curSub = max(0, subLineCount(forDocLine: curDoc) - 1)
                } else {
                    curDoc = 0
                    curSub = 0
                    rem = 0
                }
            }
            let segs = segments(forDocLine: curDoc)
            let safeSub = max(0, min(segs.count - 1, curSub))
            let (s, e) = segs[safeSub]
            let text = Self.slice(displayLineText(for: curDoc), startCol: s, endCol: e)
            return VisualLine(docLine: curDoc, subLine: safeSub, isLastSubLine: safeSub == segs.count - 1,
                              startCol: s, endCol: e, text: text,
                              y: -topSubPixelOffset - CGFloat(stepsUp) * lh)
        }

        let stepsDown = safeClampedInt(floor((viewY + topSubPixelOffset) / lh), min: 0, max: 10000)
        var curDoc = topDocLine
        var curSub = topSubLine
        var rem = stepsDown
        var walked = 0

        while rem > 0 {
            let count = subLineCount(forDocLine: curDoc)
            let avail = (count - 1) - curSub
            if rem <= avail {
                curSub += rem
                walked += rem
                rem = 0
            } else if curDoc + 1 < total {
                rem -= (avail + 1)
                walked += (avail + 1)
                curDoc += 1
                curSub = 0
            } else {
                curSub = max(0, count - 1)
                walked += avail
                rem = 0
            }
        }

        let segs = segments(forDocLine: curDoc)
        let safeSub = max(0, min(segs.count - 1, curSub))
        let (s, e) = segs[safeSub]
        let text = Self.slice(displayLineText(for: curDoc), startCol: s, endCol: e)
        return VisualLine(docLine: curDoc, subLine: safeSub, isLastSubLine: safeSub == segs.count - 1,
                          startCol: s, endCol: e, text: text,
                          y: -topSubPixelOffset + CGFloat(walked) * lh)
    }

    /// 光标在所属逻辑行内的 (subLine, 内容坐标系 x)（O(1)，仅测量该逻辑行）
    func subLineAndX(for cursor: CursorPosition) -> (subLine: Int, x: CGFloat) {
        let safeDoc = max(0, min(totalDocLines - 1, cursor.line))
        let segs = segments(forDocLine: safeDoc)
        var picked = max(0, segs.count - 1)
        for i in 0..<segs.count {
            let e = segs[i].1
            if cursor.column < e {
                picked = i
                break
            }
            if cursor.column == e {
                picked = (i + 1 < segs.count) ? (i + 1) : i
                break
            }
        }
        let (s, e) = segs[picked]
        let segText = Self.slice(displayLineText(for: safeDoc), startCol: s, endCol: e)
        let colInSeg = max(0, min(cursor.column - s, segText.count))
        return (picked, gutter + xOffset(for: colInSeg, in: segText))
    }

    /// 若 (targetDoc, targetSub) 位于当前视口内（含上下 1 行容差），返回其视图坐标 y；否则返回 nil
    func viewY(forDocLine targetDoc: Int, subLine targetSub: Int) -> CGFloat? {
        clampTopAnchorToBounds()
        if targetDoc < topDocLine || (targetDoc == topDocLine && targetSub < topSubLine) {
            return nil
        }
        let lh = safeLineHeight
        let maxY = bounds.height + lh
        var curDoc = topDocLine
        var curSub = topSubLine
        var y = -topSubPixelOffset

        while curDoc < totalDocLines && y <= maxY {
            if curDoc == targetDoc {
                let targetY = y + CGFloat(targetSub - curSub) * lh
                return targetY <= maxY ? targetY : nil
            }
            let count = subLineCount(forDocLine: curDoc)
            let rowsInDoc = max(1, count - curSub)
            y += CGFloat(rowsInDoc) * lh
            curDoc += 1
            curSub = 0
        }
        return nil
    }

    // MARK: - 锚点步进与精确底部钳制（O(可视行数)）

    func clampTopAnchorToBounds() {
        let total = totalDocLines
        topDocLine = max(0, min(total - 1, topDocLine))
        let subCount = subLineCount(forDocLine: topDocLine)
        topSubLine = max(0, min(subCount - 1, topSubLine))
        let lh = safeLineHeight
        if !topSubPixelOffset.isFinite || topSubPixelOffset < 0 {
            topSubPixelOffset = 0
        } else if topSubPixelOffset >= lh {
            topSubPixelOffset = lh - 0.001
        }
    }

    /// 从 `(endDoc, endSub)` 所在视觉行的**底边**向上回溯 `spanPixels` 像素，得到对应的顶部锚点
    private func anchorWalkingBackward(fromBottomOfDoc endDoc: Int, subLine endSub: Int, byPixels spanPixels: CGFloat) -> ViewportAnchor {
        let lh = safeLineHeight
        var curDoc = max(0, min(totalDocLines - 1, endDoc))
        var curSub = max(0, min(subLineCount(forDocLine: curDoc) - 1, endSub))
        var remaining = max(0, spanPixels)

        if remaining <= lh {
            return ViewportAnchor(docLine: curDoc, subLine: curSub, subPixelOffset: max(0, lh - remaining))
        }

        while remaining > lh {
            remaining -= lh
            if curSub > 0 {
                curSub -= 1
            } else if curDoc > 0 {
                curDoc -= 1
                curSub = max(0, subLineCount(forDocLine: curDoc) - 1)
            } else {
                return ViewportAnchor(docLine: 0, subLine: 0, subPixelOffset: 0)
            }
        }
        return ViewportAnchor(docLine: curDoc, subLine: curSub, subPixelOffset: max(0, lh - remaining))
    }

    /// 计算文档最底端允许的最大顶部锚点（确保最后一行下方仅保留 bottomScrollPadding 留白）
    private func computeMaxTopAnchor() -> ViewportAnchor {
        let lh = safeLineHeight
        let viewH = bounds.height.isFinite ? bounds.height : 0
        guard viewH > lh else {
            return ViewportAnchor(docLine: max(0, totalDocLines - 1), subLine: 0, subPixelOffset: 0)
        }
        let targetFillH = max(lh, viewH - bottomScrollPadding)
        let lastDoc = max(0, totalDocLines - 1)
        let lastSub = max(0, subLineCount(forDocLine: lastDoc) - 1)
        return anchorWalkingBackward(fromBottomOfDoc: lastDoc, subLine: lastSub, byPixels: targetFillH)
    }

    /// 若当前视口滚过了文件末尾，安全钳制回最底端锚点（距底边足够远时 O(1) 跳过）
    @discardableResult
    func clampTopAnchorToBottom() -> Bool {
        clampTopAnchorToBounds()
        let lh = safeLineHeight
        let viewH = bounds.height.isFinite ? bounds.height : 0
        guard viewH > lh else { return false }

        let targetFillH = max(lh, viewH - bottomScrollPadding)
        let budget = safeClampedInt(ceil(targetFillH / lh) + 2, min: 4, max: 5000)
        // 快速路径：离文件末尾还有远多于一屏的逻辑行，不可能越过底部
        if totalDocLines > budget && topDocLine < totalDocLines - budget {
            return false
        }
        let maxAnchor = computeMaxTopAnchor()
        let cur = ViewportAnchor(docLine: topDocLine, subLine: topSubLine, subPixelOffset: topSubPixelOffset)
        if cur > maxAnchor {
            topDocLine = maxAnchor.docLine
            topSubLine = maxAnchor.subLine
            topSubPixelOffset = maxAnchor.subPixelOffset
            return true
        }
        return cur == maxAnchor && (maxAnchor.docLine > 0 || maxAnchor.subLine > 0 || maxAnchor.subPixelOffset > 0.5)
    }

    /// 将视口锚点沿垂直方向步进 deltaY 像素（deltaY > 0 向下滚动，deltaY < 0 向上滚动）
    @discardableResult
    func stepAnchor(byPixels deltaY: CGFloat) -> Bool {
        guard deltaY.isFinite, abs(deltaY) > 0.01 else { return false }
        clampTopAnchorToBounds()
        let oldAnchor = ViewportAnchor(docLine: topDocLine, subLine: topSubLine, subPixelOffset: topSubPixelOffset)
        let lh = safeLineHeight
        let total = totalDocLines

        let px = topSubPixelOffset + deltaY
        let step = safeClampedInt(floor(px / lh), min: -100_000, max: 100_000)
        var rem = px - CGFloat(step) * lh

        if step > 0 {
            var remaining = step
            while remaining > 0 {
                let count = subLineCount(forDocLine: topDocLine)
                let avail = (count - 1) - topSubLine
                if remaining <= avail {
                    topSubLine += remaining
                    remaining = 0
                } else if topDocLine + 1 < total {
                    remaining -= (avail + 1)
                    topDocLine += 1
                    topSubLine = 0
                } else {
                    topSubLine = max(0, count - 1)
                    rem = 0
                    remaining = 0
                }
            }
        } else if step < 0 {
            var remaining = -step
            while remaining > 0 {
                if remaining <= topSubLine {
                    topSubLine -= remaining
                    remaining = 0
                } else if topDocLine > 0 {
                    remaining -= (topSubLine + 1)
                    topDocLine -= 1
                    topSubLine = max(0, subLineCount(forDocLine: topDocLine) - 1)
                } else {
                    topDocLine = 0
                    topSubLine = 0
                    rem = 0
                    remaining = 0
                }
            }
        }

        topSubPixelOffset = max(0, min(lh - 0.001, rem))
        _ = clampTopAnchorToBottom()

        let newAnchor = ViewportAnchor(docLine: topDocLine, subLine: topSubLine, subPixelOffset: topSubPixelOffset)
        return newAnchor.docLine != oldAnchor.docLine
            || newAnchor.subLine != oldAnchor.subLine
            || abs(newAnchor.subPixelOffset - oldAnchor.subPixelOffset) > 0.05
    }

    private func reportScrollLineToSession(hitBottom: Bool) {
        guard let session = session else { return }
        let reported: Int
        if hitBottom && (topDocLine > 0 || topSubLine > 0 || topSubPixelOffset > 0.5) {
            reported = max(0, totalDocLines - 1)
        } else {
            reported = topDocLine
        }
        if session.scrollLine != reported {
            session.scrollLine = reported
        }
    }

    /// 通知右侧 Markdown 预览将当前操作行（光标行）对齐到与编辑器相同的视口高度
    func emitCaretPreviewSync() {
        guard let session = session,
              session.showPreview,
              (store?.markdownPreviewSync ?? true),
              let caret = session.cursors.first else { return }
        let (subLine, _) = subLineAndX(for: caret)
        if let y = viewY(forDocLine: caret.line, subLine: subLine),
           y >= -safeLineHeight && y <= bounds.height + safeLineHeight {
            session.emitPreviewSync(docLine: caret.line, viewportY: max(0, y))
        } else {
            let fallbackY = bounds.height > 80 ? (bounds.height * 0.30) : 0
            session.emitPreviewSync(docLine: caret.line, viewportY: fallbackY)
        }
    }

    /// 滚动编辑器（滚轮 / 触控板 / Minimap）时，将顶部可见行或底端行对齐到右侧 Markdown 预览
    func emitScrollPreviewSync(hitBottom: Bool) {
        guard let session = session,
              session.showPreview,
              (store?.markdownPreviewSync ?? true) else { return }
        if hitBottom && (topDocLine > 0 || topSubLine > 0 || topSubPixelOffset > 0.5) {
            let targetY = max(0, bounds.height - bottomScrollPadding - safeLineHeight)
            session.emitPreviewSync(docLine: max(0, totalDocLines - 1), viewportY: targetY)
        } else {
            session.emitPreviewSync(docLine: topDocLine, viewportY: max(0, -topSubPixelOffset))
        }
    }

    // MARK: - 生命周期与呼吸光标

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if #available(macOS 14.0, *) {
            clipsToBounds = true
        }
        layer?.masksToBounds = true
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
        rebuildLayoutIfNeeded()
        setNeedsDisplay(bounds)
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
        if #available(macOS 14.0, *) {
            clipsToBounds = true
        }
        layer?.masksToBounds = true
        layer?.backgroundColor = TFNS.editorBG.cgColor
        registerForDraggedTypes([.fileURL])

        horizontalScroller.scrollerStyle = .overlay
        horizontalScroller.controlSize = .regular
        horizontalScroller.target = self
        horizontalScroller.action = #selector(horizontalScrollerMoved(_:))
        horizontalScroller.isHidden = true
        addSubview(horizontalScroller)

        // 光标按 animate-pulse（2s 周期，不透明度 1 ↔ 0.5）呼吸；仅重绘光标 / 悬停胶囊所在的小矩形
        blinkTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    func bindDirectScroll(for session: EditorSession) {
        session.onDirectScroll = { [weak self] docLine, animated in
            guard let self, self.session?.id == session.id else { return }
            self.lastHandledScrollToken = session.scrollToken
            let offset: CGFloat = animated ? 80 : 0
            self.scrollToDocLine(docLine, topPadding: offset, immediateDisplay: true)
        }
    }

    func handleSessionSwitch() {
        guard let session = session else { return }
        scrollOffsetX = 0
        lastEnsuredCaret = nil
        lastHandledScrollToken = session.scrollToken
        rebuildLayoutIfNeeded()
        topDocLine = max(0, min(totalDocLines - 1, session.scrollLine))
        topSubLine = 0
        topSubPixelOffset = 0
        _ = clampTopAnchorToBottom()
        updateHorizontalScroller()
        setNeedsDisplay(bounds)
        emitCaretPreviewSync()
    }

    /// animate-pulse：0s=1.0 → 1s=0.5 → 2s=1.0
    func cursorAlpha() -> CGFloat {
        let t = ProcessInfo.processInfo.systemUptime.truncatingRemainder(dividingBy: 2.0)
        let phase = 0.5 - 0.5 * cos(2 * Double.pi * t / 2.0)
        return CGFloat(1.0 - 0.5 * phase)
    }

    private func tick() {
        guard let session = session,
              let window = window, window.isKeyWindow,
              !bounds.isEmpty else { return }
        let activeMarked = activeMarkedSpan
        for (idx, cursor) in session.cursors.enumerated() {
            let displayCursor = (idx == 0 && activeMarked != nil && activeMarked!.docLine == cursor.line)
                ? CursorPosition(line: cursor.line, column: activeMarked!.col + activeMarked!.text.count)
                : cursor
            let (subLine, x) = subLineAndX(for: displayCursor)
            if let y = viewY(forDocLine: displayCursor.line, subLine: subLine) {
                let rect = NSRect(x: x - scrollOffsetX - 3, y: y, width: 8, height: safeLineHeight)
                if rect.intersects(bounds) { setNeedsDisplay(rect) }
            }
        }
        if hoverPill != nil {
            setNeedsDisplay(hoverPillRect.insetBy(dx: -8, dy: -8))
        }
    }

    // MARK: 滚动与 Minimap 同步

    override func scrollWheel(with event: NSEvent) {
        guard session != nil else { return }
        rebuildLayoutIfNeeded()
        let lh = safeLineHeight
        let dy: CGFloat = event.hasPreciseScrollingDeltas
            ? event.scrollingDeltaY
            : event.scrollingDeltaY * lh * 2.5
        let dx: CGFloat = event.hasPreciseScrollingDeltas
            ? event.scrollingDeltaX
            : event.scrollingDeltaX * cachedAsciiWidth * 4.0

        var changed = false
        var hitBottom = false
        if abs(dy) > 0.01 {
            if stepAnchor(byPixels: -dy) {
                changed = true
            }
            hitBottom = clampTopAnchorToBottom()
        }
        if !wrapEnabled && abs(dx) > 0.01 {
            let nextX = min(maxScrollX, max(0, scrollOffsetX - dx))
            if abs(nextX - scrollOffsetX) > 0.05 {
                scrollOffsetX = nextX
                changed = true
            }
        }
        guard changed else { return }
        clearHoverPill()
        updateHorizontalScroller()
        setNeedsDisplay(bounds)
        reportScrollLineToSession(hitBottom: hitBottom)
        emitScrollPreviewSync(hitBottom: hitBottom)
    }

    func scrollToDocLine(_ docLine: Int, topPadding: CGFloat = 0, immediateDisplay: Bool = true) {
        rebuildLayoutIfNeeded()
        topDocLine = max(0, min(totalDocLines - 1, docLine))
        topSubLine = 0
        topSubPixelOffset = 0
        if topPadding > 0.5 {
            _ = stepAnchor(byPixels: -topPadding)
        }
        let hitBottom = clampTopAnchorToBottom()
        clearHoverPill()
        guard window != nil, !bounds.isEmpty, bounds.width.isFinite, bounds.height.isFinite else { return }
        setNeedsDisplay(bounds)
        if immediateDisplay {
            displayIfNeeded()
        }
        emitScrollPreviewSync(hitBottom: hitBottom)
    }

    func syncProgrammaticScrollIfNeeded() {
        guard let session = session else { return }
        guard session.scrollToken != lastHandledScrollToken else { return }
        lastHandledScrollToken = session.scrollToken
        let offset: CGFloat = session.scrollAnimated ? 80 : 0
        // 在 SwiftUI updateNSView 布局周期内绝不同步调用 displayIfNeeded()，避免未布局完成的图层传入无限 dirtyRect
        scrollToDocLine(session.scrollLine, topPadding: offset, immediateDisplay: false)
    }

    /// 光标变更时确保主光标在视口内可见（垂直 + 水平）
    func ensureCaretVisibleIfChanged() {
        guard let session = session, let caret = session.cursors.first,
              caret != lastEnsuredCaret else { return }
        lastEnsuredCaret = caret
        ensureCaretVisible()
        emitCaretPreviewSync()
    }

    func ensureCaretVisible() {
        guard let session = session, let caret = session.cursors.first else { return }
        rebuildLayoutIfNeeded()
        let lh = safeLineHeight
        let viewH = bounds.height.isFinite ? bounds.height : 0
        let (caretSub, caretX) = subLineAndX(for: caret)
        var scrolled = false

        if viewH > lh {
            if caret.line < topDocLine || (caret.line == topDocLine && caretSub < topSubLine) {
                topDocLine = caret.line
                topSubLine = caretSub
                topSubPixelOffset = 0
                scrolled = true
            } else if let y = viewY(forDocLine: caret.line, subLine: caretSub) {
                if y < 0 {
                    topDocLine = caret.line
                    topSubLine = caretSub
                    topSubPixelOffset = 0
                    scrolled = true
                } else if y + lh > viewH {
                    let target = anchorWalkingBackward(fromBottomOfDoc: caret.line, subLine: caretSub, byPixels: viewH)
                    topDocLine = target.docLine
                    topSubLine = target.subLine
                    topSubPixelOffset = target.subPixelOffset
                    scrolled = true
                }
            } else {
                // 光标位于视口下方：直接把光标所在视觉行底边对齐到视口底边
                let target = anchorWalkingBackward(fromBottomOfDoc: caret.line, subLine: caretSub, byPixels: viewH)
                topDocLine = target.docLine
                topSubLine = target.subLine
                topSubPixelOffset = target.subPixelOffset
                scrolled = true
            }
        }

        if scrolled {
            _ = clampTopAnchorToBottom()
        }

        if !wrapEnabled {
            let viewX = caretX - scrollOffsetX
            if viewX < gutter + 8 {
                scrollOffsetX = max(0, caretX - gutter - 8)
                scrolled = true
            } else if bounds.width > gutter + 32 && viewX > bounds.width - 24 {
                scrollOffsetX = min(maxScrollX, caretX - bounds.width + 48)
                scrolled = true
            }
        }

        if scrolled {
            updateHorizontalScroller()
            let hitBottom = clampTopAnchorToBottom()
            reportScrollLineToSession(hitBottom: hitBottom)
            setNeedsDisplay(bounds)
        }
    }

    @objc private func horizontalScrollerMoved(_ sender: NSScroller) {
        let maxX = maxScrollX
        guard maxX > 0 else { return }
        switch sender.hitPart {
        case .knob, .knobSlot:
            scrollOffsetX = CGFloat(sender.doubleValue) * maxX
        case .decrementPage:
            scrollOffsetX = max(0, scrollOffsetX - bounds.width * 0.8)
        case .incrementPage:
            scrollOffsetX = min(maxX, scrollOffsetX + bounds.width * 0.8)
        default:
            break
        }
        updateHorizontalScroller()
        setNeedsDisplay(bounds)
    }

    func updateHorizontalScroller() {
        let maxX = maxScrollX
        if wrapEnabled || maxX <= 1 || bounds.width <= gutterWidth + 40 {
            scrollOffsetX = 0
            if !horizontalScroller.isHidden { horizontalScroller.isHidden = true }
            return
        }
        scrollOffsetX = min(maxX, max(0, scrollOffsetX))
        let h: CGFloat = 14
        let trackWidth = max(40, bounds.width - gutterWidth)
        horizontalScroller.frame = NSRect(x: gutterWidth, y: bounds.height - h, width: trackWidth, height: h)
        horizontalScroller.isHidden = false
        let totalW = bounds.width + maxX
        horizontalScroller.knobProportion = min(1, max(0.08, bounds.width / max(1, totalW)))
        horizontalScroller.doubleValue = Double(scrollOffsetX / maxX)
    }

    /// 可视区域渲染一行后，如不换行模式下发现更长行，动态扩展横向滚动上限（无需全文件扫描）
    func noteRenderedLineWidth(_ width: CGFloat) {
        guard !wrapEnabled else { return }
        if width > longestLineWidth {
            longestLineWidth = width
            updateHorizontalScroller()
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
        rebuildLayoutIfNeeded()
        _ = clampTopAnchorToBottom()
        updateHorizontalScroller()
    }

    /// 窗口或侧边栏分栏条拖动改变尺寸：仅清空极小视口缓存、锚定 topDocLine、当帧直接实时换行绘制（< 0.2ms）
    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(frame.size.width - newSize.width) > 0.5
        let heightChanged = abs(frame.size.height - newSize.height) > 0.5
        super.setFrameSize(newSize)
        if let session = session, lineHeight > 0 {
            session.pageLines = safeClampedInt(newSize.height / max(1, lineHeight), min: 4, max: 10000)
        }
        if widthChanged {
            rebuildLayoutIfNeeded()
        }
        if widthChanged || heightChanged {
            _ = clampTopAnchorToBottom()
            updateHorizontalScroller()
            setNeedsDisplay(bounds)
        }
    }

    override func layout() {
        super.layout()
        layer?.masksToBounds = true
        updateHorizontalScroller()
    }

    // MARK: 列坐标换算（基于字体实际测量，与 draw 渲染同字体）

    /// 等宽字体实例（按字号缓存；字号变化时清空字符宽度缓存）
    func monoFont() -> NSFont {
        if let font = cachedFont, cachedFontSize == fontSize { return font }
        let font = TFFont.mono(fontSize)
        cachedFont = font
        cachedFontSize = fontSize
        charWidthLock.lock()
        charWidthCache.removeAll()
        charWidthLock.unlock()
        cachedAsciiWidth = ("0" as NSString).size(withAttributes: [.font: font]).width
        cachedCJKWidth = ("中" as NSString).size(withAttributes: [.font: font]).width
        cachedTabWidth = ("\t" as NSString).size(withAttributes: [.font: font]).width
        let natural = ceil(font.ascender - font.descender + font.leading)
        textYOffset = max(0, ((lineHeight - natural) / 2).rounded())
        return font
    }

    private func makeMonoMetrics(maxWidth: CGFloat) -> MonoMetrics {
        _ = monoFont()
        let aw = max(1, cachedAsciiWidth)
        let cw = max(aw, cachedCJKWidth)
        let tw = max(aw, cachedTabWidth)
        let maxCols = maxWidth.isFinite ? safeClampedInt(floor(maxWidth / aw), min: 1, max: 1_000_000) : Int.max
        return MonoMetrics(asciiWidth: aw, cjkWidth: cw, tabWidth: tw, maxAsciiCols: maxCols)
    }

    /// 行号字体（text-[13px]，比正文小 0.5pt）
    func lineNumberFont() -> NSFont {
        if let font = cachedNumberFont, cachedNumberFontSize == fontSize { return font }
        let font = TFFont.mono(max(9, fontSize - 0.5))
        cachedNumberFont = font
        cachedNumberFontSize = fontSize
        return font
    }

    /// 单字符渲染宽度（线程安全缓存 + ASCII 快速路径）
    func charWidth(_ ch: Character) -> CGFloat {
        if let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 {
            let v = scalar.value
            if v >= 0x20 && v < 0x7F {
                _ = monoFont()
                return cachedAsciiWidth
            }
            if v == 0x09 {
                _ = monoFont()
                return cachedTabWidth
            }
        }
        charWidthLock.lock()
        if let w = charWidthCache[ch] {
            charWidthLock.unlock()
            return w
        }
        charWidthLock.unlock()
        let w = (String(ch) as NSString).size(withAttributes: [.font: monoFont()]).width
        charWidthLock.lock()
        if charWidthCache.count > 8192 { charWidthCache.removeAll() }
        charWidthCache[ch] = w
        charWidthLock.unlock()
        return w
    }

    /// 用编辑器字体测量文本实际渲染宽度
    func measureWidth(_ text: String) -> CGFloat {
        if text.isEmpty { return 0 }
        _ = monoFont()
        if text.utf8.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) {
            return CGFloat(text.utf8.count) * cachedAsciiWidth
        }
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

    /// x 偏移 -> 列号（普通文本：纯 ASCII O(1)，含非 ASCII 二分查找）
    private func plainColumn(forX x: CGFloat, in text: String) -> Int {
        guard !text.isEmpty, x > 0 else { return 0 }
        _ = monoFont()
        if text.utf8.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) {
            return safeClampedInt(floor(x / max(1, cachedAsciiWidth)), min: 0, max: text.utf8.count)
        }
        let chars = Array(text)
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

    /// 不换行模式抽样估算最长行宽度（O(1) 抽样，不扫全文件）
    private func sampleLongestLineWidth() {
        guard !wrapEnabled, let session = session else { longestLineWidth = 0; return }
        _ = monoFont()
        let total = session.file.lineCount
        guard total > 0 else { longestLineWidth = 0; return }
        let step = max(1, total / 256)
        var best = 0
        var i = 0
        while i < total {
            let t = session.file.lineText(at: i)
            let cells = min(t.utf8.count, t.utf16.count * 2)
            if cells > best { best = cells }
            i += step
        }
        longestLineWidth = CGFloat(best) * cachedAsciiWidth
    }

    /// 单行 -> 软换行区间 [(startCol, endCol)]；纯函数、纯 ASCII O(1) 极速路径
    private static func wrapSegments(for text: String,
                                     maxWidth: CGFloat,
                                     metrics: MonoMetrics,
                                     charWidthLookup: ((Character) -> CGFloat)?) -> [(Int, Int)] {
        if text.isEmpty { return [(0, 0)] }
        if !maxWidth.isFinite { return [(0, text.count)] }

        let hasAnchor = LineageAnchor.hasAnchor(text)
        if !hasAnchor {
            if text.utf8.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) {
                let count = text.utf8.count
                let step = metrics.maxAsciiCols
                if count <= step {
                    return [(0, count)]
                }
                var out: [(Int, Int)] = []
                out.reserveCapacity((count + step - 1) / step)
                var pos = 0
                while pos < count {
                    let next = min(count, pos + step)
                    out.append((pos, next))
                    pos = next
                }
                return out
            }

            var out: [(Int, Int)] = []
            var segStart = 0
            var col = 0
            var width: CGFloat = 0
            for ch in text {
                let w: CGFloat
                if let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 {
                    let v = scalar.value
                    if v >= 0x20 && v < 0x7F {
                        w = metrics.asciiWidth
                    } else if v == 0x09 {
                        w = metrics.tabWidth
                    } else if (v >= 0x2E80 && v <= 0x9FFF) || (v >= 0xF900 && v <= 0xFAFF)
                                || (v >= 0xFF00 && v <= 0xFFEF) || (v >= 0xAC00 && v <= 0xD7AF) {
                        w = metrics.cjkWidth
                    } else {
                        w = charWidthLookup?(ch) ?? metrics.cjkWidth
                    }
                } else {
                    w = charWidthLookup?(ch) ?? metrics.cjkWidth
                }
                if width + w > maxWidth && col > segStart {
                    out.append((segStart, col))
                    segStart = col
                    width = w
                } else {
                    width += w
                }
                col += 1
            }
            out.append((segStart, col))
            return out
        }

        // 含血缘胶囊的行：胶囊作为不可拆分单元参与换行
        let chars = Array(text)
        var spanAt: [Int: LineageAnchor.Span] = [:]
        for span in LineageAnchor.spans(in: text) { spanAt[span.start] = span }

        var out: [(Int, Int)] = []
        var segStart = 0
        var col = 0
        var width: CGFloat = 0
        while col < chars.count {
            let unitCols: Int
            let w: CGFloat
            if let span = spanAt[col] {
                unitCols = max(1, span.end - span.start)
                w = PillMetric.width(title: span.title, tag: span.tag)
            } else {
                unitCols = 1
                let ch = chars[col]
                if let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1, scalar.value >= 0x20 && scalar.value < 0x7F {
                    w = metrics.asciiWidth
                } else {
                    w = charWidthLookup?(ch) ?? metrics.cjkWidth
                }
            }
            if width + w > maxWidth && col > segStart {
                out.append((segStart, col))
                segStart = col
                width = w
            } else {
                width += w
            }
            col += unitCols
        }
        out.append((segStart, chars.count))
        return out
    }

    // MARK: NSView 重写入口（实现拆分于 LargeTextView+Drawing.swift 与 LargeTextView+Input.swift）

    override func draw(_ dirtyRect: NSRect) { drawCanvas(dirtyRect) }
    override func rightMouseDown(with event: NSEvent) { handleRightMouseDown(with: event) }
    override func mouseDown(with event: NSEvent) { handleMouseDown(with: event) }
    override func mouseDragged(with event: NSEvent) { handleMouseDragged(with: event) }
    override func mouseUp(with event: NSEvent) { handleMouseUp(with: event) }
    override func updateTrackingAreas() { super.updateTrackingAreas(); rebuildTrackingAreas() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .iBeam) }
    override func mouseExited(with event: NSEvent) { clearHoverPill() }
    override func mouseMoved(with event: NSEvent) { handleMouseMoved(with: event) }
    override func keyDown(with event: NSEvent) { handleKeyDown(with: event) }
    override func doCommand(by selector: Selector) {
        if !handleDoCommand(by: selector) { super.doCommand(by: selector) }
    }
    override func selectAll(_ sender: Any?) { handleSelectAll(sender) }
}

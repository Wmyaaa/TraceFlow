import Foundation
import SwiftUI
import AppKit

extension TextCanvasView {
    // MARK: 绘制（逻辑行锚定 + 视口按需实时换行：每次仅排版并绘制屏幕可见的 ~35–60 行）

    private func fillRect(_ rect: NSRect, _ color: NSColor) {
        color.setFill()
        NSBezierPath(rect: rect).fill()
    }

    func drawCanvas(_ dirtyRect: NSRect) {
        guard let session = session else { return }
        guard !bounds.isEmpty, bounds.width.isFinite, bounds.height.isFinite,
              !dirtyRect.isNull, !dirtyRect.isEmpty else { return }
        let drawRect = dirtyRect.intersection(bounds)
        guard !drawRect.isNull, !drawRect.isEmpty,
              drawRect.minY.isFinite, drawRect.maxY.isFinite else { return }

        // 硬裁剪绘制上下文至视口范围，彻底防止 topSubPixelOffset > 0 时首行文本溢出到上方搜索栏
        let cgCtx = NSGraphicsContext.current?.cgContext
        cgCtx?.saveGState()
        cgCtx?.clip(to: drawRect)
        defer { cgCtx?.restoreGState() }

        rebuildLayoutIfNeeded()
        TFNS.editorBG.setFill()
        drawRect.fill()

        let rows = visibleVisualLines(in: drawRect)
        guard !rows.isEmpty else { return }

        let lh = safeLineHeight
        let mono = monoFont()
        let numberFont = lineNumberFont()
        let scheme = store?.editorColorScheme ?? .atomOne
        let palette = SyntaxPalette.palette(for: scheme)
        let plainAttrs: [NSAttributedString.Key: Any] = [
            .font: mono,
            .foregroundColor: palette.text
        ]
        let isPlainText = session.languageSpec.isPlainText || !(store?.enableSyntaxHighlight ?? true)

        let matchRegex: NSRegularExpression? = (!session.query.isEmpty && !session.searchOptions.multiline)
            ? searchRegex(for: session) : nil
        let searchScope = session.activeScope
        let currentSelection: Selection? = (session.selections.count == 1 && !session.selections[0].isEmpty)
            ? session.selections[0] : nil
        let textOriginX = gutter - scrollOffsetX

        let firstDocLine = rows.first!.docLine
        let lastDocLine = rows.last!.docLine
        let visibleSelections = session.selections.filter {
            $0.end.line >= firstDocLine && $0.start.line <= lastDocLine
        }
        let visibleMultilineMatches: [SearchMatch] = (!session.query.isEmpty && session.searchOptions.multiline)
            ? session.matches.filter { $0.end.line >= firstDocLine && $0.start.line <= lastDocLine }
            : []

        let activeMarked = activeMarkedSpan
        let activeLines = Set(session.cursors.map { $0.line })
        var cursorVisualKeys = Set<CursorVisualKey>()
        var visibleCursorDraws: [(key: CursorVisualKey, x: CGFloat)] = []
        for (index, cursor) in session.cursors.enumerated() {
            let displayCursor: CursorPosition = {
                if index == 0, let m = activeMarked, m.docLine == cursor.line {
                    return CursorPosition(line: cursor.line, column: m.col + m.text.count)
                }
                return cursor
            }()
            if displayCursor.line >= firstDocLine && displayCursor.line <= lastDocLine {
                let (sub, x) = subLineAndX(for: displayCursor)
                let key = CursorVisualKey(docLine: displayCursor.line, subLine: sub)
                cursorVisualKeys.insert(key)
                visibleCursorDraws.append((key, x))
            }
        }

        var rowYByKey: [CursorVisualKey: CGFloat] = [:]
        var cachedFullDocLine = -1
        var cachedFullText = ""
        var cachedMatchDocLine = -1
        var cachedMatchCols: [(start: Int, end: Int)] = []
        var gutterRows: [(docLine: Int, y: CGFloat)] = []
        gutterRows.reserveCapacity(rows.count)

        for vl in rows {
            let y = vl.y
            let rowKey = CursorVisualKey(docLine: vl.docLine, subLine: vl.subLine)
            if !visibleCursorDraws.isEmpty {
                rowYByKey[rowKey] = y
            }

            if vl.startCol == 0 && gutterWidth > 0 {
                gutterRows.append((vl.docLine, y))
            }

            // 选区高亮：每个选区各画各的
            var drewSelection = false
            for sel in visibleSelections where !sel.isEmpty
                && vl.docLine >= sel.start.line && vl.docLine <= sel.end.line {
                let lineStart = (vl.docLine == sel.start.line) ? sel.start.column : 0
                let lineEnd = (vl.docLine == sel.end.line) ? sel.end.column : Int.max
                let selStart = max(vl.startCol, lineStart)
                let selEnd = min(vl.endCol, lineEnd)
                if selEnd > selStart {
                    let x = textOriginX + xOffset(for: selStart - vl.startCol, in: vl.text)
                    let endX = textOriginX + xOffset(for: selEnd - vl.startCol, in: vl.text)
                    fillRect(NSRect(x: x, y: y, width: endX - x, height: lh), TFNS.selection)
                    drewSelection = true
                }
            }
            if !drewSelection && cursorVisualKeys.contains(rowKey) {
                fillRect(NSRect(x: gutterWidth, y: y, width: max(0, bounds.width - gutterWidth), height: lh),
                         TFNS.lineAccent.withAlphaComponent(0.06))
            }

            // 缩进参考线
            drawIndentGuides(vl: vl, y: y, textOriginX: textOriginX, session: session)

            // 查找命中（按完整逻辑行匹配并投影到各软换行子行，跨折行关键字与多行模式均完整高亮）
            if let regex = matchRegex {
                if cachedMatchDocLine != vl.docLine {
                    cachedMatchDocLine = vl.docLine
                    let fullLineText: String
                    if vl.startCol == 0 && vl.isLastSubLine {
                        fullLineText = vl.text
                    } else {
                        if cachedFullDocLine != vl.docLine {
                            cachedFullDocLine = vl.docLine
                            cachedFullText = displayLineText(for: vl.docLine)
                        }
                        fullLineText = cachedFullText
                    }
                    cachedMatchCols = logicalLineMatchCols(regex: regex, fullText: fullLineText,
                                                           docLine: vl.docLine, scope: searchScope)
                }
                if !cachedMatchCols.isEmpty {
                    drawLogicalSearchMatches(cachedMatchCols, vl: vl, y: y, lineH: lh,
                                             textOriginX: textOriginX, current: currentSelection)
                }
            } else if !visibleMultilineMatches.isEmpty {
                drawMultilineSearchMatches(visibleMultilineMatches, vl: vl, y: y, lineH: lh,
                                           textOriginX: textOriginX, current: currentSelection)
            }

            // 括号匹配
            if let match = session.bracketMatch {
                drawBracketBox(match.first, matched: match.second != nil, vl: vl, y: y, textOriginX: textOriginX)
                if let second = match.second {
                    drawBracketBox(second, matched: true, vl: vl, y: y, textOriginX: textOriginX)
                }
            }

            let hasAnchor = LineageAnchor.hasAnchor(vl.text)
            let isMarkedRow = (activeMarked?.docLine == vl.docLine)

            if !wrapEnabled {
                let approxW = measureWidth(vl.text)
                noteRenderedLineWidth(approxW)
            }

            // 纯文本极速绘制路径（.out / .log / .txt 无锚点无 IME 组合词）：零 NSMutableAttributedString 分配
            if isPlainText && !hasAnchor && !isMarkedRow {
                (vl.text as NSString).draw(at: NSPoint(x: textOriginX, y: y + textYOffset), withAttributes: plainAttrs)
                drawInvisibles(in: vl.text, y: y, startX: textOriginX, lineEnd: vl.isLastSubLine)
                continue
            }

            if cachedFullDocLine != vl.docLine {
                cachedFullDocLine = vl.docLine
                cachedFullText = displayLineText(for: vl.docLine)
            }
            let attr = attributed(vl.text, line: vl.docLine, startCol: vl.startCol, font: mono, cachedFullText: cachedFullText)

            // 输入法待选词圆角高亮底框与下划线
            if let m = activeMarked, vl.docLine == m.docLine {
                let mStart = m.col
                let mEnd = m.col + m.text.count
                let ovStart = max(vl.startCol, mStart)
                let ovEnd = min(vl.endCol, mEnd)
                if ovEnd > ovStart {
                    let localStart = ovStart - vl.startCol
                    let localEnd = ovEnd - vl.startCol
                    let sx = textOriginX + xOffset(for: localStart, in: vl.text)
                    let ex = textOriginX + xOffset(for: localEnd, in: vl.text)
                    let bgRect = NSRect(x: sx - 1, y: y + 1, width: max(2, ex - sx + 2), height: lh - 2)
                    let badgePath = NSBezierPath(roundedRect: bgRect, xRadius: 3, yRadius: 3)
                    TFNS.selection.setFill()
                    badgePath.fill()
                    if let mutable = attr as? NSMutableAttributedString {
                        let fromIdx = vl.text.index(vl.text.startIndex, offsetBy: localStart)
                        let toIdx = vl.text.index(vl.text.startIndex, offsetBy: localEnd)
                        let nsRange = NSRange(fromIdx..<toIdx, in: vl.text)
                        mutable.addAttributes([
                            .foregroundColor: TFNS.imeText,
                            .underlineStyle: NSUnderlineStyle.single.rawValue,
                            .underlineColor: TFNS.blue400
                        ], range: nsRange)
                    }
                }
            }

            if hasAnchor {
                for piece in pieces(of: vl.text) {
                    let px = textOriginX + piece.x
                    if let span = piece.span {
                        let hovered = hoverPill?.docLine == vl.docLine
                            && hoverPill?.startCol == vl.startCol + span.start
                        drawPill(span, x: px, y: y, hovered: hovered)
                    } else {
                        let from = vl.text.index(vl.text.startIndex, offsetBy: piece.startCol)
                        let to = vl.text.index(vl.text.startIndex, offsetBy: piece.endCol)
                        let range = NSRange(from..<to, in: vl.text)
                        attr.attributedSubstring(from: range)
                            .draw(at: NSPoint(x: px, y: y + textYOffset))
                        drawInvisibles(in: String(vl.text[from..<to]), y: y, startX: px,
                                       lineEnd: piece.endCol == vl.text.count && vl.isLastSubLine)
                    }
                }
            } else {
                attr.draw(at: NSPoint(x: textOriginX, y: y + textYOffset))
                drawInvisibles(in: vl.text, y: y, startX: textOriginX, lineEnd: vl.isLastSubLine)
            }
        }

        // 固定左侧行号槽（绘制在正文之后，自动遮盖横向滚动越界的正文）
        if gutterWidth > 0 {
            fillRect(NSRect(x: 0, y: drawRect.minY, width: gutterWidth, height: drawRect.height), TFNS.editorBG)
            for row in gutterRows {
                let isCursorLine = activeLines.contains(row.docLine)
                let number = NSString(string: "\(row.docLine + 1)")
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: numberFont,
                    .foregroundColor: isCursorLine ? TFNS.cursorLineNumber : TFNS.gutterText
                ]
                let size = number.size(withAttributes: attrs)
                number.draw(at: NSPoint(x: gutterWidth - 16 - size.width,
                                        y: row.y + max(0, (lh - size.height) / 2)),
                            withAttributes: attrs)
                drawGutterChangeMarker(docLine: row.docLine, y: row.y, session: session)
            }
            fillRect(NSRect(x: gutterWidth - 1, y: drawRect.minY, width: 1, height: drawRect.height), TFNS.hairline)
        }

        // 光标：2px / blue-400 / animate-pulse
        let color = TFNS.blue400.withAlphaComponent(cursorAlpha())
        for item in visibleCursorDraws {
            guard let y = rowYByKey[item.key] else { continue }
            let x = item.x - scrollOffsetX
            if x >= gutterWidth - 2 && y + lh >= drawRect.minY && y <= drawRect.maxY {
                fillRect(NSRect(x: x, y: y + 1, width: 2, height: lh - 2), color)
            }
        }
    }

    /// 行号槽右侧 Git 风格变更竖条（新增行绿色、修改行蓝色，保存后自动清除）
    private func drawGutterChangeMarker(docLine: Int, y: CGFloat, session: EditorSession) {
        guard gutterWidth > 0 else { return }
        let barColor: NSColor?
        if session.addedLines.contains(docLine) {
            barColor = TFNS.dynamic(dark: 0x22C55E, light: 0x16A34A)
        } else if session.modifiedLines.contains(docLine) {
            barColor = TFNS.dynamic(dark: 0x3B82F6, light: 0x2563EB)
        } else {
            barColor = nil
        }
        if let color = barColor {
            fillRect(NSRect(x: gutterWidth - 4, y: y + 1, width: 3, height: lineHeight - 2), color)
        }
    }

    /// 括号匹配高亮：在括号字符所在的格子上画框
    private func drawBracketBox(_ position: CursorPosition, matched: Bool, vl: VisualLine, y: CGFloat, textOriginX: CGFloat) {
        guard vl.docLine == position.line, position.column >= vl.startCol, position.column < vl.endCol else { return }
        let x = textOriginX + xOffset(for: position.column - vl.startCol, in: vl.text)
        let endX = textOriginX + xOffset(for: position.column + 1 - vl.startCol, in: vl.text)
        let color = matched ? NSColor(calibratedRed: 0.38, green: 0.69, blue: 0.94, alpha: 0.9)
                            : NSColor(calibratedRed: 0.97, green: 0.44, blue: 0.44, alpha: 0.95)
        let rect = NSRect(x: x, y: y + 1, width: max(2, endX - x), height: lineHeight - 2)
        color.setStroke()
        let path = NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2)
        path.lineWidth = 1
        path.stroke()
    }

    // MARK: 血缘胶囊（对齐设计稿内联胶囊）

    enum PillMetric {
        static let margin: CGFloat = 4
        static let hPad: CGFloat = 8
        static let border: CGFloat = 1
        static let icon: CGFloat = 12
        static let gap: CGFloat = 4
        static let titleFont = TFFont.mono(12)
        static let tagFont = NSFont.systemFont(ofSize: 11, weight: .semibold)

        private static let lock = NSLock()
        private static var cache: [String: CGFloat] = [:]

        static func textWidth(_ text: String, font: NSFont) -> CGFloat {
            (text as NSString).size(withAttributes: [.font: font]).width
        }

        static func width(title: String, tag: String?) -> CGFloat {
            let key = title + "\u{1}" + (tag ?? "")
            lock.lock()
            if let hit = cache[key] { lock.unlock(); return hit }
            lock.unlock()
            var w = margin * 2 + border * 2 + hPad * 2 + icon + gap + textWidth(title, font: titleFont)
            if let tag = tag { w += gap + textWidth("#" + tag, font: tagFont) }
            w = ceil(w)
            lock.lock()
            if cache.count > 4000 { cache.removeAll() }
            cache[key] = w
            lock.unlock()
            return w
        }
    }

    private func pillIcon() -> NSImage? {
        if let image = pillIconImage { return image }
        guard let base = NSImage(systemSymbolName: "paperclip", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)) else {
            return nil
        }
        let tinted = NSImage(size: base.size, flipped: false) { rect in
            base.draw(in: rect)
            TFNS.blue400.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        pillIconImage = tinted
        return tinted
    }

    private func drawPill(_ span: LineageAnchor.Span, x: CGFloat, y: CGFloat, hovered: Bool) {
        let width = pillWidth(span)
        let rect = NSRect(x: x + PillMetric.margin, y: y + 2,
                          width: width - PillMetric.margin * 2, height: lineHeight - 4)
        let radius = rect.height / 2

        if hovered {
            let p = CGFloat(ProcessInfo.processInfo.systemUptime.truncatingRemainder(dividingBy: 1.5) / 1.5)
            let spread = 4 * p
            let ring = NSBezierPath(roundedRect: rect.insetBy(dx: -spread, dy: -spread),
                                    xRadius: radius + spread, yRadius: radius + spread)
            ring.append(NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius))
            ring.windingRule = .evenOdd
            TFNS.lineAccent.withAlphaComponent(0.4 * (1 - p)).setFill()
            ring.fill()
        }

        let body = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        TFNS.blue500.withAlphaComponent(hovered ? 0.2 : 0.1).setFill()
        body.fill()
        let edge = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        edge.lineWidth = 1
        TFNS.blue500.withAlphaComponent(0.3).setStroke()
        edge.stroke()

        var cx = rect.minX + PillMetric.border + PillMetric.hPad
        if let icon = pillIcon() {
            let iconRect = NSRect(x: cx, y: rect.midY - PillMetric.icon / 2,
                                  width: PillMetric.icon, height: PillMetric.icon)
            icon.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1,
                      respectFlipped: true, hints: nil)
        }
        cx += PillMetric.icon + PillMetric.gap

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: PillMetric.titleFont,
            .foregroundColor: TFNS.blue400
        ]
        let titleHeight = (span.title as NSString).size(withAttributes: titleAttrs).height
        (span.title as NSString).draw(at: NSPoint(x: cx, y: rect.midY - titleHeight / 2),
                                      withAttributes: titleAttrs)
        cx += PillMetric.textWidth(span.title, font: PillMetric.titleFont)

        if let tag = span.tag {
            cx += PillMetric.gap
            let tagAttrs: [NSAttributedString.Key: Any] = [
                .font: PillMetric.tagFont,
                .foregroundColor: TFNS.blue500.withAlphaComponent(0.7)
            ]
            let tagHeight = ("#" + tag as NSString).size(withAttributes: tagAttrs).height
            ("#" + tag as NSString).draw(at: NSPoint(x: cx, y: rect.midY - tagHeight / 2),
                                         withAttributes: tagAttrs)
        }
    }

    // MARK: 血缘气泡（hover Tooltip）

    func showHoverPill(docLine: Int, startCol: Int, clipID: String, rect: NSRect) {
        NSCursor.pointingHand.set()
        if let current = hoverPill, current.docLine == docLine, current.startCol == startCol { return }
        clearHoverPill()
        hoverPill = (docLine, startCol)
        hoverPillRect = rect
        setNeedsDisplay(rect.insetBy(dx: -8, dy: -8))
        guard let store = store, let clip = store.clips.first(where: { $0.id == clipID }) else { return }
        presentTooltip(for: clip, below: rect)
    }

    func clearHoverPill() {
        guard hoverPill != nil || tooltipView != nil else { return }
        if hoverPill != nil { setNeedsDisplay(hoverPillRect.insetBy(dx: -8, dy: -8)) }
        hoverPill = nil
        if let view = tooltipView {
            tooltipView = nil
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.12
                view.animator().alphaValue = 0
            }, completionHandler: {
                view.removeFromSuperview()
            })
        }
        NSCursor.iBeam.set()
    }

    private func presentTooltip(for clip: ClipItem, below rect: NSRect) {
        let host = NSHostingView(rootView: LineageTooltip(clip: clip))
        var size = host.fittingSize
        if size.width < 10 || size.height < 10 { size = NSSize(width: 288, height: 160) }

        let inset = LineageTooltip.inset
        let card = NSSize(width: size.width - inset * 2, height: size.height - inset * 2)
        var cardX = rect.minX
        var cardY = rect.maxY + 8
        cardX = min(cardX, bounds.width - 8 - card.width)
        cardX = max(8, cardX)
        if cardY + card.height > bounds.maxY {
            cardY = max(bounds.minY + 4, rect.minY - 8 - card.height)
        }

        let container = TooltipPassthroughView(frame: NSRect(x: cardX - inset, y: cardY - inset,
                                                             width: size.width, height: size.height))
        host.frame = container.bounds
        container.addSubview(host)
        container.alphaValue = 0
        addSubview(container)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            container.animator().alphaValue = 1
        }
        tooltipView = container
    }

    private func drawInvisibles(in text: String, y: CGFloat, startX: CGFloat, lineEnd: Bool = false) {
        guard let store = store, store.showInvisibles else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: monoFont(),
            .foregroundColor: TFNS.gutterText
        ]
        var x: CGFloat = 0
        for ch in text {
            let chW = charWidth(ch)
            if ch == " " {
                let dot = "·" as NSString
                let dotW = dot.size(withAttributes: attrs).width
                dot.draw(at: NSPoint(x: startX + x + (chW - dotW) / 2, y: y + textYOffset), withAttributes: attrs)
            } else if ch == "\t" {
                ("→" as NSString).draw(at: NSPoint(x: startX + x, y: y + textYOffset), withAttributes: attrs)
            }
            x += chW
        }
        if lineEnd {
            ("↵" as NSString).draw(at: NSPoint(x: startX + x + 2, y: y + textYOffset), withAttributes: attrs)
        }
    }

    func attributed(_ text: String, line: Int, startCol: Int = 0, font: NSFont, cachedFullText: String? = nil) -> NSAttributedString {
        guard let session = session else { return NSAttributedString(string: text) }

        var source = text
        if LineageAnchor.hasAnchor(text) {
            let masked = NSMutableString(string: text)
            for anchor in LineageAnchor.parse(text).reversed() {
                masked.replaceCharacters(in: anchor.range,
                                         with: String(repeating: " ", count: anchor.range.length))
            }
            source = masked as String
        }

        let scheme = store?.editorColorScheme ?? .atomOne
        let palette = SyntaxPalette.palette(for: scheme)
        let result = NSMutableAttributedString(string: source, attributes: [
            .font: font,
            .foregroundColor: palette.text
        ])

        let isMarkedLine = (activeMarkedSpan?.docLine == line)
        if (store?.enableSyntaxHighlight ?? true) && !isMarkedLine && !session.languageSpec.isPlainText {
            applyTokens(result, line: line, startCol: startCol, segment: source,
                        font: font, session: session, palette: palette, cachedFullText: cachedFullText)
        }

        return result
    }

    /// 缩进参考线
    private func drawIndentGuides(vl: VisualLine, y: CGFloat, textOriginX: CGFloat, session: EditorSession) {
        guard vl.startCol == 0 else { return }
        let width = max(1, session.indentStyle.width)
        var cols = 0
        for ch in vl.text {
            if ch == " " { cols += 1 } else if ch == "\t" { cols += width } else { break }
        }
        if cols == 0 || vl.text.allSatisfy({ $0 == " " || $0 == "\t" }) { return }
        let levels = cols / width
        guard levels > 0 else { return }
        let unit = charWidth(" ") * CGFloat(session.indentStyle.useSpaces ? width : 1)
        let color = TFNS.indentGuide
        for level in 0..<levels {
            let x = textOriginX + CGFloat(level) * unit
            if x >= gutterWidth {
                fillRect(NSRect(x: x, y: y, width: 1, height: lineHeight), color)
            }
        }
    }

    private func logicalLineMatchCols(regex: NSRegularExpression,
                                      fullText: String,
                                      docLine: Int,
                                      scope: SearchRange?) -> [(start: Int, end: Int)] {
        guard !fullText.isEmpty else { return [] }
        let totalUTF16 = fullText.utf16.count
        var lo = 0
        var hi = totalUTF16
        if let r = scope {
            if docLine < r.start.line || docLine > r.end.line { return [] }
            if docLine == r.start.line { lo = SearchEngine.utf16Offset(fullText, column: r.start.column) }
            if docLine == r.end.line { hi = min(hi, SearchEngine.utf16Offset(fullText, column: r.end.column)) }
        }
        guard hi > lo else { return [] }
        let found = regex.matches(in: fullText,
                                  options: [.withTransparentBounds, .withoutAnchoringBounds],
                                  range: NSRange(location: lo, length: hi - lo))
        guard !found.isEmpty else { return [] }

        // 纯 ASCII 快速路径：UTF-16 偏移 == Character 列号
        if fullText.utf8.count == totalUTF16 {
            return found.compactMap { m in
                m.range.length > 0 ? (m.range.location, m.range.location + m.range.length) : nil
            }
        }

        // 含非 ASCII 字符：单趟顺序推进游标，避免长行多命中时重复 O(n) 计算 distance
        var out: [(Int, Int)] = []
        out.reserveCapacity(found.count)
        var curIdx = fullText.startIndex
        var curCol = 0
        for m in found where m.range.length > 0 {
            guard let range = Range(m.range, in: fullText) else { continue }
            if range.lowerBound >= curIdx {
                curCol += fullText.distance(from: curIdx, to: range.lowerBound)
            } else {
                curCol = fullText.distance(from: fullText.startIndex, to: range.lowerBound)
            }
            let startCol = curCol
            let spanCols = fullText.distance(from: range.lowerBound, to: range.upperBound)
            curIdx = range.upperBound
            curCol = startCol + spanCols
            out.append((startCol, curCol))
        }
        return out
    }

    private func drawLogicalSearchMatches(_ matches: [(start: Int, end: Int)],
                                          vl: VisualLine,
                                          y: CGFloat,
                                          lineH: CGFloat,
                                          textOriginX: CGFloat,
                                          current: Selection?) {
        let text = vl.text
        guard !text.isEmpty else { return }
        for m in matches {
            let segStart = max(vl.startCol, m.start)
            let segEnd = min(vl.endCol, m.end)
            guard segEnd > segStart else { continue }
            let x = textOriginX + xOffset(for: segStart - vl.startCol, in: text)
            let endX = textOriginX + xOffset(for: segEnd - vl.startCol, in: text)
            let isCurrent: Bool = {
                guard let sel = current else { return false }
                return sel.start.line == vl.docLine && sel.end.line == vl.docLine
                    && sel.start.column == m.start && sel.end.column == m.end
            }()
            drawSearchHighlightBox(x: x, endX: endX, y: y, lineH: lineH, isCurrent: isCurrent)
        }
    }

    private func drawMultilineSearchMatches(_ matches: [SearchMatch],
                                            vl: VisualLine,
                                            y: CGFloat,
                                            lineH: CGFloat,
                                            textOriginX: CGFloat,
                                            current: Selection?) {
        let text = vl.text
        for m in matches where vl.docLine >= m.start.line && vl.docLine <= m.end.line {
            let lineStart = (vl.docLine == m.start.line) ? m.start.column : 0
            let lineEnd = (vl.docLine == m.end.line) ? m.end.column : Int.max
            let segStart = max(vl.startCol, lineStart)
            let segEnd = min(vl.endCol, lineEnd)
            guard segEnd > segStart else { continue }
            let x = textOriginX + xOffset(for: segStart - vl.startCol, in: text)
            let endX = textOriginX + xOffset(for: segEnd - vl.startCol, in: text)
            let isCurrent: Bool = {
                guard let sel = current else { return false }
                return sel.start.line == m.start.line && sel.start.column == m.start.column
                    && sel.end.line == m.end.line && sel.end.column == m.end.column
            }()
            drawSearchHighlightBox(x: x, endX: endX, y: y, lineH: lineH, isCurrent: isCurrent)
        }
    }

    private func drawSearchHighlightBox(x: CGFloat, endX: CGFloat, y: CGFloat, lineH: CGFloat, isCurrent: Bool) {
        let rect = NSRect(x: x, y: y + 2, width: max(2, endX - x), height: max(4, lineH - 4))
        let fill = isCurrent ? NSColor(srgbRed: 249 / 255, green: 115 / 255, blue: 22 / 255, alpha: 0.6)
                             : NSColor(srgbRed: 234 / 255, green: 179 / 255, blue: 8 / 255, alpha: 0.35)
        let border = isCurrent ? NSColor(srgbRed: 251 / 255, green: 146 / 255, blue: 60 / 255, alpha: 1)
                               : NSColor(srgbRed: 234 / 255, green: 179 / 255, blue: 8 / 255, alpha: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2)
        fill.setFill()
        path.fill()
        border.setStroke()
        path.lineWidth = 1
        path.stroke()
    }

    private func searchRegex(for session: EditorSession) -> NSRegularExpression? {
        return (try? SearchEngine.makeMatcher(query: session.query, replacement: "", options: session.searchOptions))?.regex
    }

    /// 用整行的词法结果着色（仅非纯文本语言触发）
    private func applyTokens(_ result: NSMutableAttributedString, line: Int, startCol: Int,
                             segment: String, font: NSFont, session: EditorSession,
                             palette: SyntaxPalette, cachedFullText: String? = nil) {
        guard !session.languageSpec.isPlainText else { return }
        let fullText = cachedFullText ?? session.file.lineText(at: line)
        let tokens = session.highlightTokens(forLine: line, text: fullText)
        guard !tokens.isEmpty else { return }
        let prefixLen: Int
        if startCol == 0 {
            prefixLen = 0
        } else {
            let chars = Array(fullText)
            prefixLen = chars.prefix(startCol).reduce(0) { $0 + String($1).utf16.count }
        }
        let segLen = (segment as NSString).length
        let segRange = NSRange(location: prefixLen, length: segLen)
        for token in tokens {
            let inter = NSIntersectionRange(token.range, segRange)
            guard inter.length > 0 else { continue }
            let local = NSRange(location: inter.location - prefixLen, length: inter.length)
            switch token.kind {
            case .comment: result.addAttribute(.foregroundColor, value: palette.comment, range: local)
            case .string: result.addAttribute(.foregroundColor, value: palette.string, range: local)
            case .number: result.addAttribute(.foregroundColor, value: palette.number, range: local)
            case .keyword: result.addAttribute(.foregroundColor, value: palette.keyword, range: local)
            case .function: result.addAttribute(.foregroundColor, value: palette.function, range: local)
            case .code: result.addAttribute(.foregroundColor, value: palette.string, range: local)
            case .heading:
                let bold = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
                result.addAttribute(.foregroundColor, value: palette.keyword, range: local)
                result.addAttribute(.font, value: bold, range: local)
            case .emphasis:
                result.addAttribute(.foregroundColor, value: palette.number, range: local)
            }
        }
    }
}

/// 血缘气泡容器：不拦截鼠标事件（pointer-events-none）
final class TooltipPassthroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

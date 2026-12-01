import Foundation
import SwiftUI
import AppKit

extension TextCanvasView {
    // MARK: 绘制

    private func fillRect(_ rect: NSRect, _ color: NSColor) {
        color.setFill()
        NSBezierPath(rect: rect).fill()
    }

    func drawCanvas(_ dirtyRect: NSRect) {
        guard let session = session else { return }
        rebuildLayoutIfNeeded()
        TFNS.editorBG.setFill()
        dirtyRect.fill()
        // 后台布局进行中：先留白，由 SwiftUI 层覆盖进度条
        if isLayouting { return }

        let first = max(0, Int(floor(dirtyRect.minY / lineHeight)))
        let last = min(visualLines.count, Int(ceil(dirtyRect.maxY / lineHeight)) + 1)
        guard first < last else { return }

        let mono = monoFont()
        let numberFont = lineNumberFont()
        let matchRegex: NSRegularExpression? = (!session.query.isEmpty && !session.searchOptions.multiline)
            ? searchRegex(for: session) : nil
        let currentSelection: Selection? = (session.selections.count == 1 && !session.selections[0].isEmpty)
            ? session.selections[0] : nil
        // 不换行且已横向滚动：行号栏贴着可视区左边缘
        let stickyOffset: CGFloat = wrapEnabled ? 0 : max(0, visibleRect.minX)
        let cursorVisualIndices = Set(session.cursors.map { visualIndexOf(cursor: $0) })
        let activeLines = Set(session.cursors.map { $0.line })
        // 只处理与可见行范围相交的选区（选区很多时避免每行都遍历全部）
        let firstDocLine = visualLines[first].docLine
        let lastDocLine = visualLines[min(last, visualLines.count) - 1].docLine
        let visibleSelections = session.selections.filter {
            $0.end.line >= firstDocLine && $0.start.line <= lastDocLine
        }

        // 输入法待选组合词已直接参与软换行布局，这里记录其在文档行中的字符范围用于高亮与下划线渲染
        let activeMarked = activeMarkedSpan

        for visualIndex in first..<last {
            let vl = visualLines[visualIndex]
            let y = CGFloat(visualIndex) * lineHeight

            // 行号：右对齐到 gutterWidth - 16（pr-4）；光标所在行 white/70，其余 #5C6370
            // 横向滚动时行号栏固定在可视区左侧：此时行号在文本之后统一绘制（见循环后）
            if vl.startCol == 0 && gutterWidth > 0 && stickyOffset == 0 {
                let isCursorLine = activeLines.contains(vl.docLine)
                let number = NSString(string: "\(vl.docLine + 1)")
                let numberAttributes: [NSAttributedString.Key: Any] = [
                    .font: numberFont,
                    .foregroundColor: isCursorLine ? TFNS.cursorLineNumber : TFNS.gutterText
                ]
                let numberSize = number.size(withAttributes: numberAttributes)
                number.draw(at: NSPoint(x: stickyOffset + gutterWidth - 16 - numberSize.width,
                                        y: y + max(0, (lineHeight - numberSize.height) / 2)),
                            withAttributes: numberAttributes)
                drawGutterChangeMarker(docLine: vl.docLine, y: y, stickyOffset: stickyOffset, session: session)
            }

            // 选区高亮：每个选区各画各的（列选择已展开成每行一个选区）
            var drewSelection = false
            for sel in visibleSelections where !sel.isEmpty
                && vl.docLine >= sel.start.line && vl.docLine <= sel.end.line {
                let lineStart = (vl.docLine == sel.start.line) ? sel.start.column : 0
                let lineEnd = (vl.docLine == sel.end.line) ? sel.end.column : Int.max
                let selStart = max(vl.startCol, lineStart)
                let selEnd = min(vl.endCol, lineEnd)
                if selEnd > selStart {
                    let x = gutter + xOffset(for: selStart - vl.startCol, in: vl.text)
                    let endX = gutter + xOffset(for: selEnd - vl.startCol, in: vl.text)
                    fillRect(NSRect(x: x, y: y, width: endX - x, height: lineHeight), TFNS.selection)
                    drewSelection = true
                }
            }
            if !drewSelection && cursorVisualIndices.contains(visualIndex) {
                // 预期 UI：当前行文本区背景 rgba(97,175,239,.06)，无左侧竖条
                let left = gutterWidth
                fillRect(NSRect(x: left, y: y, width: max(0, frame.width - left), height: lineHeight),
                         TFNS.lineAccent.withAlphaComponent(0.06))
            }

            // 缩进参考线：每个完整缩进单位的起点画 1px white/7%
            drawIndentGuides(vl: vl, y: y, session: session)

            // 查找命中：黄底 + 1px 边框；当前命中（选区恰为该命中）橙底
            if let regex = matchRegex {
                drawSearchMatches(regex: regex, vl: vl, y: y, current: currentSelection)
            }

            // 括号匹配：配对的两个括号加框，未配对的标红
            if let match = session.bracketMatch {
                drawBracketBox(match.first, matched: match.second != nil, vl: vl, y: y)
                if let second = match.second { drawBracketBox(second, matched: true, vl: vl, y: y) }
            }

            let attr = attributed(vl.text, line: vl.docLine, startCol: vl.startCol, font: mono)
            // 若当前视觉行包含输入法待选词区间，先绘制待选词圆角高亮底框并为其添加下划线
            if let m = activeMarked, vl.docLine == m.docLine {
                let mStart = m.col
                let mEnd = m.col + m.text.count
                let ovStart = max(vl.startCol, mStart)
                let ovEnd = min(vl.endCol, mEnd)
                if ovEnd > ovStart {
                    let localStart = ovStart - vl.startCol
                    let localEnd = ovEnd - vl.startCol
                    let sx = gutter + xOffset(for: localStart, in: vl.text)
                    let ex = gutter + xOffset(for: localEnd, in: vl.text)
                    let bgRect = NSRect(x: sx - 1, y: y + 1, width: max(2, ex - sx + 2), height: lineHeight - 2)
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
            if LineageAnchor.hasAnchor(vl.text) {
                // 血缘胶囊行：普通文本 run 与内联胶囊交替绘制
                for piece in pieces(of: vl.text) {
                    let px = gutter + piece.x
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
                        // 锚点行的文本段也绘制空白字符标记
                        drawInvisibles(in: String(vl.text[from..<to]), y: y, startX: px,
                                       lineEnd: piece.endCol == vl.text.count && isLastSegment(visualIndex))
                    }
                }
            } else {
                attr.draw(at: NSPoint(x: gutter, y: y + textYOffset))
                drawInvisibles(in: vl.text, y: y, lineEnd: isLastSegment(visualIndex))
            }
        }

        if stickyOffset > 0 && gutterWidth > 0 {
            // 盖住从行号栏下面滚过的文本，再绘制行号
            fillRect(NSRect(x: stickyOffset, y: dirtyRect.minY, width: gutterWidth, height: dirtyRect.height),
                     TFNS.editorBG)
            for visualIndex in first..<last {
                let vl = visualLines[visualIndex]
                guard vl.startCol == 0 else { continue }
                let y = CGFloat(visualIndex) * lineHeight
                let isCursorLine = activeLines.contains(vl.docLine)
                let number = NSString(string: "\(vl.docLine + 1)")
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: numberFont,
                    .foregroundColor: isCursorLine ? TFNS.cursorLineNumber : TFNS.gutterText
                ]
                let size = number.size(withAttributes: attrs)
                number.draw(at: NSPoint(x: stickyOffset + gutterWidth - 16 - size.width,
                                        y: y + max(0, (lineHeight - size.height) / 2)),
                            withAttributes: attrs)
                drawGutterChangeMarker(docLine: vl.docLine, y: y, stickyOffset: stickyOffset, session: session)
            }
        }

        // 行号栏右侧分隔线（border-r border-white/5）
        if gutterWidth > 0 {
            fillRect(NSRect(x: stickyOffset + gutterWidth - 1, y: dirtyRect.minY, width: 1, height: dirtyRect.height),
                     TFNS.hairline)
        }



        // 光标：2px / blue-400 / animate-pulse（输入法待选态下自动跟随待选词末尾折行）
        let color = TFNS.blue400.withAlphaComponent(cursorAlpha())
        for (index, cursor) in session.cursors.enumerated() {
            let displayCursor: CursorPosition = {
                if index == 0, let m = activeMarked, m.docLine == cursor.line {
                    return CursorPosition(line: cursor.line, column: m.col + m.text.count)
                }
                return cursor
            }()
            let vp = visualPosition(for: displayCursor)
            let y = CGFloat(vp.visualIndex) * lineHeight
            fillRect(NSRect(x: vp.x, y: y + 1, width: 2, height: lineHeight - 2), color)
        }
    }

    /// 行号槽右侧 Git 风格变更竖条（新增行绿色、修改行蓝色，保存后自动清除）
    private func drawGutterChangeMarker(docLine: Int, y: CGFloat, stickyOffset: CGFloat, session: EditorSession) {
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
            fillRect(NSRect(x: stickyOffset + gutterWidth - 4, y: y + 1, width: 3, height: lineHeight - 2), color)
        }
    }

    /// 括号匹配高亮：在括号字符所在的格子上画框
    private func drawBracketBox(_ position: CursorPosition, matched: Bool, vl: VisualLine, y: CGFloat) {
        guard vl.docLine == position.line, position.column >= vl.startCol, position.column < vl.endCol else { return }
        let x = gutter + xOffset(for: position.column - vl.startCol, in: vl.text)
        let endX = gutter + xOffset(for: position.column + 1 - vl.startCol, in: vl.text)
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
        static let margin: CGFloat = 4       // mx-1
        static let hPad: CGFloat = 8         // px-2
        static let border: CGFloat = 1
        static let icon: CGFloat = 12        // w-3
        static let gap: CGFloat = 4          // gap-1
        static let titleFont = TFFont.mono(12)
        static let tagFont = NSFont.systemFont(ofSize: 11, weight: .semibold)

        private static let lock = NSLock()
        private static var cache: [String: CGFloat] = [:]

        static func textWidth(_ text: String, font: NSFont) -> CGFloat {
            (text as NSString).size(withAttributes: [.font: font]).width
        }

        /// 胶囊总占宽（含左右 margin）；线程安全，布局线程也会调用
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

    /// 绘制一个内联胶囊：rounded-full / bg blue-500/10 / border blue-500/30 / 图标 + 标题 + #标签
    private func drawPill(_ span: LineageAnchor.Span, x: CGFloat, y: CGFloat, hovered: Bool) {
        let width = pillWidth(span)
        let rect = NSRect(x: x + PillMetric.margin, y: y + 2,
                          width: width - PillMetric.margin * 2, height: lineHeight - 4)
        let radius = rect.height / 2

        // 悬停：pulse-blue（1.5s 循环，向外扩散 4px 的淡蓝光圈）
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

    // MARK: 血缘气泡（hover Tooltip：w-64 / #252526 / 淡入）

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
        // top-full mt-2 left-0：位于胶囊正下方 8px，左对齐
        var cardX = rect.minX
        var cardY = rect.maxY + 8
        cardX = min(cardX, bounds.width - 8 - card.width)
        cardX = max(8, cardX)
        // 下方放不下时翻到胶囊上方
        if cardY + card.height > visibleRect.maxY {
            cardY = max(visibleRect.minY + 4, rect.minY - 8 - card.height)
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

    /// 不可见字符渲染：空格 -> 中点，tab -> 箭头
    /// 该视觉行是否是所在文档行的最后一段（用于画换行符标记）
    private func isLastSegment(_ visualIndex: Int) -> Bool {
        visualIndex + 1 >= visualLines.count || visualLines[visualIndex + 1].docLine != visualLines[visualIndex].docLine
    }

    private func drawInvisibles(in text: String, y: CGFloat, startX: CGFloat? = nil, lineEnd: Bool = false) {
        guard let store = store, store.showInvisibles else { return }
        let originX = startX ?? gutter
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
                dot.draw(at: NSPoint(x: originX + x + (chW - dotW) / 2, y: y + textYOffset), withAttributes: attrs)
            } else if ch == "\t" {
                ("→" as NSString).draw(at: NSPoint(x: originX + x, y: y + textYOffset), withAttributes: attrs)
            }
            x += chW
        }
        if lineEnd {
            // 换行符标记（与空格点、Tab 箭头同色）
            ("↵" as NSString).draw(at: NSPoint(x: originX + x + 2, y: y + textYOffset), withAttributes: attrs)
        }
    }

    func attributed(_ text: String, line: Int, startCol: Int = 0, font: NSFont) -> NSAttributedString {
        guard let session = session else { return NSAttributedString(string: text) }

        // 含血缘锚点的行：用等长空格遮蔽锚点语法后再做高亮，
        // 避免锚点 URL 里的 `//` 被当成注释把整行后半段染灰（UTF-16 长度不变，NSRange 仍与原文对齐）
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
        if (store?.enableSyntaxHighlight ?? true) && !isMarkedLine {
            applyTokens(result, line: line, startCol: startCol, segment: source, font: font, session: session, palette: palette)
        }

        return result
    }

    /// 缩进参考线（预期 UI：.ig，每 4 列一条 1px、white/7%）
    private func drawIndentGuides(vl: VisualLine, y: CGFloat, session: EditorSession) {
        guard vl.startCol == 0 else { return }
        let width = max(1, session.indentStyle.width)
        var cols = 0
        for ch in vl.text {
            if ch == " " { cols += 1 } else if ch == "\t" { cols += width } else { break }
        }
        // 全空白行不画
        if vl.text.allSatisfy({ $0 == " " || $0 == "\t" }) { return }
        let levels = cols / width
        guard levels > 0 else { return }
        let unit = charWidth(" ") * CGFloat(session.indentStyle.useSpaces ? width : 1)
        let color = TFNS.indentGuide
        for level in 0..<levels {
            fillRect(NSRect(x: gutter + CGFloat(level) * unit, y: y, width: 1, height: lineHeight), color)
        }
    }

    private func drawSearchMatches(regex: NSRegularExpression, vl: VisualLine, y: CGFloat, current: Selection?) {
        let text = vl.text
        guard !text.isEmpty else { return }
        let ns = text as NSString
        for match in regex.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length)) {
            guard match.range.length > 0, let range = Range(match.range, in: text) else { continue }
            let startCol = text.distance(from: text.startIndex, to: range.lowerBound)
            let endCol = text.distance(from: text.startIndex, to: range.upperBound)
            let x = gutter + xOffset(for: startCol, in: text)
            let endX = gutter + xOffset(for: endCol, in: text)
            var isCurrent = false
            if let sel = current, sel.start.line == vl.docLine, sel.end.line == vl.docLine,
               sel.start.column == vl.startCol + startCol, sel.end.column == vl.startCol + endCol {
                isCurrent = true
            }
            let rect = NSRect(x: x, y: y + 2, width: max(2, endX - x), height: lineHeight - 4)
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
    }

    private func searchRegex(for session: EditorSession) -> NSRegularExpression? {
        // 与查找引擎使用同一套选项（区分大小写 / 全词 / 正则），保证高亮与结果一致
        return (try? SearchEngine.makeMatcher(query: session.query, replacement: "", options: session.searchOptions))?.regex
    }

    /// 用整行的词法结果着色：折行后的后续片段也能保持跨行状态（注释 / 字符串 / 围栏代码）
    private func applyTokens(_ result: NSMutableAttributedString, line: Int, startCol: Int,
                             segment: String, font: NSFont, session: EditorSession, palette: SyntaxPalette) {
        guard session.languageSpec.isPlainText == false || !session.languageSpec.id.isEmpty else { return }
        let fullText = session.file.lineText(at: line)
        let tokens = session.highlightTokens(forLine: line, text: fullText)
        guard !tokens.isEmpty else { return }
        // 片段在整行中的 UTF-16 起点
        let chars = Array(fullText)
        let prefixLen = chars.prefix(startCol).reduce(0) { $0 + String($1).utf16.count }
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

    /// （旧）逐行正则高亮，已由 applyTokens 取代，保留仅供对照
    private func applySyntaxHighlight(_ result: NSMutableAttributedString, text: String) {
        guard text.utf16.count > 0 else { return }
        let full = NSRange(text.startIndex..., in: text)

        for m in SyntaxRegex.comment.matches(in: text, options: [], range: full) {
            result.addAttribute(.foregroundColor, value: SyntaxColor.comment, range: m.range)
        }
        for m in SyntaxRegex.string.matches(in: text, options: [], range: full) {
            result.addAttribute(.foregroundColor, value: SyntaxColor.string, range: m.range)
        }
        for m in SyntaxRegex.number.matches(in: text, options: [], range: full) {
            result.addAttribute(.foregroundColor, value: SyntaxColor.number, range: m.range)
        }
        for m in SyntaxRegex.keyword.matches(in: text, options: [], range: full) {
            result.addAttribute(.foregroundColor, value: SyntaxColor.keyword, range: m.range)
        }
        for m in SyntaxRegex.function.matches(in: text, options: [], range: full) {
            result.addAttribute(.foregroundColor, value: SyntaxColor.function, range: m.range)
        }
    }

}

/// 血缘气泡容器：不拦截鼠标事件（pointer-events-none）
final class TooltipPassthroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

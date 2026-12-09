import Foundation
import SwiftUI
import AppKit

extension TextCanvasView: NSTextInputClient {
    // MARK: 交互

    func handleRightMouseDown(with event: NSEvent) {
        onRightClick?()
    }

    func handleMouseDown(with event: NSEvent) {
        guard let session = session else { return }
        commitMarkedTextIfNeeded()
        window?.makeFirstResponder(self)
        clearHoverPill()
        let position = position(at: event)
        let flags = event.modifierFlags

        if flags.contains(.command) {
            // Cmd + 单击：添加/移除光标（多光标）
            session.addCursor(at: position)
            dragAnchor = nil
            columnDragAnchor = nil
        } else if flags.contains(.option) {
            // Option + 单击/拖拽：列选择（矩形选择）
            session.updateColumnSelection(anchor: position, cursor: position)
            columnDragAnchor = position
            dragAnchor = nil
        } else if event.clickCount == 2 {
            // 双击：智能选词
            session.selectWord(at: position)
            dragAnchor = nil
            columnDragAnchor = nil
        } else if event.clickCount == 3 {
            // 三击：选中整行
            session.selectLine(at: position)
            dragAnchor = nil
            columnDragAnchor = nil
        } else if flags.contains(.shift) {
            // Shift 点击：扩展选区（保持锚点）
            let anchor = session.selections.first?.anchor ?? position
            session.extendSelection(to: position)
            dragAnchor = anchor
            columnDragAnchor = nil
        } else {
            // 普通点击：定位光标，准备拖选
            session.setCaret(position)
            dragAnchor = position
            columnDragAnchor = nil
        }
        emitCaretPreviewSync()
        setNeedsDisplay(bounds)
    }

    func handleMouseDragged(with event: NSEvent) {
        guard let session = session else { return }
        let viewPt = convert(event.locationInWindow, from: nil)
        if viewPt.y < 0 {
            _ = stepAnchor(byPixels: viewPt.y * 0.5)
        } else if viewPt.y > bounds.height {
            _ = stepAnchor(byPixels: (viewPt.y - bounds.height) * 0.5)
        }
        let position = position(at: event)
        if let colAnchor = columnDragAnchor {
            // 列选择拖拽：更新矩形选区
            session.updateColumnSelection(anchor: colAnchor, cursor: position)
        } else if let anchor = dragAnchor {
            // 普通拖选
            session.dragSelection(anchor: anchor, head: position)
        }
        setNeedsDisplay(bounds)
    }

    func handleMouseUp(with event: NSEvent) {
        dragAnchor = nil
        columnDragAnchor = nil
    }

    private func position(at event: NSEvent) -> CursorPosition {
        guard session != nil else { return CursorPosition(line: 0, column: 0) }
        rebuildLayoutIfNeeded()
        let point = convert(event.locationInWindow, from: nil)
        let vl = visualLine(atViewY: point.y)
        let colInLine = column(forX: point.x - gutter + scrollOffsetX, in: vl.text)
        return CursorPosition(line: vl.docLine, column: vl.startCol + colInLine)
    }

    func rebuildTrackingAreas() {
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }



    func handleMouseMoved(with event: NSEvent) {
        guard session != nil, store != nil else { return }
        rebuildLayoutIfNeeded()
        let point = convert(event.locationInWindow, from: nil)
        guard point.y >= 0, point.y <= bounds.height else {
            clearHoverPill()
            return
        }
        let vl = visualLine(atViewY: point.y)
        guard point.y >= vl.y && point.y < vl.y + safeLineHeight else {
            clearHoverPill()
            return
        }
        if LineageAnchor.hasAnchor(vl.text) {
            let y = vl.y
            let textOriginX = gutter - scrollOffsetX
            for piece in pieces(of: vl.text) {
                guard let span = piece.span else { continue }
                let rect = NSRect(x: textOriginX + piece.x + PillMetric.margin, y: y + 2,
                                  width: piece.width - PillMetric.margin * 2, height: safeLineHeight - 4)
                if rect.contains(point) {
                    showHoverPill(docLine: vl.docLine, startCol: vl.startCol + span.start,
                                  clipID: span.clipID, rect: rect)
                    return
                }
            }
        }
        clearHoverPill()
    }

    // MARK: 键盘 / 输入法

    func handleKeyDown(with event: NSEvent) {
        clearHoverPill()
        if handleShortcut(event) {
            rebuildLayoutIfNeeded()
            ensureCaretVisible()
            emitCaretPreviewSync()
            setNeedsDisplay(bounds)
            return
        }
        interpretKeyEvents([event])
    }

    /// 处理编辑器快捷键（返回 true 表示已消费该按键）
    private func handleShortcut(_ event: NSEvent) -> Bool {
        guard let session = session else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let cmd = flags.contains(.command)
        let ctrl = flags.contains(.control)
        let shift = flags.contains(.shift)
        let opt = flags.contains(.option)
        let code = event.keyCode

        // Option + ↑/↓：上下移动当前行
        if opt && !cmd && !ctrl && !shift && code == 126 {
            session.moveLineUp()
            return true
        }
        if opt && !cmd && !ctrl && !shift && code == 125 {
            session.moveLineDown()
            return true
        }

        // 其余快捷键不涉及 Option（避免干扰输入法特殊字符输入）
        guard !opt else { return false }

        // ⌘A / ⌃A 全选
        if (cmd || ctrl) && !shift && code == 0 {
            session.selectAll()
            return true
        }
        // ⌘Z / ⌘⇧Z 撤销/重做
        if cmd && !ctrl && code == 6 {
            if shift { session.redo() } else { session.undo() }
            return true
        }
        // ⌘D 选中下一个相同单词（多光标）
        if cmd && !ctrl && !shift && code == 2 {
            session.selectNextOccurrence()
            return true
        }
        // ⌃⇧L 选中所有匹配项
        if ctrl && shift && !cmd && code == 37 {
            session.selectAllOccurrences()
            return true
        }
        // ⌘⇧D 复制行
        if cmd && shift && !ctrl && code == 2 {
            session.duplicateLine()
            return true
        }
        // ⌃⇧K 删除行
        if ctrl && shift && !cmd && code == 40 {
            session.deleteLines()
            return true
        }
        // ⌘J 合并行
        if cmd && !ctrl && !shift && code == 38 {
            session.joinLine()
            return true
        }
        // ⌘/ 切换注释
        if cmd && !ctrl && !shift && code == 44 {
            session.toggleComment()
            return true
        }
        // ⌘] / ⌘[ 缩进 / 反缩进当前行或选区
        if cmd && !ctrl && !shift && code == 30 {
            session.indent()
            return true
        }
        if cmd && !ctrl && !shift && code == 33 {
            session.outdent()
            return true
        }
        // ⌘← / ⌘→（含 ⇧）、⌘↑ / ⌘↓ 由 doCommand 的 moveToBeginningOfLine 等选择子处理
        // ⌘⏎ / ⌘⇧⏎ 上下插空行
        if cmd && !ctrl && (code == 36 || code == 76) {
            if shift { session.insertLineAbove() } else { session.insertLineBelow() }
            return true
        }
        return false
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        guard let session = session else { return }
        let text: String
        if let plain = string as? String { text = plain }
        else if let attributed = string as? NSAttributedString { text = attributed.string }
        else { return }
        // 输入法整段提交一律断开撤销合并，也不触发括号自动补全
        let composed = markedText != nil
        markedText = nil  // 确认输入，清除候选
        session.insert(text, kind: composed ? .paste : .typing)
        if text == "@", let cursor = session.cursors.first {
            session.completion = CompletionRequest(line: cursor.line, column: cursor.column)
        }
        rebuildLayoutIfNeeded()
        ensureCaretVisible()
        emitCaretPreviewSync()
        setNeedsDisplay(bounds)
    }

    func handleDoCommand(by selector: Selector) -> Bool {
        guard let session = session else { return false }
        session.pageLines = safeClampedInt(bounds.height / max(1, lineHeight), min: 4, max: 10000)
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): session.insertNewline()
        case #selector(NSResponder.insertTab(_:)): session.indent()
        case #selector(NSResponder.insertBacktab(_:)): session.outdent()
        case #selector(NSResponder.moveWordLeft(_:)): session.moveWord(left: true)
        case #selector(NSResponder.moveWordRight(_:)): session.moveWord(left: false)
        case #selector(NSResponder.moveWordLeftAndModifySelection(_:)): session.moveWord(left: true, extend: true)
        case #selector(NSResponder.moveWordRightAndModifySelection(_:)): session.moveWord(left: false, extend: true)
        case #selector(NSResponder.moveToBeginningOfLine(_:)),
             #selector(NSResponder.moveToLeftEndOfLine(_:)): session.moveToLineStart()
        case #selector(NSResponder.moveToEndOfLine(_:)),
             #selector(NSResponder.moveToRightEndOfLine(_:)): session.moveToLineEnd()
        case #selector(NSResponder.moveToBeginningOfLineAndModifySelection(_:)),
             #selector(NSResponder.moveToLeftEndOfLineAndModifySelection(_:)): session.moveToLineStart(extend: true)
        case #selector(NSResponder.moveToEndOfLineAndModifySelection(_:)),
             #selector(NSResponder.moveToRightEndOfLineAndModifySelection(_:)): session.moveToLineEnd(extend: true)
        case #selector(NSResponder.moveToBeginningOfDocument(_:)): session.moveToDocumentStart()
        case #selector(NSResponder.moveToEndOfDocument(_:)): session.moveToDocumentEnd()
        case #selector(NSResponder.moveToBeginningOfDocumentAndModifySelection(_:)): session.moveToDocumentStart(extend: true)
        case #selector(NSResponder.moveToEndOfDocumentAndModifySelection(_:)): session.moveToDocumentEnd(extend: true)
        case #selector(NSResponder.pageUp(_:)), #selector(NSResponder.scrollPageUp(_:)): session.movePage(up: true)
        case #selector(NSResponder.pageDown(_:)), #selector(NSResponder.scrollPageDown(_:)): session.movePage(up: false)
        case #selector(NSResponder.pageUpAndModifySelection(_:)): session.movePage(up: true, extend: true)
        case #selector(NSResponder.pageDownAndModifySelection(_:)): session.movePage(up: false, extend: true)
        case #selector(NSResponder.deleteWordBackward(_:)): session.deleteWordBackward()
        case #selector(NSResponder.deleteWordForward(_:)): session.deleteWordForward()
        case #selector(NSResponder.deleteToBeginningOfLine(_:)): session.deleteToBeginningOfLine()
        case #selector(NSResponder.deleteToEndOfLine(_:)): session.deleteToEndOfLine()
        case #selector(NSResponder.scrollToBeginningOfDocument(_:)):
            // Home：默认沿用 macOS 习惯（滚动到文首）；设置里可改为移动光标到行首
            if store?.homeEndMovesCursor == true { session.moveToLineStart() } else { session.scroll(to: 0) }
        case #selector(NSResponder.scrollToEndOfDocument(_:)):
            if store?.homeEndMovesCursor == true { session.moveToLineEnd() }
            else { session.scroll(to: max(0, session.file.lineCount - 1)) }
        case #selector(NSResponder.deleteBackward(_:)): session.deleteBackward()
        case #selector(NSResponder.deleteForward(_:)): session.deleteForward()
        case #selector(NSResponder.moveUp(_:)): session.move(.up)
        case #selector(NSResponder.moveDown(_:)): session.move(.down)
        case #selector(NSResponder.moveLeft(_:)): session.move(.left)
        case #selector(NSResponder.moveRight(_:)): session.move(.right)
        case #selector(NSResponder.moveUpAndModifySelection(_:)): session.moveExtend(.up)
        case #selector(NSResponder.moveDownAndModifySelection(_:)): session.moveExtend(.down)
        case #selector(NSResponder.moveLeftAndModifySelection(_:)): session.moveExtend(.left)
        case #selector(NSResponder.moveRightAndModifySelection(_:)): session.moveExtend(.right)
        case #selector(NSResponder.cancelOperation(_:)): session.completion = nil
        default: return false
        }
        rebuildLayoutIfNeeded()
        ensureCaretVisible()
        emitCaretPreviewSync()
        setNeedsDisplay(bounds)
        return true
    }

    @objc func copy(_ sender: Any?) {
        guard let session = session else { return }
        let text = session.hasSelection
            ? session.selectedText()
            : session.file.lineText(at: session.cursors.first?.line ?? 0)
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc func cut(_ sender: Any?) {
        guard let session = session else { return }
        if session.hasSelection {
            let text = session.selectedText()
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            session.deleteSelection()
        } else {
            // 无选区：剪切整行（与无选区复制整行对称）
            let line = session.cursors.first?.line ?? 0
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(session.file.lineText(at: line), forType: .string)
            session.deleteLines()
        }
        needsDisplay = true
    }

    @objc func paste(_ sender: Any?) {
        guard let session = session, let store = store else { return }
        let text = NSPasteboard.general.string(forType: .string) ?? ""
        guard !text.isEmpty else { return }
        session.insert(text, kind: .paste)
        if let clip = store.clips.first(where: { $0.plain == text }) {
            store.bind(clipID: clip.id, to: session.documentID, type: .paste,
                       line: session.cursors.first?.line ?? 0)
        }
        needsDisplay = true
    }

    func handleSelectAll(_ sender: Any?) {
        guard let session = session else { return }
        session.selectAll()
        needsDisplay = true
    }

    // MARK: NSTextInputClient

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let next: String
        if let plain = string as? String { next = plain }
        else if let attributed = string as? NSAttributedString { next = attributed.string }
        else { next = "" }
        markedText = next.isEmpty ? nil : next
        updateSize()
        needsDisplay = true
    }

    func unmarkText() {
        markedText = nil
        updateSize()
        needsDisplay = true
    }

    func selectedRange() -> NSRange {
        guard let cursor = session?.cursors.first else { return NSRange(location: 0, length: 0) }
        return NSRange(location: cursor.column, length: 0)
    }

    func markedRange() -> NSRange {
        guard let marked = markedText, let cursor = session?.cursors.first else {
            return NSRange(location: NSNotFound, length: 0)
        }
        return NSRange(location: cursor.column, length: (marked as NSString).length)
    }

    func hasMarkedText() -> Bool { markedText != nil }

    func attributedSubstring(forProposedRange range: NSRange,
                             actualRange: NSRangePointer?) -> NSAttributedString? {
        guard let session = session, let cursor = session.cursors.first else { return nil }
        let text = session.file.lineText(at: cursor.line)
        return NSAttributedString(string: text)
    }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }

    func firstRect(forCharacterRange range: NSRange,
                   actualRange: NSRangePointer?) -> NSRect {
        guard let session = session, let cursor = session.cursors.first else { return .zero }
        rebuildLayoutIfNeeded()
        let anchorCursor: CursorPosition = {
            if let m = activeMarkedSpan, m.docLine == cursor.line {
                return CursorPosition(line: cursor.line, column: m.col)
            }
            return cursor
        }()
        let (subLine, x) = subLineAndX(for: anchorCursor)
        let y = viewY(forDocLine: anchorCursor.line, subLine: subLine) ?? 0
        let rect = NSRect(x: x - scrollOffsetX,
                          y: y,
                          width: 2, height: safeLineHeight)
        return window?.convertToScreen(convert(rect, to: nil)) ?? rect
    }

    func characterIndex(for point: NSPoint) -> Int { 0 }
}

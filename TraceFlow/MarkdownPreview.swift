import Foundation
import SwiftUI
import AppKit

// MARK: - Markdown 预览

struct MarkdownPreview: NSViewRepresentable {
    @ObservedObject var session: EditorSession

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = false
        scroll.drawsBackground = true
        scroll.backgroundColor = TFNS.editorBG
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 400))
        textView.drawsBackground = true
        textView.backgroundColor = TFNS.editorBG
        textView.isEditable = false
        textView.isSelectable = true
        textView.textContainerInset = NSSize(width: 12, height: 12)
        textView.autoresizingMask = [.width]
        scroll.documentView = textView
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? NSTextView else { return }
        textView.textStorage?.setAttributedString(build())
    }

    private func build() -> NSAttributedString {
        let result = NSMutableAttributedString()
        let body = NSFont.systemFont(ofSize: 12)
        let mono = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        for line in session.file.previewLines() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let level = trimmed.prefix { $0 == "#" }.count
            let font: NSFont
            if level > 0, level <= 6 {
                font = NSFont.boldSystemFont(ofSize: CGFloat(19 - level * 2))
            } else if trimmed.hasPrefix("```") || trimmed.hasPrefix("    ") {
                font = mono
            } else {
                font = body
            }
            let content = level > 0
                ? String(trimmed.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces))
                : line
            result.append(NSAttributedString(string: content + "\n", attributes: [
                .font: font,
                .foregroundColor: level > 0 ? TFNS.hex(0xC678DD) : TFNS.text
            ]))
        }
        return result
    }
}

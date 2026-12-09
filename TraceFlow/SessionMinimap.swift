import Foundation
import SwiftUI

// MARK: - Minimap（w-24 / pt-4 / 2px 色块 + 2px 间距 / 64px 滑块）

private final class MinimapCache {
    struct Bar {
        let row: Int
        let width: CGFloat
        let indent: CGFloat
        let color: Color
        let height: CGFloat
    }
    var key = ""
    var bars: [Bar] = []
}

/// 真实实现；仅本文件使用。重命名为 SessionMinimapView，避免与新入口视图 EditorWorkspaceView.swift 中的原型 MinimapView 重名
struct SessionMinimapView: View {
    @ObservedObject var session: EditorSession
    @State private var cache = MinimapCache()
    @State private var sliderHover = false

    // 预期 UI：宽 88、上下内边距 6、色块 3px + 间距 2px、视口滑块 132px
    private let topPad: CGFloat = 6
    private let rowPitch: CGFloat = 5
    private let sliderMax: CGFloat = 132

    private enum Palette {
        // 预期 UI：色块统一为 rgba(171,178,191,.35)，仅血缘行用蓝色
        static let comment = Color(red: 171 / 255, green: 178 / 255, blue: 191 / 255).opacity(0.35)
        static let keyword = comment
        static let string = comment
        static let number = comment
        static let tag = comment
        static let text = comment
        static let anchor = Color(hex: 0x3B82F6).opacity(0.5)
    }

    private static let keywordHeads: Set<String> = [
        "import", "const", "let", "var", "function", "return", "class", "def", "export",
        "if", "else", "for", "while", "struct", "enum", "func", "interface", "type"
    ]

    // MARK: 几何换算

    /// 缩略图内容高度（文档很短时不撑满整条轨道）
    private func contentHeight(total: Int, viewHeight: CGFloat) -> CGFloat {
        min(max(0, viewHeight - topPad), CGFloat(total) * rowPitch)
    }

    private func sliderHeight(content: CGFloat) -> CGFloat {
        min(sliderMax, max(8, content))
    }

    private func sliderY(total: Int, content: CGFloat, sliderH: CGFloat) -> CGFloat {
        let line = min(max(0, session.scrollLine), max(0, total - 1))
        let ratio = CGFloat(line) / CGFloat(max(1, total - 1))
        return topPad + ratio * max(0, content - sliderH)
    }

    /// 拖动位置（滑块中心对准指针）-> 目标行
    private func line(atY y: CGFloat, total: Int, content: CGFloat, sliderH: CGFloat) -> Int {
        let usable = max(1, content - sliderH)
        let ratio = min(1, max(0, (y - topPad - sliderH / 2) / usable))
        return Int(ratio * CGFloat(max(0, total - 1)))
    }

    var body: some View {
        GeometryReader { geometry in
            let total = max(1, session.file.lineCount)
            let content = contentHeight(total: total, viewHeight: geometry.size.height)
            let sliderH = sliderHeight(content: content)
            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    drawBlocks(&context, size: size, total: total)
                }
                Rectangle()
                    .fill(sliderHover ? TF.surfaceActive : TF.surfaceHover)
                    .frame(height: sliderH)
                    .offset(y: sliderY(total: total, content: content, sliderH: sliderH))
                    .onHover { sliderHover = $0 }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        session.scroll(to: line(atY: value.location.y, total: total,
                                                content: content, sliderH: sliderH),
                                       animated: false)
                    }
            )
        }
        .frame(width: 88)
        .background(TF.editorBG)
        .overlay(alignment: .leading) { Rectangle().fill(TF.hairline).frame(width: 1) }
    }

    // MARK: 绘制

    private func drawBlocks(_ context: inout GraphicsContext, size: CGSize, total: Int) {
        let rows = max(1, Int((size.height - topPad) / rowPitch))
        let key = "\(session.id)-\(session.contentRevision)-\(total)-\(rows)"
        if cache.key != key {
            rebuild(total: total, rows: rows)
            cache.key = key
        }
        let maxWidth = size.width - 22
        for bar in cache.bars {
            let rect = CGRect(x: 8 + bar.indent,
                              y: topPad + CGFloat(bar.row) * rowPitch,
                              width: max(2, min(bar.width, maxWidth - bar.indent)),
                              height: bar.height)
            context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(bar.color))
        }

        // 搜索命中：右缘橙色刻度
        if !session.matches.isEmpty {
            let content = min(size.height - topPad, CGFloat(total) * rowPitch)
            for (index, hit) in session.matches.prefix(500).enumerated() {
                let ratio = CGFloat(hit.start.line) / CGFloat(max(1, total - 1))
                let y = topPad + ratio * content
                let isCurrent = session.currentMatchIndex == index
                // 命中刻度：右缘 3px、宽 8；当前命中橙色略高
                context.fill(Path(CGRect(x: size.width - 11, y: y, width: 8, height: isCurrent ? 4 : 3)),
                             with: .color(isCurrent ? Color(hex: 0xFB923C) : Color(hex: 0xEAB308)))
            }
        }
    }

    private func rebuild(total: Int, rows: Int) {
        var bars: [MinimapCache.Bar] = []
        let used = min(total, rows)
        bars.reserveCapacity(used)
        for row in 0..<used {
            let line = used >= total ? row : Int(Double(row) * Double(total) / Double(used))
            let rawText = session.file.lineText(at: line)
            let text = rawText.count > 120 ? String(rawText.prefix(120)) : rawText
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let (color, _) = classify(trimmed, original: text)
            let width = max(6, min(CGFloat(trimmed.count), 80) / 80 * 80)
            let indentCount = text.prefix(while: { $0 == " " || $0 == "\t" }).count
            let indent = min(24, CGFloat(indentCount) * 2)
            bars.append(MinimapCache.Bar(row: row, width: width, indent: indent,
                                         color: color, height: 3))
        }
        cache.bars = bars
    }

    private func classify(_ trimmed: String, original: String) -> (Color, Bool) {
        if LineageAnchor.hasAnchor(original) { return (Palette.anchor, true) }
        if trimmed.hasPrefix("//") || trimmed.hasPrefix("/*") || trimmed.hasPrefix("*") {
            return (Palette.comment, false)
        }
        if trimmed.hasPrefix("#") { return (Palette.keyword, false) }
        let head = trimmed.prefix(while: { $0.isLetter }).lowercased()
        if Self.keywordHeads.contains(head) { return (Palette.keyword, false) }
        if trimmed.contains("\"") || trimmed.contains("'") { return (Palette.string, false) }
        if let first = trimmed.first, first.isNumber { return (Palette.number, false) }
        if trimmed.hasPrefix("<") { return (Palette.tag, false) }
        return (Palette.text, false)
    }
}

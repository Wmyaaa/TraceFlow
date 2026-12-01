import Foundation
import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - macOS 12 兼容深色多行输入框（替代在 macOS 12 露出白底的 SwiftUI TextEditor）

private struct DarkMultilineTextField: NSViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = TFNS.editorBG

        let tv = NSTextView()
        tv.isRichText = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.drawsBackground = true
        tv.backgroundColor = TFNS.editorBG
        tv.textColor = TFNS.imeText
        tv.insertionPointColor = TFNS.blue400
        tv.font = NSFont.systemFont(ofSize: 12)
        tv.textContainerInset = NSSize(width: 4, height: 5)
        tv.autoresizingMask = [.width]
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.textContainer?.widthTracksTextView = true
        tv.delegate = context.coordinator
        tv.string = text
        scroll.documentView = tv
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.text = $text
        if let tv = scroll.documentView as? NSTextView, tv.string != text {
            tv.string = text
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }
        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            if text.wrappedValue != tv.string { text.wrappedValue = tv.string }
        }
    }
}

// MARK: - 左侧元件库与剪贴板血缘面板

struct DiagramPaletteSidebar: View {
    @EnvironmentObject var store: Store
    @ObservedObject var session: DiagramSession
    private let columns = [GridItem(.flexible(), spacing: 7), GridItem(.flexible(), spacing: 7)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    sectionHeader("国标流程图元件", hint: "拖入画布 / 点击")
                    LazyVGrid(columns: columns, spacing: 7) {
                        ForEach(FlowShape.allCases) { shape in
                            PaletteShapeCard(shape: shape)
                                .onTapGesture {
                                    let c = CGPoint(x: (320 - session.viewportOffset.x) / session.viewportZoom,
                                                    y: (240 - session.viewportOffset.y) / session.viewportZoom)
                                    session.addNode(shape: shape, centeredAt: c)
                                }
                                .onDrag { NSItemProvider(object: DiagramDragPayload.encode(shape: shape) as NSString) }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    sectionHeader("剪贴板血缘", hint: "拖至节点挂载")
                    let recentClips = Array(store.clips.prefix(6))
                    if recentClips.isEmpty {
                        Text("暂无剪贴板条目；复制任意内容后将自动出现在此，拖入画布即可建立血缘。")
                            .font(.system(size: 11))
                            .foregroundColor(TF.inkSubtle)
                            .padding(.vertical, 6)
                    } else {
                        ForEach(recentClips) { clip in
                            PaletteClipCard(clip: clip)
                                .onTapGesture {
                                    if session.selectedNodeIDs.count == 1, let nid = session.selectedNodeIDs.first {
                                        session.attachClip(clip, toNode: nid)
                                    } else {
                                        let c = CGPoint(x: (320 - session.viewportOffset.x) / session.viewportZoom,
                                                        y: (240 - session.viewportOffset.y) / session.viewportZoom)
                                        session.addClipNode(clip: clip, centeredAt: c)
                                    }
                                }
                                .onDrag { NSItemProvider(object: DiagramDragPayload.encode(clipID: clip.id) as NSString) }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    sectionHeader("快速示例模板", hint: "可撤销")
                    ForEach(FlowDiagramDocument.Template.allCases) { tpl in
                        Button { session.loadTemplate(tpl) } label: {
                            HStack(spacing: 6) {
                                Image(systemName: tpl == .blank ? "plus.square" : "sparkles")
                                    .font(.system(size: 11)).foregroundColor(TF.blue400)
                                Text(tpl.label).font(.system(size: 11.5)).foregroundColor(TF.ink)
                                Spacer()
                            }
                            .padding(.horizontal, 8).padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 6).fill(TF.tabInactive))
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(TF.hairline, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(10)
        }
        .background(TF.chromeBG)
    }

    private func sectionHeader(_ title: String, hint: String) -> some View {
        HStack {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundColor(TF.inkSubtle)
            Spacer()
            Text(hint).font(.system(size: 10)).foregroundColor(TF.inkFaint)
        }
        .padding(.horizontal, 2)
    }
}

private struct PaletteShapeCard: View {
    let shape: FlowShape
    @State private var hovered = false

    var body: some View {
        VStack(spacing: 5) {
            FlowShapeMiniGlyph(shape: shape, size: CGSize(width: 44, height: 22))
            Text(shape.label).font(.system(size: 11.5)).foregroundColor(TF.ink)
            Text(shape.subtitle).font(.system(size: 9.5)).foregroundColor(TF.inkSubtle)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 8).padding(.horizontal, 4)
        .background(RoundedRectangle(cornerRadius: 8).fill(hovered ? TF.surfaceHover : TF.tabInactive))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(hovered ? TF.blue400.opacity(0.6) : TF.hairline, lineWidth: 1))
        .onHover { hovered = $0 }
    }
}

private struct PaletteClipCard: View {
    let clip: ClipItem
    @State private var hovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(clip.displayTitle.tfTruncate(22)).font(.system(size: 11.5, weight: .medium)).foregroundColor(TF.inkStrong).lineLimit(1)
                Spacer(minLength: 0)
                if let tag = clip.userTags.first {
                    Text("#\(tag)").font(.system(size: 9.5, weight: .medium)).foregroundColor(TF.blue400)
                        .padding(.horizontal, 5).padding(.vertical, 1).background(Capsule().fill(TF.blue500.opacity(0.16)))
                }
            }
            Text(clip.sourceName.isEmpty ? "剪贴板" : clip.sourceName).font(.system(size: 10)).foregroundColor(TF.inkSubtle).lineLimit(1)
        }
        .padding(.horizontal, 8).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 7).fill(hovered ? TF.surfaceHover : TF.tabInactive))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(hovered ? TF.blue400.opacity(0.65) : TF.blue500.opacity(0.22), lineWidth: 1))
        .onHover { hovered = $0 }
    }
}

struct FlowShapeMiniGlyph: View {
    let shape: FlowShape
    let size: CGSize

    var body: some View {
        Canvas { ctx, sz in
            let rect = CGRect(origin: .zero, size: sz).insetBy(dx: 2.5, dy: 2.5)
            let p = Path(DiagramRenderer.shapePath(for: shape, in: rect))
            ctx.fill(p, with: .color(shape.defaultColor.fillSwiftUI))
            ctx.stroke(p, with: .color(shape.defaultColor.strokeSwiftUI), lineWidth: 1.4)
            if shape == .subroutine {
                let inset: CGFloat = max(4, rect.width * 0.14)
                var lines = Path()
                lines.move(to: CGPoint(x: rect.minX + inset, y: rect.minY)); lines.addLine(to: CGPoint(x: rect.minX + inset, y: rect.maxY))
                lines.move(to: CGPoint(x: rect.maxX - inset, y: rect.minY)); lines.addLine(to: CGPoint(x: rect.maxX - inset, y: rect.maxY))
                ctx.stroke(lines, with: .color(shape.defaultColor.strokeSwiftUI), lineWidth: 1.0)
            }
        }
        .frame(width: size.width, height: size.height)
    }
}

// MARK: - 流程图主画板工作区

struct DiagramWorkspaceView: View {
    @EnvironmentObject var store: Store
    @ObservedObject var session: DiagramSession
    @ObservedObject var editorSession: EditorSession
    @State private var showInspector = true
    @State private var showJSONSheet = false

    var body: some View {
        VStack(spacing: 0) {
            diagramToolbar
            HStack(spacing: 0) {
                GeometryReader { geo in
                    ZStack(alignment: .topLeading) {
                        DiagramCanvasView(session: session, store: store, onSave: { editorSession.save() })
                            .frame(maxWidth: .infinity, maxHeight: .infinity)

                        floatingModeHUD
                            .frame(maxWidth: .infinity, alignment: .top)
                            .padding(.top, 12)

                        if let pc = session.pendingConnect {
                            DropShapePickerOverlay(session: session, pending: pc, canvasSize: geo.size)
                        }

                        if !session.isDraggingNode,
                           session.pendingConnect == nil,
                           session.inlineEditTarget == nil,
                           session.selectedNodeIDs.count == 1,
                           let nid = session.selectedNodeIDs.first,
                           let node = session.document.nodes.first(where: { $0.id == nid }) {
                            NodeQuickBarOverlay(session: session, node: node, canvasSize: geo.size)
                        }

                        bottomHintsBar
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                            .padding(12)
                    }
                }

                if showInspector {
                    Rectangle().fill(TF.hairline).frame(width: 1)
                    DiagramInspectorView(session: session, editorSession: editorSession, onShowJSON: { showJSONSheet = true })
                        .frame(width: 256)
                }
            }
        }
        .background(TF.editorBG)
        .sheet(isPresented: $showJSONSheet) {
            DiagramJSONPreviewSheet(session: session, title: editorSession.title)
        }
    }

    private var diagramToolbar: some View {
        HStack(spacing: 6) {
            toolbarBtn(symbol: "arrow.uturn.backward", label: "撤销", disabled: !session.canUndo) { session.undo() }
            toolbarBtn(symbol: "arrow.uturn.forward", label: "重做", disabled: !session.canRedo) { session.redo() }
            Divider().frame(height: 14).overlay(TF.border10)
            toolbarBtn(symbol: "square.grid.2x2", label: "自动整理") { session.autoLayout() }
            toolbarBtn(symbol: "curlybraces", label: "JSON") { showJSONSheet = true }
            Spacer()
            toolbarBtn(symbol: "doc.on.clipboard", label: "复制图片") { copyPNGToClipboard() }
            toolbarBtn(symbol: "arrow.down.doc", label: "SVG", accent: true) { exportFile(ext: "svg") }
            toolbarBtn(symbol: "photo", label: "PNG", accent: true) { exportFile(ext: "png") }
            toolbarBtn(symbol: "doc.richtext", label: "PDF", accent: true) { exportFile(ext: "pdf") }
            Divider().frame(height: 14).overlay(TF.border10)
            toolbarBtn(symbol: "sidebar.right", label: "属性栏", active: showInspector) {
                withAnimation(.easeInOut(duration: 0.15)) { showInspector.toggle() }
            }
        }
        .padding(.horizontal, 12).frame(height: 34)
        .background(TF.chromeBG)
        .overlay(alignment: .bottom) { Rectangle().fill(TF.hairline).frame(height: 1) }
    }

    private func toolbarBtn(symbol: String, label: String, active: Bool = false, accent: Bool = false, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 11))
                Text(label).font(.system(size: 11.5))
            }
            .foregroundColor(disabled ? TF.inkFaint : (active || accent ? TF.blue400 : TF.inkMuted))
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6).fill(active ? TF.blue500.opacity(0.22) : (accent ? TF.blue500.opacity(0.14) : TF.surfaceSubtle)))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(active || accent ? TF.blue500.opacity(0.4) : Color.clear, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private var floatingModeHUD: some View {
        HStack(spacing: 4) {
            hudPill(symbol: "cursorarrow", label: "选择", active: session.toolMode == .select) { session.toolMode = .select }
            hudPill(symbol: "hand.raised", label: "抓手", active: session.toolMode == .pan) { session.toolMode = .pan }
            Rectangle().fill(TF.border10).frame(width: 1, height: 14).padding(.horizontal, 2)
            hudPill(symbol: "minus", label: nil) { session.zoom(by: 1.0 / 1.15) }
            Button { session.resetZoom() } label: {
                Text("\(Int((session.viewportZoom * 100).rounded()))%")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundColor(TF.ink)
                    .frame(minWidth: 44, minHeight: 24)
            }
            .buttonStyle(.plain)
            hudPill(symbol: "plus", label: nil) { session.zoom(by: 1.15) }
            hudPill(symbol: "viewfinder", label: "适配") { session.requestFitToView() }
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 10).fill(TF.popupBG.opacity(0.95)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(TF.border10, lineWidth: 1))
        .shadow(color: Color.black.opacity(0.45), radius: 10, x: 0, y: 4)
    }

    private func hudPill(symbol: String, label: String?, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 11))
                if let label { Text(label).font(.system(size: 11.5)) }
            }
            .foregroundColor(active ? TF.blue400 : TF.inkMuted)
            .padding(.horizontal, label == nil ? 7 : 9).frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 6).fill(active ? TF.blue500.opacity(0.22) : Color.clear))
        }
        .buttonStyle(.plain)
    }

    private var bottomHintsBar: some View {
        let fitKey = store.diagramKeyBindings.hotKey(for: .fitToView).displayString
        let snapKey = store.diagramKeyBindings.hotKey(for: .toggleSnap).displayString
        return HStack(spacing: 8) {
            Text("蓝点拖线松手 / 单击 选图元")
            Text("·")
            Text("点选节点浮条秒切形状")
            Text("·")
            Text("双击改字")
            Text("·")
            Text("Space+拖 平移")
            Text("·")
            Text("\(fitKey) 适配 · \(snapKey) 网格")
        }
        .font(.system(size: 10.5)).foregroundColor(TF.inkSubtle)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7).fill(TF.popupBG.opacity(0.90)))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(TF.hairline, lineWidth: 1))
        .allowsHitTesting(false)
    }

    private func exportFile(ext: String) {
        let baseName = (editorSession.title as NSString).deletingPathExtension
        let panel = NSSavePanel()
        panel.title = "导出为 \(ext.uppercased())"
        panel.nameFieldStringValue = "\(baseName).\(ext)"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let bg = store.diagramExportBackground, scale = CGFloat(store.diagramExportScale)
        do {
            if ext == "svg" {
                try Data(DiagramRenderer.exportSVG(document: session.document, includeBackground: bg).utf8).write(to: url, options: .atomic)
            } else if ext == "png", let png = DiagramRenderer.exportPNG(document: session.document, scale: scale, includeBackground: bg) {
                try png.write(to: url, options: .atomic)
            } else if ext == "pdf", let pdf = DiagramRenderer.exportPDF(document: session.document, includeBackground: bg) {
                try pdf.write(to: url, options: .atomic)
            }
            session.showToast("已导出 \(url.lastPathComponent)")
        } catch {
            session.showToast("导出失败：\(error.localizedDescription)")
        }
    }

    private func copyPNGToClipboard() {
        guard let png = DiagramRenderer.exportPNG(document: session.document, scale: CGFloat(store.diagramExportScale), includeBackground: store.diagramExportBackground) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(png, forType: .png)
        session.showToast("已复制 \(store.diagramExportScale)x PNG 图片到剪贴板")
    }
}

// MARK: - 方案 A：拖线松手 2×3 选单浮窗

private struct DropShapePickerOverlay: View {
    @ObservedObject var session: DiagramSession
    let pending: PendingConnect
    let canvasSize: CGSize
    private let pickerW: CGFloat = 228, pickerH: CGFloat = 176
    private let cols = [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)]

    private var position: CGPoint {
        let stagePt = CGPoint(x: pending.worldPoint.x * session.viewportZoom + session.viewportOffset.x,
                              y: pending.worldPoint.y * session.viewportZoom + session.viewportOffset.y)
        var left = stagePt.x + 18, top = stagePt.y - pickerH / 2
        if pending.toPort == .top { left = stagePt.x + 92; top = stagePt.y - 10 }
        else if pending.toPort == .bottom { left = stagePt.x + 92; top = stagePt.y - pickerH + 10 }
        else if pending.toPort == .right { left = stagePt.x - pickerW - 18 }
        left = max(12, min(canvasSize.width - pickerW - 12, left))
        top = max(56, min(canvasSize.height - pickerH - 44, top))
        return CGPoint(x: left + pickerW / 2, y: top + pickerH / 2)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("✦ 选择要生成的图元").font(.system(size: 11, weight: .semibold)).foregroundColor(TF.inkStrong)
                Spacer()
                Button { session.cancelPendingConnect() } label: {
                    Image(systemName: "xmark").font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(TF.inkSubtle).frame(width: 18, height: 18)
                }.buttonStyle(.plain)
            }
            Rectangle().fill(TF.hairline).frame(height: 1)

            LazyVGrid(columns: cols, spacing: 6) {
                ForEach(Array(FlowShape.allCases.enumerated()), id: \.element.id) { idx, shape in
                    DropPickerItem(shape: shape, index: idx + 1) { hovered in
                        if hovered { session.pendingConnect?.previewShape = shape }
                        else if session.pendingConnect?.previewShape == shape { session.pendingConnect?.previewShape = nil }
                    } onSelect: { session.confirmPendingConnect(shape: shape) }
                }
            }

            Rectangle().fill(TF.hairline).frame(height: 1)
            HStack {
                Text("悬停预览落点")
                Spacer()
                Text("1~6 / Esc").font(.system(size: 9.5, design: .monospaced))
            }
            .font(.system(size: 10)).foregroundColor(TF.inkSubtle)
        }
        .padding(8).frame(width: pickerW)
        .background(RoundedRectangle(cornerRadius: 11).fill(TF.popupBG.opacity(0.98)))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(TF.blue400.opacity(0.5), lineWidth: 1))
        .shadow(color: Color.black.opacity(0.62), radius: 18, x: 0, y: 8)
        .position(position)
    }
}

private struct DropPickerItem: View {
    let shape: FlowShape
    let index: Int
    let onHoverChange: (Bool) -> Void
    let onSelect: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: onSelect) {
            ZStack(alignment: .topTrailing) {
                VStack(spacing: 4) {
                    FlowShapeMiniGlyph(shape: shape, size: CGSize(width: 38, height: 22))
                    Text(shape.label).font(.system(size: 10.5)).foregroundColor(TF.ink).lineLimit(1)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 6).padding(.horizontal, 2)
                Text("\(index)").font(.system(size: 9, design: .monospaced))
                    .foregroundColor(TF.inkFaint).padding(.top, 3).padding(.trailing, 4)
            }
            .background(RoundedRectangle(cornerRadius: 7).fill(hovered ? TF.blue500.opacity(0.22) : TF.tabInactive))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(hovered ? TF.blue400 : TF.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .onHover { h in hovered = h; onHoverChange(h) }
    }
}

// MARK: - 选中节点顶部悬浮快速切换条

private struct NodeQuickBarOverlay: View {
    @ObservedObject var session: DiagramSession
    let node: FlowNode
    let canvasSize: CGSize
    private let barW: CGFloat = 372, barH: CGFloat = 32

    private var barCenter: CGPoint {
        let topCenter = CGPoint(x: CGFloat(node.x + node.w / 2) * session.viewportZoom + session.viewportOffset.x,
                                y: CGFloat(node.y) * session.viewportZoom + session.viewportOffset.y)
        let clampedX = max(barW / 2 + 10, min(canvasSize.width - barW / 2 - 10, topCenter.x))
        var y = topCenter.y - barH / 2 - 12
        if y < 68 { y = CGFloat(node.y + node.h) * session.viewportZoom + session.viewportOffset.y + barH / 2 + 12 }
        return CGPoint(x: clampedX, y: y)
    }

    var body: some View {
        HStack(spacing: 3) {
            ForEach(FlowShape.allCases) { sh in
                Button { session.switchShape(of: node.id, to: sh) } label: {
                    FlowShapeMiniGlyph(shape: sh, size: CGSize(width: 22, height: 14))
                        .frame(width: 27, height: 24)
                        .background(RoundedRectangle(cornerRadius: 5).fill(node.shape == sh ? TF.blue500.opacity(0.25) : Color.clear))
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(node.shape == sh ? TF.blue400.opacity(0.7) : Color.clear, lineWidth: 1))
                }.buttonStyle(.plain).help("切换为\(sh.label)")
            }
            Rectangle().fill(TF.border10).frame(width: 1, height: 15).padding(.horizontal, 2)
            ForEach(FlowNodeColor.allCases) { color in
                Button { session.setNodeColor(node.id, color: color) } label: {
                    Circle().fill(color.swatchColor).frame(width: 13, height: 13)
                        .overlay(Circle().stroke(node.color == color ? Color.white : TF.border10, lineWidth: node.color == color ? 1.8 : 1))
                }.buttonStyle(.plain).help(color.label)
            }
            Rectangle().fill(TF.border10).frame(width: 1, height: 15).padding(.horizontal, 2)
            quickAct("改字") { session.inlineEditTarget = .node(node.id) }
            quickAct("复制") { session.duplicateSelected() }
            quickAct("删", danger: true) { session.deleteSelected() }
        }
        .padding(.horizontal, 7).frame(height: barH)
        .background(RoundedRectangle(cornerRadius: 9).fill(TF.popupBG.opacity(0.96)))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(TF.border10, lineWidth: 1))
        .shadow(color: Color.black.opacity(0.55), radius: 12, x: 0, y: 5)
        .position(barCenter)
    }

    private func quickAct(_ title: String, danger: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 11))
                .foregroundColor(danger ? TF.danger : TF.inkMuted)
                .padding(.horizontal, 5).frame(height: 22)
        }.buttonStyle(.plain)
    }
}

// MARK: - 右侧上下文属性检视器

private struct DiagramInspectorView: View {
    @EnvironmentObject var store: Store
    @ObservedObject var session: DiagramSession
    @ObservedObject var editorSession: EditorSession
    let onShowJSON: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(headerTitle).font(.system(size: 12, weight: .semibold)).foregroundColor(TF.inkStrong)
                Spacer()
                Text(headerSub).font(.system(size: 10.5)).foregroundColor(TF.inkSubtle)
            }
            .padding(.horizontal, 12).frame(height: 36)
            Rectangle().fill(TF.hairline).frame(height: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let eid = session.selectedEdgeID, let edge = session.document.edges.first(where: { $0.id == eid }) {
                        edgeInspector(edge)
                    } else if session.selectedNodeIDs.count == 1, let nid = session.selectedNodeIDs.first,
                              let node = session.document.nodes.first(where: { $0.id == nid }) {
                        singleNodeInspector(node)
                    } else if session.selectedNodeIDs.count > 1 {
                        multiNodeInspector
                    } else {
                        canvasInspector
                    }
                }
                .padding(12)
            }
        }
        .background(TF.chromeBG)
    }

    private var headerTitle: String {
        if session.selectedEdgeID != nil { return "连线属性" }
        if session.selectedNodeIDs.count == 1 { return "节点属性" }
        if session.selectedNodeIDs.count > 1 { return "已选 \(session.selectedNodeIDs.count) 个节点" }
        return "画布属性"
    }
    private var headerSub: String {
        if let eid = session.selectedEdgeID { return eid }
        if session.selectedNodeIDs.count == 1, let nid = session.selectedNodeIDs.first,
           let node = session.document.nodes.first(where: { $0.id == nid }) { return node.shape.label }
        return session.selectedNodeIDs.count > 1 ? "批量操作" : "程序流程图"
    }

    private func singleNodeInspector(_ node: FlowNode) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            inspGroup("节点文本") {
                DarkMultilineTextField(text: Binding(get: { node.text }, set: { session.setNodeText(node.id, text: $0) }))
                    .frame(height: 60)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(TF.border10, lineWidth: 1))
            }
            inspGroup("图元形状") {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 5) {
                    ForEach(FlowShape.allCases) { sh in
                        inspChip(sh.label, active: node.shape == sh) { session.switchShape(of: node.id, to: sh) }
                    }
                }
            }
            inspGroup("主题配色") {
                HStack(spacing: 8) {
                    ForEach(FlowNodeColor.allCases) { col in
                        Button { session.setNodeColor(node.id, color: col) } label: {
                            RoundedRectangle(cornerRadius: 6).fill(col.swatchColor).frame(width: 24, height: 24)
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(node.color == col ? Color.white : Color.clear, lineWidth: 2))
                        }.buttonStyle(.plain).help(col.label)
                    }
                }
            }
            inspGroup("位置与尺寸") {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                    geomField("X", value: Int(node.x.rounded())) { session.setNodeGeometry(node.id, x: Double($0)) }
                    geomField("Y", value: Int(node.y.rounded())) { session.setNodeGeometry(node.id, y: Double($0)) }
                    geomField("W", value: Int(node.w.rounded())) { session.setNodeGeometry(node.id, w: Double($0)) }
                    geomField("H", value: Int(node.h.rounded())) { session.setNodeGeometry(node.id, h: Double($0)) }
                }
            }
            inspGroup("剪贴板血缘归因") {
                if let cid = node.clipID, let clip = store.clips.first(where: { $0.id == cid }) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("🔗 \(clip.displayTitle.tfTruncate(24))").font(.system(size: 11.5, weight: .medium)).foregroundColor(TF.inkStrong)
                        Text(clip.sourceName.isEmpty ? "剪贴板" : clip.sourceName).font(.system(size: 10.5)).foregroundColor(TF.inkSubtle)
                        inspChip("移除血缘关联", active: false) { session.removeClip(fromNode: node.id) }
                    }
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 7).fill(TF.tabInactive))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(TF.blue500.opacity(0.3), lineWidth: 1))
                } else {
                    Text("从左侧「元件库」拖入任意剪贴板条目到此节点即可建立血缘关联。").font(.system(size: 11)).foregroundColor(TF.inkSubtle)
                }
            }
            HStack(spacing: 6) {
                inspChip("复制节点", active: false) { session.duplicateSelected() }
                dangerBtn("删除节点") { session.deleteSelected() }
            }
        }
    }

    private func edgeInspector(_ edge: FlowEdge) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            inspGroup("分支标签") {
                TextField("例如：是 / 否 / 超时", text: Binding(get: { edge.label }, set: { session.setEdgeLabel(edge.id, label: $0) }))
                    .textFieldStyle(.plain).font(.system(size: 12)).foregroundColor(TF.inkStrong)
                    .padding(.horizontal, 8).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 6).fill(TF.tabInactive))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(TF.border10, lineWidth: 1))
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 5) {
                    ForEach(["是", "否", "超时", "重试", "异常", "清空"], id: \.self) { preset in
                        inspChip(preset, active: edge.label == preset) { session.setEdgeLabel(edge.id, label: preset == "清空" ? "" : preset) }
                    }
                }
            }
            inspGroup("线条样式与路由") {
                HStack(spacing: 6) {
                    ForEach(FlowEdgeStyle.allCases) { st in inspChip(st.label, active: edge.style == st) { session.setEdgeStyle(edge.id, style: st) } }
                }
                HStack(spacing: 6) {
                    ForEach(FlowEdgeRouting.allCases) { rt in inspChip(rt.label, active: edge.routing == rt) { session.setEdgeRouting(edge.id, routing: rt) } }
                }
            }
            inspGroup("连接端点（也可直接在画布拖动端点圆点）") {
                HStack(spacing: 5) {
                    Text("起点").font(.system(size: 11)).foregroundColor(TF.inkSubtle).frame(width: 28, alignment: .leading)
                    ForEach(FlowPort.allCases, id: \.self) { port in
                        inspChip(port.label, active: edge.fromPort == port) {
                            session.reconnectEdge(edge.id, fromPort: port)
                        }
                    }
                }
                HStack(spacing: 5) {
                    Text("终点").font(.system(size: 11)).foregroundColor(TF.inkSubtle).frame(width: 28, alignment: .leading)
                    ForEach(FlowPort.allCases, id: \.self) { port in
                        inspChip(port.label, active: edge.toPort == port) {
                            session.reconnectEdge(edge.id, toPort: port)
                        }
                    }
                }
            }
            inspGroup("连线颜色") {
                HStack(spacing: 6) {
                    ForEach(FlowEdgeColor.allCases) { col in inspChip(col.label, active: edge.color == col) { session.setEdgeColor(edge.id, color: col) } }
                }
            }
            dangerBtn("删除连线") { session.deleteSelected() }
        }
    }

    private var multiNodeInspector: some View {
        VStack(alignment: .leading, spacing: 14) {
            inspGroup("对齐工具") {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                    inspChip("左对齐", active: false) { session.alignSelected(.left) }
                    inspChip("水平居中", active: false) { session.alignSelected(.centerX) }
                    inspChip("顶对齐", active: false) { session.alignSelected(.top) }
                    inspChip("垂直居中", active: false) { session.alignSelected(.centerY) }
                }
            }
            inspGroup("批量配色") {
                HStack(spacing: 8) {
                    ForEach(FlowNodeColor.allCases) { col in
                        Button { session.batchSetSelectedColor(col) } label: {
                            RoundedRectangle(cornerRadius: 6).fill(col.swatchColor).frame(width: 24, height: 24)
                        }.buttonStyle(.plain)
                    }
                }
            }
            dangerBtn("删除选中的 \(session.selectedNodeIDs.count) 个节点") { session.deleteSelected() }
        }
    }

    private var canvasInspector: some View {
        VStack(alignment: .leading, spacing: 14) {
            inspGroup("当前文档") {
                Text(editorSession.title).font(.system(size: 12, design: .monospaced)).foregroundColor(TF.inkStrong)
                    .padding(.horizontal, 8).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6).fill(TF.tabInactive))
            }
            inspGroup("画布辅助") {
                toggleRow("显示点阵网格", isOn: $session.document.canvas.showGrid)
                toggleRow("网格吸附 (\(session.document.canvas.gridSize)pt)", isOn: $session.document.canvas.snapToGrid)
                toggleRow("智能中心对齐参考线", isOn: $session.document.canvas.showGuides)
            }
            inspGroup("快捷操作") {
                inspChip("⊞ 一键自动整齐排版", active: false) { session.autoLayout() }
                inspChip("⛶ 居中适配全部节点", active: false) { session.requestFitToView() }
                inspChip("{ } 查看 .tfflow JSON", active: false) { onShowJSON() }
            }
        }
    }

    private func inspGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundColor(TF.inkSubtle)
            content()
        }
    }
    private func inspChip(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 11)).foregroundColor(active ? TF.inkStrong : TF.inkMuted)
                .frame(maxWidth: .infinity).frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 6).fill(active ? TF.blue500.opacity(0.24) : TF.tabInactive))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(active ? TF.blue500 : TF.hairline, lineWidth: 1))
        }.buttonStyle(.plain)
    }
    private func dangerBtn(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 11.5)).foregroundColor(TF.danger)
                .frame(maxWidth: .infinity).frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color(hex: 0xE06C75).opacity(0.15)))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(hex: 0xE06C75).opacity(0.4), lineWidth: 1))
        }.buttonStyle(.plain)
    }
    private func toggleRow(_ label: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(label).font(.system(size: 12)).foregroundColor(TF.ink)
            Spacer()
            TFSwitch(isOn: isOn)
        }
    }
    private func geomField(_ label: String, value: Int, onCommit: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.system(size: 10.5)).foregroundColor(TF.inkSubtle)
            TextField("", value: Binding(get: { value }, set: { onCommit($0) }), formatter: NumberFormatter())
                .textFieldStyle(.plain).font(.system(size: 11.5, design: .monospaced))
                .foregroundColor(TF.inkStrong).multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, 7).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 6).fill(TF.tabInactive))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(TF.hairline, lineWidth: 1))
    }
}

// MARK: - 流程图底部状态栏

struct DiagramStatusBar: View {
    @ObservedObject var session: DiagramSession
    @ObservedObject var editorSession: EditorSession

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("\(session.document.nodes.count) 个节点 · \(session.document.edges.count) 条连线").foregroundColor(TF.inkMuted)
                Text(selectionSummary).foregroundColor(TF.inkSubtle)
                HStack(spacing: 4) {
                    Image(systemName: "link").font(.system(size: 10, weight: .semibold)).foregroundColor(TF.blue400)
                    Text("\(session.lineageCount) 处血缘引用").foregroundColor(TF.blue400)
                }
                if let toast = session.statusToast {
                    Text(toast).foregroundColor(TF.blue400).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                Button { editorSession.save() } label: {
                    Text("撤销栈: \(session.undoStack.count) · \(session.isDirty ? "已修改" : "已保存")")
                        .foregroundColor(session.isDirty ? TF.amber : TF.inkMuted)
                        .padding(.horizontal, 7).frame(height: 20)
                        .background(RoundedRectangle(cornerRadius: 4).fill(session.isDirty ? TF.amber.opacity(0.15) : TF.surfaceSubtle))
                }.buttonStyle(.plain)

                Button { session.document.canvas.snapToGrid.toggle() } label: {
                    Text("网格吸附: \(session.document.canvas.snapToGrid ? "开" : "关")")
                        .padding(.horizontal, 7).frame(height: 20)
                        .background(RoundedRectangle(cornerRadius: 4).fill(TF.surfaceSubtle))
                }.buttonStyle(.plain)

                Button { session.requestFitToView() } label: {
                    Text("\(Int((session.viewportZoom * 100).rounded()))% · 适配")
                        .padding(.horizontal, 7).frame(height: 20)
                        .background(RoundedRectangle(cornerRadius: 4).fill(TF.surfaceSubtle))
                }.buttonStyle(.plain)

                Text("TFFLOW (JSON)").foregroundColor(TF.inkSubtle).padding(.leading, 4)
            }
        }
        .font(.system(size: 11.5)).foregroundColor(TF.inkSubtle)
        .padding(.horizontal, 12).frame(height: 28)
        .background(TF.chromeBG)
        .overlay(alignment: .top) { Rectangle().fill(TF.hairline).frame(height: 1) }
    }

    private var selectionSummary: String {
        if session.selectedEdgeID != nil { return "已选中 1 条连线" }
        if !session.selectedNodeIDs.isEmpty { return "已选中 \(session.selectedNodeIDs.count) 个节点" }
        return "未选中"
    }
}

private struct DiagramJSONPreviewSheet: View {
    @ObservedObject var session: DiagramSession
    let title: String
    @Environment(\.dismiss) private var dismiss

    private var jsonString: String {
        (try? session.serializeJSON()).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("持久化文件结构（\(title)）").font(.system(size: 14, weight: .semibold)).foregroundColor(TF.inkStrong)
                Spacer()
                TFButton(title: "复制 JSON") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(jsonString, forType: .string)
                    session.showToast("已复制 JSON 到剪贴板")
                }
                TFButton(title: "关闭") { dismiss() }
            }
            ScrollView {
                Text(jsonString).font(.system(size: 11.5, design: .monospaced)).foregroundColor(TF.ink)
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(TF.editorBG))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(TF.hairline, lineWidth: 1))
        }
        .padding(18).frame(width: 560, height: 460)
        .background(TF.popover)
    }
}

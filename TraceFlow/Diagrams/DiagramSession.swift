import Foundation
import SwiftUI
import AppKit
import Combine

enum DiagramToolMode: Equatable { case select, pan }
enum DiagramAlignMode { case left, centerX, top, centerY }

struct PendingConnect: Equatable {
    var fromNodeID: String
    var fromPort: FlowPort
    var worldPoint: CGPoint
    var toPort: FlowPort
    var previewShape: FlowShape? = nil
}

enum DiagramInlineEditTarget: Equatable {
    case node(String)
    case edge(String, CGPoint)
}

struct DiagramAction {
    let desc: String
    let before: FlowDiagramDocument
    let after: FlowDiagramDocument
}

final class DiagramSession: ObservableObject, Identifiable {
    let id = tfNewID()
    let documentID: String
    weak var store: Store?

    @Published var document: FlowDiagramDocument
    @Published var selectedNodeIDs: Set<String> = []
    @Published var selectedEdgeID: String? = nil
    @Published var toolMode: DiagramToolMode = .select
    @Published var viewportOffset: CGPoint = CGPoint(x: 40, y: 24)
    @Published var viewportZoom: CGFloat = 1.0
    @Published var fitToViewToken: Int = 0
    @Published var pendingConnect: PendingConnect? = nil
    @Published var isDraggingNode: Bool = false
    @Published var inlineEditTarget: DiagramInlineEditTarget? = nil
    @Published var statusToast: String? = nil
    @Published var isDirty: Bool = false
    @Published var revision: Int = 0

    private(set) var undoStack: [DiagramAction] = []
    private(set) var redoStack: [DiagramAction] = []
    private(set) var savedDepth: Int = 0
    private(set) var savedReachable: Bool = true
    var maxUndoDepth: Int = 200

    private static var copiedNodes: [FlowNode] = []
    private static var copiedEdges: [FlowEdge] = []
    private static var pasteCascadeOffset: Double = 0

    private var toastWorkItem: DispatchWorkItem?
    private var idSeq: Int = 100
    var onMutation: (() -> Void)?

    init(document: FlowDiagramDocument, documentID: String = tfNewID(), store: Store? = nil) {
        self.document = document; self.documentID = documentID; self.store = store
    }

    convenience init(data: Data?, documentID: String = tfNewID(), store: Store? = nil) {
        let meta = FlowCanvasMeta(
            showGrid: store?.diagramShowGrid ?? true,
            snapToGrid: store?.diagramSnapToGrid ?? true,
            showGuides: store?.diagramShowGuides ?? true,
            gridSize: store?.diagramGridSize ?? 20
        )
        if let data = data, !data.isEmpty, let decoded = try? FlowDiagramDocument.decode(from: data) {
            self.init(document: decoded, documentID: documentID, store: store)
        } else {
            self.init(document: FlowDiagramDocument.makeTemplate(.blank, canvas: meta),
                      documentID: documentID, store: store)
        }
    }

    deinit { toastWorkItem?.cancel() }

    private func nextID(_ prefix: String) -> String {
        repeat {
            idSeq += 1
            let candidate = "\(prefix)\(idSeq)"
            if !document.nodes.contains(where: { $0.id == candidate })
                && !document.edges.contains(where: { $0.id == candidate }) {
                return candidate
            }
        } while true
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var lineageCount: Int { document.nodes.filter { $0.clipID != nil }.count }

    private func updateDirtyFlag() { isDirty = !(savedReachable && undoStack.count == savedDepth) }

    func commit(desc: String, _ mutate: () -> Void) {
        let before = document
        mutate()
        let after = document
        guard before != after else { return }
        recordTransition(desc: desc, before: before, after: after)
    }

    func recordCompletedDrag(desc: String, before: FlowDiagramDocument) {
        let after = document
        guard before != after else { return }
        recordTransition(desc: desc, before: before, after: after)
    }

    private func recordTransition(desc: String, before: FlowDiagramDocument, after: FlowDiagramDocument) {
        if undoStack.count < savedDepth { savedReachable = false }
        redoStack.removeAll()
        undoStack.append(DiagramAction(desc: desc, before: before, after: after))
        if undoStack.count > maxUndoDepth {
            let overflow = undoStack.count - maxUndoDepth
            undoStack.removeFirst(overflow)
            savedDepth -= overflow
            if savedDepth < 0 { savedDepth = 0; savedReachable = false }
        }
        updateDirtyFlag()
        revision += 1
        onMutation?()
    }

    func undo() {
        guard let act = undoStack.popLast() else { showToast("没有可撤销的操作"); return }
        redoStack.append(act)
        document = act.before
        pruneSelection(); pendingConnect = nil
        updateDirtyFlag(); revision += 1
        showToast("已撤销：\(act.desc)")
        onMutation?()
    }

    func redo() {
        guard let act = redoStack.popLast() else { showToast("没有可重做的操作"); return }
        undoStack.append(act)
        document = act.after
        pruneSelection(); pendingConnect = nil
        updateDirtyFlag(); revision += 1
        showToast("已重做：\(act.desc)")
        onMutation?()
    }

    func markSaved() { savedDepth = undoStack.count; savedReachable = true; updateDirtyFlag(); revision += 1 }
    func markRecoveredDirty() { savedReachable = false; updateDirtyFlag(); revision += 1 }

    func reload(from data: Data) {
        guard let decoded = try? FlowDiagramDocument.decode(from: data) else { return }
        document = decoded; selectedNodeIDs.removeAll(); selectedEdgeID = nil
        pendingConnect = nil; inlineEditTarget = nil
        undoStack.removeAll(); redoStack.removeAll(); savedDepth = 0; savedReachable = true
        updateDirtyFlag(); revision += 1
    }

    func serializeJSON() throws -> Data { try document.encodePrettyJSON() }

    private func pruneSelection() {
        let valid = Set(document.nodes.map(\.id))
        selectedNodeIDs = selectedNodeIDs.intersection(valid)
        if let eid = selectedEdgeID, !document.edges.contains(where: { $0.id == eid }) { selectedEdgeID = nil }
    }

    func showToast(_ message: String, duration: TimeInterval = 2.4) {
        statusToast = message
        toastWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.statusToast = nil }
        toastWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: item)
    }

    @discardableResult
    func addNode(shape: FlowShape, centeredAt worldPoint: CGPoint) -> String {
        let size = shape.defaultSize
        let x = DiagramGeometry.snap(worldPoint.x - size.width / 2, enabled: document.canvas.snapToGrid, gridSize: document.canvas.gridSize)
        let y = DiagramGeometry.snap(worldPoint.y - size.height / 2, enabled: document.canvas.snapToGrid, gridSize: document.canvas.gridSize)
        let newID = nextID("n")
        commit(desc: "添加\(shape.label)") {
            document.nodes.append(FlowNode(id: newID, shape: shape, x: Double(x), y: Double(y),
                                           w: Double(size.width), h: Double(size.height),
                                           text: shape.defaultText, color: shape.defaultColor, clipID: nil))
            selectedNodeIDs = [newID]; selectedEdgeID = nil
        }
        showToast("已添加\(shape.label)（双击或按 ⏎ 编辑文字）")
        return newID
    }

    @discardableResult
    func addClipNode(clip: ClipItem, centeredAt worldPoint: CGPoint) -> String {
        let size = CGSize(width: 168, height: 48)
        let x = DiagramGeometry.snap(worldPoint.x - size.width / 2, enabled: document.canvas.snapToGrid, gridSize: document.canvas.gridSize)
        let y = DiagramGeometry.snap(worldPoint.y - size.height / 2, enabled: document.canvas.snapToGrid, gridSize: document.canvas.gridSize)
        let newID = nextID("n")
        let title = clip.displayTitle.tfTruncate(24)
        commit(desc: "拖入剪贴板血缘节点") {
            document.nodes.append(FlowNode(id: newID, shape: .process, x: Double(x), y: Double(y),
                                           w: Double(size.width), h: Double(size.height),
                                           text: title, color: .blue, clipID: clip.id))
            selectedNodeIDs = [newID]; selectedEdgeID = nil
        }
        store?.bind(clipID: clip.id, to: documentID, type: .reference, line: 0, label: title)
        showToast("已创建血缘节点：\(title)")
        return newID
    }

    func attachClip(_ clip: ClipItem, toNode nodeID: String) {
        commit(desc: "挂载血缘引用") {
            if let idx = document.nodes.firstIndex(where: { $0.id == nodeID }) { document.nodes[idx].clipID = clip.id }
        }
        store?.bind(clipID: clip.id, to: documentID, type: .reference, line: 0, label: clip.displayTitle.tfTruncate(24))
        showToast("已将血缘「\(clip.displayTitle.tfTruncate(18))」挂载至节点")
    }

    func removeClip(fromNode nodeID: String) {
        commit(desc: "移除血缘引用") {
            if let idx = document.nodes.firstIndex(where: { $0.id == nodeID }) { document.nodes[idx].clipID = nil }
        }
    }

    func switchShape(of nodeID: String, to newShape: FlowShape) {
        guard let current = document.nodes.first(where: { $0.id == nodeID }), current.shape != newShape else { return }
        let newSize = newShape.defaultSize
        commit(desc: "切换为\(newShape.label)") {
            guard let idx = document.nodes.firstIndex(where: { $0.id == nodeID }) else { return }
            let cx = CGFloat(document.nodes[idx].x + document.nodes[idx].w / 2)
            let cy = CGFloat(document.nodes[idx].y + document.nodes[idx].h / 2)
            document.nodes[idx].shape = newShape
            document.nodes[idx].w = Double(newSize.width)
            document.nodes[idx].h = Double(newSize.height)
            document.nodes[idx].x = Double(DiagramGeometry.snap(cx - newSize.width / 2, enabled: document.canvas.snapToGrid, gridSize: document.canvas.gridSize))
            document.nodes[idx].y = Double(DiagramGeometry.snap(cy - newSize.height / 2, enabled: document.canvas.snapToGrid, gridSize: document.canvas.gridSize))
        }
        showToast("已切换为「\(newShape.label)」（文字与连线均保留）")
    }

    func setNodeText(_ nodeID: String, text: String) {
        guard let n = document.nodes.first(where: { $0.id == nodeID }), n.text != text else { return }
        commit(desc: "编辑节点文本") {
            if let idx = document.nodes.firstIndex(where: { $0.id == nodeID }) { document.nodes[idx].text = text }
        }
    }

    func setNodeColor(_ nodeID: String, color: FlowNodeColor) {
        commit(desc: "修改节点配色") {
            if let idx = document.nodes.firstIndex(where: { $0.id == nodeID }) { document.nodes[idx].color = color }
        }
    }

    func batchSetSelectedColor(_ color: FlowNodeColor) {
        guard !selectedNodeIDs.isEmpty else { return }
        commit(desc: "批量修改节点颜色") {
            for i in document.nodes.indices where selectedNodeIDs.contains(document.nodes[i].id) { document.nodes[i].color = color }
        }
    }

    func setNodeGeometry(_ nodeID: String, x: Double? = nil, y: Double? = nil, w: Double? = nil, h: Double? = nil) {
        commit(desc: "调整节点位置/尺寸") {
            guard let idx = document.nodes.firstIndex(where: { $0.id == nodeID }) else { return }
            if let x = x { document.nodes[idx].x = x }
            if let y = y { document.nodes[idx].y = y }
            if let w = w { document.nodes[idx].w = max(40, w) }
            if let h = h { document.nodes[idx].h = max(32, h) }
        }
    }

    private func defaultDecisionEdgeMeta(from fromNode: FlowNode) -> (label: String, color: FlowEdgeColor) {
        guard fromNode.shape == .decision, (store?.diagramAutoLabelDecision ?? true) else { return ("", .default) }
        let existing = document.edges.filter { $0.from == fromNode.id }.map(\.label)
        if !existing.contains("是") { return ("是", .green) }
        if !existing.contains("否") { return ("否", .red) }
        return ("", .default)
    }

    @discardableResult
    func createEdge(from fromID: String, fromPort: FlowPort, to toID: String, toPort: FlowPort) -> String? {
        guard fromID != toID,
              let fromNode = document.nodes.first(where: { $0.id == fromID }),
              document.nodes.contains(where: { $0.id == toID }) else { return nil }
        if document.edges.contains(where: { $0.from == fromID && $0.to == toID && $0.fromPort == fromPort && $0.toPort == toPort }) {
            showToast("该连线已存在"); return nil
        }
        let meta = defaultDecisionEdgeMeta(from: fromNode)
        let newEdgeID = nextID("e")
        commit(desc: "添加连线") {
            document.edges.append(FlowEdge(id: newEdgeID, from: fromID, fromPort: fromPort, to: toID, toPort: toPort,
                                           label: meta.label, style: .solid,
                                           routing: store?.diagramDefaultRouting ?? .ortho, color: meta.color))
            selectedNodeIDs.removeAll(); selectedEdgeID = newEdgeID
        }
        showToast(meta.label.isEmpty ? "已创建连线（双击可添加标签）" : "已创建连线（自动标注「\(meta.label)」）")
        return newEdgeID
    }

    @discardableResult
    func confirmPendingConnect(shape: FlowShape) -> String? {
        guard let pc = pendingConnect,
              let fromNode = document.nodes.first(where: { $0.id == pc.fromNodeID }) else {
            pendingConnect = nil; return nil
        }
        pendingConnect = nil
        let size = shape.defaultSize
        let origin = DiagramGeometry.computeNewNodeOrigin(fromNode: fromNode, fromPort: pc.fromPort,
                                                          worldPoint: pc.worldPoint, toPort: pc.toPort, size: size,
                                                          snapToGrid: document.canvas.snapToGrid, gridSize: document.canvas.gridSize)
        let newNodeID = nextID("n"), newEdgeID = nextID("e")
        let meta = defaultDecisionEdgeMeta(from: fromNode)
        commit(desc: "拖线创建\(shape.label)") {
            document.nodes.append(FlowNode(id: newNodeID, shape: shape, x: Double(origin.x), y: Double(origin.y),
                                           w: Double(size.width), h: Double(size.height),
                                           text: shape.defaultText, color: shape.defaultColor, clipID: nil))
            document.edges.append(FlowEdge(id: newEdgeID, from: fromNode.id, fromPort: pc.fromPort, to: newNodeID, toPort: pc.toPort,
                                           label: meta.label, style: .solid,
                                           routing: store?.diagramDefaultRouting ?? .ortho, color: meta.color))
            selectedNodeIDs = [newNodeID]; selectedEdgeID = nil
        }
        showToast("已生成\(shape.label)并连线（点顶部浮条可随时切换）")
        return newNodeID
    }

    func cancelPendingConnect() { if pendingConnect != nil { pendingConnect = nil; revision += 1 } }

    func setEdgeLabel(_ edgeID: String, label: String) {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let e = document.edges.first(where: { $0.id == edgeID }), e.label != trimmed else { return }
        commit(desc: "编辑连线标签") { if let idx = document.edges.firstIndex(where: { $0.id == edgeID }) { document.edges[idx].label = trimmed } }
    }
    func setEdgeStyle(_ edgeID: String, style: FlowEdgeStyle) {
        commit(desc: "修改连线样式") { if let idx = document.edges.firstIndex(where: { $0.id == edgeID }) { document.edges[idx].style = style } }
    }
    func setEdgeRouting(_ edgeID: String, routing: FlowEdgeRouting) {
        commit(desc: "修改连线路由") { if let idx = document.edges.firstIndex(where: { $0.id == edgeID }) { document.edges[idx].routing = routing } }
    }
    func setEdgeColor(_ edgeID: String, color: FlowEdgeColor) {
        commit(desc: "修改连线颜色") { if let idx = document.edges.firstIndex(where: { $0.id == edgeID }) { document.edges[idx].color = color } }
    }

    /// 切换已有连线的起点/终点节点或连接端口（支持撤销）
    func reconnectEdge(_ edgeID: String,
                       from newFromID: String? = nil,
                       fromPort newFromPort: FlowPort? = nil,
                       to newToID: String? = nil,
                       toPort newToPort: FlowPort? = nil) {
        guard let current = document.edges.first(where: { $0.id == edgeID }) else { return }
        let targetFrom = newFromID ?? current.from
        let targetTo = newToID ?? current.to
        let targetFromPort = newFromPort ?? current.fromPort
        let targetToPort = newToPort ?? current.toPort
        guard targetFrom != targetTo else { return }
        guard targetFrom != current.from || targetTo != current.to ||
              targetFromPort != current.fromPort || targetToPort != current.toPort else { return }
        commit(desc: "切换连线端点") {
            guard let idx = document.edges.firstIndex(where: { $0.id == edgeID }) else { return }
            document.edges[idx].from = targetFrom
            document.edges[idx].fromPort = targetFromPort
            document.edges[idx].to = targetTo
            document.edges[idx].toPort = targetToPort
        }
        showToast("已更新连线端点")
    }

    func deleteSelected() {
        if let eid = selectedEdgeID {
            commit(desc: "删除连线") { document.edges.removeAll { $0.id == eid }; selectedEdgeID = nil }
            showToast("已删除连线"); return
        }
        guard !selectedNodeIDs.isEmpty else { return }
        let delSet = selectedNodeIDs
        commit(desc: "删除 \(delSet.count) 个节点") {
            document.nodes.removeAll { delSet.contains($0.id) }
            document.edges.removeAll { delSet.contains($0.from) || delSet.contains($0.to) }
            selectedNodeIDs.removeAll()
        }
        showToast("已删除 \(delSet.count) 个节点及关联连线")
    }

    func copySelected() {
        guard !selectedNodeIDs.isEmpty else { return }
        let nodes = document.nodes.filter { selectedNodeIDs.contains($0.id) }
        let edges = document.edges.filter { selectedNodeIDs.contains($0.from) && selectedNodeIDs.contains($0.to) }
        Self.copiedNodes = nodes; Self.copiedEdges = edges; Self.pasteCascadeOffset = 0
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(nodes.map(\.text).joined(separator: "\n"), forType: .string)
        showToast("已复制 \(nodes.count) 个节点" + (edges.isEmpty ? "" : "与 \(edges.count) 条连线"))
    }

    func pasteClipboard() {
        guard !Self.copiedNodes.isEmpty else { return }
        Self.pasteCascadeOffset += Double(document.canvas.gridSize)
        cloneAndInsert(nodes: Self.copiedNodes, edges: Self.copiedEdges, offset: Self.pasteCascadeOffset, desc: "粘贴节点")
        showToast("已粘贴 \(selectedNodeIDs.count) 个节点")
    }

    func duplicateSelected() {
        guard !selectedNodeIDs.isEmpty else { return }
        let nodes = document.nodes.filter { selectedNodeIDs.contains($0.id) }
        let edges = document.edges.filter { selectedNodeIDs.contains($0.from) && selectedNodeIDs.contains($0.to) }
        cloneAndInsert(nodes: nodes, edges: edges, offset: Double(document.canvas.gridSize), desc: "复制节点")
        showToast("已复制 \(selectedNodeIDs.count) 个节点")
    }

    private func cloneAndInsert(nodes: [FlowNode], edges: [FlowEdge], offset: Double, desc: String) {
        var idMap: [String: String] = [:]
        var newSelected = Set<String>()
        commit(desc: desc) {
            for orig in nodes {
                let nid = nextID("n")
                idMap[orig.id] = nid; newSelected.insert(nid)
                var copy = orig; copy.id = nid; copy.x += offset; copy.y += offset
                document.nodes.append(copy)
            }
            for origEdge in edges {
                guard let nf = idMap[origEdge.from], let nt = idMap[origEdge.to] else { continue }
                var ec = origEdge; ec.id = nextID("e"); ec.from = nf; ec.to = nt
                document.edges.append(ec)
            }
            selectedNodeIDs = newSelected; selectedEdgeID = nil
        }
    }

    func selectAll() { selectedNodeIDs = Set(document.nodes.map(\.id)); selectedEdgeID = nil; revision += 1 }

    func nudgeSelected(dx: Double, dy: Double) {
        guard !selectedNodeIDs.isEmpty else { return }
        commit(desc: "微调节点位置") {
            for i in document.nodes.indices where selectedNodeIDs.contains(document.nodes[i].id) {
                document.nodes[i].x += dx; document.nodes[i].y += dy
            }
        }
    }

    func alignSelected(_ mode: DiagramAlignMode) {
        let targets = document.nodes.filter { selectedNodeIDs.contains($0.id) }
        guard targets.count >= 2 else { return }
        commit(desc: "对齐节点") {
            switch mode {
            case .left:
                let v = targets.map(\.x).min() ?? 0
                for i in document.nodes.indices where selectedNodeIDs.contains(document.nodes[i].id) { document.nodes[i].x = v }
            case .centerX:
                let avg = targets.reduce(0.0) { $0 + $1.x + $1.w / 2 } / Double(targets.count)
                for i in document.nodes.indices where selectedNodeIDs.contains(document.nodes[i].id) {
                    document.nodes[i].x = Double(DiagramGeometry.snap(CGFloat(avg - document.nodes[i].w / 2), enabled: document.canvas.snapToGrid, gridSize: document.canvas.gridSize))
                }
            case .top:
                let v = targets.map(\.y).min() ?? 0
                for i in document.nodes.indices where selectedNodeIDs.contains(document.nodes[i].id) { document.nodes[i].y = v }
            case .centerY:
                let avg = targets.reduce(0.0) { $0 + $1.y + $1.h / 2 } / Double(targets.count)
                for i in document.nodes.indices where selectedNodeIDs.contains(document.nodes[i].id) {
                    document.nodes[i].y = Double(DiagramGeometry.snap(CGFloat(avg - document.nodes[i].h / 2), enabled: document.canvas.snapToGrid, gridSize: document.canvas.gridSize))
                }
            }
        }
    }

    func autoLayout() {
        guard !document.nodes.isEmpty else { return }
        let positions = DiagramGeometry.computeAutoLayout(nodes: document.nodes, edges: document.edges,
                                                          snapToGrid: document.canvas.snapToGrid, gridSize: document.canvas.gridSize)
        commit(desc: "自动整理布局") {
            for i in document.nodes.indices {
                if let pt = positions[document.nodes[i].id] { document.nodes[i].x = Double(pt.x); document.nodes[i].y = Double(pt.y) }
            }
        }
        requestFitToView()
        showToast("已按拓扑层级完成自动排版")
    }

    func loadTemplate(_ template: FlowDiagramDocument.Template) {
        pendingConnect = nil; inlineEditTarget = nil
        let tpl = FlowDiagramDocument.makeTemplate(template, canvas: document.canvas)
        commit(desc: "载入模板：\(template.label)") { document = tpl; selectedNodeIDs.removeAll(); selectedEdgeID = nil }
        requestFitToView()
        showToast("已切换为模板：\(template.label)")
    }

    func startInlineEditSelection() {
        if let eid = selectedEdgeID,
           let edge = document.edges.first(where: { $0.id == eid }),
           let fn = document.nodes.first(where: { $0.id == edge.from }),
           let tn = document.nodes.first(where: { $0.id == edge.to }) {
            let geom = DiagramGeometry.computeEdgeGeometry(fromRect: fn.rect, fromPort: edge.fromPort, toRect: tn.rect, toPort: edge.toPort, routing: edge.routing)
            inlineEditTarget = .edge(eid, geom.labelPosition)
        } else if selectedNodeIDs.count == 1, let nid = selectedNodeIDs.first {
            inlineEditTarget = .node(nid)
        }
    }

    func zoom(by factor: CGFloat, around viewCenter: CGPoint? = nil) {
        let oldZ = viewportZoom, newZ = max(0.3, min(2.5, oldZ * factor))
        if let pt = viewCenter {
            viewportOffset.x = pt.x - (pt.x - viewportOffset.x) * (newZ / oldZ)
            viewportOffset.y = pt.y - (pt.y - viewportOffset.y) * (newZ / oldZ)
        }
        viewportZoom = newZ; revision += 1
    }
    func resetZoom() { viewportZoom = 1.0; revision += 1 }
    func requestFitToView() { fitToViewToken += 1 }

    func fitToView(canvasSize: CGSize) {
        guard canvasSize.width > 40, canvasSize.height > 40 else { return }
        guard !document.nodes.isEmpty else { viewportOffset = CGPoint(x: 40, y: 24); viewportZoom = 1.0; return }
        let box = DiagramGeometry.boundingBox(of: document.nodes, padding: 60)
        let zoom = max(0.35, min(1.25, min(canvasSize.width / box.width, canvasSize.height / box.height)))
        viewportZoom = zoom
        viewportOffset = CGPoint(x: (canvasSize.width - box.width * zoom) / 2 - box.minX * zoom,
                                 y: (canvasSize.height - box.height * zoom) / 2 - box.minY * zoom + 10)
        revision += 1
    }
}

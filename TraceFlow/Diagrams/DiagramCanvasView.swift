import Foundation
import SwiftUI
import AppKit

/// 流程图无限画布桥接视图（AppKit 自绘：捏合缩放、双指平移、智能对齐、方案 A 拖线、原地改字、自定义快捷键）
struct DiagramCanvasView: NSViewRepresentable {
    @ObservedObject var session: DiagramSession
    @ObservedObject var store: Store
    var onSave: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> DiagramCanvasNSView {
        let view = DiagramCanvasNSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        view.session = session
        view.store = store
        view.onSave = onSave
        return view
    }

    func updateNSView(_ nsView: DiagramCanvasNSView, context: Context) {
        nsView.session = session
        nsView.store = store
        nsView.onSave = onSave
        nsView.syncFromSession(coordinator: context.coordinator)
        nsView.needsDisplay = true
    }

    final class Coordinator {
        var lastFitToken: Int = -1
        var lastSessionID: String = ""
        var activeEditTarget: DiagramInlineEditTarget? = nil
    }
}

private final class DiagramInlineTextView: NSTextView {
    var onCommit: ((String) -> Void)?
    var onCancel: (() -> Void)?
    private var finished = false

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 53 { finish(save: false); return }
        if (event.keyCode == 36 || event.keyCode == 76) && !flags.contains(.shift) {
            finish(save: true); return
        }
        super.keyDown(with: event)
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { finish(save: true) }
        return ok
    }

    func finish(save: Bool) {
        guard !finished else { return }
        finished = true
        if save { onCommit?(string) } else { onCancel?() }
    }
}

final class DiagramCanvasNSView: NSView {
    var session: DiagramSession!
    var store: Store!
    var onSave: (() -> Void)?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private enum Interaction {
        case none
        case pan(startViewPoint: CGPoint, startOffset: CGPoint)
        case dragNodes(startWorld: CGPoint, initialOrigins: [String: CGPoint], beforeDoc: FlowDiagramDocument, moved: Bool)
        case resizeNode(nodeID: String, handle: ResizeHandle, startWorld: CGPoint, initialRect: CGRect, beforeDoc: FlowDiagramDocument, moved: Bool)
        case marquee(startView: CGPoint, currentView: CGPoint)
        case dragEdge(fromNodeID: String, fromPort: FlowPort, startView: CGPoint, draggedFar: Bool, lastWorld: CGPoint)
        case reconnectEdge(edgeID: String, isSource: Bool, fixedNodeID: String, fixedPort: FlowPort, lastWorld: CGPoint)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = TFNS.editorBG.cgColor
        }
        needsDisplay = true
    }

    private var interaction: Interaction = .none
    private var spacePressed = false
    private var hoveredNodeID: String? = nil
    private var hoveredPort: (nodeID: String, port: FlowPort)? = nil
    private var snapPort: (nodeID: String, port: FlowPort)? = nil
    private var dropTargetNodeID: String? = nil
    private var activeGuides: [(CGPoint, CGPoint)] = []
    private var tempEdgePoints: [CGPoint]? = nil

    private var hoveredBadgeNodeID: String? = nil
    private var tooltipHost: NSView? = nil
    private weak var inlineEditor: DiagramInlineTextView? = nil
    private weak var inlineContainer: NSScrollView? = nil
    private var contextTargetNodeID: String? = nil
    private var contextTargetEdgeID: String? = nil
    private var contextWorldPoint: CGPoint = .zero

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = TFNS.editorBG.cgColor
        registerForDraggedTypes([.string])
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        registerForDraggedTypes([.string])
    }

    func syncFromSession(coordinator: DiagramCanvasView.Coordinator) {
        if coordinator.lastSessionID != session.id {
            coordinator.lastSessionID = session.id
            coordinator.lastFitToken = session.fitToViewToken
            dismissInlineEditor(save: false)
            clearLineageTooltip()
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.bounds.width > 40 else { return }
                self.session.fitToView(canvasSize: self.bounds.size)
                self.needsDisplay = true
            }
        } else if coordinator.lastFitToken != session.fitToViewToken {
            coordinator.lastFitToken = session.fitToViewToken
            if bounds.width > 40 { session.fitToView(canvasSize: bounds.size) }
        }

        if coordinator.activeEditTarget != session.inlineEditTarget {
            coordinator.activeEditTarget = session.inlineEditTarget
            if let target = session.inlineEditTarget { presentInlineEditor(for: target) }
            else { dismissInlineEditor(save: false) }
        }
    }

    func viewToWorld(_ pt: CGPoint) -> CGPoint {
        CGPoint(x: (pt.x - session.viewportOffset.x) / session.viewportZoom,
                y: (pt.y - session.viewportOffset.y) / session.viewportZoom)
    }

    func worldToView(_ pt: CGPoint) -> CGPoint {
        CGPoint(x: pt.x * session.viewportZoom + session.viewportOffset.x,
                y: pt.y * session.viewportZoom + session.viewportOffset.y)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let session = session else { return }
        ctx.setFillColor(TFNS.editorBG.cgColor)
        ctx.fill(bounds)

        if session.document.canvas.showGrid { drawDotGrid(in: ctx, dirtyRect: dirtyRect) }

        ctx.saveGState()
        ctx.translateBy(x: session.viewportOffset.x, y: session.viewportOffset.y)
        ctx.scaleBy(x: session.viewportZoom, y: session.viewportZoom)

        var rs = DiagramRenderState()
        rs.selectedNodeIDs = session.selectedNodeIDs
        rs.selectedEdgeID = session.selectedEdgeID
        rs.hoveredNodeID = hoveredNodeID
        rs.hoveredPort = hoveredPort
        rs.dropTargetNodeID = dropTargetNodeID
        if case .dragEdge = interaction { rs.isConnecting = true }
        if case .reconnectEdge(let eid, _, _, _, _) = interaction {
            rs.isConnecting = true
            rs.reconnectingEdgeID = eid
        }
        rs.pendingConnect = session.pendingConnect
        rs.tempEdgePoints = tempEdgePoints
        rs.snapPort = snapPort
        rs.guides = activeGuides

        DiagramRenderer.draw(in: ctx, document: session.document, renderState: rs)
        ctx.restoreGState()

        if case .marquee(let s, let c) = interaction {
            let rect = CGRect(x: min(s.x, c.x), y: min(s.y, c.y), width: abs(c.x - s.x), height: abs(c.y - s.y))
            if rect.width > 3 || rect.height > 3 {
                ctx.saveGState()
                ctx.setFillColor(TFNS.blue500.withAlphaComponent(0.14).cgColor)
                ctx.fill(rect)
                ctx.setStrokeColor(TFNS.blue400.cgColor)
                ctx.setLineWidth(1)
                ctx.setLineDash(phase: 0, lengths: [4, 2])
                ctx.stroke(rect)
                ctx.restoreGState()
            }
        }
    }

    private func drawDotGrid(in ctx: CGContext, dirtyRect: NSRect) {
        let step = CGFloat(max(8, session.document.canvas.gridSize)) * session.viewportZoom
        guard step >= 6 else { return }
        let startX = session.viewportOffset.x.truncatingRemainder(dividingBy: step)
        let startY = session.viewportOffset.y.truncatingRemainder(dividingBy: step)
        ctx.saveGState()
        ctx.setFillColor(TFNS.dynamic(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.09, lightAlpha: 0.12).cgColor)
        var x = startX
        while x < dirtyRect.minX { x += step }
        while x > dirtyRect.minX { x -= step }
        while x <= dirtyRect.maxX {
            var y = startY
            while y < dirtyRect.minY { y += step }
            while y > dirtyRect.minY { y -= step }
            while y <= dirtyRect.maxY {
                ctx.fillEllipse(in: CGRect(x: x - 1, y: y - 1, width: 2, height: 2))
                y += step
            }
            x += step
        }
        ctx.restoreGState()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func mouseExited(with event: NSEvent) {
        hoveredNodeID = nil; hoveredPort = nil; clearLineageTooltip(); needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        guard let session = session else { return }
        let world = viewToWorld(convert(event.locationInWindow, from: nil))

        if let badgeNode = DiagramGeometry.hitTestLineageBadge(at: world, in: session.document.nodes),
           let clipID = badgeNode.clipID,
           let clip = store?.clips.first(where: { $0.id == clipID }) {
            if hoveredBadgeNodeID != badgeNode.id {
                hoveredBadgeNodeID = badgeNode.id
                let viewRect = CGRect(origin: worldToView(DiagramGeometry.lineageBadgeRect(for: badgeNode).origin),
                                      size: CGSize(width: 46 * session.viewportZoom, height: 18 * session.viewportZoom))
                presentLineageTooltip(for: clip, below: viewRect)
            }
        } else {
            clearLineageTooltip()
        }

        let portHit = DiagramGeometry.hitTestPort(at: world, in: session.document.nodes, radius: 12 / max(0.5, session.viewportZoom))
        let nodeHit = DiagramGeometry.hitTestNode(at: world, in: session.document.nodes)
        let newPort: (String, FlowPort)? = portHit.map { ($0.node.id, $0.port) }
        let newNode: String? = portHit?.node.id ?? nodeHit?.id
        if hoveredNodeID != newNode || hoveredPort?.nodeID != newPort?.0 || hoveredPort?.port != newPort?.1 {
            hoveredNodeID = newNode; hoveredPort = newPort; needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let session = session else { return }
        window?.makeFirstResponder(self)
        clearLineageTooltip()
        if inlineEditor != nil { dismissInlineEditor(save: true) }

        let viewPt = convert(event.locationInWindow, from: nil)
        let world = viewToWorld(viewPt)

        if session.pendingConnect != nil {
            session.cancelPendingConnect(); needsDisplay = true; return
        }
        if session.toolMode == .pan || spacePressed {
            interaction = .pan(startViewPoint: viewPt, startOffset: session.viewportOffset)
            NSCursor.closedHand.push(); return
        }

        // 1. 若单选了某个节点，优先检测 4 角自由拉伸手柄
        if session.selectedNodeIDs.count == 1,
           let selID = session.selectedNodeIDs.first,
           let selNode = session.document.nodes.first(where: { $0.id == selID }),
           let handle = DiagramGeometry.hitTestResizeHandle(at: world, node: selNode, radius: 9 / max(0.5, session.viewportZoom)) {
            interaction = .resizeNode(nodeID: selID, handle: handle, startWorld: world, initialRect: selNode.rect, beforeDoc: session.document, moved: false)
            needsDisplay = true; return
        }

        // 2. 若选中了某条连线，检测其起点/终点端点手柄，拖动即可切换连接点
        if let selEdgeID = session.selectedEdgeID,
           let edge = session.document.edges.first(where: { $0.id == selEdgeID }),
           let fn = session.document.nodes.first(where: { $0.id == edge.from }),
           let tn = session.document.nodes.first(where: { $0.id == edge.to }) {
            let pStart = DiagramGeometry.portPoint(of: fn, port: edge.fromPort)
            let pEnd = DiagramGeometry.portPoint(of: tn, port: edge.toPort)
            let handleR = 11 / max(0.5, session.viewportZoom)
            if hypot(world.x - pStart.x, world.y - pStart.y) <= handleR {
                interaction = .reconnectEdge(edgeID: edge.id, isSource: true, fixedNodeID: edge.to, fixedPort: edge.toPort, lastWorld: world)
                tempEdgePoints = [world, pEnd]; snapPort = nil; needsDisplay = true; return
            }
            if hypot(world.x - pEnd.x, world.y - pEnd.y) <= handleR {
                interaction = .reconnectEdge(edgeID: edge.id, isSource: false, fixedNodeID: edge.from, fixedPort: edge.fromPort, lastWorld: world)
                tempEdgePoints = [pStart, world]; snapPort = nil; needsDisplay = true; return
            }
        }

        if let portHit = DiagramGeometry.hitTestPort(at: world, in: session.document.nodes, radius: 11 / max(0.5, session.viewportZoom)) {
            if session.selectedNodeIDs.contains(portHit.node.id) || hoveredNodeID == portHit.node.id {
                interaction = .dragEdge(fromNodeID: portHit.node.id, fromPort: portHit.port, startView: viewPt, draggedFar: false, lastWorld: world)
                tempEdgePoints = nil; snapPort = nil; needsDisplay = true; return
            }
        }

        if let node = DiagramGeometry.hitTestNode(at: world, in: session.document.nodes) {
            session.selectedEdgeID = nil
            if event.clickCount == 2 {
                session.selectedNodeIDs = [node.id]
                session.inlineEditTarget = .node(node.id)
                return
            }
            let flags = event.modifierFlags
            if flags.contains(.shift) || flags.contains(.command) {
                if session.selectedNodeIDs.contains(node.id) { session.selectedNodeIDs.remove(node.id) }
                else { session.selectedNodeIDs.insert(node.id) }
            } else if !session.selectedNodeIDs.contains(node.id) {
                session.selectedNodeIDs = [node.id]
            }
            var origins: [String: CGPoint] = [:]
            for n in session.document.nodes where session.selectedNodeIDs.contains(n.id) { origins[n.id] = CGPoint(x: n.x, y: n.y) }
            interaction = .dragNodes(startWorld: world, initialOrigins: origins, beforeDoc: session.document, moved: false)
            needsDisplay = true; return
        }

        if let edgeHit = DiagramGeometry.hitTestEdge(at: world, nodes: session.document.nodes, edges: session.document.edges, selectedEdgeID: session.selectedEdgeID, tolerance: 11 / max(0.5, session.viewportZoom)) {
            session.selectedNodeIDs.removeAll()
            session.selectedEdgeID = edgeHit.edge.id
            if event.clickCount == 2 {
                session.inlineEditTarget = .edge(edgeHit.edge.id, edgeHit.labelPos)
            }
            needsDisplay = true; return
        }

        if !event.modifierFlags.contains(.shift) {
            session.selectedNodeIDs.removeAll(); session.selectedEdgeID = nil
        }
        interaction = .marquee(startView: viewPt, currentView: viewPt)
        needsDisplay = true
    }

    override func otherMouseDown(with event: NSEvent) {
        let viewPt = convert(event.locationInWindow, from: nil)
        interaction = .pan(startViewPoint: viewPt, startOffset: session.viewportOffset)
        NSCursor.closedHand.push()
    }
    override func otherMouseDragged(with event: NSEvent) { mouseDragged(with: event) }
    override func otherMouseUp(with event: NSEvent) { mouseUp(with: event) }

    override func mouseDragged(with event: NSEvent) {
        guard let session = session else { return }
        let viewPt = convert(event.locationInWindow, from: nil)
        let world = viewToWorld(viewPt)

        switch interaction {
        case .none: break
        case .pan(let startView, let startOff):
            session.viewportOffset = CGPoint(x: startOff.x + (viewPt.x - startView.x), y: startOff.y + (viewPt.y - startView.y))
            needsDisplay = true

        case .dragNodes(let startWorld, let origins, let beforeDoc, var moved):
            let dx = world.x - startWorld.x, dy = world.y - startWorld.y
            if !moved && hypot(dx, dy) < 2 { return }
            if !moved { moved = true; session.isDraggingNode = true }
            interaction = .dragNodes(startWorld: startWorld, initialOrigins: origins, beforeDoc: beforeDoc, moved: true)
            activeGuides = []
            let snapOn = session.document.canvas.snapToGrid, gridSize = session.document.canvas.gridSize

            if origins.count == 1, let (onlyID, orig) = origins.first,
               let idx = session.document.nodes.firstIndex(where: { $0.id == onlyID }) {
                let raw = CGPoint(x: orig.x + dx, y: orig.y + dy)
                var finalX = DiagramGeometry.snap(raw.x, enabled: snapOn, gridSize: gridSize)
                var finalY = DiagramGeometry.snap(raw.y, enabled: snapOn, gridSize: gridSize)
                if session.document.canvas.showGuides {
                    // 优先对齐相邻节点中心线（拉直连线），未命中参考线的轴再落回网格吸附
                    let aligned = DiagramGeometry.computeAlignmentGuides(movingSize: session.document.nodes[idx].rect.size,
                                                                         proposedOrigin: raw,
                                                                         otherNodes: session.document.nodes.filter { $0.id != onlyID },
                                                                         threshold: 9)
                    activeGuides = aligned.guides
                    if abs(aligned.snappedOrigin.x - raw.x) > 0.01 || aligned.guides.contains(where: { abs($0.0.x - $0.1.x) < 0.5 }) {
                        finalX = aligned.snappedOrigin.x
                    }
                    if abs(aligned.snappedOrigin.y - raw.y) > 0.01 || aligned.guides.contains(where: { abs($0.0.y - $0.1.y) < 0.5 }) {
                        finalY = aligned.snappedOrigin.y
                    }
                }
                session.document.nodes[idx].x = Double(finalX)
                session.document.nodes[idx].y = Double(finalY)
            } else {
                for i in session.document.nodes.indices {
                    guard let orig = origins[session.document.nodes[i].id] else { continue }
                    session.document.nodes[i].x = Double(DiagramGeometry.snap(orig.x + dx, enabled: snapOn, gridSize: gridSize))
                    session.document.nodes[i].y = Double(DiagramGeometry.snap(orig.y + dy, enabled: snapOn, gridSize: gridSize))
                }
            }
            needsDisplay = true

        case .marquee(let startView, _):
            interaction = .marquee(startView: startView, currentView: viewPt)
            let w1 = viewToWorld(CGPoint(x: min(startView.x, viewPt.x), y: min(startView.y, viewPt.y)))
            let w2 = viewToWorld(CGPoint(x: max(startView.x, viewPt.x), y: max(startView.y, viewPt.y)))
            let rect = CGRect(x: w1.x, y: w1.y, width: w2.x - w1.x, height: w2.y - w1.y)
            session.selectedNodeIDs = Set(session.document.nodes.filter { $0.rect.intersects(rect) }.map(\.id))
            needsDisplay = true

        case .resizeNode(let nodeID, let handle, let startWorld, let initRect, let beforeDoc, var moved):
            let dx = world.x - startWorld.x, dy = world.y - startWorld.y
            if !moved && hypot(dx, dy) < 2 { return }
            if !moved { moved = true; session.isDraggingNode = true }
            interaction = .resizeNode(nodeID: nodeID, handle: handle, startWorld: startWorld, initialRect: initRect, beforeDoc: beforeDoc, moved: true)
            guard let idx = session.document.nodes.firstIndex(where: { $0.id == nodeID }) else { return }
            let snapOn = session.document.canvas.snapToGrid, gridSize = session.document.canvas.gridSize
            let minW: CGFloat = 60, minH: CGFloat = 32
            var minX = initRect.minX, maxX = initRect.maxX
            var minY = initRect.minY, maxY = initRect.maxY
            switch handle {
            case .topLeft:
                minX = min(maxX - minW, DiagramGeometry.snap(initRect.minX + dx, enabled: snapOn, gridSize: gridSize))
                minY = min(maxY - minH, DiagramGeometry.snap(initRect.minY + dy, enabled: snapOn, gridSize: gridSize))
            case .topRight:
                maxX = max(minX + minW, DiagramGeometry.snap(initRect.maxX + dx, enabled: snapOn, gridSize: gridSize))
                minY = min(maxY - minH, DiagramGeometry.snap(initRect.minY + dy, enabled: snapOn, gridSize: gridSize))
            case .bottomLeft:
                minX = min(maxX - minW, DiagramGeometry.snap(initRect.minX + dx, enabled: snapOn, gridSize: gridSize))
                maxY = max(minY + minH, DiagramGeometry.snap(initRect.maxY + dy, enabled: snapOn, gridSize: gridSize))
            case .bottomRight:
                maxX = max(minX + minW, DiagramGeometry.snap(initRect.maxX + dx, enabled: snapOn, gridSize: gridSize))
                maxY = max(minY + minH, DiagramGeometry.snap(initRect.maxY + dy, enabled: snapOn, gridSize: gridSize))
            }
            session.document.nodes[idx].rect = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
            needsDisplay = true

        case .reconnectEdge(let edgeID, let isSource, let fixedNodeID, let fixedPort, _):
            interaction = .reconnectEdge(edgeID: edgeID, isSource: isSource, fixedNodeID: fixedNodeID, fixedPort: fixedPort, lastWorld: world)
            guard let fixedNode = session.document.nodes.first(where: { $0.id == fixedNodeID }) else { return }
            if let target = DiagramGeometry.hitTestPort(at: world, in: session.document.nodes, excluding: fixedNodeID, radius: 24 / max(0.5, session.viewportZoom)) {
                snapPort = (target.node.id, target.port)
                if isSource {
                    tempEdgePoints = DiagramGeometry.computeEdgeGeometry(fromRect: target.node.rect, fromPort: target.port,
                                                                         toRect: fixedNode.rect, toPort: fixedPort,
                                                                         routing: store?.diagramDefaultRouting ?? .ortho).points
                } else {
                    tempEdgePoints = DiagramGeometry.computeEdgeGeometry(fromRect: fixedNode.rect, fromPort: fixedPort,
                                                                         toRect: target.node.rect, toPort: target.port,
                                                                         routing: store?.diagramDefaultRouting ?? .ortho).points
                }
            } else {
                snapPort = nil
                let fixedPt = DiagramGeometry.portPoint(of: fixedNode, port: fixedPort)
                tempEdgePoints = isSource ? [world, fixedPt] : [fixedPt, world]
            }
            needsDisplay = true

        case .dragEdge(let fromNodeID, let fromPort, let startView, var draggedFar, _):
            if !draggedFar && hypot(viewPt.x - startView.x, viewPt.y - startView.y) >= 14 { draggedFar = true }
            interaction = .dragEdge(fromNodeID: fromNodeID, fromPort: fromPort, startView: startView, draggedFar: draggedFar, lastWorld: world)
            guard let fromNode = session.document.nodes.first(where: { $0.id == fromNodeID }) else { return }

            if let target = DiagramGeometry.hitTestPort(at: world, in: session.document.nodes, excluding: fromNodeID, radius: 24 / max(0.5, session.viewportZoom)) {
                snapPort = (target.node.id, target.port)
                tempEdgePoints = DiagramGeometry.computeEdgeGeometry(fromRect: fromNode.rect, fromPort: fromPort,
                                                                     toRect: target.node.rect, toPort: target.port,
                                                                     routing: store?.diagramDefaultRouting ?? .ortho).points
            } else {
                snapPort = nil
                tempEdgePoints = draggedFar ? DiagramGeometry.computeTempEdgePoints(fromNode: fromNode, fromPort: fromPort, toPoint: world) : nil
            }
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let session = session else { return }
        let finished = interaction
        interaction = .none

        switch finished {
        case .none: break
        case .pan: NSCursor.pop()
        case .dragNodes(_, _, let beforeDoc, let moved):
            activeGuides = []; session.isDraggingNode = false
            if moved { session.recordCompletedDrag(desc: "移动节点", before: beforeDoc) }
            needsDisplay = true
        case .resizeNode(_, _, _, _, let beforeDoc, let moved):
            session.isDraggingNode = false
            if moved { session.recordCompletedDrag(desc: "调整节点大小", before: beforeDoc) }
            needsDisplay = true
        case .reconnectEdge(let edgeID, let isSource, _, _, _):
            let snapped = snapPort; snapPort = nil; tempEdgePoints = nil
            if let target = snapped {
                if isSource {
                    session.reconnectEdge(edgeID, from: target.nodeID, fromPort: target.port)
                } else {
                    session.reconnectEdge(edgeID, to: target.nodeID, toPort: target.port)
                }
            }
            needsDisplay = true
        case .marquee:
            needsDisplay = true
        case .dragEdge(let fromNodeID, let fromPort, _, let draggedFar, let lastWorld):
            let snapped = snapPort; snapPort = nil; tempEdgePoints = nil
            if let target = snapped {
                session.createEdge(from: fromNodeID, fromPort: fromPort, to: target.nodeID, toPort: target.port)
                needsDisplay = true; return
            }
            guard (store?.diagramOptionADropMenu ?? true),
                  let fromNode = session.document.nodes.first(where: { $0.id == fromNodeID }) else {
                needsDisplay = true; return
            }
            let p1 = DiagramGeometry.portPoint(of: fromNode, port: fromPort)
            let d1 = DiagramGeometry.portDirection(fromPort)
            let anchorWorld = draggedFar ? lastWorld : CGPoint(x: p1.x + d1.dx * 84, y: p1.y + d1.dy * 84)
            let toPort = DiagramGeometry.chooseTargetPort(fromPort: fromPort, fromPoint: p1, targetPoint: anchorWorld, isQuickExtend: !draggedFar)
            session.pendingConnect = PendingConnect(fromNodeID: fromNodeID, fromPort: fromPort, worldPoint: anchorWorld, toPort: toPort, previewShape: nil)
            needsDisplay = true
        }
    }

    override func magnify(with event: NSEvent) {
        guard let session = session else { return }
        session.zoom(by: max(0.5, 1.0 + event.magnification), around: convert(event.locationInWindow, from: nil))
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        guard let session = session else { return }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) || flags.contains(.control) {
            session.zoom(by: event.scrollingDeltaY > 0 ? 1.08 : (1.0 / 1.08), around: convert(event.locationInWindow, from: nil))
        } else {
            let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1.0 : 12.0
            session.viewportOffset.x += event.scrollingDeltaX * scale
            session.viewportOffset.y += event.scrollingDeltaY * scale
        }
        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let session = session else { return }
        window?.makeFirstResponder(self)
        session.cancelPendingConnect()
        let world = viewToWorld(convert(event.locationInWindow, from: nil))
        contextWorldPoint = world

        let menu = NSMenu()
        if let node = DiagramGeometry.hitTestNode(at: world, in: session.document.nodes) {
            session.selectedEdgeID = nil
            if !session.selectedNodeIDs.contains(node.id) { session.selectedNodeIDs = [node.id] }
            contextTargetNodeID = node.id
            menu.addItem(withTitle: "编辑文字", action: #selector(ctxEditNode), keyEquivalent: "")
            menu.addItem(withTitle: "复制节点", action: #selector(ctxDuplicate), keyEquivalent: "")
            menu.addItem(.separator())
            if let clip = store?.clips.first {
                menu.addItem(withTitle: "挂载最新剪贴板血缘：\(clip.displayTitle.tfTruncate(16))", action: #selector(ctxAttachLatestClip), keyEquivalent: "")
            }
            if node.clipID != nil { menu.addItem(withTitle: "移除血缘引用", action: #selector(ctxRemoveClip), keyEquivalent: "") }
            menu.addItem(.separator())
            menu.addItem(withTitle: "删除节点", action: #selector(ctxDelete), keyEquivalent: "")
        } else if let edgeHit = DiagramGeometry.hitTestEdge(at: world, nodes: session.document.nodes, edges: session.document.edges) {
            session.selectedNodeIDs.removeAll(); session.selectedEdgeID = edgeHit.edge.id
            contextTargetEdgeID = edgeHit.edge.id
            menu.addItem(withTitle: "编辑标签", action: #selector(ctxEditEdge), keyEquivalent: "")
            menu.addItem(withTitle: edgeHit.edge.style == .dashed ? "切换为实线" : "切换为虚线", action: #selector(ctxToggleEdgeStyle), keyEquivalent: "")
            menu.addItem(.separator())
            menu.addItem(withTitle: "删除连线", action: #selector(ctxDelete), keyEquivalent: "")
        } else {
            menu.addItem(withTitle: "+ 在此处添加处理框", action: #selector(ctxAddProcess), keyEquivalent: "")
            menu.addItem(withTitle: "+ 在此处添加判断框", action: #selector(ctxAddDecision), keyEquivalent: "")
            menu.addItem(.separator())
            menu.addItem(withTitle: "自动整理布局", action: #selector(ctxAutoLayout), keyEquivalent: "")
            menu.addItem(withTitle: "居中适配全图", action: #selector(ctxFitView), keyEquivalent: "")
        }
        menu.items.forEach { $0.target = self }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func ctxEditNode() {
        guard let nid = contextTargetNodeID else { return }
        DispatchQueue.main.async { [weak self] in
            self?.session?.inlineEditTarget = .node(nid)
        }
    }
    @objc private func ctxEditEdge() {
        DispatchQueue.main.async { [weak self] in
            self?.session?.startInlineEditSelection()
        }
    }
    @objc private func ctxDuplicate() { session.duplicateSelected() }
    @objc private func ctxDelete() { session.deleteSelected() }
    @objc private func ctxAttachLatestClip() {
        if let nid = contextTargetNodeID, let clip = store?.clips.first { session.attachClip(clip, toNode: nid) }
    }
    @objc private func ctxRemoveClip() { if let nid = contextTargetNodeID { session.removeClip(fromNode: nid) } }
    @objc private func ctxToggleEdgeStyle() {
        if let eid = contextTargetEdgeID, let e = session.document.edges.first(where: { $0.id == eid }) {
            session.setEdgeStyle(eid, style: e.style == .dashed ? .solid : .dashed)
        }
    }
    @objc private func ctxAddProcess() { session.addNode(shape: .process, centeredAt: contextWorldPoint) }
    @objc private func ctxAddDecision() { session.addNode(shape: .decision, centeredAt: contextWorldPoint) }
    @objc private func ctxAutoLayout() { session.autoLayout() }
    @objc private func ctxFitView() { session.fitToView(canvasSize: bounds.size); needsDisplay = true }

    // MARK: 拖放接收

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let str = sender.draggingPasteboard.string(forType: .string) else { return [] }
        let d = DiagramDragPayload.decode(str)
        return (d.shape != nil || d.clipID != nil) ? .copy : []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let str = sender.draggingPasteboard.string(forType: .string) else { return [] }
        let d = DiagramDragPayload.decode(str)
        let world = viewToWorld(convert(sender.draggingLocation, from: nil))
        if d.clipID != nil {
            let hit = DiagramGeometry.hitTestNode(at: world, in: session.document.nodes)?.id
            if dropTargetNodeID != hit { dropTargetNodeID = hit; needsDisplay = true }
            return .copy
        }
        return d.shape != nil ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        if dropTargetNodeID != nil { dropTargetNodeID = nil; needsDisplay = true }
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { dropTargetNodeID = nil; needsDisplay = true }
        guard let str = sender.draggingPasteboard.string(forType: .string) else { return false }
        let d = DiagramDragPayload.decode(str)
        let world = viewToWorld(convert(sender.draggingLocation, from: nil))
        if let shape = d.shape { session.addNode(shape: shape, centeredAt: world); return true }
        if let clipID = d.clipID, let clip = store?.clips.first(where: { $0.id == clipID }) {
            if let hit = DiagramGeometry.hitTestNode(at: world, in: session.document.nodes) {
                session.attachClip(clip, toNode: hit.id)
            } else {
                session.addClipNode(clip: clip, centeredAt: world)
            }
            return true
        }
        return false
    }

    // MARK: 键盘与系统菜单快捷键拦截（收尾修补 #2：防止系统 Edit 菜单抢走自定义 ⌘C/⌘V/⌘Z/⌘A）

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let store = store, window?.firstResponder === self, inlineEditor == nil else {
            return super.performKeyEquivalent(with: event)
        }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .intersection([.command, .option, .control, .shift])
        // 仅在包含修饰键时走 performKeyEquivalent，避免抢占普通打字；同时保留 ⌘S/⌘W/⌘T/⌘O/⌘,/⌘B 给系统与工作区
        if !mods.isEmpty, let action = store.diagramKeyBindings.action(matching: event) {
            executeShortcut(action)
            needsDisplay = true
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    @objc func copy(_ sender: Any?) { session?.copySelected(); needsDisplay = true }
    @objc func paste(_ sender: Any?) { session?.pasteClipboard(); needsDisplay = true }
    override func selectAll(_ sender: Any?) { session?.selectAll(); needsDisplay = true }

    override func keyDown(with event: NSEvent) {
        guard let session = session, let store = store else { return }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .intersection([.command, .option, .control, .shift])

        if event.keyCode == 49 && mods.isEmpty {
            if !spacePressed { spacePressed = true; NSCursor.openHand.set() }
            return
        }
        if event.keyCode == 53 && mods.isEmpty {
            if session.pendingConnect != nil { session.cancelPendingConnect() }
            else { session.selectedNodeIDs.removeAll(); session.selectedEdgeID = nil }
            needsDisplay = true; return
        }
        if session.pendingConnect != nil && mods.isEmpty,
           let ch = event.charactersIgnoringModifiers, let num = Int(ch),
           num >= 1, num <= FlowShape.allCases.count {
            session.confirmPendingConnect(shape: FlowShape.allCases[num - 1])
            needsDisplay = true; return
        }
        if !session.selectedNodeIDs.isEmpty && (mods.isEmpty || mods == .shift) {
            let step = mods.contains(.shift) ? 1.0 : Double(session.document.canvas.gridSize)
            switch event.keyCode {
            case 123: session.nudgeSelected(dx: -step, dy: 0); needsDisplay = true; return
            case 124: session.nudgeSelected(dx: step, dy: 0); needsDisplay = true; return
            case 125: session.nudgeSelected(dx: 0, dy: step); needsDisplay = true; return
            case 126: session.nudgeSelected(dx: 0, dy: -step); needsDisplay = true; return
            default: break
            }
        }
        if event.keyCode == 1 && mods == .command { onSave?(); return }

        if let action = store.diagramKeyBindings.action(matching: event) {
            executeShortcut(action)
            needsDisplay = true
            return
        }
        super.keyDown(with: event)
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 { spacePressed = false; NSCursor.arrow.set() }
        super.keyUp(with: event)
    }

    private func executeShortcut(_ action: DiagramShortcutAction) {
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        switch action {
        case .selectTool: session.toolMode = .select
        case .panTool: session.toolMode = .pan
        case .zoomIn: session.zoom(by: 1.15, around: center)
        case .zoomOut: session.zoom(by: 1.0 / 1.15, around: center)
        case .resetZoom: session.resetZoom()
        case .fitToView: session.fitToView(canvasSize: bounds.size)
        case .toggleSnap:
            session.document.canvas.snapToGrid.toggle()
            session.showToast(session.document.canvas.snapToGrid ? "已开启网格吸附" : "已关闭网格吸附")
        case .editLabel:
            session.startInlineEditSelection()
        case .copySelection: session.copySelected()
        case .pasteSelection: session.pasteClipboard()
        case .duplicateSelection: session.duplicateSelected()
        case .deleteSelection: session.deleteSelected()
        case .selectAll: session.selectAll()
        case .autoLayout: session.autoLayout()
        case .undo: session.undo()
        case .redo: session.redo()
        }
    }

    // MARK: 原地编辑框

    private func presentInlineEditor(for target: DiagramInlineEditTarget) {
        dismissInlineEditor(save: false)
        let frameInView: CGRect
        let initialText: String
        let commitHandler: (String) -> Void

        switch target {
        case .node(let nodeID):
            guard let node = session.document.nodes.first(where: { $0.id == nodeID }) else { return }
            let tl = worldToView(CGPoint(x: node.x, y: node.y))
            let w = max(108, CGFloat(node.w) * session.viewportZoom)
            let h = max(36, CGFloat(node.h) * session.viewportZoom)
            frameInView = CGRect(x: tl.x + (CGFloat(node.w) * session.viewportZoom - w) / 2,
                                 y: tl.y + (CGFloat(node.h) * session.viewportZoom - h) / 2, width: w, height: h)
            initialText = node.text
            commitHandler = { [weak self] text in self?.session.setNodeText(nodeID, text: text) }
        case .edge(let edgeID, let labelPos):
            guard let edge = session.document.edges.first(where: { $0.id == edgeID }) else { return }
            let c = worldToView(labelPos)
            frameInView = CGRect(x: c.x - 62, y: c.y - 16, width: 124, height: 32)
            initialText = edge.label
            commitHandler = { [weak self] text in self?.session.setEdgeLabel(edgeID, label: text) }
        }

        let scroll = NSScrollView(frame: frameInView)
        scroll.hasVerticalScroller = false; scroll.hasHorizontalScroller = false
        scroll.drawsBackground = true; scroll.backgroundColor = TFNS.editorBG
        scroll.wantsLayer = true; scroll.layer?.cornerRadius = 6
        scroll.layer?.borderWidth = 1.5; scroll.layer?.borderColor = TFNS.blue500.cgColor

        let tv = DiagramInlineTextView(frame: NSRect(origin: .zero, size: frameInView.size))
        tv.string = initialText; tv.isRichText = false; tv.drawsBackground = true
        tv.backgroundColor = TFNS.editorBG; tv.textColor = TFNS.imeText; tv.insertionPointColor = TFNS.blue500
        tv.font = NSFont.systemFont(ofSize: 12.5, weight: .medium); tv.alignment = .center
        tv.textContainerInset = NSSize(width: 4, height: 6); tv.autoresizingMask = [.width, .height]
        tv.onCommit = { [weak self] text in commitHandler(text); self?.finishInlineCleanup() }
        tv.onCancel = { [weak self] in self?.finishInlineCleanup() }

        scroll.documentView = tv; addSubview(scroll)
        inlineContainer = scroll; inlineEditor = tv
        window?.makeFirstResponder(tv); tv.selectAll(nil)
    }

    private func dismissInlineEditor(save: Bool) { inlineEditor?.finish(save: save) }

    private func finishInlineCleanup() {
        inlineContainer?.removeFromSuperview()
        inlineContainer = nil; inlineEditor = nil
        if session?.inlineEditTarget != nil { session.inlineEditTarget = nil }
        window?.makeFirstResponder(self); needsDisplay = true
    }

    private func presentLineageTooltip(for clip: ClipItem, below rect: CGRect) {
        clearLineageTooltip()
        let hosting = NSHostingView(rootView: LineageTooltip(clip: clip))
        let fitting = hosting.fittingSize
        let x = max(8, min(bounds.width - fitting.width - 8, rect.midX - fitting.width / 2))
        var y = rect.maxY + 4
        if y + fitting.height > bounds.height - 8 { y = max(8, rect.minY - fitting.height - 4) }
        let host = TooltipPassthroughView(frame: NSRect(x: x, y: y, width: fitting.width, height: fitting.height))
        hosting.frame = host.bounds; host.addSubview(hosting); addSubview(host)
        tooltipHost = host
    }

    private func clearLineageTooltip() {
        hoveredBadgeNodeID = nil; tooltipHost?.removeFromSuperview(); tooltipHost = nil
    }
}

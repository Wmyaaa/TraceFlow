import Foundation
import AppKit
import CoreGraphics

struct DiagramRenderState {
    var selectedNodeIDs: Set<String> = []
    var selectedEdgeID: String? = nil
    var hoveredNodeID: String? = nil
    var hoveredPort: (nodeID: String, port: FlowPort)? = nil
    var dropTargetNodeID: String? = nil
    var isConnecting: Bool = false
    var showInteractiveChrome: Bool = true
    var pendingConnect: PendingConnect? = nil
    var tempEdgePoints: [CGPoint]? = nil
    var snapPort: (nodeID: String, port: FlowPort)? = nil
    var reconnectingEdgeID: String? = nil
    var guides: [(CGPoint, CGPoint)] = []
}

enum DiagramRenderer {

    static func draw(in ctx: CGContext, document: FlowDiagramDocument, renderState: DiagramRenderState) {
        let nodeMap = Dictionary(uniqueKeysWithValues: document.nodes.map { ($0.id, $0) })

        for edge in document.edges {
            if renderState.reconnectingEdgeID == edge.id { continue }
            guard let fn = nodeMap[edge.from], let tn = nodeMap[edge.to] else { continue }
            let obstacles = document.nodes.filter { $0.id != edge.from && $0.id != edge.to }.map(\.rect)
            drawEdge(in: ctx, edge: edge, from: fn, to: tn, obstacles: obstacles,
                     isSelected: renderState.showInteractiveChrome && renderState.selectedEdgeID == edge.id)
        }

        for node in document.nodes {
            let isSel = renderState.showInteractiveChrome && renderState.selectedNodeIDs.contains(node.id)
            let isDrop = renderState.showInteractiveChrome && renderState.dropTargetNodeID == node.id
            drawNode(in: ctx, node: node, isSelected: isSel, isDropTarget: isDrop, alpha: 1.0)
            if node.clipID != nil { drawLineageBadge(in: ctx, for: node) }
            if renderState.showInteractiveChrome && (isSel || renderState.hoveredNodeID == node.id || renderState.isConnecting) {
                for port in FlowPort.allCases {
                    let hi = (renderState.snapPort?.nodeID == node.id && renderState.snapPort?.port == port)
                          || (renderState.hoveredPort?.nodeID == node.id && renderState.hoveredPort?.port == port)
                    drawPortDot(in: ctx, at: DiagramGeometry.portPoint(of: node, port: port), highlighted: hi)
                }
            }
            if renderState.showInteractiveChrome && isSel && renderState.selectedNodeIDs.count == 1 && !renderState.isConnecting {
                drawResizeHandles(in: ctx, for: node)
            }
        }

        guard renderState.showInteractiveChrome else { return }

        if !renderState.guides.isEmpty {
            ctx.saveGState()
            ctx.setStrokeColor(TFNS.hex(0x38BDF8, alpha: 0.78).cgColor)
            ctx.setLineWidth(1.0)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            for (a, b) in renderState.guides { ctx.move(to: a); ctx.addLine(to: b); ctx.strokePath() }
            ctx.restoreGState()
        }

        if let pts = renderState.tempEdgePoints, pts.count >= 2 { drawTempPolyline(in: ctx, points: pts) }

        if let pc = renderState.pendingConnect, let fromNode = nodeMap[pc.fromNodeID] {
            if let shape = pc.previewShape {
                let size = shape.defaultSize
                let origin = DiagramGeometry.computeNewNodeOrigin(fromNode: fromNode, fromPort: pc.fromPort,
                                                                  worldPoint: pc.worldPoint, toPort: pc.toPort, size: size,
                                                                  snapToGrid: document.canvas.snapToGrid, gridSize: document.canvas.gridSize)
                let ghost = FlowNode(id: "__ghost__", shape: shape, x: Double(origin.x), y: Double(origin.y),
                                     w: Double(size.width), h: Double(size.height),
                                     text: shape.defaultText, color: shape.defaultColor, clipID: nil)
                let geom = DiagramGeometry.computeEdgeGeometry(fromRect: fromNode.rect, fromPort: pc.fromPort,
                                                               toRect: ghost.rect, toPort: pc.toPort, routing: .ortho)
                drawTempPolyline(in: ctx, points: geom.points)
                drawNode(in: ctx, node: ghost, isSelected: false, isDropTarget: false, alpha: 0.55)
            } else {
                let geom = DiagramGeometry.computeEdgeGeometry(fromRect: fromNode.rect, fromPort: pc.fromPort,
                                                               toRect: CGRect(origin: pc.worldPoint, size: .zero),
                                                               toPort: pc.toPort, routing: .ortho)
                drawTempPolyline(in: ctx, points: geom.points)
                ctx.saveGState()
                let dot = CGRect(x: pc.worldPoint.x - 5, y: pc.worldPoint.y - 5, width: 10, height: 10)
                ctx.setFillColor(TFNS.blue500.cgColor); ctx.setStrokeColor(NSColor.white.cgColor)
                ctx.setLineWidth(1.8); ctx.fillEllipse(in: dot); ctx.strokeEllipse(in: dot)
                ctx.restoreGState()
            }
        }
    }

    private static func drawNode(in ctx: CGContext, node: FlowNode, isSelected: Bool, isDropTarget: Bool, alpha: CGFloat) {
        ctx.saveGState()
        ctx.setAlpha(alpha)
        let r = node.rect
        let path = shapePath(for: node.shape, in: r)

        ctx.saveGState()
        if isDropTarget {
            ctx.setShadow(offset: .zero, blur: 10, color: TFNS.blue500.withAlphaComponent(0.65).cgColor)
        } else {
            ctx.setShadow(offset: CGSize(width: 0, height: 4), blur: 6, color: NSColor.black.withAlphaComponent(0.38).cgColor)
        }
        ctx.addPath(path); ctx.setFillColor(node.color.fillNS.cgColor); ctx.fillPath()
        ctx.restoreGState()

        ctx.addPath(path)
        ctx.setStrokeColor((isDropTarget ? TFNS.blue400 : (isSelected ? TFNS.blue500 : node.color.strokeNS)).cgColor)
        ctx.setLineWidth(isDropTarget ? 2.4 : (isSelected ? 2.2 : 1.6))
        ctx.strokePath()

        if node.shape == .subroutine {
            ctx.saveGState()
            ctx.setStrokeColor(node.color.strokeNS.withAlphaComponent(0.75).cgColor)
            ctx.setLineWidth(1.2)
            ctx.move(to: CGPoint(x: r.minX + 11, y: r.minY + 1)); ctx.addLine(to: CGPoint(x: r.minX + 11, y: r.maxY - 1))
            ctx.move(to: CGPoint(x: r.maxX - 11, y: r.minY + 1)); ctx.addLine(to: CGPoint(x: r.maxX - 11, y: r.maxY - 1))
            ctx.strokePath()
            ctx.restoreGState()
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        let para = NSMutableParagraphStyle(); para.alignment = .center; para.lineSpacing = 2
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12.5, weight: node.shape == .terminator ? .semibold : .medium),
            .foregroundColor: node.color.textNS,
            .paragraphStyle: para
        ]
        let insetX: CGFloat = (node.shape == .subroutine || node.shape == .io) ? 16 : (node.shape == .decision ? 18 : 8)
        let maxRect = r.insetBy(dx: min(insetX, r.width * 0.2), dy: 4)
        let nsText = node.text as NSString
        let tb = nsText.boundingRect(with: CGSize(width: max(20, maxRect.width), height: .greatestFiniteMagnitude),
                                     options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attrs)
        nsText.draw(with: CGRect(x: maxRect.minX, y: r.midY - tb.height / 2, width: max(20, maxRect.width), height: ceil(tb.height) + 2),
                    options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
        ctx.restoreGState()
    }

    static func shapePath(for shape: FlowShape, in r: CGRect) -> CGPath {
        switch shape {
        case .terminator: return CGPath(roundedRect: r, cornerWidth: r.height / 2, cornerHeight: r.height / 2, transform: nil)
        case .process:    return CGPath(roundedRect: r, cornerWidth: 7, cornerHeight: 7, transform: nil)
        case .subroutine: return CGPath(roundedRect: r, cornerWidth: 6, cornerHeight: 6, transform: nil)
        case .connector:
            let s = min(r.width, r.height)
            return CGPath(ellipseIn: CGRect(x: r.midX - s / 2, y: r.midY - s / 2, width: s, height: s), transform: nil)
        case .decision:
            let p = CGMutablePath()
            p.move(to: CGPoint(x: r.midX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.midY))
            p.addLine(to: CGPoint(x: r.midX, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX, y: r.midY)); p.closeSubpath()
            return p
        case .io:
            let sk = min(16, r.width * 0.2)
            let p = CGMutablePath()
            p.move(to: CGPoint(x: r.minX + sk, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX - sk, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY)); p.closeSubpath()
            return p
        }
    }

    private static func drawEdge(in ctx: CGContext, edge: FlowEdge, from: FlowNode, to: FlowNode, obstacles: [CGRect], isSelected: Bool) {
        let geom = DiagramGeometry.computeEdgeGeometry(fromRect: from.rect, fromPort: edge.fromPort,
                                                       toRect: to.rect, toPort: edge.toPort, routing: edge.routing, obstacles: obstacles)
        let strokeColor = isSelected ? TFNS.blue500 : edge.color.nsColor
        ctx.saveGState()
        ctx.addPath(DiagramGeometry.buildRoundedCGPath(points: geom.points, radius: 8))
        ctx.setStrokeColor(strokeColor.cgColor)
        ctx.setLineWidth(isSelected ? 2.5 : 1.75)
        ctx.setLineCap(.round); ctx.setLineJoin(.round)
        if edge.style == .dashed { ctx.setLineDash(phase: 0, lengths: [6, 4]) }
        ctx.strokePath()
        ctx.restoreGState()

        if geom.points.count >= 2 {
            drawArrowHead(in: ctx, from: geom.points[geom.points.count - 2], to: geom.points[geom.points.count - 1], color: strokeColor)
        }

        // 选中连线时在两端绘制可拖拽端点手柄，拖到其他端口即可切换连接点
        if isSelected, let pStart = geom.points.first, let pEnd = geom.points.last {
            drawEndpointHandle(in: ctx, at: pStart)
            drawEndpointHandle(in: ctx, at: pEnd)
        }

        let trimmed = edge.label.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty || isSelected {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            let displayStr = trimmed.isEmpty ? "双击添加文字" : trimmed
            let textColor = trimmed.isEmpty ? TFNS.gutterText : TFNS.text
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: trimmed.isEmpty ? .regular : .medium), .foregroundColor: textColor]
            let sz = (displayStr as NSString).size(withAttributes: attrs)
            let pw = max(32, ceil(sz.width) + 16)
            let pr = CGRect(x: geom.labelPosition.x - pw / 2, y: geom.labelPosition.y - 10, width: pw, height: 20)
            let pp = CGPath(roundedRect: pr, cornerWidth: 10, cornerHeight: 10, transform: nil)
            let pillFill = isSelected
                ? TFNS.dynamic(dark: 0x1E293B, light: 0xEFF6FF)
                : TFNS.editorBG
            let pillStroke = isSelected
                ? TFNS.blue500
                : TFNS.dynamic(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.16, lightAlpha: 0.16)
            ctx.saveGState()
            ctx.addPath(pp); ctx.setFillColor(pillFill.cgColor); ctx.fillPath()
            ctx.addPath(pp); ctx.setStrokeColor(pillStroke.cgColor); ctx.setLineWidth(1)
            if trimmed.isEmpty { ctx.setLineDash(phase: 0, lengths: [3, 2]) }
            ctx.strokePath()
            ctx.restoreGState()
            (displayStr as NSString).draw(at: CGPoint(x: geom.labelPosition.x - sz.width / 2, y: geom.labelPosition.y - sz.height / 2), withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    private static func drawEndpointHandle(in ctx: CGContext, at pt: CGPoint) {
        let r: CGFloat = 5.5
        let rect = CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)
        ctx.saveGState()
        ctx.setFillColor(TFNS.blue500.cgColor)
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(1.8)
        ctx.fillEllipse(in: rect)
        ctx.strokeEllipse(in: rect)
        ctx.restoreGState()
    }

    private static func drawResizeHandles(in ctx: CGContext, for node: FlowNode) {
        ctx.saveGState()
        let hs: CGFloat = 7
        for handle in ResizeHandle.allCases {
            let pt = DiagramGeometry.resizeHandlePoint(of: node.rect, handle: handle)
            let rect = CGRect(x: pt.x - hs / 2, y: pt.y - hs / 2, width: hs, height: hs)
            let path = CGPath(roundedRect: rect, cornerWidth: 2, cornerHeight: 2, transform: nil)
            ctx.addPath(path); ctx.setFillColor(TFNS.editorBG.cgColor); ctx.fillPath()
            ctx.addPath(path); ctx.setStrokeColor(TFNS.blue500.cgColor); ctx.setLineWidth(1.6); ctx.strokePath()
        }
        ctx.restoreGState()
    }

    private static func drawTempPolyline(in ctx: CGContext, points: [CGPoint]) {
        guard points.count >= 2 else { return }
        ctx.saveGState()
        ctx.addPath(DiagramGeometry.buildRoundedCGPath(points: points, radius: 6))
        ctx.setStrokeColor(TFNS.blue400.cgColor); ctx.setLineWidth(2.0); ctx.setLineDash(phase: 0, lengths: [5, 4])
        ctx.strokePath()
        ctx.restoreGState()
        drawArrowHead(in: ctx, from: points[points.count - 2], to: points[points.count - 1], color: TFNS.blue400)
    }

    private static func drawArrowHead(in ctx: CGContext, from: CGPoint, to: CGPoint, color: NSColor) {
        let angle = atan2(to.y - from.y, to.x - from.x)
        let back = CGPoint(x: to.x - cos(angle) * 9, y: to.y - sin(angle) * 9)
        ctx.saveGState()
        ctx.move(to: to)
        ctx.addLine(to: CGPoint(x: back.x - sin(angle) * 4.2, y: back.y + cos(angle) * 4.2))
        ctx.addLine(to: CGPoint(x: back.x + sin(angle) * 4.2, y: back.y - cos(angle) * 4.2))
        ctx.closePath(); ctx.setFillColor(color.cgColor); ctx.fillPath()
        ctx.restoreGState()
    }

    private static func drawPortDot(in ctx: CGContext, at pt: CGPoint, highlighted: Bool) {
        let r: CGFloat = highlighted ? 6.2 : 4.6
        let rect = CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)
        ctx.saveGState()
        ctx.setFillColor((highlighted ? TFNS.blue500 : TFNS.editorBG).cgColor)
        ctx.setStrokeColor((highlighted ? NSColor.white : TFNS.blue400).cgColor)
        ctx.setLineWidth(1.8); ctx.fillEllipse(in: rect); ctx.strokeEllipse(in: rect)
        ctx.restoreGState()
    }

    private static func drawLineageBadge(in ctx: CGContext, for node: FlowNode) {
        let rect = DiagramGeometry.lineageBadgeRect(for: node)
        let path = CGPath(roundedRect: rect, cornerWidth: 9, cornerHeight: 9, transform: nil)
        ctx.saveGState()
        ctx.addPath(path); ctx.setFillColor(TFNS.blue500.withAlphaComponent(0.24).cgColor); ctx.fillPath()
        ctx.addPath(path); ctx.setStrokeColor(TFNS.blue400.withAlphaComponent(0.6).cgColor); ctx.setLineWidth(1); ctx.strokePath()
        ctx.restoreGState()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        let text = "🔗 血缘" as NSString
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 9.5, weight: .semibold), .foregroundColor: TFNS.hex(0x93C5FD)]
        let sz = text.size(withAttributes: attrs)
        text.draw(at: CGPoint(x: rect.midX - sz.width / 2, y: rect.midY - sz.height / 2), withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
    }

    static func exportSVG(document: FlowDiagramDocument, includeBackground: Bool = true) -> String {
        let box = DiagramGeometry.boundingBox(of: document.nodes, padding: 40)
        let w = Int(ceil(box.width)), h = Int(ceil(box.height))
        let nodeMap = Dictionary(uniqueKeysWithValues: document.nodes.map { ($0.id, $0) })
        var svg = """
        <?xml version="1.0" encoding="UTF-8"?>
        <svg xmlns="http://www.w3.org/2000/svg" width="\(w)" height="\(h)" viewBox="0 0 \(w) \(h)">
          <defs>
            <marker id="arrow-default" viewBox="0 0 10 10" refX="8.5" refY="5" markerWidth="6.5" markerHeight="6.5" orient="auto-start-reverse"><path d="M 0 1.2 L 9 5 L 0 8.8 z" fill="#7D8799"/></marker>
            <marker id="arrow-green" viewBox="0 0 10 10" refX="8.5" refY="5" markerWidth="6.5" markerHeight="6.5" orient="auto-start-reverse"><path d="M 0 1.2 L 9 5 L 0 8.8 z" fill="#4ADE80"/></marker>
            <marker id="arrow-red" viewBox="0 0 10 10" refX="8.5" refY="5" markerWidth="6.5" markerHeight="6.5" orient="auto-start-reverse"><path d="M 0 1.2 L 9 5 L 0 8.8 z" fill="#F87171"/></marker>
          </defs>
          <style>text { font-family: -apple-system, BlinkMacSystemFont, 'PingFang SC', sans-serif; }</style>
        """
        if includeBackground { svg += "\n  <rect width=\"\(w)\" height=\"\(h)\" fill=\"#1E1E1E\"/>" }
        svg += String(format: "\n  <g transform=\"translate(%.1f, %.1f)\">", -box.minX, -box.minY)
        for edge in document.edges {
            guard let fn = nodeMap[edge.from], let tn = nodeMap[edge.to] else { continue }
            let geom = DiagramGeometry.computeEdgeGeometry(fromRect: fn.rect, fromPort: edge.fromPort, toRect: tn.rect, toPort: edge.toPort, routing: edge.routing)
            let d = DiagramGeometry.buildRoundedSVGPath(points: geom.points, radius: 8)
            let dash = edge.style == .dashed ? " stroke-dasharray=\"6 4\"" : ""
            svg += "\n    <path d=\"\(d)\" fill=\"none\" stroke=\"\(edge.color.cssHex)\" stroke-width=\"1.75\" stroke-linecap=\"round\" stroke-linejoin=\"round\"\(dash) marker-end=\"url(#arrow-\(edge.color.rawValue))\"/>"
            let lbl = edge.label.trimmingCharacters(in: .whitespacesAndNewlines)
            if !lbl.isEmpty {
                let pw = max(28, Double(lbl.count) * 11 + 14)
                svg += String(format: "\n    <rect x=\"%.1f\" y=\"%.1f\" width=\"%.1f\" height=\"20\" rx=\"10\" fill=\"#1E1E1E\" stroke=\"rgba(255,255,255,0.16)\"/>", geom.labelPosition.x - pw / 2, geom.labelPosition.y - 10, pw)
                svg += String(format: "\n    <text x=\"%.1f\" y=\"%.1f\" fill=\"#CBD5E1\" font-size=\"11\" text-anchor=\"middle\" dominant-baseline=\"central\">%@</text>", geom.labelPosition.x, geom.labelPosition.y, xmlEscape(lbl))
            }
        }
        for n in document.nodes {
            svg += String(format: "\n    <g transform=\"translate(%.1f, %.1f)\">", n.x, n.y)
            let fill = n.color.fillCSS, stroke = n.color.strokeCSS
            switch n.shape {
            case .terminator: svg += String(format: "<rect width=\"%.1f\" height=\"%.1f\" rx=\"%.1f\" fill=\"%@\" stroke=\"%@\" stroke-width=\"1.6\"/>", n.w, n.h, n.h / 2, fill, stroke)
            case .process:    svg += String(format: "<rect width=\"%.1f\" height=\"%.1f\" rx=\"7\" fill=\"%@\" stroke=\"%@\" stroke-width=\"1.6\"/>", n.w, n.h, fill, stroke)
            case .subroutine:
                svg += String(format: "<rect width=\"%.1f\" height=\"%.1f\" rx=\"6\" fill=\"%@\" stroke=\"%@\" stroke-width=\"1.6\"/>", n.w, n.h, fill, stroke)
                svg += String(format: "<line x1=\"11\" y1=\"0\" x2=\"11\" y2=\"%.1f\" stroke=\"%@\" stroke-width=\"1.2\"/>", n.h, stroke)
                svg += String(format: "<line x1=\"%.1f\" y1=\"0\" x2=\"%.1f\" y2=\"%.1f\" stroke=\"%@\" stroke-width=\"1.2\"/>", n.w - 11, n.w - 11, n.h, stroke)
            case .connector:  svg += String(format: "<circle cx=\"%.1f\" cy=\"%.1f\" r=\"%.1f\" fill=\"%@\" stroke=\"%@\" stroke-width=\"1.6\"/>", n.w / 2, n.h / 2, min(n.w, n.h) / 2, fill, stroke)
            case .decision:   svg += String(format: "<polygon points=\"%.1f,0 %.1f,%.1f %.1f,%.1f 0,%.1f\" fill=\"%@\" stroke=\"%@\" stroke-width=\"1.6\" stroke-linejoin=\"round\"/>", n.w / 2, n.w, n.h / 2, n.w / 2, n.h, n.h / 2, fill, stroke)
            case .io:
                let sk = min(16, n.w * 0.2)
                svg += String(format: "<polygon points=\"%.1f,0 %.1f,0 %.1f,%.1f 0,%.1f\" fill=\"%@\" stroke=\"%@\" stroke-width=\"1.6\" stroke-linejoin=\"round\"/>", sk, n.w, n.w - sk, n.h, n.h, fill, stroke)
            }
            let lines = n.text.components(separatedBy: "\n")
            let startY = n.h / 2 - Double(lines.count - 1) * 8.0
            for (idx, line) in lines.enumerated() {
                svg += String(format: "<text x=\"%.1f\" y=\"%.1f\" fill=\"%@\" font-size=\"12.5\" text-anchor=\"middle\" dominant-baseline=\"central\">%@</text>", n.w / 2, startY + Double(idx) * 16.0, n.color.textCSS, xmlEscape(line))
            }
            svg += "</g>"
        }
        return svg + "\n  </g>\n</svg>\n"
    }

    static func exportPNG(document: FlowDiagramDocument, scale: CGFloat = 2.0, includeBackground: Bool = true) -> Data? {
        let box = DiagramGeometry.boundingBox(of: document.nodes, padding: 40)
        let pw = max(1, Int(ceil(box.width * scale))), ph = max(1, Int(ceil(box.height * scale)))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pw, pixelsHigh: ph, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = box.size
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep)?.cgContext else { return nil }
        ctx.saveGState()
        ctx.translateBy(x: 0, y: CGFloat(ph)); ctx.scaleBy(x: scale, y: -scale)
        if includeBackground { ctx.setFillColor(TFNS.editorBG.cgColor); ctx.fill(CGRect(origin: .zero, size: box.size)) }
        ctx.translateBy(x: -box.minX, y: -box.minY)
        var rs = DiagramRenderState(); rs.showInteractiveChrome = false
        draw(in: ctx, document: document, renderState: rs)
        ctx.restoreGState()
        return rep.representation(using: .png, properties: [:])
    }

    static func exportPDF(document: FlowDiagramDocument, includeBackground: Bool = true) -> Data? {
        let box = DiagramGeometry.boundingBox(of: document.nodes, padding: 40)
        var mediaBox = CGRect(origin: .zero, size: box.size)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else { return nil }
        ctx.beginPDFPage(nil)
        ctx.saveGState()
        ctx.translateBy(x: 0, y: box.height); ctx.scaleBy(x: 1, y: -1)
        if includeBackground { ctx.setFillColor(TFNS.editorBG.cgColor); ctx.fill(CGRect(origin: .zero, size: box.size)) }
        ctx.translateBy(x: -box.minX, y: -box.minY)
        var rs = DiagramRenderState(); rs.showInteractiveChrome = false
        draw(in: ctx, document: document, renderState: rs)
        ctx.restoreGState()
        ctx.endPDFPage(); ctx.closePDF()
        return data as Data
    }

    private static func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
         .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}

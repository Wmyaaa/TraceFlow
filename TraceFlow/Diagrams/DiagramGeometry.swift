import Foundation
import CoreGraphics

struct EdgeRouteGeometry {
    let points: [CGPoint]
    let labelPosition: CGPoint
}

struct AlignmentGuideResult {
    let snappedOrigin: CGPoint
    let guides: [(CGPoint, CGPoint)]
}

enum DiagramGeometry {
    static func snap(_ value: CGFloat, enabled: Bool, gridSize: Int) -> CGFloat {
        guard enabled, gridSize > 1 else { return value.rounded() }
        let g = CGFloat(gridSize)
        return (value / g).rounded() * g
    }
    static func portDirection(_ port: FlowPort) -> CGVector {
        switch port {
        case .top: return CGVector(dx: 0, dy: -1)
        case .right: return CGVector(dx: 1, dy: 0)
        case .bottom: return CGVector(dx: 0, dy: 1)
        case .left: return CGVector(dx: -1, dy: 0)
        }
    }
    static func portPoint(of rect: CGRect, port: FlowPort) -> CGPoint {
        switch port {
        case .top: return CGPoint(x: rect.midX, y: rect.minY)
        case .right: return CGPoint(x: rect.maxX, y: rect.midY)
        case .bottom: return CGPoint(x: rect.midX, y: rect.maxY)
        case .left: return CGPoint(x: rect.minX, y: rect.midY)
        }
    }
    static func portPoint(of node: FlowNode, port: FlowPort) -> CGPoint { portPoint(of: node.rect, port: port) }

    static func chooseTargetPort(fromPort: FlowPort, fromPoint: CGPoint, targetPoint: CGPoint, isQuickExtend: Bool) -> FlowPort {
        if isQuickExtend { return fromPort.opposite }
        let dx = targetPoint.x - fromPoint.x, dy = targetPoint.y - fromPoint.y
        return abs(dx) >= abs(dy) ? (dx >= 0 ? .left : .right) : (dy >= 0 ? .top : .bottom)
    }

    static func computeNewNodeOrigin(fromNode: FlowNode, fromPort: FlowPort, worldPoint: CGPoint,
                                     toPort: FlowPort, size: CGSize, snapToGrid: Bool, gridSize: Int) -> CGPoint {
        var nx: CGFloat, ny: CGFloat
        switch toPort {
        case .top:    nx = worldPoint.x - size.width / 2; ny = worldPoint.y
        case .bottom: nx = worldPoint.x - size.width / 2; ny = worldPoint.y - size.height
        case .left:   nx = worldPoint.x; ny = worldPoint.y - size.height / 2
        case .right:  nx = worldPoint.x - size.width; ny = worldPoint.y - size.height / 2
        }
        let fc = fromNode.center
        if (toPort == .top || toPort == .bottom) && abs((nx + size.width / 2) - fc.x) <= 18 { nx = fc.x - size.width / 2 }
        if (toPort == .left || toPort == .right) && abs((ny + size.height / 2) - fc.y) <= 18 { ny = fc.y - size.height / 2 }
        return CGPoint(x: snap(nx, enabled: snapToGrid, gridSize: gridSize),
                       y: snap(ny, enabled: snapToGrid, gridSize: gridSize))
    }

    static func computeEdgeGeometry(fromRect: CGRect, fromPort: FlowPort,
                                    toRect: CGRect, toPort: FlowPort,
                                    routing: FlowEdgeRouting) -> EdgeRouteGeometry {
        let p1 = portPoint(of: fromRect, port: fromPort)
        let p2 = portPoint(of: toRect, port: toPort)
        if routing == .straight {
            return EdgeRouteGeometry(points: [p1, p2], labelPosition: CGPoint(x: (p1.x + p2.x) / 2, y: (p1.y + p2.y) / 2))
        }
        let d1 = portDirection(fromPort), d2 = portDirection(toPort)
        let pad: CGFloat = 26
        let s1 = CGPoint(x: p1.x + d1.dx * pad, y: p1.y + d1.dy * pad)
        let s2 = CGPoint(x: p2.x + d2.dx * pad, y: p2.y + d2.dy * pad)
        var pts: [CGPoint] = [p1, s1]
        let isH1 = (d1.dx != 0), isH2 = (d2.dx != 0)

        if !isH1 && !isH2 {
            let sameFlow = (d1.dy > 0 && d2.dy < 0 && s2.y >= s1.y) || (d1.dy < 0 && d2.dy > 0 && s2.y <= s1.y)
            if abs(p1.x - p2.x) < 2 && sameFlow { pts = [p1, p2] }
            else if sameFlow {
                let midY = (s1.y + s2.y) / 2
                pts.append(contentsOf: [CGPoint(x: s1.x, y: midY), CGPoint(x: s2.x, y: midY), s2, p2])
            } else {
                let sideX = (p1.x <= p2.x) ? max(fromRect.maxX, toRect.maxX) + 34 : min(fromRect.minX, toRect.minX) - 34
                pts.append(contentsOf: [CGPoint(x: sideX, y: s1.y), CGPoint(x: sideX, y: s2.y), s2, p2])
            }
        } else if isH1 && isH2 {
            let sameFlow = (d1.dx > 0 && d2.dx < 0 && s2.x >= s1.x) || (d1.dx < 0 && d2.dx > 0 && s2.x <= s1.x)
            if abs(p1.y - p2.y) < 2 && sameFlow { pts = [p1, p2] }
            else if sameFlow {
                let midX = (s1.x + s2.x) / 2
                pts.append(contentsOf: [CGPoint(x: midX, y: s1.y), CGPoint(x: midX, y: s2.y), s2, p2])
            } else {
                let sideY = min(fromRect.minY, toRect.minY) - 32
                pts.append(contentsOf: [CGPoint(x: s1.x, y: sideY), CGPoint(x: s2.x, y: sideY), s2, p2])
            }
        } else if isH1 && !isH2 {
            let corner = CGPoint(x: s2.x, y: s1.y)
            if (d1.dx > 0 ? corner.x >= s1.x - 4 : corner.x <= s1.x + 4) {
                pts.append(contentsOf: [corner, s2, p2])
            } else {
                let midY = (s1.y + s2.y) / 2
                pts.append(contentsOf: [CGPoint(x: s1.x, y: midY), CGPoint(x: s2.x, y: midY), s2, p2])
            }
        } else {
            let corner = CGPoint(x: s1.x, y: s2.y)
            if (d1.dy > 0 ? corner.y >= s1.y - 4 : corner.y <= s1.y + 4) {
                pts.append(contentsOf: [corner, s2, p2])
            } else {
                let midX = (s1.x + s2.x) / 2
                pts.append(contentsOf: [CGPoint(x: midX, y: s1.y), CGPoint(x: midX, y: s2.y), s2, p2])
            }
        }
        var clean: [CGPoint] = []
        for pt in pts {
            if let last = clean.last, hypot(pt.x - last.x, pt.y - last.y) <= 0.5 { continue }
            clean.append(pt)
        }
        if clean.count < 2 { clean = [p1, p2] }
        return EdgeRouteGeometry(points: clean, labelPosition: polylineMidpoint(clean))
    }

    static func computeTempEdgePoints(fromNode: FlowNode, fromPort: FlowPort, toPoint: CGPoint) -> [CGPoint] {
        let p1 = portPoint(of: fromNode, port: fromPort), d1 = portDirection(fromPort)
        if d1.dx != 0 {
            let midX = (p1.x + toPoint.x) / 2
            return [p1, CGPoint(x: midX, y: p1.y), CGPoint(x: midX, y: toPoint.y), toPoint]
        }
        let midY = (p1.y + toPoint.y) / 2
        return [p1, CGPoint(x: p1.x, y: midY), CGPoint(x: toPoint.x, y: midY), toPoint]
    }

    static func polylineMidpoint(_ pts: [CGPoint]) -> CGPoint {
        guard pts.count >= 2 else { return pts.first ?? .zero }
        var segs: [(a: CGPoint, b: CGPoint, len: CGFloat)] = []
        var total: CGFloat = 0
        for i in 0..<(pts.count - 1) {
            let l = hypot(pts[i + 1].x - pts[i].x, pts[i + 1].y - pts[i].y)
            segs.append((pts[i], pts[i + 1], l)); total += l
        }
        var target = total * 0.48
        for (idx, s) in segs.enumerated() {
            if target <= s.len || idx == segs.count - 1 {
                let t = s.len > 0 ? max(0, min(1, target / s.len)) : 0.5
                return CGPoint(x: s.a.x + (s.b.x - s.a.x) * t, y: s.a.y + (s.b.y - s.a.y) * t)
            }
            target -= s.len
        }
        return pts[0]
    }

    static func buildRoundedCGPath(points pts: [CGPoint], radius: CGFloat = 8) -> CGPath {
        let path = CGMutablePath()
        guard pts.count >= 2 else { return path }
        path.move(to: pts[0])
        if pts.count == 2 { path.addLine(to: pts[1]); return path }
        for i in 1..<(pts.count - 1) {
            let p0 = pts[i - 1], p1 = pts[i], p2 = pts[i + 1]
            let len1 = hypot(p1.x - p0.x, p1.y - p0.y), len2 = hypot(p2.x - p1.x, p2.y - p1.y)
            let r = min(radius, len1 / 2, len2 / 2)
            if r < 1 { path.addLine(to: p1); continue }
            path.addLine(to: CGPoint(x: p1.x - ((p1.x - p0.x) / len1) * r, y: p1.y - ((p1.y - p0.y) / len1) * r))
            path.addQuadCurve(to: CGPoint(x: p1.x + ((p2.x - p1.x) / len2) * r, y: p1.y + ((p2.y - p1.y) / len2) * r), control: p1)
        }
        path.addLine(to: pts[pts.count - 1])
        return path
    }

    static func buildRoundedSVGPath(points pts: [CGPoint], radius: CGFloat = 8) -> String {
        guard pts.count >= 2 else { return "" }
        if pts.count == 2 { return String(format: "M %.1f %.1f L %.1f %.1f", pts[0].x, pts[0].y, pts[1].x, pts[1].y) }
        var d = String(format: "M %.1f %.1f", pts[0].x, pts[0].y)
        for i in 1..<(pts.count - 1) {
            let p0 = pts[i - 1], p1 = pts[i], p2 = pts[i + 1]
            let len1 = hypot(p1.x - p0.x, p1.y - p0.y), len2 = hypot(p2.x - p1.x, p2.y - p1.y)
            let r = min(radius, len1 / 2, len2 / 2)
            if r < 1 { d += String(format: " L %.1f %.1f", p1.x, p1.y); continue }
            let ax = p1.x - ((p1.x - p0.x) / len1) * r, ay = p1.y - ((p1.y - p0.y) / len1) * r
            let bx = p1.x + ((p2.x - p1.x) / len2) * r, by = p1.y + ((p2.y - p1.y) / len2) * r
            d += String(format: " L %.1f %.1f Q %.1f %.1f %.1f %.1f", ax, ay, p1.x, p1.y, bx, by)
        }
        let last = pts[pts.count - 1]
        return d + String(format: " L %.1f %.1f", last.x, last.y)
    }

    static func hitTestNode(at point: CGPoint, in nodes: [FlowNode]) -> FlowNode? {
        nodes.reversed().first { $0.rect.contains(point) }
    }
    static func lineageBadgeRect(for node: FlowNode) -> CGRect {
        CGRect(x: node.x + node.w - 42, y: node.y - 11, width: 46, height: 18)
    }
    static func hitTestLineageBadge(at point: CGPoint, in nodes: [FlowNode]) -> FlowNode? {
        nodes.reversed().first { $0.clipID != nil && lineageBadgeRect(for: $0).contains(point) }
    }
    static func hitTestPort(at point: CGPoint, in nodes: [FlowNode], excluding nodeID: String? = nil, radius: CGFloat = 12) -> (node: FlowNode, port: FlowPort)? {
        var best: (FlowNode, FlowPort, CGFloat)?
        for node in nodes.reversed() where node.id != nodeID {
            for port in FlowPort.allCases {
                let dist = hypot(portPoint(of: node, port: port).x - point.x, portPoint(of: node, port: port).y - point.y)
                if dist <= radius && (best == nil || dist < best!.2) { best = (node, port, dist) }
            }
        }
        return best.map { ($0.0, $0.1) }
    }
    static func hitTestEdge(at point: CGPoint, nodes: [FlowNode], edges: [FlowEdge], tolerance: CGFloat = 9) -> (edge: FlowEdge, labelPos: CGPoint)? {
        let map = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
        for edge in edges.reversed() {
            guard let fn = map[edge.from], let tn = map[edge.to] else { continue }
            let geom = computeEdgeGeometry(fromRect: fn.rect, fromPort: edge.fromPort, toRect: tn.rect, toPort: edge.toPort, routing: edge.routing)
            if !edge.label.trimmingCharacters(in: .whitespaces).isEmpty {
                let w = max(28, CGFloat(edge.label.count) * 11 + 14)
                if CGRect(x: geom.labelPosition.x - w / 2, y: geom.labelPosition.y - 10, width: w, height: 20).contains(point) {
                    return (edge, geom.labelPosition)
                }
            }
            for i in 0..<(geom.points.count - 1) where distancePointToSegment(point, geom.points[i], geom.points[i + 1]) <= tolerance {
                return (edge, geom.labelPosition)
            }
        }
        return nil
    }
    private static func distancePointToSegment(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y, lenSq = dx * dx + dy * dy
        guard lenSq > 0.0001 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lenSq))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    static func computeAlignmentGuides(movingSize: CGSize, proposedOrigin: CGPoint, otherNodes: [FlowNode], threshold: CGFloat = 7) -> AlignmentGuideResult {
        var nx = proposedOrigin.x, ny = proposedOrigin.y
        let myCx = nx + movingSize.width / 2, myCy = ny + movingSize.height / 2
        var guides: [(CGPoint, CGPoint)] = []
        for other in otherNodes {
            let oCx = CGFloat(other.x + other.w / 2), oCy = CGFloat(other.y + other.h / 2)
            if abs(myCx - oCx) <= threshold {
                nx = (oCx - movingSize.width / 2).rounded()
                guides.append((CGPoint(x: oCx, y: min(ny, CGFloat(other.y)) - 30),
                               CGPoint(x: oCx, y: max(ny + movingSize.height, CGFloat(other.y + other.h)) + 30)))
            }
            if abs(myCy - oCy) <= threshold {
                ny = (oCy - movingSize.height / 2).rounded()
                guides.append((CGPoint(x: min(nx, CGFloat(other.x)) - 30, y: oCy),
                               CGPoint(x: max(nx + movingSize.width, CGFloat(other.x + other.w)) + 30, y: oCy)))
            }
        }
        return AlignmentGuideResult(snappedOrigin: CGPoint(x: nx, y: ny), guides: guides)
    }

    static func computeAutoLayout(nodes: [FlowNode], edges: [FlowEdge], snapToGrid: Bool, gridSize: Int) -> [String: CGPoint] {
        guard !nodes.isEmpty else { return [:] }
        var inDeg = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, 0) })
        var adj = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, [String]()) })
        for e in edges where adj[e.from] != nil && inDeg[e.to] != nil {
            adj[e.from, default: []].append(e.to)
            inDeg[e.to, default: 0] += 1
        }
        var level: [String: Int] = [:], queue: [String] = []
        for n in nodes where (inDeg[n.id] ?? 0) == 0 { level[n.id] = 0; queue.append(n.id) }
        if queue.isEmpty { level[nodes[0].id] = 0; queue.append(nodes[0].id) }
        var head = 0
        while head < queue.count {
            let u = queue[head]; head += 1; let lv = level[u] ?? 0
            for v in (adj[u] ?? []) where level[v] == nil { level[v] = lv + 1; queue.append(v) }
        }
        for n in nodes where level[n.id] == nil { level[n.id] = 0 }
        var layers: [Int: [FlowNode]] = [:]
        for n in nodes { layers[level[n.id] ?? 0, default: []].append(n) }
        var result: [String: CGPoint] = [:]
        var y: CGFloat = 40
        for lv in layers.keys.sorted() {
            let row = layers[lv] ?? []
            let totalW = row.reduce(CGFloat(0)) { $0 + CGFloat($1.w) } + CGFloat(max(0, row.count - 1)) * 56
            var x: CGFloat = 460 - totalW / 2
            var maxH: CGFloat = 0
            for n in row {
                result[n.id] = CGPoint(x: snap(x, enabled: snapToGrid, gridSize: gridSize),
                                       y: snap(y, enabled: snapToGrid, gridSize: gridSize))
                x += CGFloat(n.w) + 56
                maxH = max(maxH, CGFloat(n.h))
            }
            y += maxH + 46
        }
        return result
    }

    static func boundingBox(of nodes: [FlowNode], padding: CGFloat = 40) -> CGRect {
        guard let first = nodes.first else { return CGRect(x: 0, y: 0, width: 640, height: 420) }
        var minX = CGFloat(first.x), minY = CGFloat(first.y)
        var maxX = CGFloat(first.x + first.w), maxY = CGFloat(first.y + first.h)
        for n in nodes.dropFirst() {
            minX = min(minX, CGFloat(n.x)); minY = min(minY, CGFloat(n.y))
            maxX = max(maxX, CGFloat(n.x + n.w)); maxY = max(maxY, CGFloat(n.y + n.h))
        }
        return CGRect(x: minX - padding, y: minY - padding,
                      width: max(120, (maxX - minX) + padding * 2),
                      height: max(120, (maxY - minY) + padding * 2))
    }
}

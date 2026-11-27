import XCTest
import AppKit
@testable import TraceFlow

/// 阶段 4A（流程图画板 + 画图自定义快捷键）单元测试套件
/// 覆盖：JSON 持久化、几何路由与自动排版、commit 事务与脏标记、方案 A 创建与浮条切图、
/// 复制粘贴（含内部连线）、SVG/PNG/PDF 导出、自定义快捷键冲突检测及 EditorSession 集成。
final class DiagramTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tf-diag-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func makeClip(id: String = "CLIP-1", title: String = "RFC 9110 重试语义") -> ClipItem {
        ClipItem(
            id: id,
            kind: .text,
            plain: title,
            primaryPath: nil,
            mediaFile: nil,
            thumbnailFile: nil,
            sourceName: "Safari",
            sourceBundleID: "com.apple.Safari",
            sourceURL: "https://example.com",
            uti: "public.utf8-plain-text",
            byteCount: title.utf8.count,
            createdAt: Date(),
            userTags: ["协议"],
            isFavorite: false,
            hasBookmark: false
        )
    }

    // MARK: - 1. 数据模型与 .tfflow JSON 持久化

    func testFlowDiagramDocumentRoundTripJSON() throws {
        let original = FlowDiagramDocument.makeTemplate(.retry)
        let data = try original.encodePrettyJSON()
        let decoded = try FlowDiagramDocument.decode(from: data)

        XCTAssertEqual(decoded.format, "traceflow.diagram")
        XCTAssertEqual(decoded.version, 1)
        XCTAssertEqual(decoded.kind, "flowchart")
        XCTAssertEqual(decoded, original)
        XCTAssertEqual(decoded.nodes.count, 8)
        XCTAssertEqual(decoded.edges.count, 8)
    }

    func testFlowDiagramDecodeHandlesMinimalJSON() throws {
        let minimal = Data(#"{"nodes":[],"edges":[]}"#.utf8)
        let decoded = try FlowDiagramDocument.decode(from: minimal)
        XCTAssertEqual(decoded.format, "traceflow.diagram")
        XCTAssertEqual(decoded.version, 1)
        XCTAssertEqual(decoded.kind, "flowchart")
        XCTAssertTrue(decoded.canvas.showGrid)
        XCTAssertEqual(decoded.canvas.gridSize, 20)
    }

    func testAllTemplatesHaveValidEdgeReferences() {
        for tpl in FlowDiagramDocument.Template.allCases {
            let doc = FlowDiagramDocument.makeTemplate(tpl)
            XCTAssertFalse(doc.nodes.isEmpty, "模板 \(tpl.rawValue) 至少包含一个节点")
            let ids = Set(doc.nodes.map(\.id))
            for edge in doc.edges {
                XCTAssertTrue(ids.contains(edge.from), "模板 \(tpl.rawValue) 边起点无效: \(edge.from)")
                XCTAssertTrue(ids.contains(edge.to), "模板 \(tpl.rawValue) 边终点无效: \(edge.to)")
            }
        }
    }

    // MARK: - 2. 几何路由、命中测试、对齐吸附与自动排版

    func testPortPointsAndTargetPortSelection() {
        let rect = CGRect(x: 100, y: 200, width: 160, height: 48)
        XCTAssertEqual(DiagramGeometry.portPoint(of: rect, port: .top), CGPoint(x: 180, y: 200))
        XCTAssertEqual(DiagramGeometry.portPoint(of: rect, port: .bottom), CGPoint(x: 180, y: 248))
        XCTAssertEqual(DiagramGeometry.portPoint(of: rect, port: .left), CGPoint(x: 100, y: 224))
        XCTAssertEqual(DiagramGeometry.portPoint(of: rect, port: .right), CGPoint(x: 260, y: 224))

        // 轻点端口快捷延伸：必然取对侧端口
        let quick = DiagramGeometry.chooseTargetPort(
            fromPort: .bottom,
            fromPoint: CGPoint(x: 180, y: 248),
            targetPoint: CGPoint(x: 180, y: 332),
            isQuickExtend: true
        )
        XCTAssertEqual(quick, .top)

        // 自由向右拖线：自动取目标节点左端口
        let freeRight = DiagramGeometry.chooseTargetPort(
            fromPort: .bottom,
            fromPoint: CGPoint(x: 100, y: 100),
            targetPoint: CGPoint(x: 320, y: 140),
            isQuickExtend: false
        )
        XCTAssertEqual(freeRight, .left)
    }

    func testOptionANewNodeCenterLineAutoStraighten() {
        let source = FlowNode(id: "s", shape: .process, x: 200, y: 100, w: 160, h: 48,
                              text: "源节点", color: .slate, clipID: nil)
        // 源节点中心 X = 280，落点偏离 10pt（在 18pt 容差内）应自动拉直对齐
        let origin = DiagramGeometry.computeNewNodeOrigin(
            fromNode: source,
            fromPort: .bottom,
            worldPoint: CGPoint(x: 290, y: 220),
            toPort: .top,
            size: CGSize(width: 160, height: 48),
            snapToGrid: true,
            gridSize: 20
        )
        XCTAssertEqual(origin.x + 80, 280, accuracy: 0.1, "18pt 容差内应与源节点垂直中心线对齐")
    }

    func testOrthoAndStraightEdgeGeometryAndHitTesting() {
        let n1 = FlowNode(id: "n1", shape: .terminator, x: 100, y: 40, w: 132, h: 42, text: "开始", color: .blue, clipID: nil)
        let n2 = FlowNode(id: "n2", shape: .process, x: 260, y: 180, w: 156, h: 48, text: "处理", color: .slate, clipID: nil)
        let edge = FlowEdge(id: "e1", from: "n1", fromPort: .bottom, to: "n2", toPort: .top, label: "下一步", routing: .ortho)

        let ortho = DiagramGeometry.computeEdgeGeometry(
            fromRect: n1.rect, fromPort: .bottom, toRect: n2.rect, toPort: .top, routing: .ortho
        )
        XCTAssertGreaterThanOrEqual(ortho.points.count, 4, "错列节点正交折线应包含拐点")
        let svgPath = DiagramGeometry.buildRoundedSVGPath(points: ortho.points, radius: 8)
        XCTAssertTrue(svgPath.contains("Q "), "正交折线应生成圆角二次贝塞尔拐点")

        let straight = DiagramGeometry.computeEdgeGeometry(
            fromRect: n1.rect, fromPort: .bottom, toRect: n2.rect, toPort: .top, routing: .straight
        )
        XCTAssertEqual(straight.points.count, 2)

        // 命中测试：标签位置与节点中心应准确命中
        let hitEdge = DiagramGeometry.hitTestEdge(at: ortho.labelPosition, nodes: [n1, n2], edges: [edge])
        XCTAssertEqual(hitEdge?.edge.id, "e1")
        XCTAssertEqual(DiagramGeometry.hitTestNode(at: n1.center, in: [n1, n2])?.id, "n1")
        let hitPort = DiagramGeometry.hitTestPort(at: DiagramGeometry.portPoint(of: n2, port: .top), in: [n1, n2])
        XCTAssertEqual(hitPort?.node.id, "n2")
        XCTAssertEqual(hitPort?.port, .top)
    }

    func testAlignmentGuidesSnapWithinThreshold() {
        let fixed = FlowNode(id: "a", shape: .process, x: 300, y: 100, w: 160, h: 48, text: "A", color: .slate, clipID: nil)
        // moving 中心 X = 304 + 80 = 384，距 fixed 中心 380 仅 4pt（<= 7pt 阈值）
        let res = DiagramGeometry.computeAlignmentGuides(
            movingSize: CGSize(width: 160, height: 48),
            proposedOrigin: CGPoint(x: 304, y: 260),
            otherNodes: [fixed],
            threshold: 7
        )
        XCTAssertEqual(res.snappedOrigin.x, 300, accuracy: 0.1)
        XCTAssertEqual(res.guides.count, 1)
    }

    func testAutoLayoutPlacesNodesInNonOverlappingLayers() {
        let doc = FlowDiagramDocument.makeTemplate(.retry)
        let positions = DiagramGeometry.computeAutoLayout(
            nodes: doc.nodes, edges: doc.edges, snapToGrid: true, gridSize: 20
        )
        XCTAssertEqual(positions.count, doc.nodes.count)

        let laidOutRects: [CGRect] = doc.nodes.map { n in
            let pt = positions[n.id]!
            return CGRect(x: pt.x, y: pt.y, width: CGFloat(n.w), height: CGFloat(n.h))
        }
        // 校验任意两节点包围盒不重叠
        for i in 0..<laidOutRects.count {
            for j in (i + 1)..<laidOutRects.count {
                XCTAssertFalse(laidOutRects[i].intersects(laidOutRects[j]),
                               "自动整理后节点 \(i) 与 \(j) 不应重叠")
            }
        }
        // 起点层应在下游节点之上
        XCTAssertLessThan(positions["n1"]!.y, positions["n2"]!.y)
        XCTAssertLessThan(positions["n2"]!.y, positions["n3"]!.y)
    }

    // MARK: - 3. 方案 A 创建、commit 事务、撤销栈与精确脏标记

    func testOptionAPendingConnectCreatesNodeAndEdgeAtomically() {
        let session = DiagramSession(document: FlowDiagramDocument.makeTemplate(.blank))
        guard let rootID = session.document.nodes.first?.id else { XCTFail(); return }
        XCTAssertFalse(session.isDirty)

        // 模拟从根节点底部拉线到空白处松手 -> 选择判断框
        session.pendingConnect = PendingConnect(
            fromNodeID: rootID, fromPort: .bottom,
            worldPoint: CGPoint(x: 406, y: 240), toPort: .top, previewShape: .decision
        )
        let decID = session.confirmPendingConnect(shape: .decision)
        XCTAssertNotNil(decID)
        XCTAssertNil(session.pendingConnect)
        XCTAssertEqual(session.document.nodes.count, 2)
        XCTAssertEqual(session.document.edges.count, 1)
        XCTAssertTrue(session.isDirty)
        XCTAssertEqual(session.undoStack.count, 1, "新建节点与连线必须合并为单步事务")

        // 一次撤销应同时回滚新节点与连线并恢复干净状态
        session.undo()
        XCTAssertEqual(session.document.nodes.count, 1)
        XCTAssertEqual(session.document.edges.count, 0)
        XCTAssertFalse(session.isDirty)

        // 重做还原
        session.redo()
        XCTAssertEqual(session.document.nodes.count, 2)
        XCTAssertEqual(session.document.edges.count, 1)
        XCTAssertTrue(session.isDirty)
    }

    func testDecisionNodeAutoLabelsYesThenNoThenBlank() {
        let session = DiagramSession(document: FlowDiagramDocument(nodes: [
            FlowNode(id: "d1", shape: .decision, x: 200, y: 100, w: 152, h: 76, text: "判断", color: .amber, clipID: nil)
        ]))

        // 第一条出边：绿色「是」
        session.pendingConnect = PendingConnect(fromNodeID: "d1", fromPort: .bottom, worldPoint: CGPoint(x: 276, y: 260), toPort: .top)
        _ = session.confirmPendingConnect(shape: .process)
        XCTAssertEqual(session.document.edges.last?.label, "是")
        XCTAssertEqual(session.document.edges.last?.color, .green)

        // 第二条出边：红色「否」
        session.pendingConnect = PendingConnect(fromNodeID: "d1", fromPort: .right, worldPoint: CGPoint(x: 460, y: 138), toPort: .left)
        _ = session.confirmPendingConnect(shape: .process)
        XCTAssertEqual(session.document.edges.last?.label, "否")
        XCTAssertEqual(session.document.edges.last?.color, .red)

        // 第三条出边：不再强行填「是/否」
        session.pendingConnect = PendingConnect(fromNodeID: "d1", fromPort: .left, worldPoint: CGPoint(x: 60, y: 138), toPort: .right)
        _ = session.confirmPendingConnect(shape: .process)
        XCTAssertEqual(session.document.edges.last?.label, "")
        XCTAssertEqual(session.document.edges.last?.color, .default)
    }

    func testUndoStackTruncationPreservesDirtyFlag() {
        let session = DiagramSession(document: FlowDiagramDocument.makeTemplate(.blank))
        session.maxUndoDepth = 3

        for i in 1...5 {
            session.addNode(shape: .process, centeredAt: CGPoint(x: Double(i * 100), y: 300))
        }
        XCTAssertFalse(session.savedReachable, "保存点被截断挤出后 savedReachable 必须为 false")
        for _ in 0..<3 { session.undo() }
        XCTAssertEqual(session.undoStack.count, 0)
        XCTAssertTrue(session.isDirty, "保存点不可达时，撤销至栈空仍必须保持已修改")
    }

    func testUndoBranchingInvalidatesPreviousSavePoint() {
        let session = DiagramSession(document: FlowDiagramDocument.makeTemplate(.blank))
        let n2 = session.addNode(shape: .process, centeredAt: CGPoint(x: 300, y: 300))
        session.markSaved()
        XCTAssertFalse(session.isDirty)

        session.undo()
        XCTAssertTrue(session.isDirty)

        // 在保存点之前产生新编辑分叉
        session.setNodeText("n1", text: "分叉修改")
        XCTAssertFalse(session.savedReachable)
        XCTAssertTrue(session.isDirty)
        XCTAssertNotEqual(n2, "")
    }

    // MARK: - 4. 浮条形状切换、多选复制粘贴、删除与血缘挂载

    func testSwitchNodeShapePreservesCenterTextLineageAndEdges() {
        let session = DiagramSession(document: FlowDiagramDocument.makeTemplate(.retry))
        let clip = makeClip(id: "CLIP-42")
        session.attachClip(clip, toNode: "n3")

        let beforeNode = session.document.nodes.first { $0.id == "n3" }!
        let beforeCenter = beforeNode.center
        let beforeEdgeCount = session.document.edges.count

        session.switchShape(of: "n3", to: .decision)

        let afterNode = session.document.nodes.first { $0.id == "n3" }!
        XCTAssertEqual(afterNode.shape, .decision)
        XCTAssertEqual(afterNode.text, beforeNode.text)
        XCTAssertEqual(afterNode.clipID, "CLIP-42")
        XCTAssertEqual(session.document.edges.count, beforeEdgeCount)
        XCTAssertEqual(afterNode.center.x, beforeCenter.x, accuracy: Double(session.document.canvas.gridSize))
        XCTAssertEqual(afterNode.center.y, beforeCenter.y, accuracy: Double(session.document.canvas.gridSize))
    }

    func testCopyAndPastePreservesInternalEdgesOnly() {
        let session = DiagramSession(document: FlowDiagramDocument.makeTemplate(.retry))
        // 选中 n1 与 n2（内部有 e1: n1->n2；外部有 e2: n2->n3 不应被复制）
        session.selectedNodeIDs = ["n1", "n2"]
        let origNodes = session.document.nodes.count
        let origEdges = session.document.edges.count

        session.copySelected()
        session.pasteClipboard()

        XCTAssertEqual(session.document.nodes.count, origNodes + 2)
        XCTAssertEqual(session.document.edges.count, origEdges + 1, "仅应复制选中集合内部的连线")
        XCTAssertEqual(session.selectedNodeIDs.count, 2)
        XCTAssertFalse(session.selectedNodeIDs.contains("n1"))
        XCTAssertFalse(session.selectedNodeIDs.contains("n2"))
    }

    func testDeleteNodeRemovesIncidentEdgesAndAlignAndNudgeWork() {
        let session = DiagramSession(document: FlowDiagramDocument.makeTemplate(.retry))
        // 删除 n4（有 e3 入边、e4 与 e5 两条出边）
        session.selectedNodeIDs = ["n4"]
        session.deleteSelected()
        XCTAssertFalse(session.document.nodes.contains { $0.id == "n4" })
        XCTAssertFalse(session.document.edges.contains { $0.from == "n4" || $0.to == "n4" })

        // 多选左对齐 + 方向键微调
        session.selectedNodeIDs = ["n1", "n6"]
        session.alignSelected(.left)
        let x1 = session.document.nodes.first { $0.id == "n1" }!.x
        let x6 = session.document.nodes.first { $0.id == "n6" }!.x
        XCTAssertEqual(x1, x6, accuracy: 0.01)

        session.nudgeSelected(dx: 10, dy: -5)
        XCTAssertEqual(session.document.nodes.first { $0.id == "n1" }!.x, x1 + 10, accuracy: 0.01)
    }

    func testLineageAttachAndRemoveUpdatesCount() {
        let session = DiagramSession(document: FlowDiagramDocument.makeTemplate(.blank))
        let clip = makeClip(id: "C-99", title: "分布式锁超时规范")
        XCTAssertEqual(session.lineageCount, 0)

        session.attachClip(clip, toNode: "n1")
        XCTAssertEqual(session.lineageCount, 1)
        XCTAssertEqual(session.document.nodes.first?.clipID, "C-99")

        session.removeClip(fromNode: "n1")
        XCTAssertEqual(session.lineageCount, 0)
        XCTAssertNil(session.document.nodes.first?.clipID)
    }

    // MARK: - 5. 矢量 SVG / 高清 PNG / PDF 导出校验

    func testExportSVGContainsAllNodesEdgesAndEscapesXML() {
        var doc = FlowDiagramDocument.makeTemplate(.retry)
        doc.nodes[0].text = "A < B & C > D"

        let svgWithBG = DiagramRenderer.exportSVG(document: doc, includeBackground: true)
        XCTAssertTrue(svgWithBG.contains("<svg "))
        XCTAssertTrue(svgWithBG.contains("fill=\"#1E1E1E\""))
        XCTAssertTrue(svgWithBG.contains("A &lt; B &amp; C &gt; D"), "XML 特殊字符必须正确转义")
        XCTAssertTrue(svgWithBG.contains("marker-end=\"url(#arrow-green)\""))

        let svgTransparent = DiagramRenderer.exportSVG(document: doc, includeBackground: false)
        XCTAssertFalse(svgTransparent.contains("<rect width="), "关闭深色背景时不应输出背景矩形")
    }

    func testExportPNGAndPDFProduceValidBinaryHeaders() {
        let doc = FlowDiagramDocument.makeTemplate(.auth)

        guard let png1x = DiagramRenderer.exportPNG(document: doc, scale: 1.0, includeBackground: true),
              let png2x = DiagramRenderer.exportPNG(document: doc, scale: 2.0, includeBackground: true) else {
            XCTFail("PNG 导出不应返回 nil")
            return
        }
        // PNG 魔数头: 89 50 4E 47
        XCTAssertEqual(Array(png2x.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
        XCTAssertGreaterThan(png2x.count, png1x.count, "2x PNG 体积应大于 1x PNG")

        guard let pdf = DiagramRenderer.exportPDF(document: doc, includeBackground: true) else {
            XCTFail("PDF 导出不应返回 nil")
            return
        }
        XCTAssertEqual(String(data: pdf.prefix(5), encoding: .ascii), "%PDF-")
    }

    // MARK: - 6. 画图自定义快捷键与冲突检测

    func testDefaultDiagramKeyBindingsHaveZeroConflictsAndAvoidCmdDigits() {
        let defaults = DiagramKeyBindings.default
        XCTAssertTrue(defaults.conflictingActions().isEmpty, "默认画板快捷键不能存在内部冲突")

        // 居中适配默认 ⇧1，确认不占用 ⌘1（留给标签切换）
        let fit = defaults.hotKey(for: .fitToView)
        XCTAssertEqual(fit.keyCode, 18)
        XCTAssertFalse(fit.modifierFlags.contains(.command))
        XCTAssertTrue(fit.modifierFlags.contains(.shift))
    }

    func testCustomKeyBindingsPersistenceConflictAndReset() {
        var bindings = DiagramKeyBindings.default
        let custom = HotKey(keyCode: 15, modifiers: NSEvent.ModifierFlags.command.rawValue, keyLabel: "R")
        bindings.set(custom, for: .autoLayout)
        XCTAssertTrue(bindings.isCustomized(.autoLayout))

        let encoded = bindings.encodeString()
        let restored = DiagramKeyBindings.decode(from: encoded)
        XCTAssertEqual(restored.hotKey(for: .autoLayout), custom)

        // 人为制造冲突：把 resetZoom 也绑到 ⌘R
        var conflicted = restored
        conflicted.set(custom, for: .resetZoom)
        let conflicts = conflicted.conflictingActions()
        XCTAssertTrue(conflicts.contains(.autoLayout))
        XCTAssertTrue(conflicts.contains(.resetZoom))

        conflicted.reset(.resetZoom)
        XCTAssertTrue(conflicted.conflictingActions().isEmpty)

        conflicted.resetAll()
        XCTAssertEqual(conflicted, .default)
    }

    func testHotKeySpecialKeyLabelsAndDragPayloadCodec() {
        XCTAssertEqual(HotKey.label(forKeyCode: 36, characters: "\r"), "⏎")
        XCTAssertEqual(HotKey.label(forKeyCode: 51, characters: "\u{7f}"), "⌫")
        XCTAssertEqual(HotKey.label(forKeyCode: 49, characters: " "), "Space")
        XCTAssertEqual(HotKey.label(forKeyCode: 24, characters: "="), "+")
        XCTAssertEqual(HotKey.label(forKeyCode: 27, characters: "-"), "-")

        let encodedShape = DiagramDragPayload.encode(shape: .decision)
        XCTAssertEqual(DiagramDragPayload.decode(encodedShape).shape, .decision)
        let encodedClip = DiagramDragPayload.encode(clipID: "CLIP-77")
        XCTAssertEqual(DiagramDragPayload.decode(encodedClip).clipID, "CLIP-77")
    }

    // MARK: - 7. 与 EditorSession 保存 / 外部重载 / 草稿恢复集成

    func testEditorSessionLoadsSavesAndReloadsFlowchartFile() throws {
        let url = dir.appendingPathComponent("retry.tfflow")
        try FlowDiagramDocument.makeTemplate(.blank).encodePrettyJSON().write(to: url)

        let session = EditorSession(url: url, store: nil)
        XCTAssertTrue(session.isDiagram)
        guard let diag = session.diagram else { XCTFail("tfflow 文件应初始化 diagram 会话"); return }
        XCTAssertEqual(diag.document.nodes.count, 1)
        XCTAssertFalse(session.isDirty)

        // 修改画板节点 -> EditorSession 同步变脏 -> 原子保存落盘
        diag.addNode(shape: .decision, centeredAt: CGPoint(x: 400, y: 260))
        XCTAssertTrue(session.isDirty)
        XCTAssertTrue(session.needsSavePrompt)

        session.save()
        XCTAssertFalse(session.isDirty)
        XCTAssertFalse(diag.isDirty)

        // 重新从磁盘读取验证 JSON 落盘完整
        let reloaded = EditorSession(url: url, store: nil)
        XCTAssertEqual(reloaded.diagram?.document.nodes.count, 2)
        XCTAssertEqual(reloaded.diagram?.document.nodes.last?.shape, .decision)

        // 外部修改磁盘 JSON -> reloadFromDisk 同步刷新画板模型
        try FlowDiagramDocument.makeTemplate(.auth).encodePrettyJSON().write(to: url)
        reloaded.reloadFromDisk(silent: false)
        XCTAssertEqual(reloaded.diagram?.document.nodes.count, 7)
        XCTAssertEqual(reloaded.diagram?.document.edges.count, 7)
        XCTAssertFalse(reloaded.isDirty)
    }

    func testRecoveredDiagramDraftKeepsDirtyState() throws {
        let originalURL = dir.appendingPathComponent("flow.tfflow")
        let draftURL = dir.appendingPathComponent("DOC-1.draft")
        try FlowDiagramDocument.makeTemplate(.blank).encodePrettyJSON().write(to: originalURL)
        try FlowDiagramDocument.makeTemplate(.retry).encodePrettyJSON().write(to: draftURL)

        let session = EditorSession(url: draftURL, store: nil, forceDiagram: true)
        session.adoptRecoveredDraft(
            originalURL: originalURL,
            recorded: DiskSnapshot.current(of: originalURL),
            untitled: false
        )
        XCTAssertTrue(session.isDiagram)
        XCTAssertTrue(session.isDirty)
        XCTAssertEqual(session.diagram?.isDirty, true)
        XCTAssertEqual(session.diagram?.document.nodes.count, 8)
    }
}

import Foundation
import SwiftUI
import AppKit

enum FlowShape: String, CaseIterable, Identifiable, Codable, Equatable {
    case terminator, process, decision, io, subroutine, connector
    var id: String { rawValue }
    var label: String {
        switch self {
        case .terminator: return "起止框"
        case .process: return "处理框"
        case .decision: return "判断框"
        case .io: return "输入/输出"
        case .subroutine: return "子程序"
        case .connector: return "连接点"
        }
    }
    var subtitle: String {
        switch self {
        case .terminator: return "开始 / 结束"
        case .process: return "执行步骤"
        case .decision: return "条件分支"
        case .io: return "数据读写"
        case .subroutine: return "预定义流程"
        case .connector: return "跨区汇合"
        }
    }
    var defaultSize: CGSize {
        switch self {
        case .terminator: return CGSize(width: 132, height: 42)
        case .process: return CGSize(width: 156, height: 48)
        case .decision: return CGSize(width: 152, height: 76)
        case .io: return CGSize(width: 156, height: 48)
        case .subroutine: return CGSize(width: 156, height: 48)
        case .connector: return CGSize(width: 44, height: 44)
        }
    }
    var defaultText: String {
        switch self {
        case .terminator: return "开始"
        case .process: return "执行处理步骤"
        case .decision: return "条件是否成立？"
        case .io: return "读取输入数据"
        case .subroutine: return "调用子流程()"
        case .connector: return "A"
        }
    }
    var defaultColor: FlowNodeColor {
        switch self {
        case .terminator: return .blue
        case .process, .connector: return .slate
        case .decision: return .amber
        case .io: return .purple
        case .subroutine: return .green
        }
    }
}

enum FlowPort: String, CaseIterable, Codable, Equatable, Hashable {
    case top, right, bottom, left
    var label: String {
        switch self {
        case .top: return "上"
        case .right: return "右"
        case .bottom: return "下"
        case .left: return "左"
        }
    }
    var opposite: FlowPort {
        switch self {
        case .top: return .bottom
        case .right: return .left
        case .bottom: return .top
        case .left: return .right
        }
    }
}

enum FlowNodeColor: String, CaseIterable, Identifiable, Codable, Equatable {
    case slate, blue, purple, green, amber, rose
    var id: String { rawValue }
    var label: String {
        switch self {
        case .slate: return "深灰（默认）"
        case .blue: return "科技蓝"
        case .purple: return "紫罗兰"
        case .green: return "翡翠绿"
        case .amber: return "琥珀黄"
        case .rose: return "珊瑚红"
        }
    }
    var fillHex: UInt32 {
        switch self {
        case .slate: return 0x252528
        case .blue: return 0x1C2A3D
        case .purple: return 0x2B2038
        case .green: return 0x1B2E26
        case .amber: return 0x332919
        case .rose: return 0x361F24
        }
    }
    var strokeHex: UInt32 {
        switch self {
        case .slate: return 0x4B5563
        case .blue: return 0x3B82F6
        case .purple: return 0xA855F7
        case .green: return 0x22C55E
        case .amber: return 0xE5C07B
        case .rose: return 0xE06C75
        }
    }
    var textHex: UInt32 {
        switch self {
        case .slate: return 0xE5E7EB
        case .blue: return 0xDBEAFE
        case .purple: return 0xF3E8FF
        case .green: return 0xDCFCE7
        case .amber: return 0xFEF3C7
        case .rose: return 0xFFE4E6
        }
    }
    var lightFillHex: UInt32 {
        switch self {
        case .slate: return 0xF8FAFC
        case .blue: return 0xEFF6FF
        case .purple: return 0xFAF5FF
        case .green: return 0xF0FDF4
        case .amber: return 0xFFFBEB
        case .rose: return 0xFFF1F2
        }
    }
    var lightStrokeHex: UInt32 {
        switch self {
        case .slate: return 0x94A3B8
        case .blue: return 0x2563EB
        case .purple: return 0x9333EA
        case .green: return 0x16A34A
        case .amber: return 0xD97706
        case .rose: return 0xE11D48
        }
    }
    var lightTextHex: UInt32 {
        switch self {
        case .slate: return 0x0F172A
        case .blue: return 0x1E3A8A
        case .purple: return 0x581C87
        case .green: return 0x14532D
        case .amber: return 0x78350F
        case .rose: return 0x881337
        }
    }
    var fillNS: NSColor { TFNS.dynamic(dark: fillHex, light: lightFillHex) }
    var strokeNS: NSColor { TFNS.dynamic(dark: strokeHex, light: lightStrokeHex) }
    var textNS: NSColor { TFNS.dynamic(dark: textHex, light: lightTextHex) }
    var fillSwiftUI: Color { Color(nsColor: fillNS) }
    var strokeSwiftUI: Color { Color(nsColor: strokeNS) }
    var swatchColor: Color { Color(hex: strokeHex) }
    var fillCSS: String { String(format: "#%06X", fillHex) }
    var strokeCSS: String { String(format: "#%06X", strokeHex) }
    var textCSS: String { String(format: "#%06X", textHex) }
}

enum FlowEdgeStyle: String, CaseIterable, Identifiable, Codable, Equatable {
    case solid, dashed
    var id: String { rawValue }
    var label: String { self == .solid ? "实线" : "虚线（回环）" }
}

enum FlowEdgeRouting: String, CaseIterable, Identifiable, Codable, Equatable {
    case ortho, straight
    var id: String { rawValue }
    var label: String { self == .ortho ? "正交折线" : "直线" }
}

enum FlowEdgeColor: String, CaseIterable, Identifiable, Codable, Equatable {
    case `default` = "default", green = "green", red = "red"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .default: return "默认灰"
        case .green: return "通过绿"
        case .red: return "异常红"
        }
    }
    var hex: UInt32 {
        switch self {
        case .default: return 0x7D8799
        case .green: return 0x4ADE80
        case .red: return 0xF87171
        }
    }
    var lightHex: UInt32 {
        switch self {
        case .default: return 0x64748B
        case .green: return 0x16A34A
        case .red: return 0xDC2626
        }
    }
    var nsColor: NSColor { TFNS.dynamic(dark: hex, light: lightHex) }
    var cssHex: String { String(format: "#%06X", hex) }
}

struct FlowNode: Identifiable, Codable, Equatable {
    var id: String
    var shape: FlowShape
    var x: Double
    var y: Double
    var w: Double
    var h: Double
    var text: String
    var color: FlowNodeColor
    var clipID: String?

    var rect: CGRect {
        get { CGRect(x: x, y: y, width: w, height: h) }
        set {
            x = Double(newValue.origin.x); y = Double(newValue.origin.y)
            w = Double(newValue.size.width); h = Double(newValue.size.height)
        }
    }
    var center: CGPoint { CGPoint(x: x + w / 2, y: y + h / 2) }
}

struct FlowEdge: Identifiable, Codable, Equatable {
    var id: String
    var from: String
    var fromPort: FlowPort
    var to: String
    var toPort: FlowPort
    var label: String
    var style: FlowEdgeStyle
    var routing: FlowEdgeRouting
    var color: FlowEdgeColor

    init(id: String, from: String, fromPort: FlowPort, to: String, toPort: FlowPort,
         label: String = "", style: FlowEdgeStyle = .solid,
         routing: FlowEdgeRouting = .ortho, color: FlowEdgeColor = .default) {
        self.id = id; self.from = from; self.fromPort = fromPort
        self.to = to; self.toPort = toPort; self.label = label
        self.style = style; self.routing = routing; self.color = color
    }
}

struct FlowCanvasMeta: Codable, Equatable {
    var showGrid: Bool = true
    var snapToGrid: Bool = true
    var showGuides: Bool = true
    var gridSize: Int = 20
}

struct FlowDiagramDocument: Codable, Equatable {
    var format: String = "traceflow.diagram"
    var version: Int = 1
    var kind: String = "flowchart"
    var nodes: [FlowNode]
    var edges: [FlowEdge]
    var canvas: FlowCanvasMeta

    init(nodes: [FlowNode] = [], edges: [FlowEdge] = [], canvas: FlowCanvasMeta = FlowCanvasMeta()) {
        self.nodes = nodes; self.edges = edges; self.canvas = canvas
    }

    enum CodingKeys: String, CodingKey { case format, version, kind, nodes, edges, canvas }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = (try? c.decode(String.self, forKey: .format)) ?? "traceflow.diagram"
        version = (try? c.decode(Int.self, forKey: .version)) ?? 1
        kind = (try? c.decode(String.self, forKey: .kind)) ?? "flowchart"
        nodes = (try? c.decode([FlowNode].self, forKey: .nodes)) ?? []
        edges = (try? c.decode([FlowEdge].self, forKey: .edges)) ?? []
        canvas = (try? c.decode(FlowCanvasMeta.self, forKey: .canvas)) ?? FlowCanvasMeta()
    }

    func encodePrettyJSON() throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        var data = try enc.encode(self)
        data.append(0x0A)
        return data
    }

    static func decode(from data: Data) throws -> FlowDiagramDocument {
        try JSONDecoder().decode(FlowDiagramDocument.self, from: data)
    }

    enum Template: String, CaseIterable, Identifiable {
        case retry, auth, blank
        var id: String { rawValue }
        var label: String {
            switch self {
            case .retry: return "分片上传重试策略"
            case .auth: return "API 鉴权与刷新流程"
            case .blank: return "空白流程图"
            }
        }
    }

    static func makeTemplate(_ template: Template, canvas: FlowCanvasMeta = FlowCanvasMeta()) -> FlowDiagramDocument {
        switch template {
        case .blank:
            return FlowDiagramDocument(
                nodes: [FlowNode(id: "n1", shape: .terminator, x: 340, y: 120, w: 132, h: 42, text: "开始", color: .blue, clipID: nil)],
                edges: [], canvas: canvas
            )
        case .auth:
            return FlowDiagramDocument(
                nodes: [
                    FlowNode(id: "a1", shape: .terminator, x: 340, y: 40, w: 132, h: 42, text: "收到 HTTP 请求", color: .blue, clipID: nil),
                    FlowNode(id: "a2", shape: .io, x: 328, y: 120, w: 156, h: 48, text: "解析 Authorization 头", color: .purple, clipID: nil),
                    FlowNode(id: "a3", shape: .decision, x: 330, y: 210, w: 152, h: 76, text: "AccessToken 有效？", color: .amber, clipID: nil),
                    FlowNode(id: "a4", shape: .subroutine, x: 328, y: 340, w: 156, h: 48, text: "放行至业务控制器", color: .green, clipID: nil),
                    FlowNode(id: "a5", shape: .decision, x: 560, y: 210, w: 152, h: 76, text: "RefreshToken 可用？", color: .amber, clipID: nil),
                    FlowNode(id: "a6", shape: .process, x: 558, y: 340, w: 156, h: 48, text: "签发新 Token 对", color: .blue, clipID: nil),
                    FlowNode(id: "a7", shape: .terminator, x: 780, y: 227, w: 132, h: 42, text: "返回 401 未授权", color: .rose, clipID: nil)
                ],
                edges: [
                    FlowEdge(id: "ae1", from: "a1", fromPort: .bottom, to: "a2", toPort: .top),
                    FlowEdge(id: "ae2", from: "a2", fromPort: .bottom, to: "a3", toPort: .top),
                    FlowEdge(id: "ae3", from: "a3", fromPort: .bottom, to: "a4", toPort: .top, label: "是", color: .green),
                    FlowEdge(id: "ae4", from: "a3", fromPort: .right, to: "a5", toPort: .left, label: "否（已过期）", color: .red),
                    FlowEdge(id: "ae5", from: "a5", fromPort: .bottom, to: "a6", toPort: .top, label: "是", color: .green),
                    FlowEdge(id: "ae6", from: "a6", fromPort: .left, to: "a4", toPort: .right, label: "重试", style: .dashed),
                    FlowEdge(id: "ae7", from: "a5", fromPort: .right, to: "a7", toPort: .left, label: "否", color: .red)
                ],
                canvas: canvas
            )
        case .retry:
            return FlowDiagramDocument(
                nodes: [
                    FlowNode(id: "n1", shape: .terminator, x: 340, y: 40, w: 132, h: 42, text: "开始上传分片", color: .blue, clipID: nil),
                    FlowNode(id: "n2", shape: .io, x: 328, y: 120, w: 156, h: 48, text: "读取 Data & 策略", color: .purple, clipID: nil),
                    FlowNode(id: "n3", shape: .subroutine, x: 328, y: 208, w: 156, h: 48, text: "transport.write(data)", color: .slate, clipID: nil),
                    FlowNode(id: "n4", shape: .decision, x: 330, y: 296, w: 152, h: 76, text: "写入是否成功？", color: .amber, clipID: nil),
                    FlowNode(id: "n5", shape: .terminator, x: 340, y: 432, w: 132, h: 42, text: "完成并返回", color: .green, clipID: nil),
                    FlowNode(id: "n6", shape: .decision, x: 560, y: 296, w: 156, h: 76, text: "retryCount < 3 ?", color: .amber, clipID: nil),
                    FlowNode(id: "n7", shape: .process, x: 560, y: 176, w: 156, h: 48, text: "retryCount += 1\n指数退避等待", color: .blue, clipID: nil),
                    FlowNode(id: "n8", shape: .terminator, x: 572, y: 432, w: 132, h: 42, text: "抛出异常并告警", color: .rose, clipID: nil)
                ],
                edges: [
                    FlowEdge(id: "e1", from: "n1", fromPort: .bottom, to: "n2", toPort: .top),
                    FlowEdge(id: "e2", from: "n2", fromPort: .bottom, to: "n3", toPort: .top),
                    FlowEdge(id: "e3", from: "n3", fromPort: .bottom, to: "n4", toPort: .top),
                    FlowEdge(id: "e4", from: "n4", fromPort: .bottom, to: "n5", toPort: .top, label: "是", color: .green),
                    FlowEdge(id: "e5", from: "n4", fromPort: .right, to: "n6", toPort: .left, label: "否（网络异常）", color: .red),
                    FlowEdge(id: "e6", from: "n6", fromPort: .top, to: "n7", toPort: .bottom, label: "是", color: .green),
                    FlowEdge(id: "e7", from: "n7", fromPort: .left, to: "n3", toPort: .right, label: "重试发送", style: .dashed),
                    FlowEdge(id: "e8", from: "n6", fromPort: .bottom, to: "n8", toPort: .top, label: "否（超限）", color: .red)
                ],
                canvas: canvas
            )
        }
    }
}

enum DiagramShortcutAction: String, CaseIterable, Identifiable, Codable, Hashable {
    case selectTool, panTool, zoomIn, zoomOut, resetZoom, fitToView, toggleSnap
    case editLabel, copySelection, pasteSelection, duplicateSelection, deleteSelection, selectAll, autoLayout, undo, redo

    var id: String { rawValue }
    enum Group: String, CaseIterable {
        case viewport = "工具与视口"
        case editing = "节点与编辑"
    }
    var group: Group {
        switch self {
        case .selectTool, .panTool, .zoomIn, .zoomOut, .resetZoom, .fitToView, .toggleSnap: return .viewport
        default: return .editing
        }
    }
    var label: String {
        switch self {
        case .selectTool: return "选择工具"
        case .panTool: return "抓手平移工具"
        case .zoomIn: return "放大画布"
        case .zoomOut: return "缩小画布"
        case .resetZoom: return "重置缩放 (100%)"
        case .fitToView: return "居中适配全图"
        case .toggleSnap: return "切换网格吸附"
        case .editLabel: return "编辑节点 / 连线文字"
        case .copySelection: return "复制选中节点"
        case .pasteSelection: return "粘贴节点"
        case .duplicateSelection: return "原地偏移复制"
        case .deleteSelection: return "删除选中项"
        case .selectAll: return "全选节点"
        case .autoLayout: return "自动整理布局"
        case .undo: return "撤销"
        case .redo: return "重做"
        }
    }
    var helper: String? {
        switch self {
        case .panTool: return "长按 Space 拖动始终可用作临时抓手"
        case .fitToView: return "默认 ⇧1，避开 ⌘1~9 切换标签页"
        case .deleteSelection: return "同时支持 ⌫ 与 ⌦ 键"
        default: return nil
        }
    }
    var defaultHotKey: HotKey {
        let cmd = NSEvent.ModifierFlags.command.rawValue
        let shift = NSEvent.ModifierFlags.shift.rawValue
        let opt = NSEvent.ModifierFlags.option.rawValue
        switch self {
        case .selectTool:         return HotKey(keyCode: 9, modifiers: 0, keyLabel: "V")
        case .panTool:            return HotKey(keyCode: 4, modifiers: 0, keyLabel: "H")
        case .zoomIn:             return HotKey(keyCode: 24, modifiers: cmd, keyLabel: "+")
        case .zoomOut:            return HotKey(keyCode: 27, modifiers: cmd, keyLabel: "-")
        case .resetZoom:          return HotKey(keyCode: 29, modifiers: cmd, keyLabel: "0")
        case .fitToView:          return HotKey(keyCode: 18, modifiers: shift, keyLabel: "1")
        case .toggleSnap:         return HotKey(keyCode: 5, modifiers: 0, keyLabel: "G")
        case .editLabel:          return HotKey(keyCode: 36, modifiers: 0, keyLabel: "⏎")
        case .copySelection:      return HotKey(keyCode: 8, modifiers: cmd, keyLabel: "C")
        case .pasteSelection:     return HotKey(keyCode: 9, modifiers: cmd, keyLabel: "V")
        case .duplicateSelection: return HotKey(keyCode: 2, modifiers: cmd, keyLabel: "D")
        case .deleteSelection:    return HotKey(keyCode: 51, modifiers: 0, keyLabel: "⌫")
        case .selectAll:          return HotKey(keyCode: 0, modifiers: cmd, keyLabel: "A")
        case .autoLayout:         return HotKey(keyCode: 37, modifiers: cmd | opt, keyLabel: "L")
        case .undo:               return HotKey(keyCode: 6, modifiers: cmd, keyLabel: "Z")
        case .redo:               return HotKey(keyCode: 6, modifiers: cmd | shift, keyLabel: "Z")
        }
    }
    static func actions(in group: Group) -> [DiagramShortcutAction] { allCases.filter { $0.group == group } }
}

struct DiagramKeyBindings: Codable, Equatable {
    private var bindings: [String: HotKey]
    init(bindings: [String: HotKey] = [:]) { self.bindings = bindings }
    static let `default` = DiagramKeyBindings()

    func hotKey(for action: DiagramShortcutAction) -> HotKey { bindings[action.rawValue] ?? action.defaultHotKey }
    mutating func set(_ hotKey: HotKey, for action: DiagramShortcutAction) {
        if hotKey == action.defaultHotKey { bindings.removeValue(forKey: action.rawValue) }
        else { bindings[action.rawValue] = hotKey }
    }
    mutating func reset(_ action: DiagramShortcutAction) { bindings.removeValue(forKey: action.rawValue) }
    mutating func resetAll() { bindings.removeAll() }
    func isCustomized(_ action: DiagramShortcutAction) -> Bool { bindings[action.rawValue] != nil }

    func action(matching event: NSEvent) -> DiagramShortcutAction? {
        for act in DiagramShortcutAction.allCases {
            if hotKey(for: act).matches(event) { return act }
        }
        return nil
    }
    func conflictingActions() -> Set<DiagramShortcutAction> {
        var bucket: [String: [DiagramShortcutAction]] = [:]
        for act in DiagramShortcutAction.allCases {
            let hk = hotKey(for: act)
            bucket["\(hk.keyCode):\(hk.modifiers)", default: []].append(act)
        }
        var result = Set<DiagramShortcutAction>()
        for list in bucket.values where list.count > 1 { list.forEach { result.insert($0) } }
        return result
    }
    func encodeString() -> String? {
        (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) }
    }
    static func decode(from string: String?) -> DiagramKeyBindings {
        guard let string, let data = string.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(DiagramKeyBindings.self, from: data) else { return .default }
        return decoded
    }
}

enum DiagramDragPayload {
    static let shapePrefix = "tf-flow-shape:"
    static let clipPrefix = "tf-flow-clip:"
    static func encode(shape: FlowShape) -> String { shapePrefix + shape.rawValue }
    static func encode(clipID: String) -> String { clipPrefix + clipID }
    static func decode(_ raw: String) -> (shape: FlowShape?, clipID: String?) {
        if raw.hasPrefix(shapePrefix) { return (FlowShape(rawValue: String(raw.dropFirst(shapePrefix.count))), nil) }
        if raw.hasPrefix(clipPrefix) { return (nil, String(raw.dropFirst(clipPrefix.count))) }
        return (nil, nil)
    }
}

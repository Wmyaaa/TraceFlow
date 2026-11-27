import Foundation
import SwiftUI

/// 血缘关系拓扑图：源数据产生端 → 标签体系 → 最终引用文档
struct LineageGraphView: View {
    @EnvironmentObject var store: Store
    @State private var selected: Store.GraphNode?
    @State private var showLabels = true

    private let columnGap: CGFloat = 178
    private let rowGap: CGFloat = 54
    private let nodeWidth: CGFloat = 146
    private let nodeHeight: CGFloat = 36

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                SectionHeader(title: "血缘关系图谱 · \(store.edges.count) 条关系",
                              systemImage: "point.3.connected.triangleifill")
                Spacer()
                Button(action: { store.reloadOnMain() }) {
                    Image(systemName: "arrow.clockwise").font(.caption)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 8)

            Divider()

            if store.edges.isEmpty {
                Spacer()
                VStack(spacing: 8) {
                    Image(systemName: "point.3.connected.triangleifill")
                        .font(.largeTitle).foregroundColor(.secondary.opacity(0.5))
                    Text("尚无血缘关系").font(.subheadline).foregroundColor(.secondary)
                    Text("在编辑器输入 @ 引用剪贴板，或使用「引用剪贴板」插入内容后，关系会自动生成。")
                        .font(.caption).foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 260)
                }
                Spacer()
            } else {
                GeometryReader { _ in
                    ScrollView([.horizontal, .vertical], showsIndicators: true) {
                        ZStack(alignment: .topLeading) {
                            linksLayer
                            ForEach(nodes) { node in
                                GraphNodeView(node: node,
                                              selected: selected?.id == node.id,
                                              showLabel: showLabels)
                                    .frame(width: nodeWidth, height: nodeHeight)
                                    .position(position(for: node))
                                    .onTapGesture { selected = node }
                            }
                        }
                        .frame(width: canvasWidth, height: canvasHeight, alignment: .topLeading)
                    }
                }

                Divider()

                if let node = selected {
                    detail(node)
                        .padding(8)
                } else {
                    HStack(spacing: 12) {
                        legend("源数据 / 来源 App", .blue)
                        legend("标签体系", .purple)
                        legend("引用文档", .green)
                        Spacer()
                        Toggle("显示连线标签", isOn: $showLabels).font(.caption2)
                    }
                    .padding(8)
                }
            }
        }
        .background(Color(NSColor.controlBackgroundColor).opacity(0.25))
    }

    private var graph: (nodes: [Store.GraphNode], links: [Store.GraphLink]) { store.graph() }
    private var nodes: [Store.GraphNode] { graph.nodes }
    private var links: [Store.GraphLink] { graph.links }

    private var positions: [String: CGPoint] {
        var rows: [Int: Int] = [:]
        var result: [String: CGPoint] = [:]
        for node in nodes {
            let row = rows[node.column, default: 0]
            rows[node.column] = row + 1
            result[node.id] = CGPoint(x: 24 + CGFloat(node.column) * columnGap + nodeWidth / 2,
                                      y: 22 + CGFloat(row) * rowGap + nodeHeight / 2)
        }
        return result
    }

    private var maxRows: Int {
        Dictionary(grouping: nodes, by: { $0.column }).values.map(\.count).max() ?? 1
    }

    private var canvasWidth: CGFloat { 24 * 2 + columnGap * 2 + nodeWidth + 20 }
    private var canvasHeight: CGFloat { max(220, 44 + CGFloat(maxRows) * rowGap + 40) }

    private func position(for node: Store.GraphNode) -> CGPoint {
        positions[node.id] ?? .zero
    }

    private var linksLayer: some View {
        Path { path in
            for link in links {
                guard let from = positions[link.from], let to = positions[link.to] else { continue }
                let start = CGPoint(x: from.x + nodeWidth / 2, y: from.y)
                let end = CGPoint(x: to.x - nodeWidth / 2, y: to.y)
                path.move(to: start)
                let control = CGPoint(x: (start.x + end.x) / 2, y: start.y)
                let control2 = CGPoint(x: (start.x + end.x) / 2, y: end.y)
                path.addCurve(to: end, control1: control, control2: control2)
            }
        }
        .stroke(Color.secondary.opacity(0.35), lineWidth: 1.2)
        .frame(width: canvasWidth, height: canvasHeight, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    private func legend(_ title: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(title).font(.caption2).foregroundColor(.secondary)
        }
    }

    private func detail(_ node: Store.GraphNode) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(node.title).font(.caption.bold()).lineLimit(1)
                Spacer()
                Button { selected = nil } label: { Image(systemName: "xmark").font(.caption2) }
                    .buttonStyle(.plain)
            }
            Text("类型：\(node.kind) · 层级：\(node.column + 1)").font(.caption2).foregroundColor(.secondary)
            if let clipID = node.clipID,
               let clip = store.clips.first(where: { $0.id == clipID }) {
                Text("来源：\(clip.sourceName) · \(clip.createdAt.tfRelative())")
                    .font(.caption2).foregroundColor(.secondary)
                Text(clip.displayTitle.tfTruncate(60)).font(.caption2).lineLimit(2)
            }
            let related = store.edges.filter { $0.sourceID == (node.clipID ?? "") }
            if !related.isEmpty {
                Text("关联 \(related.count) 条血缘边").font(.caption2).foregroundColor(.accentColor)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
    }
}

private struct GraphNodeView: View {
    let node: Store.GraphNode
    let selected: Bool
    let showLabel: Bool

    private var color: Color {
        switch node.column {
        case 0: return .blue
        case 1: return .purple
        default: return .green
        }
    }

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: node.column == 2 ? "doc.text.fill"
                  : node.column == 1 ? "number" : "app.badge")
                .font(.caption2)
                .foregroundColor(color)
            Text(node.title)
                .font(.system(size: 10))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(color.opacity(selected ? 0.32 : 0.13))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .stroke(selected ? color : color.opacity(0.35), lineWidth: selected ? 2 : 1)
        )
        .help(showLabel ? node.title : "")
    }
}

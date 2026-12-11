import Foundation
import SwiftUI
import AppKit

// MARK: - 标签

struct TagChip: View {
    let title: String
    var active: Bool = false
    var removable: Bool = false
    var onTap: (() -> Void)?
    var onRemove: (() -> Void)?

    var body: some View {
        HStack(spacing: 4) {
            Text(title).font(.caption)
            if removable {
                Button(action: { onRemove?() }) {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            Capsule().fill(active ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.12))
        )
        .overlay(Capsule().stroke(active ? Color.accentColor.opacity(0.5) : Color.clear, lineWidth: 1))
        .foregroundColor(active ? .accentColor : .primary)
        .contentShape(Capsule())
        .onTapGesture { onTap?() }
    }
}

// MARK: - 缩略图（含离线遮罩）

struct ClipThumbnail: View {
    let item: ClipItem
    let offline: Bool
    var size: CGFloat = 40

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.secondary.opacity(0.1))
            if let name = item.thumbnailFile,
               let image = NSImage(contentsOf: AppPaths.thumbnailURL(name)) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .clipped()
            } else {
                Image(systemName: item.kind.symbol)
                    .foregroundColor(item.kind.tint)
                    .font(.system(size: size * 0.42))
            }
            if offline {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.gray.opacity(0.45))
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: size * 0.3))
                    .foregroundColor(.white)
                    .shadow(radius: 2)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .help(offline ? "原文件已丢失或外接驱动器离线，缩略图/标签/血缘保留" : item.displayTitle)
    }
}

// MARK: - 剪贴板列表行

struct ClipRow: View {
    let item: ClipItem
    let selected: Bool
    let offline: Bool
    let onSelect: () -> Void
    let onFavorite: () -> Void
    let onTag: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ClipThumbnail(item: item, offline: offline)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Image(systemName: item.kind.symbol)
                        .font(.caption2)
                        .foregroundColor(item.kind.tint)
                    Text(item.sourceName)
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                    Text(item.createdAt.tfRelative())
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                Text(item.displayTitle.tfTruncate(90))
                    .font(.system(size: 12))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !item.userTags.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(item.userTags.prefix(3), id: \.self) { tag in
                            Text("#\(tag)").font(.caption2).foregroundColor(.accentColor)
                        }
                    }
                }
            }

            VStack(spacing: 6) {
                Button(action: onFavorite) {
                    Image(systemName: item.isFavorite ? "star.fill" : "star")
                        .foregroundColor(item.isFavorite ? .yellow : .secondary)
                }
                .buttonStyle(.plain)
                Button(action: onTag) {
                    Image(systemName: "number").foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                Button(action: onDelete) {
                    Image(systemName: "trash").foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
            }
            .font(.caption)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(selected ? Color.accentColor.opacity(0.14) : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .contextMenu {
            Button("复制内容") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.plain, forType: .string)
                NotificationCenter.default.post(name: ClipboardMonitor.didWriteSelfPasteboardNotification, object: nil)
            }
            Button(item.isFavorite ? "取消收藏" : "收藏", action: onFavorite)
            Divider()
            Button("删除", role: .destructive, action: onDelete)
        }
    }
}

// MARK: - 溯源气泡

struct LineageBubble: View {
    let clip: ClipItem
    let edge: LineageEdge?
    let documentTitle: String?

    private var sourceText: String { "\(clip.sourceName)  ·  \(clip.sourceBundleID)" }
    private var timeText: String { DateFormatter.tfFull.string(from: clip.createdAt) }
    private var formatText: String { "\(clip.kind.label)  ·  \(clip.uti)" }
    private var tagsText: String { clip.allTags.map { "#\($0)" }.joined(separator: " ") }
    private var relationText: String { edge?.relationType == .reference ? "@ 引用" : "粘贴绑定" }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            Divider()
            metadata
            preview
        }
        .padding(14)
        .frame(width: 340)
    }

    private var header: some View {
        HStack {
            Image(systemName: "waveform.path.ecg").foregroundColor(.accentColor)
            Text("数据血缘").font(.headline)
            Spacer()
        }
    }

    private var metadata: some View {
        VStack(alignment: .leading, spacing: 10) {
            meta("来源应用", sourceText)
            meta("复制时间", timeText)
            meta("数据格式", formatText)
            if let url = clip.sourceURL { meta("原始出处", url.tfTruncate(60)) }
            if let path = clip.primaryPath { meta("文件路径", path.tfTruncate(60)) }
            if !clip.allTags.isEmpty { meta("标签", tagsText) }
            if edge != nil { meta("关系类型", relationText) }
            if let documentTitle { meta("当前文档", documentTitle) }
        }
    }

    private var preview: some View {
        Text(clip.displayTitle.tfTruncate(160))
            .font(.system(size: 11, design: .monospaced))
            .foregroundColor(.secondary)
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.1)))
    }

    private func meta(_ key: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(key).font(.caption2).foregroundColor(.secondary)
            Text(value).font(.caption).textSelection(.enabled)
        }
    }
}

extension DateFormatter {
    static let tfFull: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateStyle = .medium
        f.timeStyle = .medium
        return f
    }()
}

// MARK: - 小节标题

struct SectionHeader: View {
    let title: String
    var systemImage: String?
    var trailing: AnyView?

    var body: some View {
        HStack(spacing: 6) {
            if let systemImage { Image(systemName: systemImage).foregroundColor(.secondary) }
            Text(title).font(.caption.weight(.semibold)).foregroundColor(.secondary)
            Spacer()
            if let trailing { trailing }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 6)
    }
}

extension View {
    func panelBackground() -> some View {
        self.background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(NSColor.controlBackgroundColor).opacity(0.55))
        )
    }
}

// MARK: - 标签颜色组件

/// 菜单/列表里的彩色圆点，已分配时显示对勾
struct TagColorDot: View {
    let color: TagColor
    var checked: Bool = false

    var body: some View {
        ZStack {
            Circle().fill(color.color)
            if checked {
                Image(systemName: "checkmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundColor(.white)
            }
        }
        .frame(width: 14, height: 14)
    }
}

/// 单选的标签颜色圆点行（新建 / 改色用）
struct TagColorPicker: View {
    @Binding var selection: TagColor

    var body: some View {
        HStack(spacing: 8) {
            ForEach(TagColor.allCases) { color in
                Button {
                    selection = color
                } label: {
                    Circle()
                        .fill(color.color)
                        .frame(width: 14, height: 14)
                        .padding(2)
                        .overlay(
                            Circle().stroke(selection == color ? Color.accentColor : Color.clear, lineWidth: 2)
                        )
                }
                .buttonStyle(.plain)
                .help(color.label)
            }
        }
    }
}

/// 新建标签弹窗：名称 + 颜色
struct TagCreatorView: View {
    let onCommit: (String, TagColor) -> Void
    let onCancel: () -> Void

    @State private var name = ""
    @State private var color: TagColor = .blue

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("新建标签").font(.headline)
            TextField("标签名", text: $name)
                .textFieldStyle(.roundedBorder)
                .frame(width: 200)
                .onSubmit(commit)
            TagColorPicker(selection: $color)
            HStack {
                Spacer()
                Button("取消", action: onCancel)
                Button("创建", action: commit).keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
    }

    private func commit() {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        onCommit(n, color)
    }
}

/// 设置界面中的标签行：改色 + 重命名 + 删除
struct TagSettingsRow: View {
    @EnvironmentObject var store: Store
    let tag: TagInfo
    @State private var name = ""

    var body: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(TagColor.allCases) { color in
                    Button(color.label) { store.setTagColor(tag.name, color: color) }
                }
            } label: {
                Circle()
                    .fill(tag.color.color)
                    .frame(width: 16, height: 16)
                    .overlay(Circle().stroke(Color.white.opacity(0.6), lineWidth: 1))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            TextField("标签名", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit(commitRename)

            Spacer()
            Text("\(tag.count) 条").font(.caption).foregroundColor(.secondary)
            Button {
                store.deleteTag(tag.name)
            } label: {
                Image(systemName: "trash").foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
        }
        .onAppear { name = tag.name }
    }

    private func commitRename() {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !n.isEmpty && n != tag.name {
            store.renameTag(from: tag.name, to: n)
        } else {
            name = tag.name
        }
    }
}

/// 设置界面中的新建标签行：颜色 + 名称
struct TagCreateRow: View {
    let onCreate: (String, TagColor) -> Void

    @State private var name = ""
    @State private var color: TagColor = .blue

    var body: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(TagColor.allCases) { c in
                    Button(c.label) { color = c }
                }
            } label: {
                Circle()
                    .fill(color.color)
                    .frame(width: 16, height: 16)
                    .overlay(Circle().stroke(Color.white.opacity(0.6), lineWidth: 1))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            TextField("新标签名", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit(commit)

            Spacer()
            Button("添加") { commit() }
        }
    }

    private func commit() {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        onCreate(n, color)
        name = ""
    }
}

// MARK: - 设计令牌（对齐 traceflowInterface.html 的 Tailwind 配置）

extension Color {
    /// 0xRRGGBB 十六进制初始化（原定义在旧 SettingsView.swift，替换后移到公共位置）
    init(hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: 1)
    }
}

enum TF {
    static func dynamic(dark: UInt32, light: UInt32, darkAlpha: CGFloat = 1, lightAlpha: CGFloat = 1) -> Color {
        Color(nsColor: TFNS.dynamic(dark: dark, light: light, darkAlpha: darkAlpha, lightAlpha: lightAlpha))
    }

    static let editorBG = dynamic(dark: 0x1E1E1E, light: 0xFFFFFF)        // mac.window / editor / tabActive / gutter
    static let chromeBG = dynamic(dark: 0x181818, light: 0xF3F4F6)        // sidebar / 标题栏 / 状态栏
    static let tabInactive = dynamic(dark: 0x252526, light: 0xE5E7EB)     // 非激活标签 / 气泡背景
    static let popover = dynamic(dark: 0x252526, light: 0xFFFFFF)
    static let blue500 = dynamic(dark: 0x3B82F6, light: 0x2563EB)         // 激活标签顶部描边
    static let blue400 = dynamic(dark: 0x60A5FA, light: 0x2563EB)         // 胶囊文字 / 光标
    static let lineAccent = dynamic(dark: 0x61AFEF, light: 0x2563EB)      // 高亮行左侧竖条
    static let gutterText = dynamic(dark: 0x858D9C, light: 0x9CA3AF)
    static let keyword = dynamic(dark: 0xC678DD, light: 0x7C3AED)
    static let hairline = dynamic(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.06, lightAlpha: 0.09)
    static let border10 = dynamic(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.10, lightAlpha: 0.14)
    static let tabBorder = dynamic(dark: 0x000000, light: 0x000000, darkAlpha: 0.40, lightAlpha: 0.12)

    // 语义化动态文字与交互底色（确保亮色/暗色模式下均有高对比度）
    static let inkStrong = dynamic(dark: 0xFFFFFF, light: 0x0F172A)
    static let ink = dynamic(dark: 0xF3F4F6, light: 0x1F2937, darkAlpha: 0.90, lightAlpha: 1.0)
    static let inkMuted = dynamic(dark: 0xFFFFFF, light: 0x374151, darkAlpha: 0.70, lightAlpha: 0.92)
    static let inkSubtle = dynamic(dark: 0xFFFFFF, light: 0x6B7280, darkAlpha: 0.50, lightAlpha: 0.92)
    static let inkFaint = dynamic(dark: 0xFFFFFF, light: 0x9CA3AF, darkAlpha: 0.30, lightAlpha: 0.90)
    static let surfaceSubtle = dynamic(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.04, lightAlpha: 0.04)
    static let surfaceHover = dynamic(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.08, lightAlpha: 0.07)
    static let surfaceActive = dynamic(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.14, lightAlpha: 0.11)
    static let controlBG = dynamic(dark: 0x252526, light: 0xFFFFFF)
    static let popupBG = dynamic(dark: 0x2A2A2C, light: 0xFFFFFF)
    static let amber = dynamic(dark: 0xE5C07B, light: 0xB45309)
    static let danger = dynamic(dark: 0xF87171, light: 0xDC2626)
}

/// AppKit 侧使用的同一套动态颜色（自动响应 NSApp.appearance / 系统深浅色）
enum TFNS {
    static func hex(_ value: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
                green: CGFloat((value >> 8) & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255,
                alpha: alpha)
    }

    static func dynamic(dark: UInt32, light: UInt32, darkAlpha: CGFloat = 1, lightAlpha: CGFloat = 1) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return isDark ? hex(dark, alpha: darkAlpha) : hex(light, alpha: lightAlpha)
        }
    }

    static let editorBG = dynamic(dark: 0x1E1E1E, light: 0xFFFFFF)
    static let text = dynamic(dark: 0xABB2BF, light: 0x1F2937)
    static let gutterText = dynamic(dark: 0x858D9C, light: 0x9CA3AF)
    static let blue400 = dynamic(dark: 0x60A5FA, light: 0x2563EB)
    static let blue500 = dynamic(dark: 0x3B82F6, light: 0x2563EB)
    static let lineAccent = dynamic(dark: 0x61AFEF, light: 0x2563EB)
    static let selection = dynamic(dark: 0x61AFEF, light: 0x2563EB, darkAlpha: 0.28, lightAlpha: 0.18)
    static let cursorLineNumber = dynamic(dark: 0xFFFFFF, light: 0x111827, darkAlpha: 0.75, lightAlpha: 0.92)
    static let imeText = dynamic(dark: 0xFFFFFF, light: 0x111827)
    static let hairline = dynamic(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.06, lightAlpha: 0.08)
    static let indentGuide = dynamic(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.07, lightAlpha: 0.10)
}

/// 编辑器字体栈：Fira Code → JetBrains Mono → Menlo → Monaco → 系统等宽
enum TFFont {
    static func mono(_ size: CGFloat) -> NSFont {
        for name in ["FiraCode-Regular", "JetBrainsMono-Regular", "Menlo-Regular", "Monaco"] {
            if let font = NSFont(name: name, size: size) { return font }
        }
        return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }
}

// MARK: - 悬停高亮（hover:bg-white/5 之类）

struct TFHoverBackground: ViewModifier {
    var normal: Color = .clear
    var hover: Color
    var cornerRadius: CGFloat = 0
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: cornerRadius).fill(hovering ? hover : normal))
            .onHover { hovering = $0 }
            .animation(.easeInOut(duration: 0.15), value: hovering)
    }
}

extension View {
    func tfHover(normal: Color = .clear, hover: Color, radius: CGFloat = 0) -> some View {
        modifier(TFHoverBackground(normal: normal, hover: hover, cornerRadius: radius))
    }
}

extension Date {
    /// 「今天 14:32」风格的时间
    func tfDayTime() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "HH:mm"
        let time = f.string(from: self)
        if Calendar.current.isDateInToday(self) { return "今天 \(time)" }
        if Calendar.current.isDateInYesterday(self) { return "昨天 \(time)" }
        f.dateFormat = "M月d日 HH:mm"
        return f.string(from: self)
    }
}

// MARK: - 数据血缘归因气泡（设计稿 Tooltip：w-64 / #252526 / 圆角 8 / p-3）

struct LineageTooltip: View {
    /// 阴影外留白，宿主视图尺寸 = 气泡 + 2 * inset
    static let inset: CGFloat = 16
    let clip: ClipItem

    private var tags: [String] {
        let user = clip.userTags
        return Array((user.isEmpty ? clip.allTags : user).prefix(3))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Image(systemName: "link")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(TF.blue400)
                Text("数据血缘归因")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(TF.inkStrong)
            }
            .padding(.bottom, 4)

            row("源头:") {
                Text(clip.sourceName.isEmpty ? "未知" : clip.sourceName)
                    .foregroundColor(TF.ink)
            }
            row("时间:") {
                Text(clip.createdAt.tfDayTime()).foregroundColor(TF.ink)
            }
            row("标签:") {
                HStack(spacing: 4) {
                    ForEach(tags, id: \.self) { tag in
                        Text("#\(tag)")
                            .foregroundColor(TF.blue400)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(RoundedRectangle(cornerRadius: 4).fill(TF.blue500.opacity(0.10)))
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 256, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(TF.popover))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(TF.border10, lineWidth: 1))
        .shadow(color: Color.black.opacity(0.5), radius: 10, x: 0, y: 6)
        .padding(Self.inset)
    }

    private func row<V: View>(_ title: String, @ViewBuilder value: () -> V) -> some View {
        HStack {
            Text(title).foregroundColor(TF.inkSubtle)
            Spacer(minLength: 8)
            value()
        }
        .font(.system(size: 11))
    }
}


// MARK: - 主窗口配置（在窗口显示之前同步完成）

/// 隐藏标题栏、内容延伸到标题栏下。放在 viewDidMoveToWindow 里同步设置，
/// 避免「窗口先按带标题栏布局、稍后才改样式」造成的布局与命中区域错位。
struct WindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { ConfigView() }
    func updateNSView(_ nsView: NSView, context: Context) {
        if let window = nsView.window, !(window is NSPanel) {
            MainWindowManager.shared.configure(window)
        }
    }

    private final class ConfigView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window = window, !(window is NSPanel) else { return }
            MainWindowManager.shared.configure(window)
            // macOS 12 Monterey 上 SwiftUI 会在首次布局后重置部分标题栏属性，下一拍再兜底确保红黄绿按钮可见
            DispatchQueue.main.async { [weak window] in
                guard let window else { return }
                MainWindowManager.shared.configure(window)
            }
        }
    }
}


// MARK: - 方案 A：自绘原生风格红黄绿控制按钮 + 绿灯悬停/右键分屏与多屏移动菜单

struct CustomTrafficLightsView: View {
    @ObservedObject private var windowManager = MainWindowManager.shared
    @State private var hoveringGroup = false
    @State private var greenHoverTask: DispatchWorkItem?
    @State private var greenAnchorView: NSView?

    private var activeVisual: Bool {
        windowManager.isKeyWindow || hoveringGroup
    }

    var body: some View {
        HStack(spacing: 8) {
            trafficDot(
                color: Color(hex: 0xFF5F57),
                border: Color(hex: 0xE0443E),
                symbol: "xmark",
                helpText: "关闭窗口"
            ) {
                windowManager.closeMainWindow()
            }

            trafficDot(
                color: Color(hex: 0xFEBC2E),
                border: Color(hex: 0xDEA123),
                symbol: "minus",
                helpText: "最小化"
            ) {
                windowManager.miniaturizeMainWindow()
            }

            // 绿灯：单击切换系统全屏，悬停 0.38s 或右键弹出分屏与多屏移动菜单
            ZStack {
                Circle()
                    .fill(activeVisual ? Color(hex: 0x28C840) : TF.dynamic(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.22, lightAlpha: 0.18))
                    .frame(width: 12, height: 12)
                Circle()
                    .stroke(activeVisual ? Color(hex: 0x1AAB29) : TF.border10, lineWidth: 0.5)
                    .frame(width: 12, height: 12)
                if hoveringGroup {
                    Image(systemName: windowManager.isFullScreen
                          ? "arrow.down.right.and.arrow.up.left"
                          : "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 6.5, weight: .black))
                        .foregroundColor(Color.black.opacity(0.62))
                }
            }
            .frame(width: 14, height: 14)
            .contentShape(Circle())
            .background(
                GreenButtonBridge(
                    onAttach: { greenAnchorView = $0 },
                    onLeftClick: {
                        cancelGreenHover()
                        WindowSnapMenuController.shared.hideImmediately()
                        windowManager.toggleFullScreen()
                    },
                    onRightClick: { view in
                        cancelGreenHover()
                        WindowSnapMenuController.shared.show(relativeTo: view)
                    }
                )
            )
            .onHover { inside in
                if inside {
                    WindowSnapMenuController.shared.cancelScheduledHide()
                    scheduleGreenHoverMenu()
                } else {
                    cancelGreenHover()
                    WindowSnapMenuController.shared.scheduleHide(delay: 0.25)
                }
            }
            .help("单击切换全屏 · 悬停或右键展开分屏与多屏移动")
        }
        .padding(.leading, 14)
        .padding(.trailing, 14)
        .frame(height: 40)
        .contentShape(Rectangle())
        .onHover { hoveringGroup = $0 }
        .fixedSize()
        .layoutPriority(3)
    }

    private func trafficDot(color: Color, border: Color, symbol: String, helpText: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(activeVisual ? color : TF.dynamic(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.22, lightAlpha: 0.18))
                    .frame(width: 12, height: 12)
                Circle()
                    .stroke(activeVisual ? border : TF.border10, lineWidth: 0.5)
                    .frame(width: 12, height: 12)
                if hoveringGroup {
                    Image(systemName: symbol)
                        .font(.system(size: 6.8, weight: .black))
                        .foregroundColor(Color.black.opacity(0.62))
                }
            }
            .frame(width: 14, height: 14)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(helpText)
    }

    private func scheduleGreenHoverMenu() {
        cancelGreenHover()
        let task = DispatchWorkItem {
            if let anchor = greenAnchorView {
                WindowSnapMenuController.shared.show(relativeTo: anchor)
            }
        }
        greenHoverTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.36, execute: task)
    }

    private func cancelGreenHover() {
        greenHoverTask?.cancel()
        greenHoverTask = nil
    }
}

/// 捕获绿灯的左键单击与右键点击，并暴露底层 NSView 以便精确计算菜单屏幕坐标
private struct GreenButtonBridge: NSViewRepresentable {
    let onAttach: (NSView) -> Void
    let onLeftClick: () -> Void
    let onRightClick: (NSView) -> Void

    func makeNSView(context: Context) -> BridgeView {
        let v = BridgeView()
        v.onLeftClick = onLeftClick
        v.onRightClick = { onRightClick(v) }
        DispatchQueue.main.async { onAttach(v) }
        return v
    }

    func updateNSView(_ nsView: BridgeView, context: Context) {
        nsView.onLeftClick = onLeftClick
        nsView.onRightClick = { onRightClick(nsView) }
    }

    final class BridgeView: NSView {
        var onLeftClick: (() -> Void)?
        var onRightClick: (() -> Void)?

        override func mouseDown(with event: NSEvent) {
            onLeftClick?()
        }

        override func rightMouseDown(with event: NSEvent) {
            onRightClick?()
        }
    }
}

// MARK: - 绿灯悬停 / 右键独立悬浮分屏菜单控制器

final class WindowSnapMenuController {
    static let shared = WindowSnapMenuController()

    private var panel: NSPanel?
    private var hideTask: DispatchWorkItem?
    private var outsideClickMonitor: Any?

    func show(relativeTo anchorView: NSView) {
        cancelScheduledHide()
        guard let parentWin = anchorView.window else { return }

        let anchorRectInWin = anchorView.convert(anchorView.bounds, to: nil)
        let anchorRectOnScreen = parentWin.convertToScreen(anchorRectInWin)

        let otherScreens = NSScreen.screens.filter { $0 !== parentWin.screen }
        let width: CGFloat = 256

        let contentView = WindowSnapMenuView(
            menuWidth: width,
            otherScreens: otherScreens,
            onHoverChange: { [weak self] inside in
                if inside {
                    self?.cancelScheduledHide()
                } else {
                    self?.scheduleHide(delay: 0.20)
                }
            }
        )
        let hosting = NSHostingController(rootView: contentView)
        hosting.view.layoutSubtreeIfNeeded()
        let fitted = hosting.view.fittingSize
        let height = max(250, fitted.height.rounded(.up))
        hosting.preferredContentSize = NSSize(width: width, height: height)

        let screenFrame = (parentWin.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let rawX = anchorRectOnScreen.minX - 10
        let x = min(max(screenFrame.minX + 8, rawX), screenFrame.maxX - width - 8)
        let rawY = anchorRectOnScreen.minY - height - 8
        let y = max(screenFrame.minY + 8, rawY)
        let frame = NSRect(x: x.rounded(), y: y.rounded(), width: width, height: height)

        if let existing = panel {
            existing.contentViewController = hosting
            existing.setFrame(frame, display: true)
            existing.orderFrontRegardless()
            installOutsideClickMonitor()
            return
        }

        let win = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = true
        win.level = .popUpMenu
        win.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        win.contentViewController = hosting
        // 赋值 contentViewController 后再显式锁定目标尺寸，避免 NSHostingController 压缩窗口宽度
        win.setFrame(frame, display: true)
        panel = win
        win.orderFrontRegardless()
        installOutsideClickMonitor()
    }

    func scheduleHide(delay: TimeInterval = 0.22) {
        cancelScheduledHide()
        let task = DispatchWorkItem { [weak self] in
            self?.hideImmediately()
        }
        hideTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: task)
    }

    func cancelScheduledHide() {
        hideTask?.cancel()
        hideTask = nil
    }

    func hideImmediately() {
        cancelScheduledHide()
        if let m = outsideClickMonitor {
            NSEvent.removeMonitor(m)
            outsideClickMonitor = nil
        }
        panel?.orderOut(nil)
        panel?.contentViewController = nil
        panel = nil
    }

    private func installOutsideClickMonitor() {
        if let m = outsideClickMonitor {
            NSEvent.removeMonitor(m)
            outsideClickMonitor = nil
        }
        outsideClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, let panel = self.panel, panel.isVisible else { return event }
            if event.window !== panel {
                self.hideImmediately()
            }
            return event
        }
    }
}

private struct WindowSnapMenuView: View {
    @ObservedObject private var windowManager = MainWindowManager.shared
    let menuWidth: CGFloat
    let otherScreens: [NSScreen]
    let onHoverChange: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("窗口布局")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(TF.inkSubtle)
                .padding(.horizontal, 2)

            // 第一排：左半屏 / 右半屏 / 铺满可用区
            HStack(spacing: 6) {
                snapTile(title: "左半屏", rect: CGRect(x: 0, y: 0, width: 0.5, height: 1)) {
                    windowManager.applySnap(.leftHalf)
                }
                snapTile(title: "右半屏", rect: CGRect(x: 0.5, y: 0, width: 0.5, height: 1)) {
                    windowManager.applySnap(.rightHalf)
                }
                snapTile(title: "铺满屏幕", rect: CGRect(x: 0, y: 0, width: 1, height: 1)) {
                    windowManager.applySnap(.fillVisible)
                }
            }

            // 第二排：四分屏（左上 / 右上 / 左下 / 右下）
            HStack(spacing: 6) {
                snapTile(title: "左上", rect: CGRect(x: 0, y: 0, width: 0.5, height: 0.5)) {
                    windowManager.applySnap(.topLeft)
                }
                snapTile(title: "右上", rect: CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5)) {
                    windowManager.applySnap(.topRight)
                }
                snapTile(title: "左下", rect: CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5)) {
                    windowManager.applySnap(.bottomLeft)
                }
                snapTile(title: "右下", rect: CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)) {
                    windowManager.applySnap(.bottomRight)
                }
            }

            Rectangle().fill(TF.hairline).frame(height: 1)

            // 常用操作：居中 / 还原 / 系统全屏
            VStack(spacing: 2) {
                menuActionRow(symbol: "macwindow", title: "居中显示") {
                    windowManager.applySnap(.center)
                }
                menuActionRow(symbol: "arrow.uturn.backward", title: "还原上次大小", disabled: !windowManager.canRestoreFrame) {
                    windowManager.applySnap(.restore)
                }
                menuActionRow(
                    symbol: windowManager.isFullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                    title: windowManager.isFullScreen ? "退出系统全屏" : "进入系统全屏"
                ) {
                    windowManager.toggleFullScreen()
                }
            }

            if !otherScreens.isEmpty {
                Rectangle().fill(TF.hairline).frame(height: 1)
                Text("移动到屏幕")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(TF.inkSubtle)
                    .padding(.horizontal, 2)
                VStack(spacing: 2) {
                    ForEach(Array(otherScreens.enumerated()), id: \.offset) { _, screen in
                        menuActionRow(symbol: "display", title: screen.localizedName) {
                            windowManager.applySnap(.moveToScreen(screen))
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(width: menuWidth, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(TF.dynamic(dark: 0x242529, light: 0xFFFFFF, darkAlpha: 0.97, lightAlpha: 0.98))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(TF.border10, lineWidth: 1)
        )
        .onHover { onHoverChange($0) }
    }

    private func snapTile(title: String, rect: CGRect, action: @escaping () -> Void) -> some View {
        SnapTileButton(title: title, rect: rect, action: action)
    }

    private func menuActionRow(symbol: String, title: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        SnapMenuRowButton(symbol: symbol, title: title, disabled: disabled, action: action)
    }
}

private struct SnapTileButton: View {
    let title: String
    let rect: CGRect
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                GeometryReader { geo in
                    let w = geo.size.width
                    let h = geo.size.height
                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(TF.surfaceHover)
                            .overlay(
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .stroke(TF.border10, lineWidth: 0.8)
                            )
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(hovering ? TF.blue500 : TF.blue500.opacity(0.78))
                            .frame(width: max(4, w * rect.width - 3), height: max(4, h * rect.height - 3))
                            .offset(x: rect.minX * w + 1.5, y: rect.minY * h + 1.5)
                    }
                }
                .frame(height: 22)

                Text(title)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(hovering ? TF.inkStrong : TF.inkMuted)
                    .lineLimit(1)
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(hovering ? TF.surfaceActive : TF.surfaceSubtle)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

private struct SnapMenuRowButton: View {
    let symbol: String
    let title: String
    let disabled: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(disabled ? TF.inkFaint : (hovering ? .white : TF.inkMuted))
                    .frame(width: 15)
                Text(title)
                    .font(.system(size: 12))
                    .foregroundColor(disabled ? TF.inkFaint : (hovering ? .white : TF.ink))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovering && !disabled ? Color(hex: 0x3B82F6).opacity(0.85) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { hovering = $0 }
    }
}

import Foundation
import SwiftUI
import AppKit
import Combine

// MARK: - 统一对话框模型
//
// 外部修改冲突 / 批量替换确认 / 保存失败 / 启动恢复 共用同一套自绘对话框（设计稿 Dialogs.dc.html）。
// 界面层：EditorTabs.dialogs（DialogCenter）+ `.tfDialogHost(tabs)` 叠加层。
// 无界面（单元测试等）时由 EditorSession.dialogPresenter 注入，未注入则回落到 NSAlert。

enum DialogIconStyle {
    case info    // ↻ 蓝
    case warn    // ! / ? 琥珀
    case error   // × 红
}

enum DialogButtonKind {
    case normal
    case primary
    case destructive
}

enum DialogButtonRole {
    case plain
    case cancel
}

/// 一段带样式的文字（用于消息正文与内嵌框）
struct DialogSegment {
    enum Style {
        case normal
        case emphasis   // 红色加粗（#FCA5A5）
        case warning    // 琥珀色（#E5C07B）
        case mark       // 红色底纹高亮（不可编码字符）
        case dim        // 灰（白 50%）
    }

    var text: String
    var style: Style

    init(_ text: String, _ style: Style = .normal) {
        self.text = text
        self.style = style
    }
}

struct DialogRow {
    var left: String
    var right: String
    var rightIsWarning: Bool

    init(left: String, right: String, rightIsWarning: Bool = false) {
        self.left = left
        self.right = right
        self.rightIsWarning = rightIsWarning
    }
}

/// 内嵌框内容：左右两列的行 / 纯文本 / 带样式的多行
enum DialogBox {
    case rows([DialogRow])
    case text(String)
    case lines([[DialogSegment]])

    var plainText: String {
        switch self {
        case .rows(let rows):
            return rows.map { $0.left + "    " + $0.right }.joined(separator: "\n")
        case .text(let text):
            return text
        case .lines(let lines):
            return lines.map { line in line.map { $0.text }.joined() }.joined(separator: "\n")
        }
    }
}

struct DialogButton {
    let id: String
    let title: String
    let style: DialogButtonKind
    let role: DialogButtonRole
    let action: () -> Void

    init(_ title: String,
         style: DialogButtonKind = .normal,
         role: DialogButtonRole = .plain,
         action: @escaping () -> Void = {}) {
        self.id = UUID().uuidString
        self.title = title
        self.style = style
        self.role = role
        self.action = action
    }
}

struct DialogSpec {
    let id: String
    var icon: DialogIconStyle
    var title: String
    var message: [DialogSegment]
    var box: DialogBox?
    /// 按界面从左到右的顺序（主按钮在最右）
    var buttons: [DialogButton]

    init(icon: DialogIconStyle,
         title: String,
         message: [DialogSegment],
         box: DialogBox? = nil,
         buttons: [DialogButton]) {
        self.id = UUID().uuidString
        self.icon = icon
        self.title = title
        self.message = message
        self.box = box
        self.buttons = buttons
    }

    init(icon: DialogIconStyle,
         title: String,
         message: String,
         box: DialogBox? = nil,
         buttons: [DialogButton]) {
        self.init(icon: icon, title: title, message: [DialogSegment(message)], box: box, buttons: buttons)
    }

    /// Return 触发的按钮：第一个 primary
    var primaryButton: DialogButton? {
        buttons.first { $0.style == .primary }
    }

    /// Escape 触发的按钮：第一个非 primary 的 cancel 角色按钮；没有则退而求其次取任意 cancel 角色按钮
    var cancelButton: DialogButton? {
        if let b = buttons.first(where: { $0.role == .cancel && $0.style != .primary }) { return b }
        return buttons.first { $0.role == .cancel }
    }

    func button(titled title: String) -> DialogButton? {
        buttons.first { $0.title == title }
    }

    var buttonTitles: [String] { buttons.map { $0.title } }

    var messagePlainText: String { message.map { $0.text }.joined() }

    /// NSAlert 回落时的按钮顺序：主按钮第一（NSAlert 默认按钮、显示在最右），其余按界面顺序反向排列
    var alertOrder: [DialogButton] {
        let primary = primaryButton
        var result: [DialogButton] = []
        if let p = primary { result.append(p) }
        for b in buttons.reversed() where b.id != primary?.id { result.append(b) }
        return result
    }
}

// MARK: - 格式化

enum DialogFormat {
    /// 千分位（固定 en_US，保证测试与界面一致）
    static func number(_ n: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = Locale(identifier: "en_US")
        f.usesGroupingSeparator = true
        return f.string(from: NSNumber(value: n)) ?? String(n)
    }

    static func clock(_ time: TimeInterval) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: Date(timeIntervalSince1970: time))
    }

    static func bytes(_ size: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f.string(fromByteCount: size)
    }
}

// MARK: - 四类对话框的内容构造（纯数据，便于测试）

extension DialogSpec {
    /// 1. 外部修改冲突
    static func externalConflict(fileTitle: String,
                                 diskTime: TimeInterval,
                                 diskSize: Int64,
                                 changedLines: Int?,
                                 saveAs: @escaping () -> Void,
                                 reload: @escaping () -> Void,
                                 keepMine: @escaping () -> Void) -> DialogSpec {
        let clock = DialogFormat.clock(diskTime)
        let mine = changedLines.map { "\($0) 行已修改 · 未保存" } ?? "已有未保存修改"
        return DialogSpec(
            icon: .warn,
            title: "「\(fileTitle)」已被其他程序修改",
            message: "磁盘上的文件在 \(clock) 发生了变化,而你在此之前已有未保存的修改。请选择如何处理。",
            box: .rows([
                DialogRow(left: "你的版本", right: mine),
                DialogRow(left: "磁盘版本", right: "\(clock) · \(DialogFormat.bytes(diskSize))")
            ]),
            buttons: [
                DialogButton("另存为…", action: saveAs),
                DialogButton("重新加载", style: .destructive, action: reload),
                DialogButton("保留我的修改", style: .primary, action: keepMine)
            ])
    }

    /// 2. 批量替换确认
    static func replaceConfirm(matchCount: Int,
                               lineCount: Int,
                               query: String,
                               replacement: String,
                               willClearUndo: Bool,
                               undoLineThreshold: Int,
                               cancel: @escaping () -> Void,
                               saveCopy: @escaping () -> Void,
                               proceed: @escaping () -> Void) -> DialogSpec {
        var message: [DialogSegment] = [
            DialogSegment("把「\(query.tfTruncate(40))」替换为「\(replacement.tfTruncate(40))」。")
        ]
        if willClearUndo {
            message.append(DialogSegment("修改行数超过 \(DialogFormat.number(undoLineThreshold)) 行,为避免内存占用过大,"))
            message.append(DialogSegment("替换后将无法撤销", .emphasis))
            message.append(DialogSegment("。"))
        } else {
            message.append(DialogSegment("可用 ⌘Z 撤销。"))
        }
        return DialogSpec(
            icon: .warn,
            title: "将替换 \(DialogFormat.number(matchCount)) 处,涉及 \(DialogFormat.number(lineCount)) 行",
            message: message,
            box: .text("替换前建议先另存一份副本,或在小范围内确认效果。"),
            buttons: [
                DialogButton("取消", role: .cancel, action: cancel),
                DialogButton("先另存副本", action: saveCopy),
                DialogButton("继续替换", style: .primary, action: proceed)
            ])
    }

    /// 3. 保存失败（不可编码字符 / 权限 / 磁盘 / 其他）。`onChoice` 收到用户选择的 SaveFailureChoice。
    static func saveFailure(_ failure: SaveFailure,
                            encodingLabel: String,
                            totalUnencodable: Int,
                            onChoice: @escaping (SaveFailureChoice) -> Void) -> DialogSpec {
        // choices 的第一个是默认（主）按钮；界面上主按钮在最右，所以倒序排列
        let buttons = failure.choices.enumerated().reversed().map { pair -> DialogButton in
            let choice = pair.element.choice
            return DialogButton(pair.element.title,
                                style: pair.offset == 0 ? .primary : .normal,
                                role: choice == .cancel ? .cancel : .plain,
                                action: { onChoice(choice) })
        }
        switch failure.kind {
        case .unencodable(let samples):
            let shown = Array(samples.prefix(2))
            var lines: [[DialogSegment]] = shown.map {
                [DialogSegment("第 \($0.line + 1) 行第 \($0.column + 1) 列:"), DialogSegment($0.character, .mark)]
            }
            let total = max(totalUnencodable, samples.count)
            if total > shown.count {
                lines.append([DialogSegment("另有 \(total - shown.count) 处…", .dim)])
            }
            return DialogSpec(
                icon: .error,
                title: "当前编码(\(encodingLabel))无法表示部分字符",
                message: "以下字符无法写入。文件未被修改,标签仍保持\"已修改\"。",
                box: .lines(lines),
                buttons: buttons)
        case .readOnlyIncomplete:
            return DialogSpec(icon: .warn, title: failure.title, message: failure.message, buttons: buttons)
        default:
            return DialogSpec(icon: .error, title: failure.title, message: failure.message, buttons: buttons)
        }
    }

    /// 4. 启动恢复
    static func recovery(rows: [DialogRow],
                         discard: @escaping () -> Void,
                         restore: @escaping () -> Void) -> DialogSpec {
        return DialogSpec(
            icon: .info,
            title: "上次退出时有未保存的内容",
            message: "TraceFlow 上次没有正常退出。已为以下文档保留了草稿,是否恢复?",
            box: .rows(rows),
            buttons: [
                DialogButton("丢弃草稿", style: .destructive, action: discard),
                DialogButton("全部恢复", style: .primary, action: restore)
            ])
    }
}

extension EditorSession {
    /// 外部修改冲突对话框（读取磁盘快照与未保存行数）
    func makeExternalConflictDialog(saveAs: @escaping () -> Void,
                                    reload: @escaping () -> Void,
                                    keepMine: @escaping () -> Void) -> DialogSpec {
        return DialogSpec.externalConflict(fileTitle: title,
                                           diskTime: diskSnapshot.mtime,
                                           diskSize: diskSnapshot.size,
                                           changedLines: unsavedChangedLineCount,
                                           saveAs: saveAs,
                                           reload: reload,
                                           keepMine: keepMine)
    }
}

// MARK: - NSAlert 回落（无界面 / 未注入 dialogPresenter 时）

enum DialogFallback {
    /// 同步模态运行，并执行被选中按钮的 action
    static func run(_ spec: DialogSpec) {
        let alert = NSAlert()
        switch spec.icon {
        case .info: alert.alertStyle = .informational
        case .warn: alert.alertStyle = .warning
        case .error: alert.alertStyle = .critical
        }
        alert.messageText = spec.title
        var info = spec.messagePlainText
        if let box = spec.box {
            let extra = box.plainText
            if !extra.isEmpty { info += "\n\n" + extra }
        }
        alert.informativeText = info
        let ordered = spec.alertOrder
        let primaryID = spec.primaryButton?.id
        for item in ordered {
            let nsButton = alert.addButton(withTitle: item.title)
            if item.style == .destructive { nsButton.hasDestructiveAction = true }
            if item.role == .cancel && item.id != primaryID { nsButton.keyEquivalent = "\u{1b}" }
        }
        let index = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        guard index >= 0, index < ordered.count else { return }
        ordered[index].action()
    }
}

// MARK: - DialogCenter

final class DialogCenter: ObservableObject {
    @Published var dialog: DialogSpec?
    private var queue: [DialogSpec] = []

    /// 已有对话框时排队，依次显示
    func present(_ spec: DialogSpec) {
        if dialog == nil {
            dialog = spec
        } else {
            queue.append(spec)
        }
    }

    var queuedCount: Int { queue.count }

    /// 用户点了某个按钮：先收起对话框，下一拍再执行动作（动作里可能弹保存面板或再次 present）
    func choose(_ button: DialogButton) {
        dialog = nil
        DispatchQueue.main.async { [weak self] in
            button.action()
            self?.showNextIfIdle()
        }
    }

    private func showNextIfIdle() {
        guard dialog == nil, !queue.isEmpty else { return }
        dialog = queue.removeFirst()
    }
}

// MARK: - 视图

private func dlgColor(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> Color {
    Color(.sRGB, red: r / 255, green: g / 255, blue: b / 255, opacity: a)
}

private struct DialogIconView: View {
    let style: DialogIconStyle

    private var glyph: String {
        switch style {
        case .info: return "↻"
        case .warn: return "!"
        case .error: return "×"
        }
    }

    private var fg: Color {
        switch style {
        case .info: return TF.blue400
        case .warn: return TF.amber
        case .error: return TF.danger
        }
    }

    private var bg: Color {
        switch style {
        case .info: return TF.dynamic(dark: 0x3B82F6, light: 0x2563EB, darkAlpha: 0.20, lightAlpha: 0.12)
        case .warn: return TF.dynamic(dark: 0xE5C07B, light: 0xD97706, darkAlpha: 0.18, lightAlpha: 0.14)
        case .error: return TF.dynamic(dark: 0xF87171, light: 0xDC2626, darkAlpha: 0.18, lightAlpha: 0.12)
        }
    }

    var body: some View {
        Text(glyph)
            .font(.system(size: 18, weight: .bold))
            .foregroundColor(fg)
            .frame(width: 36, height: 36)
            .background(Circle().fill(bg))
    }
}

private struct DialogButtonChrome: ButtonStyle {
    let kind: DialogButtonKind

    func makeBody(configuration: Configuration) -> some View {
        let fg: Color
        let bg: Color
        let border: Color
        switch kind {
        case .normal:
            fg = TF.ink
            bg = TF.surfaceHover
            border = TF.border10
        case .primary:
            fg = Color.white
            bg = TF.blue500
            border = TF.blue500
        case .destructive:
            fg = TF.dynamic(dark: 0xFCA5A5, light: 0xDC2626)
            bg = TF.dynamic(dark: 0xF87171, light: 0xEF4444, darkAlpha: 0.16, lightAlpha: 0.10)
            border = TF.dynamic(dark: 0xF87171, light: 0xEF4444, darkAlpha: 0.50, lightAlpha: 0.35)
        }
        return configuration.label
            .font(.system(size: 12.5))
            .foregroundColor(fg)
            .padding(.horizontal, 14)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(bg))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(border, lineWidth: 1))
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

private struct DialogBoxView: View {
    let box: DialogBox

    private func segmentView(_ seg: DialogSegment) -> some View {
        Group {
            switch seg.style {
            case .mark:
                Text(seg.text)
                    .foregroundColor(TF.inkStrong)
                    .padding(.horizontal, 2)
                    .background(RoundedRectangle(cornerRadius: 2)
                        .fill(TF.dynamic(dark: 0xF87171, light: 0xEF4444, darkAlpha: 0.28, lightAlpha: 0.18)))
            case .dim:
                Text(seg.text).foregroundColor(TF.inkSubtle)
            case .warning:
                Text(seg.text).foregroundColor(TF.amber)
            case .emphasis:
                Text(seg.text).foregroundColor(TF.dynamic(dark: 0xFCA5A5, light: 0xDC2626)).bold()
            case .normal:
                Text(seg.text).foregroundColor(TF.inkMuted)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch box {
            case .rows(let rows):
                ForEach(0..<rows.count, id: \.self) { index in
                    HStack(spacing: 8) {
                        Text(rows[index].left)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundColor(TF.ink)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 8)
                        Text(rows[index].right)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(rows[index].rightIsWarning
                                             ? TF.amber : TF.inkSubtle)
                            .lineLimit(1)
                    }
                    .frame(height: 26)
                }
            case .text(let text):
                Text(text)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundColor(TF.inkMuted)
                    .lineSpacing(5.5)
                    .fixedSize(horizontal: false, vertical: true)
            case .lines(let lines):
                ForEach(0..<lines.count, id: \.self) { index in
                    HStack(spacing: 0) {
                        ForEach(0..<lines[index].count, id: \.self) { j in
                            segmentView(lines[index][j])
                        }
                    }
                    .font(.system(size: 11.5, design: .monospaced))
                    .frame(height: 19.5, alignment: .leading)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(TF.dynamic(dark: 0x1E1E1E, light: 0xF3F4F6)))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(TF.hairline, lineWidth: 1))
    }
}

/// 键盘：Escape = 取消按钮，Return = 主按钮；其余无修饰键的按键被吞掉，避免误改背后的文档
final class DialogKeyMonitor {
    private var token: Any?
    weak var window: NSWindow?

    func start(handler: @escaping (NSEvent) -> Bool) {
        stop()
        token = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self, let w = self.window, event.window === w else { return event }
            return handler(event) ? nil : event
        }
    }

    func stop() {
        if let t = token { NSEvent.removeMonitor(t) }
        token = nil
    }

    deinit { stop() }
}

private struct DialogWindowReader: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { onWindow(view.window) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { onWindow(nsView.window) }
    }
}

struct DialogView: View {
    let spec: DialogSpec
    let onChoose: (DialogButton) -> Void
    @State private var keyMonitor = DialogKeyMonitor()

    private var messageText: Text {
        var result = Text("")
        for seg in spec.message {
            switch seg.style {
            case .emphasis:
                result = result + Text(seg.text).foregroundColor(TF.dynamic(dark: 0xFCA5A5, light: 0xDC2626)).bold()
            case .warning:
                result = result + Text(seg.text).foregroundColor(TF.amber)
            default:
                result = result + Text(seg.text).foregroundColor(TF.inkMuted)
            }
        }
        return result
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) || flags.contains(.control) { return false }
        switch event.keyCode {
        case 53:                 // Escape
            if let b = spec.cancelButton { onChoose(b) }
            return true
        case 36, 76:             // Return / Enter
            if let b = spec.primaryButton { onChoose(b) }
            return true
        default:
            return true
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                DialogIconView(style: spec.icon)
                VStack(alignment: .leading, spacing: 0) {
                    Text(spec.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(TF.inkStrong)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                        .padding(.bottom, 6)
                    messageText
                        .font(.system(size: 12.5))
                        .lineSpacing(5)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let box = spec.box {
                DialogBoxView(box: box).padding(.top, 12)
            }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                ForEach(0..<spec.buttons.count, id: \.self) { index in
                    let item = spec.buttons[index]
                    Button(action: { onChoose(item) }) {
                        Text(item.title)
                    }
                    .buttonStyle(DialogButtonChrome(kind: item.style))
                }
            }
            .padding(.top, 16)
        }
        .padding(.top, 20)
        .padding(.horizontal, 22)
        .padding(.bottom, 16)
        .frame(width: 430)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(TF.dynamic(dark: 0x2B2B2D, light: 0xFFFFFF)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(TF.border10, lineWidth: 1))
        .shadow(color: TF.dynamic(dark: 0x000000, light: 0x000000, darkAlpha: 0.60, lightAlpha: 0.18), radius: 25, x: 0, y: 14)
        .background(DialogWindowReader { w in keyMonitor.window = w })
        .onAppear { keyMonitor.start { event in handleKey(event) } }
        .onDisappear { keyMonitor.stop() }
    }
}

private struct DialogHostModifier: ViewModifier {
    @ObservedObject var center: DialogCenter

    func body(content: Content) -> some View {
        content.overlay(
            ZStack {
                if let spec = center.dialog {
                    TF.dynamic(dark: 0x000000, light: 0x000000, darkAlpha: 0.50, lightAlpha: 0.25)
                        .contentShape(Rectangle())
                        .onTapGesture { }
                        .edgesIgnoringSafeArea(.all)
                    DialogView(spec: spec, onChoose: { center.choose($0) })
                        .id(spec.id)
                }
            }
        )
    }
}

extension View {
    /// 在整个窗口内容上叠加统一对话框（暗化背景 + 居中对话框）
    func tfDialogHost(_ tabs: EditorTabs) -> some View {
        modifier(DialogHostModifier(center: tabs.dialogs))
    }
}

import Foundation
import SwiftUI
import ApplicationServices
import AppKit

enum Permissions {
    /// 辅助功能授权状态变更通知（悬浮引导窗检测到授权通过后广播，供设置页实时刷新）
    static let didChangeNotification = Notification.Name("com.traceflow.app.accessibilityDidChange")

    /// 辅助功能授权：全局快捷键监听与 CGEvent 模拟 Cmd+V 均依赖此权限
    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func requestPrompt(showDragGuide: Bool = true) {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        if showDragGuide {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                AccessibilityDragGuidePanelController.shared.show()
            }
        }
    }

    static func openAccessibilitySettings(showDragGuide: Bool = true) {
        let candidates = [
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
            "x-apple.systempreferences:com.apple.preference.security?Privacy"
        ]
        for value in candidates {
            if let url = URL(string: value), NSWorkspace.shared.open(url) { break }
        }
        if showDragGuide {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                AccessibilityDragGuidePanelController.shared.show()
            }
        }
    }
}

// MARK: - 原生 App 图标拖拽源（拖入「系统设置 › 隐私与安全性 › 辅助功能」）

private final class DraggableAppIconNSView: NSView, NSDraggingSource {
    private var mouseDownPoint: NSPoint?
    private var didStartDrag = false
    private var pushedClosedHand = false
    private let appIcon: NSImage = {
        let icon = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
        icon.size = NSSize(width: 64, height: 64)
        return icon
    }()

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .openHand)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let iconSize: CGFloat = 64
        let rect = NSRect(
            x: (bounds.width - iconSize) / 2,
            y: (bounds.height - iconSize) / 2,
            width: iconSize,
            height: iconSize
        )
        appIcon.draw(in: rect)
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        didStartDrag = false
        if !pushedClosedHand {
            NSCursor.closedHand.push()
            pushedClosedHand = true
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didStartDrag, let start = mouseDownPoint else { return }
        let current = convert(event.locationInWindow, from: nil)
        guard hypot(current.x - start.x, current.y - start.y) >= 3 else { return }

        didStartDrag = true
        let fileURL = Bundle.main.bundleURL as NSURL
        let item = NSDraggingItem(pasteboardWriter: fileURL)
        let iconSize: CGFloat = 64
        let dragFrame = NSRect(
            x: (bounds.width - iconSize) / 2,
            y: (bounds.height - iconSize) / 2,
            width: iconSize,
            height: iconSize
        )
        item.setDraggingFrame(dragFrame, contents: appIcon)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        popClosedHandIfNeeded()
        mouseDownPoint = nil
        didStartDrag = false
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        [.copy, .link]
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        popClosedHandIfNeeded()
        mouseDownPoint = nil
        didStartDrag = false
    }

    private func popClosedHandIfNeeded() {
        if pushedClosedHand {
            NSCursor.pop()
            pushedClosedHand = false
        }
    }
}

private struct DraggableAppIconView: NSViewRepresentable {
    func makeNSView(context: Context) -> DraggableAppIconNSView {
        DraggableAppIconNSView()
    }

    func updateNSView(_ nsView: DraggableAppIconNSView, context: Context) {}
}

// MARK: - 独立置顶辅助功能拖拽授权悬浮窗（纯白高对比底色 + 高亮色块 + 紧贴 TraceFlow 窗口旁）

private final class AccessibilityDragGuideState: ObservableObject {
    @Published var isTrusted: Bool = Permissions.isTrusted
    @Published var justAuthorized: Bool = false
}

final class AccessibilityDragGuidePanelController {
    static let shared = AccessibilityDragGuidePanelController()

    private var panel: NSPanel?
    private var pollTimer: Timer?
    private let state = AccessibilityDragGuideState()

    private init() {}

    func show() {
        state.isTrusted = Permissions.isTrusted
        state.justAuthorized = false

        if let existing = panel {
            positionPanelBesideTraceFlow(existing)
            existing.orderFrontRegardless()
            startPolling()
            return
        }

        let size = NSSize(width: 304, height: 332)
        let win = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = true
        win.level = .floating
        win.hidesOnDeactivate = false
        win.isMovableByWindowBackground = true
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let rootView = AccessibilityDragGuideView(
            state: state,
            onOpenSettings: { Permissions.openAccessibilitySettings(showDragGuide: false) },
            onRevealInFinder: {
                NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
            },
            onClose: { [weak self] in self?.close() }
        )
        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.autoresizingMask = [.width, .height]
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor

        win.contentView = hosting
        positionPanelBesideTraceFlow(win)
        win.orderFrontRegardless()
        panel = win
        startPolling()
    }

    func close() {
        pollTimer?.invalidate()
        pollTimer = nil
        panel?.orderOut(nil)
    }

    /// 优先紧贴当前可见的 TraceFlow 窗口（设置窗或主窗口）右侧停靠；若右侧空间不足则自动停靠到左侧，避免用户无感知
    private func positionPanelBesideTraceFlow(_ win: NSPanel) {
        let size = win.frame.size
        let gap: CGFloat = 14
        let margin: CGFloat = 16

        // 找到当前最相关的 TraceFlow 可见窗口（优先 keyWindow / 设置窗，其次主窗口）
        let anchorWindow: NSWindow? = {
            let candidates = NSApp.windows.filter { w in
                w !== win && w.isVisible && !w.isMiniaturized && w.frame.width >= 300 && w.frame.height >= 200
            }
            if let key = NSApp.keyWindow, candidates.contains(where: { $0 === key }) {
                return key
            }
            if let settingsWin = candidates.first(where: { $0.title.contains("设置") || $0.title.contains("Settings") }) {
                return settingsWin
            }
            return candidates.first
        }()

        let screen = anchorWindow?.screen
            ?? NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) })
            ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }

        var originX: CGFloat
        var originY: CGFloat

        if let anchor = anchorWindow {
            let af = anchor.frame
            let rightX = af.maxX + gap
            let leftX = af.minX - gap - size.width
            if rightX + size.width <= visible.maxX - margin {
                originX = rightX
            } else if leftX >= visible.minX + margin {
                originX = leftX
            } else {
                // 两侧都放不下时，紧贴屏幕右侧边缘，不完全盖住中心区域
                originX = visible.maxX - size.width - margin
            }
            // 顶部与 TraceFlow 窗口对齐，并限制在屏幕可视区域内
            let preferredY = af.maxY - size.height
            originY = min(visible.maxY - size.height - margin, max(visible.minY + margin, preferredY))
        } else {
            originX = visible.maxX - size.width - 28
            originY = min(visible.maxY - size.height - 32, max(visible.minY + 32, visible.midY - size.height / 2 + 40))
        }

        win.setFrameOrigin(NSPoint(x: originX, y: originY))
    }

    private func startPolling() {
        pollTimer?.invalidate()
        let wasTrustedOnOpen = state.isTrusted
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak self] _ in
            guard let self else { return }
            let nowTrusted = Permissions.isTrusted
            DispatchQueue.main.async {
                let changed = (nowTrusted != self.state.isTrusted)
                self.state.isTrusted = nowTrusted
                if changed {
                    NotificationCenter.default.post(name: Permissions.didChangeNotification, object: nil)
                }
                if nowTrusted && !wasTrustedOnOpen && !self.state.justAuthorized {
                    self.state.justAuthorized = true
                    HotkeyManager.shared.start()
                    self.pollTimer?.invalidate()
                    self.pollTimer = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
                        self?.close()
                    }
                }
            }
        }
    }
}

private struct AccessibilityDragGuideView: View {
    @ObservedObject var state: AccessibilityDragGuideState
    let onOpenSettings: () -> Void
    let onRevealInFinder: () -> Void
    let onClose: () -> Void

    private let primaryInk = Color(red: 0.09, green: 0.11, blue: 0.16)
    private let secondaryInk = Color(red: 0.36, green: 0.41, blue: 0.49)
    private let accentBlue = Color(red: 0.15, green: 0.44, blue: 0.96)
    private let accentIndigo = Color(red: 0.36, green: 0.31, blue: 0.94)
    private let softBlueBG = Color(red: 0.93, green: 0.96, blue: 1.00)
    private let softGreenBG = Color(red: 0.91, green: 0.98, blue: 0.94)
    private let softAmberBG = Color(red: 1.00, green: 0.96, blue: 0.88)

    var body: some View {
        VStack(spacing: 0) {
            // 顶部高亮蓝色渐变条（高辨识度，空白处可按住拖动浮窗位置）
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.white.opacity(0.22))
                        .frame(width: 24, height: 24)
                    Image(systemName: state.isTrusted ? "checkmark.shield.fill" : "hand.draw.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white)
                }
                Text("辅助功能快捷授权")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.white.opacity(0.92))
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(Color.white.opacity(0.20)))
                }
                .buttonStyle(.plain)
                .help("关闭引导浮窗")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(
                LinearGradient(
                    colors: state.justAuthorized
                        ? [Color(red: 0.08, green: 0.68, blue: 0.42), Color(red: 0.05, green: 0.56, blue: 0.48)]
                        : [accentBlue, accentIndigo],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )

            // 主体纯白内容区
            VStack(spacing: 12) {
                if state.justAuthorized {
                    VStack(spacing: 10) {
                        ZStack {
                            Circle()
                                .fill(softGreenBG)
                                .frame(width: 68, height: 68)
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 42))
                                .foregroundColor(Color(red: 0.09, green: 0.64, blue: 0.36))
                        }
                        Text("辅助功能已授权")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(primaryInk)
                        Text("全局热键与跨应用粘贴已自动激活，浮窗即将关闭…")
                            .font(.system(size: 11.5))
                            .foregroundColor(secondaryInk)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    // 高亮浅蓝拖拽卡片区
                    VStack(spacing: 9) {
                        DraggableAppIconView()
                            .frame(width: 78, height: 78)
                            .background(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(Color.white)
                                    .shadow(color: accentBlue.opacity(0.16), radius: 8, y: 3)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .strokeBorder(
                                        accentBlue.opacity(0.65),
                                        style: StrokeStyle(lineWidth: 1.6, dash: [5, 4])
                                    )
                            )
                            .help("按住此图标并直接拖入「系统设置 › 隐私与安全性 › 辅助功能」列表")

                        Text("按住图标拖入「辅助功能」列表")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(primaryInk)

                        Text("如列表中已存在旧版 TraceFlow，拖入后请确保其右侧开关已打开。")
                            .font(.system(size: 11))
                            .foregroundColor(secondaryInk)
                            .multilineTextAlignment(.center)
                            .lineSpacing(1.5)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .padding(.horizontal, 12)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(softBlueBG)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(accentBlue.opacity(0.18), lineWidth: 1)
                    )

                    // 状态高亮色块胶囊
                    HStack(spacing: 6) {
                        Circle()
                            .fill(state.isTrusted ? Color(red: 0.09, green: 0.64, blue: 0.36) : Color(red: 0.92, green: 0.52, blue: 0.05))
                            .frame(width: 7, height: 7)
                        Text(state.isTrusted ? "当前已授权（如需更新签名可重新拖入）" : "等待授权中，完成后将自动关闭…")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(state.isTrusted ? Color(red: 0.07, green: 0.48, blue: 0.27) : Color(red: 0.68, green: 0.36, blue: 0.02))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(state.isTrusted ? softGreenBG : softAmberBG)
                    )

                    Spacer(minLength: 0)

                    // 底部快捷兜底按钮
                    HStack(spacing: 8) {
                        Button(action: onOpenSettings) {
                            Text("打开辅助功能")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(accentBlue))
                        }
                        .buttonStyle(.plain)

                        Button(action: onRevealInFinder) {
                            Text("在访达中显示")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundColor(primaryInk)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(red: 0.94, green: 0.95, blue: 0.97)))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .stroke(Color.black.opacity(0.08), lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.white)
        }
        .frame(width: 304, height: 332)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(accentBlue.opacity(0.28), lineWidth: 1.2)
        )
    }
}

/// 首次启动显式权限引导
struct OnboardingView: View {
    @Binding var isPresented: Bool
    @State private var trusted = Permissions.isTrusted
    @State private var timer: Timer?
    @AppStorage(SettingsKey.didOnboard) private var didOnboard = false

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "hand.raised.fill")
                .font(.system(size: 44))
                .foregroundColor(.accentColor)
            Text("欢迎使用 TraceFlow")
                .font(.title.bold())
            Text("TraceFlow 需要「辅助功能」权限，用于在任意应用中通过 ⌥ + V 唤出剪贴板面板、并把选中内容直接粘贴回你正在使用的应用。")
                .font(.body)
                .multilineTextAlignment(.center)
                .foregroundColor(.secondary)
                .frame(maxWidth: 400)

            HStack(spacing: 10) {
                Image(systemName: trusted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundColor(trusted ? .green : .orange)
                Text(trusted ? "辅助功能权限已授予" : "尚未授权")
                    .font(.subheadline)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.1)))

            VStack(alignment: .leading, spacing: 6) {
                Text("授权后请在「系统设置 → 隐私与安全性 → 辅助功能」中勾选 TraceFlow。")
                Text("不授权也可使用主窗口的剪贴板记录与编辑器，仅全局悬浮面板与跨应用粘贴不可用。")
                Text("此引导不会阻止使用主界面，可随时通过右上角关闭。")
                Text("当前应用：\(Bundle.main.bundlePath)")
                    .font(.caption2)
                    .textSelection(.enabled)
            }
            .font(.caption)
            .foregroundColor(.secondary)

            HStack(spacing: 12) {
                Button("稍后再说") { finish() }
                    .keyboardShortcut(.cancelAction)
                Button("打开系统设置") { Permissions.openAccessibilitySettings(showDragGuide: true) }
                Button(trusted ? "完成" : "请求授权") {
                    if trusted { finish() } else { Permissions.requestPrompt(showDragGuide: true) }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(32)
        .frame(width: 520, height: 400)
        .onAppear {
            timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
                DispatchQueue.main.async { trusted = Permissions.isTrusted }
            }
        }
        .onDisappear { timer?.invalidate(); timer = nil }
    }

    private func finish() {
        didOnboard = true
        isPresented = false
        HotkeyManager.shared.start()
    }
}

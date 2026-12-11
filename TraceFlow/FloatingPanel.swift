import Foundation
import SwiftUI
import AppKit
import ApplicationServices
import CoreGraphics
import Carbon.HIToolbox

/// 横向卡片间距与固定高度（卡片宽度由 Store.cardWidth 驱动，220–480 pt 自适应）
private let horizontalCardSpacing: CGFloat = 12
private let fixedCardHeight: CGFloat = 288

/// 根据数据块实际宽度自适应计算单行可容纳的标签数与胶囊上限宽度（避免折行撑高）
enum CardTagLayout {
    struct Result: Equatable {
        let visibleTags: [String]
        let overflowCount: Int
        let maxChipWidth: CGFloat
    }

    static func fit(tags: [String], cardWidth: CGFloat, hasLineage: Bool) -> Result {
        let horizontalPadding: CGFloat = 24
        let lineageReserve: CGFloat = hasLineage ? 62 : 0
        let actionReserve: CGFloat = 34
        let available = max(72, cardWidth - horizontalPadding - lineageReserve - actionReserve)
        let maxChipWidth = min(116, max(72, (cardWidth * 0.28).rounded()))
        let chipSpacing: CGFloat = 5

        guard !tags.isEmpty else {
            return Result(visibleTags: [], overflowCount: 0, maxChipWidth: maxChipWidth)
        }

        var visible: [String] = []
        var used: CGFloat = 0

        for (idx, tag) in tags.enumerated() {
            let chipW = estimatedChipWidth(for: tag, maxWidth: maxChipWidth)
            let needed = visible.isEmpty ? chipW : (chipSpacing + chipW)
            let remainingAfter = tags.count - idx - 1
            let limit = remainingAfter == 0 ? (available + 8) : available

            if visible.isEmpty || (used + needed <= limit) {
                visible.append(tag)
                used += needed
            } else {
                break
            }
        }

        return Result(
            visibleTags: visible,
            overflowCount: max(0, tags.count - visible.count),
            maxChipWidth: maxChipWidth
        )
    }

    static func estimatedChipWidth(for text: String, maxWidth: CGFloat) -> CGFloat {
        var textW: CGFloat = 0
        for scalar in text.unicodeScalars {
            textW += scalar.isASCII ? 6.4 : 10.6
        }
        return min(maxWidth, max(40, ceil(23 + textW)))
    }
}

/// 悬浮面板外观偏好（支持跟随系统深/浅色自动切换，也可在顶栏手动切换）
private enum PanelAppearanceMode: String, CaseIterable {
    case auto = "auto"
    case light = "light"
    case dark = "dark"

    var next: PanelAppearanceMode {
        switch self {
        case .auto: return .light
        case .light: return .dark
        case .dark: return .auto
        }
    }

    var label: String {
        switch self {
        case .auto: return "自动"
        case .light: return "亮色"
        case .dark: return "暗色"
        }
    }

    var symbol: String {
        switch self {
        case .auto: return "circle.lefthalf.filled"
        case .light: return "sun.max.fill"
        case .dark: return "moon.fill"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .auto: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// 亮/暗自适应语义色板
private struct AdaptivePanelPalette {
    let isDark: Bool
    var backgroundOpacity: Double = 0.75

    /// 0% = 纯透毛玻璃；75%（默认）= 清晰通透的毛玻璃轻染色；100% = 完全实心不透明
    var drawerTint: Color {
        let clamped = min(max(backgroundOpacity, 0), 1)
        if clamped <= 0.01 { return .clear }
        if clamped >= 0.99 {
            return isDark ? Color(hex: 0x16171A) : Color(hex: 0xF5F6F8)
        }
        // 非线性柔和曲线：前 80% 保持通透毛玻璃质感（暗色 0.04~0.28、亮色 0.06~0.38），80%->100% 平滑过渡到实心
        let tintAlpha: Double
        if clamped <= 0.80 {
            let t = clamped / 0.80
            tintAlpha = isDark ? (0.04 + t * 0.24) : (0.06 + t * 0.32)
        } else {
            let t = (clamped - 0.80) / 0.20
            let base = isDark ? 0.28 : 0.38
            tintAlpha = base + t * (1.0 - base)
        }
        return isDark ? Color(hex: 0x16171A).opacity(tintAlpha) : Color(hex: 0xF5F6F8).opacity(tintAlpha)
    }
    var drawerTopBorder: Color {
        isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.08)
    }
    var divider: Color {
        isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.07)
    }
    var cardBase: Color {
        isDark ? Color(hex: 0x1E1F22) : Color.white
    }
    var cardBaseElevated: Color {
        isDark ? Color(hex: 0x24262B) : Color(hex: 0xFDFEFF)
    }
    var cardBorder: Color {
        isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.08)
    }
    var primaryText: Color {
        isDark ? Color.white.opacity(0.92) : Color(hex: 0x181A1F)
    }
    var bodyText: Color {
        isDark ? Color.white.opacity(0.82) : Color(hex: 0x2C3038)
    }
    var secondaryText: Color {
        isDark ? Color.white.opacity(0.54) : Color(hex: 0x646B78)
    }
    var mutedText: Color {
        isDark ? Color.white.opacity(0.38) : Color(hex: 0x8B93A1)
    }
    var controlBg: Color {
        isDark ? Color.black.opacity(0.28) : Color.black.opacity(0.05)
    }
    var controlBorder: Color {
        isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.08)
    }
    var pillBg: Color {
        isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.05)
    }
    var keycapBg: Color {
        isDark ? Color.white.opacity(0.10) : Color.white.opacity(0.90)
    }
    var keycapBorder: Color {
        isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.10)
    }
    var accent: Color {
        Color(hex: 0x0A84FF)
    }
    var accentSoftBg: Color {
        Color(hex: 0x0A84FF).opacity(isDark ? 0.18 : 0.11)
    }
    var contentWellBg: Color {
        isDark ? Color.black.opacity(0.22) : Color(hex: 0xF3F5F8).opacity(0.85)
    }
    var shadowColor: Color {
        isDark ? Color.black.opacity(0.36) : Color.black.opacity(0.08)
    }
    var radialOpacity: Double { isDark ? 0.30 : 0.17 }
    var linearTopOpacity: Double { isDark ? 0.14 : 0.08 }
    var borderTintOpacity: Double { isDark ? 0.28 : 0.22 }
    var hoverBorderTintOpacity: Double { isDark ? 0.56 : 0.45 }
}

/// 小号按键帽（搜索框快捷键提示 / 底部快速粘贴提示）
private struct KeyCapBadge: View {
    let text: String
    let palette: AdaptivePanelPalette

    var body: some View {
        Text(text)
            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
            .foregroundColor(palette.secondaryText)
            .padding(.horizontal, 4.5)
            .padding(.vertical, 1.5)
            .background(palette.keycapBg)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).stroke(palette.keycapBorder, lineWidth: 0.75))
    }
}

/// 无边框面板默认不能成为 key window，导致内容无法点击、失焦隐藏失效
private final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// MARK: - 全局快捷键（Carbon RegisterEventHotKey 独占拦截：支持密码框 Secure Event Input、不穿透 ^V、无需辅助功能即可唤起）

final class HotkeyManager {
    static let shared = HotkeyManager()

    var onWake: (() -> Void)?
    var onQuickPaste: (() -> Void)?

    private static let hotKeySignature: OSType = 0x5446_484B // 'TFHK'
    private static let wakeHotKeyID: UInt32 = 1
    private static let quickPasteHotKeyID: UInt32 = 2

    private var eventHandlerRef: EventHandlerRef?
    private var wakeHotKeyRef: EventHotKeyRef?
    private var quickPasteHotKeyRef: EventHotKeyRef?
    private var carbonWakeRegistered = false
    private var carbonQuickPasteRegistered = false

    /// 仅当 Carbon 注册失败（如与系统保留键位冲突）时才降级启用 NSEvent 监听，避免重复触发
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var lastTrustedState = false

    private var cachedWakeHotkey: HotKey = .defaultWake
    private var cachedQuickPasteHotkey: HotKey = .defaultQuickPaste
    private var recordingPauseCount = 0
    private var lastWakeTriggerTime: CFTimeInterval = 0
    private var lastQuickPasteTriggerTime: CFTimeInterval = 0

    /// 检测当前配置的热键是否占用了 Command+V（供 postCommandV 注入时自动避让）
    var isUsingCommandV: Bool {
        let relevant: NSEvent.ModifierFlags = [.option, .command, .control, .shift]
        let isCmdV: (HotKey) -> Bool = { hk in
            hk.keyCode == 9 && hk.modifierFlags.intersection(.deviceIndependentFlagsMask).intersection(relevant) == .command
        }
        return isCmdV(cachedWakeHotkey) || isCmdV(cachedQuickPasteHotkey)
    }

    func start() {
        cachedWakeHotkey = HotKey.decode(UserDefaults.standard.string(forKey: SettingsKey.wakeHotkey)) ?? .defaultWake
        cachedQuickPasteHotkey = HotKey.decode(UserDefaults.standard.string(forKey: SettingsKey.quickPasteHotkey)) ?? .defaultQuickPaste
        guard recordingPauseCount == 0 else { return }

        unregisterAll()
        lastTrustedState = Permissions.isTrusted

        installCarbonHandlerIfNeeded()

        // 1. 优先使用 Carbon RegisterEventHotKey：系统级独占拦截，密码框（Secure Event Input）下同样可靠触发，且不向前台应用泄漏 ^V
        let wakeID = EventHotKeyID(signature: Self.hotKeySignature, id: Self.wakeHotKeyID)
        let wakeStatus = RegisterEventHotKey(
            UInt32(cachedWakeHotkey.keyCode),
            carbonModifiers(from: cachedWakeHotkey.modifierFlags),
            wakeID,
            GetApplicationEventTarget(),
            0,
            &wakeHotKeyRef
        )
        carbonWakeRegistered = (wakeStatus == noErr && wakeHotKeyRef != nil)

        if cachedQuickPasteHotkey != cachedWakeHotkey {
            let qpID = EventHotKeyID(signature: Self.hotKeySignature, id: Self.quickPasteHotKeyID)
            let qpStatus = RegisterEventHotKey(
                UInt32(cachedQuickPasteHotkey.keyCode),
                carbonModifiers(from: cachedQuickPasteHotkey.modifierFlags),
                qpID,
                GetApplicationEventTarget(),
                0,
                &quickPasteHotKeyRef
            )
            carbonQuickPasteRegistered = (qpStatus == noErr && quickPasteHotKeyRef != nil)
        } else {
            carbonQuickPasteRegistered = false
        }

        tfLog("HotkeyManager registered: wake=\(cachedWakeHotkey.displayString) (carbon=\(carbonWakeRegistered)), quickPaste=\(cachedQuickPasteHotkey.displayString) (carbon=\(carbonQuickPasteRegistered))", category: "HOTKEY")

        // 2. 若某快捷键 Carbon 注册失败，仅对失败项启用 NSEvent 降级兜底
        if !carbonWakeRegistered || !carbonQuickPasteRegistered {
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self = self else { return event }
                return self.handleFallback(event) ? nil : event
            }
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self = self else { return }
                _ = self.handleFallback(event)
            }
        }
    }

    /// 录制快捷键时临时暂停热键拦截，避免按原热键时被自己截走
    func pauseForRecording() {
        recordingPauseCount += 1
        if recordingPauseCount == 1 {
            unregisterAll()
        }
    }

    /// 结束录制后立即按最新配置重新注册
    func resumeAfterRecording() {
        recordingPauseCount = max(0, recordingPauseCount - 1)
        if recordingPauseCount == 0 {
            start()
        }
    }

    /// 辅助功能权限变更时按需刷新降级监听器
    func ensureRegistered() {
        let granted = Permissions.isTrusted
        if granted != lastTrustedState {
            lastTrustedState = granted
            if !carbonWakeRegistered || !carbonQuickPasteRegistered {
                start()
            }
        }
    }

    func stop() {
        recordingPauseCount = 0
        unregisterAll()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    private func unregisterAll() {
        if let ref = wakeHotKeyRef {
            UnregisterEventHotKey(ref)
            wakeHotKeyRef = nil
        }
        if let ref = quickPasteHotKeyRef {
            UnregisterEventHotKey(ref)
            quickPasteHotKeyRef = nil
        }
        carbonWakeRegistered = false
        carbonQuickPasteRegistered = false

        if let m = localMonitor { NSEvent.removeMonitor(m) }
        if let m = globalMonitor { NSEvent.removeMonitor(m) }
        localMonitor = nil
        globalMonitor = nil
    }

    private func installCarbonHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let userData = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, eventRef, userData -> OSStatus in
                guard let eventRef, let userData else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let err = GetEventParameter(
                    eventRef,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard err == noErr else { return err }
                let mgr = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                mgr.dispatchHotKey(id: hotKeyID.id)
                return noErr
            },
            1,
            &eventType,
            userData,
            &eventHandlerRef
        )
        if status != noErr {
            tfLog("InstallEventHandler failed with OSStatus=\(status)", category: "HOTKEY", level: "WARN")
        }
    }

    private func dispatchHotKey(id: UInt32) {
        let now = CACurrentMediaTime()
        if id == Self.wakeHotKeyID {
            guard now - lastWakeTriggerTime > 0.08 else { return }
            lastWakeTriggerTime = now
            DispatchQueue.main.async { self.onWake?() }
        } else if id == Self.quickPasteHotKeyID {
            guard now - lastQuickPasteTriggerTime > 0.08 else { return }
            lastQuickPasteTriggerTime = now
            DispatchQueue.main.async { self.onQuickPaste?() }
        }
    }

    private func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var mask: UInt32 = 0
        let clean = flags.intersection(.deviceIndependentFlagsMask)
        if clean.contains(.command) { mask |= UInt32(Carbon.cmdKey) }
        if clean.contains(.option)  { mask |= UInt32(Carbon.optionKey) }
        if clean.contains(.control) { mask |= UInt32(Carbon.controlKey) }
        if clean.contains(.shift)   { mask |= UInt32(Carbon.shiftKey) }
        return mask
    }

    /// 降级路径：仅处理 Carbon 注册失败的快捷键，并过滤长按自动重复事件
    private func handleFallback(_ event: NSEvent) -> Bool {
        guard !event.isARepeat else { return false }
        if !carbonWakeRegistered && matches(event, hotkey: cachedWakeHotkey) {
            dispatchHotKey(id: Self.wakeHotKeyID)
            return true
        }
        if !carbonQuickPasteRegistered && matches(event, hotkey: cachedQuickPasteHotkey) {
            dispatchHotKey(id: Self.quickPasteHotKeyID)
            return true
        }
        return false
    }

    private func matches(_ event: NSEvent, hotkey: HotKey) -> Bool {
        guard event.keyCode == hotkey.keyCode else { return false }
        let relevant: NSEvent.ModifierFlags = [.option, .command, .control, .shift]
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).intersection(relevant)
        let expected = hotkey.modifierFlags.intersection(.deviceIndependentFlagsMask).intersection(relevant)
        return flags == expected
    }
}

// MARK: - 悬浮面板控制器

final class FloatingPanelController: NSObject, NSWindowDelegate {

    static let shared = FloatingPanelController()

    var store: Store?

    private var panel: NSPanel?
    private weak var panelSlideContainer: NSView?
    private weak var panelEffectView: NSVisualEffectView?
    private weak var panelHostingView: NSView?
    private var quickLookPanel: NSPanel?
    private var previousApp: NSRunningApplication?
    private weak var previousLocalWindow: NSWindow?
    private var hasPromptedAccessibilityForPaste = false
    var onQuickLookDismissed: (() -> Void)?
    private var isPasting = false
    private var isVisible = false
    private var isHorizontalScroll = true
    private var visibilityToken: Int = 0
    private var suppressResignKeyUntil: Date = .distantPast
    private var targetScrollX: CGFloat? = nil
    private var smoothScrollTimer: Timer? = nil
    private var isMappingVerticalScroll: Bool = false
    private var lastScrollTickTime: CFTimeInterval = 0
    private weak var activeScrollView: NSScrollView? = nil
    private weak var observedScrollView: NSScrollView? = nil
    private var boundsObserver: NSObjectProtocol?
    private var docFrameObserver: NSObjectProtocol?
    private var liveScrollStartObserver: NSObjectProtocol?
    private var liveScrollEndObserver: NSObjectProtocol?
    private var isApplyingProgrammaticScroll: Bool = false
    private var isLiveScrolling: Bool = false
    private var allowScrollResetUntil: Date = .distantPast
    private var lastObservedScrollX: CGFloat = 0
    private var lastObservedDocWidth: CGFloat = 0
    private var lastUserScrollX: CGFloat = 0
    private var lastUserScrollTime: CFTimeInterval = 0
    private var wheelEventCount: Int = 0
    private var wheelMonitor: Any?
    private var keyMonitor: Any?
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?

    /// 供 SwiftUI 视图接收面板内键盘事件（方向键 / Space 预览 / ⏎ 粘贴 / ⌘1~9 快速粘贴）
    var onPanelKeyEvent: ((NSEvent) -> Bool)?

    private func currentScreenFrame() -> NSRect {
        let mouseLoc = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(mouseLoc) }) {
            return screen.frame
        }
        return NSScreen.main?.frame ?? NSScreen.screens.first?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    }

    /// 面板高度：48 顶栏 + 316 卡片区（288 固定高 + 28 上下留白）+ 36 底栏 = 400
    private var panelHeight: CGFloat { 404 }

    // MARK: 显隐

    func toggle() {
        let actuallyShown = isVisible && (panel?.isVisible ?? false) && (panel?.alphaValue ?? 0) > 0.05
        if actuallyShown {
            hide()
        } else {
            // 中断任何残留的隐藏动画或过渡态，确保单次按键稳定唤出
            isVisible = false
            panelSlideContainer?.layer?.removeAllAnimations()
            show()
        }
    }

    func show(fromMenuBar: Bool = false) {
        if isVisible && (panel?.isVisible ?? false) {
            panel?.orderFrontRegardless()
            panel?.makeKeyAndOrderFront(nil)
            return
        }
        let front = NSWorkspace.shared.frontmostApplication
        if front?.bundleIdentifier == Bundle.main.bundleIdentifier {
            previousApp = nil
            if let key = NSApp.keyWindow, key !== panel, key !== quickLookPanel {
                previousLocalWindow = key
            } else {
                previousLocalWindow = MainWindowManager.shared.findLiveMainWindow()
            }
        } else {
            previousApp = front
            previousLocalWindow = nil
        }
        ensurePanel()
        syncBackgroundOpacityFromDefaults()
        visibilityToken += 1
        let token = visibilityToken
        suppressResignKeyUntil = Date().addingTimeInterval(fromMenuBar ? 0.45 : 0.22)
        isPasting = false
        isVisible = true
        panel?.ignoresMouseEvents = false
        startMonitors()

        // 纯 GPU 合成原地展开：窗口尺寸全程固定为完整高度，避免 WindowServer 重分配 Backing Store 造成 1~2 帧停顿；
        // 外层 clipContainer 固定在当前屏幕底边（masksToBounds = true），仅对内部图层做 translateY + opacity GPU 动画，
        // 上下双屏模式下 100% 不越界到下方屏幕且 60/120Hz 零卡顿。
        let screen = currentScreenFrame()
        let targetH = panelHeight
        let targetFrame = NSRect(x: screen.minX, y: screen.minY, width: screen.width, height: targetH)
        if let p = panel, p.frame != targetFrame {
            p.setFrame(targetFrame, display: false)
        }
        panel?.alphaValue = 1
        if let slideLayer = panelSlideContainer?.layer {
            slideLayer.removeAllAnimations()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            slideLayer.transform = CATransform3DMakeTranslation(0, -targetH, 0)
            slideLayer.opacity = 0
            CATransaction.commit()
        }
        // 不激活整个 app：只让面板前置并成为 key window，主窗口保持原位不被带到前台
        panel?.orderFrontRegardless()
        panel?.makeKeyAndOrderFront(nil)
        if let slideLayer = panelSlideContainer?.layer {
            let posAnim = CABasicAnimation(keyPath: "transform.translation.y")
            posAnim.fromValue = -targetH
            posAnim.toValue = 0
            posAnim.duration = 0.20
            posAnim.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)

            let opAnim = CABasicAnimation(keyPath: "opacity")
            opAnim.fromValue = 0.0
            opAnim.toValue = 1.0
            opAnim.duration = 0.16
            opAnim.timingFunction = CAMediaTimingFunction(name: .easeOut)

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            slideLayer.transform = CATransform3DIdentity
            slideLayer.opacity = 1
            CATransaction.commit()
            slideLayer.add(posAnim, forKey: "tfShowSlide")
            slideLayer.add(opAnim, forKey: "tfShowOpacity")
        }
        if fromMenuBar {
            // 顶栏菜单收起后补一次焦点聚焦，确保方向键 / Space / ⌘F / Esc 立即可用
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
                guard let self, self.visibilityToken == token, self.isVisible else { return }
                self.panel?.orderFrontRegardless()
                self.panel?.makeKeyAndOrderFront(nil)
            }
        }
    }

    func hide(restoreFocus: Bool = true, immediate: Bool = false) {
        guard isVisible else { return }
        isVisible = false
        visibilityToken += 1
        let token = visibilityToken
        stopMonitors()
        closeQuickLook(returnFocusToDrawer: false)
        guard let panel else { return }
        panel.ignoresMouseEvents = true
        if immediate {
            // 粘贴前立即移出面板，避免 macOS 12 Monterey 上淡出动画期间面板拦截目标应用焦点与 Cmd+V
            panel.orderOut(nil)
            panel.alphaValue = 1
        } else {
            let targetH = panelHeight
            if let slideLayer = panelSlideContainer?.layer {
                slideLayer.removeAllAnimations()
                CATransaction.begin()
                CATransaction.setCompletionBlock { [weak self] in
                    guard let self, self.visibilityToken == token, !self.isVisible else { return }
                    panel.orderOut(nil)
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    slideLayer.transform = CATransform3DIdentity
                    slideLayer.opacity = 1
                    CATransaction.commit()
                }
                let posAnim = CABasicAnimation(keyPath: "transform.translation.y")
                posAnim.fromValue = 0
                posAnim.toValue = -targetH
                posAnim.duration = 0.14
                posAnim.timingFunction = CAMediaTimingFunction(name: .easeIn)

                let opAnim = CABasicAnimation(keyPath: "opacity")
                opAnim.fromValue = 1.0
                opAnim.toValue = 0.0
                opAnim.duration = 0.13
                opAnim.timingFunction = CAMediaTimingFunction(name: .easeIn)

                CATransaction.setDisableActions(true)
                slideLayer.transform = CATransform3DMakeTranslation(0, -targetH, 0)
                slideLayer.opacity = 0
                slideLayer.add(posAnim, forKey: "tfHideSlide")
                slideLayer.add(opAnim, forKey: "tfHideOpacity")
                CATransaction.commit()
            } else {
                panel.orderOut(nil)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
                guard let self, self.visibilityToken == token, !self.isVisible else { return }
                panel.orderOut(nil)
            }
        }
        if restoreFocus, !isPasting { restorePreviousApp() }
    }

    func windowDidResignKey(_ notification: Notification) {
        // 唤出初期保护期（防止顶栏菜单收起触发的瞬时失焦立刻关闭抽屉）
        if Date() < suppressResignKeyUntil { return }
        // 延迟一拍检查当前焦点窗口：若焦点在剪贴板抽屉与独立 Quick Look 预览窗之间切换，不隐藏抽屉
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isVisible, !self.isPasting else { return }
            if Date() < self.suppressResignKeyUntil { return }
            if let panel = self.panel, !(panel.attachedSheet == nil && (panel.childWindows ?? []).isEmpty) { return }
            if let key = NSApp.keyWindow,
               (key === self.panel || key === self.quickLookPanel) {
                return
            }
            self.hide()
        }
    }

    private func restorePreviousApp() {
        guard let app = previousApp, app.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
        app.activate(options: [.activateIgnoringOtherApps])
    }

    // MARK: 横向滚轮映射与面板键盘导航

    func setHorizontalScroll(_ flag: Bool) {
        isHorizontalScroll = flag
    }

    /// 聚焦剪贴板搜索框时激活宿主应用输入上下文，避免 macOS 非激活面板下中文输入法候选条变空白
    func activateForSearchInput() {
        guard isVisible else { return }
        suppressResignKeyUntil = Date().addingTimeInterval(0.25)
        NSApp.activate(ignoringOtherApps: true)
        panel?.orderFrontRegardless()
        panel?.makeKeyAndOrderFront(nil)
    }

    /// 打开卡片标签管理气泡等含 TextField 的 Popover 时，激活应用输入上下文，
    /// 确保在 .nonactivatingPanel 模式下输入框可正常聚焦、打字及使用中文输入法（不抢走 Popover 自身焦点）
    func activateForPopoverInput() {
        guard isVisible else { return }
        suppressResignKeyUntil = Date().addingTimeInterval(0.35)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func isPointInsidePanelOrQuickLook(_ screenPoint: NSPoint) -> Bool {
        if let p = panel, p.isVisible {
            if p.frame.contains(screenPoint) { return true }
            if let children = p.childWindows, children.contains(where: { $0.isVisible && $0.frame.contains(screenPoint) }) {
                return true
            }
        }
        if let q = quickLookPanel, q.isVisible {
            if q.frame.contains(screenPoint) { return true }
            if let children = q.childWindows, children.contains(where: { $0.isVisible && $0.frame.contains(screenPoint) }) {
                return true
            }
        }
        return false
    }

    private func isPanelOwnedWindow(_ win: NSWindow?) -> Bool {
        guard let win else { return false }
        if win === panel || win === quickLookPanel { return true }
        if let children = panel?.childWindows, children.contains(where: { $0 === win }) { return true }
        let cls = NSStringFromClass(type(of: win))
        if cls.contains("Popover") || cls.contains("Menu") || cls.contains("StatusBar") || cls.contains("Candidate") {
            return true
        }
        return false
    }

    private func startMonitors() {
        stopMonitors()
        attachScrollDiagnosticsIfNeeded()
        wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, self.isVisible, self.isHorizontalScroll, event.window === self.panel else { return event }
            self.attachScrollDiagnosticsIfNeeded()
            let dy = abs(event.scrollingDeltaY)
            let dx = abs(event.scrollingDeltaX)
            self.wheelEventCount += 1

            let isPhaseBoundary = (event.phase == .began || event.phase == .ended || event.phase == .cancelled ||
                                   event.momentumPhase == .began || event.momentumPhase == .ended || event.momentumPhase == .cancelled)
            if isPhaseBoundary || self.wheelEventCount % 25 == 1 {
                let curX = self.observedScrollView?.contentView.bounds.origin.x ?? -1
                let docW = self.observedScrollView?.documentView?.frame.width ?? -1
                tfLog("WHEEL #\(self.wheelEventCount) dx=\(String(format: "%.1f", event.scrollingDeltaX)) dy=\(String(format: "%.1f", event.scrollingDeltaY)) precise=\(event.hasPreciseScrollingDeltas) phase=\(event.phase.rawValue) mom=\(event.momentumPhase.rawValue) curX=\(Int(curX)) docW=\(Int(docW)) mappingV=\(self.isMappingVerticalScroll)", category: "SCROLL")
            }

            // 明确的横向手势（如双指左右滑或横向滚轮）：也走统一的可控滚动路径，记录用户滚动位置
            if dx > 0.01 && dx > dy {
                self.isMappingVerticalScroll = false
                self.stopSmoothScroll()
                self.lastUserScrollTime = CACurrentMediaTime()
                if let cur = self.observedScrollView?.contentView.bounds.origin.x {
                    self.lastUserScrollX = cur
                }
                return event
            }

            // 纵向滚轮/手势映射为横向滚动：全程拦截（含松手时的 .ended/.cancelled 阶段），
            // 避免孤立的 .ended 事件漏给 NSScrollView 触发弹性回弹复位
            if dy > 0.01 {
                self.isMappingVerticalScroll = true
                self.scrollHorizontal(with: event)
                return nil
            }

            if self.isMappingVerticalScroll {
                if event.phase == .ended || event.phase == .cancelled ||
                   event.momentumPhase == .ended || event.momentumPhase == .cancelled {
                    self.isMappingVerticalScroll = false
                }
                return nil
            }
            return event
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible,
                  (event.window === self.panel || event.window === self.quickLookPanel) else { return event }
            if let handler = self.onPanelKeyEvent, handler(event) {
                return nil
            }
            return event
        }
        // 全局点击监听：通过 Menubar 或后台模式唤出后，点击桌面或其他应用窗口可立即收回面板
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, self.isVisible, !self.isPasting else { return }
            if Date() < self.suppressResignKeyUntil { return }
            if !self.isPointInsidePanelOrQuickLook(NSEvent.mouseLocation) {
                DispatchQueue.main.async { [weak self] in
                    self?.hide(restoreFocus: false)
                }
            }
        }
        // 本地点击监听：点击本应用其他窗口（如主编辑器窗口）时也立即收回剪贴板面板
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, self.isVisible, !self.isPasting else { return event }
            if Date() < self.suppressResignKeyUntil { return event }
            if !self.isPanelOwnedWindow(event.window) && !self.isPointInsidePanelOrQuickLook(NSEvent.mouseLocation) {
                self.hide(restoreFocus: false)
            }
            return event
        }
    }

    func allowIntentionalScrollReset(duration: TimeInterval = 0.35) {
        allowScrollResetUntil = Date().addingTimeInterval(duration)
        lastUserScrollX = 0
        lastObservedScrollX = 0
    }

    private func detachScrollDiagnostics() {
        let nc = NotificationCenter.default
        if let o = boundsObserver { nc.removeObserver(o); boundsObserver = nil }
        if let o = docFrameObserver { nc.removeObserver(o); docFrameObserver = nil }
        if let o = liveScrollStartObserver { nc.removeObserver(o); liveScrollStartObserver = nil }
        if let o = liveScrollEndObserver { nc.removeObserver(o); liveScrollEndObserver = nil }
        observedScrollView = nil
    }

    /// 绑定底层 NSScrollView 诊断监听与非预期回弹拦截器
    func attachScrollDiagnosticsIfNeeded() {
        guard let panel, let scroll = firstScrollView(in: panel.contentView) else { return }
        if observedScrollView === scroll { return }
        detachScrollDiagnostics()
        observedScrollView = scroll
        scroll.horizontalScrollElasticity = .none
        let clip = scroll.contentView
        clip.postsBoundsChangedNotifications = true
        lastObservedScrollX = clip.bounds.origin.x
        lastObservedDocWidth = scroll.documentView?.frame.width ?? 0
        tfLog("attachScrollDiagnostics: class=\(NSStringFromClass(type(of: scroll))) clipW=\(Int(clip.bounds.width)) docW=\(Int(lastObservedDocWidth)) curX=\(Int(lastObservedScrollX))", category: "SCROLL")

        let nc = NotificationCenter.default
        boundsObserver = nc.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self, weak scroll] _ in
            guard let self, let scroll else { return }
            self.handleClipBoundsChanged(in: scroll)
        }
        if let docView = scroll.documentView {
            docView.postsFrameChangedNotifications = true
            docFrameObserver = nc.addObserver(forName: NSView.frameDidChangeNotification, object: docView, queue: .main) { [weak self, weak scroll] _ in
                guard let self, let scroll else { return }
                let newW = scroll.documentView?.frame.width ?? 0
                if abs(newW - self.lastObservedDocWidth) > 2 {
                    tfLog("DOC-FRAME-CHANGE: docW \(Int(self.lastObservedDocWidth)) -> \(Int(newW)), curX=\(Int(scroll.contentView.bounds.origin.x)), loadedClips=\(self.store?.clips.count ?? -1)", category: "SCROLL")
                    self.lastObservedDocWidth = newW
                }
            }
        }
        liveScrollStartObserver = nc.addObserver(forName: NSScrollView.willStartLiveScrollNotification, object: scroll, queue: .main) { [weak self, weak scroll] _ in
            guard let self, let scroll else { return }
            self.isLiveScrolling = true
            self.lastUserScrollTime = CACurrentMediaTime()
            tfLog("LIVE-SCROLL-START: curX=\(Int(scroll.contentView.bounds.origin.x)) docW=\(Int(scroll.documentView?.frame.width ?? 0))", category: "SCROLL")
        }
        liveScrollEndObserver = nc.addObserver(forName: NSScrollView.didEndLiveScrollNotification, object: scroll, queue: .main) { [weak self, weak scroll] _ in
            guard let self, let scroll else { return }
            self.isLiveScrolling = false
            self.lastUserScrollTime = CACurrentMediaTime()
            let endX = scroll.contentView.bounds.origin.x
            tfLog("LIVE-SCROLL-END: curX=\(Int(endX)) lastUserX=\(Int(self.lastUserScrollX)) docW=\(Int(scroll.documentView?.frame.width ?? 0))", category: "SCROLL")
        }
    }

    private func handleClipBoundsChanged(in scroll: NSScrollView) {
        let clip = scroll.contentView
        let newX = clip.bounds.origin.x
        let docW = scroll.documentView?.frame.width ?? 0
        let maxX = max(0, docW - clip.bounds.width)
        let prevX = lastObservedScrollX

        if isApplyingProgrammaticScroll {
            lastObservedScrollX = newX
            lastUserScrollX = newX
            lastUserScrollTime = CACurrentMediaTime()
            return
        }

        let jump = abs(newX - prevX)
        let now = CACurrentMediaTime()
        let recentlyScrolled = (now - lastUserScrollTime) < 1.2
        let allowedReset = Date() < allowScrollResetUntil

        // 捕获非预期大幅回弹（例如滚动很远后松手被 SwiftUI/AppKit 瞬间拉回起点或跳回数百 pt）
        if !allowedReset && jump > 350 && prevX > 350 && newX < prevX - 350 && recentlyScrolled {
            let stack = Thread.callStackSymbols.prefix(10).joined(separator: " | ")
            tfLog("SCROLL-SNAPBACK-BLOCKED! prevX=\(Int(prevX)) -> jumpedTo=\(Int(newX)) (restoring to \(Int(prevX))) docW=\(Int(docW)) maxX=\(Int(maxX)) live=\(isLiveScrolling) stack=[\(stack)]", category: "SCROLL", level: "WARN")
            let restoreX = min(prevX, maxX)
            applyScrollOriginX(restoreX, in: scroll)
            return
        }

        if jump > 260 {
            let stack = Thread.callStackSymbols.prefix(8).joined(separator: " | ")
            tfLog("SCROLL-JUMP: \(Int(prevX)) -> \(Int(newX)) docW=\(Int(docW)) maxX=\(Int(maxX)) live=\(isLiveScrolling) allowedReset=\(allowedReset) stack=[\(stack)]", category: "SCROLL")
        }

        lastObservedScrollX = newX
        if isLiveScrolling || abs(newX - prevX) <= 260 {
            lastUserScrollX = newX
            lastUserScrollTime = now
        }

        // 当用户滚动至距右边缘 2.5 张卡片以内时，主动触发 SQLite 下一页分页加载
        if maxX > 0 && newX >= maxX - 800, let store = store {
            if store.clips.count < store.totalClipCount && !store.isLoadingMoreClips {
                store.loadMoreClips()
            }
        }
    }

    private func stopMonitors() {
        if let m = wheelMonitor { NSEvent.removeMonitor(m) }
        if let k = keyMonitor { NSEvent.removeMonitor(k) }
        if let g = globalClickMonitor { NSEvent.removeMonitor(g) }
        if let l = localClickMonitor { NSEvent.removeMonitor(l) }
        wheelMonitor = nil
        keyMonitor = nil
        globalClickMonitor = nil
        localClickMonitor = nil
        isMappingVerticalScroll = false
        detachScrollDiagnostics()
        stopSmoothScroll()
    }

    private func stopSmoothScroll() {
        smoothScrollTimer?.invalidate()
        smoothScrollTimer = nil
        targetScrollX = nil
        activeScrollView = nil
    }

    private func applyScrollOriginX(_ x: CGFloat, in scroll: NSScrollView) {
        if scroll.horizontalScrollElasticity != .none {
            scroll.horizontalScrollElasticity = .none
        }
        let clip = scroll.contentView
        let docWidth = scroll.documentView?.frame.width ?? 0
        let maxX = max(0, docWidth - clip.bounds.width)
        let clampedX = min(max(0, x.rounded()), maxX)
        isApplyingProgrammaticScroll = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        clip.scroll(to: NSPoint(x: clampedX, y: clip.bounds.origin.y))
        scroll.reflectScrolledClipView(clip)
        CATransaction.commit()
        isApplyingProgrammaticScroll = false
        lastObservedScrollX = clampedX
        lastUserScrollX = clampedX
        lastUserScrollTime = CACurrentMediaTime()
    }

    private func scrollHorizontal(with event: NSEvent) {
        guard let panel,
              let scroll = firstScrollView(in: panel.contentView) else { return }
        let clip = scroll.contentView
        let docWidth = scroll.documentView?.frame.width ?? 0
        let maxX = max(0, docWidth - clip.bounds.width)
        guard maxX > 0 else { return }

        // 触控板 / 顺滑滚轮：按像素实时映射横向位移，卡片随手指平滑跟手移动
        if event.hasPreciseScrollingDeltas {
            stopSmoothScroll()
            let nextX = min(max(0, clip.bounds.origin.x - event.scrollingDeltaY * 1.4), maxX)
            applyScrollOriginX(nextX, in: scroll)
            return
        }

        // 机械滚轮：改用逐帧插值驱动真实 bounds.origin，严禁使用 clip.animator() 避免
        // Core Animation 表现层与 SwiftUI LazyHStack 模型层脱节导致的重影/残影
        let step = max(1, store?.wheelStep ?? 1)
        let currentCardWidth = CGFloat(store?.cardWidth ?? ClipboardCardLayout.defaultWidth)
        let blockWidth = currentCardWidth + horizontalCardSpacing
        let direction: CGFloat = event.scrollingDeltaY < 0 ? 1 : -1

        let baseX = targetScrollX ?? clip.bounds.origin.x
        let nextTarget = min(max(0, baseX + direction * CGFloat(step) * blockWidth), maxX)
        targetScrollX = nextTarget
        activeScrollView = scroll

        if smoothScrollTimer == nil {
            lastScrollTickTime = CACurrentMediaTime()
            let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
                self?.tickSmoothScroll()
            }
            RunLoop.main.add(timer, forMode: .common)
            smoothScrollTimer = timer
        }
    }

    private func tickSmoothScroll() {
        guard isVisible,
              let scroll = activeScrollView,
              let targetX = targetScrollX else {
            stopSmoothScroll()
            return
        }

        let clip = scroll.contentView
        let docWidth = scroll.documentView?.frame.width ?? 0
        let maxX = max(0, docWidth - clip.bounds.width)
        let clampedTarget = min(max(0, targetX), maxX)

        let now = CACurrentMediaTime()
        let dt = min(1.0 / 30.0, max(1.0 / 240.0, now - lastScrollTickTime))
        lastScrollTickTime = now

        let currentX = clip.bounds.origin.x
        let delta = clampedTarget - currentX
        if abs(delta) <= 0.75 {
            applyScrollOriginX(clampedTarget, in: scroll)
            stopSmoothScroll()
            return
        }

        // 临界平滑插值（时间无关，60Hz/120Hz 屏幕手感一致，约 160ms 利落收敛）
        let factor = CGFloat(1.0 - exp(-dt * 20.0))
        let nextX = currentX + delta * factor
        applyScrollOriginX(nextX, in: scroll)
    }

    private func firstScrollView(in view: NSView?) -> NSScrollView? {
        guard let view else { return nil }
        if let scroll = view as? NSScrollView { return scroll }
        for sub in view.subviews {
            if let found = firstScrollView(in: sub) { return found }
        }
        return nil
    }

    private func ensurePanel() {
        guard panel == nil else { return }
        let size = NSSize(width: currentScreenFrame().width, height: panelHeight)
        let window = KeyablePanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.level = NSWindow.Level(rawValue: 21)
        window.hasShadow = true
        window.isMovable = false
        window.hidesOnDeactivate = false
        window.becomesKeyOnlyIfNeeded = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.delegate = self
        window.title = "TraceFlow 剪贴板"

        // 外层裁剪容器：固定贴合当前屏幕底边，masksToBounds = true 保证内部滑入图层绝不越界到下方屏幕
        let clipContainer = NSView(frame: NSRect(origin: .zero, size: size))
        clipContainer.wantsLayer = true
        clipContainer.layer?.backgroundColor = .clear
        clipContainer.layer?.masksToBounds = true

        // 内部滑动容器：承载圆角、原生毛玻璃与 SwiftUI 内容，仅对该图层做 GPU 位移与淡入动画
        let slideContainer = NSView(frame: clipContainer.bounds)
        slideContainer.autoresizingMask = [.width, .height]
        slideContainer.wantsLayer = true
        slideContainer.layer?.backgroundColor = .clear
        slideContainer.layer?.cornerRadius = 16
        slideContainer.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        slideContainer.layer?.masksToBounds = true

        let effect = NSVisualEffectView(frame: slideContainer.bounds)
        effect.autoresizingMask = [.width, .height]
        // .hudWindow 材质在 macOS 亮色与暗色模式下均呈现通透且层次分明的原生毛玻璃质感
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        slideContainer.addSubview(effect)
        panelEffectView = effect

        let root = FloatingPanelView(controller: self, store: store ?? Store())
        let hosting = NSHostingController(rootView: root)
        hosting.view.frame = slideContainer.bounds
        hosting.view.autoresizingMask = [.width, .height]
        hosting.view.wantsLayer = true
        hosting.view.layer?.backgroundColor = .clear
        slideContainer.addSubview(hosting.view)
        panelHostingView = hosting.view

        clipContainer.addSubview(slideContainer)
        panelSlideContainer = slideContainer
        window.contentView = clipContainer
        panel = window
        syncBackgroundOpacityFromDefaults()
    }

    func syncBackgroundOpacityFromDefaults() {
        let defaults = UserDefaults.standard
        let percent: Int = defaults.object(forKey: SettingsKey.panelBackgroundOpacity) == nil
            ? 75
            : defaults.integer(forKey: SettingsKey.panelBackgroundOpacity)
        updateBackgroundOpacity(percent)
    }

    /// 根据设置中的背景不透明度（0% 透明 ~ 100% 不透明）同步底层毛玻璃可见度，确保文字与卡片始终清晰
    func updateBackgroundOpacity(_ percent: Int) {
        let clamped = min(max(percent, 0), 100)
        guard let effect = panelEffectView else { return }
        if clamped >= 100 {
            // 100% 完全不透明时关闭毛玻璃合成
            effect.alphaValue = 0
            effect.isHidden = true
        } else {
            // 0%~99% 全程启用原生毛玻璃，通过上层轻染色透明度平滑控制通透程度
            effect.isHidden = false
            effect.alphaValue = 1.0
        }
    }

    // MARK: 独立悬浮 Quick Look 预览窗（不以 .sheet 挂载，绝不抬高底部剪贴板抽屉）

    func showQuickLook<Content: View>(rootView: Content) {
        let qlWidth: CGFloat = 680
        let qlHeight: CGFloat = 500
        let screen = currentScreenFrame()
        let visible = NSScreen.screens.first(where: { $0.frame == screen })?.visibleFrame ?? screen

        let originX = (screen.minX + (screen.width - qlWidth) / 2).rounded()
        // 底部居中悬浮展示（距屏幕底边 16pt，层级高于剪贴板抽屉且不抬高抽屉本身）
        let maxY = visible.maxY - qlHeight - 12
        let originY = max(screen.minY + 12, min(screen.minY + 16, maxY)).rounded()
        let frame = NSRect(x: originX, y: originY, width: qlWidth, height: qlHeight)

        suppressResignKeyUntil = Date().addingTimeInterval(0.25)

        let hosting = NSHostingController(rootView: AnyView(rootView))
        if let existing = quickLookPanel {
            existing.contentViewController = hosting
            existing.setFrame(frame, display: true)
            existing.orderFrontRegardless()
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let win = KeyablePanel(
            contentRect: frame,
            styleMask: [.borderless, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        win.isOpaque = false
        win.backgroundColor = .clear
        win.level = NSWindow.Level(rawValue: 22)
        win.hasShadow = true
        win.isMovableByWindowBackground = true
        win.hidesOnDeactivate = false
        win.becomesKeyOnlyIfNeeded = false
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        win.delegate = self
        win.title = "快速预览"
        win.contentViewController = hosting
        quickLookPanel = win

        win.orderFrontRegardless()
        win.makeKeyAndOrderFront(nil)
    }

    func closeQuickLook(returnFocusToDrawer: Bool = true) {
        guard let win = quickLookPanel else { return }
        suppressResignKeyUntil = Date().addingTimeInterval(0.20)
        win.orderOut(nil)
        win.contentViewController = nil
        quickLookPanel = nil
        if returnFocusToDrawer, isVisible {
            panel?.orderFrontRegardless()
            panel?.makeKeyAndOrderFront(nil)
        }
        onQuickLookDismissed?()
    }

    func attach(store: Store) {
        self.store = store
        if let host = panelHostingView as? NSHostingView<FloatingPanelView> {
            host.rootView = FloatingPanelView(controller: self, store: store)
        }
    }

    // MARK: 选中即粘贴到上一个窗口（兼容外部应用与 TraceFlow 自身编辑器）

    func paste(_ item: ClipItem, plainTextOnly: Bool = false) {
        guard !isPasting else { return }
        isPasting = true
        if plainTextOnly {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(ClipTextSanitizer.stripBracketedPaste(item.plain), forType: .string)
        } else {
            writeToPasteboard(item)
        }
        NotificationCenter.default.post(name: ClipboardMonitor.didWriteSelfPasteboardNotification, object: nil)

        let targetApp = previousApp
        let localWindow = previousLocalWindow
        // 立刻移出悬浮面板，确保焦点无阻塞切回原窗口
        hide(restoreFocus: false, immediate: true)

        // 1. 粘贴回 TraceFlow 自身编辑窗口（无需辅助功能权限）
        if targetApp == nil || targetApp?.bundleIdentifier == Bundle.main.bundleIdentifier {
            if let win = localWindow ?? MainWindowManager.shared.findLiveMainWindow() {
                NSApp.activate(ignoringOtherApps: true)
                win.makeKeyAndOrderFront(nil)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
                NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil)
                self?.isPasting = false
            }
            return
        }

        // 2. 粘贴回外部应用：先激活并等待该应用成为前台，再注入完整 Cmd+V 按键序列
        if let target = targetApp {
            target.activate(options: [.activateIgnoringOtherApps])
            waitForFrontmost(target, retriesLeft: 12) { [weak self] in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    self?.postCommandV {
                        self?.isPasting = false
                    }
                }
            }
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                self?.postCommandV {
                    self?.isPasting = false
                }
            }
        }
    }

    private func waitForFrontmost(_ target: NSRunningApplication, retriesLeft: Int, completion: @escaping () -> Void) {
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier || retriesLeft <= 0 {
            completion()
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) { [weak self] in
            self?.waitForFrontmost(target, retriesLeft: retriesLeft - 1, completion: completion)
        }
    }

    /// 快速纯文本粘贴：取最近一条剪贴板记录，以纯文本形式粘贴回当前应用（不打开面板）
    func quickPastePlainText() {
        guard let item = store?.clips.first else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(ClipTextSanitizer.stripBracketedPaste(item.plain), forType: .string)
        NotificationCenter.default.post(name: ClipboardMonitor.didWriteSelfPasteboardNotification, object: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            self?.postCommandV()
        }
    }

    private func postCommandV(completion: (() -> Void)? = nil) {
        guard Permissions.isTrusted else {
            tfLog("辅助功能未授权，跳过 Cmd+V 注入（内容已写入剪贴板，可手动 ⌘V）")
            if !hasPromptedAccessibilityForPaste {
                hasPromptedAccessibilityForPaste = true
                Permissions.requestPrompt()
            }
            completion?()
            return
        }
        // 若用户将唤醒热键设为了 Cmd+V，注入合成 Cmd+V 前临时暂停注册，避免自拦截
        let needSuspendHotKey = HotkeyManager.shared.isUsingCommandV
        if needSuspendHotKey {
            HotkeyManager.shared.pauseForRecording()
        }
        // macOS 12 Monterey (Intel) 兼容：使用 combinedSessionState 并显式发送 Command + V 完整按下/抬起序列
        let source = CGEventSource(stateID: .combinedSessionState) ?? CGEventSource(stateID: .hidSystemState)
        let commandKeyCode = CGKeyCode(55) // kVK_Command
        let vKeyCode = CGKeyCode(9)        // kVK_ANSI_V

        let cmdDown = CGEvent(keyboardEventSource: source, virtualKey: commandKeyCode, keyDown: true)
        cmdDown?.flags = .maskCommand
        let vDown = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true)
        vDown?.flags = .maskCommand

        cmdDown?.post(tap: .cghidEventTap)
        vDown?.post(tap: .cghidEventTap)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.018) {
            let vUp = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false)
            vUp?.flags = .maskCommand
            let cmdUp = CGEvent(keyboardEventSource: source, virtualKey: commandKeyCode, keyDown: false)
            cmdUp?.flags = []

            vUp?.post(tap: .cghidEventTap)
            cmdUp?.post(tap: .cghidEventTap)
            if needSuspendHotKey {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
                    HotkeyManager.shared.resumeAfterRecording()
                }
            }
            completion?()
        }
    }

    private func writeToPasteboard(_ item: ClipItem) {
        let pb = NSPasteboard.general
        pb.clearContents()

        switch item.kind {
        case .file:
            if let url = store?.resolvedURL(for: item) {
                pb.writeObjects([url as NSURL])
            } else if let path = item.primaryPath {
                pb.setString(path, forType: .string)
            } else {
                pb.setString(ClipTextSanitizer.stripBracketedPaste(item.plain), forType: .string)
            }
        case .image:
            if let name = item.mediaFile,
               let data = try? Data(contentsOf: AppPaths.mediaURL(name)) {
                let type: NSPasteboard.PasteboardType = name.lowercased().hasSuffix(".jpg") ? .tiff : .png
                if type == .tiff, let img = NSImage(data: data), let tiff = img.tiffRepresentation {
                    pb.setData(tiff, forType: .tiff)
                } else {
                    pb.setData(data, forType: .png)
                }
            } else {
                pb.setString(ClipTextSanitizer.stripBracketedPaste(item.plain), forType: .string)
            }
        case .richText, .html:
            let type: NSPasteboard.PasteboardType = item.kind == .richText ? .rtf : .html
            if let name = item.mediaFile,
               let data = try? Data(contentsOf: AppPaths.mediaURL(name)) {
                pb.setData(data, forType: type)
            }
            pb.setString(ClipTextSanitizer.stripBracketedPaste(item.plain), forType: .string)
        default:
            pb.setString(ClipTextSanitizer.stripBracketedPaste(item.plain), forType: .string)
        }
    }
}

// MARK: - 悬浮面板主视图（100% 全宽 · 亮/暗自适应）

struct FloatingPanelView: View {
    let controller: FloatingPanelController
    @ObservedObject var store: Store
    @Environment(\.colorScheme) private var systemScheme

    @AppStorage("tf.panel.isHorizontal") private var isHorizontal = true
    @AppStorage(SettingsKey.panelAppearance) private var appearanceRaw = PanelAppearanceMode.auto.rawValue
    @AppStorage(SettingsKey.panelFollowGlobalTheme) private var followGlobalTheme = true
    @AppStorage(SettingsKey.panelBackgroundOpacity) private var backgroundOpacityPercent = 75

    @State private var query = ""
    @State private var selectedFilterTags: Set<String> = []
    @State private var selectedFilterApps: Set<String> = []
    @State private var showTagFilterPopover = false
    @State private var dbSearchResults: [ClipItem] = []
    @State private var searchWorkItem: DispatchWorkItem?
    @State private var selectedID: String?
    @State private var keyboardScrollToken: Int = 0
    @State private var quickLookItem: ClipItem?
    @FocusState private var searchFocused: Bool

    private var currentCardWidth: CGFloat {
        CGFloat(ClipboardCardLayout.clamp(store.cardWidth))
    }

    private var appearanceMode: PanelAppearanceMode {
        PanelAppearanceMode(rawValue: appearanceRaw) ?? .auto
    }

    private var effectiveColorScheme: ColorScheme {
        if followGlobalTheme {
            switch store.appThemeMode {
            case .light: return .light
            case .dark: return .dark
            case .system: return systemScheme
            }
        }
        switch appearanceMode {
        case .light: return .light
        case .dark: return .dark
        case .auto: return systemScheme
        }
    }

    private var effectiveDark: Bool {
        if followGlobalTheme {
            switch store.appThemeMode {
            case .system: return systemScheme == .dark
            case .light: return false
            case .dark: return true
            }
        }
        switch appearanceMode {
        case .auto: return systemScheme == .dark
        case .light: return false
        case .dark: return true
        }
    }

    private var appearanceButtonLabel: String {
        followGlobalTheme ? "跟随全局" : appearanceMode.label
    }

    private var appearanceButtonSymbol: String {
        followGlobalTheme ? store.appThemeMode.symbol : appearanceMode.symbol
    }

    private var palette: AdaptivePanelPalette {
        AdaptivePanelPalette(isDark: effectiveDark,
                             backgroundOpacity: Double(min(max(backgroundOpacityPercent, 0), 100)) / 100.0)
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var activeFilterCount: Int {
        selectedFilterTags.count + selectedFilterApps.count
    }

    private var hasActiveFilter: Bool {
        !trimmedQuery.isEmpty || activeFilterCount > 0
    }

    private var items: [ClipItem] {
        if !hasActiveFilter {
            return store.clips
        }
        return dbSearchResults
    }

    private var headerCountText: String {
        let total = max(store.totalClipCount, items.count)
        if !hasActiveFilter {
            if items.count < total {
                return "已加载 \(items.count) / \(total) 条"
            }
            return "\(total) 条"
        }
        return "匹配 \(items.count) / \(total) 条"
    }

    private func runDatabaseSearch() {
        searchWorkItem?.cancel()
        let keyword = trimmedQuery
        let tags = selectedFilterTags
        let apps = selectedFilterApps
        guard !keyword.isEmpty || !tags.isEmpty || !apps.isEmpty else {
            dbSearchResults = []
            if let sel = selectedID, !store.clips.contains(where: { $0.id == sel }) {
                selectedID = store.clips.first?.id
            } else if selectedID == nil {
                selectedID = store.clips.first?.id
            }
            return
        }
        let work = DispatchWorkItem {
            let results = store.db.searchClips(query: keyword, tags: tags, sourceApps: apps, limit: 200)
            DispatchQueue.main.async {
                guard trimmedQuery == keyword && selectedFilterTags == tags && selectedFilterApps == apps else { return }
                dbSearchResults = results
                if let sel = selectedID, !results.contains(where: { $0.id == sel }) {
                    selectedID = results.first?.id
                } else if selectedID == nil {
                    selectedID = results.first?.id
                }
            }
        }
        searchWorkItem = work
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.05, execute: work)
    }

    var body: some View {
        panelChrome(mainContent(palette), palette: palette)
    }

    @ViewBuilder
    private func mainContent(_ p: AdaptivePanelPalette) -> some View {
        headerBar(p)
        Rectangle().fill(p.divider).frame(height: 1)

        if items.isEmpty {
            emptyState(p)
        } else if isHorizontal {
            horizontalScroller(p)
        } else {
            verticalGrid(p)
        }

        Rectangle().fill(p.divider).frame(height: 1)
        footerBar(p)
    }

    private func horizontalScroller(_ p: AdaptivePanelPalette) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: horizontalCardSpacing) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        cardView(item, index: index, palette: p)
                            .frame(width: currentCardWidth)
                            .id(item.id)
                            .onAppear {
                                if !hasActiveFilter && index >= items.count - 15 {
                                    store.loadMoreClips()
                                }
                            }
                    }
                    if !hasActiveFilter && store.clips.count < store.totalClipCount {
                        loadMoreCard(p)
                            .onAppear { store.loadMoreClips() }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .onChange(of: keyboardScrollToken) { _ in
                if let id = selectedID {
                    controller.allowIntentionalScrollReset(duration: 0.25)
                    withAnimation(.easeOut(duration: 0.16)) { proxy.scrollTo(id) }
                }
            }
        }
    }

    private func verticalGrid(_ p: AdaptivePanelPalette) -> some View {
        ScrollView(.vertical, showsIndicators: true) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: currentCardWidth), spacing: 12)], spacing: 12) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    cardView(item, index: index, palette: p)
                        .onAppear {
                            if !hasActiveFilter && index >= items.count - 15 {
                                store.loadMoreClips()
                            }
                        }
                }
                if !hasActiveFilter && store.clips.count < store.totalClipCount {
                    loadMoreCard(p)
                        .onAppear { store.loadMoreClips() }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }

    private func loadMoreCard(_ p: AdaptivePanelPalette) -> some View {
        VStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text("加载更多…")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(p.secondaryText)
            Text("\(store.clips.count) / \(store.totalClipCount)")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundColor(p.mutedText)
        }
        .frame(width: 120, height: fixedCardHeight)
        .background(p.controlBg)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(p.controlBorder, lineWidth: 1))
        .onTapGesture { store.loadMoreClips() }
    }

    private func panelChrome<V: View>(_ content: V, palette p: AdaptivePanelPalette) -> some View {
        VStack(spacing: 0) { content }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(p.drawerTint)
            .overlay(alignment: .top) {
                Rectangle().fill(p.drawerTopBorder).frame(height: 1)
            }
            .preferredColorScheme(effectiveColorScheme)
            .onChange(of: quickLookItem) { item in
                syncQuickLookPanel(for: item)
            }
            .onChange(of: appearanceRaw) { _ in
                if let current = quickLookItem {
                    syncQuickLookPanel(for: current)
                }
            }
            .onAppear {
                if selectedID == nil { selectedID = items.first?.id }
                controller.setHorizontalScroll(isHorizontal)
                controller.updateBackgroundOpacity(backgroundOpacityPercent)
                controller.onQuickLookDismissed = {
                    if quickLookItem != nil {
                        quickLookItem = nil
                    }
                }
                installKeyHandler()
            }
            .onChange(of: isHorizontal) { flag in
                controller.setHorizontalScroll(flag)
            }
            .onChange(of: backgroundOpacityPercent) { percent in
                controller.updateBackgroundOpacity(percent)
            }
            .onChange(of: searchFocused) { focused in
                if focused {
                    controller.activateForSearchInput()
                }
            }
            .onChange(of: query) { _ in
                controller.allowIntentionalScrollReset(duration: 0.4)
                runDatabaseSearch()
            }
            .onChange(of: selectedFilterTags) { _ in
                controller.allowIntentionalScrollReset(duration: 0.4)
                runDatabaseSearch()
            }
            .onChange(of: selectedFilterApps) { _ in
                controller.allowIntentionalScrollReset(duration: 0.4)
                runDatabaseSearch()
            }
    }

    // MARK: 顶栏（48px）

    private func headerBar(_ p: AdaptivePanelPalette) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Group {
                    if let appIcon = NSApp.applicationIconImage {
                        Image(nsImage: appIcon)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                    } else {
                        ZStack {
                            LinearGradient(colors: [Color(hex: 0x2563EB), Color(hex: 0x7C3AED)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing)
                            Image(systemName: "bolt.fill")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(.white)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                }
                .frame(width: 28, height: 28)

                Text("TraceFlow")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(p.primaryText)
            }

            // 搜索框（支持关键词 + 多标签 + 来源应用图标多选筛选）
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5))
                    .foregroundColor(p.secondaryText)
                TextField("搜索内容、来源应用或标签…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundColor(p.primaryText)
                    .focused($searchFocused)
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundColor(p.mutedText)
                    }
                    .buttonStyle(.plain)
                }

                // 标签 / 来源应用多选筛选按钮
                Button {
                    showTagFilterPopover.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: activeFilterCount > 0 ? "line.3.horizontal.decrease.circle.fill" : "tag")
                            .font(.system(size: 11))
                        Text(activeFilterCount > 0 ? "标签(\(activeFilterCount))" : "标签")
                            .font(.system(size: 11, weight: activeFilterCount > 0 ? .semibold : .regular))
                    }
                    .foregroundColor(activeFilterCount > 0 ? p.accent : p.secondaryText)
                    .padding(.horizontal, 7)
                    .frame(height: 22)
                    .background(activeFilterCount > 0 ? p.accentSoftBg : p.pillBg)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("按自定义标签与来源应用多选筛选")
                .popover(isPresented: $showTagFilterPopover, arrowEdge: .bottom) {
                    ClipTagFilterPopover(
                        tags: store.tags,
                        sourceApps: store.sourceApps,
                        selectedTags: $selectedFilterTags,
                        selectedApps: $selectedFilterApps
                    )
                }

                if activeFilterCount > 0 {
                    Button {
                        selectedFilterTags.removeAll()
                        selectedFilterApps.removeAll()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundColor(p.mutedText)
                    }
                    .buttonStyle(.plain)
                    .help("清空已选标签筛选")
                }

                KeyCapBadge(text: "⌘F", palette: p)
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(p.controlBg)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(p.controlBorder, lineWidth: 1))
            .frame(maxWidth: .infinity)

            Text(headerCountText)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundColor(p.secondaryText)

            // 横向 / 竖向分段切换
            HStack(spacing: 2) {
                layoutTogglePill(title: "横向", symbol: "rectangle.split.3x1", active: isHorizontal, palette: p) {
                    isHorizontal = true
                }
                layoutTogglePill(title: "竖向", symbol: "square.grid.2x2", active: !isHorizontal, palette: p) {
                    isHorizontal = false
                }
            }
            .padding(2)
            .background(p.controlBg)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(p.controlBorder, lineWidth: 0.75))



            // 设置入口（关闭抽屉并打开设置窗口）
            Button {
                openSettings()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "gearshape").font(.system(size: 11))
                    Text("设置").font(.system(size: 11))
                }
                .foregroundColor(p.secondaryText)
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background(p.controlBg)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(p.controlBorder, lineWidth: 0.75))
            }
            .buttonStyle(.plain)
            .help("打开设置 (⌘,)")

            Button {
                controller.hide()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 15))
                    .foregroundColor(p.mutedText)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .frame(height: 48)
    }

    private func layoutTogglePill(title: String, symbol: String, active: Bool, palette p: AdaptivePanelPalette, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 10))
                Text(title).font(.system(size: 11, weight: active ? .medium : .regular))
            }
            .foregroundColor(active ? p.primaryText : p.secondaryText)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(active ? p.cardBase : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .shadow(color: active ? p.shadowColor : .clear, radius: 2, x: 0, y: 1)
        }
        .buttonStyle(.plain)
    }

    private func emptyState(_ p: AdaptivePanelPalette) -> some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: query.isEmpty ? "tray" : "magnifyingglass")
                .font(.system(size: 26))
                .foregroundColor(p.mutedText)
            Text(query.isEmpty ? "还没有剪贴板记录" : "未找到包含「\(query)」的记录")
                .font(.system(size: 13))
                .foregroundColor(p.secondaryText)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: 底栏（34px）

    private func footerBar(_ p: AdaptivePanelPalette) -> some View {
        HStack(spacing: 14) {
            HStack(spacing: 5) {
                KeyCapBadge(text: "双击 / ⏎", palette: p)
                Text("粘贴").foregroundColor(p.secondaryText)
            }
            HStack(spacing: 5) {
                KeyCapBadge(text: "⇧⏎", palette: p)
                Text("纯文本").foregroundColor(p.secondaryText)
            }
            HStack(spacing: 5) {
                KeyCapBadge(text: "Space", palette: p)
                Text("快速预览").foregroundColor(p.secondaryText)
            }
            HStack(spacing: 5) {
                KeyCapBadge(text: "← →", palette: p)
                Text("切换").foregroundColor(p.secondaryText)
            }
            Spacer()
            HStack(spacing: 5) {
                KeyCapBadge(text: "⌘1~9", palette: p)
                Text("快速粘贴").foregroundColor(p.secondaryText)
            }
            if !Permissions.isTrusted {
                Label("辅助功能未授权", systemImage: "exclamationmark.triangle.fill")
                    .foregroundColor(Color(hex: 0xF59E0B))
            }
        }
        .font(.system(size: 11))
        .padding(.horizontal, 16)
        .frame(height: 34)
    }

    // MARK: 卡片装配

    @ViewBuilder
    private func cardView(_ item: ClipItem, index: Int, palette p: AdaptivePanelPalette) -> some View {
        HUDCard(
            item: item,
            index: index,
            cardWidth: currentCardWidth,
            isHorizontal: isHorizontal,
            isSelected: selectedID == item.id,
            palette: p,
            allTags: store.tags,
            tagColorFor: { store.tagColor(for: $0) },
            offline: store.offlineIDs.contains(item.id),
            hasLineage: store.edges.contains { $0.sourceID == item.id },
            onSelect: {
                searchFocused = false
                selectedID = item.id
                if quickLookItem != nil {
                    quickLookItem = item
                }
            },
            onPaste: { controller.paste(item) },
            onPastePlain: { controller.paste(item, plainTextOnly: true) },
            onPreview: {
                selectedID = item.id
                quickLookItem = item
            },
            onToggleFavorite: { store.toggleFavorite(item.id) },
            onToggleTag: { tag in
                toggleTag(tag, for: item)
                if hasActiveFilter { runDatabaseSearch() }
            },
            onRemoveTag: { tag in
                store.removeTag(tag, from: item.id)
                if hasActiveFilter { runDatabaseSearch() }
            },
            onCreateTag: { name, color in
                store.addTag(name, to: item.id, color: color)
                if hasActiveFilter { runDatabaseSearch() }
            }
        )
    }

    private func syncQuickLookPanel(for item: ClipItem?) {
        guard let item else {
            controller.closeQuickLook(returnFocusToDrawer: true)
            return
        }
        let p = palette
        let view = ClipQuickLookView(
            item: item,
            items: items,
            store: store,
            palette: p,
            onSelectItem: { next in
                quickLookItem = next
                selectedID = next.id
            },
            onPaste: { target, plainOnly in
                quickLookItem = nil
                controller.paste(target, plainTextOnly: plainOnly)
            },
            onClose: { quickLookItem = nil }
        )
        .background(p.cardBase)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(p.cardBorder, lineWidth: 1)
        )
        .preferredColorScheme(effectiveColorScheme)

        controller.showQuickLook(rootView: view)
    }

    private func openSettings() {
        showTagFilterPopover = false
        quickLookItem = nil
        controller.hide(restoreFocus: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            SettingsWindowManager.shared.show()
        }
    }

    private func toggleTag(_ tag: String, for item: ClipItem) {
        if item.userTags.contains(tag) {
            store.removeTag(tag, from: item.id)
        } else {
            store.addTag(tag, to: item.id)
        }
    }

    // MARK: 键盘事件路由

    private func installKeyHandler() {
        controller.onPanelKeyEvent = { event in
            // 输入法候选框激活（存在未上屏组合词）时，直接放行 Enter / Esc / 方向键 / 数字键给系统输入法，
            // 确保输入英文单词后按 Enter 直接上屏原英文内容，而不误触发粘贴或关闭面板
            if let textView = (event.window?.firstResponder ?? NSApp.keyWindow?.firstResponder) as? NSTextView,
               textView.hasMarkedText() {
                return false
            }

            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                .intersection([.command, .option, .control, .shift])

            // ⌘F 聚焦搜索框
            if mods == .command && event.keyCode == 3 {
                searchFocused = true
                return true
            }
            // ⌘, 打开设置窗口
            if mods == .command && event.keyCode == 43 {
                openSettings()
                return true
            }
            // Esc 关闭预览或隐藏面板
            if mods.isEmpty && event.keyCode == 53 {
                if quickLookItem != nil {
                    quickLookItem = nil
                } else {
                    controller.hide()
                }
                return true
            }
            // ⌘1~9 / ⌥1~9 快速粘贴对应序号卡片
            if (mods == .command || mods == .option),
               let digit = digitIndex(forKeyCode: event.keyCode),
               digit < items.count {
                controller.paste(items[digit])
                return true
            }

            // 正在搜索框或预览查找框输入时，放行常规字符、方向键与 Space
            let editingSearch = searchFocused || (event.window?.firstResponder is NSTextView)

            // ← / → 切换选中卡片
            if mods.isEmpty && (event.keyCode == 123 || event.keyCode == 124) && !editingSearch {
                moveSelection(delta: event.keyCode == 124 ? 1 : -1)
                return true
            }
            // Space 呼出 / 关闭快速预览（非搜索输入态）
            if mods.isEmpty && event.keyCode == 49 && !editingSearch {
                if quickLookItem != nil {
                    quickLookItem = nil
                } else if let target = currentSelectedItem() {
                    quickLookItem = target
                }
                return true
            }
            // ⏎ 粘贴，⇧⏎ 纯文本粘贴
            if (event.keyCode == 36 || event.keyCode == 76) && (mods.isEmpty || mods == .shift) {
                if let target = currentSelectedItem() {
                    controller.paste(target, plainTextOnly: mods == .shift)
                    return true
                }
            }
            return false
        }
    }

    private func currentSelectedItem() -> ClipItem? {
        if let sel = selectedID, let found = items.first(where: { $0.id == sel }) { return found }
        return items.first
    }

    private func moveSelection(delta: Int) {
        guard !items.isEmpty else { return }
        let idx = items.firstIndex(where: { $0.id == selectedID }) ?? 0
        let next = max(0, min(items.count - 1, idx + delta))
        selectedID = items[next].id
        keyboardScrollToken += 1
        if quickLookItem != nil {
            quickLookItem = items[next]
        }
    }

    private func digitIndex(forKeyCode code: UInt16) -> Int? {
        let map: [UInt16: Int] = [18: 0, 19: 1, 20: 2, 21: 3, 23: 4, 22: 5, 26: 6, 28: 7, 25: 8]
        return map[code]
    }
}

// MARK: - 新版数据块卡片（44×44 大 Squircle 图标 + 边缘色光晕渐变 + 固定 288pt + 单行 +N 标签）

private struct HUDCard: View {
    let item: ClipItem
    let index: Int
    let cardWidth: CGFloat
    let isHorizontal: Bool
    let isSelected: Bool
    let palette: AdaptivePanelPalette
    let allTags: [TagInfo]
    let tagColorFor: (String) -> TagColor
    let offline: Bool
    let hasLineage: Bool
    let onSelect: () -> Void
    let onPaste: () -> Void
    let onPastePlain: () -> Void
    let onPreview: () -> Void
    let onToggleFavorite: () -> Void
    let onToggleTag: (String) -> Void
    let onRemoveTag: (String) -> Void
    let onCreateTag: (String, TagColor) -> Void

    @State private var hovered = false
    @State private var showTagPopover = false
    @State private var measuredWidth: CGFloat = 0
    @State private var lastTapTime: CFTimeInterval = 0

    /// 实际生效的卡片宽度：横向直接使用滑块值（零延迟），竖向自动取网格分配到的真实列宽
    private var effectiveWidth: CGFloat {
        if isHorizontal { return cardWidth }
        return measuredWidth > 10 ? measuredWidth : cardWidth
    }

    private var identity: AppVisualIdentity {
        AppIconCache.shared.identity(bundleID: item.sourceBundleID, appName: item.sourceName)
    }

    private var edgeColor: Color { identity.edgeColor }

    private var parsedHexColor: UInt32? {
        guard item.kind == .text else { return nil }
        return Self.parseColorHex(from: item.plain)
    }

    private var looksLikeCode: Bool {
        guard item.kind == .text, parsedHexColor == nil else { return false }
        let s = item.plain
        return s.contains("{") || s.contains("->") || s.contains("func ") || s.contains("import ")
            || s.contains("SELECT ") || s.contains("const ") || s.contains("def ") || s.contains("class ")
    }

    private var kindBadgeText: String {
        if parsedHexColor != nil { return "色值" }
        if looksLikeCode { return "代码" }
        return item.kind.label
    }

    private var sourceTooltip: String {
        let name = item.sourceName.isEmpty ? "未知应用" : item.sourceName
        let bid = item.sourceBundleID.isEmpty ? "无 Bundle ID" : item.sourceBundleID
        return "\(name) · \(bid)\n边缘色 \(identity.hexString) · \(DateFormatter.tfFull.string(from: item.createdAt))"
    }

    var body: some View {
        let cornerRadius: CGFloat = 14
        VStack(alignment: .leading, spacing: 0) {
            cardHeader
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .padding(.bottom, 10)
                .layoutPriority(2)

            cardBody
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .clipped()
                .layoutPriority(0)

            Rectangle()
                .fill(palette.divider)
                .frame(height: 0.75)
                .padding(.horizontal, 12)
                .layoutPriority(2)

            cardFooter
                .padding(.horizontal, 12)
                .frame(height: 34)
                .layoutPriority(2)
        }
        .frame(maxWidth: .infinity)
        .frame(height: fixedCardHeight)
        .background(
            Group {
                if !isHorizontal {
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear {
                                if abs(measuredWidth - proxy.size.width) > 1 {
                                    measuredWidth = proxy.size.width
                                }
                            }
                            .onChange(of: proxy.size.width) { newWidth in
                                if abs(measuredWidth - newWidth) > 1 {
                                    measuredWidth = newWidth
                                }
                            }
                    }
                }
            }
        )
        .background(cardBackground(cornerRadius: cornerRadius))
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(borderColor, lineWidth: isSelected ? 1.8 : 1.0)
        )
        .shadow(color: palette.shadowColor, radius: hovered ? 12 : 6, x: 0, y: hovered ? 5 : 2)
        .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .onHover { hovered = $0 }
        .onTapGesture {
            let now = CACurrentMediaTime()
            let isDoubleClick = (NSApp.currentEvent?.clickCount ?? 1) >= 2
                || (now - lastTapTime <= NSEvent.doubleClickInterval)
            if isDoubleClick {
                lastTapTime = 0
                onSelect()
                onPaste()
            } else {
                lastTapTime = now
                onSelect()
            }
        }
        .contextMenu {
            Button("直接粘贴") { onPaste() }
            Button("粘贴为纯文本") { onPastePlain() }
            Button("快速预览 (Space)") { onPreview() }
            Button(item.isFavorite ? "取消收藏" : "设为收藏") { onToggleFavorite() }
            Divider()
            // 使用原生 Label + SF Symbol，避免 macOS NSMenu 丢弃自定义 TagColorDot 视图导致无法区分已添加/已移除状态
            if !item.userTags.isEmpty {
                Menu("移除当前标签（\(item.userTags.count)）") {
                    ForEach(item.userTags, id: \.self) { tag in
                        Button {
                            onRemoveTag(tag)
                        } label: {
                            Label(tag, systemImage: "minus.circle")
                        }
                    }
                }
            }
            if !allTags.isEmpty {
                Menu("添加 / 切换标签") {
                    ForEach(allTags) { tag in
                        let applied = item.userTags.contains(tag.name)
                        Button {
                            onToggleTag(tag.name)
                        } label: {
                            Label(tag.name, systemImage: applied ? "checkmark" : "tag")
                        }
                    }
                }
            }
            Divider()
            Button {
                showTagPopover = true
            } label: {
                Label("管理 / 新建标签…", systemImage: "tag")
            }
        }
    }

    private var borderColor: Color {
        if isSelected { return palette.accent }
        if hovered { return edgeColor.opacity(palette.hoverBorderTintOpacity) }
        return edgeColor.opacity(palette.borderTintOpacity)
    }

    /// 边缘主色径向光晕 + 对角渐变背景
    @ViewBuilder
    private func cardBackground(cornerRadius: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(hovered ? palette.cardBaseElevated : palette.cardBase)

            RadialGradient(
                gradient: Gradient(stops: [
                    .init(color: edgeColor.opacity(palette.radialOpacity), location: 0.0),
                    .init(color: edgeColor.opacity(palette.radialOpacity * 0.42), location: 0.36),
                    .init(color: edgeColor.opacity(0.0), location: 0.82)
                ]),
                center: UnitPoint(x: 0.14, y: 0.12),
                startRadius: 4,
                endRadius: max(185, effectiveWidth * 0.78)
            )

            LinearGradient(
                gradient: Gradient(colors: [
                    edgeColor.opacity(palette.linearTopOpacity),
                    Color.clear
                ]),
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    // MARK: 卡片头部（44×44 大 Squircle 图标 + 元信息 + 悬停预览按钮）

    private var cardHeader: some View {
        HStack(alignment: .center, spacing: 10) {
            AppSquircleIconView(identity: identity, size: 44, palette: palette)
                .help(sourceTooltip)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Text(kindBadgeText)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(edgeColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(edgeColor.opacity(palette.isDark ? 0.20 : 0.12))
                        .clipShape(Capsule())

                    if effectiveWidth >= 310, !item.sourceName.isEmpty {
                        Text(item.sourceName)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(palette.primaryText.opacity(0.86))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    if item.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.system(size: 10))
                            .foregroundColor(Color(hex: 0xF59E0B))
                    }

                    Spacer(minLength: 2)

                    if hovered || isSelected {
                        Button(action: onPreview) {
                            Image(systemName: "eye")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(palette.primaryText)
                                .frame(width: 22, height: 20)
                                .background(palette.pillBg)
                                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .help("快速预览 (Space)")
                    }

                    if index < 9 {
                        Text("⌘\(index + 1)")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundColor(palette.secondaryText)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(palette.pillBg)
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                }

                HStack(spacing: 6) {
                    Text(item.createdAt.tfRelative())
                        .font(.system(size: 11))
                        .foregroundColor(palette.secondaryText)
                        .lineLimit(1)
                    if item.byteCount > 0 {
                        Text("·")
                            .foregroundColor(palette.mutedText)
                        Text(item.byteCount.tfBytes())
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundColor(palette.mutedText)
                            .lineLimit(1)
                    }
                }
            }
        }
        .frame(height: 44)
    }

    // MARK: 卡片内容区（按数据类型定制预览）

    @ViewBuilder
    private var cardBody: some View {
        if item.kind == .image {
            imageContent
        } else if item.kind == .file {
            fileContent
        } else if item.kind == .link {
            linkContent
        } else if let hex = parsedHexColor {
            colorSwatchContent(hex: hex)
        } else {
            textContent
        }
    }

    private var imageContent: some View {
        AsyncClipImagePreview(item: item, palette: palette, edgeColor: edgeColor)
    }

    private var fileContent: some View {
        let fullPath = item.primaryPath ?? item.plain
        let fileName = (fullPath as NSString).lastPathComponent
        let parentDir = (fullPath as NSString).deletingLastPathComponent

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                AsyncFileThumbnailView(
                    item: item,
                    offline: offline,
                    palette: palette,
                    edgeColor: edgeColor
                )

                VStack(alignment: .leading, spacing: 3) {
                    Text(fileName.isEmpty ? "文件" : fileName)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(palette.primaryText)
                        .lineLimit(2)
                    Text(parentDir)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(palette.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            if offline {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                    Text("原文件离线 / 已移动 · 元数据与血缘保留")
                        .font(.system(size: 10.5))
                        .lineLimit(1)
                }
                .foregroundColor(Color(hex: 0xD97706))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(hex: 0xF59E0B).opacity(palette.isDark ? 0.16 : 0.12))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            Spacer(minLength: 0)
        }
        .padding(.bottom, 8)
    }

    private var linkContent: some View {
        let raw = (item.sourceURL ?? item.plain).trimmingCharacters(in: .whitespacesAndNewlines)
        let parsed = URL(string: raw)
        let host = parsed?.host ?? raw
        let pathAndQuery: String = {
            guard let u = parsed else { return "" }
            var s = u.path
            if let q = u.query, !q.isEmpty { s += "?\(q)" }
            return s.isEmpty || s == "/" ? (u.scheme ?? "https") : s
        }()

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "globe")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(edgeColor)
                Text(host)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(palette.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(palette.contentWellBg)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

            Text(pathAndQuery.isEmpty ? raw : pathAndQuery)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(palette.secondaryText)
                .lineLimit(5)
                .lineSpacing(2)

            Spacer(minLength: 0)
        }
        .padding(.bottom, 8)
    }

    private func colorSwatchContent(hex: UInt32) -> some View {
        let hexStr = String(format: "#%06X", hex)
        let r = (hex >> 16) & 0xFF
        let g = (hex >> 8) & 0xFF
        let b = hex & 0xFF
        return VStack(alignment: .leading, spacing: 8) {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color(hex: hex))
                .frame(height: 82)
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(palette.cardBorder, lineWidth: 1))

            HStack(spacing: 8) {
                Text(hexStr)
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundColor(palette.primaryText)
                Spacer(minLength: 4)
                Text("RGB(\(r), \(g), \(b))")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(palette.secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.bottom, 8)
    }

    private var textContent: some View {
        let charBudget = max(420, Int(effectiveWidth * 2.4))
        let codeFontSize: CGFloat = effectiveWidth >= 340 ? 11.6 : 11.2
        let bodyFontSize: CGFloat = effectiveWidth >= 340 ? 12.5 : 12.2
        return ZStack(alignment: .bottom) {
            Text(item.plain.tfTruncate(charBudget))
                .font(looksLikeCode
                      ? .system(size: codeFontSize, design: .monospaced)
                      : .system(size: bodyFontSize))
                .foregroundColor(palette.bodyText)
                .lineSpacing(looksLikeCode ? 2.6 : 3.4)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .clipped()

            LinearGradient(
                colors: [.clear, (hovered ? palette.cardBaseElevated : palette.cardBase).opacity(0.95)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 26)
            .allowsHitTesting(false)
        }
        .padding(.bottom, 6)
    }

    // MARK: 固定 34pt 自适应单行底栏（按卡片实际宽度动态拟合标签数 + `+N` 溢出管理气泡 + 血缘徽标）

    private var cardFooter: some View {
        let tagLayout = CardTagLayout.fit(
            tags: item.userTags,
            cardWidth: effectiveWidth,
            hasLineage: hasLineage
        )
        let visibleTags = tagLayout.visibleTags
        let overflowCount = tagLayout.overflowCount

        return HStack(spacing: 5) {
            ForEach(visibleTags, id: \.self) { tag in
                HStack(spacing: 4) {
                    Circle()
                        .fill(tagColorFor(tag).color)
                        .frame(width: 6, height: 6)
                    Text(tag)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(palette.primaryText.opacity(0.86))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.horizontal, 6.5)
                .padding(.vertical, 3)
                .frame(maxWidth: tagLayout.maxChipWidth)
                .background(palette.pillBg)
                .clipShape(Capsule())
            }

            if overflowCount > 0 {
                Button { showTagPopover = true } label: {
                    Text("+\(overflowCount)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundColor(palette.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(palette.accentSoftBg)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("查看与管理全部 \(item.userTags.count) 个标签")
            } else {
                Button { showTagPopover = true } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(palette.secondaryText)
                        .frame(width: 20, height: 20)
                        .background(palette.pillBg)
                        .clipShape(Circle())
                        .opacity(hovered || isSelected || item.userTags.isEmpty ? 1 : 0.45)
                }
                .buttonStyle(.plain)
                .help("添加 / 管理标签")
            }

            Spacer(minLength: 4)

            if hasLineage {
                HStack(spacing: 3) {
                    Image(systemName: "link")
                        .font(.system(size: 9, weight: .semibold))
                    Text("血缘")
                        .font(.system(size: 10, weight: .medium))
                }
                .foregroundColor(palette.accent)
                .padding(.horizontal, 6)
                .padding(.vertical, 2.5)
                .background(palette.accentSoftBg)
                .clipShape(Capsule())
            }
        }
        .popover(isPresented: $showTagPopover, arrowEdge: .top) {
            CardTagManagerPopover(
                item: item,
                allTags: allTags,
                tagColorFor: tagColorFor,
                onToggleTag: onToggleTag,
                onRemoveTag: onRemoveTag,
                onCreateTag: onCreateTag
            )
        }
    }

    private static func parseColorHex(from text: String) -> UInt32? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("#") else { return nil }
        let body = String(trimmed.dropFirst())
        if body.count == 6, let val = UInt32(body, radix: 16) {
            return val
        }
        if body.count == 3, let short = UInt32(body, radix: 16) {
            let r = (short >> 8) & 0xF
            let g = (short >> 4) & 0xF
            let b = short & 0xF
            return ((r * 17) << 16) | ((g * 17) << 8) | (b * 17)
        }
        return nil
    }
}

// MARK: - macOS Squircle 大软件图标视图

private struct AppSquircleIconView: View {
    let identity: AppVisualIdentity
    let size: CGFloat
    let palette: AdaptivePanelPalette

    var body: some View {
        let radius = size * 0.25
        Group {
            if let icon = identity.icon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                    .shadow(color: identity.edgeColor.opacity(palette.isDark ? 0.35 : 0.25), radius: 6, x: 0, y: 2)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(identity.edgeColor.opacity(palette.isDark ? 0.16 : 0.10))
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .stroke(identity.edgeColor.opacity(0.45), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                    Image(systemName: "app.dashed")
                        .font(.system(size: size * 0.44, weight: .medium))
                        .foregroundColor(identity.edgeColor)
                }
                .frame(width: size, height: size)
            }
        }
    }
}

// MARK: - 顶层标签管理气泡（处理标签溢出 + 快速勾选 + 选色新建）

private struct CardTagManagerPopover: View {
    let item: ClipItem
    let allTags: [TagInfo]
    let tagColorFor: (String) -> TagColor
    let onToggleTag: (String) -> Void
    let onRemoveTag: (String) -> Void
    let onCreateTag: (String, TagColor) -> Void

    @State private var newTagName = ""
    @State private var newTagColor: TagColor = .blue

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("管理标签（\(item.userTags.count)）")
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
            }

            if !item.userTags.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 6)], spacing: 6) {
                    ForEach(item.userTags, id: \.self) { tag in
                        HStack(spacing: 4) {
                            Circle().fill(tagColorFor(tag).color).frame(width: 6, height: 6)
                            Text(tag).font(.system(size: 11)).lineLimit(1)
                            Spacer(minLength: 2)
                            Button { onRemoveTag(tag) } label: {
                                Image(systemName: "xmark").font(.system(size: 8.5, weight: .bold))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3.5)
                        .background(Color.secondary.opacity(0.14))
                        .clipShape(Capsule())
                    }
                }
            }

            if !allTags.isEmpty {
                Divider()
                Text("快速勾选")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(.secondary)
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(allTags) { tag in
                            let selected = item.userTags.contains(tag.name)
                            Button { onToggleTag(tag.name) } label: {
                                HStack(spacing: 8) {
                                    TagColorDot(color: tag.color, checked: selected)
                                    Text(tag.name).font(.system(size: 12))
                                    Spacer()
                                    Text("\(tag.count)").font(.system(size: 10.5)).foregroundColor(.secondary)
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 4)
                                .background(selected ? Color.accentColor.opacity(0.14) : Color.clear)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 130)
            }

            Divider()

            HStack(spacing: 6) {
                TextField("新标签名", text: $newTagName)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                    .onSubmit(commitNewTag)
                Button("添加", action: commitNewTag)
                    .font(.system(size: 12))
            }
            TagColorPicker(selection: $newTagColor)
        }
        .padding(14)
        .frame(width: 268)
        .onAppear {
            FloatingPanelController.shared.activateForPopoverInput()
        }
    }

    private func commitNewTag() {
        // 输入法候选框激活时，回车用于将原英文内容上屏，不直接提交新建标签
        if let textView = NSApp.keyWindow?.firstResponder as? NSTextView, textView.hasMarkedText() {
            return
        }
        let trimmed = newTagName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onCreateTag(trimmed, newTagColor)
        newTagName = ""
    }
}

// MARK: - macOS Quick Look 风格快速预览（Space / 👁 唤出）

private struct ClipQuickLookView: View {
    let item: ClipItem
    let items: [ClipItem]
    @ObservedObject var store: Store
    let palette: AdaptivePanelPalette
    let onSelectItem: (ClipItem) -> Void
    let onPaste: (ClipItem, Bool) -> Void
    let onClose: () -> Void

    @State private var zoomScale: CGFloat = 1.0
    @State private var showCheckerboard = true
    @State private var useMonospace = true
    @State private var findText = ""
    @State private var showNonPrintable = false

    private var identity: AppVisualIdentity {
        AppIconCache.shared.identity(bundleID: item.sourceBundleID, appName: item.sourceName)
    }

    private var currentIndex: Int? {
        items.firstIndex(where: { $0.id == item.id })
    }

    private var fullImage: NSImage? {
        if let name = item.mediaFile, let img = NSImage(contentsOf: AppPaths.mediaURL(name)) {
            return img
        }
        if let name = item.thumbnailFile, let img = NSImage(contentsOf: AppPaths.thumbnailURL(name)) {
            return img
        }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部渐进式披露：32×32 大图标 + 完整应用名 + Bundle ID + 翻页控制
            HStack(spacing: 12) {
                AppSquircleIconView(identity: identity, size: 34, palette: palette)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(item.sourceName.isEmpty ? "未知应用" : item.sourceName)
                            .font(.system(size: 13.5, weight: .semibold))
                        Text(item.kind.label)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(identity.edgeColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(identity.edgeColor.opacity(0.14))
                            .clipShape(Capsule())
                    }
                    HStack(spacing: 6) {
                        if !item.sourceBundleID.isEmpty {
                            Text(item.sourceBundleID)
                        }
                        Text("·")
                        Text(DateFormatter.tfFull.string(from: item.createdAt))
                        Text("·")
                        Text(item.byteCount.tfBytes())
                    }
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                }

                Spacer()

                if let idx = currentIndex {
                    HStack(spacing: 4) {
                        Button {
                            if idx > 0 { onSelectItem(items[idx - 1]) }
                        } label: {
                            Image(systemName: "chevron.left").frame(width: 24, height: 24)
                        }
                        .disabled(idx == 0)

                        Text("\(idx + 1) / \(items.count)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.secondary)

                        Button {
                            if idx + 1 < items.count { onSelectItem(items[idx + 1]) }
                        } label: {
                            Image(systemName: "chevron.right").frame(width: 24, height: 24)
                        }
                        .disabled(idx + 1 >= items.count)
                    }
                    .buttonStyle(.bordered)
                }

                Button("关闭", action: onClose)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(14)

            Divider()

            // 主体内容预览
            previewBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            // 底部标签与动作栏
            HStack(spacing: 10) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(item.userTags, id: \.self) { tag in
                            HStack(spacing: 4) {
                                Circle().fill(store.tagColor(for: tag).color).frame(width: 6, height: 6)
                                Text("#\(tag)").font(.system(size: 11))
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.secondary.opacity(0.14))
                            .clipShape(Capsule())
                        }
                    }
                }
                Spacer(minLength: 8)
                if item.kind == .file, let url = store.resolvedURL(for: item),
                   FileManager.default.fileExists(atPath: url.path) {
                    Button("在访达中显示") {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                }
                Button("纯文本粘贴") { onPaste(item, true) }
                Button("粘贴") { onPaste(item, false) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
            .padding(12)
        }
        .frame(width: 680, height: 500)
    }

    @ViewBuilder
    private var previewBody: some View {
        if item.kind == .image, let img = fullImage {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Text("\(Int(img.size.width)) × \(Int(img.size.height)) px")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundColor(.secondary)
                    Spacer()
                    Toggle("透明网格", isOn: $showCheckerboard)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11.5))
                    Slider(value: $zoomScale, in: 0.5...3.0)
                        .frame(width: 110)
                    Text("\(Int(zoomScale * 100))%")
                        .font(.system(size: 11, design: .monospaced))
                        .frame(width: 40, alignment: .trailing)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                Divider()
                ScrollView([.horizontal, .vertical]) {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: min(640, max(200, img.size.width)) * zoomScale)
                        .padding(20)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    Group {
                        if showCheckerboard {
                            TransparencyCheckerboardView(isDark: palette.isDark)
                        } else {
                            Color.clear
                        }
                    }
                )
            }
        } else {
            VStack(spacing: 0) {
                let nonPrintableCnt = ClipTextSanitizer.nonPrintableCount(in: item.plain)
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").font(.caption).foregroundColor(.secondary)
                    TextField("在正文内查找…", text: $findText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                    if !findText.isEmpty {
                        let count = matchCount(in: item.plain, query: findText)
                        Text("\(count) 处匹配")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    if nonPrintableCnt > 0 {
                        HStack(spacing: 4) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 10))
                            Text("含 \(nonPrintableCnt) 个不可打印字符")
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        .foregroundColor(.orange)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.orange.opacity(0.14)))
                        .help("检测到控制字符或零宽字符（如终端转义符 ESC / 零宽空格等），勾选右侧开关可查看具体位置")

                        Toggle("显示不可打印字符", isOn: $showNonPrintable)
                            .toggleStyle(.checkbox)
                            .font(.system(size: 11.5))
                    }
                    Toggle("等宽字体", isOn: $useMonospace)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11.5))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                Divider()
                ScrollView {
                    Text(showNonPrintable ? ClipTextSanitizer.visualized(item.plain) : item.plain)
                        .font((useMonospace || showNonPrintable) ? .system(size: 12.5, design: .monospaced) : .system(size: 13))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                }
            }
        }
    }

    private func matchCount(in text: String, query: String) -> Int {
        guard !query.isEmpty else { return 0 }
        var count = 0
        var range = text.startIndex..<text.endIndex
        while let found = text.range(of: query, options: .caseInsensitive, range: range) {
            count += 1
            range = found.upperBound..<text.endIndex
        }
        return count
    }
}

// MARK: - 悬浮面板顶栏：实时宽度调节气泡

private struct CardWidthAdjusterPopover: View {
    @Binding var cardWidth: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("数据块宽度")
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                Text("\(cardWidth) pt")
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundColor(.accentColor)
                if cardWidth != ClipboardCardLayout.defaultWidth {
                    Button("恢复默认") {
                        cardWidth = ClipboardCardLayout.defaultWidth
                    }
                    .font(.system(size: 11))
                    .buttonStyle(.link)
                }
            }

            Slider(
                value: Binding(
                    get: { Double(cardWidth) },
                    set: { cardWidth = ClipboardCardLayout.clamp(Int($0.rounded())) }
                ),
                in: Double(ClipboardCardLayout.minWidth)...Double(ClipboardCardLayout.maxWidth),
                step: Double(ClipboardCardLayout.step)
            )

            HStack(spacing: 6) {
                ForEach(ClipboardCardLayout.presets) { preset in
                    let active = cardWidth == preset.width
                    Button {
                        cardWidth = preset.width
                    } label: {
                        VStack(spacing: 1) {
                            Text(preset.label)
                                .font(.system(size: 11, weight: active ? .semibold : .regular))
                            Text("\(preset.width)")
                                .font(.system(size: 9.5, design: .monospaced))
                                .opacity(0.8)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(active ? Color.accentColor : Color.secondary.opacity(0.14))
                        .foregroundColor(active ? .white : .primary)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }

            Text("拖动滑块实时预览：信息栏、正文/图片与单行标签槽会自动适配当前宽度。")
                .font(.system(size: 10.5))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 268)
    }
}

// MARK: - 异步图片内容区预览（Color.clear + overlay 锁死布局，不挤压信息栏与标签栏）

private struct AsyncClipImagePreview: View {
    let item: ClipItem
    let palette: AdaptivePanelPalette
    let edgeColor: Color

    @State private var entry: ClipMediaPreviewEntry?
    @State private var loadedClipID: String = ""
    @State private var loadFinished: Bool = false

    init(item: ClipItem, palette: AdaptivePanelPalette, edgeColor: Color) {
        self.item = item
        self.palette = palette
        self.edgeColor = edgeColor
        let cached = ClipMediaPreviewCache.shared.cachedPreview(for: item)
        _entry = State(initialValue: cached)
        _loadedClipID = State(initialValue: cached != nil ? item.id : "")
        _loadFinished = State(initialValue: cached != nil)
    }

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.contentWellBg)
            .overlay {
                GeometryReader { geo in
                    previewLayer(in: geo.size)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(palette.cardBorder, lineWidth: 0.5)
            )
            .padding(.bottom, 10)
            .onAppear { loadIfNeeded() }
            .onChange(of: item.id) { _ in loadIfNeeded() }
    }

    @ViewBuilder
    private func previewLayer(in size: CGSize) -> some View {
        let safeW = max(1, size.width)
        let safeH = max(1, size.height)

        ZStack(alignment: .bottomTrailing) {
            if let entry = entry {
                let layout = ClipImagePreviewLayout.compute(
                    containerSize: CGSize(width: safeW, height: safeH),
                    pixelSize: entry.pixelSize,
                    hasTransparency: entry.hasTransparency
                )

                ZStack(alignment: layout.alignment) {
                    if layout.showCheckerboard {
                        TransparencyCheckerboardView(isDark: palette.isDark)
                    } else if layout.mode == .ultraWide {
                        // 超宽文字条上下留柔和微底色，突出主体切片边界
                        palette.contentWellBg
                    }

                    Image(nsImage: entry.image)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: layout.renderSize.width, height: layout.renderSize.height)
                        .shadow(
                            color: layout.mode == .ultraWide ? palette.shadowColor.opacity(0.65) : .clear,
                            radius: layout.mode == .ultraWide ? 4 : 0,
                            x: 0,
                            y: 1
                        )
                }
                .frame(width: safeW, height: safeH, alignment: layout.alignment)
                .clipped()
                .overlay(alignment: .trailing) {
                    if layout.showRightFade {
                        LinearGradient(
                            colors: [.clear, palette.contentWellBg.opacity(0.92)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: 28)
                        .allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .bottom) {
                    if layout.showBottomFade {
                        LinearGradient(
                            colors: [.clear, palette.contentWellBg.opacity(0.92)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: 24)
                        .allowsHitTesting(false)
                    }
                }

                // 原图真实分辨率角标（超宽/超长附带方向提示）
                HStack(spacing: 3) {
                    if layout.mode == .ultraWide {
                        Image(systemName: "arrow.right.to.line")
                            .font(.system(size: 8.5, weight: .semibold))
                    } else if layout.mode == .ultraTall {
                        Image(systemName: "arrow.down.to.line")
                            .font(.system(size: 8.5, weight: .semibold))
                    }
                    Text(entry.resolutionLabel)
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.black.opacity(0.58))
                .clipShape(Capsule())
                .padding(6)
            } else if loadFinished {
                VStack(spacing: 6) {
                    Image(systemName: "photo")
                        .font(.system(size: 22))
                        .foregroundColor(palette.mutedText)
                    Text(item.plain)
                        .font(.system(size: 11))
                        .foregroundColor(palette.secondaryText)
                        .lineLimit(1)
                }
                .frame(width: safeW, height: safeH)
            } else {
                ZStack {
                    edgeColor.opacity(palette.isDark ? 0.08 : 0.05)
                    Image(systemName: "photo")
                        .font(.system(size: 20))
                        .foregroundColor(palette.mutedText.opacity(0.65))
                }
                .frame(width: safeW, height: safeH)
            }
        }
        .frame(width: safeW, height: safeH)
    }

    private func loadIfNeeded() {
        let targetID = item.id
        if loadedClipID == targetID && (entry != nil || loadFinished) {
            return
        }
        if let cached = ClipMediaPreviewCache.shared.cachedPreview(for: item) {
            entry = cached
            loadedClipID = targetID
            loadFinished = true
            return
        }
        entry = nil
        loadedClipID = targetID
        loadFinished = false
        ClipMediaPreviewCache.shared.loadPreview(for: item) { decoded in
            guard loadedClipID == targetID else { return }
            entry = decoded
            loadFinished = true
        }
    }
}

/// 文件卡片 44×44 异步缩略图（消除主线程同步读盘）
private struct AsyncFileThumbnailView: View {
    let item: ClipItem
    let offline: Bool
    let palette: AdaptivePanelPalette
    let edgeColor: Color

    @State private var entry: ClipMediaPreviewEntry?
    @State private var loadedClipID: String = ""

    init(item: ClipItem, offline: Bool, palette: AdaptivePanelPalette, edgeColor: Color) {
        self.item = item
        self.offline = offline
        self.palette = palette
        self.edgeColor = edgeColor
        let cached = ClipMediaPreviewCache.shared.cachedPreview(for: item)
        _entry = State(initialValue: cached)
        _loadedClipID = State(initialValue: cached != nil ? item.id : "")
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(palette.contentWellBg)
            if let img = entry?.image {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 40, height: 40)
            } else {
                Image(systemName: offline ? "doc.badge.ellipsis" : "doc.fill")
                    .font(.system(size: 20))
                    .foregroundColor(offline ? Color(hex: 0xF59E0B) : edgeColor)
            }
        }
        .frame(width: 44, height: 44)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onAppear { loadIfNeeded() }
        .onChange(of: item.id) { _ in loadIfNeeded() }
    }

    private func loadIfNeeded() {
        let targetID = item.id
        guard loadedClipID != targetID else { return }
        if let cached = ClipMediaPreviewCache.shared.cachedPreview(for: item) {
            entry = cached
            loadedClipID = targetID
            return
        }
        entry = nil
        loadedClipID = targetID
        ClipMediaPreviewCache.shared.loadPreview(for: item) { decoded in
            guard loadedClipID == targetID else { return }
            entry = decoded
        }
    }
}

/// 透明 PNG 细腻棋盘格底纹（Canvas 轻量绘制）
private struct TransparencyCheckerboardView: View {
    let isDark: Bool
    private let tileSize: CGFloat = 10

    var body: some View {
        Canvas { context, size in
            let lightTile = isDark ? Color.white.opacity(0.09) : Color.black.opacity(0.06)
            let darkTile = isDark ? Color.white.opacity(0.03) : Color.white.opacity(0.85)
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(darkTile))

            let cols = Int(ceil(size.width / tileSize))
            let rows = Int(ceil(size.height / tileSize))
            for r in 0..<rows {
                for c in 0..<cols where (r + c).isMultiple(of: 2) {
                    let rect = CGRect(
                        x: CGFloat(c) * tileSize,
                        y: CGFloat(r) * tileSize,
                        width: tileSize,
                        height: tileSize
                    )
                    context.fill(Path(rect), with: .color(lightTile))
                }
            }
        }
    }
}

// MARK: - 搜索栏多标签（流式自动拼接）+ 来源应用（大图标矩阵）筛选气泡

private struct ClipTagFilterPopover: View {
    let tags: [TagInfo]
    let sourceApps: [SourceAppInfo]
    @Binding var selectedTags: Set<String>
    @Binding var selectedApps: Set<String>
    @AppStorage(SettingsKey.panelFilterShowAppNames) private var showAppNames = false

    private let popoverWidth: CGFloat = 360
    private let horizontalPadding: CGFloat = 14
    private let chipSpacing: CGFloat = 6

    private var totalSelected: Int { selectedTags.count + selectedApps.count }

    /// 按弹框可用宽度精确测量每个标签宽度并自动拼接分行（兼容 macOS 12+，无布局抖动）
    private var tagRows: [[TagInfo]] {
        let maxRowWidth = popoverWidth - horizontalPadding * 2 - 10
        let nameFont = NSFont.systemFont(ofSize: 11.5)
        let countFont = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
        let nameAttrs: [NSAttributedString.Key: Any] = [.font: nameFont]
        let countAttrs: [NSAttributedString.Key: Any] = [.font: countFont]

        var rows: [[TagInfo]] = []
        var currentRow: [TagInfo] = []
        var currentWidth: CGFloat = 0

        for tag in tags {
            let nameW = ceil((tag.name as NSString).size(withAttributes: nameAttrs).width)
            let countW = ceil(("\(tag.count)" as NSString).size(withAttributes: countAttrs).width)
            // 色点(10) + 间距(5) + 文本 + 间距(5) + 计数 + 左右内边距(16) + 冗余(4)
            let chipW = min(maxRowWidth, 10 + 5 + nameW + 5 + countW + 16 + 4)
            let needed = currentRow.isEmpty ? chipW : (currentWidth + chipSpacing + chipW)

            if !currentRow.isEmpty && needed > maxRowWidth {
                rows.append(currentRow)
                currentRow = [tag]
                currentWidth = chipW
            } else {
                currentRow.append(tag)
                currentWidth = needed
            }
        }
        if !currentRow.isEmpty {
            rows.append(currentRow)
        }
        return rows
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("筛选标签与来源应用")
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                if totalSelected > 0 {
                    Button("清空(\(totalSelected))") {
                        selectedTags.removeAll()
                        selectedApps.removeAll()
                    }
                    .font(.system(size: 11))
                    .buttonStyle(.link)
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !tags.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("自定义标签")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundColor(.secondary)

                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(Array(tagRows.enumerated()), id: \.offset) { _, row in
                                    HStack(spacing: chipSpacing) {
                                        ForEach(row) { tag in
                                            let active = selectedTags.contains(tag.name)
                                            Button {
                                                if active { selectedTags.remove(tag.name) } else { selectedTags.insert(tag.name) }
                                            } label: {
                                                HStack(spacing: 5) {
                                                    TagColorDot(color: tag.color, checked: active)
                                                    Text(tag.name)
                                                        .font(.system(size: 11.5))
                                                        .lineLimit(1)
                                                        .truncationMode(.tail)
                                                    Text("\(tag.count)")
                                                        .font(.system(size: 10, design: .monospaced))
                                                        .foregroundColor(.secondary)
                                                }
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 5)
                                                .background(active ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.10))
                                                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                        .stroke(active ? Color.accentColor : Color.clear, lineWidth: 1)
                                                )
                                            }
                                            .buttonStyle(.plain)
                                            .help("\(tag.name) · \(tag.count) 条")
                                        }
                                        Spacer(minLength: 0)
                                    }
                                }
                            }
                        }
                    }

                    if !sourceApps.isEmpty {
                        if !tags.isEmpty { Divider() }
                        VStack(alignment: .leading, spacing: 6) {
                            Text("来源应用（支持多选）")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundColor(.secondary)

                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 6), spacing: 8) {
                                ForEach(sourceApps) { app in
                                    let active = selectedApps.contains(app.key)
                                    let identity = AppIconCache.shared.identity(bundleID: app.bundleID, appName: app.name)
                                    Button {
                                        if active { selectedApps.remove(app.key) } else { selectedApps.insert(app.key) }
                                    } label: {
                                        VStack(spacing: 4) {
                                            ZStack(alignment: .topTrailing) {
                                                Group {
                                                    if let icon = identity.icon {
                                                        Image(nsImage: icon)
                                                            .resizable()
                                                            .interpolation(.high)
                                                            .frame(width: 34, height: 34)
                                                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                                    } else {
                                                        Image(systemName: "app.fill")
                                                            .font(.system(size: 24))
                                                            .foregroundColor(identity.edgeColor)
                                                            .frame(width: 34, height: 34)
                                                    }
                                                }
                                                .padding(4)
                                                .background(active ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.08))
                                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                        .stroke(active ? Color.accentColor : Color.clear, lineWidth: 1.5)
                                                )

                                                if active {
                                                    Image(systemName: "checkmark.circle.fill")
                                                        .font(.system(size: 12, weight: .bold))
                                                        .foregroundColor(.accentColor)
                                                        .background(Circle().fill(Color(nsColor: .windowBackgroundColor)).padding(1))
                                                        .offset(x: 3, y: -3)
                                                }
                                            }

                                            if showAppNames {
                                                Text(app.name)
                                                    .font(.system(size: 10))
                                                    .foregroundColor(active ? .primary : .secondary)
                                                    .lineLimit(1)
                                                    .truncationMode(.tail)
                                            }
                                        }
                                        .frame(maxWidth: .infinity)
                                    }
                                    .buttonStyle(.plain)
                                    .help("\(app.name) · \(app.count) 条")
                                }
                            }
                            .padding(.top, 2)
                        }
                    }

                    if tags.isEmpty && sourceApps.isEmpty {
                        Text("暂无可用标签或来源应用")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                            .padding(.vertical, 12)
                    }
                }
            }
            .frame(maxHeight: 320)
        }
        .padding(horizontalPadding)
        .frame(width: popoverWidth)
    }
}


// MARK: - 剪贴板文本清洗与不可打印字符检测（过滤终端 Bracketed Paste 序列并支持预览可视化）

private enum ClipTextSanitizer {
    /// 移除终端 Bracketed Paste 包装序列（\e[200~ / \e[201~ 及 8-bit CSI 形式），保留干净原文
    static func stripBracketedPaste(_ text: String) -> String {
        guard text.contains("200~") || text.contains("201~") else { return text }
        var result = text
        for token in ["\u{001B}[200~", "\u{001B}[201~", "\u{009B}200~", "\u{009B}201~"] {
            result = result.replacingOccurrences(of: token, with: "")
        }
        return result
    }

    static func isNonPrintable(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        // 放行常规换行、回车、制表符
        if v == 0x09 || v == 0x0A || v == 0x0D { return false }
        // ASCII 控制字符 (0x00..0x1F) 与 DEL (0x7F)
        if v < 0x20 || v == 0x7F { return true }
        // C1 控制字符 (0x80..0x9F)
        if v >= 0x80 && v <= 0x9F { return true }
        // 零宽字符 / BOM / 方向控制符
        if (v >= 0x200B && v <= 0x200F)
            || (v >= 0x202A && v <= 0x202E)
            || v == 0x2060
            || v == 0xFEFF {
            return true
        }
        return false
    }

    static func nonPrintableCount(in text: String) -> Int {
        var count = 0
        for scalar in text.unicodeScalars {
            if isNonPrintable(scalar) { count += 1 }
        }
        return count
    }

    /// 将不可打印字符转换为可读标记（如 [ESC]、[NUL]、[ZWSP]、[BOM]）用于快速预览排查
    static func visualized(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for scalar in text.unicodeScalars {
            if isNonPrintable(scalar) {
                switch scalar.value {
                case 0x00: out += "[NUL]"
                case 0x07: out += "[BEL]"
                case 0x08: out += "[BS]"
                case 0x1B: out += "[ESC]"
                case 0x7F: out += "[DEL]"
                case 0x200B: out += "[ZWSP]"
                case 0x200C: out += "[ZWNJ]"
                case 0x200D: out += "[ZWJ]"
                case 0xFEFF: out += "[BOM]"
                default:
                    out += String(format: "[U+%04X]", scalar.value)
                }
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }
}

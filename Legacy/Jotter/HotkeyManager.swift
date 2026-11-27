import AppKit
import ApplicationServices
import Foundation

/// 全局快捷键管理：
/// - 本地监听（App 在前台时生效，无需任何权限）
/// - 全局监听（App 在后台时也生效，需在「辅助功能」中授权）
final class HotkeyManager {
    static let shared = HotkeyManager()

    /// 触发时回调（由 App 注入，用于唤出剪贴板浮窗）
    var onTrigger: (() -> Void)?

    private var localMonitor: Any?
    private var globalMonitor: Any?

    var modifiers: NSEvent.ModifierFlags {
        get { NSEvent.ModifierFlags(rawValue: UInt(UserDefaults.standard.integer(forKey: "hotkeyModifiers"))) }
        set { UserDefaults.standard.set(Int(newValue.rawValue), forKey: "hotkeyModifiers") }
    }

    var keyCode: UInt16 {
        get { UInt16(UserDefaults.standard.integer(forKey: "hotkeyKeyCode")) }
        set { UserDefaults.standard.set(Int(newValue), forKey: "hotkeyKeyCode") }
    }

    func setupDefaultsIfNeeded() {
        guard UserDefaults.standard.object(forKey: "hotkeyKeyCode") == nil else { return }
        // 默认：⌃⌘V 唤出剪贴板
        let def = NSEvent.ModifierFlags([.control, .command])
        UserDefaults.standard.set(Int(def.rawValue), forKey: "hotkeyModifiers")
        UserDefaults.standard.set(9, forKey: "hotkeyKeyCode")
        UserDefaults.standard.set("⌃⌘V", forKey: "hotkeyDisplay")
    }

    func start() {
        setupDefaultsIfNeeded()
        guard localMonitor == nil else { dlog("[Hotkey] start() skipped, already started"); return }

        // 延迟到启动完成后安装，避免影响窗口初始化
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self = self else { return event }
                if self.matches(event) {
                    self.trigger()
                    return nil // 消费按键，避免穿透到编辑器
                }
                return event
            }
            // 全局监听需要辅助功能授权；未授权时不安装，避免干扰窗口
            if AXIsProcessTrusted() {
                self.globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    guard let self = self else { return }
                    if self.matches(event) {
                        self.trigger()
                    }
                }
                dlog("[Hotkey] global monitor installed")
            } else {
                dlog("[Hotkey] global monitor skipped (Accessibility not granted)")
            }
        }
    }

    /// 录制新快捷键时临时停止监听，避免旧快捷键误触发
    func stop() {
        if let m = localMonitor { NSEvent.removeMonitor(m); localMonitor = nil }
        if let m = globalMonitor { NSEvent.removeMonitor(m); globalMonitor = nil }
    }

    private func matches(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        return event.keyCode == keyCode && flags == modifiers
    }

    private func trigger() {
        dlog("[Hotkey] trigger fired")
        DispatchQueue.main.async { [weak self] in
            self?.onTrigger?()
        }
    }
}

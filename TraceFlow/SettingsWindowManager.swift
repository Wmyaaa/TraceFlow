import SwiftUI
import AppKit

/// 设置窗口单例：应用内齿轮按钮、悬浮面板设置按钮、macOS 顶栏「设置…」（⌘,）都走 show()，打开的是同一个窗口
final class SettingsWindowManager {
    static let shared = SettingsWindowManager()
    /// 由 TraceFlowApp 注入
    weak var store: Store?
    private var window: NSWindow?

    /// 供 MainWindowManager 区分设置窗口与主编辑器窗口
    var currentWindow: NSWindow? { window }

    func show() {
        guard let store = store else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.window == nil {
                let root = SettingsView()
                    .environmentObject(store)
                let controller = NSHostingController(rootView: root)
                let newWindow = NSWindow(contentViewController: controller)
                newWindow.styleMask = [.titled, .closable]
                newWindow.title = "设置"
                newWindow.isReleasedWhenClosed = false
                newWindow.backgroundColor = TFNS.dynamic(dark: 0x1E1E1E, light: 0xF3F4F6)
                newWindow.center()
                self.window = newWindow
            }
            guard let win = self.window else { return }
            NSApp.setActivationPolicy(.regular)
            NSApp.unhide(nil)
            if win.isMiniaturized { win.deminiaturize(nil) }
            NSRunningApplication.current.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
            NSApp.activate(ignoringOtherApps: true)
            win.orderFrontRegardless()
            win.makeKeyAndOrderFront(nil)
        }
    }

    func close() {
        window?.close()
    }
}

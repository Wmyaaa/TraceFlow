import AppKit
import SwiftUI

/// 剪贴板浮窗控制器：用 AppKit NSPanel 承载 SwiftUI 的 ClipboardPanel，
/// 支持通过全局快捷键在任意 App 上方唤出/隐藏。
final class ClipboardPanelController {
    static let shared = ClipboardPanelController()

    private var panel: NSPanel?

    func ensure(store: Store) {
        guard panel == nil else { return }
        dlog("[Panel] ensure() creating NSPanel")
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 560),
            styleMask: [.nonactivatingPanel, .titled, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.title = "剪贴板"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces]
        let root = AnyView(ClipboardPanel().environmentObject(store))
        panel.contentViewController = NSHostingController(rootView: root)
        self.panel = panel
    }

    func toggle(store: Store) {
        ensure(store: store)
        guard let panel = panel else { return }
        if panel.isVisible {
            panel.orderOut(nil)
        } else {
            NSApplication.shared.activate(ignoringOtherApps: true)
            panel.center()
            panel.makeKeyAndOrderFront(nil)
        }
    }
}

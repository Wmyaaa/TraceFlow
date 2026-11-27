import AppKit
import Foundation

/// 启动完成后把应用窗口提到前台并置为 key，避免「界面显示但点不动/输不进」
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        dlog("[AppDelegate] didFinishLaunching -> activate")
        NSApplication.shared.activate(ignoringOtherApps: true)
    }
}

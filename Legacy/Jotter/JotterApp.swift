import SwiftUI

@main
struct JotterApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let store = Store()
    private let monitor: ClipboardMonitor

    init() {
        monitor = ClipboardMonitor(store: store)
        monitor.start()

        HotkeyManager.shared.onTrigger = { [store] in
            ClipboardPanelController.shared.toggle(store: store)
        }
        HotkeyManager.shared.start()
        dlog("[JotterApp] init done")
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .frame(minWidth: 920, minHeight: 620)
        }
    }
}

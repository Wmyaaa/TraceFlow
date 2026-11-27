import SwiftUI
import AppKit

struct SettingsView: View {
    @EnvironmentObject var store: Store
    @Environment(\.presentationMode) private var presentationMode
    @AppStorage("clipboardStyle") private var styleRaw: String = ClipboardStyle.list.rawValue

    @State private var recording = false
    @State private var display = UserDefaults.standard.string(forKey: "hotkeyDisplay") ?? "⌃⌘V"
    @State private var monitorToken: Any?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("设置").font(.title2).bold()
            Divider()

            // 第一项：快捷键
            VStack(alignment: .leading, spacing: 6) {
                Text("快捷键").font(.headline)
                HStack(spacing: 8) {
                    Text("唤出剪贴板：")
                    Button(action: startRecording) {
                        Text(recording ? "按下按键…" : (display.isEmpty ? "未设置" : display))
                            .frame(minWidth: 96)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Color(NSColor.controlBackgroundColor))
                            .cornerRadius(6)
                    }
                    .buttonStyle(.plain)
                    if recording {
                        Button("取消") { stopRecording(cancel: true) }
                    }
                }
                Text("在任意应用中按下该组合键即可唤起剪贴板浮窗；App 在前台时无需授权即可使用。")
                    .font(.caption).foregroundColor(.secondary)
                Button("打开「辅助功能」设置（后台全局快捷键必需）") { openAccessibility() }
                    .font(.caption)
                Button("测试唤出剪贴板") { ClipboardPanelController.shared.toggle(store: store) }
                    .font(.caption)
            }

            // 剪贴板样式
            VStack(alignment: .leading, spacing: 6) {
                Text("剪贴板样式").font(.headline)
                Picker("样式", selection: $styleRaw) {
                    ForEach(ClipboardStyle.allCases) { s in
                        Text(s.label).tag(s.rawValue)
                    }
                }
                .pickerStyle(.segmented)
                Text("快捷键唤出的浮窗与主窗口剪贴板均采用此样式。")
                    .font(.caption).foregroundColor(.secondary)
            }

            Spacer()
            HStack {
                Spacer()
                Button("完成") { presentationMode.wrappedValue.dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460, height: 400)
        .toolbar {
            Button(action: { presentationMode.wrappedValue.dismiss() }) {
                Label("关闭", systemImage: "xmark.circle.fill")
            }
        }
    }

    func startRecording() {
        recording = true
        HotkeyManager.shared.stop()
        monitorToken = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { // Esc 取消
                self.stopRecording(cancel: true)
                return nil
            }
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            HotkeyManager.shared.modifiers = mods
            HotkeyManager.shared.keyCode = event.keyCode
            let str = Self.displayString(for: event)
            UserDefaults.standard.set(str, forKey: "hotkeyDisplay")
            self.display = str
            self.stopRecording(cancel: false)
            return nil
        }
    }

    func stopRecording(cancel: Bool) {
        recording = false
        if let token = monitorToken {
            NSEvent.removeMonitor(token)
            monitorToken = nil
        }
        HotkeyManager.shared.start()
    }

    static func displayString(for event: NSEvent) -> String {
        var s = ""
        let m = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if m.contains(.control) { s += "⌃" }
        if m.contains(.option) { s += "⌥" }
        if m.contains(.shift) { s += "⇧" }
        if m.contains(.command) { s += "⌘" }
        if let c = event.charactersIgnoringModifiers?.uppercased(), !c.isEmpty {
            s += c
        } else {
            s += "键\(event.keyCode)"
        }
        return s
    }

    func openAccessibility() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}

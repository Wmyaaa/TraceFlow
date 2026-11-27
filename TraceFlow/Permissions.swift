import Foundation
import SwiftUI
import ApplicationServices
import AppKit

enum Permissions {
    /// 辅助功能授权：全局快捷键监听与 CGEvent 模拟 Cmd+V 均依赖此权限
    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func requestPrompt() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static func openAccessibilitySettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
            "x-apple.systempreferences:com.apple.preference.security?Privacy"
        ]
        for value in candidates {
            if let url = URL(string: value), NSWorkspace.shared.open(url) { return }
        }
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
                Button("打开系统设置") { Permissions.openAccessibilitySettings() }
                Button(trusted ? "完成" : "请求授权") {
                    if trusted { finish() } else { Permissions.requestPrompt() }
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

import Foundation
import SwiftUI
import AppKit
import ServiceManagement

@main
struct TraceFlowApp: App {

    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    @StateObject private var store: Store
    @StateObject private var tabs: EditorTabs

    init() {
        AppPaths.ensure()
        // 清理上次崩溃 / 强退遗留的 UTF-16 转码缓存（此时还没有任何会话在使用）
        LargeFile.purgeStaleCaches()
        // ContentView 依赖这两个环境对象：先用局部变量完成装配，再赋给 @StateObject
        let shared = Store()
        _store = StateObject(wrappedValue: shared)
        let tabsInstance = EditorTabs(store: shared)
        _tabs = StateObject(wrappedValue: tabsInstance)
        AppServices.tabs = tabsInstance
        SettingsWindowManager.shared.store = shared
        MainWindowManager.shared.store = shared
        MainWindowManager.shared.tabs = tabsInstance

        // 剪贴板监听
        let monitor = ClipboardMonitor()
        monitor.onCapture = { [weak shared] item, bookmark, tags in
            DispatchQueue.main.async {
                shared?.ingest(item, bookmark: bookmark, tags: tags)
            }
        }
        AppServices.monitor = monitor
        monitor.start()

        // 全局热键回调（⌥V 唤出悬浮面板 / 快速纯文本粘贴）
        HotkeyManager.shared.onWake = {
            DispatchQueue.main.async { FloatingPanelController.shared.toggle() }
        }
        HotkeyManager.shared.onQuickPaste = {
            DispatchQueue.main.async { FloatingPanelController.shared.quickPastePlainText() }
        }
        // 注意：不要在 init（applicationDidFinishLaunching 之前）安装任何 NSEvent 监听——
        // 启动早期注册全局键盘监听会破坏本 app 的鼠标/键盘事件投递。
        // 热键监听在启动完成后由 AppDelegate 注册；权限变化时由 ensureRegistered 重建。
        FloatingPanelController.shared.attach(store: shared)
    }

    var body: some Scene {
        // 方案 A：由 MainWindowManager 直接托管无系统标题栏的 TraceFlowMainWindow，
        // 彻底避免 macOS 12 Monterey 及新系统自动创建 NSTitlebarContainerView 导致的黑线与遮挡问题
        Settings {
            EmptyView()
        }
        // 接管 macOS 顶栏「设置…」：与应用内齿轮按钮打开的是同一个设置窗口
        .commands {
            // 文件菜单：让快捷键可被发现（⌘S / ⌘O / ⌘T / ⌘W 仍由编辑区处理）
            CommandGroup(after: .newItem) {
                Button("新建程序流程图 (.tfflow)") { tabs.openNew(ext: DocumentKind.flowchart.rawValue) }
                Divider()
                Menu("打开最近") {
                    if tabs.recentFileURLs.isEmpty {
                        Text("暂无最近打开的文件")
                    } else {
                        ForEach(tabs.recentFileURLs, id: \.self) { url in
                            Button(url.lastPathComponent) { tabs.open(url: url) }
                        }
                        Divider()
                        Button("清除菜单") { tabs.clearRecentFiles() }
                    }
                }
                Button("另存为…") { tabs.saveActiveAs() }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                Button("全部保存") { tabs.saveAll() }
                    .keyboardShortcut("s", modifiers: [.command, .option])
                Button("从磁盘重新加载") { tabs.reloadActiveFromDisk() }
                Divider()
                Button("恢复刚关闭的标签") { tabs.reopenLastClosed() }
                    .keyboardShortcut("t", modifiers: [.command, .shift])
                Button("下一个标签") { tabs.selectAdjacent(forward: true) }
                    .keyboardShortcut("]", modifiers: [.command, .shift])
                Button("上一个标签") { tabs.selectAdjacent(forward: false) }
                    .keyboardShortcut("[", modifiers: [.command, .shift])
                Button("下一个标签（⌃Tab）") { tabs.selectAdjacent(forward: true) }
                    .keyboardShortcut(.tab, modifiers: .control)
                Button("上一个标签（⌃⇧Tab）") { tabs.selectAdjacent(forward: false) }
                    .keyboardShortcut(.tab, modifiers: [.control, .shift])
                ForEach(1..<10) { n in
                    Button("切换到标签 \(n)") { tabs.select(number: n) }
                        .keyboardShortcut(KeyEquivalent(Character(String(n))), modifiers: .command)
                }
            }
            CommandGroup(replacing: .appSettings) {
                Button("设置…") {
                    SettingsWindowManager.shared.show()
                }
                .keyboardShortcut(",", modifiers: .command)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let openFilesNotificationName = Notification.Name("com.traceflow.app.openFiles")
    private var isDuplicateInstance = false
    private var distributedObserver: NSObjectProtocol?

    /// 显式声明支持 secure coding 的 state restoration，避免 macOS 12 的 NSPersistentUI 崩溃
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        if let existing = findExistingInstance() {
            isDuplicateInstance = true
            // 先把已收到的待打开文件转发给正在运行的主实例
            forwardToExistingInstance(existing, urls: AppServices.pendingOpenFiles)
            AppServices.pendingOpenFiles.removeAll()
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 单实例兜底：即使本机存在不同路径的 TraceFlow.app（如 /Applications 与 Xcode DerivedData），
        // 也不允许同时运行两个实例，直接把待打开文件转发给主实例后退出当前重复进程。
        if isDuplicateInstance, let existing = findExistingInstance() {
            forwardToExistingInstance(existing, urls: AppServices.pendingOpenFiles)
            AppServices.pendingOpenFiles.removeAll()
            DispatchQueue.main.async {
                NSApp.terminate(nil)
            }
            return
        }

        // 监听来自重复实例转发的文件打开请求
        distributedObserver = DistributedNotificationCenter.default().addObserver(
            forName: Self.openFilesNotificationName,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let paths = note.userInfo?["paths"] as? [String] ?? []
            let urls = paths.map { URL(fileURLWithPath: $0) }
            if urls.isEmpty {
                NSApp.activate(ignoringOtherApps: true)
                MainWindowManager.shared.show()
            } else {
                self?.openIncomingURLs(urls)
            }
        }

        NSApp.setActivationPolicy(.regular)
        let launchedAtLogin = LaunchAtLogin.isLaunchedAtLogin()
        let launchSilently = UserDefaults.standard.object(forKey: SettingsKey.launchAtLoginSilently) as? Bool ?? true
        let hasPendingFiles = !AppServices.pendingOpenFiles.isEmpty

        if launchedAtLogin && launchSilently && !hasPendingFiles {
            // 开机自启且开启静默启动：仅后台驻留，保持剪贴板监听与菜单栏图标，不弹出主窗口
            tfLog("开机自启静默启动：主窗口保持后台隐藏", category: "SYS")
        } else {
            NSApp.activate(ignoringOtherApps: true)
            // 立即创建并展示自定义无标题栏主窗口
            MainWindowManager.shared.show()
        }

        // 启动早期暂存的文件此时打开（放在主窗口创建之后，确保标签页与编辑视图立即可见）
        flushPendingOpenFiles()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            // 全局热键监听必须在启动完全完成之后注册
            HotkeyManager.shared.start()
        }
        // 状态栏图标按用户偏好显示（静默开机自启时保证菜单栏图标可见以便随时唤起）
        let showIcon = (launchedAtLogin && launchSilently)
            ? true
            : (UserDefaults.standard.object(forKey: SettingsKey.showMenuBarIcon) as? Bool ?? true)
        StatusBarController.shared.apply(showIcon)
    }

    /// 现代 macOS / SwiftUI 生命周期下「右键打开方式 / 双击文件 / 拖到 Dock」的主回调
    func application(_ application: NSApplication, open urls: [URL]) {
        let fileURLs = urls.filter { $0.isFileURL }
        guard !fileURLs.isEmpty else { return }
        if isDuplicateInstance, let existing = findExistingInstance() {
            forwardToExistingInstance(existing, urls: fileURLs)
            return
        }
        openIncomingURLs(fileURLs)
    }

    /// 兼容旧版回调：单文件打开
    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        let url = URL(fileURLWithPath: filename)
        if isDuplicateInstance, let existing = findExistingInstance() {
            forwardToExistingInstance(existing, urls: [url])
            return true
        }
        openIncomingURLs([url])
        return true
    }

    /// 兼容旧版回调：多文件打开
    func application(_ application: NSApplication, openFiles filenames: [String]) {
        let urls = filenames.map { URL(fileURLWithPath: $0) }
        if isDuplicateInstance, let existing = findExistingInstance() {
            forwardToExistingInstance(existing, urls: urls)
            application.reply(toOpenOrPrint: .success)
            return
        }
        openIncomingURLs(urls)
        application.reply(toOpenOrPrint: .success)
    }

    private func openIncomingURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        DispatchQueue.main.async {
            if let tabs = AppServices.tabs {
                NSApp.activate(ignoringOtherApps: true)
                MainWindowManager.shared.show()
                for url in urls {
                    tabs.open(url: url)
                }
            } else {
                AppServices.pendingOpenFiles.append(contentsOf: urls)
            }
        }
    }

    private func flushPendingOpenFiles() {
        guard let tabs = AppServices.tabs, !AppServices.pendingOpenFiles.isEmpty else { return }
        let urls = AppServices.pendingOpenFiles
        AppServices.pendingOpenFiles.removeAll()
        for url in urls { tabs.open(url: url) }
    }

    private func findExistingInstance() -> NSRunningApplication? {
        guard let bundleID = Bundle.main.bundleIdentifier else { return nil }
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .first { $0 != NSRunningApplication.current && !$0.isTerminated }
    }

    private func forwardToExistingInstance(_ existing: NSRunningApplication, urls: [URL]) {
        let paths = urls.map(\.path)
        DistributedNotificationCenter.default().postNotificationName(
            Self.openFilesNotificationName,
            object: nil,
            userInfo: ["paths": paths],
            deliverImmediately: true
        )
        existing.activate(options: [.activateIgnoringOtherApps])
    }

    /// 关闭主窗口后继续后台驻留，保持剪贴板监听
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// 点击 Dock 图标时若主窗口已关闭，自动重新打开主窗口
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            MainWindowManager.shared.show()
        }
        return true
    }

    /// 退出前确认未保存的修改：保存 / 取消 / 不保存
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let dirty = AppServices.tabs?.sessions.filter { $0.needsSavePrompt } ?? []
        let keep = AppServices.tabs?.store.keepUnsavedOnQuit ?? false
        // 「退出时保留未保存内容」：不弹窗，把草稿写盘后直接退出
        if keep {
            AppServices.tabs?.prepareForTermination(keepUnsaved: true)
            return .terminateNow
        }
        guard !dirty.isEmpty else {
            AppServices.tabs?.prepareForTermination(keepUnsaved: false)
            return .terminateNow
        }

        let alert = NSAlert()
        alert.messageText = "退出 TraceFlow 前是否保存修改？"
        let missing = dirty.filter { $0.isMissingOnDisk && !$0.isDirty }.count
        alert.informativeText = "有 \(dirty.count) 个文档存在未保存的修改或原文件已被删除"
            + (missing > 0 ? "（其中 \(missing) 个已从磁盘删除，保存将另存为）" : "")
            + "。如果不保存，内容将会丢失。"
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "不保存")

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            for session in dirty { session.save() }
            // 未命名文档在保存面板中点了「取消」时仍是脏状态，此时不要退出
            if AppServices.tabs?.sessions.contains(where: { $0.needsSavePrompt }) == true {
                return .terminateCancel
            }
            AppServices.tabs?.prepareForTermination(keepUnsaved: false)
            return .terminateNow
        case .alertThirdButtonReturn:
            AppServices.tabs?.prepareForTermination(keepUnsaved: false)
            return .terminateNow
        default:
            return .terminateCancel
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        HotkeyManager.shared.stop()
        AppServices.monitor?.stop()
    }
}

private enum AppServices {
    static var monitor: ClipboardMonitor?
    static var tabs: EditorTabs?
    /// 启动早期 tabs 尚未就绪时，暂存待打开的文件
    static var pendingOpenFiles: [URL] = []
}

// MARK: - 开机自启（macOS 13+ SMAppService + macOS 12 / 本地签名降级 LaunchAgent 双引擎）

enum LaunchAtLoginStatus: Equatable {
    case enabled
    case requiresApproval
    case disabled
}

struct LaunchAtLoginResult {
    let status: LaunchAtLoginStatus
    let errorMessage: String?
    let usedLaunchAgent: Bool
}

enum LaunchAtLogin {
    static let launchArgument = "--launched-at-login"

    private static var agentLabel: String {
        let bid = Bundle.main.bundleIdentifier ?? "com.traceflow.app"
        return "\(bid).launchatlogin"
    }

    private static var agentPlistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(agentLabel).plist")
    }

    private static var hasLaunchAgentPlist: Bool {
        FileManager.default.fileExists(atPath: agentPlistURL.path)
    }

    /// 判断本次进程是否由系统开机登录项启动
    static func isLaunchedAtLogin() -> Bool {
        if CommandLine.arguments.contains(launchArgument) {
            return true
        }
        if let event = NSAppleEventManager.shared().currentAppleEvent,
           event.eventID == kAEOpenApplication,
           let prop = event.paramDescriptor(forKeyword: keyAEPropData),
           prop.enumCodeValue == keyAELaunchedAsLogInItem {
            return true
        }
        return false
    }

    static var currentStatus: LaunchAtLoginStatus {
        if #available(macOS 13.0, *) {
            switch SMAppService.mainApp.status {
            case .enabled:
                return .enabled
            case .requiresApproval:
                return .requiresApproval
            default:
                return hasLaunchAgentPlist ? .enabled : .disabled
            }
        }
        return hasLaunchAgentPlist ? .enabled : .disabled
    }

    static var isEnabled: Bool {
        currentStatus == .enabled || currentStatus == .requiresApproval
    }

    @discardableResult
    static func setEnabled(_ enabled: Bool) -> LaunchAtLoginResult {
        if enabled {
            if #available(macOS 13.0, *) {
                do {
                    try SMAppService.mainApp.register()
                    let status = SMAppService.mainApp.status
                    if status == .enabled || status == .requiresApproval {
                        removeLaunchAgentPlist()
                        tfLog("开机自启已通过 SMAppService 注册，状态: \(status)", category: "SYS")
                        return LaunchAtLoginResult(
                            status: status == .enabled ? .enabled : .requiresApproval,
                            errorMessage: nil,
                            usedLaunchAgent: false
                        )
                    }
                } catch {
                    tfLog("SMAppService 注册失败，自动降级为 LaunchAgent: \(error)", category: "SYS")
                }
            }
            // macOS 12 或本地开发签名导致 SMAppService 不可用时，写入用户级 LaunchAgent
            do {
                try writeLaunchAgentPlist()
                tfLog("开机自启已通过 LaunchAgent 写入: \(agentPlistURL.path)", category: "SYS")
                return LaunchAtLoginResult(status: .enabled, errorMessage: nil, usedLaunchAgent: true)
            } catch {
                tfLog("写入 LaunchAgent 失败: \(error)", category: "SYS")
                return LaunchAtLoginResult(
                    status: currentStatus,
                    errorMessage: "启用开机自启失败：\(error.localizedDescription)",
                    usedLaunchAgent: true
                )
            }
        } else {
            var lastError: Error? = nil
            if #available(macOS 13.0, *) {
                let st = SMAppService.mainApp.status
                if st == .enabled || st == .requiresApproval {
                    do {
                        try SMAppService.mainApp.unregister()
                    } catch {
                        lastError = error
                        tfLog("SMAppService 注销失败: \(error)", category: "SYS")
                    }
                }
            }
            removeLaunchAgentPlist()
            let now = currentStatus
            let msg = (now != .disabled && lastError != nil)
                ? "禁用开机自启失败：\(lastError!.localizedDescription)"
                : nil
            return LaunchAtLoginResult(status: now, errorMessage: msg, usedLaunchAgent: false)
        }
    }

    static func openSystemLoginItemsSettings() {
        if #available(macOS 13.0, *) {
            SMAppService.openSystemSettingsLoginItems()
        } else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.users") {
            NSWorkspace.shared.open(url)
        }
    }

    private static func writeLaunchAgentPlist() throws {
        let dir = agentPlistURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let bundlePath = Bundle.main.bundlePath
        let plist: [String: Any] = [
            "Label": agentLabel,
            "ProgramArguments": ["/usr/bin/open", "-a", bundlePath, "--args", launchArgument],
            "RunAtLoad": true,
            "KeepAlive": false,
            "ProcessType": "Interactive"
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: agentPlistURL, options: .atomic)
    }

    private static func removeLaunchAgentPlist() {
        if FileManager.default.fileExists(atPath: agentPlistURL.path) {
            try? FileManager.default.removeItem(at: agentPlistURL)
        }
    }
}

// MARK: - 窗口分屏与多屏移动动作

enum WindowSnapAction {
    case leftHalf
    case rightHalf
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight
    case fillVisible
    case center
    case restore
    case moveToScreen(NSScreen)
}

// MARK: - 纯无边框可输入主窗口（方案 A：无系统标题栏，同时支持原生全屏与最小化）

final class TraceFlowMainWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

// MARK: - 拖动至屏幕顶部时的铺满可用区预览蒙层

private final class SnapPreviewOverlayController {
    private var panel: NSPanel?
    private var lastFrame: NSRect = .zero

    func show(in visibleFrame: NSRect) {
        let insetFrame = visibleFrame.insetBy(dx: 6, dy: 6)
        if let existing = panel {
            if lastFrame != insetFrame {
                lastFrame = insetFrame
                existing.setFrame(insetFrame, display: true, animate: true)
            }
            if !existing.isVisible {
                existing.alphaValue = 0
                existing.orderFrontRegardless()
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.12
                    existing.animator().alphaValue = 1
                }
            }
            return
        }

        let win = NSPanel(
            contentRect: insetFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = false
        win.ignoresMouseEvents = true
        win.level = .floating
        win.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]

        let view = NSView(frame: NSRect(origin: .zero, size: insetFrame.size))
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor(calibratedRed: 0.23, green: 0.51, blue: 0.96, alpha: 0.16).cgColor
        view.layer?.borderColor = NSColor(calibratedRed: 0.38, green: 0.65, blue: 0.98, alpha: 0.72).cgColor
        view.layer?.borderWidth = 2.0
        view.layer?.cornerRadius = 12
        view.autoresizingMask = [.width, .height]
        win.contentView = view

        lastFrame = insetFrame
        panel = win
        win.alphaValue = 0
        win.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            win.animator().alphaValue = 1
        }
    }

    func hide() {
        guard let existing = panel else { return }
        existing.orderOut(nil)
        panel = nil
        lastFrame = .zero
    }
}

// MARK: - 主窗口管理（方案 A：无系统标题栏 + 自绘红黄绿 + 分屏/多屏 + 顶部拖拽铺满）

final class MainWindowManager: NSObject, ObservableObject, NSWindowDelegate {
    static let shared = MainWindowManager()

    weak var store: Store?
    weak var tabs: EditorTabs?

    @Published private(set) var isKeyWindow: Bool = true
    @Published private(set) var isFullScreen: Bool = false
    @Published private(set) var canRestoreFrame: Bool = false

    private weak var registeredWindow: NSWindow?
    private var retainedWindow: TraceFlowMainWindow?

    /// 铺满可用区或分屏前记住的常规窗口尺寸，便于还原
    private var savedNormalFrame: NSRect? {
        didSet { canRestoreFrame = savedNormalFrame != nil }
    }
    private var isSnappedOrFilled: Bool = false

    /// 拖动吸附状态
    private let snapOverlay = SnapPreviewOverlayController()
    private var dragMoveObserver: NSObjectProtocol?
    private var pendingTopSnapScreen: NSScreen?

    func register(_ window: NSWindow) {
        guard isCandidateMainWindow(window) else { return }
        registeredWindow = window
    }

    func configure(_ window: NSWindow) {
        guard isCandidateMainWindow(window) else { return }
        registeredWindow = window
        if !(window.styleMask.contains(.fullScreen)) {
            applyBorderlessChrome(to: window)
        }
    }

    private func applyBorderlessChrome(to window: NSWindow) {
        if window.styleMask.contains(.titled) {
            window.styleMask.remove(.titled)
        }
        window.styleMask.formUnion([.borderless, .resizable, .miniaturizable, .closable])
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isMovableByWindowBackground = false
        window.acceptsMouseMovedEvents = true
        window.invalidateShadow()
    }

    func findLiveMainWindow() -> NSWindow? {
        if let win = retainedWindow, win.contentView != nil {
            return win
        }
        if let win = registeredWindow,
           NSApp.windows.contains(win),
           isCandidateMainWindow(win),
           (win.isVisible || win.isMiniaturized) {
            return win
        }
        return nil
    }

    func show() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            NSApp.setActivationPolicy(.regular)
            NSApp.unhide(nil)

            let target: NSWindow
            if let existing = self.findLiveMainWindow() {
                target = existing
            } else if let created = self.createMainWindow() {
                target = created
            } else {
                NSRunningApplication.current.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
                NSApp.activate(ignoringOtherApps: true)
                return
            }

            if target.isMiniaturized {
                target.deminiaturize(nil)
            }
            NSRunningApplication.current.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
            NSApp.activate(ignoringOtherApps: true)
            target.orderFrontRegardless()
            target.makeKeyAndOrderFront(nil)
            self.isKeyWindow = true
        }
    }

    // MARK: 自绘红黄绿按钮核心动作

    func closeMainWindow() {
        WindowSnapMenuController.shared.hideImmediately()
        guard let win = findLiveMainWindow() else { return }
        if win.styleMask.contains(.fullScreen) {
            win.toggleFullScreen(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                win.orderOut(nil)
                self?.switchToAccessoryIfNoRegularWindowVisible()
            }
        } else {
            win.orderOut(nil)
            switchToAccessoryIfNoRegularWindowVisible()
        }
    }

    /// 当主窗口与设置窗口均关闭后，切为 .accessory 隐藏 Dock 图标，仅保留 Menubar 图标后台常驻
    func switchToAccessoryIfNoRegularWindowVisible() {
        DispatchQueue.main.async {
            let mainVisible = self.retainedWindow?.isVisible ?? false
            let settingsVisible = SettingsWindowManager.shared.currentWindow?.isVisible ?? false
            if !mainVisible && !settingsVisible {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }

    func miniaturizeMainWindow() {
        WindowSnapMenuController.shared.hideImmediately()
        guard let win = findLiveMainWindow() else { return }
        if win.styleMask.contains(.fullScreen) { return }
        // macOS 上纯无边框窗口调用 miniaturize 需要临时带有 .titled，还原后在 windowDidDeminiaturize 立即移除
        if !win.styleMask.contains(.titled) {
            win.styleMask.insert(.titled)
        }
        win.miniaturize(nil)
    }

    /// 点击绿灯：切换 macOS 原生系统全屏
    func toggleFullScreen() {
        WindowSnapMenuController.shared.hideImmediately()
        guard let win = findLiveMainWindow() else { return }
        let entering = !win.styleMask.contains(.fullScreen)
        if entering {
            if !isSnappedOrFilled {
                savedNormalFrame = win.frame
            }
            if !win.styleMask.contains(.titled) {
                win.styleMask.insert(.titled)
                win.titlebarAppearsTransparent = true
                win.titleVisibility = .hidden
                win.titlebarSeparatorStyle = .none
            }
        }
        win.toggleFullScreen(nil)
    }

    // MARK: 窗口分屏、铺满可用区、居中、还原与跨屏移动

    func toggleFillOrRestore(_ window: NSWindow? = nil) {
        guard let win = window ?? findLiveMainWindow() else { return }
        guard !win.styleMask.contains(.fullScreen) else { return }
        let screen = win.screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return }

        let alreadyFilled = abs(win.frame.width - visible.width) <= 4
            && abs(win.frame.height - visible.height) <= 4
            && abs(win.frame.minX - visible.minX) <= 4
            && abs(win.frame.minY - visible.minY) <= 4

        if alreadyFilled, savedNormalFrame != nil {
            applySnap(.restore, to: win)
        } else {
            applySnap(.fillVisible, to: win)
        }
    }

    func applySnap(_ action: WindowSnapAction, to window: NSWindow? = nil, targetScreen: NSScreen? = nil) {
        WindowSnapMenuController.shared.hideImmediately()
        guard let win = window ?? findLiveMainWindow() else { return }

        // 若当前在系统全屏，先退出全屏再执行分屏/移动
        if win.styleMask.contains(.fullScreen) {
            win.toggleFullScreen(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in
                self?.applySnap(action, to: win, targetScreen: targetScreen)
            }
            return
        }

        let screen = targetScreen ?? win.screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return }

        switch action {
        case .restore:
            if let saved = savedNormalFrame {
                isSnappedOrFilled = false
                win.setFrame(saved, display: true, animate: true)
            } else {
                applySnap(.center, to: win, targetScreen: screen)
            }
            return

        case .moveToScreen(let dest):
            let dv = dest.visibleFrame
            let cur = win.frame
            let w = min(cur.width, max(win.minSize.width, (dv.width * 0.86).rounded()))
            let h = min(cur.height, max(win.minSize.height, (dv.height * 0.86).rounded()))
            let x = (dv.minX + (dv.width - w) / 2).rounded()
            let y = (dv.minY + (dv.height - h) / 2).rounded()
            isSnappedOrFilled = false
            win.setFrame(NSRect(x: x, y: y, width: w, height: h), display: true, animate: true)
            return

        default:
            break
        }

        if !isSnappedOrFilled {
            savedNormalFrame = win.frame
        }

        let halfW = (visible.width / 2).rounded()
        let halfH = (visible.height / 2).rounded()
        let rightW = visible.width - halfW
        let topH = visible.height - halfH

        let targetFrame: NSRect
        switch action {
        case .leftHalf:
            targetFrame = NSRect(x: visible.minX, y: visible.minY, width: halfW, height: visible.height)
            isSnappedOrFilled = true
        case .rightHalf:
            targetFrame = NSRect(x: visible.minX + halfW, y: visible.minY, width: rightW, height: visible.height)
            isSnappedOrFilled = true
        case .topLeft:
            targetFrame = NSRect(x: visible.minX, y: visible.minY + halfH, width: halfW, height: topH)
            isSnappedOrFilled = true
        case .topRight:
            targetFrame = NSRect(x: visible.minX + halfW, y: visible.minY + halfH, width: rightW, height: topH)
            isSnappedOrFilled = true
        case .bottomLeft:
            targetFrame = NSRect(x: visible.minX, y: visible.minY, width: halfW, height: halfH)
            isSnappedOrFilled = true
        case .bottomRight:
            targetFrame = NSRect(x: visible.minX + halfW, y: visible.minY, width: rightW, height: halfH)
            isSnappedOrFilled = true
        case .fillVisible:
            targetFrame = visible
            isSnappedOrFilled = true
        case .center:
            let base = savedNormalFrame ?? NSRect(x: 0, y: 0, width: 960, height: 640)
            let w = min(max(win.minSize.width, base.width), visible.width)
            let h = min(max(win.minSize.height, base.height), visible.height)
            let x = (visible.minX + (visible.width - w) / 2).rounded()
            let y = (visible.minY + (visible.height - h) / 2).rounded()
            targetFrame = NSRect(x: x, y: y, width: w, height: h)
            isSnappedOrFilled = false
        case .restore, .moveToScreen:
            return
        }

        win.setFrame(targetFrame, display: true, animate: true)
    }

    // MARK: 拖动窗口至屏幕顶部自动铺满可用区

    func beginWindowDrag(for window: NSWindow) {
        WindowSnapMenuController.shared.hideImmediately()
        pendingTopSnapScreen = nil
        if let obs = dragMoveObserver {
            NotificationCenter.default.removeObserver(obs)
            dragMoveObserver = nil
        }
        dragMoveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: window,
            queue: .main
        ) { [weak self, weak window] _ in
            guard let self, let window else { return }
            self.evaluateTopEdgeSnap(for: window)
        }
    }

    func endWindowDrag(for window: NSWindow) {
        if let obs = dragMoveObserver {
            NotificationCenter.default.removeObserver(obs)
            dragMoveObserver = nil
        }
        evaluateTopEdgeSnap(for: window)
        let snapScreen = pendingTopSnapScreen
        pendingTopSnapScreen = nil
        snapOverlay.hide()

        if let snapScreen {
            applySnap(.fillVisible, to: window, targetScreen: snapScreen)
        } else {
            // 拖离顶部后解除铺满标记，以便后续再次铺满前能记住最新普通位置
            isSnappedOrFilled = false
        }
    }

    private func evaluateTopEdgeSnap(for window: NSWindow) {
        guard !window.styleMask.contains(.fullScreen) else {
            pendingTopSnapScreen = nil
            snapOverlay.hide()
            return
        }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) })
            ?? window.screen
            ?? NSScreen.main
        guard let screen else {
            pendingTopSnapScreen = nil
            snapOverlay.hide()
            return
        }
        // 鼠标拖至当前屏幕可用区顶边（菜单栏下沿附近 8pt 内）即触发铺满可用区预览
        let topTriggerY = screen.visibleFrame.maxY - 8
        if mouse.y >= topTriggerY {
            pendingTopSnapScreen = screen
            snapOverlay.show(in: screen.visibleFrame)
        } else {
            pendingTopSnapScreen = nil
            snapOverlay.hide()
        }
    }

    // MARK: NSWindowDelegate

    func windowDidBecomeKey(_ notification: Notification) {
        isKeyWindow = true
    }

    func windowDidResignKey(_ notification: Notification) {
        isKeyWindow = false
        WindowSnapMenuController.shared.hideImmediately()
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        isFullScreen = true
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        isFullScreen = false
        if let win = notification.object as? NSWindow {
            applyBorderlessChrome(to: win)
        }
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        if let win = notification.object as? NSWindow {
            applyBorderlessChrome(to: win)
        }
    }

    private func isCandidateMainWindow(_ window: NSWindow) -> Bool {
        if window is NSPanel { return false }
        if let settingsWin = SettingsWindowManager.shared.currentWindow, window === settingsWin { return false }
        if !window.canBecomeKey { return false }
        let className = NSStringFromClass(type(of: window))
        if className.contains("StatusBar") || className.contains("Popover") || className.contains("Menu") {
            return false
        }
        return true
    }

    private func createMainWindow() -> TraceFlowMainWindow? {
        guard let store = store, let tabs = tabs else { return nil }
        let root = ContentView()
            .environmentObject(store)
            .environmentObject(tabs)
            .frame(minWidth: 720, idealWidth: 960, minHeight: 460, idealHeight: 640)
        let controller = NSHostingController(rootView: root)

        let win = TraceFlowMainWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 640),
            styleMask: [.borderless, .resizable, .miniaturizable, .closable],
            backing: .buffered,
            defer: false
        )
        win.contentViewController = controller
        win.title = "TraceFlow"
        win.isReleasedWhenClosed = false
        win.collectionBehavior = [.fullScreenPrimary, .managed]
        win.minSize = NSSize(width: 720, height: 460)
        win.setContentSize(NSSize(width: 960, height: 640))
        win.center()
        win.delegate = self
        applyBorderlessChrome(to: win)

        retainedWindow = win
        registeredWindow = win
        return win
    }
}

// MARK: - 状态栏图标

/// Store.showMenuBarIcon 的 didSet 会调用 apply；由 Store 创建时自动同步
/// 连接 macOS 顶栏原生菜单与主窗口工作区的动作桥接
final class WorkspaceMenuBridge {
    static let shared = WorkspaceMenuBridge()

    var openFolder: (() -> Void)?
    var closeWorkspace: (() -> Void)?
    var toggleSearch: (() -> Void)?
    var openReferenceDrawer: (() -> Void)?
    var refresh: (() -> Void)?

    private init() {}

    func runInMainWindow(_ action: @escaping () -> Void) {
        DispatchQueue.main.async {
            FloatingPanelController.shared.hide(restoreFocus: false)
            MainWindowManager.shared.show()
            // 若主窗口刚从关闭状态重建，延后一拍确保 SwiftUI 回调注册完毕
            DispatchQueue.main.async {
                action()
            }
        }
    }
}

final class StatusBarController: NSObject, NSMenuDelegate {
    static let shared = StatusBarController()

    private var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?

    func apply(_ show: Bool) {
        if show {
            if statusItem == nil { start() }
        } else {
            stop()
        }
    }

    private func start() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            if let custom = NSImage(named: NSImage.Name("MenuBarIcon")) {
                custom.isTemplate = false
                custom.size = NSSize(width: 18, height: 18)
                button.image = custom
            } else {
                button.image = NSImage(systemSymbolName: "waveform.path.ecg", accessibilityDescription: "TraceFlow")
            }
        }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        rebuildMenu(menu)
        item.menu = menu
        statusMenu = menu
        statusItem = item
    }

    private func stop() {
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
            statusMenu = nil
        }
    }

    // MARK: - NSMenuDelegate（每次点击顶栏图标时按当前编辑器/工作区状态动态刷新）

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuildMenu(menu)
    }

    private func makeItem(
        title: String,
        symbol: String? = nil,
        action: Selector,
        keyEquivalent: String = "",
        modifiers: NSEvent.ModifierFlags = [.command],
        checked: Bool = false,
        enabled: Bool = true,
        representedObject: Any? = nil
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.target = self
        if !keyEquivalent.isEmpty {
            item.keyEquivalentModifierMask = modifiers
        }
        if let symbol, let img = NSImage(systemSymbolName: symbol, accessibilityDescription: title) {
            img.isTemplate = true
            item.image = img
        }
        item.state = checked ? .on : .off
        item.isEnabled = enabled
        item.representedObject = representedObject
        return item
    }

    private func rebuildMenu(_ menu: NSMenu) {
        menu.removeAllItems()

        let tabs = AppServices.tabs
        let activeSession = tabs?.active
        let sidebarVisible = UserDefaults.standard.object(forKey: "tf.sidebarVisible") as? Bool ?? true

        // 1. 打开主窗口
        menu.addItem(makeItem(title: "打开 TraceFlow", symbol: "macwindow", action: #selector(openMain(_:))))
        menu.addItem(.separator())

        // 2. 新建文档类型（与原窗口菜单一致）
        for kind in DocumentKind.allCases {
            menu.addItem(makeItem(
                title: "新建 \(kind.label)",
                symbol: "plus",
                action: #selector(newDocument(_:)),
                keyEquivalent: kind == .markdown ? "t" : "",
                representedObject: kind.rawValue
            ))
        }
        menu.addItem(.separator())

        // 3. 文件与工作区操作
        menu.addItem(makeItem(title: "打开文件…", symbol: "doc", action: #selector(openFile(_:)), keyEquivalent: "o"))
        menu.addItem(makeItem(title: "添加工作文件夹…", symbol: "folder.badge.plus", action: #selector(openWorkspaceFolder(_:))))
        if tabs?.workspaceURL != nil {
            menu.addItem(makeItem(title: "关闭全部工作区", symbol: "folder.badge.minus", action: #selector(closeWorkspace(_:))))
        }
        menu.addItem(makeItem(
            title: sidebarVisible ? "折叠工作区" : "展开工作区",
            symbol: "sidebar.left",
            action: #selector(toggleSidebar(_:)),
            keyEquivalent: "b",
            checked: sidebarVisible
        ))
        menu.addItem(makeItem(
            title: "保存",
            symbol: "square.and.arrow.down",
            action: #selector(saveActive(_:)),
            keyEquivalent: "s",
            enabled: activeSession != nil && activeSession?.isMedia != true
        ))

        // 4. 当前为文本编辑标签页时的视图与工具项
        if let session = activeSession, session.isTextDocument {
            menu.addItem(.separator())
            menu.addItem(makeItem(title: "引用剪贴板", symbol: "link.badge.plus", action: #selector(openReferenceDrawer(_:))))
            menu.addItem(makeItem(title: "搜索 / 替换", symbol: "magnifyingglass", action: #selector(toggleSearch(_:)), keyEquivalent: "f"))
            menu.addItem(.separator())
            menu.addItem(makeItem(title: "大纲", symbol: "list.bullet.indent", action: #selector(toggleOutline(_:)), checked: session.showOutline))
            menu.addItem(makeItem(title: "Markdown 预览", symbol: "doc.richtext", action: #selector(togglePreview(_:)), checked: session.showPreview))
            menu.addItem(makeItem(title: "Minimap", symbol: "sidebar.right", action: #selector(toggleMinimap(_:)), checked: session.showMinimap))
        }

        // 5. 悬浮面板、刷新与设置
        menu.addItem(.separator())
        menu.addItem(makeItem(
            title: "悬浮面板",
            symbol: "rectangle.bottomthird.inset.filled",
            action: #selector(showPanel(_:)),
            keyEquivalent: "v",
            modifiers: [.option]
        ))
        menu.addItem(makeItem(title: "刷新条目与离线状态", symbol: "arrow.clockwise", action: #selector(refreshAll(_:))))
        menu.addItem(makeItem(title: "设置…", symbol: "gear", action: #selector(openSettings(_:)), keyEquivalent: ","))

        // 6. 退出
        menu.addItem(.separator())
        menu.addItem(makeItem(title: "退出", symbol: "power", action: #selector(quit(_:)), keyEquivalent: "q"))
    }

    // MARK: - 菜单动作

    @objc private func openMain(_ sender: Any?) {
        // 等系统顶栏菜单完全收起后再激活并前置/重建主窗口，避免焦点被菜单收起吞掉
        DispatchQueue.main.async {
            FloatingPanelController.shared.hide(restoreFocus: false)
            MainWindowManager.shared.show()
        }
    }

    @objc private func newDocument(_ sender: NSMenuItem) {
        let ext = (sender.representedObject as? String) ?? "md"
        WorkspaceMenuBridge.shared.runInMainWindow {
            AppServices.tabs?.openNew(ext: ext)
        }
    }

    @objc private func openFile(_ sender: Any?) {
        WorkspaceMenuBridge.shared.runInMainWindow {
            AppServices.tabs?.openPanel()
        }
    }

    @objc private func openWorkspaceFolder(_ sender: Any?) {
        WorkspaceMenuBridge.shared.runInMainWindow {
            WorkspaceMenuBridge.shared.openFolder?()
        }
    }

    @objc private func closeWorkspace(_ sender: Any?) {
        DispatchQueue.main.async {
            WorkspaceMenuBridge.shared.closeWorkspace?()
        }
    }

    @objc private func toggleSidebar(_ sender: Any?) {
        WorkspaceMenuBridge.shared.runInMainWindow {
            let current = UserDefaults.standard.object(forKey: "tf.sidebarVisible") as? Bool ?? true
            UserDefaults.standard.set(!current, forKey: "tf.sidebarVisible")
        }
    }

    @objc private func saveActive(_ sender: Any?) {
        DispatchQueue.main.async {
            AppServices.tabs?.active?.save()
        }
    }

    @objc private func openReferenceDrawer(_ sender: Any?) {
        WorkspaceMenuBridge.shared.runInMainWindow {
            WorkspaceMenuBridge.shared.openReferenceDrawer?()
        }
    }

    @objc private func toggleSearch(_ sender: Any?) {
        WorkspaceMenuBridge.shared.runInMainWindow {
            WorkspaceMenuBridge.shared.toggleSearch?()
        }
    }

    @objc private func toggleOutline(_ sender: Any?) {
        WorkspaceMenuBridge.shared.runInMainWindow {
            AppServices.tabs?.active?.showOutline.toggle()
        }
    }

    @objc private func togglePreview(_ sender: Any?) {
        WorkspaceMenuBridge.shared.runInMainWindow {
            AppServices.tabs?.active?.showPreview.toggle()
        }
    }

    @objc private func toggleMinimap(_ sender: Any?) {
        WorkspaceMenuBridge.shared.runInMainWindow {
            AppServices.tabs?.active?.showMinimap.toggle()
        }
    }

    @objc private func showPanel(_ sender: Any?) {
        // 延迟到顶栏菜单完全关闭后唤出抽屉，避免菜单关闭瞬间触发 windowDidResignKey 立即隐藏面板
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
            FloatingPanelController.shared.show(fromMenuBar: true)
        }
    }

    @objc private func refreshAll(_ sender: Any?) {
        DispatchQueue.main.async {
            if let refresh = WorkspaceMenuBridge.shared.refresh {
                refresh()
            } else {
                MainWindowManager.shared.store?.reload()
                MainWindowManager.shared.store?.refreshOfflineStatus()
            }
        }
    }

    @objc private func openSettings(_ sender: Any?) {
        DispatchQueue.main.async {
            FloatingPanelController.shared.hide(restoreFocus: false)
            SettingsWindowManager.shared.show()
        }
    }

    @objc private func quit(_ sender: Any?) {
        NSApp.terminate(nil)
    }
}

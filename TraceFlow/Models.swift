import Foundation
import SwiftUI
import AppKit
import os

// MARK: - 基础枚举

enum ClipKind: String, CaseIterable, Identifiable {
    case text, link, richText, html, image, file, other

    var id: String { rawValue }

    var label: String {
        switch self {
        case .text: return "文本"
        case .link: return "链接"
        case .richText: return "富文本"
        case .html: return "网页"
        case .image: return "图片"
        case .file: return "文件"
        case .other: return "其他"
        }
    }

    var symbol: String {
        switch self {
        case .text: return "text.alignleft"
        case .link: return "link"
        case .richText: return "text.badge.plus"
        case .html: return "globe"
        case .image: return "photo"
        case .file: return "doc"
        case .other: return "square.dashed"
        }
    }

    var tint: Color {
        switch self {
        case .text: return .blue
        case .link: return .cyan
        case .richText: return .purple
        case .html: return .orange
        case .image: return .pink
        case .file: return .green
        case .other: return .gray
        }
    }
}

enum TagColor: String, CaseIterable, Identifiable {
    case red, orange, yellow, green, blue, purple, gray

    var id: String { rawValue }

    var label: String {
        switch self {
        case .red: return "红色"
        case .orange: return "橙色"
        case .yellow: return "黄色"
        case .green: return "绿色"
        case .blue: return "蓝色"
        case .purple: return "紫色"
        case .gray: return "灰色"
        }
    }

    var color: Color {
        switch self {
        case .red: return .red
        case .orange: return .orange
        case .yellow: return .yellow
        case .green: return .green
        case .blue: return .blue
        case .purple: return .purple
        case .gray: return .gray
        }
    }
}

enum RelationType: String {
    case paste = "paste"           // 剪贴板条目 -> 文档（粘贴隐式绑定）
    case reference = "reference"   // 剪贴板条目 -> 文档（@ 显式引用）
    case tag = "tag"               // 剪贴板条目 -> 标签
    case derived = "derived"       // 派生关系
}

enum CapacityMode: String {
    case unlimited
    case limited
}

// MARK: - 数据模型

struct ClipItem: Identifiable, Hashable {
    var id: String
    var kind: ClipKind
    var plain: String
    var primaryPath: String?
    var mediaFile: String?
    var thumbnailFile: String?
    var sourceName: String
    var sourceBundleID: String
    var sourceURL: String?
    var uti: String
    var byteCount: Int
    var createdAt: Date
    var userTags: [String]
    var isFavorite: Bool
    var hasBookmark: Bool

    var autoTags: [String] {
        var tags: [String] = [kind.label]
        if !sourceName.isEmpty { tags.append(sourceName) }
        return tags
    }

    var allTags: [String] {
        Array(Set(autoTags + userTags)).sorted()
    }

    var displayTitle: String {
        let trimmed = plain.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "（空内容）" }
        return trimmed.components(separatedBy: .newlines).first ?? trimmed
    }

    var searchable: String {
        [plain, primaryPath ?? "", sourceName, sourceBundleID, sourceURL ?? "", userTags.joined(separator: " ")]
            .joined(separator: " ").lowercased()
    }
}

struct TagInfo: Identifiable, Hashable {
    var name: String
    var count: Int
    var color: TagColor
    var id: String { name }
}

struct SourceAppInfo: Identifiable, Hashable {
    var key: String       // source_bundle_id（非空优先）或 source_name
    var bundleID: String
    var name: String
    var count: Int
    var id: String { key }
}

struct DocumentInfo: Identifiable, Hashable {
    var id: String
    var title: String
    var path: String
    var createdAt: Date
    var updatedAt: Date
    var lineCount: Int
    var byteCount: Int
}

struct LineageEdge: Identifiable, Hashable {
    var id: Int64
    var sourceID: String
    var targetID: String
    var relationType: RelationType
    var documentID: String
    var anchorID: String
    var createdAt: Date
}

struct SearchHit: Identifiable, Hashable {
    var line: Int
    var column: Int
    var preview: String
    var id: String { "\(line):\(column)" }
}

struct OutlineNode: Identifiable, Hashable {
    var id: String { "\(line):\(text)" }
    var line: Int
    var level: Int
    var text: String
}

// MARK: - 锚点语法
// 采用自包含文本锚点，文档复制/编辑后仍可解析：
// [📎 标签 #来源](traceflow://clip/<clipID>)

enum LineageAnchor {
    static let scheme = "traceflow://clip/"

    /// 生成自包含的内联引用：`[标题 #标签](traceflow://clip/<clipID>)`
    /// 渲染为内联蓝色胶囊，悬停通过 clipID 反查剪贴板展示标签；复制文档后血缘仍可解析。
    static func make(clipID: String, label: String, source: String) -> String {
        "[\(label)](\(scheme)\(clipID))"
    }

    /// 缓存的锚点正则（线程安全，避免每行重复编译）
    private static let regex = try! NSRegularExpression(
        pattern: #"\[([^\]]*)\]\(traceflow://clip/([A-Fa-f0-9\-]+)\)"#,
        options: [])

    /// 快速判断一行里是否可能含锚点（大文件逐行布局时的廉价预检）
    static func hasAnchor(_ text: String) -> Bool {
        text.contains("](traceflow://")
    }

    /// 解析新旧两种锚点：`[¹](...)` 与旧版 `[📎 标签 #来源](...)`
    static func parse(_ text: String) -> [(range: NSRange, clipID: String, label: String)] {
        guard hasAnchor(text) else { return [] }
        let full = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, options: [], range: full).compactMap { match in
            guard match.numberOfRanges >= 3,
                  let labelRange = Range(match.range(at: 1), in: text),
                  let idRange = Range(match.range(at: 2), in: text) else { return nil }
            return (match.range, String(text[idRange]), String(text[labelRange]))
        }
    }

    /// 以「字符列」表示的锚点区间（[start, end)），并拆好标题与标签，供胶囊渲染与光标原子移动使用
    struct Span {
        let start: Int
        let end: Int
        let clipID: String
        let title: String
        let tag: String?
    }

    static func spans(in text: String) -> [Span] {
        guard hasAnchor(text) else { return [] }
        let full = NSRange(text.startIndex..., in: text)
        var result: [Span] = []
        for match in regex.matches(in: text, options: [], range: full) {
            guard match.numberOfRanges >= 3,
                  let whole = Range(match.range, in: text),
                  let labelRange = Range(match.range(at: 1), in: text),
                  let idRange = Range(match.range(at: 2), in: text) else { continue }
            let start = text.distance(from: text.startIndex, to: whole.lowerBound)
            let end = text.distance(from: text.startIndex, to: whole.upperBound)
            let parts = splitLabel(String(text[labelRange]))
            result.append(Span(start: start, end: end, clipID: String(text[idRange]),
                               title: parts.title, tag: parts.tag))
        }
        return result
    }

    /// `标题 #标签` -> (标题, 标签)；兼容旧版 `📎 ` 前缀
    static func splitLabel(_ label: String) -> (title: String, tag: String?) {
        var text = label.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("📎") {
            text = String(text.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        if let r = text.range(of: " #", options: .backwards) {
            let title = String(text[text.startIndex..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
            let tag = String(text[r.upperBound...]).trimmingCharacters(in: .whitespaces)
            if !title.isEmpty { return (title, tag.isEmpty ? nil : tag) }
        }
        return (text, nil)
    }
}

// MARK: - 应用路径

enum AppPaths {
    /// 默认缓存位置（Application Support / TraceFlow）
    static let defaultRoot: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("TraceFlow", isDirectory: true)
    }()

    /// 当前缓存位置：用户可指定数据盘等位置，未指定则用默认位置
    static var root: URL {
        if let path = UserDefaults.standard.string(forKey: SettingsKey.cacheLocation),
           !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return defaultRoot
    }

    static var thumbnails: URL { root.appendingPathComponent("thumbnails", isDirectory: true) }
    static var media: URL { root.appendingPathComponent("media", isDirectory: true) }
    static var documents: URL { root.appendingPathComponent("documents", isDirectory: true) }
    static var cache: URL { root.appendingPathComponent("cache", isDirectory: true) }
    static var appIcons: URL { root.appendingPathComponent("app-icons", isDirectory: true) }
    static var logs: URL { root.appendingPathComponent("logs", isDirectory: true) }
    static var debugLogFile: URL { logs.appendingPathComponent("traceflow-debug.log") }
    static var database: URL { root.appendingPathComponent("traceflow.sqlite") }

    static func ensure() {
        let fm = FileManager.default
        [root, thumbnails, media, documents, cache, appIcons, logs].forEach {
            try? fm.createDirectory(at: $0, withIntermediateDirectories: true)
        }
    }

    static func thumbnailURL(_ name: String) -> URL { thumbnails.appendingPathComponent(name) }
    static func mediaURL(_ name: String) -> URL { media.appendingPathComponent(name) }
    static func appIconURL(bundleID: String) -> URL {
        let safe = bundleID
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: "..", with: "_")
        return appIcons.appendingPathComponent("\(safe).png")
    }
    static var appIconColorsURL: URL { appIcons.appendingPathComponent("colors.json") }

    /// 是否需要迁移：已设置自定义位置，但该位置还不是当前 root（兼容旧版：位置已生效则无需迁移）
    static var hasCustomLocation: Bool {
        if let path = UserDefaults.standard.string(forKey: SettingsKey.cacheLocation) {
            return !path.isEmpty
        }
        return false
    }

    /// 迁移整个数据目录到新位置（旧数据自动迁移）
    static func migrate(to newRoot: URL) -> Bool {
        Database.shared.migrate(to: newRoot)
    }
}

// MARK: - 设置

enum SettingsKey {
    static let capacityMode = "tf.capacityMode"
    static let capacityLimit = "tf.capacityLimit"
    static let showMinimap = "tf.showMinimap"
    static let showInvisibles = "tf.showInvisibles"
    static let markdownPreview = "tf.markdownPreview"
    static let markdownPreviewSync = "tf.markdownPreviewSync"
    static let didOnboard = "tf.didOnboard"
    static let fontSize = "tf.fontSize"
    static let wheelStep = "tf.wheelStep"
    static let cardWidth = "tf.cardWidth"
    static let storageDuration = "tf.storageDuration"
    static let cacheLocation = "tf.cacheLocation"
    static let wakeHotkey = "tf.wakeHotkey"
    static let quickPasteHotkey = "tf.quickPasteHotkey"
    static let launchAtLogin = "tf.launchAtLogin"
    static let launchAtLoginSilently = "tf.launchAtLoginSilently"
    static let showMenuBarIcon = "tf.showMenuBarIcon"
    static let appThemeMode = "tf.app.themeMode"
    static let panelAppearance = "tf.panel.appearance"
    static let panelFollowGlobalTheme = "tf.panel.followGlobalTheme"
    static let panelBackgroundOpacity = "tf.panel.backgroundOpacity"
    static let panelFilterShowAppNames = "tf.panel.filterShowAppNames"
    /// 关闭最后一个标签页时的行为（prompt / blankPage / closeWindow）
    static let actionOnLastTabClosed = "tf.actionOnLastTabClosed"
    /// 是否已经就「关闭最后一个标签页」询问过用户
    static let hasPromptedLastTabAction = "tf.hasPromptedLastTabAction"
    /// 新建文件保存时是否确保末尾换行（默认关闭）
    static let ensureTrailingNewline = "tf.ensureTrailingNewline"
    static let homeEndMovesCursor = "tf.homeEndMovesCursor"
    static let keepUnsavedOnQuit = "tf.keepUnsavedOnQuit"
    static let wordWrap = "tf.wordWrap"
    static let showLineNumbers = "tf.showLineNumbers"
    static let trimTrailingOnSave = "tf.trimTrailingOnSave"
    static let enableSyntaxHighlight = "tf.editor.enableSyntaxHighlight"
    static let editorColorScheme = "tf.editor.colorScheme"
    static let enableDiagnosticsLog = "tf.diagnostics.enabled"
    static let diagramShowGrid = "tf.diagram.showGrid"
    static let diagramSnapToGrid = "tf.diagram.snapToGrid"
    static let diagramGridSize = "tf.diagram.gridSize"
    static let diagramShowGuides = "tf.diagram.showGuides"
    static let diagramDefaultRouting = "tf.diagram.defaultRouting"
    static let diagramAutoLabelDecision = "tf.diagram.autoLabelDecision"
    static let diagramOptionADropMenu = "tf.diagram.optionADropMenu"
    static let diagramExportScale = "tf.diagram.exportScale"
    static let diagramExportBackground = "tf.diagram.exportBackground"
    static let diagramKeyBindings = "tf.diagram.keyBindings"
}


// MARK: - 剪贴板数据块尺寸配置

enum ClipboardCardLayout {
    static let minWidth: Int = 220
    static let maxWidth: Int = 480
    static let defaultWidth: Int = 300
    static let step: Int = 4

    struct Preset: Identifiable, Equatable {
        let label: String
        let width: Int
        var id: Int { width }
    }

    static let presets: [Preset] = [
        Preset(label: "紧凑", width: 252),
        Preset(label: "标准", width: 300),
        Preset(label: "宽幅", width: 360),
        Preset(label: "超宽", width: 420)
    ]

    static func clamp(_ value: Int) -> Int {
        min(max(value, minWidth), maxWidth)
    }
}

// MARK: - 标签页生命周期

enum LastTabAction: String, CaseIterable, Identifiable {
    case prompt = "prompt"
    case blankPage = "blankPage"
    case closeWindow = "closeWindow"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .prompt: return "询问我"
        case .blankPage: return "保留空白页"
        case .closeWindow: return "关闭窗口"
        }
    }
}

// MARK: - 保留时长

enum StorageDuration: String, CaseIterable, Identifiable {
    case days7 = "7d"
    case days30 = "30d"
    case months3 = "3mo"
    case year1 = "1y"
    case forever = "forever"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .days7: return "7 天"
        case .days30: return "30 天"
        case .months3: return "3 个月"
        case .year1: return "1 年"
        case .forever: return "永久"
        }
    }

    /// 保留时长（秒）；永久返回 nil
    var seconds: TimeInterval? {
        switch self {
        case .days7: return 7 * 24 * 3600
        case .days30: return 30 * 24 * 3600
        case .months3: return 90 * 24 * 3600
        case .year1: return 365 * 24 * 3600
        case .forever: return nil
        }
    }
}

// MARK: - 全局热键

struct HotKey: Codable, Equatable {
    var keyCode: UInt16
    var modifiers: UInt
    var keyLabel: String

    static let defaultWake = HotKey(keyCode: 9, modifiers: NSEvent.ModifierFlags.option.rawValue, keyLabel: "V")
    static let defaultQuickPaste = HotKey(keyCode: 9,
                                         modifiers: [NSEvent.ModifierFlags.shift, .command].reduce(0) { $0 | $1.rawValue },
                                         keyLabel: "V")

    var modifierFlags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifiers) }

    var displayString: String {
        var s = ""
        let f = modifierFlags
        if f.contains(.control) { s += "⌃" }
        if f.contains(.option) { s += "⌥" }
        if f.contains(.shift) { s += "⇧" }
        if f.contains(.command) { s += "⌘" }
        s += keyLabel.isEmpty ? "?" : keyLabel.uppercased()
        return s
    }

    /// 拆分为按键帽数组（用于设置界面的 keycap 展示）
    var keycapParts: [String] {
        var parts: [String] = []
        let f = modifierFlags
        if f.contains(.control) { parts.append("⌃") }
        if f.contains(.option) { parts.append("⌥") }
        if f.contains(.shift) { parts.append("⇧") }
        if f.contains(.command) { parts.append("⌘") }
        parts.append(keyLabel.isEmpty ? "?" : keyLabel.uppercased())
        return parts
    }

    static func encode(_ h: HotKey) -> String? {
        (try? JSONEncoder().encode(h)).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func decode(_ s: String?) -> HotKey? {
        guard let s, let data = s.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(HotKey.self, from: data)
    }

    static func label(forKeyCode keyCode: UInt16, characters: String?) -> String {
        switch keyCode {
        case 36, 76: return "⏎"
        case 51: return "⌫"
        case 117: return "⌦"
        case 48: return "⇥"
        case 49: return "Space"
        case 53: return "Esc"
        case 123: return "←"
        case 124: return "→"
        case 125: return "↓"
        case 126: return "↑"
        case 24: return "+"
        case 27: return "-"
        default:
            let raw = (characters ?? "").trimmingCharacters(in: .controlCharacters)
            return raw.isEmpty ? "#\(keyCode)" : raw.uppercased()
        }
    }

    func matches(_ event: NSEvent) -> Bool {
        let relevant: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
        let eventMods = event.modifierFlags.intersection(.deviceIndependentFlagsMask).intersection(relevant)
        let targetMods = modifierFlags.intersection(relevant)
        if keyCode == 51 && targetMods.isEmpty && event.keyCode == 117 && eventMods.isEmpty { return true }
        if keyCode == 36 && event.keyCode == 76 && eventMods == targetMods { return true }
        return event.keyCode == keyCode && eventMods == targetMods
    }
}

// MARK: - 工具

func tfNewID() -> String { UUID().uuidString.uppercased() }

func tfLog(_ message: @autoclosure () -> String, category: String = "APP", level: String = "INFO") {
    let text = message()
    DiagnosticsLogger.shared.log(text, category: category, level: level)
}

/// 生产与调试通用的结构化诊断日志器：同时写入本地轮转日志文件与 Apple Unified Logging (os.Logger)
final class DiagnosticsLogger {
    static let shared = DiagnosticsLogger()

    private let queue = DispatchQueue(label: "com.traceflow.diagnostics", qos: .utility)
    private let osLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.traceflow.app", category: "TraceFlow")
    private let maxLogBytes: UInt64 = 5 * 1024 * 1024 // 5 MB 自动轮转
    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    var isEnabled: Bool {
        if UserDefaults.standard.object(forKey: SettingsKey.enableDiagnosticsLog) == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: SettingsKey.enableDiagnosticsLog)
    }

    var logFileURL: URL { AppPaths.debugLogFile }

    func log(_ message: String, category: String = "APP", level: String = "INFO") {
        let enabled = isEnabled
        let ts = formatter.string(from: Date())
        let line = "[\(ts)] [\(level)] [\(category)] \(message)"
        #if DEBUG
        print("[TraceFlow] \(line)")
        #endif
        guard enabled else { return }
        osLogger.log("\(line, privacy: .public)")
        queue.async { [weak self] in
            self?.appendToFile(line + "\n")
        }
    }

    func logSystemSnapshot(clipCount: Int, loadedCount: Int, tagCount: Int, docCount: Int, edgeCount: Int,
                           themeMode: String, wheelStep: Int, cardWidth: Int, capacityMode: String, storageDuration: String) {
        let pi = ProcessInfo.processInfo
        let arch = currentArchitectureDescription()
        let ramGB = String(format: "%.1f GB", Double(pi.physicalMemory) / 1_073_741_824.0)
        let rssMB = String(format: "%.1f MB", currentProcessRSSMB())
        let screensDesc = NSScreen.screens.enumerated().map { idx, s in
            "S\(idx)(\(s.localizedName) \(Int(s.frame.width))x\(Int(s.frame.height))@\(s.backingScaleFactor)x vis=\(Int(s.visibleFrame.width))x\(Int(s.visibleFrame.height)))"
        }.joined(separator: ", ")

        let fm = FileManager.default
        func fsize(_ url: URL) -> String {
            guard let attrs = try? fm.attributesOfItem(atPath: url.path),
                  let n = attrs[.size] as? NSNumber else { return "0 B" }
            return Int(min(n.int64Value, Int64(Int.max))).tfBytes()
        }
        let dbPath = AppPaths.database
        let walURL = URL(fileURLWithPath: dbPath.path + "-wal")
        let shmURL = URL(fileURLWithPath: dbPath.path + "-shm")

        let summary = """
        === SYSTEM & RUNTIME SNAPSHOT ===
        OS: \(pi.operatingSystemVersionString) | Arch: \(arch) | Cores: \(pi.processorCount) | RAM: \(ramGB) | RSS: \(rssMB)
        Screens(\(NSScreen.screens.count)): \(screensDesc)
        AppRoot: \(AppPaths.root.path) | Accessibility: \(Permissions.isTrusted)
        SQLite: main=\(fsize(dbPath)), wal=\(fsize(walURL)), shm=\(fsize(shmURL))
        DBCounts: clips=\(clipCount) (loaded=\(loadedCount)), tags=\(tagCount), docs=\(docCount), edges=\(edgeCount)
        Prefs: theme=\(themeMode), wheelStep=\(wheelStep), cardWidth=\(cardWidth), cap=\(capacityMode), duration=\(storageDuration)
        =================================
        """
        log(summary, category: "SYS", level: "INFO")
    }

    func logFileSizeText() -> String {
        let url = logFileURL
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let n = attrs[.size] as? NSNumber else { return "0 B" }
        return Int(min(n.int64Value, Int64(Int.max))).tfBytes()
    }

    func readTail(maxLines: Int = 250) -> String {
        queue.sync {
            guard let data = try? Data(contentsOf: logFileURL),
                  let text = String(data: data, encoding: .utf8) else {
                return "（暂无日志内容）"
            }
            let lines = text.components(separatedBy: .newlines)
            return lines.suffix(maxLines).joined(separator: "\n")
        }
    }

    func clear() {
        queue.sync {
            try? FileManager.default.removeItem(at: logFileURL)
            let backup = URL(fileURLWithPath: logFileURL.path + ".1")
            try? FileManager.default.removeItem(at: backup)
        }
        log("日志已手动清空", category: "SYS", level: "INFO")
    }

    private func appendToFile(_ text: String) {
        AppPaths.ensure()
        let url = logFileURL
        let fm = FileManager.default
        if let attrs = try? fm.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? NSNumber,
           size.uint64Value > maxLogBytes {
            let backup = URL(fileURLWithPath: url.path + ".1")
            try? fm.removeItem(at: backup)
            try? fm.moveItem(at: url, to: backup)
        }
        guard let data = text.data(using: .utf8) else { return }
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: data)
            return
        }
        if let fh = try? FileHandle(forWritingTo: url) {
            defer { try? fh.close() }
            _ = try? fh.seekToEnd()
            try? fh.write(contentsOf: data)
        }
    }

    private func currentArchitectureDescription() -> String {
        #if arch(arm64)
        let native = "arm64"
        #elseif arch(x86_64)
        let native = "x86_64"
        #else
        let native = "unknown"
        #endif
        var ret: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("sysctl.proc_translated", &ret, &size, nil, 0) == 0 && ret == 1 {
            return "\(native) (Rosetta2)"
        }
        return native
    }

    private func currentProcessRSSMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        return Double(info.resident_size) / 1_048_576.0
    }
}

extension Date {
    func tfRelative() -> String {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.unitsStyle = .short
        return f.localizedString(for: self, relativeTo: Date())
    }
}

extension String {
    func tfTruncate(_ limit: Int) -> String {
        guard count > limit else { return self }
        return String(prefix(limit)) + "…"
    }
}

extension Int {
    /// 人类可读的字节数（用于剪贴数据长度显示）
    func tfBytes() -> String {
        let value = Double(self)
        if value < 1024 { return "\(self) B" }
        if value < 1024 * 1024 { return String(format: "%.1f KB", value / 1024) }
        return String(format: "%.1f MB", value / 1024 / 1024)
    }
}

// MARK: - 全局主题色模式（亮色 / 暗色 / 跟随系统）

enum AppThemeMode: String, CaseIterable, Identifiable {
    case light = "light"
    case dark = "dark"
    case system = "system"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .light: return "亮色"
        case .dark: return "暗色"
        case .system: return "跟随系统"
        }
    }

    var symbol: String {
        switch self {
        case .light: return "sun.max.fill"
        case .dark: return "moon.fill"
        case .system: return "circle.lefthalf.filled"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .light: return .light
        case .dark: return .dark
        case .system: return nil
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        case .system: return nil
        }
    }

    /// 映射到剪贴板悬浮面板的 appearanceRaw 值
    var panelAppearanceRaw: String {
        switch self {
        case .light: return "light"
        case .dark: return "dark"
        case .system: return "auto"
        }
    }
}

// MARK: - 编辑器语法配色方案（Atom One / VS Code / IntelliJ IDEA）

enum EditorColorScheme: String, CaseIterable, Identifiable {
    case atomOne = "atomOne"
    case vsCode = "vsCode"
    case idea = "idea"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .atomOne: return "Atom One"
        case .vsCode: return "VS Code"
        case .idea: return "IntelliJ IDEA"
        }
    }
}

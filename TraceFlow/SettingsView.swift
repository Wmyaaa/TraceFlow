import Foundation
import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - 主题（macOS Dark Mode）

enum TFTheme {
    static let window = TF.dynamic(dark: 0x1E1E1E, light: 0xF3F4F6)
    static let content = TF.dynamic(dark: 0x151515, light: 0xECEEF2)
    static let group = TF.dynamic(dark: 0x2C2C2E, light: 0xFFFFFF)
    static let primary = TF.dynamic(dark: 0xFFFFFF, light: 0x111827)
    static let border = TF.dynamic(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.10, lightAlpha: 0.12)
    static let secondary = TF.dynamic(dark: 0xEBEBF5, light: 0x4B5563, darkAlpha: 0.65, lightAlpha: 0.90)
    static let tertiary = TF.dynamic(dark: 0xEBEBF5, light: 0x6B7280, darkAlpha: 0.35, lightAlpha: 0.78)
    static let accent = TF.dynamic(dark: 0x0A84FF, light: 0x2563EB)
    static let green = TF.dynamic(dark: 0x32D74B, light: 0x16A34A)
    static let warning = TF.dynamic(dark: 0xFFD60A, light: 0xB45309)
    static let btnBG = TF.dynamic(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.10, lightAlpha: 0.06)
    static let btnBGActive = TF.dynamic(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.20, lightAlpha: 0.12)
    static let segmentBG = TF.dynamic(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.08, lightAlpha: 0.07)
    static let segmentActive = TF.dynamic(dark: 0xFFFFFF, light: 0xFFFFFF, darkAlpha: 0.16, lightAlpha: 1.0)
    static let switchOff = TF.dynamic(dark: 0xFFFFFF, light: 0x000000, darkAlpha: 0.14, lightAlpha: 0.16)
}

// MARK: - 主视图

private enum SettingsTab: Int, CaseIterable {
    case clipboard = 0, editor, drawing, general
}

struct SettingsView: View {
    @EnvironmentObject var store: Store
    @Environment(\.colorScheme) private var systemColorScheme
    @State private var tab: SettingsTab = .clipboard

    private var resolvedColorScheme: ColorScheme {
        switch store.appThemeMode {
        case .light: return .light
        case .dark: return .dark
        case .system: return systemColorScheme
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            TFSegmentedControl(items: ["剪贴板", "编辑器", "画图", "通用"], selection: tabIndex)
                .padding(.top, 16)
                .padding(.bottom, 12)

            ScrollView {
                Group {
                    switch tab {
                    case .clipboard: ClipboardSettingsView()
                    case .editor: EditorSettingsView()
                    case .drawing: DrawingSettingsView()
                    case .general: GeneralSettingsView()
                    }
                }
                .padding(.horizontal, 32)
                .padding(.bottom, 32)
            }
            .background(TFTheme.content)
        }
        .background(TFTheme.window)
        .frame(width: 720, height: 640)
        .preferredColorScheme(resolvedColorScheme)
        .overlay(alignment: .topTrailing) {
            Button("完成") { SettingsWindowManager.shared.close() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .tint(TFTheme.accent)
                .padding(.top, 14)
                .padding(.trailing, 20)
        }
    }

    private var tabIndex: Binding<Int> {
        Binding(
            get: { tab.rawValue },
            set: { tab = SettingsTab(rawValue: $0) ?? .clipboard }
        )
    }
}

// MARK: - 分段控件

struct TFSegmentedControl: View {
    let items: [String]
    @Binding var selection: Int

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items.indices, id: \.self) { i in
                Text(items[i])
                    .font(.system(size: 13, weight: selection == i ? .medium : .regular))
                    .foregroundColor(TFTheme.primary)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(selection == i ? TFTheme.segmentActive : Color.clear)
                    )
                    .contentShape(Rectangle())
                    .onTapGesture { selection = i }
            }
        }
        .padding(2)
        .background(TFTheme.segmentBG)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - 分组与行

struct TFSection<Content: View>: View {
    let title: String
    let content: Content

    init(title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(TFTheme.secondary)
                .padding(.leading, 8)
            VStack(alignment: .leading, spacing: 0) {
                content
            }
            .background(TFTheme.group)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(TFTheme.border, lineWidth: 1))
        }
        .padding(.bottom, 24)
    }
}

struct TFRow<Value: View>: View {
    var label: String
    var helper: String? = nil
    let value: Value

    init(label: String, helper: String? = nil, @ViewBuilder value: () -> Value) {
        self.label = label
        self.helper = helper
        self.value = value()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(label)
                    .font(.system(size: 13))
                    .foregroundColor(TFTheme.primary)
                Spacer(minLength: 16)
                value
            }
            .frame(minHeight: 24)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            if let helper {
                Text(helper)
                    .font(.system(size: 11))
                    .foregroundColor(TFTheme.secondary)
                    .lineSpacing(1.6)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
            }
        }
    }
}

struct TFRowDivider: View {
    var body: some View {
        Rectangle().fill(TFTheme.border).frame(height: 1).padding(.leading, 16)
    }
}

// MARK: - 控件

struct TFButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13))
                .foregroundColor(TFTheme.primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(TFTheme.btnBG)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(TFTheme.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

struct TFSwitch: View {
    @Binding var isOn: Bool

    var body: some View {
        ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule()
                .fill(isOn ? TFTheme.green : TFTheme.switchOff)
                .frame(width: 36, height: 20)
            Circle()
                .fill(.white)
                .frame(width: 16, height: 16)
                .padding(2)
        }
        .frame(width: 36, height: 20)
        .contentShape(Rectangle())
        .onTapGesture { isOn.toggle() }
    }
}

struct KeyCap: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(TFTheme.primary)
            .frame(minWidth: 22, minHeight: 22)
            .background(TFTheme.content)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(TFTheme.border, lineWidth: 1))
    }
}

// MARK: - 快捷键录制

final class HotKeyRecorderModel: ObservableObject {
    @Published var recording = false
    private var monitor: Any?
    var onRecord: ((HotKey) -> Void)?

    func begin() {
        stop()
        recording = true
        HotkeyManager.shared.pauseForRecording()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self else { return event }
            self.capture(event)
            return nil
        }
    }

    func stop() {
        let wasRecording = recording
        recording = false
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        if wasRecording {
            HotkeyManager.shared.resumeAfterRecording()
        }
    }

    private func capture(_ event: NSEvent) {
        let modifierKeyCodes: Set<UInt16> = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63]
        guard !modifierKeyCodes.contains(event.keyCode) else { return }
        let relevant: NSEvent.ModifierFlags = [.option, .command, .control, .shift]
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).intersection(relevant)
        if event.keyCode == 53, flags.isEmpty {
            stop()
            return
        }
        let label = HotKey.label(forKeyCode: event.keyCode, characters: event.charactersIgnoringModifiers)
        onRecord?(HotKey(keyCode: event.keyCode, modifiers: flags.rawValue, keyLabel: label))
        stop()
    }
}

struct HotKeyRecorder: View {
    @Binding var hotkey: HotKey
    @StateObject private var model = HotKeyRecorderModel()

    var body: some View {
        HStack(spacing: 4) {
            if model.recording {
                Text("请按下快捷键…")
                    .font(.system(size: 12))
                    .foregroundColor(TFTheme.secondary)
            } else {
                ForEach(hotkey.keycapParts, id: \.self) { part in
                    KeyCap(text: part)
                }
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(TFTheme.btnBG)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(TFTheme.border, lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture {
            model.onRecord = { hotkey = $0 }
            model.begin()
        }
        .onDisappear { model.stop() }
    }
}

// MARK: - Stepper

struct TFStepper: View {
    @Binding var value: Int
    var range: ClosedRange<Int>
    var format: (Int) -> String

    var body: some View {
        HStack(spacing: 0) {
            Text(format(value))
                .font(.system(size: 13))
                .foregroundColor(TFTheme.primary)
                .padding(.horizontal, 12)
            VStack(spacing: 0) {
                Button {
                    if value < range.upperBound { value += 1 }
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 7, weight: .semibold))
                        .foregroundColor(TFTheme.secondary)
                        .frame(width: 20, height: 13)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Divider().background(TFTheme.border)
                Button {
                    if value > range.lowerBound { value -= 1 }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 7, weight: .semibold))
                        .foregroundColor(TFTheme.secondary)
                        .frame(width: 20, height: 13)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .background(TFTheme.border)
        }
        .background(TFTheme.btnBG)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(TFTheme.border, lineWidth: 1))
    }
}

// MARK: - 滑块 + 数值输入（大范围数值：拖动粗调，输入框精确设置）

struct TFSliderField: View {
    @Binding var value: Int
    var range: ClosedRange<Int>
    var step: Int = 1
    var unit: String = ""
    var sliderWidth: CGFloat = 160
    @State private var draft: Int? = nil

    private func clamp(_ v: Int) -> Int { min(max(v, range.lowerBound), range.upperBound) }

    private static let formatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .none
        f.allowsFloats = false
        return f
    }()

    var body: some View {
        HStack(spacing: 10) {
            // 拖动过程中只更新草稿值，松手才写入（容量上限会触发清理，不能随拖动逐档生效）
            Slider(value: Binding(get: { Double(draft ?? value) },
                                  set: { draft = clamp(Int($0.rounded())) }),
                   in: Double(range.lowerBound)...Double(range.upperBound),
                   step: Double(max(1, step)),
                   onEditingChanged: { editing in
                       if !editing, let pending = draft {
                           value = pending
                           draft = nil
                       }
                   })
                .frame(width: sliderWidth)
            TextField("", value: Binding(get: { draft ?? value }, set: { value = clamp($0) }),
                      formatter: Self.formatter)
                .textFieldStyle(.plain)
                .multilineTextAlignment(.trailing)
                .font(.system(size: 13))
                .foregroundColor(TFTheme.primary)
                .padding(.horizontal, 8)
                .frame(width: 70, height: 24)
                .background(RoundedRectangle(cornerRadius: 6).fill(TFTheme.btnBG))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(TFTheme.border, lineWidth: 1))
            if !unit.isEmpty {
                Text(unit)
                    .font(.system(size: 12))
                    .foregroundColor(TFTheme.secondary)
                    .frame(minWidth: 52, alignment: .leading)
            }
        }
    }
}

// MARK: - 警告条

struct TFWarningBanner: View {
    let text: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(TFTheme.warning)
            Text(text)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(TFTheme.warning)
            Spacer()
            if let actionTitle, let action {
                Button(action: action) {
                    Text(actionTitle)
                        .font(.system(size: 13))
                        .foregroundColor(TFTheme.warning)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                        .background(TFTheme.warning.opacity(0.2))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(TFTheme.warning.opacity(0.15))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(TFTheme.warning.opacity(0.4), lineWidth: 1))
    }
}

// MARK: - 剪贴板

struct ClipboardSettingsView: View {
    @EnvironmentObject var store: Store
    @State private var exportIncludeAttachments = true
    @State private var exportOnlyFavorites = false
    @State private var importPinboardsAsTags = true
    @State private var markPinboardsAsFavorite = true
    @State private var skipExistingOnImport = true
    @AppStorage(SettingsKey.panelFollowGlobalTheme) private var panelFollowGlobal = true
    @AppStorage(SettingsKey.panelAppearance) private var panelAppearanceRaw = "auto"
    @AppStorage(SettingsKey.panelBackgroundOpacity) private var panelBackgroundOpacity: Int = 75
    @AppStorage(SettingsKey.panelFilterShowAppNames) private var panelFilterShowAppNames: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TFSection(title: "存储与清理") {
                // 缓存位置
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        Text("缓存位置")
                            .font(.system(size: 13))
                            .foregroundColor(TFTheme.primary)
                        Text(shortPath)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundColor(TFTheme.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 8)
                        TFButton(title: "在访达中显示") {
                            NSWorkspace.shared.activateFileViewerSelecting([AppPaths.root])
                        }
                        TFButton(title: "更改…") { chooseLocation() }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    Text("剪贴板完整数据（含缩略图与媒体文件）的存储位置；更改后旧数据会自动迁移。")
                        .font(.system(size: 11))
                        .foregroundColor(TFTheme.secondary)
                        .lineSpacing(1.6)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 10)
                }
                TFRowDivider()

                TFRow(label: "保留时长") {
                    Picker("", selection: $store.storageDuration) {
                        ForEach(StorageDuration.allCases) { d in
                            Text(d.label).tag(d)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .frame(width: 120)
                }
                TFRowDivider()

                TFRow(label: "容量模式", helper: "过期或超量的条目会被自动删除，收藏条目优先保留。") {
                    VStack(alignment: .trailing, spacing: 6) {
                        Picker("", selection: $store.capacityMode) {
                            Text("无上限（保留全部）").tag(CapacityMode.unlimited)
                            Text("有限条数（自动淘汰最旧）").tag(CapacityMode.limited)
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .frame(width: 180)
                        if store.capacityMode == .limited {
                            TFSliderField(value: $store.capacityLimit, range: 50...100000,
                                          step: 50, unit: "条")
                        }
                    }
                }
            }


            TFSection(title: "导出剪贴板备份") {
                TFRow(label: "导出剪贴板迁移包",
                      helper: "在线导出完整 SQLite 快照（不影响当前使用），可在新设备直接通过下方「导入历史数据」一键恢复。") {
                    TFButton(title: store.isExportingBackup ? "导出中…" : "导出备份…") {
                        chooseExportBackup()
                    }
                    .disabled(store.isExportingBackup || store.clips.isEmpty)
                }
                TFRowDivider()
                TFRow(label: "包含图片、富文本与缩略图（打包为 .zip）",
                      helper: "关闭后仅导出轻量级单文件 traceflow.sqlite（不含媒体附件）。") {
                    TFSwitch(isOn: $exportIncludeAttachments)
                }
                TFRowDivider()
                TFRow(label: "仅导出收藏条目") {
                    TFSwitch(isOn: $exportOnlyFavorites)
                }

                if store.isExportingBackup {
                    TFRowDivider()
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: store.backupExportProgress)
                            .progressViewStyle(.linear)
                            .tint(TFTheme.accent)
                        Text(store.backupExportStatus)
                            .font(.system(size: 11))
                            .foregroundColor(TFTheme.secondary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }

                if let summary = store.lastBackupSummary {
                    TFRowDivider()
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(TFTheme.green)
                        Text(summary.descriptionText)
                            .font(.system(size: 11.5))
                            .foregroundColor(TFTheme.primary)
                            .lineLimit(2)
                        Spacer(minLength: 8)
                        TFButton(title: "在访达中显示") {
                            NSWorkspace.shared.activateFileViewerSelecting([summary.destinationURL])
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }

                if let err = store.lastBackupError {
                    TFRowDivider()
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(TFTheme.warning)
                        Text(err)
                            .font(.system(size: 11.5))
                            .foregroundColor(TFTheme.warning)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
            }

            TFSection(title: "导入历史数据") {
                TFRow(label: "从剪贴板数据库导入",
                      helper: "支持 TraceFlow 迁移包（.zip / traceflow.sqlite）与 Paste 2.db。选择 .zip 迁移包将自动恢复图片、富文本与缩略图；选择 Paste 2.db 且同目录包含 .Paste 2_SUPPORT/_EXTERNAL_DATA 时亦自动还原高清附件。") {
                    TFButton(title: store.isImportingHistory ? "导入中…" : "选择备份 / 数据库…") {
                        chooseImportDatabase()
                    }
                    .disabled(store.isImportingHistory)
                }
                TFRowDivider()
                TFRow(label: "将 Paste 列表（Pinboard）导入为标签") {
                    TFSwitch(isOn: $importPinboardsAsTags)
                }
                TFRowDivider()
                TFRow(label: "Pinboard 条目自动设为收藏", helper: "设为收藏后可防止被有限容量或保留时长策略自动淘汰。") {
                    TFSwitch(isOn: $markPinboardsAsFavorite)
                }
                TFRowDivider()
                TFRow(label: "跳过已导入的重复记录") {
                    TFSwitch(isOn: $skipExistingOnImport)
                }

                if store.isImportingHistory {
                    TFRowDivider()
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: store.historyImportProgress)
                            .progressViewStyle(.linear)
                            .tint(TFTheme.accent)
                        Text(store.historyImportStatus)
                            .font(.system(size: 11))
                            .foregroundColor(TFTheme.secondary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }

                if let summary = store.lastImportSummary {
                    TFRowDivider()
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(TFTheme.green)
                        Text(summary.descriptionText)
                            .font(.system(size: 11.5))
                            .foregroundColor(TFTheme.primary)
                            .lineLimit(2)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    if store.capacityMode == .limited || store.storageDuration != .forever {
                        Text("提示：当前设置了有限容量或保留时长，后续新复制触发清理时可能会淘汰较早的历史条目；如需完整保留，请将上方设为「永久 / 无上限」。")
                            .font(.system(size: 11))
                            .foregroundColor(TFTheme.warning)
                            .padding(.horizontal, 16)
                            .padding(.bottom, 10)
                    }
                }

                if let err = store.lastImportError {
                    TFRowDivider()
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(TFTheme.warning)
                        Text(err)
                            .font(.system(size: 11.5))
                            .foregroundColor(TFTheme.warning)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
            }

            TFSection(title: "快捷键") {
                TFRow(label: "唤醒悬浮面板") {
                    HotKeyRecorder(hotkey: $store.wakeHotkey)
                }
                TFRowDivider()
                TFRow(label: "快速纯文本粘贴", helper: "快速纯文本粘贴会忽略格式，直接以纯文本粘贴最近一条剪贴板记录。") {
                    HotKeyRecorder(hotkey: $store.quickPasteHotkey)
                }
            }

            TFSection(title: "外观、数据块与滚动") {
                TFRow(label: "跟随全局主题配色",
                      helper: "开启后剪贴板悬浮面板自动同步「设置 > 通用」中的主题色；关闭后可单独指定剪贴板配色。") {
                    TFSwitch(isOn: $panelFollowGlobal)
                }
                if !panelFollowGlobal {
                    TFRowDivider()
                    TFRow(label: "剪贴板独立配色") {
                        TFSegmentedControl(
                            items: ["跟随系统", "亮色", "暗色"],
                            selection: Binding(
                                get: {
                                    switch panelAppearanceRaw {
                                    case "light": return 1
                                    case "dark": return 2
                                    default: return 0
                                    }
                                },
                                set: { idx in
                                    panelAppearanceRaw = (idx == 1 ? "light" : (idx == 2 ? "dark" : "auto"))
                                }
                            )
                        )
                    }
                }
                TFRowDivider()
                TFRow(label: "背景透明度",
                      helper: "拖动滑块调节剪贴板悬浮面板背景的不透明度：最左侧为完全透明，最右侧为完全不透明，调节后实时生效。") {
                    VStack(alignment: .trailing, spacing: 8) {
                        HStack(spacing: 8) {
                            Text("透明")
                                .font(.system(size: 11))
                                .foregroundColor(TFTheme.secondary)
                            Slider(
                                value: Binding(
                                    get: { Double(min(max(panelBackgroundOpacity, 0), 100)) },
                                    set: { newVal in
                                        let clamped = min(max(Int(newVal.rounded()), 0), 100)
                                        panelBackgroundOpacity = clamped
                                        FloatingPanelController.shared.updateBackgroundOpacity(clamped)
                                    }
                                ),
                                in: 0...100,
                                step: 1
                            )
                            .frame(width: 150)
                            Text("不透明")
                                .font(.system(size: 11))
                                .foregroundColor(TFTheme.secondary)
                            Text("\(min(max(panelBackgroundOpacity, 0), 100))%")
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundColor(TFTheme.primary)
                                .frame(width: 38, alignment: .trailing)
                        }
                        HStack(spacing: 6) {
                            ForEach([("全透明", 0), ("轻透", 35), ("默认", 75), ("不透明", 100)], id: \.1) { label, pct in
                                let active = panelBackgroundOpacity == pct
                                Button {
                                    panelBackgroundOpacity = pct
                                    FloatingPanelController.shared.updateBackgroundOpacity(pct)
                                } label: {
                                    Text("\(label) \(pct)%")
                                        .font(.system(size: 11, weight: active ? .semibold : .regular))
                                        .foregroundColor(active ? .white : TFTheme.secondary)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(active ? TFTheme.accent : TFTheme.btnBG)
                                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                TFRowDivider()
                TFRow(label: "数据块宽度",
                      helper: "自定义悬浮面板卡片宽度（220–480 pt），信息栏、正文/图片预览与单行标签槽会自动适配。") {
                    VStack(alignment: .trailing, spacing: 8) {
                        TFSliderField(
                            value: $store.cardWidth,
                            range: ClipboardCardLayout.minWidth...ClipboardCardLayout.maxWidth,
                            step: ClipboardCardLayout.step,
                            unit: "pt"
                        )
                        HStack(spacing: 6) {
                            ForEach(ClipboardCardLayout.presets) { preset in
                                let active = store.cardWidth == preset.width
                                Button {
                                    store.cardWidth = preset.width
                                } label: {
                                    Text("\(preset.label) \(preset.width)")
                                        .font(.system(size: 11, weight: active ? .semibold : .regular))
                                        .foregroundColor(active ? .white : TFTheme.secondary)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(active ? TFTheme.accent : TFTheme.btnBG)
                                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                TFRowDivider()
                TFRow(label: "横向滚轮一次滑动") {
                    TFSliderField(value: $store.wheelStep, range: 1...50, unit: "个数据块")
                }
                TFRowDivider()
                TFRow(label: "来源应用图标下方显示名称",
                      helper: "在剪贴板搜索栏的标签筛选气泡中，是否在来源应用图标下方显示应用名；关闭时仅显示大图标，悬停仍可查看完整名称与条数。") {
                    TFSwitch(isOn: $panelFilterShowAppNames)
                }
            }

            TFSection(title: "标签管理") {
                ForEach(store.tags) { tag in
                    TagSettingsRow(tag: tag)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                    if tag.id != store.tags.last?.id {
                        TFRowDivider()
                    }
                }
                if store.tags.isEmpty {
                    Text("暂无标签")
                        .font(.system(size: 13))
                        .foregroundColor(TFTheme.secondary)
                        .padding(16)
                }
                TFRowDivider()
                TagCreateRow { name, color in
                    store.createTag(name, color: color)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                Text("标签可在剪贴板右键菜单中按颜色分配；在此可重命名、改色或删除。")
                    .font(.system(size: 11))
                    .foregroundColor(TFTheme.secondary)
                    .lineSpacing(1.6)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
            }
        }
    }

    private var shortPath: String {
        let p = AppPaths.root.path
        if p.count <= 40 { return p }
        return "…" + p.suffix(36)
    }

    private func chooseLocation() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "选择"
        panel.message = "选择剪贴板数据存储目录，旧数据会自动迁移"
        if panel.runModal() == .OK, let url = panel.url {
            if AppPaths.migrate(to: url) {
                store.reloadOnMain()
                store.refreshOfflineStatus()
            }
        }
    }

    private func chooseExportBackup() {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmm"
        let stamp = formatter.string(from: Date())
        let ext = exportIncludeAttachments ? "zip" : "sqlite"

        let panel = NSSavePanel()
        panel.title = "导出剪贴板备份"
        panel.prompt = "导出"
        panel.nameFieldStringValue = "TraceFlow-剪贴板备份-\(stamp).\(ext)"
        panel.canCreateDirectories = true
        if exportIncludeAttachments {
            panel.allowedContentTypes = [.zip]
        } else if let sqliteType = UTType(filenameExtension: "sqlite") {
            panel.allowedContentTypes = [sqliteType]
        }
        if panel.runModal() == .OK, let url = panel.url {
            let opts = ClipboardBackupOptions(
                includeAttachments: exportIncludeAttachments,
                onlyFavorites: exportOnlyFavorites
            )
            store.exportClipboardBackup(to: url, options: opts)
        }
    }

    private func chooseImportDatabase() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        var types: [UTType] = [.zip]
        for ext in ["db", "sqlite", "sqlite3"] {
            if let t = UTType(filenameExtension: ext) { types.append(t) }
        }
        panel.allowedContentTypes = types
        panel.prompt = "导入"
        panel.message = "选择 TraceFlow 备份包（.zip / traceflow.sqlite）或 Paste 数据库（Paste 2.db）"
        if panel.runModal() == .OK, let url = panel.url {
            let opts = HistoryImportOptions(
                importPinboardsAsTags: importPinboardsAsTags,
                markPinboardsAsFavorite: markPinboardsAsFavorite,
                skipExisting: skipExistingOnImport
            )
            store.importHistory(from: url, options: opts)
        }
    }
}

// MARK: - 编辑器

struct EditorSettingsView: View {
    @EnvironmentObject var store: Store

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TFSection(title: "语法配色") {
                TFRow(label: "启用编辑配色（语法高亮）",
                      helper: "在编辑器右下角选择文件类型后，按语言语法进行着色显示；关闭后统一按纯文本正文色渲染。") {
                    TFSwitch(isOn: $store.enableSyntaxHighlight)
                }
                if store.enableSyntaxHighlight {
                    TFRowDivider()
                    TFRow(label: "配色方案") {
                        TFSegmentedControl(
                            items: EditorColorScheme.allCases.map { $0.label },
                            selection: colorSchemeIndex
                        )
                    }
                }
            }

            TFSection(title: "排版与展示") {
                TFRow(label: "字号") {
                    TFSliderField(value: fontSizeBinding, range: 8...48, unit: "pt")
                }
                TFRowDivider()
                TFRow(label: "默认显示 Minimap") {
                    TFSwitch(isOn: $store.showMinimap)
                }
                TFRowDivider()
                TFRow(label: "默认并排 Markdown 预览") {
                    TFSwitch(isOn: $store.markdownPreview)
                }
                TFRowDivider()
                TFRow(label: "Markdown 预览跟随操作行同步滚动",
                      helper: "开启后，编辑、移动光标或滚动 Markdown 文档时，右侧预览自动与当前操作行保持大致平行对齐。") {
                    TFSwitch(isOn: $store.markdownPreviewSync)
                }
                TFRowDivider()
                TFRow(label: "保存新文件时确保末尾换行") {
                    TFSwitch(isOn: $store.ensureTrailingNewline)
                }
                TFRowDivider()
                TFRow(label: "退出时保留未保存内容，下次启动恢复") {
                    TFSwitch(isOn: $store.keepUnsavedOnQuit)
                }
                TFRowDivider()
                TFRow(label: "自动换行") {
                    TFSwitch(isOn: $store.wordWrap)
                }
                TFRowDivider()
                TFRow(label: "显示行号") {
                    TFSwitch(isOn: $store.showLineNumbers)
                }
                TFRowDivider()
                TFRow(label: "保存时去除行尾空白") {
                    TFSwitch(isOn: $store.trimTrailingOnSave)
                }
                TFRowDivider()
                TFRow(label: "Home / End 移动光标到行首 / 行尾") {
                    TFSwitch(isOn: $store.homeEndMovesCursor)
                }
            }
            TFSection(title: "标签页") {
                TFRow(label: "关闭最后一个标签页时") {
                    TFSegmentedControl(items: LastTabAction.allCases.map { $0.label },
                                       selection: lastTabActionIndex)
                }
            }
        }
    }

    /// 与 EditorTabs.performClose 读取的是同一组 UserDefaults 键
    @AppStorage(SettingsKey.actionOnLastTabClosed) private var lastTabActionRaw = LastTabAction.prompt.rawValue

    private var lastTabActionIndex: Binding<Int> {
        Binding(
            get: { LastTabAction.allCases.firstIndex { $0.rawValue == lastTabActionRaw } ?? 0 },
            set: { index in
                let action = LastTabAction.allCases[index]
                lastTabActionRaw = action.rawValue
                // 选回「询问我」时，下次关闭最后一个标签页要重新询问
                if action == .prompt {
                    UserDefaults.standard.set(false, forKey: SettingsKey.hasPromptedLastTabAction)
                }
            }
        )
    }

    private var colorSchemeIndex: Binding<Int> {
        Binding(
            get: { EditorColorScheme.allCases.firstIndex(of: store.editorColorScheme) ?? 0 },
            set: { index in
                if EditorColorScheme.allCases.indices.contains(index) {
                    store.editorColorScheme = EditorColorScheme.allCases[index]
                }
            }
        )
    }

    private var fontSizeBinding: Binding<Int> {
        Binding(
            get: { Int(store.fontSize) },
            set: { store.fontSize = CGFloat($0) }
        )
    }
}

// MARK: - 画图

struct DrawingSettingsView: View {
    @EnvironmentObject var store: Store

    var body: some View {
        let conflicts = store.diagramKeyBindings.conflictingActions()

        VStack(alignment: .leading, spacing: 0) {
            TFSection(title: "画布与排版") {
                TFRow(label: "默认显示点阵网格") { TFSwitch(isOn: $store.diagramShowGrid) }
                TFRowDivider()
                TFRow(label: "默认开启网格吸附") { TFSwitch(isOn: $store.diagramSnapToGrid) }
                TFRowDivider()
                TFRow(label: "网格间距") { TFSliderField(value: $store.diagramGridSize, range: 10...40, step: 2, unit: "pt") }
                TFRowDivider()
                TFRow(label: "智能中心对齐参考线") { TFSwitch(isOn: $store.diagramShowGuides) }
                TFRowDivider()
                TFRow(label: "默认连线路由") {
                    TFSegmentedControl(items: FlowEdgeRouting.allCases.map(\.label), selection: routingIndex)
                }
                TFRowDivider()
                TFRow(label: "判断框自动标注「是 / 否」", helper: "从判断框拉出前两条连线时自动标注绿色「是」与红色「否」") {
                    TFSwitch(isOn: $store.diagramAutoLabelDecision)
                }
                TFRowDivider()
                TFRow(label: "拖线松手弹出图元选单（方案 A）", helper: "从端口拖线到空白处松手或轻点端口时，原地弹出 2×3 图元选单") {
                    TFSwitch(isOn: $store.diagramOptionADropMenu)
                }
            }

            TFSection(title: "导出") {
                TFRow(label: "PNG 导出倍率") { TFSegmentedControl(items: ["1x", "2x", "3x"], selection: exportScaleIndex) }
                TFRowDivider()
                TFRow(label: "导出包含深色背景", helper: "关闭后导出透明背景，便于粘贴到浅色文档") {
                    TFSwitch(isOn: $store.diagramExportBackground)
                }
            }

            ForEach(DiagramShortcutAction.Group.allCases, id: \.rawValue) { group in
                let actions = DiagramShortcutAction.actions(in: group)
                TFSection(title: "画板快捷键 · \(group.rawValue)") {
                    ForEach(Array(actions.enumerated()), id: \.element.id) { idx, action in
                        if idx > 0 { TFRowDivider() }
                        TFRow(label: action.label, helper: action.helper) {
                            HStack(spacing: 8) {
                                if conflicts.contains(action) {
                                    Text("键位冲突")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundColor(TFTheme.warning)
                                }
                                HotKeyRecorder(hotkey: binding(for: action))
                                if store.diagramKeyBindings.isCustomized(action) {
                                    Button("恢复") { store.diagramKeyBindings.reset(action) }
                                        .buttonStyle(.plain)
                                        .font(.system(size: 11))
                                        .foregroundColor(TFTheme.secondary)
                                }
                            }
                        }
                    }
                }
            }

            HStack {
                Text("点击任意按键帽后直接按下新组合键即可修改（支持单键与组合键，按 Esc 取消录制）。")
                    .font(.system(size: 11))
                    .foregroundColor(TFTheme.secondary)
                Spacer()
                TFButton(title: "恢复全部默认快捷键") { store.diagramKeyBindings.resetAll() }
            }
            .padding(.horizontal, 6)
        }
    }

    private func binding(for action: DiagramShortcutAction) -> Binding<HotKey> {
        Binding(get: { store.diagramKeyBindings.hotKey(for: action) },
                set: { store.diagramKeyBindings.set($0, for: action) })
    }
    private var routingIndex: Binding<Int> {
        Binding(get: { FlowEdgeRouting.allCases.firstIndex(of: store.diagramDefaultRouting) ?? 0 },
                set: { store.diagramDefaultRouting = FlowEdgeRouting.allCases[$0] })
    }
    private var exportScaleIndex: Binding<Int> {
        Binding(get: { max(0, min(2, store.diagramExportScale - 1)) },
                set: { store.diagramExportScale = $0 + 1 })
    }
}

// MARK: - 通用

struct GeneralSettingsView: View {
    @EnvironmentObject var store: Store
    @State private var trusted = Permissions.isTrusted

    private var launchAtLoginHelperText: String {
        switch store.launchAtLoginStatus {
        case .enabled:
            return "已启用：登录 macOS 时将自动启动 TraceFlow 并持续记录剪贴板历史。"
        case .requiresApproval:
            return "等待系统授权：请在系统设置登录项中允许 TraceFlow。"
        case .disabled:
            return "开启后登录 macOS 时自动启动 TraceFlow（兼容 macOS 12 及以上系统）。"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TFSection(title: "外观与主题") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        ForEach(AppThemeMode.allCases) { mode in
                            ThemeModeCard(
                                mode: mode,
                                selected: store.appThemeMode == mode
                            ) {
                                store.appThemeMode = mode
                            }
                        }
                    }
                    Text("在此切换全局主题色会同步覆盖剪贴板面板配色；在剪贴板面板右上角仍可随时切换独立配色或开启「跟随全局设置」。")
                        .font(.system(size: 11))
                        .foregroundColor(TFTheme.secondary)
                        .lineSpacing(1.5)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }

            TFSection(title: "启动与运行") {
                TFRow(
                    label: "开机自动启动",
                    helper: launchAtLoginHelperText
                ) {
                    TFSwitch(isOn: $store.launchAtLogin)
                }
                if store.launchAtLoginStatus == .requiresApproval {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.orange)
                            .font(.system(size: 12))
                        Text("需在「系统设置 › 通用 › 登录项」中允许 TraceFlow 后台运行")
                            .font(.system(size: 11.5))
                            .foregroundColor(TFTheme.secondary)
                        Spacer()
                        TFButton(title: "打开登录项设置") {
                            LaunchAtLogin.openSystemLoginItemsSettings()
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
                }
                if let err = store.launchAtLoginError, !err.isEmpty {
                    Text(err)
                        .font(.system(size: 11.5))
                        .foregroundColor(.red)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 10)
                }
                if store.launchAtLogin {
                    TFRowDivider()
                    TFRow(
                        label: "开机自启时静默后台运行",
                        helper: "开启后登录系统时不弹出主窗口，仅在菜单栏驻留并监听剪贴板；点击菜单栏或 Dock 图标可随时打开。"
                    ) {
                        TFSwitch(isOn: $store.launchAtLoginSilently)
                    }
                }
                TFRowDivider()
                TFRow(label: "在菜单栏显示图标",
                      helper: "主菜单（新建、工作区、视图选项、设置等）已整合至系统顶栏图标中；关闭后仍可通过 ⌘, 打开设置。") {
                    TFSwitch(isOn: $store.showMenuBarIcon)
                }
            }

            TFSection(title: "权限") {
                VStack(alignment: .leading, spacing: 12) {
                    if trusted {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill").foregroundColor(TFTheme.green)
                            Text("辅助功能已授权")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(TFTheme.primary)
                            Spacer()
                            TFButton(title: "重新检查") { trusted = Permissions.isTrusted }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                    } else {
                        TFWarningBanner(text: "辅助功能未授权", actionTitle: "重新检查") {
                            trusted = Permissions.isTrusted
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                    }
                    HStack(spacing: 8) {
                        TFButton(title: "打开辅助功能设置") { Permissions.openAccessibilitySettings(showDragGuide: true) }
                        TFButton(title: "请求授权") { Permissions.requestPrompt() }
                        TFButton(title: "测试悬浮面板") { FloatingPanelController.shared.toggle() }
                    }
                    .padding(.horizontal, 16)
                    Text("点击「打开辅助功能设置」时会自动弹出置顶拖拽引导浮窗，可直接把 TraceFlow 图标拖入系统设置列表完成授权；不授权时主窗口仍可正常使用。")
                        .font(.system(size: 11))
                        .foregroundColor(TFTheme.secondary)
                        .lineSpacing(1.6)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                }
            }

            TFSection(title: "诊断与日志") {
                TFRow(label: "启用详细诊断日志",
                      helper: "记录系统环境、SQLite 分页加载、剪贴板滚轮/回弹堆栈等运行日志，便于定位问题。") {
                    TFSwitch(isOn: $store.enableDiagnosticsLog)
                }
                TFRowDivider()
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Text("日志文件")
                            .font(.system(size: 13))
                            .foregroundColor(TFTheme.primary)
                        Text(DiagnosticsLogger.shared.logFileSizeText())
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundColor(TFTheme.secondary)
                        Spacer()
                        TFButton(title: "在访达中显示") {
                            AppPaths.ensure()
                            store.logDiagnosticsSnapshot()
                            NSWorkspace.shared.activateFileViewerSelecting([DiagnosticsLogger.shared.logFileURL])
                        }
                        TFButton(title: "复制最新日志") {
                            store.logDiagnosticsSnapshot()
                            let tail = DiagnosticsLogger.shared.readTail(maxLines: 300)
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(tail, forType: .string)
                        }
                        TFButton(title: "清空") {
                            DiagnosticsLogger.shared.clear()
                        }
                    }
                    Text(DiagnosticsLogger.shared.logFileURL.path)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(TFTheme.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }

            TFSection(title: "关于") {
                TFRow(label: "TraceFlow") {
                    Text("1.0 · macOS 12+")
                        .font(.system(size: 13))
                        .foregroundColor(TFTheme.secondary)
                }
            }
        }
        .onAppear {
            trusted = Permissions.isTrusted
            store.syncLaunchAtLoginStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: Permissions.didChangeNotification)) { _ in
            trusted = Permissions.isTrusted
        }
    }
}

private struct ThemeModeCard: View {
    let mode: AppThemeMode
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(previewBackground)
                        .frame(height: 54)
                        .overlay(previewMockup)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(selected ? TFTheme.accent : TFTheme.border, lineWidth: selected ? 2 : 1)
                        )
                }
                HStack(spacing: 4) {
                    Image(systemName: mode.symbol)
                        .font(.system(size: 11, weight: .semibold))
                    Text(mode.label)
                        .font(.system(size: 12, weight: selected ? .semibold : .regular))
                }
                .foregroundColor(selected ? TFTheme.accent : .primary)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var previewBackground: Color {
        switch mode {
        case .light: return Color(hex: 0xF3F4F6)
        case .dark: return Color(hex: 0x1E1E1E)
        case .system: return Color(hex: 0x2C2C2E)
        }
    }

    @ViewBuilder
    private var previewMockup: some View {
        switch mode {
        case .light:
            HStack(spacing: 0) {
                Rectangle().fill(Color(hex: 0xE5E7EB)).frame(width: 24)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 3) {
                        Circle().fill(Color(hex: 0xFF5F57)).frame(width: 5, height: 5)
                        Circle().fill(Color(hex: 0xFEBC2E)).frame(width: 5, height: 5)
                        Circle().fill(Color(hex: 0x28C840)).frame(width: 5, height: 5)
                    }
                    RoundedRectangle(cornerRadius: 2).fill(Color(hex: 0x2563EB).opacity(0.8)).frame(width: 42, height: 5)
                    RoundedRectangle(cornerRadius: 2).fill(Color.black.opacity(0.15)).frame(width: 60, height: 4)
                }
                .padding(7)
                Spacer(minLength: 0)
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        case .dark:
            HStack(spacing: 0) {
                Rectangle().fill(Color(hex: 0x141416)).frame(width: 24)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 3) {
                        Circle().fill(Color(hex: 0xFF5F57)).frame(width: 5, height: 5)
                        Circle().fill(Color(hex: 0xFEBC2E)).frame(width: 5, height: 5)
                        Circle().fill(Color(hex: 0x28C840)).frame(width: 5, height: 5)
                    }
                    RoundedRectangle(cornerRadius: 2).fill(Color(hex: 0x3B82F6).opacity(0.85)).frame(width: 42, height: 5)
                    RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.22)).frame(width: 60, height: 4)
                }
                .padding(7)
                Spacer(minLength: 0)
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        case .system:
            HStack(spacing: 0) {
                ZStack(alignment: .topLeading) {
                    Color(hex: 0xF3F4F6)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 3) {
                            Circle().fill(Color(hex: 0xFF5F57)).frame(width: 5, height: 5)
                            Circle().fill(Color(hex: 0xFEBC2E)).frame(width: 5, height: 5)
                        }
                        RoundedRectangle(cornerRadius: 2).fill(Color(hex: 0x2563EB).opacity(0.8)).frame(width: 26, height: 5)
                    }
                    .padding(7)
                }
                ZStack(alignment: .topLeading) {
                    Color(hex: 0x1E1E1E)
                    VStack(alignment: .leading, spacing: 5) {
                        Spacer().frame(height: 5)
                        RoundedRectangle(cornerRadius: 2).fill(Color(hex: 0x3B82F6).opacity(0.85)).frame(width: 26, height: 5)
                        RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.22)).frame(width: 34, height: 4)
                    }
                    .padding(7)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }
}

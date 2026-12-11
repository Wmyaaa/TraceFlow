import Foundation
import SwiftUI
import AppKit
import Combine

struct ContentView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var tabs: EditorTabs
    @StateObject private var fileTree = FileTreeStore()

    @AppStorage(SettingsKey.didOnboard) private var didOnboard = false
    @State private var showOnboarding = false
    @State private var didCheckOnboarding = false
    @ObservedObject private var windowManager = MainWindowManager.shared
    @Environment(\.colorScheme) private var systemColorScheme
    @State private var trusted = Permissions.isTrusted

    private var resolvedColorScheme: ColorScheme {
        switch store.appThemeMode {
        case .light: return .light
        case .dark: return .dark
        case .system: return systemColorScheme
        }
    }

    private let permissionTimer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            // 权限引导横幅（不使用覆盖层，避免吞掉鼠标事件）
            if showOnboarding {
                HStack(spacing: 10) {
                    Image(systemName: "hand.raised.fill").foregroundColor(.orange)
                    Text("需要辅助功能权限以启用 ⌥+V 悬浮面板与跨应用粘贴；主界面功能不受影响。")
                        .font(.caption)
                    Spacer()
                    Button("打开系统设置") { Permissions.openAccessibilitySettings() }
                    Button("关闭") { didOnboard = true; showOnboarding = false }
                }
                .font(.caption)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                // 内容已延伸到标题栏下，横幅要让开交通灯所在的 28px
                .padding(.top, 28)
                .background(Color.orange.opacity(0.12))
            }
            if showOnboarding { Divider() }
            // 标签栏横跨整窗（设计稿布局），侧边栏 + 编辑区的分栏在 EditorWorkspace 内部、位于标签栏之下
            EditorWorkspace(tabs: tabs,
                            sidebar: AnyView(
                                FileTreeView(tree: fileTree,
                                             activePath: tabs.active?.file.url.path,
                                             tabs: tabs,
                                             onOpenFile: { tabs.open(url: $0) },
                                             onOpenFolder: openWorkspaceFolder,
                                             onCloseWorkspace: closeWorkspaceFolder,
                                             onRemoveWorkspace: removeWorkspaceFolder)
                            ),
                            onOpenFolder: openWorkspaceFolder,
                            onCloseWorkspace: closeWorkspaceFolder,
                            onTogglePanel: { FloatingPanelController.shared.toggle() },
                            // 应用内按钮与 macOS 顶栏「设置…」共用同一个窗口
                            onShowSettings: { SettingsWindowManager.shared.show() },
                            onRefresh: {
                                store.reload()
                                store.refreshOfflineStatus()
                                trusted = Permissions.isTrusted
                            })
        }
        // 设计稿窗口 960×640（方案 A：无系统标题栏，非全屏时自绘 10pt 连续圆角与 1px 极细外描边）
        .frame(minWidth: 720, idealWidth: 960, minHeight: 460, idealHeight: 640)
        .background(TF.editorBG)
        .clipShape(RoundedRectangle(cornerRadius: windowManager.isFullScreen ? 0 : 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: windowManager.isFullScreen ? 0 : 10, style: .continuous)
                .stroke(windowManager.isFullScreen ? Color.clear : TF.border10, lineWidth: 1)
        )
        .ignoresSafeArea(.container, edges: .top)
        .background(WindowConfigurator())
        .preferredColorScheme(resolvedColorScheme)
        .onAppear {
            FloatingPanelController.shared.store = store
            tabs.workspaceURL = fileTree.workspaceURL
            WorkspaceMenuBridge.shared.openFolder = openWorkspaceFolder
            WorkspaceMenuBridge.shared.closeWorkspace = closeWorkspaceFolder
            WorkspaceMenuBridge.shared.refresh = {
                store.reload()
                store.refreshOfflineStatus()
                trusted = Permissions.isTrusted
            }
            if !didCheckOnboarding {
                didCheckOnboarding = true
                if Permissions.isTrusted {
                    // 已授权：不再用模态引导挡住主界面
                    didOnboard = true
                    HotkeyManager.shared.start()
                } else if !didOnboard {
                    showOnboarding = true
                }
            }
            trusted = Permissions.isTrusted
        }
        .onChange(of: fileTree.activeWorkspaceURL) { _ in
            tabs.workspaceURL = fileTree.workspaceURL
        }
        .onChange(of: tabs.activeID) { _ in
            if let url = tabs.active?.file.url, let root = fileTree.workspaceRoot(for: url) {
                fileTree.setActiveWorkspace(root)
            }
        }
        .onReceive(permissionTimer) { _ in
            let granted = Permissions.isTrusted
            if granted != trusted { trusted = granted }
            // 权限可能在运行中被授予，需重建全局监视器
            HotkeyManager.shared.ensureRegistered()
            if granted && showOnboarding {
                didOnboard = true
                showOnboarding = false
                HotkeyManager.shared.start()
            }
        }
    }

    // MARK: 打开工作区文件夹

    private func openWorkspaceFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "添加工作文件夹"
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        fileTree.addWorkspaces(panel.urls)
        tabs.workspaceURL = fileTree.workspaceURL
    }

    private func removeWorkspaceFolder(_ url: URL) {
        fileTree.removeWorkspace(url: url)
        tabs.workspaceURL = fileTree.workspaceURL
    }

    private func closeWorkspaceFolder() {
        fileTree.closeWorkspace()
        tabs.workspaceURL = nil
    }
}

// MARK: - 右侧属性审查面板

struct InspectorView: View {
    @EnvironmentObject var store: Store
    let tabs: EditorTabs
    @State private var tagInput = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "属性审查 / 血缘", systemImage: "info.circle")
            Divider()

            if let item = store.selectedClip {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 10) {
                            ClipThumbnail(item: item,
                                          offline: store.offlineIDs.contains(item.id),
                                          size: 64)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.kind.label).font(.headline)
                                Text(item.sourceName).font(.caption).foregroundColor(.secondary)
                                Text(item.createdAt.tfRelative()).font(.caption2).foregroundColor(.secondary)
                            }
                        }

                        Text(item.displayTitle.tfTruncate(200))
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))

                        metaSection(item)

                        VStack(alignment: .leading, spacing: 6) {
                            SectionHeader(title: "标签")
                            HStack {
                                TextField("#新标签", text: $tagInput)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.caption)
                                    .onSubmit { addTag(to: item) }
                                Button("添加") { addTag(to: item) }.font(.caption)
                            }
                            FlowTags(tags: item.userTags) { tag in
                                store.removeTag(tag, from: item.id)
                            }
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            SectionHeader(title: "血缘关系 · \(store.edgesForSelectedClip().count)")
                            if store.edgesForSelectedClip().isEmpty {
                                Text("尚未被任何文档引用").font(.caption).foregroundColor(.secondary)
                            } else {
                                ForEach(store.edgesForSelectedClip()) { edge in
                                    let doc = store.documents.first { $0.id == edge.documentID }
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack {
                                            Image(systemName: "arrow.triangle.branch")
                                                .font(.caption2).foregroundColor(.accentColor)
                                            Text(edge.relationType == .reference ? "@ 引用" : "粘贴绑定")
                                                .font(.caption2)
                                            Spacer()
                                            Text(edge.createdAt.tfRelative())
                                                .font(.caption2).foregroundColor(.secondary)
                                        }
                                        Text(doc?.title ?? "已删除的文档")
                                            .font(.caption)
                                            .lineLimit(1)
                                    }
                                    .padding(6)
                                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.secondary.opacity(0.07)))
                                }
                            }
                        }

                        VStack(spacing: 6) {
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(item.plain, forType: .string)
                                NotificationCenter.default.post(name: ClipboardMonitor.didWriteSelfPasteboardNotification, object: nil)
                            } label: {
                                Label("复制内容", systemImage: "doc.on.doc").frame(maxWidth: .infinity)
                            }
                            Button {
                                tabs.active?.pasteClip(item)
                            } label: {
                                Label("插入文档（隐式绑定）", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity)
                            }
                            Button {
                                tabs.active?.insertReference(clip: item)
                            } label: {
                                Label("插入血缘锚点（@ 引用）", systemImage: "link.badge.plus").frame(maxWidth: .infinity)
                            }
                            if item.primaryPath != nil {
                                Button {
                                    if let url = store.resolvedURL(for: item) {
                                        NSWorkspace.shared.activateFileViewerSelecting([url])
                                    }
                                } label: {
                                    Label("在 Finder 中显示", systemImage: "folder").frame(maxWidth: .infinity)
                                }
                            }
                        }
                        .font(.caption)
                    }
                    .padding(12)
                }
            } else {
                Spacer()
                HStack {
                    Spacer()
                    VStack(spacing: 8) {
                        Image(systemName: "info.circle").font(.title2).foregroundColor(.secondary)
                        Text("选择一条剪贴板记录\n查看属性与血缘")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    Spacer()
                }
                Spacer()
            }
        }
        .background(Color(NSColor.controlBackgroundColor).opacity(0.25))
    }

    private func addTag(to item: ClipItem) {
        store.addTag(tagInput, to: item.id)
        tagInput = ""
    }

    private func metaSection(_ item: ClipItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: "元数据")
            meta("来源 App", item.sourceName)
            meta("Bundle ID", item.sourceBundleID.isEmpty ? "未知" : item.sourceBundleID)
            meta("复制时间", DateFormatter.tfFull.string(from: item.createdAt))
            meta("数据格式", "\(item.kind.label) · \(item.uti)")
            meta("体积", "\(item.byteCount / 1024) KB")
            if let url = item.sourceURL { meta("原始出处", url) }
            if let path = item.primaryPath { meta("文件路径", path) }
            if store.offlineIDs.contains(item.id) {
                Label("原文件已丢失 / 离线，缩略图与血缘保留", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundColor(.orange)
            }
        }
    }

    private func meta(_ key: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(key).font(.caption2).foregroundColor(.secondary)
            Text(value).font(.caption).textSelection(.enabled).lineLimit(3)
        }
    }
}

// MARK: - 标签编辑

struct FlowTags: View {
    let tags: [String]
    let onRemove: (String) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 6)], spacing: 6) {
            ForEach(tags, id: \.self) { tag in
                TagChip(title: tag, removable: true, onRemove: { onRemove(tag) })
            }
        }
    }
}

struct TagEditorSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let item: ClipItem
    @State private var input = ""

    private var currentTags: [String] {
        store.clips.first(where: { $0.id == item.id })?.userTags ?? item.userTags
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("标签管理").font(.headline)
            Text(item.displayTitle.tfTruncate(60)).font(.caption).foregroundColor(.secondary)
            HStack {
                TextField("#标签名", text: $input)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(add)
                Button("添加", action: add)
            }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 90))], spacing: 8) {
                    ForEach(currentTags, id: \.self) { tag in
                        TagChip(title: tag, removable: true, onRemove: {
                            store.removeTag(tag, from: item.id)
                        })
                    }
                }
            }
            .frame(height: 130)
            HStack {
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 400, height: 280)
    }

    private func add() {
        store.addTag(input, to: item.id)
        input = ""
    }
}

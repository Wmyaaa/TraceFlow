import Foundation
import SwiftUI
import AppKit
import Combine

// MARK: - 编辑器工作区

struct EditorWorkspace: View {
    @EnvironmentObject var store: Store
    @ObservedObject var tabs: EditorTabs
    /// 左侧文件树（位于标签栏之下，与编辑区一起放在 HSplitView 里）
    let sidebar: AnyView
    let onOpenFolder: () -> Void
    var onCloseWorkspace: (() -> Void)? = nil
    let onTogglePanel: () -> Void
    let onShowSettings: () -> Void
    let onRefresh: () -> Void
    @State private var completionQuery = ""
    @State private var showReferenceDrawer = false
    @State private var showSearch = false
    @State private var searchFocusToken = 0
    @AppStorage("tf.sidebarVisible") private var sidebarVisible = true
    @State private var leftDockTab: Int = 0   // 0: 元件库（仅画板标签）, 1: 工作区文件树
    @State private var showResults = false
    @State private var folderMode = false
    @StateObject private var folderSearch = FolderSearchModel()
    @State private var statusPopup: StatusPopup? = nil
    @State private var detectedIndentLabel = ""
    @FocusState private var gotoFocused: Bool
    @State private var gotoText = ""
    @State private var languageFilter = ""
    @State private var tagInput = ""

    var body: some View {
        mainBody
            .onAppear {
                WorkspaceMenuBridge.shared.toggleSearch = {
                    if showSearch { showSearch = false } else { openSearch(folder: false) }
                }
                WorkspaceMenuBridge.shared.openReferenceDrawer = { showReferenceDrawer = true }
            }
            .overlayPreferenceValue(StatusChipAnchorKey.self) { anchors in
                GeometryReader { geo in
                    statusPopupLayer(geo: geo, anchors: anchors)
                }
            }
    }

    private var mainBody: some View {
        VStack(spacing: 0) {
            tabBar
            HSplitView {
                if sidebarVisible {
                    if let session = tabs.active, let diagram = session.diagram {
                        VStack(spacing: 0) {
                            HStack(spacing: 4) {
                                leftDockButton("元件库", active: leftDockTab == 0) { leftDockTab = 0 }
                                leftDockButton("工作区", active: leftDockTab == 1) { leftDockTab = 1 }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 7)
                            .background(TF.chromeBG)
                            Rectangle().fill(TF.hairline).frame(height: 1)
                            if leftDockTab == 0 {
                                DiagramPaletteSidebar(session: diagram)
                            } else {
                                sidebar
                            }
                        }
                        .frame(minWidth: 180, idealWidth: 232, maxWidth: 360)
                    } else {
                        sidebar
                            .frame(minWidth: 160, idealWidth: 192, maxWidth: 360)
                    }
                }
                VStack(spacing: 0) {
                    if let session = tabs.active, session.isTextDocument {
                        formatBanner(session)
                            .zIndex(2)
                    }
                    if showSearch, tabs.active?.isTextDocument == true {
                        searchBar()
                            .zIndex(2)
                    }
                    if let session = tabs.active, let diagram = session.diagram {
                        DiagramWorkspaceView(session: diagram, editorSession: session)
                    } else if let session = tabs.active, let media = session.media {
                        MediaWorkspaceView(media: media, editorSession: session)
                    } else if let session = tabs.active {
                        ZStack(alignment: .topLeading) {
                            HStack(spacing: 0) {
                                if session.showOutline { outlinePanel(session) }
                                editorBody(session)
                                if session.showMinimap { SessionMinimapView(session: session) }
                                if session.showPreview {
                                    Rectangle().fill(TF.hairline).frame(width: 1)
                                    MarkdownPreview(session: session, syncEnabled: store.markdownPreviewSync)
                                        .frame(minWidth: 260, maxWidth: .infinity, maxHeight: .infinity)
                                }
                            }
                            if session.completion != nil { completionPanel(session) }
                            if showReferenceDrawer {
                                ReferenceDrawer(onPick: { clip in
                                    session.insertReference(clip: clip)
                                    showReferenceDrawer = false
                                }, onClose: { showReferenceDrawer = false })
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                                .padding(.top, 40)
                                .padding(.trailing, 12)
                                .transition(.move(edge: .trailing))
                            }
                        }
                    } else {
                        // 关闭最后一个标签页后保留空白页（VSCode / Sublime 风格）
                        VStack(spacing: 16) {
                            Spacer()
                            Image(systemName: "doc.text.magnifyingglass")
                                .font(.system(size: 64))
                                .foregroundColor(TF.border10)
                                .padding(.bottom, 16)
                            Text("TraceFlow Editor")
                                .font(.system(size: 24, weight: .medium))
                                .foregroundColor(TF.inkFaint)
                            Text("按 ⌘T 或点击标签栏的 + 新建文档")
                                .font(.system(size: 12))
                                .foregroundColor(TF.inkFaint)
                            Spacer()
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(TF.editorBG)
                    }
                    if showResults, let session = tabs.active, session.isTextDocument {
                        SearchResultsPanel(session: session, folder: folderSearch, folderMode: folderMode,
                                           onSelectMode: { workspace in
                                               folderMode = workspace
                                               if workspace { openSearch(folder: true) }
                                           },
                                           onOpen: { url, match in
                                               tabs.open(url: url)
                                               tabs.active?.select(match: match)
                                           },
                                           onClose: { showResults = false })
                    }
                }
                .frame(minWidth: 420, maxWidth: .infinity)
            }
            if let session = tabs.active {
                if let diagram = session.diagram {
                    DiagramStatusBar(session: diagram, editorSession: session)
                } else if let media = session.media {
                    MediaStatusBar(media: media, editorSession: session)
                } else {
                    statusBar(session)
                }
            }
        }
        .background(TF.editorBG)
        .tfDialogHost(tabs)
        .alert(Text(tabs.alert?.title ?? ""),
               isPresented: Binding(get: { tabs.alert != nil },
                                    set: { presented in
                                        if !presented { tabs.alert = nil }
                                    }),
               presenting: tabs.alert) { item in
            switch item {
            case .unsaved:
                Button("保存") { tabs.resolveUnsavedClose(save: true) }
                Button("取消", role: .cancel) { tabs.dismissAlert() }
                Button("不保存", role: .destructive) { tabs.resolveUnsavedClose(save: false) }
            case .externalConflict:
                Button("保留我的修改") { tabs.resolveExternalConflict(keepMine: true) }
                Button("重新加载", role: .destructive) { tabs.resolveExternalConflict(keepMine: false) }
                Button("另存为…") { tabs.resolveExternalConflict(keepMine: true, saveAs: true) }
            case .unsavedBatch:
                Button("全部保存") { tabs.resolveBatchClose(save: true) }
                Button("取消", role: .cancel) { tabs.dismissAlert() }
                Button("全部不保存", role: .destructive) { tabs.resolveBatchClose(save: false) }
            case .lastTab:
                Button("保留空白页") { tabs.chooseLastTabAction(.blankPage) }
                Button("取消", role: .cancel) { tabs.dismissAlert() }
                Button("关闭窗口", role: .destructive) { tabs.chooseLastTabAction(.closeWindow) }
            }
        } message: { item in
            Text(item.message)
        }
        .background(
            Group {
                // 设计稿没有工具栏，常用操作改为快捷键 + 右上角菜单面板
                // ⌘F / ⌥⌘F：搜索 / 替换；⌘S：保存；⌘O：打开；⌘T：新建；⌘W：关闭当前标签
                if tabs.active?.isTextDocument == true {
                    Button("") { openSearch(folder: false) }
                        .keyboardShortcut("f", modifiers: .command)
                    Button("") { openSearch(folder: false) }
                        .keyboardShortcut("f", modifiers: .control)
                    Button("") { openSearch(folder: false) }
                        .keyboardShortcut("f", modifiers: [.command, .option])
                    Button("") { openSearch(folder: true) }
                        .keyboardShortcut("f", modifiers: [.command, .shift])
                    Button("") { tabs.active?.findNext(forward: true) }
                        .keyboardShortcut("g", modifiers: .command)
                    Button("") { tabs.active?.findNext(forward: false) }
                        .keyboardShortcut("g", modifiers: [.command, .shift])
                    Button("") { tabs.active?.useSelectionForSearch(); tabs.active?.search() }
                        .keyboardShortcut("e", modifiers: .command)
                    Button("") { store.fontSize = min(22, store.fontSize + 1) }
                        .keyboardShortcut("=", modifiers: .command)
                    Button("") { store.fontSize = min(22, store.fontSize + 1) }
                        .keyboardShortcut("+", modifiers: .command)
                    Button("") { store.fontSize = max(10, store.fontSize - 1) }
                        .keyboardShortcut("-", modifiers: .command)
                    Button("") { store.fontSize = 13.5 }
                        .keyboardShortcut("0", modifiers: .command)
                    Button("") { store.wordWrap.toggle() }
                        .keyboardShortcut("z", modifiers: .option)
                    Button("") { store.showLineNumbers.toggle() }
                        .keyboardShortcut("l", modifiers: [.command, .option])
                } else if let media = tabs.active?.media, media.kind == .image {
                    Button("") { media.zoomIn() }
                        .keyboardShortcut("=", modifiers: .command)
                    Button("") { media.zoomIn() }
                        .keyboardShortcut("+", modifiers: .command)
                    Button("") { media.zoomOut() }
                        .keyboardShortcut("-", modifiers: .command)
                    Button("") { media.fitToWindow() }
                        .keyboardShortcut("0", modifiers: .command)
                }
                Button("") { tabs.active?.save() }
                    .keyboardShortcut("s", modifiers: .command)
                Button("") { openFile() }
                    .keyboardShortcut("o", modifiers: .command)
                Button("") { tabs.openNewUntitled() }
                    .keyboardShortcut("t", modifiers: .command)
                Button("") {
                    if let id = tabs.active?.id { tabs.close(id: id) }
                }
                    .keyboardShortcut("w", modifiers: .command)
            }
            .frame(width: 0, height: 0)
            .opacity(0)
            .allowsHitTesting(false)
        )
    }

    private func leftDockButton(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: active ? .medium : .regular))
                .foregroundColor(active ? TF.inkStrong : TF.inkSubtle)
                .frame(maxWidth: .infinity)
                .frame(height: 25)
                .background(RoundedRectangle(cornerRadius: 6)
                    .fill(active ? TF.tabInactive : Color.clear))
        }
        .buttonStyle(.plain)
    }

    // MARK: 标签栏（40px / #181818；激活标签顶部 2px 蓝线）

    private let tabMinWidth: CGFloat = 54
    private let tabMaxWidth: CGFloat = 220

    /// 标签自适应：默认占满窗口标签栏可用宽度（单标签上限 220px），占满后按比例均分缩小，最小保留文件图标与关闭按钮（54px），超出后再横向滚动
    private func tabWidth(available: CGFloat, count: Int) -> CGFloat {
        guard count > 0 else { return tabMaxWidth }
        return min(tabMaxWidth, max(tabMinWidth, available / CGFloat(count)))
    }

    private func scrollToActive(_ proxy: ScrollViewProxy, _ id: String?) {
        guard let id = id else { return }
        // 等新标签完成布局后再滚动
        DispatchQueue.main.async {
            withAnimation(.easeInOut(duration: 0.2)) {
                proxy.scrollTo(id, anchor: .center)
            }
        }
    }

    private var tabBar: some View {
        HStack(spacing: 0) {
            // 方案 A：自绘原生风格红黄绿按钮（垂直居中，绿灯单击系统全屏，悬停/右键分屏与跨屏移动）
            CustomTrafficLightsView()
                .fixedSize()
                .layoutPriority(2)

            // 工作区折叠/展开按钮（⌘B）：固定尺寸与高优先级，避免折叠 HSplitView 时被挤压
            Button {
                sidebarVisible.toggle()
            } label: {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(sidebarVisible ? TF.ink : TF.inkSubtle)
                    .frame(width: 28, height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(sidebarVisible ? TF.surfaceHover : TF.surfaceSubtle)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut("b", modifiers: .command)
            .help(sidebarVisible ? "折叠工作区（⌘B）" : "展开工作区（⌘B）")
            .fixedSize()
            .layoutPriority(2)
            .padding(.trailing, 8)

            if !tabs.sessions.isEmpty {
                GeometryReader { geo in
                    let width = tabWidth(available: geo.size.width, count: tabs.sessions.count)
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 0) {
                                ForEach(tabs.sessions) { session in
                                    EditorTabItem(session: session,
                                                  isActive: session.id == tabs.activeID,
                                                  tabWidth: width,
                                                  tabs: tabs,
                                                  onSelect: { tabs.activeID = session.id },
                                                  onClose: { tabs.close(id: session.id) })
                                        .frame(width: width)
                                        .id(session.id)
                                        .onDrag { NSItemProvider(object: session.id as NSString) }
                                        .onDrop(of: [.text], isTargeted: nil) { providers in
                                            guard let provider = providers.first else { return false }
                                            _ = provider.loadObject(ofClass: NSString.self) { object, _ in
                                                guard let dragged = object as? String else { return }
                                                DispatchQueue.main.async { tabs.moveTab(id: dragged, before: session.id) }
                                            }
                                            return true
                                        }
                                }
                            }
                        }
                        .onChange(of: tabs.activeID) { id in scrollToActive(proxy, id) }
                        .onChange(of: tabs.sessions.count) { _ in scrollToActive(proxy, tabs.activeID) }
                    }
                }
                // layoutPriority(1) 确保标签区优先占满窗口标签栏全部可用宽度，不再与右侧拖动区 50/50 平分
                .frame(maxWidth: CGFloat(tabs.sessions.count) * tabMaxWidth)
                .frame(height: 40)
                .layoutPriority(1)
            }

            // 「+」紧跟在最后一个标签页右侧（无标签时直接紧贴左侧按钮），高度与行内垂直位置保持不变
            TabPlusButton { tabs.openNewUntitled() }
                .fixedSize()
                .layoutPriority(2)
                .padding(.leading, tabs.sessions.isEmpty ? 0 : 6)

            // 窗口拖动绑定在「+」按钮与右侧操作区之间的空白处（保留最小 24pt 可拖动区）
            WindowDragArea()
                .frame(minWidth: 24, maxWidth: .infinity, maxHeight: .infinity)

            if tabs.active?.isTextDocument == true {
                HeaderIconButton(symbol: "magnifyingglass", help: "搜索 / 替换 (⌘F / ⌃F)") {
                    if showSearch { showSearch = false } else { openSearch(folder: false) }
                }
                .fixedSize()
                .layoutPriority(2)
                .padding(.trailing, 16)
            }
        }
        .frame(height: 40)
        .background(TF.chromeBG)
    }

    private func openFile() { tabs.openPanel() }

    private func openSearch(folder: Bool) {
        folderMode = folder
        showSearch = true
        searchFocusToken &+= 1
        if !folder { tabs.active?.useSelectionForSearch() }
        if !(tabs.active?.query.isEmpty ?? true) && !folder { tabs.active?.search() }
    }

    private func runSearch() {
        guard let session = tabs.active else { return }
        if folderMode {
            showResults = true
            folderSearch.search(query: session.query, options: session.searchOptions)
        } else {
            session.search()
            session.findNext(forward: true)
        }
    }

    private func optionBinding(_ keyPath: WritableKeyPath<SearchOptions, Bool>) -> Binding<Bool> {
        Binding(get: { tabs.active?.searchOptions[keyPath: keyPath] ?? false },
                set: { newValue in
                    tabs.active?.searchOptions[keyPath: keyPath] = newValue
                    if !folderMode { tabs.active?.search() }
                })
    }

    /// 计数文字：当前文件「第 3 / 128 个」
    private func counterText(_ session: EditorSession) -> String {
        if session.query.isEmpty { return "" }
        if session.isSearching { return "搜索中…" }
        if session.matchTotal == 0 { return "无结果" }
        if let i = session.currentMatchIndex { return "第 \(i + 1) / \(session.matchTotal) 个" }
        return "共 \(session.matchTotal) 个"
    }

    // MARK: 搜索栏（预期 UI：当前文件模式 2 行；工作区模式 3 行）

    private func searchBar() -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                if folderMode {
                    // 当前文件 | 工作区 ⌘⇧F 分段
                    HStack(spacing: 0) {
                        SearchSegButton(title: "当前文件", isOn: false) { folderMode = false; tabs.active?.search() }
                        SearchSegButton(title: "工作区 ⌘⇧F", isOn: true) {}
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(TF.surfaceHover, lineWidth: 1))
                }
                SearchField(placeholder: folderMode ? "在工作区中查找" : "查找",
                            text: Binding(get: { tabs.active?.query ?? "" },
                                          set: { tabs.active?.query = $0
                                                 if !folderMode { tabs.active?.search() } }),
                            mono: true, emphasized: true,
                            focusToken: searchFocusToken,
                            onSubmit: { if folderMode { runSearch() } else { tabs.active?.findNext(forward: true) } })
                SearchToggle(title: "Aa", help: "区分大小写", isOn: optionBinding(\.caseSensitive))
                SearchToggle(title: "全词", help: "全词匹配", isOn: optionBinding(\.wholeWord))
                SearchToggle(title: ".*", help: "正则表达式", isOn: optionBinding(\.regex))
                SearchToggle(title: "多行", help: "多行匹配（文件较大时不可用）", isOn: optionBinding(\.multiline))
                if !folderMode {
                    SearchToggle(title: "选区内", help: "仅在选区内", isOn: Binding(
                        get: { tabs.active?.searchOptions.inSelection ?? false },
                        set: { tabs.active?.setSearchInSelection($0) }))
                    if let session = tabs.active {
                        Button { showResults.toggle(); folderMode = false } label: {
                            Text(counterText(session))
                                .foregroundColor(TF.inkMuted)
                                .frame(minWidth: 92)
                        }
                        .buttonStyle(.plain)
                        .help("点击展开 / 收起结果列表")
                    }
                    SearchToggle(title: "↑", help: "上一个 (⌘⇧G)", isOn: .constant(false)) {
                        tabs.active?.findNext(forward: false)
                    }
                    SearchToggle(title: "↓", help: "下一个 (⌘G)", isOn: .constant(false)) {
                        tabs.active?.findNext(forward: true)
                    }
                }
                Button { showSearch = false } label: {
                    Text("×").font(.system(size: 14)).foregroundColor(TF.inkSubtle)
                        .frame(width: 24, height: 28)
                }
                .buttonStyle(.plain)
                .help("关闭搜索栏")
            }

            HStack(spacing: 6) {
                SearchField(placeholder: "替换为",
                            text: Binding(get: { tabs.active?.replacement ?? "" },
                                          set: { tabs.active?.replacement = $0 }),
                            mono: true, emphasized: false,
                            onSubmit: { if !folderMode { tabs.active?.replaceCurrent() } })
                if folderMode {
                    SearchToggle(title: "预览替换…", help: "预览并执行跨文件替换", isOn: .constant(false), strongText: true) {
                        previewFolderReplace()
                    }
                } else if tabs.active?.isReplacing == true {
                    SearchToggle(title: "取消 \(Int((tabs.active?.replaceProgress ?? 0) * 100))%",
                                 help: "取消全部替换", isOn: .constant(false), strongText: true) {
                        tabs.active?.cancelReplace()
                    }
                } else {
                    SearchToggle(title: "替换", help: "替换当前并跳到下一个", isOn: .constant(false), strongText: true) {
                        tabs.active?.replaceCurrent()
                    }
                    SearchToggle(title: "全部替换", help: "全部替换", isOn: .constant(false), strongText: true) {
                        tabs.active?.replaceAll()
                    }
                    Text("⌘G 下一个 · ⌘E 用选中内容查找")
                        .foregroundColor(TF.inkSubtle)
                        .padding(.leading, 4)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
            }

            if folderMode {
                HStack(spacing: 6) {
                    Text("文件").foregroundColor(TF.inkSubtle)
                    SearchField(placeholder: "*.swift, *.md",
                                text: Binding(get: { folderSearch.includeText },
                                              set: { folderSearch.includeText = $0 }),
                                mono: false, emphasized: false, onSubmit: { runSearch() })
                        .frame(width: 240)
                    Text("排除").foregroundColor(TF.inkSubtle).padding(.leading, 8)
                    SearchField(placeholder: ".git, node_modules",
                                text: Binding(get: { folderSearch.excludeText },
                                              set: { folderSearch.excludeText = $0 }),
                                mono: false, emphasized: false, onSubmit: { runSearch() })
                        .frame(width: 240)
                    Spacer(minLength: 0)
                    Text(folderSummary)
                        .foregroundColor(TF.inkSubtle)
                    SearchToggle(title: folderSearch.root?.lastPathComponent ?? "选择文件夹…",
                                 help: "选择搜索的文件夹", isOn: .constant(false)) { folderSearch.chooseFolder() }
                    SearchToggle(title: folderSearch.isRunning ? "停止" : "搜索",
                                 help: "开始 / 停止搜索", isOn: .constant(false), strongText: true) {
                        if folderSearch.isRunning { folderSearch.cancel() } else { runSearch() }
                    }
                }
            }
            if let err = tabs.active?.searchError {
                HStack {
                    Text("正则错误：\(err)")
                        .font(.system(size: 11))
                        .foregroundColor(TF.danger)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(TF.chromeBG)
        .overlay(alignment: .bottom) { Rectangle().fill(TF.hairline).frame(height: 1) }
    }

    private var folderSummary: String {
        if folderSearch.isRunning { return "搜索中… 已扫描 \(folderSearch.scannedFiles) 个文件" }
        if folderSearch.results.isEmpty { return folderSearch.message ?? "" }
        return "\(folderSearch.totalMatches) 处匹配 · \(folderSearch.results.count) 个文件"
    }

    /// 跨文件替换预览：列出每个文件的替换数，确认后写入磁盘（已打开且有未保存修改的文件会跳过）
    private func previewFolderReplace() {
        guard let session = tabs.active, !folderSearch.results.isEmpty else {
            tabs.active?.status = "请先在工作区中搜索，再预览替换"
            return
        }
        let results = folderSearch.results
        let shown = results.prefix(6).map { fm in
            DialogRow(left: fm.relativePath, right: "\(fm.total) 处")
        }
        var rows = Array(shown)
        if results.count > shown.count {
            rows.append(DialogRow(left: "另有 \(results.count - shown.count) 个文件…", right: ""))
        }
        let query = session.query, replacement = session.replacement, options = session.searchOptions
        let spec = DialogSpec(
            icon: .warn,
            title: "将在 \(results.count) 个文件中替换 \(DialogFormat.number(folderSearch.totalMatches)) 处",
            message: [DialogSegment("把「\(query)」替换为「\(replacement)」。"),
                      DialogSegment("直接写入磁盘，无法撤销", .emphasis),
                      DialogSegment("；已打开并有未保存修改的文件会被跳过。")],
            box: .rows(rows),
            buttons: [
                DialogButton("取消", role: .cancel),
                DialogButton("替换", style: .primary) {
                    folderSearch.replaceAll(query: query, replacement: replacement, options: options,
                                            isOpenAndDirty: { url in
                                                tabs.sessions.contains {
                                                    $0.isDirty && $0.file.url.standardizedFileURL == url.standardizedFileURL
                                                }
                                            })
                }
            ])
        tabs.dialogs.present(spec)
    }

    // MARK: 主体

    private func editorBody(_ session: EditorSession) -> some View {
        ZStack(alignment: .center) {
            LargeTextView(session: session, store: store, fontSize: store.fontSize,
                          onRightClick: { showReferenceDrawer = true },
                          onOpenFile: { url in tabs.open(url: url) })
                .frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity)
        }
        .clipped()
    }

    private func outlinePanel(_ session: EditorSession) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "大纲", systemImage: "list.bullet.indent")
            List {
                ForEach(session.outline) { node in
                    Button(action: { session.jump(to: node.line) }) {
                        HStack(spacing: 4) {
                            ForEach(0..<max(0, node.level - 1), id: \.self) { _ in
                                Text(" ").frame(width: 6)
                            }
                            Text(node.text.tfTruncate(24))
                                .font(.system(size: 11))
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .listStyle(.plain)
        }
        .frame(width: 170)
        .background(TF.chromeBG)
        .overlay(alignment: .trailing) { Rectangle().fill(TF.hairline).frame(width: 1) }
    }

    private func statusBar(_ session: EditorSession) -> some View {
        let stats = session.charStats
        let statsChipTitle: String = {
            if !session.charStatsReady { return "字数统计中…" }
            return "有效 \(DialogFormat.number(stats.effectiveCount)) · 总字数 \(DialogFormat.number(stats.totalCount))"
        }()
        let statsHelpText: String = {
            if !session.charStatsReady { return "正在后台统计文档有效字符与总字数…" }
            return "有效字符（不含空白与不可打印字符）：\(DialogFormat.number(stats.effectiveCount))\n"
                + "所有字数（含可见、空白、换行与不可打印字符）：\(DialogFormat.number(stats.totalCount))\n"
                + "空白与换行：\(DialogFormat.number(stats.whitespaceCount)) · 不可打印字符：\(DialogFormat.number(stats.nonPrintableCount)) · 总行数：\(DialogFormat.number(session.file.lineCount))"
        }()
        return HStack(spacing: 0) {
            HStack(spacing: 10) {
                if let cursor = session.cursors.first {
                    StatusChip(title: "Ln \(cursor.line + 1), Col \(cursor.column + 1)"
                                + (session.selectionSummary.map { " · \($0)" } ?? "") + " ▾",
                               kind: .goto, active: statusPopup == .goto) { togglePopup(.goto, session) }
                        .padding(.leading, -6)
                }
                let lineage = lineageCount(session)
                if lineage > 0 {
                    HStack(spacing: 4) {
                        Image(systemName: "link")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(TF.blue400)
                        Text("\(lineage) 处血缘")
                    }
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                StatusChip(title: "\(session.indentStyle.label) ▾", kind: .indent,
                           active: statusPopup == .indent) { togglePopup(.indent, session) }
                StatusChip(title: "\(session.format.encodingDisplay) ▾", kind: .encoding,
                           active: statusPopup == .encoding) { togglePopup(.encoding, session) }
                StatusChip(title: "\(session.format.eolDisplay) ▾", kind: .eol,
                           active: statusPopup == .eol,
                           tint: session.format.isMixedEOL ? TF.amber : nil) { togglePopup(.eol, session) }
                StatusChip(title: "\(StatusLanguage.title(session.languageSpec)) ▾", kind: .language,
                           active: statusPopup == .language) { togglePopup(.language, session) }
                Text(session.file.byteCount.tfBytes()).padding(.horizontal, 4)
                StatusChip(title: statsChipTitle,
                           kind: .stats,
                           active: statusPopup == .stats,
                           tint: stats.nonPrintableCount > 0 ? TF.amber : nil) {
                    togglePopup(.stats, session)
                }
                .help(statsHelpText)
            }
        }
        .font(.system(size: 11.5))
        .foregroundColor(TF.inkSubtle)
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(TF.chromeBG)
        .overlay(alignment: .top) { Rectangle().fill(TF.hairline).frame(height: 1) }
    }

    private func togglePopup(_ popup: StatusPopup, _ session: EditorSession) {
        if statusPopup == popup { statusPopup = nil; return }
        gotoText = ""
        languageFilter = ""
        if popup == .indent {
            var lines: [String] = []
            let n = min(session.file.lineCount, 2000)
            lines.reserveCapacity(n)
            for i in 0..<n { lines.append(session.file.lineText(at: i)) }
            let d = IndentStyle.detect(lines: lines)
            detectedIndentLabel = d.useSpaces ? "空格 \(d.width)" : "Tab"
        }
        statusPopup = popup
        if popup == .goto {
            DispatchQueue.main.async { gotoFocused = true }
        }
    }

    // MARK: 状态栏弹出菜单（预期 UI：#2A2A2C / 圆角 10 / 1px 边框 / 阴影）

    private func popupWidth(_ popup: StatusPopup) -> CGFloat {
        switch popup {
        case .goto: return 230
        case .stats: return 260
        case .indent: return 250
        case .encoding: return 272
        case .eol, .language: return 232
        }
    }

    @ViewBuilder
    private func statusPopupLayer(geo: GeometryProxy, anchors: [StatusPopup: Anchor<CGRect>]) -> some View {
        if let session = tabs.active, let popup = statusPopup, let anchor = anchors[popup] {
            let rect = geo[anchor]
            let width = popupWidth(popup)
            let left = min(max(8, rect.minX), max(8, geo.size.width - width - 8))
            ZStack(alignment: .bottomLeading) {
                Color.black.opacity(0.001)
                    .contentShape(Rectangle())
                    .onTapGesture { statusPopup = nil }
                statusPopupBody(popup, session)
                    .frame(width: width)
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 10).fill(TF.popupBG))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(TF.border10, lineWidth: 1))
                    .shadow(color: Color.black.opacity(0.55), radius: 16, x: 0, y: 12)
                    .padding(.leading, left)
                    .padding(.bottom, max(0, geo.size.height - rect.minY + 6))
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    @ViewBuilder
    private func statusPopupBody(_ popup: StatusPopup, _ session: EditorSession) -> some View {
        switch popup {
        case .goto: gotoMenu(session)
        case .stats: statsMenu(session)
        case .indent: indentMenu(session)
        case .encoding: encodingMenu(session)
        case .eol: eolMenu(session)
        case .language: languageMenu(session)
        }
    }

    private func statsMenu(_ session: EditorSession) -> some View {
        let s = session.charStats
        let selStats: DocumentCharacterStats? = session.hasSelection ? DocumentCharacterStats.measure(session.selectedText()) : nil
        return VStack(alignment: .leading, spacing: 0) {
            PopHeader("文档字数统计")
            statsRow(label: "有效字符（不含空白/不可打印）", value: DialogFormat.number(s.effectiveCount))
            statsRow(label: "所有字数（含可见与不可见字符）", value: DialogFormat.number(s.totalCount), strong: true)
            PopSeparator()
            statsRow(label: "空白与换行字符", value: DialogFormat.number(s.whitespaceCount))
            statsRow(label: "不可打印控制字符",
                     value: DialogFormat.number(s.nonPrintableCount),
                     valueColor: s.nonPrintableCount > 0 ? TF.amber : nil)
            statsRow(label: "总行数", value: DialogFormat.number(session.file.lineCount))
            statsRow(label: "文件体积", value: session.file.byteCount.tfBytes())
            if let sel = selStats {
                PopSeparator()
                PopHeader("当前选中区域")
                statsRow(label: "选中有效字符", value: DialogFormat.number(sel.effectiveCount))
                statsRow(label: "选中总字数", value: DialogFormat.number(sel.totalCount))
            }
        }
        .padding(.bottom, 4)
    }

    private func statsRow(label: String, value: String, strong: Bool = false, valueColor: Color? = nil) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 11.5))
                .foregroundColor(strong ? TF.inkStrong : TF.inkMuted)
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 11.5, weight: strong ? .semibold : .regular, design: .monospaced))
                .foregroundColor(valueColor ?? (strong ? TF.inkStrong : TF.ink))
        }
        .padding(.horizontal, 10)
        .frame(height: 24)
    }

    @ViewBuilder
    private func formatBanner(_ session: EditorSession) -> some View {
        if let warning = session.encodingWarning {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundColor(TF.amber)
                Text(warning)
                    .font(.system(size: 11.5))
                    .foregroundColor(TF.amber)
                    .lineLimit(2)
                Spacer()
                TFSmallButton(title: "按 GB18030 重开") { session.reopen(with: .gb18030) }
                TFSmallButton(title: "忽略") { session.encodingWarning = nil }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(TF.amber.opacity(0.10))
            .overlay(alignment: .bottom) { Rectangle().fill(TF.amber.opacity(0.22)).frame(height: 1) }
        } else if session.format.isMixedEOL {
            HStack(spacing: 10) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .foregroundColor(TF.amber)
                Text("检测到混合换行符（主导：\(session.format.eol.label)），未改动行保存时按原字节保真。")
                    .font(.system(size: 11.5))
                    .foregroundColor(TF.amber)
                    .lineLimit(1)
                Spacer()
                TFSmallButton(title: "统一为 LF") { session.convertEOL(to: .lf) }
                TFSmallButton(title: "统一为 CRLF") { session.convertEOL(to: .crlf) }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(TF.amber.opacity(0.08))
            .overlay(alignment: .bottom) { Rectangle().fill(TF.amber.opacity(0.20)).frame(height: 1) }
        }
    }

    private func encodingMenu(_ session: EditorSession) -> some View {
        let order: [TextEncoding] = [.utf8, .gb18030, .utf16LE, .utf16BE]
        return VStack(alignment: .leading, spacing: 0) {
            PopHeader("按指定编码重新打开（仅改解读，不改文件）")
            ForEach(order) { enc in
                let current = session.format.encoding == enc
                PopItem(title: enc.label, checked: current, hint: current ? "当前" : nil) {
                    statusPopup = nil
                    DispatchQueue.main.async { session.reopen(with: enc) }
                }
            }
            PopSeparator()
            PopHeader("转换编码并保存（改写入方式，可撤销）")
            PopItem(title: "转换为 UTF-8") {
                statusPopup = nil
                session.convertEncoding(to: .utf8, hasBOM: false)
            }
            PopItem(title: "转换为 UTF-8 BOM") {
                statusPopup = nil
                session.convertEncoding(to: .utf8, hasBOM: true)
            }
            PopItem(title: "转换为 UTF-16 LE") {
                statusPopup = nil
                session.convertEncoding(to: .utf16LE, hasBOM: true)
            }
            Text("有未保存修改时，重新打开前会先确认。")
                .font(.system(size: 11))
                .foregroundColor(TF.inkSubtle)
                .lineSpacing(2)
                .padding(.horizontal, 10)
                .padding(.top, 6)
                .padding(.bottom, 4)
        }
    }

    /// 语言：手动覆盖扩展名推断（只影响高亮与注释语法）
    private func languageMenu(_ session: EditorSession) -> some View {
        let filtered = LanguageRegistry.all.filter {
            languageFilter.isEmpty || $0.displayName.localizedCaseInsensitiveContains(languageFilter)
                || StatusLanguage.title($0).localizedCaseInsensitiveContains(languageFilter)
                || $0.extensions.contains { $0.localizedCaseInsensitiveContains(languageFilter) }
        }
        return VStack(alignment: .leading, spacing: 0) {
            PopHeader("语言")
            TextField("搜索语言", text: $languageFilter)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundColor(TF.inkStrong)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 6).fill(TF.editorBG))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(TF.border10, lineWidth: 1))
                .padding(.horizontal, 10)
                .padding(.top, 2)
                .padding(.bottom, 6)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(filtered, id: \.id) { spec in
                        let current = session.languageSpec.id == spec.id
                        PopItem(title: StatusLanguage.title(spec),
                                hint: current ? nil : spec.extensions.first.map { ".\($0)" },
                                tag: current ? "当前" : nil) {
                            session.languageOverride = spec.id
                            session.rebuildHighlight()
                            statusPopup = nil
                        }
                    }
                }
            }
            .frame(maxHeight: 220)
            if session.languageOverride != nil {
                PopSeparator()
                PopItem(title: "自动（按扩展名）") {
                    session.languageOverride = nil
                    session.rebuildHighlight()
                    statusPopup = nil
                }
            }
        }
    }

    /// 跳转到行：支持「行」或「行:列」
    private func gotoMenu(_ session: EditorSession) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            PopHeader("跳转到行")
            HStack(spacing: 6) {
                TextField("行 或 行:列", text: $gotoText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundColor(TF.inkStrong)
                    .focused($gotoFocused)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(RoundedRectangle(cornerRadius: 6).fill(TF.editorBG))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(hex: 0x3B82F6), lineWidth: 1))
                    .onSubmit { performGoto(session) }
                Button { performGoto(session) } label: {
                    Text("跳转")
                        .font(.system(size: 12))
                        .foregroundColor(TF.inkStrong)
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color(hex: 0x3B82F6)))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.top, 2)
            .padding(.bottom, 6)
            Text("共 \(session.file.lineCount) 行 · 可输入 行:列 如 3:12")
                .font(.system(size: 11))
                .foregroundColor(TF.inkSubtle)
                .padding(.horizontal, 10)
                .padding(.bottom, 6)
        }
    }

    private func performGoto(_ session: EditorSession) {
        let parts = gotoText.split(separator: ":").map { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard let first = parts.first, let line = first, line >= 1 else { return }
        session.jump(to: line - 1)
        if parts.count > 1, let col = parts[1], col >= 1 {
            let target = min(line - 1, max(0, session.file.lineCount - 1))
            session.setCaret(CursorPosition(line: target,
                                            column: min(col - 1, session.file.lineText(at: target).count)))
        }
        statusPopup = nil
        gotoText = ""
    }

    /// 缩进方式：空格 / Tab 与宽度，另可把已有缩进整体转换（一次可撤销）
    private func indentMenu(_ session: EditorSession) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            PopHeader("缩进方式（检测结果：\(detectedIndentLabel)）")
            PopSegments(options: [("空格", session.indentStyle.useSpaces), ("Tab", !session.indentStyle.useSpaces)],
                        onPick: { session.indentStyle.useSpaces = ($0 == 0) })
                .padding(.horizontal, 10).padding(.top, 2).padding(.bottom, 6)
            PopSegments(options: [("2", session.indentStyle.width == 2),
                                  ("4", session.indentStyle.width == 4),
                                  ("8", session.indentStyle.width == 8)],
                        onPick: { session.indentStyle.width = [2, 4, 8][$0] })
                .padding(.horizontal, 10).padding(.bottom, 6)
            PopSeparator()
            PopItem(title: "将已有缩进转换为空格") {
                statusPopup = nil
                session.convertIndentation(toSpaces: true)
            }
            PopItem(title: "将已有缩进转换为 Tab") {
                statusPopup = nil
                session.convertIndentation(toSpaces: false)
            }
        }
    }

    private func eolMenu(_ session: EditorSession) -> some View {
        let hints: [LineEnding: String] = [.lf: "Unix / macOS", .crlf: "Windows", .cr: "旧 Mac"]
        return VStack(alignment: .leading, spacing: 0) {
            PopHeader("换行符（⌘Z 可撤销）")
            ForEach(LineEnding.allCases) { eol in
                PopItem(title: eol.label,
                        checked: !session.format.isMixedEOL && session.format.eol == eol,
                        hint: hints[eol]) {
                    statusPopup = nil
                    session.convertEOL(to: eol)
                }
            }
            if session.format.isMixedEOL {
                PopSeparator()
                Text("此文件混合了 \(session.format.eol.label) 与其他换行符，\n主导类型为 \(session.format.eol.label)。统一后保存将整体改写。")
                    .font(.system(size: 11.5))
                    .foregroundColor(TF.amber)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
                    .padding(.top, 4)
                    .padding(.bottom, 6)
            }
        }
    }

    private func lineageCount(_ session: EditorSession) -> Int {
        store.edges.filter { $0.documentID == session.documentID }.count
    }

    // MARK: @ 联想浮层

    private func completionPanel(_ session: EditorSession) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: "at").foregroundColor(.accentColor)
                Text("引用剪贴板 / 标签").font(.caption.bold())
                Spacer()
                Button { session.completion = nil } label: {
                    Image(systemName: "xmark").font(.caption)
                }
                .buttonStyle(.plain)
            }
            TextField("搜索历史或标签…", text: $completionQuery)
                .textFieldStyle(.roundedBorder)
                .font(.caption)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(store.clips.filter {
                        completionQuery.isEmpty || $0.searchable.contains(completionQuery.lowercased())
                    }.prefix(12)) { clip in
                        Button {
                            session.insertAnchor(clip: clip)
                            completionQuery = ""
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: clip.kind.symbol)
                                    .foregroundColor(clip.kind.tint)
                                    .font(.caption2)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(clip.displayTitle.tfTruncate(28)).font(.caption)
                                    Text("\(clip.sourceName) · \(clip.createdAt.tfRelative())")
                                        .font(.caption2).foregroundColor(.secondary)
                                }
                                Spacer()
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(height: 190)
        }
        .padding(12)
        .frame(width: 300)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(TF.popover)
                .shadow(color: Color.black.opacity(0.5), radius: 10, x: 0, y: 6)
        )
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(TF.border10, lineWidth: 1))
        .padding(.top, 40)
        .padding(.leading, 20)
    }
}

// MARK: - 标签栏 / 菜单 / 状态栏 / 搜索栏 的小组件

/// 单个标签：h-full px-4 gap-2 13px；激活 = #1E1E1E + 顶部 2px 蓝线；非激活 = #252526 / white/50
private struct EditorTabItem: View {
    @ObservedObject var session: EditorSession
    let isActive: Bool
    let tabWidth: CGFloat
    let tabs: EditorTabs
    let onSelect: () -> Void
    let onClose: () -> Void

    @State private var hovering = false
    @State private var closeHover = false

    private var background: Color {
        if isActive { return TF.editorBG }
        return hovering ? TF.surfaceSubtle : TF.tabInactive
    }

    var body: some View {
        let glyph = fileGlyph(for: session.title)
        let iconOnly = tabWidth < 74
        let compact = tabWidth < 104
        HStack(spacing: iconOnly ? 2 : (compact ? 4 : 6)) {
            // 选中手势只作用于图标与标题区域（撑满除关闭按钮外的全部宽度）
            HStack(spacing: compact ? 4 : 7) {
                Image(systemName: glyph.symbol)
                    .font(.system(size: 12))
                    .foregroundColor(glyph.color)
                    .frame(width: 14, alignment: .center)
                    .fixedSize()
                if !iconOnly {
                    Text(session.title)
                        .font(.system(size: 12.5))
                        .strikethrough(session.diskStatus == .deleted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if !compact && session.isReadOnlyOnDisk {
                        Image(systemName: "lock.fill").font(.system(size: 9))
                            .help("文件不可写：保存时将另存为")
                    }
                    if !compact && session.diskStatus == .deleted {
                        Text("已删除").font(.system(size: 10)).foregroundColor(TF.amber)
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(perform: onSelect)
            closeButton
        }
        .foregroundColor(isActive ? TF.inkStrong : TF.inkSubtle)
        .padding(.leading, iconOnly ? 8 : (compact ? 8 : 12))
        .padding(.trailing, iconOnly ? 5 : (compact ? 4 : 6))
        .frame(maxHeight: .infinity)
        .background(background)
        .overlay(alignment: .top) {
            if isActive { Rectangle().fill(TF.blue500).frame(height: 2) }
        }
        .overlay(alignment: .trailing) { Rectangle().fill(TF.tabBorder).frame(width: 1) }
        .contentShape(Rectangle())
        .help(session.title)
        .onHover { hovering = $0 }
        .animation(.easeInOut(duration: 0.15), value: hovering)
        .contextMenu { tabMenu }
    }

    /// 标签页右键菜单
    @ViewBuilder
    private var tabMenu: some View {
        let index = tabs.sessions.firstIndex { $0.id == session.id } ?? 0
        let count = tabs.sessions.count
        let url = session.file.url

        Button("关闭") { onClose() }
        Button("关闭其他标签页") { tabs.closeOthers(keeping: session.id) }
            .disabled(count <= 1)
        Button("关闭右侧标签页") { tabs.closeToRight(of: session.id) }
            .disabled(index >= count - 1)
        Button("关闭全部标签页") { tabs.closeAll() }
        Divider()
        if session.isMedia {
            Button("用默认应用打开") { FileActions.openWithDefaultApp(url) }
        } else {
            Button("保存") { session.save() }
                .disabled(!session.isDirty && !session.isUntitled)
            Button("另存为…") { tabs.saveAs(session) }
        }
        Button("重命名…") { FileActions.rename(url: url, tabs: tabs) }
        Divider()
        Button("在访达中显示") { FileActions.revealInFinder(url) }
        Button("在侧边栏中显示") {
            NotificationCenter.default.post(name: .tfRevealInTree, object: url)
        }
        Divider()
        Button("复制路径") { FileActions.copyToPasteboard(url.path) }
        if let root = tabs.workspaceURL {
            Button("复制相对路径") {
                FileActions.copyToPasteboard(FileActions.relativePath(of: url, root: root))
            }
        }
        Button("复制文件名") { FileActions.copyToPasteboard(url.lastPathComponent) }
    }

    /// 常驻关闭按钮：× 图标；有未保存修改时图标变黄，悬停出现浅色底。
    /// 用 onTapGesture 而非 Button：macOS 上 Button 嵌在横向 ScrollView 里常丢失点击。
    /// 命中区域撑满标签栏高度，避免顶部标题栏区域遮住可点击部分。
    private var closeButton: some View {
        ZStack {
            if session.isDirty && !closeHover {
                Circle()
                    .fill(TF.blue500)
                    .frame(width: 7, height: 7)
            } else {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(closeHover
                                     ? TF.inkStrong
                                     : isActive ? TF.inkMuted : TF.inkSubtle)
                    .frame(width: 16, height: 16)
                    .background(RoundedRectangle(cornerRadius: 4)
                        .fill(closeHover ? TF.surfaceActive : Color.clear))
            }
        }
        .frame(minWidth: 18, maxWidth: 18, maxHeight: .infinity, alignment: .center)
        .contentShape(Rectangle())
        .onHover { closeHover = $0 }
        .onTapGesture(perform: onClose)
        .help(session.isDirty ? "有未保存的修改（点击关闭）" : "关闭标签页")
    }
}

/// 标签栏空白处的窗口拖动区（双击切换铺满可用区/还原；拖动到屏幕顶部自动显示预览并铺满可用区）
private struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            if event.clickCount == 2 {
                MainWindowManager.shared.toggleFillOrRestore(window)
            } else {
                guard !window.styleMask.contains(.fullScreen) else { return }
                MainWindowManager.shared.beginWindowDrag(for: window)
                window.performDrag(with: event)
                MainWindowManager.shared.endWindowDrag(for: window)
            }
        }
    }
}

/// 新建标签页按钮：28×28 / rounded-md / white/40 → 悬停 white/10 + 白字
private struct TabPlusButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Image(systemName: "plus")
            .font(.system(size: 13, weight: .semibold))
            .foregroundColor(hovering ? TF.inkStrong : TF.inkSubtle)
            .frame(width: 28, height: 28)
            .background(RoundedRectangle(cornerRadius: 6)
                .fill(hovering ? TF.border10 : Color.clear))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .onTapGesture(perform: action)
            .help("新建标签页")
            .padding(.leading, 4)
    }
}

/// 右上角 16px 图标按钮：white/30 → 悬停白色
private struct HeaderIconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 14))
            .foregroundColor(hovering ? TF.inkStrong : TF.inkFaint)
            .frame(width: 20, height: 28)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .onTapGesture(perform: action)
            .help(help)
    }
}

private struct TFMenuRow: View {
    let symbol: String
    let title: String
    var shortcut: String? = nil
    var checked: Bool? = nil
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 11))
                    .foregroundColor(TF.inkSubtle)
                    .frame(width: 16)
                Text(title)
                    .foregroundColor(TF.ink)
                Spacer(minLength: 8)
                if let shortcut = shortcut {
                    Text(shortcut).foregroundColor(TF.inkFaint)
                }
                if checked == true {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(TF.blue400)
                }
            }
            .font(.system(size: 12))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 4)
                .fill(hovering ? TF.surfaceHover : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

private struct TFMenuDivider: View {
    var body: some View {
        Rectangle().fill(TF.border10).frame(height: 1).padding(.vertical, 4)
    }
}

/// 状态栏条目：hover:bg-white/10 px-1 rounded
private struct TFSmallButton: View {
    let title: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12))
                .foregroundColor(TF.ink)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 5)
                    .fill(hovering ? TF.surfaceActive : TF.surfaceHover))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// 蓝色胶囊开关（与血缘胶囊同一视觉语言）
private struct TFChipToggle: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        Button { isOn.toggle() } label: {
            Text(title)
                .font(.system(size: 12))
                .foregroundColor(isOn ? TF.blue400 : TF.inkSubtle)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background(Capsule().fill(isOn ? TF.blue500.opacity(0.10) : Color.clear))
                .overlay(Capsule().stroke(isOn ? TF.blue500.opacity(0.30) : TF.border10, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 引用抽屉

struct ReferenceDrawer: View {
    @EnvironmentObject var store: Store
    let onPick: (ClipItem) -> Void
    let onClose: () -> Void

    @State private var query = ""
    @State private var activeTag: String?

    private var filtered: [ClipItem] {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return store.clips.filter { clip in
            if let tag = activeTag, !clip.allTags.contains(tag) { return false }
            if !keyword.isEmpty && !clip.searchable.contains(keyword) { return false }
            return true
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("引用剪贴板", systemImage: "link.badge.plus").font(.headline)
                Spacer()
                Button { onClose() } label: {
                    Image(systemName: "xmark").font(.caption)
                }
                .buttonStyle(.plain)
            }

            TextField("搜索历史或标签…", text: $query)
                .textFieldStyle(.roundedBorder)
                .font(.caption)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    TagChip(title: "全部", active: activeTag == nil, onTap: { activeTag = nil })
                    ForEach(store.tags) { tag in
                        TagChip(title: tag.name, active: activeTag == tag.name, onTap: {
                            activeTag = activeTag == tag.name ? nil : tag.name
                        })
                    }
                }
            }

            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(filtered.prefix(100)) { clip in
                        Button {
                            onPick(clip)
                        } label: {
                            HStack(spacing: 8) {
                                ClipThumbnail(item: clip, offline: store.offlineIDs.contains(clip.id), size: 32)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(clip.displayTitle.tfTruncate(40)).font(.caption).lineLimit(1)
                                    Text("\(clip.sourceName) · \(clip.createdAt.tfRelative())")
                                        .font(.caption2).foregroundColor(.secondary)
                                }
                                Spacer()
                            }
                            .padding(6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 360, height: 460)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(TF.popover)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(TF.border10, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.5), radius: 12, x: 0, y: 8)
    }
}

// MARK: - 剪贴板选择器

struct ClipPickerSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    let onPick: (ClipItem) -> Void

    var body: some View {
        VStack(spacing: 10) {
            Text("插入剪贴板内容（自动建立血缘绑定）").font(.headline)
            TextField("搜索…", text: $query).textFieldStyle(.roundedBorder)
            List {
                ForEach(store.clips.filter { query.isEmpty || $0.searchable.contains(query.lowercased()) }.prefix(100)) { clip in
                    HStack {
                        ClipThumbnail(item: clip, offline: store.offlineIDs.contains(clip.id), size: 30)
                        VStack(alignment: .leading) {
                            Text(clip.displayTitle.tfTruncate(60)).font(.caption)
                            Text(clip.sourceName).font(.caption2).foregroundColor(.secondary)
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { onPick(clip) }
                }
            }
            Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .padding(16)
        .frame(width: 560, height: 460)
    }
}


// MARK: - 搜索栏控件（预期 UI：.tog / 输入框）

private struct SearchField: View {
    let placeholder: String
    @Binding var text: String
    var mono: Bool
    var emphasized: Bool
    var focusToken: Int? = nil
    var onSubmit: (() -> Void)?
    @FocusState private var focused: Bool

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(mono ? .system(size: 12, design: .monospaced) : .system(size: 12))
            .foregroundColor(TF.inkStrong)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 6).fill(TF.controlBG))
            .overlay(RoundedRectangle(cornerRadius: 6)
                .stroke((emphasized || focused) ? TF.blue500 : TF.surfaceHover, lineWidth: 1))
            .focused($focused)
            .onAppear {
                if focusToken != nil {
                    DispatchQueue.main.async { focused = true }
                }
            }
            .onChange(of: focusToken) { _ in
                if focusToken != nil {
                    DispatchQueue.main.async { focused = true }
                }
            }
            .onSubmit { onSubmit?() }
    }
}

private struct SearchToggle: View {
    let title: String
    var help: String = ""
    @Binding var isOn: Bool
    var strongText: Bool = false
    var action: (() -> Void)? = nil

    var body: some View {
        Button {
            if let action = action { action() } else { isOn.toggle() }
        } label: {
            Text(title)
                .font(.system(size: 12))
                .foregroundColor(isOn || strongText ? TF.inkStrong : TF.inkMuted)
                .padding(.horizontal, 8)
                .frame(minWidth: 28, minHeight: 28)
                .background(RoundedRectangle(cornerRadius: 6)
                    .fill(isOn ? TF.blue500.opacity(0.22) : TF.controlBG))
                .overlay(RoundedRectangle(cornerRadius: 6)
                    .stroke(isOn ? TF.blue500 : TF.surfaceHover, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help.isEmpty ? title : help)
    }
}

private struct SearchSegButton: View {
    let title: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12))
                .foregroundColor(isOn ? TF.inkStrong : TF.inkMuted)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(isOn ? TF.blue500.opacity(0.22) : TF.controlBG)
        }
        .buttonStyle(.plain)
    }
}


// MARK: - 状态栏芯片与弹出菜单组件（预期 UI：StatusBar）

enum StatusPopup: Hashable { case goto, stats, indent, encoding, eol, language }

private struct StatusChipAnchorKey: PreferenceKey {
    static var defaultValue: [StatusPopup: Anchor<CGRect>] = [:]
    static func reduce(value: inout [StatusPopup: Anchor<CGRect>], nextValue: () -> [StatusPopup: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

private enum StatusLanguage {
    static func title(_ spec: LanguageSpec) -> String {
        spec.isPlainText ? "纯文本" : spec.displayName
    }
}

/// 22px 高、圆角 4 的可点击芯片；打开状态为蓝色底
private struct StatusChip: View {
    let title: String
    let kind: StatusPopup
    let active: Bool
    var tint: Color? = nil
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5))
                .foregroundColor(tint ?? (active ? TF.inkStrong : TF.inkMuted))
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(RoundedRectangle(cornerRadius: 4)
                    .fill(active ? Color(hex: 0x3B82F6).opacity(0.28)
                                 : hover ? TF.surfaceHover : TF.surfaceSubtle))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .anchorPreference(key: StatusChipAnchorKey.self, value: .bounds) { [kind: $0] }
    }
}

private struct PopHeader: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundColor(TF.inkSubtle)
            .padding(.horizontal, 10)
            .padding(.top, 6)
            .padding(.bottom, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PopSeparator: View {
    var body: some View {
        Rectangle().fill(TF.surfaceHover).frame(height: 1).padding(.horizontal, 6).padding(.vertical, 5)
    }
}

/// 28px 行：左侧 12px 勾选位，右侧快捷说明（kb）或「当前」胶囊
private struct PopItem: View {
    let title: String
    var checked: Bool = false
    var hint: String? = nil
    var tag: String? = nil
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(checked ? "✓" : "")
                    .font(.system(size: 12))
                    .foregroundColor(TF.blue400)
                    .frame(width: 12)
                Text(title).lineLimit(1)
                if let tag = tag {
                    Text(tag)
                        .font(.system(size: 10))
                        .foregroundColor(TF.inkMuted)
                        .padding(.horizontal, 6)
                        .frame(height: 16)
                        .background(Capsule().fill(TF.border10))
                }
                Spacer(minLength: 8)
                if let hint = hint {
                    Text(hint).font(.system(size: 11)).foregroundColor(TF.inkSubtle)
                }
            }
            .font(.system(size: 12.5))
            .foregroundColor(hover ? TF.inkStrong : TF.ink)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6)
                .fill(hover ? Color(hex: 0x3B82F6).opacity(0.3) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

/// 分段按钮：26px 高、圆角 6、1px 边框；选中为蓝色底
private struct PopSegments: View {
    let options: [(String, Bool)]
    let onPick: (Int) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(0..<options.count, id: \.self) { index in
                Button { onPick(index) } label: {
                    Text(options[index].0)
                        .font(.system(size: 12))
                        .foregroundColor(options[index].1 ? TF.inkStrong : TF.inkMuted)
                        .frame(maxWidth: .infinity)
                        .frame(height: 26)
                        .background(options[index].1 ? Color(hex: 0x3B82F6).opacity(0.28) : Color.clear)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(TF.border10, lineWidth: 1))
    }
}

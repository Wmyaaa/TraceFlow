import SwiftUI
import AppKit

// MARK: - 文件夹搜索模型（方案 6.x：⌘⇧F，后台扫描、可取消、可跨文件替换）

final class FolderSearchModel: ObservableObject {
    @Published var root: URL?
    @Published var includeText = ""
    /// 排除的目录（逗号 / 空格分隔），默认与预期 UI 一致
    @Published var excludeText = ".git, node_modules"
    @Published var results: [FileMatches] = []
    @Published var totalMatches = 0
    @Published var scannedFiles = 0
    @Published var isRunning = false
    @Published var message: String? = nil
    @Published var replacePreview: [(path: String, count: Int)] = []

    private let stateLock = NSLock()
    private var generation = 0

    private func bump() -> Int {
        stateLock.lock(); defer { stateLock.unlock() }
        generation += 1
        return generation
    }

    private func current() -> Int {
        stateLock.lock(); defer { stateLock.unlock() }
        return generation
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选择文件夹"
        if panel.runModal() == .OK { root = panel.url }
    }

    func cancel() {
        _ = bump()
        isRunning = false
        message = "已取消"
    }

    func clear() {
        _ = bump()
        results = []
        totalMatches = 0
        scannedFiles = 0
        isRunning = false
        message = nil
        replacePreview = []
    }

    func search(query: String, options: SearchOptions) {
        guard let root = root else { message = "请先选择要搜索的文件夹"; return }
        guard !query.isEmpty else { clear(); return }
        let matcher: SearchMatcher
        do {
            matcher = try SearchEngine.makeMatcher(query: query, replacement: "", options: options)
        } catch {
            message = "正则错误：\(error.localizedDescription)"
            return
        }
        var folder = FolderSearchOptions()
        folder.includeGlobs = FolderSearchOptions.parseGlobs(includeText)
        let excluded = FolderSearchOptions.parseGlobs(excludeText)
        if !excluded.isEmpty { folder.excludeDirectories = excluded }
        let gen = bump()
        results = []
        totalMatches = 0
        scannedFiles = 0
        replacePreview = []
        message = nil
        isRunning = true

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let scanner = FileScanner(root: root, matcher: matcher, folder: folder)
            var pending: [FileMatches] = []
            var lastFlush = Date()
            let flush: () -> Void = { [weak self] in
                guard !pending.isEmpty else { return }
                let batch = pending
                pending = []
                DispatchQueue.main.async {
                    guard let self = self, gen == self.current() else { return }
                    self.results.append(contentsOf: batch)
                    self.totalMatches += batch.reduce(0) { $0 + $1.total }
                }
            }
            let scanned = scanner.run(
                shouldCancel: { [weak self] in self?.current() != gen },
                onProgress: { count in
                    DispatchQueue.main.async { [weak self] in
                        guard let self = self, gen == self.current() else { return }
                        self.scannedFiles = count
                    }
                },
                onFile: { fm in
                    pending.append(fm)
                    // 批量刷新，避免大量小文件时主线程被淹没
                    if pending.count >= 20 || Date().timeIntervalSince(lastFlush) > 0.2 {
                        lastFlush = Date()
                        flush()
                    }
                })
            flush()
            DispatchQueue.main.async { [weak self] in
                guard let self = self, gen == self.current() else { return }
                self.isRunning = false
                self.scannedFiles = scanned
                self.message = self.totalMatches == 0 ? "未找到匹配（已扫描 \(scanned) 个文件）"
                    : "共 \(self.totalMatches) 处，\(self.results.count) 个文件（已扫描 \(scanned) 个）"
            }
        }
    }

    /// 跨文件替换：逐个文件写回；已在标签页中打开且有未保存修改的文件一律跳过。
    func replaceAll(query: String, replacement: String, options: SearchOptions,
                    isOpenAndDirty: (URL) -> Bool) {
        guard !results.isEmpty else { return }
        let matcher: SearchMatcher
        do {
            matcher = try SearchEngine.makeMatcher(query: query, replacement: replacement, options: options)
        } catch {
            message = "正则错误：\(error.localizedDescription)"
            return
        }
        var replaced = 0
        var files = 0
        var skipped: [String] = []
        var failed: [String] = []
        for fm in results {
            if isOpenAndDirty(fm.url) { skipped.append(fm.relativePath); continue }
            do {
                let n = try FileScanner.replaceAll(in: fm.url, matcher: matcher)
                if n > 0 { replaced += n; files += 1 }
            } catch {
                failed.append(fm.relativePath)
            }
        }
        var text = "已在 \(files) 个文件中替换 \(replaced) 处"
        if !skipped.isEmpty { text += "；跳过 \(skipped.count) 个有未保存修改的已打开文件" }
        if !failed.isEmpty { text += "；\(failed.count) 个文件无法写入" }
        message = text
    }
}

// MARK: - 底部结果面板（设计稿「结果面板」：292 高，双标签 + 可折叠文件分组，虚拟化列表）

struct SearchResultsPanel: View {
    @ObservedObject var session: EditorSession
    @ObservedObject var folder: FolderSearchModel
    let folderMode: Bool
    let onSelectMode: (Bool) -> Void
    let onOpen: (URL, SearchMatch) -> Void
    let onClose: () -> Void

    @State private var collapsed: Set<String> = []
    @State private var selectedKey: String? = nil

    private static let currentKey = "__current__"

    init(session: EditorSession,
         folder: FolderSearchModel,
         folderMode: Bool,
         onSelectMode: @escaping (Bool) -> Void = { _ in },
         onOpen: @escaping (URL, SearchMatch) -> Void,
         onClose: @escaping () -> Void) {
        self.session = session
        self.folder = folder
        self.folderMode = folderMode
        self.onSelectMode = onSelectMode
        self.onOpen = onOpen
        self.onClose = onClose
    }

    /// 状态文案（供外部或空状态使用）
    var statusText: String {
        if folderMode {
            return folder.message ?? (folder.isRunning ? "正在搜索… 已扫描 \(folder.scannedFiles) 个文件" : "文件夹搜索")
        }
        if session.isSearching { return "正在搜索…" }
        return session.matchTotal == 0 ? "无结果" : "当前文件：\(session.matchTotal) 处"
    }

    private var groupKeys: [String] {
        if folderMode { return folder.results.map { $0.id } }
        return session.matches.isEmpty ? [] : [SearchResultsPanel.currentKey]
    }

    private var allCollapsed: Bool {
        let keys = groupKeys
        return !keys.isEmpty && keys.allSatisfy { collapsed.contains($0) }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(TF.hairline).frame(height: 1)
            content
        }
        .frame(height: 292)
        .background(TF.chromeBG)
        .overlay(alignment: .top) { Rectangle().fill(TF.surfaceHover).frame(height: 1) }
    }

    // MARK: 头部（34px）

    private var header: some View {
        HStack(spacing: 4) {
            tabButton(title: "当前文件", badge: session.matchTotal, active: !folderMode) { onSelectMode(false) }
            tabButton(title: "工作区", badge: folder.totalMatches, active: folderMode) { onSelectMode(true) }
            if folderMode && folder.isRunning {
                ProgressView().controlSize(.small).scaleEffect(0.7).padding(.leading, 4)
            }
            Spacer(minLength: 0)
            Button {
                if allCollapsed { collapsed = [] } else { collapsed = Set(groupKeys) }
            } label: {
                Text(allCollapsed ? "全部展开" : "全部折叠")
                    .font(.system(size: 12))
                    .foregroundColor(TF.inkMuted)
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button { onClose() } label: {
                Text("×")
                    .font(.system(size: 14))
                    .foregroundColor(TF.inkSubtle)
                    .frame(width: 24, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
    }

    private func tabButton(title: String, badge: Int, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 12))
                countBadge(badge)
            }
            .foregroundColor(active ? TF.inkStrong : TF.inkMuted)
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 6).fill(active ? TF.surfaceHover : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func countBadge(_ n: Int) -> some View {
        Text("\(n)")
            .font(.system(size: 11))
            .foregroundColor(TF.ink)
            .padding(.horizontal, 7)
            .frame(minWidth: 22, minHeight: 18)
            .background(RoundedRectangle(cornerRadius: 9).fill(TF.surfaceActive))
    }

    // MARK: 列表

    private var content: some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 0) {
                if folderMode {
                    ForEach(Array(folder.results.enumerated()), id: \.element.id) { index, fm in
                        fileHeader(key: fm.id, name: fileName(fm.relativePath), path: dirName(fm.relativePath),
                                   count: fm.total, topGap: index > 0)
                        if !collapsed.contains(fm.id) {
                            ForEach(fm.matches) { match in
                                matchRow(match, key: fm.id + "|" + match.id,
                                         isCurrent: false,
                                         onDouble: { onOpen(fm.url, match) })
                            }
                        }
                    }
                } else if !session.matches.isEmpty {
                    fileHeader(key: SearchResultsPanel.currentKey, name: session.title, path: "",
                               count: session.matchTotal, topGap: false)
                    if !collapsed.contains(SearchResultsPanel.currentKey) {
                        ForEach(session.matches) { match in
                            matchRow(match, key: SearchResultsPanel.currentKey + "|" + match.id,
                                     isCurrent: isCurrentMatch(match),
                                     onDouble: { session.select(match: match) })
                        }
                    }
                }
                if groupKeys.isEmpty {
                    Text(statusText)
                        .font(.system(size: 12))
                        .foregroundColor(TF.inkFaint)
                        .padding(.horizontal, 12)
                        .padding(.top, 12)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func isCurrentMatch(_ match: SearchMatch) -> Bool {
        guard let i = session.currentMatchIndex, i >= 0, i < session.matches.count else { return false }
        return session.matches[i].id == match.id
    }

    private func fileName(_ rel: String) -> String {
        let n = (rel as NSString).lastPathComponent
        return n.isEmpty ? rel : n
    }

    private func dirName(_ rel: String) -> String {
        let d = (rel as NSString).deletingLastPathComponent
        return d.isEmpty || d == "." || d == "/" ? "根目录" : d
    }

    private func fileHeader(key: String, name: String, path: String, count: Int, topGap: Bool) -> some View {
        let isCollapsed = collapsed.contains(key)
        return HStack(spacing: 8) {
            Text(isCollapsed ? "▸" : "▾")
                .font(.system(size: 12.5))
                .foregroundColor(TF.inkSubtle)
                .frame(width: 10)
            Text(name)
                .font(.system(size: 12.5))
                .foregroundColor(TF.inkStrong)
                .lineLimit(1)
            if !path.isEmpty {
                Text(path)
                    .font(.system(size: 11.5))
                    .foregroundColor(TF.inkSubtle)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            countBadge(count)
        }
        .padding(.horizontal, 12)
        .frame(height: 28)
        .frame(maxWidth: .infinity)
        .background(TF.surfaceSubtle)
        .contentShape(Rectangle())
        .onTapGesture {
            if collapsed.contains(key) { collapsed.remove(key) } else { collapsed.insert(key) }
        }
        .padding(.top, topGap ? 2 : 0)
    }

    private func matchRow(_ match: SearchMatch, key: String, isCurrent: Bool,
                          onDouble: @escaping () -> Void) -> some View {
        let selected = isCurrent || selectedKey == key
        return HStack(spacing: 12) {
            Text("\(match.start.line + 1)")
                .font(.system(size: 12, design: .monospaced))
                .foregroundColor(TF.gutterText)
                .lineLimit(1)
                .frame(width: 34, alignment: .trailing)
            previewText(match)
            Spacer(minLength: 0)
        }
        .padding(.leading, 34)
        .padding(.trailing, 12)
        .frame(height: 24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? Color(.sRGB, red: 97.0 / 255, green: 175.0 / 255, blue: 239.0 / 255, opacity: 0.16)
                             : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { selectedKey = key; onDouble() }
        .onTapGesture { selectedKey = key }
    }

    // MARK: 预览与高亮

    /// 预览是「去掉前导空白后取前 120 字符」，列号是原行的字符列，前导空白数未知；
    /// 因此用当前查找词在预览里定位（长度必须等于匹配长度，且偏移不超过原列号），找不到则不高亮。
    private func highlightRange(_ match: SearchMatch) -> (Int, Int)? {
        guard match.start.line == match.end.line else { return nil }
        let len = match.end.column - match.start.column
        let q = Array(session.query.lowercased())
        guard len > 0, q.count == len else { return nil }
        let chars = Array(match.preview.lowercased())
        guard chars.count >= len else { return nil }
        var found: Int? = nil
        var i = 0
        while i + len <= chars.count {
            if i <= match.start.column && Array(chars[i..<(i + len)]) == q { found = i }
            i += 1
        }
        guard let at = found else { return nil }
        return (at, len)
    }

    @ViewBuilder
    private func previewText(_ match: SearchMatch) -> some View {
        let chars = Array(match.preview)
        if let r = highlightRange(match), r.0 + r.1 <= chars.count {
            HStack(spacing: 0) {
                Text(String(chars[0..<r.0])).foregroundColor(TF.ink)
                Text(String(chars[r.0..<(r.0 + r.1)]))
                    .foregroundColor(TF.inkStrong)
                    .background(RoundedRectangle(cornerRadius: 2)
                        .fill(Color(.sRGB, red: 234.0 / 255, green: 179.0 / 255, blue: 8.0 / 255, opacity: 0.35)))
                    .overlay(RoundedRectangle(cornerRadius: 2)
                        .stroke(Color(.sRGB, red: 234.0 / 255, green: 179.0 / 255, blue: 8.0 / 255, opacity: 0.5),
                                lineWidth: 1))
                Text(String(chars[(r.0 + r.1)...])).foregroundColor(TF.ink)
            }
            .font(.system(size: 12, design: .monospaced))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
        } else {
            Text(match.preview)
                .font(.system(size: 12, design: .monospaced))
                .foregroundColor(TF.ink)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
    }
}

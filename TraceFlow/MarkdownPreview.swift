import Foundation
import SwiftUI
import AppKit
import WebKit

// MARK: - Markdown 预览（方案 A：WKWebView + 内置零依赖 GFM 解析器 + 操作行平行同步滚动）

struct MarkdownPreview: View {
    @ObservedObject var session: EditorSession
    var syncEnabled: Bool = true
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        MarkdownWebView(
            session: session,
            isDark: colorScheme == .dark,
            fontSize: session.store?.fontSize ?? 13.5,
            syncEnabled: syncEnabled
        )
        .background(TF.editorBG)
    }
}

// MARK: - 弱引用消息代理（避免 WKUserContentController 强引用导致内存泄漏）

private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?
    init(delegate: WKScriptMessageHandler) {
        self.delegate = delegate
    }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

// MARK: - WKWebView 桥接视图

private struct MarkdownWebView: NSViewRepresentable {
    @ObservedObject var session: EditorSession
    let isDark: Bool
    let fontSize: CGFloat
    let syncEnabled: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let ucc = WKUserContentController()
        ucc.add(WeakScriptMessageHandler(delegate: context.coordinator), name: "copyCode")
        config.userContentController = ucc

        let allowFileSel = Selector(("setAllowFileAccessFromFileURLs:"))
        if config.preferences.responds(to: allowFileSel) {
            config.preferences.setValue(true, forKey: "allowFileAccessFromFileURLs")
        }

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        // 透明底避免暗色主题首次加载时闪白
        webView.setValue(false, forKey: "drawsBackground")

        context.coordinator.webView = webView
        context.coordinator.bindSyncChannel(for: session, syncEnabled: syncEnabled)
        context.coordinator.loadShell(in: webView, session: session, isDark: isDark, fontSize: fontSize, syncEnabled: syncEnabled)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.sync(webView: webView, session: session, isDark: isDark, fontSize: fontSize, syncEnabled: syncEnabled)
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.unbindSyncChannel()
        coordinator.cancelPending()
        webView.navigationDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "copyCode")
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        weak var webView: WKWebView?
        private weak var boundSession: EditorSession?

        private var lastSessionID: String = ""
        private var lastContentRevision: Int = -1
        private var lastBaseDirPath: String = ""
        private var lastIsDark: Bool = false
        private var lastFontSize: CGFloat = -1
        private var isSyncEnabled: Bool = true

        private var isShellLoaded = false
        private var pendingBase64HTML: String?
        private var pendingResetScroll = false
        private var pendingSyncAnchor: PreviewSyncAnchor?
        private var pendingAppearance: (isDark: Bool, fontSize: CGFloat)?
        private var renderWorkItem: DispatchWorkItem?
        private var renderGeneration: Int = 0
        private var lastAppliedSyncAnchor: PreviewSyncAnchor?

        func cancelPending() {
            renderWorkItem?.cancel()
            renderWorkItem = nil
            renderGeneration &+= 1
        }

        func bindSyncChannel(for session: EditorSession, syncEnabled: Bool) {
            if let prev = boundSession, prev.id != session.id {
                prev.onPreviewSync = nil
            }
            boundSession = session
            isSyncEnabled = syncEnabled
            session.onPreviewSync = { [weak self] anchor in
                guard let self, self.isSyncEnabled else { return }
                self.syncPreviewScroll(to: anchor)
            }
        }

        func unbindSyncChannel() {
            boundSession?.onPreviewSync = nil
            boundSession = nil
        }

        func loadShell(in webView: WKWebView, session: EditorSession, isDark: Bool, fontSize: CGFloat, syncEnabled: Bool) {
            let baseDir = session.file.url.deletingLastPathComponent()
            lastSessionID = session.id
            lastContentRevision = session.contentRevision
            lastBaseDirPath = baseDir.path
            lastIsDark = isDark
            lastFontSize = fontSize
            isSyncEnabled = syncEnabled
            isShellLoaded = false
            pendingBase64HTML = nil
            pendingResetScroll = false
            pendingAppearance = nil
            lastAppliedSyncAnchor = nil

            if syncEnabled {
                pendingSyncAnchor = session.lastPreviewSyncAnchor
                    ?? PreviewSyncAnchor(docLine: session.cursors.first?.line ?? session.scrollLine, viewportY: 120)
            } else {
                pendingSyncAnchor = nil
            }

            let bodyHTML = Self.renderSessionHTML(session)
            let fullHTML = MarkdownPreviewTemplate.shellHTML(
                initialBodyHTML: bodyHTML,
                isDark: isDark,
                fontSize: fontSize
            )
            webView.loadHTMLString(fullHTML, baseURL: baseDir)
        }

        func sync(webView: WKWebView, session: EditorSession, isDark: Bool, fontSize: CGFloat, syncEnabled: Bool) {
            let baseDir = session.file.url.deletingLastPathComponent()
            let sessionChanged = (lastSessionID != session.id)
            let baseDirChanged = (lastBaseDirPath != baseDir.path)
            let contentChanged = (lastContentRevision != session.contentRevision)
            let themeChanged = (lastIsDark != isDark)
            let fontChanged = abs(lastFontSize - fontSize) >= 0.1
            let syncToggledOn = (!isSyncEnabled && syncEnabled)

            bindSyncChannel(for: session, syncEnabled: syncEnabled)

            // 文档所在目录切换时（如另存为到新目录），重载页面壳以确保相对路径图片基准正确
            if baseDirChanged && !lastBaseDirPath.isEmpty {
                cancelPending()
                loadShell(in: webView, session: session, isDark: isDark, fontSize: fontSize, syncEnabled: syncEnabled)
                return
            }

            if themeChanged || fontChanged {
                lastIsDark = isDark
                lastFontSize = fontSize
                applyAppearance(isDark: isDark, fontSize: fontSize, in: webView)
            }

            if sessionChanged {
                lastSessionID = session.id
                lastContentRevision = session.contentRevision
                lastBaseDirPath = baseDir.path
                lastAppliedSyncAnchor = nil
                scheduleRender(for: session, immediate: true, resetScroll: !syncEnabled)
            } else if contentChanged {
                lastContentRevision = session.contentRevision
                scheduleRender(for: session, immediate: false, resetScroll: false)
            } else if syncToggledOn {
                // 在设置中重新开启同步时，立刻对齐当前操作行
                let anchor = session.lastPreviewSyncAnchor
                    ?? PreviewSyncAnchor(docLine: session.cursors.first?.line ?? session.scrollLine, viewportY: 120)
                syncPreviewScroll(to: anchor, force: true)
            }
        }

        private func syncPreviewScroll(to anchor: PreviewSyncAnchor, force: Bool = false) {
            guard isSyncEnabled else { return }
            if !force, let last = lastAppliedSyncAnchor,
               last.docLine == anchor.docLine,
               abs(last.viewportY - anchor.viewportY) < 2.0 {
                return
            }
            guard let webView, isShellLoaded else {
                pendingSyncAnchor = anchor
                return
            }
            lastAppliedSyncAnchor = anchor
            let yStr = String(format: "%.1f", max(0, anchor.viewportY))
            webView.evaluateJavaScript("window.__syncToLine(\(anchor.docLine), \(yStr));", completionHandler: nil)
        }

        private func applyAppearance(isDark: Bool, fontSize: CGFloat, in webView: WKWebView) {
            guard isShellLoaded else {
                pendingAppearance = (isDark, fontSize)
                return
            }
            let themeStr = isDark ? "dark" : "light"
            let px = String(format: "%.1f", max(11, min(28, fontSize + 0.5)))
            webView.evaluateJavaScript("window.__setAppearance('\(themeStr)', \(px));", completionHandler: nil)
        }

        private func scheduleRender(for session: EditorSession, immediate: Bool, resetScroll: Bool) {
            renderWorkItem?.cancel()
            renderGeneration &+= 1
            let gen = renderGeneration
            let file = session.file

            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                let snapshot = Self.extractLines(from: file)
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    let html = GFMParser.renderHTML(
                        lines: snapshot.lines,
                        truncatedFromTotal: snapshot.truncatedFromTotal
                    )
                    let b64 = Data(html.utf8).base64EncodedString()
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.renderGeneration == gen else { return }
                        let anchor: PreviewSyncAnchor?
                        if self.isSyncEnabled, let s = self.boundSession {
                            anchor = s.lastPreviewSyncAnchor
                                ?? PreviewSyncAnchor(docLine: s.cursors.first?.line ?? s.scrollLine, viewportY: 120)
                        } else {
                            anchor = nil
                        }
                        self.pushHTML(base64: b64, resetScroll: resetScroll, syncAnchor: anchor)
                    }
                }
            }
            renderWorkItem = work
            if immediate {
                work.perform()
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
            }
        }

        private func pushHTML(base64: String, resetScroll: Bool, syncAnchor: PreviewSyncAnchor?) {
            guard let webView else { return }
            guard isShellLoaded else {
                pendingBase64HTML = base64
                pendingResetScroll = resetScroll
                if let syncAnchor { pendingSyncAnchor = syncAnchor }
                return
            }
            let resetFlag = resetScroll ? "true" : "false"
            if let anchor = syncAnchor, isSyncEnabled {
                lastAppliedSyncAnchor = anchor
                let yStr = String(format: "%.1f", max(0, anchor.viewportY))
                webView.evaluateJavaScript("window.__setMarkdown('\(base64)', \(resetFlag), \(anchor.docLine), \(yStr));", completionHandler: nil)
            } else {
                webView.evaluateJavaScript("window.__setMarkdown('\(base64)', \(resetFlag), -1, 0);", completionHandler: nil)
            }
        }

        private static func extractLines(from file: LargeFile) -> (lines: [String], truncatedFromTotal: Int?) {
            let maxLines = 15_000
            let maxChars = 1_500_000
            let total = file.lineCount
            let limit = min(total, maxLines)
            var out: [String] = []
            out.reserveCapacity(min(limit, 1024))
            var chars = 0
            for idx in 0..<limit {
                let line = file.lineText(at: idx)
                chars += line.count + 1
                if chars > maxChars && !out.isEmpty {
                    return (out, total)
                }
                out.append(line)
            }
            return (out, total > limit ? total : nil)
        }

        private static func renderSessionHTML(_ session: EditorSession) -> String {
            let snapshot = extractLines(from: session.file)
            return GFMParser.renderHTML(lines: snapshot.lines, truncatedFromTotal: snapshot.truncatedFromTotal)
        }

        // MARK: WKNavigationDelegate

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isShellLoaded = true
            if let app = pendingAppearance {
                pendingAppearance = nil
                applyAppearance(isDark: app.isDark, fontSize: app.fontSize, in: webView)
            }
            if let b64 = pendingBase64HTML {
                let reset = pendingResetScroll
                let anchor = pendingSyncAnchor
                pendingBase64HTML = nil
                pendingResetScroll = false
                pendingSyncAnchor = nil
                pushHTML(base64: b64, resetScroll: reset, syncAnchor: anchor)
            } else if let anchor = pendingSyncAnchor {
                pendingSyncAnchor = nil
                syncPreviewScroll(to: anchor, force: true)
            }
        }

        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if navigationAction.navigationType == .linkActivated,
               let url = navigationAction.request.url {
                let scheme = url.scheme?.lowercased() ?? ""
                if scheme == "http" || scheme == "https" || scheme == "mailto" {
                    NSWorkspace.shared.open(url)
                    decisionHandler(.cancel)
                    return
                }
                if scheme == "traceflow" {
                    decisionHandler(.cancel)
                    return
                }
                if let fragment = url.fragment, !fragment.isEmpty {
                    let escaped = fragment
                        .replacingOccurrences(of: "\\", with: "\\\\")
                        .replacingOccurrences(of: "'", with: "\\'")
                    webView.evaluateJavaScript("window.__scrollToAnchor('\(escaped)');", completionHandler: nil)
                    decisionHandler(.cancel)
                    return
                }
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        // MARK: WKScriptMessageHandler（代码块一键复制到系统剪贴板）

        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            if message.name == "copyCode", let text = message.body as? String {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(text, forType: .string)
                NotificationCenter.default.post(name: ClipboardMonitor.didWriteSelfPasteboardNotification, object: nil)
            }
        }
    }
}

// MARK: - 内置零依赖 GFM（GitHub Flavored Markdown）解析器（携带精确源码行号映射）

enum GFMParser {

    private struct SourceLine {
        let index: Int
        let text: String
    }

    static func renderHTML(lines: [String], truncatedFromTotal: Int? = nil) -> String {
        var usedSlugs: [String: Int] = [:]
        let indexed = lines.enumerated().map { SourceLine(index: $0.offset, text: $0.element) }
        var html = parseBlocks(indexed, usedSlugs: &usedSlugs)
        if let total = truncatedFromTotal {
            html += """
            <div class="truncation-banner">文档较大（共 \(total) 行），预览已展示前 \(lines.count) 行以保持流畅。</div>
            """
        }
        return html
    }

    // MARK: 块级解析

    private static func parseBlocks(_ lines: [SourceLine], usedSlugs: inout [String: Int]) -> String {
        var out = ""
        let count = lines.count
        var i = 0

        while i < count {
            let cur = lines[i]
            let line = cur.text
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // 1. 空行
            if trimmed.isEmpty {
                i += 1
                continue
            }

            // 2. 围栏代码块（``` 或 ~~~）
            if let fence = parseFenceOpen(line) {
                let startLine = cur.index
                var endLine = cur.index
                i += 1
                var codeLines: [SourceLine] = []
                while i < count {
                    endLine = lines[i].index
                    if isFenceClose(lines[i].text, char: fence.char, minLength: fence.length) {
                        i += 1
                        break
                    }
                    codeLines.append(lines[i])
                    i += 1
                }
                out += renderCodeBlock(codeLines: codeLines, language: fence.language, startLine: startLine, endLine: endLine)
                continue
            }

            // 3. ATX 标题（# ~ ######）
            if let heading = parseATXHeading(line) {
                let slug = uniqueSlug(for: heading.text, used: &usedSlugs)
                out += "<h\(heading.level) id=\"\(escapeAttr(slug))\" data-line=\"\(cur.index)\" data-line-end=\"\(cur.index)\">\(parseInline(heading.text))</h\(heading.level)>\n"
                i += 1
                continue
            }

            // 4. 分割线（--- / *** / ___）
            if isHorizontalRule(line) {
                out += "<hr data-line=\"\(cur.index)\" data-line-end=\"\(cur.index)\">\n"
                i += 1
                continue
            }

            // 5. GFM 表格（表头含 | 且下一行为对齐分隔行）
            if i + 1 < count,
               line.contains("|"),
               let alignments = parseTableSeparator(lines[i + 1].text) {
                let headerCells = splitTableRow(line)
                if headerCells.count == alignments.count && !headerCells.isEmpty {
                    let headerLineIdx = cur.index
                    var tableEndLine = lines[i + 1].index
                    i += 2
                    var bodyRows: [(lineIndex: Int, cells: [String])] = []
                    while i < count {
                        let rowLine = lines[i].text
                        let rowTrim = rowLine.trimmingCharacters(in: .whitespaces)
                        if rowTrim.isEmpty || !rowLine.contains("|")
                            || parseFenceOpen(rowLine) != nil
                            || parseATXHeading(rowLine) != nil
                            || isBlockquoteLine(rowLine) {
                            break
                        }
                        tableEndLine = lines[i].index
                        bodyRows.append((lines[i].index, splitTableRow(rowLine)))
                        i += 1
                    }
                    out += renderTable(
                        headerLine: headerLineIdx,
                        endLine: tableEndLine,
                        headers: headerCells,
                        alignments: alignments,
                        rows: bodyRows
                    )
                    continue
                }
            }

            // 6. 引用块（> ...，支持递归嵌套）
            if isBlockquoteLine(line) {
                let startLine = cur.index
                var endLine = cur.index
                var quoteLines: [SourceLine] = []
                while i < count && isBlockquoteLine(lines[i].text) {
                    endLine = lines[i].index
                    quoteLines.append(SourceLine(index: lines[i].index, text: stripBlockquotePrefix(lines[i].text)))
                    i += 1
                }
                out += "<blockquote data-line=\"\(startLine)\" data-line-end=\"\(endLine)\">\n\(parseBlocks(quoteLines, usedSlugs: &usedSlugs))</blockquote>\n"
                continue
            }

            // 7. 有序 / 无序列表（支持多级缩进嵌套与 GFM 任务清单）
            if let firstItem = parseListMarker(line) {
                let (listHTML, nextIndex) = parseList(
                    lines: lines,
                    start: i,
                    baseIndent: firstItem.indent,
                    ordered: firstItem.ordered,
                    startNumber: firstItem.orderStart,
                    usedSlugs: &usedSlugs
                )
                out += listHTML
                i = nextIndex
                continue
            }

            // 8. 段落（连续非空行，遇到其他块起始自动结束）
            let startLine = cur.index
            var endLine = cur.index
            var paraLines: [String] = [line]
            i += 1
            while i < count {
                let next = lines[i].text
                if next.trimmingCharacters(in: .whitespaces).isEmpty { break }
                if parseFenceOpen(next) != nil
                    || parseATXHeading(next) != nil
                    || isHorizontalRule(next)
                    || isBlockquoteLine(next)
                    || parseListMarker(next) != nil {
                    break
                }
                if i + 1 < count, next.contains("|"), parseTableSeparator(lines[i + 1].text) != nil {
                    break
                }
                endLine = lines[i].index
                paraLines.append(next)
                i += 1
            }
            out += renderParagraph(paraLines, startLine: startLine, endLine: endLine)
        }

        return out
    }

    private static func renderParagraph(_ lines: [String], startLine: Int, endLine: Int) -> String {
        var joined = ""
        for (idx, raw) in lines.enumerated() {
            let isLast = (idx == lines.count - 1)
            let hardBreak = !isLast && (raw.hasSuffix("  ") || raw.hasSuffix("\\"))
            var content = raw.trimmingCharacters(in: .whitespaces)
            if hardBreak && raw.hasSuffix("\\") && !content.isEmpty {
                content.removeLast()
            }
            joined += parseInline(content)
            if !isLast {
                joined += hardBreak ? "<br>\n" : "\n"
            }
        }
        return "<p data-line=\"\(startLine)\" data-line-end=\"\(endLine)\">\(joined)</p>\n"
    }

    // MARK: 围栏代码块 + 复用 TraceFlow LineTokenizer 语法高亮

    private static func parseFenceOpen(_ line: String) -> (char: Character, length: Int, language: String)? {
        let chars = Array(line)
        var i = 0
        var leadingSpaces = 0
        while i < chars.count && chars[i] == " " && leadingSpaces < 3 {
            leadingSpaces += 1
            i += 1
        }
        guard i < chars.count, chars[i] == "`" || chars[i] == "~" else { return nil }
        let fc = chars[i]
        var len = 0
        while i < chars.count && chars[i] == fc {
            len += 1
            i += 1
        }
        guard len >= 3 else { return nil }
        let rest = String(chars[i...]).trimmingCharacters(in: .whitespaces)
        if fc == "`" && rest.contains("`") { return nil }
        let lang = rest.split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init) ?? ""
        return (fc, len, lang)
    }

    private static func isFenceClose(_ line: String, char: Character, minLength: Int) -> Bool {
        let chars = Array(line)
        var i = 0
        var leadingSpaces = 0
        while i < chars.count && chars[i] == " " && leadingSpaces < 3 {
            leadingSpaces += 1
            i += 1
        }
        var len = 0
        while i < chars.count && chars[i] == char {
            len += 1
            i += 1
        }
        guard len >= minLength else { return false }
        while i < chars.count {
            if chars[i] != " " && chars[i] != "\t" { return false }
            i += 1
        }
        return true
    }

    private static func resolveCodeSpec(for language: String) -> LanguageSpec? {
        let lower = language.lowercased()
        guard !lower.isEmpty else { return nil }
        let aliasMap: [String: String] = [
            "sh": "shell", "bash": "shell", "zsh": "shell", "shell": "shell",
            "js": "javascript", "jsx": "javascript", "ts": "javascript", "tsx": "javascript",
            "javascript": "javascript", "typescript": "javascript",
            "py": "python", "python": "python",
            "swift": "swift",
            "java": "java", "kt": "java", "kotlin": "java",
            "c": "c", "h": "c", "cpp": "c", "c++": "c", "cc": "c", "objc": "c", "objective-c": "c",
            "go": "go", "golang": "go",
            "rs": "rust", "rust": "rust",
            "sql": "sql",
            "json": "json", "jsonc": "json",
            "html": "html", "htm": "html", "xml": "html", "svg": "html",
            "css": "css", "scss": "css", "less": "css",
            "yml": "yaml", "yaml": "yaml",
            "md": "markdown", "markdown": "markdown"
        ]
        if let mapped = aliasMap[lower], let spec = LanguageRegistry.spec(id: mapped) {
            return spec
        }
        return LanguageRegistry.spec(id: lower) ?? LanguageRegistry.spec(forExtension: lower)
    }

    private static func renderCodeBlock(codeLines: [SourceLine], language: String, startLine: Int, endLine: Int) -> String {
        let highlightedBody: String
        if let spec = resolveCodeSpec(for: language), !spec.isPlainText {
            let tokenizer = LineTokenizer(spec: spec)
            var state: LineState = .normal
            var renderedLines: [String] = []
            renderedLines.reserveCapacity(codeLines.count)
            for item in codeLines {
                let res = tokenizer.tokenize(item.text, startState: state)
                state = res.endState
                let body = applyHighlightSpans(line: item.text, tokens: res.tokens)
                renderedLines.append("<span class=\"code-line\" data-line=\"\(item.index)\" data-line-end=\"\(item.index)\">\(body)</span>")
            }
            highlightedBody = renderedLines.joined(separator: "\n")
        } else {
            highlightedBody = codeLines.map { item in
                "<span class=\"code-line\" data-line=\"\(item.index)\" data-line-end=\"\(item.index)\">\(escapeHTML(item.text))</span>"
            }.joined(separator: "\n")
        }

        let langLabel = language.isEmpty ? "text" : language
        return """
        <div class="code-block" data-line="\(startLine)" data-line-end="\(endLine)">
          <div class="code-header" data-line="\(startLine)" data-line-end="\(startLine)">
            <span class="code-lang">\(escapeHTML(langLabel))</span>
            <button class="copy-btn" type="button" onclick="window.__copyCode(this)">复制</button>
          </div>
          <pre><code>\(highlightedBody)</code></pre>
        </div>\n
        """
    }

    private static func applyHighlightSpans(line: String, tokens: [HighlightToken]) -> String {
        guard !tokens.isEmpty else { return escapeHTML(line) }
        let ns = line as NSString
        let totalLen = ns.length
        let sorted = tokens.sorted { $0.range.location < $1.range.location }
        var out = ""
        var cursor = 0
        for tok in sorted {
            let loc = max(cursor, min(totalLen, tok.range.location))
            let end = max(loc, min(totalLen, tok.range.location + tok.range.length))
            guard end > loc else { continue }
            if loc > cursor {
                out += escapeHTML(ns.substring(with: NSRange(location: cursor, length: loc - cursor)))
            }
            let seg = escapeHTML(ns.substring(with: NSRange(location: loc, length: end - loc)))
            out += "<span class=\"tok-\(tokenCSSClass(tok.kind))\">\(seg)</span>"
            cursor = end
        }
        if cursor < totalLen {
            out += escapeHTML(ns.substring(with: NSRange(location: cursor, length: totalLen - cursor)))
        }
        return out
    }

    private static func tokenCSSClass(_ kind: TokenKind) -> String {
        switch kind {
        case .comment: return "comment"
        case .string: return "string"
        case .number: return "number"
        case .keyword: return "keyword"
        case .function: return "function"
        case .heading: return "heading"
        case .emphasis: return "emphasis"
        case .code: return "code"
        }
    }

    // MARK: 标题与分割线

    private static func parseATXHeading(_ line: String) -> (level: Int, text: String)? {
        let chars = Array(line)
        var i = 0
        var leadingSpaces = 0
        while i < chars.count && chars[i] == " " && leadingSpaces < 3 {
            leadingSpaces += 1
            i += 1
        }
        var level = 0
        while i < chars.count && chars[i] == "#" {
            level += 1
            i += 1
        }
        guard level >= 1 && level <= 6 else { return nil }
        if i < chars.count && chars[i] != " " && chars[i] != "\t" { return nil }
        var text = String(chars[i...]).trimmingCharacters(in: .whitespaces)
        if text.hasSuffix("#") {
            var endIdx = text.endIndex
            while endIdx > text.startIndex && text[text.index(before: endIdx)] == "#" {
                endIdx = text.index(before: endIdx)
            }
            if endIdx == text.startIndex {
                text = ""
            } else if text[text.index(before: endIdx)] == " " || text[text.index(before: endIdx)] == "\t" {
                text = String(text[..<endIdx]).trimmingCharacters(in: .whitespaces)
            }
        }
        return (level, text)
    }

    private static func isHorizontalRule(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 3 else { return false }
        var marker: Character? = nil
        var count = 0
        for ch in trimmed {
            if ch == " " || ch == "\t" { continue }
            if ch == "-" || ch == "*" || ch == "_" {
                if let m = marker, m != ch { return false }
                marker = ch
                count += 1
            } else {
                return false
            }
        }
        return count >= 3
    }

    private static func uniqueSlug(for title: String, used: inout [String: Int]) -> String {
        var base = ""
        for ch in title.lowercased() {
            if ch.isLetter || ch.isNumber || ch == "-" || ch == "_" {
                base.append(ch)
            } else if ch == " " || ch == "\t" {
                if !base.hasSuffix("-") { base.append("-") }
            }
        }
        base = base.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if base.isEmpty { base = "section" }
        let n = used[base, default: 0]
        used[base] = n + 1
        return n == 0 ? base : "\(base)-\(n)"
    }

    // MARK: GFM 表格

    private enum TableAlign: String {
        case left, center, right
    }

    private static func splitTableRow(_ line: String) -> [String] {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") { trimmed.removeFirst() }
        if trimmed.hasSuffix("|") && !trimmed.hasSuffix("\\|") { trimmed.removeLast() }

        let chars = Array(trimmed)
        var cells: [String] = []
        var current = ""
        var i = 0
        var inCodeTicks = 0

        while i < chars.count {
            let ch = chars[i]
            if ch == "\\" && inCodeTicks == 0 && i + 1 < chars.count && chars[i + 1] == "|" {
                current.append("|")
                i += 2
                continue
            }
            if ch == "`" {
                var run = 0
                while i + run < chars.count && chars[i + run] == "`" { run += 1 }
                if inCodeTicks == 0 {
                    inCodeTicks = run
                } else if inCodeTicks == run {
                    inCodeTicks = 0
                }
                for _ in 0..<run { current.append("`") }
                i += run
                continue
            }
            if ch == "|" && inCodeTicks == 0 {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
                i += 1
                continue
            }
            current.append(ch)
            i += 1
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }

    private static func parseTableSeparator(_ line: String) -> [TableAlign]? {
        guard line.contains("-") && line.contains("|") else { return nil }
        let cells = splitTableRow(line)
        guard !cells.isEmpty else { return nil }
        var aligns: [TableAlign] = []
        for cell in cells {
            let c = cell.trimmingCharacters(in: .whitespaces)
            guard !c.isEmpty else { return nil }
            let leftColon = c.hasPrefix(":")
            let rightColon = c.hasSuffix(":")
            var core = c
            if leftColon { core.removeFirst() }
            if rightColon && !core.isEmpty { core.removeLast() }
            guard core.count >= 1, core.allSatisfy({ $0 == "-" }) else { return nil }
            if leftColon && rightColon { aligns.append(.center) }
            else if rightColon { aligns.append(.right) }
            else { aligns.append(.left) }
        }
        return aligns
    }

    private static func renderTable(headerLine: Int,
                                    endLine: Int,
                                    headers: [String],
                                    alignments: [TableAlign],
                                    rows: [(lineIndex: Int, cells: [String])]) -> String {
        var html = "<div class=\"table-wrap\" data-line=\"\(headerLine)\" data-line-end=\"\(endLine)\"><table><thead><tr data-line=\"\(headerLine)\" data-line-end=\"\(headerLine + 1)\">"
        for (idx, h) in headers.enumerated() {
            let alignAttr = alignments[idx] == .left ? "" : " style=\"text-align:\(alignments[idx].rawValue)\""
            html += "<th\(alignAttr)>\(parseInline(h))</th>"
        }
        html += "</tr></thead><tbody>"
        for row in rows {
            html += "<tr data-line=\"\(row.lineIndex)\" data-line-end=\"\(row.lineIndex)\">"
            for idx in 0..<headers.count {
                let cell = idx < row.cells.count ? row.cells[idx] : ""
                let alignAttr = alignments[idx] == .left ? "" : " style=\"text-align:\(alignments[idx].rawValue)\""
                html += "<td\(alignAttr)>\(parseInline(cell))</td>"
            }
            html += "</tr>"
        }
        html += "</tbody></table></div>\n"
        return html
    }

    // MARK: 引用块

    private static func isBlockquoteLine(_ line: String) -> Bool {
        let chars = Array(line)
        var i = 0
        var spaces = 0
        while i < chars.count && chars[i] == " " && spaces < 3 { spaces += 1; i += 1 }
        return i < chars.count && chars[i] == ">"
    }

    private static func stripBlockquotePrefix(_ line: String) -> String {
        let chars = Array(line)
        var i = 0
        var spaces = 0
        while i < chars.count && chars[i] == " " && spaces < 3 { spaces += 1; i += 1 }
        if i < chars.count && chars[i] == ">" {
            i += 1
            if i < chars.count && chars[i] == " " { i += 1 }
        }
        return String(chars[i...])
    }

    // MARK: 列表与任务清单

    private struct ListMarker {
        let indent: Int
        let ordered: Bool
        let orderStart: Int
        let content: String
    }

    private static func leadingIndentWidth(_ line: String) -> Int {
        var w = 0
        for ch in line {
            if ch == " " { w += 1 }
            else if ch == "\t" { w += 4 }
            else { break }
        }
        return w
    }

    private static func parseListMarker(_ line: String) -> ListMarker? {
        let chars = Array(line)
        var i = 0
        var indent = 0
        while i < chars.count {
            if chars[i] == " " { indent += 1; i += 1 }
            else if chars[i] == "\t" { indent += 4; i += 1 }
            else { break }
        }
        guard i < chars.count else { return nil }

        if chars[i] == "-" || chars[i] == "*" || chars[i] == "+" {
            if i + 1 < chars.count && (chars[i + 1] == " " || chars[i + 1] == "\t") {
                if isHorizontalRule(line) { return nil }
                let content = String(chars[(i + 2)...])
                return ListMarker(indent: indent, ordered: false, orderStart: 1, content: content)
            }
            return nil
        }

        if chars[i].isASCII && chars[i].isNumber {
            var j = i
            while j < chars.count && chars[j].isASCII && chars[j].isNumber && (j - i) < 9 { j += 1 }
            if j < chars.count && (chars[j] == "." || chars[j] == ")"),
               j + 1 < chars.count && (chars[j + 1] == " " || chars[j + 1] == "\t") {
                let num = Int(String(chars[i..<j])) ?? 1
                let content = String(chars[(j + 2)...])
                return ListMarker(indent: indent, ordered: true, orderStart: num, content: content)
            }
        }
        return nil
    }

    private static func parseList(lines: [SourceLine],
                                  start: Int,
                                  baseIndent: Int,
                                  ordered: Bool,
                                  startNumber: Int,
                                  usedSlugs: inout [String: Int]) -> (String, Int) {
        let tag = ordered ? "ol" : "ul"
        let startAttr = (ordered && startNumber != 1) ? " start=\"\(startNumber)\"" : ""
        var html = "<\(tag)\(startAttr)>\n"
        let count = lines.count
        var i = start

        while i < count {
            let line = lines[i].text
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                var look = i + 1
                while look < count && lines[look].text.trimmingCharacters(in: .whitespaces).isEmpty { look += 1 }
                if look < count,
                   let nextMarker = parseListMarker(lines[look].text),
                   nextMarker.ordered == ordered,
                   abs(nextMarker.indent - baseIndent) <= 1 {
                    i = look
                    continue
                }
                break
            }

            guard let marker = parseListMarker(line),
                  marker.ordered == ordered,
                  abs(marker.indent - baseIndent) <= 1 else {
                break
            }

            let itemStartLine = lines[i].index
            var itemHeadEndLine = itemStartLine
            i += 1
            var firstText = marker.content
            var taskState: Bool? = nil
            if !ordered {
                if firstText.hasPrefix("[ ] ") || firstText == "[ ]" {
                    taskState = false
                    firstText = String(firstText.dropFirst(min(4, firstText.count)))
                } else if firstText.hasPrefix("[x] ") || firstText.hasPrefix("[X] ")
                            || firstText == "[x]" || firstText == "[X]" {
                    taskState = true
                    firstText = String(firstText.dropFirst(min(4, firstText.count)))
                }
            }

            var nestedLines: [SourceLine] = []
            var inlineContinuations: [String] = []

            while i < count {
                let nextObj = lines[i]
                let nextLine = nextObj.text
                let nextTrim = nextLine.trimmingCharacters(in: .whitespaces)
                if nextTrim.isEmpty {
                    var look = i + 1
                    while look < count && lines[look].text.trimmingCharacters(in: .whitespaces).isEmpty { look += 1 }
                    if look < count && leadingIndentWidth(lines[look].text) > baseIndent {
                        nestedLines.append(SourceLine(index: nextObj.index, text: ""))
                        i += 1
                        continue
                    }
                    break
                }
                let nextIndent = leadingIndentWidth(nextLine)
                if nextIndent > baseIndent {
                    if let _ = parseListMarker(nextLine), nestedLines.isEmpty {
                        nestedLines.append(nextObj)
                    } else if !nestedLines.isEmpty {
                        nestedLines.append(nextObj)
                    } else if parseFenceOpen(nextLine) != nil || isBlockquoteLine(nextLine) {
                        nestedLines.append(SourceLine(index: nextObj.index, text: stripIndent(nextLine, maxColumns: baseIndent + 2)))
                    } else {
                        itemHeadEndLine = nextObj.index
                        inlineContinuations.append(nextTrim)
                    }
                    i += 1
                } else {
                    break
                }
            }

            let combinedHead = ([firstText] + inlineContinuations).joined(separator: "\n")
            var itemInner = parseInline(combinedHead)
            if !nestedLines.isEmpty {
                let minNestedIndent = nestedLines
                    .filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
                    .map { leadingIndentWidth($0.text) }
                    .min() ?? 0
                let dedented = nestedLines.map { SourceLine(index: $0.index, text: stripIndent($0.text, maxColumns: minNestedIndent)) }
                itemInner += "\n" + parseBlocks(dedented, usedSlugs: &usedSlugs)
            }

            if let checked = taskState {
                let checkedAttr = checked ? " checked" : ""
                html += "<li class=\"task-item\" data-line=\"\(itemStartLine)\" data-line-end=\"\(itemHeadEndLine)\"><input type=\"checkbox\" disabled\(checkedAttr)><span>\(itemInner)</span></li>\n"
            } else {
                html += "<li data-line=\"\(itemStartLine)\" data-line-end=\"\(itemHeadEndLine)\">\(itemInner)</li>\n"
            }
        }

        html += "</\(tag)>\n"
        return (html, i)
    }

    private static func stripIndent(_ line: String, maxColumns: Int) -> String {
        guard maxColumns > 0 else { return line }
        var cols = 0
        var idx = line.startIndex
        while idx < line.endIndex && cols < maxColumns {
            let ch = line[idx]
            if ch == " " { cols += 1; idx = line.index(after: idx) }
            else if ch == "\t" { cols += 4; idx = line.index(after: idx) }
            else { break }
        }
        return String(line[idx...])
    }

    // MARK: 行内语法解析（单趟扫描，无正则回溯，保护代码片段与下划线标识符）

    static func parseInline(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        let chars = Array(raw)
        let n = chars.count
        var out = ""
        out.reserveCapacity(n + 16)
        var i = 0

        while i < n {
            let ch = chars[i]

            if ch == "\\" && i + 1 < n && isEscapablePunctuation(chars[i + 1]) {
                out += escapeHTML(String(chars[i + 1]))
                i += 2
                continue
            }

            if ch == "`" {
                var run = 0
                while i + run < n && chars[i + run] == "`" { run += 1 }
                if let closeIdx = findClosingBackticks(chars, from: i + run, count: run) {
                    var inner = String(chars[(i + run)..<closeIdx])
                    if inner.count >= 2 && inner.hasPrefix(" ") && inner.hasSuffix(" ")
                        && !inner.allSatisfy({ $0 == " " }) {
                        inner.removeFirst()
                        inner.removeLast()
                    }
                    out += "<code>\(escapeHTML(inner))</code>"
                    i = closeIdx + run
                    continue
                }
                for _ in 0..<run { out.append("`") }
                i += run
                continue
            }

            if ch == "<" {
                if let brEnd = matchLineBreakTag(chars, at: i) {
                    out += "<br>"
                    i = brEnd
                    continue
                }
                if let auto = matchAngleAutolink(chars, at: i) {
                    let href = sanitizeURL(auto.url)
                    out += "<a href=\"\(escapeAttr(href))\">\(escapeHTML(auto.url))</a>"
                    i = auto.end
                    continue
                }
            }

            if ch == "!" && i + 1 < n && chars[i + 1] == "[" {
                if let parsed = parseBracketLink(chars, at: i + 1) {
                    let src = sanitizeURL(parsed.url)
                    let titleAttr = parsed.title.map { " title=\"\(escapeAttr($0))\"" } ?? ""
                    out += "<img src=\"\(escapeAttr(src))\" alt=\"\(escapeAttr(parsed.label))\"\(titleAttr)>"
                    i = parsed.end
                    continue
                }
            }

            if ch == "[" {
                if let parsed = parseBracketLink(chars, at: i) {
                    if parsed.url.hasPrefix(LineageAnchor.scheme) {
                        let parts = LineageAnchor.splitLabel(parsed.label)
                        var pill = "<span class=\"tf-pill\"><span class=\"tf-pill-icon\">📎</span>\(escapeHTML(parts.title))"
                        if let tag = parts.tag, !tag.isEmpty {
                            pill += "<span class=\"tf-pill-tag\">#\(escapeHTML(tag))</span>"
                        }
                        pill += "</span>"
                        out += pill
                    } else {
                        let href = sanitizeURL(parsed.url)
                        let titleAttr = parsed.title.map { " title=\"\(escapeAttr($0))\"" } ?? ""
                        out += "<a href=\"\(escapeAttr(href))\"\(titleAttr)>\(parseInline(parsed.label))</a>"
                    }
                    i = parsed.end
                    continue
                }
            }

            if ch == "~" && i + 1 < n && chars[i + 1] == "~" {
                if let closeIdx = findClosingDelimiter(chars, from: i + 2, delimiter: "~", count: 2, checkWordBoundary: false) {
                    let inner = String(chars[(i + 2)..<closeIdx])
                    out += "<del>\(parseInline(inner))</del>"
                    i = closeIdx + 2
                    continue
                }
            }

            if ch == "*" || ch == "_" {
                let isUnderscore = (ch == "_")
                let prevIsWord = (i > 0) && isWordChar(chars[i - 1])
                if !isUnderscore || !prevIsWord {
                    if i + 2 < n && chars[i + 1] == ch && chars[i + 2] == ch,
                       let closeIdx = findClosingDelimiter(chars, from: i + 3, delimiter: ch, count: 3, checkWordBoundary: isUnderscore) {
                        let inner = String(chars[(i + 3)..<closeIdx])
                        out += "<strong><em>\(parseInline(inner))</em></strong>"
                        i = closeIdx + 3
                        continue
                    }
                    if i + 1 < n && chars[i + 1] == ch,
                       let closeIdx = findClosingDelimiter(chars, from: i + 2, delimiter: ch, count: 2, checkWordBoundary: isUnderscore) {
                        let inner = String(chars[(i + 2)..<closeIdx])
                        out += "<strong>\(parseInline(inner))</strong>"
                        i = closeIdx + 2
                        continue
                    }
                    if let closeIdx = findClosingDelimiter(chars, from: i + 1, delimiter: ch, count: 1, checkWordBoundary: isUnderscore) {
                        let inner = String(chars[(i + 1)..<closeIdx])
                        out += "<em>\(parseInline(inner))</em>"
                        i = closeIdx + 1
                        continue
                    }
                }
            }

            if ch == "h", (i == 0 || !isWordChar(chars[i - 1])) {
                if let bare = matchBareURL(chars, at: i) {
                    out += "<a href=\"\(escapeAttr(bare.url))\">\(escapeHTML(bare.url))</a>"
                    i = bare.end
                    continue
                }
            }

            out += escapeHTMLChar(ch)
            i += 1
        }

        return out
    }

    private static func isWordChar(_ ch: Character) -> Bool {
        ch.isLetter || ch.isNumber
    }

    private static func isEscapablePunctuation(_ ch: Character) -> Bool {
        "\\`*_{}[]()#+-.!|~><".contains(ch)
    }

    private static func findClosingBackticks(_ chars: [Character], from start: Int, count: Int) -> Int? {
        let n = chars.count
        var i = start
        while i < n {
            if chars[i] == "`" {
                var run = 0
                while i + run < n && chars[i + run] == "`" { run += 1 }
                if run == count { return i }
                i += run
            } else {
                i += 1
            }
        }
        return nil
    }

    private static func findClosingDelimiter(_ chars: [Character],
                                             from start: Int,
                                             delimiter: Character,
                                             count: Int,
                                             checkWordBoundary: Bool) -> Int? {
        let n = chars.count
        guard start < n, !chars[start].isWhitespace else { return nil }
        var i = start
        while i + count <= n {
            if chars[i] == "\\" {
                i += 2
                continue
            }
            if chars[i] == "`" {
                var run = 0
                while i + run < n && chars[i + run] == "`" { run += 1 }
                if let closeTick = findClosingBackticks(chars, from: i + run, count: run) {
                    i = closeTick + run
                    continue
                }
                i += run
                continue
            }
            if chars[i] == delimiter {
                var allMatch = true
                for k in 0..<count where chars[i + k] != delimiter { allMatch = false; break }
                if allMatch {
                    let prevChar = chars[i - 1]
                    let afterIdx = i + count
                    let nextIsWord = afterIdx < n && isWordChar(chars[afterIdx])
                    if !prevChar.isWhitespace && (!checkWordBoundary || !nextIsWord) && i > start {
                        return i
                    }
                }
            }
            i += 1
        }
        return nil
    }

    private static func parseBracketLink(_ chars: [Character], at openBracket: Int) -> (label: String, url: String, title: String?, end: Int)? {
        let n = chars.count
        var i = openBracket + 1
        var depth = 1
        while i < n && depth > 0 {
            if chars[i] == "\\" { i += 2; continue }
            if chars[i] == "`" {
                var run = 0
                while i + run < n && chars[i + run] == "`" { run += 1 }
                if let closeTick = findClosingBackticks(chars, from: i + run, count: run) {
                    i = closeTick + run
                    continue
                }
                i += run
                continue
            }
            if chars[i] == "[" { depth += 1 }
            else if chars[i] == "]" { depth -= 1; if depth == 0 { break } }
            i += 1
        }
        guard depth == 0, i + 1 < n, chars[i + 1] == "(" else { return nil }
        let label = String(chars[(openBracket + 1)..<i])

        var j = i + 2
        var parenDepth = 1
        while j < n && parenDepth > 0 {
            if chars[j] == "\\" { j += 2; continue }
            if chars[j] == "(" { parenDepth += 1 }
            else if chars[j] == ")" { parenDepth -= 1; if parenDepth == 0 { break } }
            j += 1
        }
        guard parenDepth == 0 else { return nil }
        let destRaw = String(chars[(i + 2)..<j]).trimmingCharacters(in: .whitespaces)
        var urlPart = destRaw
        var titlePart: String? = nil

        if let spaceIdx = destRaw.firstIndex(where: { $0 == " " || $0 == "\t" }) {
            let candidateURL = String(destRaw[..<spaceIdx])
            let rest = String(destRaw[spaceIdx...]).trimmingCharacters(in: .whitespaces)
            if (rest.hasPrefix("\"") && rest.hasSuffix("\"") && rest.count >= 2)
                || (rest.hasPrefix("'") && rest.hasSuffix("'") && rest.count >= 2) {
                urlPart = candidateURL
                titlePart = String(rest.dropFirst().dropLast())
            }
        }
        if urlPart.hasPrefix("<") && urlPart.hasSuffix(">") && urlPart.count >= 2 {
            urlPart = String(urlPart.dropFirst().dropLast())
        }
        return (label, urlPart, titlePart, j + 1)
    }

    private static func matchLineBreakTag(_ chars: [Character], at start: Int) -> Int? {
        let remain = chars.count - start
        guard remain >= 4 else { return nil }
        let slice = String(chars[start..<min(chars.count, start + 6)]).lowercased()
        if slice.hasPrefix("<br>") { return start + 4 }
        if slice.hasPrefix("<br/>") { return start + 5 }
        if slice.hasPrefix("<br />") { return start + 6 }
        return nil
    }

    private static func matchAngleAutolink(_ chars: [Character], at start: Int) -> (url: String, end: Int)? {
        var j = start + 1
        while j < chars.count && chars[j] != ">" && !chars[j].isWhitespace { j += 1 }
        guard j < chars.count && chars[j] == ">" else { return nil }
        let inner = String(chars[(start + 1)..<j])
        let lower = inner.lowercased()
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("mailto:") else { return nil }
        return (inner, j + 1)
    }

    private static func matchBareURL(_ chars: [Character], at start: Int) -> (url: String, end: Int)? {
        let prefixLen = min(8, chars.count - start)
        guard prefixLen >= 7 else { return nil }
        let head = String(chars[start..<(start + prefixLen)])
        guard head.hasPrefix("https://") || head.hasPrefix("http://") else { return nil }
        var j = start
        while j < chars.count && !chars[j].isWhitespace && chars[j] != "<" && chars[j] != ">" && chars[j] != "\"" {
            j += 1
        }
        var end = j
        let trailingPunct: Set<Character> = [".", ",", ";", ":", "!", "?", ")", "]", "。", "，", "）", "；", "、"]
        while end > start && trailingPunct.contains(chars[end - 1]) {
            end -= 1
        }
        let url = String(chars[start..<end])
        guard url.count > 8 else { return nil }
        return (url, end)
    }

    private static func sanitizeURL(_ url: String) -> String {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.hasPrefix("javascript:") || lower.hasPrefix("vbscript:") || lower.hasPrefix("data:text/html") {
            return "#"
        }
        return trimmed
    }

    private static func escapeHTML(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for ch in text { out += escapeHTMLChar(ch) }
        return out
    }

    private static func escapeHTMLChar(_ ch: Character) -> String {
        switch ch {
        case "&": return "&amp;"
        case "<": return "&lt;"
        case ">": return "&gt;"
        case "\"": return "&quot;"
        default: return String(ch)
        }
    }

    private static func escapeAttr(_ text: String) -> String {
        escapeHTML(text).replacingOccurrences(of: "'", with: "&#39;")
    }
}

// MARK: - 亮/暗自适应 GitHub/Typora 风格 HTML 壳模板（含源码行平行对齐引擎）

private enum MarkdownPreviewTemplate {
    static func shellHTML(initialBodyHTML: String, isDark: Bool, fontSize: CGFloat) -> String {
        let theme = isDark ? "dark" : "light"
        let px = String(format: "%.1f", max(11, min(28, fontSize + 0.5)))
        return """
        <!DOCTYPE html>
        <html lang="zh-CN" data-theme="\(theme)">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0">
        <style>
          :root {
            --bg: #ffffff;
            --fg: #1f2937;
            --fg-strong: #0f172a;
            --fg-muted: #64748b;
            --border: #e5e7eb;
            --border-subtle: #eef0f4;
            --accent: #2563eb;
            --code-bg: #f6f8fa;
            --code-header: #edf1f5;
            --inline-code-bg: rgba(15, 23, 42, 0.06);
            --inline-code-fg: #c7254e;
            --quote-bg: #f8fafc;
            --quote-bar: #3b82f6;
            --table-head: #f6f8fa;
            --table-stripe: #fafbfc;
            --pill-bg: rgba(37, 99, 235, 0.10);
            --pill-border: rgba(37, 99, 235, 0.30);
            --tok-comment: #6b7280;
            --tok-string: #15803d;
            --tok-number: #b45309;
            --tok-keyword: #9333ea;
            --tok-function: #1d4ed8;
            --tok-heading: #9333ea;
            --tok-emphasis: #b45309;
            --tok-code: #15803d;
            --font-size: \(px)px;
          }

          html[data-theme="dark"] {
            --bg: #1e1e1e;
            --fg: #d1d5db;
            --fg-strong: #f3f4f6;
            --fg-muted: #9ca3af;
            --border: rgba(255, 255, 255, 0.11);
            --border-subtle: rgba(255, 255, 255, 0.06);
            --accent: #60a5fa;
            --code-bg: #252528;
            --code-header: #2d2d31;
            --inline-code-bg: rgba(255, 255, 255, 0.09);
            --inline-code-fg: #f472b6;
            --quote-bg: rgba(255, 255, 255, 0.03);
            --quote-bar: #60a5fa;
            --table-head: #252528;
            --table-stripe: rgba(255, 255, 255, 0.025);
            --pill-bg: rgba(59, 130, 246, 0.14);
            --pill-border: rgba(96, 165, 250, 0.35);
            --tok-comment: #7d8696;
            --tok-string: #98c379;
            --tok-number: #d19a66;
            --tok-keyword: #c678dd;
            --tok-function: #61afef;
            --tok-heading: #c678dd;
            --tok-emphasis: #d19a66;
            --tok-code: #98c379;
          }

          * { box-sizing: border-box; }

          html, body {
            margin: 0;
            padding: 0;
            background: var(--bg);
            color: var(--fg);
            font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", "Hiragino Sans GB", "Helvetica Neue", sans-serif;
            font-size: var(--font-size);
            line-height: 1.72;
            -webkit-font-smoothing: antialiased;
            word-wrap: break-word;
            overflow-wrap: anywhere;
          }

          #md-root {
            max-width: 900px;
            margin: 0 auto;
            padding: 20px 26px 40vh 26px;
          }

          h1, h2, h3, h4, h5, h6 {
            color: var(--fg-strong);
            font-weight: 600;
            line-height: 1.35;
            margin: 1.35em 0 0.6em 0;
          }
          #md-root > h1:first-child,
          #md-root > h2:first-child { margin-top: 0.2em; }

          h1 { font-size: 1.72em; padding-bottom: 0.32em; border-bottom: 1px solid var(--border); }
          h2 { font-size: 1.38em; padding-bottom: 0.26em; border-bottom: 1px solid var(--border-subtle); }
          h3 { font-size: 1.16em; }
          h4 { font-size: 1.04em; }
          h5, h6 { font-size: 0.95em; color: var(--fg-muted); }

          p { margin: 0 0 0.95em 0; }

          a {
            color: var(--accent);
            text-decoration: none;
          }
          a:hover { text-decoration: underline; }

          strong { color: var(--fg-strong); font-weight: 600; }
          del { color: var(--fg-muted); }

          hr {
            border: none;
            border-top: 1px solid var(--border);
            margin: 1.6em 0;
          }

          /* 行内代码 */
          code {
            font-family: "JetBrains Mono", "Fira Code", Menlo, Monaco, ui-monospace, monospace;
            font-size: 0.88em;
            background: var(--inline-code-bg);
            color: var(--inline-code-fg);
            padding: 0.14em 0.42em;
            border-radius: 5px;
            word-break: break-word;
          }

          /* 围栏代码块 */
          .code-block {
            margin: 1em 0 1.15em 0;
            border-radius: 8px;
            border: 1px solid var(--border);
            background: var(--code-bg);
            overflow: hidden;
          }
          .code-header {
            display: flex;
            align-items: center;
            justify-content: space-between;
            padding: 5px 10px 5px 12px;
            background: var(--code-header);
            border-bottom: 1px solid var(--border-subtle);
            font-size: 11px;
            color: var(--fg-muted);
            user-select: none;
          }
          .code-lang {
            font-family: "JetBrains Mono", Menlo, monospace;
            text-transform: lowercase;
            letter-spacing: 0.02em;
          }
          .copy-btn {
            appearance: none;
            border: 1px solid var(--border);
            background: transparent;
            color: var(--fg-muted);
            font-size: 11px;
            padding: 2px 8px;
            border-radius: 5px;
            cursor: pointer;
            transition: background 0.15s, color 0.15s;
          }
          .copy-btn:hover {
            background: var(--inline-code-bg);
            color: var(--fg-strong);
          }
          .copy-btn.copied {
            color: #22c55e;
            border-color: rgba(34, 197, 94, 0.45);
          }
          .code-block pre {
            margin: 0;
            padding: 12px 14px;
            overflow-x: auto;
            white-space: pre-wrap;
            word-break: break-word;
            overflow-wrap: anywhere;
            line-height: 1.58;
          }
          .code-block pre code {
            background: transparent;
            color: var(--fg);
            padding: 0;
            border-radius: 0;
            font-size: 0.87em;
          }
          .code-line {
            display: inline;
          }

          /* 语法着色 */
          .tok-comment  { color: var(--tok-comment); font-style: italic; }
          .tok-string   { color: var(--tok-string); }
          .tok-number   { color: var(--tok-number); }
          .tok-keyword  { color: var(--tok-keyword); }
          .tok-function { color: var(--tok-function); }
          .tok-heading  { color: var(--tok-heading); font-weight: 600; }
          .tok-emphasis { color: var(--tok-emphasis); }
          .tok-code     { color: var(--tok-code); }

          /* GFM 表格 */
          .table-wrap {
            width: 100%;
            overflow-x: auto;
            margin: 1em 0 1.2em 0;
            border-radius: 8px;
            border: 1px solid var(--border);
          }
          table {
            width: 100%;
            border-collapse: collapse;
            font-size: 0.93em;
          }
          th, td {
            padding: 8px 12px;
            border-bottom: 1px solid var(--border-subtle);
            border-right: 1px solid var(--border-subtle);
            text-align: left;
            vertical-align: top;
            word-break: break-word;
            overflow-wrap: anywhere;
          }
          th:last-child, td:last-child { border-right: none; }
          tbody tr:last-child td { border-bottom: none; }
          thead th {
            background: var(--table-head);
            color: var(--fg-strong);
            font-weight: 600;
            border-bottom: 1px solid var(--border);
          }
          tbody tr:nth-child(even) { background: var(--table-stripe); }

          /* 引用块 */
          blockquote {
            margin: 0.9em 0 1.05em 0;
            padding: 8px 14px;
            border-left: 3.5px solid var(--quote-bar);
            background: var(--quote-bg);
            border-radius: 0 6px 6px 0;
            color: var(--fg-muted);
          }
          blockquote > p:last-child { margin-bottom: 0; }

          /* 列表与任务清单 */
          ul, ol {
            margin: 0.4em 0 1em 0;
            padding-left: 1.55em;
          }
          li { margin: 0.32em 0; }
          li > ul, li > ol { margin: 0.28em 0 0.28em 0; }
          li.task-item {
            list-style: none;
            margin-left: -1.3em;
            display: flex;
            align-items: flex-start;
            gap: 7px;
          }
          li.task-item input[type="checkbox"] {
            margin-top: 0.34em;
            accent-color: var(--accent);
            flex-shrink: 0;
          }

          /* 图片 */
          img {
            max-width: 100%;
            height: auto;
            border-radius: 6px;
            margin: 6px 0;
          }

          /* TraceFlow 血缘锚点胶囊 */
          .tf-pill {
            display: inline-flex;
            align-items: center;
            gap: 4px;
            padding: 1px 8px;
            margin: 0 2px;
            border-radius: 999px;
            background: var(--pill-bg);
            border: 1px solid var(--pill-border);
            color: var(--accent);
            font-size: 0.86em;
            vertical-align: baseline;
          }
          .tf-pill-tag {
            opacity: 0.78;
            font-weight: 600;
            font-size: 0.92em;
          }

          .truncation-banner {
            margin-top: 20px;
            padding: 10px 14px;
            border-radius: 8px;
            background: var(--quote-bg);
            border: 1px solid var(--border);
            color: var(--fg-muted);
            font-size: 12px;
            text-align: center;
          }
        </style>
        </head>
        <body>
          <article id="md-root">\(initialBodyHTML)</article>
          <script>
            var __syncNodes = [];

            function __rebuildSyncIndex() {
              var root = document.getElementById('md-root');
              if (!root) { __syncNodes = []; return; }
              var els = root.querySelectorAll('h1[data-line],h2[data-line],h3[data-line],h4[data-line],h5[data-line],h6[data-line],p[data-line],li[data-line],tr[data-line],hr[data-line],.code-header[data-line],.code-line[data-line]');
              var list = [];
              for (var i = 0; i < els.length; i++) {
                var el = els[i];
                var s = parseInt(el.getAttribute('data-line'), 10);
                var e = parseInt(el.getAttribute('data-line-end'), 10);
                if (!isNaN(s)) {
                  list.push({ el: el, start: s, end: isNaN(e) ? s : e });
                }
              }
              list.sort(function(a, b) { return a.start - b.start; });
              __syncNodes = list;
            }

            function __docYOf(el) {
              var rect = el.getBoundingClientRect();
              return { top: rect.top + window.scrollY, bottom: rect.bottom + window.scrollY, height: rect.height };
            }

            window.__syncToLine = function(targetLine, viewportY) {
              if (targetLine <= 0 && viewportY <= 6) {
                if (window.scrollY > 1) window.scrollTo(0, 0);
                return;
              }
              if (__syncNodes.length === 0) __rebuildSyncIndex();
              var nodes = __syncNodes;
              if (nodes.length === 0) return;

              var targetDocY = 0;
              var prev = null;
              var next = null;
              var matched = null;

              for (var i = 0; i < nodes.length; i++) {
                var item = nodes[i];
                if (targetLine >= item.start && targetLine <= item.end) {
                  matched = item;
                  break;
                }
                if (item.end < targetLine) {
                  prev = item;
                } else if (item.start > targetLine) {
                  next = item;
                  break;
                }
              }

              if (matched) {
                var box = __docYOf(matched.el);
                if (matched.end > matched.start) {
                  var frac = (targetLine - matched.start) / (matched.end - matched.start);
                  targetDocY = box.top + frac * Math.max(0, box.height - 20);
                } else {
                  targetDocY = box.top;
                }
              } else if (prev && next) {
                var prevBox = __docYOf(prev.el);
                var nextBox = __docYOf(next.el);
                var span = Math.max(1, next.start - prev.end);
                var ratio = Math.min(1, Math.max(0, (targetLine - prev.end) / span));
                targetDocY = prevBox.bottom + ratio * Math.max(0, nextBox.top - prevBox.bottom);
              } else if (prev) {
                var lastBox = __docYOf(prev.el);
                targetDocY = lastBox.bottom;
              } else {
                targetDocY = 0;
              }

              var maxScroll = Math.max(0, document.documentElement.scrollHeight - window.innerHeight);
              var desired = Math.max(0, Math.min(maxScroll, targetDocY - Math.max(0, viewportY)));
              if (Math.abs(window.scrollY - desired) > 1.5) {
                window.scrollTo(0, desired);
              }
            };

            function decodeBase64UTF8(b64) {
              var bin = atob(b64);
              var bytes = new Uint8Array(bin.length);
              for (var i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
              return new TextDecoder('utf-8').decode(bytes);
            }

            window.__setMarkdown = function(b64, resetScroll, syncLine, syncY) {
              var scrollY = window.scrollY;
              var root = document.getElementById('md-root');
              if (root) {
                root.innerHTML = decodeBase64UTF8(b64);
                __rebuildSyncIndex();
              }
              if (resetScroll) {
                window.scrollTo(0, 0);
              } else if (typeof syncLine === 'number' && syncLine >= 0) {
                window.__syncToLine(syncLine, typeof syncY === 'number' ? syncY : 0);
              } else {
                window.scrollTo(0, scrollY);
              }
            };

            window.__setAppearance = function(theme, fontPx) {
              document.documentElement.setAttribute('data-theme', theme);
              if (fontPx) {
                document.documentElement.style.setProperty('--font-size', fontPx + 'px');
              }
            };

            window.__scrollToAnchor = function(id) {
              var target = document.getElementById(decodeURIComponent(id));
              if (target) target.scrollIntoView({ behavior: 'smooth', block: 'start' });
            };

            window.__copyCode = function(btn) {
              var block = btn.closest('.code-block');
              var codeEl = block ? block.querySelector('pre code') : null;
              if (!codeEl) return;
              var text = codeEl.innerText;
              if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.copyCode) {
                window.webkit.messageHandlers.copyCode.postMessage(text);
              }
              var oldText = btn.textContent;
              btn.textContent = '已复制 ✓';
              btn.classList.add('copied');
              setTimeout(function() {
                btn.textContent = oldText;
                btn.classList.remove('copied');
              }, 1400);
            };

            __rebuildSyncIndex();
          </script>
        </body>
        </html>
        """
    }
}

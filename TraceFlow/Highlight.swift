import Foundation

// MARK: - 增量语法高亮（支持跨行块注释 / 多行字符串 / Markdown 围栏）
//
// 所有输出范围均为 UTF-16 的 NSRange（相对于传入的单行文本），可直接用于 NSAttributedString。
// 分词器只按行工作：每行输入一个起始状态（LineState），输出 token 与行尾状态。

enum HighlightLimits {
    /// 超过该 UTF-16 长度的行不做高亮（退化为无 token）
    static let maxLineLength = 10_000
}

enum LineState: Equatable {
    case normal
    case blockComment
    case multilineString(delimiter: String)
    case fencedCode(language: String)
}

enum TokenKind {
    case comment, string, number, keyword, function, heading, emphasis, code
}

struct HighlightToken: Equatable {
    var range: NSRange
    var kind: TokenKind
}

// MARK: - 语言定义

struct LanguageSpec {
    var id: String
    var displayName: String
    var extensions: [String]
    var lineComment: String?
    var blockCommentStart: String?
    var blockCommentEnd: String?
    /// 单字符字符串定界符；反引号（`）自动视为多行字符串
    var stringDelimiters: [String]
    /// 三引号字符串（Python 的 """ / '''，Swift/Java/Kotlin 的 """）
    var supportsTripleQuote: Bool
    var keywords: Set<String>
    var keywordsCaseInsensitive: Bool
    var isMarkdown: Bool
    var isPlainText: Bool

    init(id: String,
         displayName: String,
         extensions: [String],
         lineComment: String? = nil,
         blockCommentStart: String? = nil,
         blockCommentEnd: String? = nil,
         stringDelimiters: [String] = [],
         supportsTripleQuote: Bool = false,
         keywords: Set<String> = [],
         keywordsCaseInsensitive: Bool = false,
         isMarkdown: Bool = false,
         isPlainText: Bool = false) {
        self.id = id
        self.displayName = displayName
        self.extensions = extensions
        self.lineComment = lineComment
        self.blockCommentStart = blockCommentStart
        self.blockCommentEnd = blockCommentEnd
        self.stringDelimiters = stringDelimiters
        self.supportsTripleQuote = supportsTripleQuote
        self.keywords = keywords
        self.keywordsCaseInsensitive = keywordsCaseInsensitive
        self.isMarkdown = isMarkdown
        self.isPlainText = isPlainText
    }
}

enum LanguageRegistry {

    /// 注释语法复用 LanguageTable（以第一个扩展名查询），个别语言可覆盖
    private static func make(_ id: String,
                             _ name: String,
                             _ exts: [String],
                             delimiters: [String] = ["\"", "'"],
                             triple: Bool = false,
                             keywords: String = "",
                             insensitive: Bool = false,
                             comment: CommentSyntax? = nil) -> LanguageSpec {
        let derived = LanguageTable.comment(forExtension: exts.first ?? "")
        let cs = comment ?? derived ?? CommentSyntax(line: nil, blockStart: nil, blockEnd: nil)
        var words = Set<String>()
        for w in keywords.split(separator: " ") { words.insert(String(w)) }
        return LanguageSpec(id: id,
                            displayName: name,
                            extensions: exts,
                            lineComment: cs.line,
                            blockCommentStart: cs.blockStart,
                            blockCommentEnd: cs.blockEnd,
                            stringDelimiters: delimiters,
                            supportsTripleQuote: triple,
                            keywords: words,
                            keywordsCaseInsensitive: insensitive)
    }

    static let all: [LanguageSpec] = [
        LanguageSpec(id: "plaintext", displayName: "Plain Text", extensions: ["txt", "text", "log"], isPlainText: true),
        LanguageSpec(id: "markdown", displayName: "Markdown", extensions: ["md", "markdown"], isMarkdown: true),
        make("json", "JSON", ["json", "jsonc"], delimiters: ["\""], keywords: "true false null"),
        make("html", "HTML/XML", ["html", "htm", "xml", "svg", "plist", "xib", "storyboard"], delimiters: ["\""]),
        make("swift", "Swift", ["swift"], delimiters: ["\""], triple: true,
             keywords: "import class struct enum protocol extension func var let if else guard switch case default for while repeat return break continue in is as try catch throw throws rethrows defer do init deinit self Self super nil true false static public private fileprivate internal open final override mutating lazy weak unowned where async await some any typealias associatedtype subscript operator inout"),
        make("javascript", "JavaScript/TypeScript", ["js", "jsx", "ts", "tsx", "mjs", "cjs"], delimiters: ["\"", "'", "`"],
             keywords: "const let var function return if else for while do switch case default break continue new class extends import export from as async await try catch finally throw typeof instanceof in of delete void this super null undefined true false interface type enum implements public private protected static readonly yield"),
        make("python", "Python", ["py"], triple: true,
             keywords: "def class return if elif else for while break continue pass import from as try except finally raise with lambda yield global nonlocal assert del in is not and or None True False async await"),
        make("java", "Java/Kotlin", ["java", "kt", "kts"], triple: true,
             keywords: "class interface enum extends implements import package public private protected static final abstract void int long double float boolean char byte short new return if else for while do switch case default break continue try catch finally throw throws this super null true false fun val var when object override data sealed in is as"),
        make("c", "C/C++/Objective-C", ["c", "h", "cpp", "hpp", "cc", "cxx", "m", "mm"],
             keywords: "auto break case char const continue default do double else enum extern float for goto if inline int long register return short signed sizeof static struct switch typedef union unsigned void volatile while class namespace template typename public private protected virtual new delete this nullptr true false NULL using bool try catch throw @interface @implementation @end @property"),
        make("go", "Go", ["go"], delimiters: ["\"", "'", "`"],
             keywords: "break case chan const continue default defer else fallthrough for func go goto if import interface map package range return select struct switch type var nil true false"),
        make("rust", "Rust", ["rs"], delimiters: ["\""],
             keywords: "as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait true type unsafe use where while"),
        make("shell", "Shell", ["sh", "bash", "zsh"],
             keywords: "if then else elif fi for while until do done case esac in function return exit local export readonly echo cd source alias unset"),
        make("sql", "SQL", ["sql"], delimiters: ["'", "\""],
             keywords: "select from where and or not insert into values update set delete create table drop alter add index join left right inner outer on as group by order having limit offset union distinct null is in like between exists case when then else end primary key foreign references default count sum avg min max",
             insensitive: true,
             comment: CommentSyntax(line: "--", blockStart: "/*", blockEnd: "*/")),
        make("css", "CSS", ["css", "scss", "less"],
             keywords: "important inherit initial none auto"),
        make("yaml", "YAML", ["yml", "yaml"], keywords: "true false null yes no on off")
    ]

    private static let byExtension: [String: LanguageSpec] = {
        var map: [String: LanguageSpec] = [:]
        for spec in all {
            for ext in spec.extensions where map[ext] == nil { map[ext] = spec }
        }
        return map
    }()

    static func spec(forExtension ext: String) -> LanguageSpec? {
        var e = ext.lowercased()
        if e.hasPrefix(".") { e.removeFirst() }
        return byExtension[e]
    }

    static func spec(id: String) -> LanguageSpec? {
        let key = id.lowercased()
        for spec in all where spec.id == key { return spec }
        return nil
    }
}

// MARK: - 单行分词器

private func hlMatches(_ u: [UInt16], _ i: Int, _ p: [UInt16]) -> Bool {
    if p.isEmpty || i < 0 || i + p.count > u.count { return false }
    var k = 0
    while k < p.count {
        if u[i + k] != p[k] { return false }
        k += 1
    }
    return true
}

private func hlFind(_ u: [UInt16], _ p: [UInt16], from: Int) -> Int? {
    if p.isEmpty { return nil }
    var i = max(0, from)
    let last = u.count - p.count
    while i <= last {
        if hlMatches(u, i, p) { return i }
        i += 1
    }
    return nil
}

/// 从 from 起扫描字符串体：反斜杠转义，遇到 closer 结束。
/// 返回 end（结束后的下标，未闭合时为 u.count）与是否闭合。
private func hlScanString(_ u: [UInt16], _ from: Int, _ closer: [UInt16]) -> (end: Int, closed: Bool) {
    let n = u.count
    var i = from
    while i < n {
        if u[i] == 0x5C {
            i += 2
            continue
        }
        if hlMatches(u, i, closer) { return (i + closer.count, true) }
        i += 1
    }
    return (n, false)
}

private func hlIsDigit(_ c: UInt16) -> Bool { return c >= 0x30 && c <= 0x39 }

private func hlIsIdentStart(_ c: UInt16) -> Bool {
    return (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F || c == 0x24
}

private func hlIsIdentUnit(_ c: UInt16) -> Bool {
    return hlIsIdentStart(c) || hlIsDigit(c)
}

private func hlUnits(_ s: String?) -> [UInt16]? {
    guard let s = s, !s.isEmpty else { return nil }
    return Array(s.utf16)
}

struct LineTokenizer {
    let spec: LanguageSpec
    private let lineComment: [UInt16]?
    private let blockStart: [UInt16]?
    private let blockEnd: [UInt16]?
    private let delimiters: [UInt16]
    private let keywords: Set<String>

    init(spec: LanguageSpec) {
        self.spec = spec
        self.lineComment = hlUnits(spec.lineComment)
        let bs = hlUnits(spec.blockCommentStart)
        let be = hlUnits(spec.blockCommentEnd)
        if bs != nil && be != nil {
            self.blockStart = bs
            self.blockEnd = be
        } else {
            self.blockStart = nil
            self.blockEnd = nil
        }
        var ds: [UInt16] = []
        for d in spec.stringDelimiters {
            if let first = d.utf16.first { ds.append(first) }
        }
        self.delimiters = ds
        if spec.keywordsCaseInsensitive {
            var lowered = Set<String>()
            for k in spec.keywords { lowered.insert(k.lowercased()) }
            self.keywords = lowered
        } else {
            self.keywords = spec.keywords
        }
    }

    /// 对单行文本分词。
    /// endState 约定：
    /// - 纯文本语言：恒为 .normal，无 token。
    /// - 超过 HighlightLimits.maxLineLength 的行：无 token，endState == startState（状态原样穿过该行）。
    /// - 非 Markdown 语言收到 .fencedCode，或无块注释的语言收到 .blockComment 时，按 .normal 处理。
    /// - 单行字符串未闭合时在行尾结束，endState 为 .normal；反引号 / 三引号字符串未闭合则携带 .multilineString。
    /// - Markdown 收到 .blockComment / .multilineString 时按 .normal 处理。
    func tokenize(_ line: String, startState: LineState) -> (tokens: [HighlightToken], endState: LineState) {
        if spec.isPlainText { return ([], .normal) }
        let u = Array(line.utf16)
        if u.count > HighlightLimits.maxLineLength { return ([], startState) }
        if spec.isMarkdown { return tokenizeMarkdown(u, startState) }
        return tokenizeCode(u, startState)
    }

    private func add(_ tokens: inout [HighlightToken], _ start: Int, _ end: Int, _ kind: TokenKind) {
        if end > start {
            tokens.append(HighlightToken(range: NSRange(location: start, length: end - start), kind: kind))
        }
    }

    // MARK: 代码

    private func tokenizeCode(_ u: [UInt16], _ startState: LineState) -> (tokens: [HighlightToken], endState: LineState) {
        var tokens: [HighlightToken] = []
        let n = u.count
        var state = startState
        var i = 0

        if state == .blockComment && blockEnd == nil { state = .normal }

        if state == .blockComment, let be = blockEnd {
            if let j = hlFind(u, be, from: 0) {
                add(&tokens, 0, j + be.count, .comment)
                i = j + be.count
                state = .normal
            } else {
                add(&tokens, 0, n, .comment)
                return (tokens, .blockComment)
            }
        } else if case .multilineString(let d) = state {
            let closer = Array(d.utf16)
            let r = hlScanString(u, 0, closer)
            add(&tokens, 0, r.end, .string)
            if !r.closed { return (tokens, state) }
            i = r.end
            state = .normal
        }

        while i < n {
            let c = u[i]

            if let lc = lineComment, hlMatches(u, i, lc) {
                add(&tokens, i, n, .comment)
                i = n
                continue
            }

            if let bs = blockStart, let be = blockEnd, hlMatches(u, i, bs) {
                if let j = hlFind(u, be, from: i + bs.count) {
                    add(&tokens, i, j + be.count, .comment)
                    i = j + be.count
                    continue
                }
                add(&tokens, i, n, .comment)
                return (tokens, .blockComment)
            }

            if delimiters.contains(c) {
                if spec.supportsTripleQuote && i + 2 < n && u[i + 1] == c && u[i + 2] == c {
                    let closer: [UInt16] = [c, c, c]
                    let r = hlScanString(u, i + 3, closer)
                    add(&tokens, i, r.end, .string)
                    if !r.closed {
                        return (tokens, .multilineString(delimiter: String(decoding: closer, as: UTF16.self)))
                    }
                    i = r.end
                    continue
                }
                let r = hlScanString(u, i + 1, [c])
                add(&tokens, i, r.end, .string)
                if c == 0x60 && !r.closed {
                    return (tokens, .multilineString(delimiter: "`"))
                }
                i = r.end
                continue
            }

            if hlIsDigit(c) {
                var j = i + 1
                while j < n {
                    let d = u[j]
                    if hlIsIdentUnit(d) {
                        j += 1
                    } else if d == 0x2E && j + 1 < n && hlIsDigit(u[j + 1]) {
                        j += 1
                    } else {
                        break
                    }
                }
                add(&tokens, i, j, .number)
                i = j
                continue
            }

            if hlIsIdentStart(c) {
                var j = i + 1
                while j < n && hlIsIdentUnit(u[j]) { j += 1 }
                let word = String(decoding: u[i..<j], as: UTF16.self)
                let key = spec.keywordsCaseInsensitive ? word.lowercased() : word
                if keywords.contains(key) {
                    add(&tokens, i, j, .keyword)
                } else if j < n && u[j] == 0x28 {
                    add(&tokens, i, j, .function)
                }
                i = j
                continue
            }

            i += 1
        }
        return (tokens, .normal)
    }

    // MARK: Markdown

    /// 返回 p 处连续围栏字符（` 或 ~）的长度，不足 3 则返回 0
    private func fenceRun(_ u: [UInt16], _ p: Int) -> Int {
        if p >= u.count { return 0 }
        let c = u[p]
        if c != 0x60 && c != 0x7E { return 0 }
        var k = p
        while k < u.count && u[k] == c { k += 1 }
        return (k - p) >= 3 ? (k - p) : 0
    }

    private func tokenizeMarkdown(_ u: [UInt16], _ startState: LineState) -> (tokens: [HighlightToken], endState: LineState) {
        var tokens: [HighlightToken] = []
        let n = u.count

        var p = 0
        while p < n && p < 3 && u[p] == 0x20 { p += 1 }

        if case .fencedCode = startState {
            let run = fenceRun(u, p)
            if run > 0 {
                var onlySpaces = true
                var k = p + run
                while k < n {
                    if u[k] != 0x20 && u[k] != 0x09 { onlySpaces = false }
                    k += 1
                }
                if onlySpaces {
                    add(&tokens, 0, n, .code)
                    return (tokens, .normal)
                }
            }
            add(&tokens, 0, n, .code)
            return (tokens, startState)
        }

        // 围栏开始
        let run = fenceRun(u, p)
        if run > 0 {
            let fenceChar = u[p]
            let info = Array(u[(p + run)..<n])
            var hasBacktick = false
            for x in info where x == 0x60 { hasBacktick = true }
            if !(fenceChar == 0x60 && hasBacktick) {
                let text = String(decoding: info, as: UTF16.self)
                var lang = ""
                for part in text.split(whereSeparator: { $0 == " " || $0 == "\t" }) {
                    lang = String(part)
                    break
                }
                add(&tokens, 0, n, .code)
                return (tokens, .fencedCode(language: lang))
            }
        }

        // 标题
        if p < n && u[p] == 0x23 {
            var h = 0
            while p + h < n && u[p + h] == 0x23 { h += 1 }
            if h <= 6 && (p + h == n || u[p + h] == 0x20 || u[p + h] == 0x09) {
                add(&tokens, 0, n, .heading)
                return (tokens, .normal)
            }
        }

        // 行内：`code`、**bold**、*emphasis*
        var i = 0
        while i < n {
            let c = u[i]
            if c == 0x5C {
                i += 2
                continue
            }
            if c == 0x60 {
                var r = 0
                while i + r < n && u[i + r] == 0x60 { r += 1 }
                var j = i + r
                var found = false
                while j < n {
                    if u[j] == 0x60 {
                        var k = j
                        while k < n && u[k] == 0x60 { k += 1 }
                        if k - j == r {
                            add(&tokens, i, k, .code)
                            i = k
                            found = true
                            break
                        }
                        j = k
                    } else {
                        j += 1
                    }
                }
                if !found { i += r }
                continue
            }
            if c == 0x2A {
                var r = 0
                while i + r < n && u[i + r] == 0x2A { r += 1 }
                if r >= 2 {
                    let marker: [UInt16] = [0x2A, 0x2A]
                    if let j = hlFind(u, marker, from: i + 2), j > i + 2 {
                        add(&tokens, i, j + 2, .emphasis)
                        i = j + 2
                    } else {
                        i += r
                    }
                    continue
                }
                // 单个 *：后面必须紧跟非空白，闭合 * 前也必须是非空白
                if i + 1 < n && u[i + 1] != 0x20 && u[i + 1] != 0x09 {
                    var j = i + 2
                    var closed = -1
                    while j < n {
                        if u[j] == 0x2A && u[j - 1] != 0x20 && u[j - 1] != 0x09 {
                            closed = j
                            break
                        }
                        j += 1
                    }
                    if closed > 0 {
                        add(&tokens, i, closed + 1, .emphasis)
                        i = closed + 1
                        continue
                    }
                }
                i += 1
                continue
            }
            i += 1
        }
        return (tokens, .normal)
    }
}

// MARK: - 检查点缓存

/// 每 `interval` 行缓存一次「行首状态」，使得跳到任意行时只需从最近检查点向前推进。
/// 线程安全（NSLock）。注意：lineProvider 在持锁期间被调用，不得在其中回调本对象，否则死锁。
final class HighlightState {
    let spec: LanguageSpec
    let interval: Int
    private let tokenizer: LineTokenizer
    private let lock = NSLock()
    /// 键：行号（interval 的整数倍），值：该行行首的状态。0 行恒为 .normal
    private var checkpoints: [Int: LineState] = [0: .normal]

    init(spec: LanguageSpec, interval: Int = 500) {
        self.spec = spec
        self.interval = max(1, interval)
        self.tokenizer = LineTokenizer(spec: spec)
    }

    /// 第 line 行（0 起）行首的状态。line <= 0 或纯文本直接返回 .normal。
    /// maxScanLines 非 nil 时限制单次同步扫描行数，避免大文件快速拖动 Minimap 跳页时阻塞主线程。
    func startState(forLine line: Int, lineProvider: (Int) -> String, maxScanLines: Int? = nil) -> LineState {
        if spec.isPlainText || line <= 0 { return .normal }
        lock.lock()
        defer { lock.unlock() }

        var k = (line / interval) * interval
        while k > 0 && checkpoints[k] == nil { k -= interval }
        if let limit = maxScanLines, (line - k) > limit {
            return .normal
        }
        var state = checkpoints[k] ?? .normal

        var l = k
        while l < line {
            state = tokenizer.tokenize(lineProvider(l), startState: state).endState
            l += 1
            if l % interval == 0 { checkpoints[l] = state }
        }
        return state
    }

    /// 第 line 行文本被修改：其后各行的行首状态都可能变化，丢弃 key > line 的检查点
    func invalidate(fromLine line: Int) {
        lock.lock()
        defer { lock.unlock() }
        let edited = max(0, line)
        var kept: [Int: LineState] = [:]
        for (key, value) in checkpoints where key <= edited { kept[key] = value }
        if kept[0] == nil { kept[0] = .normal }
        checkpoints = kept
    }

    func tokens(forLine line: Int, text: String, lineProvider: (Int) -> String, maxScanLines: Int? = nil) -> [HighlightToken] {
        if spec.isPlainText { return [] }
        let state = startState(forLine: line, lineProvider: lineProvider, maxScanLines: maxScanLines)
        return tokenizer.tokenize(text, startState: state).tokens
    }
}

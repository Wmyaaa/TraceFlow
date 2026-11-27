import Foundation
import CoreFoundation

// MARK: - 缩进风格（方案 5.3）

struct IndentStyle: Equatable {
    var useSpaces: Bool
    var width: Int

    static let `default` = IndentStyle(useSpaces: true, width: 4)

    /// 一级缩进的文本
    var unit: String { useSpaces ? String(repeating: " ", count: max(1, width)) : "\t" }

    var label: String { useSpaces ? "空格: \(width)" : "Tab: \(width)" }

    /// 打开文件时检测：统计以 Tab 开头与以空格开头的行数，以及相邻缩进行的常见缩进差值。
    /// 无法判断时回落到「空格 4」。
    static func detect(lines: [String]) -> IndentStyle {
        var tabLines = 0
        var spaceLines = 0
        var diffVotes: [Int: Int] = [:]
        var smallestIndent = Int.max
        var previous = 0
        for line in lines {
            guard let first = line.first else { continue }
            if first == "\t" {
                tabLines += 1
                previous = 0
                continue
            }
            var spaces = 0
            for ch in line {
                if ch == " " { spaces += 1 } else { break }
            }
            // 全空白行不参与统计
            if spaces == line.count { continue }
            if spaces >= 2 {
                spaceLines += 1
                smallestIndent = min(smallestIndent, spaces)
            }
            let diff = abs(spaces - previous)
            if diff == 2 || diff == 4 || diff == 8 { diffVotes[diff, default: 0] += 1 }
            previous = spaces
        }
        if tabLines == 0 && spaceLines == 0 { return .default }
        if tabLines > spaceLines { return IndentStyle(useSpaces: false, width: 4) }
        if let best = diffVotes.max(by: { ($0.value, -$0.key) < ($1.value, -$1.key) }) {
            return IndentStyle(useSpaces: true, width: best.key)
        }
        if smallestIndent == 2 || smallestIndent == 4 || smallestIndent == 8 {
            return IndentStyle(useSpaces: true, width: smallestIndent)
        }
        return .default
    }
}

// MARK: - 注释语法与语言表（方案 5.3）

struct CommentSyntax: Equatable {
    var line: String?
    var blockStart: String?
    var blockEnd: String?
}

enum LanguageTable {
    private static let slashSlash: Set<String> = [
        "swift", "js", "jsx", "ts", "tsx", "mjs", "cjs", "java", "c", "h", "cpp", "hpp", "cc", "cxx", "m", "mm",
        "go", "rs", "kt", "kts", "scala", "cs", "dart", "php", "groovy", "gradle", "proto"
    ]
    private static let hash: Set<String> = [
        "py", "rb", "sh", "bash", "zsh", "yml", "yaml", "toml", "conf", "cfg", "r", "pl", "ps1", "dockerfile",
        "makefile", "mk", "cmake", "gitignore", "env"
    ]
    private static let dashDash: Set<String> = ["sql", "lua", "hs"]
    private static let markup: Set<String> = ["html", "htm", "xml", "svg", "md", "markdown", "plist", "xib", "storyboard"]
    private static let cssLike: Set<String> = ["css", "scss", "less"]

    static func comment(forExtension ext: String) -> CommentSyntax? {
        let e = ext.lowercased()
        if slashSlash.contains(e) { return CommentSyntax(line: "//", blockStart: "/*", blockEnd: "*/") }
        if hash.contains(e) { return CommentSyntax(line: "#", blockStart: nil, blockEnd: nil) }
        if dashDash.contains(e) { return CommentSyntax(line: "--", blockStart: nil, blockEnd: nil) }
        if e == "ini" { return CommentSyntax(line: ";", blockStart: nil, blockEnd: nil) }
        if markup.contains(e) { return CommentSyntax(line: nil, blockStart: "<!--", blockEnd: "-->") }
        if cssLike.contains(e) { return CommentSyntax(line: nil, blockStart: "/*", blockEnd: "*/") }
        return nil
    }

    /// 编程语言：回车在 { [ ( 之后多缩一级，单引号参与自动配对
    static func isCode(ext: String) -> Bool {
        let e = ext.lowercased()
        return slashSlash.contains(e) || hash.contains(e) || dashDash.contains(e) || cssLike.contains(e)
            || e == "json" || e == "jsonc"
    }
}

// MARK: - 词边界（方案 5.2：CFStringTokenizer 处理中日韩，英文数字下划线保持原规则）

enum TextBoundaries {

    enum CharClass: Equatable {
        case space
        case word      // ASCII 字母 / 数字 / 下划线
        case wide      // 非 ASCII 的字母 / 数字（中文等），再用分词器细分
        case punct
    }

    static func classify(_ ch: Character) -> CharClass {
        if ch == " " || ch == "\t" || ch.isWhitespace { return .space }
        if let scalar = ch.unicodeScalars.first, scalar.isASCII {
            if ch.isLetter || ch.isNumber || ch == "_" { return .word }
            return .punct
        }
        if ch.isLetter || ch.isNumber { return .wide }
        return .punct
    }

    /// 返回一行内所有「词段」边界（字符偏移，升序，含 0 和 chars.count）。
    /// 同类字符连成一段；`.wide` 段内部再按分词器切开。
    static func runBoundaries(of chars: [Character]) -> [Int] {
        guard !chars.isEmpty else { return [0] }
        var bounds: [Int] = [0]
        var i = 0
        while i < chars.count {
            let cls = classify(chars[i])
            var j = i + 1
            while j < chars.count, classify(chars[j]) == cls { j += 1 }
            if cls == .wide && j - i > 1 {
                for cut in subdivide(Array(chars[i..<j])) { bounds.append(i + cut) }
            }
            bounds.append(j)
            i = j
        }
        return Array(Set(bounds)).sorted()
    }

    /// 用 CFStringTokenizer 对一段非 ASCII 文字分词，返回段内（相对）的切分点，不含 0 和末尾
    private static func subdivide(_ run: [Character]) -> [Int] {
        let str = String(run)
        let ns = str as NSString
        guard ns.length > 1 else { return [] }
        let tokenizer = CFStringTokenizerCreate(kCFAllocatorDefault, str as CFString,
                                                CFRangeMake(0, ns.length),
                                                kCFStringTokenizerUnitWord,
                                                CFLocaleCopyCurrent())
        var cuts = Set<Int>()   // UTF-16 偏移
        var token = CFStringTokenizerAdvanceToNextToken(tokenizer)
        while token.rawValue != 0 {
            let r = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            cuts.insert(r.location)
            cuts.insert(r.location + r.length)
            token = CFStringTokenizerAdvanceToNextToken(tokenizer)
        }
        guard !cuts.isEmpty else { return [] }
        var result: [Int] = []
        var utf16Offset = 0
        for (index, ch) in run.enumerated() {
            if index > 0, cuts.contains(utf16Offset) { result.append(index) }
            utf16Offset += String(ch).utf16.count
        }
        return result
    }

    /// 向左：先跳过空白，再停在前一个词段的开头
    static func previousWordStart(in text: String, from column: Int) -> Int {
        let chars = Array(text)
        var i = max(0, min(column, chars.count))
        while i > 0, classify(chars[i - 1]) == .space { i -= 1 }
        if i == 0 { return 0 }
        let bounds = runBoundaries(of: chars)
        return bounds.last(where: { $0 < i }) ?? 0
    }

    /// 向右：先跳过空白，再停在下一个词段的结尾
    static func nextWordEnd(in text: String, from column: Int) -> Int {
        let chars = Array(text)
        var i = max(0, min(column, chars.count))
        while i < chars.count, classify(chars[i]) == .space { i += 1 }
        if i >= chars.count { return chars.count }
        let bounds = runBoundaries(of: chars)
        return bounds.first(where: { $0 > i }) ?? chars.count
    }

    /// 双击选词：包含光标的非空白词段；光标恰在词尾时取左侧词段
    static func wordRange(in text: String, at column: Int) -> (start: Int, end: Int) {
        let chars = Array(text)
        let col = max(0, min(column, chars.count))
        var k: Int? = nil
        if col < chars.count, classify(chars[col]) != .space { k = col }
        else if col > 0, classify(chars[col - 1]) != .space { k = col - 1 }
        guard let index = k else { return (col, col) }
        let bounds = runBoundaries(of: chars)
        let start = bounds.last(where: { $0 <= index }) ?? 0
        let end = bounds.first(where: { $0 > index }) ?? chars.count
        return (start, end)
    }
}

// MARK: - 文本变换（方案 5.5 P2：作用于选区行或全文）

enum TextTransforms {

    static func sortLines(_ lines: [String], descending: Bool = false) -> [String] {
        let sorted = lines.sorted { a, b in
            a.compare(b, options: [.caseInsensitive, .numeric]) == .orderedAscending
        }
        return descending ? Array(sorted.reversed()) : sorted
    }

    /// 去除重复行，保留首次出现的位置
    static func uniqueLines(_ lines: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for line in lines where seen.insert(line).inserted { result.append(line) }
        return result
    }

    /// 去除空行（含只有空白字符的行）
    static func removeBlankLines(_ lines: [String]) -> [String] {
        lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    static func trimTrailingWhitespace(_ line: String) -> String {
        var end = line.endIndex
        while end > line.startIndex {
            let prev = line.index(before: end)
            if line[prev] == " " || line[prev] == "\t" { end = prev } else { break }
        }
        return String(line[line.startIndex..<end])
    }

    static func uppercased(_ lines: [String]) -> [String] { lines.map { $0.uppercased() } }
    static func lowercased(_ lines: [String]) -> [String] { lines.map { $0.lowercased() } }
    static func capitalized(_ lines: [String]) -> [String] { lines.map { $0.capitalized } }
}

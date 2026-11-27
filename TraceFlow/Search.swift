import Foundation

// MARK: - 公共类型（所有列号均为 Swift Character 偏移，而非 UTF-16）

struct SearchOptions: Equatable {
    var caseSensitive = false
    var wholeWord = false
    var regex = false
    var inSelection = false
    var wrapAround = true
    var multiline = false
    init() {}
}

struct SearchPosition: Hashable, Comparable {
    var line: Int
    var column: Int

    static func < (lhs: SearchPosition, rhs: SearchPosition) -> Bool {
        if lhs.line != rhs.line { return lhs.line < rhs.line }
        return lhs.column < rhs.column
    }
}

/// 半开区间 [start, end)
struct SearchRange: Equatable {
    var start: SearchPosition
    var end: SearchPosition
}

struct SearchMatch: Identifiable, Hashable {
    var start: SearchPosition
    var end: SearchPosition
    var preview: String
    var id: String { "\(start.line):\(start.column)" }
}

struct SearchResult {
    var matches: [SearchMatch]
    var total: Int
    var cancelled: Bool
    var truncated: Bool { total > matches.count }
}

struct RangeEdit: Equatable {
    var start: SearchPosition
    var end: SearchPosition
    var text: String
}

struct RangePlan {
    var edits: [RangeEdit]
    var matchCount: Int
    var cancelled: Bool
}

enum SearchError: LocalizedError, Equatable {
    case invalidRegex(String)

    var errorDescription: String? {
        switch self {
        case .invalidRegex(let message): return message
        }
    }
}

struct SearchMatcher {
    let regex: NSRegularExpression
    let template: String
    let wholeWordIgnored: Bool
    let options: SearchOptions
}

// MARK: - 引擎

enum SearchEngine {

    /// 多行模式允许的最大文件字节数
    static let multilineByteLimit = 50 * 1024 * 1024

    private static let boundOptions: NSRegularExpression.MatchingOptions =
        [.withTransparentBounds, .withoutAnchoringBounds]

    // MARK: Matcher

    static func makeMatcher(query: String, replacement: String, options: SearchOptions) throws -> SearchMatcher {
        var pattern = options.regex ? query : NSRegularExpression.escapedPattern(for: query)
        var ignored = false
        if options.wholeWord {
            if isCJK(query.first) || isCJK(query.last) {
                ignored = true
            } else {
                pattern = "(?<![\\w])(?:" + pattern + ")(?![\\w])"
            }
        }
        var reOptions: NSRegularExpression.Options = []
        if !options.caseSensitive { reOptions.insert(.caseInsensitive) }
        if options.multiline { reOptions.insert(.anchorsMatchLines) }
        let regex: NSRegularExpression
        do {
            regex = try NSRegularExpression(pattern: pattern, options: reOptions)
        } catch {
            throw SearchError.invalidRegex(error.localizedDescription)
        }
        let template = options.regex ? replacement : NSRegularExpression.escapedTemplate(for: replacement)
        return SearchMatcher(regex: regex, template: template, wholeWordIgnored: ignored, options: options)
    }

    private static func isCJK(_ ch: Character?) -> Bool {
        guard let ch = ch, let scalar = ch.unicodeScalars.first else { return false }
        let v = scalar.value
        switch v {
        case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0x20000...0x2A6DF, 0xF900...0xFAFF,
             0x3040...0x309F,
             0x30A0...0x30FF, 0x31F0...0x31FF,
             0xAC00...0xD7AF, 0x1100...0x11FF, 0x3130...0x318F:
            return true
        default:
            return false
        }
    }

    // MARK: Column helpers

    static func charColumn(_ text: String, utf16Offset: Int) -> Int {
        if utf16Offset <= 0 { return 0 }
        let idx = String.Index(utf16Offset: utf16Offset, in: text)
        return text.distance(from: text.startIndex, to: idx)
    }

    static func utf16Offset(_ text: String, column: Int) -> Int {
        if column <= 0 { return 0 }
        guard let idx = text.index(text.startIndex, offsetBy: column, limitedBy: text.endIndex) else {
            return text.utf16.count
        }
        return idx.utf16Offset(in: text)
    }

    static func makePreview(_ text: String) -> String {
        var trimmed = Substring(text)
        while let first = trimmed.first, first == " " || first == "\t" || first.isWhitespace {
            trimmed = trimmed.dropFirst()
        }
        return String(trimmed.prefix(120))
    }

    // MARK: Line-mode helpers

    /// 该行内允许匹配的 UTF-16 范围；nil 表示为空
    private static func lineBounds(range: SearchRange?, line: Int, text: String) -> NSRange? {
        let length = text.utf16.count
        guard let r = range else { return NSRange(location: 0, length: length) }
        var lo = 0
        var hi = length
        if line == r.start.line { lo = utf16Offset(text, column: r.start.column) }
        if line == r.end.line { hi = min(hi, utf16Offset(text, column: r.end.column)) }
        if line < r.start.line || line > r.end.line { return nil }
        if hi < lo { return nil }
        return NSRange(location: lo, length: hi - lo)
    }

    private static func lineMatchRanges(_ matcher: SearchMatcher, text: String, bounds: NSRange) -> [NSRange] {
        if bounds.length == 0 { return [] }
        let found = matcher.regex.matches(in: text, options: boundOptions, range: bounds)
        var out: [NSRange] = []
        for m in found where m.range.length > 0 {
            out.append(m.range)
        }
        return out
    }

    private static func lineRangeLimits(file: LargeFile, range: SearchRange?) -> (Int, Int)? {
        let last = file.lineCount - 1
        if last < 0 { return nil }
        let lo = max(0, range?.start.line ?? 0)
        let hi = min(last, range?.end.line ?? last)
        if lo > hi { return nil }
        return (lo, hi)
    }

    private static func makeLineMatch(line: Int, text: String, nsRange: NSRange) -> SearchMatch {
        let s = charColumn(text, utf16Offset: nsRange.location)
        let e = charColumn(text, utf16Offset: nsRange.location + nsRange.length)
        return SearchMatch(start: SearchPosition(line: line, column: s),
                           end: SearchPosition(line: line, column: e),
                           preview: makePreview(text))
    }

    private static func lineModeMatches(file: LargeFile, matcher: SearchMatcher,
                                        line: Int, range: SearchRange?) -> [SearchMatch] {
        let text = file.lineText(at: line)
        guard let bounds = lineBounds(range: range, line: line, text: text) else { return [] }
        let ranges = lineMatchRanges(matcher, text: text, bounds: bounds)
        return ranges.map { makeLineMatch(line: line, text: text, nsRange: $0) }
    }

    // MARK: Multiline buffer

    private final class DocBuffer {
        let lines: [String]
        let string: String
        let starts: [Int]
        let totalLength: Int

        init(file: LargeFile) {
            var arr: [String] = []
            arr.reserveCapacity(file.lineCount)
            var starts: [Int] = []
            starts.reserveCapacity(file.lineCount)
            var running = 0
            for i in 0..<file.lineCount {
                let t = file.lineText(at: i)
                arr.append(t)
                starts.append(running)
                running += t.utf16.count + 1
            }
            self.lines = arr
            self.starts = starts
            self.string = arr.joined(separator: "\n")
            self.totalLength = max(0, running - 1)
        }

        func offset(of pos: SearchPosition) -> Int {
            if lines.isEmpty { return 0 }
            if pos.line < 0 { return 0 }
            if pos.line >= lines.count { return totalLength }
            return starts[pos.line] + SearchEngine.utf16Offset(lines[pos.line], column: pos.column)
        }

        func position(of offset: Int) -> SearchPosition {
            if lines.isEmpty { return SearchPosition(line: 0, column: 0) }
            var lo = 0
            var hi = starts.count - 1
            while lo < hi {
                let mid = (lo + hi + 1) / 2
                if starts[mid] <= offset { lo = mid } else { hi = mid - 1 }
            }
            let col = SearchEngine.charColumn(lines[lo], utf16Offset: offset - starts[lo])
            return SearchPosition(line: lo, column: col)
        }

        func fullRange() -> NSRange {
            return NSRange(location: 0, length: totalLength)
        }

        func nsRange(for range: SearchRange?) -> NSRange {
            guard let r = range else { return fullRange() }
            let lo = offset(of: r.start)
            let hi = max(lo, offset(of: r.end))
            return NSRange(location: lo, length: hi - lo)
        }

        func match(_ r: NSRange) -> SearchMatch {
            let s = position(of: r.location)
            let e = position(of: r.location + r.length)
            let preview = SearchEngine.makePreview(lines.isEmpty ? "" : lines[s.line])
            return SearchMatch(start: s, end: e, preview: preview)
        }
    }

    private static func enumerate(_ doc: DocBuffer, matcher: SearchMatcher, range: NSRange,
                                  body: (NSTextCheckingResult) -> Bool) {
        if range.length == 0 { return }
        matcher.regex.enumerateMatches(in: doc.string, options: boundOptions, range: range) { result, _, stop in
            guard let m = result, m.range.length > 0 else { return }
            if !body(m) { stop.pointee = true }
        }
    }

    // MARK: findAll

    static func findAll(in file: LargeFile, matcher: SearchMatcher, range: SearchRange? = nil,
                        limit: Int = 5000, shouldCancel: (() -> Bool)? = nil,
                        progress: ((Double) -> Void)? = nil) -> SearchResult {
        var matches: [SearchMatch] = []
        var total = 0

        if matcher.options.multiline {
            if file.byteCount > multilineByteLimit {
                return SearchResult(matches: [], total: 0, cancelled: false)
            }
            if shouldCancel?() == true { return SearchResult(matches: [], total: 0, cancelled: true) }
            let doc = DocBuffer(file: file)
            var cancelled = false
            var counter = 0
            enumerate(doc, matcher: matcher, range: doc.nsRange(for: range)) { m in
                counter += 1
                if counter & 0x3FF == 0, shouldCancel?() == true {
                    cancelled = true
                    return false
                }
                total += 1
                if matches.count < limit {
                    matches.append(doc.match(m.range))
                }
                return true
            }
            progress?(1.0)
            return SearchResult(matches: matches, total: total, cancelled: cancelled)
        }

        guard let (lo, hi) = lineRangeLimits(file: file, range: range) else {
            return SearchResult(matches: [], total: 0, cancelled: false)
        }
        let span = Double(max(1, hi - lo + 1))
        var line = lo
        while line <= hi {
            if (line - lo) & 0x3FFF == 0 {
                if shouldCancel?() == true {
                    return SearchResult(matches: matches, total: total, cancelled: true)
                }
                progress?(Double(line - lo) / span)
            }
            let text = file.lineText(at: line)
            if let bounds = lineBounds(range: range, line: line, text: text) {
                let ranges = lineMatchRanges(matcher, text: text, bounds: bounds)
                for r in ranges {
                    total += 1
                    if matches.count < limit {
                        matches.append(makeLineMatch(line: line, text: text, nsRange: r))
                    }
                }
            }
            line += 1
        }
        progress?(1.0)
        return SearchResult(matches: matches, total: total, cancelled: false)
    }

    // MARK: nextMatch

    static func nextMatch(in file: LargeFile, matcher: SearchMatcher, from: SearchPosition,
                          forward: Bool, range: SearchRange? = nil) -> SearchMatch? {
        if matcher.options.multiline {
            return nextMatchMultiline(file: file, matcher: matcher, from: from, forward: forward, range: range)
        }
        guard let (lo, hi) = lineRangeLimits(file: file, range: range) else { return nil }
        let wrap = matcher.options.wrapAround

        func pick(_ line: Int, filtered: Bool) -> SearchMatch? {
            let list = lineModeMatches(file: file, matcher: matcher, line: line, range: range)
            if forward {
                for m in list where !filtered || m.start >= from { return m }
                return nil
            } else {
                for m in list.reversed() where !filtered || m.start < from { return m }
                return nil
            }
        }

        if forward {
            var line = max(from.line, lo)
            while line <= hi {
                if let m = pick(line, filtered: line == from.line) { return m }
                line += 1
            }
            if wrap {
                line = lo
                let stop = min(from.line, hi)
                while line <= stop {
                    if let m = pick(line, filtered: false) { return m }
                    line += 1
                }
            }
            return nil
        } else {
            var line = min(from.line, hi)
            while line >= lo {
                if let m = pick(line, filtered: line == from.line) { return m }
                line -= 1
            }
            if wrap {
                line = hi
                let stop = max(from.line, lo)
                while line >= stop {
                    if let m = pick(line, filtered: false) { return m }
                    line -= 1
                }
            }
            return nil
        }
    }

    private static func nextMatchMultiline(file: LargeFile, matcher: SearchMatcher, from: SearchPosition,
                                           forward: Bool, range: SearchRange?) -> SearchMatch? {
        if file.byteCount > multilineByteLimit { return nil }
        let doc = DocBuffer(file: file)
        let whole = doc.nsRange(for: range)
        if whole.length == 0 { return nil }
        let fromOffset = doc.offset(of: from)
        let wholeEnd = whole.location + whole.length
        var found: NSRange? = nil

        if forward {
            let startAt = min(max(fromOffset, whole.location), wholeEnd)
            let sub = NSRange(location: startAt, length: wholeEnd - startAt)
            enumerate(doc, matcher: matcher, range: sub) { m in
                found = m.range
                return false
            }
            if found == nil, matcher.options.wrapAround {
                enumerate(doc, matcher: matcher, range: whole) { m in
                    found = m.range
                    return false
                }
            }
        } else {
            enumerate(doc, matcher: matcher, range: whole) { m in
                if m.range.location >= fromOffset { return false }
                found = m.range
                return true
            }
            if found == nil, matcher.options.wrapAround {
                enumerate(doc, matcher: matcher, range: whole) { m in
                    found = m.range
                    return true
                }
            }
        }
        guard let r = found else { return nil }
        return doc.match(r)
    }

    // MARK: replacementEdit

    static func replacementEdit(for match: SearchMatch, in file: LargeFile, matcher: SearchMatcher) -> RangeEdit? {
        let last = file.lineCount - 1
        if last < 0 { return nil }
        if match.start.line < 0 || match.end.line > last || match.start.line > match.end.line { return nil }
        var firstLine = match.start.line
        var lastLine = match.end.line
        if matcher.options.multiline {
            firstLine = max(0, firstLine - 1)
            lastLine = min(last, lastLine + 1)
        }
        var lines: [String] = []
        for i in firstLine...lastLine { lines.append(file.lineText(at: i)) }
        let context = lines.joined(separator: "\n")

        func offset(_ pos: SearchPosition) -> Int {
            var base = 0
            var i = 0
            while i < pos.line - firstLine {
                base += lines[i].utf16.count + 1
                i += 1
            }
            return base + utf16Offset(lines[pos.line - firstLine], column: pos.column)
        }
        let s = offset(match.start)
        let e = offset(match.end)
        if e < s { return nil }
        let span = NSRange(location: s, length: e - s)
        var opts = boundOptions
        opts.insert(.anchored)
        guard let m = matcher.regex.firstMatch(in: context, options: opts, range: span),
              m.range == span else { return nil }
        let text = matcher.regex.replacementString(for: m, in: context, offset: 0, template: matcher.template)
        return RangeEdit(start: match.start, end: match.end, text: text)
    }

    // MARK: Replace plans

    static func planReplaceLines(in file: LargeFile, matcher: SearchMatcher, range: SearchRange? = nil,
                                 shouldCancel: (() -> Bool)? = nil,
                                 progress: ((Double) -> Void)? = nil) -> ReplaceAllPlan {
        guard let (lo, hi) = lineRangeLimits(file: file, range: range) else {
            return ReplaceAllPlan(changes: [], matchCount: 0, error: nil)
        }
        var changes: [ReplaceAllPlan.Change] = []
        var count = 0
        let span = Double(max(1, hi - lo + 1))
        var line = lo
        while line <= hi {
            if (line - lo) & 0x3FFF == 0 {
                if shouldCancel?() == true {
                    return ReplaceAllPlan(changes: [], matchCount: 0, error: nil, cancelled: true)
                }
                progress?(Double(line - lo) / span)
            }
            let before = file.lineText(at: line)
            if let bounds = lineBounds(range: range, line: line, text: before) {
                let found = matcher.regex.matches(in: before, options: boundOptions, range: bounds)
                    .filter { $0.range.length > 0 }
                if !found.isEmpty {
                    let ns = before as NSString
                    var result = ""
                    var pos = 0
                    for m in found {
                        if m.range.location > pos {
                            result += ns.substring(with: NSRange(location: pos, length: m.range.location - pos))
                        }
                        result += matcher.regex.replacementString(for: m, in: before, offset: 0,
                                                                  template: matcher.template)
                        pos = m.range.location + m.range.length
                    }
                    if pos < ns.length {
                        result += ns.substring(with: NSRange(location: pos, length: ns.length - pos))
                    }
                    count += found.count
                    changes.append(ReplaceAllPlan.Change(line: line, before: before, after: result))
                }
            }
            line += 1
        }
        progress?(1.0)
        return ReplaceAllPlan(changes: changes, matchCount: count, error: nil)
    }

    static func planReplaceRanges(in file: LargeFile, matcher: SearchMatcher, range: SearchRange? = nil,
                                  shouldCancel: (() -> Bool)? = nil) -> RangePlan {
        if file.byteCount > multilineByteLimit {
            return RangePlan(edits: [], matchCount: 0, cancelled: false)
        }
        if shouldCancel?() == true { return RangePlan(edits: [], matchCount: 0, cancelled: true) }
        let doc = DocBuffer(file: file)
        var edits: [RangeEdit] = []
        var cancelled = false
        var counter = 0
        enumerate(doc, matcher: matcher, range: doc.nsRange(for: range)) { m in
            counter += 1
            if counter & 0x3FF == 0, shouldCancel?() == true {
                cancelled = true
                return false
            }
            let text = matcher.regex.replacementString(for: m, in: doc.string, offset: 0,
                                                       template: matcher.template)
            edits.append(RangeEdit(start: doc.position(of: m.range.location),
                                   end: doc.position(of: m.range.location + m.range.length),
                                   text: text))
            return true
        }
        if cancelled { return RangePlan(edits: [], matchCount: 0, cancelled: true) }
        return RangePlan(edits: edits, matchCount: edits.count, cancelled: false)
    }
}

// MARK: - 文件夹搜索

struct FolderSearchOptions {
    var includeGlobs: [String] = []
    var excludeDirectories: [String] = [".git", "node_modules", ".build", "DerivedData", ".svn", ".hg"]
    var maxFileBytes: Int = 50 * 1024 * 1024
    init() {}

    static func parseGlobs(_ text: String) -> [String] {
        var separators = CharacterSet.whitespacesAndNewlines
        separators.insert(charactersIn: ",")
        return text.components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

struct FileMatches: Identifiable {
    var url: URL
    var relativePath: String
    var matches: [SearchMatch]
    var total: Int
    var id: String { url.path }
}

enum FileScannerError: LocalizedError {
    case readOnly(String)

    var errorDescription: String? {
        switch self {
        case .readOnly(let name): return "文件无法安全写回（只读或编码未确定）：\(name)"
        }
    }
}

final class FileScanner {
    static let perFileMatchLimit = 200

    private let root: URL
    private let matcher: SearchMatcher
    private let folder: FolderSearchOptions
    private let lock = NSLock()
    private var scannedCount = 0

    init(root: URL, matcher: SearchMatcher, folder: FolderSearchOptions) {
        self.root = root
        self.matcher = matcher
        self.folder = folder
    }

    // MARK: Glob

    static func globMatches(pattern: String, name: String) -> Bool {
        let p = Array(pattern.lowercased())
        let n = Array(name.lowercased())
        var pi = 0
        var ni = 0
        var star = -1
        var mark = 0
        while ni < n.count {
            if pi < p.count, p[pi] == "*" {
                star = pi
                mark = ni
                pi += 1
            } else if pi < p.count, p[pi] == "?" || p[pi] == n[ni] {
                pi += 1
                ni += 1
            } else if star >= 0 {
                pi = star + 1
                mark += 1
                ni = mark
            } else {
                return false
            }
        }
        while pi < p.count, p[pi] == "*" { pi += 1 }
        return pi == p.count
    }

    private func passesGlobs(_ name: String) -> Bool {
        if folder.includeGlobs.isEmpty { return true }
        for g in folder.includeGlobs where FileScanner.globMatches(pattern: g, name: name) { return true }
        return false
    }

    // MARK: Run

    func run(shouldCancel: @escaping () -> Bool,
             onProgress: ((Int) -> Void)?,
             onFile: @escaping (FileMatches) -> Void) -> Int {
        lock.lock()
        scannedCount = 0
        lock.unlock()

        let resolvedRoot = root.resolvingSymlinksInPath()
        let rootPath = resolvedRoot.path
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(
            at: resolvedRoot,
            includingPropertiesForKeys: keys,
            options: [.skipsPackageDescendants]) else {
            return 0
        }

        let queue = DispatchQueue(label: "traceflow.filescanner", qos: .userInitiated, attributes: .concurrent)
        let group = DispatchGroup()
        let semaphore = DispatchSemaphore(value: 4)

        while let item = enumerator.nextObject() {
            guard let url = item as? URL else { continue }
            if shouldCancel() { break }
            let values = try? url.resourceValues(forKeys: Set(keys))
            let name = url.lastPathComponent
            if values?.isSymbolicLink == true {
                continue
            }
            if values?.isDirectory == true {
                if folder.excludeDirectories.contains(name) { enumerator.skipDescendants() }
                continue
            }
            guard values?.isRegularFile == true else { continue }
            if !passesGlobs(name) { continue }
            if let size = values?.fileSize, size > folder.maxFileBytes || size == 0 { continue }

            var relative = url.path
            if relative.hasPrefix(rootPath) {
                relative = String(relative.dropFirst(rootPath.count))
                while relative.hasPrefix("/") { relative.removeFirst() }
            }
            let relativePath = relative

            semaphore.wait()
            group.enter()
            queue.async { [self] in
                defer {
                    semaphore.signal()
                    group.leave()
                }
                if shouldCancel() { return }
                guard let outcome = self.scan(url: url, relativePath: relativePath, shouldCancel: shouldCancel) else {
                    return
                }
                self.lock.lock()
                self.scannedCount += 1
                let n = self.scannedCount
                self.lock.unlock()
                if let fm = outcome { onFile(fm) }
                if n % 8 == 0 { onProgress?(n) }
            }
        }
        group.wait()
        lock.lock()
        let total = scannedCount
        lock.unlock()
        onProgress?(total)
        return total
    }

    /// 返回 nil 表示文件被跳过/取消（不计入扫描数）；.some(nil) 表示已扫描但无匹配
    private func scan(url: URL, relativePath: String, shouldCancel: () -> Bool) -> FileMatches?? {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        if data.isEmpty { return nil }
        if data.count > folder.maxFileBytes { return nil }

        let hasUTF16BOM = data.count >= 2 &&
            ((data[data.startIndex] == 0xFF && data[data.startIndex + 1] == 0xFE) ||
             (data[data.startIndex] == 0xFE && data[data.startIndex + 1] == 0xFF))
        if !hasUTF16BOM {
            let head = data.prefix(8192)
            if head.contains(0) { return nil }
        }

        guard case let .detected(encoding, hasBOM, _) = EncodingDetector.detect(data: data) else { return nil }
        let payload: Data
        if hasBOM {
            payload = data.subdata(in: (data.startIndex + encoding.bomBytes.count)..<data.endIndex)
        } else {
            payload = data
        }
        let text: String
        if encoding == .utf8 {
            text = String(decoding: payload, as: UTF8.self)
        } else if let s = String(data: payload, encoding: encoding.stringEncoding) {
            text = s
        } else {
            return nil
        }

        let lines = text.split(omittingEmptySubsequences: false) { ch in
            ch == "\n" || ch == "\r\n" || ch == "\r"
        }
        var matches: [SearchMatch] = []
        var total = 0
        var index = 0
        for sub in lines {
            if index & 0xFFF == 0, shouldCancel() { return nil }
            let line = String(sub)
            let bounds = NSRange(location: 0, length: line.utf16.count)
            if bounds.length > 0 {
                let found = matcher.regex.matches(in: line, options: [], range: bounds)
                for m in found where m.range.length > 0 {
                    total += 1
                    if matches.count < FileScanner.perFileMatchLimit {
                        let s = SearchEngine.charColumn(line, utf16Offset: m.range.location)
                        let e = SearchEngine.charColumn(line, utf16Offset: m.range.location + m.range.length)
                        matches.append(SearchMatch(start: SearchPosition(line: index, column: s),
                                                   end: SearchPosition(line: index, column: e),
                                                   preview: SearchEngine.makePreview(line)))
                    }
                }
            }
            index += 1
        }
        if total == 0 { return .some(nil) }
        return .some(FileMatches(url: url, relativePath: relativePath, matches: matches, total: total))
    }

    // MARK: Replace

    static func replaceAll(in url: URL, matcher: SearchMatcher) throws -> Int {
        let file = LargeFile(url: url)
        if file.isReadOnlyIncomplete || file.openIssue != nil || file.needsEncodingPrompt {
            throw FileScannerError.readOnly(url.lastPathComponent)
        }
        let plan = SearchEngine.planReplaceLines(in: file, matcher: matcher)
        if plan.changes.isEmpty { return 0 }
        for change in plan.changes {
            file.setLine(change.line, text: change.after)
        }
        try file.save()
        return plan.matchCount
    }
}

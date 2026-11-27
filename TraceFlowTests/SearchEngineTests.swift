import XCTest
@testable import TraceFlow

final class SearchEngineTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("tf-search-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    // MARK: Helpers

    /// 写入不带结尾换行的 LF 文件，行数即 lines.count
    private func makeFile(_ lines: [String], name: String = "doc.txt") throws -> LargeFile {
        let url = tempDir.appendingPathComponent(name)
        try Data(lines.joined(separator: "\n").utf8).write(to: url)
        return LargeFile(url: url)
    }

    private func matcher(_ query: String, replacement: String = "",
                         configure: (inout SearchOptions) -> Void = { _ in }) throws -> SearchMatcher {
        var opts = SearchOptions()
        configure(&opts)
        return try SearchEngine.makeMatcher(query: query, replacement: replacement, options: opts)
    }

    private func pos(_ line: Int, _ column: Int) -> SearchPosition {
        return SearchPosition(line: line, column: column)
    }

    /// 参考实现：按文档逆序把 RangeEdit 应用到行数组
    private func apply(_ edits: [RangeEdit], to original: [String]) -> [String] {
        var lines = original
        for edit in edits.reversed() {
            let prefix = String(lines[edit.start.line].prefix(edit.start.column))
            let suffix = String(lines[edit.end.line].dropFirst(edit.end.column))
            let combined = prefix + edit.text + suffix
            let pieces = combined.components(separatedBy: "\n")
            lines.replaceSubrange(edit.start.line...edit.end.line, with: pieces)
        }
        return lines
    }

    // MARK: makeMatcher

    func testInvalidRegexThrows() {
        var opts = SearchOptions()
        opts.regex = true
        XCTAssertThrowsError(try SearchEngine.makeMatcher(query: "(abc", replacement: "", options: opts)) { error in
            guard case SearchError.invalidRegex = error else {
                XCTFail("expected invalidRegex, got \(error)")
                return
            }
        }
    }

    func testPlainQueryIsLiteral() throws {
        let m = try matcher("a$1\\b", replacement: "x$1\\y")
        let file = try makeFile(["foo a$1\\b bar", "a1b"])
        let result = SearchEngine.findAll(in: file, matcher: m)
        XCTAssertEqual(result.total, 1)
        XCTAssertEqual(result.matches.first?.start, pos(0, 4))
        // 模板是字面量：替换结果保留 $1 与反斜杠
        let plan = SearchEngine.planReplaceLines(in: file, matcher: m)
        XCTAssertEqual(plan.changes.first?.after, "foo x$1\\y bar")
    }

    func testWholeWord() throws {
        let m = try matcher("cat") { $0.wholeWord = true }
        XCTAssertFalse(m.wholeWordIgnored)
        let file = try makeFile(["cat", "concatenate", "a cat.", "cats"])
        let result = SearchEngine.findAll(in: file, matcher: m)
        XCTAssertEqual(result.matches.map { $0.start.line }, [0, 2])
    }

    func testWholeWordIgnoredForCJK() throws {
        let m = try matcher("中文") { $0.wholeWord = true }
        XCTAssertTrue(m.wholeWordIgnored)
        let file = try makeFile(["abc中文def"])
        XCTAssertEqual(SearchEngine.findAll(in: file, matcher: m).total, 1)
    }

    func testCaseSensitivity() throws {
        let file = try makeFile(["Cat cat CAT"])
        let insensitive = try matcher("cat")
        XCTAssertEqual(SearchEngine.findAll(in: file, matcher: insensitive).total, 3)
        let sensitive = try matcher("cat") { $0.caseSensitive = true }
        XCTAssertEqual(SearchEngine.findAll(in: file, matcher: sensitive).total, 1)
    }

    // MARK: findAll

    func testCharacterColumnsNotUTF16() throws {
        let file = try makeFile(["\u{1F600}\u{1F600} cat end"])
        let result = SearchEngine.findAll(in: file, matcher: try matcher("cat"))
        XCTAssertEqual(result.matches.count, 1)
        XCTAssertEqual(result.matches[0].start, pos(0, 3))
        XCTAssertEqual(result.matches[0].end, pos(0, 6))
    }

    func testLimitTruncationStillCountsTotal() throws {
        let file = try makeFile(Array(repeating: "cat cat", count: 10))
        let result = SearchEngine.findAll(in: file, matcher: try matcher("cat"), limit: 5)
        XCTAssertEqual(result.matches.count, 5)
        XCTAssertEqual(result.total, 20)
        XCTAssertTrue(result.truncated)
        XCTAssertFalse(result.cancelled)
    }

    func testRangeRestriction() throws {
        let file = try makeFile(["cat cat", "cat cat", "cat cat"])
        let range = SearchRange(start: pos(0, 4), end: pos(2, 3))
        let result = SearchEngine.findAll(in: file, matcher: try matcher("cat"), range: range)
        XCTAssertEqual(result.matches.map { $0.start }, [pos(0, 4), pos(1, 0), pos(1, 4), pos(2, 0)])
    }

    func testCancel() throws {
        let file = try makeFile(Array(repeating: "cat", count: 20))
        let result = SearchEngine.findAll(in: file, matcher: try matcher("cat"), shouldCancel: { true })
        XCTAssertTrue(result.cancelled)
    }

    // MARK: nextMatch

    func testNextMatchForwardBackwardWrap() throws {
        let file = try makeFile(["cat one", "two", "cat three"])
        let m = try matcher("cat")
        XCTAssertEqual(SearchEngine.nextMatch(in: file, matcher: m, from: pos(0, 0), forward: true)?.start, pos(0, 0))
        XCTAssertEqual(SearchEngine.nextMatch(in: file, matcher: m, from: pos(0, 1), forward: true)?.start, pos(2, 0))
        XCTAssertEqual(SearchEngine.nextMatch(in: file, matcher: m, from: pos(2, 1), forward: true)?.start, pos(0, 0))
        XCTAssertEqual(SearchEngine.nextMatch(in: file, matcher: m, from: pos(2, 0), forward: false)?.start, pos(0, 0))
        XCTAssertEqual(SearchEngine.nextMatch(in: file, matcher: m, from: pos(0, 0), forward: false)?.start, pos(2, 0))
    }

    func testNextMatchWithoutWrapReturnsNil() throws {
        let file = try makeFile(["cat one", "two", "cat three"])
        let m = try matcher("cat") { $0.wrapAround = false }
        XCTAssertNil(SearchEngine.nextMatch(in: file, matcher: m, from: pos(2, 1), forward: true))
        XCTAssertNil(SearchEngine.nextMatch(in: file, matcher: m, from: pos(0, 0), forward: false))
        XCTAssertEqual(SearchEngine.nextMatch(in: file, matcher: m, from: pos(0, 1), forward: true)?.start, pos(2, 0))
    }

    func testNextMatchNoMatchAtAll() throws {
        let file = try makeFile(["alpha", "beta"])
        XCTAssertNil(SearchEngine.nextMatch(in: file, matcher: try matcher("zzz"), from: pos(0, 0), forward: true))
    }

    func testNextMatchMultiline() throws {
        let file = try makeFile(["a", "foo", "bar", "x", "foo", "bar"])
        let m = try matcher("foo\\nbar") { $0.regex = true; $0.multiline = true }
        let first = SearchEngine.nextMatch(in: file, matcher: m, from: pos(0, 0), forward: true)
        XCTAssertEqual(first?.start, pos(1, 0))
        XCTAssertEqual(first?.end, pos(2, 3))
        XCTAssertEqual(SearchEngine.nextMatch(in: file, matcher: m, from: pos(1, 1), forward: true)?.start, pos(4, 0))
        XCTAssertEqual(SearchEngine.nextMatch(in: file, matcher: m, from: pos(4, 0), forward: false)?.start, pos(1, 0))
        XCTAssertEqual(SearchEngine.nextMatch(in: file, matcher: m, from: pos(5, 3), forward: true)?.start, pos(1, 0))
    }

    // MARK: multiline

    func testMultilineMatchAcrossLines() throws {
        let file = try makeFile(["x foo", "bar y"])
        let m = try matcher("foo\\nbar") { $0.regex = true; $0.multiline = true }
        let result = SearchEngine.findAll(in: file, matcher: m)
        XCTAssertEqual(result.total, 1)
        XCTAssertEqual(result.matches[0].start, pos(0, 2))
        XCTAssertEqual(result.matches[0].end, pos(1, 3))
    }

    func testMultilineRemoveBlankLines() throws {
        let original = ["a", "", "", "b", "  ", "c", ""]
        let file = try makeFile(original)
        let m = try matcher("^\\s*\\n") { $0.regex = true; $0.multiline = true }
        let plan = SearchEngine.planReplaceRanges(in: file, matcher: m)
        XCTAssertFalse(plan.cancelled)
        XCTAssertEqual(plan.matchCount, plan.edits.count)
        XCTAssertEqual(apply(plan.edits, to: original), ["a", "b", "c", ""])
    }

    func testMultilineReplaceAcrossLines() throws {
        let original = ["x foo", "bar y"]
        let file = try makeFile(original)
        let m = try matcher("foo\\nbar", replacement: "X") { $0.regex = true; $0.multiline = true }
        let plan = SearchEngine.planReplaceRanges(in: file, matcher: m)
        XCTAssertEqual(apply(plan.edits, to: original), ["x X y"])
    }

    // MARK: planReplaceLines

    func testPlanReplaceLinesPlainLiteral() throws {
        let file = try makeFile(["a cat b", "none"])
        let m = try matcher("cat", replacement: "$1\\n")
        let plan = SearchEngine.planReplaceLines(in: file, matcher: m)
        XCTAssertEqual(plan.matchCount, 1)
        XCTAssertEqual(plan.changes.count, 1)
        XCTAssertEqual(plan.changes[0].line, 0)
        XCTAssertEqual(plan.changes[0].after, "a $1\\n b")
    }

    func testPlanReplaceLinesRegexGroups() throws {
        let file = try makeFile(["bob@x.com"])
        let m = try matcher("(\\w+)@", replacement: "$1 at ") { $0.regex = true }
        let plan = SearchEngine.planReplaceLines(in: file, matcher: m)
        XCTAssertEqual(plan.changes.first?.after, "bob at x.com")
    }

    func testPlanReplaceLinesRange() throws {
        let file = try makeFile(["cat cat", "cat cat", "cat cat"])
        let m = try matcher("cat", replacement: "dog")
        let range = SearchRange(start: pos(0, 4), end: pos(2, 3))
        let plan = SearchEngine.planReplaceLines(in: file, matcher: m, range: range)
        XCTAssertEqual(plan.matchCount, 4)
        let afterByLine = Dictionary(uniqueKeysWithValues: plan.changes.map { ($0.line, $0.after) })
        XCTAssertEqual(afterByLine[0], "cat dog")
        XCTAssertEqual(afterByLine[1], "dog dog")
        XCTAssertEqual(afterByLine[2], "dog cat")
    }

    // MARK: replacementEdit

    func testReplacementEditCaptureGroups() throws {
        let file = try makeFile(["mail bob@example.com now"])
        let m = try matcher("(\\w+)@(\\w+)", replacement: "$2:$1") { $0.regex = true }
        let found = SearchEngine.findAll(in: file, matcher: m)
        XCTAssertEqual(found.matches.count, 1)
        let edit = SearchEngine.replacementEdit(for: found.matches[0], in: file, matcher: m)
        XCTAssertEqual(edit?.text, "example:bob")
        XCTAssertEqual(edit?.start, found.matches[0].start)
        XCTAssertEqual(edit?.end, found.matches[0].end)
    }

    func testReplacementEditStaleMatchReturnsNil() throws {
        let file = try makeFile(["hello"])
        let m = try matcher("cat")
        let stale = SearchMatch(start: pos(0, 0), end: pos(0, 3), preview: "")
        XCTAssertNil(SearchEngine.replacementEdit(for: stale, in: file, matcher: m))
    }

    // MARK: FileScanner

    private func buildTree() throws -> URL {
        let root = tempDir.appendingPathComponent("tree")
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("node_modules"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try Data("let cat = 1\n".utf8).write(to: root.appendingPathComponent("a.swift"))
        try Data("cat\ncat\n".utf8).write(to: root.appendingPathComponent("sub/b.md"))
        try Data([0x63, 0x61, 0x74, 0x00, 0x63, 0x61, 0x74]).write(to: root.appendingPathComponent("bin.dat"))
        try Data("cat\n".utf8).write(to: root.appendingPathComponent(".git/x.txt"))
        try Data("cat\n".utf8).write(to: root.appendingPathComponent("node_modules/y.js"))
        let gbk = "中文测试 cat\r\n".data(using: TextEncoding.gb18030.stringEncoding)!
        try gbk.write(to: root.appendingPathComponent("gbk.txt"))
        var u16 = Data([0xFF, 0xFE])
        u16.append("cat 你好\r\n".data(using: .utf16LittleEndian)!)
        try u16.write(to: root.appendingPathComponent("utf16.txt"))
        return root
    }

    private func scan(root: URL, folder: FolderSearchOptions,
                      cancel: @escaping () -> Bool = { false }) throws -> (files: [FileMatches], scanned: Int) {
        let scanner = FileScanner(root: root, matcher: try matcher("cat"), folder: folder)
        let lock = NSLock()
        var found: [FileMatches] = []
        let scanned = scanner.run(shouldCancel: cancel, onProgress: nil) { fm in
            lock.lock()
            found.append(fm)
            lock.unlock()
        }
        lock.lock()
        defer { lock.unlock() }
        return (found, scanned)
    }

    func testScannerFindsExpectedFiles() throws {
        let root = try buildTree()
        let out = try scan(root: root, folder: FolderSearchOptions())
        let names = Set(out.files.map { ($0.relativePath as NSString).lastPathComponent })
        XCTAssertEqual(names, ["a.swift", "b.md", "gbk.txt", "utf16.txt"])
        let b = out.files.first { $0.relativePath.hasSuffix("b.md") }
        XCTAssertEqual(b?.total, 2)
        XCTAssertEqual(b?.relativePath, "sub/b.md")
        XCTAssertEqual(out.scanned, 4)
    }

    func testScannerGlobFilter() throws {
        let root = try buildTree()
        var folder = FolderSearchOptions()
        folder.includeGlobs = FolderSearchOptions.parseGlobs("*.swift, *.MD")
        let out = try scan(root: root, folder: folder)
        let names = Set(out.files.map { ($0.relativePath as NSString).lastPathComponent })
        XCTAssertEqual(names, ["a.swift", "b.md"])
    }

    func testParseGlobs() {
        XCTAssertEqual(FolderSearchOptions.parseGlobs("*.swift,  *.md  a?.txt,,"), ["*.swift", "*.md", "a?.txt"])
        XCTAssertEqual(FolderSearchOptions.parseGlobs("   "), [])
    }

    func testScannerCancel() throws {
        let root = try buildTree()
        let out = try scan(root: root, folder: FolderSearchOptions(), cancel: { true })
        XCTAssertTrue(out.files.isEmpty)
    }

    func testScannerReplaceAllPreservesCRLFAndGBK() throws {
        let gbk = TextEncoding.gb18030.stringEncoding
        let url = tempDir.appendingPathComponent("replace-gbk.txt")
        try "你好 cat\r\n第二行 cat cat\r\n".data(using: gbk)!.write(to: url)
        let m = try matcher("cat", replacement: "dog")
        let count = try FileScanner.replaceAll(in: url, matcher: m)
        XCTAssertEqual(count, 3)
        let saved = try Data(contentsOf: url)
        let expected = "你好 dog\r\n第二行 dog dog\r\n".data(using: gbk)!
        XCTAssertEqual(saved, expected)
    }
}

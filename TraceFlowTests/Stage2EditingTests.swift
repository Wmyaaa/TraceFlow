import XCTest
@testable import TraceFlow

/// 阶段 2：选区模型、缩进 / 注释、撤销合并、行操作、自动配对、括号匹配、文本变换、查找集成
final class Stage2EditingTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("tf-s2-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func make(_ name: String, _ content: String) throws -> EditorSession {
        let url = tempDir.appendingPathComponent(name)
        try Data(content.utf8).write(to: url)
        return EditorSession(url: url, store: nil)
    }

    private func lines(_ s: EditorSession) -> [String] {
        (0..<s.file.lineCount).map { s.file.lineText(at: $0) }
    }

    private func pos(_ l: Int, _ c: Int) -> CursorPosition { CursorPosition(line: l, column: c) }

    // MARK: 选区模型

    func testOverlappingSelectionsAreMerged() throws {
        let s = try make("a.txt", "hello world\nsecond\n")
        s.setSelections([
            Selection(anchor: pos(0, 0), head: pos(0, 5)),
            Selection(anchor: pos(0, 3), head: pos(0, 8)),
        ])
        XCTAssertEqual(s.selections.count, 1)
        XCTAssertEqual(s.selections[0].start, pos(0, 0))
        XCTAssertEqual(s.selections[0].end, pos(0, 8))
    }

    func testMultiCursorInsertAtEachCaret() throws {
        let s = try make("a.txt", "aa\nbb\ncc\n")
        s.setSelections([Selection(caret: pos(0, 0)), Selection(caret: pos(1, 0)), Selection(caret: pos(2, 0))])
        s.insert("> ")
        XCTAssertEqual(Array(lines(s).prefix(3)), ["> aa", "> bb", "> cc"])
        s.undo()
        XCTAssertEqual(Array(lines(s).prefix(3)), ["aa", "bb", "cc"])
    }

    // MARK: 缩进 / 注释

    func testIndentAndOutdentSelectedLines() throws {
        let s = try make("a.txt", "one\ntwo\nthree\n")
        s.indentStyle = IndentStyle(useSpaces: true, width: 2)
        s.setSelections([Selection(anchor: pos(0, 0), head: pos(1, 2))])
        s.indent()
        XCTAssertEqual(Array(lines(s).prefix(3)), ["  one", "  two", "three"])
        s.outdent()
        XCTAssertEqual(Array(lines(s).prefix(3)), ["one", "two", "three"])
    }

    func testTabIndentStyle() throws {
        let s = try make("a.txt", "x\n")
        s.indentStyle = IndentStyle(useSpaces: false, width: 4)
        s.setCaret(pos(0, 0))
        s.indent()
        XCTAssertEqual(s.file.lineText(at: 0), "\tx")
    }

    func testDetectIndentStyle() {
        XCTAssertEqual(IndentStyle.detect(lines: ["a", "  b", "    c", "  d"]), IndentStyle(useSpaces: true, width: 2))
        XCTAssertEqual(IndentStyle.detect(lines: ["a", "\tb", "\t\tc"]), IndentStyle(useSpaces: false, width: 4))
        XCTAssertEqual(IndentStyle.detect(lines: ["a", "b"]), IndentStyle.default)
    }

    func testToggleCommentSwiftAddsAndRemoves() throws {
        let s = try make("a.swift", "let a = 1\n  let b = 2\n")
        s.setSelections([Selection(anchor: pos(0, 0), head: pos(1, 3))])
        s.toggleComment()
        XCTAssertTrue(s.file.lineText(at: 0).hasPrefix("//"))
        XCTAssertTrue(s.file.lineText(at: 1).contains("//"))
        s.toggleComment()
        XCTAssertEqual(Array(lines(s).prefix(2)), ["let a = 1", "  let b = 2"])
    }

    func testCommentSyntaxTable() {
        XCTAssertEqual(LanguageTable.comment(forExtension: "py")?.line, "#")
        XCTAssertEqual(LanguageTable.comment(forExtension: "sql")?.line, "--")
        XCTAssertEqual(LanguageTable.comment(forExtension: "html")?.blockStart, "<!--")
        XCTAssertNil(LanguageTable.comment(forExtension: "txt"))
    }

    // MARK: 词移动

    func testWordBoundaries() {
        XCTAssertEqual(TextBoundaries.previousWordStart(in: "foo bar_baz", from: 11), 4)
        XCTAssertEqual(TextBoundaries.previousWordStart(in: "foo bar", from: 4), 0)
        XCTAssertEqual(TextBoundaries.nextWordEnd(in: "foo bar", from: 0), 3)
        XCTAssertEqual(TextBoundaries.nextWordEnd(in: "foo bar", from: 3), 7)
        let r = TextBoundaries.wordRange(in: "foo.bar", at: 5)
        XCTAssertEqual(r.start, 4)
        XCTAssertEqual(r.end, 7)
    }

    func testMoveWordWithSession() throws {
        let s = try make("a.txt", "alpha beta\n")
        s.setCaret(pos(0, 0))
        s.moveWord(left: false)
        XCTAssertEqual(s.cursors.first, pos(0, 5))
        s.moveWord(left: false, extend: true)
        XCTAssertEqual(s.selections[0].start, pos(0, 5))
        XCTAssertEqual(s.selections[0].end, pos(0, 10))
    }

    // MARK: 撤销合并

    func testTypingCoalescesIntoOneUndo() throws {
        let s = try make("a.txt", "\n")
        s.setCaret(pos(0, 0))
        s.insert("a"); s.insert("b"); s.insert("c")
        XCTAssertEqual(s.file.lineText(at: 0), "abc")
        s.undo()
        XCTAssertEqual(s.file.lineText(at: 0), "")
    }

    func testCaretMoveBreaksCoalescing() throws {
        let s = try make("a.txt", "\n")
        s.setCaret(pos(0, 0))
        s.insert("a")
        s.setCaret(pos(0, 1))
        s.insert("b")
        XCTAssertEqual(s.file.lineText(at: 0), "ab")
        s.undo()
        XCTAssertEqual(s.file.lineText(at: 0), "a")
    }

    func testPasteNeverCoalesces() throws {
        let s = try make("a.txt", "\n")
        s.setCaret(pos(0, 0))
        s.insert("a")
        s.insert("xyz", kind: .paste)
        s.undo()
        XCTAssertEqual(s.file.lineText(at: 0), "a")
    }

    func testSavedPointIsNotMergedInto() throws {
        let s = try make("a.txt", "\n")
        s.setCaret(pos(0, 0))
        s.insert("a")
        s.save()
        XCTAssertFalse(s.isDirty)
        s.insert("b")
        XCTAssertTrue(s.isDirty)
        s.undo()
        XCTAssertEqual(s.file.lineText(at: 0), "a")
        XCTAssertFalse(s.isDirty, "撤销回保存点后应恢复干净状态")
    }

    // MARK: 行操作

    func testDuplicateLine() throws {
        let s = try make("a.txt", "one\ntwo\n")
        s.setCaret(pos(0, 1))
        s.duplicateLine()
        XCTAssertEqual(Array(lines(s).prefix(3)), ["one", "one", "two"])
    }

    func testDeleteLines() throws {
        let s = try make("a.txt", "one\ntwo\nthree\n")
        s.setCaret(pos(1, 0))
        s.deleteLines()
        XCTAssertEqual(Array(lines(s).prefix(2)), ["one", "three"])
        s.undo()
        XCTAssertEqual(Array(lines(s).prefix(3)), ["one", "two", "three"])
    }

    func testMoveLineUpAndDown() throws {
        let s = try make("a.txt", "one\ntwo\nthree\n")
        s.setCaret(pos(1, 0))
        s.moveLineUp()
        XCTAssertEqual(Array(lines(s).prefix(3)), ["two", "one", "three"])
        s.moveLineDown()
        XCTAssertEqual(Array(lines(s).prefix(3)), ["one", "two", "three"])
    }

    func testJoinLine() throws {
        let s = try make("a.txt", "one\n  two\n")
        s.setCaret(pos(0, 0))
        s.joinLine()
        XCTAssertEqual(s.file.lineText(at: 0), "one two")
    }

    func testTrimTrailingWhitespace() throws {
        let s = try make("a.txt", "a  \nb\t\nc\n")
        s.trimTrailingWhitespace()
        XCTAssertEqual(Array(lines(s).prefix(3)), ["a", "b", "c"])
        s.undo()
        XCTAssertEqual(s.file.lineText(at: 0), "a  ")
    }

    // MARK: 自动配对 / 括号匹配

    func testAutoPairInsertsAndSkipsClosing() throws {
        let s = try make("a.swift", "\n")
        s.setCaret(pos(0, 0))
        s.insert("(")
        XCTAssertEqual(s.file.lineText(at: 0), "()")
        XCTAssertEqual(s.cursors.first, pos(0, 1))
        s.insert(")")
        XCTAssertEqual(s.file.lineText(at: 0), "()")
        XCTAssertEqual(s.cursors.first, pos(0, 2))
    }

    func testAutoPairWrapsSelection() throws {
        let s = try make("a.swift", "abc\n")
        s.setSelections([Selection(anchor: pos(0, 0), head: pos(0, 3))])
        s.insert("[")
        XCTAssertEqual(s.file.lineText(at: 0), "[abc]")
    }

    func testSingleQuoteNotPairedInPlainText() throws {
        let s = try make("a.txt", "\n")
        s.setCaret(pos(0, 0))
        s.insert("'")
        XCTAssertEqual(s.file.lineText(at: 0), "'")
    }

    func testBracketMatch() throws {
        let s = try make("a.swift", "f(a[1], {\n  x\n})\n")
        s.setCaret(pos(0, 2))               // 光标紧贴 "(" 之后
        s.refreshBracketMatch()
        XCTAssertEqual(s.bracketMatch?.first, pos(0, 1))
        XCTAssertEqual(s.bracketMatch?.second, pos(2, 1))
    }

    func testUnmatchedBracketIsFlagged() throws {
        let s = try make("a.swift", "f(a\n")
        s.setCaret(pos(0, 2))
        s.refreshBracketMatch()
        XCTAssertNotNil(s.bracketMatch)
        XCTAssertNil(s.bracketMatch?.second)
    }

    // MARK: 文本变换

    func testTextTransforms() {
        XCTAssertEqual(TextTransforms.sortLines(["b", "a10", "a2"]), ["a2", "a10", "b"])
        XCTAssertEqual(TextTransforms.sortLines(["a", "b"], descending: true), ["b", "a"])
        XCTAssertEqual(TextTransforms.uniqueLines(["a", "b", "a"]), ["a", "b"])
        XCTAssertEqual(TextTransforms.removeBlankLines(["a", "", "  ", "b"]), ["a", "b"])
        XCTAssertEqual(TextTransforms.trimTrailingWhitespace("x \t"), "x")
    }

    // MARK: 查找集成

    func testFindNextSelectsMatchAndWraps() throws {
        let s = try make("a.txt", "foo bar\nbaz foo\n")
        s.query = "foo"
        s.setCaret(pos(0, 0))
        s.findNext()
        XCTAssertEqual(s.selections[0].start, pos(0, 0))
        s.findNext()
        XCTAssertEqual(s.selections[0].start, pos(1, 4))
        s.findNext()   // 默认循环
        XCTAssertEqual(s.selections[0].start, pos(0, 0))
        s.findNext(forward: false)
        XCTAssertEqual(s.selections[0].start, pos(1, 4))
    }

    func testReplaceCurrentThenAdvances() throws {
        let s = try make("a.txt", "foo foo\n")
        s.query = "foo"
        s.replacement = "X"
        s.setCaret(pos(0, 0))
        s.findNext()                 // 选中第一个 foo
        s.replaceCurrent()           // 替换并跳到下一个
        XCTAssertEqual(s.file.lineText(at: 0), "X foo")
        XCTAssertEqual(s.selections[0].start, pos(0, 2))
        s.undo()
        XCTAssertEqual(s.file.lineText(at: 0), "foo foo")
    }

    func testReplaceAllInSelectionOnly() throws {
        let s = try make("a.txt", "a a\na a\na a\n")
        s.query = "a"
        s.replacement = "b"
        s.setSelections([Selection(anchor: pos(1, 0), head: pos(1, 3))])
        s.setSearchInSelection(true)
        s.replaceAllSynchronously()
        XCTAssertEqual(Array(lines(s).prefix(3)), ["a a", "b b", "a a"])
    }

    func testCaseSensitiveAndWholeWordOptions() throws {
        let s = try make("a.txt", "Foo foo foobar\n")
        s.query = "foo"
        s.replacement = "X"
        s.searchOptions.caseSensitive = true
        s.searchOptions.wholeWord = true
        s.replaceAllSynchronously()
        XCTAssertEqual(s.file.lineText(at: 0), "Foo X foobar")
    }

    func testMultilineReplaceAll() throws {
        let s = try make("a.txt", "a\nb\nc\n")
        s.query = "a\\nb"
        s.replacement = "AB"
        s.searchOptions.regex = true
        s.searchOptions.multiline = true
        s.replaceAllSynchronously()
        XCTAssertEqual(Array(lines(s).prefix(2)), ["AB", "c"])
        s.undo()
        XCTAssertEqual(Array(lines(s).prefix(3)), ["a", "b", "c"])
    }

    func testInvalidRegexReportsErrorAndKeepsText() throws {
        let s = try make("a.txt", "abc\n")
        s.query = "("
        s.searchOptions.regex = true
        s.replaceAllSynchronously()
        XCTAssertNotNil(s.searchError)
        XCTAssertFalse(s.isDirty)
    }
}

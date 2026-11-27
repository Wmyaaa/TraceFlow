import XCTest
@testable import TraceFlow

final class HighlightTests: XCTestCase {

    // MARK: helpers

    private func spec(_ id: String) -> LanguageSpec {
        return LanguageRegistry.spec(id: id)!
    }

    private func tokenizer(_ id: String) -> LineTokenizer {
        return LineTokenizer(spec: spec(id))
    }

    private func text(_ line: String, _ token: HighlightToken) -> String {
        return (line as NSString).substring(with: token.range)
    }

    private func kinds(_ tokens: [HighlightToken], _ kind: TokenKind) -> [HighlightToken] {
        return tokens.filter { $0.kind == kind }
    }

    // MARK: 块注释

    func testBlockCommentSpanningManyLinesAndJump() {
        var lines: [String] = []
        lines.append("/* start")
        for _ in 0..<198 { lines.append("middle if else") }
        lines.append("end */ let x = 1")
        for _ in 0..<1000 { lines.append("let y = 2") }

        let hs = HighlightState(spec: spec("swift"), interval: 500)
        let provider: (Int) -> String = { lines[$0] }

        XCTAssertEqual(hs.startState(forLine: 150, lineProvider: provider), .blockComment)
        let t150 = hs.tokens(forLine: 150, text: lines[150], lineProvider: provider)
        XCTAssertEqual(t150.count, 1)
        XCTAssertEqual(t150[0].kind, .comment)
        XCTAssertEqual(t150[0].range, NSRange(location: 0, length: (lines[150] as NSString).length))

        let t199 = hs.tokens(forLine: 199, text: lines[199], lineProvider: provider)
        XCTAssertEqual(t199[0].kind, .comment)
        XCTAssertEqual(text(lines[199], t199[0]), "end */")
        XCTAssertEqual(kinds(t199, .keyword).count, 1)
        XCTAssertEqual(kinds(t199, .number).count, 1)

        XCTAssertEqual(hs.startState(forLine: 200, lineProvider: provider), .normal)
        XCTAssertEqual(hs.startState(forLine: 1100, lineProvider: provider), .normal)
    }

    func testInvalidateAfterInsertingCommentOpener() {
        var lines: [String] = []
        for _ in 0..<1200 { lines.append("let x = 1") }
        let hs = HighlightState(spec: spec("swift"))
        XCTAssertEqual(hs.interval, 500)

        XCTAssertEqual(hs.startState(forLine: 600, lineProvider: { lines[$0] }), .normal)

        lines[3] = "/* open"
        hs.invalidate(fromLine: 3)
        XCTAssertEqual(hs.startState(forLine: 600, lineProvider: { lines[$0] }), .blockComment)
        XCTAssertEqual(hs.startState(forLine: 1100, lineProvider: { lines[$0] }), .blockComment)

        lines[3] = "let x = 1"
        hs.invalidate(fromLine: 3)
        XCTAssertEqual(hs.startState(forLine: 1100, lineProvider: { lines[$0] }), .normal)
    }

    func testCheckpointResultMatchesSequentialComputation() {
        var lines: [String] = []
        for i in 0..<1300 {
            if i == 100 { lines.append("/*") }
            else if i == 700 { lines.append("*/") }
            else { lines.append("x") }
        }
        let hs = HighlightState(spec: spec("c"), interval: 100)
        XCTAssertEqual(hs.startState(forLine: 1299, lineProvider: { lines[$0] }), .normal)
        XCTAssertEqual(hs.startState(forLine: 500, lineProvider: { lines[$0] }), .blockComment)
    }

    // MARK: 多行字符串

    func testPythonTripleQuote() {
        let tk = tokenizer("python")
        let r0 = tk.tokenize("x = \"\"\"doc", startState: .normal)
        XCTAssertEqual(r0.endState, .multilineString(delimiter: "\"\"\""))
        XCTAssertEqual(kinds(r0.tokens, .string).count, 1)

        let line1 = "if inside return"
        let r1 = tk.tokenize(line1, startState: r0.endState)
        XCTAssertEqual(r1.endState, .multilineString(delimiter: "\"\"\""))
        XCTAssertEqual(r1.tokens.count, 1)
        XCTAssertEqual(r1.tokens[0].kind, .string)

        let line2 = "end\"\"\" + y"
        let r2 = tk.tokenize(line2, startState: r1.endState)
        XCTAssertEqual(r2.endState, .normal)
        XCTAssertEqual(text(line2, r2.tokens[0]), "end\"\"\"")
    }

    func testJavaScriptBacktick() {
        let tk = tokenizer("javascript")
        let r0 = tk.tokenize("const a = `one", startState: .normal)
        XCTAssertEqual(r0.endState, .multilineString(delimiter: "`"))
        XCTAssertEqual(kinds(r0.tokens, .keyword).count, 1)

        let r1 = tk.tokenize("if two ${x}", startState: r0.endState)
        XCTAssertEqual(r1.endState, .multilineString(delimiter: "`"))
        XCTAssertEqual(kinds(r1.tokens, .keyword).count, 0)

        let r2 = tk.tokenize("three` + 1", startState: r1.endState)
        XCTAssertEqual(r2.endState, .normal)
        XCTAssertEqual(kinds(r2.tokens, .string).count, 1)
        XCTAssertEqual(kinds(r2.tokens, .number).count, 1)
    }

    func testSingleLineStringEndsAtEndOfLine() {
        let tk = tokenizer("swift")
        let r = tk.tokenize("let s = \"unterminated", startState: .normal)
        XCTAssertEqual(r.endState, .normal)
        XCTAssertEqual(kinds(r.tokens, .string).count, 1)
    }

    func testEscapedQuoteDoesNotEndString() {
        let tk = tokenizer("swift")
        let line = "let s = \"a\\\"b\" let"
        let r = tk.tokenize(line, startState: .normal)
        let strings = kinds(r.tokens, .string)
        XCTAssertEqual(strings.count, 1)
        XCTAssertEqual(text(line, strings[0]), "\"a\\\"b\"")
        XCTAssertEqual(kinds(r.tokens, .keyword).count, 2)
    }

    // MARK: Markdown

    func testMarkdownFence() {
        let tk = tokenizer("markdown")
        let r0 = tk.tokenize("```swift", startState: .normal)
        XCTAssertEqual(r0.endState, .fencedCode(language: "swift"))
        XCTAssertEqual(r0.tokens.count, 1)
        XCTAssertEqual(r0.tokens[0].kind, .code)

        let r1 = tk.tokenize("# not a heading", startState: r0.endState)
        XCTAssertEqual(r1.endState, .fencedCode(language: "swift"))
        XCTAssertEqual(r1.tokens.count, 1)
        XCTAssertEqual(r1.tokens[0].kind, .code)

        let r2 = tk.tokenize("```", startState: r1.endState)
        XCTAssertEqual(r2.endState, .normal)

        let r3 = tk.tokenize("# Title", startState: r2.endState)
        XCTAssertEqual(r3.tokens.count, 1)
        XCTAssertEqual(r3.tokens[0].kind, .heading)
    }

    func testMarkdownInline() {
        let tk = tokenizer("markdown")
        let line = "a `c` **b** *e* * no"
        let r = tk.tokenize(line, startState: .normal)
        XCTAssertEqual(r.endState, .normal)
        XCTAssertEqual(r.tokens.count, 3)
        XCTAssertEqual(text(line, r.tokens[0]), "`c`")
        XCTAssertEqual(r.tokens[0].kind, .code)
        XCTAssertEqual(text(line, r.tokens[1]), "**b**")
        XCTAssertEqual(r.tokens[1].kind, .emphasis)
        XCTAssertEqual(text(line, r.tokens[2]), "*e*")
        XCTAssertEqual(r.tokens[2].kind, .emphasis)
    }

    // MARK: 关键字 / 函数

    func testKeywordNotHighlightedInsideStringOrComment() {
        let tk = tokenizer("swift")
        let line = "let s = \"if else return\" // for while"
        let r = tk.tokenize(line, startState: .normal)
        let kws = kinds(r.tokens, .keyword)
        XCTAssertEqual(kws.count, 1)
        XCTAssertEqual(text(line, kws[0]), "let")
        XCTAssertEqual(kinds(r.tokens, .string).count, 1)
        XCTAssertEqual(kinds(r.tokens, .comment).count, 1)
    }

    func testKeywordWordBoundaryAndFunction() {
        let tk = tokenizer("swift")
        let line = "letter foo(1.5) in"
        let r = tk.tokenize(line, startState: .normal)
        XCTAssertEqual(kinds(r.tokens, .keyword).count, 1)
        XCTAssertEqual(text(line, kinds(r.tokens, .keyword)[0]), "in")
        let fns = kinds(r.tokens, .function)
        XCTAssertEqual(fns.count, 1)
        XCTAssertEqual(text(line, fns[0]), "foo")
        XCTAssertEqual(text(line, kinds(r.tokens, .number)[0]), "1.5")
    }

    func testSQLKeywordsCaseInsensitive() {
        let tk = tokenizer("sql")
        let r = tk.tokenize("SELECT a FROM t -- note", startState: .normal)
        XCTAssertEqual(kinds(r.tokens, .keyword).count, 2)
        XCTAssertEqual(kinds(r.tokens, .comment).count, 1)
    }

    func testPlainTextHasNoTokens() {
        let tk = tokenizer("plaintext")
        let r = tk.tokenize("let x = \"a\" // 1", startState: .normal)
        XCTAssertTrue(r.tokens.isEmpty)
        XCTAssertEqual(r.endState, .normal)
    }

    // MARK: UTF-16 范围

    func testChineseAndEmojiRangesAreValidUTF16() {
        let tk = tokenizer("swift")
        let line = "let s = \"你好😀世界\" // 注释😀 123"
        let length = (line as NSString).length
        let r = tk.tokenize(line, startState: .normal)
        XCTAssertFalse(r.tokens.isEmpty)
        for t in r.tokens {
            XCTAssertGreaterThanOrEqual(t.range.location, 0)
            XCTAssertGreaterThan(t.range.length, 0)
            XCTAssertLessThanOrEqual(t.range.location + t.range.length, length)
            // 范围不会切开代理对：往返转换后字符串不含替换字符
            let sub = (line as NSString).substring(with: t.range)
            XCTAssertFalse(sub.contains("\u{FFFD}"))
        }
        let strings = kinds(r.tokens, .string)
        XCTAssertEqual(strings.count, 1)
        XCTAssertEqual(text(line, strings[0]), "\"你好😀世界\"")
        XCTAssertEqual(strings[0].range.length, 8)
        let comments = kinds(r.tokens, .comment)
        XCTAssertEqual(comments.count, 1)
        XCTAssertEqual(text(line, comments[0]), "// 注释😀 123")
        XCTAssertEqual(comments[0].range.location + comments[0].range.length, length)
    }

    func testMarkdownChineseRangesInBounds() {
        let tk = tokenizer("markdown")
        let line = "中文😀 `代码😀` **加粗**"
        let length = (line as NSString).length
        let r = tk.tokenize(line, startState: .normal)
        XCTAssertEqual(r.tokens.count, 2)
        for t in r.tokens {
            XCTAssertLessThanOrEqual(t.range.location + t.range.length, length)
        }
        XCTAssertEqual(text(line, r.tokens[0]), "`代码😀`")
        XCTAssertEqual(text(line, r.tokens[1]), "**加粗**")
    }

    // MARK: 退化

    func testOverlongLineYieldsNoTokensAndKeepsState() {
        let tk = tokenizer("swift")
        let atLimit = "//" + String(repeating: "a", count: HighlightLimits.maxLineLength - 2)
        XCTAssertEqual((atLimit as NSString).length, HighlightLimits.maxLineLength)
        XCTAssertEqual(tk.tokenize(atLimit, startState: .normal).tokens.count, 1)

        let over = atLimit + "a"
        let r = tk.tokenize(over, startState: .normal)
        XCTAssertTrue(r.tokens.isEmpty)
        XCTAssertEqual(r.endState, .normal)

        let r2 = tk.tokenize(over, startState: .blockComment)
        XCTAssertTrue(r2.tokens.isEmpty)
        XCTAssertEqual(r2.endState, .blockComment)
    }

    // MARK: 注册表

    func testRegistryLookups() {
        XCTAssertEqual(LanguageRegistry.spec(forExtension: "swift")?.id, "swift")
        XCTAssertEqual(LanguageRegistry.spec(forExtension: "SWIFT")?.id, "swift")
        XCTAssertEqual(LanguageRegistry.spec(forExtension: ".py")?.id, "python")
        XCTAssertEqual(LanguageRegistry.spec(forExtension: "tsx")?.id, "javascript")
        XCTAssertEqual(LanguageRegistry.spec(forExtension: "kt")?.id, "java")
        XCTAssertEqual(LanguageRegistry.spec(forExtension: "md")?.isMarkdown, true)
        XCTAssertEqual(LanguageRegistry.spec(forExtension: "txt")?.isPlainText, true)
        XCTAssertNil(LanguageRegistry.spec(forExtension: "unknownext"))

        XCTAssertEqual(LanguageRegistry.spec(id: "python")?.supportsTripleQuote, true)
        XCTAssertEqual(LanguageRegistry.spec(id: "css")?.blockCommentStart, "/*")
        XCTAssertNil(LanguageRegistry.spec(id: "nope"))

        XCTAssertGreaterThanOrEqual(LanguageRegistry.all.count, 15)
        var seen = Set<String>()
        for s in LanguageRegistry.all {
            XCTAssertTrue(seen.insert(s.id).inserted, "duplicate id \(s.id)")
        }
    }
}

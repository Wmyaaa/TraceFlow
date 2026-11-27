import XCTest
@testable import TraceFlow

final class EditorSessionSafetyTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("tf-safety-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func makeSession(_ name: String, content: String) throws -> EditorSession {
        let url = tempDir.appendingPathComponent(name)
        try Data(content.utf8).write(to: url)
        return EditorSession(url: url, store: nil)
    }

    /// 全部替换必须置脏、支持纯文本 $1/\n、一次 ⌘Z 整体撤销恢复干净
    func testReplaceAllDirtyAndSingleStepUndo() throws {
        let session = try makeSession("rep.txt", content: "a 1\na 2\nb 3\n")
        session.query = "a"
        session.replacement = "$1\\n"
        session.useRegex = false
        session.replaceAllSynchronously()

        XCTAssertTrue(session.isDirty)
        XCTAssertEqual(session.file.lineText(at: 0), "$1\\n 1")
        XCTAssertEqual(session.file.lineText(at: 1), "$1\\n 2")

        session.undo()
        XCTAssertFalse(session.isDirty)
        XCTAssertEqual(session.file.lineText(at: 0), "a 1")
        XCTAssertEqual(session.file.lineText(at: 1), "a 2")
    }

    /// 超过大替换阈值时触发确认，确认后清空撤销栈且 savedReachable == false 保持已修改
    func testLargeReplaceAllClearsUndoAndStaysDirty() throws {
        let session = try makeSession("big-rep.txt", content: "x\nx\nx\nx\n")
        session.replaceAllUndoLineThreshold = 2
        session.query = "x"
        session.replacement = "y"
        session.useRegex = false

        var promptedCount = 0
        session.replaceAllSynchronously { count in
            promptedCount = count
            return true
        }
        XCTAssertEqual(promptedCount, 4)
        XCTAssertTrue(session.isDirty)
        XCTAssertFalse(session.savedReachable)
        XCTAssertEqual(session.undoStack.count, 0)
    }

    /// 撤销栈截断后撤销到栈空，仍必须判定为已修改（savedReachable == false）
    func testUndoStackTruncationKeepsDirty() throws {
        let session = try makeSession("trunc.txt", content: "start\n")
        session.maxUndoDepth = 3

        for i in 1...5 {
            session.insert("\(i)")
        }
        XCTAssertFalse(session.savedReachable)
        for _ in 0..<3 { session.undo() }
        XCTAssertEqual(session.undoStack.count, 0)
        XCTAssertTrue(session.isDirty, "保存点已被挤出栈，撤销到栈空时仍必须为已修改")
    }

    /// 撤销后产生新分叉编辑时，原保存点不可达，再撤销回分叉前位置也仍为已修改
    func testUndoThenNewEditInvalidatesSavedPoint() throws {
        let session = try makeSession("fork.txt", content: "base\n")
        session.insert("A")
        session.save()
        XCTAssertFalse(session.isDirty)

        session.undo()
        XCTAssertTrue(session.isDirty)
        session.insert("B")
        XCTAssertFalse(session.savedReachable)
        XCTAssertTrue(session.isDirty)
    }

    /// 固定种子随机编辑序列：全部撤销回到原文、全部重做回到终态、每一步 isDirty 与内容一致
    func testDeterministicRandomEditSequenceConsistency() throws {
        let original = "hello world\nsecond line\nthird line\n"
        let session = try makeSession("fuzz.txt", content: original)

        func snapshot(_ s: EditorSession) -> [String] {
            (0..<s.file.lineCount).map { s.file.lineText(at: $0) }
        }
        let initialLines = snapshot(session)

        // 线性同余伪随机（固定种子，失败可复现）
        var seed: UInt64 = 0x5EED_1234
        func nextRand(_ bound: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1
            return Int((seed >> 33) % UInt64(max(1, bound)))
        }

        for step in 0..<40 {
            let op = nextRand(6)
            switch op {
            case 0: session.insert("x\(step)")
            case 1: session.deleteBackward()
            case 2: session.insertNewline()
            case 3: session.duplicateLine()
            case 4: session.insertLineBelow()
            default:
                session.query = "x"
                session.replacement = "z"
                session.useRegex = false
                session.replaceAllSynchronously()
            }
            let current = snapshot(session)
            if current != initialLines {
                XCTAssertTrue(session.isDirty, "第 \(step) 步内容与保存点不同，isDirty 必须为真")
            }
        }

        let finalLines = snapshot(session)
        let totalUndos = session.undoStack.count
        for _ in 0..<totalUndos { session.undo() }
        XCTAssertEqual(snapshot(session), initialLines, "全部撤销后内容必须等于原文")
        XCTAssertFalse(session.isDirty, "全部撤销回到保存点后 isDirty 应为假")

        for _ in 0..<totalUndos { session.redo() }
        XCTAssertEqual(snapshot(session), finalLines, "全部重做后内容必须等于最终态")
    }

    /// 换行符与编码转换可撤销，保存后格式落盘生效
    func testFormatConversionUndoAndSave() throws {
        let url = tempDir.appendingPathComponent("fmt.txt")
        try Data("a\r\nb\r\n".utf8).write(to: url)
        let session = EditorSession(url: url, store: nil)
        XCTAssertEqual(session.format.eol, .crlf)

        session.convertEOL(to: .lf)
        XCTAssertTrue(session.isDirty)
        XCTAssertEqual(session.format.eol, .lf)

        session.undo()
        XCTAssertFalse(session.isDirty)
        XCTAssertEqual(session.format.eol, .crlf)

        session.redo()
        session.convertEncoding(to: .utf8, hasBOM: true)
        session.save()
        XCTAssertFalse(session.isDirty)

        let saved = try Data(contentsOf: url)
        XCTAssertEqual(saved, Data([0xEF, 0xBB, 0xBF]) + Data("a\nb\n".utf8))
    }

    // MARK: - 阶段 1 收尾：编码转换保真（问题 1）

    private func makeGBKSession(_ name: String, text: String) throws -> (EditorSession, URL, Data) {
        let url = tempDir.appendingPathComponent(name)
        let data = text.data(using: TextEncoding.gb18030.stringEncoding)!
        try data.write(to: url)
        return (EditorSession(url: url, store: nil), url, data)
    }

    /// GBK 文件「转换为 UTF-8」：转换后显示不乱码，保存后全部中文行（含未改动行）正确，再转回 GBK 字节与原文件一致
    func testConvertGBKToUTF8AndBackKeepsUntouchedLines() throws {
        let text = "第一行中文\r\n第二行中文\r\n第三行 ASCII mixed 混合\r\n"
        let (session, url, original) = try makeGBKSession("gbk-conv.txt", text: text)
        XCTAssertEqual(session.format.encoding, .gb18030)

        session.convertEncoding(to: .utf8, hasBOM: false)
        XCTAssertEqual(session.file.lineText(at: 0), "第一行中文", "转换后未改动行不能乱码")
        XCTAssertEqual(session.file.lineText(at: 2), "第三行 ASCII mixed 混合")

        session.save()
        XCTAssertFalse(session.isDirty)
        XCTAssertEqual(try Data(contentsOf: url), Data(text.utf8), "保存后必须是完整正确的 UTF-8")

        session.convertEncoding(to: .gb18030, hasBOM: false)
        session.save()
        XCTAssertEqual(try Data(contentsOf: url), original, "转回 GB18030 后字节应与原文件一致")
    }

    /// UTF-8 文件转 GB18030：未改动的中文行写出为正确的 GBK 字节
    func testConvertUTF8ToGB18030() throws {
        let text = "你好，世界\n第二行\n"
        let url = tempDir.appendingPathComponent("u8-conv.txt")
        try Data(text.utf8).write(to: url)
        let session = EditorSession(url: url, store: nil)
        session.convertEncoding(to: .gb18030, hasBOM: false)
        XCTAssertEqual(session.file.lineText(at: 1), "第二行")
        session.save()
        XCTAssertEqual(try Data(contentsOf: url), text.data(using: TextEncoding.gb18030.stringEncoding)!)
    }

    /// GBK 文件加入 emoji → 选择「改存为 UTF-8」：所有未改动中文行不得被写坏
    func testSaveAsUTF8FallbackKeepsUntouchedChineseLines() throws {
        let (session, url, _) = try makeGBKSession("gbk-fallback.txt", text: "第一行中文\n第二行中文\n第三行中文\n")
        session.cursors = [CursorPosition(line: 1, column: 0)]
        session.insert("🚀")
        var seen: SaveFailure?
        session.saveFailureHandler = { failure in
            seen = failure
            return .saveAsUTF8
        }
        session.save()

        guard case .unencodable? = seen?.kind else { return XCTFail("应先弹出「无法编码」选项") }
        XCTAssertFalse(session.isDirty)
        XCTAssertEqual(try Data(contentsOf: url), Data("第一行中文\n🚀第二行中文\n第三行中文\n".utf8))
        XCTAssertEqual(session.format.encoding, .utf8)
    }

    // MARK: - 阶段 1 收尾:多光标多行插入(问题 4)

    func testMultiCursorMultilinePasteSplitsLines() throws {
        let session = try makeSession("mc-paste.txt", content: "a\nb\nc\n")
        session.cursors = [CursorPosition(line: 0, column: 1),
                           CursorPosition(line: 1, column: 1),
                           CursorPosition(line: 2, column: 1)]
        session.insert("X\nY", kind: .paste)

        let lines = (0..<session.file.lineCount).map { session.file.lineText(at: $0) }
        XCTAssertEqual(lines, ["aX", "Y", "bX", "Y", "cX", "Y"])
        XCTAssertTrue(lines.allSatisfy { !$0.contains("\n") }, "任何一行都不得含有换行符")
        XCTAssertEqual(session.cursors, [CursorPosition(line: 1, column: 1),
                                         CursorPosition(line: 3, column: 1),
                                         CursorPosition(line: 5, column: 1)])
        session.undo()
        XCTAssertEqual((0..<session.file.lineCount).map { session.file.lineText(at: $0) }, ["a", "b", "c"])
        XCTAssertFalse(session.isDirty)
        session.redo()
        XCTAssertEqual(session.file.lineCount, 6)
    }

    func testMultiCursorMultilinePasteOnSameLine() throws {
        let session = try makeSession("mc-same.txt", content: "abcd\n")
        session.cursors = [CursorPosition(line: 0, column: 1), CursorPosition(line: 0, column: 3)]
        session.insert("1\n2", kind: .paste)
        XCTAssertEqual((0..<session.file.lineCount).map { session.file.lineText(at: $0) }, ["a1", "2bc1", "2d"])
        XCTAssertEqual(session.cursors, [CursorPosition(line: 1, column: 1), CursorPosition(line: 2, column: 1)])
        session.undo()
        XCTAssertEqual(session.file.lineText(at: 0), "abcd")
        XCTAssertEqual(session.file.lineCount, 1)
    }

    func testMultiCursorNewline() throws {
        let session = try makeSession("mc-nl.txt", content: "ab\ncd\n")
        session.cursors = [CursorPosition(line: 0, column: 1), CursorPosition(line: 1, column: 1)]
        session.insertNewline()
        XCTAssertEqual((0..<session.file.lineCount).map { session.file.lineText(at: $0) }, ["a", "b", "c", "d"])
        XCTAssertEqual(session.cursors, [CursorPosition(line: 1, column: 0), CursorPosition(line: 3, column: 0)])
        session.undo()
        XCTAssertEqual((0..<session.file.lineCount).map { session.file.lineText(at: $0) }, ["ab", "cd"])
    }

    // MARK: - 阶段 1 收尾:统一保存失败弹窗(问题 5)

    private func makeReadOnlyDirFile() throws -> (dir: URL, file: URL) {
        let dir = tempDir.appendingPathComponent("ro-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("locked.txt")
        try Data("original\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        return (dir, file)
    }

    private func unlock(_ dir: URL) {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
    }

    /// 目录只读：弹出统一失败弹窗；取消后标签仍为已修改，原文件字节不变，且没有遗留临时文件
    func testSaveFailureShowsDialogAndKeepsDirty() throws {
        let (dir, file) = try makeReadOnlyDirFile()
        defer { unlock(dir) }
        let session = EditorSession(url: file, store: nil)
        session.insert("x")

        var failure: SaveFailure?
        session.saveFailureHandler = { f in failure = f; return .cancel }
        session.save()

        XCTAssertEqual(failure?.kind, .permissionDenied)
        XCTAssertTrue(session.isDirty, "保存失败时标签必须保持已修改")
        XCTAssertEqual(try Data(contentsOf: file), Data("original\n".utf8))
        unlock(dir)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(leftovers, ["locked.txt"], "失败后不得遗留 .tf-swap 临时文件")
    }

    /// 失败后「重试」：用户修复权限后重试成功
    func testSaveFailureRetrySucceedsAfterFix() throws {
        let (dir, file) = try makeReadOnlyDirFile()
        defer { unlock(dir) }
        let session = EditorSession(url: file, store: nil)
        session.insert("x")

        var calls = 0
        session.saveFailureHandler = { _ in
            calls += 1
            self.unlock(dir)
            return .retry
        }
        session.save()
        XCTAssertEqual(calls, 1)
        XCTAssertFalse(session.isDirty)
        XCTAssertEqual(try Data(contentsOf: file), Data("xoriginal\n".utf8))
    }

    /// 失败后「另存为」：写到新位置，原文件不变
    func testSaveFailureSaveAsWritesElsewhere() throws {
        let (dir, file) = try makeReadOnlyDirFile()
        defer { unlock(dir) }
        let session = EditorSession(url: file, store: nil)
        session.insert("x")
        let other = tempDir.appendingPathComponent("elsewhere.txt")
        session.saveFailureHandler = { _ in .saveAs }
        session.saveAsPanelHandler = { other }
        session.save()

        XCTAssertFalse(session.isDirty)
        XCTAssertEqual(try Data(contentsOf: other), Data("xoriginal\n".utf8))
        XCTAssertEqual(try Data(contentsOf: file), Data("original\n".utf8))
        XCTAssertEqual(session.file.url, other)
    }

    func testSaveFailureClassification() {
        let url = URL(fileURLWithPath: "/tmp/x.txt")
        let posix = { (code: Int32) in NSError(domain: NSPOSIXErrorDomain, code: Int(code)) }
        XCTAssertEqual(SaveFailure.make(from: posix(13), url: url).kind, .permissionDenied)
        XCTAssertEqual(SaveFailure.make(from: posix(28), url: url).kind, .diskFull)
        XCTAssertEqual(SaveFailure.make(from: posix(30), url: url).kind, .readOnlyVolume)
        XCTAssertEqual(SaveFailure.make(from: NSError(domain: NSCocoaErrorDomain, code: 513), url: url).kind, .permissionDenied)
        XCTAssertEqual(SaveFailure.make(from: NSError(domain: NSCocoaErrorDomain, code: 640), url: url).kind, .diskFull)
        XCTAssertEqual(SaveFailure.make(from: LargeFileSaveError.readOnlyIncomplete, url: url).kind, .readOnlyIncomplete)
    }

    // MARK: - 阶段 1 收尾:全部替换后台化(问题 6)

    private func waitForReplace(_ session: EditorSession, timeout: TimeInterval = 10) {
        let exp = expectation(description: "replace finished")
        session.onReplaceFinished = { exp.fulfill() }
        wait(for: [exp], timeout: timeout)
    }

    func testReplaceAllRunsInBackgroundAndCommitsOnce() throws {
        let session = try makeSession("bg-rep.txt", content: "foo 1\nfoo 2\nbar\n")
        session.query = "foo"
        session.replacement = "baz"
        session.useRegex = false
        let exp = expectation(description: "replace finished")
        session.onReplaceFinished = { exp.fulfill() }
        session.replaceAll()
        XCTAssertTrue(session.isReplacing, "调用返回时计算应仍在后台进行")
        wait(for: [exp], timeout: 10)

        XCTAssertFalse(session.isReplacing)
        XCTAssertTrue(session.isDirty)
        XCTAssertEqual(session.file.lineText(at: 0), "baz 1")
        session.undo()
        XCTAssertEqual(session.file.lineText(at: 0), "foo 1")
        XCTAssertFalse(session.isDirty)
    }

    /// 后台计算期间文档被编辑：过期计划必须被丢弃，不能套用到新内容上
    func testReplaceAllDiscardsStalePlanWhenDocumentChanged() throws {
        let session = try makeSession("stale-rep.txt", content: "foo 1\nfoo 2\n")
        session.query = "foo"
        session.replacement = "baz"
        session.useRegex = false
        let exp = expectation(description: "replace finished")
        session.onReplaceFinished = { exp.fulfill() }
        session.replaceAll()
        // 主线程同步编辑：后台结果只能在本方法让出 runloop 之后才会被处理
        session.cursors = [CursorPosition(line: 1, column: 0)]
        session.insert("Z")
        wait(for: [exp], timeout: 10)

        XCTAssertEqual(session.file.lineText(at: 0), "foo 1", "过期计划不得应用")
        XCTAssertEqual(session.file.lineText(at: 1), "Zfoo 2")
        XCTAssertTrue(session.status.contains("已变化"))
    }
}

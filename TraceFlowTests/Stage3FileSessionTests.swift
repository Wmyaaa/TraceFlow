import XCTest
@testable import TraceFlow

/// 阶段 3：外部修改检测、草稿与恢复、只读 / 已删除、小文件内存读入
final class Stage3FileSessionTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("tf-s3-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func write(_ name: String, _ text: String) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func lines(_ s: EditorSession) -> [String] {
        (0..<s.file.lineCount).map { s.file.lineText(at: $0) }
    }

    // MARK: 外部修改

    func testSnapshotDetectsSizeChangeAndDeletion() throws {
        let url = try write("a.txt", "abc\n")
        let before = DiskSnapshot.current(of: url)
        XCTAssertTrue(before.exists)
        try Data("abcdef\n".utf8).write(to: url)
        XCTAssertNotEqual(DiskSnapshot.current(of: url), before)
        try FileManager.default.removeItem(at: url)
        XCTAssertFalse(DiskSnapshot.current(of: url).exists)
    }

    func testCleanSessionReloadsSilentlyAndKeepsCaret() throws {
        let url = try write("a.txt", "one\ntwo\nthree\n")
        let s = EditorSession(url: url, store: nil)
        s.setCaret(CursorPosition(line: 1, column: 2))
        try Data("one\ntwo\nthree\nfour-extra\n".utf8).write(to: url)
        s.checkDisk()
        XCTAssertEqual(s.file.lineCount, 5)          // 末尾空行
        XCTAssertEqual(s.file.lineText(at: 3), "four-extra")
        XCTAssertEqual(s.cursors.first, CursorPosition(line: 1, column: 2))
        XCTAssertFalse(s.isDirty)
        XCTAssertEqual(s.diskStatus, .inSync)
    }

    func testDirtySessionRaisesConflictAndKeepsLocalText() throws {
        let url = try write("a.txt", "one\ntwo\n")
        let s = EditorSession(url: url, store: nil)
        s.setCaret(CursorPosition(line: 0, column: 3))
        s.insert("!")
        var raised = 0
        s.externalConflictHandler = { _ in raised += 1 }
        try Data("changed on disk, longer\n".utf8).write(to: url)
        s.checkDisk()
        XCTAssertEqual(raised, 1)
        XCTAssertEqual(s.diskStatus, .conflict)
        XCTAssertEqual(s.file.lineText(at: 0), "one!")
        // 同一状态再检查不重复弹窗
        s.checkDisk()
        XCTAssertEqual(raised, 1)
        s.keepLocalAfterConflict()
        XCTAssertEqual(s.diskStatus, .inSync)
        XCTAssertTrue(s.isDirty)
    }

    func testReloadFromDiskDiscardsEditsAndUndoHistory() throws {
        let url = try write("a.txt", "one\n")
        let s = EditorSession(url: url, store: nil)
        s.setCaret(CursorPosition(line: 0, column: 0))
        s.insert("X")
        XCTAssertTrue(s.isDirty)
        s.reloadFromDisk(silent: false)
        XCTAssertEqual(s.file.lineText(at: 0), "one")
        XCTAssertFalse(s.isDirty)
        s.undo()   // 撤销栈已清空，不应改变内容
        XCTAssertEqual(s.file.lineText(at: 0), "one")
    }

    func testDeletedFileMarksStatusAndSaveTargetsSaveAs() throws {
        let url = try write("a.txt", "one\n")
        let s = EditorSession(url: url, store: nil)
        try FileManager.default.removeItem(at: url)
        s.checkDisk()
        XCTAssertEqual(s.diskStatus, .deleted)
        // 文件重新出现后恢复同步
        try Data("back again\n".utf8).write(to: url)
        s.checkDisk()
        XCTAssertNotEqual(s.diskStatus, .deleted)
    }

    func testSaveRecordsSnapshotSoOwnWriteIsIgnored() throws {
        let url = try write("a.txt", "one\n")
        let s = EditorSession(url: url, store: nil)
        s.setCaret(CursorPosition(line: 0, column: 0))
        s.insert("Z")
        s.save()
        XCTAssertFalse(s.isDirty)
        var raised = 0
        s.externalConflictHandler = { _ in raised += 1 }
        s.checkDisk()
        XCTAssertEqual(raised, 0)
        XCTAssertEqual(s.file.lineText(at: 0), "Zone")
    }

    func testReadOnlyFileIsFlagged() throws {
        let url = try write("ro.txt", "x\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path) }
        let s = EditorSession(url: url, store: nil)
        // root 用户下 isWritableFile 可能仍为 true，此时跳过断言
        if !FileManager.default.isWritableFile(atPath: url.path) {
            XCTAssertTrue(s.isReadOnlyOnDisk)
        }
    }

    // MARK: 小文件内存读入

    func testSmallFileSurvivesExternalTruncation() throws {
        let url = try write("small.txt", (0..<1000).map { "line \($0)" }.joined(separator: "\n") + "\n")
        let s = EditorSession(url: url, store: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 10)
        try handle.close()
        // 若仍是 mmap，访问已被截断的页会 SIGBUS；整体读入内存后应仍可读
        XCTAssertEqual(s.file.lineText(at: 999), "line 999")
        XCTAssertEqual(s.file.lineText(at: 500), "line 500")
    }

    // MARK: 草稿与恢复

    func testDraftRoundTripPreservesContentAndMarksDirty() throws {
        let original = try write("doc.txt", "alpha\nbeta\n")
        let s = EditorSession(url: original, store: nil)
        s.setCaret(CursorPosition(line: 0, column: 5))
        s.insert("-edited")
        XCTAssertTrue(s.isDirty)

        let draft = dir.appendingPathComponent("doc.draft")
        let diskBefore = s.diskSnapshot
        XCTAssertFalse(try s.file.writeDraft(to: draft))
        // 草稿不改变会话状态，也不动原文件
        XCTAssertTrue(s.isDirty)
        XCTAssertEqual(try String(contentsOf: original), "alpha\nbeta\n")

        let restored = EditorSession(url: draft, store: nil)
        restored.adoptRecoveredDraft(originalURL: original, recorded: diskBefore, untitled: false)
        XCTAssertTrue(restored.isDirty)
        XCTAssertEqual(restored.title, "doc.txt")
        XCTAssertEqual(restored.file.lineText(at: 0), "alpha-edited")
        restored.save()
        XCTAssertFalse(restored.isDirty)
        XCTAssertEqual(try String(contentsOf: original), "alpha-edited\nbeta\n")
    }

    func testDraftKeepsEncodingAndEOL() throws {
        let url = dir.appendingPathComponent("gbk.txt")
        let gb = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        let data = "订单,客户\r\nA-1,成都\r\n".data(using: String.Encoding(rawValue: gb))!
        try data.write(to: url)
        let s = EditorSession(url: url, store: nil)
        XCTAssertEqual(s.file.format.encoding, .gb18030)
        s.setCaret(CursorPosition(line: 0, column: 0))
        s.insert("#")
        let draft = dir.appendingPathComponent("gbk.draft")
        XCTAssertFalse(try s.file.writeDraft(to: draft))
        let raw = try Data(contentsOf: draft)
        XCTAssertTrue(raw.contains(0x0D), "草稿应保留 CRLF")
        XCTAssertNil(String(data: raw, encoding: .utf8), "草稿应保留 GB18030 而不是改写成 UTF-8")
    }

    func testSnapshotCodableAndRestorePolicy() throws {
        let tab = TabSnapshot(path: "/tmp/a.txt", isUntitled: false, line: 3, column: 4, scrollLine: 2,
                              draftName: "x.draft", diskMtime: 1.5, diskSize: 42, languageOverride: "swift")
        let snap = SessionSnapshot(tabs: [tab], activeIndex: 0, cleanExit: false, savedAt: 1)
        let data = try JSONEncoder().encode(snap)
        XCTAssertEqual(try JSONDecoder().decode(SessionSnapshot.self, from: data), snap)

        XCTAssertTrue(RecoveryStore.shouldRestore(snapshot: snap, keepUnsaved: false), "崩溃后必须恢复")
        var clean = snap
        clean.cleanExit = true
        XCTAssertFalse(RecoveryStore.shouldRestore(snapshot: clean, keepUnsaved: false))
        XCTAssertTrue(RecoveryStore.shouldRestore(snapshot: clean, keepUnsaved: true))
        var empty = snap
        empty.tabs = []
        XCTAssertFalse(RecoveryStore.shouldRestore(snapshot: empty, keepUnsaved: true))
    }

    // MARK: 高亮接入

    func testSessionHighlightFollowsLanguageAndEdits() throws {
        let url = try write("a.swift", "/* start\nmiddle\nend */\nlet x = 1\n")
        let s = EditorSession(url: url, store: nil)
        XCTAssertEqual(s.languageSpec.id, LanguageRegistry.spec(forExtension: "swift")?.id)
        let mid = s.highlightTokens(forLine: 1, text: "middle")
        XCTAssertTrue(mid.contains { $0.kind == .comment })
        // 删掉块注释开头后，第 1 行不再是注释
        s.setSelections([Selection(anchor: CursorPosition(line: 0, column: 0), head: CursorPosition(line: 0, column: 2))])
        s.deleteSelection()
        let after = s.highlightTokens(forLine: 1, text: "middle")
        XCTAssertFalse(after.contains { $0.kind == .comment })
        s.languageOverride = "plaintext"
        XCTAssertTrue(s.highlightTokens(forLine: 3, text: "let x = 1").isEmpty)
    }
}

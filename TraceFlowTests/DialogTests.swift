import XCTest
@testable import TraceFlow

/// 统一对话框：按钮 / 角色辅助、替换确认续接、冲突内容、同步 handler 路径不变
final class DialogTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("tf-dlg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func make(_ text: String) throws -> EditorSession {
        let url = dir.appendingPathComponent("a.txt")
        try Data(text.utf8).write(to: url)
        return EditorSession(url: url, store: nil)
    }

    private func lines(_ s: EditorSession) -> [String] {
        (0..<s.file.lineCount).map { s.file.lineText(at: $0) }
    }

    /// 让「继续替换」必须确认：阈值调到 1
    private func makeReplaceSession() throws -> EditorSession {
        let s = try make("a a\na a\na a\n")
        s.query = "a"
        s.replacement = "b"
        s.replaceConfirmMatchThreshold = 1
        return s
    }

    // MARK: 按钮 / 角色

    func testSpecButtonHelpers() {
        let spec = DialogSpec(icon: .warn, title: "t", message: "m", buttons: [
            DialogButton("取消", role: .cancel),
            DialogButton("其他"),
            DialogButton("好", style: .primary)
        ])
        XCTAssertEqual(spec.primaryButton?.title, "好")
        XCTAssertEqual(spec.cancelButton?.title, "取消")
        XCTAssertEqual(spec.button(titled: "其他")?.title, "其他")
        XCTAssertEqual(spec.alertOrder.map { $0.title }, ["好", "其他", "取消"])
    }

    func testNoCancelRoleMeansNoEscapeButton() {
        let spec = DialogSpec(icon: .info, title: "t", message: "m", buttons: [
            DialogButton("丢弃", style: .destructive),
            DialogButton("恢复", style: .primary)
        ])
        XCTAssertNil(spec.cancelButton)
        XCTAssertEqual(spec.primaryButton?.title, "恢复")
    }

    func testDialogCenterQueuesSecondDialog() {
        let center = DialogCenter()
        let a = DialogSpec(icon: .info, title: "A", message: "", buttons: [DialogButton("ok", style: .primary)])
        let b = DialogSpec(icon: .info, title: "B", message: "", buttons: [DialogButton("ok", style: .primary)])
        center.present(a)
        center.present(b)
        XCTAssertEqual(center.dialog?.title, "A")
        XCTAssertEqual(center.queuedCount, 1)
    }

    // MARK: 替换确认

    func testReplaceConfirmContinuesOnPrimary() throws {
        let s = try makeReplaceSession()
        var shown: DialogSpec?
        s.dialogPresenter = { spec in
            shown = spec
            spec.primaryButton?.action()
        }
        s.replaceAllSynchronously()
        XCTAssertEqual(shown?.buttonTitles ?? [], ["取消", "先另存副本", "继续替换"])
        XCTAssertEqual(shown?.title, "将替换 6 处,涉及 3 行")
        XCTAssertTrue(shown?.messagePlainText.contains("可用 ⌘Z 撤销。") ?? false)
        XCTAssertEqual(Array(lines(s).prefix(3)), ["b b", "b b", "b b"])
    }

    func testReplaceConfirmCancelLeavesDocument() throws {
        let s = try makeReplaceSession()
        s.dialogPresenter = { spec in spec.cancelButton?.action() }
        s.replaceAllSynchronously()
        XCTAssertEqual(Array(lines(s).prefix(3)), ["a a", "a a", "a a"])
        XCTAssertFalse(s.isDirty)
    }

    func testReplaceConfirmNoUndoWarningWhenThresholdExceeded() throws {
        let s = try makeReplaceSession()
        s.replaceAllUndoLineThreshold = 1
        var shown: DialogSpec?
        s.dialogPresenter = { spec in shown = spec }
        s.replaceAllSynchronously()
        let emphasized = shown?.message.filter { $0.style == .emphasis }.map { $0.text } ?? []
        XCTAssertEqual(emphasized, ["替换后将无法撤销"])
        XCTAssertEqual(Array(lines(s).prefix(1)), ["a a"])   // 尚未提交
    }

    func testReplaceContinuationDropsWhenDocumentChanged() throws {
        let s = try makeReplaceSession()
        var pending: DialogSpec?
        s.dialogPresenter = { spec in pending = spec }
        s.replaceAllSynchronously()
        XCTAssertNotNil(pending)
        s.setCaret(CursorPosition(line: 0, column: 0))
        s.insert("X")                       // 内容修订号变化
        pending?.primaryButton?.action()
        XCTAssertEqual(s.status, "文档已变化，已放弃本次替换，请重试")
        XCTAssertEqual(s.file.lineText(at: 0), "Xa a")
    }

    func testSynchronousHandlerPathUnchanged() throws {
        let s = try makeReplaceSession()
        var presented = 0
        s.dialogPresenter = { _ in presented += 1 }
        var asked = 0
        s.replaceAllSynchronously(confirmLargeChange: { count in
            asked += 1
            XCTAssertEqual(count, 6)
            return true
        })
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(presented, 0)
        XCTAssertEqual(Array(lines(s).prefix(3)), ["b b", "b b", "b b"])

        let t = try makeReplaceSession()
        t.replaceAllSynchronously(confirmLargeChange: { _ in false })
        XCTAssertEqual(t.file.lineText(at: 0), "a a")
    }

    // MARK: 冲突 / 保存失败内容

    func testExternalConflictDialogRows() {
        let spec = DialogSpec.externalConflict(fileTitle: "Uploader.swift", diskTime: 0, diskSize: 8_400,
                                               changedLines: 12, saveAs: {}, reload: {}, keepMine: {})
        XCTAssertEqual(spec.title, "「Uploader.swift」已被其他程序修改")
        XCTAssertEqual(spec.buttonTitles, ["另存为…", "重新加载", "保留我的修改"])
        XCTAssertEqual(spec.buttons[1].style, .destructive)
        XCTAssertEqual(spec.primaryButton?.title, "保留我的修改")
        guard case .rows(let rows)? = spec.box else { return XCTFail("应为两行") }
        XCTAssertEqual(rows.map { $0.left }, ["你的版本", "磁盘版本"])
        XCTAssertEqual(rows[0].right, "12 行已修改 · 未保存")
        XCTAssertTrue(rows[1].right.hasSuffix("8.4 KB"))
        let fallback = DialogSpec.externalConflict(fileTitle: "x", diskTime: 0, diskSize: 1, changedLines: nil,
                                                   saveAs: {}, reload: {}, keepMine: {})
        guard case .rows(let r2)? = fallback.box else { return XCTFail() }
        XCTAssertEqual(r2[0].right, "已有未保存修改")
    }

    func testSessionRaisesConflictDialogWithChangedLineCount() throws {
        let s = try make("one\ntwo\n")
        s.setCaret(CursorPosition(line: 0, column: 3))
        s.insert("!")
        XCTAssertEqual(s.unsavedChangedLineCount, 1)
        let spec = s.makeExternalConflictDialog(saveAs: {}, reload: {}, keepMine: {})
        guard case .rows(let rows)? = spec.box else { return XCTFail() }
        XCTAssertEqual(rows[0].right, "1 行已修改 · 未保存")
    }

    func testUnencodableSaveFailureSpec() {
        let failure = SaveFailure(kind: .unencodable([
            UnencodableSample(line: 1, column: 20, character: "🚀"),
            UnencodableSample(line: 8, column: 2, character: "😀"),
            UnencodableSample(line: 9, column: 0, character: "😁")
        ]), url: URL(fileURLWithPath: "/tmp/a.csv"), detail: "")
        var chosen: SaveFailureChoice?
        let spec = DialogSpec.saveFailure(failure, encodingLabel: "GB18030", totalUnencodable: 6) { chosen = $0 }
        XCTAssertEqual(spec.title, "当前编码(GB18030)无法表示部分字符")
        XCTAssertEqual(spec.buttonTitles, ["取消", "另存为…", "改存为 UTF-8"])
        guard case .lines(let lines)? = spec.box else { return XCTFail() }
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(lines[0].map { $0.text }, ["第 2 行第 21 列:", "🚀"])
        XCTAssertEqual(lines[0][1].style, .mark)
        XCTAssertEqual(lines[2][0].text, "另有 4 处…")
        spec.primaryButton?.action()
        XCTAssertEqual(chosen, .saveAsUTF8)
        spec.cancelButton?.action()
        XCTAssertEqual(chosen, .cancel)
    }

    func testRecoverySpecButtons() {
        var discarded = false
        var restored = false
        let spec = DialogSpec.recovery(rows: [DialogRow(left: "a.md", right: "草稿 · 15:08")],
                                       discard: { discarded = true }, restore: { restored = true })
        XCTAssertEqual(spec.buttonTitles, ["丢弃草稿", "全部恢复"])
        spec.button(titled: "丢弃草稿")?.action()
        spec.primaryButton?.action()
        XCTAssertTrue(discarded)
        XCTAssertTrue(restored)
    }
}

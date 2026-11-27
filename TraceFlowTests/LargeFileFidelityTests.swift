import XCTest
@testable import TraceFlow

final class LargeFileFidelityTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("tf-fidelity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func writeTemp(_ name: String, data: Data) throws -> URL {
        let url = tempDir.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    /// 黄金文件集往返保真：打开后不修改直接保存，文件字节完全相等
    func testRoundTripGoldenFiles() throws {
        let gbkEnc = TextEncoding.gb18030.stringEncoding
        let utf8BOM = Data([0xEF, 0xBB, 0xBF])
        let utf16LEHeader = Data([0xFF, 0xFE])
        let utf16BEHeader = Data([0xFE, 0xFF])
        let longLine = String(repeating: "abcdef0123456789", count: 800) + "\n"

        let cases: [(String, Data)] = [
            ("empty.txt", Data()),
            ("only-lf.txt", Data("\n".utf8)),
            ("only-crlf.txt", Data("\r\n".utf8)),
            ("lf-trailing.txt", Data("alpha\nbeta\ngamma\n".utf8)),
            ("lf-no-trailing.txt", Data("alpha\nbeta\ngamma".utf8)),
            ("crlf-trailing.txt", Data("one\r\ntwo\r\nthree\r\n".utf8)),
            ("crlf-no-trailing.txt", Data("one\r\ntwo".utf8)),
            ("cr-classic.txt", Data("mac1\rmac2\rmac3\r".utf8)),
            ("mixed-eol.txt", Data("line1\r\nline2\nline3\rline4\r\n".utf8)),
            ("utf8-bom-emoji.txt", utf8BOM + Data("带 BOM 的中文与 🚀 emoji\r\n第二行\r\n".utf8)),
            ("long-line.txt", Data(longLine.utf8)),
            ("gbk.txt", "成都测试中文\r\n第二行GBK内容\r\n".data(using: gbkEnc)!),
            ("utf16le.txt", utf16LEHeader + "你好 UTF-16LE\r\n第二行\r\n".data(using: .utf16LittleEndian)!),
            ("utf16be.txt", utf16BEHeader + "你好 UTF-16BE\n第二行\n".data(using: .utf16BigEndian)!)
        ]

        for (name, original) in cases {
            let url = try writeTemp(name, data: original)
            let file = LargeFile(url: url)
            try file.save()
            let saved = try Data(contentsOf: url)
            XCTAssertEqual(saved, original, "往返保真失败: \(name)")
        }
    }

    /// CRLF 文件修改单行后，仅该行内容变化，所有行尾保持 CRLF
    func testEditSingleLinePreservesCRLF() throws {
        let url = try writeTemp("edit-crlf.txt", data: Data("first\r\nsecond\r\nthird\r\n".utf8))
        let file = LargeFile(url: url)
        XCTAssertEqual(file.format.eol, .crlf)
        file.setLine(1, text: "SECOND_EDITED")
        try file.save()
        let saved = try Data(contentsOf: url)
        XCTAssertEqual(saved, Data("first\r\nSECOND_EDITED\r\nthird\r\n".utf8))
    }

    /// GBK 文件编辑并保存后仍保持 GBK 编码与原始换行符
    func testGBKEditAndSavePreservesEncoding() throws {
        let gbk = TextEncoding.gb18030.stringEncoding
        let original = "第一行中文\r\n第二行中文\r\n".data(using: gbk)!
        let url = try writeTemp("gbk-edit.txt", data: original)
        let file = LargeFile(url: url)
        XCTAssertEqual(file.format.encoding, .gb18030)
        XCTAssertEqual(file.lineText(at: 0), "第一行中文")

        file.setLine(1, text: "修改后的中文")
        try file.save()

        let expected = "第一行中文\r\n修改后的中文\r\n".data(using: gbk)!
        XCTAssertEqual(try Data(contentsOf: url), expected)
    }

    /// 行索引正确性：连续 insertLine / deleteLine / mergeLineUp / setLine 后与参考数组逐行一致
    func testLineIndexConsistencyAfterMutations() throws {
        var reference = (0..<25).map { "row-\($0)" }
        let url = try writeTemp("index.txt", data: Data((reference.joined(separator: "\n") + "\n").utf8))
        let file = LargeFile(url: url)

        file.insertLine(0, text: "top"); reference.insert("top", at: 0)
        file.insertLine(6, text: "mid-6"); reference.insert("mid-6", at: 6)
        file.deleteLine(at: 12); reference.remove(at: 12)
        file.mergeLineUp(at: 4); reference[3] += reference.remove(at: 4)
        file.setLine(2, text: "MOD-2"); reference[2] = "MOD-2"
        file.deleteLine(at: reference.count - 1); reference.removeLast()

        XCTAssertEqual(file.lineCount, reference.count)
        for i in 0..<reference.count {
            XCTAssertEqual(file.lineText(at: i), reference[i], "内存读取第 \(i) 行不一致")
        }

        try file.save()
        let reopened = LargeFile(url: url)
        XCTAssertEqual(reopened.lineCount, reference.count)
        for i in 0..<reference.count {
            XCTAssertEqual(reopened.lineText(at: i), reference[i], "保存重开后第 \(i) 行不一致")
        }
    }

    /// 纯文本模式替换 $1 与 \n 按字面处理；正则模式仍支持 $1 分组
    func testPlainTextVsRegexReplacementTemplate() throws {
        let url = try writeTemp("template.txt", data: Data("foo 123 foo\n".utf8))
        let file = LargeFile(url: url)

        let plainPlan = file.planReplaceAll(pattern: "foo", replacement: "$1\\n", useRegex: false)
        XCTAssertEqual(plainPlan.matchCount, 2)
        XCTAssertEqual(plainPlan.changes.first?.after, "$1\\n 123 $1\\n")

        let regexPlan = file.planReplaceAll(pattern: "(foo)", replacement: "[$1]", useRegex: true)
        XCTAssertEqual(regexPlan.matchCount, 2)
        XCTAssertEqual(regexPlan.changes.first?.after, "[foo] 123 [foo]")
    }

    /// 不可编码字符检测与改存 UTF-8
    func testUnencodableCharactersDetectionAndFallbackUTF8() throws {
        let gbkData = "普通中文内容\n".data(using: TextEncoding.gb18030.stringEncoding)!
        let url = try writeTemp("gbk-emoji.txt", data: gbkData)
        let file = LargeFile(url: url)
        XCTAssertEqual(file.format.encoding, .gb18030)

        file.setLine(0, text: "普通中文 🚀 火箭")
        XCTAssertThrowsError(try file.save()) { error in
            guard case LargeFileSaveError.unencodableCharacters(let samples) = error else {
                XCTFail("应抛出 unencodableCharacters 错误，实际为: \(error)")
                return
            }
            XCTAssertEqual(samples.first?.character, "🚀")
        }

        try file.save(forceUTF8: true)
        XCTAssertEqual(file.format.encoding, .utf8)
        let reopened = LargeFile(url: url)
        XCTAssertEqual(reopened.lineText(at: 0), "普通中文 🚀 火箭")
    }

    // MARK: - 阶段 1 收尾:编码转换保真(问题 1)

    /// 多行中文 GBK 文件：只编辑一行后改存 UTF-8，未改动的中文行必须保持正确
    func testForceUTF8KeepsUntouchedGBKLines() throws {
        let gbk = TextEncoding.gb18030.stringEncoding
        let url = try writeTemp("gbk-multi.txt", data: "甲乙丙丁\r\n戊己庚辛\r\n壬癸子丑\r\n".data(using: gbk)!)
        let file = LargeFile(url: url)
        file.setLine(1, text: "戊己 🚀 庚辛")
        XCTAssertThrowsError(try file.save())
        try file.save(forceUTF8: true)
        XCTAssertEqual(try Data(contentsOf: url), Data("甲乙丙丁\r\n戊己 🚀 庚辛\r\n壬癸子丑\r\n".utf8))
    }

    /// 保存失败不得污染格式：unencodable 抛错后 format 仍是原编码
    func testFailedSaveDoesNotMutateFormat() throws {
        let gbk = TextEncoding.gb18030.stringEncoding
        let url = try writeTemp("gbk-fmt.txt", data: "中文\n".data(using: gbk)!)
        let file = LargeFile(url: url)
        file.setLine(0, text: "中文🚀")
        XCTAssertThrowsError(try file.save(forceUTF8: false))
        XCTAssertEqual(file.format.encoding, .gb18030)
        XCTAssertEqual(file.lineText(at: 0), "中文🚀")
    }

    // MARK: - 阶段 1 收尾:UTF-16 严格转码(问题 2)

    /// 含 emoji 的 UTF-16 往返；另有代理对恰好跨越 1 MB 分块边界的文件，往返字节必须一致
    func testUTF16RoundTripIncludingChunkBoundarySurrogatePair() throws {
        for (name, header, enc) in [("le.txt", Data([0xFF, 0xFE]), String.Encoding.utf16LittleEndian),
                                    ("be.txt", Data([0xFE, 0xFF]), String.Encoding.utf16BigEndian)] {
            // 524287 个 ASCII 单元 + 1 个 emoji(2 单元)：高代理项正好落在第 524288 个单元（块尾），低代理项在下一块
            let first = String(repeating: "a", count: 524_287) + "😀\r\n"
            let text = first + "第二行 🚀\r\n第三行\r\n"
            let original = header + text.data(using: enc)!
            let url = try writeTemp(name, data: original)
            let file = LargeFile(url: url)
            XCTAssertFalse(file.isReadOnlyIncomplete, name)
            XCTAssertEqual(file.lineText(at: 0), String(repeating: "a", count: 524_287) + "😀", name)
            XCTAssertEqual(file.lineText(at: 1), "第二行 🚀", name)
            try file.save()
            XCTAssertEqual(try Data(contentsOf: url), original, "UTF-16 往返失败: \(name)")
        }
    }

    /// 孤立代理项：不得静默丢内容，必须只读降级且禁止保存，磁盘文件字节不变
    func testUTF16LoneSurrogateOpensReadOnlyAndRefusesSave() throws {
        let original = Data([0xFF, 0xFE, 0x41, 0x00, 0x00, 0xD8, 0x42, 0x00])   // A, 孤立高代理项, B
        let url = try writeTemp("lone.txt", data: original)
        let file = LargeFile(url: url)
        XCTAssertTrue(file.isReadOnlyIncomplete)
        XCTAssertNotNil(file.openIssue)
        XCTAssertTrue(file.needsEncodingPrompt)
        XCTAssertThrowsError(try file.save()) { error in
            XCTAssertEqual(error as? LargeFileSaveError, .readOnlyIncomplete)
        }
        XCTAssertThrowsError(try file.save(forceUTF8: true))
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    /// 奇数字节（截断的 UTF-16）同样降级为只读
    func testUTF16OddLengthOpensReadOnly() throws {
        let original = Data([0xFF, 0xFE, 0x41, 0x00, 0x42])
        let url = try writeTemp("odd.txt", data: original)
        let file = LargeFile(url: url)
        XCTAssertTrue(file.isReadOnlyIncomplete)
        XCTAssertThrowsError(try file.save())
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    /// 转码失败时不得遗留半成品缓存文件；启动清理能删除遗留缓存
    func testStaleCachePurge() throws {
        AppPaths.ensure()
        let stale = AppPaths.cache.appendingPathComponent("stale-\(UUID().uuidString).utf8")
        FileManager.default.createFile(atPath: stale.path, contents: Data("x".utf8))
        LargeFile.purgeStaleCaches()
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
    }

    // MARK: - 阶段 1 收尾:保存不破坏原文件(问题 3)

    /// 目标目录不可写：保存抛错，原文件字节不变，不遗留临时文件
    func testFailedSaveKeepsOriginalAndLeavesNoTempFile() throws {
        let dir = tempDir.appendingPathComponent("ro-dir")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("keep.txt")
        try Data("keep me\n".utf8).write(to: url)
        let file = LargeFile(url: url)
        file.setLine(0, text: "changed")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path) }

        XCTAssertThrowsError(try file.save())
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        XCTAssertEqual(try Data(contentsOf: url), Data("keep me\n".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["keep.txt"])
    }

    /// 另存为到尚不存在的路径（走 moveItem 分支）
    func testSaveToNewPath() throws {
        let url = try writeTemp("src.txt", data: Data("one\ntwo\n".utf8))
        let file = LargeFile(url: url)
        file.setLine(1, text: "TWO")
        let dest = tempDir.appendingPathComponent("dest.txt")
        try file.save(to: dest)
        XCTAssertEqual(try Data(contentsOf: dest), Data("one\nTWO\n".utf8))
        XCTAssertEqual(try Data(contentsOf: url), Data("one\ntwo\n".utf8))
    }
}

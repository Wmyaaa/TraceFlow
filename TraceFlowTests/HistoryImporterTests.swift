import XCTest
import SQLite3
@testable import TraceFlow

final class HistoryImporterTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tf-paste-import-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func exec(_ db: OpaquePointer, _ sql: String) {
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
    }

    /// 构造包含 Paste 核心表结构（Z_PRIMARYKEY / ZAPPLICATION / ZSNIPPETLIST / Z_6LISTS / ZSNIPPET / ZSNIPPETDATA）的测试库
    private func makeSyntheticPasteDB() throws -> URL {
        let dbURL = dir.appendingPathComponent("Paste 2.db")
        var ptr: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &ptr), SQLITE_OK)
        let db = ptr!
        defer { sqlite3_close(db) }

        exec(db, """
            CREATE TABLE Z_PRIMARYKEY (Z_ENT INTEGER PRIMARY KEY, Z_NAME VARCHAR, Z_SUPER INTEGER, Z_MAX INTEGER);
            CREATE TABLE ZAPPLICATION (Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, Z_OPT INTEGER, ZCOLOR INTEGER, ZBUNDLEIDENTIFIER VARCHAR, ZNAME VARCHAR, ZICON BLOB);
            CREATE TABLE ZSNIPPETLIST (Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, Z_OPT INTEGER, ZDISPLAYORDER INTEGER, ZCAPACITY INTEGER, ZCOLOR INTEGER, ZIDENTIFIER VARCHAR, ZNAME VARCHAR);
            CREATE TABLE Z_6LISTS (Z_6SNIPPETS INTEGER, Z_13LISTS INTEGER, PRIMARY KEY (Z_6SNIPPETS, Z_13LISTS));
            CREATE TABLE ZSNIPPETDATA (Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, Z_OPT INTEGER, ZSNIPPET INTEGER, Z6_SNIPPET INTEGER, ZPASTEBOARDITEMS BLOB);
            CREATE TABLE ZSNIPPET (Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, Z_OPT INTEGER, ZDISPLAYORDERINPINBOARD INTEGER, ZDATA INTEGER, ZDEVICE INTEGER, ZSOURCEAPPLICATION INTEGER, ZCOLOR INTEGER, ZNUMBEROFFILES INTEGER, ZTOTALSIZE INTEGER, ZTEXTLENGTH INTEGER, ZCREATEDAT TIMESTAMP, ZTIMESTAMP TIMESTAMP, ZCHECKSUM VARCHAR, ZTITLE VARCHAR, ZPATH VARCHAR, ZIMAGESIZE VARCHAR, ZURLNAME VARCHAR, ZURL BLOB, ZPREVIEW2 BLOB, ZPREVIEW BLOB, ZPREVIEW1 BLOB);

            INSERT INTO Z_PRIMARYKEY VALUES (1,'Application',0,1),(6,'Snippet',0,10),(7,'ColorSnippet',6,0),(8,'FileSnippet',6,0),(9,'ImageSnippet',6,0),(10,'LinkSnippet',6,0),(11,'TextSnippet',6,0),(12,'SnippetData',0,10),(13,'SnippetList',0,2),(14,'PasteboardHistory',13,0),(15,'Pinboard',13,0);
            INSERT INTO ZAPPLICATION VALUES (1,1,1,0,'com.apple.Safari','Safari浏览器',NULL);
            INSERT INTO ZSNIPPETLIST VALUES (1,15,1,1,NULL,4294926940,'useful_links','Useful Links');
            INSERT INTO ZSNIPPETLIST VALUES (2,14,1,0,0,NULL,'sharedPasteboardHistory','Clipboard History');
            """)

        // 1) TextSnippet，使用 ZPREVIEW2 (NSAttributedString) 回退，且挂在 Pinboard #1
        let attrData = try NSKeyedArchiver.archivedData(withRootObject: NSAttributedString(string: "Hello Paste -> TraceFlow"), requiringSecureCoding: false)
        // 2) LinkSnippet，使用 ZURL (NSURL)
        let urlData = try NSKeyedArchiver.archivedData(withRootObject: NSURL(string: "https://example.com/docs")!, requiringSecureCoding: false)
        // 3) ColorSnippet，使用 ZCOLOR = 0xFF3B82F6
        // 4) TextSnippet，使用 0x02 外部存储引用但缺少 _EXTERNAL_DATA 目录 -> 应优雅回退 ZPREVIEW2
        var extRef = Data([0x02])
        extRef.append(Data("11111111-2222-3333-4444-555555555555".utf8))
        extRef.append(0x00)
        let extFallbackAttr = try NSKeyedArchiver.archivedData(withRootObject: NSAttributedString(string: "External Fallback Text"), requiringSecureCoding: false)

        let insertSnippetSQL = "INSERT INTO ZSNIPPET (Z_PK,Z_ENT,ZDATA,ZSOURCEAPPLICATION,ZCOLOR,ZCREATEDAT,ZCHECKSUM,ZURL,ZPREVIEW2) VALUES (?,?,?,?,?,?,?,?,?)"
        let insertDataSQL = "INSERT INTO ZSNIPPETDATA (Z_PK,Z_ENT,ZSNIPPET,ZPASTEBOARDITEMS) VALUES (?,?,?,?)"

        func insertRow(pk: Int, ent: Int, color: Int64?, createdAt: Double, checksum: String, zurl: Data?, zpreview2: Data?, pbBlob: Data?) {
            var s1: OpaquePointer?
            sqlite3_prepare_v2(db, insertDataSQL, -1, &s1, nil)
            sqlite3_bind_int(s1, 1, Int32(pk))
            sqlite3_bind_int(s1, 2, 12)
            sqlite3_bind_int(s1, 3, Int32(pk))
            if let b = pbBlob {
                _ = b.withUnsafeBytes { sqlite3_bind_blob(s1, 4, $0.baseAddress, Int32(b.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
            } else {
                sqlite3_bind_null(s1, 4)
            }
            XCTAssertEqual(sqlite3_step(s1), SQLITE_DONE)
            sqlite3_finalize(s1)

            var s2: OpaquePointer?
            sqlite3_prepare_v2(db, insertSnippetSQL, -1, &s2, nil)
            sqlite3_bind_int(s2, 1, Int32(pk))
            sqlite3_bind_int(s2, 2, Int32(ent))
            sqlite3_bind_int(s2, 3, Int32(pk))
            sqlite3_bind_int(s2, 4, 1)
            if let c = color { sqlite3_bind_int64(s2, 5, c) } else { sqlite3_bind_null(s2, 5) }
            sqlite3_bind_double(s2, 6, createdAt)
            sqlite3_bind_text(s2, 7, checksum, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            if let u = zurl {
                _ = u.withUnsafeBytes { sqlite3_bind_blob(s2, 8, $0.baseAddress, Int32(u.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
            } else { sqlite3_bind_null(s2, 8) }
            if let p = zpreview2 {
                _ = p.withUnsafeBytes { sqlite3_bind_blob(s2, 9, $0.baseAddress, Int32(p.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
            } else { sqlite3_bind_null(s2, 9) }
            XCTAssertEqual(sqlite3_step(s2), SQLITE_DONE)
            sqlite3_finalize(s2)
        }

        insertRow(pk: 1, ent: 11, color: nil, createdAt: 798_000_000, checksum: "ck-1", zurl: nil, zpreview2: attrData, pbBlob: nil)
        insertRow(pk: 2, ent: 10, color: nil, createdAt: 798_000_010, checksum: "ck-2", zurl: urlData, zpreview2: nil, pbBlob: nil)
        insertRow(pk: 3, ent: 7,  color: 0xFF3B82F6, createdAt: 798_000_020, checksum: "ck-3", zurl: nil, zpreview2: nil, pbBlob: nil)
        insertRow(pk: 4, ent: 11, color: nil, createdAt: 798_000_030, checksum: "ck-4", zurl: nil, zpreview2: extFallbackAttr, pbBlob: extRef)
        exec(db, "INSERT INTO Z_6LISTS VALUES (1, 1), (2, 1), (1, 2);")

        return dbURL
    }

    func testParsePasteCoreDataSchemaMappingAndDeduplication() throws {
        let dbURL = try makeSyntheticPasteDB()
        let first = try HistoryImporter.parseDatabase(at: dbURL, options: HistoryImportOptions())

        XCTAssertEqual(first.source, .paste)
        XCTAssertEqual(first.records.count, 4)
        XCTAssertEqual(first.summary.previewFallbackCount, 1)
        XCTAssertEqual(first.summary.importedTagsCount, 1)

        // 验证 TextSnippet + Pinboard 标签 + 收藏 + 来源应用 + Core Data 时间戳
        let textRec = first.records[0]
        XCTAssertEqual(textRec.item.id, "PASTE-ck-1")
        XCTAssertEqual(textRec.item.kind, .text)
        XCTAssertEqual(textRec.item.plain, "Hello Paste -> TraceFlow")
        XCTAssertEqual(textRec.item.sourceName, "Safari浏览器")
        XCTAssertEqual(textRec.item.sourceBundleID, "com.apple.Safari")
        XCTAssertEqual(textRec.tags, ["Useful Links"])
        XCTAssertEqual(textRec.tagColors["Useful Links"], .red)
        XCTAssertTrue(textRec.item.isFavorite)
        XCTAssertEqual(textRec.item.createdAt, Date(timeIntervalSinceReferenceDate: 798_000_000))

        // 验证 LinkSnippet
        let linkRec = first.records[1]
        XCTAssertEqual(linkRec.item.kind, .link)
        XCTAssertEqual(linkRec.item.plain, "https://example.com/docs")
        XCTAssertEqual(linkRec.item.sourceURL, "https://example.com/docs")

        // 验证 ColorSnippet
        let colorRec = first.records[2]
        XCTAssertEqual(colorRec.item.plain, "#3B82F6")
        XCTAssertFalse(colorRec.item.isFavorite)

        // 验证 0x02 缺失外部数据时的回退
        XCTAssertEqual(first.records[3].item.plain, "External Fallback Text")

        // 验证重复导入去重
        let existing = Set(first.records.map(\.item.id))
        let second = try HistoryImporter.parseDatabase(at: dbURL, options: HistoryImportOptions(), existingIDs: existing)
        XCTAssertEqual(second.records.count, 0)
        XCTAssertEqual(second.summary.skippedDuplicateCount, 4)
    }

    func testNearestTagColorMapping() {
        XCTAssertEqual(HistoryImporter.nearestTagColor(argb: 0xFFFF625C), .red)
        XCTAssertEqual(HistoryImporter.nearestTagColor(argb: 0xFF83E163), .green)
        XCTAssertEqual(HistoryImporter.nearestTagColor(argb: 0xFF0A84FF), .blue)
    }

    // MARK: - 剪贴板备份导出与回流导入测试

    private func makeSyntheticTraceFlowDB() throws -> (dbURL: URL, mediaDir: URL, thumbDir: URL) {
        let root = dir.appendingPathComponent("tf-src-\(UUID().uuidString)", isDirectory: true)
        let mediaDir = root.appendingPathComponent("media", isDirectory: true)
        let thumbDir = root.appendingPathComponent("thumbnails", isDirectory: true)
        try FileManager.default.createDirectory(at: mediaDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: thumbDir, withIntermediateDirectories: true)

        let dbURL = root.appendingPathComponent("traceflow.sqlite")
        var ptr: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &ptr), SQLITE_OK)
        let db = ptr!
        defer { sqlite3_close(db) }

        exec(db, """
            CREATE TABLE Clipboard_Items (id TEXT PRIMARY KEY, kind TEXT NOT NULL, plain TEXT NOT NULL DEFAULT '', primary_path TEXT, media_file TEXT, thumbnail_file TEXT, source_name TEXT NOT NULL DEFAULT '', source_bundle_id TEXT NOT NULL DEFAULT '', source_url TEXT, uti TEXT NOT NULL DEFAULT '', byte_count INTEGER NOT NULL DEFAULT 0, created_at REAL NOT NULL, is_favorite INTEGER NOT NULL DEFAULT 0, bookmark BLOB);
            CREATE TABLE Tags (name TEXT PRIMARY KEY, color TEXT);
            CREATE TABLE Item_Tags (item_id TEXT NOT NULL, tag_name TEXT NOT NULL, PRIMARY KEY (item_id, tag_name));
            CREATE TABLE Documents (id TEXT PRIMARY KEY, title TEXT NOT NULL, path TEXT NOT NULL, bookmark BLOB, created_at REAL NOT NULL, updated_at REAL NOT NULL, line_count INTEGER NOT NULL DEFAULT 0, byte_count INTEGER NOT NULL DEFAULT 0);
            CREATE TABLE Lineage_Edges (id INTEGER PRIMARY KEY AUTOINCREMENT, source_id TEXT NOT NULL, target_id TEXT NOT NULL, relation_type TEXT NOT NULL, document_id TEXT NOT NULL, anchor_id TEXT NOT NULL DEFAULT '', created_at REAL NOT NULL);
            CREATE TABLE Anchors (id TEXT PRIMARY KEY, clip_id TEXT NOT NULL, document_id TEXT NOT NULL, line_no INTEGER NOT NULL DEFAULT 0, label TEXT NOT NULL DEFAULT '', created_at REAL NOT NULL);

            INSERT INTO Tags VALUES ('重要', 'red'), ('临时', 'gray');
            INSERT INTO Clipboard_Items VALUES ('CLIP-A', 'image', '图片 · 4 KB', NULL, 'media-CLIP-A.png', 'thumb-CLIP-A.png', 'Preview', 'com.apple.Preview', NULL, 'public.png', 4096, 1730000000, 1, NULL);
            INSERT INTO Clipboard_Items VALUES ('CLIP-B', 'text', '普通文本条目', NULL, NULL, NULL, 'Xcode', 'com.apple.dt.Xcode', NULL, 'public.utf8-plain-text', 18, 1730000100, 0, NULL);
            INSERT INTO Item_Tags VALUES ('CLIP-A', '重要'), ('CLIP-B', '临时');
            """)

        try Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A]).write(to: mediaDir.appendingPathComponent("media-CLIP-A.png"))
        try Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01]).write(to: thumbDir.appendingPathComponent("thumb-CLIP-A.png"))
        return (dbURL, mediaDir, thumbDir)
    }

    func testExportZipBackupAndReimportRoundTrip() throws {
        let src = try makeSyntheticTraceFlowDB()
        let zipURL = dir.appendingPathComponent("backup.zip")

        let summary = try HistoryImporter.exportBackup(
            fromSnapshot: src.dbURL,
            mediaRoot: src.mediaDir,
            thumbnailRoot: src.thumbDir,
            to: zipURL,
            options: ClipboardBackupOptions(includeAttachments: true, onlyFavorites: false)
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: zipURL.path))
        XCTAssertEqual(summary.clipCount, 2)
        XCTAssertEqual(summary.tagCount, 2)
        XCTAssertEqual(summary.attachmentCount, 2)
        XCTAssertGreaterThan(summary.byteCount, 0)

        // 直接使用导入器读取 .zip 迁移包，验证完整闭环还原
        let parsed = try HistoryImporter.parseDatabase(at: zipURL, options: HistoryImportOptions())
        XCTAssertEqual(parsed.source, .traceFlow)
        XCTAssertEqual(parsed.records.count, 2)
        let fav = parsed.records.first { $0.item.id == "CLIP-A" }
        XCTAssertEqual(fav?.item.isFavorite, true)
        XCTAssertEqual(fav?.tags, ["重要"])
        XCTAssertEqual(fav?.tagColors["重要"], .red)
        XCTAssertEqual(fav?.item.mediaFile, "media-CLIP-A.png")
    }

    func testExportStandaloneSQLiteOnlyFavorites() throws {
        let src = try makeSyntheticTraceFlowDB()
        let sqliteURL = dir.appendingPathComponent("fav-only.sqlite")

        let summary = try HistoryImporter.exportBackup(
            fromSnapshot: src.dbURL,
            mediaRoot: src.mediaDir,
            thumbnailRoot: src.thumbDir,
            to: sqliteURL,
            options: ClipboardBackupOptions(includeAttachments: false, onlyFavorites: true)
        )
        XCTAssertEqual(summary.clipCount, 1)
        XCTAssertEqual(summary.tagCount, 1)
        XCTAssertEqual(summary.attachmentCount, 0)

        let parsed = try HistoryImporter.parseDatabase(at: sqliteURL, options: HistoryImportOptions())
        XCTAssertEqual(parsed.records.count, 1)
        XCTAssertEqual(parsed.records[0].item.id, "CLIP-A")
        XCTAssertEqual(parsed.records[0].tags, ["重要"])
    }

    // MARK: - 应用图标边缘主色提取与 Paste ZICON / ZCOLOR 缓存测试

    private func makeSolidIconPNG(r: UInt8, g: UInt8, b: UInt8, borderPadding: Int = 2) -> (image: NSImage, png: Data) {
        let size = 32
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: size,
            pixelsHigh: size,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: size * 4,
            bitsPerPixel: 32
        )!
        let data = rep.bitmapData!
        memset(data, 0, size * size * 4)
        for y in borderPadding..<(size - borderPadding) {
            for x in borderPadding..<(size - borderPadding) {
                let offset = (y * size + x) * 4
                // 中间区域画白色，外圈画目标色，模拟 macOS App 图标外框配色
                let isCenter = (x >= 10 && x < 22 && y >= 10 && y < 22)
                data[offset] = isCenter ? 255 : r
                data[offset + 1] = isCenter ? 255 : g
                data[offset + 2] = isCenter ? 255 : b
                data[offset + 3] = 255
            }
        }
        let png = rep.representation(using: .png, properties: [:])!
        let img = NSImage(data: png)!
        return (img, png)
    }

    func testExtractEdgeColorSkipsTransparentMarginAndWhiteCenter() {
        // 模拟微信绿图标（外圈透明留白 + 绿色轮廓 + 白色中心图案）
        let (img, _) = makeSolidIconPNG(r: 7, g: 193, b: 96, borderPadding: 3)
        guard let hex = AppIconCache.extractEdgeColor(from: img) else {
            XCTFail("应成功从图标边缘提取主色")
            return
        }
        let r = Int((hex >> 16) & 0xFF)
        let g = Int((hex >> 8) & 0xFF)
        let b = Int(hex & 0xFF)
        XCTAssertLessThan(abs(r - 7), 20)
        XCTAssertLessThan(abs(g - 193), 20)
        XCTAssertLessThan(abs(b - 96), 20)
    }

    func testCacheImportedPasteAppIconAndColor() throws {
        let iconsDir = dir.appendingPathComponent("app-icons-test", isDirectory: true)
        let (_, pngData) = makeSolidIconPNG(r: 59, g: 130, b: 246)
        let bundleID = "com.example.uninstalled.app"

        AppIconCache.shared.cacheImportedApp(
            bundleID: bundleID,
            appName: "LegacyApp",
            iconData: pngData,
            argbColor: 0xFF3B82F6,
            directory: iconsDir
        )

        let savedPNG = iconsDir.appendingPathComponent("\(bundleID).png")
        XCTAssertTrue(FileManager.default.fileExists(atPath: savedPNG.path))

        let colorsURL = iconsDir.appendingPathComponent("colors.json")
        let jsonData = try Data(contentsOf: colorsURL)
        let dict = try JSONDecoder().decode([String: String].self, from: jsonData)
        XCTAssertEqual(dict[bundleID], "#3B82F6")
    }

    // MARK: - 自定义数据块宽度与单行标签自适应测试

    func testClipboardCardWidthClamping() {
        XCTAssertEqual(ClipboardCardLayout.clamp(120), ClipboardCardLayout.minWidth)
        XCTAssertEqual(ClipboardCardLayout.clamp(320), 320)
        XCTAssertEqual(ClipboardCardLayout.clamp(999), ClipboardCardLayout.maxWidth)
    }

    func testCardTagLayoutAdaptsVisibleCountToWidth() {
        let tags = ["Swift", "SQL", "后端架构", "生产配置", "API文档", "归档"]

        let narrow = CardTagLayout.fit(tags: tags, cardWidth: 220, hasLineage: false)
        let standard = CardTagLayout.fit(tags: tags, cardWidth: 300, hasLineage: false)
        let wide = CardTagLayout.fit(tags: tags, cardWidth: 440, hasLineage: false)
        let wideWithLineage = CardTagLayout.fit(tags: tags, cardWidth: 440, hasLineage: true)

        XCTAssertGreaterThanOrEqual(narrow.visibleTags.count, 1)
        XCTAssertEqual(narrow.visibleTags.count + narrow.overflowCount, tags.count)
        XCTAssertGreaterThanOrEqual(standard.visibleTags.count, narrow.visibleTags.count)
        XCTAssertGreaterThan(wide.visibleTags.count, narrow.visibleTags.count)
        XCTAssertLessThanOrEqual(wideWithLineage.visibleTags.count, wide.visibleTags.count)
        XCTAssertGreaterThan(wide.maxChipWidth, narrow.maxChipWidth)
    }

    // MARK: - 图片内容区智能预览与 ImageIO 原比例降采样测试

    func testImagePreviewClassificationAndUltraWideLeftZoomLayout() {
        let container = CGSize(width: 276, height: 175)

        // 1. 超宽文字截图（1400×300）：应分类为 ultraWide，适度放大 + 靠左对齐 + 右侧渐隐
        let wide = ClipImagePreviewLayout.compute(
            containerSize: container,
            pixelSize: CGSize(width: 1400, height: 300),
            hasTransparency: false
        )
        XCTAssertEqual(wide.mode, .ultraWide)
        XCTAssertEqual(wide.alignment, .leading)
        XCTAssertTrue(wide.showRightFade)
        XCTAssertFalse(wide.showBottomFade)
        XCTAssertFalse(wide.showCheckerboard)
        let pureFitHeight = container.width / (1400.0 / 300.0)
        XCTAssertGreaterThan(wide.renderSize.height, pureFitHeight * 1.5, "超宽截图应适度放大而非缩成极细条")
        XCTAssertLessThanOrEqual(wide.renderSize.height, container.height)

        // 2. 超长竖图（400×1600）：铺满宽度 + 顶部对齐 + 底部渐隐
        let tall = ClipImagePreviewLayout.compute(
            containerSize: container,
            pixelSize: CGSize(width: 400, height: 1600),
            hasTransparency: false
        )
        XCTAssertEqual(tall.mode, .ultraTall)
        XCTAssertEqual(tall.alignment, .top)
        XCTAssertTrue(tall.showBottomFade)
        XCTAssertEqual(tall.renderSize.width, container.width, accuracy: 1.0)

        // 3. 常规截图（1200×800）：铺满裁切
        let standard = ClipImagePreviewLayout.compute(
            containerSize: container,
            pixelSize: CGSize(width: 1200, height: 800),
            hasTransparency: false
        )
        XCTAssertEqual(standard.mode, .standard)
        XCTAssertFalse(standard.showRightFade)
        XCTAssertFalse(standard.showBottomFade)

        // 4. 透明通道素材：居中完整展示 + 棋盘格底纹
        let transparent = ClipImagePreviewLayout.compute(
            containerSize: container,
            pixelSize: CGSize(width: 512, height: 512),
            hasTransparency: true
        )
        XCTAssertEqual(transparent.mode, .transparent)
        XCTAssertTrue(transparent.showCheckerboard)
        XCTAssertLessThanOrEqual(transparent.renderSize.width, container.width - 15)
        XCTAssertLessThanOrEqual(transparent.renderSize.height, container.height - 15)
    }

    func testMediaPreviewCachePreservesAspectRatioAndDetectsRealResolution() throws {
        // 生成一张 600×120 不透明超宽测试图，验证 ImageIO 解码保留真实像素尺寸与宽高比，且不误判透明
        let w = 600, h = 120
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: w,
            pixelsHigh: h,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: w * 4,
            bitsPerPixel: 32
        )!
        let buf = rep.bitmapData!
        for i in 0..<(w * h) {
            buf[i * 4] = 240
            buf[i * 4 + 1] = 244
            buf[i * 4 + 2] = 248
            buf[i * 4 + 3] = 255
        }
        let pngData = rep.representation(using: .png, properties: [:])!
        let imgURL = dir.appendingPathComponent("wide-snippet.png")
        try pngData.write(to: imgURL)

        guard let entry = ClipMediaPreviewCache.decodeEntry(from: imgURL) else {
            XCTFail("应成功解码超宽图片")
            return
        }
        XCTAssertEqual(entry.pixelSize, CGSize(width: 600, height: 120))
        XCTAssertEqual(entry.resolutionLabel, "600×120")
        XCTAssertFalse(entry.hasTransparency, "全不透明 Alpha=255 的 PNG 截屏不应误判为透明素材")

        // 验证无补边缩略图保持原比例（5:1），绝不垫成 256×256 正方形
        guard let thumbPNG = ClipMediaPreviewCache.makeAspectPreservingThumbnailPNG(from: pngData, maxPixelSize: 300),
              let thumbRep = NSBitmapImageRep(data: thumbPNG) else {
            XCTFail("应成功生成原比例缩略图")
            return
        }
        XCTAssertEqual(thumbRep.pixelsWide, 300)
        XCTAssertEqual(thumbRep.pixelsHigh, 60)
    }
}

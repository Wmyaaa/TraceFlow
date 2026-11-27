import Foundation
import AppKit
import SQLite3

// MARK: - 剪贴板备份导出模型与配置

struct ClipboardBackupOptions: Equatable {
    /// true: 打包为包含 traceflow.sqlite + media/ + thumbnails/ + manifest.json 的 .zip 迁移包
    /// false: 仅导出独立 traceflow.sqlite 单文件
    var includeAttachments: Bool = true
    /// 仅导出已收藏的条目
    var onlyFavorites: Bool = false
}

struct ClipboardBackupManifest: Codable, Equatable {
    var format: String = "traceflow.clipboard.backup"
    var version: Int = 1
    var exportedAt: Date
    var clipCount: Int
    var tagCount: Int
    var mediaCount: Int
    var thumbnailCount: Int
    var onlyFavorites: Bool
    var includesAttachments: Bool
}

struct ClipboardBackupSummary: Equatable {
    var destinationURL: URL
    var clipCount: Int
    var tagCount: Int
    var attachmentCount: Int
    var byteCount: Int64
    var includesAttachments: Bool

    var descriptionText: String {
        var parts: [String] = ["已导出 \(clipCount) 条记录"]
        if tagCount > 0 { parts.append("\(tagCount) 个标签") }
        if includesAttachments { parts.append("\(attachmentCount) 个附件") }
        let sizeText = Int(min(byteCount, Int64(Int.max))).tfBytes()
        return parts.joined(separator: " · ") + "（\(sizeText)）"
    }
}

enum ClipboardBackupError: LocalizedError {
    case emptyClipboard
    case sqliteSnapshotFailed(String)
    case archiveFailed(String)
    case databaseNotFoundInArchive

    var errorDescription: String? {
        switch self {
        case .emptyClipboard:
            return "当前没有符合条件的剪贴板记录可导出"
        case .sqliteSnapshotFailed(let detail):
            return "生成数据库快照失败：\(detail)"
        case .archiveFailed(let detail):
            return "打包/解压备份文件失败：\(detail)"
        case .databaseNotFoundInArchive:
            return "压缩包中未找到可导入的 SQLite 数据库（如 traceflow.sqlite 或 Paste 2.db）"
        }
    }
}

// MARK: - 历史数据导入模型与配置

enum HistoryImportSourceKind: String {
    case paste = "Paste (Core Data)"
    case traceFlow = "TraceFlow 备份库"
}

struct HistoryImportOptions {
    var importPinboardsAsTags: Bool = true
    var markPinboardsAsFavorite: Bool = true
    var skipExisting: Bool = true
}

struct ImportedClipRecord {
    var item: ClipItem
    var bookmark: Data?
    var tags: [String]
    var tagColors: [String: TagColor]
}

struct HistoryImportSummary: Equatable {
    var sourceKind: HistoryImportSourceKind
    var totalFound: Int
    var importedCount: Int
    var skippedDuplicateCount: Int
    var previewFallbackCount: Int
    var failedCount: Int
    var importedTagsCount: Int

    var descriptionText: String {
        var parts: [String] = ["来源：\(sourceKind.rawValue)", "成功导入 \(importedCount) 条"]
        if skippedDuplicateCount > 0 { parts.append("跳过重复 \(skippedDuplicateCount) 条") }
        if previewFallbackCount > 0 { parts.append("预览回退 \(previewFallbackCount) 条") }
        if importedTagsCount > 0 { parts.append("同步标签 \(importedTagsCount) 个") }
        if failedCount > 0 { parts.append("跳过无效 \(failedCount) 条") }
        return parts.joined(separator: " · ")
    }
}

enum HistoryImportError: LocalizedError {
    case cannotOpenDatabase(String)
    case unsupportedSchema
    case emptyDatabase

    var errorDescription: String? {
        switch self {
        case .cannotOpenDatabase(let detail): return "无法打开数据库文件：\(detail)"
        case .unsupportedSchema: return "未识别的数据库结构（支持 TraceFlow 备份包 .zip / traceflow.sqlite 与 Paste 2.db）"
        case .emptyDatabase: return "该数据库中没有可导入的剪贴板记录"
        }
    }
}

// MARK: - PasteCore.PasteboardItem 反归档代理（不依赖 PasteCore 框架）

@objc(TF_PasteCorePasteboardItemProxy)
private final class PasteArchiveItem: NSObject, NSCoding {
    let types: [String]
    let dataByType: [String: Data]

    required init?(coder: NSCoder) {
        self.types = (coder.decodeObject(forKey: "types") as? [String]) ?? []
        if let dict = coder.decodeObject(forKey: "data") as? [String: Data] {
            self.dataByType = dict
        } else if let rawDict = coder.decodeObject(forKey: "data") as? NSDictionary {
            var converted: [String: Data] = [:]
            for (k, v) in rawDict {
                if let ks = k as? String, let vd = v as? Data {
                    converted[ks] = vd
                }
            }
            self.dataByType = converted
        } else {
            self.dataByType = [:]
        }
        super.init()
    }

    func encode(with coder: NSCoder) {}
}

// MARK: - 历史数据导入器（支持 Paste Core Data & TraceFlow SQLite）

enum HistoryImporter {

    /// 读取外部数据库并转换为待导入记录（可在后台线程执行，不直接修改主库）
    static func parseDatabase(at url: URL,
                              options: HistoryImportOptions = HistoryImportOptions(),
                              existingIDs: Set<String> = [],
                              onProgress: ((Int, Int) -> Void)? = nil) throws -> (source: HistoryImportSourceKind, records: [ImportedClipRecord], summary: HistoryImportSummary) {
        // 若选择的是 .zip 备份迁移包，先在临时目录解压并定位其中的 SQLite 数据库（连同 media/thumbnails 一起恢复）
        if url.pathExtension.lowercased() == "zip" {
            let extractDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("tf-import-zip-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: extractDir) }
            try runDitto(arguments: ["-x", "-k", url.path, extractDir.path])
            guard let innerDB = locateSQLiteDatabase(in: extractDir) else {
                throw ClipboardBackupError.databaseNotFoundInArchive
            }
            return try parseDatabase(at: innerDB, options: options, existingIDs: existingIDs, onProgress: onProgress)
        }

        // 以只读模式打开；若原库处于 WAL 锁定或只读目录无法建 shm，则复制到临时目录再读
        var tempCopy: URL?
        let openResult = openReadOnlySQLite(at: url)
        let db: OpaquePointer
        switch openResult {
        case .success(let ptr):
            db = ptr
        case .failure:
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("tf-import-\(UUID().uuidString).sqlite")
            try FileManager.default.copyItem(at: url, to: tmp)
            for ext in ["-wal", "-shm"] {
                let side = URL(fileURLWithPath: url.path + ext)
                if FileManager.default.fileExists(atPath: side.path) {
                    try? FileManager.default.copyItem(at: side, to: URL(fileURLWithPath: tmp.path + ext))
                }
            }
            tempCopy = tmp
            switch openReadOnlySQLite(at: tmp) {
            case .success(let ptr): db = ptr
            case .failure(let err):
                cleanupTemp(tmp)
                throw err
            }
        }
        defer {
            sqlite3_close(db)
            if let tmp = tempCopy { cleanupTemp(tmp) }
        }

        let tables = fetchTableNames(db)
        if tables.contains("ZSNIPPET") && tables.contains("ZSNIPPETDATA") {
            return try parsePasteDatabase(db, sourceURL: url, options: options, existingIDs: existingIDs, onProgress: onProgress)
        } else if tables.contains("Clipboard_Items") {
            return try parseTraceFlowDatabase(db, sourceURL: url, options: options, existingIDs: existingIDs, onProgress: onProgress)
        } else {
            throw HistoryImportError.unsupportedSchema
        }
    }

    // MARK: - Paste Core Data 解析

    private static func parsePasteDatabase(_ db: OpaquePointer,
                                           sourceURL: URL,
                                           options: HistoryImportOptions,
                                           existingIDs: Set<String>,
                                           onProgress: ((Int, Int) -> Void)?) throws -> (HistoryImportSourceKind, [ImportedClipRecord], HistoryImportSummary) {
        // 1. 动态读取 Z_PRIMARYKEY，兼容不同版本 Paste 的实体编号
        var entityNameByID: [Int: String] = [:]
        query(db, "SELECT Z_ENT, Z_NAME FROM Z_PRIMARYKEY") { stmt in
            entityNameByID[Int(sqlite3_column_int(stmt, 0))] = colString(stmt, 1)
        }
        let pinboardEntID = entityNameByID.first(where: { $0.value == "Pinboard" })?.key ?? 15

        // 2. 加载来源应用表 ZAPPLICATION，并顺带缓存 ZICON（128×128 PNG）与 ZCOLOR（32 位 ARGB 边缘主色）
        AppPaths.ensure()
        var apps: [Int: (name: String, bundleID: String)] = [:]
        let appCols = Set(fetchColumnNames(db, table: "ZAPPLICATION"))
        let hasColorCol = appCols.contains("ZCOLOR")
        let hasIconCol = appCols.contains("ZICON")
        let appSQL = "SELECT Z_PK, ZNAME, ZBUNDLEIDENTIFIER"
            + (hasColorCol ? ", ZCOLOR" : ", NULL")
            + (hasIconCol ? ", ZICON" : ", NULL")
            + " FROM ZAPPLICATION"
        query(db, appSQL) { stmt in
            let pk = Int(sqlite3_column_int64(stmt, 0))
            let name = colString(stmt, 1)
            let bundleID = colString(stmt, 2)
            let argbColor = sqlite3_column_type(stmt, 3) == SQLITE_NULL ? nil : Int64(sqlite3_column_int64(stmt, 3))
            let iconBlob = colBlob(stmt, 4)
            apps[pk] = (name, bundleID)
            if iconBlob != nil || argbColor != nil {
                AppIconCache.shared.cacheImportedApp(
                    bundleID: bundleID,
                    appName: name,
                    iconData: iconBlob,
                    argbColor: argbColor
                )
            }
        }

        // 3. 加载 Pinboard 列表（ZSNIPPETLIST + Z_6LISTS）
        var pinboards: [Int: (name: String, color: TagColor)] = [:]
        query(db, "SELECT Z_PK, Z_ENT, ZNAME, ZCOLOR FROM ZSNIPPETLIST") { stmt in
            let pk = Int(sqlite3_column_int64(stmt, 0))
            let ent = Int(sqlite3_column_int(stmt, 1))
            let name = colString(stmt, 2).trimmingCharacters(in: .whitespacesAndNewlines)
            guard ent == pinboardEntID, !name.isEmpty else { return }
            let colorInt = sqlite3_column_type(stmt, 3) == SQLITE_NULL ? nil : Int64(sqlite3_column_int64(stmt, 3))
            pinboards[pk] = (name, nearestTagColor(argb: colorInt))
        }

        var snippetPinboards: [Int: [(name: String, color: TagColor)]] = [:]
        let tableNames = fetchTableNames(db)
        if let joinTable = tableNames.first(where: { $0.hasPrefix("Z_") && $0.hasSuffix("LISTS") }) {
            let cols = fetchColumnNames(db, table: joinTable)
            if let snipCol = cols.first(where: { $0.contains("SNIPPET") }),
               let listCol = cols.first(where: { $0.contains("LIST") }) {
                query(db, "SELECT \"\(snipCol)\", \"\(listCol)\" FROM \"\(joinTable)\"") { stmt in
                    let spk = Int(sqlite3_column_int64(stmt, 0))
                    let lpk = Int(sqlite3_column_int64(stmt, 1))
                    if let pb = pinboards[lpk] {
                        snippetPinboards[spk, default: []].append(pb)
                    }
                }
            }
        }

        // 4. 探测同目录 Core Data 外部二进制数据目录（.<stem>_SUPPORT/_EXTERNAL_DATA）
        let externalDirs = candidateExternalDataDirectories(for: sourceURL)

        // 5. 统计总数并读取 ZSNIPPET JOIN ZSNIPPETDATA
        var totalRows = 0
        query(db, "SELECT COUNT(*) FROM ZSNIPPET") { stmt in
            totalRows = Int(sqlite3_column_int64(stmt, 0))
        }
        guard totalRows > 0 else { throw HistoryImportError.emptyDatabase }

        AppPaths.ensure()

        var records: [ImportedClipRecord] = []
        records.reserveCapacity(totalRows)
        var skippedDup = 0
        var previewFallback = 0
        var failed = 0
        var createdTagSet = Set<String>()
        var processed = 0

        let sql = """
            SELECT
                s.Z_PK, s.Z_ENT, s.ZSOURCEAPPLICATION, s.ZCOLOR,
                s.ZTOTALSIZE, s.ZCREATEDAT, s.ZTIMESTAMP, s.ZCHECKSUM,
                s.ZTITLE, s.ZPATH, s.ZURLNAME,
                s.ZURL, s.ZPREVIEW, s.ZPREVIEW1, s.ZPREVIEW2,
                d.ZPASTEBOARDITEMS
            FROM ZSNIPPET s
            LEFT JOIN ZSNIPPETDATA d ON s.ZDATA = d.Z_PK
            ORDER BY COALESCE(s.ZCREATEDAT, s.ZTIMESTAMP) ASC
            """

        query(db, sql) { stmt in
            processed += 1
            if processed % 50 == 0 || processed == totalRows {
                onProgress?(processed, totalRows)
            }

            let pk = Int(sqlite3_column_int64(stmt, 0))
            let entID = Int(sqlite3_column_int(stmt, 1))
            let entName = entityNameByID[entID] ?? "Snippet"
            let appPK = sqlite3_column_type(stmt, 2) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(stmt, 2))
            let colorARGB = sqlite3_column_type(stmt, 3) == SQLITE_NULL ? nil : Int64(sqlite3_column_int64(stmt, 3))
            let totalSize = sqlite3_column_type(stmt, 4) == SQLITE_NULL ? 0 : Int(sqlite3_column_int64(stmt, 4))
            let createdAtRaw = sqlite3_column_type(stmt, 5) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 5)
            let timestampRaw = sqlite3_column_type(stmt, 6) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 6)
            let checksum = colOptionalString(stmt, 7)
            let title = colOptionalString(stmt, 8)
            let path = colOptionalString(stmt, 9)
            let urlName = colOptionalString(stmt, 10)
            let zURLBlob = colBlob(stmt, 11)
            let zPreviewBlob = colBlob(stmt, 12)
            let zPreview1Blob = colBlob(stmt, 13)
            let zPreview2Blob = colBlob(stmt, 14)
            let zPasteboardBlob = colBlob(stmt, 15)

            // 稳定 ID：优先用 Paste 自带的 ZCHECKSUM，便于幂等去重
            let clipID: String
            if let ck = checksum, !ck.isEmpty {
                clipID = "PASTE-\(ck)"
            } else {
                clipID = "PASTE-PK-\(pk)"
            }

            if options.skipExisting && existingIDs.contains(clipID) {
                skippedDup += 1
                return
            }

            let appInfo = appPK.flatMap { apps[$0] }
            let sourceName = (appInfo?.name.isEmpty == false) ? appInfo!.name : "Paste 导入"
            let sourceBundleID = appInfo?.bundleID ?? ""
            // Core Data 时间戳以 2001-01-01 00:00:00 UTC 为参考纪元
            let createdAt = Date(timeIntervalSinceReferenceDate: createdAtRaw ?? timestampRaw ?? 0)

            // 解析 ZPASTEBOARDITEMS（0x01 内联 / 0x02 外部文件引用）
            let decodedPB = decodePasteboardItemsBlob(zPasteboardBlob, externalDirs: externalDirs)
            let mergedData = decodedPB.mergedData
            let orderedTypes = decodedPB.orderedTypes
            if decodedPB.usedExternalMissing {
                previewFallback += 1
            }

            // Pinboard -> 标签与收藏
            let pbs = snippetPinboards[pk] ?? []
            var tags: [String] = []
            var tagColors: [String: TagColor] = [:]
            if options.importPinboardsAsTags {
                for pb in pbs {
                    tags.append(pb.name)
                    tagColors[pb.name] = pb.color
                    createdTagSet.insert(pb.name)
                }
            }
            let isFavorite = options.markPinboardsAsFavorite && !pbs.isEmpty

            // 映射实体类型与正文 / 媒体 / 缩略图
            var kind: ClipKind = .text
            var plain: String = ""
            var primaryPath: String? = path
            var mediaFile: String? = nil
            var thumbnailFile: String? = nil
            var sourceURLStr: String? = nil
            var uti: String = "public.utf8-plain-text"
            var byteCount: Int = totalSize
            var bookmark: Data? = nil

            switch entName {
            case "LinkSnippet":
                kind = .link
                uti = "public.url"
                let urlFromArchive = decodeArchivedURL(zURLBlob)
                let urlFromPB = extractString(from: mergedData, utis: ["public.url", "public.utf8-plain-text", "public.text"])
                let finalURL = urlFromArchive ?? urlFromPB ?? title ?? urlName ?? ""
                sourceURLStr = finalURL.isEmpty ? nil : finalURL
                plain = finalURL
                byteCount = max(byteCount, plain.utf8.count)

            case "FileSnippet":
                kind = .file
                uti = "public.file-url"
                var filePaths = decodedPB.fileURLs.map(\.path)
                if filePaths.isEmpty, let p = path, !p.isEmpty {
                    filePaths = [p]
                }
                primaryPath = filePaths.first
                plain = filePaths.isEmpty ? (title ?? "文件") : filePaths.joined(separator: "\n")
                if let firstPath = primaryPath {
                    let fileURL = URL(fileURLWithPath: firstPath)
                    if FileManager.default.fileExists(atPath: firstPath) {
                        bookmark = (try? fileURL.bookmarkData(options: [.withSecurityScope],
                                                              includingResourceValuesForKeys: nil,
                                                              relativeTo: nil))
                            ?? (try? fileURL.bookmarkData(options: [],
                                                          includingResourceValuesForKeys: nil,
                                                          relativeTo: nil))
                    }
                }
                if let previewData = zPreviewBlob, let thumbName = saveThumbnailImage(previewData, id: clipID) {
                    thumbnailFile = thumbName
                }
                if byteCount == 0 { byteCount = plain.utf8.count }

            case "ImageSnippet":
                kind = .image
                let fullImg: (data: Data, uti: String)? =
                    mergedData["public.png"].map { ($0, "public.png") }
                    ?? mergedData["public.jpeg"].map { ($0, "public.jpeg") }
                    ?? mergedData["public.tiff"].map { ($0, "public.tiff") }
                if let img = fullImg {
                    uti = img.uti
                    byteCount = img.data.count
                    let ext = (img.uti == "public.jpeg") ? "jpg" : "png"
                    let name = "media-\(clipID).\(ext)"
                    if let pngData = normalizedPNGOrOriginal(img.data, keepAsIs: img.uti != "public.tiff") {
                        try? pngData.write(to: AppPaths.mediaURL(name), options: .atomic)
                        mediaFile = name
                    }
                    if let thumbSource = zPreview1Blob ?? fullImg?.data {
                        thumbnailFile = saveThumbnailImage(thumbSource, id: clipID)
                    }
                } else if let previewData = zPreview1Blob {
                    // 外部大文件不在本地时，回退保存 ZPREVIEW1 预览图
                    uti = "public.jpeg"
                    byteCount = previewData.count
                    let name = "media-\(clipID).jpg"
                    try? previewData.write(to: AppPaths.mediaURL(name), options: .atomic)
                    mediaFile = name
                    thumbnailFile = saveThumbnailImage(previewData, id: clipID)
                }
                plain = "图片 · \(max(1, byteCount / 1024)) KB"

            case "ColorSnippet":
                kind = .text
                uti = "public.utf8-plain-text"
                let textFromPB = extractString(from: mergedData, utis: ["public.utf8-plain-text", "public.text", "public.utf16-plain-text"])
                let hex = colorARGB.map { formatHexColor($0) } ?? ""
                plain = (textFromPB?.isEmpty == false) ? textFromPB! : hex
                byteCount = plain.utf8.count

            default:
                // TextSnippet / Snippet
                let pbPlain = extractString(from: mergedData, utis: ["public.utf8-plain-text", "public.text", "public.utf16-plain-text"])
                let previewPlain = decodeArchivedAttributedString(zPreview2Blob)
                let rtfData = mergedData["public.rtf"]
                let htmlData = mergedData["public.html"]

                if let text = pbPlain, !text.isEmpty {
                    plain = text
                } else if let text = previewPlain, !text.isEmpty {
                    plain = text
                } else if let rtf = rtfData, let attr = NSAttributedString(rtf: rtf, documentAttributes: nil) {
                    plain = attr.string
                } else if let html = htmlData, let rawHTML = String(data: html, encoding: .utf8) {
                    plain = rawHTML.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                } else if let t = title, !t.isEmpty {
                    plain = t
                }

                // 优先保存富文本/HTML 附件以保留原格式粘贴能力，但保留完整纯文本用于检索
                if let rtf = rtfData, !rtf.isEmpty, orderedTypes.first == "public.rtf" {
                    kind = .richText
                    uti = "public.rtf"
                    let name = "media-\(clipID).dat"
                    try? rtf.write(to: AppPaths.mediaURL(name), options: .atomic)
                    mediaFile = name
                    byteCount = rtf.count
                } else if let html = htmlData, !html.isEmpty, pbPlain == nil {
                    kind = .html
                    uti = "public.html"
                    let name = "media-\(clipID).dat"
                    try? html.write(to: AppPaths.mediaURL(name), options: .atomic)
                    mediaFile = name
                    byteCount = html.count
                } else {
                    kind = (entName == "Snippet" && plain.isEmpty) ? .other : .text
                    uti = orderedTypes.first ?? "public.utf8-plain-text"
                    byteCount = max(byteCount, plain.utf8.count)
                }
            }

            if plain.isEmpty && mediaFile == nil && primaryPath == nil {
                failed += 1
                return
            }

            let item = ClipItem(
                id: clipID,
                kind: kind,
                plain: plain,
                primaryPath: primaryPath,
                mediaFile: mediaFile,
                thumbnailFile: thumbnailFile,
                sourceName: sourceName,
                sourceBundleID: sourceBundleID,
                sourceURL: sourceURLStr,
                uti: uti,
                byteCount: byteCount,
                createdAt: createdAt,
                userTags: tags,
                isFavorite: isFavorite,
                hasBookmark: bookmark != nil
            )
            records.append(ImportedClipRecord(item: item, bookmark: bookmark, tags: tags, tagColors: tagColors))
        }

        let summary = HistoryImportSummary(
            sourceKind: .paste,
            totalFound: totalRows,
            importedCount: records.count,
            skippedDuplicateCount: skippedDup,
            previewFallbackCount: previewFallback,
            failedCount: failed,
            importedTagsCount: createdTagSet.count
        )
        return (.paste, records, summary)
    }

    // MARK: - TraceFlow 自有 SQLite 备份库解析

    private static func parseTraceFlowDatabase(_ db: OpaquePointer,
                                               sourceURL: URL,
                                               options: HistoryImportOptions,
                                               existingIDs: Set<String>,
                                               onProgress: ((Int, Int) -> Void)?) throws -> (HistoryImportSourceKind, [ImportedClipRecord], HistoryImportSummary) {
        var totalRows = 0
        query(db, "SELECT COUNT(*) FROM Clipboard_Items") { stmt in
            totalRows = Int(sqlite3_column_int64(stmt, 0))
        }
        guard totalRows > 0 else { throw HistoryImportError.emptyDatabase }

        var tagColorMap: [String: TagColor] = [:]
        query(db, "SELECT name, color FROM Tags") { stmt in
            tagColorMap[colString(stmt, 0)] = TagColor(rawValue: colString(stmt, 1)) ?? .blue
        }
        var itemTagsMap: [String: [String]] = [:]
        query(db, "SELECT item_id, tag_name FROM Item_Tags") { stmt in
            itemTagsMap[colString(stmt, 0), default: []].append(colString(stmt, 1))
        }

        AppPaths.ensure()
        let sourceRoot = sourceURL.deletingLastPathComponent()
        let srcMediaDir = sourceRoot.appendingPathComponent("media", isDirectory: true)
        let srcThumbDir = sourceRoot.appendingPathComponent("thumbnails", isDirectory: true)
        let srcIconsDir = sourceRoot.appendingPathComponent("app-icons", isDirectory: true)
        AppIconCache.shared.mergeCachedIcons(from: srcIconsDir)

        var records: [ImportedClipRecord] = []
        var skippedDup = 0
        var createdTagSet = Set<String>()
        var processed = 0

        let sql = """
            SELECT id, kind, plain, primary_path, media_file, thumbnail_file,
                   source_name, source_bundle_id, source_url, uti, byte_count,
                   created_at, is_favorite, bookmark
            FROM Clipboard_Items ORDER BY created_at ASC
            """
        query(db, sql) { stmt in
            processed += 1
            if processed % 50 == 0 || processed == totalRows { onProgress?(processed, totalRows) }

            let id = colString(stmt, 0)
            if options.skipExisting && existingIDs.contains(id) {
                skippedDup += 1
                return
            }

            let mediaFile = colOptionalString(stmt, 4)
            let thumbFile = colOptionalString(stmt, 5)
            if let m = mediaFile {
                let src = srcMediaDir.appendingPathComponent(m)
                let dst = AppPaths.mediaURL(m)
                if FileManager.default.fileExists(atPath: src.path), !FileManager.default.fileExists(atPath: dst.path) {
                    try? FileManager.default.copyItem(at: src, to: dst)
                }
            }
            if let t = thumbFile {
                let src = srcThumbDir.appendingPathComponent(t)
                let dst = AppPaths.thumbnailURL(t)
                if FileManager.default.fileExists(atPath: src.path), !FileManager.default.fileExists(atPath: dst.path) {
                    try? FileManager.default.copyItem(at: src, to: dst)
                }
            }

            let tags = itemTagsMap[id] ?? []
            var colors: [String: TagColor] = [:]
            for t in tags {
                colors[t] = tagColorMap[t] ?? .blue
                createdTagSet.insert(t)
            }
            let bookmark = colBlob(stmt, 13)
            let item = ClipItem(
                id: id,
                kind: ClipKind(rawValue: colString(stmt, 1)) ?? .other,
                plain: colString(stmt, 2),
                primaryPath: colOptionalString(stmt, 3),
                mediaFile: mediaFile,
                thumbnailFile: thumbFile,
                sourceName: colString(stmt, 6),
                sourceBundleID: colString(stmt, 7),
                sourceURL: colOptionalString(stmt, 8),
                uti: colString(stmt, 9),
                byteCount: Int(sqlite3_column_int64(stmt, 10)),
                createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 11)),
                userTags: tags,
                isFavorite: sqlite3_column_int(stmt, 12) != 0,
                hasBookmark: bookmark != nil
            )
            records.append(ImportedClipRecord(item: item, bookmark: bookmark, tags: tags, tagColors: colors))
        }

        let summary = HistoryImportSummary(
            sourceKind: .traceFlow,
            totalFound: totalRows,
            importedCount: records.count,
            skippedDuplicateCount: skippedDup,
            previewFallbackCount: 0,
            failedCount: 0,
            importedTagsCount: createdTagSet.count
        )
        return (.traceFlow, records, summary)
    }

    // MARK: - Core Data Blob & NSKeyedArchiver 解码辅助

    private struct DecodedPasteboard {
        var orderedTypes: [String] = []
        var mergedData: [String: Data] = [:]
        var fileURLs: [URL] = []
        var usedExternalMissing: Bool = false
    }

    /// 解析 ZSNIPPETDATA.ZPASTEBOARDITEMS：
    /// - 0x01 开头：Core Data 内联二进制，跳过首字节后为 bplist00 (NSKeyedArchiver: [PasteCore.PasteboardItem])
    /// - 0x02 开头：Core Data 外部存储引用，后续为 ASCII UUID + 0x00，实体位于 .<db>_SUPPORT/_EXTERNAL_DATA/<UUID>
    private static func decodePasteboardItemsBlob(_ blob: Data?, externalDirs: [URL]) -> DecodedPasteboard {
        var result = DecodedPasteboard()
        guard let blob = blob, blob.count > 1 else { return result }

        let payload: Data
        let firstByte = blob[blob.startIndex]
        if firstByte == 0x01 {
            payload = blob.subdata(in: 1..<blob.count)
        } else if firstByte == 0x02 {
            let uuidBytes = blob.subdata(in: 1..<blob.count).prefix(while: { $0 != 0 })
            guard let uuidStr = String(data: uuidBytes, encoding: .ascii), !uuidStr.isEmpty else {
                result.usedExternalMissing = true
                return result
            }
            if let extData = loadExternalData(uuid: uuidStr, in: externalDirs) {
                payload = extData
            } else {
                result.usedExternalMissing = true
                return result
            }
        } else {
            payload = blob
        }

        guard let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: payload) else { return result }
        unarchiver.requiresSecureCoding = false
        unarchiver.setClass(PasteArchiveItem.self, forClassName: "PasteCore.PasteboardItem")
        defer { unarchiver.finishDecoding() }

        guard let items = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as? [PasteArchiveItem] else {
            return result
        }
        for pbItem in items {
            for t in pbItem.types where !result.orderedTypes.contains(t) {
                result.orderedTypes.append(t)
            }
            for (k, v) in pbItem.dataByType {
                if k == "public.file-url",
                   let str = String(data: v, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   let url = URL(string: str), url.isFileURL {
                    result.fileURLs.append(url)
                }
                if result.mergedData[k] == nil {
                    result.mergedData[k] = v
                }
            }
        }
        return result
    }

    private static func candidateExternalDataDirectories(for dbURL: URL) -> [URL] {
        let parent = dbURL.deletingLastPathComponent()
        let stem = dbURL.deletingPathExtension().lastPathComponent
        let full = dbURL.lastPathComponent
        let candidates = [
            parent.appendingPathComponent(".\(stem)_SUPPORT/_EXTERNAL_DATA", isDirectory: true),
            parent.appendingPathComponent(".\(full)_SUPPORT/_EXTERNAL_DATA", isDirectory: true),
            parent.appendingPathComponent(".Paste 2_SUPPORT/_EXTERNAL_DATA", isDirectory: true),
            parent.appendingPathComponent("_EXTERNAL_DATA", isDirectory: true)
        ]
        return candidates.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    private static func loadExternalData(uuid: String, in dirs: [URL]) -> Data? {
        for dir in dirs {
            let file = dir.appendingPathComponent(uuid)
            if let data = try? Data(contentsOf: file) { return data }
        }
        return nil
    }

    private static func extractString(from dict: [String: Data], utis: [String]) -> String? {
        for uti in utis {
            guard let data = dict[uti], !data.isEmpty else { continue }
            if uti == "public.utf16-plain-text" {
                if let s = String(data: data, encoding: .utf16LittleEndian) ?? String(data: data, encoding: .utf16), !s.isEmpty {
                    return s
                }
            } else if let s = String(data: data, encoding: .utf8), !s.isEmpty {
                return s
            }
        }
        return nil
    }

    private static func decodeArchivedURL(_ data: Data?) -> String? {
        guard let data = data, !data.isEmpty else { return nil }
        if let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) {
            unarchiver.requiresSecureCoding = false
            defer { unarchiver.finishDecoding() }
            if let url = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as? URL {
                return url.absoluteString
            }
        }
        return nil
    }

    private static func decodeArchivedAttributedString(_ data: Data?) -> String? {
        guard let data = data, !data.isEmpty else { return nil }
        if let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) {
            unarchiver.requiresSecureCoding = false
            defer { unarchiver.finishDecoding() }
            if let attr = unarchiver.decodeObject(forKey: NSKeyedArchiveRootObjectKey) as? NSAttributedString {
                return attr.string
            }
        }
        return nil
    }

    private static func formatHexColor(_ argb: Int64) -> String {
        let rgb = UInt32(bitPattern: Int32(truncatingIfNeeded: argb)) & 0x00FF_FFFF
        return String(format: "#%06X", rgb)
    }

    /// 将 Paste 的 32 位 ARGB 整数映射到最接近的 TraceFlow TagColor
    static func nearestTagColor(argb: Int64?) -> TagColor {
        guard let argb = argb else { return .blue }
        let u = UInt32(bitPattern: Int32(truncatingIfNeeded: argb))
        let r = Double((u >> 16) & 0xFF)
        let g = Double((u >> 8) & 0xFF)
        let b = Double(u & 0xFF)
        let palette: [(TagColor, Double, Double, Double)] = [
            (.red,    255,  69,  58),
            (.orange, 255, 159,  10),
            (.yellow, 255, 214,  10),
            (.green,   50, 215,  75),
            (.blue,    10, 132, 255),
            (.purple, 191,  90, 242),
            (.gray,   142, 142, 147)
        ]
        var best: (TagColor, Double) = (.blue, .greatestFiniteMagnitude)
        for (tagColor, pr, pg, pb) in palette {
            let d = (r - pr) * (r - pr) + (g - pg) * (g - pg) + (b - pb) * (b - pb)
            if d < best.1 { best = (tagColor, d) }
        }
        return best.0
    }

    private static func normalizedPNGOrOriginal(_ data: Data, keepAsIs: Bool) -> Data? {
        if keepAsIs { return data }
        guard let image = NSImage(data: data),
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return data }
        return rep.representation(using: .png, properties: [:]) ?? data
    }

    private static func saveThumbnailImage(_ data: Data, id: String) -> String? {
        guard let png = ClipMediaPreviewCache.makeAspectPreservingThumbnailPNG(from: data, maxPixelSize: 512) else {
            return nil
        }
        let fileName = "thumb-\(id).png"
        try? png.write(to: AppPaths.thumbnailURL(fileName), options: .atomic)
        return fileName
    }

    // MARK: - SQLite 只读工具

    private static func openReadOnlySQLite(at url: URL) -> Result<OpaquePointer, Error> {
        var ptr: OpaquePointer?
        let rc = sqlite3_open_v2(url.path, &ptr, SQLITE_OPEN_READONLY, nil)
        if rc == SQLITE_OK, let db = ptr {
            return .success(db)
        }
        let msg = ptr.map { String(cString: sqlite3_errmsg($0)) } ?? "code \(rc)"
        if let p = ptr { sqlite3_close(p) }
        return .failure(HistoryImportError.cannotOpenDatabase(msg))
    }

    private static func cleanupTemp(_ tmp: URL) {
        try? FileManager.default.removeItem(at: tmp)
        try? FileManager.default.removeItem(at: URL(fileURLWithPath: tmp.path + "-wal"))
        try? FileManager.default.removeItem(at: URL(fileURLWithPath: tmp.path + "-shm"))
    }

    private static func fetchTableNames(_ db: OpaquePointer) -> Set<String> {
        var names = Set<String>()
        query(db, "SELECT name FROM sqlite_master WHERE type='table'") { stmt in
            names.insert(colString(stmt, 0))
        }
        return names
    }

    private static func fetchColumnNames(_ db: OpaquePointer, table: String) -> [String] {
        var cols: [String] = []
        query(db, "PRAGMA table_info(\"\(table)\")") { stmt in
            cols.append(colString(stmt, 1))
        }
        return cols
    }

    private static func query(_ db: OpaquePointer, _ sql: String, _ each: (OpaquePointer) -> Void) {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let s = stmt else { return }
        defer { sqlite3_finalize(s) }
        while sqlite3_step(s) == SQLITE_ROW { each(s) }
    }

    private static func colString(_ stmt: OpaquePointer, _ idx: Int32) -> String {
        guard let p = sqlite3_column_text(stmt, idx) else { return "" }
        return String(cString: p)
    }

    private static func colOptionalString(_ stmt: OpaquePointer, _ idx: Int32) -> String? {
        guard sqlite3_column_type(stmt, idx) != SQLITE_NULL else { return nil }
        return colString(stmt, idx)
    }

    private static func colBlob(_ stmt: OpaquePointer, _ idx: Int32) -> Data? {
        guard sqlite3_column_type(stmt, idx) != SQLITE_NULL,
              let ptr = sqlite3_column_blob(stmt, idx) else { return nil }
        let len = Int(sqlite3_column_bytes(stmt, idx))
        return len > 0 ? Data(bytes: ptr, count: len) : nil
    }

    // MARK: - 导出剪贴板备份（SQLite 在线快照 + 可选附件 ZIP 迁移包）

    static func exportBackup(database: Database,
                             to destinationURL: URL,
                             options: ClipboardBackupOptions = ClipboardBackupOptions(),
                             onProgress: ((Double, String) -> Void)? = nil) throws -> ClipboardBackupSummary {
        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tf-export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stagingDir) }

        let snapshotURL = stagingDir.appendingPathComponent("traceflow.sqlite")
        onProgress?(0.1, "正在生成数据库快照…")
        try database.exportSnapshot(to: snapshotURL)

        return try finalizeExportBackup(
            snapshotURL: snapshotURL,
            stagingDir: stagingDir,
            mediaRoot: AppPaths.media,
            thumbnailRoot: AppPaths.thumbnails,
            to: destinationURL,
            options: options,
            onProgress: onProgress
        )
    }

    /// 对已有独立快照执行筛选、附件收集与打包（同时便于单元测试隔离验证）
    static func exportBackup(fromSnapshot snapshotSourceURL: URL,
                             mediaRoot: URL,
                             thumbnailRoot: URL,
                             to destinationURL: URL,
                             options: ClipboardBackupOptions = ClipboardBackupOptions(),
                             onProgress: ((Double, String) -> Void)? = nil) throws -> ClipboardBackupSummary {
        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tf-export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stagingDir) }

        let snapshotURL = stagingDir.appendingPathComponent("traceflow.sqlite")
        onProgress?(0.1, "正在准备数据库快照…")
        try FileManager.default.copyItem(at: snapshotSourceURL, to: snapshotURL)

        return try finalizeExportBackup(
            snapshotURL: snapshotURL,
            stagingDir: stagingDir,
            mediaRoot: mediaRoot,
            thumbnailRoot: thumbnailRoot,
            to: destinationURL,
            options: options,
            onProgress: onProgress
        )
    }

    private static func finalizeExportBackup(snapshotURL: URL,
                                             stagingDir: URL,
                                             mediaRoot: URL,
                                             thumbnailRoot: URL,
                                             to destinationURL: URL,
                                             options: ClipboardBackupOptions,
                                             onProgress: ((Double, String) -> Void)?) throws -> ClipboardBackupSummary {
        var clipCount = 0
        var tagCount = 0
        var mediaNames = Set<String>()
        var thumbNames = Set<String>()

        // 打开临时快照库，按需裁剪非收藏条目，并收集引用的附件清单
        do {
            var ptr: OpaquePointer?
            let rc = sqlite3_open_v2(snapshotURL.path, &ptr, SQLITE_OPEN_READWRITE, nil)
            guard rc == SQLITE_OK, let db = ptr else {
                let msg = ptr.map { String(cString: sqlite3_errmsg($0)) } ?? "code \(rc)"
                if let p = ptr { sqlite3_close(p) }
                throw ClipboardBackupError.sqliteSnapshotFailed(msg)
            }
            defer { sqlite3_close(db) }

            if options.onlyFavorites {
                onProgress?(0.2, "正在筛选收藏条目…")
                _ = sqlite3_exec(db, """
                    DELETE FROM Clipboard_Items WHERE is_favorite = 0;
                    DELETE FROM Item_Tags WHERE item_id NOT IN (SELECT id FROM Clipboard_Items);
                    DELETE FROM Lineage_Edges WHERE source_id NOT IN (SELECT id FROM Clipboard_Items);
                    DELETE FROM Anchors WHERE clip_id NOT IN (SELECT id FROM Clipboard_Items);
                    DELETE FROM Tags WHERE name NOT IN (SELECT DISTINCT tag_name FROM Item_Tags);
                    VACUUM;
                    """, nil, nil, nil)
            }

            query(db, "SELECT COUNT(*) FROM Clipboard_Items") { clipCount = Int(sqlite3_column_int64($0, 0)) }
            guard clipCount > 0 else { throw ClipboardBackupError.emptyClipboard }
            query(db, "SELECT COUNT(*) FROM Tags") { tagCount = Int(sqlite3_column_int64($0, 0)) }

            if options.includeAttachments {
                query(db, "SELECT media_file, thumbnail_file FROM Clipboard_Items") { stmt in
                    if let m = colOptionalString(stmt, 0), !m.isEmpty { mediaNames.insert(m) }
                    if let t = colOptionalString(stmt, 1), !t.isEmpty { thumbNames.insert(t) }
                }
            }
            _ = sqlite3_exec(db, "PRAGMA journal_mode = DELETE;", nil, nil, nil)
        }

        // 清理可能生成的 -wal/-shm 临时文件
        try? FileManager.default.removeItem(at: URL(fileURLWithPath: snapshotURL.path + "-wal"))
        try? FileManager.default.removeItem(at: URL(fileURLWithPath: snapshotURL.path + "-shm"))

        // 仅导出单文件 .sqlite
        if !options.includeAttachments {
            onProgress?(0.85, "正在写入数据库文件…")
            try atomicPlaceFile(from: snapshotURL, to: destinationURL)
            let size = fileByteSize(at: destinationURL)
            onProgress?(1.0, "导出完成")
            return ClipboardBackupSummary(
                destinationURL: destinationURL,
                clipCount: clipCount,
                tagCount: tagCount,
                attachmentCount: 0,
                byteCount: size,
                includesAttachments: false
            )
        }

        // 收集关联的 media/ 与 thumbnails/ 附件
        let fm = FileManager.default
        let dstMediaDir = stagingDir.appendingPathComponent("media", isDirectory: true)
        let dstThumbDir = stagingDir.appendingPathComponent("thumbnails", isDirectory: true)
        try fm.createDirectory(at: dstMediaDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: dstThumbDir, withIntermediateDirectories: true)

        let totalAttachments = max(1, mediaNames.count + thumbNames.count)
        var copiedMedia = 0
        var copiedThumbs = 0
        var doneAttachments = 0

        for name in mediaNames {
            let src = mediaRoot.appendingPathComponent(name)
            let dst = dstMediaDir.appendingPathComponent(name)
            if fm.fileExists(atPath: src.path) {
                try? fm.copyItem(at: src, to: dst)
                copiedMedia += 1
            }
            doneAttachments += 1
            if doneAttachments % 20 == 0 {
                let p = 0.25 + 0.45 * Double(doneAttachments) / Double(totalAttachments)
                onProgress?(p, "正在收集附件 \(doneAttachments) / \(totalAttachments)…")
            }
        }
        for name in thumbNames {
            let src = thumbnailRoot.appendingPathComponent(name)
            let dst = dstThumbDir.appendingPathComponent(name)
            if fm.fileExists(atPath: src.path) {
                try? fm.copyItem(at: src, to: dst)
                copiedThumbs += 1
            }
            doneAttachments += 1
            if doneAttachments % 20 == 0 {
                let p = 0.25 + 0.45 * Double(doneAttachments) / Double(totalAttachments)
                onProgress?(p, "正在收集附件 \(doneAttachments) / \(totalAttachments)…")
            }
        }

        // 同步打包缓存的来源应用图标与边缘主色（app-icons/）
        let srcIconsDir = AppPaths.appIcons
        if fm.fileExists(atPath: srcIconsDir.path),
           let iconFiles = try? fm.contentsOfDirectory(at: srcIconsDir, includingPropertiesForKeys: nil),
           !iconFiles.isEmpty {
            let dstIconsDir = stagingDir.appendingPathComponent("app-icons", isDirectory: true)
            try? fm.createDirectory(at: dstIconsDir, withIntermediateDirectories: true)
            for file in iconFiles {
                try? fm.copyItem(at: file, to: dstIconsDir.appendingPathComponent(file.lastPathComponent))
            }
        }

        // 写入 manifest.json 元数据
        let manifest = ClipboardBackupManifest(
            exportedAt: Date(),
            clipCount: clipCount,
            tagCount: tagCount,
            mediaCount: copiedMedia,
            thumbnailCount: copiedThumbs,
            onlyFavorites: options.onlyFavorites,
            includesAttachments: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let manifestData = try? encoder.encode(manifest) {
            try manifestData.write(to: stagingDir.appendingPathComponent("manifest.json"), options: .atomic)
        }

        // 使用系统内置 ditto 打包为标准 UTF-8 ZIP
        onProgress?(0.78, "正在压缩迁移包…")
        let tempZipURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("tf-backup-\(UUID().uuidString).zip")
        defer { try? fm.removeItem(at: tempZipURL) }
        try runDitto(arguments: ["-c", "-k", "--norsrc", stagingDir.path, tempZipURL.path])

        onProgress?(0.94, "正在保存备份文件…")
        try atomicPlaceFile(from: tempZipURL, to: destinationURL)
        let finalSize = fileByteSize(at: destinationURL)
        onProgress?(1.0, "导出完成")

        return ClipboardBackupSummary(
            destinationURL: destinationURL,
            clipCount: clipCount,
            tagCount: tagCount,
            attachmentCount: copiedMedia + copiedThumbs,
            byteCount: finalSize,
            includesAttachments: true
        )
    }

    private static func runDitto(arguments: [String]) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        proc.arguments = arguments
        let errPipe = Pipe()
        proc.standardError = errPipe
        do {
            try proc.run()
            proc.waitUntilExit()
        } catch {
            throw ClipboardBackupError.archiveFailed(error.localizedDescription)
        }
        guard proc.terminationStatus == 0 else {
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "exit \(proc.terminationStatus)"
            throw ClipboardBackupError.archiveFailed(errText)
        }
    }

    private static func locateSQLiteDatabase(in directory: URL) -> URL? {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        var fallback: URL?
        for case let fileURL as URL in enumerator {
            if fileURL.path.contains("__MACOSX") { continue }
            let name = fileURL.lastPathComponent.lowercased()
            if name == "traceflow.sqlite" { return fileURL }
            let ext = fileURL.pathExtension.lowercased()
            if ["sqlite", "db", "sqlite3"].contains(ext), fallback == nil {
                fallback = fileURL
            }
        }
        return fallback
    }

    private static func atomicPlaceFile(from src: URL, to dst: URL) throws {
        let fm = FileManager.default
        let parent = dst.deletingLastPathComponent()
        if !fm.fileExists(atPath: parent.path) {
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        if fm.fileExists(atPath: dst.path) {
            _ = try fm.replaceItemAt(dst, withItemAt: src)
        } else {
            try fm.moveItem(at: src, to: dst)
        }
    }

    private static func fileByteSize(at url: URL) -> Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }
}

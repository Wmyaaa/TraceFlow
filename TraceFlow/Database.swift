import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// SQLite 关系存储：Clipboard_Items / Tags / Item_Tags / Documents / Lineage_Edges / Anchors
final class Database {

    static let shared = Database()

    private var handle: OpaquePointer?
    private let queue = DispatchQueue(label: "com.traceflow.database", qos: .utility)

    init() {
        AppPaths.ensure()
        open()
        createSchema()
    }

    deinit { if let h = handle { sqlite3_close(h) } }

    /// 关闭数据库连接（迁移目录前调用）
    func close() { queue.sync { closeUnlocked() } }

    /// 重新打开数据库（迁移目录后调用，使用 AppPaths.database 的新路径）
    func reopen() { queue.sync { reopenUnlocked() } }

    private func closeUnlocked() {
        if let h = handle {
            sqlite3_close(h)
            handle = nil
        }
    }

    private func reopenUnlocked() {
        if handle == nil {
            open()
            createSchema()
        }
    }

    /// 迁移数据目录：在串行队列上原子执行 close + 移动文件 + reopen，
    /// 避免迁移期间其他线程访问已关闭的句柄。
    func migrate(to newRoot: URL) -> Bool {
        queue.sync {
            let fm = FileManager.default
            let oldRoot = AppPaths.root
            guard oldRoot.standardizedFileURL != newRoot.standardizedFileURL else { return true }
            do {
                try fm.createDirectory(at: newRoot, withIntermediateDirectories: true)
                closeUnlocked()

                let entries = ["thumbnails", "media", "documents", "app-icons"]
                for entry in entries {
                    let src = oldRoot.appendingPathComponent(entry, isDirectory: true)
                    let dst = newRoot.appendingPathComponent(entry, isDirectory: true)
                    if fm.fileExists(atPath: src.path) {
                        if fm.fileExists(atPath: dst.path) { try? fm.removeItem(at: dst) }
                        try fm.moveItem(at: src, to: dst)
                    }
                }
                for name in ["traceflow.sqlite", "traceflow.sqlite-wal", "traceflow.sqlite-shm"] {
                    let src = oldRoot.appendingPathComponent(name)
                    let dst = newRoot.appendingPathComponent(name)
                    if fm.fileExists(atPath: src.path) {
                        if fm.fileExists(atPath: dst.path) { try? fm.removeItem(at: dst) }
                        try fm.moveItem(at: src, to: dst)
                    }
                }

                UserDefaults.standard.set(newRoot.path, forKey: SettingsKey.cacheLocation)
                AppPaths.ensure()
                AppIconCache.shared.reloadFromDisk()
                ClipMediaPreviewCache.shared.clear()
                reopenUnlocked()
                return true
            } catch {
                tfLog("migrate failed: \(error)")
                reopenUnlocked()
                return false
            }
        }
    }

    // MARK: - 打开与建表

    private func open() {
        let rc = sqlite3_open_v2(
            AppPaths.database.path, &handle,
            SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        if rc != SQLITE_OK { tfLog("sqlite open failed: \(rc)"); return }
        rawExec("PRAGMA journal_mode = WAL;")
        rawExec("PRAGMA foreign_keys = ON;")
        rawExec("PRAGMA synchronous = NORMAL;")
        rawExec("PRAGMA case_sensitive_like = OFF;")
        registerSearchFunctions()
    }

    /// 注册全 Unicode 不区分大小写的子串匹配函数 tf_contains_ci(haystack, needle)
    /// 避免 SQLite 默认 LIKE 仅支持 ASCII 大小写折叠以及 % / _ 通配符误匹配的问题
    private func registerSearchFunctions() {
        guard let h = handle else { return }
        sqlite3_create_function_v2(
            h,
            "tf_contains_ci",
            2,
            SQLITE_UTF8 | SQLITE_DETERMINISTIC,
            nil,
            { ctx, argc, argv in
                guard argc == 2,
                      let args = argv,
                      let hPtr = sqlite3_value_text(args[0]),
                      let nPtr = sqlite3_value_text(args[1]) else {
                    sqlite3_result_int(ctx, 0)
                    return
                }
                let haystack = String(cString: hPtr)
                let needle = String(cString: nPtr)
                if needle.isEmpty {
                    sqlite3_result_int(ctx, 1)
                    return
                }
                let matched = haystack.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                sqlite3_result_int(ctx, matched ? 1 : 0)
            },
            nil,
            nil,
            nil
        )
    }

    private func createSchema() {
        rawExec("""
        CREATE TABLE IF NOT EXISTS Clipboard_Items (
            id TEXT PRIMARY KEY,
            kind TEXT NOT NULL,
            plain TEXT NOT NULL DEFAULT '',
            primary_path TEXT,
            media_file TEXT,
            thumbnail_file TEXT,
            source_name TEXT NOT NULL DEFAULT '',
            source_bundle_id TEXT NOT NULL DEFAULT '',
            source_url TEXT,
            uti TEXT NOT NULL DEFAULT '',
            byte_count INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL,
            is_favorite INTEGER NOT NULL DEFAULT 0,
            bookmark BLOB
        );
        CREATE INDEX IF NOT EXISTS idx_clips_created ON Clipboard_Items(created_at DESC);
        CREATE INDEX IF NOT EXISTS idx_clips_kind ON Clipboard_Items(kind);

        CREATE TABLE IF NOT EXISTS Tags (
            name TEXT PRIMARY KEY,
            color TEXT
        );

        CREATE TABLE IF NOT EXISTS Item_Tags (
            item_id TEXT NOT NULL,
            tag_name TEXT NOT NULL,
            PRIMARY KEY (item_id, tag_name)
        );
        CREATE INDEX IF NOT EXISTS idx_item_tags_name ON Item_Tags(tag_name);

        CREATE TABLE IF NOT EXISTS Documents (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            path TEXT NOT NULL,
            bookmark BLOB,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            line_count INTEGER NOT NULL DEFAULT 0,
            byte_count INTEGER NOT NULL DEFAULT 0
        );

        CREATE TABLE IF NOT EXISTS Lineage_Edges (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            source_id TEXT NOT NULL,
            target_id TEXT NOT NULL,
            relation_type TEXT NOT NULL,
            document_id TEXT NOT NULL,
            anchor_id TEXT NOT NULL DEFAULT '',
            created_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_edges_source ON Lineage_Edges(source_id);
        CREATE INDEX IF NOT EXISTS idx_edges_doc ON Lineage_Edges(document_id);

        CREATE TABLE IF NOT EXISTS Anchors (
            id TEXT PRIMARY KEY,
            clip_id TEXT NOT NULL,
            document_id TEXT NOT NULL,
            line_no INTEGER NOT NULL DEFAULT 0,
            label TEXT NOT NULL DEFAULT '',
            created_at REAL NOT NULL
        );
        """)
        // 默认预设标签（首次创建，之后保留用户修改）
        rawExec("INSERT OR IGNORE INTO Tags(name, color) VALUES('标签1','red'), ('标签2','orange');")
    }

    private func rawExec(_ sql: String) {
        var error: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(handle, sql, nil, nil, &error) != SQLITE_OK {
            if let e = error { tfLog("sqlite exec: \(String(cString: e))") }
            sqlite3_free(error)
        }
    }

    // MARK: - 语句与绑定

    private func prepare(_ sql: String) -> OpaquePointer? {
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) != SQLITE_OK {
            if let h = handle { tfLog("sqlite prepare: \(String(cString: sqlite3_errmsg(h)))") }
            return nil
        }
        return stmt
    }

    private func bind(_ stmt: OpaquePointer?, _ values: [Any?]) {
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case .none:
                sqlite3_bind_null(stmt, index)
            case let s as String:
                sqlite3_bind_text(stmt, index, s, -1, SQLITE_TRANSIENT)
            case let n as Int:
                sqlite3_bind_int64(stmt, index, Int64(n))
            case let n as Int64:
                sqlite3_bind_int64(stmt, index, n)
            case let d as Double:
                sqlite3_bind_double(stmt, index, d)
            case let date as Date:
                sqlite3_bind_double(stmt, index, date.timeIntervalSince1970)
            case let data as Data:
                _ = data.withUnsafeBytes { raw in
                    sqlite3_bind_blob(stmt, index, raw.baseAddress, Int32(data.count), SQLITE_TRANSIENT)
                }
            case let b as Bool:
                sqlite3_bind_int(stmt, index, b ? 1 : 0)
            default:
                sqlite3_bind_null(stmt, index)
            }
        }
    }

    private func run(_ sql: String, _ values: [Any?] = []) {
        guard let stmt = prepare(sql) else { return }
        bind(stmt, values)
        if sqlite3_step(stmt) != SQLITE_DONE {
            if let h = handle { tfLog("sqlite step: \(String(cString: sqlite3_errmsg(h)))") }
        }
        sqlite3_finalize(stmt)
    }

    private func rows(_ sql: String, _ values: [Any?] = [], _ each: (OpaquePointer) -> Void) {
        guard let stmt = prepare(sql) else { return }
        bind(stmt, values)
        while sqlite3_step(stmt) == SQLITE_ROW { each(stmt) }
        sqlite3_finalize(stmt)
    }

    private func scalar(_ sql: String, _ values: [Any?] = []) -> Int {
        var result = 0
        rows(sql, values) { result = Int(sqlite3_column_int64($0, 0)) }
        return result
    }

    private func text(_ stmt: OpaquePointer, _ i: Int32) -> String {
        guard let p = sqlite3_column_text(stmt, i) else { return "" }
        return String(cString: p)
    }

    private func optionalText(_ stmt: OpaquePointer, _ i: Int32) -> String? {
        guard sqlite3_column_type(stmt, i) != SQLITE_NULL else { return nil }
        return text(stmt, i)
    }

    private func clip(from stmt: OpaquePointer) -> ClipItem {
        ClipItem(
            id: text(stmt, 0),
            kind: ClipKind(rawValue: text(stmt, 1)) ?? .other,
            plain: text(stmt, 2),
            primaryPath: optionalText(stmt, 3),
            mediaFile: optionalText(stmt, 4),
            thumbnailFile: optionalText(stmt, 5),
            sourceName: text(stmt, 6),
            sourceBundleID: text(stmt, 7),
            sourceURL: optionalText(stmt, 8),
            uti: text(stmt, 9),
            byteCount: Int(sqlite3_column_int64(stmt, 10)),
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 11)),
            userTags: [],
            isFavorite: sqlite3_column_int(stmt, 12) != 0,
            hasBookmark: sqlite3_column_type(stmt, 13) != SQLITE_NULL
        )
    }

    private let clipColumns = """
        id, kind, plain, primary_path, media_file, thumbnail_file,
        source_name, source_bundle_id, source_url, uti, byte_count,
        created_at, is_favorite, bookmark
        """

    // MARK: - 剪贴板条目（公开，串行队列）

    func insertClip(_ item: ClipItem, bookmark: Data?, tags: [String]) {
        queue.sync {
            rawPrepareInsert(item, bookmark: bookmark, tags: tags)
        }
    }

    /// 返回当前库中全部剪贴板条目 ID（用于导入前快速去重）
    func existingClipIDs() -> Set<String> {
        queue.sync {
            var ids = Set<String>()
            rows("SELECT id FROM Clipboard_Items") { ids.insert(text($0, 0)) }
            return ids
        }
    }

    /// 在单个事务中批量写入导入的历史条目与带颜色标签（千条级数据毫秒完成）
    func importClips(_ records: [ImportedClipRecord], skipExisting: Bool) -> (imported: Int, skipped: Int) {
        queue.sync {
            var existing = Set<String>()
            if skipExisting {
                rows("SELECT id FROM Clipboard_Items") { existing.insert(text($0, 0)) }
            }
            var imported = 0
            var skipped = 0
            rawExec("BEGIN IMMEDIATE TRANSACTION;")
            for rec in records {
                if skipExisting && existing.contains(rec.item.id) {
                    skipped += 1
                    continue
                }
                rawPrepareInsert(rec.item, bookmark: rec.bookmark, tags: [])
                for tag in Set(rec.tags) where !tag.isEmpty {
                    let color = rec.tagColors[tag] ?? .blue
                    run("INSERT OR IGNORE INTO Tags(name, color) VALUES (?,?)", [tag, color.rawValue])
                    run("INSERT OR IGNORE INTO Item_Tags(item_id, tag_name) VALUES (?,?)", [rec.item.id, tag])
                }
                existing.insert(rec.item.id)
                imported += 1
            }
            rawExec("COMMIT;")
            if imported > 0 {
                // 批量导入后立即刷入主库文件，避免 WAL 未合并导致主库文件大小无变化
                rawExec("PRAGMA wal_checkpoint(TRUNCATE);")
            }
            let totalAfter = scalar("SELECT COUNT(*) FROM Clipboard_Items")
            tfLog("importClips done: imported=\(imported), skipped=\(skipped), totalInDB=\(totalAfter)", category: "DB")
            return (imported, skipped)
        }
    }

    /// 使用 SQLite 在线备份 API 将当前数据库导出为独立、完整的单文件快照（WAL 安全，不中断主库读写）
    func exportSnapshot(to destinationURL: URL) throws {
        try queue.sync {
            guard let src = handle else {
                throw ClipboardBackupError.sqliteSnapshotFailed("主数据库尚未打开")
            }
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try? FileManager.default.removeItem(at: destinationURL)
            }
            var dstPtr: OpaquePointer?
            let openRC = sqlite3_open_v2(
                destinationURL.path,
                &dstPtr,
                SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE,
                nil
            )
            guard openRC == SQLITE_OK, let dst = dstPtr else {
                let msg = dstPtr.map { String(cString: sqlite3_errmsg($0)) } ?? "code \(openRC)"
                if let p = dstPtr { sqlite3_close(p) }
                throw ClipboardBackupError.sqliteSnapshotFailed(msg)
            }
            defer { sqlite3_close(dst) }

            guard let backup = sqlite3_backup_init(dst, "main", src, "main") else {
                let msg = String(cString: sqlite3_errmsg(dst))
                throw ClipboardBackupError.sqliteSnapshotFailed(msg)
            }
            let stepRC = sqlite3_backup_step(backup, -1)
            let finishRC = sqlite3_backup_finish(backup)
            guard stepRC == SQLITE_DONE && finishRC == SQLITE_OK else {
                let msg = String(cString: sqlite3_errmsg(dst))
                throw ClipboardBackupError.sqliteSnapshotFailed(msg)
            }
            // 将快照切换为 DELETE 日志模式，确保不残留 -wal/-shm 伴随文件
            _ = sqlite3_exec(dst, "PRAGMA journal_mode = DELETE;", nil, nil, nil)
        }
    }

    private func rawPrepareInsert(_ item: ClipItem, bookmark: Data?, tags: [String]) {
        run("""
            INSERT OR REPLACE INTO Clipboard_Items
            (id, kind, plain, primary_path, media_file, thumbnail_file,
             source_name, source_bundle_id, source_url, uti, byte_count,
             created_at, is_favorite, bookmark)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            """, [
                item.id, item.kind.rawValue, item.plain, item.primaryPath,
                item.mediaFile, item.thumbnailFile, item.sourceName,
                item.sourceBundleID, item.sourceURL, item.uti,
                item.byteCount, item.createdAt, item.isFavorite, bookmark
            ])
        rawSetTags(item.id, tags)
    }

    func fetchClips(limit: Int = 200, offset: Int = 0) -> [ClipItem] {
        let t0 = CFAbsoluteTimeGetCurrent()
        let result: [ClipItem] = queue.sync {
            var items: [ClipItem] = []
            rows("SELECT \(clipColumns) FROM Clipboard_Items ORDER BY created_at DESC LIMIT ? OFFSET ?",
                 [limit, offset]) { stmt in items.append(clip(from: stmt)) }
            for i in items.indices { items[i].userTags = rawTags(for: items[i].id) }
            return items
        }
        let ms = String(format: "%.1f", (CFAbsoluteTimeGetCurrent() - t0) * 1000)
        tfLog("fetchClips(limit=\(limit), offset=\(offset)) -> \(result.count) rows in \(ms)ms", category: "DB")
        return result
    }

    /// 全库 SQLite 关键词 + 多标签 + 多来源应用联合检索（不受内存分页条数限制）
    func searchClips(query: String,
                     tags: Set<String> = [],
                     sourceApps: Set<String> = [],
                     limit: Int = 200) -> [ClipItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty && tags.isEmpty && sourceApps.isEmpty {
            return fetchClips(limit: limit, offset: 0)
        }
        return queue.sync {
            var clauses: [String] = []
            var values: [Any?] = []

            if !trimmed.isEmpty {
                clauses.append("""
                    (tf_contains_ci(plain, ?) = 1
                     OR tf_contains_ci(COALESCE(primary_path, ''), ?) = 1
                     OR tf_contains_ci(source_name, ?) = 1
                     OR tf_contains_ci(source_bundle_id, ?) = 1
                     OR tf_contains_ci(COALESCE(source_url, ''), ?) = 1
                     OR EXISTS (
                         SELECT 1 FROM Item_Tags it
                         WHERE it.item_id = Clipboard_Items.id
                           AND tf_contains_ci(it.tag_name, ?) = 1
                     ))
                    """)
                values.append(contentsOf: [trimmed, trimmed, trimmed, trimmed, trimmed, trimmed])
            }

            if !tags.isEmpty {
                let sortedTags = tags.sorted()
                let ph = sortedTags.map { _ in "?" }.joined(separator: ",")
                clauses.append("""
                    EXISTS (
                        SELECT 1 FROM Item_Tags it
                        WHERE it.item_id = Clipboard_Items.id
                          AND it.tag_name IN (\(ph))
                    )
                    """)
                values.append(contentsOf: sortedTags)
            }

            if !sourceApps.isEmpty {
                let sortedApps = sourceApps.sorted()
                let ph = sortedApps.map { _ in "?" }.joined(separator: ",")
                clauses.append("(source_bundle_id IN (\(ph)) OR source_name IN (\(ph)))")
                values.append(contentsOf: sortedApps)
                values.append(contentsOf: sortedApps)
            }

            let whereSQL = clauses.joined(separator: " AND ")
            values.append(limit)
            var items: [ClipItem] = []
            rows("SELECT \(clipColumns) FROM Clipboard_Items WHERE \(whereSQL) ORDER BY created_at DESC LIMIT ?", values) { stmt in
                items.append(clip(from: stmt))
            }
            for i in items.indices { items[i].userTags = rawTags(for: items[i].id) }
            tfLog("searchClips(len=\(trimmed.count), tags=\(tags.count), apps=\(sourceApps.count), limit=\(limit)) -> \(items.count) rows", category: "DB")
            return items
        }
    }

    /// 统计剪贴板中出现过的来源应用（按条数倒序，供标签多选筛选使用）
    func allSourceApps(limit: Int = 50) -> [SourceAppInfo] {
        queue.sync {
            var result: [SourceAppInfo] = []
            rows("""
                 SELECT
                     CASE WHEN source_bundle_id != '' THEN source_bundle_id ELSE source_name END AS app_key,
                     MAX(source_bundle_id) AS bid,
                     MAX(source_name) AS sname,
                     COUNT(*) AS cnt
                 FROM Clipboard_Items
                 WHERE source_bundle_id != '' OR source_name != ''
                 GROUP BY app_key
                 ORDER BY cnt DESC, sname ASC
                 LIMIT ?
                 """, [limit]) { stmt in
                let key = text(stmt, 0)
                let bid = text(stmt, 1)
                let name = text(stmt, 2)
                let cnt = Int(sqlite3_column_int64(stmt, 3))
                let display = name.isEmpty ? bid : name
                if !key.isEmpty {
                    result.append(SourceAppInfo(key: key, bundleID: bid, name: display, count: cnt))
                }
            }
            return result
        }
    }

    func fetchClip(id: String) -> ClipItem? {
        queue.sync {
            var item: ClipItem?
            rows("SELECT \(clipColumns) FROM Clipboard_Items WHERE id = ?", [id]) { item = clip(from: $0) }
            if item != nil { item?.userTags = rawTags(for: id) }
            return item
        }
    }

    func clipCount() -> Int { queue.sync { scalar("SELECT COUNT(*) FROM Clipboard_Items") } }

    func bookmark(for id: String) -> Data? {
        queue.sync {
            var data: Data?
            rows("SELECT bookmark FROM Clipboard_Items WHERE id = ?", [id]) { stmt in
                if sqlite3_column_type(stmt, 0) != SQLITE_NULL,
                   let bytes = sqlite3_column_blob(stmt, 0) {
                    data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))
                }
            }
            return data
        }
    }

    func setBookmark(_ data: Data, for id: String) {
        queue.sync { run("UPDATE Clipboard_Items SET bookmark = ?, primary_path = COALESCE(primary_path, '') WHERE id = ?", [data, id]) }
    }

    private func rawTags(for id: String) -> [String] {
        var tags: [String] = []
        rows("SELECT tag_name FROM Item_Tags WHERE item_id = ? ORDER BY tag_name", [id]) {
            tags.append(text($0, 0))
        }
        return tags
    }

    private func rawSetTags(_ id: String, _ tags: [String]) {
        run("DELETE FROM Item_Tags WHERE item_id = ?", [id])
        for tag in Set(tags) where !tag.isEmpty {
            run("INSERT OR IGNORE INTO Tags(name) VALUES (?)", [tag])
            run("INSERT OR IGNORE INTO Item_Tags(item_id, tag_name) VALUES (?,?)", [id, tag])
        }
    }

    func setTags(_ tags: [String], for id: String) {
        queue.sync { rawSetTags(id, tags) }
    }

    func addTag(_ tag: String, color: TagColor = .blue, for id: String) {
        queue.sync {
            guard !tag.isEmpty else { return }
            run("INSERT OR IGNORE INTO Tags(name, color) VALUES (?,?)", [tag, color.rawValue])
            run("INSERT OR IGNORE INTO Item_Tags(item_id, tag_name) VALUES (?,?)", [id, tag])
        }
    }

    func removeTag(_ tag: String, for id: String) {
        queue.sync { run("DELETE FROM Item_Tags WHERE item_id = ? AND tag_name = ?", [id, tag]) }
    }

    func createTag(_ name: String, color: TagColor) {
        queue.sync {
            guard !name.isEmpty else { return }
            run("INSERT OR IGNORE INTO Tags(name, color) VALUES (?,?)", [name, color.rawValue])
        }
    }

    func renameTag(from old: String, to new: String) {
        queue.sync {
            let n = new.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !old.isEmpty, !n.isEmpty, old != n else { return }
            var oldColor = "blue"
            rows("SELECT color FROM Tags WHERE name = ?", [old]) { oldColor = text($0, 0) }
            run("INSERT OR IGNORE INTO Tags(name, color) VALUES (?,?)", [n, oldColor])
            run("UPDATE OR IGNORE Item_Tags SET tag_name = ? WHERE tag_name = ?", [n, old])
            run("DELETE FROM Item_Tags WHERE tag_name = ?", [old])
            run("DELETE FROM Tags WHERE name = ?", [old])
        }
    }

    func setTagColor(_ name: String, color: TagColor) {
        queue.sync { run("UPDATE Tags SET color = ? WHERE name = ?", [color.rawValue, name]) }
    }

    func deleteTag(_ name: String) {
        queue.sync {
            run("DELETE FROM Item_Tags WHERE tag_name = ?", [name])
            run("DELETE FROM Tags WHERE name = ?", [name])
        }
    }

    func allTags() -> [TagInfo] {
        queue.sync {
            var result: [TagInfo] = []
            rows("""
                 SELECT t.name, COUNT(it.item_id), t.color FROM Tags t
                 LEFT JOIN Item_Tags it ON it.tag_name = t.name
                 GROUP BY t.name ORDER BY COUNT(it.item_id) DESC, t.name
                 """) {
                result.append(TagInfo(name: text($0, 0),
                                      count: Int(sqlite3_column_int64($0, 1)),
                                      color: TagColor(rawValue: text($0, 2)) ?? .blue))
            }
            return result
        }
    }

    func setFavorite(_ value: Bool, for id: String) {
        queue.sync { run("UPDATE Clipboard_Items SET is_favorite = ? WHERE id = ?", [value, id]) }
    }

    func deleteClip(id: String) {
        queue.sync {
            run("DELETE FROM Item_Tags WHERE item_id = ?", [id])
            run("DELETE FROM Lineage_Edges WHERE source_id = ?", [id])
            run("DELETE FROM Anchors WHERE clip_id = ?", [id])
            run("DELETE FROM Clipboard_Items WHERE id = ?", [id])
        }
    }

    /// 有限配额：删除最旧条目（收藏条目优先保留），返回被删除条目的附件文件名
    func enforceCapacity(_ limit: Int) -> [(media: String?, thumb: String?)] {
        queue.sync {
            let total = scalar("SELECT COUNT(*) FROM Clipboard_Items")
            guard limit > 0, total > limit else { return [] }
            let excess = total - limit
            var victims: [(String, String?, String?)] = []
            rows("""
                 SELECT id, media_file, thumbnail_file FROM Clipboard_Items
                 WHERE is_favorite = 0 ORDER BY created_at ASC LIMIT ?
                 """, [excess]) {
                victims.append((text($0, 0), optionalText($0, 1), optionalText($0, 2)))
            }
            if victims.count < excess {
                rows("""
                     SELECT id, media_file, thumbnail_file FROM Clipboard_Items
                     ORDER BY created_at ASC LIMIT ?
                     """, [excess - victims.count]) {
                    let id = text($0, 0)
                    if !victims.contains(where: { $0.0 == id }) {
                        victims.append((id, optionalText($0, 1), optionalText($0, 2)))
                    }
                }
            }
            for v in victims {
                run("DELETE FROM Item_Tags WHERE item_id = ?", [v.0])
                run("DELETE FROM Lineage_Edges WHERE source_id = ?", [v.0])
                run("DELETE FROM Anchors WHERE clip_id = ?", [v.0])
                run("DELETE FROM Clipboard_Items WHERE id = ?", [v.0])
            }
            return victims.map { (media: $0.1, thumb: $0.2) }
        }
    }

    /// 保留时长：删除早于 cutoff 时间戳的条目（收藏优先保留），返回被删条目的附件文件名
    func enforceAge(_ cutoff: TimeInterval) -> [(media: String?, thumb: String?)] {
        queue.sync {
            var victims: [(String, String?, String?)] = []
            rows("""
                 SELECT id, media_file, thumbnail_file FROM Clipboard_Items
                 WHERE is_favorite = 0 AND created_at < ?
                 ORDER BY created_at ASC
                 """, [cutoff]) {
                victims.append((text($0, 0), optionalText($0, 1), optionalText($0, 2)))
            }
            for v in victims {
                run("DELETE FROM Item_Tags WHERE item_id = ?", [v.0])
                run("DELETE FROM Lineage_Edges WHERE source_id = ?", [v.0])
                run("DELETE FROM Anchors WHERE clip_id = ?", [v.0])
                run("DELETE FROM Clipboard_Items WHERE id = ?", [v.0])
            }
            return victims.map { (media: $0.1, thumb: $0.2) }
        }
    }

    // MARK: - 文档

    func upsertDocument(_ doc: DocumentInfo, bookmark: Data?) {
        queue.sync {
            run("""
                INSERT INTO Documents
                (id, title, path, bookmark, created_at, updated_at, line_count, byte_count)
                VALUES (?,?,?,?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET
                  title = excluded.title, path = excluded.path,
                  bookmark = COALESCE(excluded.bookmark, Documents.bookmark),
                  updated_at = excluded.updated_at,
                  line_count = excluded.line_count, byte_count = excluded.byte_count
                """, [doc.id, doc.title, doc.path, bookmark, doc.createdAt,
                      doc.updatedAt, doc.lineCount, doc.byteCount])
        }
    }

    func fetchDocuments() -> [DocumentInfo] {
        queue.sync {
            var docs: [DocumentInfo] = []
            rows("SELECT id, title, path, created_at, updated_at, line_count, byte_count FROM Documents ORDER BY updated_at DESC") {
                docs.append(DocumentInfo(
                    id: text($0, 0), title: text($0, 1), path: text($0, 2),
                    createdAt: Date(timeIntervalSince1970: sqlite3_column_double($0, 3)),
                    updatedAt: Date(timeIntervalSince1970: sqlite3_column_double($0, 4)),
                    lineCount: Int(sqlite3_column_int64($0, 5)),
                    byteCount: Int(sqlite3_column_int64($0, 6))))
            }
            return docs
        }
    }

    func documentBookmark(for id: String) -> Data? {
        queue.sync {
            var data: Data?
            rows("SELECT bookmark FROM Documents WHERE id = ?", [id]) {
                if sqlite3_column_type($0, 0) != SQLITE_NULL,
                   let bytes = sqlite3_column_blob($0, 0) {
                    data = Data(bytes: bytes, count: Int(sqlite3_column_bytes($0, 0)))
                }
            }
            return data
        }
    }

    func deleteDocument(id: String) {
        queue.sync {
            run("DELETE FROM Lineage_Edges WHERE document_id = ?", [id])
            run("DELETE FROM Anchors WHERE document_id = ?", [id])
            run("DELETE FROM Documents WHERE id = ?", [id])
        }
    }

    // MARK: - 血缘

    func addEdge(clipID: String, documentID: String, type: RelationType, anchorID: String = "") {
        queue.sync {
            run("""
                INSERT INTO Lineage_Edges
                (source_id, target_id, relation_type, document_id, anchor_id, created_at)
                VALUES (?,?,?,?,?,?)
                """, [clipID, documentID, type.rawValue, documentID, anchorID, Date()])
        }
    }

    func addAnchor(clipID: String, documentID: String, line: Int, label: String) {
        queue.sync {
            run("INSERT OR REPLACE INTO Anchors(id, clip_id, document_id, line_no, label, created_at) VALUES (?,?,?,?,?,?)",
                [tfNewID(), clipID, documentID, line, label, Date()])
        }
    }

    func fetchEdges() -> [LineageEdge] {
        queue.sync {
            var result: [LineageEdge] = []
            rows("SELECT id, source_id, target_id, relation_type, document_id, anchor_id, created_at FROM Lineage_Edges ORDER BY created_at DESC") {
                result.append(LineageEdge(
                    id: sqlite3_column_int64($0, 0),
                    sourceID: text($0, 1), targetID: text($0, 2),
                    relationType: RelationType(rawValue: text($0, 3)) ?? .derived,
                    documentID: text($0, 4), anchorID: text($0, 5),
                    createdAt: Date(timeIntervalSince1970: sqlite3_column_double($0, 6))))
            }
            return result
        }
    }

    func edges(forClip id: String) -> [LineageEdge] {
        queue.sync {
            var result: [LineageEdge] = []
            rows("SELECT id, source_id, target_id, relation_type, document_id, anchor_id, created_at FROM Lineage_Edges WHERE source_id = ?", [id]) {
                result.append(LineageEdge(
                    id: sqlite3_column_int64($0, 0),
                    sourceID: text($0, 1), targetID: text($0, 2),
                    relationType: RelationType(rawValue: text($0, 3)) ?? .derived,
                    documentID: text($0, 4), anchorID: text($0, 5),
                    createdAt: Date(timeIntervalSince1970: sqlite3_column_double($0, 6))))
            }
            return result
        }
    }

    func clipIDs(inDocument id: String) -> [String] {
        queue.sync {
            var result: [String] = []
            rows("SELECT DISTINCT source_id FROM Lineage_Edges WHERE document_id = ?", [id]) { result.append(text($0, 0)) }
            return result
        }
    }
}

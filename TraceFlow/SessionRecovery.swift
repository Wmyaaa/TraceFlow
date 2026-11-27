import Foundation

// MARK: - 会话快照与草稿（方案 7.3）

struct TabSnapshot: Codable, Equatable {
    var path: String
    var isUntitled: Bool
    var line: Int
    var column: Int
    var scrollLine: Int
    /// 草稿文件名（位于 drafts/ 下）；nil 表示没有未保存修改
    var draftName: String?
    /// 写草稿时原文件的 mtime / 大小，用于恢复时判断磁盘文件是否又变了
    var diskMtime: Double?
    var diskSize: Int64?
    var languageOverride: String?
}

struct SessionSnapshot: Codable, Equatable {
    var tabs: [TabSnapshot]
    var activeIndex: Int
    /// 正常退出时为 true；启动时发现 false 说明上次崩溃或被强退
    var cleanExit: Bool
    var savedAt: Double
}

enum RecoveryStore {
    static var directory: URL { AppPaths.root.appendingPathComponent("session", isDirectory: true) }
    static var draftsDirectory: URL { directory.appendingPathComponent("drafts", isDirectory: true) }
    static var snapshotURL: URL { directory.appendingPathComponent("session.json") }

    static func ensure() {
        try? FileManager.default.createDirectory(at: draftsDirectory, withIntermediateDirectories: true)
    }

    static func draftURL(named name: String) -> URL {
        draftsDirectory.appendingPathComponent(name)
    }

    static func draftName(forDocument id: String) -> String { "\(id).draft" }

    static func write(_ snapshot: SessionSnapshot) {
        ensure()
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        // 先写临时文件再原子替换，避免崩溃时留下半个 JSON
        let temp = directory.appendingPathComponent("session.json.tmp")
        do {
            try data.write(to: temp, options: .atomic)
            if FileManager.default.fileExists(atPath: snapshotURL.path) {
                _ = try FileManager.default.replaceItemAt(snapshotURL, withItemAt: temp)
            } else {
                try FileManager.default.moveItem(at: temp, to: snapshotURL)
            }
        } catch {
            try? FileManager.default.removeItem(at: temp)
        }
    }

    static func read() -> SessionSnapshot? {
        guard let data = try? Data(contentsOf: snapshotURL) else { return nil }
        return try? JSONDecoder().decode(SessionSnapshot.self, from: data)
    }

    static func removeDraft(named name: String) {
        try? FileManager.default.removeItem(at: draftURL(named: name))
    }

    /// 删除没有被快照引用的草稿
    static func pruneDrafts(keeping names: Set<String>) {
        let urls = (try? FileManager.default.contentsOfDirectory(at: draftsDirectory,
                                                                  includingPropertiesForKeys: nil)) ?? []
        for url in urls where !names.contains(url.lastPathComponent) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// 启动时：快照存在且上次没有正常退出，或用户选择了「退出时保留未保存内容」
    static func shouldRestore(snapshot: SessionSnapshot, keepUnsaved: Bool) -> Bool {
        guard !snapshot.tabs.isEmpty else { return false }
        return !snapshot.cleanExit || keepUnsaved
    }
}

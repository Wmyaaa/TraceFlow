import Foundation

// MARK: - 磁盘状态快照（方案 7.1：监听 + 激活时 mtime / 大小兜底）

struct DiskSnapshot: Equatable {
    var exists: Bool
    var size: Int64
    var mtime: TimeInterval

    static let missing = DiskSnapshot(exists: false, size: 0, mtime: 0)

    static func current(of url: URL) -> DiskSnapshot {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return .missing }
        let time = TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000
        return DiskSnapshot(exists: true, size: Int64(info.st_size), mtime: time)
    }
}

/// 文件在磁盘上的同步状态
enum DiskStatus: Equatable {
    case inSync
    /// 文件被删除或移走：保存时转为另存为
    case deleted
    /// 磁盘上的文件已变化，而本地有未保存修改（等待用户选择）
    case conflict
}

// MARK: - 文件系统监听

/// 监听单个文件的写入 / 扩展 / 删除 / 重命名 / 属性变化。
/// 原子替换式保存会让文件描述符指向旧 inode，所以收到删除 / 重命名后会稍后在同一路径重新监听。
final class DiskWatcher {
    private let url: URL
    private let onEvent: () -> Void
    private var source: DispatchSourceFileSystemObject?
    private var stopped = false

    init(url: URL, onEvent: @escaping () -> Void) {
        self.url = url
        self.onEvent = onEvent
    }

    func start() {
        stopped = false
        attach()
    }

    func stop() {
        stopped = true
        source?.cancel()
        source = nil
    }

    deinit { stop() }

    private func attach() {
        source?.cancel()
        source = nil
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else {
            // 文件暂时不存在（例如被替换的瞬间）：稍后重试一次，仍失败则交给激活时的兜底检查
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self = self, !self.stopped, self.source == nil else { return }
                let retry = open(self.url.path, O_EVTONLY)
                if retry >= 0 { close(retry); self.attach() }
            }
            return
        }
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .delete, .rename, .attrib, .link],
            queue: .main)
        src.setEventHandler { [weak self, weak src] in
            guard let self = self, let src = src, !self.stopped else { return }
            let events = src.data
            self.onEvent()
            if events.contains(.delete) || events.contains(.rename) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                    guard let self = self, !self.stopped else { return }
                    self.attach()
                }
            }
        }
        src.setCancelHandler { close(fd) }
        source = src
        src.resume()
    }
}

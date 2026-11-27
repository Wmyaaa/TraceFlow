import AppKit
import Foundation

/// 监听系统剪贴板变化，记录内容、类型与来源软件
final class ClipboardMonitor {
    private var timer: Timer?
    private var lastChangeCount: Int = NSPasteboard.general.changeCount
    private let store: Store
    private let ownBundleID = Bundle.main.bundleIdentifier

    init(store: Store) {
        self.store = store
    }

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
            self?.check()
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func check() {
        let pb = NSPasteboard.general
        let count = pb.changeCount
        guard count != lastChangeCount else { return }
        lastChangeCount = count

        // 跳过本应用自身产生的复制（如从面板"复制"按钮）
        if let app = NSWorkspace.shared.frontmostApplication,
           app.bundleIdentifier == ownBundleID {
            return
        }
        let source = NSWorkspace.shared.frontmostApplication?.localizedName ?? "未知"

        // 1) 文件
        if let files = pb.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String],
           !files.isEmpty {
            store.add(ClipItem(id: UUID(), type: .file,
                               content: files.joined(separator: "\n"),
                               sourceApp: source, createdAt: Date(),
                               userTags: [], isFavorite: false))
            return
        }

        // 2) 文本 / 链接
        if let str = pb.string(forType: .string), !str.isEmpty {
            let type: ClipType = isLink(str) ? .link : .text
            store.add(ClipItem(id: UUID(), type: type, content: str,
                               sourceApp: source, createdAt: Date(),
                               userTags: [], isFavorite: false))
        }
    }

    private func isLink(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.hasPrefix("http://") || t.hasPrefix("https://") || t.hasPrefix("www.")
    }
}

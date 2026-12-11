import Foundation
import AppKit
import QuickLookThumbnailing

/// NSPasteboard 轮询捕获：文本 / 富文本 / HTML / 链接 / 图片 / 文件
/// 记录来源 App 的 Bundle ID、时间戳、格式；文件生成 Security-Scoped Bookmark 与 QuickLook 缩略图
final class ClipboardMonitor {

    var onCapture: ((ClipItem, Data?, [String]) -> Void)?

    private var timer: Timer?
    private var lastChange: Int
    private var ignoreChangeCount: Int?
    private let workQueue = DispatchQueue(label: "com.traceflow.capture", qos: .utility)

    static let didWriteSelfPasteboardNotification = Notification.Name("tf.didWriteSelfPasteboard")

    init() {
        lastChange = NSPasteboard.general.changeCount
        NotificationCenter.default.addObserver(
            forName: Self.didWriteSelfPasteboardNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            let apply = {
                let current = NSPasteboard.general.changeCount
                self?.ignoreChangeCount = current
                self?.lastChange = current
            }
            if Thread.isMainThread {
                apply()
            } else {
                DispatchQueue.main.async(execute: apply)
            }
        }
    }

    func start() {
        stop()
        lastChange = NSPasteboard.general.changeCount
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.check()
        }
        RunLoop.main.add(timer!, forMode: .common)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    // MARK: - 轮询

    private func check() {
        let pasteboard = NSPasteboard.general
        let change = pasteboard.changeCount
        guard change != lastChange else { return }
        lastChange = change
        if let ignored = ignoreChangeCount, ignored == change {
            ignoreChangeCount = nil
            return
        }

        let front = NSWorkspace.shared.frontmostApplication
        let sourceName = front?.localizedName ?? "未知来源"
        let bundleID = front?.bundleIdentifier ?? ""

        guard let payload = readPayload(from: pasteboard) else { return }

        workQueue.async { [weak self] in
            guard let self = self else { return }
            if !bundleID.isEmpty {
                AppIconCache.shared.warmCache(bundleID: bundleID, appName: sourceName)
            }
            let item = self.buildItem(payload: payload,
                                      sourceName: sourceName,
                                      bundleID: bundleID)
            DispatchQueue.main.async {
                self.onCapture?(item.item, item.bookmark, item.tags)
            }
        }
    }

    // MARK: - 读取剪贴板原始数据（主线程）

    private struct Payload {
        var kind: ClipKind
        var plain: String
        var uti: String
        var data: Data?
        var fileURLs: [URL] = []
        var sourceURL: String?
        var byteCount: Int
    }

    private func readPayload(from pb: NSPasteboard) -> Payload? {
        let types = Set((pb.types ?? []).map(\.rawValue))
        let filenameType = "NSFilenamesPboardType"

        // 1. 文件
        if types.contains(filenameType) || types.contains(NSPasteboard.PasteboardType.fileURL.rawValue) {
            var urls: [URL] = []
            if let objects = pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] {
                urls = objects.filter { $0.isFileURL }
            }
            if urls.isEmpty, let list = pb.propertyList(forType: NSPasteboard.PasteboardType(filenameType)) as? [String] {
                urls = list.map { URL(fileURLWithPath: $0) }
            }
            if !urls.isEmpty {
                let paths = urls.map(\.path).joined(separator: "\n")
                var size = 0
                for url in urls {
                    if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                       let value = attrs[.size] as? Int { size += value }
                }
                return Payload(kind: .file, plain: paths, uti: "public.file-url",
                               data: nil, fileURLs: urls, byteCount: size)
            }
        }

        // 2. 图片
        for imageType in [NSPasteboard.PasteboardType.png, .tiff] {
            if let data = pb.data(forType: imageType) {
                return Payload(kind: .image,
                               plain: "图片 · \(data.count / 1024) KB",
                               uti: imageType.rawValue, data: data, byteCount: data.count)
            }
        }

        // 3. 链接 / URL
        if types.contains(NSPasteboard.PasteboardType.URL.rawValue),
           let raw = pb.string(forType: NSPasteboard.PasteboardType.URL),
           !raw.isEmpty {
            return Payload(kind: .link, plain: raw, uti: "public.url",
                           sourceURL: raw, byteCount: raw.utf8.count)
        }

        if let urlString = pb.string(forType: NSPasteboard.PasteboardType.string),
           isLink(urlString) {
            return Payload(kind: .link, plain: urlString, uti: "public.url",
                           sourceURL: urlString, byteCount: urlString.utf8.count)
        }

        // 4. 富文本
        if let rtf = pb.data(forType: .rtf),
           let attributed = NSAttributedString(rtf: rtf, documentAttributes: nil) {
            return Payload(kind: .richText, plain: attributed.string, uti: "public.rtf",
                           data: rtf, byteCount: rtf.count)
        }

        // 5. HTML
        if let html = pb.data(forType: .html) {
            let plain = String(data: html, encoding: .utf8)?
                .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "HTML 内容"
            return Payload(kind: .html, plain: plain, uti: "public.html",
                           data: html, byteCount: html.count)
        }

        // 6. 纯文本
        if let text = pb.string(forType: .string), !text.isEmpty {
            return Payload(kind: .text, plain: text, uti: "public.utf8-plain-text",
                           byteCount: text.utf8.count)
        }

        return nil
    }

    private func isLink(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count < 2048, !trimmed.contains("\n") else { return false }
        return trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://")
            || trimmed.hasPrefix("file://") || trimmed.hasPrefix("mailto:")
    }

    // MARK: - 构造条目（后台）

    private func buildItem(payload: Payload,
                           sourceName: String,
                           bundleID: String)
        -> (item: ClipItem, bookmark: Data?, tags: [String]) {

        let id = tfNewID()
        var mediaFile: String?
        var thumbnailFile: String?
        var primaryPath: String?
        var bookmark: Data?

        switch payload.kind {
        case .file:
            let first = payload.fileURLs.first
            primaryPath = first?.path
            if let url = first {
                bookmark = makeBookmark(for: url)
                thumbnailFile = makeFileThumbnail(for: url, id: id)
            }
        case .image:
            if let data = payload.data {
                let name = "media-\(id).png"
                try? data.write(to: AppPaths.mediaURL(name), options: .atomic)
                mediaFile = name
                if let png = ClipMediaPreviewCache.makeAspectPreservingThumbnailPNG(from: data, maxPixelSize: 512) {
                    let thumbName = "thumb-\(id).png"
                    try? png.write(to: AppPaths.thumbnailURL(thumbName), options: .atomic)
                    thumbnailFile = thumbName
                } else if let image = NSImage(data: data) {
                    thumbnailFile = saveImage(image, id: id, prefix: "thumb")
                }
            }
        case .richText, .html:
            if let data = payload.data {
                let name = "media-\(id).dat"
                try? data.write(to: AppPaths.mediaURL(name))
                mediaFile = name
            }
        default:
            break
        }

        let tags: [String] = []
        let item = ClipItem(
            id: id,
            kind: payload.kind,
            plain: payload.plain,
            primaryPath: primaryPath,
            mediaFile: mediaFile,
            thumbnailFile: thumbnailFile,
            sourceName: sourceName,
            sourceBundleID: bundleID,
            sourceURL: payload.sourceURL,
            uti: payload.uti,
            byteCount: payload.byteCount,
            createdAt: Date(),
            userTags: tags,
            isFavorite: false,
            hasBookmark: bookmark != nil)

        return (item, bookmark, tags)
    }

    private func makeBookmark(for url: URL) -> Data? {
        if let scoped = try? url.bookmarkData(options: [.withSecurityScope],
                                             includingResourceValuesForKeys: nil,
                                             relativeTo: nil) { return scoped }
        return try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    // MARK: - QuickLook 静默缩略图

    private func makeFileThumbnail(for url: URL, id: String) -> String? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: CGSize(width: 256, height: 256),
            scale: 1,
            representationTypes: [.thumbnail, .icon])
        let semaphore = DispatchSemaphore(value: 0)
        var name: String?
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] rep, _ in
            defer { semaphore.signal() }
            guard let image = rep?.nsImage else { return }
            name = self?.saveImage(image, id: id, prefix: "thumb")
        }
        _ = semaphore.wait(timeout: .now() + 2.5)
        return name
    }

    private func saveImage(_ image: NSImage, id: String, prefix: String) -> String? {
        guard let png = ClipMediaPreviewCache.makeAspectPreservingThumbnailPNG(from: image, maxPixelSize: 512) else {
            return nil
        }
        let fileName = "\(prefix)-\(id).png"
        try? png.write(to: AppPaths.thumbnailURL(fileName), options: .atomic)
        return fileName
    }
}

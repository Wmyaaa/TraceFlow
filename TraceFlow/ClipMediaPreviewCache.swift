import Foundation
import AppKit
import ImageIO
import SwiftUI

/// 图片内容区预览展示模式
enum ClipImagePresentation: Equatable {
    /// 常规截图 / 照片（宽高比 0.65 ~ 2.2）：饱满铺满裁切
    case standard
    /// 超宽扁长截图（宽高比 > 2.2，如几行代码/文字条）：适度放大 + 靠左对齐 + 右侧渐隐
    case ultraWide
    /// 超长竖图 / 聊天记录（宽高比 < 0.65）：铺满宽度 + 顶部对齐 + 底部渐隐
    case ultraTall
    /// 含真实透明通道的素材（PNG 图标/贴纸）：细腻棋盘格底纹 + 居中完整展示
    case transparent
}

/// 根据容器尺寸与原图信息计算出的内容区渲染几何
struct ClipImagePreviewLayout: Equatable {
    let mode: ClipImagePresentation
    let renderSize: CGSize
    let alignment: Alignment
    let showRightFade: Bool
    let showBottomFade: Bool
    let showCheckerboard: Bool

    static func classify(pixelSize: CGSize, hasTransparency: Bool) -> ClipImagePresentation {
        if hasTransparency { return .transparent }
        guard pixelSize.width > 0, pixelSize.height > 0 else { return .standard }
        let aspect = pixelSize.width / pixelSize.height
        if aspect > 2.2 { return .ultraWide }
        if aspect < 0.65 { return .ultraTall }
        return .standard
    }

    static func compute(containerSize: CGSize,
                        pixelSize: CGSize,
                        hasTransparency: Bool) -> ClipImagePreviewLayout {
        let cw = max(1, containerSize.width)
        let ch = max(1, containerSize.height)
        let pw = max(1, pixelSize.width)
        let ph = max(1, pixelSize.height)
        let aspect = pw / ph
        let mode = classify(pixelSize: CGSize(width: pw, height: ph), hasTransparency: hasTransparency)

        switch mode {
        case .transparent:
            let insetW = max(1, cw - 16)
            let insetH = max(1, ch - 16)
            let scale = min(insetW / pw, insetH / ph)
            return ClipImagePreviewLayout(
                mode: .transparent,
                renderSize: CGSize(width: max(1, (pw * scale).rounded()),
                                   height: max(1, (ph * scale).rounded())),
                alignment: .center,
                showRightFade: false,
                showBottomFade: false,
                showCheckerboard: true
            )

        case .ultraWide:
            // 适度放大 + 靠左对齐：优先保证文字条左侧开头清晰可读，同时避免小分辨率过度放大发虚
            let fitHeight = cw / aspect
            let desiredHeight = min(ch * 0.90, max(fitHeight * 1.95, ch * 0.66))
            let crispCap = max(fitHeight * 1.35, ph * 0.85)
            let targetHeight = max(fitHeight, min(desiredHeight, crispCap))
            let targetWidth = targetHeight * aspect
            return ClipImagePreviewLayout(
                mode: .ultraWide,
                renderSize: CGSize(width: ceil(targetWidth), height: ceil(targetHeight)),
                alignment: .leading,
                showRightFade: targetWidth > cw + 4,
                showBottomFade: false,
                showCheckerboard: false
            )

        case .ultraTall:
            let targetWidth = cw
            let targetHeight = cw / aspect
            return ClipImagePreviewLayout(
                mode: .ultraTall,
                renderSize: CGSize(width: ceil(targetWidth), height: ceil(targetHeight)),
                alignment: .top,
                showRightFade: false,
                showBottomFade: targetHeight > ch + 4,
                showCheckerboard: false
            )

        case .standard:
            let scale = max(cw / pw, ch / ph)
            let targetWidth = pw * scale
            let targetHeight = ph * scale
            return ClipImagePreviewLayout(
                mode: .standard,
                renderSize: CGSize(width: ceil(targetWidth), height: ceil(targetHeight)),
                alignment: aspect < 1.0 ? .top : .center,
                showRightFade: false,
                showBottomFade: false,
                showCheckerboard: false
            )
        }
    }
}

/// 内存缓存条目（保存降采样后的 Retina 预览图 + 原图真实像素尺寸 + 透明通道判定）
final class ClipMediaPreviewEntry {
    let image: NSImage
    let pixelSize: CGSize
    let hasTransparency: Bool

    init(image: NSImage, pixelSize: CGSize, hasTransparency: Bool) {
        self.image = image
        self.pixelSize = pixelSize
        self.hasTransparency = hasTransparency
    }

    var resolutionLabel: String {
        "\(Int(pixelSize.width.rounded()))×\(Int(pixelSize.height.rounded()))"
    }
}

/// 剪贴板图片与文件缩略图异步降采样缓存（基于 ImageIO，不阻塞主线程与头尾渲染）
final class ClipMediaPreviewCache {
    static let shared = ClipMediaPreviewCache()

    private let cache = NSCache<NSString, ClipMediaPreviewEntry>()
    private let decodeQueue = DispatchQueue(label: "com.traceflow.mediapreview", qos: .userInitiated, attributes: .concurrent)
    private let lock = NSLock()
    private var inFlight: [String: [(ClipMediaPreviewEntry?) -> Void]] = [:]

    init() {
        cache.countLimit = 180
        cache.totalCostLimit = 96 * 1024 * 1024
    }

    func clear() {
        cache.removeAllObjects()
    }

    func invalidate(clipID: String) {
        cache.removeObject(forKey: "img:\(clipID)" as NSString)
        cache.removeObject(forKey: "file:\(clipID)" as NSString)
    }

    /// 同步读取内存缓存（O(1)，无任何磁盘 I/O）
    func cachedPreview(for item: ClipItem) -> ClipMediaPreviewEntry? {
        cache.object(forKey: cacheKey(for: item) as NSString)
    }

    /// 异步加载并降采样预览图（命中内存缓存时直接返回，否则后台 ImageIO 解码并合并同 key 请求）
    func loadPreview(for item: ClipItem, completion: @escaping (ClipMediaPreviewEntry?) -> Void) {
        let key = cacheKey(for: item)
        if let hit = cache.object(forKey: key as NSString) {
            completion(hit)
            return
        }

        let targetURL = preferredImageURL(for: item)
        guard let url = targetURL else {
            completion(nil)
            return
        }
        let isFileThumb = (item.kind == .file)

        lock.lock()
        if inFlight[key] != nil {
            inFlight[key]?.append(completion)
            lock.unlock()
            return
        }
        inFlight[key] = [completion]
        lock.unlock()

        decodeQueue.async { [weak self] in
            let entry = Self.decodeEntry(from: url, isFileThumb: isFileThumb)
            guard let self = self else { return }

            if let entry = entry {
                let cost = Int(entry.image.size.width * entry.image.size.height * 4)
                self.cache.setObject(entry, forKey: key as NSString, cost: max(1, cost))
            }

            self.lock.lock()
            let callbacks = self.inFlight.removeValue(forKey: key) ?? []
            self.lock.unlock()

            DispatchQueue.main.async {
                for cb in callbacks { cb(entry) }
            }
        }
    }

    private func cacheKey(for item: ClipItem) -> String {
        let prefix = item.kind == .file ? "file" : "img"
        return "\(prefix):\(item.id)"
    }

    /// 图片卡片优先从 media/ 原图按原始宽高比降采样（自动绕过历史 256×256 正方形补边缩略图）
    private func preferredImageURL(for item: ClipItem) -> URL? {
        let fm = FileManager.default
        if item.kind == .image {
            if let media = item.mediaFile {
                let url = AppPaths.mediaURL(media)
                if fm.fileExists(atPath: url.path) { return url }
            }
            if let thumb = item.thumbnailFile {
                let url = AppPaths.thumbnailURL(thumb)
                if fm.fileExists(atPath: url.path) { return url }
            }
            return nil
        } else if item.kind == .file {
            if let thumb = item.thumbnailFile {
                let url = AppPaths.thumbnailURL(thumb)
                if fm.fileExists(atPath: url.path) { return url }
            }
            return nil
        }
        return nil
    }

    // MARK: - ImageIO 降采样与元数据解析

    /// 从任意图片 URL 解码原比例高清缩略图、真实原图像素尺寸与透明通道标志
    static func decodeEntry(from url: URL, isFileThumb: Bool = false) -> ClipMediaPreviewEntry? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }

        // 1. 读取真实原图像素尺寸（不整图解码）
        var pixelWidth: CGFloat = 0
        var pixelHeight: CGFloat = 0
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            var w = CGFloat((props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0)
            var h = CGFloat((props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0)
            let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
            if orientation >= 5 && orientation <= 8 {
                swap(&w, &h)
            }
            pixelWidth = w
            pixelHeight = h
        }

        // 2. 按比例动态决定降采样上限：保证超宽文字条/超长竖图在适度放大后依然锐利
        let maxPixelSize: Int
        if isFileThumb {
            maxPixelSize = 192
        } else if pixelWidth > 0 && pixelHeight > 0 {
            let aspect = pixelWidth / pixelHeight
            let naturalMax = Int(max(pixelWidth, pixelHeight).rounded())
            if aspect > 2.2 {
                // 保证超宽截图至少保留 ~320px 垂直像素供 Retina 2x 适度放大
                maxPixelSize = min(naturalMax, min(2800, max(840, Int((320.0 * aspect).rounded()))))
            } else if aspect < 0.65 {
                // 保证超长竖图至少保留 ~720px 水平像素
                maxPixelSize = min(naturalMax, min(2800, max(840, Int((720.0 / aspect).rounded()))))
            } else {
                maxPixelSize = min(naturalMax, 840)
            }
        } else {
            maxPixelSize = 840
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixelSize)
        ]

        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }

        let finalPixelSize = (pixelWidth > 0 && pixelHeight > 0)
            ? CGSize(width: pixelWidth, height: pixelHeight)
            : CGSize(width: cgImage.width, height: cgImage.height)

        let transparent = isFileThumb ? false : detectTransparency(in: cgImage)
        let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        return ClipMediaPreviewEntry(image: nsImage, pixelSize: finalPixelSize, hasTransparency: transparent)
    }

    /// 精确检测图像是否真正包含透明区域（过滤所有像素 Alpha 均为 255 的不透明 PNG 截屏）
    static func detectTransparency(in cgImage: CGImage) -> Bool {
        switch cgImage.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            return false
        default:
            break
        }

        let dim = 16
        var pixels = [UInt8](repeating: 255, count: dim * dim * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: dim,
            height: dim,
            bitsPerComponent: 8,
            bytesPerRow: dim * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }

        ctx.clear(CGRect(x: 0, y: 0, width: dim, height: dim))
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: dim, height: dim))

        var transparentCount = 0
        for i in 0..<(dim * dim) {
            if pixels[i * 4 + 3] < 240 {
                transparentCount += 1
            }
        }
        // 至少 4% 采样像素为透明，才视为透明抠图/素材
        return transparentCount >= max(6, (dim * dim) / 25)
    }

    /// 通用无补边原比例缩略图生成（供剪贴板捕获与历史导入共用，取代旧版 256×256 正方形垫边）
    static func makeAspectPreservingThumbnailPNG(from data: Data, maxPixelSize: Int = 512) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        return rep.representation(using: .png, properties: [:])
    }

    static func makeAspectPreservingThumbnailPNG(from image: NSImage, maxPixelSize: Int = 512) -> Data? {
        guard let tiff = image.tiffRepresentation else { return nil }
        return makeAspectPreservingThumbnailPNG(from: tiff, maxPixelSize: maxPixelSize)
    }
}

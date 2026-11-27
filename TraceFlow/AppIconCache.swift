import Foundation
import AppKit
import SwiftUI

/// 单个来源应用的视觉标识（高清图标 + 提取的边缘主色）
struct AppVisualIdentity {
    let bundleID: String
    let icon: NSImage?
    let edgeColorHex: UInt32
    let hasCustomIcon: Bool

    var edgeColor: Color { Color(hex: edgeColorHex) }
    var hexString: String { String(format: "#%06X", edgeColorHex) }

    static let fallbackHex: UInt32 = 0x64748B
}

/// 来源应用图标与边缘主色提取缓存：
/// 1. 优先从本机已安装应用（NSWorkspace）实时获取原生 Squircle 图标并持久化缓存；
/// 2. 本机未安装/已卸载时自动回退至本地 `app-icons/<bundleID>.png`（含 Paste 2.db 导入的 ZICON）；
/// 3. 边缘主色优先复用已持久化值（含 Paste ZCOLOR），否则缩放至 24×24 扫描图标实际不透明外轮廓提取并落盘；
/// 4. 全程按 bundleID 缓存在内存中，每个 App 整个生命周期只解析一次。
final class AppIconCache {
    static let shared = AppIconCache()

    private let lock = NSLock()
    private let imageCache = NSCache<NSString, NSImage>()
    private var colorHexMap: [String: UInt32] = [:]
    private var resolvedMissingIcons = Set<String>()
    private var persistWorkItem: DispatchWorkItem?
    private let ioQueue = DispatchQueue(label: "com.traceflow.appiconcache", qos: .utility)

    init() {
        imageCache.countLimit = 256
        loadColorsFromDiskLocked()
    }

    /// 切换存储目录或外部导入后重载磁盘缓存
    func reloadFromDisk() {
        lock.lock()
        imageCache.removeAllObjects()
        resolvedMissingIcons.removeAll()
        loadColorsFromDiskLocked()
        lock.unlock()
    }

    // MARK: - 读取与解析

    /// 同步获取应用图标与边缘主色（命中内存缓存时为 O(1) 无 I/O）
    func identity(bundleID: String, appName: String = "") -> AppVisualIdentity {
        let key = normalizedKey(bundleID: bundleID, appName: appName)
        guard !key.isEmpty else {
            return AppVisualIdentity(bundleID: "", icon: nil, edgeColorHex: AppVisualIdentity.fallbackHex, hasCustomIcon: false)
        }

        // 1. 命中内存缓存
        lock.lock()
        let cachedImage = imageCache.object(forKey: key as NSString)
        let cachedColor = colorHexMap[key]
        let knownMissing = resolvedMissingIcons.contains(key)
        lock.unlock()

        if let img = cachedImage, let hex = cachedColor {
            return AppVisualIdentity(bundleID: bundleID, icon: img, edgeColorHex: hex, hasCustomIcon: true)
        }
        if knownMissing, let hex = cachedColor {
            return AppVisualIdentity(bundleID: bundleID, icon: nil, edgeColorHex: hex, hasCustomIcon: false)
        }

        // 2. 三级优先级解析图标
        var resolvedIcon: NSImage? = cachedImage
        if resolvedIcon == nil && !knownMissing {
            resolvedIcon = loadInstalledAppIcon(bundleID: bundleID)
                ?? loadCachedDiskIcon(key: key)
        }

        // 3. 解析边缘主色（优先复用已保存的 Paste ZCOLOR / 缓存色）
        var resolvedHex: UInt32
        if let hex = cachedColor {
            resolvedHex = hex
        } else if let icon = resolvedIcon, let extracted = Self.extractEdgeColor(from: icon) {
            resolvedHex = extracted
        } else {
            resolvedHex = Self.deterministicFallbackHex(for: key)
        }

        // 4. 写入内存缓存并异步持久化
        lock.lock()
        if let img = resolvedIcon {
            imageCache.setObject(img, forKey: key as NSString)
            resolvedMissingIcons.remove(key)
        } else {
            resolvedMissingIcons.insert(key)
        }
        let colorChanged = (colorHexMap[key] != resolvedHex)
        colorHexMap[key] = resolvedHex
        lock.unlock()

        if colorChanged {
            schedulePersistColors()
        }
        if let img = resolvedIcon, !bundleID.isEmpty {
            persistIconIfMissing(img, key: key)
        }

        return AppVisualIdentity(
            bundleID: bundleID,
            icon: resolvedIcon,
            edgeColorHex: resolvedHex,
            hasCustomIcon: resolvedIcon != nil
        )
    }

    /// 后台预热（剪贴板捕获新条目时调用）
    func warmCache(bundleID: String, appName: String = "") {
        guard !bundleID.isEmpty else { return }
        ioQueue.async { [weak self] in
            _ = self?.identity(bundleID: bundleID, appName: appName)
        }
    }

    // MARK: - Paste 导入与备份合并写入

    /// 导入 Paste 2.db 的 ZAPPLICATION 时顺带落盘 ZICON PNG 与 ZCOLOR（32 位 ARGB）
    func cacheImportedApp(bundleID: String,
                          appName: String = "",
                          iconData: Data?,
                          argbColor: Int64?,
                          directory: URL? = nil) {
        let key = normalizedKey(bundleID: bundleID, appName: appName)
        guard !key.isEmpty else { return }

        let targetDir = directory ?? AppPaths.appIcons
        try? FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)

        var loadedIcon: NSImage?
        if let data = iconData, !data.isEmpty, let img = NSImage(data: data) {
            loadedIcon = img
            let iconURL = targetDir.appendingPathComponent("\(safeFilename(key)).png")
            if !FileManager.default.fileExists(atPath: iconURL.path) {
                try? data.write(to: iconURL, options: .atomic)
            }
        }

        var hexColor: UInt32?
        if let argb = argbColor {
            let rgb = UInt32(bitPattern: Int32(truncatingIfNeeded: argb)) & 0x00FF_FFFF
            if rgb != 0 {
                hexColor = rgb
            }
        }
        if hexColor == nil, let img = loadedIcon {
            hexColor = Self.extractEdgeColor(from: img)
        }

        // 若写入自定义测试目录，则同步写到该目录的 colors.json；否则更新全局单例缓存
        if let customDir = directory {
            let colorsURL = customDir.appendingPathComponent("colors.json")
            var dict = readColorsFile(at: colorsURL)
            if let hex = hexColor {
                dict[key] = String(format: "#%06X", hex)
                writeColorsFile(dict, to: colorsURL)
            }
            return
        }

        lock.lock()
        if let img = loadedIcon {
            imageCache.setObject(img, forKey: key as NSString)
            resolvedMissingIcons.remove(key)
        }
        if let hex = hexColor {
            colorHexMap[key] = hex
        }
        lock.unlock()

        if hexColor != nil {
            schedulePersistColors()
        }
    }

    /// 从备份解压目录合并 app-icons/（PNG 图标 + colors.json）
    func mergeCachedIcons(from sourceDir: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: sourceDir.path) else { return }
        AppPaths.ensure()

        if let items = try? fm.contentsOfDirectory(at: sourceDir, includingPropertiesForKeys: nil) {
            for item in items where item.pathExtension.lowercased() == "png" {
                let dst = AppPaths.appIcons.appendingPathComponent(item.lastPathComponent)
                if !fm.fileExists(atPath: dst.path) {
                    try? fm.copyItem(at: item, to: dst)
                }
            }
        }

        let srcColors = readColorsFile(at: sourceDir.appendingPathComponent("colors.json"))
        if !srcColors.isEmpty {
            lock.lock()
            for (k, v) in srcColors {
                if colorHexMap[k] == nil, let hex = Self.parseHex(v) {
                    colorHexMap[k] = hex
                }
            }
            lock.unlock()
            schedulePersistColors()
        }
        reloadFromDisk()
    }

    // MARK: - 边缘主色提取算法（24×24 轮廓扫描 + 饱和度加权）

    /// 从应用图标外轮廓提取边缘主色（返回 0xRRGGBB）：
    /// - macOS Squircle 图标外圈约有 10% 透明留白，因此从上下左右四侧向内扫描，定位每个方向最早命中的 2 个不透明像素作为真实轮廓；
    /// - 过滤极暗、极白与低饱和灰边，按饱和度加权计算平均 RGB，让边缘渐变色自然且辨识度高；
    /// - 若整图标为黑白单色（如终端），回退为不透明轮廓的平均色。
    static func extractEdgeColor(from image: NSImage) -> UInt32? {
        let dim = 24
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: dim,
            pixelsHigh: dim,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: dim * 4,
            bitsPerPixel: 32
        ) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: NSRect(x: 0, y: 0, width: dim, height: dim),
                   from: .zero,
                   operation: .copy,
                   fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()

        guard let data = rep.bitmapData else { return nil }
        let bpr = rep.bytesPerRow

        func rgba(_ x: Int, _ y: Int) -> (r: Double, g: Double, b: Double, a: Double) {
            let offset = y * bpr + x * 4
            let a = Double(data[offset + 3])
            if a <= 0 { return (0, 0, 0, 0) }
            // NSBitmapImageRep 默认可能是预乘 Alpha，还原为直通 sRGB 避免暗边偏黑
            let scale = 255.0 / a
            let r = min(255.0, Double(data[offset]) * scale)
            let g = min(255.0, Double(data[offset + 1]) * scale)
            let b = min(255.0, Double(data[offset + 2]) * scale)
            return (r, g, b, a)
        }

        // 从四条边向中心扫描，每行/每列最多采集最外侧 2 个不透明像素
        var edgeCoords = Set<Int>()
        for y in 0..<dim {
            var leftFound = 0
            for x in 0..<dim {
                if rgba(x, y).a >= 150 {
                    edgeCoords.insert(y * dim + x)
                    leftFound += 1
                    if leftFound >= 2 { break }
                }
            }
            var rightFound = 0
            for x in stride(from: dim - 1, through: 0, by: -1) {
                if rgba(x, y).a >= 150 {
                    edgeCoords.insert(y * dim + x)
                    rightFound += 1
                    if rightFound >= 2 { break }
                }
            }
        }
        for x in 0..<dim {
            var topFound = 0
            for y in 0..<dim {
                if rgba(x, y).a >= 150 {
                    edgeCoords.insert(y * dim + x)
                    topFound += 1
                    if topFound >= 2 { break }
                }
            }
            var bottomFound = 0
            for y in stride(from: dim - 1, through: 0, by: -1) {
                if rgba(x, y).a >= 150 {
                    edgeCoords.insert(y * dim + x)
                    bottomFound += 1
                    if bottomFound >= 2 { break }
                }
            }
        }

        guard !edgeCoords.isEmpty else { return nil }

        var sumR = 0.0, sumG = 0.0, sumB = 0.0, sumW = 0.0
        var fallbackR = 0.0, fallbackG = 0.0, fallbackB = 0.0, fallbackCount = 0.0

        for idx in edgeCoords {
            let x = idx % dim
            let y = idx / dim
            let px = rgba(x, y)
            fallbackR += px.r
            fallbackG += px.g
            fallbackB += px.b
            fallbackCount += 1

            let maxC = max(px.r, max(px.g, px.b))
            let minC = min(px.r, min(px.g, px.b))
            let sat = maxC > 0 ? (maxC - minC) / maxC : 0
            let lum = (0.299 * px.r + 0.587 * px.g + 0.114 * px.b) / 255.0

            // 过滤纯白边、纯黑边和低饱和中性灰
            if sat >= 0.18 && lum >= 0.12 && lum <= 0.94 {
                let weight = 0.35 + sat * sat * 1.8
                sumR += px.r * weight
                sumG += px.g * weight
                sumB += px.b * weight
                sumW += weight
            }
        }

        let finalR: Int
        let finalG: Int
        let finalB: Int
        if sumW > 0 {
            finalR = Int((sumR / sumW).rounded())
            finalG = Int((sumG / sumW).rounded())
            finalB = Int((sumB / sumW).rounded())
        } else if fallbackCount > 0 {
            finalR = Int((fallbackR / fallbackCount).rounded())
            finalG = Int((fallbackG / fallbackCount).rounded())
            finalB = Int((fallbackB / fallbackCount).rounded())
        } else {
            return nil
        }

        let r = UInt32(max(0, min(255, finalR)))
        let g = UInt32(max(0, min(255, finalG)))
        let b = UInt32(max(0, min(255, finalB)))
        return (r << 16) | (g << 8) | b
    }

    // MARK: - 内部磁盘与系统加载辅助

    private func normalizedKey(bundleID: String, appName: String) -> String {
        let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let name = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "" : "name.\(name)"
    }

    private func safeFilename(_ key: String) -> String {
        key.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: "..", with: "_")
    }

    private func loadInstalledAppIcon(bundleID: String) -> NSImage? {
        guard !bundleID.isEmpty,
              let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return nil
        }
        let icon = NSWorkspace.shared.icon(forFile: appURL.path)
        icon.size = NSSize(width: 128, height: 128)
        return icon
    }

    private func loadCachedDiskIcon(key: String) -> NSImage? {
        let url = AppPaths.appIconURL(bundleID: key)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return NSImage(contentsOf: url)
    }

    private func persistIconIfMissing(_ image: NSImage, key: String) {
        let url = AppPaths.appIconURL(bundleID: key)
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        ioQueue.async {
            AppPaths.ensure()
            let size = NSSize(width: 128, height: 128)
            let canvas = NSImage(size: size)
            canvas.lockFocus()
            image.draw(in: NSRect(origin: .zero, size: size),
                       from: .zero, operation: .sourceOver, fraction: 1.0)
            canvas.unlockFocus()
            guard let tiff = canvas.tiffRepresentation,
                  let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) else { return }
            try? png.write(to: url, options: .atomic)
        }
    }

    private func loadColorsFromDiskLocked() {
        let raw = readColorsFile(at: AppPaths.appIconColorsURL)
        var parsed: [String: UInt32] = [:]
        for (k, v) in raw {
            if let hex = Self.parseHex(v) { parsed[k] = hex }
        }
        colorHexMap = parsed
    }

    private func schedulePersistColors() {
        ioQueue.async { [weak self] in
            guard let self = self else { return }
            self.persistWorkItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                self.lock.lock()
                let snapshot = self.colorHexMap
                self.lock.unlock()
                var dict: [String: String] = [:]
                for (k, v) in snapshot { dict[k] = String(format: "#%06X", v) }
                AppPaths.ensure()
                self.writeColorsFile(dict, to: AppPaths.appIconColorsURL)
            }
            self.persistWorkItem = item
            self.ioQueue.asyncAfter(deadline: .now() + 0.35, execute: item)
        }
    }

    private func readColorsFile(at url: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private func writeColorsFile(_ dict: [String: String], to url: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(dict) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private static func parseHex(_ str: String) -> UInt32? {
        let clean = str.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        guard clean.count == 6 else { return nil }
        return UInt32(clean, radix: 16)
    }

    private static func deterministicFallbackHex(for key: String) -> UInt32 {
        let palette: [UInt32] = [0x3B82F6, 0x0EA5E9, 0x10B981, 0x8B5CF6, 0xF59E0B, 0xEC4899, 0x64748B]
        let hash = key.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
        return palette[abs(hash) % palette.count]
    }
}

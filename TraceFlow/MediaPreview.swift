import Foundation
import SwiftUI
import AppKit
import ImageIO
import AVFoundation
import AVKit

// MARK: - 媒体文件分类（零第三方依赖：图片 ImageIO/NSImage + 音视频系统原生 AVKit）

enum MediaFileKind: Equatable, Hashable {
    case image
    case video
    case audio
    case unsupportedMedia

    static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tiff", "tif", "bmp", "ico", "icns"
    ]

    static let nativeVideoExtensions: Set<String> = [
        "mp4", "mov", "m4v", "3gp"
    ]

    static let nativeAudioExtensions: Set<String> = [
        "mp3", "m4a", "wav", "aiff", "aif", "aac", "flac", "caf", "m4r"
    ]

    static let externalOnlyMediaExtensions: Set<String> = [
        "mkv", "avi", "flv", "wmv", "webm", "rmvb", "rm", "vob", "ogv",
        "ogg", "opus", "wma", "ape"
    ]

    static func classify(url: URL) -> MediaFileKind? {
        let ext = url.pathExtension.lowercased()
        if imageExtensions.contains(ext) { return .image }
        if nativeVideoExtensions.contains(ext) { return .video }
        if nativeAudioExtensions.contains(ext) { return .audio }
        if externalOnlyMediaExtensions.contains(ext) { return .unsupportedMedia }
        return nil
    }

    static func siblingURLs(around url: URL, kind: MediaFileKind) -> [URL] {
        let stdTarget = url.standardizedFileURL
        let dir = stdTarget.deletingLastPathComponent()
        let allowed: Set<MediaFileKind>
        switch kind {
        case .image:
            allowed = [.image]
        case .video, .audio, .unsupportedMedia:
            allowed = [.video, .audio, .unsupportedMedia]
        }

        let contents = (try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        var list = contents.compactMap { item -> URL? in
            let vals = try? item.resourceValues(forKeys: [.isDirectoryKey])
            if vals?.isDirectory == true { return nil }
            guard let k = classify(url: item), allowed.contains(k) else { return nil }
            return item.standardizedFileURL
        }

        if !list.contains(where: { $0.path == stdTarget.path }) {
            list.append(stdTarget)
        }

        list.sort { a, b in
            a.lastPathComponent.localizedStandardCompare(b.lastPathComponent) == .orderedAscending
        }
        return list
    }

    static func formatDuration(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds > 0 else { return "00:00" }
        let total = Int(seconds.rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }
}

// MARK: - 媒体预览会话（单个标签页内支持同目录上一张/下一张、缩放平移与原生音视频播放）

final class MediaSession: ObservableObject {
    @Published private(set) var url: URL
    @Published private(set) var kind: MediaFileKind
    @Published private(set) var siblingURLs: [URL] = []
    @Published private(set) var currentIndex: Int = 0
    @Published private(set) var byteCount: Int64 = 0

    // 图片状态
    @Published private(set) var image: NSImage? = nil
    @Published private(set) var pixelSize: CGSize = .zero
    @Published private(set) var isAnimatedGIF: Bool = false
    @Published private(set) var isLoadingImage: Bool = false
    @Published private(set) var imageError: String? = nil

    /// true = 适应窗口；false = 使用 customScale（相对 1:1 逻辑尺寸）
    @Published var isFitToWindow: Bool = true
    @Published var customScale: CGFloat = 1.0
    @Published var panOffset: CGSize = .zero
    @Published var viewportSize: CGSize = CGSize(width: 640, height: 420)

    // 音视频状态（AVKit）
    @Published private(set) var player: AVPlayer? = nil
    @Published private(set) var durationSeconds: Double = 0
    @Published private(set) var videoResolution: CGSize = .zero
    @Published private(set) var mediaError: String? = nil

    /// 同目录切换上一张/下一张时通知外层 EditorSession 更新标签标题与文件监听
    var onURLChange: ((URL) -> Void)?

    private var loadGeneration: Int = 0
    private var statusObservation: NSKeyValueObservation?

    static let minScale: CGFloat = 0.1
    static let maxScale: CGFloat = 8.0

    init(url: URL, kind: MediaFileKind) {
        self.url = url.standardizedFileURL
        self.kind = kind
        refreshSiblings()
        loadCurrentMedia()
    }

    deinit {
        stop()
    }

    var formatExtension: String {
        let ext = url.pathExtension.uppercased()
        return ext.isEmpty ? "MEDIA" : ext
    }

    var canGoPrevious: Bool {
        siblingURLs.count > 1 && currentIndex > 0
    }

    var canGoNext: Bool {
        siblingURLs.count > 1 && currentIndex + 1 < siblingURLs.count
    }

    /// 计算图片在当前视口下「适应窗口」时的缩放比例
    var fitScale: CGFloat {
        let base = imageDisplayBaseSize
        guard base.width > 1, base.height > 1 else { return 1.0 }
        let availW = max(80, viewportSize.width - 72)
        let availH = max(80, viewportSize.height - 96)
        return min(1.0, min(availW / base.width, availH / base.height))
    }

    /// 图片 1:1 时的逻辑基准尺寸（优先取真实像素尺寸以保证缩放百分比准确直观）
    var imageDisplayBaseSize: CGSize {
        if pixelSize.width > 1 && pixelSize.height > 1 {
            return pixelSize
        }
        if let sz = image?.size, sz.width > 1 && sz.height > 1 {
            return sz
        }
        return CGSize(width: 400, height: 300)
    }

    var effectiveScale: CGFloat {
        isFitToWindow ? fitScale : customScale
    }

    var zoomPercentText: String {
        "\(Int((effectiveScale * 100).rounded()))%"
    }

    var renderedImageSize: CGSize {
        let base = imageDisplayBaseSize
        let s = effectiveScale
        return CGSize(width: max(1, base.width * s), height: max(1, base.height * s))
    }

    // MARK: 缩放与平移

    func zoomIn() {
        let current = effectiveScale
        let next = min(Self.maxScale, current * 1.25)
        applyCustomScale(next)
    }

    func zoomOut() {
        let current = effectiveScale
        let next = max(Self.minScale, current / 1.25)
        applyCustomScale(next)
    }

    func zoom(by factor: CGFloat) {
        guard factor.isFinite && factor > 0 else { return }
        let next = min(Self.maxScale, max(Self.minScale, effectiveScale * factor))
        applyCustomScale(next)
    }

    func setActualSize() {
        isFitToWindow = false
        customScale = 1.0
        panOffset = .zero
    }

    func fitToWindow() {
        isFitToWindow = true
        customScale = fitScale
        panOffset = .zero
    }

    func toggleFitOrActualSize() {
        if isFitToWindow {
            setActualSize()
        } else {
            fitToWindow()
        }
    }

    private func applyCustomScale(_ scale: CGFloat) {
        isFitToWindow = false
        customScale = scale
        let rendered = renderedImageSize
        if rendered.width <= viewportSize.width && rendered.height <= viewportSize.height {
            panOffset = .zero
        }
    }

    // MARK: 上一张 / 下一张

    func previous() {
        refreshSiblings()
        guard canGoPrevious else { return }
        switchTo(url: siblingURLs[currentIndex - 1])
    }

    func next() {
        refreshSiblings()
        guard canGoNext else { return }
        switchTo(url: siblingURLs[currentIndex + 1])
    }

    func switchTo(url newURL: URL) {
        let std = newURL.standardizedFileURL
        guard std.path != self.url.path else { return }
        stopPlayback()
        self.url = std
        self.kind = MediaFileKind.classify(url: std) ?? .unsupportedMedia
        self.isFitToWindow = true
        self.customScale = 1.0
        self.panOffset = .zero
        refreshSiblings()
        loadCurrentMedia()
        onURLChange?(std)
    }

    func syncExternalRename(to newURL: URL) {
        let std = newURL.standardizedFileURL
        self.url = std
        if let detected = MediaFileKind.classify(url: std) {
            self.kind = detected
        }
        refreshSiblings()
        loadCurrentMedia()
    }

    func reloadFromDisk() {
        refreshSiblings()
        loadCurrentMedia()
    }

    // MARK: 播放生命周期

    func pause() {
        player?.pause()
    }

    func stop() {
        stopPlayback()
    }

    func togglePlayPause() {
        guard let player else { return }
        if player.rate > 0 {
            player.pause()
        } else {
            if let item = player.currentItem,
               item.duration.isNumeric,
               CMTimeCompare(player.currentTime(), item.duration) >= 0 {
                player.seek(to: .zero)
            }
            player.play()
        }
    }

    private func stopPlayback() {
        statusObservation?.invalidate()
        statusObservation = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
    }

    // MARK: 内部加载逻辑

    private func refreshSiblings() {
        let list = MediaFileKind.siblingURLs(around: url, kind: kind)
        siblingURLs = list
        currentIndex = list.firstIndex(where: { $0.path == url.path }) ?? 0
    }

    private func loadCurrentMedia() {
        loadGeneration &+= 1
        let gen = loadGeneration
        let targetURL = url

        if let attrs = try? FileManager.default.attributesOfItem(atPath: targetURL.path),
           let size = attrs[.size] as? NSNumber {
            byteCount = size.int64Value
        } else {
            byteCount = 0
        }

        imageError = nil
        mediaError = nil
        durationSeconds = 0
        videoResolution = .zero

        switch kind {
        case .image:
            stopPlayback()
            isLoadingImage = true
            isAnimatedGIF = targetURL.pathExtension.lowercased() == "gif"
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let result = Self.decodeImage(at: targetURL)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.loadGeneration == gen else { return }
                    self.isLoadingImage = false
                    if let decoded = result {
                        self.image = decoded.image
                        self.pixelSize = decoded.pixelSize
                        self.imageError = nil
                    } else {
                        self.image = nil
                        self.pixelSize = .zero
                        self.imageError = "无法解码此图片文件，文件可能已损坏或格式不受系统支持。"
                    }
                }
            }

        case .video, .audio:
            image = nil
            pixelSize = .zero
            isLoadingImage = false
            loadAVPlayer(for: targetURL, generation: gen)

        case .unsupportedMedia:
            stopPlayback()
            image = nil
            pixelSize = .zero
            isLoadingImage = false
        }
    }

    private func loadAVPlayer(for targetURL: URL, generation gen: Int) {
        stopPlayback()
        let asset = AVURLAsset(url: targetURL)
        let item = AVPlayerItem(asset: asset)
        let avPlayer = AVPlayer(playerItem: item)
        avPlayer.actionAtItemEnd = .pause
        self.player = avPlayer

        statusObservation = item.observe(\.status, options: [.new, .initial]) { [weak self] observed, _ in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.loadGeneration == gen else { return }
                if observed.status == .failed {
                    self.mediaError = observed.error?.localizedDescription ?? "系统原生解码器不支持该媒体编码格式。"
                }
            }
        }

        // 后台读取时长与视频分辨率（兼容 macOS 12+）
        asset.loadValuesAsynchronously(forKeys: ["duration", "tracks", "playable"]) { [weak self] in
            var duration: Double = 0
            if asset.statusOfValue(forKey: "duration", error: nil) == .loaded {
                let sec = CMTimeGetSeconds(asset.duration)
                if sec.isFinite && sec > 0 { duration = sec }
            }
            var res = CGSize.zero
            if asset.statusOfValue(forKey: "tracks", error: nil) == .loaded,
               let vTrack = asset.tracks(withMediaType: .video).first {
                let transformed = vTrack.naturalSize.applying(vTrack.preferredTransform)
                res = CGSize(width: abs(transformed.width), height: abs(transformed.height))
            }
            var unplayable = false
            if asset.statusOfValue(forKey: "playable", error: nil) == .loaded, !asset.isPlayable {
                unplayable = true
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.loadGeneration == gen else { return }
                self.durationSeconds = duration
                self.videoResolution = res
                if unplayable && self.mediaError == nil {
                    self.mediaError = "系统原生 AVKit 不支持此视频/音频编码，请使用默认应用播放。"
                }
            }
        }
    }

    private static func decodeImage(at url: URL) -> (image: NSImage, pixelSize: CGSize)? {
        var pixelSize = CGSize.zero
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            var w = CGFloat((props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0)
            var h = CGFloat((props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0)
            let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
            if orientation >= 5 && orientation <= 8 {
                swap(&w, &h)
            }
            if w > 0 && h > 0 {
                pixelSize = CGSize(width: w, height: h)
            }
        }
        guard let nsImage = NSImage(contentsOf: url) else { return nil }
        if pixelSize.width <= 0 || pixelSize.height <= 0 {
            if let rep = nsImage.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 {
                pixelSize = CGSize(width: rep.pixelsWide, height: rep.pixelsHigh)
            } else {
                pixelSize = nsImage.size
            }
        }
        return (nsImage, pixelSize)
    }
}

// MARK: - 方案一：标签页内媒体预览主工作区

struct MediaWorkspaceView: View {
    @ObservedObject var media: MediaSession
    @ObservedObject var editorSession: EditorSession

    @State private var dragStartOffset: CGSize? = nil

    var body: some View {
        ZStack {
            TF.editorBG

            switch media.kind {
            case .image:
                imageViewerBody
            case .video:
                videoPlayerBody
            case .audio:
                audioPlayerBody
            case .unsupportedMedia:
                unsupportedMediaBody(reason: "当前格式（.\(media.formatExtension.lowercased())）不在 macOS 原生解码支持范围内。")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .background(
            MediaKeyboardWheelMonitor(
                kind: media.kind,
                onPrevious: { media.previous() },
                onNext: { media.next() },
                onZoomBy: { factor in media.zoom(by: factor) },
                onTogglePlayPause: { media.togglePlayPause() }
            )
            .frame(width: 0, height: 0)
        )
    }

    // MARK: 图片预览（居中画布 + 左右切换箭头 + 底部悬浮缩放胶囊）

    private var imageViewerBody: some View {
        GeometryReader { geo in
            ZStack {
                if let error = media.imageError {
                    unsupportedMediaBody(reason: error)
                } else if let img = media.image {
                    let rendered = media.renderedImageSize
                    let canPan = rendered.width > geo.size.width + 2 || rendered.height > geo.size.height + 2

                    Group {
                        if media.isAnimatedGIF {
                            AnimatedGIFImageView(url: media.url)
                                .frame(width: rendered.width, height: rendered.height)
                        } else {
                            Image(nsImage: img)
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(contentMode: .fit)
                                .frame(width: rendered.width, height: rendered.height)
                        }
                    }
                    .shadow(color: Color.black.opacity(0.28), radius: 14, x: 0, y: 6)
                    .offset(media.panOffset)
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .center)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        withAnimation(.easeOut(duration: 0.16)) {
                            media.toggleFitOrActualSize()
                        }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 2)
                            .onChanged { value in
                                guard canPan else { return }
                                if dragStartOffset == nil {
                                    dragStartOffset = media.panOffset
                                }
                                let base = dragStartOffset ?? .zero
                                media.panOffset = CGSize(
                                    width: base.width + value.translation.width,
                                    height: base.height + value.translation.height
                                )
                            }
                            .onEnded { _ in
                                dragStartOffset = nil
                            }
                    )
                    .gesture(
                        MagnificationGesture()
                            .onChanged { value in
                                if value.isFinite && value > 0 {
                                    media.zoom(by: pow(value, 0.15))
                                }
                            }
                    )
                } else if media.isLoadingImage {
                    ProgressView()
                        .controlSize(.regular)
                }

                // 左右切换箭头（同目录多张图片时显示）
                if media.siblingURLs.count > 1 {
                    HStack {
                        MediaNavArrowButton(symbol: "chevron.left", disabled: !media.canGoPrevious, help: "上一张 (←)") {
                            media.previous()
                        }
                        .padding(.leading, 18)

                        Spacer()

                        MediaNavArrowButton(symbol: "chevron.right", disabled: !media.canGoNext, help: "下一张 (→)") {
                            media.next()
                        }
                        .padding(.trailing, 18)
                    }
                }

                // 底部居中悬浮缩放胶囊（− 100% + | 适应 | 1 / N）
                VStack {
                    Spacer()
                    imageControlPill
                        .padding(.bottom, 18)
                }
            }
            .onAppear {
                updateViewportSize(geo.size)
            }
            .onChange(of: geo.size) { newSize in
                updateViewportSize(newSize)
            }
        }
    }

    private func updateViewportSize(_ size: CGSize) {
        guard size.width > 10 && size.height > 10 else { return }
        if abs(media.viewportSize.width - size.width) > 1 || abs(media.viewportSize.height - size.height) > 1 {
            media.viewportSize = size
        }
    }

    private var imageControlPill: some View {
        HStack(spacing: 2) {
            PillIconBtn(symbol: "minus", help: "缩小 (⌘-)") {
                withAnimation(.easeOut(duration: 0.12)) { media.zoomOut() }
            }

            Button {
                withAnimation(.easeOut(duration: 0.14)) { media.setActualSize() }
            } label: {
                Text(media.zoomPercentText)
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundColor(TF.inkStrong)
                    .frame(minWidth: 48, minHeight: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("点击还原 100% 原始尺寸")

            PillIconBtn(symbol: "plus", help: "放大 (⌘+)") {
                withAnimation(.easeOut(duration: 0.12)) { media.zoomIn() }
            }

            Rectangle()
                .fill(TF.border10)
                .frame(width: 1, height: 14)
                .padding(.horizontal, 5)

            Button {
                withAnimation(.easeOut(duration: 0.14)) { media.fitToWindow() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 10, weight: .semibold))
                    Text("适应")
                        .font(.system(size: 11.5, weight: media.isFitToWindow ? .semibold : .regular))
                }
                .foregroundColor(media.isFitToWindow ? TF.blue400 : TF.inkMuted)
                .padding(.horizontal, 7)
                .frame(height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(media.isFitToWindow ? TF.blue500.opacity(0.16) : Color.clear)
                )
            }
            .buttonStyle(.plain)
            .help("适应窗口大小 (⌘0)")

            if media.siblingURLs.count > 1 {
                Rectangle()
                    .fill(TF.border10)
                    .frame(width: 1, height: 14)
                    .padding(.horizontal, 5)

                Text("\(media.currentIndex + 1) / \(media.siblingURLs.count)")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundColor(TF.inkSubtle)
                    .padding(.horizontal, 6)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(TF.popupBG.opacity(0.92))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(TF.border10, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.32), radius: 12, x: 0, y: 4)
    }

    // MARK: 原生 AVKit 视频播放

    private var videoPlayerBody: some View {
        ZStack {
            if let error = media.mediaError {
                unsupportedMediaBody(reason: error)
            } else if let player = media.player {
                NativeAVPlayerView(player: player, showsFullScreenToggle: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black)

                if media.siblingURLs.count > 1 {
                    HStack {
                        MediaNavArrowButton(symbol: "chevron.left", disabled: !media.canGoPrevious, help: "上一个媒体") {
                            media.previous()
                        }
                        .padding(.leading, 14)

                        Spacer()

                        MediaNavArrowButton(symbol: "chevron.right", disabled: !media.canGoNext, help: "下一个媒体") {
                            media.next()
                        }
                        .padding(.trailing, 14)
                    }
                }
            } else {
                ProgressView()
            }
        }
    }

    // MARK: 原生 AVKit 音频播放

    private var audioPlayerBody: some View {
        ZStack {
            if let error = media.mediaError {
                unsupportedMediaBody(reason: error)
            } else {
                VStack(spacing: 18) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(TF.blue500.opacity(0.14))
                            .frame(width: 84, height: 84)
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .stroke(TF.blue500.opacity(0.30), lineWidth: 1)
                            .frame(width: 84, height: 84)
                        Image(systemName: "waveform")
                            .font(.system(size: 34, weight: .medium))
                            .foregroundColor(TF.blue400)
                    }

                    VStack(spacing: 5) {
                        Text(media.url.lastPathComponent)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(TF.inkStrong)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                        HStack(spacing: 6) {
                            Text(media.formatExtension)
                            if media.durationSeconds > 0 {
                                Text("·")
                                Text(MediaFileKind.formatDuration(media.durationSeconds))
                            }
                            if media.byteCount > 0 {
                                Text("·")
                                Text(Int(min(media.byteCount, Int64(Int.max))).tfBytes())
                            }
                        }
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundColor(TF.inkSubtle)
                    }

                    if let player = media.player {
                        NativeAVPlayerView(player: player, showsFullScreenToggle: false)
                            .frame(width: 440, height: 48)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(TF.border10, lineWidth: 1)
                            )
                    }

                    if media.siblingURLs.count > 1 {
                        HStack(spacing: 12) {
                            Button { media.previous() } label: {
                                Label("上一首", systemImage: "backward.end.fill")
                                    .font(.system(size: 11.5))
                            }
                            .buttonStyle(.bordered)
                            .disabled(!media.canGoPrevious)

                            Text("\(media.currentIndex + 1) / \(media.siblingURLs.count)")
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundColor(TF.inkSubtle)

                            Button { media.next() } label: {
                                Label("下一首", systemImage: "forward.end.fill")
                                    .font(.system(size: 11.5))
                            }
                            .buttonStyle(.bordered)
                            .disabled(!media.canGoNext)
                        }
                    }
                }
                .padding(28)
                .frame(maxWidth: 520)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(TF.chromeBG)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(TF.border10, lineWidth: 1)
                )
            }
        }
    }

    // MARK: 不支持格式 / 外部应用回退卡片

    private func unsupportedMediaBody(reason: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: media.kind == .image ? "photo.badge.exclamationmark" : "film")
                .font(.system(size: 40))
                .foregroundColor(TF.inkSubtle)

            Text(media.url.lastPathComponent)
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundColor(TF.inkStrong)
                .lineLimit(2)
                .multilineTextAlignment(.center)

            Text(reason)
                .font(.system(size: 12))
                .foregroundColor(TF.inkMuted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)

            HStack(spacing: 10) {
                Button {
                    FileActions.openWithDefaultApp(media.url)
                } label: {
                    Label("用默认应用打开", systemImage: "arrow.up.forward.app")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.borderedProminent)

                Button {
                    FileActions.revealInFinder(media.url)
                } label: {
                    Label("在访达中显示", systemImage: "folder")
                        .font(.system(size: 12))
                }
                .buttonStyle(.bordered)
            }
            .padding(.top, 4)
        }
        .padding(28)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(TF.chromeBG)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(TF.border10, lineWidth: 1)
        )
    }
}

// MARK: - 媒体预览底部状态栏（28pt，与文本/画板状态栏一致）

struct MediaStatusBar: View {
    @ObservedObject var media: MediaSession
    @ObservedObject var editorSession: EditorSession

    private var rightMetaText: String {
        var parts: [String] = []
        switch media.kind {
        case .image:
            if media.pixelSize.width > 0 && media.pixelSize.height > 0 {
                parts.append("\(Int(media.pixelSize.width.rounded())) × \(Int(media.pixelSize.height.rounded()))")
            }
        case .video:
            if media.videoResolution.width > 0 && media.videoResolution.height > 0 {
                parts.append("\(Int(media.videoResolution.width.rounded())) × \(Int(media.videoResolution.height.rounded()))")
            }
            if media.durationSeconds > 0 {
                parts.append(MediaFileKind.formatDuration(media.durationSeconds))
            }
        case .audio:
            if media.durationSeconds > 0 {
                parts.append(MediaFileKind.formatDuration(media.durationSeconds))
            }
        case .unsupportedMedia:
            break
        }
        parts.append(media.formatExtension)
        if media.byteCount > 0 {
            parts.append(Int(min(media.byteCount, Int64(Int.max))).tfBytes())
        }
        return parts.joined(separator: " · ")
    }

    private var leftHintText: String {
        switch media.kind {
        case .image:
            return media.siblingURLs.count > 1
                ? "← / → 切换上一张/下一张 · 滚轮或双指缩放 · 双击切换 1:1"
                : "滚轮或双指缩放 · 放大后拖动平移 · 双击切换 1:1"
        case .video, .audio:
            return "Space 播放 / 暂停 · 系统原生 AVKit"
        case .unsupportedMedia:
            return "未内置解码器 · 可交由系统默认播放器打开"
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(leftHintText)
                .lineLimit(1)

            Button {
                FileActions.openWithDefaultApp(media.url)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.forward.app")
                        .font(.system(size: 10))
                    Text("默认应用打开")
                }
                .foregroundColor(TF.inkMuted)
                .padding(.horizontal, 7)
                .frame(height: 20)
                .background(RoundedRectangle(cornerRadius: 4).fill(TF.surfaceSubtle))
            }
            .buttonStyle(.plain)

            Spacer(minLength: 8)

            Text(rightMetaText)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundColor(TF.inkMuted)
                .lineLimit(1)
        }
        .font(.system(size: 11.5))
        .foregroundColor(TF.inkSubtle)
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(TF.chromeBG)
        .overlay(alignment: .top) { Rectangle().fill(TF.hairline).frame(height: 1) }
    }
}

// MARK: - 轻量控件与原生 AppKit / AVKit 桥接

private struct MediaNavArrowButton: View {
    let symbol: String
    let disabled: Bool
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(disabled ? TF.inkFaint : (hovering ? TF.inkStrong : TF.ink))
                .frame(width: 34, height: 34)
                .background(
                    Circle().fill(TF.popupBG.opacity(hovering && !disabled ? 0.94 : 0.72))
                )
                .overlay(
                    Circle().stroke(TF.border10, lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(0.25), radius: 6, x: 0, y: 2)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.35 : 1.0)
        .onHover { hovering = $0 }
        .help(help)
    }
}

private struct PillIconBtn: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(hovering ? TF.inkStrong : TF.inkMuted)
                .frame(width: 26, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(hovering ? TF.surfaceHover : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

/// 支持动态 GIF 原生逐帧播放的 NSImageView 包装
private struct AnimatedGIFImageView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> NSImageView {
        let iv = NSImageView()
        iv.animates = true
        iv.imageScaling = .scaleProportionallyUpOrDown
        iv.imageAlignment = .alignCenter
        iv.image = NSImage(contentsOf: url)
        return iv
    }

    func updateNSView(_ nsView: NSImageView, context: Context) {
        if context.coordinator.lastPath != url.path {
            context.coordinator.lastPath = url.path
            nsView.image = NSImage(contentsOf: url)
        }
        nsView.animates = true
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var lastPath = "" }
}

/// 原生 AVKit 播放器包装（零第三方解码器，支持系统硬件解码、进度条、音量与倍速）
private struct NativeAVPlayerView: NSViewRepresentable {
    let player: AVPlayer
    let showsFullScreenToggle: Bool

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.videoGravity = .resizeAspect
        view.showsFullScreenToggleButton = showsFullScreenToggle
        view.allowsPictureInPicturePlayback = showsFullScreenToggle
        view.player = player
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player {
            nsView.player = player
        }
        nsView.showsFullScreenToggleButton = showsFullScreenToggle
        nsView.allowsPictureInPicturePlayback = showsFullScreenToggle
    }
}

/// 监听图片/媒体标签页中的 ← / → 切换、Space 启停与滚轮缩放（避免干扰搜索框等输入控件）
private struct MediaKeyboardWheelMonitor: NSViewRepresentable {
    let kind: MediaFileKind
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onZoomBy: (CGFloat) -> Void
    let onTogglePlayPause: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let v = NSView(frame: .zero)
        context.coordinator.hostView = v
        context.coordinator.update(kind: kind, onPrevious: onPrevious, onNext: onNext, onZoomBy: onZoomBy, onTogglePlayPause: onTogglePlayPause)
        context.coordinator.start()
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.hostView = nsView
        context.coordinator.update(kind: kind, onPrevious: onPrevious, onNext: onNext, onZoomBy: onZoomBy, onTogglePlayPause: onTogglePlayPause)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stop()
    }

    final class Coordinator {
        weak var hostView: NSView?
        private var kind: MediaFileKind = .image
        private var onPrevious: (() -> Void)?
        private var onNext: (() -> Void)?
        private var onZoomBy: ((CGFloat) -> Void)?
        private var onTogglePlayPause: (() -> Void)?
        private var keyMonitor: Any?
        private var wheelMonitor: Any?

        func update(kind: MediaFileKind,
                    onPrevious: @escaping () -> Void,
                    onNext: @escaping () -> Void,
                    onZoomBy: @escaping (CGFloat) -> Void,
                    onTogglePlayPause: @escaping () -> Void) {
            self.kind = kind
            self.onPrevious = onPrevious
            self.onNext = onNext
            self.onZoomBy = onZoomBy
            self.onTogglePlayPause = onTogglePlayPause
        }

        func start() {
            stop()
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let win = self.hostView?.window, event.window === win, win.isKeyWindow else {
                    return event
                }
                // 输入框或侧边栏文件树持有焦点时不抢占键盘事件
                if let fr = win.firstResponder {
                    if fr is NSTextView { return event }
                    let cls = NSStringFromClass(type(of: fr))
                    if cls.contains("FileTreeKeyResponder") { return event }
                }
                let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                    .intersection([.command, .option, .control, .shift])
                guard mods.isEmpty else { return event }

                if event.keyCode == 123 { // ←
                    self.onPrevious?()
                    return nil
                }
                if event.keyCode == 124 { // →
                    self.onNext?()
                    return nil
                }
                if event.keyCode == 49 && (self.kind == .video || self.kind == .audio) { // Space
                    self.onTogglePlayPause?()
                    return nil
                }
                return event
            }

            wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, self.kind == .image,
                      let host = self.hostView, let win = host.window,
                      event.window === win, win.isKeyWindow else {
                    return event
                }
                // 仅当指针位于右侧媒体工作区（而非左侧文件树）时响应滚轮缩放
                let ptInWin = event.locationInWindow
                if let hit = win.contentView?.hitTest(ptInWin) {
                    var cur: NSView? = hit
                    var insideScroll = false
                    while let v = cur {
                        if v is NSScrollView { insideScroll = true; break }
                        cur = v.superview
                    }
                    if insideScroll { return event }
                }
                let dy = event.scrollingDeltaY
                if abs(dy) > 0.01 {
                    let step: CGFloat = event.hasPreciseScrollingDeltas ? (dy * 0.008) : (dy * 0.06)
                    let factor = exp(max(-0.35, min(0.35, step)))
                    self.onZoomBy?(factor)
                    return nil
                }
                return event
            }
        }

        func stop() {
            if let k = keyMonitor { NSEvent.removeMonitor(k); keyMonitor = nil }
            if let w = wheelMonitor { NSEvent.removeMonitor(w); wheelMonitor = nil }
        }

        deinit { stop() }
    }
}

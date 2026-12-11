import Foundation
import Darwin
import AppKit

// MARK: - 保存校验错误

struct UnencodableSample: Equatable {
    let line: Int
    let column: Int
    let character: String
}

enum LargeFileSaveError: LocalizedError, Equatable {
    case readOnlyIncomplete
    case unencodableCharacters([UnencodableSample])

    var errorDescription: String? {
        switch self {
        case .readOnlyIncomplete:
            return "文件内容不完整（无法识别文件编码），当前以只读方式打开，不能保存。"
        case .unencodableCharacters(let samples):
            let preview = samples.prefix(5).map {
                "第 \($0.line + 1) 行第 \($0.column + 1) 列「\($0.character)」"
            }.joined(separator: "、")
            return "存在目标编码无法表示的字符：\(preview)"
        }
    }
}

/// 文档字符统计（有效字符 + 所有字数，含空白、换行及不可打印字符）
struct DocumentCharacterStats: Equatable {
    /// 有效字符（不含空白、换行及不可打印控制/零宽字符）
    var effectiveCount: Int = 0
    /// 所有字数（包含所有可见字符、空白、换行与不可打印字符）
    var totalCount: Int = 0
    /// 空白与换行字符（空格、Tab、CR、LF 及 Unicode 空白）
    var whitespaceCount: Int = 0
    /// 不可打印控制 / 零宽字符（ASCII 控制符、DEL、C1 控制符、ZWSP、BOM 等）
    var nonPrintableCount: Int = 0

    @inline(__always)
    static func classifyScalar(_ v: UInt32,
                               effective: inout Int,
                               whitespace: inout Int,
                               nonPrintable: inout Int) {
        if v == 0x20 || v == 0x09 || v == 0x0A || v == 0x0D {
            whitespace += 1
        } else if v < 0x20 || v == 0x7F || (v >= 0x80 && v <= 0x9F) {
            nonPrintable += 1
        } else if (v >= 0x200B && v <= 0x200F)
                    || (v >= 0x202A && v <= 0x202E)
                    || v == 0x2060
                    || v == 0xFEFF {
            nonPrintable += 1
        } else if v == 0x00A0 || v == 0x1680
                    || (v >= 0x2000 && v <= 0x200A)
                    || v == 0x2028 || v == 0x2029
                    || v == 0x202F || v == 0x205F || v == 0x3000 {
            whitespace += 1
        } else {
            effective += 1
        }
    }

    static func measure(_ text: String) -> DocumentCharacterStats {
        var eff = 0, ws = 0, np = 0
        for scalar in text.unicodeScalars {
            classifyScalar(scalar.value, effective: &eff, whitespace: &ws, nonPrintable: &np)
        }
        return DocumentCharacterStats(
            effectiveCount: eff,
            totalCount: eff + ws + np,
            whitespaceCount: ws,
            nonPrintableCount: np
        )
    }

    static func eolStats(for eol: LineEnding) -> DocumentCharacterStats {
        let count = (eol == .crlf) ? 2 : 1
        return DocumentCharacterStats(
            effectiveCount: 0,
            totalCount: count,
            whitespaceCount: count,
            nonPrintableCount: 0
        )
    }

    mutating func add(_ other: DocumentCharacterStats) {
        effectiveCount = max(0, effectiveCount + other.effectiveCount)
        whitespaceCount = max(0, whitespaceCount + other.whitespaceCount)
        nonPrintableCount = max(0, nonPrintableCount + other.nonPrintableCount)
        totalCount = effectiveCount + whitespaceCount + nonPrintableCount
    }

    mutating func subtract(_ other: DocumentCharacterStats) {
        effectiveCount = max(0, effectiveCount - other.effectiveCount)
        whitespaceCount = max(0, whitespaceCount - other.whitespaceCount)
        nonPrintableCount = max(0, nonPrintableCount - other.nonPrintableCount)
        totalCount = effectiveCount + whitespaceCount + nonPrintableCount
    }
}

/// 批量替换变更计划（由 EditorSession.commit 统一应用与入栈）
struct ReplaceAllPlan {
    struct Change {
        let line: Int
        let before: String
        let after: String
    }
    let changes: [Change]
    let matchCount: Int
    let error: String?
    /// 计算过程中被取消（此时 changes 不完整，不得应用）
    var cancelled: Bool = false
}

/// mmap 内存映射 + 不可变原始行偏移 + 惰性行映射表 + 按需解码 + 原字节保真保存
final class LargeFile {

    private(set) var url: URL

    private var fd: Int32 = -1
    private var base: UnsafeMutableRawPointer?
    private var mappedSize: Int = 0
    /// base 指向 malloc 出来的内存（小文件）而不是 mmap 映射
    private var ownsHeapBuffer = false
    /// 不超过该大小的文件整体读入内存，不使用 mmap（待压测确定，初始 16 MB）
    static var heapCopyThreshold = 16 * 1024 * 1024
    private var bytes: UnsafePointer<UInt8>?

    /// UTF-16 等非 ASCII 兼容编码的转码缓存文件（UTF-8），关闭/释放时删除
    private var utf16CacheURL: URL?
    private var mappedBOMLength: Int = 0

    /// 映射文件的原始行偏移（不可变）：第 k 行原始字节范围为 [k]..<[k+1]
    private var originalLineOffsets: [Int] = [0, 0]
    /// 逻辑行号 -> 原始行号（-1 表示插入行）；未发生增删行前为 nil 以节省大文件内存
    private var lineMap: [Int]? = nil
    /// 行号 -> 编辑后的文本（覆盖层）
    private var overrides: [Int: String] = [:]
    private let lock = NSLock()

    var lineOffsets: [Int] { originalLineOffsets }

    private(set) var lineCount: Int = 1
    private(set) var byteCount: Int = 0
    private(set) var isDirty = false

    private(set) var format: FileFormat = .defaultNew
    private(set) var originalFormat: FileFormat = .defaultNew
    private(set) var needsEncodingPrompt: Bool = false
    private(set) var isReadOnlyIncomplete: Bool = false
    private(set) var needsBackgroundUTF8Validation: Bool = false
    /// 打开阶段发现的内容完整性问题（如 UTF-16 含非法序列），非 nil 时文件按只读降级打开
    private(set) var openIssue: String? = nil

    /// 回退开关（方案 4.4 / 12.1）：为 true 时跳过原字节拷贝，强制逐行重编码写回
    var forceFullRewriteOnSave: Bool = false
    /// 媒体文件只读占位模式：不进行 mmap/编码识别/建行索引，仅保留路径与文件体积
    private(set) var isBinaryPlaceholder: Bool = false

    init(url: URL,
         forcedEncoding: TextEncoding? = nil,
         allowLossyReadOnly: Bool = false,
         ensureTrailingNewlineOnNew: Bool = false,
         isBinaryPlaceholder: Bool = false) {
        self.url = url
        self.isBinaryPlaceholder = isBinaryPlaceholder
        if isBinaryPlaceholder {
            refreshBinaryFileSize()
            lineCount = 0
            return
        }
        let existed = FileManager.default.fileExists(atPath: url.path)
        if !existed {
            FileManager.default.createFile(atPath: url.path, contents: Data())
        }
        loadFromDisk(forcedEncoding: forcedEncoding,
                     allowLossyReadOnly: allowLossyReadOnly,
                     isNewlyCreated: !existed,
                     ensureTrailingNewlineOnNew: ensureTrailingNewlineOnNew)
    }

    func refreshBinaryFileSize() {
        guard isBinaryPlaceholder else { return }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? NSNumber {
            byteCount = Int(min(size.int64Value, Int64(Int.max)))
        } else {
            byteCount = 0
        }
    }

    deinit {
        unmap()
        cleanupUTF16Cache()
    }

    // MARK: - 加载与编码识别

    private func loadFromDisk(forcedEncoding: TextEncoding?,
                              allowLossyReadOnly: Bool,
                              isNewlyCreated: Bool,
                              ensureTrailingNewlineOnNew: Bool) {
        unmap()
        cleanupUTF16Cache()
        overrides.removeAll()
        lineMap = nil
        isDirty = false
        needsEncodingPrompt = false
        isReadOnlyIncomplete = false
        needsBackgroundUTF8Validation = false
        openIssue = nil
        mappedBOMLength = 0

        map(fileURL: url)
        let diskSize = mappedSize
        byteCount = diskSize

        if diskSize == 0 {
            let enc = forcedEncoding ?? .utf8
            let fmt = FileFormat(encoding: enc,
                                 hasBOM: false,
                                 eol: .lf,
                                 isMixedEOL: false,
                                 endsWithNewline: isNewlyCreated ? ensureTrailingNewlineOnNew : false)
            format = fmt
            originalFormat = fmt
            originalLineOffsets = [0, 0]
            lineCount = 1
            return
        }

        var detectedEncoding: TextEncoding
        var hasBOM: Bool
        if let forced = forcedEncoding {
            detectedEncoding = forced
            hasBOM = hasMatchingBOM(for: forced)
        } else {
            switch EncodingDetector.detect(bytes: bytes, count: mappedSize) {
            case .detected(let enc, let bom, let needsFull):
                detectedEncoding = enc
                hasBOM = bom
                needsBackgroundUTF8Validation = needsFull
            case .undetermined:
                detectedEncoding = .utf8
                hasBOM = false
                isReadOnlyIncomplete = true
                needsEncodingPrompt = !allowLossyReadOnly
            }
        }

        if !detectedEncoding.isASCIICompatible {
            let bomLen = hasBOM ? detectedEncoding.bomBytes.count : 0
            if let cache = createUTF16Cache(encoding: detectedEncoding, bomLength: bomLen) {
                unmap()
                utf16CacheURL = cache
                map(fileURL: cache)
                mappedBOMLength = 0
                let stats = buildLineIndex(startOffset: 0)
                let fmt = FileFormat(encoding: detectedEncoding,
                                     hasBOM: hasBOM,
                                     eol: stats.dominant,
                                     isMixedEOL: stats.isMixed,
                                     endsWithNewline: stats.endsWithNewline)
                format = fmt
                originalFormat = fmt
                byteCount = diskSize
                return
            }
            // 转码失败（含非法序列或长度不完整）：绝不能静默丢弃内容后继续可编辑。
            // 降级为只读，保留原映射，禁止保存，并提示用户。
            openIssue = "按 \(detectedEncoding.label) 解码失败：文件含非法序列或长度不完整，已只读打开，不能保存。"
            detectedEncoding = .utf8
            hasBOM = false
            isReadOnlyIncomplete = true
            needsEncodingPrompt = !allowLossyReadOnly && forcedEncoding == nil
            needsBackgroundUTF8Validation = false
        }

        mappedBOMLength = hasBOM ? detectedEncoding.bomBytes.count : 0
        let stats = buildLineIndex(startOffset: mappedBOMLength)
        let fmt = FileFormat(encoding: detectedEncoding,
                             hasBOM: hasBOM,
                             eol: stats.dominant,
                             isMixedEOL: stats.isMixed,
                             endsWithNewline: stats.endsWithNewline)
        format = fmt
        originalFormat = fmt
    }

    private func hasMatchingBOM(for encoding: TextEncoding) -> Bool {
        let bom = encoding.bomBytes
        guard !bom.isEmpty, let raw = bytes, mappedSize >= bom.count else { return false }
        for i in 0..<bom.count where raw[i] != bom[i] { return false }
        return true
    }

    /// 将 UTF-16 文件严格转码为 UTF-8 缓存。任何一步失败（奇数字节、孤立代理项、写入错误）
    /// 都返回 nil 并删除半成品缓存，由调用方降级为只读，避免静默丢内容。
    private func createUTF16Cache(encoding: TextEncoding, bomLength: Int) -> URL? {
        guard let raw = bytes, mappedSize >= bomLength else { return nil }
        let payloadCount = mappedSize - bomLength
        guard payloadCount % 2 == 0 else { return nil }
        AppPaths.ensure()
        let cacheURL = AppPaths.cache.appendingPathComponent("\(UUID().uuidString).utf8")
        guard FileManager.default.createFile(atPath: cacheURL.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: cacheURL) else { return nil }

        let isLE = (encoding == .utf16LE)
        @inline(__always) func unit(at i: Int) -> UInt16 {
            isLE ? (UInt16(raw[i]) | (UInt16(raw[i + 1]) << 8))
                 : ((UInt16(raw[i]) << 8) | UInt16(raw[i + 1]))
        }
        func fail() -> URL? {
            try? handle.close()
            try? FileManager.default.removeItem(at: cacheURL)
            return nil
        }

        let chunkBytes = 1_048_576          // 524288 个 UTF-16 单元
        var offset = bomLength
        while offset < mappedSize {
            var end = min(offset + chunkBytes, mappedSize)
            // 不在代理对中间切块：块尾是高代理项时把低代理项并入本块
            if end < mappedSize {
                let last = unit(at: end - 2)
                if last >= 0xD800 && last <= 0xDBFF { end += 2 }
            }
            var units: [UInt16] = []
            units.reserveCapacity((end - offset) / 2)
            var pendingHigh = false
            var i = offset
            while i < end {
                let u = unit(at: i)
                if pendingHigh {
                    guard u >= 0xDC00 && u <= 0xDFFF else { return fail() }
                    pendingHigh = false
                } else if u >= 0xD800 && u <= 0xDBFF {
                    pendingHigh = true
                } else if u >= 0xDC00 && u <= 0xDFFF {
                    return fail()
                }
                units.append(u)
                i += 2
            }
            if pendingHigh { return fail() }
            do {
                try handle.write(contentsOf: Data(String(decoding: units, as: UTF16.self).utf8))
            } catch {
                return fail()
            }
            offset = end
        }
        do {
            try handle.synchronize()
            try handle.close()
        } catch {
            try? FileManager.default.removeItem(at: cacheURL)
            return nil
        }
        return cacheURL
    }

    /// 启动时调用：清理上次崩溃或强退遗留的转码缓存（此时尚无任何会话在使用它们）
    static func purgeStaleCaches() {
        let dir = AppPaths.cache
        guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        for item in items where item.pathExtension == "utf8" {
            try? FileManager.default.removeItem(at: item)
        }
    }

    private func cleanupUTF16Cache() {
        if let cache = utf16CacheURL {
            try? FileManager.default.removeItem(at: cache)
            utf16CacheURL = nil
        }
    }

    func validateFullUTF8InBackground(onInvalid: @escaping () -> Void) {
        guard needsBackgroundUTF8Validation else { return }
        let fileURL = url
        let hasBOM = format.hasBOM
        DispatchQueue.global(qos: .utility).async {
            if !EncodingDetector.validateFullFileUTF8(url: fileURL, hasBOM: hasBOM) {
                DispatchQueue.main.async { onInvalid() }
            }
        }
    }

    /// 按指定编码重新打开（仅改解读方式，不改磁盘文件）
    func reopen(encoding: TextEncoding, allowLossyReadOnly: Bool = false) {
        if isBinaryPlaceholder {
            refreshBinaryFileSize()
            return
        }
        lock.lock()
        defer { lock.unlock() }
        loadFromDisk(forcedEncoding: encoding,
                     allowLossyReadOnly: allowLossyReadOnly,
                     isNewlyCreated: false,
                     ensureTrailingNewlineOnNew: false)
    }

    /// 变更当前会话格式（由 EditorSession.commit 驱动，支持撤销）
    func setFormat(_ newFormat: FileFormat) {
        lock.lock()
        format = newFormat
        isDirty = true
        lock.unlock()
    }

    // MARK: - mmap

    private func map(fileURL: URL) {
        fd = Darwin.open(fileURL.path, O_RDONLY)
        guard fd >= 0 else { mappedSize = 0; return }
        let size = Int(lseek(fd, 0, SEEK_END))
        mappedSize = max(size, 0)
        guard size > 0 else { return }
        // 小文件整个读入内存：外部程序截断文件时，访问映射页会触发 SIGBUS 使进程崩溃（方案 7.1）。
        // 大文件仍用 mmap，外部变动由 EditorSession 的文件监听尽快重新载入。
        if size <= LargeFile.heapCopyThreshold, let heap = malloc(size) {
            var done = 0
            while done < size {
                let n = pread(fd, heap.advanced(by: done), size - done, off_t(done))
                if n <= 0 { break }
                done += n
            }
            if done == size {
                base = heap
                ownsHeapBuffer = true
                bytes = UnsafePointer<UInt8>(heap.assumingMemoryBound(to: UInt8.self))
                return
            }
            free(heap)   // 读取不完整（文件正被截断）：回落到 mmap 路径
        }
        guard let ptr = mmap(nil, size, PROT_READ, MAP_PRIVATE, fd, 0),
              ptr != MAP_FAILED else { base = nil; return }
        base = ptr
        bytes = UnsafePointer<UInt8>(ptr.assumingMemoryBound(to: UInt8.self))
        madvise(ptr, size, MADV_SEQUENTIAL)
    }

    private func unmap() {
        if let b = base, mappedSize > 0 {
            if ownsHeapBuffer { free(b) } else { munmap(b, mappedSize) }
        }
        ownsHeapBuffer = false
        base = nil
        bytes = nil
        mappedSize = 0
        if fd >= 0 { close(fd) }
        fd = -1
    }

    private struct EOLStats {
        let dominant: LineEnding
        let isMixed: Bool
        let endsWithNewline: Bool
    }

    private func buildLineIndex(startOffset: Int) -> EOLStats {
        guard let raw = bytes, mappedSize > startOffset else {
            originalLineOffsets = [startOffset, startOffset]
            lineCount = 1
            return EOLStats(dominant: .lf, isMixed: false, endsWithNewline: false)
        }

        var offsets: [Int] = [startOffset]
        var cursor = startOffset
        var lfCount = 0
        var crlfCount = 0
        var crCount = 0

        while cursor < mappedSize {
            let remaining = mappedSize - cursor
            let lfPtr = memchr(raw.advanced(by: cursor), 0x0A, remaining)
            let lfPos: Int? = lfPtr.map { UnsafeRawPointer($0).assumingMemoryBound(to: UInt8.self) - raw }

            let crSearchLen = lfPos.map { $0 - cursor } ?? remaining
            let crPtr = crSearchLen > 0 ? memchr(raw.advanced(by: cursor), 0x0D, crSearchLen) : nil
            let crPos: Int? = crPtr.map { UnsafeRawPointer($0).assumingMemoryBound(to: UInt8.self) - raw }

            if let cr = crPos {
                if cr + 1 < mappedSize && raw[cr + 1] == 0x0A {
                    crlfCount += 1
                    offsets.append(cr + 2)
                    cursor = cr + 2
                } else {
                    crCount += 1
                    offsets.append(cr + 1)
                    cursor = cr + 1
                }
            } else if let lf = lfPos {
                lfCount += 1
                offsets.append(lf + 1)
                cursor = lf + 1
            } else {
                break
            }
        }

        let endsWithNewline = (offsets.last == mappedSize && mappedSize > startOffset)
        if !endsWithNewline {
            offsets.append(mappedSize)
        }

        originalLineOffsets = offsets
        lineCount = max(1, offsets.count - 1)

        let kindsPresent = (lfCount > 0 ? 1 : 0) + (crlfCount > 0 ? 1 : 0) + (crCount > 0 ? 1 : 0)
        let isMixed = kindsPresent > 1
        let dominant: LineEnding
        if crlfCount > lfCount && crlfCount >= crCount {
            dominant = .crlf
        } else if crCount > lfCount && crCount > crlfCount {
            dominant = .cr
        } else {
            dominant = .lf
        }

        return EOLStats(dominant: dominant, isMixed: isMixed, endsWithNewline: endsWithNewline)
    }

    // MARK: - 逻辑行 <-> 原始行映射

    private func ensureLineMapLocked() {
        if lineMap == nil {
            lineMap = Array(0..<lineCount)
        }
    }

    private func originalLineIndexLocked(for logicalLine: Int) -> Int {
        if let map = lineMap {
            guard logicalLine >= 0, logicalLine < map.count else { return -1 }
            return map[logicalLine]
        }
        return logicalLine
    }

    // MARK: - 可视区域分块读取与编辑

    func lineText(at index: Int) -> String {
        lock.lock()
        defer { lock.unlock() }
        return lineTextLocked(at: index)
    }

    private func lineTextLocked(at index: Int) -> String {
        guard index >= 0, index < lineCount else { return "" }
        if let edited = overrides[index] { return edited }

        let origIdx = originalLineIndexLocked(for: index)
        guard origIdx >= 0, let raw = bytes, origIdx + 1 < originalLineOffsets.count else { return "" }
        let start = originalLineOffsets[origIdx]
        var end = originalLineOffsets[origIdx + 1]
        guard end >= start else { return "" }
        if end > start, raw[end - 1] == 0x0A {
            end -= 1
            if end > start, raw[end - 1] == 0x0D { end -= 1 }
        } else if end > start, raw[end - 1] == 0x0D {
            end -= 1
        }
        guard end > start else { return "" }
        let buffer = UnsafeBufferPointer(start: raw.advanced(by: start), count: end - start)
        // 原始字节永远按「打开时的编码」解码；format.encoding 只表示写入时的目标编码，
        // 转换编码 / 改存 UTF-8 时会先于写盘被改掉，不能用它来解读磁盘字节。
        let decodeEnc: TextEncoding = (utf16CacheURL != nil) ? .utf8 : originalFormat.encoding
        return decodeEnc.decode(buffer)
    }

    func lines(in range: Range<Int>) -> [(index: Int, text: String)] {
        let clamped = max(0, range.lowerBound)..<min(lineCount, range.upperBound)
        return clamped.map { ($0, lineText(at: $0)) }
    }

    func setLine(_ index: Int, text: String) {
        lock.lock()
        defer { lock.unlock() }
        guard index >= 0, index < lineCount else { return }
        overrides[index] = text
        isDirty = true
    }

    func insertLine(_ index: Int, text: String) {
        lock.lock()
        defer { lock.unlock() }
        ensureLineMapLocked()
        let at = min(max(index, 0), lineMap!.count)

        var rebuilt: [Int: String] = [:]
        rebuilt.reserveCapacity(overrides.count + 1)
        for (line, value) in overrides {
            rebuilt[line >= at ? line + 1 : line] = value
        }
        rebuilt[at] = text
        overrides = rebuilt

        lineMap!.insert(-1, at: at)
        lineCount = lineMap!.count
        isDirty = true
    }

    func mergeLineUp(at index: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard index > 0, index < lineCount else { return }
        let merged = lineTextLocked(at: index - 1) + lineTextLocked(at: index)

        ensureLineMapLocked()
        var rebuilt: [Int: String] = [:]
        rebuilt.reserveCapacity(overrides.count)
        for (line, value) in overrides {
            if line < index - 1 { rebuilt[line] = value }
            else if line > index { rebuilt[line - 1] = value }
        }
        rebuilt[index - 1] = merged
        overrides = rebuilt

        lineMap!.remove(at: index)
        lineCount = max(1, lineMap!.count)
        isDirty = true
    }

    func deleteLine(at index: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard index >= 0, index < lineCount else { return }
        ensureLineMapLocked()

        if lineCount == 1 {
            lineMap = [-1]
            overrides = [0: ""]
            lineCount = 1
            isDirty = true
            return
        }

        var rebuilt: [Int: String] = [:]
        rebuilt.reserveCapacity(overrides.count)
        for (line, value) in overrides {
            if line < index { rebuilt[line] = value }
            else if line > index { rebuilt[line - 1] = value }
        }
        overrides = rebuilt

        lineMap!.remove(at: index)
        lineCount = lineMap!.count
        isDirty = true
    }

    func lineCountChanged() -> Int { lineCount }

    // MARK: - 高速字符统计（UTF-8 原始字节分块直扫 + 通用逐行回退）

    /// 统计全文有效字符与总字符数（含空白、换行及不可打印控制符）；被取消或途中状态变化时返回 nil
    func computeCharacterStats(shouldCancel: (() -> Bool)? = nil) -> DocumentCharacterStats? {
        // 1. 快速路径：未编辑的 UTF-8（或 UTF-16 转码缓存）直接分块扫描原始字节，5MB 约 3~5ms
        lock.lock()
        let canFastUTF8 = (lineMap == nil && overrides.isEmpty
                           && (originalFormat.encoding == .utf8 || utf16CacheURL != nil)
                           && bytes != nil)
        let expectedBase = base
        let expectedSize = mappedSize
        let startOffset = mappedBOMLength
        lock.unlock()

        if canFastUTF8 {
            var eff = 0, ws = 0, np = 0
            var offset = startOffset
            let chunkBytes = 262_144 // 每次锁内处理 256KB，不阻塞主线程读取可见行

            while offset < expectedSize {
                if shouldCancel?() == true { return nil }
                lock.lock()
                guard base == expectedBase, mappedSize == expectedSize,
                      lineMap == nil, overrides.isEmpty, let raw = bytes else {
                    lock.unlock()
                    return nil
                }
                let limit = min(expectedSize, offset + chunkBytes)
                var i = offset
                while i < limit {
                    let b0 = raw[i]
                    if b0 < 0x80 {
                        if b0 == 0x20 || b0 == 0x09 || b0 == 0x0A || b0 == 0x0D {
                            ws += 1
                        } else if b0 < 0x20 || b0 == 0x7F {
                            np += 1
                        } else {
                            eff += 1
                        }
                        i += 1
                    } else if (b0 & 0xE0) == 0xC0, i + 1 < expectedSize {
                        let b1 = raw[i + 1]
                        if (b1 & 0xC0) == 0x80 {
                            let scalar = (UInt32(b0 & 0x1F) << 6) | UInt32(b1 & 0x3F)
                            DocumentCharacterStats.classifyScalar(scalar, effective: &eff, whitespace: &ws, nonPrintable: &np)
                            i += 2
                        } else {
                            np += 1; i += 1
                        }
                    } else if (b0 & 0xF0) == 0xE0, i + 2 < expectedSize {
                        let b1 = raw[i + 1], b2 = raw[i + 2]
                        if (b1 & 0xC0) == 0x80 && (b2 & 0xC0) == 0x80 {
                            let scalar = (UInt32(b0 & 0x0F) << 12) | (UInt32(b1 & 0x3F) << 6) | UInt32(b2 & 0x3F)
                            DocumentCharacterStats.classifyScalar(scalar, effective: &eff, whitespace: &ws, nonPrintable: &np)
                            i += 3
                        } else {
                            np += 1; i += 1
                        }
                    } else if (b0 & 0xF8) == 0xF0, i + 3 < expectedSize {
                        let b1 = raw[i + 1], b2 = raw[i + 2], b3 = raw[i + 3]
                        if (b1 & 0xC0) == 0x80 && (b2 & 0xC0) == 0x80 && (b3 & 0xC0) == 0x80 {
                            let scalar = (UInt32(b0 & 0x07) << 18) | (UInt32(b1 & 0x3F) << 12) | (UInt32(b2 & 0x3F) << 6) | UInt32(b3 & 0x3F)
                            DocumentCharacterStats.classifyScalar(scalar, effective: &eff, whitespace: &ws, nonPrintable: &np)
                            i += 4
                        } else {
                            np += 1; i += 1
                        }
                    } else {
                        np += 1
                        i += 1
                    }
                }
                offset = i
                lock.unlock()
            }
            return DocumentCharacterStats(
                effectiveCount: eff,
                totalCount: eff + ws + np,
                whitespaceCount: ws,
                nonPrintableCount: np
            )
        }

        // 2. 通用路径（已编辑状态或 GB18030 等编码）：分批逐行统计 + 换行符计数
        lock.lock()
        let total = lineCount
        let fmt = format
        lock.unlock()

        var eff = 0, ws = 0, np = 0
        let eolLen = (fmt.eol == .crlf) ? 2 : 1
        for line in 0..<total {
            if (line & 0x1FF) == 0, shouldCancel?() == true { return nil }
            let text = lineText(at: line)
            for scalar in text.unicodeScalars {
                DocumentCharacterStats.classifyScalar(scalar.value, effective: &eff, whitespace: &ws, nonPrintable: &np)
            }
            if line < total - 1 || fmt.endsWithNewline {
                ws += eolLen
            }
        }
        return DocumentCharacterStats(
            effectiveCount: eff,
            totalCount: eff + ws + np,
            whitespaceCount: ws,
            nonPrintableCount: np
        )
    }

    // MARK: - 搜索 / 替换计划

    func search(pattern: String, useRegex: Bool, limit: Int = 5000,
                shouldCancel: (() -> Bool)? = nil) -> [SearchHit] {
        guard !pattern.isEmpty else { return [] }
        let exprPattern = useRegex ? pattern : NSRegularExpression.escapedPattern(for: pattern)
        guard let regex = try? NSRegularExpression(pattern: exprPattern, options: [.caseInsensitive]) else {
            return []
        }

        var hits: [SearchHit] = []
        for line in 0..<lineCount {
            if line & 0x3FFF == 0, shouldCancel?() == true { return hits }
            let text = lineText(at: line)
            let range = NSRange(text.startIndex..., in: text)
            let matches = regex.matches(in: text, options: [], range: range)
            for match in matches {
                let preview = (text as NSString).substring(with: match.range)
                hits.append(SearchHit(line: line,
                                      column: match.range.location,
                                      preview: String(preview.prefix(120))))
                if hits.count >= limit { return hits }
            }
        }
        return hits
    }

    /// 构造全部替换变更计划而不直接写覆盖层；纯文本模式使用 escapedTemplate 保护 $ 和 \
    func planReplaceAll(pattern: String, replacement: String, useRegex: Bool,
                        shouldCancel: (() -> Bool)? = nil,
                        progress: ((Double) -> Void)? = nil) -> ReplaceAllPlan {
        guard !pattern.isEmpty else {
            return ReplaceAllPlan(changes: [], matchCount: 0, error: nil)
        }
        let regex: NSRegularExpression
        do {
            let exprPattern = useRegex ? pattern : NSRegularExpression.escapedPattern(for: pattern)
            regex = try NSRegularExpression(pattern: exprPattern, options: [.caseInsensitive])
        } catch {
            return ReplaceAllPlan(changes: [], matchCount: 0, error: error.localizedDescription)
        }

        let template = useRegex ? replacement : NSRegularExpression.escapedTemplate(for: replacement)
        var changes: [ReplaceAllPlan.Change] = []
        var totalMatches = 0

        let total = max(1, lineCount)
        for line in 0..<lineCount {
            if line & 0x3FFF == 0 {
                if shouldCancel?() == true {
                    return ReplaceAllPlan(changes: [], matchCount: 0, error: nil, cancelled: true)
                }
                progress?(Double(line) / Double(total))
            }
            let before = lineText(at: line)
            let nsRange = NSRange(before.startIndex..., in: before)
            let matches = regex.matches(in: before, options: [], range: nsRange)
            guard !matches.isEmpty else { continue }
            let after = regex.stringByReplacingMatches(in: before, options: [],
                                                       range: nsRange,
                                                       withTemplate: template)
            totalMatches += matches.count
            changes.append(ReplaceAllPlan.Change(line: line, before: before, after: after))
        }
        return ReplaceAllPlan(changes: changes, matchCount: totalMatches, error: nil)
    }

    // MARK: - 大纲 / 预览

    func outline(limit: Int = 2000) -> [OutlineNode] {
        var nodes: [OutlineNode] = []
        let upper = min(lineCount, limit)
        for line in 0..<upper {
            let text = lineText(at: line)
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("#") else { continue }
            let level = trimmed.prefix { $0 == "#" }.count
            guard level > 0, level <= 6 else { continue }
            let title = trimmed.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
            nodes.append(OutlineNode(line: line, level: level,
                                     text: title.isEmpty ? "（无标题）" : String(title)))
        }
        return nodes
    }

    func previewLines(limit: Int = 500) -> [String] {
        (0..<min(lineCount, limit)).map { lineText(at: $0) }
    }

    func updateURL(_ newURL: URL) {
        url = newURL
    }

    /// 把当前内容（含未保存修改）写成草稿：沿用保存的写入流程，保留当前编码与换行符，不改变会话状态。
    /// 含目标编码无法表示的字符时改写为 UTF-8（内容优先于编码），返回是否发生了回落。
    @discardableResult
    func writeDraft(to draftURL: URL) throws -> Bool {
        if isReadOnlyIncomplete { throw LargeFileSaveError.readOnlyIncomplete }
        lock.lock()
        var target = format
        lock.unlock()
        var fellBack = false
        if !findUnencodableCharacters(targetEncoding: target.encoding).isEmpty {
            target.encoding = .utf8
            target.hasBOM = false
            fellBack = true
        }
        try writeContent(to: draftURL, format: target)
        return fellBack
    }

    // MARK: - 不可编码字符检测

    func findUnencodableCharacters(targetEncoding: TextEncoding? = nil, limit: Int = 5) -> [UnencodableSample] {
        let enc = targetEncoding ?? format.encoding
        if enc == .utf8 || enc == .utf16LE || enc == .utf16BE {
            return []
        }

        lock.lock()
        let fullScan = (enc != originalFormat.encoding) || (utf16CacheURL != nil)
        let linesToCheck: [Int] = fullScan ? Array(0..<lineCount) : overrides.keys.sorted()
        lock.unlock()

        var samples: [UnencodableSample] = []
        for lineIdx in linesToCheck {
            let text = lineText(at: lineIdx)
            if enc.encode(text) != nil { continue }
            var col = 0
            for ch in text {
                let s = String(ch)
                if enc.encode(s) == nil {
                    samples.append(UnencodableSample(line: lineIdx, column: col, character: s))
                    if samples.count >= limit { return samples }
                }
                col += 1
            }
        }
        return samples
    }

    // MARK: - 保存（原字节拷贝 + 编码保真 + 原子替换）

    func save(forceUTF8: Bool = false) throws {
        try save(to: url, forceUTF8: forceUTF8)
    }

    func save(to newURL: URL, forceUTF8: Bool = false) throws {
        // 媒体只读占位或内容不完整时一律禁止按文本覆盖保存
        if isBinaryPlaceholder || isReadOnlyIncomplete {
            throw LargeFileSaveError.readOnlyIncomplete
        }

        // 目标格式只在局部计算，写盘成功后才提交到 format，失败不污染会话状态
        lock.lock()
        var target = format
        lock.unlock()
        if forceUTF8 {
            target.encoding = .utf8
            target.hasBOM = false
        }

        let unencodable = findUnencodableCharacters(targetEncoding: target.encoding)
        if !unencodable.isEmpty {
            throw LargeFileSaveError.unencodableCharacters(unencodable)
        }

        try writeContent(to: newURL, format: target)

        lock.lock()
        format = target
        lock.unlock()
        url = newURL
        finalizeAfterSave()
    }

    private func writeContent(to target: URL, format fmt: FileFormat) throws {
        let temp = target.deletingLastPathComponent()
            .appendingPathComponent(".\(target.lastPathComponent).tf-swap-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: temp.path, contents: nil) else {
            let code = errno != 0 ? errno : EACCES
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code),
                          userInfo: [NSFilePathErrorKey: target.path])
        }
        var committed = false
        // 任何失败路径都清理临时文件；原文件在成功替换之前不会被触碰
        defer { if !committed { try? FileManager.default.removeItem(at: temp) } }
        let handle = try FileHandle(forWritingTo: temp)
        defer { try? handle.close() }

        lock.lock()
        let origFmt = originalFormat
        let total = lineCount
        let canRawCopy = !forceFullRewriteOnSave
            && utf16CacheURL == nil
            && bytes != nil
            && fmt.encoding == origFmt.encoding
            && fmt.eol == origFmt.eol
            && fmt.isMixedEOL == origFmt.isMixedEOL
        lock.unlock()

        var buffer = Data()
        buffer.reserveCapacity(1_048_576)

        func flushIfNeeded(_ force: Bool = false) throws {
            if force ? !buffer.isEmpty : (buffer.count >= 1_048_576) {
                try handle.write(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
            }
        }

        if fmt.hasBOM && !fmt.encoding.bomBytes.isEmpty {
            buffer.append(contentsOf: fmt.encoding.bomBytes)
        }

        let encodedEOL = fmt.encoding.encode(fmt.eol.string) ?? Data(fmt.eol.bytes)

        for line in 0..<total {
            let isLastLine = (line == total - 1)
            let needsEOL = !isLastLine || fmt.endsWithNewline

            lock.lock()
            let isEdited = (overrides[line] != nil)
            let origIdx = originalLineIndexLocked(for: line)
            let rawPtr = bytes
            let rawOffsets = originalLineOffsets
            lock.unlock()

            if canRawCopy, !isEdited, origIdx >= 0, let raw = rawPtr, origIdx + 1 < rawOffsets.count {
                let start = rawOffsets[origIdx]
                let end = rawOffsets[origIdx + 1]
                let rawLen = max(0, end - start)
                let rawHasEOL = rawLen > 0 && (raw[end - 1] == 0x0A || raw[end - 1] == 0x0D)

                if needsEOL {
                    if rawLen > 0 {
                        buffer.append(raw.advanced(by: start), count: rawLen)
                    }
                    if !rawHasEOL {
                        buffer.append(encodedEOL)
                    }
                } else {
                    var trimEnd = end
                    if trimEnd > start, raw[trimEnd - 1] == 0x0A {
                        trimEnd -= 1
                        if trimEnd > start, raw[trimEnd - 1] == 0x0D { trimEnd -= 1 }
                    } else if trimEnd > start, raw[trimEnd - 1] == 0x0D {
                        trimEnd -= 1
                    }
                    if trimEnd > start {
                        buffer.append(raw.advanced(by: start), count: trimEnd - start)
                    }
                }
            } else {
                let text = lineText(at: line)
                if !text.isEmpty {
                    guard let encoded = fmt.encoding.encode(text) else {
                        throw LargeFileSaveError.unencodableCharacters(
                            findUnencodableCharacters(targetEncoding: fmt.encoding))
                    }
                    buffer.append(encoded)
                }
                if needsEOL {
                    buffer.append(encodedEOL)
                }
            }

            try flushIfNeeded()
        }

        try flushIfNeeded(true)
        try handle.synchronize()

        try replaceTarget(target, with: temp)
        committed = true
    }

    /// 用临时文件替换目标。绝不先删除原文件：
    /// 目标已存在时优先 replaceItemAt；失败则改用「原文件改名为备份 → 临时文件就位 → 删备份」，
    /// 就位失败时把备份改回去，保证任何一步出错原文件都还在。
    private func replaceTarget(_ target: URL, with temp: URL) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: target.path) else {
            try fm.moveItem(at: temp, to: target)
            return
        }
        do {
            _ = try fm.replaceItemAt(target, withItemAt: temp)
        } catch {
            let backup = target.deletingLastPathComponent()
                .appendingPathComponent(".\(target.lastPathComponent).tf-bak-\(UUID().uuidString)")
            try fm.moveItem(at: target, to: backup)
            do {
                try fm.moveItem(at: temp, to: target)
            } catch {
                try? fm.moveItem(at: backup, to: target)
                throw error
            }
            try? fm.removeItem(at: backup)
        }
    }

    private func finalizeAfterSave() {
        lock.lock()
        let savedFormat = format
        overrides.removeAll()
        lineMap = nil
        isDirty = false
        lock.unlock()

        loadFromDisk(forcedEncoding: savedFormat.encoding,
                     allowLossyReadOnly: false,
                     isNewlyCreated: false,
                     ensureTrailingNewlineOnNew: savedFormat.endsWithNewline)
        lock.lock()
        format.hasBOM = savedFormat.hasBOM
        format.eol = savedFormat.eol
        format.endsWithNewline = savedFormat.endsWithNewline
        originalFormat = format
        lock.unlock()
    }
}

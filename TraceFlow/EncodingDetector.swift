import Foundation
import CoreFoundation

// MARK: - 文本编码

enum TextEncoding: String, CaseIterable, Identifiable, Codable, Equatable {
    case utf8 = "utf-8"
    case utf16LE = "utf-16le"
    case utf16BE = "utf-16be"
    case gb18030 = "gb18030"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .utf8: return "UTF-8"
        case .utf16LE: return "UTF-16 LE"
        case .utf16BE: return "UTF-16 BE"
        case .gb18030: return "GB18030"
        }
    }

    func displayName(hasBOM: Bool) -> String {
        switch self {
        case .utf8: return hasBOM ? "UTF-8 BOM" : "UTF-8"
        case .utf16LE: return hasBOM ? "UTF-16 LE" : "UTF-16 LE (无 BOM)"
        case .utf16BE: return hasBOM ? "UTF-16 BE" : "UTF-16 BE (无 BOM)"
        case .gb18030: return "GB18030"
        }
    }

    /// ASCII 兼容编码（多字节中不会出现 0x0A / 0x0D，可直接 memchr 扫行索引）
    var isASCIICompatible: Bool {
        switch self {
        case .utf8, .gb18030: return true
        case .utf16LE, .utf16BE: return false
        }
    }

    var bomBytes: [UInt8] {
        switch self {
        case .utf8: return [0xEF, 0xBB, 0xBF]
        case .utf16LE: return [0xFF, 0xFE]
        case .utf16BE: return [0xFE, 0xFF]
        case .gb18030: return []
        }
    }

    var stringEncoding: String.Encoding {
        switch self {
        case .utf8:
            return .utf8
        case .utf16LE:
            return .utf16LittleEndian
        case .utf16BE:
            return .utf16BigEndian
        case .gb18030:
            let cfEnc = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEnc))
        }
    }

    /// 将字节缓冲解码为 String；UTF-8 走快速路径
    func decode(_ buffer: UnsafeBufferPointer<UInt8>) -> String {
        guard !buffer.isEmpty, let base = buffer.baseAddress else { return "" }
        if self == .utf8 {
            return String(decoding: buffer, as: UTF8.self)
        }
        if let ns = NSString(bytes: base, length: buffer.count, encoding: stringEncoding.rawValue) {
            return ns as String
        }
        return String(decoding: buffer, as: UTF8.self)
    }

    /// 严格无损编码：若包含目标编码无法表示的字符则返回 nil
    func encode(_ string: String) -> Data? {
        if self == .utf8 {
            return Data(string.utf8)
        }
        return (string as NSString).data(using: stringEncoding.rawValue, allowLossyConversion: false)
    }
}

// MARK: - 换行符类型

enum LineEnding: String, CaseIterable, Identifiable, Codable, Equatable {
    case lf = "LF"
    case crlf = "CRLF"
    case cr = "CR"

    var id: String { rawValue }
    var label: String { rawValue }

    var string: String {
        switch self {
        case .lf: return "\n"
        case .crlf: return "\r\n"
        case .cr: return "\r"
        }
    }

    var bytes: [UInt8] {
        switch self {
        case .lf: return [0x0A]
        case .crlf: return [0x0D, 0x0A]
        case .cr: return [0x0D]
        }
    }
}

// MARK: - 文件格式描述

struct FileFormat: Equatable, Codable {
    var encoding: TextEncoding
    var hasBOM: Bool
    var eol: LineEnding
    var isMixedEOL: Bool
    var endsWithNewline: Bool

    static let defaultNew = FileFormat(
        encoding: .utf8,
        hasBOM: false,
        eol: .lf,
        isMixedEOL: false,
        endsWithNewline: false
    )

    var encodingDisplay: String {
        encoding.displayName(hasBOM: hasBOM)
    }

    var eolDisplay: String {
        isMixedEOL ? "混合 (\(eol.label))" : eol.label
    }
}

// MARK: - 编码识别结果

enum EncodingDetectionResult: Equatable {
    case detected(encoding: TextEncoding, hasBOM: Bool, needsFullValidation: Bool)
    case undetermined
}

// MARK: - 编码识别器（BOM -> 头部 4MB 严格 UTF-8 -> GB18030）

enum EncodingDetector {

    /// 无 BOM 时头部同步校验上限（4MB，超出部分后台异步校验）
    static let headSampleLimit = 4 * 1024 * 1024

    static func detect(bytes: UnsafePointer<UInt8>?, count: Int) -> EncodingDetectionResult {
        guard let bytes = bytes, count > 0 else {
            return .detected(encoding: .utf8, hasBOM: false, needsFullValidation: false)
        }

        // 1. 优先检测 BOM
        if count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF {
            let payloadCount = count - 3
            let sampleLen = min(payloadCount, headSampleLimit)
            let truncated = payloadCount > headSampleLimit
            if isValidUTF8(bytes.advanced(by: 3), count: sampleLen, allowTrailingPartial: truncated) {
                return .detected(encoding: .utf8, hasBOM: true, needsFullValidation: truncated)
            }
            return .detected(encoding: .utf8, hasBOM: true, needsFullValidation: false)
        }
        if count >= 2, bytes[0] == 0xFF, bytes[1] == 0xFE {
            return .detected(encoding: .utf16LE, hasBOM: true, needsFullValidation: false)
        }
        if count >= 2, bytes[0] == 0xFE, bytes[1] == 0xFF {
            return .detected(encoding: .utf16BE, hasBOM: true, needsFullValidation: false)
        }

        // 2. 无 BOM：对头部样本做严格 UTF-8 校验
        let sampleLen = min(count, headSampleLimit)
        let truncated = count > headSampleLimit
        if isValidUTF8(bytes, count: sampleLen, allowTrailingPartial: truncated) {
            return .detected(encoding: .utf8, hasBOM: false, needsFullValidation: truncated)
        }

        // 3. UTF-8 校验失败时按 GB18030 严格校验
        if isValidGB18030(bytes, count: sampleLen, allowTrailingPartial: truncated) {
            return .detected(encoding: .gb18030, hasBOM: false, needsFullValidation: false)
        }

        // 4. 均失败，交由调用方弹窗让用户选择编码或以只读降级打开
        return .undetermined
    }

    static func detect(data: Data) -> EncodingDetectionResult {
        data.withUnsafeBytes { raw in
            let ptr = raw.bindMemory(to: UInt8.self).baseAddress
            return detect(bytes: ptr, count: data.count)
        }
    }

    // MARK: 严格 UTF-8 校验（RFC 3629，拒绝超长编码、代理区、非法续字节）

    static func isValidUTF8(_ bytes: UnsafePointer<UInt8>, count: Int, allowTrailingPartial: Bool = false) -> Bool {
        var i = 0
        while i < count {
            let b0 = bytes[i]
            if b0 <= 0x7F {
                i += 1
                continue
            }
            if b0 >= 0xC2 && b0 <= 0xDF {
                if i + 1 >= count { return allowTrailingPartial }
                guard (bytes[i + 1] & 0xC0) == 0x80 else { return false }
                i += 2
                continue
            }
            if b0 >= 0xE0 && b0 <= 0xEF {
                if i + 1 >= count { return allowTrailingPartial }
                let b1 = bytes[i + 1]
                if b0 == 0xE0 {
                    guard b1 >= 0xA0 && b1 <= 0xBF else { return false }
                } else if b0 == 0xED {
                    guard b1 >= 0x80 && b1 <= 0x9F else { return false }
                } else {
                    guard (b1 & 0xC0) == 0x80 else { return false }
                }
                if i + 2 >= count { return allowTrailingPartial }
                guard (bytes[i + 2] & 0xC0) == 0x80 else { return false }
                i += 3
                continue
            }
            if b0 >= 0xF0 && b0 <= 0xF4 {
                if i + 1 >= count { return allowTrailingPartial }
                let b1 = bytes[i + 1]
                if b0 == 0xF0 {
                    guard b1 >= 0x90 && b1 <= 0xBF else { return false }
                } else if b0 == 0xF4 {
                    guard b1 >= 0x80 && b1 <= 0x8F else { return false }
                } else {
                    guard (b1 & 0xC0) == 0x80 else { return false }
                }
                if i + 2 >= count { return allowTrailingPartial }
                guard (bytes[i + 2] & 0xC0) == 0x80 else { return false }
                if i + 3 >= count { return allowTrailingPartial }
                guard (bytes[i + 3] & 0xC0) == 0x80 else { return false }
                i += 4
                continue
            }
            return false
        }
        return true
    }

    // MARK: 严格 GB18030-2000 校验

    static func isValidGB18030(_ bytes: UnsafePointer<UInt8>, count: Int, allowTrailingPartial: Bool = false) -> Bool {
        var i = 0
        while i < count {
            let b0 = bytes[i]
            if b0 <= 0x7F {
                i += 1
                continue
            }
            guard b0 >= 0x81 && b0 <= 0xFE else { return false }
            if i + 1 >= count { return allowTrailingPartial }
            let b1 = bytes[i + 1]
            if (b1 >= 0x40 && b1 <= 0x7E) || (b1 >= 0x80 && b1 <= 0xFE) {
                i += 2
                continue
            }
            if b1 >= 0x30 && b1 <= 0x39 {
                if i + 2 >= count { return allowTrailingPartial }
                guard bytes[i + 2] >= 0x81 && bytes[i + 2] <= 0xFE else { return false }
                if i + 3 >= count { return allowTrailingPartial }
                guard bytes[i + 3] >= 0x30 && bytes[i + 3] <= 0x39 else { return false }
                i += 4
                continue
            }
            return false
        }
        return true
    }

    /// 后台分块校验整个文件是否为合法 UTF-8
    static func validateFullFileUTF8(url: URL, hasBOM: Bool) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return true }
        defer { try? handle.close() }
        if hasBOM {
            _ = try? handle.read(upToCount: 3)
        }
        var carry = Data()
        let chunkSize = 1_048_576
        while true {
            guard let chunk = try? handle.read(upToCount: chunkSize), !chunk.isEmpty else {
                return carry.isEmpty
            }
            var combined = carry
            combined.append(chunk)
            let splitCount = trailingPartialUTF8Length(combined)
            let checkLen = combined.count - splitCount
            let valid = combined.withUnsafeBytes { raw -> Bool in
                guard let ptr = raw.bindMemory(to: UInt8.self).baseAddress else { return true }
                return isValidUTF8(ptr, count: checkLen, allowTrailingPartial: false)
            }
            if !valid { return false }
            // 必须用 Data(...) 重新拷贝为 startIndex == 0 的独立缓冲，
            // 否则 Data.suffix() 返回的切片会保留原 startIndex，多次叠加后下标访问触发越界崩溃
            carry = splitCount > 0 ? Data(combined.suffix(splitCount)) : Data()
        }
    }

    private static func trailingPartialUTF8Length(_ data: Data) -> Int {
        let count = data.count
        guard count > 0 else { return 0 }
        let maxLookback = min(3, count)
        for back in 1...maxLookback {
            let idx = data.index(data.endIndex, offsetBy: -back)
            let b = data[idx]
            if b <= 0x7F { return 0 }
            if (b & 0xC0) == 0x80 { continue }
            let expected: Int
            if b >= 0xC2 && b <= 0xDF { expected = 2 }
            else if b >= 0xE0 && b <= 0xEF { expected = 3 }
            else if b >= 0xF0 && b <= 0xF4 { expected = 4 }
            else { return 0 }
            return back < expected ? back : 0
        }
        return 0
    }
}

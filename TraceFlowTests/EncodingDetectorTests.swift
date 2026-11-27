import XCTest
@testable import TraceFlow

final class EncodingDetectorTests: XCTestCase {

    func testDetectBOMs() {
        XCTAssertEqual(EncodingDetector.detect(data: Data([0xEF, 0xBB, 0xBF, 0x41])),
                       .detected(encoding: .utf8, hasBOM: true, needsFullValidation: false))
        XCTAssertEqual(EncodingDetector.detect(data: Data([0xFF, 0xFE, 0x41, 0x00])),
                       .detected(encoding: .utf16LE, hasBOM: true, needsFullValidation: false))
        XCTAssertEqual(EncodingDetector.detect(data: Data([0xFE, 0xFF, 0x00, 0x41])),
                       .detected(encoding: .utf16BE, hasBOM: true, needsFullValidation: false))
    }

    func testDetectUTF8AndASCII() {
        XCTAssertEqual(EncodingDetector.detect(data: Data("plain ascii 123\n".utf8)),
                       .detected(encoding: .utf8, hasBOM: false, needsFullValidation: false))
        XCTAssertEqual(EncodingDetector.detect(data: Data("成都 TraceFlow 编辑器 🚀".utf8)),
                       .detected(encoding: .utf8, hasBOM: false, needsFullValidation: false))
    }

    func testDetectGB18030() {
        let gbkData = "中文 GB18030 编码识别样本".data(using: TextEncoding.gb18030.stringEncoding)!
        XCTAssertEqual(EncodingDetector.detect(data: gbkData),
                       .detected(encoding: .gb18030, hasBOM: false, needsFullValidation: false))
    }

    func testRejectInvalidBytesAsUndetermined() {
        // 0x80 与 0xFF 既非合法 UTF-8 也非合法 GB18030
        let invalid = Data([0xFF, 0x80, 0xC0, 0xAF, 0xFF])
        XCTAssertEqual(EncodingDetector.detect(data: invalid), .undetermined)
    }

    func testRejectOverlongUTF8AndSurrogates() {
        // 0xC0 0xAF 为超长编码；0xED 0xA0 0x80 为 UTF-16 代理区 U+D800
        let overlong = Data([0xC0, 0xAF])
        overlong.withUnsafeBytes { raw in
            XCTAssertFalse(EncodingDetector.isValidUTF8(raw.bindMemory(to: UInt8.self).baseAddress!, count: overlong.count))
        }
        let surrogate = Data([0xED, 0xA0, 0x80])
        surrogate.withUnsafeBytes { raw in
            XCTAssertFalse(EncodingDetector.isValidUTF8(raw.bindMemory(to: UInt8.self).baseAddress!, count: surrogate.count))
        }
    }
}

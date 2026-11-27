import Foundation

/// 调试日志（当前为空实现，保留以便日后排错）
func dlog(_ s: String) {
    // 需要排错时取消注释下方写入逻辑：
    // let path = "/tmp/jotter_debug.log"
    // let line = "[\(Date().timeIntervalSince1970)] \(s)\n"
    // if let fh = FileHandle(forWritingAtPath: path) {
    //     fh.seekToEndOfFile(); fh.write(line.data(using: .utf8)!); fh.closeFile()
    // } else {
    //     try? line.write(toFile: path, atomically: true, encoding: .utf8)
    // }
    _ = s
}

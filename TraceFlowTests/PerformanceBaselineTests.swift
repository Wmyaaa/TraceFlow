import XCTest
import Darwin
@testable import TraceFlow

/// 性能基线与退化门槛（方案第十一章：现状没有基线，阶段 0 先测一次，之后退化超过 20% 报警）
///
/// 用法
/// - 默认生成 128 MB 样本（满足「100 MB 以上」）；用环境变量 `TF_PERF_MB` 调整，例如 500、1024。
/// - 第一次运行（或设置 `TF_PERF_RECORD=1`）会把本机测得的数值写入 `TraceFlowTests/perf-baseline.json`，不做比较。
///   基线与机器、样本大小绑定，请在固定的开发机 / CI 机上记录，并随阶段验收提交到仓库。
/// - 之后每次运行与基线比较：任一指标超过「基线 × 1.2 + 绝对余量」即判失败（门槛）。
/// - `TF_PERF_BASELINE=/path/to.json` 可指定其他基线文件。
final class PerformanceBaselineTests: XCTestCase {

    // MARK: 配置

    private static let regressionFactor = 1.2          // 方案：退化超过 20% 报警
    private static let timeSlackMS = 30.0              // 毫秒类指标的绝对余量，吸收抖动
    private static let memorySlackMB = 32.0            // 内存类指标的绝对余量

    private var sampleMB: Int {
        if let raw = ProcessInfo.processInfo.environment["TF_PERF_MB"], let mb = Int(raw), mb > 0 { return mb }
        return 128
    }

    private var baselineURL: URL {
        if let path = ProcessInfo.processInfo.environment["TF_PERF_BASELINE"], !path.isEmpty {
            return URL(fileURLWithPath: path)
        }
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("perf-baseline.json")
    }

    // MARK: 工具

    private func nowMS() -> Double {
        Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000
    }

    private func timed(_ block: () throws -> Void) rethrows -> Double {
        let start = nowMS()
        try block()
        return nowMS() - start
    }

    private func memory() -> (resident: Double, peak: Double) {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return (0, 0) }
        return (Double(info.resident_size) / 1_048_576, Double(info.resident_size_max) / 1_048_576)
    }

    /// 生成约 `mb` MB 的日志样本（每行约 86 字节），在接近末尾处放入 3 行可供搜索的稀有标记
    private func generateSample(mb: Int, at url: URL) throws -> (lineCount: Int, bytes: Int) {
        let line = Data("2026-11-19 10:00:00 INFO [TraceFlow] retryCount=3 status=OK payload=0123456789abcdef\n".utf8)
        var block = Data()
        for _ in 0..<1024 { block.append(line) }                    // 约 88 KB
        let blocks = max(2, mb * 1_048_576 / block.count)
        let needle = Data("NEEDLE-9f3a first\nNEEDLE-9f3a second\nNEEDLE-9f3a third\n".utf8)

        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        for i in 0..<blocks {
            try handle.write(contentsOf: block)
            if i == blocks - 2 { try handle.write(contentsOf: needle) }
        }
        let total = blocks * block.count + needle.count
        return (blocks * 1024 + 3, total)
    }

    // MARK: 基线记录与比较

    private func compareOrRecord(_ metrics: [String: Double], memoryKeys: Set<String>) throws {
        let record = ProcessInfo.processInfo.environment["TF_PERF_RECORD"] == "1"
        let url = baselineURL
        let report = metrics.keys.sorted().map {
            "  " + $0.padding(toLength: 28, withPad: " ", startingAt: 0) + String(format: "%10.1f", metrics[$0]!)
        }.joined(separator: "\n")
        print("[perf] 样本 \(sampleMB) MB\n\(report)")
        let attachment = XCTAttachment(string: "样本 \(sampleMB) MB\n\(report)")
        attachment.lifetime = .keepAlways
        add(attachment)

        let existing: [String: Double]? = {
            guard !record,
                  let data = try? Data(contentsOf: url),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  (obj["sampleMB"] as? Int) == sampleMB,
                  let m = obj["metrics"] as? [String: Double] else { return nil }
            return m
        }()

        guard let baseline = existing else {
            let payload: [String: Any] = [
                "sampleMB": sampleMB,
                "recordedAt": ISO8601DateFormatter().string(from: Date()),
                "note": "机器相关基线，退化门槛 = 基线 × \(Self.regressionFactor) + 绝对余量",
                "metrics": metrics
            ]
            let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: url)
            print("[perf] 已记录基线 → \(url.path)")
            return
        }

        for (key, value) in metrics.sorted(by: { $0.key < $1.key }) {
            guard let base = baseline[key] else { continue }
            let slack = memoryKeys.contains(key) ? Self.memorySlackMB : Self.timeSlackMS
            let limit = base * Self.regressionFactor + slack
            XCTAssertLessThanOrEqual(value, limit,
                String(format: "性能退化: %@ = %.1f，基线 %.1f，门槛 %.1f", key, value, base, limit))
        }
    }

    // MARK: 100 MB+ 基线：打开 / 滚动 / 搜索 / 替换计划 / 保存 / 内存

    func testLargeFileBaselineOpenScrollSearchSave() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tf-perf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = dir.appendingPathComponent("baseline.log")
        let sample = try generateSample(mb: sampleMB, at: url)
        let originalData = try Data(contentsOf: url, options: .alwaysMapped)
        XCTAssertEqual(originalData.count, sample.bytes)

        var metrics: [String: Double] = [:]
        let rssBefore = memory().resident

        // 1. 打开 + 建行索引
        var opened: LargeFile!
        metrics["open_index_ms"] = timed { opened = LargeFile(url: url) }
        let file: LargeFile = opened
        XCTAssertEqual(file.lineCount, sample.lineCount)
        XCTAssertEqual(file.format.encoding, .utf8)
        metrics["rss_after_open_mb"] = max(0, memory().resident - rssBefore)

        // 2. 滚动：2000 帧，每帧读取 60 行（模拟可视区解码）
        let span = max(1, file.lineCount - 60)
        metrics["scroll_2000_frames_ms"] = timed {
            for frame in 0..<2000 {
                let start = (frame * 977) % span
                _ = file.lines(in: start..<(start + 60))
            }
        }

        // 3. 全文搜索（稀有词，必须扫完整个文件）：纯文本与正则
        var plainHits: [SearchHit] = []
        metrics["search_plain_full_ms"] = timed {
            plainHits = file.search(pattern: "NEEDLE-9f3a", useRegex: false)
        }
        XCTAssertEqual(plainHits.count, 3)
        var regexHits: [SearchHit] = []
        metrics["search_regex_full_ms"] = timed {
            regexHits = file.search(pattern: "NEEDLE-[0-9a-f]{4} (first|third)", useRegex: true)
        }
        XCTAssertEqual(regexHits.count, 2)

        // 4. 全部替换计划（只计算，不应用）
        var plan: ReplaceAllPlan!
        metrics["replace_plan_ms"] = timed {
            plan = file.planReplaceAll(pattern: "NEEDLE-9f3a", replacement: "FOUND", useRegex: false)
        }
        XCTAssertEqual(plan.matchCount, 3)

        // 5. 未修改直接保存：原字节拷贝，文件必须逐字节相同
        metrics["save_unmodified_ms"] = try timed { try file.save() }
        let afterRaw = try Data(contentsOf: url, options: .alwaysMapped)
        XCTAssertEqual(afterRaw.count, originalData.count)
        XCTAssertTrue(afterRaw == originalData, "未修改保存后文件字节必须不变")

        // 6. 修改三处后保存：只有被改的行重新编码
        file.setLine(0, text: "HEAD-EDITED")
        file.setLine(file.lineCount / 2, text: "MIDDLE-EDITED")
        file.setLine(file.lineCount - 1, text: "TAIL-EDITED")
        metrics["save_edited_ms"] = try timed { try file.save() }
        let reopened = LargeFile(url: url)
        XCTAssertEqual(reopened.lineCount, sample.lineCount)
        XCTAssertEqual(reopened.lineText(at: 0), "HEAD-EDITED")
        XCTAssertEqual(reopened.lineText(at: reopened.lineCount / 2), "MIDDLE-EDITED")
        XCTAssertEqual(reopened.lineText(at: reopened.lineCount - 1), "TAIL-EDITED")

        // 7. 内存峰值（含样本生成与对比用的映射，作为整次运行的上界）
        metrics["rss_peak_mb"] = memory().peak
        metrics["rss_after_ops_mb"] = max(0, memory().resident - rssBefore)

        // 宽松的绝对上限，防止基线尚未记录时出现数量级退化（按每 100 MB 折算）
        let scale = max(1.0, Double(sampleMB) / 100.0)
        XCTAssertLessThan(metrics["open_index_ms"]!, 15_000 * scale, "打开 + 建索引过慢")
        XCTAssertLessThan(metrics["search_plain_full_ms"]!, 60_000 * scale, "全文搜索过慢")
        XCTAssertLessThan(metrics["save_unmodified_ms"]!, 60_000 * scale, "保存过慢")

        try compareOrRecord(metrics, memoryKeys: ["rss_after_open_mb", "rss_peak_mb", "rss_after_ops_mb"])
    }

    // MARK: 快速冒烟（10 MB，用于日常 CI；不参与基线门槛）

    func testSmallFileOpenSmoke() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tf-perf-s-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = dir.appendingPathComponent("smoke-10mb.log")
        let sample = try generateSample(mb: 10, at: url)

        measure {
            let file = LargeFile(url: url)
            XCTAssertEqual(file.lineCount, sample.lineCount)
            _ = file.lineText(at: 0)
            _ = file.lineText(at: file.lineCount / 2)
            _ = file.lineText(at: file.lineCount - 1)
        }
    }
}

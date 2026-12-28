import Combine
import Foundation
import os.log

@MainActor
final class TranscriptionHistoryStore: ObservableObject {
    private static let log = OSLog(subsystem: "io.github.renato-gh.R-ASR-Dictation", category: "TranscriptionHistoryStore")

    @Published private(set) var records: [TranscriptionRecord] {
        didSet { persist() }
    }

    @Published private(set) var persistenceError: String?

    /// 历史文件读不了又不能安全处理时置位：本次运行不再落盘，
    /// 宁可丢本次新增也不覆盖原文件
    private var isPersistenceSuspended = false

    private enum LoadResult {
        case missing
        case loaded([TranscriptionRecord])
        /// 文件内容无法解码（截断、含本版本不认识的枚举值等）
        case corrupt
        /// 读取本身失败（权限、I/O 等，可能是暂时性的），文件内容未必有问题
        case inaccessible
    }

    init() {
        switch Self.loadRecords() {
        case .loaded(let loaded):
            records = loaded
            // v1.6.0 字数口径切换：存量记录按新口径
            // （中文按字/英文按词/标点不计）从全文重算一次并落盘，
            // 之后新记录写入时即按新口径统计。
            // flag 在持久化成功后才置位，失败则下次启动重试
            // （init 内修改不触发 didSet，需显式 persist）
            if !UserDefaults.standard.bool(forKey: "didRecountWordCount_v1_6_0") {
                for index in records.indices {
                    records[index].wordCount = TextMetrics.wordCount(from: records[index].text)
                }
                persist()
                if persistenceError == nil {
                    UserDefaults.standard.set(true, forKey: "didRecountWordCount_v1_6_0")
                }
            }
        case .missing:
            records = []
        case .corrupt:
            // 原文件挪到 history.corrupt-<时间戳>.json 保留，再从空历史开始；
            // 否则下一次 add/delete/clear 触发的 persist() 会把它直接覆盖
            records = []
            if let preservedURL = Self.moveCorruptFileAside() {
                persistenceError = String(localized: "The history file can’t be read. It was kept as \(preservedURL.lastPathComponent).")
            } else {
                isPersistenceSuspended = true
                persistenceError = String(localized: "The history file can’t be parsed. New history won’t be saved until you reopen the app, so the file isn’t overwritten.")
            }
        case .inaccessible:
            // 读取失败可能是暂时性的：不挪动文件，仅本次运行停写
            records = []
            isPersistenceSuspended = true
            persistenceError = String(localized: "The history file can’t be opened. New history won’t be saved until you reopen the app, so the file isn’t overwritten.")
        }
    }

    func add(_ record: TranscriptionRecord) {
        // 在局部数组里完成插入与裁剪再一次性赋值：records 的 didSet 每次都全量落盘
        var updated = records
        updated.insert(record, at: 0)
        if updated.count > Self.recordLimit {
            updated.removeLast(updated.count - Self.recordLimit)
        }
        records = updated
    }

    func delete(recordID: String) {
        records.removeAll { $0.id == recordID }
    }

    func clear() {
        records.removeAll()
    }

    private static let recordLimit = 2_000

    private func persist() {
        guard !isPersistenceSuspended else { return }
        do {
            let url = try Self.persistenceURL()
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(records)
            try data.write(to: url, options: [.atomic])
            persistenceError = nil
        } catch {
            let message = String(localized: "Couldn’t save history: \(error.localizedDescription)")
            persistenceError = message
            os_log("Failed to save history: %{public}@", log: Self.log, type: .error, error.localizedDescription)
        }
    }

    private static func loadRecords() -> LoadResult {
        do {
            let url = try persistenceURL()
            guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return .loaded(try decoder.decode([TranscriptionRecord].self, from: data))
        } catch is DecodingError {
            os_log("Failed to decode history", log: Self.log, type: .error)
            return .corrupt
        } catch {
            os_log("Failed to load history: %{public}@", log: Self.log, type: .error, error.localizedDescription)
            return .inaccessible
        }
    }

    private static func moveCorruptFileAside() -> URL? {
        do {
            let url = try persistenceURL()
            let timestamp = Int(Date().timeIntervalSince1970)
            let preservedURL = url.deletingLastPathComponent()
                .appendingPathComponent("history.corrupt-\(timestamp).json", isDirectory: false)
            try FileManager.default.moveItem(at: url, to: preservedURL)
            os_log("Moved corrupt history to %{public}@", log: Self.log, type: .error, preservedURL.lastPathComponent)
            return preservedURL
        } catch {
            os_log("Failed to move corrupt history aside: %{public}@", log: Self.log, type: .error, error.localizedDescription)
            return nil
        }
    }

    private static func persistenceURL() throws -> URL {
        let appSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return appSupport
            .appendingPathComponent("R-ASR-Dictation", isDirectory: true)
            .appendingPathComponent("history.json", isDirectory: false)
    }
}

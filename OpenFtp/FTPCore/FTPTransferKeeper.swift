//
//  FTPTransferKeeper.swift
//  LutFtp
//
//  27.58.57：FTP 后台短时任务 + 断点续传 + 回前台自动恢复 的支撑层
//  1) TransferBackgroundKeeper —— 每次传输申请一份后台时间片（切后台还能继续几十秒），
//     结束时归还；过期时保存续传状态，避免"后台任务未结束被系统杀 App"。
//  2) FTPTransferResumeStore —— 记录半截文件（.uploading）已收到的字节数，
//     支持 FTP REST 偏移续传，并在回前台时清理过期残留。
//

import Foundation
import UIKit

extension Notification.Name {
    /// 灵动岛 / 锁屏实时活动点击 → 回 App 续传
    static let ftpResumeRequested = Notification.Name("ftp.resume.requested")
}

/// 冷启动（App 已被系统杀掉）时点灵动岛，onOpenURL 可能早于 FTPService 初始化，
/// 此时通知没人收 —— 用这个标记把"我要续传"暂存到服务创建后再消费。
enum FTPResumeIntent {
    static var pending = false
}

// MARK: - 后台短时任务

/// 一次传输一个后台时间片。iOS 的后台时间总量是全局的（约 30 秒），
/// 但按传输粒度申请/归还可以让"正在传的那张"优先跑完，而不是被监听器占着。
final class TransferBackgroundKeeper {

    static let shared = TransferBackgroundKeeper()

    private var tasks: [String: UIBackgroundTaskIdentifier] = [:]
    /// 极短传输可能出现 end 先于 begin 的 main 队列执行顺序，先记下来让 begin 直接跳过
    private var orphanEnds: Set<String> = []
    private let lock = NSLock()

    private init() {}

    var activeCount: Int {
        lock.lock(); defer { lock.unlock() }
        return tasks.count
    }

    /// 申请（已在跑则复用）。必须在主线程触发，内部统一派发到 main。
    func begin(_ key: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            if self.orphanEnds.contains(key) {
                self.orphanEnds.remove(key)
                self.lock.unlock()
                return
            }
            let existing = self.tasks[key]
            self.lock.unlock()
            if existing != nil { return }

            var id: UIBackgroundTaskIdentifier = .invalid
            id = UIApplication.shared.beginBackgroundTask(withName: "FTP-\(key)") { [weak self] in
                // 系统即将收回时间：先落盘续传状态，再归还
                print("⏰ [BGTask] \(key) 即将过期，保存续传状态")
                FTPTransferResumeStore.shared.flushNow()
                self?.end(key)
            }
            if id == .invalid {
                print("⚠️ [BGTask] \(key) 申请失败")
                return
            }
            self.lock.lock()
            self.tasks[key] = id
            self.lock.unlock()
            print("🛡️ [BGTask] \(key) 开始，剩余 \(String(format: "%.0f", UIApplication.shared.backgroundTimeRemaining))s")
        }
    }

    func end(_ key: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let id = self.tasks.removeValue(forKey: key)
            if id == nil { self.orphanEnds.insert(key) }
            self.lock.unlock()
            guard let id, id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(id)
            print("🧹 [BGTask] \(key) 结束")
        }
    }

    /// 回前台全部归还，避免残留后台任务被系统计时
    func endAll() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let all = self.tasks
            self.tasks.removeAll()
            self.orphanEnds.removeAll()
            self.lock.unlock()
            for (_, id) in all where id != .invalid {
                UIApplication.shared.endBackgroundTask(id)
            }
            if !all.isEmpty {
                print("🧹 [BGTask] 全部归还（\(all.count) 个）")
            }
        }
    }
}

// MARK: - 断点续传记录

struct FTPPartialTransfer: Codable {
    var fileName: String
    var finalPath: String
    var partialPath: String
    var bytes: Int64
    var updatedAt: Date
}

/// 半截文件 + 字节偏移的持久化。写入按 2 秒 / 4MB 节流，避免每块都落盘。
final class FTPTransferResumeStore {

    static let shared = FTPTransferResumeStore()

    /// 超过这个时间的半截文件视为垃圾，回前台会清理
    private let maxAge: TimeInterval = 30 * 60

    private let queue = DispatchQueue(label: "com.dianziqiegao.ftp.resume")
    private var records: [String: FTPPartialTransfer] = [:]   // key = finalPath
    private var lastFlushAt: [String: Date] = [:]
    private var lastFlushBytes: [String: Int64] = [:]

    private lazy var directory: URL = {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            .appendingPathComponent("FTPResume", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }()

    private var indexURL: URL { directory.appendingPathComponent("resume.json") }

    private init() {
        loadFromDisk()
    }

    // MARK: 读写

    /// 可续传的记录（半截文件必须还在，且未过期）
    func record(for finalURL: URL) -> FTPPartialTransfer? {
        queue.sync {
            guard var rec = records[finalURL.path] else { return nil }
            guard Date().timeIntervalSince(rec.updatedAt) < maxAge else { return nil }
            guard FileManager.default.fileExists(atPath: rec.partialPath) else { return nil }
            if let size = fileSize(rec.partialPath) {
                // 以磁盘为准：进程被杀前最后一次 flush 之后还有增量时，用实际大小
                rec.bytes = size
            }
            guard rec.bytes > 0 else { return nil }
            return rec
        }
    }

    func start(finalURL: URL) {
        queue.async {
            let partial = finalURL.appendingPathExtension("uploading")
            self.records[finalURL.path] = FTPPartialTransfer(
                fileName: finalURL.lastPathComponent,
                finalPath: finalURL.path,
                partialPath: partial.path,
                bytes: 0,
                updatedAt: Date()
            )
            self.lastFlushAt[finalURL.path] = .distantPast
            self.lastFlushBytes[finalURL.path] = 0
            self.persistLocked()
        }
    }

    /// 每收到一块调用。节流：距上次落盘 ≥2 秒或新增 ≥4MB 才写
    func update(finalURL: URL, bytes: Int64) {
        queue.async {
            guard var rec = self.records[finalURL.path] else { return }
            rec.bytes = bytes
            rec.updatedAt = Date()
            self.records[finalURL.path] = rec

            let lastAt = self.lastFlushAt[finalURL.path] ?? .distantPast
            let lastBytes = self.lastFlushBytes[finalURL.path] ?? 0
            let due = Date().timeIntervalSince(lastAt) >= 2 || bytes - lastBytes >= 4 * 1024 * 1024
            guard due else { return }
            self.lastFlushAt[finalURL.path] = Date()
            self.lastFlushBytes[finalURL.path] = bytes
            self.persistLocked()
        }
    }

    /// 传输完整成功：移除记录（半截文件由调用方改名成正式文件）
    func finish(finalURL: URL) {
        queue.async {
            self.records.removeValue(forKey: finalURL.path)
            self.lastFlushAt.removeValue(forKey: finalURL.path)
            self.lastFlushBytes.removeValue(forKey: finalURL.path)
            self.persistLocked()
        }
    }

    /// 传输中断。keepPartial = true 时保留半截文件等待续传；false 时删掉
    func abort(finalURL: URL, keepPartial: Bool, reason: String) {
        queue.async {
            let partial = finalURL.appendingPathExtension("uploading")
            if keepPartial {
                if var rec = self.records[finalURL.path] {
                    rec.bytes = self.fileSize(partial.path) ?? rec.bytes
                    rec.updatedAt = Date()
                    self.records[finalURL.path] = rec
                    print("💾 [断点续传] \(reason) → 保留 \(rec.fileName) 已收 \(rec.bytes) 字节，等待续传")
                }
            } else {
                self.records.removeValue(forKey: finalURL.path)
                try? FileManager.default.removeItem(at: partial)
            }
            self.lastFlushAt[finalURL.path] = Date()
            self.lastFlushBytes[finalURL.path] = self.records[finalURL.path]?.bytes ?? 0
            self.persistLocked()
        }
    }

    /// 立即落盘（后台任务过期前调用）
    func flushNow() {
        queue.async { self.persistLocked() }
    }

    // MARK: 清理

    /// 回前台 / 启动服务时调用：删掉超期的半截文件和记录
    func purgeStale() {
        queue.async {
            let now = Date()
            for (key, rec) in self.records {
                let age = now.timeIntervalSince(rec.updatedAt)
                guard age >= self.maxAge || !FileManager.default.fileExists(atPath: rec.partialPath) else { continue }
                try? FileManager.default.removeItem(atPath: rec.partialPath)
                self.records.removeValue(forKey: key)
                self.lastFlushAt.removeValue(forKey: key)
                self.lastFlushBytes.removeValue(forKey: key)
                print("🗑️ [断点续传] 清理过期半截文件 \(rec.fileName)")
            }
            self.persistLocked()
        }
    }

    /// 当前可续传的数量（回前台日志 / 提示用）
    func pendingCount() -> Int {
        queue.sync {
            records.values.filter {
                FileManager.default.fileExists(atPath: $0.partialPath)
                    && Date().timeIntervalSince($0.updatedAt) < maxAge
            }.count
        }
    }

    // MARK: 内部

    private func fileSize(_ path: String) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: path)[.size]) as? Int64
    }

    private func persistLocked() {
        do {
            let data = try JSONEncoder().encode(Array(records.values))
            try data.write(to: indexURL, options: .atomic)
        } catch {
            print("⚠️ [断点续传] 记录写入失败: \(error.localizedDescription)")
        }
    }

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: indexURL),
              let list = try? JSONDecoder().decode([FTPPartialTransfer].self, from: data) else { return }
        for rec in list {
            records[rec.finalPath] = rec
            lastFlushAt[rec.finalPath] = rec.updatedAt
            lastFlushBytes[rec.finalPath] = rec.bytes
        }
        print("📂 [断点续传] 载入 \(list.count) 条记录")
    }
}

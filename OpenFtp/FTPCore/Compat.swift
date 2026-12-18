// Compat.swift
// OpenFtp 侧的最小兼容层：给从 LutFtp 搬运过来的 FTP 引擎补齐它依赖的外部类型。
// 这里的东西都不是业务功能，只是让引擎能独立编译、独立运行。

import Foundation

// MARK: - AsyncChannel（替代 AsyncAlgorithms 的同名类型）
// 引擎里只用到 send(_:) 与 for await 遍历，这里给一个等价的最简实现。
final class AsyncChannel<Element> {
    private var buffer: [Element] = []
    private var waiters: [CheckedContinuation<Element?, Never>] = []
    private let lock = NSLock()
    private var finished = false

    func send(_ element: Element) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        if !waiters.isEmpty {
            let continuation = waiters.removeFirst()
            lock.unlock()
            continuation.resume(returning: element)
            return
        }
        buffer.append(element)
        lock.unlock()
    }

    func finish() {
        lock.lock()
        finished = true
        let pending = waiters
        waiters.removeAll()
        lock.unlock()
        pending.forEach { $0.resume(returning: nil) }
    }

    fileprivate func nextElement() async -> Element? {
        lock.lock()
        if !buffer.isEmpty {
            let element = buffer.removeFirst()
            lock.unlock()
            return element
        }
        if finished {
            lock.unlock()
            return nil
        }
        lock.unlock()

        return await withCheckedContinuation { continuation in
            lock.lock()
            if !buffer.isEmpty {
                let element = buffer.removeFirst()
                lock.unlock()
                continuation.resume(returning: element)
                return
            }
            if finished {
                lock.unlock()
                continuation.resume(returning: nil)
                return
            }
            waiters.append(continuation)
            lock.unlock()
        }
    }
}

extension AsyncChannel: AsyncSequence {
    struct AsyncIterator: AsyncIteratorProtocol {
        let channel: AsyncChannel
        mutating func next() async -> Element? {
            await channel.nextElement()
        }
    }

    func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(channel: self)
    }
}

// MARK: - UserDefaults：FTP 配置项
extension UserDefaults {
    var ftpPort: Int {
        get {
            let port = integer(forKey: "ftpPort")
            if port > 0 { return port }
            set(2121, forKey: "ftpPort")
            return 2121
        }
        set { set(newValue, forKey: "ftpPort") }
    }

    var ftpUsername: String? {
        get { string(forKey: "ftpUsername") }
        set { set(newValue, forKey: "ftpUsername") }
    }

    var ftpPassword: String? {
        get { string(forKey: "ftpPassword") }
        set { set(newValue, forKey: "ftpPassword") }
    }
}

// MARK: - Toast：OpenFtp 不做浮层提示，这里只落到日志
final class ToastManager {
    static let shared = ToastManager()
    private init() {}

    func showToast(message: String) {
        print("[toast] \(message)")
    }

    func showToast(message: String, duration: TimeInterval) {
        print("[toast] \(message)")
    }

    func showToastf(_ format: String, _ args: CVarArg...) {
        print("[toast] " + String(format: format, arguments: args))
    }
}

// MARK: - 空实现：OpenFtp 不做 LUT
final class LUTProcessor {
    static let shared = LUTProcessor()
    private init() {}
}

// MARK: - 落盘后的处理入口（M1 先空实现，M3 接 Gyroflow）
final class ImageProcessor {
    static let shared = ImageProcessor()
    private init() {}

    func processUploadedImage(at url: URL) {}
    func processUploadedVideo(at url: URL) {}
    func moveOriginalToAlbumSubfolder(_ url: URL) {}
}

// MARK: - OpenFtp 没有 BGM，也没有后台保活
final class AudioManager {
    static let shared = AudioManager()
    private init() {}

    var isActivelyPlayingInBackground: Bool { false }
}
// MARK: - 通知名（OpenFtp 只保留引擎需要的两个）
extension Notification.Name {
    static let ftpSettingsUpdated = Notification.Name("ftpSettingsUpdated")
    static let watermarkSettingsUpdated = Notification.Name("watermarkSettingsUpdated")
}

// MARK: - 水印开关（OpenFtp 无水印，恒关）
extension UserDefaults {
    var isCustomWatermarkEnabled: Bool {
        get { false }
        set { _ = newValue }
    }

    var isWatermarkIncludeDateTime: Bool {
        get { false }
        set { _ = newValue }
    }
}

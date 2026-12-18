// AppState.swift
// 全局状态：FTP 服务、归档列表（视频 + 照片 + RAW）、当前素材、防抖档位、提示条。
// 内购暂不接入，全部功能开放。

import Foundation
import Combine
import SwiftUI
import AVFoundation

// 2026-12-18：对齐 LutFtp 视频增强（除视频 LUT）——档位 关/低/中/高/超高，
// 另有裁切系数、摇镜优先、IMU 方向修正（三轴）；引擎接入（M3）后直接用这套参数。
enum StabilizationLevel: String, CaseIterable, Identifiable {
    case off, low, medium, high, ultra

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: return "关"
        case .low: return "低"
        case .medium: return "中"
        case .high: return "高"
        case .ultra: return "超高"
        }
    }

    var detail: String {
        switch self {
        // 一行说清，横屏右栏 268pt 下不折行
        case .off: return "不处理，直接播原片。"
        case .low: return "只吃明显抖动，保留运动感。"
        case .medium: return "日常手持均衡，走路跟随都稳。"
        case .high: return "强力抑晃，适合长焦跑动车载。"
        case .ultra: return "最稳，边缘裁切最多需留余量。"
        }
    }

    /// 该档位的默认裁切系数（与 LutFtp 一致：低 1.2 / 中 1.3 / 高 1.4 / 超高 1.5）
    var defaultCrop: Double {
        switch self {
        case .off: return 0
        case .low: return 1.2
        case .medium: return 1.3
        case .high: return 1.4
        case .ultra: return 1.5
        }
    }

    var isOn: Bool { self != .off }
}

@MainActor
final class AppState: ObservableObject {
    let ftp: FTPService
    let player = PlayerController()

    /// 归档列表：视频 + 照片 + RAW，按时间倒序混排
    @Published private(set) var items: [ReceivedItem] = []
    @Published var currentID: String?
    @Published private(set) var incomingText: String = ""

    /// 当前素材是照片时，预览框用的大图（最长边 2048）
    @Published private(set) var photoPreview: UIImage?

    @Published var level: StabilizationLevel {
        didSet { UserDefaults.standard.set(level.rawValue, forKey: "stabilizationLevel") }
    }

    // MARK: 防抖细项（2026-12-18 对齐 LutFtp：裁切系数 / 摇镜优先 / IMU 方向修正）

    /// 手动裁切系数；0 = 未手动设过 → 按档位取默认值
    @Published var cropZoom: Double {
        didSet { UserDefaults.standard.set(cropZoom, forKey: "stabilizationCropZoom") }
    }
    /// 摇镜优先：降低平滑延迟，摇镜 / 横移更跟手（防抖强度略降）
    @Published var panPriority: Bool {
        didSet { UserDefaults.standard.set(panPriority, forKey: "stabilizationPanPriority") }
    }
    /// IMU 方向修正：新机型陀螺仪方向错乱时手动指定三轴角度（0 / -90 / +90 / 180）
    @Published var imuManual: Bool {
        didSet { UserDefaults.standard.set(imuManual, forKey: "stabilizationImuManual") }
    }
    @Published var imuX: Double {
        didSet { UserDefaults.standard.set(imuX, forKey: "stabilizationImuX") }
    }
    @Published var imuY: Double {
        didSet { UserDefaults.standard.set(imuY, forKey: "stabilizationImuY") }
    }
    @Published var imuZ: Double {
        didSet { UserDefaults.standard.set(imuZ, forKey: "stabilizationImuZ") }
    }

    /// 实际生效的裁切系数：手动值收敛在 1.2–2.0，未设过则取档位默认
    var effectiveCrop: Double {
        if cropZoom > 0 { return min(2.0, max(1.2, cropZoom)) }
        return level.defaultCrop
    }

    /// 传给防抖内核的一组参数（M3 接 gyroflow_core 时直接读这里）
    struct StabilizationParams {
        var level: StabilizationLevel
        var cropZoom: Double
        var panPriority: Bool
        var imuManual: Bool
        var imuX: Double
        var imuY: Double
        var imuZ: Double
    }
    var stabilizationParams: StabilizationParams {
        StabilizationParams(level: level,
                            cropZoom: effectiveCrop,
                            panPriority: panPriority,
                            imuManual: imuManual,
                            imuX: imuX, imuY: imuY, imuZ: imuZ)
    }

    @Published var isProcessing = false
    @Published var processingProgress: Double? = nil
    /// 排队等待处理的条数（不含正在跑的那条），供预览浮层显示
    @Published var queueCount = 0
    @Published var toast: String?

    /// 一条待防抖任务：入队时就把档位/裁切/IMU 参数定死，之后用户改档位不影响已排队的条目
    struct StabilizeJob {
        let source: URL
        let name: String
        let levelTitle: String
        let settings: VideoStabilizer.Settings
    }

    private var pendingJobs: [StabilizeJob] = []

    // 2026-12-18：OpenFtp 完全免费，放弃内购，原 isUnlocked 解锁态已删除

    private var bag = Set<AnyCancellable>()
    private var toastTask: Task<Void, Never>?
    private var thumbTask: Task<Void, Never>?

    var current: ReceivedItem? {
        guard let currentID else { return items.first }
        return items.first { $0.id == currentID } ?? items.first
    }

    var currentIsVideo: Bool { current?.isVideo ?? false }

    /// 当前条目能否重跑防抖：必须是视频，且不是已经生成的防抖成片（避免二次防抖）
    var canReprocess: Bool {
        guard let current, current.isVideo else { return false }
        return !current.isStabilized
    }

    var videoCount: Int { items.reduce(0) { $0 + ($1.isVideo ? 1 : 0) } }
    var photoCount: Int { items.count - videoCount }

    /// 最近传输标题右侧计数：3 视频 · 5 图
    var countText: String {
        var parts: [String] = []
        if videoCount > 0 { parts.append("\(videoCount) 视频") }
        if photoCount > 0 { parts.append("\(photoCount) 图") }
        return parts.joined(separator: " · ")
    }

    init(ftp: FTPService) {
        self.ftp = ftp

        let saved = UserDefaults.standard.string(forKey: "stabilizationLevel") ?? ""
        self.level = StabilizationLevel(rawValue: saved) ?? .medium
        self.cropZoom = UserDefaults.standard.double(forKey: "stabilizationCropZoom")
        self.panPriority = UserDefaults.standard.bool(forKey: "stabilizationPanPriority")
        self.imuManual = UserDefaults.standard.bool(forKey: "stabilizationImuManual")
        self.imuX = UserDefaults.standard.object(forKey: "stabilizationImuX") as? Double ?? 0
        self.imuY = UserDefaults.standard.object(forKey: "stabilizationImuY") as? Double ?? 0
        self.imuZ = UserDefaults.standard.object(forKey: "stabilizationImuZ") as? Double ?? 0

        // 引擎每次收完文件都会更新 lastProcessedFilePath（最终落盘路径）
        ftp.$lastProcessedFilePath
            .compactMap { $0 }
            .receive(on: RunLoop.main)
            .sink { [weak self] url in
                self?.ingest(url)
            }
            .store(in: &bag)

        // 传输中的进度提示
        ftp.$activeTransferName
            .receive(on: RunLoop.main)
            .sink { [weak self] name in
                guard let self else { return }
                if name.isEmpty {
                    self.incomingText = ""
                } else if let progress = self.ftp.activeTransferProgress {
                    self.incomingText = "正在接收 \(name) · \(Int(progress * 100))%"
                } else {
                    self.incomingText = "正在接收 \(name)"
                }
            }
            .store(in: &bag)

        Task { await reload() }
    }

    // MARK: - 归档

    func reload() async {
        let loaded = await Task.detached(priority: .userInitiated) {
            Archive.loadMedia()
        }.value
        items = loaded

        if currentID == nil || !loaded.contains(where: { $0.id == currentID }) {
            // 冷启动默认落在最新视频上（主界面以成片为主）；没有视频才退到最新素材
            currentID = loaded.first(where: { $0.isVideo })?.id ?? loaded.first?.id
        }
        if let current {
            await loadMedia(for: current.id)
            if current.isVideo {
                // 2026-12-19：冷启动不自动播放，先加载到暂停状态（首帧仍可见）；
                // 只有新收到的视频才自动播放（见 ingest / 防抖成片分支）
                player.load(current.url, autoplay: false)
            } else {
                player.load(nil)      // 静图不播
            }
        }
        prepareMissingThumbs()
    }

    func select(_ item: ReceivedItem) {
        currentID = item.id
        if item.isVideo {
            photoPreview = nil
            player.load(item.url)
        } else {
            photoPreview = nil
            player.load(nil)          // 静图不播
        }
        Task { await loadMedia(for: item.id) }
    }

    private func ingest(_ url: URL) {
        // 文件已被归档移走后的重复回调会在这里自然失效
        Task { @MainActor in
            let item = await Task.detached(priority: .userInitiated) {
                Archive.archive(url)
            }.value

            guard let item else { return }

            items.insert(item, at: 0)
            if items.count > 60 { items.removeLast(items.count - 60) }

            if item.isVideo {
                await loadMedia(for: item.id)
                if isProcessing {
                    // 防抖进行中：只插到列表最前，不抢预览位，免得画面在两条素材之间来回跳
                    if currentID == nil {
                        currentID = item.id
                        player.load(item.url)
                    }
                } else {
                    currentID = item.id
                    player.load(item.url)
                }
                showToast("已收到 \(item.name) · \(item.sizeText)")
            } else {
                // 2026-12-19：新到的照片也自动显示到预览位（原来是「预览位空着才顶上」）。
                // 防抖处理中仍保持旧规则，避免处理画面被新照片顶掉。
                let canTakePreview = !isProcessing || currentID == nil
                if canTakePreview {
                    currentID = item.id
                    photoPreview = nil
                    player.load(nil)          // 静图不播
                }
                if currentID == item.id {
                    await loadMedia(for: item.id)
                }
                showToast("已收到 \(item.name) · \(item.formatLabel) · \(item.sizeText)")
                prepareMissingThumbs()
            }
        }
    }

    func loadMedia(for id: String) async {
        guard let item = items.first(where: { $0.id == id }) else { return }
        let url = item.url

        if item.isVideo {
            guard item.media == nil else { return }
            let info = await Archive.mediaInfo(for: url)
            if let i = items.firstIndex(where: { $0.id == id }) {
                items[i].media = info
            }
            return
        }

        let needInfo = item.photo == nil
        let result = await Task.detached(priority: .userInitiated) { () -> (PhotoInfo?, UIImage?) in
            (needInfo ? Archive.photoInfo(for: url) : nil, Archive.previewImage(for: url))
        }.value

        if let i = items.firstIndex(where: { $0.id == id }) {
            if let info = result.0 { items[i].photo = info }
        }
        if currentID == id { photoPreview = result.1 }
    }

    /// 缩略图缺失的照片/RAW，后台逐个补，补好一条刷新一条
    private func prepareMissingThumbs() {
        // 照片补缩略图；视频缺封面（缓存被系统回收或旧版没抽过）时补抽首帧
        let pending = items.filter { $0.coverURL == nil }
        guard !pending.isEmpty else { return }
        thumbTask?.cancel()
        thumbTask = Task { [weak self] in
            for item in pending {
                if Task.isCancelled { return }
                let url = await Task.detached(priority: .utility) {
                    item.isVideo ? Archive.ensureCover(for: item.url) : Archive.ensureThumb(for: item.url)
                }.value
                guard let url else { continue }
                guard let self else { return }
                if let i = self.items.firstIndex(where: { $0.id == item.id }) {
                    self.items[i].coverURL = url
                }
            }
        }
    }

    // MARK: - 防抖（gyroflow_core 真机引擎，逐帧处理出成片）

    /// 档位 → 引擎 level（1=低 2=中 3=高 4=超高）
    private var engineLevelIndex: Int {
        switch level {
        case .off: return 0
        case .low: return 1
        case .medium: return 2
        case .high: return 3
        case .ultra: return 4
        }
    }

    /// 用当前档位/裁切/摇镜/IMU 参数重跑一遍防抖。忙时入队，先进先出。
    func reprocess() {
        guard let current else { return }
        guard current.isVideo else {
            showToast("照片不需要防抖，只有视频会进 Gyroflow")
            return
        }
        guard !current.isStabilized else {
            showToast("这已经是防抖成片，请选择原片重新处理")
            return
        }
        guard level.isOn else {
            showToast("防抖已「关」，先在上方选一档再处理")
            return
        }

        let p = stabilizationParams
        let job = StabilizeJob(source: current.url,
                               name: current.name,
                               levelTitle: level.title,
                               settings: VideoStabilizer.Settings(
                                   level: engineLevelIndex,
                                   cropZoom: p.cropZoom,
                                   panPriority: p.panPriority,
                                   imuManual: p.imuManual,
                                   imuX: p.imuX,
                                   imuY: p.imuY,
                                   imuZ: p.imuZ))

        // 正在处理，或前面已经有排队 → 不打断，按先来后到往后排
        if isProcessing || !pendingJobs.isEmpty {
            if pendingJobs.contains(where: { $0.source == job.source }) {
                showToast("这条已经在排队了")
                return
            }
            guard pendingJobs.count < 8 else {
                showToast("队列已满（8 条），先等前面几条处理完")
                return
            }
            pendingJobs.append(job)
            queueCount = pendingJobs.count
            showToast("已排队：\(job.name)（前面还有 \(pendingJobs.count) 条）")
            return
        }

        start(job, announce: true)
    }

    /// 真正开跑一条任务；结束时自动接上队首
    private func start(_ job: StabilizeJob, announce: Bool) {
        isProcessing = true
        processingProgress = 0
        if announce {
            let tail = pendingJobs.isEmpty ? "" : "（队列还有 \(pendingJobs.count) 条）"
            showToast("开始按「\(job.levelTitle)」档处理 \(job.name)\(tail)")
        }

        Task { [weak self] in
            var failure: String?
            var archived: ReceivedItem?
            do {
                let output = try await Task.detached(priority: .userInitiated) {
                    try VideoStabilizer.stabilize(source: job.source,
                                                  settings: job.settings,
                                                  progress: { [weak self] value in
                        Task { @MainActor in self?.processingProgress = value }
                    },
                                                  isCancelled: { Task.isCancelled })
                }.value

                archived = await Task.detached(priority: .userInitiated) {
                    Archive.archive(output)
                }.value
            } catch {
                print("❌ [防抖] 失败: \(error.localizedDescription)")
                failure = error.localizedDescription
            }

            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isProcessing = false
                self.processingProgress = nil

                let next = self.pendingJobs.first
                if let item = archived {
                    // 重跑防抖会覆盖同名文件，旧条目（同 path）必须先移除，否则列表里出现重复 id
                    self.items.removeAll { $0.id == item.id }
                    self.items.insert(item, at: 0)
                    if self.items.count > 60 { self.items.removeLast(self.items.count - 60) }
                    self.select(item)
                    if let next {
                        self.showToast("已生成 \(item.name) · 接着处理 \(next.name)")
                    } else {
                        self.showToast("已生成防抖版 \(item.name) · \(item.sizeText)")
                    }
                } else if let failure {
                    self.showToast(failure)
                } else {
                    self.showToast("防抖完成，但归档失败")
                }

                self.pumpQueue()
            }
        }
    }

    /// 取出队首继续处理（调用前 isProcessing 必须已复位）
    private func pumpQueue() {
        queueCount = pendingJobs.count
        guard !isProcessing, !pendingJobs.isEmpty else { return }
        let next = pendingJobs.removeFirst()
        queueCount = pendingJobs.count
        start(next, announce: true)
    }

    // MARK: - 提示

    // MARK: - 预览旋转

    /// 预览画面旋转角度（0/90/180/270），持久化：退出重进仍保持
    @Published var previewRotation: Int = UserDefaults.standard.integer(forKey: "preview.rotationDegrees")

    /// 每次顺时针转 90°，转四次回到原方向
    func rotatePreview() {
        previewRotation = ((previewRotation % 360) + 90) % 360
        UserDefaults.standard.set(previewRotation, forKey: "preview.rotationDegrees")
        showToast("预览旋转 \(previewRotation)°")
    }

    func showToast(_ text: String) {
        toast = text
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run { self?.toast = nil }
        }
    }

    /// 2026-12-19：清理按钮改为只清「失效的封面缓存」——
    /// 按日期子目录整体比对，素材目录已删除的才清缓存，不再动手删用户的照片/视频。
    func clearCache() {
        let removed = Archive.pruneOrphanCaches()
        Task { await reload() }
        if removed > 0 {
            showToast("已清理 \(removed) 个失效封面缓存")
        } else {
            showToast("封面缓存均有效，无需清理")
        }
    }
}
// PlayerController.swift
// 只负责播放：加载、循环、播放/暂停、进度。

import AVFoundation
import Combine

@MainActor
final class PlayerController: ObservableObject {
    let player = AVPlayer()

    @Published private(set) var isPlaying = false
    /// 静音状态：持久化在 UserDefaults，重启 App 后保持
    @Published private(set) var isMuted = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var loadedURL: URL?

    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    /// 2026-12-19：播放状态改为跟随 AVPlayer 的真实状态（timeControlStatus），
    /// 不再靠手写标记，避免按钮图标与实际播放/暂停不同步
    private var statusObservation: NSKeyValueObservation?

    init() {
        player.actionAtItemEnd = .none
        isMuted = UserDefaults.standard.bool(forKey: Self.muteKey)
        player.isMuted = isMuted

        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 10),
            queue: .main
        ) { [weak self] time in
            guard let self else { return }
            let seconds = time.seconds.isFinite ? time.seconds : 0
            self.currentTime = seconds
            let total = self.duration
            self.progress = total > 0 ? min(max(seconds / total, 0), 1) : 0
        }

        statusObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
            // 缓冲等待也算「正在播」，只有真正 paused 才显示三角
            let playing = player.timeControlStatus != .paused
            Task { @MainActor [weak self] in
                guard let self, self.isPlaying != playing else { return }
                self.isPlaying = playing
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self, let item = note.object as? AVPlayerItem, item === self.player.currentItem else { return }
            self.player.seek(to: .zero)
            self.player.play()
        }
    }

    func load(_ url: URL?, autoplay: Bool = true) {
        guard let url else {
            player.pause()
            player.replaceCurrentItem(with: nil)
            loadedURL = nil
            progress = 0
            currentTime = 0
            duration = 0
            return
        }
        guard loadedURL != url else {
            if autoplay { play() }
            return
        }

        let item = AVPlayerItem(url: url)
        player.replaceCurrentItem(with: item)
        loadedURL = url
        progress = 0
        currentTime = 0
        duration = 0

        Task { [weak self] in
            if let loaded = try? await item.asset.load(.duration) {
                let seconds = loaded.seconds
                if seconds.isFinite { self?.duration = seconds }
            }
        }

        if autoplay { play() }
    }

    func play() {
        guard player.currentItem != nil else { return }
        player.play()          // isPlaying 由 timeControlStatus 观察同步
    }

    func pause() {
        player.pause()         // isPlaying 由 timeControlStatus 观察同步
    }

    func toggle() {
        isPlaying ? pause() : play()
    }

    /// 静音 / 取消静音，并记住选择
    func toggleMute() {
        isMuted.toggle()
        player.isMuted = isMuted
        UserDefaults.standard.set(isMuted, forKey: Self.muteKey)
    }

    private static let muteKey = "player.isMuted"

    func seek(toFraction fraction: Double) {
        guard duration > 0 else { return }
        let target = CMTime(seconds: fraction * duration, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        progress = fraction
    }
}
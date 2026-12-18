// PlayerController.swift
// 只负责播放：加载、循环、播放/暂停、进度。

import AVFoundation
import Combine

@MainActor
final class PlayerController: ObservableObject {
    let player = AVPlayer()

    @Published private(set) var isPlaying = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var loadedURL: URL?

    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?

    init() {
        player.actionAtItemEnd = .none
        player.isMuted = false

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

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self, let item = note.object as? AVPlayerItem, item === self.player.currentItem else { return }
            self.player.seek(to: .zero)
            self.player.play()
            self.isPlaying = true
        }
    }

    func load(_ url: URL?, autoplay: Bool = true) {
        guard let url else {
            player.pause()
            player.replaceCurrentItem(with: nil)
            loadedURL = nil
            isPlaying = false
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
        player.play()
        isPlaying = true
    }

    func pause() {
        player.pause()
        isPlaying = false
    }

    func toggle() {
        isPlaying ? pause() : play()
    }

    func seek(toFraction fraction: Double) {
        guard duration > 0 else { return }
        let target = CMTime(seconds: fraction * duration, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        progress = fraction
    }
}
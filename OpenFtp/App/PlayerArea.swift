// PlayerArea.swift
// 播放区：画面（aspect fit，永不裁切）+ 画面左上无底信息文字 + 底部极简控件。

import SwiftUI
import AVFoundation

// MARK: - 画面承载

struct VideoSurface: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.playerLayer.videoGravity = .resizeAspect
        view.playerLayer.player = player
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: PlayerLayerView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
    }
}

final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

// MARK: - 可旋转画面

/// 把内容按 90° 递增旋转显示：90/270 时先用对调长宽的框排版，
/// 再旋转放回容器，保证画面等比铺满、不被裁切。
struct RotatableSurface<Content: View>: View {
    let degrees: Int
    @ViewBuilder var content: Content

    var body: some View {
        if degrees % 360 == 0 {
            content
        } else {
            GeometryReader { geo in
                let swapped = degrees % 180 != 0
                let box = swapped
                    ? CGSize(width: geo.size.height, height: geo.size.width)
                    : geo.size
                content
                    .frame(width: box.width, height: box.height)
                    .rotationEffect(.degrees(Double(degrees)))
                    .frame(width: geo.size.width, height: geo.size.height)
            }
        }
    }
}

// MARK: - 播放区

struct PlayerArea: View {
    @EnvironmentObject private var app: AppState
    /// 2026-12-19：PlayerController 是独立的 ObservableObject，
    /// 必须单独观察，否则播放/暂停、进度、时间都不会刷新界面
    @EnvironmentObject private var player: PlayerController
    @State private var dragFraction: Double? = nil

    // 2026-12-18：横竖屏切换钮已移到标题行「抖音」左边，播放区不再带全屏/旋转钮
    /// 横屏：控件叠加在画面上，画面占满整个卡片
    var overlayControls: Bool = false
    var cornerRadius: CGFloat = Theme.playerRadius

    private var item: ReceivedItem? { app.current }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color.black)

            if let item, item.isVideo {
                RotatableSurface(degrees: app.previewRotation) {
                    VideoSurface(player: player.player)
                }
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))

                infoOverlay(item)
                if overlayControls {
                    compactControls
                } else {
                    // 竖屏：预览右上角「静音」+「重新处理」两枚圆形纯图标（横屏右栏另有防抖入口）
                    topRightButtons
                    bottomControls
                }
            } else if let item {
                photoSurface(item)
            } else if app.incomingText.isEmpty {
                emptyState
            }

            if !app.incomingText.isEmpty {
                receivingOverlay
            }

            if app.isProcessing {
                processingOverlay
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(Theme.cardStroke, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .onTapGesture(count: 2) {
            if item?.isVideo == true { player.toggle() }
        }
    }

    // MARK: 预览右上角按钮组：静音 + 重新处理（竖屏）

    private var topRightButtons: some View {
        HStack(spacing: 8) {
            rotateButton
            muteButton
            quickReprocessButton
        }
        .padding(.trailing, 10)
        .padding(.top, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    }

    /// 预览旋转：点一次顺时针 90°，四个方向循环（竖拍素材想横着看时用）
    private var rotateButton: some View {
        Button {
            app.rotatePreview()
        } label: {
            Image(systemName: "rotate.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.95))
                .frame(width: 32, height: 32)
                .background(Circle().fill(Color.black.opacity(0.45)))
                .overlay(Circle().stroke(Color.white.opacity(app.previewRotation == 0 ? 0.22 : 0.5), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("旋转预览画面")
    }

    /// 静音开关：状态持久化在 UserDefaults，重启后保持
    private var muteButton: some View {
        Button {
            player.toggleMute()
        } label: {
            Image(systemName: player.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.95))
                .frame(width: 32, height: 32)
                .background(Circle().fill(Color.black.opacity(0.45)))
                .overlay(Circle().stroke(Color.white.opacity(0.22), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(player.isMuted ? "取消静音" : "静音")
    }

    private var quickReprocessButton: some View {
        Button {
            app.reprocess()
        } label: {
            // 自绘防抖图标（GflowMark）：抖动波形被压平，模板渲染跟随前景色
            Image("GflowMark")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 18, height: 18)
                .foregroundStyle(app.canReprocess ? Color.white.opacity(0.95) : Color.white.opacity(0.35))
                .frame(width: 32, height: 32)
                .background(Circle().fill(Color.black.opacity(0.45)))
                .overlay(Circle().stroke(Color.white.opacity(app.canReprocess ? 0.22 : 0.10), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(!app.canReprocess)
        .accessibilityLabel(app.current?.isStabilized == true ? "已是防抖成片，选原片重跑" : "重新处理当前视频")
    }

    // MARK: 画面上的信息文字（无底、仅投影）

    private func infoOverlay(_ item: ReceivedItem) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.media?.line1 ?? "读取中…")
            Text(item.media?.line2 ?? item.sizeText)
        }
        .font(.system(size: 11, weight: .medium).monospacedDigit())
        .foregroundStyle(Color.white.opacity(0.82))
        .shadow(color: .black.opacity(0.55), radius: 3, x: 0, y: 1)
        .padding(.leading, 12)
        .padding(.top, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    // MARK: 照片（静图）：等比显示，不裁切、不给播放控件

    private func photoSurface(_ item: ReceivedItem) -> some View {
        ZStack {
            if let image = app.photoPreview {
                RotatableSurface(degrees: app.previewRotation) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                }
            } else {
                ProgressView()
                    .tint(.white.opacity(0.5))
            }

            photoInfoOverlay(item)
        }
    }

    private func photoInfoOverlay(_ item: ReceivedItem) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.photoLine1)
            Text(item.photoLine2)
            if item.isRAW {
                Text("RAW 内嵌预览 · 机内色彩未套用")
                    .foregroundStyle(Color.white.opacity(0.55))
            }
        }
        .font(.system(size: 11, weight: .medium).monospacedDigit())
        .foregroundStyle(Color.white.opacity(0.82))
        .shadow(color: .black.opacity(0.55), radius: 3, x: 0, y: 1)
        .padding(.leading, 12)
        .padding(.top, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    // MARK: 叠加式底部控件（横屏）

    private var compactControls: some View {
        VStack {
            Spacer()
            HStack(spacing: 8) {
                Button {
                    player.toggle()
                } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.white.opacity(0.16)))
                }
                .buttonStyle(.plain)

                Text(timeText(player.currentTime))
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.75))
                    .frame(width: 32, alignment: .leading)

                progressBar
                    .frame(height: 18)

                Text("\(Int((dragFraction ?? player.progress) * 100))%")
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.75))
                    .frame(width: 30, alignment: .trailing)
            }
            .padding(.horizontal, 12)
            .padding(.top, 16)
            .padding(.bottom, 22)
            .background(
                LinearGradient(
                    colors: [Color.black.opacity(0), Color.black.opacity(0.5)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        }
    }

    // MARK: 底部控件

    private var bottomControls: some View {
        VStack(spacing: 6) {
            Spacer()

            Button {
                player.toggle()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 46, height: 46)
                    .background(Circle().fill(Color.black.opacity(0.28)))
            }
            .buttonStyle(.plain)

            HStack(spacing: 10) {
                Text(timeText(player.currentTime))
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.7))
                    .frame(width: 34, alignment: .leading)

                progressBar

                Text("\(Int((dragFraction ?? player.progress) * 100))%")
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.7))
                    .frame(width: 32, alignment: .trailing)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
        }
    }

    private var progressBar: some View {
        GeometryReader { geo in
            let value = dragFraction ?? player.progress
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.22)).frame(height: 2)
                Capsule().fill(Theme.running).frame(width: max(2, geo.size.width * value), height: 2)
            }
            .frame(height: 2)
            .frame(maxHeight: .infinity, alignment: .center)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        let fraction = min(max(gesture.location.x / geo.size.width, 0), 1)
                        dragFraction = fraction
                    }
                    .onEnded { gesture in
                        let fraction = min(max(gesture.location.x / geo.size.width, 0), 1)
                        player.seek(toFraction: fraction)
                        dragFraction = nil
                    }
            )
        }
        .frame(height: 22)
    }

    // MARK: 空态 / 接收中 / 处理中

    private var emptyState: some View {
        VStack(spacing: 8) {
            Text("把相机原片用 FTP 传进来")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
            Text("视频和照片都会出现在这里")
                .font(.system(size: 12))
                .foregroundStyle(Theme.textTertiary)
            if let address = app.ftp.serverAddress, app.ftp.isRunning {
                Text("ftp://\(address)")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.running.opacity(0.85))
                    .padding(.top, 2)
            }
        }
    }

    private var receivingOverlay: some View {
        VStack {
            HStack(spacing: 6) {
                ProgressView().scaleEffect(0.6).tint(.white)
                Text(app.incomingText)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.85))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color.black.opacity(0.55)))
            .padding(.top, 44)

            Spacer()
        }
    }

    private var processingOverlay: some View {
        ZStack {
            Color.black.opacity(0.55)
            VStack(spacing: 10) {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(Theme.running)
                    .scaleEffect(1.3)
                Text(progressText)
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.9))
            }
        }
    }

    /// 进度文案；队列里还有活时补一句「队列 N」
    private var progressText: String {
        let base = app.processingProgress.map { "防抖处理中 \(Int($0 * 100))%" } ?? "防抖处理中…"
        return app.queueCount > 0 ? base + " · 队列 \(app.queueCount)" : base
    }

    private func timeText(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let total = Int(seconds)
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
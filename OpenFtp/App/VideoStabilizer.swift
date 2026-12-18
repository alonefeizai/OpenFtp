import Foundation
import AVFoundation
import CoreVideo
import Accelerate

/// 逐帧防抖（gyroflow_core 真机引擎）
///
/// 链路：AVAssetReader 解 BGRA → `GyroflowEngine.processFrame` 逐帧防抖 → AVAssetWriter 重编码 H.264，
/// 音频走直通复制（不解码不重编）。产物写临时目录，由调用方交给 `Archive.archive(_:)` 归档。
///
/// ⚠️ 方向（旋转 / 补 180° / IMU）的定稿规则见工程根 `防抖方向规则.md`，改这段前必须先读。
///
/// 参数映射沿用 LutFtp 实测值（2026-11），不要随手改：
/// - 档位 1~4 → `set_level`
/// - 摇镜优先 → smoothness 降 0.15（下限 0.3）+ adaptive zoom 窗口收窄 2s
/// - 裁切系数 → `set_max_zoom(crop * 100)`
/// - IMU 手动修正 → `set_imu_rotation` 且 set_level 后关闭 horizon_lock（set_level 会把 hl 重设回 95%）
enum VideoStabilizer {

    /// 统计口径：低/中/高/超高的默认 smoothness 与 adaptive zoom 窗口（索引即档位）
    private static let smoothDefaults: [Double] = [0, 0.55, 0.70, 0.85, 0.95]
    private static let zoomDefaults: [Double] = [0, 2.5, 3.5, 5.0, 6.5]

    struct Settings {
        /// 1=低 2=中 3=高 4=超高（0 不应传入）
        var level: Int
        /// 裁切系数 1.2~2.0
        var cropZoom: Double
        /// 摇镜优先：降低平滑延迟
        var panPriority: Bool
        /// 手动 IMU 修正开关：开启后三轴值覆盖机型自动分支
        var imuManual: Bool
        /// 绕X（俯仰轴）
        var imuX: Double
        /// 绕Y
        var imuY: Double
        /// 绕Z（光轴）
        var imuZ: Double
    }

    enum Failure: LocalizedError {
        case noVideoTrack
        case engineCreate
        case loadFailed(String)
        case noGyroData
        case reader(String)
        case writer(String)
        case cancelled

        var errorDescription: String? {
            switch self {
            case .noVideoTrack: return "这条文件里没有视频轨"
            case .engineCreate: return "防抖引擎创建失败"
            case .loadFailed(let m): return "防抖引擎载入失败：\(m)"
            case .noGyroData: return "该视频没有陀螺仪数据，无法防抖"
            case .reader(let m): return "解码失败：\(m)"
            case .writer(let m): return "编码失败：\(m)"
            case .cancelled: return "已取消"
            }
        }
    }

    /// 处理一条视频。同步阻塞，请在后台线程调用。
    /// - Parameters:
    ///   - progress: 0~1 帧进度，可能在任意线程回调
    ///   - isCancelled: 每帧检查一次，返回 true 立即中止并删除半成品
    static func stabilize(source: URL,
                          settings: Settings,
                          progress: (Double) -> Void,
                          isCancelled: () -> Bool = { false }) throws -> URL {

        let asset = AVURLAsset(url: source, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let videoTrack = asset.tracks(withMediaType: .video).first else {
            throw Failure.noVideoTrack
        }

        let natural = videoTrack.naturalSize
        let width = Int(natural.width.rounded())
        let height = Int(natural.height.rounded())
        guard width > 0, height > 0, width % 2 == 0, height % 2 == 0 else {
            throw Failure.reader("视频尺寸异常 \(Int(natural.width))x\(Int(natural.height))")
        }

        let duration = CMTimeGetSeconds(asset.duration)
        guard duration.isFinite, duration > 0 else { throw Failure.reader("时长无效") }
        let fps = Double(videoTrack.nominalFrameRate > 0 ? videoTrack.nominalFrameRate : 30)
        let frameCount = max(1, Int(duration * fps))

        // ── 引擎 ──
        guard let engine = GyroflowEngine() else { throw Failure.engineCreate }
        let hasMotion: Bool
        do {
            hasMotion = try engine.loadVideo(url: source,
                                             durationSeconds: duration,
                                             fps: fps,
                                             frameCount: frameCount,
                                             pixelWidth: width,
                                             pixelHeight: height)
        } catch {
            throw Failure.loadFailed(error.localizedDescription)
        }
        guard hasMotion else { throw Failure.noGyroData }

        // 方向：竖拍素材像素是横的、靠 metadata 转 90/270。必须让 gyroflow 自己转像素
        // （set_video_rotation 后 output_size 自动宽高互换，见 lib.rs process_frame），
        // 否则输出画面会整体躺倒。旋转之后写入器不再需要 transform。
        let rotation = Int((atan2(videoTrack.preferredTransform.b,
                                  videoTrack.preferredTransform.a) * 180 / .pi).rounded())
        let normalizedRotation = ((rotation % 360) + 360) % 360
        let swapped = normalizedRotation == 90 || normalizedRotation == 270
        if normalizedRotation != 0 {
            engine.setVideoRotation(Double(normalizedRotation))
        }
        let outWidth = swapped ? height : width
        let outHeight = swapped ? width : height

        // 方向补正（照抄 LutFtp 已验证结论）：只要引擎做了 90/270 的 video_rotation 输出，
// 画面相对 AVFoundation 期望方向就差 180°，必须整幅再转 180°。
// - A7C2（rotation=90，无 IMU 修正）：实测倒立，补 180 后正确（近垂直边缘偏差 0.8°）
// - FX30 / A7M5（rotation=270，带索尼竖拍 IMU 修正）：实测同样倒立，补 180 后正确
// 实现用 vImage 双镜像（硬件路径，1080p 单帧约 2ms），像素级生效，不依赖播放器读旋转元数据。
let needsHalfTurn = swapped

        let lv = GyroflowEngine.Level(rawValue: settings.level) ?? .medium

        // ── IMU 方向修正（沿用 LutFtp 数据实验结论，勿随意改）──
        // 索尼竖拍 270°（A7M5 / FX30）IMU Orientation 与 A7C2 不同，gyroflow "yxz" 归一化后
        // 重力被误映射进 pitch 轴，姿态接近 ±180° 边界，horizon_lock 按错误基准拉平 →
        // 输出「头朝下 + 约 20° 倾斜」。绕 X -90° 修正（FFI 的 yaw 参数）+ set_level 后关掉
        // horizon_lock 才能恢复水平（LutFtp E25/E29/E31 实验：只改 imu 不关 hl 仍会歪）。
        let camera = engine.cameraModel
        let sonyPortraitFix = normalizedRotation == 270
            && (camera.contains("ILCE-7M5") || camera.contains("ILME-FX30"))
        let manualActive = settings.imuManual
            && (settings.imuX != 0 || settings.imuY != 0 || settings.imuZ != 0)

        if manualActive {
            // 手动三轴：LutFtp 的语义是「绕X → FFI yaw 参数、绕Y → pitch、绕Z → roll」
            engine.setImuRotation(pitch: settings.imuY, roll: settings.imuZ, yaw: settings.imuX)
        } else if sonyPortraitFix {
            engine.setImuRotation(pitch: 0, roll: 0, yaw: -90)
        }

        engine.setLevel(lv, videoSpeed: 1.0)

        // set_level 内部会无条件把 horizon_lock 重设回 95%，必须在它之后覆盖为 0
        if manualActive || sonyPortraitFix {
            engine.setHorizonLock(0)
        }
        print("🔄 [防抖] IMU: manual=\(settings.imuManual) active=\(manualActive) sonyFix=\(sonyPortraitFix) 轴=(x\(settings.imuX) y\(settings.imuY) z\(settings.imuZ))")

        if settings.panPriority {
            let base = smoothDefaults[min(max(settings.level, 1), 4)]
            let window = zoomDefaults[min(max(settings.level, 1), 4)]
            engine.setSmoothing(max(0.3, base - 0.15))
            engine.setAdaptiveZoom(max(1.0, window - 2.0))
        }

        engine.setMaxZoom(min(2.0, max(1.2, settings.cropZoom)) * 100)

        // ── 读写器 ──
        let reader: AVAssetReader
        do { reader = try AVAssetReader(asset: asset) } catch { throw Failure.reader(error.localizedDescription) }

        let videoOutput = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput) else { throw Failure.reader("无法添加视频输出") }
        reader.add(videoOutput)

        let audioTrack = asset.tracks(withMediaType: .audio).first
        var audioOutput: AVAssetReaderTrackOutput?
        if let audioTrack {
            // 音频写入端要做 AAC 转码，解码端必须先解成 PCM，否则
            // appendSampleBuffer 会抛 "Input buffer must be in an uncompressed format"
            let out = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ])
            if reader.canAdd(out) {
                reader.add(out)
                audioOutput = out
            } else {
                print("⚠️ [防抖] 音频轨无法加入解码器，产物将无声音")
            }
        }

        // 码率不低于原片，最多 40Mbps，避免二次压烂
        let sourceBytes = (try? FileManager.default.attributesOfItem(atPath: source.path)[.size] as? Int64) ?? 0
        let sourceBitrate = Double(sourceBytes) * 8 / duration
        let bitrate = Int(min(40_000_000, max(6_000_000, sourceBitrate)))

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenFtpStab", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        // 产物名沿用原片名 + 「-防抖」，归档后用户一眼能对上
        let outURL = tmpDir.appendingPathComponent("\(source.deletingPathExtension().lastPathComponent)-防抖.mp4")
        try? FileManager.default.removeItem(at: outURL)

        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: outURL, fileType: .mp4)
        } catch {
            throw Failure.writer(error.localizedDescription)
        }

        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: outWidth,
            AVVideoHeightKey: outHeight,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ]
        ])
        videoInput.expectsMediaDataInRealTime = false
        // 像素已由 gyroflow 转正（set_video_rotation），这里不再写方向元数据
        videoInput.transform = .identity
        guard writer.canAdd(videoInput) else { throw Failure.writer("无法添加视频输入") }
        writer.add(videoInput)

        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput,
                                                           sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: outWidth,
            kCVPixelBufferHeightKey as String: outHeight,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ])

        var audioInput: AVAssetWriterInput?
        if audioTrack != nil {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 192_000
            ])
            input.expectsMediaDataInRealTime = false
            if writer.canAdd(input) {
                writer.add(input)
                audioInput = input
            } else {
                print("⚠️ [防抖] 音频直通未加入写入器，产物将无声音")
            }
        }

        guard writer.startWriting() else {
            throw Failure.writer(writer.error?.localizedDescription ?? "启动写入失败")
        }
        writer.startSession(atSourceTime: .zero)
        print("🎬 [防抖] 开始：\(source.lastPathComponent) \(width)x\(height) \(Int(fps))fps \(String(format: "%.2f", duration))s 帧=\(frameCount) 旋转=\(normalizedRotation)° 输出=\(outWidth)x\(outHeight) 补180=\(needsHalfTurn) 机型=\(engine.cameraModel) IMU修正=\(manualActive ? "手动" : (sonyPortraitFix ? "索尼竖拍270-90°" : "无")) 音频=\(audioTrack != nil) 档=\(settings.level) 裁切=\(String(format: "%.1f", settings.cropZoom))x")
        guard reader.startReading() else {
            writer.cancelWriting()
            throw Failure.reader(reader.error?.localizedDescription ?? "启动解码失败")
        }
        guard let pool = adaptor.pixelBufferPool else {
            writer.cancelWriting()
            throw Failure.writer("像素缓冲池不可用")
        }

        var framesDone = 0
        var audioSamples = 0
        var idleSpins = 0
        var videoFinished = false
        var audioFinished = (audioInput == nil)

        while !(videoFinished && audioFinished) {
            if isCancelled() {
                reader.cancelReading()
                writer.cancelWriting()
                try? FileManager.default.removeItem(at: outURL)
                throw Failure.cancelled
            }

            var didWork = false

            if !videoFinished, videoInput.isReadyForMoreMediaData {
                if let sample = videoOutput.copyNextSampleBuffer() {
                    if let inputBuffer = CMSampleBufferGetImageBuffer(sample) {
                        var outputBuffer: CVPixelBuffer?
                        if CVPixelBufferPoolCreatePixelBuffer(nil, pool, &outputBuffer) == kCVReturnSuccess,
                           let outputBuffer {
                            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
                            let tsUs = Int64((CMTimeGetSeconds(pts) * 1_000_000).rounded())
                            _ = engine.processFrame(timestampUs: tsUs, input: inputBuffer, output: outputBuffer)
                            // 90° 档补 180°：引擎输出就地翻转后写入
                            if needsHalfTurn { _ = rotate180InPlace(outputBuffer) }
                            if !adaptor.append(outputBuffer, withPresentationTime: pts) {
                                writer.cancelWriting()
                                throw Failure.writer(writer.error?.localizedDescription ?? "写入帧失败")
                            }
                            framesDone += 1
                            if framesDone % 20 == 0 { print("🎬 [防抖] 进度 \(framesDone)/\(frameCount)") }
                            progress(min(1.0, Double(framesDone) / Double(frameCount)))
                        }
                    }
                    didWork = true
                } else {
                    videoFinished = true
                    videoInput.markAsFinished()
                    didWork = true
                }
            }

            if !audioFinished, let audioOutput, let audioInput, audioInput.isReadyForMoreMediaData {
                if let sample = audioOutput.copyNextSampleBuffer() {
                    audioSamples += 1
                    if !audioInput.append(sample) {
                        writer.cancelWriting()
                        throw Failure.writer(writer.error?.localizedDescription ?? "写入音频失败")
                    }
                } else {
                    audioFinished = true
                    audioInput.markAsFinished()
                }
                didWork = true
            }

            if !didWork {
                // 两个输入都在等下游（编码器背压），让出 CPU
                idleSpins += 1
                if writer.status == .failed {
                    reader.cancelReading()
                    try? FileManager.default.removeItem(at: outURL)
                    throw Failure.writer(writer.error?.localizedDescription ?? "写入器失败")
                }
                if idleSpins > 20_000 {
                    reader.cancelReading()
                    writer.cancelWriting()
                    try? FileManager.default.removeItem(at: outURL)
                    throw Failure.writer("编码器长时间无进展（帧 \(framesDone)/\(frameCount)，writer=\(writer.status.rawValue)）")
                }
                usleep(3_000)
            } else {
                idleSpins = 0
            }
        }

        // 注意：轨道读到末尾时 copyNextSampleBuffer 先返回 nil，status 可能仍停在 .reading，
        // 只有 .failed / .cancelled 才算真失败（早先按 != .completed 判断会误报「解码提前结束」）
        if reader.status == .failed || reader.status == .cancelled {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: outURL)
            throw Failure.reader(reader.error?.localizedDescription ?? "解码中断（\(reader.status.rawValue)）")
        }

        let sem = DispatchSemaphore(value: 0)
        writer.finishWriting { sem.signal() }
        sem.wait()

        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: outURL)
            throw Failure.writer(writer.error?.localizedDescription ?? "收尾失败（\(writer.status.rawValue)）")
        }

        progress(1.0)
        print("🎬 [防抖] 完成 \(source.lastPathComponent) → \(outURL.lastPathComponent) · 帧 \(framesDone)/\(frameCount) · 音频 \(audioSamples) 段 · \(engine.diagnosticsSummary())")
        return outURL
    }

    /// 整幅旋转 180°（BGRA）：水平 + 垂直镜像各一次（vImage 硬件路径，支持原地）。
    private static func rotate180InPlace(_ buffer: CVPixelBuffer) -> Bool {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return false }
        var vbuf = vImage_Buffer(data: base,
                                 height: vImagePixelCount(CVPixelBufferGetHeight(buffer)),
                                 width: vImagePixelCount(CVPixelBufferGetWidth(buffer)),
                                 rowBytes: CVPixelBufferGetBytesPerRow(buffer))
        let e1 = vImageHorizontalReflect_ARGB8888(&vbuf, &vbuf, vImage_Flags(kvImageNoFlags))
        let e2 = vImageVerticalReflect_ARGB8888(&vbuf, &vbuf, vImage_Flags(kvImageNoFlags))
        return e1 == kvImageNoError && e2 == kvImageNoError
    }
}
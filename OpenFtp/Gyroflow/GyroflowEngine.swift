import Foundation
import CoreVideo

/// 防抖引擎封装：包装 gyroflow_ffi 的 C ABI（GyroflowCore.xcframework）
/// 内部 StabilizationManager 使用 RwLock，实例可在任意队列调用；建议同一实例串行使用。
final class GyroflowEngine {

    /// 防抖级别（与「Lut版视频设置」的 关/低/中/高/超高 对应）
    enum Level: Int {
        case off = 0
        case low = 1
        case medium = 2
        case high = 3
        case ultra = 4
    }

    enum EngineError: Error, LocalizedError {
        case createFailed
        case loadFailed(Int32)
        var errorDescription: String? {
            switch self {
            case .createFailed: return "防抖引擎创建失败"
            case .loadFailed(let c): return "防抖引擎载入视频失败（错误码 \(c)）"
            }
        }
    }

    /// 引擎句柄。注意：gyroflow_bridge.h 中 GFEngine 为不透明结构体，
    /// Swift 的 Clang importer 将其指针导入为 OpaquePointer（不提供 GFEngine 具名类型）
    private let handle: OpaquePointer

    /// 防抖帧处理统计（诊断用；startRequest 在串行队列调用，无需加锁）
    private(set) var processedFrames = 0
    private(set) var failedFrames = 0

    /// 处理统计摘要（导出结束时打印，用于确认防抖真的在生效而非静默回退）
    func diagnosticsSummary() -> String {
        let rate = processedFrames > 0 ? Double(failedFrames) / Double(processedFrames) : 0
        return "processed=\(processedFrames) failed=\(failedFrames) failRate=\(String(format: "%.1f%%", rate * 100))"
    }

    init?() {
        guard let h = gf_engine_create() else { return nil }
        handle = h
    }

    deinit {
        gf_engine_destroy(handle)
    }

    /// 载入视频并解析内嵌陀螺仪元数据。
    /// - Returns: 视频是否含可用陀螺仪数据（false 时上层应跳过防抖）
    func loadVideo(url: URL, durationSeconds: Double, fps: Double, frameCount: Int,
                   pixelWidth: Int, pixelHeight: Int) throws -> Bool {
        var hasMotion: Int32 = 0
        let code = gf_engine_load_video(
            handle,
            url.path,
            durationSeconds * 1000.0,
            fps,
            Int32(frameCount),
            Int32(pixelWidth),
            Int32(pixelHeight),
            &hasMotion
        )
        guard code == 0 else { throw EngineError.loadFailed(code) }
        return hasMotion != 0
    }

    /// 设置防抖级别与变速倍率（level 为 .off 时不调用；videoSpeed 用于时间轴映射）
    func setLevel(_ level: Level, videoSpeed: Double) {
        guard level != .off else { return }
        gf_engine_set_level(handle, Int32(level.rawValue), videoSpeed)
    }

    /// 设置输出方向（0/90/180/270 度）：gyroflow 原生旋转输出像素并互换输出宽高，
    /// App 侧无需再做任何方向处理。应在 loadVideo 之后、setLevel 之前调用。
    func setVideoRotation(_ rotation: Double) {
        gf_engine_set_video_rotation(handle, rotation)
    }

    /// 读取相机型号（如 "ILCE-7M5"）：供上层做机型相关的 IMU 修正判断。
    /// 仅当 loadVideo 成功解析到机型时非空。
    var cameraModel: String {
        var buf = [CChar](repeating: 0, count: 128)
        let n = gf_engine_get_camera_model(handle, &buf, 128)
        guard n > 0 else { return "" }
        return String(cString: buf)
    }

    /// 设置防抖裁切放大上限（140=1.4x，200=2.0x）：手持抖动大时提高可吸收更多抖动。
    /// 应在 set_level 之后调用（覆盖默认 140）。
    func setMaxZoom(_ percent: Double) {
        gf_engine_set_max_zoom(handle, percent)
    }

    /// 设置/关闭地平线水平校正（0=关闭；0.95=95% 锁定）。
    /// A7M5 竖拍绕Z-90° 修正后姿态已水平，hl 与绕Z组合会把输出额外转 90°（图案实验 P8），
    /// 因此 A7M5 分支关闭；其他机型保持 set_level 默认。应在 setImuRotation 之后调用。
    func setAdaptiveZoom(_ window: Double) {
        gf_engine_set_adaptive_zoom(handle, window)
    }

    func setSmoothing(_ smoothness: Double) {
        gf_engine_set_smoothing(handle, smoothness)
    }

    func setHorizonLock(_ lockPercent: Double) {
        gf_engine_set_horizon_lock(handle, lockPercent)
    }

    /// 设置 IMU 旋转（pitch/roll/yaw，单位度）：同时旋转陀螺仪与加速计数据。
    /// 用途：A7M5 等机型 IMU Orientation="xyZ"（x 轴反号）时，gyroflow "yxz" 归一化后
    /// 竖拍重力被误映射进 pitch 轴，姿态误判「朝天」→ horizon_lock 拉错方向
    /// （头朝下 + 左右摆 30°）。竖拍270°素材 imu_rotation(0,-90,0)（绕纵向横轴 -90°，
    /// 实际等效把竖拍姿态从±180°边界搬离）可使 roll 恒定 ≈-92°（与 A7C2 的平滑性一致）。
    /// 2026-09-25 轨迹实验：acc_rotation(0,0,-90) 只修静态（roll 仍波动 ±20°，动态摆仍在），
    /// imu_rotation(0,-90,0) 修静态+动态（roll 恒定 ±1°，摆动消除）。
    /// 应在 loadVideo 之后、setLevel 之前调用；内部已 apply_transforms + 阻塞式重算。
    func setImuRotation(pitch: Double, roll: Double, yaw: Double) {
        gf_engine_set_imu_rotation(handle, pitch, roll, yaw)
    }

    /// 处理单帧：input → output（均为 BGRA、同尺寸）。
    /// timestampUs 为原始时间轴微秒（变速时由上层映射：compositionTime × speed）
    func processFrame(timestampUs: Int64, input: CVPixelBuffer, output: CVPixelBuffer) -> Bool {
        CVPixelBufferLockBaseAddress(input, .readOnly)
        CVPixelBufferLockBaseAddress(output, [])
        defer {
            CVPixelBufferUnlockBaseAddress(input, .readOnly)
            CVPixelBufferUnlockBaseAddress(output, [])
        }
        guard let inBase = CVPixelBufferGetBaseAddress(input),
              let outBase = CVPixelBufferGetBaseAddress(output) else { return false }

        let width = CVPixelBufferGetWidth(input)
        let height = CVPixelBufferGetHeight(input)
        let code = gf_engine_process_frame(
            handle,
            timestampUs,
            inBase.assumingMemoryBound(to: UInt8.self),
            Int32(CVPixelBufferGetBytesPerRow(input)),
            outBase.assumingMemoryBound(to: UInt8.self),
            Int32(CVPixelBufferGetBytesPerRow(output)),
            Int32(width),
            Int32(height)
        )
        processedFrames += 1
        if code != 0 { failedFrames += 1 }
        return code == 0
    }
}

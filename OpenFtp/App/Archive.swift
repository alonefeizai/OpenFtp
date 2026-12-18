// Archive.swift
// 落盘归档：视频 → 归档/YYYY-MM-DD_video/<原名> + 同名 .png 封面
//           照片/RAW → 归档/YYYY-MM-DD/<原名>，缩略图缓存在 归档/.thumbs/
//
// 照片预览口径（实测 ImageIO，2026-12-18）：
//   JPG 7008×4672  缩略图 640 → 109ms（必须从原图降采样，EXIF 内嵌只有 160px）
//   ARW 7008×4672  内嵌预览 2048 → 9–46ms（1080×1616，机内色彩），真解 RAW 要 426ms
//   HEIC           缩略图 640 → 5ms
// 所以：JPG/HEIF 走「从原图降采样」，RAW 走「内嵌预览」，不做真解 RAW。

import Foundation
import AVFoundation
import UIKit
import ImageIO

// MARK: - 视频媒体信息

struct MediaInfo: Hashable {
    var width: Int = 0
    var height: Int = 0
    var fps: Double = 0
    var duration: Double = 0
    var bitrate: Int = 0
    var codec: String = "—"

    var resolutionText: String { width > 0 ? "\(width)×\(height)" : "—" }
    var fpsText: String { fps > 0 ? String(format: "%.0f", fps) : "—" }

    var durationText: String {
        guard duration > 0 else { return "—" }
        let total = Int(duration.rounded())
        let m = total / 60, s = total % 60
        return String(format: "%02d:%02d", m, s)
    }

    var bitrateText: String {
        guard bitrate > 0 else { return "—" }
        if bitrate >= 1_000_000 { return String(format: "%.1f Mbps", Double(bitrate) / 1_000_000) }
        return "\(bitrate / 1000) kbps"
    }

    /// 画面左上第一行：分辨率 · 帧率
    var line1: String { "\(resolutionText) · \(fpsText) fps" }
    /// 画面左上第二行：时长 · 码率 · 编码
    var line2: String { "\(durationText) · \(bitrateText) · \(codec)" }
}

// MARK: - 照片信息

struct PhotoInfo: Hashable {
    var width: Int = 0
    var height: Int = 0
    var iso: Int = 0
    var fNumber: Double = 0
    var exposure: Double = 0
    var cameraModel: String = ""

    var resolutionText: String { width > 0 ? "\(width)×\(height)" : "—" }

    /// EXIF 摘要：ISO 100 · f/2.8 · 1/500s（缺项自动省略）
    var exifText: String {
        var parts: [String] = []
        if iso > 0 { parts.append("ISO \(iso)") }
        if fNumber > 0 {
            let v = fNumber
            parts.append(v == v.rounded() ? String(format: "f/%.0f", v) : String(format: "f/%.1f", v))
        }
        if exposure > 0 {
            if exposure >= 1 {
                parts.append(String(format: "%.0fs", exposure))
            } else {
                parts.append("1/\(Int((1 / exposure).rounded()))s")
            }
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - 一条已落盘素材

struct ReceivedItem: Identifiable, Hashable {
    let id: String
    let url: URL
    /// 视频＝封面 png；照片/RAW＝.thumbs 里的缩略图，尚未生成时为 nil
    var coverURL: URL?
    let isVideo: Bool
    let isRAW: Bool
    /// 展示用格式标签：MP4 / JPG / HEIF / RAW …
    let formatLabel: String
    let bytes: Int64
    let createdAt: Date
    var media: MediaInfo?
    var photo: PhotoInfo?

    var name: String { url.lastPathComponent }

    /// 是否为本 App 产出的防抖成片（后缀「-防抖」）。
    /// 这类文件不再作为防抖输入：像素已被重编码、方向已转正，也没有陀螺仪元数据。
    var isStabilized: Bool { url.lastPathComponent.contains("-防抖") }
    var sizeText: String {
        let mb = Double(bytes) / 1_048_576
        return mb >= 1024 ? String(format: "%.1f GB", mb / 1024) : String(format: "%.1f MB", mb)
    }

    /// 预览框左上第一行（照片）：像素 · 格式
    var photoLine1: String { "\(photo?.resolutionText ?? "读取中…") · \(formatLabel)" }
    /// 预览框左上第二行（照片）：大小 · EXIF
    var photoLine2: String {
        var parts = [sizeText]
        if let exif = photo?.exifText, !exif.isEmpty { parts.append(exif) }
        return parts.joined(separator: " · ")
    }
}

// MARK: - 归档仓库

enum Archive {
    static let videoExtensions: Set<String> = ["mp4", "mov", "m4v"]
    /// 系统能直接解的普通图片
    static let photoExtensions: Set<String> = [
        "jpg", "jpeg", "jpe", "png", "tif", "tiff", "heic", "heif", "hif", "avif", "webp", "bmp"
    ]
    /// 相机 RAW（只读内嵌预览，不做真解码）
    static let rawExtensions: Set<String> = [
        "arw", "srf", "sr2", "dng", "cr2", "cr3", "crw", "nef", "nrw", "raf", "orf",
        "rw2", "rwl", "pef", "srw", "x3f", "3fr", "fff", "iiq", "mrw", "mos"
    ]

    enum Kind { case video, photo, raw, other }

    static func kind(ofExtension ext: String) -> Kind {
        let e = ext.lowercased()
        if videoExtensions.contains(e) { return .video }
        if photoExtensions.contains(e) { return .photo }
        if rawExtensions.contains(e) { return .raw }
        return .other
    }

    static func formatLabel(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "jpg", "jpeg", "jpe": return "JPG"
        case "heic", "heif", "hif": return "HEIF"
        case "tif", "tiff": return "TIFF"
        default: return ext.uppercased()
        }
    }

    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    static var caches: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    }

    /// 素材根目录：直接就是 FTP 目录 Documents/FTP（2026-12-19 起）。
    /// 好处：FTP 客户端连上来看到的就是最终存储树，日期子目录也建在这里，
    /// 不再出现「传到 FTP 又被搬去 归档、客户端那边看着是空的」的割裂感。
    static var root: URL { documents.appendingPathComponent("FTP", isDirectory: true) }

    /// 旧版（1.0.0 build 5 及以前）的归档目录：仅只读兼容，不再写入、也不迁移老文件
    static var legacyRoot: URL { documents.appendingPathComponent("归档", isDirectory: true) }
    /// 封面/缩略图缓存根：App 私有的 Library/Caches（「文件」App 看不到，也不属于用户素材）。
    /// 系统在空间紧张时可能回收 Caches，丢了会自动重新生成。
    static var cacheRoot: URL { caches.appendingPathComponent("OpenFtpCovers", isDirectory: true) }
    /// 照片缩略图缓存：按素材的日期子目录镜像分桶，如 photo/2026-12-19/<hash>.jpg
    static var photoCacheRoot: URL { cacheRoot.appendingPathComponent("photo", isDirectory: true) }
    /// 视频封面缓存：同样按日期子目录镜像，如 video/2026-12-19_video/<原名>.jpg
    static var videoCacheRoot: URL { cacheRoot.appendingPathComponent("video", isDirectory: true) }

    /// 素材所在的日期子目录名（缓存按它镜像分桶，方便整目录一起清理）
    static func bucket(of file: URL) -> String {
        let name = file.deletingLastPathComponent().lastPathComponent
        return name.isEmpty ? "root" : name
    }

    static func dateString(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    // MARK: 归档

    /// 把 FTP 收到的文件搬进归档目录，并为视频生成封面。耗时操作，请在后台线程调用。
    static func archive(_ source: URL) -> ReceivedItem? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: source.path) else { return nil }

        let ext = source.pathExtension.lowercased()
        let kind = kind(ofExtension: ext)
        let isVideo = kind == .video
        let isRAW = kind == .raw
        let stamp = dateString()
        let folderName = isVideo ? "\(stamp)_video" : stamp
        let dir = root.appendingPathComponent(folderName, isDirectory: true)

        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            print("⚠️ 归档目录创建失败: \(error)")
            return nil
        }

        // 同名文件不覆盖，追加序号；但防抖成片（-防抖）视为同一素材的重跑结果，
        // 直接覆盖旧版（连同旧封面），避免每调一次参数就在归档里多出 -2/-3/-4。
        let isStabilized = source.lastPathComponent.contains("-防抖")
        var dest = dir.appendingPathComponent(source.lastPathComponent)
        if isStabilized {
            try? fm.removeItem(at: dest)
            try? fm.removeItem(at: dest.deletingPathExtension().appendingPathExtension("png"))
        } else {
            var index = 2
            while fm.fileExists(atPath: dest.path) {
                let base = source.deletingPathExtension().lastPathComponent
                dest = dir.appendingPathComponent("\(base)-\(index).\(ext)")
                index += 1
            }
        }

        do {
            try fm.moveItem(at: source, to: dest)
        } catch {
            print("⚠️ 归档移动失败: \(error)")
            return nil
        }

        let size = (try? fm.attributesOfItem(atPath: dest.path)[.size] as? Int64) ?? 0

        var cover: URL?
        if isVideo {
            cover = makeCover(for: dest)
        }

        return ReceivedItem(
            id: dest.path,
            url: dest,
            coverURL: cover,
            isVideo: isVideo,
            isRAW: isRAW,
            formatLabel: isRAW ? "RAW" : formatLabel(forExtension: ext),
            bytes: size,
            createdAt: Date(),
            media: nil,
            photo: nil
        )
    }

    /// 抽首帧当封面（720px 上限，PNG 与视频同名）
    static func makeCover(for video: URL) -> URL? {
        let asset = AVURLAsset(url: video)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 720, height: 720)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero

        let cover = videoCoverURL(for: video)
        try? FileManager.default.createDirectory(at: cover.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)

        let times = [CMTime(value: 0, timescale: 600), CMTime(value: 1, timescale: 30)]
        for time in times {
            if let cg = try? generator.copyCGImage(at: time, actualTime: nil),
               let data = UIImage(cgImage: cg).jpegData(compressionQuality: 0.85) {
                if (try? data.write(to: cover, options: .atomic)) != nil { return cover }
            }
        }
        return nil
    }

    /// 视频封面缓存路径（同名 jpg，落在 video/<日期子目录>/）
    static func videoCoverURL(for video: URL) -> URL {
        videoCacheRoot
            .appendingPathComponent(bucket(of: video), isDirectory: true)
            .appendingPathComponent(video.deletingPathExtension().lastPathComponent)
            .appendingPathExtension("jpg")
    }

    /// 确保视频封面存在（缺了就从首帧重抽）
    static func ensureCover(for video: URL) -> URL? {
        let dest = videoCoverURL(for: video)
        if FileManager.default.fileExists(atPath: dest.path) { return dest }
        return makeCover(for: video)
    }

    // MARK: 扫描

    /// 扫描归档目录，按时间倒序返回视频 + 照片 + RAW（最多 limit 条）
    static func loadMedia(limit: Int = 60) -> [ReceivedItem] {
        var result = scanItems(in: root)
        // 兼容旧数据：以前落在 Documents/归档 的素材仍能在列表里看到（不迁移、不新写）
        result += scanItems(in: legacyRoot)
        result.sort { $0.createdAt > $1.createdAt }
        return Array(result.prefix(limit))
    }

    /// 扫描某个根目录下的日期子目录，按素材类型收集条目（封面 PNG 会排除）
    private static func scanItems(in base: URL) -> [ReceivedItem] {
        let fm = FileManager.default
        guard let folders = try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil) else { return [] }

        var result: [ReceivedItem] = []
        for folder in folders where folder.hasDirectoryPath && !folder.lastPathComponent.hasPrefix(".") {
            guard let files = try? fm.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]
            ) else { continue }

            // 视频的同名封面 PNG 是 App 自己生成的缩略图，不是用户素材：
            // 扫列表时必须排除，否则「最近传输」里每个视频都会多出一条同名图片。
            var videoBaseNames = Set<String>()
            for f in files where kind(ofExtension: f.pathExtension) == .video {
                videoBaseNames.insert(f.deletingPathExtension().lastPathComponent.lowercased())
            }

            for file in files {
                let ext = file.pathExtension
                let kind = kind(ofExtension: ext)
                guard kind != .other else { continue }

                // 封面 PNG 跳过
                if (kind == .photo),
                   videoBaseNames.contains(file.deletingPathExtension().lastPathComponent.lowercased()) {
                    continue
                }

                let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])

                var cover: URL?
                if kind == .video {
                    let cached = videoCoverURL(for: file)
                    if fm.fileExists(atPath: cached.path) {
                        cover = cached
                    } else {
                        // 旧版把封面 png 放在视频旁边，仍沿用；清理时会顺带删掉
                        let legacyPNG = file.deletingPathExtension().appendingPathExtension("png")
                        cover = fm.fileExists(atPath: legacyPNG.path) ? legacyPNG : nil
                    }
                } else {
                    let thumb = thumbURL(for: file)
                    cover = fm.fileExists(atPath: thumb.path) ? thumb : nil
                }

                result.append(ReceivedItem(
                    id: file.path,
                    url: file,
                    coverURL: cover,
                    isVideo: kind == .video,
                    isRAW: kind == .raw,
                    formatLabel: kind == .raw ? "RAW" : formatLabel(forExtension: ext),
                    bytes: Int64(values?.fileSize ?? 0),
                    createdAt: values?.contentModificationDate ?? Date.distantPast,
                    media: nil,
                    photo: nil
                ))
            }
        }
        return result
    }

    // MARK: 缩略图

    /// 缩略图缓存路径（按源文件绝对路径做 djb2 hash，稳定可复现）
    static func thumbURL(for file: URL) -> URL {
        var hash: UInt32 = 5381
        for byte in file.path.utf8 { hash = (hash &* 33) ^ UInt32(byte) }
        return photoCacheRoot
            .appendingPathComponent(bucket(of: file), isDirectory: true)
            .appendingPathComponent(String(hash, radix: 16))
            .appendingPathExtension("jpg")
    }

    // MARK: 缓存清理

    /// 按日期子目录做「整桶」清理：素材目录（照片 `YYYY-MM-DD` / 视频 `YYYY-MM-DD_video`）
    /// 已经不存在时，把对应的缓存子目录整个删掉。
    /// 只比对目录是否存在，不逐张检查文件，速度快；单个文件被删留下的零散缓存不管。
    /// 返回被清掉的子目录数量。
    @discardableResult
    static func pruneOrphanCaches() -> Int {
        let fm = FileManager.default
        var removed = 0

        let mediaFolderExists: (String) -> Bool = { name in
            fm.fileExists(atPath: root.appendingPathComponent(name, isDirectory: true).path)
                || fm.fileExists(atPath: legacyRoot.appendingPathComponent(name, isDirectory: true).path)
        }

        for cacheBase in [photoCacheRoot, videoCacheRoot] {
            guard let buckets = try? fm.contentsOfDirectory(at: cacheBase, includingPropertiesForKeys: nil) else { continue }
            for bucketDir in buckets where bucketDir.hasDirectoryPath && !bucketDir.lastPathComponent.hasPrefix(".") {
                if mediaFolderExists(bucketDir.lastPathComponent) { continue }
                if (try? fm.removeItem(at: bucketDir)) != nil {
                    removed += 1
                    print("🧹 清理失效封面缓存: \(cacheBase.lastPathComponent)/\(bucketDir.lastPathComponent)")
                }
            }
        }

        // 旧版遗留：素材目录里的 .thumbs 缓存，以及视频旁的同名 png 封面
        for legacyThumbs in [root.appendingPathComponent(".thumbs"), legacyRoot.appendingPathComponent(".thumbs")] {
            if fm.fileExists(atPath: legacyThumbs.path) { try? fm.removeItem(at: legacyThumbs) }
        }
        for base in [root, legacyRoot] {
            guard let folders = try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil) else { continue }
            for folder in folders where folder.hasDirectoryPath && !folder.lastPathComponent.hasPrefix(".") {
                guard let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { continue }
                let videoNames = Set(files
                    .filter { kind(ofExtension: $0.pathExtension) == .video }
                    .map { $0.deletingPathExtension().lastPathComponent.lowercased() })
                guard !videoNames.isEmpty else { continue }
                for f in files where f.pathExtension.lowercased() == "png"
                    && videoNames.contains(f.deletingPathExtension().lastPathComponent.lowercased()) {
                    try? fm.removeItem(at: f)
                }
            }
        }

        return removed
    }

    /// 确保照片缩略图存在，返回缓存路径。耗时操作，请在后台线程调用。
    static func ensureThumb(for file: URL) -> URL? {
        let fm = FileManager.default
        let dest = thumbURL(for: file)
        if fm.fileExists(atPath: dest.path) { return dest }

        let kind = kind(ofExtension: file.pathExtension)
        guard kind == .photo || kind == .raw else { return nil }
        guard let cg = thumbnailCGImage(for: file, maxPixel: 640) else { return nil }

        do {
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            print("⚠️ 缩略图目录创建失败: \(error)")
            return nil
        }
        guard let data = UIImage(cgImage: cg).jpegData(compressionQuality: 0.82) else { return nil }
        do {
            try data.write(to: dest, options: .atomic)
            return dest
        } catch {
            print("⚠️ 缩略图写入失败: \(error)")
            return nil
        }
    }

    /// 预览框用的大图：最长边 2048；RAW 取内嵌预览（机内色彩，不解 RAW）
    static func previewImage(for file: URL) -> UIImage? {
        guard let cg = thumbnailCGImage(for: file, maxPixel: 2048) else { return nil }
        return UIImage(cgImage: cg)
    }

    /// 统一降采样入口：RAW 优先内嵌预览，其它格式从原图降采样
    private static func thumbnailCGImage(for file: URL, maxPixel: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(
            file as CFURL,
            [kCGImageSourceShouldCache: false] as CFDictionary
        ) else { return nil }

        let isRAW = kind(ofExtension: file.pathExtension) == .raw

        func make(preferEmbedded: Bool) -> CGImage? {
            var opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel
            ]
            if preferEmbedded {
                opts[kCGImageSourceCreateThumbnailFromImageIfAbsent] = true
            } else {
                opts[kCGImageSourceCreateThumbnailFromImageAlways] = true
            }
            return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
        }

        if isRAW {
            return make(preferEmbedded: true) ?? make(preferEmbedded: false)
        }
        return make(preferEmbedded: false) ?? make(preferEmbedded: true)
    }

    // MARK: 读信息

    /// 读取视频媒体信息
    static func mediaInfo(for url: URL) async -> MediaInfo {
        let asset = AVURLAsset(url: url)
        var info = MediaInfo()

        if let duration = try? await asset.load(.duration) {
            info.duration = duration.seconds.isFinite ? duration.seconds : 0
        }

        if let track = try? await asset.loadTracks(withMediaType: .video).first {
            if let size = try? await track.load(.naturalSize),
               let transform = try? await track.load(.preferredTransform) {
                let rect = CGRect(origin: .zero, size: size).applying(transform)
                info.width = Int(abs(rect.width).rounded())
                info.height = Int(abs(rect.height).rounded())
            }
            if let rate = try? await track.load(.nominalFrameRate), rate > 0 {
                info.fps = Double(rate)
            }
            if let formats = try? await track.load(.formatDescriptions), let desc = formats.first {
                let code = CMFormatDescriptionGetMediaSubType(desc)
                info.codec = Self.codecName(code)
            }
        }

        if info.duration > 0 {
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
            info.bitrate = Int(Double(size) * 8 / info.duration)
        }
        return info
    }

    /// 读取照片尺寸 / EXIF（RAW 给原始像素尺寸，不触发解码）
    static func photoInfo(for url: URL) -> PhotoInfo {
        var info = PhotoInfo()
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return info }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] ?? [:]

        if let w = props[kCGImagePropertyPixelWidth] as? Int { info.width = w }
        if let h = props[kCGImagePropertyPixelHeight] as? Int { info.height = h }
        if let o = props[kCGImagePropertyOrientation] as? Int, o >= 5 {
            swap(&info.width, &info.height)   // 5–8：竖拍，宽高互换
        }

        if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            if let isos = exif[kCGImagePropertyExifISOSpeedRatings] as? [Int], let first = isos.first {
                info.iso = first
            }
            if let f = exif[kCGImagePropertyExifFNumber] as? Double { info.fNumber = f }
            if let e = exif[kCGImagePropertyExifExposureTime] as? Double, e > 0 { info.exposure = e }
        }

        if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any],
           let model = tiff[kCGImagePropertyTIFFModel] as? String {
            info.cameraModel = model
        }
        return info
    }

    static func codecName(_ code: FourCharCode) -> String {
        switch code {
        case kCMVideoCodecType_HEVC, kCMVideoCodecType_HEVCWithAlpha: return "HEVC"
        case kCMVideoCodecType_H264: return "H.264"
        case kCMVideoCodecType_AppleProRes422: return "ProRes 422"
        case kCMVideoCodecType_AppleProRes422HQ: return "ProRes 422 HQ"
        case kCMVideoCodecType_AppleProRes422LT: return "ProRes 422 LT"
        case kCMVideoCodecType_AppleProRes422Proxy: return "ProRes 422 Proxy"
        case kCMVideoCodecType_AppleProRes4444: return "ProRes 4444"
        default:
            let bytes = [UInt8((code >> 24) & 0xFF), UInt8((code >> 16) & 0xFF), UInt8((code >> 8) & 0xFF), UInt8(code & 0xFF)]
            return String(bytes: bytes, encoding: .ascii) ?? "—"
        }
    }
}
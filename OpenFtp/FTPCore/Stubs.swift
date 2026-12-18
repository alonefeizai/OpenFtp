// Stubs.swift
// OpenFtp 用不到的 LutFtp 周边能力，这里给最小实现，保证引擎原样可编译。
// 唯一有实质内容的是 photoExtensions：FTP 收文件时的扩展名白名单来自这里。

import Foundation
import UIKit

// MARK: - 失败日志（OpenFtp 不做日志页，只落控制台）
final class FailedLogManager {
    static let shared = FailedLogManager()
    private init() {}

    func appendGlobal(_ message: String) {
        print("[ftp-log] \(message)")
    }
}

// MARK: - 相机格式白名单（与 LutFtp 保持一致的常用集合）
enum USBImageCaptureImporter {
    static let photoExtensions: Set<String> = [
        "jpg", "jpeg", "jpe", "heic", "heif", "hif",
        "png", "tif", "tiff", "bmp", "gif", "webp",
        "dng", "arw", "srf", "sr2", "cr2", "cr3", "crw",
        "nef", "nrw", "raf", "orf", "rw2", "rwl",
        "pef", "srw", "x3f", "3fr", "fff", "iiq", "mos", "mrw",
        "mpo", "avif"
    ]
}
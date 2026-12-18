// OpenFtpApp.swift
// OpenFtp 入口：只在前台工作，服务运行期间屏幕常亮，主界面锁竖屏。

import SwiftUI
import UIKit

@main
struct OpenFtpApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var ftpService = FTPService()
    @StateObject private var appState: AppState

    init() {
        let ftp = FTPService()
        _ftpService = StateObject(wrappedValue: ftp)
        _appState = StateObject(wrappedValue: AppState(ftp: ftp))
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(ftpService)
                .environmentObject(appState)
                .preferredColorScheme(.dark)
        }
    }
}
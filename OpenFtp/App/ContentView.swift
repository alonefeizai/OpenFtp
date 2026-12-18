// ContentView.swift
// 主界面：竖屏工作台 + 横屏工作台（同一份数据、同一套组件，两种排布）。

import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.verticalSizeClass) private var verticalSize

    @AppStorage("ftpAutoStart") private var autoStart: Bool = true

    @State private var cardExpanded = false
    @State private var showLevelSheet = false
    @State private var didAutoStart = false

    private var isLandscape: Bool { verticalSize == .compact }

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()

            if isLandscape {
                LandscapeWorkspace(cardExpanded: $cardExpanded)
            } else {
                portrait
            }

            if let toast = app.toast {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(Capsule().fill(Color.black.opacity(0.72)))
                        .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 1))
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
                .padding(.bottom, 6)   // 贴底显示：只盖住状态条，不压标题行、服务卡、最近传输
                .allowsHitTesting(false)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: app.toast)
        .task {
            guard !didAutoStart else { return }
            didAutoStart = true
            Orientation.portrait()
            // 仅调试用：启动参数 -landscape 直接进入横屏工作台（真机无法自动化点击）
            if ProcessInfo.processInfo.arguments.contains("-landscape") {
                try? await Task.sleep(nanoseconds: 600_000_000)
                Orientation.landscape()
            }
            // 仅调试用：-media <名字片段> 选中最匹配的素材（真机无法自动化点击）
            let args = ProcessInfo.processInfo.arguments
            if let i = args.firstIndex(of: "-media"), args.count > i + 1 {
                let needle = args[i + 1]
                // 归档扫描是异步的，轮询最多 6 秒等素材列表就绪
                for _ in 0..<12 {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    // 同名素材的视频和封面 PNG 都存在，优先选视频（否则会停在封面上）
                    let candidates = app.items.filter { $0.name.localizedCaseInsensitiveContains(needle) && $0.isVideo }
                    // 「xxx」也会命中「xxx-防抖」，优先未处理的原始素材（needle 自带「防抖」时除外）
                    let hit = (needle.contains("防抖") ? candidates.first : candidates.first(where: { !$0.name.contains("防抖") }))
                        ?? candidates.first
                        ?? app.items.first(where: { $0.name.localizedCaseInsensitiveContains(needle) })
                    if let item = hit {
                        app.select(item)
                        print("🔧 [调试] -media 命中：\(item.name) isVideo=\(item.isVideo)")
                        break
                    }
                }
            }
            if autoStart, !app.ftp.isRunning {
                await app.ftp.startServer()
            }
            // 仅调试用：-serve 强制开服（真机无法自动化点击；用于命令行 FTP 灌素材）
            if args.contains("-serve"), !app.ftp.isRunning {
                await app.ftp.startServer()
            }
            // 仅调试用：-level <off|low|medium|high|ultra> 直接设档位（真机无法自动化点击）
            if let i = args.firstIndex(of: "-level"), i + 1 < args.count,
               let lv = StabilizationLevel(rawValue: args[i + 1]) { app.level = lv }
            // 仅调试用：-imuX/-imuY/-imuZ <角度>：直接指定手动 IMU 三轴（配合 -stabilize 做轴向实验）
            for (flag, keyPath) in [("-imuX", \AppState.imuX), ("-imuY", \AppState.imuY), ("-imuZ", \AppState.imuZ)] {
                if let i = args.firstIndex(of: flag), i + 1 < args.count, let deg = Double(args[i + 1]) {
                    app.imuManual = true
                    app[keyPath: keyPath] = deg
                }
            }
            // 仅调试用：-imuOff 关掉「IMU方向修正」（截图/回归时清掉持久化状态）
            if args.contains("-imuOff") { app.imuManual = false }
            // 仅调试用：-levelSheet 直接展开防抖面板
            if args.contains("-levelSheet") {
                // -imu / -noimu：截图用，直接改 IMU 开关（避免手点）
                if args.contains("-imu") { app.imuManual = true }
                if args.contains("-noimu") { app.imuManual = false }
                try? await Task.sleep(nanoseconds: 600_000_000)
                showLevelSheet = true
            }
            // 仅调试用：-stabilize 直接对当前选中的视频跑一遍防抖（真机无法自动化点击）
            if args.contains("-stabilize") {
                // 等 -media 选完（归档扫描慢时最多要 6 秒）
                var waited = 0
                while app.current == nil, waited < 80 {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                    waited += 1
                }
                try? await Task.sleep(nanoseconds: 800_000_000)
                app.reprocess()
            }
            // 仅调试用：-queue2 连着发起两次防抖，第二条应入队（真机点不到按钮时验证队列）
            if args.contains("-queue2") {
                var waited2 = 0
                while app.current == nil, waited2 < 80 {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                    waited2 += 1
                }
                try? await Task.sleep(nanoseconds: 800_000_000)
                app.reprocess()
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                if let other = app.items.first(where: { $0.isVideo && !$0.isStabilized && $0.id != app.current?.id }) {
                    app.select(other)
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    app.reprocess()
                }
            }
            // 仅调试用：-clearArchive 清空归档（真机点不到「清理缓存」时用）
            if args.contains("-clearArchive") {
                try? await Task.sleep(nanoseconds: 800_000_000)
                app.clearCache()
            }
        }
        .onChange(of: isLandscape) { _, landscape in
            if landscape {
                cardExpanded = false
            }
        }
    }

    // MARK: - 竖屏

    private var portrait: some View {
        VStack(spacing: 10) {
            header

            // 防抖面板：默认隐藏，点标题行「防抖」胶囊在这里撑开，不遮挡画面
            if showLevelSheet {
                StabilizationInlinePanel()
                    .transition(.asymmetric(insertion: .opacity.combined(with: .move(edge: .top)),
                                            removal: .opacity.combined(with: .scale(scale: 0.98, anchor: .top))))
            }

            ServiceCard(expanded: $cardExpanded)

            PlayerArea()
                .environmentObject(app.player)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            // 胶囊已上移到标题行；原位置改放「最近传输」，与横屏右栏同一组件
            RecentStrip()
                .frame(maxWidth: .infinity, alignment: .leading)

            statusBar
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 4)
        .animation(.easeInOut(duration: 0.2), value: showLevelSheet)
        .animation(.easeInOut(duration: 0.2), value: app.level)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            Text("OpenFtp")
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(Theme.textPrimary)
                .fixedSize()

            // 标题行不放状态点：服务状态只在 FTP 卡的 IP 前用一盏指示灯表达
            // 版本号已去掉，空出来的位置放「防抖 / 解锁」两个胶囊（compact 版，和标题同高）
            InfoPills(compact: true, levelExpanded: showLevelSheet) {
                withAnimation(.easeInOut(duration: 0.2)) { showLevelSheet.toggle() }
            }

            Spacer(minLength: 4)

            // 横竖屏切换：2026-12-18 从视频进度条右侧移到标题行「抖音」左边
            RotateButton { Orientation.landscape() }
            DouyinButton()
            SettingsButton()
        }
    }

    private var statusBar: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(wifiOK ? Theme.running : Theme.stopped)
                .frame(width: 6, height: 6)
            Text(wifiText)
                .font(.system(size: 11))
                .foregroundStyle(Theme.textTertiary)

            Spacer()

            Text("iLut.top")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(Theme.textTertiary)
        }
    }

    private var wifiOK: Bool { app.ftp.networkMonitor.isLocalNetworkReady }

    private var wifiText: String {
        if app.ftp.networkMonitor.isPersonalHotspot { return "个人热点已开启" }
        if let ssid = app.ftp.networkMonitor.currentSSID, !ssid.isEmpty {
            return "WiFi 已连接 · \(ssid)"
        }
        return wifiOK ? "WiFi 已连接" : "WiFi 未连接"
    }

}
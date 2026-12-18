// Components.swift
// 横竖屏共用的服务卡、信息胶囊、最近传输缩略图条。

import SwiftUI
import UIKit

// MARK: - 服务卡（同一个组件，两种排布）

struct ServiceCard: View {
    @EnvironmentObject private var app: AppState
    @Binding var expanded: Bool
    var compact: Bool = false

    @AppStorage("ftpPort") private var port: Int = 2121
    @AppStorage("ftpUsername") private var username: String = "a12345678"
    @AppStorage("ftpPassword") private var password: String = "a12345678"
    @AppStorage("ftpAutoStart") private var autoStart: Bool = true

    @State private var showAccount = false

    private var running: Bool { app.ftp.isRunning }

    private var addressText: String {
        if let ip = app.ftp.serverAddress, !ip.isEmpty { return "\(ip):\(port)" }
        if let ip = localIPAddress() { return "\(ip):\(port)" }
        return "—"
    }

    var body: some View {
        VStack(spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) { expanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Circle()
                        .fill(running ? Theme.running : Theme.stopped)
                        .frame(width: 8, height: 8)

                    Text(addressText)
                        .font(.system(size: compact ? 17 : 20, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)

                    Spacer(minLength: 6)

                    Text(running ? "服务中" : "已停止")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)

                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.textTertiary)
                }
                .padding(.horizontal, compact ? 12 : 14)
                .frame(height: compact ? 46 : 56)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                Divider().overlay(Theme.cardStroke)

                VStack(spacing: 12) {
                    if !running, let failure = app.ftp.lastStartFailure {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.stopped)
                                .padding(.top, 1)
                            Text(failure)
                                .font(.system(size: 11.5))
                                .foregroundStyle(Theme.stopped.opacity(0.95))
                                .fixedSize(horizontal: false, vertical: true)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Theme.stopped.opacity(0.12))
                        )
                    }

                    row("端口", "\(port)")
                    row("用户名", username)
                    row("密码", password)

                    Toggle(isOn: $autoStart) {
                        Text("启动即开服")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    .tint(Theme.running)

                    HStack(spacing: 10) {
                        Button {
                            showAccount = true
                        } label: {
                            Text("修改用户名密码")
                                .font(.system(size: compact ? 12 : 13, weight: .medium))
                                .foregroundStyle(Theme.textPrimary.opacity(0.9))
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .frame(maxWidth: .infinity)
                                .frame(height: 44)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(Color.white.opacity(0.08))
                                )
                        }
                        .buttonStyle(.plain)

                        Button {
                            if running {
                                app.ftp.stopServerWithTimeout(byUser: true)
                            } else {
                                Task { await app.ftp.startServer() }
                            }
                        } label: {
                            Text(running ? "停止服务" : "开始服务")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(running ? Theme.stopped : Color.black)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity)
                                .frame(height: 44)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(running ? Color.white.opacity(0.08) : Theme.running)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(14)
            }
        }
        .card()
        .onAppear {
            // 调试用：启动参数 -account 直接展开服务卡并弹出改账号弹窗（真机无法自动化点击）
            // 调试用：-expand 只展开服务卡（真机无法自动化点击，用于截图核对展开态）
            if ProcessInfo.processInfo.arguments.contains("-expand") {
                expanded = true
            }
            if ProcessInfo.processInfo.arguments.contains("-account") {
                expanded = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { showAccount = true }
            }
        }
        .sheet(isPresented: $showAccount) {
            AccountSheet()
                .presentationDetents([.height(330)])
                .presentationCornerRadius(24)
                .preferredColorScheme(.dark)
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(Theme.textSecondary)
            Spacer()
            Text(value)
                .font(.system(size: 13, weight: .medium).monospacedDigit())
                .foregroundStyle(Theme.textPrimary)
        }
    }
}

// MARK: - 三枚信息胶囊

struct InfoPills: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.openURL) private var openURL
    var compact: Bool = false
    /// 竖屏「防抖」胶囊点开后原地展开面板，胶囊保持高亮，再点收起
    var levelExpanded: Bool = false
    var onTapLevel: () -> Void

    /// LutFtp（姊妹 App，付费版）App Store 页面
    private static let lutFtpURL = URL(string: "https://apps.apple.com/cn/app/lutftp-%E8%BE%B9%E6%8B%8D%E8%BE%B9%E4%BC%A0/id6748339961")!

    var body: some View {
        HStack(spacing: compact ? 6 : 8) {
            Button(action: onTapLevel) {
                pill("防抖 \(app.level.title)", highlighted: levelExpanded)
            }
            .buttonStyle(.plain)

            // 2026-12-18：OpenFtp 完全免费、放弃内购，原「已解锁 / 未解锁 · 去解锁」胶囊
            // 改为指向 LutFtp App Store 的引导钮
            Button {
                openURL(Self.lutFtpURL)
            } label: {
                pill("LutFtp")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("LutFtp（App Store）")
            // 编码（H.264/HEVC）不再单独做胶囊：视频信息行里已经有，重复且点了没反应
        }
    }

    private func pill(_ text: String, highlighted: Bool = false) -> some View {
        Text(text)
            .font(.system(size: compact ? 11 : 13, weight: .medium))
            .foregroundStyle(highlighted ? Color.black : Theme.textPrimary.opacity(0.9))
            .padding(.horizontal, compact ? 9 : 14)
            .frame(height: compact ? 30 : 34)
            .fixedSize(horizontal: true, vertical: false)   // 横屏右栏窄，宁可挤也不让文字折行
            .background(Capsule().fill(highlighted ? Theme.running : Theme.card))
            .overlay(Capsule().stroke(highlighted ? Color.clear : Theme.cardStroke, lineWidth: 1))
    }
}

// MARK: - 最近传输（横屏多给）

struct RecentStrip: View {
    @EnvironmentObject private var app: AppState
    var compact: Bool = false

    /// 末尾探针是否可见：可见说明已经滑到底，右侧渐隐提示可以收起
    @State private var reachedEnd = false

    /// 归档里当前加载的全部条目（loadMedia 上限 60），不再只取前 5 个
    private var items: [ReceivedItem] { app.items }

    private var thumbSize: CGFloat { compact ? 44 : 56 }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("最近传输")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                Spacer()
                if !items.isEmpty {
                    Text(app.countText)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(Theme.textTertiary)
                }
            }

            if items.isEmpty {
                Text("还没有收到素材")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textTertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                // 全部条目横向滑动；右侧渐隐提示「还能右滑」，滑到底自动消失（探针在 LazyHStack 末尾）
                // 2026-12-19：新素材到达时自动把缩略图条拉回第一张（最新一条），
                // 不再停留在用户上次滑到的旧位置。
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 8) {
                            ForEach(items) { item in
                                Button {
                                    app.select(item)
                                } label: {
                                    Thumb(item: item, selected: item.id == app.current?.id, size: thumbSize)
                                }
                                .buttonStyle(.plain)
                                .id(item.id)
                            }
                            Color.clear
                                .frame(width: 1, height: 1)
                                .onAppear { reachedEnd = true }
                                .onDisappear { reachedEnd = false }
                        }
                        .padding(.trailing, 2)
                    }
                    .frame(height: thumbSize)   // LazyHStack 没有固有高度，必须钉死，否则会撑满剩余空间
                    .onAppear {
                        if let first = items.first?.id {
                            proxy.scrollTo(first, anchor: .leading)
                        }
                    }
                    .onChange(of: items.first?.id) { _, newValue in
                        guard let newValue else { return }
                        withAnimation(.easeOut(duration: 0.22)) {
                            proxy.scrollTo(newValue, anchor: .leading)
                        }
                    }
                    .overlay(alignment: .trailing) {
                    if !reachedEnd {
                        LinearGradient(
                            colors: [Theme.background.opacity(0), Theme.background],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                            .frame(width: 28)
                            .allowsHitTesting(false)
                        }
                    }
                }
            }
        }
    }
}

struct Thumb: View {
    let item: ReceivedItem
    let selected: Bool
    let size: CGFloat

    /// 只给需要特别提醒的格式挂角标：RAW 一定标，HEIF 标一下（体量大、有人分不清）
    private var badgeText: String? {
        // 防抖成片优先标：一眼看出这条不能再防抖
        if item.isStabilized { return "防抖" }
        if item.isRAW { return "RAW" }
        if item.formatLabel == "HEIF" { return "HEIF" }
        return nil
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.white.opacity(0.06))

            if let cover = item.coverURL, let image = UIImage(contentsOfFile: cover.path) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: item.isVideo ? "video" : (item.isRAW ? "photo.badge.arrow.down" : "photo"))
                    .font(.system(size: size * 0.3))
                    .foregroundStyle(Theme.textTertiary)
            }

        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(alignment: .bottomLeading) {
            if let badge = badgeText {
                Text(badge)
                    .font(.system(size: max(9, size * 0.17), weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.black.opacity(0.62)))
                    .padding(3)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(selected ? Color.white : Theme.cardStroke, lineWidth: selected ? 1.5 : 1)
        )
    }
}

// MARK: - 取本机 WiFi 地址

func localIPAddress() -> String? {
    var address: String?
    var ifaddr: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
    defer { freeifaddrs(ifaddr) }

    for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
        let interface = ptr.pointee
        let family = interface.ifa_addr.pointee.sa_family
        guard family == UInt8(AF_INET) else { continue }

        let name = String(cString: interface.ifa_name)
        guard name == "en0" || name == "en1" else { continue }

        var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        if getnameinfo(interface.ifa_addr, socklen_t(interface.ifa_addr.pointee.sa_len),
                       &hostname, socklen_t(hostname.count), nil, 0, NI_NUMERICHOST) == 0 {
            let ip = String(cString: hostname)
            if !ip.hasPrefix("127.") && !ip.hasPrefix("169.254.") {
                address = ip
                break
            }
        }
    }
    return address
}
// Sheets.swift
// 防抖档位 sheet（竖屏就地弹出）与设置 sheet（横竖屏共用）。

import SwiftUI

// MARK: - 防抖档位（竖屏内联展开）

/// 竖屏点「防抖」胶囊后，在 FTP 卡上方原地撑开的面板；默认隐藏，不弹 sheet。
struct StabilizationInlinePanel: View {
    @EnvironmentObject private var app: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image("GflowMark")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 13, height: 13)
                    .foregroundStyle(Theme.running)
                Text("防抖")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Spacer(minLength: 4)
                Text(app.level.isOn
                     ? "\(app.level.title)档 · 裁剪 \(String(format: "%.2f", app.effectiveCrop))×"
                     : "不处理")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
            }

            StabilizationLevelPills(compact: true)

            Text(app.level.detail)
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            // 裁切系数 / 摇镜优先 / IMU 方向修正；档位为「关」时整块不出现，不占高度
            StabilizationDetail(compact: true)

            Button {
                guard app.canReprocess else { return }
                app.reprocess()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                    Text(app.current?.isStabilized == true
                         ? "已是防抖成片，选原片重跑"
                         : "用「\(app.level.title)」档重新处理")
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.black)
                .frame(maxWidth: .infinity)
                .frame(height: 40)
                .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Theme.running))
            }
            .buttonStyle(.plain)
            .disabled(!app.canReprocess)
            .opacity(app.canReprocess ? 1 : 0.4)
        }
        .padding(10)
        .card()
    }
}

// MARK: - 设置

struct SettingsSheet: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var showLicense = false

    private var versionText: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "v\(v) (\(b))"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Text("设置")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Theme.textSecondary)
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(Color.white.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                }

                // 只清「素材目录已被删除」的封面缓存，不动用户的照片/视频
                actionRow("清理封面缓存", icon: "trash") {
                    app.clearCache()
                }

                if let url = URL(string: "https://github.com/alonefeizai/OpenFtp") {
                    linkRow("查看源码", icon: "chevron.left.forwardslash.chevron.right", url: url)
                }

                actionRow("开源许可", icon: "doc.text") {
                    showLicense = true
                }

                if UserDefaults.standard.string(forKey: "ftpPassword") == nil
                    || UserDefaults.standard.string(forKey: "ftpPassword") == "a12345678" {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.stopped)
                        Text("仍在使用默认账号 a12345678 / a12345678。同一 WiFi 下的任何人都能连上并读写本机文件，发布前或日常使用都建议在服务卡里改掉。")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if let url = URL(string: "https://ilut.top/openftp/privacy") {
                    linkRow("隐私政策", icon: "hand.raised", url: url)
                }

                if let url = URL(string: "https://ilut.top/openftp/support") {
                    linkRow("使用条款与支持", icon: "questionmark.circle", url: url)
                }

                HStack {
                    Text("版本")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.textSecondary)
                    Spacer()
                    Text(versionText)
                        .font(.system(size: 13).monospacedDigit())
                        .foregroundStyle(Theme.textTertiary)
                }

                Text("OpenFtp 以 GPLv3（含 App Store 分发例外）开源。收到的原始素材只保存在本机 Documents/FTP（按日期子目录存放），不会上传到任何服务器。")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
        }
        .background(Theme.background)
        .sheet(isPresented: $showLicense) {
            LicenseSheet()
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Theme.textSecondary)
    }

    private func actionRow(_ title: String, icon: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 20)
                Text(title)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.textPrimary.opacity(0.9))
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
    }

    private func linkRow(_ title: String, icon: String, url: URL) -> some View {
        Link(destination: url) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 20)
                Text(title)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.textPrimary.opacity(0.9))
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct LicenseSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("开源许可")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Theme.textSecondary)
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(Color.white.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                }

                Text("""
                OpenFtp 本体：GNU General Public License v3.0，附 App Store 分发例外条款。

                视频防抖引擎：Gyroflow（gyroflow_core），GPL-3.0（含 App Store 分发例外）。上游项目 github.com/gyroflow/gyroflow，本项目未修改其源码；与 Swift 对接的 FFI 封装（GyroflowFFI）同为 GPL-3.0，源码随仓库提供。完整声明见仓库 THIRD-PARTY-NOTICES.md。

                隐私：App 不收集、不上传任何个人信息；FTP 服务只在你所在的局域网内运行，素材只存在本机沙盒。详见「隐私政策」。

                完整许可全文见仓库根目录 LICENSE。
                """)
                .font(.system(size: 12))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
        }
        .background(Theme.background)
    }
}

// MARK: - 设置入口按钮

// MARK: - 抖音入口（跳官方账号主页，链接同 LutFtp）

struct DouyinButton: View {
    @Environment(\.openURL) private var openURL

    /// 与 LutFtp「教程」按钮同一个短链，指向作者抖音主页
    private static let douyinURL = URL(string: "https://v.douyin.com/mTo_X27dWOY/")!

    /// 竖屏 34pt 与「更多」等大；横屏右栏只有 268pt 宽，用 28pt 免得挤掉胶囊
    var size: CGFloat = 34

    var body: some View {
        Button {
            openURL(Self.douyinURL)
        } label: {
            Text("抖音")
                .font(.system(size: size <= 28 ? 10 : 11, weight: .semibold))
                .foregroundStyle(Theme.textPrimary.opacity(0.85))
                .frame(width: size, height: size)
                .background(Circle().fill(Theme.card))
                .overlay(Circle().stroke(Theme.cardStroke, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("抖音")
    }
}

/// 横竖屏切换钮：2026-12-18 从视频进度条右侧移到标题行「抖音」左边（竖屏 / 横屏右栏同位置）。
struct RotateButton: View {
    /// 竖屏 34pt 与「抖音」「更多」等大；横屏右栏 268pt 宽，用 28pt
    var size: CGFloat = 34
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: size <= 28 ? 12 : 13, weight: .semibold))
                .foregroundStyle(Theme.textPrimary.opacity(0.85))
                .frame(width: size, height: size)
                .background(Circle().fill(Theme.card))
                .overlay(Circle().stroke(Theme.cardStroke, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("切换横竖屏")
    }
}

struct SettingsButton: View {
    @State private var show = false

    /// 竖屏 34pt；横屏右栏与「旋转」「抖音」统一 28pt（2026-12-18）
    var size: CGFloat = 34

    var body: some View {
        Button {
            show = true
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: size <= 28 ? 14 : 16, weight: .semibold))
                .foregroundStyle(Theme.textPrimary.opacity(0.85))
                .frame(width: size, height: size)
                .background(Circle().fill(Theme.card))
                .overlay(Circle().stroke(Theme.cardStroke, lineWidth: 1))
        }
        .buttonStyle(.plain)
        // 仅调试用：启动参数 -settings 直接打开设置页（真机无法自动化点击）
        .onAppear {
            if ProcessInfo.processInfo.arguments.contains("-settings") { show = true }
        }
        .sheet(isPresented: $show) {
            SettingsSheet()
                .presentationDetents([.large])
                .preferredColorScheme(.dark)
        }
    }
}
// MARK: - 修改端口 / 用户名 / 密码

struct AccountSheet: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss

    @AppStorage("ftpPort") private var storedPort: Int = 2121
    @AppStorage("ftpUsername") private var storedUser: String = "a12345678"
    @AppStorage("ftpPassword") private var storedPass: String = "a12345678"

    @State private var portText = ""
    @State private var user = ""
    @State private var pass = ""
    @State private var error: String?
    @FocusState private var focused: Field?

    private enum Field { case port, user, pass }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("修改用户名密码")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(Color.white.opacity(0.08)))
                }
                .buttonStyle(.plain)
            }

            field("端口", text: $portText, keyboard: .numberPad, focus: .port)
            field("用户名", text: $user, keyboard: .asciiCapable, focus: .user)
            field("密码", text: $pass, keyboard: .asciiCapable, focus: .pass)

            if let error {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.stopped)
            }

            Button {
                save()
            } label: {
                Text("保存")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.black)
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.running))
            }
            .buttonStyle(.plain)

            Text("保存后服务会自动用新设置重启；相机/电脑端的 FTP 主机、端口、账号密码需同步改成新的。")
                .font(.system(size: 11))
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(18)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.background)
        .onAppear {
            portText = "\(storedPort)"
            user = storedUser
            pass = storedPass
        }
    }

    private func field(_ title: String, text: Binding<String>, keyboard: UIKeyboardType, focus: Field) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(Theme.textSecondary)
            Spacer(minLength: 8)
            TextField("", text: text)
                .keyboardType(keyboard)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .multilineTextAlignment(.trailing)
                .font(.system(size: 15, weight: .medium).monospacedDigit())
                .foregroundStyle(Theme.textPrimary)
                .focused($focused, equals: focus)
        }
        .padding(.horizontal, 14)
        .frame(height: 46)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Theme.cardStroke, lineWidth: 1)
        )
    }

    private func save() {
        let portRaw = portText.trimmingCharacters(in: .whitespaces)
        let newUser = user.trimmingCharacters(in: .whitespacesAndNewlines)
        let newPass = pass.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let newPort = Int(portRaw), (1024...65535).contains(newPort) else {
            error = "端口需在 1024–65535 之间"
            return
        }
        guard !newUser.isEmpty,
              !newUser.contains(where: { $0 == " " || $0 == ":" }) else {
            error = "用户名不能为空，且不能含空格或冒号"
            return
        }
        guard !newPass.isEmpty,
              !newPass.contains(where: { $0.isWhitespace }) else {
            error = "密码不能为空，且不能含空格"
            return
        }

        let wasRunning = app.ftp.isRunning
        storedPort = newPort
        storedUser = newUser
        storedPass = newPass
        app.ftp.reloadConfigurationFromDefaults()
        dismiss()

        if wasRunning {
            app.ftp.stopServerWithTimeout()
            Task {
                // 停服要等端口释放（约 0.5s），这里轮询重试，避免 startServer 撞上 isOperationInProgress 直接返回
                for _ in 0..<6 {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    if app.ftp.isRunning { break }
                    await app.ftp.startServer()
                    if app.ftp.isRunning { break }
                }
                app.showToast(app.ftp.isRunning ? "已保存，服务已用新设置重启" : "设置已保存，请手动点「开始服务」")
            }
        } else {
            app.showToast("已保存，下次开服生效")
        }
    }
}

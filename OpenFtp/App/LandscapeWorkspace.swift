// LandscapeWorkspace.swift
// 横屏工作台：左侧视频占满剩余宽度（横向吃满安全区），右侧 272pt 紧凑信息栏。
// 右栏功能与竖屏完全对等：服务卡、三胶囊、设置、四档防抖、重新处理、最近传输。

import SwiftUI

struct LandscapeWorkspace: View {
    @EnvironmentObject private var app: AppState
    @Binding var cardExpanded: Bool

    /// 横屏右栏默认只露防抖档位，裁切/摇镜/IMU 折叠起来（点标题行展开）
    @State private var detailExpanded = false

    var body: some View {
        HStack(spacing: 10) {
            PlayerArea(overlayControls: true, cornerRadius: 12)
                .environmentObject(app.player)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            panel
                .frame(width: 268)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .ignoresSafeArea(.container, edges: .horizontal)
        .onAppear {
            // 仅调试用：-levelDetail 直接展开细项（真机无法自动化点击）
            if ProcessInfo.processInfo.arguments.contains("-levelDetail") { detailExpanded = true }
        }
    }

    // MARK: - 右栏

    private var panel: some View {
        VStack(spacing: 8) {
            // 与竖屏同序：先胶囊/按钮行，服务卡（IP）在第二行
            HStack(spacing: 5) {
                InfoPills(compact: true) { }
                Spacer(minLength: 0)
                // 横竖屏切换：与竖屏同一位置——「抖音」左边
                RotateButton(size: 28) { Orientation.portrait() }
                DouyinButton(size: 28)
                SettingsButton(size: 28)
            }

            ServiceCard(expanded: $cardExpanded, compact: true)

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    levelSection
                    reprocessButton
                    transferSection
                }
                .padding(.top, 2)
                .padding(.bottom, 8)
            }
        }
    }

    private var levelSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("防抖强度")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.textSecondary)

            StabilizationLevelPills(compact: true)

            Text(app.level.detail)
                .font(.system(size: 11))
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            // 裁切系数 / 摇镜优先 / IMU 方向修正（compact），默认折叠，点一行标题展开
            if app.level.isOn {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) { detailExpanded.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Text("裁切 · 摇镜 · IMU")
                            .font(.system(size: 11, weight: .medium))
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                            .rotationEffect(.degrees(detailExpanded ? 180 : 0))
                    }
                    .foregroundStyle(Theme.textTertiary)
                    .frame(height: 20)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if detailExpanded {
                    StabilizationDetail(compact: true)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
    }

    private var reprocessButton: some View {
        Button {
            app.reprocess()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.2.circlepath")
                Text(reprocessTitle)
            }
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(app.canReprocess ? Color.black : Theme.textTertiary)
            .frame(maxWidth: .infinity)
            .frame(height: 42)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(app.canReprocess ? Theme.running : Color.white.opacity(0.06))
            )
        }
        .buttonStyle(.plain)
        .disabled(!app.canReprocess)
    }

    private var reprocessTitle: String {
        if app.currentIsVideo, app.current?.isStabilized == true { return "已是防抖成片，选原片重跑" }
        return "用「\(app.level.title)」档重新处理"
    }

    @ViewBuilder
    private var transferSection: some View {
        if cardExpanded {
            HStack {
                Text("最近传输")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                Spacer()
                Text(app.countText)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Theme.textTertiary)
            }
        } else {
            RecentStrip(compact: true)
        }
    }
}
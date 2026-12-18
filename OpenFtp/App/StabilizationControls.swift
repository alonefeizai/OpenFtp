// StabilizationControls.swift
// 防抖参数控件（2026-12-18 对齐 LutFtp 视频设置，除视频 LUT）：
// 档位 关/低/中/高/超高、裁切系数、摇镜优先、IMU 方向修正（三轴）。
// 竖屏 sheet 与横屏右栏共用同一套控件，只是 compact 尺寸不同（SPEC 5.6 横竖屏功能对等）。

import SwiftUI

// MARK: - 档位 pills

struct StabilizationLevelPills: View {
    @EnvironmentObject private var app: AppState
    var compact: Bool = false

    var body: some View {
        HStack(spacing: compact ? 5 : 8) {
            ForEach(StabilizationLevel.allCases) { level in
                Button {
                    app.level = level
                } label: {
                    Text(level.title)
                        .font(.system(size: compact ? 13 : 14, weight: .medium))
                        .foregroundStyle(app.level == level ? Color.black : Theme.textPrimary.opacity(0.9))
                        .frame(maxWidth: .infinity)
                        .frame(height: compact ? 34 : 40)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(app.level == level ? Color.white : Color.white.opacity(0.06))
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - 裁切系数

struct StabilizationCropRow: View {
    @EnvironmentObject private var app: AppState
    var compact: Bool = false

    /// 0 视为「未手动设过」，滑块显示档位默认值；拖动即落成手动值
    private var sliderValue: Binding<Double> {
        Binding(get: { app.effectiveCrop },
                set: { app.cropZoom = min(2.0, max(1.2, $0)) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("裁切系数")
                    .font(.system(size: compact ? 12 : 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Spacer(minLength: 4)
                Text(String(format: "%.1fx", app.effectiveCrop))
                    .font(.system(size: compact ? 12 : 13, weight: .bold).monospacedDigit())
                    .foregroundStyle(Theme.running)
                if app.cropZoom > 0 {
                    Button {
                        app.cropZoom = 0   // 回到档位默认
                    } label: {
                        Text("默认")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Theme.textTertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            Slider(value: sliderValue, in: 1.2...2.0, step: 0.1)
                .tint(Theme.running)
                .controlSize(compact ? .mini : .regular)
            Text(compact ? "留余量防黑边" : "越大越稳、画面裁得越多；默认随档位（低 1.2 / 中 1.3 / 高 1.4 / 超高 1.5）")
                .font(.system(size: 10))
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - 开关行

struct StabilizationToggleRow: View {
    let icon: String
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool
    var compact: Bool = false

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: compact ? 12 : 13, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: compact ? 16 : 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: compact ? 12 : 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                if let subtitle, !compact {
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .tint(Theme.running)
                .scaleEffect(compact ? 0.8 : 0.9)
        }
    }
}

// MARK: - IMU 三轴角度

struct StabilizationIMUAxes: View {
    @EnvironmentObject private var app: AppState
    var compact: Bool = false

    private static let angles: [Double] = [0, -90, 90, 180]

    private func angleText(_ v: Double) -> String {
        v == 0 ? "0°" : (v > 0 ? "+\(Int(v))°" : "\(Int(v))°")
    }

    private func axisRow(_ title: String, hint: String, value: Binding<Double>) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: compact ? 11 : 12, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
            if !compact {
                Text(hint)
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Menu {
                ForEach(Self.angles, id: \.self) { a in
                    Button(angleText(a)) { value.wrappedValue = a }
                }
            } label: {
                HStack(spacing: 3) {
                    Text(angleText(value.wrappedValue))
                        .font(.system(size: compact ? 11 : 12, weight: .semibold).monospacedDigit())
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                }
                .foregroundStyle(Theme.textPrimary)
                .padding(.horizontal, 8)
                .frame(height: compact ? 24 : 26)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.08)))
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 8) {
            axisRow("绕X", hint: "俯仰翻转（A7M5 / FX30 修复即 -90°）", value: $app.imuX)
            axisRow("绕Y", hint: "俯仰", value: $app.imuY)
            axisRow("绕Z", hint: "光轴旋转（画面旋转）", value: $app.imuZ)
        }
    }
}

// MARK: - 组装：档位以下的全部细项

struct StabilizationDetail: View {
    @EnvironmentObject private var app: AppState
    var compact: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 14) {
            // 裁切系数 / 摇镜优先 / IMU 只在防抖开启时有意义（与 LutFtp 一致：档位=关时整块不出现）
            if app.level.isOn {
                StabilizationCropRow(compact: compact)

                StabilizationToggleRow(icon: "arrow.left.and.right",
                                       title: "摇镜优先",
                                       subtitle: "降低平滑延迟，摇镜 / 横移更跟手（防抖强度略降）",
                                       isOn: $app.panPriority,
                                       compact: compact)

                StabilizationToggleRow(icon: "rotate.3d",
                                       title: "IMU方向修正",
                                       subtitle: "新机型方向错乱时手动指定三轴角度（覆盖自动分支）",
                                       isOn: $app.imuManual,
                                       compact: compact)

                if app.imuManual {
                    StabilizationIMUAxes(compact: compact)
                        .padding(compact ? 8 : 10)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.05)))
                }
            } else {
                Text("档位为「关」：不处理，直接播原片。选一档后会出现裁切、摇镜、IMU 修正等细项。")
                    .font(.system(size: compact ? 10 : 11))
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
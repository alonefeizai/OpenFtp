// Theme.swift
// 纯黑深色底 + 深灰卡片，全屏只有服务状态一处彩色。

import SwiftUI

enum Theme {
    static let background = Color.black
    static let card = Color(red: 0.078, green: 0.078, blue: 0.078)      // #141414
    static let cardStroke = Color(red: 0.165, green: 0.165, blue: 0.165) // #2A2A2A
    static let textPrimary = Color.white
    static let textSecondary = Color.white.opacity(0.55)
    static let textTertiary = Color.white.opacity(0.35)
    static let running = Color(red: 0.19, green: 0.82, blue: 0.35)       // 运行中绿
    static let stopped = Color(red: 1.0, green: 0.27, blue: 0.23)        // 已停止红

    static let cardRadius: CGFloat = 16
    static let playerRadius: CGFloat = 20
}

/// 深灰卡片容器
struct CardBackground: ViewModifier {
    var radius: CGFloat = Theme.cardRadius

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Theme.card)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(Theme.cardStroke, lineWidth: 1)
            )
    }
}

extension View {
    func card(radius: CGFloat = Theme.cardRadius) -> some View {
        modifier(CardBackground(radius: radius))
    }
}
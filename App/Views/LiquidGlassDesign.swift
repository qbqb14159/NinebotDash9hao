import NavHUDCore
import SwiftUI
import UIKit

extension AppColorSchemePreference {
    var swiftUIScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    var uiInterfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: return .unspecified
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// iOS 原生语义卡片修饰器（浅色模式为纯净白底 + 柔和微阴影，深色模式为标准系统深灰分组卡片）
struct NativeGroupedCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: shape)
            .overlay(
                shape.strokeBorder(
                    Color(uiColor: .separator).opacity(colorScheme == .dark ? 0.35 : 0.22),
                    lineWidth: 0.5
                )
            )
            .shadow(
                color: colorScheme == .light ? Color.black.opacity(0.04) : .clear,
                radius: 8,
                x: 0,
                y: 2
            )
    }
}

/// 全屏横屏 HUD（纯黑画布）专用的悬浮玻璃胶囊修饰器
struct FullScreenOverlayCapsuleModifier: ViewModifier {
    let tint: Color?

    func body(content: Content) -> some View {
        let shape = Capsule()
        if #available(iOS 26.0, *) {
            content
                .glassEffect(
                    {
                        var style: Glass = .regular
                        if let tint { style = style.tint(tint.opacity(0.28)) }
                        return style.interactive()
                    }(),
                    in: shape
                )
        } else {
            content
                .background {
                    ZStack {
                        shape.fill(.ultraThinMaterial)
                        if let tint { shape.fill(tint.opacity(0.22)) }
                    }
                }
                .clipShape(shape)
                .overlay(shape.strokeBorder(Color.white.opacity(0.25), lineWidth: 0.75))
        }
    }
}

extension View {
    func nativeGroupedCard(cornerRadius: CGFloat = 16) -> some View {
        modifier(NativeGroupedCardModifier(cornerRadius: cornerRadius))
    }

    func liquidGlassCapsule(tint: Color? = nil, interactive: Bool = false) -> some View {
        modifier(FullScreenOverlayCapsuleModifier(tint: tint))
    }
}

/// 原生风格分组卡片标题栏
struct NativeCardHeader: View {
    let title: String
    let systemImage: String
    var trailingText: String? = nil
    var tint: Color = .accentColor

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(tint)
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            Spacer()
            if let trailingText, !trailingText.isEmpty {
                Text(trailingText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

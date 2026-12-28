// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

#if os(iOS)
import CoreGraphics
import SwiftUI
import UIKit

/// 外观模式偏好（跟随系统 / 浅色 / 深色）
enum CustomColorSchemePreference: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    var swiftUIScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// iOS 原生语义分组白卡修饰器（浅色纯白微阴影 / 深色系统分组灰卡）
struct CustomNativeGroupedCardModifier: ViewModifier {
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

/// 全屏横屏 HUD 专用悬浮玻璃胶囊修饰器
struct CustomOverlayCapsuleModifier: ViewModifier {
    let tint: Color?

    func body(content: Content) -> some View {
        let shape = Capsule()
        content
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    if let tint { shape.fill(tint.opacity(0.24)) }
                }
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.white.opacity(0.25), lineWidth: 0.75))
    }
}

extension View {
    func customNativeCard(cornerRadius: CGFloat = 16) -> some View {
        modifier(CustomNativeGroupedCardModifier(cornerRadius: cornerRadius))
    }

    func customGlassCapsule(tint: Color? = nil) -> some View {
        modifier(CustomOverlayCapsuleModifier(tint: tint))
    }
}

/// 原生分组卡片标题栏
struct CustomCardHeader: View {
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

/// 隔离 30 FPS 预览画布：只观察 `DashboardPreviewStore`，避免整页重绘
struct CustomDashboardPreviewCanvas: View {
    @ObservedObject var store: DashboardPreviewStore
    let aspectRatio: CGFloat

    var body: some View {
        ZStack {
            Color.black
            if let img = store.image {
                Image(decorative: img, scale: 1.0, orientation: .up)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                VStack(spacing: 8) {
                    ProgressView()
                        .tint(.white)
                    Text("仪表渲染初始化中…")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
        }
        .aspectRatio(aspectRatio, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

final class CustomShareableURL: Identifiable, Equatable, Sendable {
    let id = UUID()
    let url: URL
    private let ownedDirectory: URL?

    static func == (lhs: CustomShareableURL, rhs: CustomShareableURL) -> Bool {
        lhs === rhs
    }

    convenience init(url: URL) {
        self.init(url: url, ownedDirectory: nil)
    }

    private init(url: URL, ownedDirectory: URL?) {
        self.url = url
        self.ownedDirectory = ownedDirectory
    }

    static func temporaryExport(_ write: (URL) throws -> URL) throws -> CustomShareableURL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("NinebotDashShare-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        do {
            return CustomShareableURL(url: try write(directory), ownedDirectory: directory)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    static func temporaryFile(_ data: Data, named name: String) throws -> CustomShareableURL {
        try temporaryExport { directory in
            let url = directory.appendingPathComponent(name.replacingOccurrences(of: "/", with: "-"))
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            return url
        }
    }

    fileprivate func removeExport() {
        if let ownedDirectory {
            try? FileManager.default.removeItem(at: ownedDirectory)
        }
    }

    // Also covers abandoned exports that never reached a presentation.
    deinit { removeExport() }
}

struct CustomActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    private let export: CustomShareableURL?

    init(items: [Any]) {
        self.items = items
        export = nil
    }

    init(item: CustomShareableURL) {
        items = [item.url]
        export = item
    }

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        if let export {
            controller.completionWithItemsHandler = { _, _, _, _ in
                export.removeExport()
            }
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
#endif

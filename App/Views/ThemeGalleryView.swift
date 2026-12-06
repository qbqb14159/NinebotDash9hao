import NavHUDCore
import SwiftUI

/// 独立主题库页面（21 套原生 CoreGraphics 仪表皮肤）：
/// - 顶部吸顶实时 16:9 / 5" / 7" HUD 画布预览，切换主题毫秒级即时生效
/// - 快捷预览条支持一键切换左上角统一导航窗模式、模拟骑行与下雨横幅预览
/// - 按「全部 / 官方旗舰 / 创意系列」分组浏览
struct ThemeGalleryView: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @Environment(\.dismiss) private var dismiss

    enum CategoryFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case favorites = "收藏"
        case official = "官方旗舰"
        case creative = "创意系列"

        var id: String { rawValue }
    }

    @State private var filter: CategoryFilter = .all

    private var filteredThemes: [HUDThemeStyle] {
        let ordered = coordinator.orderedThemes
        switch filter {
        case .all:
            return ordered
        case .favorites:
            return ordered.filter { coordinator.isFavoriteTheme($0) }
        case .official:
            return ordered.filter { !$0.isCreativeSeries }
        case .creative:
            return ordered.filter { $0.isCreativeSeries }
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // 吸顶实时 HUD 画布与快捷预览条
                VStack(spacing: 10) {
                    HUDCanvasView(hub: coordinator.previewHub)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .aspectRatio(
                            CGFloat(coordinator.settings.screenSize.pixelWidth) / CGFloat(coordinator.settings.screenSize.pixelHeight),
                            contentMode: .fit
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Color(uiColor: .separator).opacity(0.35), lineWidth: 1)
                        )

                    HStack(spacing: 8) {
                        Text("仪表底色")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Picker("仪表底色", selection: $coordinator.settings.hudAppearanceMode) {
                            ForEach(HUDAppearanceMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                    }

                    HStack(spacing: 8) {
                        Text("左上导航窗")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Picker("左上导航窗", selection: $coordinator.settings.navWindowMode) {
                            ForEach(HUDNavWindowMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                    }

                    HStack(spacing: 8) {
                        Toggle(isOn: $coordinator.settings.mockModeEnabled) {
                            Text("模拟骑行")
                                .font(.caption.weight(.medium))
                        }
                        .toggleStyle(.button)
                        .controlSize(.small)

                        Toggle(isOn: $coordinator.settings.mockNitroPreviewEnabled) {
                            Label("氮气演示", systemImage: "flame.fill")
                                .font(.caption.weight(.medium))
                        }
                        .toggleStyle(.button)
                        .controlSize(.small)
                        .tint(.purple)

                        if coordinator.settings.mockModeEnabled {
                            Toggle(isOn: $coordinator.settings.mockRainPreviewEnabled) {
                                Label("下雨", systemImage: "cloud.rain.fill")
                                    .font(.caption.weight(.medium))
                            }
                            .toggleStyle(.button)
                            .controlSize(.small)
                            .tint(.cyan)
                        }

                        Spacer()

                        Text(coordinator.settings.themeStyle.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(Color(uiColor: .secondarySystemGroupedBackground))

                Divider()

                // 分类筛选 + 主题卡片网格
                ScrollView {
                    VStack(spacing: 14) {
                        Picker("分类", selection: $filter) {
                            ForEach(CategoryFilter.allCases) { cat in
                                Text(cat.rawValue).tag(cat)
                            }
                        }
                        .pickerStyle(.segmented)

                        if filter == .favorites && filteredThemes.isEmpty {
                            VStack(spacing: 8) {
                                Image(systemName: "star")
                                    .font(.title2)
                                    .foregroundStyle(.secondary)
                                Text("还没有收藏的皮肤")
                                    .font(.subheadline.weight(.semibold))
                                Text("点击任意主题卡片右上角的星标即可收藏并置顶到首页")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 36)
                        } else {
                            LazyVGrid(
                                columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
                                spacing: 12
                            ) {
                                ForEach(filteredThemes) { theme in
                                    themeCard(theme)
                                }
                            }
                        }
                    }
                    .padding(16)
                }
                .background(Color(uiColor: .systemGroupedBackground))
            }
            .navigationTitle("仪表主题库（\(HUDThemeStyle.allCases.count) 套）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                coordinator.isThemeGalleryPresented = true
                coordinator.scheduleImmediateFrameRender()
            }
            .onDisappear {
                coordinator.isThemeGalleryPresented = false
            }
        }
    }

    private func themeCard(_ theme: HUDThemeStyle) -> some View {
        let isSelected = coordinator.settings.themeStyle == theme
        let isFav = coordinator.isFavoriteTheme(theme)
        let rgb = theme.accentRGB
        let accent = Color(red: rgb.0, green: rgb.1, blue: rgb.2)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle()
                    .fill(accent)
                    .frame(width: 9, height: 9)
                Text(theme.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isSelected ? .white : .primary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        coordinator.toggleFavoriteTheme(theme)
                    }
                } label: {
                    Image(systemName: isFav ? "star.fill" : "star")
                        .font(.caption)
                        .foregroundStyle(isFav ? (isSelected ? .yellow : .orange) : (isSelected ? .white.opacity(0.75) : .secondary))
                        .padding(4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.white)
                }
            }

            Text(theme.englishTag)
                .font(.caption2.monospaced())
                .foregroundStyle(isSelected ? .white.opacity(0.85) : .secondary)

            Text(theme.tagline)
                .font(.caption2)
                .foregroundStyle(isSelected ? .white.opacity(0.88) : .secondary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            isSelected
                ? AnyShapeStyle(Color.accentColor)
                : AnyShapeStyle(Color(uiColor: .secondarySystemGroupedBackground)),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    isSelected ? Color.clear : Color(uiColor: .separator).opacity(0.30),
                    lineWidth: 0.5
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.16)) {
                coordinator.settings.themeStyle = theme
            }
        }
    }
}

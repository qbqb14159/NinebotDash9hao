import NavHUDCore
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @State private var selectedTab = 0

    private var calibrationAlertPresented: Binding<Bool> {
        Binding(
            get: { coordinator.pendingCalibrationSuggestion != nil },
            set: { presented in
                if !presented, coordinator.pendingCalibrationSuggestion != nil {
                    coordinator.snoozeCalibrationSuggestion()
                }
            }
        )
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            CockpitHomeView()
                .tabItem {
                    Label("仪表", systemImage: "gauge.with.dots.needle.67percent")
                }
                .tag(0)

            NavigationSearchView()
                .tabItem {
                    Label("导航", systemImage: "location.north.line.fill")
                }
                .tag(1)

            YYBMSDetailView()
                .tabItem {
                    Label("电池", systemImage: "bolt.batteryblock.fill")
                }
                .tag(2)

            SettingsView()
                .tabItem {
                    Label("设置", systemImage: "gearshape.fill")
                }
                .badge(coordinator.diagnosticAlertCount)
                .tag(3)
        }
        .onChange(of: selectedTab) { newTab in
            coordinator.activeTabIndex = newTab
        }
        .alert("建议校准霍尔车速倍率", isPresented: calibrationAlertPresented) {
            if let s = coordinator.pendingCalibrationSuggestion {
                Button("应用 \(s.formattedSuggestedMultiplier)×") {
                    coordinator.applyCalibrationSuggestion()
                }
                Button("稍后提醒") {
                    coordinator.snoozeCalibrationSuggestion()
                }
                Button("本次骑行忽略", role: .cancel) {
                    coordinator.ignoreCalibrationSuggestion()
                }
            }
        } message: {
            if let s = coordinator.pendingCalibrationSuggestion {
                Text(
                    "稳态巡航检测到 GPS 约 \(String(format: "%.1f", s.medianGPSKmh)) km/h，原始霍尔约 \(String(format: "%.1f", s.medianRawHallKmh)) km/h。\n建议将霍尔车速倍率由 \(String(format: "%.3f", s.currentMultiplier))× 调整为 \(s.formattedSuggestedMultiplier)×（显示 = 原始霍尔 × \(s.formattedSuggestedMultiplier)）。"
                )
            }
        }
        .sheet(isPresented: $coordinator.showWhatsNewSheet, onDismiss: { coordinator.dismissWhatsNew() }) {
            whatsNewSheetView
        }
    }

    private var whatsNewSheetView: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("九号骑行仪表g v1.5.0")
                            .font(.title2.bold())
                        Text("全新氮气加速特效、3 套创意皮肤、主题收藏置顶与暗色地图升级")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    whatsNewRow(icon: "flame.fill", color: .purple, title: "全局三阶段氮气加速特效", detail: "支持彦阳功率 / 50Hz IMU G 值智能触发、虚拟气罐冷却与 8 套配色（含幻彩光），可在设置或首页一键试看。")
                    whatsNewRow(icon: "sparkles", color: .teal, title: "新增 3 套创意皮肤（共 25 套）", detail: "新增「极光弦澜」「萤火微光」「功率动效」，全系支持深色版 / 白色版双切。")
                    whatsNewRow(icon: "star.fill", color: .orange, title: "主题星标收藏与首页置顶", detail: "在主题库点击星标即可收藏常用皮肤，首页快捷皮肤栏自动置顶。")
                    whatsNewRow(icon: "map.fill", color: .blue, title: "全屏地图暗色瓦片联动", detail: "切深色/白色版实时刷新高德暗黑/亮色街景底图，全屏地图不再受左上小窗开关限制。")
                }
                .padding(20)
            }
            .navigationTitle("新版特性")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("开始体验") {
                        coordinator.dismissWhatsNew()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func whatsNewRow(icon: String, color: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(color)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

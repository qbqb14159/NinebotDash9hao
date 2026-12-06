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
                        Text("九号骑行仪表g v1.6.0 (Build 27)")
                            .font(.title2.bold())
                        Text("出发前最多 3 条备选路线挑选、原厂氮气 0x5E 直读与高清现代地图升级")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    whatsNewRow(icon: "arrow.triangle.branch", color: .indigo, title: "出发前最多 3 条备选路线挑选", detail: "点选目的地先进入路线对比页，支持最多 3 条高德骑行方案矢量对比图、红绿灯数与主要途经路查看，选定再出发。")
                    whatsNewRow(icon: "flame.fill", color: .purple, title: "九号原厂氮气（0x5E）直读", detail: "支持自动读取原车 DIS 0x01:0x5E 氮气余量与开关状态，无氮气车型自动降频，零额外蓝牙开销。")
                    whatsNewRow(icon: "gauge.with.needle.fill", color: .orange, title: "氮气算法 1:1 精准调校", detail: "新增「自动 / 原厂 / 算法」三模式，双级爬升率与功率平滑大幅降低巡航误触，自动兼容旧配置。")
                    whatsNewRow(icon: "map.fill", color: .blue, title: "高清现代地图底图升级", detail: "优先采用系统高清 2x 抗锯齿底图（支持建筑轮廓与深浅色自适应），小导航窗自动超采样锐利显示。")
                    whatsNewRow(icon: "location.north.line.fill", color: .teal, title: "全屏地图巡航真底图与立体路线", detail: "全屏地图皮肤在未开启导航时也会实时加载当前位置真底图，并统一叠加带动态箭头的立体路线。")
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

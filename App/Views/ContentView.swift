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
    }
}

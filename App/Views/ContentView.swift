import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @State private var selectedTab = 0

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
    }
}

import NavHUDCore
import SwiftUI

@main
struct NinebotFighterHUDApp: App {
    @StateObject private var coordinator = AppCoordinator()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(coordinator)
                .preferredColorScheme(coordinator.settings.appColorScheme.swiftUIScheme)
                .onChange(of: scenePhase) { newPhase in
                    coordinator.handleScenePhaseChange(newPhase)
                }
        }
    }
}

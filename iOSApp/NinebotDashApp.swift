// Copyright (c) 2026 Fancy (zyfzsi) <https://github.com/zyfzsi/NinebotDash>
// SPDX-License-Identifier: GPL-3.0-only
// Licensed under the GNU General Public License v3.0 with additional terms under Section 7 (see NOTICE).

#if os(iOS)
import AppIntents
import Darwin
import SwiftUI

struct OpenNinebotDashIntent: AppIntent {
    static var title: LocalizedStringResource = "打开 NinebotDash"
    static var description = IntentDescription("打开 NinebotDash，配合系统「快捷指令」实现上车自动拉起 App。")
    static var openAppWhenRun: Bool = true
#if compiler(>=6.2)
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes = .foreground(.immediate)
#endif

    func perform() async throws -> some IntentResult {
        // Shortcuts brings the app to foreground; DashboardController owns Wi-Fi/BLE auto-cast.
        .result()
    }
}

@main
struct NinebotDashApp: App {
    init() {
        // Prevent sudden process termination if a dashboard/HTTP peer resets a socket mid-write.
        signal(SIGPIPE, SIG_IGN)
        UpdateNotificationManager.shared.install()
    }

    var body: some Scene {
        WindowGroup {
            CustomRootView()
        }
    }
}
#endif

import Foundation
import NavHUDCore
import SwiftUI
import UIKit

@MainActor
extension AppCoordinator {
    func dismissCurrentUpdateBanner() {
        if let ver = availableUpdate?.latestVersion {
            dismissedUpdateVersion = ver
        }
    }

    func dismissWhatsNew() {
        showWhatsNewSheet = false
        let currentAppVer = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.6.0"
        if settings.lastSeenWhatsNewVersion != currentAppVer {
            settings.lastSeenWhatsNewVersion = currentAppVer
        }
    }

    func openWhatsNew() {
        showWhatsNewSheet = true
    }

    func isFavoriteTheme(_ style: HUDThemeStyle) -> Bool {
        settings.favoriteThemeIDs.contains(style.rawValue)
    }

    func toggleFavoriteTheme(_ style: HUDThemeStyle) {
        if let idx = settings.favoriteThemeIDs.firstIndex(of: style.rawValue) {
            settings.favoriteThemeIDs.remove(at: idx)
        } else {
            settings.favoriteThemeIDs.insert(style.rawValue, at: 0)
        }
    }

    var orderedThemes: [HUDThemeStyle] {
        let favSet = Set(settings.favoriteThemeIDs)
        let favs = HUDThemeStyle.allCases.filter { favSet.contains($0.rawValue) }
        let rest = HUDThemeStyle.allCases.filter { !favSet.contains($0.rawValue) }
        return favs + rest
    }

    func checkForUpdates(manual: Bool) async {
        guard !isCheckingUpdate else { return }
        isCheckingUpdate = true
        if manual {
            updateCheckStatusText = "正在检查 GitHub 最新版本…"
        }
        defer { isCheckingUpdate = false }

        let currentVer = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        do {
            if let info = try await AppUpdateChecker.fetchUpdateIfAvailable(currentVersion: currentVer) {
                availableUpdate = info
                if manual { dismissedUpdateVersion = nil }
                updateCheckStatusText = "发现新版本 v\(info.latestVersion)"
                recordDiagnostic(
                    level: .info,
                    category: .system,
                    code: "APP_UPDATE_FOUND",
                    message: "检测到 GitHub 新版本：v\(info.latestVersion)（当前 v\(currentVer)）"
                )
            } else {
                availableUpdate = nil
                updateCheckStatusText = "当前已是最新版（v\(currentVer)）"
            }
        } catch {
            if manual {
                updateCheckStatusText = "检查失败（请确认当前可访问互联网）"
            }
        }
    }

    // MARK: - Hall vs GPS Auto Calibration

    func evaluateHallGPSCalibration(uptime: TimeInterval) {
        guard settings.preferNinebotBLESpeed,
              settings.hallAutoCalibrateEnabled,
              pendingCalibrationSuggestion == nil else { return }

        guard let rawHallKmh = vehicleBLEManager.freshVehicleSpeedKmh,
              let hallAge = vehicleBLEManager.freshVehicleSpeedAgeSeconds,
              let rawGPS = telemetryManager.latestRawGPSFix() else {
            hallCalibrator.resetWindow()
            return
        }

        let snap = telemetryManager.currentSnapshot()
        let sample = HallGPSSpeedCalibrator.PairedSample(
            uptime: uptime,
            rawHallSpeedKmh: rawHallKmh,
            hallAgeSeconds: hallAge,
            gpsSpeedKmh: rawGPS.speedKmh,
            gpsLocked: snap.gpsLocked,
            gpsHorizontalAccuracy: rawGPS.horizontalAccuracy,
            gpsSpeedAccuracy: rawGPS.speedAccuracy,
            gpsAgeSeconds: max(0, uptime - rawGPS.uptime) + rawGPS.fixAgeSeconds,
            longitudinalG: snap.longitudinalG,
            bumpIntensity: snap.bumpIntensity
        )

        if let suggestion = hallCalibrator.ingest(sample, currentMultiplier: settings.hallSpeedMultiplier) {
            pendingCalibrationSuggestion = suggestion
            recordDiagnostic(
                level: .info,
                category: .telemetry,
                code: "HALL_CAL_SUGGEST",
                message: "稳态巡航检测到霍尔/GPS 偏差：GPS \(String(format: "%.1f", suggestion.medianGPSKmh)) / 原始霍尔 \(String(format: "%.1f", suggestion.medianRawHallKmh)) km/h -> 建议倍率 \(suggestion.formattedSuggestedMultiplier)×"
            )
        }
    }

    func applyCalibrationSuggestion() {
        guard let suggestion = pendingCalibrationSuggestion else { return }
        let clamped = HallGPSSpeedCalibrator.clampMultiplier(suggestion.suggestedMultiplier)
        settings.hallSpeedMultiplier = clamped
        pendingCalibrationSuggestion = nil
        hallCalibrator.markApplied(at: ProcessInfo.processInfo.systemUptime)
        appendLog("已应用霍尔车速校准倍率：\(String(format: "%.3f", clamped))×")
    }

    func snoozeCalibrationSuggestion() {
        pendingCalibrationSuggestion = nil
        hallCalibrator.snooze(at: ProcessInfo.processInfo.systemUptime)
    }

    func ignoreCalibrationSuggestion() {
        if let suggestion = pendingCalibrationSuggestion {
            hallCalibrator.markIgnored(multiplier: suggestion.suggestedMultiplier, at: ProcessInfo.processInfo.systemUptime)
        }
        pendingCalibrationSuggestion = nil
    }

    func setHallSpeedMultiplier(_ value: Double) {
        settings.hallSpeedMultiplier = HallGPSSpeedCalibrator.clampMultiplier(value)
        hallCalibrator.resetWindow()
    }

    // MARK: - Casting & Controls

    /// 同步 UIKit 底层 UIWindow 的 overrideUserInterfaceStyle，彻底杜绝 NavigationStack 推入子页或 Sheet 偶发漂移黑夜模式
    func applyWindowAppearance(_ preference: AppColorSchemePreference) {
        let style = preference.uiInterfaceStyle
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                if window.overrideUserInterfaceStyle != style {
                    window.overrideUserInterfaceStyle = style
                }
            }
        }
    }

    func handleScenePhaseChange(_ phase: ScenePhase) {
        switch phase {
        case .background:
            isAppInBackground = true
            if !castTelemetry.isCasting {
                if !settings.mockModeEnabled {
                    telemetryManager.pauseForBackground()
                }
                stopFrameScheduler()
            }
        case .active:
            isAppInBackground = false
            applyWindowAppearance(settings.appColorScheme)
            startFrameScheduler()
            if !settings.mockModeEnabled {
                telemetryManager.resumeFromBackgroundIfNeeded()
                bmsManager.ensureConnectedOnForeground()
                vehicleBLEManager.ensureConnectedOnForeground()
            }
            scheduleImmediateFrameRender()
        default:
            break
        }
    }

    func toggleCasting() {
        if castTelemetry.isCasting {
            if settings.ninebotBLEAutoWakeEnabled && vehicleBLEManager.credentials?.isConfigured == true {
                vehicleBLEManager.requestProjectionStop()
            }
            castEngine.stop()
            telemetryManager.setBackgroundLocationEnabled(false)
            if isAppInBackground {
                stopFrameScheduler()
            } else {
                restartFrameSchedulerForCurrentCadence()
            }
        } else {
            if settings.themeStyle == .classicTwinDial {
                triggerGaugeSweep()
            }
            if let wifiIP = NetworkInterfaceDiscovery.wifiIPv4Address(),
               let inferred = NetworkInterfaceDiscovery.inferredGatewayIP(from: wifiIP),
               inferred == "192.168.169.1" || inferred == "192.168.1.1" || inferred == "192.168.49.1" {
                appendLog("检测到仪表 Wi-Fi 网卡：\(wifiIP)（建议仪表 IP：\(inferred)）")
            }
            if !settings.mockModeEnabled {
                telemetryManager.setBackgroundLocationEnabled(true)
            }
            castEngine.start(settings: settings)
            startFrameScheduler()
            if settings.ninebotBLEAutoWakeEnabled && vehicleBLEManager.credentials?.isConfigured == true {
                vehicleBLEManager.requestProjectionStart(mode: settings.ninebotTFTProjectionMode)
            }
        }
    }

    func resetTrip() {
        telemetryManager.resetTrip()
        mockSimulator.resetTrip()
        peakTracker.reset()
        powerHistoryWatts.removeAll()
        tripMaxSpeedKmh = 0
        vehicleTripBaseOffsetKm = vehicleBLEManager.freshVehicleTripDistanceKm
        appendLog("单次行程数据、极速与峰值功率已清零")
        scheduleImmediateFrameRender()
    }

    func cycleNextTheme() {
        let all = HUDThemeStyle.allCases
        guard let idx = all.firstIndex(of: settings.themeStyle) else { return }
        settings.themeStyle = all[(idx + 1) % all.count]
        appendLog("已切换仪表主题：\(settings.themeStyle.title)（\(settings.themeStyle.englishTag)）")
    }

}

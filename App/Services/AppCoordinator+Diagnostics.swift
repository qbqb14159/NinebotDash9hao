import Foundation
import NavHUDCore
import UIKit

@MainActor
extension AppCoordinator {
    // MARK: - Persistence & Logging

    func saveSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: settingsKey)
        }
    }

    func recordRecentDestination(_ item: RecentDestination) {
        var list = recentDestinations.filter { $0.name != item.name }
        list.insert(item, at: 0)
        recentDestinations = Array(list.prefix(10))
        if let data = try? JSONEncoder().encode(recentDestinations) {
            defaults.set(data, forKey: recentsKey)
        }
    }

    // MARK: - Diagnostics & Export

    func appendLog(_ message: String) {
        recordDiagnostic(level: .info, category: .system, code: "EVENT", message: message)
    }

    func recordDiagnostic(
        level: DiagnosticLevel = .info,
        category: DiagnosticCategory,
        code: String,
        message: String,
        metadata: [String: String] = [:]
    ) {
        diagnosticStore.record(
            level: level,
            category: category,
            code: code,
            message: message,
            metadata: metadata
        )
        let count = diagnosticStore.entryCount
        if diagnosticEntryCount != count {
            diagnosticEntryCount = count
        }
        if level >= .warn {
            refreshDiagnosticBadge()
        }
    }

    func recordAmapSuccess(code: String, message: String) {
        amapRequestSuccessCount += 1
        amapLastErrorCode = nil
        amapLastErrorMessage = nil
        recordDiagnostic(level: .info, category: .nav, code: code, message: message)
        refreshDiagnosticBadge()
    }

    func recordAmapFailure(_ error: Error, action: String) {
        amapRequestFailCount += 1
        if case let AmapError.apiError(code, msg) = error {
            amapLastErrorCode = code
            amapLastErrorMessage = msg
            recordDiagnostic(
                level: .error,
                category: .nav,
                code: "AMAP_\(code)",
                message: "\(action)失败：\(error.localizedDescription)",
                metadata: ["infocode": code]
            )
        } else if case let AmapError.httpStatus(status) = error {
            amapLastErrorCode = "HTTP_\(status)"
            amapLastErrorMessage = "HTTP \(status)"
            recordDiagnostic(
                level: .error,
                category: .nav,
                code: "AMAP_HTTP_\(status)",
                message: "\(action)返回 HTTP \(status)"
            )
        } else {
            amapLastErrorCode = "NET"
            amapLastErrorMessage = error.localizedDescription
            recordDiagnostic(
                level: .warn,
                category: .nav,
                code: "AMAP_NET",
                message: "\(action)网络受阻：\(error.localizedDescription)"
            )
        }
        refreshDiagnosticBadge()
    }

    func currentHealthSnapshot() -> DiagnosticHealthSnapshot {
        var snap = DiagnosticHealthSnapshot()
        let info = Bundle.main.infoDictionary
        snap.appVersion = info?["CFBundleShortVersionString"] as? String ?? "1.2.1"
        snap.buildNumber = info?["CFBundleVersion"] as? String ?? "19"
        snap.deviceModel = UIDevice.current.model
        snap.osVersion = "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)"
        snap.screenSizeTitle = settings.screenSize.title
        snap.themeTitle = "\(settings.themeStyle.title) (\(settings.themeStyle.englishTag))"
        snap.currentThemeId = settings.themeStyle.rawValue
        snap.mockModeEnabled = settings.mockModeEnabled

        // 投屏链路
        snap.isCasting = castTelemetry.isCasting
        snap.castStatusText = castTelemetry.statusText
        snap.instrumentConnected = castTelemetry.instrumentConnected
        snap.localWiFiIP = NetworkInterfaceDiscovery.wifiIPv4Address() ?? castTelemetry.localWiFiIP
        snap.targetIP = settings.targetIP
        snap.targetFPS = settings.effectiveFPS
        snap.actualFPS = castTelemetry.actualFPS
        snap.framePipelineMs = castTelemetry.framePipelineMs
        snap.rttMilliseconds = castTelemetry.rttMilliseconds
        snap.sentFrames = castTelemetry.sentFrames
        snap.encoderErrorCount = castTelemetry.encoderErrorCount
        snap.congestionLevel = castTelemetry.congestionLevel
        snap.effectiveBitrateKbps = castTelemetry.effectiveBitrateKbps
        snap.portOccupiedWarning = castTelemetry.portOccupiedWarning
        snap.avgPreviewRenderMs = avgPreviewRenderMs
        snap.renderAnomalyCount = renderAnomalyCount
        snap.lastRenderAnomaly = lastRenderAnomaly

        // 彦阳保护板
        snap.bmsPhase = bmsManager.phase.rawValue
        snap.bmsBoundName = bmsManager.boundDeviceName
        snap.bmsActiveChannel = bmsManager.activeChannelDescription
        snap.bmsProtocolName = bmsManager.activeProtocolName
        snap.bmsPacketsReceived = bmsManager.packetsReceivedCount
        snap.bmsCRCErrorCount = bmsManager.crcErrorCount
        let activeBMS = settings.mockModeEnabled ? latestMockReading : bmsManager.freshReading
        snap.bmsHasAlarm = activeBMS?.hasAlarm ?? false
        snap.bmsAlarmSummary = activeBMS?.alarmSummary
        snap.bmsLastValidAgeSeconds = bmsManager.lastValidAgeSeconds
        snap.bmsVoltageVolts = activeBMS?.voltage
        snap.bmsCurrentAmps = activeBMS?.current
        snap.bmsPowerWatts = activeBMS?.power
        snap.bmsSocPercent = activeBMS?.soc
        snap.bmsDirectionMode = settings.bmsCurrentPolarity.title
        snap.bmsRecentHexFrames = bmsManager.recentRawHexFrames

        // 高德导航（直接读取内存缓存 Key，避免每 2 秒体检打主线程 Keychain IPC）
        let storedKey = cachedAmapKey
        snap.amapKeyConfigured = !storedKey.isEmpty
        snap.amapKeyMasked = DiagnosticDoctor.maskKey(storedKey)
        snap.amapKeyStatus = amapKeyStatus
        snap.amapRequestSuccessCount = amapRequestSuccessCount
        snap.amapRequestFailCount = amapRequestFailCount
        snap.amapLastErrorCode = amapLastErrorCode
        snap.amapLastErrorMessage = amapLastErrorMessage
        snap.isNavigating = isNavigating

        // 九号车辆蓝牙 V2
        snap.vehicleBLEConfigured = vehicleBLEManager.credentials?.isConfigured == true
        snap.vehicleBLEStatus = vehicleBLEManager.connectionState.summaryText
        snap.vehicleBLEAuthenticated = vehicleBLEManager.connectionState.isAuthenticated
        snap.vehicleBLEProjectionStatus = vehicleBLEManager.projectionState.statusText
        snap.vehicleBLEHallSpeedKmh = vehicleBLEManager.freshVehicleSpeedKmh
        snap.vehicleBLEHallMultiplier = settings.hallSpeedMultiplier
        snap.vehicleBLEAuthTimeoutHalted = vehicleBLEManager.authTimeoutHalted

        // 定位与惯导
        let telDiag = telemetryManager.diagnosticInfo()
        snap.locationAuthStatus = telDiag.locationAuthStatus
        snap.gpsLocked = telDiag.gpsLocked
        snap.gpsHorizontalAccuracy = telDiag.horizontalAccuracy
        snap.gpsSpeedAccuracy = telDiag.speedAccuracy
        snap.imuActive = telDiag.imuActive
        snap.imuForwardBiasG = telDiag.imuForwardBiasG
        snap.isStationaryLocked = telDiag.isStationaryLocked
        snap.bumpIntensity = telDiag.bumpIntensity
        snap.effectiveLagSec = telDiag.effectiveLagSec
        snap.liveSpeedKmh = metricsStore.metrics.speedKmh
        snap.liveSpeedSource = metricsStore.metrics.sourceBadge.rawValue

        return snap
    }

    func currentFindings() -> [DiagnosticFinding] {
        DiagnosticDoctor.evaluate(snapshot: currentHealthSnapshot())
    }

    func refreshDiagnosticBadge() {
        let count = currentFindings().filter { $0.severity >= .warning }.count
        if diagnosticAlertCount != count {
            diagnosticAlertCount = count
        }
    }

    func buildDiagnosticMarkdown() -> String {
        diagnosticStore.buildMarkdownSummary(snapshot: currentHealthSnapshot())
    }

    func pruneOldDiagnosticExports(in dir: URL, keepNewest: Int = 6) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        guard urls.count > keepNewest else { return }
        let sorted = urls.sorted {
            let d0 = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let d1 = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return d0 > d1
        }
        for stale in sorted.dropFirst(keepNewest) {
            try? fm.removeItem(at: stale)
        }
    }

    func exportDiagnosticReportURL() -> URL? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("NinebotDiagExports", isDirectory: true)
        pruneOldDiagnosticExports(in: dir)
        return try? diagnosticStore.exportFullReportFile(snapshot: currentHealthSnapshot(), directory: dir)
    }

    func exportDiagnosticJSONURL() -> URL? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("NinebotDiagExports", isDirectory: true)
        pruneOldDiagnosticExports(in: dir)
        return try? diagnosticStore.exportJSONBundleFile(snapshot: currentHealthSnapshot(), directory: dir)
    }

    func clearDiagnosticLogs() {
        diagnosticStore.clear()
        diagnosticEntryCount = 0
        recordDiagnostic(level: .info, category: .system, code: "LOG_CLEARED", message: "已清空历史诊断日志")
    }
}

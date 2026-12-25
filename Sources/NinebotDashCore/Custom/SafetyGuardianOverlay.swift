// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// Safety alert categories monitored by `SafetyGuardianOverlay`.
public enum SafetyAlertKind: String, CaseIterable, Codable, Equatable, Sendable {
    case bmsProtectionFlag = "bms_protection_flag"
    case bmsMosOverTemp = "bms_mos_over_temp"
    case bmsCellOverTemp = "bms_cell_over_temp"
    case bmsVoltageSag = "bms_voltage_sag"
    case bmsCellDeltaHigh = "bms_cell_delta_high"
    case tirePressureLow = "tire_pressure_low"
    case tirePressureHigh = "tire_pressure_high"
    case tireOverTemp = "tire_over_temp"

    /// Higher number = higher display priority when multiple alerts trigger simultaneously.
    public var priority: Int {
        switch self {
        case .bmsProtectionFlag: return 100
        case .bmsMosOverTemp: return 90
        case .bmsCellOverTemp: return 85
        case .tirePressureLow: return 80
        case .tireOverTemp: return 75
        case .tirePressureHigh: return 70
        case .bmsVoltageSag: return 65
        case .bmsCellDeltaHigh: return 60
        }
    }
}

public enum SafetyAlertSeverity: Int, Codable, Equatable, Sendable {
    case warning = 1
    case critical = 2
}

/// Active safety alert capsule rendered at the top of the dashboard.
public struct SafetyAlertEvent: Equatable, Sendable {
    public let kind: SafetyAlertKind
    public let severity: SafetyAlertSeverity
    public let title: String
    public let detail: String
    public let triggeredAt: TimeInterval

    public init(
        kind: SafetyAlertKind,
        severity: SafetyAlertSeverity,
        title: String,
        detail: String,
        triggeredAt: TimeInterval
    ) {
        self.kind = kind
        self.severity = severity
        self.title = title
        self.detail = detail
        self.triggeredAt = triggeredAt
    }

    public var bannerText: String {
        detail.isEmpty ? title : "\(title) · \(detail)"
    }
}

/// User-configurable thresholds and switches for `SafetyGuardianOverlay`.
public struct SafetyGuardianConfig: Equatable, Sendable {
    public var isEnabled: Bool = true
    public var bmsAlertsEnabled: Bool = true
    public var tpmsAlertsEnabled: Bool = true

    // YYBMS thresholds
    public var cellDeltaThresholdMv: Int = 50
    public var cellTempThresholdC: Double = 55.0
    public var mosTempThresholdC: Double = 75.0
    public var voltageSagDropVolts: Double = 5.0
    public var voltageSagMinDischargeAmps: Double = 25.0
    public var checkProtectionFlags: Bool = true

    // Factory Ninebot TPMS thresholds
    public var tireLowBar: Double = 1.8
    public var tireHighBar: Double = 3.2
    public var tireTempThresholdC: Double = 65.0

    // Anti-flicker timing
    public var displayDurationSec: TimeInterval = 5.0
    public var debounceSec: TimeInterval = 1.5
    public var cooldownSec: TimeInterval = 30.0

    public init(
        isEnabled: Bool = true,
        bmsAlertsEnabled: Bool = true,
        tpmsAlertsEnabled: Bool = true,
        cellDeltaThresholdMv: Int = 50,
        cellTempThresholdC: Double = 55.0,
        mosTempThresholdC: Double = 75.0,
        voltageSagDropVolts: Double = 5.0,
        voltageSagMinDischargeAmps: Double = 25.0,
        checkProtectionFlags: Bool = true,
        tireLowBar: Double = 1.8,
        tireHighBar: Double = 3.2,
        tireTempThresholdC: Double = 65.0,
        displayDurationSec: TimeInterval = 5.0,
        debounceSec: TimeInterval = 1.5,
        cooldownSec: TimeInterval = 30.0
    ) {
        self.isEnabled = isEnabled
        self.bmsAlertsEnabled = bmsAlertsEnabled
        self.tpmsAlertsEnabled = tpmsAlertsEnabled
        self.cellDeltaThresholdMv = cellDeltaThresholdMv
        self.cellTempThresholdC = cellTempThresholdC
        self.mosTempThresholdC = mosTempThresholdC
        self.voltageSagDropVolts = voltageSagDropVolts
        self.voltageSagMinDischargeAmps = voltageSagMinDischargeAmps
        self.checkProtectionFlags = checkProtectionFlags
        self.tireLowBar = tireLowBar
        self.tireHighBar = tireHighBar
        self.tireTempThresholdC = tireTempThresholdC
        self.displayDurationSec = displayDurationSec
        self.debounceSec = debounceSec
        self.cooldownSec = cooldownSec
    }
}

/// Thread-safe global configuration for `SafetyGuardianOverlay`.
public enum GlobalSafetyGuardian {
    private static let lock = NSLock()
    private static var _config = SafetyGuardianConfig()

    public static var config: SafetyGuardianConfig {
        get { lock.withLock { _config } }
        set { lock.withLock { _config = newValue } }
    }

    public static var isEnabled: Bool {
        get { lock.withLock { _config.isEnabled } }
        set { lock.withLock { _config.isEnabled = newValue } }
    }
}

/// Evaluates YYBMS & factory TPMS safety conditions with debounce/cooldown and renders
/// a zero-footprint-when-idle translucent capsule at the top of any `DashCanvas`.
public final class SafetyGuardianState: @unchecked Sendable {
    private let lock = NSLock()

    // Voltage sag baseline tracking (rolling recent unloaded/low-load voltage)
    private var voltageBaseline: Double?
    private var lastEvaluateTimestamp: TimeInterval?

    // Debounce & cooldown maps per alert kind
    private var pendingSinceByKind: [SafetyAlertKind: TimeInterval] = [:]
    private var cooldownUntilByKind: [SafetyAlertKind: TimeInterval] = [:]

    // Currently visible alert capsule
    private var activeAlert: SafetyAlertEvent?
    private var activeAlertExpiresAt: TimeInterval = 0

    public init() {}

    public func reset() {
        lock.withLock {
            voltageBaseline = nil
            lastEvaluateTimestamp = nil
            pendingSinceByKind.removeAll()
            cooldownUntilByKind.removeAll()
            activeAlert = nil
            activeAlertExpiresAt = 0
        }
    }

    public var currentActiveAlert: SafetyAlertEvent? {
        lock.withLock { activeAlert }
    }

    /// Evaluates current telemetry and returns the alert to display right now (or `nil` for 0 footprint).
    public func evaluate(
        snapshot: TelemetrySnapshot,
        bms: BMSTelemetry?,
        bmsConnected: Bool,
        config: SafetyGuardianConfig = GlobalSafetyGuardian.config,
        at timestamp: TimeInterval
    ) -> (alert: SafetyAlertEvent, alpha: Double)? {
        lock.withLock {
            guard config.isEnabled else {
                activeAlert = nil
                activeAlertExpiresAt = 0
                pendingSinceByKind.removeAll()
                return nil
            }

            // Backward clock jump guard
            if let lastTs = lastEvaluateTimestamp, timestamp < lastTs {
                voltageBaseline = nil
                pendingSinceByKind.removeAll()
                cooldownUntilByKind.removeAll()
                activeAlert = nil
                activeAlertExpiresAt = 0
            }
            lastEvaluateTimestamp = timestamp

            // Expire active alert after displayDurationSec and start its cooldown
            if let current = activeAlert, timestamp >= activeAlertExpiresAt {
                cooldownUntilByKind[current.kind] = timestamp + max(1.0, config.cooldownSec)
                activeAlert = nil
                activeAlertExpiresAt = 0
            }

            // Collect all currently violated conditions
            let candidates = detectCandidatesLocked(
                snapshot: snapshot,
                bms: bms,
                bmsConnected: bmsConnected,
                config: config,
                at: timestamp
            )
            let activeKinds = Set(candidates.map(\.kind))

            // Clear debounce timers for conditions that resolved
            for kind in Array(pendingSinceByKind.keys) where !activeKinds.contains(kind) {
                pendingSinceByKind.removeValue(forKey: kind)
            }

            // Check which candidates pass debounce & cooldown
            var readyCandidates: [SafetyAlertEvent] = []
            for candidate in candidates {
                if let active = activeAlert, active.kind == candidate.kind {
                    continue
                }
                if let coolUntil = cooldownUntilByKind[candidate.kind], timestamp < coolUntil {
                    continue
                }
                if let since = pendingSinceByKind[candidate.kind] {
                    if timestamp - since >= max(0.0, config.debounceSec) {
                        readyCandidates.append(candidate)
                    }
                } else {
                    pendingSinceByKind[candidate.kind] = timestamp
                    if config.debounceSec <= 0.0 {
                        readyCandidates.append(candidate)
                    }
                }
            }

            // Pick highest-priority ready candidate; preempt active alert only if strictly higher priority
            if let best = readyCandidates.max(by: { $0.kind.priority < $1.kind.priority }) {
                if activeAlert == nil || best.kind.priority > (activeAlert?.kind.priority ?? -1) {
                    let preemptedKind = activeAlert?.kind.rawValue
                    if let prev = activeAlert {
                        cooldownUntilByKind[prev.kind] = timestamp + max(1.0, config.cooldownSec)
                    }
                    activeAlert = best
                    activeAlertExpiresAt = timestamp + max(1.0, config.displayDurationSec)
                    pendingSinceByKind.removeValue(forKey: best.kind)
                    CustomDiagnosticLogStore.shared.log(
                        level: best.severity == .critical ? .warn : .info,
                        module: .guardHUD,
                        event: preemptedKind == nil ? "safety_alert_triggered" : "safety_alert_preempted",
                        message: "Safety alert triggered: \(best.bannerText)",
                        kv: [
                            "kind": best.kind.rawValue,
                            "severity": best.severity == .critical ? "critical" : "warning",
                            "preempted": preemptedKind ?? "none"
                        ]
                    )
                }
            }

            guard let showing = activeAlert else { return nil }
            let elapsed = max(0.0, timestamp - showing.triggeredAt)
            let remaining = max(0.0, activeAlertExpiresAt - timestamp)
            let fadeIn = min(1.0, 0.25 + elapsed / 0.25)
            let fadeOut = min(1.0, remaining / 0.40)
            let alpha = max(0.0, min(1.0, min(fadeIn, fadeOut)))
            return (showing, alpha)
        }
    }

    /// Evaluates safety alerts and draws the top capsule on `canvas` only when an alert is active.
    public func evaluateAndDrawIfNeeded(
        canvas: DashCanvas,
        snapshot: TelemetrySnapshot,
        bms: BMSTelemetry?,
        bmsConnected: Bool,
        isLightTheme: Bool,
        config: SafetyGuardianConfig = GlobalSafetyGuardian.config
    ) {
        let ts = snapshot.timestamp.timeIntervalSince1970
        guard let result = evaluate(
            snapshot: snapshot,
            bms: bms,
            bmsConnected: bmsConnected,
            config: config,
            at: ts
        ) else {
            return
        }
        Self.draw(
            canvas: canvas,
            alert: result.alert,
            alpha: result.alpha,
            isLightTheme: isLightTheme
        )
    }

    /// Computes the top-center capsule rectangle clear of the top inset and Ninebot floating keepout.
    public static func capsuleRect(for screen: DashScreenProfile, textLength: Int) -> DashRect {
        let w = max(320.0, screen.width)
        let estimatedW = min(w - 36.0, max(210.0, Double(textLength) * 10.2 + 54.0))
        let h = 32.0
        var y = max(10.0, screen.topInset + 6.0)
        let x = ((w - estimatedW) * 0.5).rounded()

        if let keepout = screen.floatingKeepout {
            let candidate = DashRect(x: x, y: y, width: estimatedW, height: h)
            let overlapsX = candidate.minX < keepout.maxX + 6.0 && candidate.maxX > keepout.minX - 6.0
            let overlapsY = candidate.minY < keepout.maxY + 6.0 && candidate.maxY > keepout.minY - 6.0
            if overlapsX && overlapsY {
                y = keepout.maxY + 6.0
            }
        }
        return DashRect(x: x, y: y, width: estimatedW, height: h)
    }

    public static func draw(
        canvas: DashCanvas,
        alert: SafetyAlertEvent,
        alpha: Double,
        isLightTheme: Bool
    ) {
        guard alpha > 0.01 else { return }
        let text = alert.bannerText
        let rect = capsuleRect(for: canvas.screen, textLength: text.count)

        let isCritical = alert.severity == .critical
        let accent: DashColor
        let fill: DashColor
        let stroke: DashColor
        let textColor: DashColor

        if isLightTheme {
            accent = isCritical
                ? DashColor(r: 220, g: 38, b: 38, a: alpha)
                : DashColor(r: 217, g: 119, b: 6, a: alpha)
            fill = isCritical
                ? DashColor(r: 254, g: 242, b: 242, a: 0.94 * alpha)
                : DashColor(r: 255, g: 251, b: 235, a: 0.94 * alpha)
            stroke = isCritical
                ? DashColor(r: 239, g: 68, b: 68, a: 0.90 * alpha)
                : DashColor(r: 245, g: 158, b: 11, a: 0.90 * alpha)
            textColor = isCritical
                ? DashColor(r: 153, g: 27, b: 27, a: alpha)
                : DashColor(r: 146, g: 64, b: 14, a: alpha)
        } else {
            accent = isCritical
                ? DashColor(r: 255, g: 79, b: 79, a: alpha)
                : DashColor(r: 255, g: 179, b: 48, a: alpha)
            fill = isCritical
                ? DashColor(r: 56, g: 14, b: 18, a: 0.90 * alpha)
                : DashColor(r: 52, g: 34, b: 10, a: 0.90 * alpha)
            stroke = DashColor(r: accent.r, g: accent.g, b: accent.b, a: 0.85 * alpha)
            textColor = DashColor(r: 255, g: 255, b: 255, a: 0.96 * alpha)
        }

        canvas.save()
        canvas.drawPill(rect: rect, fill: fill, stroke: stroke, radius: rect.height * 0.5)
        canvas.fillCircle(
            cx: rect.minX + 16.0,
            cy: rect.midY,
            radius: 4.5,
            color: accent
        )
        canvas.drawText(
            text: text,
            x: rect.minX + 28.0,
            y: rect.midY,
            size: 12.5,
            weight: .bold,
            color: textColor,
            align: .left,
            monoDigits: true
        )
        canvas.restore()
    }

    // MARK: - Detection (lock held)

    private func detectCandidatesLocked(
        snapshot: TelemetrySnapshot,
        bms: BMSTelemetry?,
        bmsConnected: Bool,
        config: SafetyGuardianConfig,
        at timestamp: TimeInterval
    ) -> [SafetyAlertEvent] {
        var result: [SafetyAlertEvent] = []

        // 1. YYBMS safety checks
        if config.bmsAlertsEnabled, bmsConnected, let bms {
            if config.checkProtectionFlags && bms.faultCode != 0 {
                let detail = (bms.faultSummary?.isEmpty == false)
                    ? bms.faultSummary!
                    : String(format: "故障码 0x%llX", bms.faultCode)
                result.append(
                    SafetyAlertEvent(
                        kind: .bmsProtectionFlag,
                        severity: .critical,
                        title: "电池保护告警",
                        detail: detail,
                        triggeredAt: timestamp
                    )
                )
            }

            if let mosT = bms.mosfetTempC, mosT.isFinite, mosT > config.mosTempThresholdC {
                result.append(
                    SafetyAlertEvent(
                        kind: .bmsMosOverTemp,
                        severity: .critical,
                        title: "MOS 温度过高",
                        detail: "\(Int(mosT.rounded()))℃",
                        triggeredAt: timestamp
                    )
                )
            }

            if let maxCellT = bms.temperaturesC.filter({ $0.isFinite && $0 > -40 && $0 < 150 }).max(),
               maxCellT > config.cellTempThresholdC {
                result.append(
                    SafetyAlertEvent(
                        kind: .bmsCellOverTemp,
                        severity: .critical,
                        title: "电芯温度过高",
                        detail: "\(Int(maxCellT.rounded()))℃",
                        triggeredAt: timestamp
                    )
                )
            }

            if let deltaMv = bms.deltaCellMillivolts, deltaMv > config.cellDeltaThresholdMv {
                result.append(
                    SafetyAlertEvent(
                        kind: .bmsCellDeltaHigh,
                        severity: .warning,
                        title: "单体压差过大",
                        detail: "\(deltaMv) mV",
                        triggeredAt: timestamp
                    )
                )
            }

            // High-current discharge voltage sag detection
            if let packV = bms.packVoltageVolts, packV.isFinite, packV >= 20.0 {
                // In BMSTelemetry, currentAmps < 0 means discharging
                let dischargeAmps: Double
                if let cur = bms.currentAmps, cur.isFinite {
                    dischargeAmps = max(0.0, -cur)
                } else if let p = bms.dischargePowerWatts, p.isFinite, p > 0 {
                    dischargeAmps = p / packV
                } else {
                    dischargeAmps = 0.0
                }

                if dischargeAmps < config.voltageSagMinDischargeAmps * 0.5 {
                    // Track gentle resting/light-load baseline
                    if let base = voltageBaseline {
                        voltageBaseline = base * 0.85 + packV * 0.15
                    } else {
                        voltageBaseline = packV
                    }
                } else if dischargeAmps >= config.voltageSagMinDischargeAmps,
                          let base = voltageBaseline {
                    let drop = base - packV
                    if drop > config.voltageSagDropVolts {
                        result.append(
                            SafetyAlertEvent(
                                kind: .bmsVoltageSag,
                                severity: .warning,
                                title: "大电流压降异常",
                                detail: String(format: "-%.1fV (%.0fA)", drop, dischargeAmps),
                                triggeredAt: timestamp
                            )
                        )
                    }
                }
            }
        }

        // 2. Factory Ninebot TPMS checks (skip demo sample preview)
        let tpms = snapshot.tirePressure
        if config.tpmsAlertsEnabled && tpms.hasSamples && !tpms.isSamplePreview {
            let pressures: [(label: String, bar: Double)] = [
                tpms.frontPressureBar.map { ("前轮", $0) },
                tpms.rearPressureBar.map { ("后轮", $0) }
            ].compactMap { $0 }.filter { $0.bar.isFinite && $0.bar > 0.1 }

            if let lowest = pressures.min(by: { $0.bar < $1.bar }), lowest.bar < config.tireLowBar {
                result.append(
                    SafetyAlertEvent(
                        kind: .tirePressureLow,
                        severity: .critical,
                        title: "\(lowest.label)胎压过低",
                        detail: String(format: "%.2f bar", lowest.bar),
                        triggeredAt: timestamp
                    )
                )
            }

            if let highest = pressures.max(by: { $0.bar < $1.bar }), highest.bar > config.tireHighBar {
                result.append(
                    SafetyAlertEvent(
                        kind: .tirePressureHigh,
                        severity: .warning,
                        title: "\(highest.label)胎压过高",
                        detail: String(format: "%.2f bar", highest.bar),
                        triggeredAt: timestamp
                    )
                )
            }

            let temps: [(label: String, tempC: Double)] = [
                tpms.frontTemperatureC.map { ("前轮", $0) },
                tpms.rearTemperatureC.map { ("后轮", $0) }
            ].compactMap { $0 }.filter { $0.tempC.isFinite && $0.tempC > -40 && $0.tempC < 150 }

            if let hottest = temps.max(by: { $0.tempC < $1.tempC }), hottest.tempC > config.tireTempThresholdC {
                result.append(
                    SafetyAlertEvent(
                        kind: .tireOverTemp,
                        severity: .warning,
                        title: "\(hottest.label)胎温过高",
                        detail: "\(Int(hottest.tempC.rounded()))℃",
                        triggeredAt: timestamp
                    )
                )
            }
        }

        return result
    }
}

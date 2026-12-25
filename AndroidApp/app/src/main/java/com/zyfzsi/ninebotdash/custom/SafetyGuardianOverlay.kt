// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import com.zyfzsi.ninebotdash.core.bms.BMSTelemetry
import com.zyfzsi.ninebotdash.core.custom.CustomDiagLevel
import com.zyfzsi.ninebotdash.core.custom.CustomDiagModule
import com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticLogStore
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySnapshot
import com.zyfzsi.ninebotdash.renderer.DashCanvas
import com.zyfzsi.ninebotdash.renderer.DashColor
import com.zyfzsi.ninebotdash.renderer.DashFontWeight
import com.zyfzsi.ninebotdash.renderer.DashRect
import com.zyfzsi.ninebotdash.renderer.DashScreenProfile
import com.zyfzsi.ninebotdash.renderer.DashTextAlign
import java.util.Locale
import kotlin.math.max
import kotlin.math.min
import kotlin.math.round
import kotlin.math.roundToInt

/**
 * Safety alert categories monitored by [SafetyGuardianState].
 * Exact 1:1 port of iOS `SafetyAlertKind`.
 */
enum class SafetyAlertKind(val rawValue: String, val priority: Int) {
    BMS_PROTECTION_FLAG("bms_protection_flag", 100),
    BMS_MOS_OVER_TEMP("bms_mos_over_temp", 90),
    BMS_CELL_OVER_TEMP("bms_cell_over_temp", 85),
    TIRE_PRESSURE_LOW("tire_pressure_low", 80),
    TIRE_OVER_TEMP("tire_over_temp", 75),
    TIRE_PRESSURE_HIGH("tire_pressure_high", 70),
    BMS_VOLTAGE_SAG("bms_voltage_sag", 65),
    BMS_CELL_DELTA_HIGH("bms_cell_delta_high", 60)
}

enum class SafetyAlertSeverity(val level: Int) {
    WARNING(1),
    CRITICAL(2)
}

/** Active safety alert capsule rendered at the top of the dashboard. */
data class SafetyAlertEvent(
    val kind: SafetyAlertKind,
    val severity: SafetyAlertSeverity,
    val title: String,
    val detail: String,
    val triggeredAt: Double
) {
    val bannerText: String
        get() = if (detail.isEmpty()) title else "$title · $detail"
}

/** Evaluation output pairing the active alert with its current fade alpha. */
data class SafetyAlertPresentation(
    val alert: SafetyAlertEvent,
    val alpha: Double
)

/** User-configurable thresholds and switches for [SafetyGuardianState]. */
data class SafetyGuardianConfig(
    val isEnabled: Boolean = true,
    val bmsAlertsEnabled: Boolean = true,
    val tpmsAlertsEnabled: Boolean = true,

    // YYBMS thresholds
    val cellDeltaThresholdMv: Int = 50,
    val cellTempThresholdC: Double = 55.0,
    val mosTempThresholdC: Double = 75.0,
    val voltageSagDropVolts: Double = 5.0,
    val voltageSagMinDischargeAmps: Double = 25.0,
    val checkProtectionFlags: Boolean = true,

    // Factory Ninebot TPMS thresholds
    val tireLowBar: Double = 1.8,
    val tireHighBar: Double = 3.2,
    val tireTempThresholdC: Double = 65.0,

    // Anti-flicker timing
    val displayDurationSec: Double = 5.0,
    val debounceSec: Double = 1.5,
    val cooldownSec: Double = 30.0
)

/** Thread-safe global configuration for [SafetyGuardianState]. */
object GlobalSafetyGuardian {
    private val lock = Any()
    private var _config: SafetyGuardianConfig = SafetyGuardianConfig()

    var config: SafetyGuardianConfig
        get() = synchronized(lock) { _config }
        set(value) {
            synchronized(lock) { _config = value }
        }

    var isEnabled: Boolean
        get() = synchronized(lock) { _config.isEnabled }
        set(value) {
            synchronized(lock) { _config = _config.copy(isEnabled = value) }
        }
}

/**
 * Evaluates YYBMS & factory TPMS safety conditions with debounce/cooldown and renders
 * a zero-footprint-when-idle translucent capsule at the top of any [DashCanvas].
 * Exact 1:1 port of iOS `SafetyGuardianState`.
 */
class SafetyGuardianState {
    private val lock = Any()

    // Voltage sag baseline tracking (rolling recent unloaded/low-load voltage)
    private var voltageBaseline: Double? = null
    private var lastEvaluateTimestamp: Double? = null

    // Debounce & cooldown maps per alert kind
    private val pendingSinceByKind = mutableMapOf<SafetyAlertKind, Double>()
    private val cooldownUntilByKind = mutableMapOf<SafetyAlertKind, Double>()

    // Currently visible alert capsule
    private var activeAlert: SafetyAlertEvent? = null
    private var activeAlertExpiresAt: Double = 0.0

    fun reset() {
        synchronized(lock) {
            voltageBaseline = null
            lastEvaluateTimestamp = null
            pendingSinceByKind.clear()
            cooldownUntilByKind.clear()
            activeAlert = null
            activeAlertExpiresAt = 0.0
        }
    }

    val currentActiveAlert: SafetyAlertEvent?
        get() = synchronized(lock) { activeAlert }

    /** Evaluates current telemetry and returns the alert to display right now (or `null` for 0 footprint). */
    fun evaluate(
        snapshot: TelemetrySnapshot,
        bms: BMSTelemetry?,
        bmsConnected: Boolean,
        config: SafetyGuardianConfig = GlobalSafetyGuardian.config,
        atTimestampSec: Double
    ): SafetyAlertPresentation? {
        return synchronized(lock) {
            if (!config.isEnabled) {
                activeAlert = null
                activeAlertExpiresAt = 0.0
                pendingSinceByKind.clear()
                return@synchronized null
            }

            // Backward clock jump guard
            val lastTs = lastEvaluateTimestamp
            if (lastTs != null && atTimestampSec < lastTs) {
                voltageBaseline = null
                pendingSinceByKind.clear()
                cooldownUntilByKind.clear()
                activeAlert = null
                activeAlertExpiresAt = 0.0
            }
            lastEvaluateTimestamp = atTimestampSec

            // Expire active alert after displayDurationSec and start its cooldown
            val current = activeAlert
            if (current != null && atTimestampSec >= activeAlertExpiresAt) {
                cooldownUntilByKind[current.kind] = atTimestampSec + max(1.0, config.cooldownSec)
                activeAlert = null
                activeAlertExpiresAt = 0.0
            }

            // Collect all currently violated conditions
            val candidates = detectCandidatesLocked(
                snapshot = snapshot,
                bms = bms,
                bmsConnected = bmsConnected,
                config = config,
                atTimestampSec = atTimestampSec
            )
            val activeKinds = candidates.map { it.kind }.toSet()

            // Clear debounce timers for conditions that resolved
            val keysToRemove = pendingSinceByKind.keys.filter { it !in activeKinds }
            for (kind in keysToRemove) {
                pendingSinceByKind.remove(kind)
            }

            // Check which candidates pass debounce & cooldown
            val readyCandidates = mutableListOf<SafetyAlertEvent>()
            for (candidate in candidates) {
                if (activeAlert?.kind == candidate.kind) {
                    continue
                }
                val coolUntil = cooldownUntilByKind[candidate.kind]
                if (coolUntil != null && atTimestampSec < coolUntil) {
                    continue
                }
                val since = pendingSinceByKind[candidate.kind]
                if (since != null) {
                    if (atTimestampSec - since >= max(0.0, config.debounceSec)) {
                        readyCandidates.add(candidate)
                    }
                } else {
                    pendingSinceByKind[candidate.kind] = atTimestampSec
                    if (config.debounceSec <= 0.0) {
                        readyCandidates.add(candidate)
                    }
                }
            }

            // Pick highest-priority ready candidate; preempt active alert only if strictly higher priority
            val best = readyCandidates.maxByOrNull { it.kind.priority }
            if (best != null) {
                val curActive = activeAlert
                if (curActive == null || best.kind.priority > curActive.kind.priority) {
                    if (curActive != null) {
                        cooldownUntilByKind[curActive.kind] = atTimestampSec + max(1.0, config.cooldownSec)
                        CustomDiagnosticLogStore.shared.log(
                            CustomDiagLevel.WARN,
                            CustomDiagModule.GUARD_HUD,
                            "safety_alert_preempted",
                            kv = mapOf(
                                "prev" to curActive.kind.rawValue,
                                "next" to best.kind.rawValue,
                                "severity" to best.severity.name
                            )
                        )
                    } else {
                        CustomDiagnosticLogStore.shared.log(
                            CustomDiagLevel.WARN,
                            CustomDiagModule.GUARD_HUD,
                            "safety_alert_triggered",
                            kv = mapOf(
                                "kind" to best.kind.rawValue,
                                "severity" to best.severity.name,
                                "detail" to best.detail
                            )
                        )
                    }
                    activeAlert = best
                    activeAlertExpiresAt = atTimestampSec + max(1.0, config.displayDurationSec)
                    pendingSinceByKind.remove(best.kind)
                }
            }

            val showing = activeAlert ?: return@synchronized null
            val elapsed = max(0.0, atTimestampSec - showing.triggeredAt)
            val remaining = max(0.0, activeAlertExpiresAt - atTimestampSec)
            val fadeIn = min(1.0, 0.25 + elapsed / 0.25)
            val fadeOut = min(1.0, remaining / 0.40)
            val alpha = max(0.0, min(1.0, min(fadeIn, fadeOut)))
            SafetyAlertPresentation(alert = showing, alpha = alpha)
        }
    }

    /** Evaluates safety alerts and draws the top capsule on [canvas] only when an alert is active. */
    fun evaluateAndDrawIfNeeded(
        canvas: DashCanvas,
        snapshot: TelemetrySnapshot,
        bms: BMSTelemetry?,
        bmsConnected: Boolean,
        isLightTheme: Boolean,
        config: SafetyGuardianConfig = GlobalSafetyGuardian.config
    ) {
        val ts = snapshot.timestampMs / 1000.0
        val result = evaluate(
            snapshot = snapshot,
            bms = bms,
            bmsConnected = bmsConnected,
            config = config,
            atTimestampSec = ts
        ) ?: return
        draw(
            canvas = canvas,
            alert = result.alert,
            alpha = result.alpha,
            isLightTheme = isLightTheme
        )
    }

    // MARK: - Detection (lock held)

    private fun detectCandidatesLocked(
        snapshot: TelemetrySnapshot,
        bms: BMSTelemetry?,
        bmsConnected: Boolean,
        config: SafetyGuardianConfig,
        atTimestampSec: Double
    ): List<SafetyAlertEvent> {
        val result = mutableListOf<SafetyAlertEvent>()

        // 1. YYBMS safety checks
        if (config.bmsAlertsEnabled && bmsConnected && bms != null) {
            if (config.checkProtectionFlags && bms.faultCode != 0L) {
                val detail = if (!bms.faultSummary.isNullOrEmpty()) {
                    bms.faultSummary!!
                } else {
                    String.format(Locale.US, "故障码 0x%X", bms.faultCode)
                }
                result.add(
                    SafetyAlertEvent(
                        kind = SafetyAlertKind.BMS_PROTECTION_FLAG,
                        severity = SafetyAlertSeverity.CRITICAL,
                        title = "电池保护告警",
                        detail = detail,
                        triggeredAt = atTimestampSec
                    )
                )
            }

            val mosT = bms.mosfetTempC
            if (mosT != null && mosT.isFinite() && mosT > config.mosTempThresholdC) {
                result.add(
                    SafetyAlertEvent(
                        kind = SafetyAlertKind.BMS_MOS_OVER_TEMP,
                        severity = SafetyAlertSeverity.CRITICAL,
                        title = "MOS 温度过高",
                        detail = "${mosT.roundToInt()}℃",
                        triggeredAt = atTimestampSec
                    )
                )
            }

            val maxCellT = bms.temperaturesC.filter { it.isFinite() && it > -40.0 && it < 150.0 }.maxOrNull()
            if (maxCellT != null && maxCellT > config.cellTempThresholdC) {
                result.add(
                    SafetyAlertEvent(
                        kind = SafetyAlertKind.BMS_CELL_OVER_TEMP,
                        severity = SafetyAlertSeverity.CRITICAL,
                        title = "电芯温度过高",
                        detail = "${maxCellT.roundToInt()}℃",
                        triggeredAt = atTimestampSec
                    )
                )
            }

            val deltaMv = bms.deltaCellMillivolts
            if (deltaMv != null && deltaMv > config.cellDeltaThresholdMv) {
                result.add(
                    SafetyAlertEvent(
                        kind = SafetyAlertKind.BMS_CELL_DELTA_HIGH,
                        severity = SafetyAlertSeverity.WARNING,
                        title = "单体压差过大",
                        detail = "$deltaMv mV",
                        triggeredAt = atTimestampSec
                    )
                )
            }

            // High-current discharge voltage sag detection
            val packV = bms.packVoltageVolts
            if (packV != null && packV.isFinite() && packV >= 20.0) {
                // In BMSTelemetry, currentAmps < 0 means discharging
                val cur = bms.currentAmps
                val pwr = bms.dischargePowerWatts
                val dischargeAmps = when {
                    cur != null && cur.isFinite() -> max(0.0, -cur)
                    pwr != null && pwr.isFinite() && pwr > 0.0 -> pwr / packV
                    else -> 0.0
                }

                if (dischargeAmps < config.voltageSagMinDischargeAmps * 0.5) {
                    // Track gentle resting/light-load baseline
                    val base = voltageBaseline
                    voltageBaseline = if (base != null) base * 0.85 + packV * 0.15 else packV
                } else if (dischargeAmps >= config.voltageSagMinDischargeAmps) {
                    val base = voltageBaseline
                    if (base != null) {
                        val drop = base - packV
                        if (drop > config.voltageSagDropVolts) {
                            result.add(
                                SafetyAlertEvent(
                                    kind = SafetyAlertKind.BMS_VOLTAGE_SAG,
                                    severity = SafetyAlertSeverity.WARNING,
                                    title = "大电流压降异常",
                                    detail = String.format(Locale.US, "-%.1fV (%.0fA)", drop, dischargeAmps),
                                    triggeredAt = atTimestampSec
                                )
                            )
                        }
                    }
                }
            }
        }

        // 2. Factory Ninebot TPMS checks (skip demo sample preview)
        val tpms = snapshot.tirePressure
        if (config.tpmsAlertsEnabled && tpms.hasSamples && !tpms.isSamplePreview) {
            val pressures = buildList {
                tpms.frontPressureBar?.let { if (it.isFinite() && it > 0.1) add("前轮" to it) }
                tpms.rearPressureBar?.let { if (it.isFinite() && it > 0.1) add("后轮" to it) }
            }

            val lowest = pressures.minByOrNull { it.second }
            if (lowest != null && lowest.second < config.tireLowBar) {
                result.add(
                    SafetyAlertEvent(
                        kind = SafetyAlertKind.TIRE_PRESSURE_LOW,
                        severity = SafetyAlertSeverity.CRITICAL,
                        title = "${lowest.first}胎压过低",
                        detail = String.format(Locale.US, "%.2f bar", lowest.second),
                        triggeredAt = atTimestampSec
                    )
                )
            }

            val highest = pressures.maxByOrNull { it.second }
            if (highest != null && highest.second > config.tireHighBar) {
                result.add(
                    SafetyAlertEvent(
                        kind = SafetyAlertKind.TIRE_PRESSURE_HIGH,
                        severity = SafetyAlertSeverity.WARNING,
                        title = "${highest.first}胎压过高",
                        detail = String.format(Locale.US, "%.2f bar", highest.second),
                        triggeredAt = atTimestampSec
                    )
                )
            }

            val temps = buildList {
                tpms.frontTemperatureC?.let { if (it.isFinite() && it > -40.0 && it < 150.0) add("前轮" to it) }
                tpms.rearTemperatureC?.let { if (it.isFinite() && it > -40.0 && it < 150.0) add("后轮" to it) }
            }

            val hottest = temps.maxByOrNull { it.second }
            if (hottest != null && hottest.second > config.tireTempThresholdC) {
                result.add(
                    SafetyAlertEvent(
                        kind = SafetyAlertKind.TIRE_OVER_TEMP,
                        severity = SafetyAlertSeverity.WARNING,
                        title = "${hottest.first}胎温过高",
                        detail = "${hottest.second.roundToInt()}℃",
                        triggeredAt = atTimestampSec
                    )
                )
            }
        }

        return result
    }

    companion object {
        /** Computes the top-center capsule rectangle clear of the top inset and Ninebot floating keepout. */
        fun capsuleRect(screen: DashScreenProfile, textLength: Int): DashRect {
            val w = max(320.0, screen.width)
            val estimatedW = min(w - 36.0, max(210.0, textLength.toDouble() * 10.2 + 54.0))
            val h = 32.0
            var y = max(10.0, screen.topInset + 6.0)
            val x = round((w - estimatedW) * 0.5)

            val keepout = screen.floatingKeepout
            if (keepout != null) {
                val candidate = DashRect(x = x, y = y, width = estimatedW, height = h)
                val overlapsX = candidate.minX < keepout.maxX + 6.0 && candidate.maxX > keepout.minX - 6.0
                val overlapsY = candidate.minY < keepout.maxY + 6.0 && candidate.maxY > keepout.minY - 6.0
                if (overlapsX && overlapsY) {
                    y = keepout.maxY + 6.0
                }
            }
            return DashRect(x = x, y = y, width = estimatedW, height = h)
        }

        fun draw(
            canvas: DashCanvas,
            alert: SafetyAlertEvent,
            alpha: Double,
            isLightTheme: Boolean
        ) {
            if (alpha <= 0.01) return
            val text = alert.bannerText
            val rect = capsuleRect(canvas.screen, text.length)

            val isCritical = alert.severity == SafetyAlertSeverity.CRITICAL
            val accent: DashColor
            val fill: DashColor
            val stroke: DashColor
            val textColor: DashColor

            if (isLightTheme) {
                accent = if (isCritical) {
                    DashColor(r = 220.0, g = 38.0, b = 38.0, a = alpha)
                } else {
                    DashColor(r = 217.0, g = 119.0, b = 6.0, a = alpha)
                }
                fill = if (isCritical) {
                    DashColor(r = 254.0, g = 242.0, b = 242.0, a = 0.94 * alpha)
                } else {
                    DashColor(r = 255.0, g = 251.0, b = 235.0, a = 0.94 * alpha)
                }
                stroke = if (isCritical) {
                    DashColor(r = 239.0, g = 68.0, b = 68.0, a = 0.90 * alpha)
                } else {
                    DashColor(r = 245.0, g = 158.0, b = 11.0, a = 0.90 * alpha)
                }
                textColor = if (isCritical) {
                    DashColor(r = 153.0, g = 27.0, b = 27.0, a = alpha)
                } else {
                    DashColor(r = 146.0, g = 64.0, b = 14.0, a = alpha)
                }
            } else {
                accent = if (isCritical) {
                    DashColor(r = 255.0, g = 79.0, b = 79.0, a = alpha)
                } else {
                    DashColor(r = 255.0, g = 179.0, b = 48.0, a = alpha)
                }
                fill = if (isCritical) {
                    DashColor(r = 56.0, g = 14.0, b = 18.0, a = 0.90 * alpha)
                } else {
                    DashColor(r = 52.0, g = 34.0, b = 10.0, a = 0.90 * alpha)
                }
                stroke = DashColor(r = accent.r, g = accent.g, b = accent.b, a = 0.85 * alpha)
                textColor = DashColor(r = 255.0, g = 255.0, b = 255.0, a = 0.96 * alpha)
            }

            canvas.save()
            canvas.drawPill(rect = rect, fill = fill, stroke = stroke, radius = rect.height * 0.5)
            canvas.fillCircle(
                cx = rect.minX + 16.0,
                cy = rect.midY,
                radius = 4.5,
                color = accent
            )
            canvas.drawText(
                text = text,
                x = rect.minX + 28.0,
                y = rect.midY,
                size = 12.5,
                weight = DashFontWeight.BOLD,
                color = textColor,
                align = DashTextAlign.LEFT,
                monoDigits = true
            )
            canvas.restore()
        }
    }
}

// Copyright (c) 2026 Fancy (zyfzsi) <https://github.com/zyfzsi/NinebotDash>
// SPDX-License-Identifier: GPL-3.0-only
// Licensed under the GNU General Public License v3.0 with additional terms under Section 7 (see NOTICE).

package com.zyfzsi.ninebotdash.core.controller

import com.zyfzsi.ninebotdash.core.ble.VehicleBLETelemetry
import com.zyfzsi.ninebotdash.core.custom.CustomDiagModule
import com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticLogStore
import com.zyfzsi.ninebotdash.core.custom.HallGPSSpeedCalibrator
import com.zyfzsi.ninebotdash.core.telemetry.NinebotRangeMode
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySnapshot
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySource
import com.zyfzsi.ninebotdash.core.telemetry.VehicleGearReading
import java.util.Locale
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/** Authoritative source of the arbitrated `vehiclePowerWatts` field in `TelemetrySnapshot`. */
enum class TelemetryPowerSource(val rawValue: String) {
    EXTERNAL_CONTROLLER("external_controller"),
    VEHICLE_BLE("vehicle_ble"),
    SMART_BMS("smart_bms"),
    NONE("none")
}

/**
 * Stateless telemetry arbitration across Phone GPS+IMU, Ninebot BLE, and External Controller BLE.
 * Exact 1:1 Kotlin port of Swift `TelemetrySourceArbiter.swift`.
 */
object TelemetrySourceArbiter {
    const val DEFAULT_CONTROLLER_BASE_LAG_SEC = 0.55

    @Volatile
    private var lastLoggedTelemetrySource: TelemetrySource? = null

    @Volatile
    private var lastLoggedPowerSource: TelemetryPowerSource? = null

    data class Result(
        val snapshot: TelemetrySnapshot,
        val rawDirectSpeedForDiag: Double?,
        val compensatedDirectSpeedForDiag: Double?,
        val directSpeedAgeSec: Double?,
        val activeDirectSpeedHz: Double,
        val sourceSwitchReason: String?,
        val controllerOwnsSpeedAndPower: Boolean,
        val effectiveBleConnectedForBattery: Boolean,
        val effectiveBleBatteryPercent: Int?,
        val effectiveBleVoltageVolts: Double?,
        val effectiveBlePowerWatts: Double?,
        val updatedLastHistoryUptimeSec: Double,
        val powerSource: TelemetryPowerSource = TelemetryPowerSource.NONE,
        val powerAgeSec: Double? = null
    )

    fun merge(
        baseGpsSnapshot: TelemetrySnapshot,
        nowUptimeSec: Double,
        nowWallMs: Long = System.currentTimeMillis(),
        preferNinebotBLE: Boolean,
        ninebotConnected: Boolean,
        ninebotTelemetry: VehicleBLETelemetry,
        ninebotSpeedHz: Double,
        ninebotRangeMode: NinebotRangeMode = NinebotRangeMode.STANDARD,
        controllerEnabled: Boolean,
        useControllerSpeed: Boolean,
        controllerConnected: Boolean,
        controllerTelemetry: ExternalControllerTelemetry,
        controllerSpeedHz: Double,
        controllerImuDeltaKmh: Double = 0.0,
        bmsPowerFallbackWatts: Double? = null,
        bmsPeakPowerWatts: Double = 0.0,
        bmsPeakRegenWatts: Double = 0.0,
        bmsUpdatedUptimeSec: Double? = null,
        bmsMaxAgeSec: Double = 5.0,
        ninebotSpeedMultiplier: Double = 1.0,
        ninebotSpeedLeadDeltaKmh: Double = 0.0,
        speedHistory: MutableList<Double>,
        lastHistoryUptimeSec: Double
    ): Result {
        val activeControllerConnected = controllerEnabled && controllerConnected
        var snap = baseGpsSnapshot.copy(bleConnected = activeControllerConnected || ninebotConnected)
        var nextHistoryUptime = lastHistoryUptimeSec
        val freshNinebot = if (ninebotConnected) ninebotTelemetry.freshReadings(nowUptimeSec) else VehicleBLETelemetry()

        if (ninebotConnected) {
            snap = snap.copy(
                vehicleRangeKm = freshNinebot.preferredRangeKm(ninebotRangeMode),
                vehicleMainPowerOn = freshNinebot.effectiveVehiclePoweredOn,
                tirePressure = freshNinebot.tirePressure,
                vehicleTripDistanceKm = freshNinebot.tripDistanceKm,
                vehicleRunningTimeSec = freshNinebot.tripDurationSec,
                tripDistanceKm = if (!activeControllerConnected && freshNinebot.tripDistanceKm != null) freshNinebot.tripDistanceKm else snap.tripDistanceKm,
                tripDurationSec = if (!activeControllerConnected && freshNinebot.tripDurationSec != null) freshNinebot.tripDurationSec else snap.tripDurationSec
            )
        }

        // Gear is strictly read from Ninebot vehicle BLE `DIS 0x01:0x09` — never from external motor controllers.
        val resolvedGear = if (ninebotConnected) {
            freshNinebot.gearReading
        } else {
            VehicleGearReading()
        }
        snap = snap.copy(vehicleGear = resolvedGear)

        // Freshness-gated BMS power fallback: stale BMS readings must NEVER leak into `vehiclePowerWatts`.
        val bmsPowerAgeSec: Double? = bmsUpdatedUptimeSec?.let { max(0.0, nowUptimeSec - it) }
        val bmsPowerFresh: Boolean = run {
            val bmsWatts = bmsPowerFallbackWatts
            if (bmsWatts == null || !bmsWatts.isFinite()) return@run false
            val updatedAt = bmsUpdatedUptimeSec
            if (updatedAt != null) {
                val age = nowUptimeSec - updatedAt
                age.isFinite() && age >= -1.0 && age <= max(0.5, bmsMaxAgeSec)
            } else {
                true
            }
        }
        val freshBmsPowerFallbackWatts: Double? = if (bmsPowerFresh) bmsPowerFallbackWatts else null

        val resolvedPowerSource: TelemetryPowerSource
        val resolvedPowerAgeSec: Double?
        val ctrlWatts = controllerTelemetry.powerWatts
        val nbWatts = freshNinebot.powerWatts

        if (activeControllerConnected && ctrlWatts != null && ctrlWatts.isFinite()) {
            snap = snap.copy(
                vehiclePowerWatts = ctrlWatts,
                peakPowerWatts = max(controllerTelemetry.peakPowerWatts, ninebotTelemetry.peakPowerWatts),
                peakRegenWatts = min(controllerTelemetry.peakRegenWatts, ninebotTelemetry.peakRegenWatts)
            )
            resolvedPowerSource = TelemetryPowerSource.EXTERNAL_CONTROLLER
            resolvedPowerAgeSec = controllerTelemetry.lastSpeedUpdatedUptimeSec?.let { max(0.0, nowUptimeSec - it) }
                ?: controllerTelemetry.lastUpdatedMs?.let { max(0.0, (nowWallMs - it) / 1000.0) }
        } else if (ninebotConnected && nbWatts != null && nbWatts.isFinite()) {
            snap = snap.copy(
                vehiclePowerWatts = nbWatts,
                peakPowerWatts = ninebotTelemetry.peakPowerWatts,
                peakRegenWatts = ninebotTelemetry.peakRegenWatts
            )
            resolvedPowerSource = TelemetryPowerSource.VEHICLE_BLE
            resolvedPowerAgeSec = ninebotTelemetry.lastPowerUpdatedUptimeSec?.let { max(0.0, nowUptimeSec - it) }
        } else if (freshBmsPowerFallbackWatts != null) {
            snap = snap.copy(
                vehiclePowerWatts = freshBmsPowerFallbackWatts,
                peakPowerWatts = max(snap.peakPowerWatts, max(bmsPeakPowerWatts, max(0.0, freshBmsPowerFallbackWatts))),
                peakRegenWatts = min(snap.peakRegenWatts, min(bmsPeakRegenWatts, min(0.0, freshBmsPowerFallbackWatts)))
            )
            resolvedPowerSource = TelemetryPowerSource.SMART_BMS
            resolvedPowerAgeSec = bmsPowerAgeSec
        } else if (ninebotConnected) {
            snap = snap.copy(
                vehiclePowerWatts = null,
                peakPowerWatts = ninebotTelemetry.peakPowerWatts,
                peakRegenWatts = ninebotTelemetry.peakRegenWatts
            )
            resolvedPowerSource = TelemetryPowerSource.NONE
            resolvedPowerAgeSec = null
        } else {
            snap = snap.copy(vehiclePowerWatts = null)
            resolvedPowerSource = TelemetryPowerSource.NONE
            resolvedPowerAgeSec = null
        }

        val ctrlSpeedAge: Double? = if (activeControllerConnected) {
            controllerTelemetry.speedAgeSec(nowUptimeSec, nowWallMs)
        } else {
            null
        }
        val freshCtrlSpeed: Double? = if (activeControllerConnected && useControllerSpeed) {
            controllerTelemetry.freshSpeedKmh(nowUptimeSec, nowWallMs)
        } else {
            null
        }

        val nbSpeedAge: Double? = if (ninebotConnected) {
            ninebotTelemetry.lastSpeedUpdatedUptimeSec?.let { max(0.0, nowUptimeSec - it) }
                ?: ninebotTelemetry.lastSpeedUpdatedMs?.let { max(0.0, (nowWallMs - it) / 1000.0) }
        } else {
            null
        }
        val nbSpeedFresh = nbSpeedAge != null && nbSpeedAge < 6.0

        var rawDirectSpeed: Double? = null
        var compensatedDirectSpeed: Double? = null
        var directSpeedAge: Double? = null
        var activeHz = 0.0
        val switchReason: String
        var ctrlOwnsSpeed = false

        if (freshCtrlSpeed != null) {
            val ctrlSpeed = freshCtrlSpeed
            val appliedImuDelta = computeSafeControllerLeadDelta(
                rawSpeedKmh = ctrlSpeed,
                powerWatts = controllerTelemetry.powerWatts,
                rawImuDeltaKmh = controllerImuDeltaKmh
            )
            var effectiveSpeed = max(0.0, ctrlSpeed + appliedImuDelta)
            if (ctrlSpeed < 0.8 && appliedImuDelta < 0.0) {
                effectiveSpeed = 0.0
            }

            rawDirectSpeed = ctrlSpeed
            compensatedDirectSpeed = effectiveSpeed
            directSpeedAge = ctrlSpeedAge
            activeHz = controllerSpeedHz
            ctrlOwnsSpeed = true
            nextHistoryUptime = appendHistory(speedHistory, nextHistoryUptime, effectiveSpeed, nowUptimeSec)
            snap = snap.copy(
                telemetrySource = TelemetrySource.EXTERNAL_CONTROLLER,
                speedKmh = effectiveSpeed,
                maxSpeedKmh = max(controllerTelemetry.tripMaxSpeedKmh, max(ctrlSpeed, effectiveSpeed)),
                avgSpeedKmh = if (controllerTelemetry.tripDurationSec >= 1.0) controllerTelemetry.tripAvgSpeedKmh else snap.avgSpeedKmh,
                tripDistanceKm = if (controllerTelemetry.tripDurationSec >= 1.0) controllerTelemetry.tripDistanceKm else snap.tripDistanceKm,
                tripDurationSec = if (controllerTelemetry.tripDurationSec >= 1.0) controllerTelemetry.tripDurationSec else snap.tripDurationSec,
                speedHistory = speedHistory.toList()
            )
            switchReason = "已切换为外接控制器实时车速"
        } else if (ninebotConnected && preferNinebotBLE && nbSpeedFresh && freshNinebot.speedKmh != null) {
            val nbSpeed = freshNinebot.speedKmh
            val safeScale = HallGPSSpeedCalibrator.clampMultiplier(ninebotSpeedMultiplier)
            val calibratedSpeed = max(0.0, nbSpeed * safeScale + ninebotSpeedLeadDeltaKmh)
            rawDirectSpeed = nbSpeed
            compensatedDirectSpeed = calibratedSpeed
            directSpeedAge = nbSpeedAge
            activeHz = ninebotSpeedHz
            nextHistoryUptime = appendHistory(speedHistory, nextHistoryUptime, calibratedSpeed, nowUptimeSec)
            snap = snap.copy(
                telemetrySource = TelemetrySource.VEHICLE_BLE,
                speedKmh = calibratedSpeed,
                maxSpeedKmh = max(freshNinebot.tripMaxSpeedKmh?.let { it * safeScale } ?: snap.maxSpeedKmh, calibratedSpeed),
                avgSpeedKmh = freshNinebot.tripAvgSpeedKmh?.let { it * safeScale } ?: snap.avgSpeedKmh,
                tripDistanceKm = freshNinebot.tripDistanceKm ?: snap.tripDistanceKm,
                tripDurationSec = freshNinebot.tripDurationSec ?: snap.tripDurationSec,
                speedHistory = speedHistory.toList()
            )
            switchReason = "已切换为九号蓝牙实时车速"
        } else if (activeControllerConnected && !useControllerSpeed) {
            switchReason = "外接控制器已关闭车速接管，使用手机测速（保留控制器实时功率与电压）"
        } else if (activeControllerConnected && ctrlSpeedAge != null && ctrlSpeedAge >= ExternalControllerTelemetry.SPEED_FRESHNESS_SEC) {
            switchReason = String.format(Locale.US, "控制器车速超过 %.1fs 未更新，临时回退手机测速", ctrlSpeedAge)
        } else if (ninebotConnected && !preferNinebotBLE) {
            switchReason = "已切换为 GPS+IMU（设置中关闭了蓝牙优先）"
        } else if (ninebotConnected && nbSpeedAge != null && nbSpeedAge >= 6.0) {
            switchReason = String.format(Locale.US, "BLE 车速超过 %.1fs 未更新，临时回退 GPS+IMU", nbSpeedAge)
        } else if (activeControllerConnected || ninebotConnected) {
            switchReason = "等待蓝牙首个车速回包，暂用 GPS+IMU"
        } else {
            switchReason = "蓝牙未连接，使用 GPS+IMU"
        }

        val ctrlVoltage = if (activeControllerConnected) controllerTelemetry.packVoltageVolts else null
        val nbVoltage = if (ninebotConnected) freshNinebot.packVoltageVolts else null
        val effectiveVoltage = ctrlVoltage ?: nbVoltage

        val ctrlPower = if (activeControllerConnected) controllerTelemetry.powerWatts else null
        val nbPower = if (ninebotConnected) freshNinebot.powerWatts else null
        val effectivePower = ctrlPower ?: nbPower

        val ctrlSoc = if (activeControllerConnected) controllerTelemetry.batteryPercent?.takeIf { it > 0 } else null
        val nbSoc = if (ninebotConnected) freshNinebot.batteryPercent?.takeIf { it > 0 } else null
        val effectiveSoc = ctrlSoc ?: nbSoc

        if (!baseGpsSnapshot.isSimulated && baseGpsSnapshot.telemetrySource != TelemetrySource.DEMO) {
            val prevSource = lastLoggedTelemetrySource
            if (prevSource != snap.telemetrySource) {
                lastLoggedTelemetrySource = snap.telemetrySource
                if (prevSource != null) {
                    CustomDiagnosticLogStore.shared.info(
                        module = CustomDiagModule.SCHED,
                        event = "telemetry_source_switched",
                        message = "遥测数据源切换 ${prevSource.name} -> ${snap.telemetrySource.name}",
                        kv = mapOf(
                            "from" to prevSource.name,
                            "to" to snap.telemetrySource.name,
                            "reason" to switchReason
                        )
                    )
                }
            }
            val prevPower = lastLoggedPowerSource
            if (prevPower != resolvedPowerSource) {
                lastLoggedPowerSource = resolvedPowerSource
                if (prevPower != null) {
                    CustomDiagnosticLogStore.shared.info(
                        module = CustomDiagModule.SCHED,
                        event = "power_source_switched",
                        message = "功率数据源切换 ${prevPower.rawValue} -> ${resolvedPowerSource.rawValue}",
                        kv = mapOf(
                            "from" to prevPower.rawValue,
                            "to" to resolvedPowerSource.rawValue
                        )
                    )
                }
            }
        }

        return Result(
            snapshot = snap,
            rawDirectSpeedForDiag = rawDirectSpeed,
            compensatedDirectSpeedForDiag = compensatedDirectSpeed,
            directSpeedAgeSec = directSpeedAge,
            activeDirectSpeedHz = activeHz,
            sourceSwitchReason = switchReason,
            controllerOwnsSpeedAndPower = ctrlOwnsSpeed && controllerTelemetry.powerWatts != null,
            effectiveBleConnectedForBattery = activeControllerConnected || ninebotConnected,
            effectiveBleBatteryPercent = effectiveSoc,
            effectiveBleVoltageVolts = effectiveVoltage,
            effectiveBlePowerWatts = effectivePower,
            updatedLastHistoryUptimeSec = nextHistoryUptime,
            powerSource = resolvedPowerSource,
            powerAgeSec = resolvedPowerAgeSec
        )
    }

    private fun computeSafeControllerLeadDelta(
        rawSpeedKmh: Double,
        powerWatts: Double?,
        rawImuDeltaKmh: Double
    ): Double {
        if (abs(rawImuDeltaKmh) < 0.35) return 0.0
        val clamped = rawImuDeltaKmh.coerceIn(-18.0, 18.0)
        val activeDrivePower = (powerWatts ?: 0.0) >= 120.0
        if (rawSpeedKmh < 0.4) {
            return if (clamped > 0.0 && activeDrivePower && clamped >= 0.6) min(clamped, 8.0) else 0.0
        }
        if (rawSpeedKmh < 2.0 && !activeDrivePower) {
            return clamped * (rawSpeedKmh / 2.0)
        }
        return clamped
    }

    private fun appendHistory(
        history: MutableList<Double>,
        lastAt: Double,
        speed: Double,
        now: Double
    ): Double {
        if (now - lastAt >= 0.4 || history.isEmpty()) {
            history.add(speed)
            while (history.size > 60) history.removeAt(0)
            return now
        }
        return lastAt
    }
}

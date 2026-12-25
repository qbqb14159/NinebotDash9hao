// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import com.zyfzsi.ninebotdash.core.ble.VehicleBLETelemetry
import com.zyfzsi.ninebotdash.core.bms.BMSTelemetry
import com.zyfzsi.ninebotdash.core.controller.ExternalControllerTelemetry
import com.zyfzsi.ninebotdash.core.controller.TelemetrySourceArbiter
import com.zyfzsi.ninebotdash.core.custom.CustomDiagLevel
import com.zyfzsi.ninebotdash.core.custom.CustomDiagModule
import com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticLogStore
import com.zyfzsi.ninebotdash.core.telemetry.NinebotRangeMode
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySnapshot
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySource
import java.util.Locale
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min

/**
 * Decoupled, renderer-independent live telemetry cadence & arbitration coordinator.
 * Exact 1:1 Kotlin port of Swift `LiveTelemetryScheduler.swift`.
 */
class LiveTelemetryScheduler(
    private val config: Config = Config(),
    private val sessionHub: CustomRideSessionHub = CustomRideSessionHub.shared
) {
    data class Config(
        val activeHz: Double = 10.0,
        val backgroundHz: Double = 1.0,
        val bmsMaxAgeSec: Double = 5.0
    ) {
        val clampedActiveHz: Double = min(30.0, max(1.0, activeHz))
        val clampedBackgroundHz: Double = min(5.0, max(0.5, backgroundHz))
        val clampedBmsMaxAgeSec: Double = max(0.5, bmsMaxAgeSec)
    }

    data class RawSampleInput(
        val baseGpsSnapshot: TelemetrySnapshot,
        val monotonicUptimeSec: Double,
        val wallTimestampSec: Double = System.currentTimeMillis() / 1000.0,
        val isDemoMode: Boolean = false,
        val isStreaming: Boolean = false,
        val preferNinebotBLE: Boolean = true,
        val ninebotConnected: Boolean = false,
        val onlineNinebotDeviceId: String? = null,
        val ninebotTelemetry: VehicleBLETelemetry = VehicleBLETelemetry(),
        val ninebotSpeedHz: Double = 10.0,
        val ninebotRangeMode: NinebotRangeMode = NinebotRangeMode.STANDARD,
        val controllerEnabled: Boolean = false,
        val useControllerSpeed: Boolean = false,
        val controllerConnected: Boolean = false,
        val controllerTelemetry: ExternalControllerTelemetry = ExternalControllerTelemetry(),
        val controllerSpeedHz: Double = 0.0,
        val controllerImuDeltaKmh: Double = 0.0,
        val bmsEnabled: Boolean = false,
        val bmsUsePowerFallback: Boolean = true,
        val bmsConnected: Boolean = false,
        val bmsTelemetry: BMSTelemetry = BMSTelemetry(),
        val onlineBmsDeviceId: String? = null,
        val ninebotSpeedMultiplier: Double = 1.0,
        val ninebotSpeedLeadDeltaKmh: Double = 0.0,
        val gpsSpeedValid: Boolean = true,
        val gpsAgeSeconds: Double? = null,
        val coordinateSample: LiveTrackCoordinateSample? = null,
        val stableDeviceId: String? = null,
        val configuredNominalVoltage: Double? = null
    )

    data class SampleResult(
        val arbitrated: TelemetrySourceArbiter.Result,
        val metrics: CustomEnergyMetrics,
        val didIngest: Boolean
    )

    private val lock = Any()
    private var _isRenderPaused: Boolean = false
    private var _lastSampledUptimeSec: Double? = null
    private var _nextTargetUptimeSec: Double? = null
    private val _speedHistory = ArrayList<Double>(64)
    private var _lastHistoryUptimeSec: Double = 0.0
    private var _latestArbitratedSnapshot: TelemetrySnapshot? = null
    private var _totalIngestedSamples: Int = 0
    private var _lastTelemetrySource: TelemetrySource? = null
    private var _lastBmsPowerStale: Boolean = false

    var isRenderPaused: Boolean
        get() = synchronized(lock) { _isRenderPaused }
        set(value) {
            val changed = synchronized(lock) {
                if (_isRenderPaused == value) return@synchronized false
                _isRenderPaused = value
                val last = _lastSampledUptimeSec
                if (last != null) {
                    _nextTargetUptimeSec = last + currentIntervalLocked()
                }
                true
            }
            if (changed) {
                val hz = if (value) config.clampedBackgroundHz else config.clampedActiveHz
                CustomDiagnosticLogStore.shared.log(
                    CustomDiagLevel.INFO,
                    CustomDiagModule.SCHED,
                    "cadence_switched",
                    kv = mapOf(
                        "paused" to value.toString(),
                        "hz" to String.format(Locale.US, "%.1f", hz)
                    )
                )
            }
        }

    private fun currentIntervalLocked(): Double {
        val hz = if (_isRenderPaused) config.clampedBackgroundHz else config.clampedActiveHz
        return 1.0 / hz
    }

    private fun jitterToleranceSec(interval: Double): Double = min(0.015, interval * 0.15)

    private fun advanceScheduleLocked(nowUptimeSec: Double) {
        val interval = currentIntervalLocked()
        _lastSampledUptimeSec = nowUptimeSec
        val prevTarget = _nextTargetUptimeSec
        _nextTargetUptimeSec = if (prevTarget == null) {
            nowUptimeSec + interval
        } else {
            val candidate = prevTarget + interval
            // Never catch up missed historical ticks after long stalls or deep sleep;
            // re-anchor forward to `now + interval` so we never double-integrate.
            if (candidate <= nowUptimeSec + 1e-6) {
                nowUptimeSec + interval
            } else {
                candidate
            }
        }
    }

    val currentIntervalSec: Double
        get() = synchronized(lock) { currentIntervalLocked() }

    val nextTargetUptimeSec: Double?
        get() = synchronized(lock) { _nextTargetUptimeSec }

    val totalIngestedSamples: Int
        get() = synchronized(lock) { _totalIngestedSamples }

    val latestReadOnlySnapshot: TelemetrySnapshot?
        get() = synchronized(lock) { _latestArbitratedSnapshot }

    fun isSampleDue(atMonotonicUptimeSec: Double): Boolean = synchronized(lock) {
        val nextTarget = _nextTargetUptimeSec ?: return@synchronized true
        val interval = currentIntervalLocked()
        atMonotonicUptimeSec + jitterToleranceSec(interval) >= nextTarget
    }

    /**
     * Computes milliseconds to sleep until the next absolute target deadline.
     * Used by `DashboardRuntime` to schedule single-shot ticks at 10 Hz foreground / 1 Hz background
     * without unnecessary 10 Hz background wakeups or double rate-limiting.
     */
    fun nextDelayMs(atMonotonicUptimeSec: Double): Long = synchronized(lock) {
        val nextTarget = _nextTargetUptimeSec ?: return@synchronized 0L
        val remainingSec = nextTarget - atMonotonicUptimeSec
        if (remainingSec <= 0.0) 0L else max(1L, ceil(remainingSec * 1000.0).toLong())
    }

    fun sampleAndIngest(raw: RawSampleInput): SampleResult = synchronized(lock) {
        val now = raw.monotonicUptimeSec
        val bmsMaxAge = config.clampedBmsMaxAgeSec

        val bmsPowerUpdatedAt = raw.bmsTelemetry.effectivePowerUpdatedUptimeSec
        val bmsFreshForArbiter = run {
            val p = raw.bmsTelemetry.dischargePowerWatts
            if (!raw.bmsEnabled || !raw.bmsUsePowerFallback || !raw.bmsConnected || p == null || !p.isFinite()) {
                return@run false
            }
            val updatedAt = bmsPowerUpdatedAt ?: return@run false
            val age = now - updatedAt
            age.isFinite() && age >= -1.0 && age <= bmsMaxAge
        }

        val bmsFallbackPower = if (bmsFreshForArbiter) raw.bmsTelemetry.dischargePowerWatts else null
        if (raw.bmsEnabled && raw.bmsUsePowerFallback && raw.bmsConnected) {
            val isStaleNow = !bmsFreshForArbiter && bmsPowerUpdatedAt != null
            if (isStaleNow && !_lastBmsPowerStale) {
                _lastBmsPowerStale = true
                val ageSec = bmsPowerUpdatedAt?.let { max(0.0, now - it) } ?: -1.0
                CustomDiagnosticLogStore.shared.log(
                    CustomDiagLevel.WARN,
                    CustomDiagModule.SCHED,
                    "bms_power_stale",
                    kv = mapOf(
                        "ageSec" to String.format(Locale.US, "%.2f", ageSec),
                        "maxAgeSec" to String.format(Locale.US, "%.1f", bmsMaxAge)
                    )
                )
            } else if (bmsFreshForArbiter && _lastBmsPowerStale) {
                _lastBmsPowerStale = false
                CustomDiagnosticLogStore.shared.log(
                    CustomDiagLevel.INFO,
                    CustomDiagModule.SCHED,
                    "bms_power_recovered"
                )
            }
        } else {
            _lastBmsPowerStale = false
        }

        val arb = TelemetrySourceArbiter.merge(
            baseGpsSnapshot = raw.baseGpsSnapshot,
            nowUptimeSec = now,
            nowWallMs = (raw.wallTimestampSec * 1000.0).toLong(),
            preferNinebotBLE = raw.preferNinebotBLE,
            ninebotConnected = raw.ninebotConnected,
            ninebotTelemetry = raw.ninebotTelemetry,
            ninebotSpeedHz = raw.ninebotSpeedHz,
            ninebotRangeMode = raw.ninebotRangeMode,
            controllerEnabled = raw.controllerEnabled,
            useControllerSpeed = raw.useControllerSpeed,
            controllerConnected = raw.controllerConnected,
            controllerTelemetry = raw.controllerTelemetry,
            controllerSpeedHz = raw.controllerSpeedHz,
            controllerImuDeltaKmh = raw.controllerImuDeltaKmh,
            bmsPowerFallbackWatts = bmsFallbackPower,
            bmsPeakPowerWatts = if (bmsFreshForArbiter) raw.bmsTelemetry.peakPowerWatts else 0.0,
            bmsPeakRegenWatts = if (bmsFreshForArbiter) raw.bmsTelemetry.peakRegenWatts else 0.0,
            bmsUpdatedUptimeSec = bmsPowerUpdatedAt,
            bmsMaxAgeSec = bmsMaxAge,
            ninebotSpeedMultiplier = raw.ninebotSpeedMultiplier,
            // SPEED-03 / QA-F1-02: Ride statistics and authoritative telemetry must never ingest display lead prediction delta.
            ninebotSpeedLeadDeltaKmh = 0.0,
            speedHistory = _speedHistory,
            lastHistoryUptimeSec = _lastHistoryUptimeSec
        )
        _lastHistoryUptimeSec = arb.updatedLastHistoryUptimeSec

        var finalSnap = arb.snapshot
        if (finalSnap.vehicleBatteryPercent == null) {
            finalSnap = finalSnap.copy(vehicleBatteryPercent = arb.effectiveBleBatteryPercent)
        }
        if (finalSnap.vehicleBatteryVoltage == null) {
            finalSnap = finalSnap.copy(vehicleBatteryVoltage = arb.effectiveBleVoltageVolts)
        }
        val finalArb = arb.copy(snapshot = finalSnap)
        _latestArbitratedSnapshot = finalSnap
        val prevSource = _lastTelemetrySource
        if (prevSource != finalSnap.telemetrySource) {
            _lastTelemetrySource = finalSnap.telemetrySource
            CustomDiagnosticLogStore.shared.log(
                CustomDiagLevel.INFO,
                CustomDiagModule.SCHED,
                "speed_source_switched",
                kv = mapOf(
                    "from" to (prevSource?.name ?: "NONE"),
                    "to" to finalSnap.telemetrySource.name,
                    "reason" to (arb.sourceSwitchReason ?: "")
                )
            )
        }

        if (raw.isDemoMode || finalSnap.isSimulated || finalSnap.telemetrySource == TelemetrySource.DEMO) {
            advanceScheduleLocked(now)
            return@synchronized SampleResult(
                arbitrated = finalArb,
                metrics = sessionHub.latestEnergyMetrics,
                didIngest = false
            )
        }

        // Pure freshness-gated Ninebot BLE readings for custom battery/odometer pipelines
        // (never consume synthesized fallback values from TelemetrySnapshot).
        val freshNinebotForCustom = if (raw.ninebotConnected) {
            raw.ninebotTelemetry.freshReadings(now)
        } else {
            VehicleBLETelemetry()
        }
        sessionHub.updateVehicleBLEBatteryState(
            connected = raw.ninebotConnected,
            deviceId = if (raw.ninebotConnected) raw.onlineNinebotDeviceId else null,
            rawSocPercent = if (raw.ninebotConnected) raw.ninebotTelemetry.batteryPercent else null,
            socUpdatedUptimeSec = if (raw.ninebotConnected) raw.ninebotTelemetry.lastBatteryUpdatedUptimeSec else null
        )

        advanceScheduleLocked(now)
        val input = LiveRideTelemetryInput(
            snapshot = finalSnap,
            monotonicUptimeSec = now,
            wallTimestampSec = raw.wallTimestampSec,
            isStreaming = raw.isStreaming,
            isLiveSession = true,
            gpsSpeedValid = raw.gpsSpeedValid,
            gpsAgeSeconds = raw.gpsAgeSeconds,
            deviceId = raw.stableDeviceId,
            bmsConnected = raw.bmsConnected,
            onlineBMSDeviceUUID = if (raw.bmsConnected) raw.onlineBmsDeviceId else null,
            ninebotBleConnected = raw.ninebotConnected,
            onlineNinebotDeviceUUID = if (raw.ninebotConnected) raw.onlineNinebotDeviceId else null,
            vehiclePowerState = VehiclePowerState.fromMainPowerOn(raw.ninebotTelemetry.effectiveVehiclePoweredOn),
            rawNinebotTripDistanceKm = if (raw.ninebotConnected) freshNinebotForCustom.tripDistanceKm else null,
            rawNinebotTripDistanceUpdatedUptime = if (raw.ninebotConnected && freshNinebotForCustom.tripDistanceKm != null) {
                raw.ninebotTelemetry.lastTripDistanceUpdatedUptimeSec
            } else {
                null
            },
            configuredNominalVoltage = raw.configuredNominalVoltage,
            powerSource = finalArb.powerSource,
            powerAgeSeconds = finalArb.powerAgeSec,
            coordinateSample = raw.coordinateSample,
            hallSpeedLeadDeltaKmh = 0.0
        )
        val metrics = sessionHub.ingestTelemetry(input)
        _totalIngestedSamples += 1
        SampleResult(
            arbitrated = finalArb,
            metrics = metrics,
            didIngest = true
        )
    }

    fun buildReadOnlySnapshot(fallback: TelemetrySnapshot): TelemetrySnapshot = synchronized(lock) {
        _latestArbitratedSnapshot ?: fallback
    }
}

// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import com.zyfzsi.ninebotdash.core.battery.BatteryChemistry
import com.zyfzsi.ninebotdash.core.bms.BMSLiveUpdateEnvelope
import com.zyfzsi.ninebotdash.core.bms.BMSTelemetry
import com.zyfzsi.ninebotdash.core.controller.TelemetryPowerSource
import com.zyfzsi.ninebotdash.core.custom.CoulombCrossCheckResult
import com.zyfzsi.ninebotdash.core.custom.EnergyCredibilityPolicy
import com.zyfzsi.ninebotdash.core.custom.GlobalNavigationEnergyOverlay
import com.zyfzsi.ninebotdash.core.custom.LiveBatteryEnergyInput
import com.zyfzsi.ninebotdash.core.custom.OdometerCalibrationConstants
import com.zyfzsi.ninebotdash.core.custom.RideAltitudeSource
import com.zyfzsi.ninebotdash.core.custom.RideBatteryProfileTarget
import com.zyfzsi.ninebotdash.core.custom.RideElevationAccumulator
import com.zyfzsi.ninebotdash.core.custom.RideSessionBatterySnapshotCoordinator
import com.zyfzsi.ninebotdash.core.custom.RideSessionOdometerAccumulator
import com.zyfzsi.ninebotdash.core.custom.RideTripOdometerSnapshot
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySnapshot
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySource
import java.util.Locale
import java.util.UUID
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.roundToLong

/**
 * Immutable rolling energy consumption & dynamic range metrics produced by [CustomRideSessionHub].
 * Exact 1:1 port of iOS `CustomEnergyMetrics`.
 */
data class CustomEnergyMetrics(
    /** Rolling 3–5 km energy consumption in Wh/km (`null` until >= 0.3 km is accumulated). */
    val whPerKm: Double? = null,
    /** Dynamic remaining range in km computed from remaining Wh / rolling Wh/km (`null` when unavailable). */
    val dynamicRangeKm: Double? = null,
    /** Total positive drive energy consumed in this session (Wh). */
    val consumedWh: Double = 0.0,
    /** Total regenerative braking energy recovered in this session (Wh). */
    val regenWh: Double = 0.0,
    /** Accumulated calibrated trip distance in this session (km). */
    val sessionDistanceKm: Double = 0.0,
    /** Distance span currently inside the rolling Wh/km window (km). */
    val windowDistanceKm: Double = 0.0,
    /** Observed vehicle 100m-quantized odometer delta for calibration cross-check only (never added to [sessionDistanceKm]). */
    val vehicleOdometerCheckDeltaKm: Double = 0.0
) {
    /**
     * Compact single-line label for the top-right header of [PowerWaveformOverlayState],
     * e.g. `"31 Wh/km · 剩 46 km"`, `"31 Wh/km · 剩 -- km"`, or `"-- Wh/km"`.
     */
    val compactOverlayLabel: String
        get() {
            val wh = whPerKm
            if (wh == null || !wh.isFinite() || wh <= 0.0) {
                return "-- Wh/km"
            }
            val whInt = wh.roundToInt()
            val range = dynamicRangeKm
            return if (range != null && range.isFinite() && range >= 0.0) {
                "$whInt Wh/km · 剩 ${range.roundToInt()} km"
            } else {
                "$whInt Wh/km · 剩 -- km"
            }
        }
}

/** Read-only snapshot consumed by [CustomOverlayHub.drawPostFrame] so rendering never mutates ride state. */
data class CustomRideOverlaySnapshot(
    val energyMetrics: CustomEnergyMetrics = CustomEnergyMetrics(),
    val bmsTelemetry: BMSTelemetry? = null,
    val bmsConnected: Boolean = false,
    val bmsIsFresh: Boolean = false
)

/**
 * User-confirmed per-device battery pack specification persisted strictly by stable device ID
 * (BLE MAC or UUID; NEVER by mutable device name and NEVER auto-persisted from unconfirmed heuristics).
 */
data class CustomBatteryPackProfile(
    val nominalVoltageV: Double? = null,
    val chemistry: BatteryChemistry? = null,
    val cellCount: Int? = null,
    val capacityAh: Double? = null,
    val isUserConfirmed: Boolean = true
) {
    val sanitizedNominalVoltageV: Double? = nominalVoltageV?.takeIf { it.isFinite() && it in 24.0..120.0 }
    val sanitizedCellCount: Int? = cellCount?.takeIf { it in 6..36 }
    val sanitizedCapacityAh: Double? = capacityAh?.takeIf { it.isFinite() && it in 5.0..300.0 }

    /**
     * Deterministic nominal pack voltage from explicit voltage OR (`chemistry` + `cellCount`),
     * strictly independent of instantaneous cell/pack voltage.
     */
    val effectiveNominalVoltageV: Double?
        get() {
            sanitizedNominalVoltageV?.let { return it }
            val chem = chemistry
            val cells = sanitizedCellCount
            if (chem != null && cells != null) {
                return CustomRideSessionHub.nominalVoltageForSpec(cellCount = cells, chemistry = chem)
            }
            return null
        }

    /**
     * Exact physical nominal pack voltage (without snapping to a commercial tier) for energy & SOC-Wh
     * calculations (e.g. 15S ternary = 54.75 V, 15S LFP = 48.0 V).
     */
    val exactNominalVoltageV: Double?
        get() {
            sanitizedNominalVoltageV?.let { return it }
            val chem = chemistry
            val cells = sanitizedCellCount
            if (chem != null && cells != null) {
                return CustomRideSessionHub.exactNominalVoltageForSpec(cellCount = cells, chemistry = chem)
            }
            return null
        }

    /** Deterministic pack energy in Wh when capacity and nominal voltage are available. */
    val effectivePackWh: Double?
        get() {
            val ah = sanitizedCapacityAh ?: return null
            val v = effectiveNominalVoltageV ?: return null
            if (ah <= 1.0 || v < 24.0) return null
            return ah * v
        }

    /** Exact physical pack energy in Wh for navigation arrival SOC prediction. */
    val exactPackWh: Double?
        get() {
            val ah = sanitizedCapacityAh ?: return null
            val v = exactNominalVoltageV ?: return null
            if (ah <= 1.0 || v < 24.0) return null
            return ah * v
        }
}

/** Freshness-stamped WGS-84 GPS coordinate sample for track recording. */
data class LiveTrackCoordinateSample(
    val latitude: Double,
    val longitude: Double,
    val altitudeMeters: Double = 0.0,
    val fixUptimeSec: Double,
    val sampleTimestampSec: Double? = null,
    val isValidFix: Boolean = true,
    val horizontalAccuracyMeters: Double? = null
)

/**
 * Single source of truth for resolving which battery profile target (device ID or global default)
 * is currently active across UI display, form loading, and persistence.
 */
sealed class CustomBatteryProfileTarget {
    data class OnlineBMS(val deviceId: String) : CustomBatteryProfileTarget()
    data class OnlineVehicleBLE(val deviceId: String) : CustomBatteryProfileTarget()
    data class OfflinePreferredBMS(val deviceId: String) : CustomBatteryProfileTarget()
    data object GlobalDefault : CustomBatteryProfileTarget()

    val deviceIdOrNull: String?
        get() = when (this) {
            is OnlineBMS -> deviceId
            is OnlineVehicleBLE -> deviceId
            is OfflinePreferredBMS -> deviceId
            GlobalDefault -> null
        }

    val isOnline: Boolean
        get() = this is OnlineBMS || this is OnlineVehicleBLE

    val displayLabel: String
        get() = when (this) {
            is OnlineBMS -> "当前在线 BMS 设备 ID"
            is OnlineVehicleBLE -> "当前在线原车 BLE 设备 ID"
            is OfflinePreferredBMS -> "预设目标设备 ID（离线）"
            GlobalDefault -> "全局默认配置（无绑定设备）"
        }
}

/** Source used to resolve nominal pack voltage for dynamic range calculation. */
enum class NominalVoltageSource(val rawValue: String) {
    USER_CONFIGURED("user_configured"),
    BMS_CELL_SPEC("bms_cell_spec"),
    SNAPSHOT_NOMINAL("snapshot_nominal"),
    PERSISTED_DEVICE_SPEC("persisted_device_spec"),
    TRANSIENT_VOLTAGE_ESTIMATE("transient_voltage_estimate"),
    DEFAULT_FALLBACK("default_fallback")
}

/** Tri-state vehicle power state used to decouple standby BLE connections from active riding. */
enum class VehiclePowerState(val rawValue: String) {
    POWERED_ON("powered_on"),
    POWERED_OFF("powered_off"),
    UNKNOWN("unknown");

    companion object {
        fun fromMainPowerOn(mainPowerOn: Boolean?): VehiclePowerState = when (mainPowerOn) {
            true -> POWERED_ON
            false -> POWERED_OFF
            null -> UNKNOWN
        }
    }
}

/** Structured live telemetry sample fed into [CustomRideSessionHub] from the telemetry pipeline (never from renderers). */
data class LiveRideTelemetryInput(
    val snapshot: TelemetrySnapshot,
    val monotonicUptimeSec: Double,
    val wallTimestampSec: Double = snapshot.timestampMs / 1000.0,
    val isStreaming: Boolean = false,
    val isLiveSession: Boolean = true,
    val gpsSpeedValid: Boolean = true,
    val gpsAgeSeconds: Double? = null,
    val deviceId: String? = null,
    val bmsConnected: Boolean? = null,
    val onlineBMSDeviceUUID: String? = null,
    val ninebotBleConnected: Boolean? = null,
    val onlineNinebotDeviceUUID: String? = null,
    val vehiclePowerState: VehiclePowerState = VehiclePowerState.UNKNOWN,
    val rawNinebotTripDistanceKm: Double? = null,
    val rawNinebotTripDistanceUpdatedUptime: Double? = null,
    val configuredNominalVoltage: Double? = null,
    val powerSource: TelemetryPowerSource? = null,
    val powerAgeSeconds: Double? = null,
    val coordinateSample: LiveTrackCoordinateSample? = null,
    val hallSpeedLeadDeltaKmh: Double = 0.0
)

/** Reason why the 5-second debounced power-off auto-stop triggered. */
enum class PowerOffAutoStopReason(val rawValue: String, val displayText: String) {
    BLE_DISCONNECTED("ble_disconnected", "原车蓝牙断连"),
    VEHICLE_POWERED_OFF("vehicle_powered_off", "车辆已熄火")
}

/** Compact archived summary of a completed ride session (used by #10 auto-archive and Stage 2 TripRecorderStore). */
data class CustomTripArchiveSummary(
    val id: String = UUID.randomUUID().toString(),
    val startedAt: Double,
    val endedAt: Double,
    val distanceKm: Double,
    val durationSec: Double,
    val maxSpeedKmh: Double,
    val avgSpeedKmh: Double,
    val peakPowerWatts: Double,
    val peakRegenWatts: Double,
    val consumedWh: Double,
    val regenWh: Double,
    val avgWhPerKm: Double?,
    val maxCellDeltaMv: Int?,
    val maxCellTempC: Double?,
    val maxMosTempC: Double?,
    val archiveReason: String,
    val movingDurationSec: Double? = null,
    val movingAvgSpeedKmh: Double? = null,
    val elevationGainMeters: Double? = null,
    val elevationLossMeters: Double? = null,
    val startSocPercent: Int? = null,
    val endSocPercent: Int? = null,
    val startVoltageV: Double? = null,
    val endVoltageV: Double? = null,
    val peakDischargeCurrentA: Double? = null,
    val peakChargeCurrentA: Double? = null,
    val minFrontTireBar: Double? = null,
    val minRearTireBar: Double? = null,
    val weatherText: String? = null,
    val ambientTempC: Double? = null,
    val bmsConsumedAhDelta: Double? = null,
    val note: String? = null,
    val updatedAt: Double? = null,
    val vehicleKey: String? = null
) {
    fun withUpdatedNote(newNote: String?, updatedAt: Double): CustomTripArchiveSummary =
        copy(note = newNote, updatedAt = updatedAt)

    /** Serializes this summary to pretty-printed JSON without Android-runtime-only dependencies. */
    fun toJsonString(): String {
        fun esc(s: String): String = buildString(s.length + 2) {
            append('"')
            for (ch in s) {
                when (ch) {
                    '\\' -> append("\\\\")
                    '"' -> append("\\\"")
                    '\n' -> append("\\n")
                    '\r' -> append("\\r")
                    '\t' -> append("\\t")
                    else -> append(ch)
                }
            }
            append('"')
        }
        fun optStr(s: String?): String = if (s != null) esc(s) else "null"
        fun num(v: Double): String = if (v.isFinite()) String.format(Locale.US, "%.4f", v) else "0.0"
        fun optNum(v: Double?): String = if (v != null && v.isFinite()) num(v) else "null"
        fun optInt(v: Int?): String = v?.toString() ?: "null"

        return buildString {
            append("{\n")
            append("  \"ambientTempC\": ").append(optNum(ambientTempC)).append(",\n")
            append("  \"archiveReason\": ").append(esc(archiveReason)).append(",\n")
            append("  \"avgSpeedKmh\": ").append(num(avgSpeedKmh)).append(",\n")
            append("  \"avgWhPerKm\": ").append(optNum(avgWhPerKm)).append(",\n")
            append("  \"bmsConsumedAhDelta\": ").append(optNum(bmsConsumedAhDelta)).append(",\n")
            append("  \"consumedWh\": ").append(num(consumedWh)).append(",\n")
            append("  \"distanceKm\": ").append(num(distanceKm)).append(",\n")
            append("  \"durationSec\": ").append(num(durationSec)).append(",\n")
            append("  \"elevationGainMeters\": ").append(optNum(elevationGainMeters)).append(",\n")
            append("  \"elevationLossMeters\": ").append(optNum(elevationLossMeters)).append(",\n")
            append("  \"endSocPercent\": ").append(optInt(endSocPercent)).append(",\n")
            append("  \"endVoltageV\": ").append(optNum(endVoltageV)).append(",\n")
            append("  \"endedAt\": ").append(num(endedAt)).append(",\n")
            append("  \"id\": ").append(esc(id)).append(",\n")
            append("  \"maxCellDeltaMv\": ").append(optInt(maxCellDeltaMv)).append(",\n")
            append("  \"maxCellTempC\": ").append(optNum(maxCellTempC)).append(",\n")
            append("  \"maxMosTempC\": ").append(optNum(maxMosTempC)).append(",\n")
            append("  \"maxSpeedKmh\": ").append(num(maxSpeedKmh)).append(",\n")
            append("  \"minFrontTireBar\": ").append(optNum(minFrontTireBar)).append(",\n")
            append("  \"minRearTireBar\": ").append(optNum(minRearTireBar)).append(",\n")
            append("  \"movingAvgSpeedKmh\": ").append(optNum(movingAvgSpeedKmh)).append(",\n")
            append("  \"movingDurationSec\": ").append(optNum(movingDurationSec)).append(",\n")
            append("  \"note\": ").append(optStr(note)).append(",\n")
            append("  \"peakChargeCurrentA\": ").append(optNum(peakChargeCurrentA)).append(",\n")
            append("  \"peakDischargeCurrentA\": ").append(optNum(peakDischargeCurrentA)).append(",\n")
            append("  \"peakPowerWatts\": ").append(num(peakPowerWatts)).append(",\n")
            append("  \"peakRegenWatts\": ").append(num(peakRegenWatts)).append(",\n")
            append("  \"regenWh\": ").append(num(regenWh)).append(",\n")
            append("  \"startSocPercent\": ").append(optInt(startSocPercent)).append(",\n")
            append("  \"startVoltageV\": ").append(optNum(startVoltageV)).append(",\n")
            append("  \"startedAt\": ").append(num(startedAt)).append(",\n")
            append("  \"updatedAt\": ").append(optNum(updatedAt)).append(",\n")
            if (vehicleKey != null) {
                append("  \"vehicleKey\": ").append(optStr(vehicleKey)).append(",\n")
            }
            append("  \"weatherText\": ").append(optStr(weatherText)).append("\n")
            append("}\n")
        }
    }
}

/** Session-scoped YYBMS & power extremes for #5 YYBMS Health Detail view. */
data class CustomSessionBMSExtremes(
    val maxCellDeltaMv: Int? = null,
    val maxCellTempC: Double? = null,
    val maxMosTempC: Double? = null,
    val peakPowerWatts: Double = 0.0,
    val peakRegenWatts: Double = 0.0,
    val peakDischargeCurrentA: Double = 0.0,
    val peakChargeCurrentA: Double = 0.0
)

/** Immutable snapshot of an active ride session exported for background draft persistence. */
data class ActiveTripDraftSnapshot(
    val sessionId: String,
    val startedAt: Double,
    val lastActiveWallTimestamp: Double,
    val accumulatedActiveDurationSec: Double,
    val distanceKm: Double,
    val consumedWh: Double,
    val regenWh: Double,
    val maxSpeedKmh: Double,
    val peakPowerWatts: Double,
    val peakRegenWatts: Double,
    val peakDischargeCurrentA: Double,
    val peakChargeCurrentA: Double,
    val maxCellDeltaMv: Int?,
    val maxCellTempC: Double?,
    val maxMosTempC: Double?,
    val vehicleOdometerCheckDeltaKm: Double,
    val deviceId: String?,
    val vehicleKey: String? = null,
    val totalRecordedTrackPointCount: Int,
    val unflushedTrackPoints: List<SequencedTripTrackPoint>,
    val lastFlushedSequence: Int
)

/**
 * Immutable, detached session packet produced atomically on archive trigger so new telemetry
 * can immediately begin a fresh session without touching the frozen session.
 */
data class FrozenTripArchivePacket(
    val sessionId: String,
    val summary: CustomTripArchiveSummary,
    val tailTrackPoints: List<SequencedTripTrackPoint>,
    val lastFlushedSequence: Int,
    val totalTrackPointCount: Int,
    val reason: String,
    val frozenAt: Double
)

/** Result emitted once when 5-second power-off / BLE-disconnect debounce confirms. */
data class PowerOffAutoStopAction(
    val shouldStopStreaming: Boolean,
    val reason: PowerOffAutoStopReason,
    val archivedTrip: CustomTripArchiveSummary?,
    val recordedTrip: RecordedTrip? = null,
    val frozenPacket: FrozenTripArchivePacket? = null
)

/** Configuration for [CustomRideSessionHub]. */
data class CustomRideSessionConfig(
    /** Fallback nominal pack capacity (Wh) when BMS does not report `designCapacityAh`. */
    val fallbackNominalPackWh: Double = 2160.0,
    /**
     * Enable automatic stop-streaming & trip archiving after vehicle power-off / BLE disconnect.
     * Explicitly NEVER auto-starts streaming on wake-up.
     */
    val autoStopOnPowerOffEnabled: Boolean = true,
    /** Debounce confirmation window before triggering stop-streaming & trip archive (seconds). */
    val powerOffDebounceSec: Double = CustomRideSessionHub.POWER_OFF_DEBOUNCE_SEC,
    /** Minimum trip distance (km) to keep when archiving (shorter moves are discarded). */
    val minimumArchiveDistanceKm: Double = CustomRideSessionHub.MIN_ARCHIVE_DISTANCE_KM,
    /** Maximum age (seconds) before YYBMS telemetry is treated as stale and excluded from power integration. */
    val bmsMaxAgeSec: Double = 5.0,
    /** Maximum age (seconds) before YYBMS SOC / remaining Ah registers are treated as stale (NAV-08). */
    val bmsSocMaxAgeSec: Double = 15.0,
    /** Maximum age (seconds) for fallback GPS speed to contribute to distance integration. */
    val maxGPSAgeForDistanceSec: Double = 3.0,
    /** Maximum age (seconds) for vehicle/controller power reading before treated as stale. */
    val vehiclePowerMaxAgeSec: Double = 6.0,
    /** Optional explicit user-configured nominal pack voltage (V). */
    val configuredNominalVoltage: Double? = null,
    /** Optional explicit user-confirmed default battery pack profile. */
    val defaultBatteryProfile: CustomBatteryPackProfile? = null
)

/** Cached BMS telemetry + connection pair returned by [CustomRideSessionHub.currentBMSState]. */
data class CachedBMSState(
    val telemetry: BMSTelemetry?,
    val connected: Boolean
)

/**
 * Unified, renderer-decoupled ride telemetry & session hub.
 * Exact 1:1 port of iOS `CustomRideSessionHub` (Stage 2A Rev 5 Follow-up).
 */
class CustomRideSessionHub(
    config: CustomRideSessionConfig = CustomRideSessionConfig(),
    private val clockSec: () -> Double = { AndroidTelemetryClock.nowUptimeSec() },
    /** Strict lock order: `hub.lock -> batterySnapshotCoordinator.lock` (never reverse). */
    val batterySnapshotCoordinator: RideSessionBatterySnapshotCoordinator = RideSessionBatterySnapshotCoordinator()
) {
    private data class EnergyWindowSample(
        val cumKm: Double,
        val cumConsumedWh: Double,
        val cumRegenWh: Double
    )

    private val lock = Any()

    // Configuration
    private var _config: CustomRideSessionConfig = config

    // Latest BMS snapshot observed from telemetry layer
    private var _bmsTelemetry: BMSTelemetry? = null
    private var _bmsConnected: Boolean = false
    private var _bmsUpdatedAt: Double? = null
    private var _bmsUpdatedMonotonicUptime: Double? = null
    private var _bmsLastExplicitMonotonicUptime: Double? = null
    private var _bmsLastCaptureWallTimestamp: Double? = null
    private var _bmsLastConnectionGeneration: Long? = null
    private var _bmsPowerUpdatedMonotonicUptime: Double? = null
    private var _bmsSocUpdatedMonotonicUptime: Double? = null
    private var _bmsRemainingAhUpdatedMonotonicUptime: Double? = null
    private var lastResetBMSPowerMonotonicUptime: Double? = null
    private var _bmsDeviceId: String? = null

    // Dedicated Vehicle BLE battery channel (strictly separated from synthesized TelemetrySnapshot values, NAV-02/03/05)
    private var _vehicleBleConnected: Boolean = false
    private var _vehicleBleDeviceId: String? = null
    private var _rawVehicleBleSocPercent: Int? = null
    private var _rawVehicleBleSocUpdatedUptime: Double? = null

    // Per-device user-confirmed battery specs persisted strictly by stable device ID
    private val _persistedBatteryProfilesById = HashMap<String, CustomBatteryPackProfile>()
    private val _persistedNominalVoltageByDevice = HashMap<String, Double>()
    private var _lastResolvedNominalVoltageSource: NominalVoltageSource = NominalVoltageSource.DEFAULT_FALLBACK
    private var _lastResolvedDeviceId: String? = null
    private var _onDeviceNominalVoltageLearned: ((String, Double) -> Unit)? = null
    private var _onDeviceBatteryProfileUpdated: ((String, CustomBatteryPackProfile?) -> Unit)? = null
    private var sessionLockedTransientNominalV: Double? = null

    // Energy & rolling window state (integrated strictly via monotonic uptime)
    private var lastMonotonicUptimeSec: Double? = null
    private var lastValidPowerWatts: Double? = null
    private var lastValidPowerMonotonicUptime: Double? = null
    private var sessionStartRemainingAh: Double? = null
    private var sessionLatestRemainingAh: Double? = null
    private var sessionVoltageSumV: Double = 0.0
    private var sessionVoltageSampleCount: Int = 0
    private var lastVehicleOdoKm: Double? = null
    private var lastBleConnected: Boolean = false
    private var observedVehicleOdoDeltaKm: Double = 0.0
    // DIST-02/03/05/07/09/10/11/12 dual odometer & BLE+GPS paired accumulator
    private var currentOdometerMultiplier: Double = OdometerCalibrationConstants.DEFAULT_MULTIPLIER
    private var currentOdometerFollowsHall: Boolean = true
    private var odometerAccumulator: RideSessionOdometerAccumulator = RideSessionOdometerAccumulator(
        appliedMultiplier = currentOdometerMultiplier,
        followHallMultiplier = currentOdometerFollowsHall
    )
    private var lastNinebotBleConnectedForOdo: Boolean = false
    private var lastGpsValidForOdo: Boolean = false
    private val frozenOdometerSnapshotsBySessionId = LinkedHashMap<String, RideTripOdometerSnapshot>()
    private var sessionDistanceKm: Double = 0.0
    private var consumedWh: Double = 0.0
    private var regenWh: Double = 0.0
    private val energyWindow = ArrayDeque<EnergyWindowSample>().apply {
        addLast(EnergyWindowSample(0.0, 0.0, 0.0))
    }
    private var latestMetrics: CustomEnergyMetrics = CustomEnergyMetrics()

    // Session summary & extremes tracking
    private var sessionActive: Boolean = false
    private var sessionId: String? = null
        set(value) {
            field = value
            if (this === shared) {
                com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticLogStore.shared.setActiveSessionId(value)
            }
        }
    private var sessionStartedAt: Double? = null
    private var sessionLastActiveWallTimestamp: Double? = null
    private var sessionStartedMonotonicUptime: Double? = null
    private var accumulatedActiveDurationSec: Double = 0.0
    private var sessionDeviceId: String? = null
    private var sessionVehicleBleDeviceId: String? = null
    private var sessionMaxSpeedKmh: Double = 0.0
    private var sessionPeakPowerW: Double = 0.0
    private var sessionPeakRegenW: Double = 0.0
    private var sessionPeakDischargeCurrentA: Double = 0.0
    private var sessionPeakChargeCurrentA: Double = 0.0
    private var sessionMaxCellDeltaMv: Int? = null
    private var sessionMaxCellTempC: Double? = null
    private var sessionMaxMosTempC: Double? = null
    // Schema v2 extended session dimensions
    private var sessionMovingDurationSec: Double = 0.0
    private val sessionElevationAccumulator = RideElevationAccumulator()
    private var sessionHasEverConnectedValidVehicle: Boolean = false
    private var sessionArmedByUnknownPowerVehicleBLE: Boolean = false
    private var sessionStartSocPercent: Int? = null
    private var sessionLatestSocPercent: Int? = null
    private var sessionStartVoltageV: Double? = null
    private var sessionLatestVoltageV: Double? = null
    private var sessionMinFrontTireBar: Double? = null
    private var sessionMinRearTireBar: Double? = null
    private var sessionWeatherText: String? = null
    private var sessionAmbientTempC: Double? = null
    private val archivedTripsHistory = mutableListOf<CustomTripArchiveSummary>()
    private val frozenOrArchivedSessionIds = HashSet<String>()
    private val frozenOrArchivedSessionIdOrder = ArrayDeque<String>()

    // Stage 2 Blackbox live coordinate & sequenced trajectory (no 20,000 hard cap; supports bounded memory flushing)
    private var latestCoordinate: LiveTrackCoordinateSample? = null
    private var lastRecordedCoordFixUptime: Double? = null
    private var lastRecordedCoordSampleTimestamp: Double? = null
    private val bufferedTrackPoints = mutableListOf<SequencedTripTrackPoint>()
    private var nextTrackSequence: Int = 1
    private var lastFlushedTrackSequence: Int = 0
    private var lastAppendedTrackPoint: TripTrackPoint? = null

    // #10 Power-off / BLE-disconnect 5s debounce state
    private var hasSeenActiveVehicle: Boolean = false
    private var pendingPowerOffSince: Double? = null
    private var pendingPowerOffReason: PowerOffAutoStopReason? = null
    private var hasTriggeredForCurrentOff: Boolean = false

    // Optional archive & draft listeners (Stage 2 TripRecorderStore / TripDraftCoordinator / CustomFeatureStore)
    private var _onTripArchived: ((CustomTripArchiveSummary) -> Unit)? = null
    private var _onRecordedTripArchived: ((RecordedTrip) -> Unit)? = null
    private var _onSessionDirty: ((String, Int) -> Unit)? = null
    private var _onShortSessionDiscarded: ((String) -> Unit)? = null

    var config: CustomRideSessionConfig
        get() = synchronized(lock) { _config }
        set(value) {
            synchronized(lock) { _config = value }
        }

    fun setOnTripArchived(handler: ((CustomTripArchiveSummary) -> Unit)?) {
        synchronized(lock) { _onTripArchived = handler }
    }

    fun setOnRecordedTripArchived(handler: ((RecordedTrip) -> Unit)?) {
        synchronized(lock) { _onRecordedTripArchived = handler }
    }

    /**
     * Notified outside the lock whenever an active session records new telemetry or track points.
     * Arguments: `(sessionId, unflushedTrackPointCount)`.
     */
    fun setOnSessionDirty(handler: ((String, Int) -> Unit)?) {
        synchronized(lock) { _onSessionDirty = handler }
    }

    /** Notified outside the lock when an active session is discarded for being shorter than `minimumArchiveDistanceKm`. */
    fun setOnShortSessionDiscarded(handler: ((String) -> Unit)?) {
        synchronized(lock) { _onShortSessionDiscarded = handler }
    }

    fun setOnDeviceNominalVoltageLearned(handler: ((String, Double) -> Unit)?) {
        synchronized(lock) { _onDeviceNominalVoltageLearned = handler }
    }

    fun setOnDeviceBatteryProfileUpdated(handler: ((String, CustomBatteryPackProfile?) -> Unit)?) {
        synchronized(lock) { _onDeviceBatteryProfileUpdated = handler }
    }

    fun setPersistedBatteryProfiles(map: Map<String, CustomBatteryPackProfile>) {
        synchronized(lock) {
            for ((k, profile) in map) {
                if (!isValidStableDeviceId(k) || !profile.isUserConfirmed) continue
                val normKey = k.trim().uppercase(Locale.US)
                _persistedBatteryProfilesById[normKey] = profile
                profile.effectiveNominalVoltageV?.let { v ->
                    _persistedNominalVoltageByDevice[normKey] = v
                }
            }
        }
    }

    fun setUserConfirmedBatteryProfile(
        profile: CustomBatteryPackProfile?,
        forDeviceId: String,
        allowActiveSessionBackfill: Boolean = true
    ): Boolean {
        if (!isValidStableDeviceId(forDeviceId)) return false
        val normKey = forDeviceId.trim().uppercase(Locale.US)
        if (profile != null && !profile.isUserConfirmed) return false
        var callback: ((String, CustomBatteryPackProfile?) -> Unit)? = null
        synchronized(lock) {
            if (profile != null) {
                _persistedBatteryProfilesById[normKey] = profile
                val v = profile.effectiveNominalVoltageV
                if (v != null) {
                    _persistedNominalVoltageByDevice[normKey] = v
                } else {
                    _persistedNominalVoltageByDevice.remove(normKey)
                }
                // V3-03e: Backfill active session ONLY when the save target represents an online BMS
                // (`allowActiveSessionBackfill == true`) AND the session coordinator confirms live
                // backfill eligibility for `normKey`.
                if (allowActiveSessionBackfill && sessionActive) {
                    val sid = sessionId
                    if (sid != null) {
                        batterySnapshotCoordinator.updateConfirmedProfileIfObserved(
                            sessionId = sid,
                            deviceUUID = normKey,
                            profile = profile.toCoreProfile()
                        )
                    }
                }
            } else {
                _persistedBatteryProfilesById.remove(normKey)
                _persistedNominalVoltageByDevice.remove(normKey)
            }
            callback = _onDeviceBatteryProfileUpdated
        }
        GlobalNavigationEnergyOverlay.bumpContextRevision()
        callback?.invoke(normKey, profile)
        return true
    }

    fun batteryProfile(forDeviceId: String): CustomBatteryPackProfile? {
        if (!isValidStableDeviceId(forDeviceId)) return null
        val normKey = forDeviceId.trim().uppercase(Locale.US)
        return synchronized(lock) { _persistedBatteryProfilesById[normKey] }
    }

    fun setPersistedNominalVoltages(map: Map<String, Double>) {
        synchronized(lock) {
            for ((k, v) in map) {
                if (isValidStableDeviceId(k) && v.isFinite() && v in 24.0..120.0) {
                    _persistedNominalVoltageByDevice[k.trim().uppercase(Locale.US)] = v
                }
            }
        }
    }

    fun setNominalVoltage(voltage: Double?, forDeviceId: String) {
        if (!isValidStableDeviceId(forDeviceId)) return
        val normKey = forDeviceId.trim().uppercase(Locale.US)
        var callback: ((String, Double) -> Unit)? = null
        synchronized(lock) {
            if (voltage != null && voltage.isFinite() && voltage in 24.0..120.0) {
                _persistedNominalVoltageByDevice[normKey] = voltage
                val existing = _persistedBatteryProfilesById[normKey] ?: CustomBatteryPackProfile(isUserConfirmed = true)
                _persistedBatteryProfilesById[normKey] = existing.copy(
                    nominalVoltageV = voltage,
                    isUserConfirmed = true
                )
                callback = _onDeviceNominalVoltageLearned
            } else {
                _persistedNominalVoltageByDevice.remove(normKey)
                _persistedBatteryProfilesById.remove(normKey)
            }
        }
        GlobalNavigationEnergyOverlay.bumpContextRevision()
        if (voltage != null && voltage.isFinite() && voltage in 24.0..120.0) {
            callback?.invoke(normKey, voltage)
        }
    }

    fun persistedNominalVoltage(forDeviceId: String): Double? {
        if (!isValidStableDeviceId(forDeviceId)) return null
        val normKey = forDeviceId.trim().uppercase(Locale.US)
        return synchronized(lock) {
            _persistedBatteryProfilesById[normKey]?.effectiveNominalVoltageV
                ?: _persistedNominalVoltageByDevice[normKey]
        }
    }

    val lastResolvedNominalVoltageSource: NominalVoltageSource
        get() = synchronized(lock) { _lastResolvedNominalVoltageSource }

    val latestEnergyMetrics: CustomEnergyMetrics
        get() = synchronized(lock) { latestMetrics }

    val archivedTrips: List<CustomTripArchiveSummary>
        get() = synchronized(lock) { archivedTripsHistory.toList() }

    val isPowerOffCountdownActive: Boolean
        get() = synchronized(lock) { pendingPowerOffSince != null }

    val currentSessionId: String?
        get() = synchronized(lock) { sessionId }

    val totalRecordedTrackPointCount: Int
        get() = synchronized(lock) { max(0, nextTrackSequence - 1) }

    val currentSessionTrackPointCount: Int
        get() = synchronized(lock) { max(0, nextTrackSequence - 1) }

    val inMemoryTrackPointCount: Int
        get() = synchronized(lock) { bufferedTrackPoints.size }

    val currentSessionDurationSec: Double
        get() = synchronized(lock) { accumulatedActiveDurationSec }

    val currentSessionDistanceKm: Double
        get() = synchronized(lock) { sessionDistanceKm }

    val isSessionActive: Boolean
        get() = synchronized(lock) { sessionActive }

    /**
     * Whether the current session has ever observed a valid vehicle telemetry source
     * (powered-on Ninebot BLE, external controller, standalone BMS, or UNKNOWN-power Ninebot BLE with valid speed).
     */
    val hasEverConnectedValidVehicleInCurrentSession: Boolean
        get() = synchronized(lock) { sessionHasEverConnectedValidVehicle }

    /**
     * Whether stopping dashboard projection (`stop_streaming`) should archive the active ride.
     * Pure-GPS streaming sessions archive on `stop_streaming`; vehicle-linked sessions keep recording
     * until power-off / BLE-disconnect auto-archive or manual finish.
     */
    val shouldArchiveOnStopStreaming: Boolean
        get() = synchronized(lock) { sessionActive && !sessionHasEverConnectedValidVehicle }

    val currentSessionMaxSpeedKmh: Double
        get() = synchronized(lock) { sessionMaxSpeedKmh }

    val vehicleOdometerCheckDeltaKm: Double
        get() = synchronized(lock) { observedVehicleOdoDeltaKm }

    /** Updates the odometer calibration multiplier setting; marks active session as mid-trip modified if changed (DIST-03). */
    fun updateOdometerCalibrationSetting(effectiveMultiplier: Double, followsHall: Boolean) {
        val clamped = OdometerCalibrationConstants.clampMultiplier(effectiveMultiplier)
        synchronized(lock) {
            val changed = abs(clamped - currentOdometerMultiplier) > 1e-4
            currentOdometerMultiplier = clamped
            currentOdometerFollowsHall = followsHall
            if (sessionActive) {
                if (changed || abs(clamped - odometerAccumulator.lockedAppliedMultiplier) > 1e-4) {
                    odometerAccumulator.markMultiplierChangedMidTrip()
                }
            } else {
                odometerAccumulator = RideSessionOdometerAccumulator(
                    appliedMultiplier = currentOdometerMultiplier,
                    followHallMultiplier = currentOdometerFollowsHall
                )
            }
        }
    }

    /** Returns a live read-only odometer calibration snapshot for the active session. */
    fun currentOdometerSnapshot(): RideTripOdometerSnapshot? = synchronized(lock) {
        odometerAccumulator.makeSnapshot()
    }

    /** Consumes and removes the frozen odometer snapshot captured when [sessionId] was archived. */
    fun consumeFrozenOdometerSnapshot(sessionId: String): RideTripOdometerSnapshot? = synchronized(lock) {
        frozenOdometerSnapshotsBySessionId.remove(sessionId)
    }

    /** Peeks at the frozen odometer snapshot captured when [sessionId] was archived without removing it. */
    fun peekFrozenOdometerSnapshot(sessionId: String): RideTripOdometerSnapshot? = synchronized(lock) {
        frozenOdometerSnapshotsBySessionId[sessionId]
    }

    /** Updates Vehicle BLE connection state and stable device identity (NAV-02/03/06). */
    fun updateVehicleBLEConnection(connected: Boolean, deviceId: String?) {
        val changed = synchronized(lock) {
            val normId = if (connected && isValidStableDeviceId(deviceId)) {
                deviceId!!.trim().uppercase(Locale.US)
            } else {
                null
            }
            val didChange = (_vehicleBleConnected != connected) || (_vehicleBleDeviceId != normId)
            _vehicleBleConnected = connected
            _vehicleBleDeviceId = normId
            if (sessionActive && sessionVehicleBleDeviceId == null && normId != null) {
                sessionVehicleBleDeviceId = normId
            }
            if (!connected) {
                _rawVehicleBleSocPercent = null
                _rawVehicleBleSocUpdatedUptime = null
            }
            didChange
        }
        if (changed) {
            GlobalNavigationEnergyOverlay.bumpContextRevision()
        }
    }

    /** Updates raw freshness-stamped Vehicle BLE SOC strictly separated from synthesized snapshot values (NAV-02/03/05). */
    fun updateVehicleBLEBatteryState(
        connected: Boolean,
        deviceId: String?,
        rawSocPercent: Int?,
        socUpdatedUptimeSec: Double?
    ) {
        val changed = synchronized(lock) {
            val normId = if (connected && isValidStableDeviceId(deviceId)) {
                deviceId!!.trim().uppercase(Locale.US)
            } else {
                null
            }
            val validSoc = if (connected && rawSocPercent != null && rawSocPercent in 0..100) rawSocPercent else null
            val validUptime = if (validSoc != null && socUpdatedUptimeSec != null && socUpdatedUptimeSec.isFinite()) {
                socUpdatedUptimeSec
            } else {
                null
            }
            val didChange = (_vehicleBleConnected != connected) || (_vehicleBleDeviceId != normId)
            _vehicleBleConnected = connected
            _vehicleBleDeviceId = normId
            if (sessionActive && sessionVehicleBleDeviceId == null && normId != null) {
                sessionVehicleBleDeviceId = normId
            }
            _rawVehicleBleSocPercent = validSoc
            _rawVehicleBleSocUpdatedUptime = validUptime
            didChange
        }
        if (changed) {
            GlobalNavigationEnergyOverlay.bumpContextRevision()
        }
    }

    /** Read-only BMS coulomb-counter consumed capacity delta (Ah) for the current session. */
    val bmsConsumedAhDelta: Double?
        get() = synchronized(lock) {
            val start = sessionStartRemainingAh
            val latest = sessionLatestRemainingAh
            if (start != null && latest != null) start - latest else null
        }

    /** Read-only BMS coulomb-counter estimated net energy (Wh) for the current session. */
    val bmsCrossCheckWh: Double?
        get() = bmsCoulombCrossCheck?.estimatedWh

    /** Read-only BMS coulomb-counter cross-check comparing remaining Ah delta against integrated net Wh. */
    val bmsCoulombCrossCheck: CoulombCrossCheckResult?
        get() = synchronized(lock) {
            val avgV = if (sessionVoltageSampleCount > 0) {
                sessionVoltageSumV / sessionVoltageSampleCount.toDouble()
            } else {
                null
            }
            EnergyCredibilityPolicy.coulombCounterCrossCheck(
                startRemainingAh = sessionStartRemainingAh,
                endRemainingAh = sessionLatestRemainingAh,
                avgVoltageV = avgV,
                integratedNetWh = consumedWh - regenWh
            )
        }

    /**
     * Exports a consistent read-only draft snapshot of the active session for background disk flushing.
     * Never performs any disk I/O.
     */
    fun captureActiveDraftSnapshot(): ActiveTripDraftSnapshot? = synchronized(lock) {
        val sid = sessionId
        if (!sessionActive || sid == null) return@synchronized null
        val started = sessionStartedAt ?: sessionLastActiveWallTimestamp ?: (System.currentTimeMillis() / 1000.0)
        val lastWall = max(started, sessionLastActiveWallTimestamp ?: started)
        val unflushed = bufferedTrackPoints.filter { it.seq > lastFlushedTrackSequence }
        ActiveTripDraftSnapshot(
            sessionId = sid,
            startedAt = started,
            lastActiveWallTimestamp = lastWall,
            accumulatedActiveDurationSec = accumulatedActiveDurationSec,
            distanceKm = sessionDistanceKm,
            consumedWh = consumedWh,
            regenWh = regenWh,
            maxSpeedKmh = sessionMaxSpeedKmh,
            peakPowerWatts = sessionPeakPowerW,
            peakRegenWatts = sessionPeakRegenW,
            peakDischargeCurrentA = sessionPeakDischargeCurrentA,
            peakChargeCurrentA = sessionPeakChargeCurrentA,
            maxCellDeltaMv = sessionMaxCellDeltaMv,
            maxCellTempC = sessionMaxCellTempC,
            maxMosTempC = sessionMaxMosTempC,
            vehicleOdometerCheckDeltaKm = observedVehicleOdoDeltaKm,
            deviceId = sessionDeviceId ?: _bmsDeviceId,
            vehicleKey = sessionVehicleBleDeviceId,
            totalRecordedTrackPointCount = max(0, nextTrackSequence - 1),
            unflushedTrackPoints = unflushed,
            lastFlushedSequence = lastFlushedTrackSequence
        )
    }

    /**
     * Releases already-persisted track points from memory for the specified [targetSessionId].
     * Strictly guarded by [targetSessionId] so an async flush of a previous session can NEVER affect a newer active session.
     */
    fun markTrackPointsFlushed(targetSessionId: String, upToSequence: Int) {
        if (upToSequence <= 0) return
        synchronized(lock) {
            if (!sessionActive || sessionId != targetSessionId) return@synchronized
            if (upToSequence > lastFlushedTrackSequence) {
                lastFlushedTrackSequence = upToSequence
            }
            bufferedTrackPoints.removeAll { it.seq <= lastFlushedTrackSequence }
        }
    }

    /** Returns session-scoped BMS & power extremes for the YYBMS Health Detail page (#5). */
    fun currentSessionBMSExtremes(): CustomSessionBMSExtremes = synchronized(lock) {
        CustomSessionBMSExtremes(
            maxCellDeltaMv = sessionMaxCellDeltaMv,
            maxCellTempC = sessionMaxCellTempC,
            maxMosTempC = sessionMaxMosTempC,
            peakPowerWatts = sessionPeakPowerW,
            peakRegenWatts = sessionPeakRegenW,
            peakDischargeCurrentA = sessionPeakDischargeCurrentA,
            peakChargeCurrentA = sessionPeakChargeCurrentA
        )
    }

    /**
     * Updates the latest WGS-84 GPS coordinate observed by the app layer (for #6 Blackbox track sampling).
     * Passing `null` or `isValidFix = false` clears the cached coordinate so stale positions are never replayed.
     */
    fun updateLiveCoordinate(
        latitude: Double?,
        longitude: Double?,
        altitudeMeters: Double = 0.0,
        fixUptimeSec: Double? = null,
        sampleTimestampSec: Double? = null,
        isValidFix: Boolean = true,
        horizontalAccuracyMeters: Double? = null
    ) {
        synchronized(lock) {
            if (isValidFix &&
                latitude != null &&
                longitude != null &&
                TripGeoMath.isValidCoordinate(latitude, longitude)
            ) {
                latestCoordinate = LiveTrackCoordinateSample(
                    latitude = latitude,
                    longitude = longitude,
                    altitudeMeters = if (altitudeMeters.isFinite()) altitudeMeters else 0.0,
                    fixUptimeSec = fixUptimeSec ?: clockSec(),
                    sampleTimestampSec = sampleTimestampSec,
                    isValidFix = true,
                    horizontalAccuracyMeters = horizontalAccuracyMeters?.takeIf { it.isFinite() && it >= 0.0 }
                )
            } else {
                latestCoordinate = null
            }
        }
    }

    /** Resets rolling energy metrics and active session accumulators (e.g. manual trip reset). */
    fun resetSession() {
        synchronized(lock) {
            val activeSid = if (sessionActive) sessionId else null
            resetSessionLocked()
            if (activeSid != null) {
                batterySnapshotCoordinator.discardUnfrozenSession(activeSid)
            }
        }
    }

    /**
     * Atomic live update entry point from [SmartBMSBLEClient.onLiveUpdate] (NAV-11C).
     * Guarantees telemetry, connection state, device ID, and generation are ingested atomically.
     */
    fun updateBMSLiveEnvelope(
        envelope: BMSLiveUpdateEnvelope,
        atTimestampSec: Double = System.currentTimeMillis() / 1000.0
    ) {
        updateBMSTelemetry(
            telemetry = envelope.telemetry,
            connected = envelope.isConnected,
            atTimestampSec = atTimestampSec,
            monotonicUptimeSec = envelope.capturedUptimeSec,
            deviceId = envelope.deviceUUID,
            captureWallTimestampSec = atTimestampSec,
            connectionGeneration = envelope.connectionGeneration
        )
    }

    /**
     * Updates the latest YYBMS telemetry observed from the telemetry layer (1:1 Rev 4-7 + NAV-08/11C parity with Swift).
     */
    fun updateBMSTelemetry(
        telemetry: BMSTelemetry,
        connected: Boolean,
        atTimestampSec: Double = System.currentTimeMillis() / 1000.0,
        monotonicUptimeSec: Double? = null,
        deviceId: String? = null,
        captureWallTimestampSec: Double? = null,
        connectionGeneration: Long? = null
    ) {
        var shouldBumpNavContext = false
        synchronized(lock) {
            // NAV-11C: Reject internally inconsistent telemetry payload vs deviceId / generation.
            if (connected) {
                val payloadUuid = telemetry.sourceDeviceUUID?.trim()?.takeIf { it.isNotEmpty() }
                val argUuid = deviceId?.trim()?.takeIf { it.isNotEmpty() }
                if (payloadUuid != null && argUuid != null && !payloadUuid.equals(argUuid, ignoreCase = true)) {
                    return@synchronized
                }
                val payloadGen = telemetry.connectionGeneration
                if (payloadGen != null && connectionGeneration != null && payloadGen != connectionGeneration) {
                    return@synchronized
                }
            }
            val prevBmsConnected = _bmsConnected
            val prevBmsId = _bmsDeviceId
            val hasInvalidExplicitMono = when {
                monotonicUptimeSec != null && !monotonicUptimeSec.isFinite() -> true
                monotonicUptimeSec == null && telemetry.lastUpdatedUptimeSec != null && !telemetry.lastUpdatedUptimeSec!!.isFinite() -> true
                else -> false
            }
            val explicitMono: Double? = if (hasInvalidExplicitMono) {
                null
            } else {
                (monotonicUptimeSec ?: telemetry.lastUpdatedUptimeSec)?.takeIf { it.isFinite() }
            }
            val hasInvalidCaptureWall = captureWallTimestampSec != null && !captureWallTimestampSec.isFinite()
            val validCaptureWall: Double? = if (hasInvalidCaptureWall) null else captureWallTimestampSec
            val validWall: Double? = atTimestampSec.takeIf { it.isFinite() }

            val hasValidDeviceUUID = isValidStableDeviceId(deviceId)
            val isRevocationEvent = !connected || !hasValidDeviceUUID

            // Cross-session isolation BEFORE any state mutation.
            val membershipWallTimestamp: Double = if (isRevocationEvent) {
                validCaptureWall ?: Double.NaN
            } else {
                validCaptureWall ?: validWall ?: Double.NaN
            }
            val canCheckMembership = !isRevocationEvent || explicitMono != null || validCaptureWall != null
            if (sessionActive &&
                canCheckMembership &&
                !isBMSEventBelongingToCurrentSessionLocked(
                    eventMonotonicUptime = explicitMono,
                    eventWallTimestamp = membershipWallTimestamp
                )
            ) {
                return@synchronized
            }

            // Strict clock/generation separation for same-session out-of-order rejection.
            val isOlderThanLatestBMS: Boolean = run {
                val lastGen = _bmsLastConnectionGeneration
                if (connectionGeneration != null && lastGen != null) {
                    if (connectionGeneration < lastGen) return@run true
                    if (connectionGeneration > lastGen) return@run false
                }
                if (explicitMono != null) {
                    val lastMono = _bmsLastExplicitMonotonicUptime
                    if (lastMono != null && lastMono.isFinite() && explicitMono < lastMono) return@run true
                    return@run false
                }
                if (validCaptureWall != null) {
                    val lastCaptureWall = _bmsLastCaptureWallTimestamp
                    if (lastCaptureWall != null && lastCaptureWall.isFinite() && validCaptureWall < lastCaptureWall) return@run true
                    return@run false
                }
                if (validWall != null) {
                    val lastWall = _bmsUpdatedAt
                    if (lastWall != null && lastWall.isFinite() && validWall < lastWall) return@run true
                }
                false
            }

            val isStrictlyOlderRevocation: Boolean = run {
                val lastGen = _bmsLastConnectionGeneration
                if (connectionGeneration != null && lastGen != null) {
                    if (connectionGeneration < lastGen) return@run true
                    if (connectionGeneration > lastGen) return@run false
                }
                val lastMono = _bmsLastExplicitMonotonicUptime
                if (explicitMono != null && lastMono != null && lastMono.isFinite()) {
                    return@run explicitMono < lastMono
                }
                false
            }

            if (connected) {
                if (hasInvalidExplicitMono || validWall == null || hasInvalidCaptureWall) {
                    val sid = sessionId
                    if (sessionActive && sid != null && hasValidDeviceUUID) {
                        val normId = deviceId!!.trim().uppercase(Locale.US)
                        batterySnapshotCoordinator.recordObservedTarget(
                            sessionId = sid,
                            target = RideBatteryProfileTarget.OnlineBMS(normId),
                            confirmedProfile = null,
                            eventUptime = monotonicUptimeSec ?: telemetry.lastUpdatedUptimeSec,
                            wallTimestamp = if (hasInvalidCaptureWall) captureWallTimestampSec else atTimestampSec
                        )
                    }
                    return@synchronized
                }
                if (isOlderThanLatestBMS) {
                    if (hasValidDeviceUUID) {
                        val sid = sessionId
                        if (sessionActive && sid != null) {
                            val normId = deviceId!!.trim().uppercase(Locale.US)
                            batterySnapshotCoordinator.recordObservedTarget(
                                sessionId = sid,
                                target = RideBatteryProfileTarget.OnlineBMS(normId),
                                confirmedProfile = null,
                                eventUptime = explicitMono,
                                wallTimestamp = if (explicitMono != null) validCaptureWall else (validCaptureWall ?: validWall),
                                allowSnapshotCapture = false
                            )
                        }
                        return@synchronized
                    }
                    if (isStrictlyOlderRevocation) {
                        return@synchronized
                    }
                    if (_bmsDeviceId != null) {
                        _bmsDeviceId = null
                        sessionLockedTransientNominalV = null
                    }
                    if (connectionGeneration != null) {
                        _bmsLastConnectionGeneration = max(_bmsLastConnectionGeneration ?: connectionGeneration, connectionGeneration)
                    }
                    val sid = sessionId
                    if (sessionActive && sid != null) {
                        batterySnapshotCoordinator.revokeBackfillEligibility(
                            sessionId = sid,
                            eventUptime = null,
                            wallTimestamp = validCaptureWall ?: validWall,
                            isWallTimestampExplicitCapture = validCaptureWall != null,
                            connectionGeneration = connectionGeneration
                        )
                    }
                    return@synchronized
                }
                _bmsConnected = true
                if (hasValidDeviceUUID) {
                    val normId = deviceId!!.trim().uppercase(Locale.US)
                    if (_bmsDeviceId != normId) {
                        sessionLockedTransientNominalV = null
                    }
                    _bmsDeviceId = normId
                } else if (_bmsDeviceId != null) {
                    _bmsDeviceId = null
                    sessionLockedTransientNominalV = null
                }
                val isCaptureWallComparableToDelivery = validCaptureWall != null && validCaptureWall <= validWall
                _bmsTelemetry = telemetry
                _bmsUpdatedAt = atTimestampSec
                val generalUptime = explicitMono ?: validCaptureWall ?: atTimestampSec
                _bmsUpdatedMonotonicUptime = generalUptime
                if (explicitMono != null) {
                    _bmsLastExplicitMonotonicUptime = explicitMono
                }
                if (isCaptureWallComparableToDelivery && validCaptureWall != null) {
                    _bmsLastCaptureWallTimestamp = validCaptureWall
                }
                if (connectionGeneration != null) {
                    _bmsLastConnectionGeneration = max(_bmsLastConnectionGeneration ?: connectionGeneration, connectionGeneration)
                }
                val explicitPowerUptime = telemetry.powerUpdatedUptimeSec
                _bmsPowerUpdatedMonotonicUptime = when {
                    explicitPowerUptime != null && explicitPowerUptime.isFinite() -> explicitPowerUptime
                    telemetry.dischargePowerWatts != null -> generalUptime
                    else -> null
                }
                // NAV-08: Track SOC and remaining capacity freshness independently.
                val explicitSocUptime = telemetry.effectiveSocUpdatedUptimeSec
                _bmsSocUpdatedMonotonicUptime = when {
                    explicitSocUptime != null && explicitSocUptime.isFinite() -> explicitSocUptime
                    telemetry.socPercent != null -> generalUptime
                    else -> null
                }
                val explicitRemAhUptime = if (telemetry.isRemainingCapacityDerivedFromSoc) {
                    null
                } else {
                    telemetry.effectiveRemainingCapacityUpdatedUptimeSec
                }
                _bmsRemainingAhUpdatedMonotonicUptime = when {
                    telemetry.isRemainingCapacityDerivedFromSoc -> null
                    explicitRemAhUptime != null && explicitRemAhUptime.isFinite() -> explicitRemAhUptime
                    telemetry.remainingCapacityAh != null -> generalUptime
                    else -> null
                }
                if (prevBmsConnected != _bmsConnected || prevBmsId != _bmsDeviceId) {
                    shouldBumpNavContext = true
                }
                if (sessionActive) {
                    val powerFresh = isBMSPowerEligibleForCurrentSessionLocked(generalUptime)
                    updateSessionBMSExtremesLocked(telemetry, includePowerExtremes = powerFresh)
                    val sid = sessionId
                    if (sid != null) {
                        val coordinatorWallTimestamp: Double? = when {
                            explicitMono != null -> if (isCaptureWallComparableToDelivery) validCaptureWall else null
                            validCaptureWall != null -> if (isCaptureWallComparableToDelivery) validCaptureWall else null
                            else -> validWall
                        }
                        val normId = _bmsDeviceId
                        if (normId != null) {
                            batterySnapshotCoordinator.recordObservedTarget(
                                sessionId = sid,
                                target = RideBatteryProfileTarget.OnlineBMS(normId),
                                confirmedProfile = _persistedBatteryProfilesById[normId]?.toCoreProfile(),
                                eventUptime = explicitMono,
                                wallTimestamp = coordinatorWallTimestamp,
                                connectionGeneration = connectionGeneration,
                                isAuthoritativeLiveSample = false
                            )
                        } else {
                            batterySnapshotCoordinator.revokeBackfillEligibility(
                                sessionId = sid,
                                eventUptime = explicitMono,
                                wallTimestamp = validCaptureWall ?: validWall,
                                isWallTimestampExplicitCapture = validCaptureWall != null,
                                connectionGeneration = connectionGeneration
                            )
                        }
                    }
                }
            } else {
                if (isStrictlyOlderRevocation) {
                    return@synchronized
                }
                _bmsConnected = false
                _bmsTelemetry = null
                _bmsUpdatedAt = null
                _bmsUpdatedMonotonicUptime = null
                _bmsLastExplicitMonotonicUptime = null
                _bmsLastCaptureWallTimestamp = null
                _bmsPowerUpdatedMonotonicUptime = null
                _bmsSocUpdatedMonotonicUptime = null
                _bmsRemainingAhUpdatedMonotonicUptime = null
                lastResetBMSPowerMonotonicUptime = null
                _bmsDeviceId = null
                sessionLockedTransientNominalV = null
                if (connectionGeneration != null) {
                    _bmsLastConnectionGeneration = max(_bmsLastConnectionGeneration ?: connectionGeneration, connectionGeneration)
                }
                val sid = sessionId
                if (sessionActive && sid != null) {
                    batterySnapshotCoordinator.revokeBackfillEligibility(
                        sessionId = sid,
                        eventUptime = explicitMono,
                        wallTimestamp = validCaptureWall ?: validWall,
                        isWallTimestampExplicitCapture = validCaptureWall != null,
                        connectionGeneration = connectionGeneration
                    )
                }
                if (prevBmsConnected != _bmsConnected || prevBmsId != _bmsDeviceId) {
                    shouldBumpNavContext = true
                }
            }
        }
        if (shouldBumpNavContext) {
            GlobalNavigationEnergyOverlay.bumpContextRevision()
        }
    }

    /** Returns the latest cached BMS telemetry and connection status. */
    fun currentBMSState(atMonotonicUptimeSec: Double? = null): CachedBMSState = synchronized(lock) {
        if (!_bmsConnected || _bmsTelemetry == null) {
            return@synchronized CachedBMSState(telemetry = null, connected = false)
        }
        if (atMonotonicUptimeSec != null && !isBMSFreshLocked(atMonotonicUptimeSec)) {
            return@synchronized CachedBMSState(telemetry = null, connected = false)
        }
        CachedBMSState(telemetry = _bmsTelemetry, connected = true)
    }

    /** Pure read-only snapshot for [CustomOverlayHub.drawPostFrame]. NEVER mutates session state. */
    fun currentOverlaySnapshot(
        atMonotonicUptimeSec: Double = clockSec()
    ): CustomRideOverlaySnapshot = synchronized(lock) {
        val fresh = isBMSFreshLocked(atMonotonicUptimeSec)
        CustomRideOverlaySnapshot(
            energyMetrics = latestMetrics,
            bmsTelemetry = if (fresh) _bmsTelemetry else null,
            bmsConnected = _bmsConnected,
            bmsIsFresh = fresh
        )
    }

    /**
     * Pure read-only battery energy input for [NavigationEnergyPredictor] and [NavigationEnergyOverlayState] (NAV-02/03/05/08).
     * Strictly isolates BMS vs Vehicle BLE channels, evaluates SOC & remainingAh freshness independently,
     * excludes derived remainingAh, and NEVER reads synthesized `snapshot.vehicleBatteryPercent` or `snapshot.batteryNominalVoltage`.
     */
    fun currentBatteryEnergyInput(
        snapshot: TelemetrySnapshot? = null,
        atMonotonicUptimeSec: Double = clockSec(),
        deviceId: String? = null,
        isDemoOrPreview: Boolean = false
    ): LiveBatteryEnergyInput = synchronized(lock) {
        val isDemo = isDemoOrPreview ||
            (snapshot?.isSimulated == true) ||
            (snapshot?.telemetrySource == TelemetrySource.DEMO)
        if (isDemo) {
            return@synchronized LiveBatteryEnergyInput(isDemoOrPreview = true)
        }

        val bmsSocFresh = isBMSSocFreshLocked(atMonotonicUptimeSec)
        val bmsRemAhFresh = isBMSRemainingAhFreshLocked(atMonotonicUptimeSec)
        val bmsAnyFresh = bmsSocFresh || bmsRemAhFresh
        val tel = _bmsTelemetry

        val bmsSoc = if (bmsSocFresh) tel?.socPercent?.takeIf { it in 0..100 } else null
        val bmsRemAh = if (bmsRemAhFresh && tel?.isRemainingCapacityDerivedFromSoc != true) {
            tel?.remainingCapacityAh?.takeIf { it.isFinite() && it >= 0.0 }
        } else {
            null
        }
        val bmsDesignAh = if (bmsAnyFresh) tel?.designCapacityAh?.takeIf { it.isFinite() && it > 1.0 } else null

        // BMS nominal voltage strictly from BMS device profile / persisted nominal / BMS cell spec (NEVER synthesized snapshot).
        val bmsDeviceUUID = _bmsDeviceId?.takeIf { isValidStableDeviceId(it) }
        val bmsProfile = bmsDeviceUUID?.let { _persistedBatteryProfilesById[it]?.takeIf { p -> p.isUserConfirmed } }
            ?: if (bmsDeviceUUID == null) _config.defaultBatteryProfile?.takeIf { it.isUserConfirmed } else null
        val bmsNominalV: Double? = when {
            bmsProfile?.exactNominalVoltageV != null -> bmsProfile.exactNominalVoltageV
            bmsDeviceUUID != null && _persistedNominalVoltageByDevice[bmsDeviceUUID] != null ->
                _persistedNominalVoltageByDevice[bmsDeviceUUID]
            bmsAnyFresh && tel != null -> nominalVoltageFromBMSCellSpec(
                tel,
                chemistry = bmsProfile?.chemistry ?: tel.batteryChemistry,
                snapToStandardTier = false
            )
            else -> null
        }
        val bmsConfirmedPackWh = bmsProfile?.exactPackWh

        // Vehicle BLE channel: strictly fresh raw Ninebot BLE SOC (45s window), strictly bound to Vehicle BLE UUID.
        val vehicleSocFresh = run {
            val vSoc = _rawVehicleBleSocPercent
            val vAt = _rawVehicleBleSocUpdatedUptime
            if (!_vehicleBleConnected || vSoc == null || vSoc !in 0..100 || vAt == null || !atMonotonicUptimeSec.isFinite()) {
                false
            } else {
                val age = atMonotonicUptimeSec - vAt
                age.isFinite() && age >= -1.0 && age <= VEHICLE_BLE_SOC_MAX_AGE_SEC
            }
        }
        val vehicleDeviceUUID = _vehicleBleDeviceId?.takeIf { isValidStableDeviceId(it) }
        val vehicleProfile = vehicleDeviceUUID?.let { _persistedBatteryProfilesById[it]?.takeIf { p -> p.isUserConfirmed } }
            ?: if (vehicleDeviceUUID == null && bmsDeviceUUID == null) _config.defaultBatteryProfile?.takeIf { it.isUserConfirmed } else null
        val vehicleConfirmedPackWh = vehicleProfile?.exactPackWh

        val activeDeviceUUID = when {
            _bmsConnected && bmsAnyFresh && bmsDeviceUUID != null -> bmsDeviceUUID
            _vehicleBleConnected && vehicleDeviceUUID != null -> vehicleDeviceUUID
            deviceId != null && isValidStableDeviceId(deviceId) -> deviceId.trim().uppercase(Locale.US)
            else -> null
        }

        LiveBatteryEnergyInput(
            isDemoOrPreview = false,
            bmsConnected = _bmsConnected,
            bmsIsFresh = bmsAnyFresh,
            bmsSocPercent = bmsSoc,
            bmsRemainingAh = bmsRemAh,
            bmsDesignAh = bmsDesignAh,
            bmsNominalVoltageV = bmsNominalV,
            vehicleBleConnected = _vehicleBleConnected,
            vehicleSocPercent = if (vehicleSocFresh) _rawVehicleBleSocPercent else null,
            activeDeviceUUID = activeDeviceUUID,
            confirmedProfilePackWh = null,
            bmsConfirmedProfilePackWh = bmsConfirmedPackWh,
            vehicleConfirmedProfilePackWh = vehicleConfirmedPackWh
        )
    }

    /**
     * Primary telemetry ingestion entry point (called from telemetry pipeline, NEVER from renderers).
     */
    fun ingestTelemetry(input: LiveRideTelemetryInput): CustomEnergyMetrics {
        val snapshot = input.snapshot
        val mono = input.monotonicUptimeSec
        val wallTs = input.wallTimestampSec

        var dirtyCallback: ((String, Int) -> Unit)? = null
        var dirtySessionId: String? = null
        var dirtyUnflushedCount = 0

        val metrics: CustomEnergyMetrics = synchronized(lock) {
            // Strict isolation: simulated / demo / non-live frames NEVER touch real session state.
            if (!input.isLiveSession ||
                snapshot.isSimulated ||
                snapshot.telemetrySource == TelemetrySource.DEMO ||
                !mono.isFinite()
            ) {
                return@synchronized latestMetrics
            }

            val validSpeedKmh = resolveDistanceSpeedKmhLocked(input)
            val effectiveNinebotConnected = input.ninebotBleConnected ?: snapshot.bleConnected
            val effectiveBmsConnected = input.bmsConnected ?: _bmsConnected
            val hasVehicleOrDashboardOrBmsLink = input.isStreaming ||
                snapshot.dashboardConnected ||
                effectiveNinebotConnected ||
                effectiveBmsConnected
            val isValidVehiclePoweredOn = effectiveNinebotConnected && input.vehiclePowerState == VehiclePowerState.POWERED_ON
            val isVehicleExplicitlyPoweredOff = effectiveNinebotConnected && input.vehiclePowerState == VehiclePowerState.POWERED_OFF
            val hasCredibleMotion = (validSpeedKmh ?: 0.0) > RIDE_START_SPEED_THRESHOLD_KMH

            // Tri-state + hardware-link auto-start gate:
            // Never auto-start solely from phone GPS motion without dashboard/streaming/vehicle BLE/BMS link (prevents indoor GPS drift false trips).
            // UNKNOWN never auto-starts from BLE alone; POWERED_OFF blocks all stationary starts.
            var sessionJustStarted = false
            if (!sessionActive) {
                val rawShouldStart = input.isStreaming ||
                    snapshot.dashboardConnected ||
                    isValidVehiclePoweredOn ||
                    (hasVehicleOrDashboardOrBmsLink && hasCredibleMotion)
                val shouldStart = if (isVehicleExplicitlyPoweredOff) {
                    hasVehicleOrDashboardOrBmsLink && hasCredibleMotion
                } else {
                    rawShouldStart
                }
                if (!shouldStart) {
                    lastBleConnected = snapshot.bleConnected
                    lastMonotonicUptimeSec = null
                    if (!snapshot.hasGPSFix) {
                        latestCoordinate = null
                    }
                    latestMetrics = computeEnergyMetricsLocked(
                        snapshot = snapshot,
                        monotonicUptimeSec = mono,
                        deviceId = input.deviceId,
                        configuredNominalVoltage = input.configuredNominalVoltage
                    )
                    return@synchronized latestMetrics
                }
                sessionActive = true
                sessionJustStarted = true
                sessionId = UUID.randomUUID().toString()
                sessionStartedAt = wallTs
                com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticLogStore.shared.info(
                    module = com.zyfzsi.ninebotdash.core.custom.CustomDiagModule.RIDE_HUB,
                    event = "session_started",
                    message = "骑行会话已启动",
                    sessionId = sessionId,
                    kv = mapOf(
                        "streaming" to input.isStreaming.toString(),
                        "ble" to effectiveNinebotConnected.toString(),
                        "power" to input.vehiclePowerState.name
                    )
                )
                sessionLastActiveWallTimestamp = wallTs
                sessionStartedMonotonicUptime = mono
                accumulatedActiveDurationSec = 0.0
                sessionDeviceId = input.deviceId ?: _bmsDeviceId
                sessionVehicleBleDeviceId = _vehicleBleDeviceId
                lastMonotonicUptimeSec = mono
                lastVehicleOdoKm = null
                odometerAccumulator = RideSessionOdometerAccumulator(
                    appliedMultiplier = currentOdometerMultiplier,
                    followHallMultiplier = currentOdometerFollowsHall,
                    sessionStartUptimeSec = mono
                )
                val bms = _bmsTelemetry
                if (isBMSFreshLocked(mono) && bms != null) {
                    updateSessionBMSExtremesLocked(
                        bms,
                        includePowerExtremes = isBMSPowerEligibleForCurrentSessionLocked(mono)
                    )
                    val sid = sessionId
                    val cachedBMS = _bmsDeviceId
                    if (sid != null && cachedBMS != null && isValidStableDeviceId(cachedBMS)) {
                        batterySnapshotCoordinator.recordObservedTarget(
                            sessionId = sid,
                            target = RideBatteryProfileTarget.OnlineBMS(cachedBMS),
                            confirmedProfile = null,
                            eventUptime = null,
                            allowSnapshotCapture = false
                        )
                    }
                }
            }

            if (!input.deviceId.isNullOrEmpty()) {
                sessionDeviceId = input.deviceId
            }
            if (sessionVehicleBleDeviceId == null && _vehicleBleDeviceId != null) {
                sessionVehicleBleDeviceId = _vehicleBleDeviceId
            }
            val activeSid = sessionId
            if (activeSid != null) {
                val validWall: Double? = if (wallTs.isFinite()) wallTs else null
                if (input.bmsConnected == false) {
                    batterySnapshotCoordinator.revokeBackfillEligibility(
                        sessionId = activeSid,
                        eventUptime = mono,
                        wallTimestamp = validWall
                    )
                } else {
                    val rawBMS = input.onlineBMSDeviceUUID
                    if (rawBMS != null && isValidStableDeviceId(rawBMS)) {
                        val normBMS = rawBMS.trim().uppercase(Locale.US)
                        val profile = _persistedBatteryProfilesById[normBMS]?.toCoreProfile()
                        batterySnapshotCoordinator.recordObservedTarget(
                            sessionId = activeSid,
                            target = RideBatteryProfileTarget.OnlineBMS(normBMS),
                            confirmedProfile = profile,
                            eventUptime = mono,
                            wallTimestamp = validWall,
                            isAuthoritativeLiveSample = true
                        )
                    } else if (input.bmsConnected == true) {
                        batterySnapshotCoordinator.revokeBackfillEligibility(
                            sessionId = activeSid,
                            eventUptime = mono,
                            wallTimestamp = validWall
                        )
                    }
                }
            }
            if (wallTs.isFinite() && wallTs > 0.0) {
                sessionLastActiveWallTimestamp = max(sessionLastActiveWallTimestamp ?: wallTs, wallTs)
            }

            val bleJustReconnected = snapshot.bleConnected && !lastBleConnected
            lastBleConnected = snapshot.bleConnected

            updateOdometerAccumulatorLocked(
                input = input,
                validSpeedKmh = validSpeedKmh,
                resetBaseline = bleJustReconnected || sessionJustStarted
            )

            val effectivePower = resolvePowerWattsLocked(input)

            val prevMono = lastMonotonicUptimeSec
            if (sessionJustStarted) {
                if (effectivePower != null && effectivePower.isFinite()) {
                    lastValidPowerWatts = if (abs(effectivePower) > POWER_DEADBAND_WATTS) effectivePower else 0.0
                    lastValidPowerMonotonicUptime = mono
                } else {
                    lastValidPowerWatts = null
                    lastValidPowerMonotonicUptime = null
                }
            } else if (prevMono != null) {
                val dt = mono - prevMono
                if (dt < 0.0) {
                    return@synchronized latestMetrics
                }
                if (dt > 0.0 && dt <= MAX_INTEGRATION_DT_SEC) {
                    accumulatedActiveDurationSec += dt
                    // 1. Trapezoidal power integration with ±15W deadband, NaN/Inf rejection, and 3.0s dt clamp
                    if (effectivePower != null && effectivePower.isFinite()) {
                        val currentDeadbandedP = if (abs(effectivePower) > POWER_DEADBAND_WATTS) effectivePower else 0.0
                        val prevP = lastValidPowerWatts
                        val prevAt = lastValidPowerMonotonicUptime
                        val prevDeadbandedP = if (
                            prevP != null &&
                            prevAt != null &&
                            (mono - prevAt) <= EnergyCredibilityPolicy.MAX_POWER_SAMPLE_AGE_SEC
                        ) {
                            prevP
                        } else {
                            currentDeadbandedP
                        }
                        val delta = EnergyCredibilityPolicy.trapezoidalEnergyWh(
                            prevPowerW = prevDeadbandedP,
                            currentPowerW = currentDeadbandedP,
                            dtSec = dt
                        )
                        consumedWh += delta.dischargeWh
                        regenWh += delta.regenWh
                        if (effectivePower > POWER_DEADBAND_WATTS) {
                            sessionPeakPowerW = max(sessionPeakPowerW, effectivePower)
                        } else if (effectivePower < -POWER_DEADBAND_WATTS) {
                            sessionPeakRegenW = max(sessionPeakRegenW, abs(effectivePower))
                        }
                        lastValidPowerWatts = currentDeadbandedP
                        lastValidPowerMonotonicUptime = mono
                    }

                    // 1.5 Moving duration accumulation (speed >= 2.0 km/h)
                    if (validSpeedKmh != null && validSpeedKmh >= 2.0) {
                        sessionMovingDurationSec += dt
                    }

                    // 2. Single-source continuous distance integration (NEVER adds 100m-quantized tripDistanceKm).
                    if (validSpeedKmh != null && validSpeedKmh > 0.5) {
                        val deltaKm = (validSpeedKmh * dt) / 3600.0
                        if (deltaKm > 0.0 && deltaKm < 2.0) {
                            sessionDistanceKm += deltaKm
                            val lastPt = energyWindow.lastOrNull()
                            if (lastPt != null && sessionDistanceKm - lastPt.cumKm >= WINDOW_SAMPLE_STEP_KM) {
                                energyWindow.addLast(
                                    EnergyWindowSample(
                                        cumKm = sessionDistanceKm,
                                        cumConsumedWh = consumedWh,
                                        cumRegenWh = regenWh
                                    )
                                )
                                trimEnergyWindowLocked()
                            }
                        }
                    }
                } else if (dt > MAX_INTEGRATION_DT_SEC) {
                    // Re-anchor power state across blind gaps without integrating across the gap.
                    if (effectivePower != null && effectivePower.isFinite()) {
                        lastValidPowerWatts = if (abs(effectivePower) > POWER_DEADBAND_WATTS) effectivePower else 0.0
                        lastValidPowerMonotonicUptime = mono
                    } else {
                        lastValidPowerWatts = null
                        lastValidPowerMonotonicUptime = null
                    }
                }
            }

            lastMonotonicUptimeSec = mono
            if (validSpeedKmh != null) {
                sessionMaxSpeedKmh = max(sessionMaxSpeedKmh, validSpeedKmh)
            }
            if (effectivePower != null && effectivePower.isFinite()) {
                if (effectivePower > POWER_DEADBAND_WATTS) {
                    sessionPeakPowerW = max(sessionPeakPowerW, effectivePower)
                } else if (effectivePower < -POWER_DEADBAND_WATTS) {
                    sessionPeakRegenW = max(sessionPeakRegenW, abs(effectivePower))
                }
            }

            if (sessionActive) {
                val bmsFreshForSession = isBMSFreshLocked(mono)
                val armedByUnknownPowerBLE = effectiveNinebotConnected &&
                    input.vehiclePowerState == VehiclePowerState.UNKNOWN &&
                    snapshot.telemetrySource == TelemetrySource.VEHICLE_BLE &&
                    validSpeedKmh != null
                val validVehicleNow = !isVehicleExplicitlyPoweredOff && (
                    isValidVehiclePoweredOn ||
                        snapshot.telemetrySource == TelemetrySource.EXTERNAL_CONTROLLER ||
                        armedByUnknownPowerBLE ||
                        (input.bmsConnected == true && bmsFreshForSession)
                    )
                if (validVehicleNow) {
                    sessionHasEverConnectedValidVehicle = true
                    hasSeenActiveVehicle = true
                    hasTriggeredForCurrentOff = false
                    if (armedByUnknownPowerBLE) {
                        sessionArmedByUnknownPowerVehicleBLE = true
                    }
                }

                updateSessionV2DimensionsLocked(
                    snapshot = snapshot,
                    atMonotonicUptime = mono,
                    validSpeedKmh = validSpeedKmh
                )
                val trackSpeedKmh = validSpeedKmh ?: TripTrackPoint.MISSING_SPEED_SENTINEL
                val bmsFresh = bmsFreshForSession
                val cellDelta = if (bmsFresh) _bmsTelemetry?.deltaCellMillivolts else null
                val cellSampleTime = if (cellDelta != null) _bmsTelemetry?.cellDeltaSampleTimestamp else null
                val tpVoltage = (if (bmsFresh) _bmsTelemetry?.packVoltageVolts else null) ?: snapshot.vehicleBatteryVoltage
                val tpCurrent = if (bmsFresh) _bmsTelemetry?.currentAmps else null
                val tpSoc = (if (bmsFresh) _bmsTelemetry?.socPercent else null) ?: snapshot.vehicleBatteryPercent
                val tpGear = if (snapshot.vehicleGear.isSamplePreview) null else snapshot.vehicleGear.rawValue

                var didPersistValidGPSPoint = false
                val effectiveCoord = input.coordinateSample ?: latestCoordinate
                if (effectiveCoord != null &&
                    effectiveCoord.isValidFix &&
                    snapshot.hasGPSFix &&
                    TripGeoMath.isValidCoordinate(effectiveCoord.latitude, effectiveCoord.longitude)
                ) {
                    val coordAge = mono - effectiveCoord.fixUptimeSec
                    val maxCoordAge = max(0.5, _config.maxGPSAgeForDistanceSec)
                    val isFreshCoord = coordAge.isFinite() && coordAge >= -1.0 && coordAge <= maxCoordAge
                    val isDuplicateSample = run {
                        val sampleTs = effectiveCoord.sampleTimestampSec
                        val prevTs = lastRecordedCoordSampleTimestamp
                        if (sampleTs != null && prevTs != null) {
                            return@run abs(sampleTs - prevTs) < 1e-4
                        }
                        val prevFix = lastRecordedCoordFixUptime
                        if (prevFix != null) {
                            return@run abs(effectiveCoord.fixUptimeSec - prevFix) < 1e-4
                        }
                        false
                    }
                    if (isFreshCoord && !isDuplicateSample) {
                        val explicitValidAlt = snapshot.hasValidAltitude
                        val alt = when {
                            explicitValidAlt == false -> 0.0
                            snapshot.altitudeMeters.isFinite() && abs(snapshot.altitudeMeters) > 0.01 -> snapshot.altitudeMeters
                            effectiveCoord.altitudeMeters.isFinite() && abs(effectiveCoord.altitudeMeters) > 0.01 -> effectiveCoord.altitudeMeters
                            else -> 0.0
                        }
                        val didAppend = appendTrackPointIfNeededLocked(
                            timestamp = wallTs,
                            latitude = effectiveCoord.latitude,
                            longitude = effectiveCoord.longitude,
                            altitudeMeters = alt,
                            speedKmh = trackSpeedKmh,
                            powerWatts = effectivePower,
                            cellDeltaMv = cellDelta,
                            cellDeltaSampleTimestamp = cellSampleTime,
                            voltageV = tpVoltage,
                            currentA = tpCurrent,
                            socPercent = tpSoc,
                            gearRaw = tpGear,
                            horizontalAccuracyMeters = effectiveCoord.horizontalAccuracyMeters,
                            allowCoordinateLess = false
                        )
                        if (didAppend) {
                            didPersistValidGPSPoint = true
                            lastRecordedCoordFixUptime = effectiveCoord.fixUptimeSec
                            lastRecordedCoordSampleTimestamp = effectiveCoord.sampleTimestampSec
                        }
                    }
                } else if (!snapshot.hasGPSFix) {
                    latestCoordinate = null
                }

                if (!didPersistValidGPSPoint) {
                    val hasFreshNonGPSTelemetry = (validSpeedKmh != null && snapshot.telemetrySource.isDirectBLE) ||
                        effectivePower != null ||
                        (bmsFresh && (_bmsTelemetry?.packVoltageVolts != null || _bmsTelemetry?.currentAmps != null))
                    if (hasFreshNonGPSTelemetry) {
                        appendTrackPointIfNeededLocked(
                            timestamp = wallTs,
                            latitude = 0.0,
                            longitude = 0.0,
                            altitudeMeters = 0.0,
                            speedKmh = trackSpeedKmh,
                            powerWatts = effectivePower,
                            cellDeltaMv = cellDelta,
                            cellDeltaSampleTimestamp = cellSampleTime,
                            voltageV = tpVoltage,
                            currentA = tpCurrent,
                            socPercent = tpSoc,
                            gearRaw = tpGear,
                            allowCoordinateLess = true
                        )
                    }
                }

                val sid = sessionId
                val cb = _onSessionDirty
                if (sid != null && cb != null) {
                    dirtyCallback = cb
                    dirtySessionId = sid
                    dirtyUnflushedCount = bufferedTrackPoints.size
                }
            }

            latestMetrics = computeEnergyMetricsLocked(
                snapshot = snapshot,
                monotonicUptimeSec = mono,
                deviceId = input.deviceId,
                configuredNominalVoltage = input.configuredNominalVoltage
            )
            latestMetrics
        }

        val sid = dirtySessionId
        val cb = dirtyCallback
        if (sid != null && cb != null) {
            cb(sid, dirtyUnflushedCount)
        }
        return metrics
    }

    /**
     * Legacy compatibility shim; prefer [ingestTelemetry] from the telemetry pipeline.
     */
    @Deprecated("Use ingestTelemetry() from telemetry pipeline instead of renderer")
    fun ingestRenderSnapshot(
        snapshot: TelemetrySnapshot,
        isStreaming: Boolean = false
    ): CustomEnergyMetrics {
        val ts = snapshot.timestampMs / 1000.0
        val input = LiveRideTelemetryInput(
            snapshot = snapshot,
            monotonicUptimeSec = ts,
            wallTimestampSec = ts,
            isStreaming = isStreaming,
            isLiveSession = !snapshot.isSimulated && snapshot.telemetrySource != TelemetrySource.DEMO,
            gpsSpeedValid = snapshot.hasGPSFix || snapshot.telemetrySource.isDirectBLE,
            gpsAgeSeconds = null,
            deviceId = null,
            configuredNominalVoltage = null
        )
        return ingestTelemetry(input)
    }

    /**
     * Evaluates the #10 power-off / BLE-disconnect 5-second debounced auto-stop state machine.
     */
    fun evaluatePowerOffAutoStop(
        isStreaming: Boolean,
        bleConnected: Boolean,
        vehicleMainPowerOn: Boolean?,
        isSimulated: Boolean,
        atTimestampSec: Double,
        externalControllerConnected: Boolean = false,
        bmsConnected: Boolean = false,
        hasValidVehicleSpeed: Boolean = false
    ): PowerOffAutoStopAction? {
        var archivedCallback: ((CustomTripArchiveSummary) -> Unit)? = null
        var archivedToNotify: CustomTripArchiveSummary? = null
        var recordedCallback: ((RecordedTrip) -> Unit)? = null
        var recordedToNotify: RecordedTrip? = null
        var discardedCallback: ((String) -> Unit)? = null
        var discardedSessionId: String? = null

        val action: PowerOffAutoStopAction? = synchronized(lock) {
            if (isSimulated) {
                pendingPowerOffSince = null
                pendingPowerOffReason = null
                return@synchronized null
            }

            val explicitlyPoweredOff = bleConnected && vehicleMainPowerOn == false
            val vehicleOnline = if (explicitlyPoweredOff) {
                false
            } else {
                (bleConnected && vehicleMainPowerOn == true) ||
                    externalControllerConnected ||
                    bmsConnected ||
                    (bleConnected && vehicleMainPowerOn == null && (hasValidVehicleSpeed || sessionArmedByUnknownPowerVehicleBLE))
            }
            if (vehicleOnline) {
                if (pendingPowerOffSince != null) {
                    com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticLogStore.shared.info(
                        module = com.zyfzsi.ninebotdash.core.custom.CustomDiagModule.RIDE_HUB,
                        event = "power_off_debounce_cancelled",
                        message = "车辆恢复在线，取消关机自动停止防抖",
                        sessionId = sessionId,
                        kv = mapOf("prevReason" to (pendingPowerOffReason?.rawValue ?: "unknown"))
                    )
                }
                hasSeenActiveVehicle = true
                pendingPowerOffSince = null
                pendingPowerOffReason = null
                hasTriggeredForCurrentOff = false
                return@synchronized null
            }

            if (bleConnected &&
                vehicleMainPowerOn == null &&
                !externalControllerConnected &&
                !bmsConnected &&
                !sessionArmedByUnknownPowerVehicleBLE
            ) {
                return@synchronized null
            }

            if (!_config.autoStopOnPowerOffEnabled) {
                pendingPowerOffSince = null
                pendingPowerOffReason = null
                return@synchronized null
            }

            if (!hasSeenActiveVehicle || hasTriggeredForCurrentOff) {
                return@synchronized null
            }

            val reason = if (!bleConnected && !externalControllerConnected && !bmsConnected) {
                PowerOffAutoStopReason.BLE_DISCONNECTED
            } else {
                PowerOffAutoStopReason.VEHICLE_POWERED_OFF
            }

            val since = pendingPowerOffSince
            if (since != null) {
                if (atTimestampSec < since) {
                    pendingPowerOffSince = atTimestampSec
                    pendingPowerOffReason = reason
                    return@synchronized null
                }
                if (atTimestampSec - since >= max(0.5, _config.powerOffDebounceSec)) {
                    hasTriggeredForCurrentOff = true
                    val finalReason = pendingPowerOffReason ?: reason
                    pendingPowerOffSince = null
                    pendingPowerOffReason = null
                    com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticLogStore.shared.info(
                        module = com.zyfzsi.ninebotdash.core.custom.CustomDiagModule.RIDE_HUB,
                        event = "power_off_debounce_triggered",
                        message = "关机自动停止防抖触发",
                        sessionId = sessionId,
                        kv = mapOf(
                            "reason" to finalReason.rawValue,
                            "elapsedSec" to String.format(Locale.US, "%.1f", atTimestampSec - since)
                        )
                    )

                    val (packet, discardedId) = freezeAndDetachActiveSessionLocked(
                        atTimestampSec = atTimestampSec,
                        reason = finalReason.rawValue,
                        bypassMinimumDistance = false
                    )
                    discardedSessionId = discardedId
                    discardedCallback = _onShortSessionDiscarded

                    var recorded: RecordedTrip? = null
                    if (packet != null) {
                        archivedCallback = _onTripArchived
                        archivedToNotify = packet.summary
                        val fullTrip = RecordedTrip(
                            summary = packet.summary,
                            trackPoints = packet.tailTrackPoints.map { it.point }
                        )
                        recorded = fullTrip
                        recordedCallback = _onRecordedTripArchived
                        recordedToNotify = fullTrip
                    }

                    return@synchronized PowerOffAutoStopAction(
                        shouldStopStreaming = isStreaming,
                        reason = finalReason,
                        archivedTrip = packet?.summary,
                        recordedTrip = recorded,
                        frozenPacket = packet
                    )
                }
                return@synchronized null
            } else {
                pendingPowerOffSince = atTimestampSec
                pendingPowerOffReason = reason
                com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticLogStore.shared.info(
                    module = com.zyfzsi.ninebotdash.core.custom.CustomDiagModule.RIDE_HUB,
                    event = "power_off_debounce_armed",
                    message = "进入关机自动停止防抖倒计时",
                    sessionId = sessionId,
                    kv = mapOf(
                        "reason" to reason.rawValue,
                        "debounceSec" to String.format(Locale.US, "%.1f", max(0.5, _config.powerOffDebounceSec))
                    )
                )
                return@synchronized null
            }
        }

        val sid = discardedSessionId
        val dcb = discardedCallback
        if (sid != null && dcb != null) {
            dcb(sid)
        }
        val trip = archivedToNotify
        val cb = archivedCallback
        if (trip != null && cb != null) {
            cb(trip)
        }
        val rec = recordedToNotify
        val rcb = recordedCallback
        if (rec != null && rcb != null) {
            rcb(rec)
        }
        return action
    }

    /**
     * Atomically freezes and detaches the active session into an immutable [FrozenTripArchivePacket]
     * while immediately resetting the active session to idle.
     *
     * Guarantees:
     * - Strictly idempotent per `sessionId`: repeated manual / stop_streaming / power-off calls never produce duplicates.
     * - New telemetry immediately starts a brand-new session with a fresh `sessionId` and never touches the frozen packet.
     * - Zero disk I/O occurs inside the lock.
     */
    fun freezeAndDetachActiveSessionForArchive(
        atTimestampSec: Double = System.currentTimeMillis() / 1000.0,
        reason: String = "manual",
        bypassMinimumDistance: Boolean = false
    ): FrozenTripArchivePacket? {
        var summaryCallback: ((CustomTripArchiveSummary) -> Unit)? = null
        var discardedCallback: ((String) -> Unit)? = null
        var discardedSessionId: String? = null

        val packet: FrozenTripArchivePacket? = synchronized(lock) {
            val (frozen, discardedId) = freezeAndDetachActiveSessionLocked(
                atTimestampSec = atTimestampSec,
                reason = reason,
                bypassMinimumDistance = bypassMinimumDistance
            )
            discardedSessionId = discardedId
            discardedCallback = _onShortSessionDiscarded
            if (frozen != null) {
                summaryCallback = _onTripArchived
            }
            frozen
        }

        val sid = discardedSessionId
        val dcb = discardedCallback
        if (sid != null && dcb != null) {
            dcb(sid)
        }
        if (packet != null) {
            summaryCallback?.invoke(packet.summary)
        }
        return packet
    }

    /** Manually archives the current session (if >= minimum distance) and resets accumulators. */
    fun finalizeAndArchiveCurrentSession(
        atTimestampSec: Double = System.currentTimeMillis() / 1000.0,
        reason: String = "manual"
    ): CustomTripArchiveSummary? =
        finalizeAndArchiveRecordedTrip(atTimestampSec = atTimestampSec, reason = reason)?.summary

    /**
     * Manually archives the current session with its full downsampled track (if >= minimum distance)
     * and resets accumulators. Preserved for backward compatibility with existing tests.
     */
    fun finalizeAndArchiveRecordedTrip(
        atTimestampSec: Double = System.currentTimeMillis() / 1000.0,
        reason: String = "manual"
    ): RecordedTrip? {
        var summaryCallback: ((CustomTripArchiveSummary) -> Unit)? = null
        var recordedCallback: ((RecordedTrip) -> Unit)? = null
        var discardedCallback: ((String) -> Unit)? = null
        var discardedSessionId: String? = null

        val recorded: RecordedTrip? = synchronized(lock) {
            val (packet, discardedId) = freezeAndDetachActiveSessionLocked(
                atTimestampSec = atTimestampSec,
                reason = reason,
                bypassMinimumDistance = false
            )
            discardedSessionId = discardedId
            discardedCallback = _onShortSessionDiscarded
            if (packet == null) return@synchronized null
            val fullTrip = RecordedTrip(
                summary = packet.summary,
                trackPoints = packet.tailTrackPoints.map { it.point }
            )
            summaryCallback = _onTripArchived
            recordedCallback = _onRecordedTripArchived
            fullTrip
        }
        val sid = discardedSessionId
        val dcb = discardedCallback
        if (sid != null && dcb != null) {
            dcb(sid)
        }
        if (recorded != null) {
            summaryCallback?.invoke(recorded.summary)
            recordedCallback?.invoke(recorded)
        }
        return recorded
    }

    // MARK: - Private Helpers (lock held)

    private fun resetSessionLocked() {
        lastMonotonicUptimeSec = null
        lastValidPowerWatts = null
        lastValidPowerMonotonicUptime = null
        sessionStartRemainingAh = null
        sessionLatestRemainingAh = null
        sessionVoltageSumV = 0.0
        sessionVoltageSampleCount = 0
        lastVehicleOdoKm = null
        lastBleConnected = false
        observedVehicleOdoDeltaKm = 0.0
        odometerAccumulator = RideSessionOdometerAccumulator(
            appliedMultiplier = currentOdometerMultiplier,
            followHallMultiplier = currentOdometerFollowsHall
        )
        lastNinebotBleConnectedForOdo = false
        lastGpsValidForOdo = false
        sessionDistanceKm = 0.0
        consumedWh = 0.0
        regenWh = 0.0
        energyWindow.clear()
        energyWindow.addLast(EnergyWindowSample(0.0, 0.0, 0.0))
        latestMetrics = CustomEnergyMetrics()
        sessionActive = false
        sessionId = null
        sessionStartedAt = null
        sessionLastActiveWallTimestamp = null
        sessionStartedMonotonicUptime = null
        accumulatedActiveDurationSec = 0.0
        sessionDeviceId = null
        sessionVehicleBleDeviceId = null
        sessionMaxSpeedKmh = 0.0
        sessionPeakPowerW = 0.0
        sessionPeakRegenW = 0.0
        sessionPeakDischargeCurrentA = 0.0
        sessionPeakChargeCurrentA = 0.0
        sessionMaxCellDeltaMv = null
        sessionMaxCellTempC = null
        sessionMaxMosTempC = null
        sessionMovingDurationSec = 0.0
        sessionElevationAccumulator.reset()
        sessionHasEverConnectedValidVehicle = false
        sessionArmedByUnknownPowerVehicleBLE = false
        sessionStartSocPercent = null
        sessionLatestSocPercent = null
        sessionStartVoltageV = null
        sessionLatestVoltageV = null
        sessionMinFrontTireBar = null
        sessionMinRearTireBar = null
        sessionWeatherText = null
        sessionAmbientTempC = null
        bufferedTrackPoints.clear()
        nextTrackSequence = 1
        lastFlushedTrackSequence = 0
        lastAppendedTrackPoint = null
        lastRecordedCoordFixUptime = null
        lastRecordedCoordSampleTimestamp = null
        sessionLockedTransientNominalV = null
        // Seal any pre-reset BMS power cache so it cannot participate in the next session's
        // energy integration or peak tracking, while keeping `_bmsTelemetry` intact for live UI display.
        lastResetBMSPowerMonotonicUptime = _bmsPowerUpdatedMonotonicUptime
    }

    private fun markSessionFrozenOrArchivedLocked(sid: String) {
        if (frozenOrArchivedSessionIds.add(sid)) {
            frozenOrArchivedSessionIdOrder.addLast(sid)
            if (frozenOrArchivedSessionIdOrder.size > 200) {
                val evicted = frozenOrArchivedSessionIdOrder.removeFirst()
                frozenOrArchivedSessionIds.remove(evicted)
            }
        }
    }

    private fun freezeAndDetachActiveSessionLocked(
        atTimestampSec: Double,
        reason: String,
        bypassMinimumDistance: Boolean
    ): Pair<FrozenTripArchivePacket?, String?> {
        val sid = sessionId
        if (!sessionActive || sid == null) {
            return Pair(null, null)
        }
        if (frozenOrArchivedSessionIds.contains(sid)) {
            resetSessionLocked()
            return Pair(null, null)
        }
        markSessionFrozenOrArchivedLocked(sid)

        val summary = archiveCurrentSessionLocked(
            sessionId = sid,
            endTs = atTimestampSec,
            reason = reason,
            bypassMinimumDistance = bypassMinimumDistance
        )
        val packet: FrozenTripArchivePacket?
        val discardedId: String?
        if (summary != null) {
            batterySnapshotCoordinator.freezeSession(sid)
            odometerAccumulator.makeSnapshot()?.let { odoSnap ->
                frozenOdometerSnapshotsBySessionId[sid] = odoSnap
                if (frozenOdometerSnapshotsBySessionId.size > 64) {
                    val oldestKey = frozenOdometerSnapshotsBySessionId.keys.firstOrNull()
                    if (oldestKey != null) frozenOdometerSnapshotsBySessionId.remove(oldestKey)
                }
            }
            archivedTripsHistory.add(0, summary)
            if (archivedTripsHistory.size > 50) {
                archivedTripsHistory.subList(50, archivedTripsHistory.size).clear()
            }
            packet = FrozenTripArchivePacket(
                sessionId = sid,
                summary = summary,
                tailTrackPoints = bufferedTrackPoints.toList(),
                lastFlushedSequence = lastFlushedTrackSequence,
                totalTrackPointCount = max(0, nextTrackSequence - 1),
                reason = reason,
                frozenAt = atTimestampSec
            )
            com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticLogStore.shared.info(
                module = com.zyfzsi.ninebotdash.core.custom.CustomDiagModule.RIDE_HUB,
                event = "trip_archived",
                message = "骑行会话已冻结归档",
                sessionId = sid,
                kv = mapOf(
                    "reason" to reason,
                    "distKm" to String.format(Locale.US, "%.2f", summary.distanceKm),
                    "durSec" to String.format(Locale.US, "%.0f", summary.durationSec),
                    "points" to packet.totalTrackPointCount.toString()
                )
            )
            val avgV = if (sessionVoltageSampleCount > 0) {
                sessionVoltageSumV / sessionVoltageSampleCount.toDouble()
            } else {
                null
            }
            val cc = EnergyCredibilityPolicy.coulombCounterCrossCheck(
                startRemainingAh = sessionStartRemainingAh,
                endRemainingAh = sessionLatestRemainingAh,
                avgVoltageV = avgV,
                integratedNetWh = consumedWh - regenWh
            )
            val devPct = cc?.deviationPercent
            if (devPct != null && abs(devPct) >= 25.0) {
                com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticLogStore.shared.warn(
                    module = com.zyfzsi.ninebotdash.core.custom.CustomDiagModule.RIDE_HUB,
                    event = "coulomb_crosscheck_divergence",
                    message = "库仑计与积分能耗偏差超过阈值",
                    sessionId = sid,
                    kv = mapOf(
                        "devPct" to String.format(Locale.US, "%.1f", devPct),
                        "ahDelta" to String.format(Locale.US, "%.2f", cc.consumedAhDelta),
                        "estWh" to String.format(Locale.US, "%.1f", cc.estimatedWh)
                    )
                )
            }
            discardedId = null
        } else {
            batterySnapshotCoordinator.discardUnfrozenSession(sid)
            com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticLogStore.shared.info(
                module = com.zyfzsi.ninebotdash.core.custom.CustomDiagModule.RIDE_HUB,
                event = "short_trip_discarded",
                message = "短途骑行会话未达归档阈值已丢弃",
                sessionId = sid,
                kv = mapOf(
                    "reason" to reason,
                    "distKm" to String.format(Locale.US, "%.3f", sessionDistanceKm),
                    "durSec" to String.format(Locale.US, "%.0f", accumulatedActiveDurationSec),
                    "minDistKm" to String.format(Locale.US, "%.2f", _config.minimumArchiveDistanceKm)
                )
            )
            packet = null
            discardedId = sid
        }
        resetSessionLocked()
        return Pair(packet, discardedId)
    }

    private fun isBMSEventBelongingToCurrentSessionLocked(
        eventMonotonicUptime: Double?,
        eventWallTimestamp: Double
    ): Boolean {
        val startMono = sessionStartedMonotonicUptime
        if (eventMonotonicUptime != null && eventMonotonicUptime.isFinite() &&
            startMono != null && startMono.isFinite()
        ) {
            return eventMonotonicUptime >= startMono
        }
        val startWall = sessionStartedAt
        if (eventWallTimestamp.isFinite() && startWall != null && startWall.isFinite()) {
            return eventWallTimestamp >= startWall
        }
        return true
    }

    private fun isBMSFreshLocked(atMonotonicUptimeSec: Double): Boolean {
        val updatedAt = _bmsUpdatedMonotonicUptime
        if (!_bmsConnected || _bmsTelemetry == null || updatedAt == null ||
            !atMonotonicUptimeSec.isFinite() || !updatedAt.isFinite()
        ) {
            return false
        }
        val age = atMonotonicUptimeSec - updatedAt
        return age >= -1.0 && age <= max(0.5, _config.bmsMaxAgeSec)
    }

    private fun isBMSSocFreshLocked(atMonotonicUptimeSec: Double): Boolean {
        val updatedAt = _bmsSocUpdatedMonotonicUptime
        if (!_bmsConnected || _bmsTelemetry?.socPercent == null || updatedAt == null ||
            !atMonotonicUptimeSec.isFinite() || !updatedAt.isFinite()
        ) {
            return false
        }
        val age = atMonotonicUptimeSec - updatedAt
        return age >= -1.0 && age <= max(1.0, _config.bmsSocMaxAgeSec)
    }

    private fun isBMSRemainingAhFreshLocked(atMonotonicUptimeSec: Double): Boolean {
        val tel = _bmsTelemetry
        val updatedAt = _bmsRemainingAhUpdatedMonotonicUptime
        if (!_bmsConnected || tel == null || tel.isRemainingCapacityDerivedFromSoc ||
            tel.remainingCapacityAh == null || updatedAt == null ||
            !atMonotonicUptimeSec.isFinite() || !updatedAt.isFinite()
        ) {
            return false
        }
        val age = atMonotonicUptimeSec - updatedAt
        return age >= -1.0 && age <= max(1.0, _config.bmsSocMaxAgeSec)
    }

    private fun isBMSPowerFreshLocked(atMonotonicUptimeSec: Double): Boolean {
        val tel = _bmsTelemetry
        val p = tel?.dischargePowerWatts
        val powerUpdatedAt = _bmsPowerUpdatedMonotonicUptime
        if (!_bmsConnected || p == null || !p.isFinite() || powerUpdatedAt == null ||
            !atMonotonicUptimeSec.isFinite() || !powerUpdatedAt.isFinite()
        ) {
            return false
        }
        val age = atMonotonicUptimeSec - powerUpdatedAt
        val maxAge = min(max(0.5, _config.bmsMaxAgeSec), EnergyCredibilityPolicy.MAX_POWER_SAMPLE_AGE_SEC)
        return age >= -1.0 && age <= maxAge
    }

    private fun isBMSPowerEligibleForCurrentSessionLocked(atMonotonicUptimeSec: Double): Boolean {
        if (!isBMSPowerFreshLocked(atMonotonicUptimeSec)) return false
        val powerUpdatedAt = _bmsPowerUpdatedMonotonicUptime ?: return false
        val resetFloor = lastResetBMSPowerMonotonicUptime
        if (resetFloor != null && powerUpdatedAt <= resetFloor) {
            return false
        }
        val sessionStart = sessionStartedMonotonicUptime
        if (sessionStart != null && powerUpdatedAt < sessionStart) {
            return false
        }
        return true
    }

    private fun resolveDistanceSpeedKmhLocked(input: LiveRideTelemetryInput): Double? {
        val s = input.snapshot
        if (!s.speedKmh.isFinite() || s.speedKmh < 0.0) return null
        if (s.telemetrySource.isDirectBLE) {
            val leadDelta = if (input.hallSpeedLeadDeltaKmh.isFinite()) input.hallSpeedLeadDeltaKmh else 0.0
            if (s.telemetrySource == TelemetrySource.VEHICLE_BLE && abs(leadDelta) > 0.0) {
                return max(0.0, s.speedKmh - leadDelta)
            }
            return s.speedKmh
        }
        if (s.telemetrySource == TelemetrySource.GPS_IMU) {
            if (!input.gpsSpeedValid || !s.hasGPSFix) return null
            val age = input.gpsAgeSeconds
            if (age != null) {
                if (!age.isFinite() || age < 0.0 || age > max(0.5, _config.maxGPSAgeForDistanceSec)) {
                    return null
                }
            }
            return s.speedKmh
        }
        return null
    }

    private fun updateOdometerAccumulatorLocked(
        input: LiveRideTelemetryInput,
        validSpeedKmh: Double?,
        resetBaseline: Boolean
    ) {
        val snapshot = input.snapshot
        val mono = input.monotonicUptimeSec
        val maxCoordAge = max(0.5, _config.maxGPSAgeForDistanceSec)

        // 1. Feed GPS side of paired accumulator (strictly fresh valid WGS-84 coordinates).
        val effectiveCoord = input.coordinateSample ?: latestCoordinate
        val gpsFreshValid = effectiveCoord != null &&
            effectiveCoord.isValidFix &&
            snapshot.hasGPSFix &&
            TripGeoMath.isValidCoordinate(effectiveCoord.latitude, effectiveCoord.longitude) &&
            run {
                val age = mono - effectiveCoord.fixUptimeSec
                age.isFinite() && age >= -1.0 && age <= maxCoordAge
            }
        if (gpsFreshValid && effectiveCoord != null) {
            lastGpsValidForOdo = true
            odometerAccumulator.recordGpsPoint(
                latitude = effectiveCoord.latitude,
                longitude = effectiveCoord.longitude,
                speedKmh = validSpeedKmh ?: 0.0,
                timestamp = effectiveCoord.sampleTimestampSec ?: effectiveCoord.fixUptimeSec,
                fixUptimeSec = effectiveCoord.fixUptimeSec
            )
        } else if (lastGpsValidForOdo) {
            lastGpsValidForOdo = false
            odometerAccumulator.recordGpsPoint(Double.NaN, Double.NaN, 0.0, mono, mono)
        }

        // 2. Feed pure Ninebot BLE odometer channel (DIST-02: never consume fused snapshot.tripDistanceKm when explicit Ninebot flag is provided).
        val hasExplicitNinebotChannel = input.ninebotBleConnected != null || input.rawNinebotTripDistanceKm != null
        if (hasExplicitNinebotChannel) {
            val nbConnected = input.ninebotBleConnected == true
            if (lastNinebotBleConnectedForOdo && !nbConnected) {
                odometerAccumulator.markVehicleBleDisconnected()
            }
            lastNinebotBleConnectedForOdo = nbConnected
            if (!nbConnected) {
                observedVehicleOdoDeltaKm = odometerAccumulator.rawVehicleOdoKm
                return
            }
            val rawOdo = input.rawNinebotTripDistanceKm
            val explicitOdoUptime = input.rawNinebotTripDistanceUpdatedUptime
            val odoUptime = explicitOdoUptime ?: mono
            val sessionStartMono = sessionStartedMonotonicUptime
            // P2-03: Do not inherit cached previous-trip odometer packets stamped before this session started.
            if (explicitOdoUptime != null && explicitOdoUptime.isFinite() &&
                sessionStartMono != null && sessionStartMono.isFinite() &&
                explicitOdoUptime < sessionStartMono - 1e-6
            ) {
                observedVehicleOdoDeltaKm = odometerAccumulator.rawVehicleOdoKm
                return
            }
            if (rawOdo != null && rawOdo.isFinite() && rawOdo >= 0.0 && odoUptime.isFinite()) {
                odometerAccumulator.recordVehicleTripOdometer(
                    rawOdoKm = rawOdo,
                    timestamp = mono,
                    odoUpdateUptime = odoUptime
                )
            } else {
                odometerAccumulator.recordVehicleTripOdometer(Double.NaN, mono, mono)
            }
            observedVehicleOdoDeltaKm = odometerAccumulator.rawVehicleOdoKm
            return
        }

        // Legacy compatibility path when caller invokes ingestTelemetry() without explicit Ninebot BLE channel.
        if (!snapshot.bleConnected || snapshot.telemetrySource != TelemetrySource.VEHICLE_BLE ||
            !snapshot.tripDistanceKm.isFinite() || snapshot.tripDistanceKm < 0.0
        ) {
            return
        }
        if (resetBaseline || lastVehicleOdoKm == null) {
            lastVehicleOdoKm = snapshot.tripDistanceKm
            return
        }
        val prev = lastVehicleOdoKm
        if (prev != null) {
            val d = snapshot.tripDistanceKm - prev
            if (d > 0.0 && d < 2.0) {
                observedVehicleOdoDeltaKm += d
            }
            lastVehicleOdoKm = snapshot.tripDistanceKm
        }
    }

    private fun appendTrackPointIfNeededLocked(
        timestamp: Double,
        latitude: Double,
        longitude: Double,
        altitudeMeters: Double,
        speedKmh: Double,
        powerWatts: Double?,
        cellDeltaMv: Int?,
        cellDeltaSampleTimestamp: Double?,
        voltageV: Double? = null,
        currentA: Double? = null,
        socPercent: Int? = null,
        gearRaw: Int? = null,
        horizontalAccuracyMeters: Double? = null,
        allowCoordinateLess: Boolean = false
    ): Boolean {
        val isCoordValid = TripGeoMath.isValidCoordinate(latitude, longitude)
        if (!isCoordValid && !allowCoordinateLess) return false

        val last = lastAppendedTrackPoint
        if (last != null) {
            val dt = timestamp - last.timestamp
            if (dt < 0.0) return false
            if (isCoordValid && last.hasValidCoordinate) {
                val distMeters = TripGeoMath.haversineMeters(
                    lat1 = last.latitude,
                    lon1 = last.longitude,
                    lat2 = latitude,
                    lon2 = longitude
                )
                if (dt < EFFECTIVE_TRACK_SAMPLE_INTERVAL_SEC && distMeters < TRACK_SAMPLE_MIN_DISPLACEMENT_METERS) {
                    return false
                }
            } else if (!isCoordValid) {
                if (dt < EFFECTIVE_TRACK_SAMPLE_INTERVAL_SEC) {
                    return false
                }
            }
            // First valid GPS after a (0,0) coordinate-less point skips haversine displacement gating.
        }

        val cleanPower = powerWatts?.takeIf { it.isFinite() }
        val safeSpeed = if (speedKmh.isFinite() && speedKmh >= 0.0) speedKmh else TripTrackPoint.MISSING_SPEED_SENTINEL
        val point = TripTrackPoint(
            timestamp = timestamp,
            latitude = if (isCoordValid) latitude else 0.0,
            longitude = if (isCoordValid) longitude else 0.0,
            altitudeMeters = if (isCoordValid && altitudeMeters.isFinite()) altitudeMeters else 0.0,
            speedKmh = safeSpeed,
            powerWatts = cleanPower,
            cellDeltaMv = cellDeltaMv,
            cellDeltaSampleTimestamp = cellDeltaSampleTimestamp,
            voltageV = voltageV?.takeIf { it.isFinite() },
            currentA = currentA?.takeIf { it.isFinite() },
            socPercent = socPercent,
            gearRaw = gearRaw,
            horizontalAccuracyMeters = if (isCoordValid) horizontalAccuracyMeters?.takeIf { it.isFinite() && it >= 0.0 } else null
        )
        val seq = nextTrackSequence
        nextTrackSequence += 1
        bufferedTrackPoints.add(SequencedTripTrackPoint(seq = seq, point = point))
        lastAppendedTrackPoint = point
        return true
    }

    private fun resolvePowerWattsLocked(input: LiveRideTelemetryInput): Double? {
        val snapshot = input.snapshot
        val mono = input.monotonicUptimeSec

        if (isBMSPowerEligibleForCurrentSessionLocked(mono)) {
            val bmsPower = _bmsTelemetry?.dischargePowerWatts
            if (bmsPower != null && bmsPower.isFinite()) {
                return bmsPower
            }
        }

        val source = input.powerSource
        if (source != null) {
            return when (source) {
                TelemetryPowerSource.EXTERNAL_CONTROLLER, TelemetryPowerSource.VEHICLE_BLE -> {
                    val age = input.powerAgeSeconds
                    val maxAge = min(max(0.5, _config.vehiclePowerMaxAgeSec), EnergyCredibilityPolicy.MAX_POWER_SAMPLE_AGE_SEC)
                    if (age != null && (!age.isFinite() || age < -1.0 || age > maxAge)) {
                        null
                    } else {
                        snapshot.vehiclePowerWatts?.takeIf { it.isFinite() }
                    }
                }
                TelemetryPowerSource.SMART_BMS, TelemetryPowerSource.NONE -> null
            }
        }

        if (snapshot.bleConnected || snapshot.telemetrySource.isDirectBLE) {
            val vehiclePower = snapshot.vehiclePowerWatts
            if (vehiclePower != null && vehiclePower.isFinite()) {
                return vehiclePower
            }
        }
        return null
    }

    private fun trimEnergyWindowLocked() {
        while (energyWindow.size > 2) {
            val second = energyWindow[1]
            if (sessionDistanceKm - second.cumKm >= MAX_WINDOW_DISTANCE_KM) {
                energyWindow.removeFirst()
            } else {
                break
            }
        }
    }

    private fun computeEnergyMetricsLocked(
        snapshot: TelemetrySnapshot,
        monotonicUptimeSec: Double,
        deviceId: String?,
        configuredNominalVoltage: Double?
    ): CustomEnergyMetrics {
        val oldest = energyWindow.firstOrNull() ?: EnergyWindowSample(0.0, 0.0, 0.0)
        val windowKm = max(0.0, sessionDistanceKm - oldest.cumKm)

        var whPerKm: Double? = null
        if (windowKm >= MIN_WINDOW_DISTANCE_KM) {
            val deltaConsumed = max(0.0, consumedWh - oldest.cumConsumedWh)
            val deltaRegen = max(0.0, regenWh - oldest.cumRegenWh)
            val deltaNet = deltaConsumed - deltaRegen
            val rawWhPerKm = when {
                deltaNet > 0.01 -> deltaNet / windowKm
                deltaConsumed > 0.01 -> deltaConsumed / windowKm
                else -> 0.0
            }
            if (rawWhPerKm > 0.0) {
                whPerKm = min(MAX_REASONABLE_WH_PER_KM, max(MIN_REASONABLE_WH_PER_KM, rawWhPerKm))
            }
        }

        var dynamicRangeKm: Double? = null
        val wh = whPerKm
        if (wh != null && wh > 0.0) {
            val remWh = estimateRemainingWhLocked(
                snapshot = snapshot,
                monotonicUptimeSec = monotonicUptimeSec,
                deviceId = deviceId,
                configuredNominalVoltage = configuredNominalVoltage
            )
            if (remWh != null && remWh > 0.0) {
                dynamicRangeKm = min(MAX_REASONABLE_RANGE_KM, max(0.0, remWh / wh))
            }
        }

        return CustomEnergyMetrics(
            whPerKm = whPerKm,
            dynamicRangeKm = dynamicRangeKm,
            consumedWh = consumedWh,
            regenWh = regenWh,
            sessionDistanceKm = sessionDistanceKm,
            windowDistanceKm = windowKm,
            vehicleOdometerCheckDeltaKm = observedVehicleOdoDeltaKm
        )
    }

    private fun estimateRemainingWhLocked(
        snapshot: TelemetrySnapshot,
        monotonicUptimeSec: Double,
        deviceId: String?,
        configuredNominalVoltage: Double?
    ): Double? {
        val nominalV = resolveNominalVoltageLocked(
            snapshot = snapshot,
            monotonicUptimeSec = monotonicUptimeSec,
            deviceId = deviceId,
            configuredNominalVoltage = configuredNominalVoltage
        )

        val bmsSocFresh = isBMSSocFreshLocked(monotonicUptimeSec)
        val bmsRemAhFresh = isBMSRemainingAhFreshLocked(monotonicUptimeSec)
        val bmsFresh = isBMSFreshLocked(monotonicUptimeSec) || bmsSocFresh || bmsRemAhFresh
        val confirmedProfile = resolveConfirmedBatteryProfileLocked(deviceId)
        val bmsSoc = if (bmsSocFresh) _bmsTelemetry?.socPercent else null

        // 1. Prefer direct fresh non-derived BMS remainingCapacityAh * nominalV (NAV-08 / NAV-13)
        if (bmsRemAhFresh) {
            val remAh = _bmsTelemetry?.remainingCapacityAh
            if (remAh != null && remAh.isFinite() && remAh >= 0.0) {
                // Reject contradictory 0% SOC with positive remainingAh
                if (bmsSoc == 0 && remAh > 1e-6) return null
                if (remAh > 0.0) return remAh * nominalV
                if (bmsSoc == 0) return 0.0
            }
        }

        // 2. Fallback to SOC% * packWh (prefer fresh BMS designCapacityAh, then user-confirmed capacityAh).
        val soc = bmsSoc ?: snapshot.vehicleBatteryPercent
        if (soc == null || soc < 0 || soc > 100) return null

        val candidateId = deviceId ?: _bmsDeviceId
        val hasKnownDeviceId = isValidStableDeviceId(candidateId)

        val designAh = if (bmsFresh) _bmsTelemetry?.designCapacityAh else null
        val userAh = confirmedProfile?.sanitizedCapacityAh
        val packWh = when {
            designAh != null && designAh.isFinite() && designAh > 1.0 -> designAh * nominalV
            userAh != null && userAh.isFinite() && userAh > 1.0 -> userAh * nominalV
            !hasKnownDeviceId -> max(100.0, _config.fallbackNominalPackWh)
            else -> return null
        }
        return (soc.toDouble() / 100.0) * packWh
    }

    private fun resolveConfirmedBatteryProfileLocked(deviceId: String?): CustomBatteryPackProfile? {
        val candidateId = deviceId ?: _bmsDeviceId
        if (isValidStableDeviceId(candidateId)) {
            val normKey = candidateId!!.trim().uppercase(Locale.US)
            val deviceProfile = _persistedBatteryProfilesById[normKey]
            return if (deviceProfile != null && deviceProfile.isUserConfirmed) deviceProfile else null
        }
        val defaultProfile = _config.defaultBatteryProfile
        return if (defaultProfile != null && defaultProfile.isUserConfirmed) defaultProfile else null
    }

    private fun resolveNominalVoltageLocked(
        snapshot: TelemetrySnapshot,
        monotonicUptimeSec: Double,
        deviceId: String?,
        configuredNominalVoltage: Double?
    ): Double {
        val candidateId = deviceId ?: _bmsDeviceId
        val normDeviceId: String? = if (isValidStableDeviceId(candidateId)) {
            candidateId!!.trim().uppercase(Locale.US)
        } else {
            null
        }
        if (normDeviceId != _lastResolvedDeviceId) {
            _lastResolvedDeviceId = normDeviceId
            sessionLockedTransientNominalV = null
        }

        val confirmedProfile = resolveConfirmedBatteryProfileLocked(normDeviceId)

        // 1. Explicit user configuration
        val explicitUserV = configuredNominalVoltage ?: if (normDeviceId == null) _config.configuredNominalVoltage else null
        if (explicitUserV != null && explicitUserV.isFinite() && explicitUserV in 24.0..120.0) {
            _lastResolvedNominalVoltageSource = NominalVoltageSource.USER_CONFIGURED
            return explicitUserV
        }
        confirmedProfile?.effectiveNominalVoltageV?.let { profileV ->
            _lastResolvedNominalVoltageSource = NominalVoltageSource.USER_CONFIGURED
            return profileV
        }

        // 2. User-confirmed per-device nominal voltage
        if (normDeviceId != null) {
            val persistedV = _persistedNominalVoltageByDevice[normDeviceId]
            if (persistedV != null && persistedV.isFinite() && persistedV in 24.0..120.0) {
                _lastResolvedNominalVoltageSource = NominalVoltageSource.PERSISTED_DEVICE_SPEC
                return persistedV
            }
        }

        // 3. Deterministic fresh BMS cell-count spec
        if (isBMSFreshLocked(monotonicUptimeSec)) {
            val bms = _bmsTelemetry
            if (bms != null) {
                val bmsSpecV = nominalVoltageFromBMSCellSpec(bms, chemistry = confirmedProfile?.chemistry)
                if (bmsSpecV != null) {
                    _lastResolvedNominalVoltageSource = NominalVoltageSource.BMS_CELL_SPEC
                    return bmsSpecV
                }
            }
        }

        // 4. Upstream snapshot nominal voltage
        val nom = snapshot.batteryNominalVoltage
        if (nom != null && nom in 24..120) {
            _lastResolvedNominalVoltageSource = NominalVoltageSource.SNAPSHOT_NOMINAL
            return nom.toDouble()
        }

        // 5. Transient terminal voltage estimate (NEVER persisted; locked within session)
        sessionLockedTransientNominalV?.let { lockedTransient ->
            _lastResolvedNominalVoltageSource = NominalVoltageSource.TRANSIENT_VOLTAGE_ESTIMATE
            return lockedTransient
        }
        val liveV = (if (isBMSFreshLocked(monotonicUptimeSec)) _bmsTelemetry?.packVoltageVolts else null)
            ?: snapshot.vehicleBatteryVoltage
        if (liveV != null && liveV.isFinite() && liveV >= 20.0) {
            _lastResolvedNominalVoltageSource = NominalVoltageSource.TRANSIENT_VOLTAGE_ESTIMATE
            val tier = when {
                liveV < 56.0 -> 48.0
                liveV < 68.5 -> 60.0
                liveV < 85.5 -> 72.0
                liveV < 98.0 -> 84.0
                else -> 96.0
            }
            sessionLockedTransientNominalV = tier
            return tier
        }

        _lastResolvedNominalVoltageSource = NominalVoltageSource.DEFAULT_FALLBACK
        return 72.0
    }

    private fun updateSessionBMSExtremesLocked(bms: BMSTelemetry, includePowerExtremes: Boolean = true) {
        val delta = bms.deltaCellMillivolts
        if (delta != null && delta >= 0) {
            sessionMaxCellDeltaMv = sessionMaxCellDeltaMv?.let { max(it, delta) } ?: delta
        }
        val maxT = bms.temperaturesC.filter { it.isFinite() && it > -40.0 && it < 150.0 }.maxOrNull()
        if (maxT != null) {
            sessionMaxCellTempC = sessionMaxCellTempC?.let { max(it, maxT) } ?: maxT
        }
        val mosT = bms.mosfetTempC
        if (mosT != null && mosT.isFinite() && mosT > -40.0 && mosT < 180.0) {
            sessionMaxMosTempC = sessionMaxMosTempC?.let { max(it, mosT) } ?: mosT
        }
        if (includePowerExtremes) {
            val p = bms.dischargePowerWatts
            if (p != null && p.isFinite()) {
                if (p > POWER_DEADBAND_WATTS) {
                    sessionPeakPowerW = max(sessionPeakPowerW, p)
                } else if (p < -POWER_DEADBAND_WATTS) {
                    sessionPeakRegenW = max(sessionPeakRegenW, abs(p))
                }
            }
            val cur = bms.currentAmps
            if (cur != null && cur.isFinite()) {
                if (cur < 0.0) {
                    sessionPeakDischargeCurrentA = max(sessionPeakDischargeCurrentA, abs(cur))
                } else if (cur > 0.0) {
                    sessionPeakChargeCurrentA = max(sessionPeakChargeCurrentA, cur)
                }
            }
        }
        val remAh = bms.remainingCapacityAh
        if (remAh != null && remAh.isFinite() && remAh >= 0.0) {
            if (sessionStartRemainingAh == null) {
                sessionStartRemainingAh = remAh
            }
            sessionLatestRemainingAh = remAh
        }
        val packV = bms.packVoltageVolts
        if (packV != null && packV.isFinite() && packV > 10.0) {
            sessionVoltageSumV += packV
            sessionVoltageSampleCount += 1
        }
    }

    private fun archiveCurrentSessionLocked(
        sessionId: String,
        endTs: Double,
        reason: String,
        bypassMinimumDistance: Boolean = false
    ): CustomTripArchiveSummary? {
        if (!sessionActive || (!bypassMinimumDistance && sessionDistanceKm < _config.minimumArchiveDistanceKm)) {
            return null
        }
        val startTs = sessionStartedAt ?: endTs
        val effectiveEndTs = max(startTs, max(sessionLastActiveWallTimestamp ?: endTs, endTs))
        val startMono = sessionStartedMonotonicUptime
        val endMono = lastMonotonicUptimeSec
        val duration = when {
            accumulatedActiveDurationSec > 0.0 -> max(1.0, accumulatedActiveDurationSec)
            startMono != null && endMono != null && endMono >= startMono -> max(1.0, endMono - startMono)
            else -> max(1.0, effectiveEndTs - startTs)
        }
        val avgSpeed = (sessionDistanceKm / duration) * 3600.0
        val netWh = max(0.0, consumedWh - regenWh)
        val avgWhPerKm: Double? = if (sessionDistanceKm >= 0.1) {
            when {
                netWh > 0.01 -> netWh / sessionDistanceKm
                consumedWh > 0.01 -> consumedWh / sessionDistanceKm
                else -> null
            }
        } else {
            null
        }

        val movingSec: Double? = if (sessionMovingDurationSec > 0.0) sessionMovingDurationSec else null
        val movingAvg: Double? = if (movingSec != null && movingSec >= 1.0) {
            (sessionDistanceKm / movingSec) * 3600.0
        } else {
            null
        }
        val elevGain: Double? = if (sessionElevationAccumulator.validSampleCount > 0) sessionElevationAccumulator.gainMeters else null
        val elevLoss: Double? = if (sessionElevationAccumulator.validSampleCount > 0) sessionElevationAccumulator.lossMeters else null
        val bmsAhDelta: Double? = run {
            val s = sessionStartRemainingAh
            val e = sessionLatestRemainingAh
            if (s != null && e != null && s.isFinite() && e.isFinite()) max(0.0, s - e) else null
        }

        return CustomTripArchiveSummary(
            id = sessionId,
            startedAt = startTs,
            endedAt = effectiveEndTs,
            distanceKm = sessionDistanceKm,
            durationSec = duration,
            maxSpeedKmh = sessionMaxSpeedKmh,
            avgSpeedKmh = avgSpeed,
            peakPowerWatts = sessionPeakPowerW,
            peakRegenWatts = sessionPeakRegenW,
            consumedWh = consumedWh,
            regenWh = regenWh,
            avgWhPerKm = avgWhPerKm,
            maxCellDeltaMv = sessionMaxCellDeltaMv,
            maxCellTempC = sessionMaxCellTempC,
            maxMosTempC = sessionMaxMosTempC,
            archiveReason = reason,
            movingDurationSec = movingSec,
            movingAvgSpeedKmh = movingAvg,
            elevationGainMeters = elevGain,
            elevationLossMeters = elevLoss,
            startSocPercent = sessionStartSocPercent,
            endSocPercent = sessionLatestSocPercent,
            startVoltageV = sessionStartVoltageV,
            endVoltageV = sessionLatestVoltageV,
            peakDischargeCurrentA = if (sessionPeakDischargeCurrentA > 0.0) sessionPeakDischargeCurrentA else null,
            peakChargeCurrentA = if (sessionPeakChargeCurrentA > 0.0) sessionPeakChargeCurrentA else null,
            minFrontTireBar = sessionMinFrontTireBar,
            minRearTireBar = sessionMinRearTireBar,
            weatherText = sessionWeatherText,
            ambientTempC = sessionAmbientTempC,
            bmsConsumedAhDelta = bmsAhDelta,
            note = null,
            updatedAt = effectiveEndTs,
            vehicleKey = sessionVehicleBleDeviceId
        )
    }

    private fun updateSessionV2DimensionsLocked(
        snapshot: TelemetrySnapshot,
        atMonotonicUptime: Double,
        validSpeedKmh: Double?
    ) {
        // 1. Unified 3.0m hysteresis elevation accumulator (freezes < 2.0 km/h, rebuilds anchor on stop/source/fix recovery)
        val explicitValidAlt = snapshot.hasValidAltitude
        val altValid = if (explicitValidAlt != null) {
            explicitValidAlt && snapshot.altitudeMeters.isFinite()
        } else {
            snapshot.hasGPSFix && snapshot.altitudeMeters.isFinite() && abs(snapshot.altitudeMeters) > 0.01
        }
        val altSource = when {
            snapshot.altitudeSource != RideAltitudeSource.UNKNOWN -> snapshot.altitudeSource
            altValid -> RideAltitudeSource.GPS
            else -> RideAltitudeSource.UNKNOWN
        }
        sessionElevationAccumulator.ingest(
            altitudeMeters = if (altValid) snapshot.altitudeMeters else null,
            source = altSource,
            speedKmh = validSpeedKmh,
            timestamp = atMonotonicUptime,
            treatZeroAsInvalid = explicitValidAlt == null
        )

        // 2. SOC & pack voltage start/end tracking (prefer fresh BMS, fallback to vehicle BLE)
        val bmsFresh = isBMSFreshLocked(atMonotonicUptime)
        val soc = (if (bmsFresh) _bmsTelemetry?.socPercent else null) ?: snapshot.vehicleBatteryPercent
        if (soc != null && soc in 0..100) {
            if (sessionStartSocPercent == null) sessionStartSocPercent = soc
            sessionLatestSocPercent = soc
        }
        val volt = (if (bmsFresh) _bmsTelemetry?.packVoltageVolts else null) ?: snapshot.vehicleBatteryVoltage
        if (volt != null && volt.isFinite() && volt > 10.0) {
            if (sessionStartVoltageV == null) sessionStartVoltageV = volt
            sessionLatestVoltageV = volt
        }

        // 3. Minimum front/rear tire pressures (ignoring preview samples)
        if (!snapshot.tirePressure.isSamplePreview) {
            val f = snapshot.tirePressure.frontPressureBar
            if (f != null && f.isFinite() && f > 0.2 && f < 10.0) {
                sessionMinFrontTireBar = sessionMinFrontTireBar?.let { min(it, f) } ?: f
            }
            val r = snapshot.tirePressure.rearPressureBar
            if (r != null && r.isFinite() && r > 0.2 && r < 10.0) {
                sessionMinRearTireBar = sessionMinRearTireBar?.let { min(it, r) } ?: r
            }
        }

        // 4. Weather & ambient temperature
        val cond = snapshot.weather.conditionText.trim()
        if (cond.isNotEmpty()) {
            sessionWeatherText = cond
        }
        val temp = snapshot.weather.temperatureC
        if (temp != null && temp.isFinite() && temp > -50.0 && temp < 70.0) {
            sessionAmbientTempC = temp
        }
    }

    companion object {
        val shared: CustomRideSessionHub = CustomRideSessionHub()

        const val POWER_DEADBAND_WATTS: Double = 15.0
        const val MAX_INTEGRATION_DT_SEC: Double = 5.0
        const val MIN_WINDOW_DISTANCE_KM: Double = 0.30
        const val MAX_WINDOW_DISTANCE_KM: Double = 5.00
        const val WINDOW_SAMPLE_STEP_KM: Double = 0.02
        const val MIN_REASONABLE_WH_PER_KM: Double = 5.0
        const val MAX_REASONABLE_WH_PER_KM: Double = 250.0
        const val MAX_REASONABLE_RANGE_KM: Double = 500.0
        const val POWER_OFF_DEBOUNCE_SEC: Double = 5.0
        const val MIN_ARCHIVE_DISTANCE_KM: Double = 0.10
        const val RIDE_START_SPEED_THRESHOLD_KMH: Double = 3.0
        const val TRACK_SAMPLE_INTERVAL_SEC: Double = 1.0
        /**
         * 50 ms jitter tolerance for 1 Hz track/telemetry sampling so background 1 Hz schedulers
         * and GPS fixes arriving slightly early (e.g. dt = 0.96–0.995s) do not drop to 0.5 Hz,
         * while 10 Hz foreground ticks (dt = 0.1–0.9s) remain throttled.
         */
        const val TRACK_SAMPLE_JITTER_TOLERANCE_SEC: Double = 0.05
        internal const val EFFECTIVE_TRACK_SAMPLE_INTERVAL_SEC: Double =
            TRACK_SAMPLE_INTERVAL_SEC - TRACK_SAMPLE_JITTER_TOLERANCE_SEC
        const val TRACK_SAMPLE_MIN_DISPLACEMENT_METERS: Double = 5.0
        const val VEHICLE_BLE_SOC_MAX_AGE_SEC: Double = 45.0

        private val MAC_REGEX = Regex("^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$")
        private val UUID_REGEX = Regex("^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$")

        /**
         * Validates that a device identifier is a stable hardware ID (BLE MAC address like `AA:BB:CC:DD:EE:FF`
         * or standard UUID) and NOT a mutable advertised device name or empty string.
         */
        fun isValidStableDeviceId(deviceId: String?): Boolean {
            val raw = deviceId?.trim() ?: return false
            if (raw.isEmpty()) return false
            return MAC_REGEX.matches(raw) || UUID_REGEX.matches(raw)
        }

        /** Alias for [isValidStableDeviceId] for 1:1 parity with Swift naming. */
        fun isValidStableDeviceUUID(deviceId: String?): Boolean = isValidStableDeviceId(deviceId)

        /**
         * Single source of truth for resolving the active battery profile target.
         * Priority: online BMS ID > online vehicle BLE ID > offline preferred BMS ID > global default.
         */
        fun resolveBatteryProfileTarget(
            onlineBMSDeviceId: String?,
            onlineVehicleBLEDeviceId: String?,
            preferredBMSDeviceId: String?
        ): CustomBatteryProfileTarget {
            if (isValidStableDeviceId(onlineBMSDeviceId)) {
                return CustomBatteryProfileTarget.OnlineBMS(onlineBMSDeviceId!!.trim().uppercase(Locale.US))
            }
            if (isValidStableDeviceId(onlineVehicleBLEDeviceId)) {
                return CustomBatteryProfileTarget.OnlineVehicleBLE(onlineVehicleBLEDeviceId!!.trim().uppercase(Locale.US))
            }
            if (isValidStableDeviceId(preferredBMSDeviceId)) {
                return CustomBatteryProfileTarget.OfflinePreferredBMS(preferredBMSDeviceId!!.trim().uppercase(Locale.US))
            }
            return CustomBatteryProfileTarget.GlobalDefault
        }

        /**
         * Deterministically maps an explicit `(cellCount, chemistry)` pair to a standard nominal pack voltage.
         * NEVER reads instantaneous cell voltage and NEVER switches chemistry dynamically.
         */
        fun nominalVoltageForSpec(cellCount: Int, chemistry: BatteryChemistry): Double? {
            val rawNominal = exactNominalVoltageForSpec(cellCount = cellCount, chemistry = chemistry) ?: return null
            val standardTiers = listOf(36.0, 48.0, 60.0, 72.0, 84.0, 96.0, 108.0, 120.0)
            val nearest = standardTiers.minByOrNull { abs(it - rawNominal) }
            if (nearest != null && abs(nearest - rawNominal) <= 8.0) {
                return nearest
            }
            return rawNominal.roundToLong().toDouble()
        }

        /**
         * Returns exact physical nominal pack voltage (`cellCount * perCellNominal`) without snapping
         * to a commercial voltage tier (e.g. 15S ternary = 54.75 V, 15S LFP = 48.0 V).
         */
        fun exactNominalVoltageForSpec(cellCount: Int, chemistry: BatteryChemistry): Double? {
            if (cellCount !in 6..36) return null
            val perCellNominal = when (chemistry) {
                BatteryChemistry.LFP -> 3.2
                BatteryChemistry.TERNARY_LITHIUM -> 3.65
                BatteryChemistry.LEAD_ACID -> 2.0
            }
            return cellCount.toDouble() * perCellNominal
        }

        /**
         * Computes a deterministic nominal pack voltage from BMS cell count and an optional known chemistry.
         */
        fun nominalVoltageFromBMSCellSpec(
            telemetry: BMSTelemetry,
            chemistry: BatteryChemistry? = null,
            snapToStandardTier: Boolean = true
        ): Double? {
            val count = when {
                telemetry.cellCount != null && telemetry.cellCount in 6..36 -> telemetry.cellCount!!
                telemetry.cellVoltagesVolts.size in 6..36 -> telemetry.cellVoltagesVolts.size
                else -> return null
            }

            if (chemistry != null) {
                return if (snapToStandardTier) {
                    nominalVoltageForSpec(cellCount = count, chemistry = chemistry)
                } else {
                    exactNominalVoltageForSpec(cellCount = count, chemistry = chemistry)
                }
            }

            return when (count) {
                13, 14 -> 48.0
                17 -> 60.0
                28, 30 -> 96.0
                else -> null
            }
        }
    }
}

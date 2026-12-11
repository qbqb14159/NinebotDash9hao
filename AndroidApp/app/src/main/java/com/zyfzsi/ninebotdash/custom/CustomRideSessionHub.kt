// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import com.zyfzsi.ninebotdash.core.bms.BMSTelemetry
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySnapshot
import java.util.Locale
import java.util.UUID
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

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
    val windowDistanceKm: Double = 0.0
) {
    /**
     * Compact single-line label for the top-right header of [PowerWaveformOverlayState],
     * e.g. `"31 Wh/km · 剩 46 km"` or `"-- Wh/km"`.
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
                "$whInt Wh/km"
            }
        }
}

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
    val archiveReason: String
) {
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
        fun num(v: Double): String = if (v.isFinite()) String.format(Locale.US, "%.4f", v) else "0.0"
        fun optNum(v: Double?): String = if (v != null && v.isFinite()) num(v) else "null"
        fun optInt(v: Int?): String = v?.toString() ?: "null"

        return buildString {
            append("{\n")
            append("  \"archiveReason\": ").append(esc(archiveReason)).append(",\n")
            append("  \"avgSpeedKmh\": ").append(num(avgSpeedKmh)).append(",\n")
            append("  \"avgWhPerKm\": ").append(optNum(avgWhPerKm)).append(",\n")
            append("  \"consumedWh\": ").append(num(consumedWh)).append(",\n")
            append("  \"distanceKm\": ").append(num(distanceKm)).append(",\n")
            append("  \"durationSec\": ").append(num(durationSec)).append(",\n")
            append("  \"endedAt\": ").append(num(endedAt)).append(",\n")
            append("  \"id\": ").append(esc(id)).append(",\n")
            append("  \"maxCellDeltaMv\": ").append(optInt(maxCellDeltaMv)).append(",\n")
            append("  \"maxCellTempC\": ").append(optNum(maxCellTempC)).append(",\n")
            append("  \"maxMosTempC\": ").append(optNum(maxMosTempC)).append(",\n")
            append("  \"maxSpeedKmh\": ").append(num(maxSpeedKmh)).append(",\n")
            append("  \"peakPowerWatts\": ").append(num(peakPowerWatts)).append(",\n")
            append("  \"peakRegenWatts\": ").append(num(peakRegenWatts)).append(",\n")
            append("  \"regenWh\": ").append(num(regenWh)).append(",\n")
            append("  \"startedAt\": ").append(num(startedAt)).append("\n")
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

/** Result emitted once when 5-second power-off / BLE-disconnect debounce confirms. */
data class PowerOffAutoStopAction(
    val shouldStopStreaming: Boolean,
    val reason: PowerOffAutoStopReason,
    val archivedTrip: CustomTripArchiveSummary?,
    val recordedTrip: RecordedTrip? = null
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
    val minimumArchiveDistanceKm: Double = CustomRideSessionHub.MIN_ARCHIVE_DISTANCE_KM
)

/** Cached BMS telemetry + connection pair returned by [CustomRideSessionHub.currentBMSState]. */
data class CachedBMSState(
    val telemetry: BMSTelemetry?,
    val connected: Boolean
)

/**
 * Unified, zero-conflict ride telemetry & session hub.
 * Exact 1:1 port of iOS `CustomRideSessionHub`.
 *
 * Responsibilities (Stage 1):
 * - Integrates YYBMS / vehicle power with deadband (`±15W`) & `NaN/Inf` filtering into `consumedWh` / `regenWh`.
 * - Maintains a 3–5 km rolling distance window to compute stable `Wh/km` (`--` below 0.3 km) and dynamic range (km).
 * - Caches latest YYBMS telemetry & session extremes for [SafetyGuardianState] (#2) and future Stage 2 views.
 * - Runs a 5-second debounced power-off / BLE-disconnect monitor (#10) that stops streaming and archives the trip.
 */
class CustomRideSessionHub(
    config: CustomRideSessionConfig = CustomRideSessionConfig()
) {
    private data class EnergyWindowSample(
        val cumKm: Double,
        val cumConsumedWh: Double,
        val cumRegenWh: Double
    )

    private val lock = Any()

    // Configuration
    private var _config: CustomRideSessionConfig = config

    // Latest BMS snapshot observed from DashboardRuntime / CustomUI
    private var _bmsTelemetry: BMSTelemetry? = null
    private var _bmsConnected: Boolean = false
    private var _bmsUpdatedAt: Double? = null

    // Energy & rolling window state
    private var lastFrameTimestamp: Double? = null
    private var lastTripDistanceKm: Double? = null
    private var sessionDistanceKm: Double = 0.0
    private var consumedWh: Double = 0.0
    private var regenWh: Double = 0.0
    private val energyWindow = ArrayDeque<EnergyWindowSample>().apply {
        addLast(EnergyWindowSample(0.0, 0.0, 0.0))
    }
    private var latestMetrics: CustomEnergyMetrics = CustomEnergyMetrics()

    private data class LiveCoordinate(
        val latitude: Double,
        val longitude: Double,
        val altitudeMeters: Double
    )

    // Session summary & extremes tracking
    private var sessionActive: Boolean = false
    private var sessionStartedAt: Double? = null
    private var sessionMaxSpeedKmh: Double = 0.0
    private var sessionPeakPowerW: Double = 0.0
    private var sessionPeakRegenW: Double = 0.0
    private var sessionPeakDischargeCurrentA: Double = 0.0
    private var sessionPeakChargeCurrentA: Double = 0.0
    private var sessionMaxCellDeltaMv: Int? = null
    private var sessionMaxCellTempC: Double? = null
    private var sessionMaxMosTempC: Double? = null
    private val archivedTripsHistory = mutableListOf<CustomTripArchiveSummary>()

    // Stage 2 Blackbox live coordinate & downsampled trajectory
    private var latestCoordinate: LiveCoordinate? = null
    private val sessionTrackPoints = mutableListOf<TripTrackPoint>()

    // #10 Power-off / BLE-disconnect 5s debounce state
    private var hasSeenActiveVehicle: Boolean = false
    private var pendingPowerOffSince: Double? = null
    private var pendingPowerOffReason: PowerOffAutoStopReason? = null
    private var hasTriggeredForCurrentOff: Boolean = false

    // Optional archive listener (Stage 2 TripRecorderStore / CustomFeatureStore)
    private var _onTripArchived: ((CustomTripArchiveSummary) -> Unit)? = null
    private var _onRecordedTripArchived: ((RecordedTrip) -> Unit)? = null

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

    val latestEnergyMetrics: CustomEnergyMetrics
        get() = synchronized(lock) { latestMetrics }

    val archivedTrips: List<CustomTripArchiveSummary>
        get() = synchronized(lock) { archivedTripsHistory.toList() }

    val isPowerOffCountdownActive: Boolean
        get() = synchronized(lock) { pendingPowerOffSince != null }

    val currentSessionTrackPointCount: Int
        get() = synchronized(lock) { sessionTrackPoints.size }

    val currentSessionDistanceKm: Double
        get() = synchronized(lock) { sessionDistanceKm }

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

    /** Updates the latest WGS-84 GPS coordinate observed by the app layer (for #6 Blackbox track sampling). */
    fun updateLiveCoordinate(
        latitude: Double?,
        longitude: Double?,
        altitudeMeters: Double = 0.0
    ) {
        synchronized(lock) {
            if (latitude != null && longitude != null && TripGeoMath.isValidCoordinate(latitude, longitude)) {
                latestCoordinate = LiveCoordinate(
                    latitude = latitude,
                    longitude = longitude,
                    altitudeMeters = if (altitudeMeters.isFinite()) altitudeMeters else 0.0
                )
            } else {
                latestCoordinate = null
            }
        }
    }

    /** Resets rolling energy metrics and active session accumulators (e.g. manual trip reset). */
    fun resetSession() {
        synchronized(lock) {
            resetSessionLocked()
        }
    }

    /** Updates the latest YYBMS telemetry observed from the app layer (read-only, zero upstream intrusion). */
    fun updateBMSTelemetry(
        telemetry: BMSTelemetry,
        connected: Boolean,
        atTimestampSec: Double = System.currentTimeMillis() / 1000.0
    ) {
        synchronized(lock) {
            _bmsConnected = connected
            if (connected) {
                _bmsTelemetry = telemetry
                _bmsUpdatedAt = atTimestampSec
                updateSessionBMSExtremesLocked(telemetry)
            } else {
                _bmsTelemetry = null
                _bmsUpdatedAt = null
            }
        }
    }

    /** Returns the latest cached BMS telemetry and connection status. */
    fun currentBMSState(): CachedBMSState = synchronized(lock) {
        CachedBMSState(telemetry = _bmsTelemetry, connected = _bmsConnected)
    }

    /**
     * Ingests a per-frame [TelemetrySnapshot] (invoked by [CustomOverlayHub.drawPostFrame] or tests)
     * and returns the updated [CustomEnergyMetrics].
     */
    fun ingestRenderSnapshot(
        snapshot: TelemetrySnapshot,
        isStreaming: Boolean = false
    ): CustomEnergyMetrics {
        val ts = snapshot.timestampMs / 1000.0
        return synchronized(lock) {
            // Auto-start session once streaming or moving > 3 km/h
            if (!sessionActive && (isStreaming || snapshot.dashboardConnected || snapshot.speedKmh > RIDE_START_SPEED_THRESHOLD_KMH)) {
                sessionActive = true
                sessionStartedAt = ts
                val bms = _bmsTelemetry
                if (bms != null && _bmsConnected) {
                    updateSessionBMSExtremesLocked(bms)
                }
            }

            val effectivePower = resolvePowerWattsLocked(snapshot)

            val prevTs = lastFrameTimestamp
            if (prevTs != null) {
                val dt = ts - prevTs
                if (dt < 0.0) {
                    // Backward clock jump (e.g. simulator restart) -> reset cleanly
                    resetSessionLocked()
                    lastFrameTimestamp = ts
                    lastTripDistanceKm = snapshot.tripDistanceKm
                    return@synchronized latestMetrics
                }
                if (dt > 0.0 && dt <= MAX_INTEGRATION_DT_SEC) {
                    // 1. Power integration with ±15W deadband and NaN/Inf rejection
                    if (effectivePower != null && effectivePower.isFinite()) {
                        if (effectivePower > POWER_DEADBAND_WATTS) {
                            consumedWh += (effectivePower * dt) / 3600.0
                            sessionPeakPowerW = max(sessionPeakPowerW, effectivePower)
                        } else if (effectivePower < -POWER_DEADBAND_WATTS) {
                            regenWh += (abs(effectivePower) * dt) / 3600.0
                            sessionPeakRegenW = max(sessionPeakRegenW, abs(effectivePower))
                        }
                    }

                    // 2. Distance accumulation: prefer calibrated tripDistanceKm delta, fallback to speed * dt
                    var deltaKm = 0.0
                    val prevDist = lastTripDistanceKm
                    if (prevDist != null &&
                        snapshot.tripDistanceKm.isFinite() &&
                        snapshot.tripDistanceKm >= prevDist
                    ) {
                        val d = snapshot.tripDistanceKm - prevDist
                        if (d > 0.0 && d < 2.0) {
                            deltaKm = d
                        }
                    }
                    if (deltaKm == 0.0 && snapshot.speedKmh.isFinite() && snapshot.speedKmh > 0.5) {
                        deltaKm = (snapshot.speedKmh * dt) / 3600.0
                    }

                    if (deltaKm > 0.0) {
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
            }

            lastFrameTimestamp = ts
            if (snapshot.tripDistanceKm.isFinite()) {
                lastTripDistanceKm = snapshot.tripDistanceKm
            }
            if (snapshot.speedKmh.isFinite()) {
                sessionMaxSpeedKmh = max(sessionMaxSpeedKmh, snapshot.speedKmh)
            }
            if (snapshot.peakPowerWatts.isFinite()) {
                sessionPeakPowerW = max(sessionPeakPowerW, snapshot.peakPowerWatts)
            }
            if (snapshot.peakRegenWatts.isFinite()) {
                sessionPeakRegenW = max(sessionPeakRegenW, snapshot.peakRegenWatts)
            }

            val coord = latestCoordinate
            if (sessionActive && !snapshot.isSimulated && coord != null) {
                val alt = if (snapshot.altitudeMeters.isFinite() && abs(snapshot.altitudeMeters) > 0.01) {
                    snapshot.altitudeMeters
                } else {
                    coord.altitudeMeters
                }
                val cellDelta = if (_bmsConnected) _bmsTelemetry?.deltaCellMillivolts else null
                appendTrackPointIfNeededLocked(
                    timestamp = ts,
                    latitude = coord.latitude,
                    longitude = coord.longitude,
                    altitudeMeters = alt,
                    speedKmh = if (snapshot.speedKmh.isFinite()) max(0.0, snapshot.speedKmh) else 0.0,
                    powerWatts = effectivePower,
                    cellDeltaMv = cellDelta
                )
            }

            latestMetrics = computeEnergyMetricsLocked(snapshot)
            latestMetrics
        }
    }

    /**
     * Evaluates the #10 power-off / BLE-disconnect 5-second debounced auto-stop state machine.
     *
     * Guarantees:
     * - NEVER auto-starts streaming.
     * - Ignored during demo/simulated rides.
     * - Reconnecting or restoring main power within 5 seconds cancels the pending stop.
     * - Triggers at most once per power-off cycle until the vehicle is seen online again.
     */
    fun evaluatePowerOffAutoStop(
        isStreaming: Boolean,
        bleConnected: Boolean,
        vehicleMainPowerOn: Boolean?,
        isSimulated: Boolean,
        atTimestampSec: Double
    ): PowerOffAutoStopAction? {
        var archivedCallback: ((CustomTripArchiveSummary) -> Unit)? = null
        var archivedToNotify: CustomTripArchiveSummary? = null
        var recordedCallback: ((RecordedTrip) -> Unit)? = null
        var recordedToNotify: RecordedTrip? = null

        val action: PowerOffAutoStopAction? = synchronized(lock) {
            if (isSimulated) {
                pendingPowerOffSince = null
                pendingPowerOffReason = null
                return@synchronized null
            }

            val vehicleOnline = bleConnected && (vehicleMainPowerOn != false)
            if (vehicleOnline) {
                hasSeenActiveVehicle = true
                pendingPowerOffSince = null
                pendingPowerOffReason = null
                hasTriggeredForCurrentOff = false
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

            val reason = if (!bleConnected) {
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

                    val archived = archiveCurrentSessionLocked(atTimestampSec, finalReason.rawValue)
                    var recorded: RecordedTrip? = null
                    if (archived != null) {
                        archivedTripsHistory.add(0, archived)
                        if (archivedTripsHistory.size > 50) {
                            archivedTripsHistory.subList(50, archivedTripsHistory.size).clear()
                        }
                        archivedCallback = _onTripArchived
                        archivedToNotify = archived
                        val fullTrip = RecordedTrip(
                            summary = archived,
                            trackPoints = sessionTrackPoints.toList()
                        )
                        recorded = fullTrip
                        recordedCallback = _onRecordedTripArchived
                        recordedToNotify = fullTrip
                    }
                    resetSessionLocked()

                    return@synchronized PowerOffAutoStopAction(
                        shouldStopStreaming = isStreaming,
                        reason = finalReason,
                        archivedTrip = archived,
                        recordedTrip = recorded
                    )
                }
                return@synchronized null
            } else {
                pendingPowerOffSince = atTimestampSec
                pendingPowerOffReason = reason
                return@synchronized null
            }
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

    /** Manually archives the current session (if >= minimum distance) and resets accumulators. */
    fun finalizeAndArchiveCurrentSession(
        atTimestampSec: Double = System.currentTimeMillis() / 1000.0,
        reason: String = "manual"
    ): CustomTripArchiveSummary? =
        finalizeAndArchiveRecordedTrip(atTimestampSec = atTimestampSec, reason = reason)?.summary

    /**
     * Manually archives the current session with its full downsampled track (if >= minimum distance)
     * and resets accumulators.
     */
    fun finalizeAndArchiveRecordedTrip(
        atTimestampSec: Double = System.currentTimeMillis() / 1000.0,
        reason: String = "manual"
    ): RecordedTrip? {
        var summaryCallback: ((CustomTripArchiveSummary) -> Unit)? = null
        var recordedCallback: ((RecordedTrip) -> Unit)? = null
        val recorded: RecordedTrip? = synchronized(lock) {
            val archived = archiveCurrentSessionLocked(atTimestampSec, reason)
            var result: RecordedTrip? = null
            if (archived != null) {
                archivedTripsHistory.add(0, archived)
                if (archivedTripsHistory.size > 50) {
                    archivedTripsHistory.subList(50, archivedTripsHistory.size).clear()
                }
                val fullTrip = RecordedTrip(
                    summary = archived,
                    trackPoints = sessionTrackPoints.toList()
                )
                result = fullTrip
                summaryCallback = _onTripArchived
                recordedCallback = _onRecordedTripArchived
            }
            resetSessionLocked()
            result
        }
        if (recorded != null) {
            summaryCallback?.invoke(recorded.summary)
            recordedCallback?.invoke(recorded)
        }
        return recorded
    }

    // MARK: - Private Helpers (lock held)

    private fun resetSessionLocked() {
        lastFrameTimestamp = null
        lastTripDistanceKm = null
        sessionDistanceKm = 0.0
        consumedWh = 0.0
        regenWh = 0.0
        energyWindow.clear()
        energyWindow.addLast(EnergyWindowSample(0.0, 0.0, 0.0))
        latestMetrics = CustomEnergyMetrics()
        sessionActive = false
        sessionStartedAt = null
        sessionMaxSpeedKmh = 0.0
        sessionPeakPowerW = 0.0
        sessionPeakRegenW = 0.0
        sessionPeakDischargeCurrentA = 0.0
        sessionPeakChargeCurrentA = 0.0
        sessionMaxCellDeltaMv = null
        sessionMaxCellTempC = null
        sessionMaxMosTempC = null
        sessionTrackPoints.clear()
    }

    private fun appendTrackPointIfNeededLocked(
        timestamp: Double,
        latitude: Double,
        longitude: Double,
        altitudeMeters: Double,
        speedKmh: Double,
        powerWatts: Double?,
        cellDeltaMv: Int?
    ) {
        if (sessionTrackPoints.size >= MAX_TRACK_POINTS_PER_SESSION) return
        if (!TripGeoMath.isValidCoordinate(latitude, longitude)) return

        val last = sessionTrackPoints.lastOrNull()
        if (last != null) {
            val dt = timestamp - last.timestamp
            if (dt < 0.0) return
            val distMeters = TripGeoMath.haversineMeters(
                lat1 = last.latitude,
                lon1 = last.longitude,
                lat2 = latitude,
                lon2 = longitude
            )
            // Keep sample if >= 1 Hz OR moved >= 5 m
            if (dt < TRACK_SAMPLE_INTERVAL_SEC && distMeters < TRACK_SAMPLE_MIN_DISPLACEMENT_METERS) {
                return
            }
        }

        val cleanPower = powerWatts?.takeIf { it.isFinite() }
        sessionTrackPoints.add(
            TripTrackPoint(
                timestamp = timestamp,
                latitude = latitude,
                longitude = longitude,
                altitudeMeters = if (altitudeMeters.isFinite()) altitudeMeters else 0.0,
                speedKmh = if (speedKmh.isFinite()) max(0.0, speedKmh) else 0.0,
                powerWatts = cleanPower,
                cellDeltaMv = cellDeltaMv
            )
        )
    }

    private fun resolvePowerWattsLocked(snapshot: TelemetrySnapshot): Double? {
        if (_bmsConnected) {
            val bmsPower = _bmsTelemetry?.dischargePowerWatts
            if (bmsPower != null && bmsPower.isFinite()) {
                return bmsPower
            }
        }
        val vehiclePower = snapshot.vehiclePowerWatts
        if (vehiclePower != null && vehiclePower.isFinite()) {
            return vehiclePower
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

    private fun computeEnergyMetricsLocked(snapshot: TelemetrySnapshot): CustomEnergyMetrics {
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
            val remWh = estimateRemainingWhLocked(snapshot)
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
            windowDistanceKm = windowKm
        )
    }

    private fun estimateRemainingWhLocked(snapshot: TelemetrySnapshot): Double? {
        val nominalV = resolveNominalVoltageLocked(snapshot)

        // 1. Prefer direct BMS remainingCapacityAh * nominalV
        if (_bmsConnected) {
            val remAh = _bmsTelemetry?.remainingCapacityAh
            if (remAh != null && remAh.isFinite() && remAh > 0.0) {
                return remAh * nominalV
            }
        }

        // 2. Fallback to SOC% * packWh (prefer BMS designCapacityAh, else configured fallback)
        val soc = (if (_bmsConnected) _bmsTelemetry?.socPercent else null) ?: snapshot.vehicleBatteryPercent
        if (soc == null || soc < 0 || soc > 100) return null

        val designAh = if (_bmsConnected) _bmsTelemetry?.designCapacityAh else null
        val packWh = if (designAh != null && designAh.isFinite() && designAh > 1.0) {
            designAh * nominalV
        } else {
            max(100.0, _config.fallbackNominalPackWh)
        }
        return (soc.toDouble() / 100.0) * packWh
    }

    private fun resolveNominalVoltageLocked(snapshot: TelemetrySnapshot): Double {
        val nom = snapshot.batteryNominalVoltage
        if (nom != null && nom in 24..120) {
            return nom.toDouble()
        }
        val liveV = (if (_bmsConnected) _bmsTelemetry?.packVoltageVolts else null) ?: snapshot.vehicleBatteryVoltage
        if (liveV != null && liveV.isFinite() && liveV >= 20.0) {
            return when {
                liveV < 54.0 -> 48.0
                liveV < 66.0 -> 60.0
                liveV < 82.0 -> 72.0
                liveV < 92.0 -> 84.0
                else -> 96.0
            }
        }
        return 72.0
    }

    private fun updateSessionBMSExtremesLocked(bms: BMSTelemetry) {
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
        val p = bms.dischargePowerWatts
        if (p != null && p.isFinite()) {
            if (p > POWER_DEADBAND_WATTS) {
                sessionPeakPowerW = max(sessionPeakPowerW, p)
            } else if (p < -POWER_DEADBAND_WATTS) {
                sessionPeakRegenW = max(sessionPeakRegenW, abs(p))
            }
        }
        if (bms.peakPowerWatts.isFinite()) {
            sessionPeakPowerW = max(sessionPeakPowerW, bms.peakPowerWatts)
        }
        if (bms.peakRegenWatts.isFinite()) {
            sessionPeakRegenW = max(sessionPeakRegenW, bms.peakRegenWatts)
        }
        val cur = bms.currentAmps
        if (cur != null && cur.isFinite()) {
            // Convention: negative = discharging, positive = charging/regen
            if (cur < 0.0) {
                sessionPeakDischargeCurrentA = max(sessionPeakDischargeCurrentA, abs(cur))
            } else if (cur > 0.0) {
                sessionPeakChargeCurrentA = max(sessionPeakChargeCurrentA, cur)
            }
        }
    }

    private fun archiveCurrentSessionLocked(endTs: Double, reason: String): CustomTripArchiveSummary? {
        if (sessionDistanceKm < _config.minimumArchiveDistanceKm) {
            return null
        }
        val startTs = sessionStartedAt ?: endTs
        val duration = max(1.0, endTs - startTs)
        val avgSpeed = sessionDistanceKm / (duration / 3600.0)
        val netWh = max(0.0, consumedWh - regenWh)
        val avgWhPerKm: Double? = if (sessionDistanceKm >= 0.05 && netWh > 0.0) {
            min(MAX_REASONABLE_WH_PER_KM, max(MIN_REASONABLE_WH_PER_KM, netWh / sessionDistanceKm))
        } else {
            null
        }

        return CustomTripArchiveSummary(
            startedAt = startTs,
            endedAt = endTs,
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
            archiveReason = reason
        )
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
        const val TRACK_SAMPLE_MIN_DISPLACEMENT_METERS: Double = 5.0
        const val MAX_TRACK_POINTS_PER_SESSION: Int = 20_000
    }
}

// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import java.util.Locale
import kotlin.math.abs
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min

// MARK: - DIST-01: Odometer Multiplier Calibration & Independent GPS Cross-Check (1:1 with OdometerCalibrationAnalytics.swift)

object OdometerCalibrationConstants {
    const val MIN_MULTIPLIER: Double = 0.50
    const val MAX_MULTIPLIER: Double = 1.50
    const val DEFAULT_MULTIPLIER: Double = 1.00

    /** Ninebot vehicle trip odometer step resolution (100 m = 0.1 km). */
    const val VEHICLE_ODO_QUANTIZATION_STEP_KM: Double = 0.10
    /** Single-step odometer jump threshold considered abnormal and re-anchored without adding. */
    const val MAX_VALID_ODO_STEP_JUMP_KM: Double = 2.00

    /** Independent GPS track filtering thresholds. */
    const val MAX_VALID_GPS_STEP_DT_SEC: Double = 5.0
    const val MAX_PLAUSIBLE_GPS_SPEED_KMH: Double = 160.0
    const val STATIONARY_SPEED_THRESHOLD_KMH: Double = 2.0
    const val STATIONARY_JITTER_MAX_METERS: Double = 8.0
    /** Minimum non-zero moving step (0.5 m) so continuous low-speed riding (e.g. 5–8 km/h @ 1 Hz) is never systematically dropped. */
    const val MIN_MOVING_STEP_METERS: Double = 0.5
    /** Minimum GPS & paired coverage ratios required for full-trip diff credibility and suggestion gating. */
    const val MIN_COVERAGE_FOR_FULL_TRIP_DIFF: Double = 0.80
    const val MIN_COVERAGE_FOR_HIGH_CREDIBILITY: Double = 0.85
    const val MIN_COVERAGE_FOR_MEDIUM_CREDIBILITY: Double = 0.80

    /** Suggestion gating thresholds (accounts for 100 m quantization uncertainty). */
    const val MIN_PAIRED_GPS_KM_FOR_SUGGESTION: Double = 3.0
    const val MIN_PAIRED_ODO_KM_FOR_SUGGESTION: Double = 2.5
    const val MIN_GPS_COVERAGE_RATIO_FOR_SUGGESTION: Double = 0.80
    const val MIN_SUGGESTED_MULTIPLIER: Double = 0.70
    const val MAX_SUGGESTED_MULTIPLIER: Double = 1.35
    const val MIN_SUGGESTION_DELTA_FROM_CURRENT: Double = 0.015

    fun clampMultiplier(value: Double): Double {
        if (!value.isFinite()) return DEFAULT_MULTIPLIER
        return min(MAX_MULTIPLIER, max(MIN_MULTIPLIER, value))
    }
}

class OdometerCalibrationConfig(
    val followHallSpeedMultiplier: Boolean = true,
    independentMultiplier: Double = OdometerCalibrationConstants.DEFAULT_MULTIPLIER
) {
    val independentMultiplier: Double = OdometerCalibrationConstants.clampMultiplier(independentMultiplier)

    fun effectiveMultiplier(hallSpeedMultiplier: Double): Double {
        return if (followHallSpeedMultiplier) {
            OdometerCalibrationConstants.clampMultiplier(hallSpeedMultiplier)
        } else {
            OdometerCalibrationConstants.clampMultiplier(independentMultiplier)
        }
    }

    fun copy(
        followHallSpeedMultiplier: Boolean = this.followHallSpeedMultiplier,
        independentMultiplier: Double = this.independentMultiplier
    ): OdometerCalibrationConfig = OdometerCalibrationConfig(
        followHallSpeedMultiplier = followHallSpeedMultiplier,
        independentMultiplier = independentMultiplier
    )

    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is OdometerCalibrationConfig) return false
        return followHallSpeedMultiplier == other.followHallSpeedMultiplier &&
            independentMultiplier == other.independentMultiplier
    }

    override fun hashCode(): Int {
        var result = followHallSpeedMultiplier.hashCode()
        result = 31 * result + independentMultiplier.hashCode()
        return result
    }

    override fun toString(): String =
        "OdometerCalibrationConfig(followHallSpeedMultiplier=$followHallSpeedMultiplier, independentMultiplier=$independentMultiplier)"
}

/**
 * Immutable per-trip odometer snapshot stored in Sidecar metadata (zero mutation to RecordedTrip V1/V2 JSON schema).
 * Strictly stores raw vehicle odometer increment and the single applied multiplier locked at archive time.
 */
class RideTripOdometerSnapshot(
    rawVehicleOdoKm: Double?,
    appliedMultiplier: Double = OdometerCalibrationConstants.DEFAULT_MULTIPLIER,
    val followHallMultiplierAtArchive: Boolean = true,
    pairedValidOdoKm: Double? = null,
    pairedValidGpsKm: Double? = null,
    pairedValidDurationSec: Double? = null,
    pairedSegmentCount: Int? = null,
    val midTripMultiplierChanged: Boolean = false,
    resetOrJumpCount: Int = 0,
    bleDisconnectCount: Int = 0,
    val hasLeadingUnpairedInterval: Boolean? = null,
    val hasUnclosedTailInterval: Boolean? = null,
    pairedIntervalDisruptionCount: Int? = null,
    unclosedTailGpsKm: Double? = null,
    unclosedTailDurationSec: Double? = null
) {
    val rawVehicleOdoKm: Double? = rawVehicleOdoKm?.takeIf { it.isFinite() && it >= 0.0 }
    val appliedMultiplier: Double = OdometerCalibrationConstants.clampMultiplier(appliedMultiplier)
    val pairedValidOdoKm: Double? = pairedValidOdoKm?.takeIf { it.isFinite() && it >= 0.0 }
    val pairedValidGpsKm: Double? = pairedValidGpsKm?.takeIf { it.isFinite() && it >= 0.0 }
    val pairedValidDurationSec: Double? = pairedValidDurationSec?.takeIf { it.isFinite() && it >= 0.0 }
    val pairedSegmentCount: Int? = pairedSegmentCount?.let { max(1, it) }
    val resetOrJumpCount: Int = max(0, resetOrJumpCount)
    val bleDisconnectCount: Int = max(0, bleDisconnectCount)
    val pairedIntervalDisruptionCount: Int? = pairedIntervalDisruptionCount?.let { max(0, it) }
    val unclosedTailGpsKm: Double? = unclosedTailGpsKm?.takeIf { it.isFinite() && it >= 0.0 }
    val unclosedTailDurationSec: Double? = unclosedTailDurationSec?.takeIf { it.isFinite() && it >= 0.0 }

    fun toJsonMap(): Map<String, Any?> {
        val m = LinkedHashMap<String, Any?>()
        if (rawVehicleOdoKm != null) m["rawVehicleOdoKm"] = rawVehicleOdoKm
        m["appliedMultiplier"] = appliedMultiplier
        m["followHallMultiplierAtArchive"] = followHallMultiplierAtArchive
        if (pairedValidOdoKm != null) m["pairedValidOdoKm"] = pairedValidOdoKm
        if (pairedValidGpsKm != null) m["pairedValidGpsKm"] = pairedValidGpsKm
        if (pairedValidDurationSec != null) m["pairedValidDurationSec"] = pairedValidDurationSec
        if (pairedSegmentCount != null) m["pairedSegmentCount"] = pairedSegmentCount
        m["midTripMultiplierChanged"] = midTripMultiplierChanged
        m["resetOrJumpCount"] = resetOrJumpCount
        m["bleDisconnectCount"] = bleDisconnectCount
        if (hasLeadingUnpairedInterval != null) m["hasLeadingUnpairedInterval"] = hasLeadingUnpairedInterval
        if (hasUnclosedTailInterval != null) m["hasUnclosedTailInterval"] = hasUnclosedTailInterval
        if (pairedIntervalDisruptionCount != null) m["pairedIntervalDisruptionCount"] = pairedIntervalDisruptionCount
        if (unclosedTailGpsKm != null) m["unclosedTailGpsKm"] = unclosedTailGpsKm
        if (unclosedTailDurationSec != null) m["unclosedTailDurationSec"] = unclosedTailDurationSec
        return m
    }

    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is RideTripOdometerSnapshot) return false
        return rawVehicleOdoKm == other.rawVehicleOdoKm &&
            appliedMultiplier == other.appliedMultiplier &&
            followHallMultiplierAtArchive == other.followHallMultiplierAtArchive &&
            pairedValidOdoKm == other.pairedValidOdoKm &&
            pairedValidGpsKm == other.pairedValidGpsKm &&
            pairedValidDurationSec == other.pairedValidDurationSec &&
            pairedSegmentCount == other.pairedSegmentCount &&
            midTripMultiplierChanged == other.midTripMultiplierChanged &&
            resetOrJumpCount == other.resetOrJumpCount &&
            bleDisconnectCount == other.bleDisconnectCount &&
            hasLeadingUnpairedInterval == other.hasLeadingUnpairedInterval &&
            hasUnclosedTailInterval == other.hasUnclosedTailInterval &&
            pairedIntervalDisruptionCount == other.pairedIntervalDisruptionCount &&
            unclosedTailGpsKm == other.unclosedTailGpsKm &&
            unclosedTailDurationSec == other.unclosedTailDurationSec
    }

    override fun hashCode(): Int {
        var result = rawVehicleOdoKm?.hashCode() ?: 0
        result = 31 * result + appliedMultiplier.hashCode()
        result = 31 * result + followHallMultiplierAtArchive.hashCode()
        result = 31 * result + (pairedValidOdoKm?.hashCode() ?: 0)
        result = 31 * result + (pairedValidGpsKm?.hashCode() ?: 0)
        result = 31 * result + (pairedValidDurationSec?.hashCode() ?: 0)
        result = 31 * result + (pairedSegmentCount ?: 0)
        result = 31 * result + midTripMultiplierChanged.hashCode()
        result = 31 * result + resetOrJumpCount
        result = 31 * result + bleDisconnectCount
        result = 31 * result + (hasLeadingUnpairedInterval?.hashCode() ?: 0)
        result = 31 * result + (hasUnclosedTailInterval?.hashCode() ?: 0)
        result = 31 * result + (pairedIntervalDisruptionCount ?: 0)
        result = 31 * result + (unclosedTailGpsKm?.hashCode() ?: 0)
        result = 31 * result + (unclosedTailDurationSec?.hashCode() ?: 0)
        return result
    }

    companion object {
        fun fromJsonMap(map: Map<String, Any?>): RideTripOdometerSnapshot {
            return RideTripOdometerSnapshot(
                rawVehicleOdoKm = (map["rawVehicleOdoKm"] as? Number)?.toDouble(),
                appliedMultiplier = (map["appliedMultiplier"] as? Number)?.toDouble()
                    ?: OdometerCalibrationConstants.DEFAULT_MULTIPLIER,
                followHallMultiplierAtArchive = (map["followHallMultiplierAtArchive"] as? Boolean) ?: true,
                pairedValidOdoKm = (map["pairedValidOdoKm"] as? Number)?.toDouble(),
                pairedValidGpsKm = (map["pairedValidGpsKm"] as? Number)?.toDouble(),
                pairedValidDurationSec = (map["pairedValidDurationSec"] as? Number)?.toDouble(),
                pairedSegmentCount = (map["pairedSegmentCount"] as? Number)?.toInt(),
                midTripMultiplierChanged = (map["midTripMultiplierChanged"] as? Boolean) ?: false,
                resetOrJumpCount = (map["resetOrJumpCount"] as? Number)?.toInt() ?: 0,
                bleDisconnectCount = (map["bleDisconnectCount"] as? Number)?.toInt() ?: 0,
                hasLeadingUnpairedInterval = map["hasLeadingUnpairedInterval"] as? Boolean,
                hasUnclosedTailInterval = map["hasUnclosedTailInterval"] as? Boolean,
                pairedIntervalDisruptionCount = (map["pairedIntervalDisruptionCount"] as? Number)?.toInt(),
                unclosedTailGpsKm = (map["unclosedTailGpsKm"] as? Number)?.toDouble(),
                unclosedTailDurationSec = (map["unclosedTailDurationSec"] as? Number)?.toDouble()
            )
        }
    }
}

data class IndependentGpsDistanceResult(
    val validDistanceKm: Double,
    val validDurationSec: Double,
    val totalSpanDurationSec: Double,
    val coverageRatio: Double,
    val validSegmentCount: Int,
    val rejectedDriftSegmentCount: Int,
    val rejectedStationarySegmentCount: Int,
    val gapCount: Int
)

enum class OdometerCrossCheckCredibility(val rawValue: String, val displayLabel: String) {
    HIGH("high", "高可信"),
    MEDIUM("medium", "中可信"),
    LOW("low", "低可信"),
    UNAVAILABLE("unavailable", "不可用")
}

enum class OdometerCalibrationUnavailableReason(val rawValue: String, val displayText: String) {
    MISSING_ODOMETER_SNAPSHOT(
        "missing_odometer_snapshot",
        "历史记录缺少原车仪表里程快照，无法进行仪表里程校准对照"
    ),
    INSUFFICIENT_ODOMETER_DISTANCE(
        "insufficient_odometer_distance",
        "原车仪表有效里程不足（< 0.1 km），暂无法对照"
    ),
    INSUFFICIENT_GPS_DISTANCE(
        "insufficient_gps_distance",
        "GPS 有效轨迹里程不足，暂无法交叉验证"
    ),
    LOW_GPS_COVERAGE(
        "low_gps_coverage",
        "GPS 有效覆盖率偏低，本次行程不生成建议倍率"
    ),
    MID_TRIP_MULTIPLIER_CHANGED(
        "mid_trip_multiplier_changed",
        "本趟骑行中途修改过倍率，已跳过建议倍率计算"
    )
}

data class OdometerCalibrationReport(
    val isAvailable: Boolean,
    val unavailableReason: OdometerCalibrationUnavailableReason?,
    val credibility: OdometerCrossCheckCredibility,
    val rawVehicleOdoKm: Double?,
    val appliedMultiplier: Double?,
    val calibratedVehicleOdoKm: Double?,
    val independentGpsKm: Double,
    val recordedSummaryKm: Double,
    /** Full-trip raw vehicle odometer minus GPS distance (null when GPS coverage < 80% or interval incomplete). */
    val rawDeltaVsGpsKm: Double?,
    val rawDeltaVsGpsPercent: Double?,
    /** Full-trip calibrated vehicle odometer minus GPS distance (null when GPS coverage < 80% or interval incomplete). */
    val calibratedDeltaVsGpsKm: Double?,
    val calibratedDeltaVsGpsPercent: Double?,
    /** Same-interval paired comparison (raw/calibrated paired odometer vs paired GPS) when full-trip coverage is partial. */
    val pairedRawDeltaVsGpsKm: Double?,
    val pairedRawDeltaVsGpsPercent: Double?,
    val pairedCalibratedDeltaVsGpsKm: Double?,
    val pairedCalibratedDeltaVsGpsPercent: Double?,
    /** GPS valid duration / full trip effective duration (accounts for leading/trailing & mid-trip outages). */
    val gpsCoverageRatio: Double,
    /** BLE+GPS simultaneous paired valid duration / full trip effective duration. */
    val pairedCoverageRatio: Double,
    val quantizationUncertaintyPercent: Double?,
    val pairedValidOdoKm: Double?,
    val pairedValidGpsKm: Double?,
    val suggestedMultiplier: Double?,
    val suggestionSkipReason: String?,
    val resetOrJumpCount: Int,
    val bleDisconnectCount: Int,
    val midTripMultiplierChanged: BoolAlias = false,
    val notes: List<String> = emptyList()
)

private typealias BoolAlias = Boolean

// MARK: - Analyzer

object OdometerCalibrationAnalyzer {

    /**
     * Independently computes valid GPS trajectory distance directly from [trackPoints]
     * without reusing `summary.distanceKm` (Hall/calibrated speed integrated distance).
     */
    fun computeIndependentGpsDistance(
        trackPoints: List<RideAnalyticsTrackPoint>,
        totalTripDurationSec: Double? = null
    ): IndependentGpsDistanceResult {
        val sorted = trackPoints
            .filter { it.timestamp.isFinite() }
            .sortedBy { it.timestamp }

        val trackSpan = if (sorted.size >= 2) {
            max(0.0, sorted.last().timestamp - sorted.first().timestamp)
        } else {
            0.0
        }
        val effectiveTotalDur = if (totalTripDurationSec != null && totalTripDurationSec.isFinite() && totalTripDurationSec > 0.0) {
            max(totalTripDurationSec, trackSpan)
        } else {
            trackSpan
        }

        if (sorted.size < 2) {
            return IndependentGpsDistanceResult(
                validDistanceKm = 0.0,
                validDurationSec = 0.0,
                totalSpanDurationSec = effectiveTotalDur,
                coverageRatio = 0.0,
                validSegmentCount = 0,
                rejectedDriftSegmentCount = 0,
                rejectedStationarySegmentCount = 0,
                gapCount = 0
            )
        }

        var totalMeters = 0.0
        var validDur = 0.0
        var validSegs = 0
        var driftSegs = 0
        var stationarySegs = 0
        var gaps = 0

        for (i in 1 until sorted.size) {
            val a = sorted[i - 1]
            val b = sorted[i]
            val dt = b.timestamp - a.timestamp
            if (dt <= 1e-6) continue // Ignore duplicate timestamps

            val aValid = RideAnalyticsGeoMath.isValidCoordinate(a.latitude, a.longitude)
            val bValid = RideAnalyticsGeoMath.isValidCoordinate(b.latitude, b.longitude)
            if (!aValid || !bValid || dt > OdometerCalibrationConstants.MAX_VALID_GPS_STEP_DT_SEC) {
                gaps += 1
                continue
            }

            val stepMeters = RideAnalyticsGeoMath.haversineMeters(
                a.latitude, a.longitude,
                b.latitude, b.longitude
            )
            if (!stepMeters.isFinite() || stepMeters < 0.0) continue

            // Reject GPS drift / teleportation spikes (> 160 km/h)
            val impliedSpeedKmh = (stepMeters / dt) * 3.6
            if (impliedSpeedKmh > OdometerCalibrationConstants.MAX_PLAUSIBLE_GPS_SPEED_KMH) {
                driftSegs += 1
                continue
            }

            // Valid GPS continuity for coverage accounting
            validDur += dt
            validSegs += 1

            // Filter stationary GPS jitter without dropping low-speed continuous riding (>= 2 km/h)
            // Guard against -1.0 missing-speed sentinel so missing speed is never misclassified as stationary.
            val bothStationary = a.speedKmh >= 0.0 &&
                b.speedKmh >= 0.0 &&
                a.speedKmh < OdometerCalibrationConstants.STATIONARY_SPEED_THRESHOLD_KMH &&
                b.speedKmh < OdometerCalibrationConstants.STATIONARY_SPEED_THRESHOLD_KMH
            if (bothStationary && stepMeters < OdometerCalibrationConstants.STATIONARY_JITTER_MAX_METERS) {
                stationarySegs += 1
                continue
            }
            if (stepMeters < OdometerCalibrationConstants.MIN_MOVING_STEP_METERS) {
                stationarySegs += 1
                continue
            }

            totalMeters += stepMeters
        }

        val coverage = if (effectiveTotalDur > 1e-6) {
            min(1.0, max(0.0, validDur / effectiveTotalDur))
        } else {
            0.0
        }
        return IndependentGpsDistanceResult(
            validDistanceKm = totalMeters / 1000.0,
            validDurationSec = validDur,
            totalSpanDurationSec = effectiveTotalDur,
            coverageRatio = coverage,
            validSegmentCount = validSegs,
            rejectedDriftSegmentCount = driftSegs,
            rejectedStationarySegmentCount = stationarySegs,
            gapCount = gaps
        )
    }

    /**
     * Evaluates odometer calibration comparison and quantization-aware multiplier suggestion for a single trip.
     * Never mutates trip history and never re-applies multiplier on an already calibrated value.
     */
    fun analyze(
        trip: RideAnalyticsTrip,
        snapshot: RideTripOdometerSnapshot?,
        currentEffectiveMultiplier: Double
    ): OdometerCalibrationReport {
        val tripSpanDur = max(
            if (trip.summary.durationSec.isFinite()) max(0.0, trip.summary.durationSec) else 0.0,
            max(0.0, trip.summary.endedAt - trip.summary.startedAt)
        )
        val gps = computeIndependentGpsDistance(
            trackPoints = trip.trackPoints,
            totalTripDurationSec = if (tripSpanDur > 0.0) tripSpanDur else null
        )
        val recordedKm = if (trip.summary.distanceKm.isFinite() && trip.summary.distanceKm >= 0.0) {
            trip.summary.distanceKm
        } else {
            0.0
        }
        val currentMult = OdometerCalibrationConstants.clampMultiplier(currentEffectiveMultiplier)
        val denomDur = max(gps.totalSpanDurationSec, tripSpanDur)
        val pairedCov = run {
            val pDur = snapshot?.pairedValidDurationSec
            if (pDur == null || !pDur.isFinite() || pDur <= 0.0 || denomDur <= 1e-6) {
                0.0
            } else {
                min(1.0, max(0.0, pDur / denomDur))
            }
        }

        val rawOdo = snapshot?.rawVehicleOdoKm
        if (snapshot == null || rawOdo == null) {
            val reason = OdometerCalibrationUnavailableReason.MISSING_ODOMETER_SNAPSHOT
            return OdometerCalibrationReport(
                isAvailable = false,
                unavailableReason = reason,
                credibility = OdometerCrossCheckCredibility.UNAVAILABLE,
                rawVehicleOdoKm = null,
                appliedMultiplier = null,
                calibratedVehicleOdoKm = null,
                independentGpsKm = gps.validDistanceKm,
                recordedSummaryKm = recordedKm,
                rawDeltaVsGpsKm = null,
                rawDeltaVsGpsPercent = null,
                calibratedDeltaVsGpsKm = null,
                calibratedDeltaVsGpsPercent = null,
                pairedRawDeltaVsGpsKm = null,
                pairedRawDeltaVsGpsPercent = null,
                pairedCalibratedDeltaVsGpsKm = null,
                pairedCalibratedDeltaVsGpsPercent = null,
                gpsCoverageRatio = gps.coverageRatio,
                pairedCoverageRatio = pairedCov,
                quantizationUncertaintyPercent = null,
                pairedValidOdoKm = null,
                pairedValidGpsKm = null,
                suggestedMultiplier = null,
                suggestionSkipReason = reason.displayText,
                resetOrJumpCount = snapshot?.resetOrJumpCount ?: 0,
                bleDisconnectCount = snapshot?.bleDisconnectCount ?: 0,
                midTripMultiplierChanged = snapshot?.midTripMultiplierChanged ?: false,
                notes = listOf(reason.displayText)
            )
        }

        val appliedMult = OdometerCalibrationConstants.clampMultiplier(snapshot.appliedMultiplier)
        val calibratedOdo = rawOdo * appliedMult

        if (rawOdo < OdometerCalibrationConstants.VEHICLE_ODO_QUANTIZATION_STEP_KM) {
            val reason = OdometerCalibrationUnavailableReason.INSUFFICIENT_ODOMETER_DISTANCE
            return OdometerCalibrationReport(
                isAvailable = false,
                unavailableReason = reason,
                credibility = OdometerCrossCheckCredibility.UNAVAILABLE,
                rawVehicleOdoKm = rawOdo,
                appliedMultiplier = appliedMult,
                calibratedVehicleOdoKm = calibratedOdo,
                independentGpsKm = gps.validDistanceKm,
                recordedSummaryKm = recordedKm,
                rawDeltaVsGpsKm = null,
                rawDeltaVsGpsPercent = null,
                calibratedDeltaVsGpsKm = null,
                calibratedDeltaVsGpsPercent = null,
                pairedRawDeltaVsGpsKm = null,
                pairedRawDeltaVsGpsPercent = null,
                pairedCalibratedDeltaVsGpsKm = null,
                pairedCalibratedDeltaVsGpsPercent = null,
                gpsCoverageRatio = gps.coverageRatio,
                pairedCoverageRatio = pairedCov,
                quantizationUncertaintyPercent = null,
                pairedValidOdoKm = snapshot.pairedValidOdoKm,
                pairedValidGpsKm = snapshot.pairedValidGpsKm,
                suggestedMultiplier = null,
                suggestionSkipReason = reason.displayText,
                resetOrJumpCount = snapshot.resetOrJumpCount,
                bleDisconnectCount = snapshot.bleDisconnectCount,
                midTripMultiplierChanged = snapshot.midTripMultiplierChanged,
                notes = listOf(reason.displayText)
            )
        }

        val segmentCount = max(1, snapshot.pairedSegmentCount ?: (1 + snapshot.bleDisconnectCount + snapshot.resetOrJumpCount))
        val cumulativeQuantStepKm = OdometerCalibrationConstants.VEHICLE_ODO_QUANTIZATION_STEP_KM * segmentCount.toDouble()
        val quantPct = min(100.0, (cumulativeQuantStepKm / rawOdo) * 100.0)

        // DIST-04 / DIST-06 / DIST-08: 80% GPS & paired coverage is only a necessary condition for full-trip diff.
        val effectivePairedCov = pairedCov
        val pairedOdo = snapshot.pairedValidOdoKm
        val pairedGps = snapshot.pairedValidGpsKm
        val hasPairedDiff = (pairedOdo ?: 0.0) >= 0.3 && (pairedGps ?: 0.0) >= 0.3

        // DIST-08 / DIST-10: Strict full-trip interval completeness gate.
        val isFullTripIntervalComplete = run {
            if (snapshot.bleDisconnectCount != 0 ||
                snapshot.resetOrJumpCount != 0 ||
                gps.gapCount != 0 ||
                gps.rejectedDriftSegmentCount != 0 ||
                segmentCount != 1 ||
                snapshot.hasLeadingUnpairedInterval == true ||
                snapshot.hasUnclosedTailInterval == true ||
                (snapshot.pairedIntervalDisruptionCount ?: 0) != 0 ||
                pairedOdo == null ||
                pairedGps == null
            ) {
                return@run false
            }
            val unclosedKm = snapshot.unclosedTailGpsKm
            if (unclosedKm != null && unclosedKm >= 0.03) return@run false
            val unclosedSec = snapshot.unclosedTailDurationSec
            if (unclosedSec != null && unclosedSec >= 3.0) return@run false
            val pairedDur = snapshot.pairedValidDurationSec
            if (pairedDur != null && gps.validDurationSec > 0.0 && (gps.validDurationSec - pairedDur) >= 3.0) {
                return@run false
            }
            val maxAsyncBoundaryGpsKm = 0.025
            val maxUnpairedRawOdoKm = 0.001
            abs(gps.validDistanceKm - pairedGps) <= maxAsyncBoundaryGpsKm &&
                abs(rawOdo - pairedOdo) <= maxUnpairedRawOdoKm
        }

        val allowFullTripDiff = gps.validDistanceKm >= 0.2 &&
            gps.coverageRatio >= OdometerCalibrationConstants.MIN_COVERAGE_FOR_FULL_TRIP_DIFF &&
            effectivePairedCov >= OdometerCalibrationConstants.MIN_COVERAGE_FOR_FULL_TRIP_DIFF &&
            hasPairedDiff &&
            isFullTripIntervalComplete
        val rawDeltaKm = if (allowFullTripDiff) rawOdo - gps.validDistanceKm else null
        val rawDeltaPct = if (allowFullTripDiff) ((rawOdo - gps.validDistanceKm) / gps.validDistanceKm) * 100.0 else null
        val calDeltaKm = if (allowFullTripDiff) calibratedOdo - gps.validDistanceKm else null
        val calDeltaPct = if (allowFullTripDiff) ((calibratedOdo - gps.validDistanceKm) / gps.validDistanceKm) * 100.0 else null

        // Same-interval paired comparison
        val pairedRawDeltaKm = if (hasPairedDiff) pairedOdo!! - pairedGps!! else null
        val pairedRawDeltaPct = if (hasPairedDiff) ((pairedOdo!! - pairedGps!!) / pairedGps) * 100.0 else null
        val pairedCalOdo = pairedOdo?.let { it * appliedMult }
        val pairedCalDeltaKm = if (hasPairedDiff) pairedCalOdo!! - pairedGps!! else null
        val pairedCalDeltaPct = if (hasPairedDiff) ((pairedCalOdo!! - pairedGps!!) / pairedGps) * 100.0 else null

        // Unified credibility classification (DIST-08)
        val credibility = when {
            !hasPairedDiff -> OdometerCrossCheckCredibility.UNAVAILABLE
            gps.coverageRatio < OdometerCalibrationConstants.MIN_COVERAGE_FOR_MEDIUM_CREDIBILITY ||
                effectivePairedCov < OdometerCalibrationConstants.MIN_COVERAGE_FOR_MEDIUM_CREDIBILITY ->
                OdometerCrossCheckCredibility.LOW
            gps.coverageRatio >= OdometerCalibrationConstants.MIN_COVERAGE_FOR_HIGH_CREDIBILITY &&
                effectivePairedCov >= OdometerCalibrationConstants.MIN_COVERAGE_FOR_HIGH_CREDIBILITY &&
                (pairedGps ?: 0.0) >= OdometerCalibrationConstants.MIN_PAIRED_GPS_KM_FOR_SUGGESTION &&
                snapshot.resetOrJumpCount == 0 &&
                snapshot.bleDisconnectCount == 0 ->
                OdometerCrossCheckCredibility.HIGH
            else -> OdometerCrossCheckCredibility.MEDIUM
        }

        // Suggestion calculation decoupled from `allowFullTripDiff`
        var suggested: Double? = null
        var skipReason: String? = null

        when {
            snapshot.midTripMultiplierChanged -> {
                skipReason = OdometerCalibrationUnavailableReason.MID_TRIP_MULTIPLIER_CHANGED.displayText
            }
            !hasPairedDiff -> {
                skipReason = "缺少有效 BLE+GPS 同区间配对数据，暂无法计算建议倍率"
            }
            gps.coverageRatio < OdometerCalibrationConstants.MIN_GPS_COVERAGE_RATIO_FOR_SUGGESTION ||
                effectivePairedCov < OdometerCalibrationConstants.MIN_GPS_COVERAGE_RATIO_FOR_SUGGESTION -> {
                skipReason = OdometerCalibrationUnavailableReason.LOW_GPS_COVERAGE.displayText
            }
            pairedOdo != null && pairedGps != null &&
                pairedOdo >= OdometerCalibrationConstants.MIN_PAIRED_ODO_KM_FOR_SUGGESTION &&
                pairedGps >= OdometerCalibrationConstants.MIN_PAIRED_GPS_KM_FOR_SUGGESTION -> {
                val ratio = pairedGps / pairedOdo
                val quantThresholdRatio = cumulativeQuantStepKm / pairedOdo
                val requiredDelta = max(OdometerCalibrationConstants.MIN_SUGGESTION_DELTA_FROM_CURRENT, quantThresholdRatio)
                when {
                    ratio < OdometerCalibrationConstants.MIN_SUGGESTED_MULTIPLIER ||
                        ratio > OdometerCalibrationConstants.MAX_SUGGESTED_MULTIPLIER -> {
                        skipReason = "计算倍率超出合理范围 (0.70–1.35)，已拦截异常建议"
                    }
                    abs(ratio - currentMult) < requiredDelta -> {
                        skipReason = "当前倍率偏差在 100m 累计量化误差范围内，无需调整"
                    }
                    else -> {
                        suggested = floor(ratio * 1000.0 + 0.5) / 1000.0
                    }
                }
            }
            else -> {
                skipReason = "有效配对里程不足（需同步有效 GPS ≥ 3.0 km 且仪表 ≥ 2.5 km）"
            }
        }

        val notes = mutableListOf<String>()
        notes.add(String.format(Locale.US, "原车仪表 100m 步进累计量化不确定度约 ±%.1f%%（%d 段）", quantPct, segmentCount))
        if (!allowFullTripDiff) {
            when {
                !hasPairedDiff ->
                    notes.add("缺少同有效区间 BLE+GPS 配对数据，已隐藏偏差对比与建议倍率")
                gps.coverageRatio < OdometerCalibrationConstants.MIN_COVERAGE_FOR_FULL_TRIP_DIFF ->
                    notes.add(String.format(Locale.US, "GPS 覆盖率不足（%.0f%% < 80%%），已隐藏全程偏差对比，仅保留同有效区间局部对照", gps.coverageRatio * 100.0))
                effectivePairedCov < OdometerCalibrationConstants.MIN_COVERAGE_FOR_FULL_TRIP_DIFF ->
                    notes.add(String.format(Locale.US, "原车仪表/配对覆盖率不足（%.0f%% < 80%%），已隐藏全程偏差对比，仅保留同有效区间局部对照", effectivePairedCov * 100.0))
                !isFullTripIntervalComplete ->
                    notes.add("行程存在仪表缺失、重锚或 GPS 中断，全程累计区间不一致，已隐藏全程偏差并改用同有效区间局部对照")
            }
        }
        if (gps.rejectedDriftSegmentCount > 0) {
            notes.add("已过滤 ${gps.rejectedDriftSegmentCount} 处 GPS 漂移跳变段")
        }
        if (gps.gapCount > 0) {
            notes.add("存在 ${gps.gapCount} 处定位缺失/隧道断连段")
        }
        if (snapshot.bleDisconnectCount > 0) {
            notes.add("本趟发生 ${snapshot.bleDisconnectCount} 次原车 BLE 断连，重连段已重新锚定")
        }
        if (snapshot.resetOrJumpCount > 0) {
            notes.add("本趟检测到 ${snapshot.resetOrJumpCount} 次仪表里程清零或异常跳变，已跳过异常增量")
        }
        if (snapshot.midTripMultiplierChanged) {
            notes.add("本趟中途调整过倍率，已关闭建议倍率生成")
        }

        return OdometerCalibrationReport(
            isAvailable = true,
            unavailableReason = null,
            credibility = credibility,
            rawVehicleOdoKm = rawOdo,
            appliedMultiplier = appliedMult,
            calibratedVehicleOdoKm = calibratedOdo,
            independentGpsKm = gps.validDistanceKm,
            recordedSummaryKm = recordedKm,
            rawDeltaVsGpsKm = rawDeltaKm,
            rawDeltaVsGpsPercent = rawDeltaPct,
            calibratedDeltaVsGpsKm = calDeltaKm,
            calibratedDeltaVsGpsPercent = calDeltaPct,
            pairedRawDeltaVsGpsKm = pairedRawDeltaKm,
            pairedRawDeltaVsGpsPercent = pairedRawDeltaPct,
            pairedCalibratedDeltaVsGpsKm = pairedCalDeltaKm,
            pairedCalibratedDeltaVsGpsPercent = pairedCalDeltaPct,
            gpsCoverageRatio = gps.coverageRatio,
            pairedCoverageRatio = effectivePairedCov,
            quantizationUncertaintyPercent = quantPct,
            pairedValidOdoKm = pairedOdo,
            pairedValidGpsKm = pairedGps,
            suggestedMultiplier = suggested,
            suggestionSkipReason = skipReason,
            resetOrJumpCount = snapshot.resetOrJumpCount,
            bleDisconnectCount = snapshot.bleDisconnectCount,
            midTripMultiplierChanged = snapshot.midTripMultiplierChanged,
            notes = notes
        )
    }
}

/**
 * Pure session-scoped dual accumulator (A: independent raw odometer, B: same-valid-interval BLE+GPS paired)
 * matching iOS `CustomRideSessionHub` DIST-02/03/05/07/09/10/11/12 logic 1:1.
 */
class RideSessionOdometerAccumulator(
    appliedMultiplier: Double = OdometerCalibrationConstants.DEFAULT_MULTIPLIER,
    val followHallMultiplier: Boolean = true,
    val sessionStartUptimeSec: Double? = null
) {
    private data class GpsSample(
        val lat: Double,
        val lon: Double,
        val fixKeyTime: Double,
        val fixUptimeSec: Double,
        val speedKmh: Double
    )

    private data class LeadingGpsAnchor(
        val lat: Double,
        val lon: Double,
        val fixKeyTime: Double
    )

    private data class StagedOdoClose(
        val odoKm: Double,
        val odoUptime: Double
    )

    val lockedAppliedMultiplier: Double = OdometerCalibrationConstants.clampMultiplier(appliedMultiplier)

    var rawVehicleOdoKm: Double = 0.0
        private set
    val calibratedVehicleOdoKm: Double
        get() = rawVehicleOdoKm * lockedAppliedMultiplier
    var pairedValidOdoKm: Double = 0.0
        private set
    var pairedValidGpsKm: Double = 0.0
        private set
    var pairedValidDurationSec: Double = 0.0
        private set
    var pairedSegmentCount: Int = 0
        private set
    var resetOrJumpCount: Int = 0
        private set
    var bleDisconnectCount: Int = 0
        private set
    var midTripMultiplierChanged: Boolean = false
        private set

    private var lastVehicleOdoKm: Double? = null
    private var lastObservedOdoUpdateUptime: Double? = null
    private var pairedOdoAnchorKm: Double? = null
    private var pairedOdoAnchorUptime: Double? = null
    private var pendingPairedGpsDeltaKm: Double = 0.0
    private var pendingPairedDurationSec: Double = 0.0
    private var lastPairedGpsSample: GpsSample? = null
    private var stagedPairedOdoClose: StagedOdoClose? = null
    private var lastSeenGpsFixKeyTime: Double? = null
    private var inActivePairedSegment: Boolean = false
    private var hasEverAnchoredPairedInterval: Boolean = false
    private var hadLeadingUnpairedInterval: Boolean = false
    private var pairedDisruptionCount: Int = 0
    private var leadingGpsAnchor: LeadingGpsAnchor? = null
    private var leadingUnpairedGpsKm: Double = 0.0
    private var leadingUnpairedDurationSec: Double = 0.0
    private var latestGpsSample: GpsSample? = null

    fun markMultiplierChangedMidTrip() {
        midTripMultiplierChanged = true
    }

    fun markVehicleBleDisconnected() {
        bleDisconnectCount += 1
        lastVehicleOdoKm = null
        lastObservedOdoUpdateUptime = null
        invalidatePairedInterval(countDisruption = true)
    }

    fun recordGpsPoint(
        latitude: Double,
        longitude: Double,
        speedKmh: Double,
        timestamp: Double,
        fixUptimeSec: Double = timestamp
    ) {
        if (!RideAnalyticsGeoMath.isValidCoordinate(latitude, longitude) || !timestamp.isFinite() || !fixUptimeSec.isFinite()) {
            invalidatePairedInterval(countDisruption = true)
            latestGpsSample = null
            return
        }
        val g = GpsSample(latitude, longitude, timestamp, fixUptimeSec, max(0.0, speedKmh))
        latestGpsSample = g

        val pOdoAnchor = pairedOdoAnchorKm
        val prevGps = lastPairedGpsSample
        if (pOdoAnchor == null || prevGps == null) {
            recordLeadingUnpairedGpsIfNeeded(g)
            lastSeenGpsFixKeyTime = max(lastSeenGpsFixKeyTime ?: g.fixKeyTime, g.fixKeyTime)
            return
        }
        val lastSeen = lastSeenGpsFixKeyTime
        if (lastSeen != null && g.fixKeyTime < lastSeen - 1e-6) return

        val dtGps = g.fixKeyTime - prevGps.fixKeyTime
        if (abs(dtGps) <= 1e-6) return
        if (dtGps > OdometerCalibrationConstants.MAX_VALID_GPS_STEP_DT_SEC) {
            invalidatePairedInterval(countDisruption = true)
            lastSeenGpsFixKeyTime = g.fixKeyTime
            return
        }
        val stepMeters = RideAnalyticsGeoMath.haversineMeters(prevGps.lat, prevGps.lon, g.lat, g.lon)
        val impliedSpeedKmh = (stepMeters / dtGps) * 3.6
        if (!stepMeters.isFinite() || impliedSpeedKmh > OdometerCalibrationConstants.MAX_PLAUSIBLE_GPS_SPEED_KMH) {
            invalidatePairedInterval(countDisruption = true)
            lastSeenGpsFixKeyTime = g.fixKeyTime
            return
        }

        if (!inActivePairedSegment) {
            inActivePairedSegment = true
            pairedSegmentCount += 1
        }
        pendingPairedDurationSec += dtGps
        val bothStationary = prevGps.speedKmh >= 0.0 &&
            g.speedKmh >= 0.0 &&
            prevGps.speedKmh < OdometerCalibrationConstants.STATIONARY_SPEED_THRESHOLD_KMH &&
            g.speedKmh < OdometerCalibrationConstants.STATIONARY_SPEED_THRESHOLD_KMH
        if (!(bothStationary && stepMeters < OdometerCalibrationConstants.STATIONARY_JITTER_MAX_METERS) &&
            stepMeters >= OdometerCalibrationConstants.MIN_MOVING_STEP_METERS
        ) {
            pendingPairedGpsDeltaKm += stepMeters / 1000.0
        }

        val staged = stagedPairedOdoClose
        if (staged != null) {
            if (odoAndGpsRightEndpointsAligned(g.fixUptimeSec, staged.odoUptime)) {
                val pairedOdoInc = staged.odoKm - pOdoAnchor
                if (pairedOdoInc >= 0.0 && pairedOdoInc < OdometerCalibrationConstants.MAX_VALID_ODO_STEP_JUMP_KM) {
                    pairedValidGpsKm += pendingPairedGpsDeltaKm
                    pairedValidDurationSec += pendingPairedDurationSec
                    pairedValidOdoKm += pairedOdoInc
                    pendingPairedGpsDeltaKm = 0.0
                    pendingPairedDurationSec = 0.0
                    pairedOdoAnchorKm = staged.odoKm
                    pairedOdoAnchorUptime = staged.odoUptime
                }
                stagedPairedOdoClose = null
            } else if (g.fixUptimeSec - staged.odoUptime > MAX_ODO_RIGHT_ENDPOINT_GPS_LAG_SEC + 1e-6) {
                stagedPairedOdoClose = null
            }
        }

        lastPairedGpsSample = g
        lastSeenGpsFixKeyTime = g.fixKeyTime
    }

    fun recordVehicleTripOdometer(
        rawOdoKm: Double,
        timestamp: Double,
        odoUpdateUptime: Double = timestamp
    ) {
        if (!rawOdoKm.isFinite() || rawOdoKm < 0.0 || !odoUpdateUptime.isFinite()) {
            lastVehicleOdoKm = null
            lastObservedOdoUpdateUptime = null
            invalidatePairedInterval(countDisruption = true)
            return
        }
        // P2-03: Reject cached odometer packets stamped strictly before the current session started.
        val minSessionUptime = sessionStartUptimeSec
        if (minSessionUptime != null && minSessionUptime.isFinite() && odoUpdateUptime < minSessionUptime - 1e-6) {
            return
        }
        val prevUpd = lastObservedOdoUpdateUptime
        val isRealNewOdoPacket = prevUpd == null || odoUpdateUptime > prevUpd + 1e-6

        val prevRaw = lastVehicleOdoKm
        if (prevRaw == null) {
            lastVehicleOdoKm = rawOdoKm
            lastObservedOdoUpdateUptime = odoUpdateUptime
            val g = latestGpsSample
            if (isRealNewOdoPacket && g != null && (odoUpdateUptime - g.fixUptimeSec) <= OdometerCalibrationConstants.MAX_VALID_GPS_STEP_DT_SEC) {
                establishPairedAnchor(rawOdoKm, odoUpdateUptime, g)
            }
            return
        }

        if (!isRealNewOdoPacket) return

        val d = rawOdoKm - prevRaw
        var odoDisrupted = false
        if (d > 0.0 && d < OdometerCalibrationConstants.MAX_VALID_ODO_STEP_JUMP_KM) {
            rawVehicleOdoKm += d
        } else if (d < 0.0 || d >= OdometerCalibrationConstants.MAX_VALID_ODO_STEP_JUMP_KM) {
            resetOrJumpCount += 1
            odoDisrupted = true
        }
        lastVehicleOdoKm = rawOdoKm
        lastObservedOdoUpdateUptime = odoUpdateUptime

        if (odoDisrupted) {
            invalidatePairedInterval(countDisruption = true)
            val g = latestGpsSample
            if (g != null && (odoUpdateUptime - g.fixUptimeSec) <= OdometerCalibrationConstants.MAX_VALID_GPS_STEP_DT_SEC) {
                establishPairedAnchor(rawOdoKm, odoUpdateUptime, g)
            }
            return
        }

        val pOdoAnchor = pairedOdoAnchorKm
        val prevGps = lastPairedGpsSample
        if (pOdoAnchor == null || prevGps == null) {
            val g = latestGpsSample
            if (g != null && (odoUpdateUptime - g.fixUptimeSec) <= OdometerCalibrationConstants.MAX_VALID_GPS_STEP_DT_SEC) {
                establishPairedAnchor(rawOdoKm, odoUpdateUptime, g)
            }
            return
        }

        val pairedOdoInc = rawOdoKm - pOdoAnchor
        if (pairedOdoInc >= 0.0 && pairedOdoInc < OdometerCalibrationConstants.MAX_VALID_ODO_STEP_JUMP_KM) {
            if (pendingPairedDurationSec > 0.0 && odoAndGpsRightEndpointsAligned(prevGps.fixUptimeSec, odoUpdateUptime)) {
                if (!inActivePairedSegment) {
                    inActivePairedSegment = true
                    pairedSegmentCount += 1
                }
                pairedValidGpsKm += pendingPairedGpsDeltaKm
                pairedValidDurationSec += pendingPairedDurationSec
                pairedValidOdoKm += pairedOdoInc
                pendingPairedGpsDeltaKm = 0.0
                pendingPairedDurationSec = 0.0
                pairedOdoAnchorKm = rawOdoKm
                pairedOdoAnchorUptime = odoUpdateUptime
                stagedPairedOdoClose = null
            } else if (canStageOdoRightEndpoint(prevGps.fixUptimeSec, odoUpdateUptime)) {
                stagedPairedOdoClose = StagedOdoClose(rawOdoKm, odoUpdateUptime)
            } else {
                stagedPairedOdoClose = null
            }
        } else {
            invalidatePairedInterval(countDisruption = true)
        }
    }

    fun makeSnapshot(): RideTripOdometerSnapshot? {
        if (rawVehicleOdoKm <= 0.0 && resetOrJumpCount == 0 && bleDisconnectCount == 0) {
            return null
        }
        val unclosedOdoDeltaKm = run {
            val lastOdo = lastVehicleOdoKm
            val anchorOdo = pairedOdoAnchorKm
            if (lastOdo != null && anchorOdo != null) max(0.0, lastOdo - anchorOdo) else 0.0
        }
        val hasUnclosedTail = pendingPairedDurationSec >= 3.0 ||
            pendingPairedGpsDeltaKm >= 0.03 ||
            unclosedOdoDeltaKm > 1e-6

        return RideTripOdometerSnapshot(
            rawVehicleOdoKm = if (rawVehicleOdoKm > 0.0) rawVehicleOdoKm else null,
            appliedMultiplier = lockedAppliedMultiplier,
            followHallMultiplierAtArchive = followHallMultiplier,
            pairedValidOdoKm = if (pairedValidOdoKm > 0.0) pairedValidOdoKm else null,
            pairedValidGpsKm = if (pairedValidGpsKm > 0.0) pairedValidGpsKm else null,
            pairedValidDurationSec = if (pairedValidDurationSec > 0.0) pairedValidDurationSec else null,
            pairedSegmentCount = if (pairedSegmentCount > 0) pairedSegmentCount else null,
            midTripMultiplierChanged = midTripMultiplierChanged,
            resetOrJumpCount = resetOrJumpCount,
            bleDisconnectCount = bleDisconnectCount,
            hasLeadingUnpairedInterval = hadLeadingUnpairedInterval,
            hasUnclosedTailInterval = hasUnclosedTail,
            pairedIntervalDisruptionCount = pairedDisruptionCount,
            unclosedTailGpsKm = if (pendingPairedGpsDeltaKm > 0.0) pendingPairedGpsDeltaKm else null,
            unclosedTailDurationSec = if (pendingPairedDurationSec > 0.0) pendingPairedDurationSec else null
        )
    }

    private fun invalidatePairedInterval(countDisruption: Boolean) {
        if (countDisruption && (inActivePairedSegment || pairedOdoAnchorKm != null || lastPairedGpsSample != null)) {
            pairedDisruptionCount += 1
        }
        pairedOdoAnchorKm = null
        pairedOdoAnchorUptime = null
        lastPairedGpsSample = null
        stagedPairedOdoClose = null
        pendingPairedGpsDeltaKm = 0.0
        pendingPairedDurationSec = 0.0
        inActivePairedSegment = false
    }

    private fun recordLeadingUnpairedGpsIfNeeded(g: GpsSample) {
        if (hasEverAnchoredPairedInterval) return
        val prev = leadingGpsAnchor
        if (prev != null) {
            val dt = g.fixKeyTime - prev.fixKeyTime
            if (dt > 0.0 && dt <= OdometerCalibrationConstants.MAX_VALID_GPS_STEP_DT_SEC) {
                val m = RideAnalyticsGeoMath.haversineMeters(prev.lat, prev.lon, g.lat, g.lon)
                if (m.isFinite() && (m / dt) * 3.6 <= OdometerCalibrationConstants.MAX_PLAUSIBLE_GPS_SPEED_KMH) {
                    leadingUnpairedDurationSec += dt
                    if (m >= OdometerCalibrationConstants.MIN_MOVING_STEP_METERS) {
                        leadingUnpairedGpsKm += m / 1000.0
                    }
                    if (leadingUnpairedDurationSec >= 3.0 || leadingUnpairedGpsKm >= 0.03) {
                        hadLeadingUnpairedInterval = true
                    }
                }
            }
        }
        leadingGpsAnchor = LeadingGpsAnchor(g.lat, g.lon, g.fixKeyTime)
    }

    private fun establishPairedAnchor(rawOdo: Double, odoUpdateUptime: Double, gps: GpsSample) {
        if (!hasEverAnchoredPairedInterval) {
            if (rawVehicleOdoKm > 1e-6 || leadingUnpairedDurationSec >= 3.0 || leadingUnpairedGpsKm >= 0.03) {
                hadLeadingUnpairedInterval = true
            }
            hasEverAnchoredPairedInterval = true
        }
        pairedOdoAnchorKm = rawOdo
        pairedOdoAnchorUptime = odoUpdateUptime
        lastPairedGpsSample = gps
        stagedPairedOdoClose = null
        lastSeenGpsFixKeyTime = max(lastSeenGpsFixKeyTime ?: gps.fixKeyTime, gps.fixKeyTime)
        pendingPairedGpsDeltaKm = 0.0
        pendingPairedDurationSec = 0.0
        inActivePairedSegment = false
    }

    private fun odoAndGpsRightEndpointsAligned(gpsFixUptimeSec: Double, odoUpdateUptime: Double): Boolean {
        return abs(odoUpdateUptime - gpsFixUptimeSec) <= MAX_ODO_RIGHT_ENDPOINT_GPS_LAG_SEC + 1e-6
    }

    private fun canStageOdoRightEndpoint(gpsFixUptimeSec: Double, odoUpdateUptime: Double): Boolean {
        return odoUpdateUptime >= gpsFixUptimeSec - MAX_ODO_RIGHT_ENDPOINT_GPS_LAG_SEC - 1e-6
    }

    companion object {
        const val MAX_ODO_RIGHT_ENDPOINT_GPS_LAG_SEC: Double = 1.2
    }
}

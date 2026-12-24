// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/**
 * Active altitude measurement source used for elevation denoising and hysteresis selection.
 * 1:1 parity with iOS `RideAltitudeSource`.
 */
enum class RideAltitudeSource(val rawValue: String) {
    UNKNOWN("unknown"),
    GPS("gps"),
    BAROMETRIC("barometric");

    companion object {
        fun fromRaw(raw: String?): RideAltitudeSource =
            entries.firstOrNull { it.rawValue == raw } ?: UNKNOWN
    }
}

/** Output snapshot produced by [AltitudeFusionFilter]. */
data class AltitudeFilterOutput(
    val altitudeMeters: Double,
    val isValid: Boolean,
    val source: RideAltitudeSource
) {
    companion object {
        val INVALID = AltitudeFilterOutput(
            altitudeMeters = 0.0,
            isValid = false,
            source = RideAltitudeSource.UNKNOWN
        )
    }
}

/**
 * Pure, deterministic barometric + GPS altitude denoiser shared between
 * `AndroidLocationMotionProvider` and unit tests in `:core`.
 *
 * - Filters out invalid or noisy GPS altitude (`verticalAccuracy < 0 || verticalAccuracy > 20.0`).
 * - Applies a 5-point sliding median + exponential low-pass filter on valid GPS altitude samples.
 * - When barometric relative altitude is available, anchors to the first valid GPS altitude and
 *   adds smoothed relative barometric delta.
 * - Rebuilds filter state cleanly across GPS dropout / fix recovery and source switches.
 */
class AltitudeFusionFilter(
    maxVerticalAccuracyMeters: Double = DEFAULT_MAX_VERTICAL_ACCURACY_METERS,
    medianWindowSize: Int = DEFAULT_MEDIAN_WINDOW_SIZE,
    gpsLowPassAlpha: Double = DEFAULT_GPS_LOW_PASS_ALPHA,
    baroLowPassAlpha: Double = DEFAULT_BARO_LOW_PASS_ALPHA,
    baroStaleTimeoutSec: Double = DEFAULT_BARO_STALE_TIMEOUT_SEC,
    fixGapResetSec: Double = DEFAULT_FIX_GAP_RESET_SEC
) {
    companion object {
        const val DEFAULT_MAX_VERTICAL_ACCURACY_METERS: Double = 20.0
        const val DEFAULT_MEDIAN_WINDOW_SIZE: Int = 5
        const val DEFAULT_GPS_LOW_PASS_ALPHA: Double = 0.25
        const val DEFAULT_BARO_LOW_PASS_ALPHA: Double = 0.35
        const val DEFAULT_BARO_STALE_TIMEOUT_SEC: Double = 5.0
        const val DEFAULT_FIX_GAP_RESET_SEC: Double = 5.0
    }

    val maxVerticalAccuracyMeters: Double = max(1.0, maxVerticalAccuracyMeters)
    val medianWindowSize: Int = max(1, medianWindowSize)
    val gpsLowPassAlpha: Double = min(1.0, max(0.05, gpsLowPassAlpha))
    val baroLowPassAlpha: Double = min(1.0, max(0.05, baroLowPassAlpha))
    val baroStaleTimeoutSec: Double = max(1.0, baroStaleTimeoutSec)
    val fixGapResetSec: Double = max(1.0, fixGapResetSec)

    private val gpsMedianWindow = ArrayList<Double>(this.medianWindowSize + 1)
    private var smoothedGPSAltitude: Double? = null
    private var lastValidGPSTimestamp: Double? = null

    private var baroEnabled: Boolean = false
    private var smoothedBaroRelative: Double? = null
    private var lastBaroTimestamp: Double? = null
    private var baroBaseGPSAltitude: Double? = null
    private var baroBaseRelativeAltitude: Double? = null

    var currentOutput: AltitudeFilterOutput = AltitudeFilterOutput.INVALID
        private set

    fun reset() {
        gpsMedianWindow.clear()
        smoothedGPSAltitude = null
        lastValidGPSTimestamp = null
        baroEnabled = false
        smoothedBaroRelative = null
        lastBaroTimestamp = null
        baroBaseGPSAltitude = null
        baroBaseRelativeAltitude = null
        currentOutput = AltitudeFilterOutput.INVALID
    }

    /**
     * Marks the GPS fix as lost/invalid. If barometric altimeter is anchored and fresh, keeps baro active;
     * otherwise marks altitude invalid so downstream accumulators break and rebuild anchor on recovery.
     */
    fun markGPSInvalid(atTimestamp: Double): AltitudeFilterOutput {
        gpsMedianWindow.clear()
        smoothedGPSAltitude = null
        lastValidGPSTimestamp = null

        val baseGPS = baroBaseGPSAltitude
        val baseRel = baroBaseRelativeAltitude
        val curRel = smoothedBaroRelative
        if (isBaroFresh(atTimestamp) && baseGPS != null && baseRel != null && curRel != null) {
            currentOutput = AltitudeFilterOutput(
                altitudeMeters = baseGPS + (curRel - baseRel),
                isValid = true,
                source = RideAltitudeSource.BAROMETRIC
            )
            return currentOutput
        }

        currentOutput = AltitudeFilterOutput.INVALID
        return currentOutput
    }

    /**
     * Marks barometric altimeter as stopped/unavailable.
     * Transitions cleanly back to GPS if a recent smoothed GPS altitude is available.
     */
    fun markBarometerUnavailable(atTimestamp: Double): AltitudeFilterOutput {
        baroEnabled = false
        smoothedBaroRelative = null
        lastBaroTimestamp = null
        baroBaseGPSAltitude = null
        baroBaseRelativeAltitude = null

        val gpsAlt = smoothedGPSAltitude
        val gpsTs = lastValidGPSTimestamp
        currentOutput = if (gpsAlt != null && gpsTs != null && (atTimestamp - gpsTs) <= fixGapResetSec) {
            AltitudeFilterOutput(
                altitudeMeters = gpsAlt,
                isValid = true,
                source = RideAltitudeSource.GPS
            )
        } else {
            AltitudeFilterOutput.INVALID
        }
        return currentOutput
    }

    /** Ingests a relative barometric altitude sample (in meters). */
    fun ingestBarometer(
        relativeAltitudeMeters: Double,
        timestamp: Double
    ): AltitudeFilterOutput {
        if (!relativeAltitudeMeters.isFinite() || !timestamp.isFinite()) {
            return currentOutput
        }
        baroEnabled = true
        lastBaroTimestamp = timestamp

        val prev = smoothedBaroRelative
        val smoothed = if (prev != null) {
            prev + baroLowPassAlpha * (relativeAltitudeMeters - prev)
        } else {
            relativeAltitudeMeters
        }
        smoothedBaroRelative = smoothed

        // Anchor to first valid GPS altitude if available and not yet anchored.
        val gpsAlt = smoothedGPSAltitude
        if (baroBaseGPSAltitude == null && gpsAlt != null) {
            baroBaseGPSAltitude = gpsAlt
            baroBaseRelativeAltitude = smoothed
        }

        val baseGPS = baroBaseGPSAltitude
        val baseRel = baroBaseRelativeAltitude
        if (baseGPS != null && baseRel != null) {
            currentOutput = AltitudeFilterOutput(
                altitudeMeters = baseGPS + (smoothed - baseRel),
                isValid = true,
                source = RideAltitudeSource.BAROMETRIC
            )
        }
        return currentOutput
    }

    /** Ingests a raw GPS altitude reading with its `verticalAccuracyMeters`. */
    fun ingestGPS(
        altitudeMeters: Double,
        verticalAccuracyMeters: Double,
        timestamp: Double
    ): AltitudeFilterOutput {
        if (!timestamp.isFinite()) return currentOutput

        val gpsValid = altitudeMeters.isFinite() &&
            altitudeMeters > -500.0 &&
            altitudeMeters < 9000.0 &&
            verticalAccuracyMeters.isFinite() &&
            verticalAccuracyMeters >= 0.0 &&
            verticalAccuracyMeters <= maxVerticalAccuracyMeters

        if (!gpsValid) {
            // Do not pollute GPS median window with bad verticalAccuracy samples.
            val baseGPS = baroBaseGPSAltitude
            val baseRel = baroBaseRelativeAltitude
            val curRel = smoothedBaroRelative
            if (isBaroFresh(timestamp) && baseGPS != null && baseRel != null && curRel != null) {
                currentOutput = AltitudeFilterOutput(
                    altitudeMeters = baseGPS + (curRel - baseRel),
                    isValid = true,
                    source = RideAltitudeSource.BAROMETRIC
                )
            } else {
                val lastTs = lastValidGPSTimestamp
                val prevGPS = smoothedGPSAltitude
                if (lastTs != null && (timestamp - lastTs) <= fixGapResetSec && prevGPS != null) {
                    currentOutput = AltitudeFilterOutput(
                        altitudeMeters = prevGPS,
                        isValid = true,
                        source = RideAltitudeSource.GPS
                    )
                } else {
                    gpsMedianWindow.clear()
                    smoothedGPSAltitude = null
                    currentOutput = AltitudeFilterOutput.INVALID
                }
            }
            return currentOutput
        }

        // Rebuild GPS smoothing window after a fix gap / dropout recovery.
        val lastTs = lastValidGPSTimestamp
        if (lastTs != null && (timestamp - lastTs) > fixGapResetSec) {
            gpsMedianWindow.clear()
            smoothedGPSAltitude = null
        }
        lastValidGPSTimestamp = timestamp

        gpsMedianWindow.add(altitudeMeters)
        while (gpsMedianWindow.size > medianWindowSize) {
            gpsMedianWindow.removeAt(0)
        }
        val median = computeMedian(gpsMedianWindow)
        val prev = smoothedGPSAltitude
        val smoothed = if (prev != null) {
            prev + gpsLowPassAlpha * (median - prev)
        } else {
            median
        }
        smoothedGPSAltitude = smoothed

        // If barometric altimeter is active & fresh, prefer baro anchored to first valid GPS altitude.
        val curRel = smoothedBaroRelative
        if (isBaroFresh(timestamp) && curRel != null) {
            if (baroBaseGPSAltitude == null) {
                baroBaseGPSAltitude = smoothed
                baroBaseRelativeAltitude = curRel
            }
            val baseGPS = baroBaseGPSAltitude
            val baseRel = baroBaseRelativeAltitude
            if (baseGPS != null && baseRel != null) {
                currentOutput = AltitudeFilterOutput(
                    altitudeMeters = baseGPS + (curRel - baseRel),
                    isValid = true,
                    source = RideAltitudeSource.BAROMETRIC
                )
                return currentOutput
            }
        }

        // Pure GPS fallback.
        currentOutput = AltitudeFilterOutput(
            altitudeMeters = smoothed,
            isValid = true,
            source = RideAltitudeSource.GPS
        )
        return currentOutput
    }

    private fun isBaroFresh(atTimestamp: Double): Boolean {
        val lastBaro = lastBaroTimestamp ?: return false
        if (!baroEnabled) return false
        val age = atTimestamp - lastBaro
        return age >= -1.0 && age <= baroStaleTimeoutSec
    }

    private fun computeMedian(values: List<Double>): Double {
        if (values.isEmpty()) return 0.0
        val sorted = values.sorted()
        val count = sorted.size
        return if (count % 2 == 1) {
            sorted[count / 2]
        } else {
            0.5 * (sorted[count / 2 - 1] + sorted[count / 2])
        }
    }
}

/** Return type for [RideElevationAccumulator.ingest]. */
data class ElevationStepDelta(
    val gainDelta: Double,
    val lossDelta: Double
) {
    companion object {
        val ZERO = ElevationStepDelta(0.0, 0.0)
    }
}

/**
 * Unified elevation gain/loss accumulator shared by BOTH live recording (`CustomRideSessionHub`),
 * historical split analytics (`RideSplitAnalyzer`), and GPX import (`TripArchiveTransfer`).
 *
 * 1:1 parity with iOS `RideElevationAccumulator`:
 * - Unified single global hysteresis deadband: `3.0m` ([DEFAULT_ELEVATION_HYSTERESIS_METERS])
 * - Low-speed freeze (`< 2.0 km/h`) and stop-recovery anchor rebuild
 * - Source-switch (`BAROMETRIC <-> GPS`) and fix-recovery (invalid altitude / time gap) anchor rebuild
 * - Invalid altitude (`null`, non-finite, or `0.0` Schema v2 sentinel when `treatZeroAsInvalid == true`)
 *   never contributes and breaks the active anchor.
 */
class RideElevationAccumulator(
    barometricHysteresisMeters: Double = DEFAULT_BAROMETRIC_HYSTERESIS_METERS,
    gpsHysteresisMeters: Double = DEFAULT_GPS_HYSTERESIS_METERS,
    hysteresisOverrideMeters: Double? = null,
    minMovingSpeedKmh: Double = DEFAULT_MIN_MOVING_SPEED_KMH,
    maxContinuousGapSec: Double = DEFAULT_MAX_CONTINUOUS_GAP_SEC
) {
    companion object {
        const val DEFAULT_ELEVATION_HYSTERESIS_METERS: Double = 3.0
        const val DEFAULT_BAROMETRIC_HYSTERESIS_METERS: Double = DEFAULT_ELEVATION_HYSTERESIS_METERS
        const val DEFAULT_GPS_HYSTERESIS_METERS: Double = DEFAULT_ELEVATION_HYSTERESIS_METERS
        const val DEFAULT_MIN_MOVING_SPEED_KMH: Double = 2.0
        const val DEFAULT_MAX_CONTINUOUS_GAP_SEC: Double = 5.0

        fun isValidAltitude(altitudeMeters: Double, treatZeroAsInvalid: Boolean = true): Boolean {
            if (!altitudeMeters.isFinite() || altitudeMeters <= -500.0 || altitudeMeters >= 9000.0) {
                return false
            }
            if (treatZeroAsInvalid && abs(altitudeMeters) <= 0.01) {
                return false
            }
            return true
        }
    }

    val barometricHysteresisMeters: Double = max(
        0.0,
        if (barometricHysteresisMeters.isFinite()) barometricHysteresisMeters else DEFAULT_BAROMETRIC_HYSTERESIS_METERS
    )
    val gpsHysteresisMeters: Double = max(
        0.0,
        if (gpsHysteresisMeters.isFinite()) gpsHysteresisMeters else DEFAULT_GPS_HYSTERESIS_METERS
    )
    val hysteresisOverrideMeters: Double? = hysteresisOverrideMeters
        ?.takeIf { it.isFinite() }
        ?.let { max(0.0, it) }
    val minMovingSpeedKmh: Double = max(
        0.0,
        if (minMovingSpeedKmh.isFinite()) minMovingSpeedKmh else DEFAULT_MIN_MOVING_SPEED_KMH
    )
    val maxContinuousGapSec: Double = max(
        0.5,
        if (maxContinuousGapSec.isFinite()) maxContinuousGapSec else DEFAULT_MAX_CONTINUOUS_GAP_SEC
    )

    var gainMeters: Double = 0.0
        private set
    var lossMeters: Double = 0.0
        private set
    var validSampleCount: Int = 0
        private set
    var anchorAltitudeMeters: Double? = null
        private set

    private var lastSource: RideAltitudeSource? = null
    private var wasStationary: Boolean = false
    private var lastValidTimestamp: Double? = null

    fun reset() {
        gainMeters = 0.0
        lossMeters = 0.0
        validSampleCount = 0
        anchorAltitudeMeters = null
        lastSource = null
        wasStationary = false
        lastValidTimestamp = null
    }

    /** Explicitly breaks continuity (e.g., non-adjacent track interval or GPS dropout / trkseg boundary). */
    fun breakContinuity() {
        anchorAltitudeMeters = null
        lastValidTimestamp = null
    }

    /** Ingests one altitude observation and returns any newly committed `(gainDelta, lossDelta)` in meters. */
    fun ingest(
        altitudeMeters: Double?,
        source: RideAltitudeSource = RideAltitudeSource.GPS,
        speedKmh: Double?,
        timestamp: Double? = null,
        treatZeroAsInvalid: Boolean = true
    ): ElevationStepDelta {
        if (altitudeMeters == null || !isValidAltitude(altitudeMeters, treatZeroAsInvalid = treatZeroAsInvalid)) {
            // Invalid altitude breaks continuity so subsequent fix recovery rebuilds anchor cleanly.
            anchorAltitudeMeters = null
            lastValidTimestamp = null
            return ElevationStepDelta.ZERO
        }

        val hasValidSpeed = speedKmh != null && speedKmh.isFinite() && speedKmh >= 0.0
        val isStationary = hasValidSpeed && speedKmh!! < minMovingSpeedKmh

        // Check time gap break before touching anchor.
        val prevTs = lastValidTimestamp
        if (timestamp != null && timestamp.isFinite() && prevTs != null) {
            val dt = timestamp - prevTs
            if (dt > maxContinuousGapSec || dt < 0.0) {
                anchorAltitudeMeters = altitudeMeters
                lastSource = source
                lastValidTimestamp = timestamp
                wasStationary = isStationary
                validSampleCount += 1
                return ElevationStepDelta.ZERO
            }
        }

        // Source switch (barometric <-> gps) rebuilds anchor so inter-sensor offset never registers as climb/descent.
        val prevSource = lastSource
        if (prevSource != null && prevSource != source) {
            anchorAltitudeMeters = altitudeMeters
            lastSource = source
            if (timestamp != null && timestamp.isFinite()) lastValidTimestamp = timestamp
            wasStationary = isStationary
            validSampleCount += 1
            return ElevationStepDelta.ZERO
        }

        // Low-speed stationary freeze (< 2.0 km/h): never accumulate climb/descent while stopped.
        if (isStationary) {
            wasStationary = true
            if (anchorAltitudeMeters == null) {
                anchorAltitudeMeters = altitudeMeters
            }
            lastSource = source
            if (timestamp != null && timestamp.isFinite()) lastValidTimestamp = timestamp
            validSampleCount += 1
            return ElevationStepDelta.ZERO
        }

        // Stop recovery: rebuild anchor when resuming movement from stationary state so stationary drift is discarded.
        if (wasStationary) {
            wasStationary = false
            anchorAltitudeMeters = altitudeMeters
            lastSource = source
            if (timestamp != null && timestamp.isFinite()) lastValidTimestamp = timestamp
            validSampleCount += 1
            return ElevationStepDelta.ZERO
        }

        lastSource = source
        if (timestamp != null && timestamp.isFinite()) lastValidTimestamp = timestamp
        validSampleCount += 1

        val anchor = anchorAltitudeMeters
        if (anchor == null) {
            anchorAltitudeMeters = altitudeMeters
            return ElevationStepDelta.ZERO
        }

        val threshold = hysteresisOverrideMeters
            ?: if (source == RideAltitudeSource.BAROMETRIC) barometricHysteresisMeters else gpsHysteresisMeters

        val delta = altitudeMeters - anchor
        if (delta >= threshold) {
            gainMeters += delta
            anchorAltitudeMeters = altitudeMeters
            return ElevationStepDelta(delta, 0.0)
        } else if (delta <= -threshold) {
            val loss = abs(delta)
            lossMeters += loss
            anchorAltitudeMeters = altitudeMeters
            return ElevationStepDelta(0.0, loss)
        }
        return ElevationStepDelta.ZERO
    }
}

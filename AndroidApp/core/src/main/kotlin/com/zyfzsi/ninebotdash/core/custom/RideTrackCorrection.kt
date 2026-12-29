// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import kotlin.math.abs
import kotlin.math.max

/** Display only. Reconstructed positions must not feed recording, analytics or export. */
object RideTrackCorrection {
    fun displayPoints(
        points: List<RideAnalyticsTrackPoint>,
        segmentStartIndices: Set<Int> = emptySet()
    ): List<RideAnalyticsTrackPoint> = corrected(points, segmentStartIndices, separateRuns = false)

    // Playback and map polylines split at time and edit boundaries; preserve valid segment-start coordinates.
    internal fun corrected(
        points: List<RideAnalyticsTrackPoint>, breaks: Set<Int>, separateRuns: Boolean
    ): List<RideAnalyticsTrackPoint> {
        var output: MutableList<RideAnalyticsTrackPoint>? = null
        fun replace(i: Int, latitude: Double = 0.0, longitude: Double = 0.0) {
            val result = output ?: points.toMutableList().also { output = it }
            result[i] = points[i].copy(latitude = latitude, longitude = longitude, horizontalAccuracyMeters = null)
        }
        var anchor = -1
        var recovery = -1
        var runStart = 0
        var freezeOrigin = -1
        var freezeExpected = 0.0
        val maxGap = RideAnalyticsThresholds.DEFAULT.maxContinuousGapSec

        // Only bridge short, straight gaps with speed evidence and a confirmed endpoint.
        fun bridge(end: Int, allowInitialCourse: Boolean = false): Boolean {
            val current = output ?: points
            val a = current[anchor]
            val b = points[end]
            val dt = b.timestamp - a.timestamp
            if (dt > 4 || abs(b.longitude - a.longitude) >= 180) return false
            val displacement = distance(a, b)
            if (displacement < 4 || displacement > dt * 160 / 3.6) return false
            if (anchor > runStart) {
                val before = current[anchor - 1]
                val baseline = distance(before, a)
                val span = distance(before, b)
                if (baseline < 4 || span * span < baseline * baseline + displacement * displacement +
                    1.8 * baseline * displacement) return false
            } else if (!allowInitialCourse) return false
            var total = 0.0
            for (j in anchor + 1..end) {
                val prev = points[j - 1]
                val next = points[j]
                if (prev.speedKmh !in 5.0..160.0 || next.speedKmh !in 5.0..160.0) return false
                total += travel(prev, next)
            }
            if (abs(displacement - total) > max(3.0, total * 0.25)) return false
            var travelled = 0.0
            for (j in anchor + 1 until end) {
                travelled += travel(points[j - 1], points[j])
                val fraction = travelled / total
                replace(j, a.latitude + (b.latitude - a.latitude) * fraction,
                    a.longitude + (b.longitude - a.longitude) * fraction)
            }
            return true
        }

        for (i in points.indices) {
            val p = points[i]
            if (!p.hasValidCoordinate || !p.timestamp.isFinite()) {
                anchor = -1
                recovery = -1
                freezeOrigin = -1
                freezeExpected = 0.0
                if (p.hasValidCoordinate) replace(i)
                continue
            }
            if (anchor < 0) {
                anchor = i
                runStart = i
                freezeOrigin = i
                freezeExpected = 0.0
                continue
            }
            val prev = points[i - 1]
            val dt = p.timestamp - prev.timestamp
            if (dt <= 0 || dt > maxGap || i in breaks) {
                recovery = -1
                runStart = i
                anchor = i
                freezeOrigin = i
                freezeExpected = 0.0
                continue
            }
            val a = (output ?: points)[anchor]
            if (recovery < 0) {
                if (prev.hasValidSpeed && p.hasValidSpeed && max(prev.speedKmh, p.speedKmh) < 1.5) {
                    if (p.latitude != a.latitude || p.longitude != a.longitude) replace(i, a.latitude, a.longitude)
                    anchor = i
                    freezeOrigin = i
                    freezeExpected = 0.0
                    continue
                }
                val step = distance(a, p)
                if (plausible(a, p, step)) {
                    var cumulativeFreeze = false
                    if (a.hasValidSpeed && p.hasValidSpeed) {
                        val originIdx = if (freezeOrigin >= 0) freezeOrigin else anchor
                        val origin = (output ?: points)[originIdx]
                        val stepExpected = travel(a, p)
                        val netDist = distance(origin, p)
                        val nextExpected = freezeExpected + stepExpected
                        if (nextExpected > 0.0 && netDist < max(1.0, nextExpected * 0.18)) {
                            freezeExpected = nextExpected
                            val freezeDt = p.timestamp - origin.timestamp
                            val avgSpeedKmh = if (freezeDt > 0.0) (freezeExpected / freezeDt * 3.6) else max(a.speedKmh, p.speedKmh)
                            val noise = max(origin.horizontalAccuracyMeters ?: 12.0, p.horizontalAccuracyMeters ?: 12.0).coerceIn(6.0, 15.0)
                            val minExpected = if (avgSpeedKmh >= 8.0) 3.0 else max(8.0, noise)
                            if (freezeExpected >= minExpected && netDist < freezeExpected * 0.18) {
                                cumulativeFreeze = true
                            }
                        } else {
                            freezeOrigin = i
                            freezeExpected = 0.0
                        }
                    } else {
                        freezeOrigin = i
                        freezeExpected = 0.0
                    }
                    if (!cumulativeFreeze) {
                        anchor = i
                        continue
                    }
                }
                // A frozen fix followed by a double step can still form a credible pair.
                if (i < points.lastIndex && i + 1 !in breaks && a.hasValidSpeed && p.hasValidSpeed &&
                    travel(a, p) >= 3 && step < travel(a, p) * 0.18) {
                    val next = points[i + 1]
                    if (next.hasValidCoordinate && next.timestamp > p.timestamp && bridge(i + 1, true)) {
                        anchor = i
                        freezeOrigin = i
                        freezeExpected = 0.0
                        continue
                    }
                }
            }
            // Wait for two consistent steps before accepting a new cluster.
            replace(i)
            if (recovery < 0 || !plausible(prev, p, distance(prev, p))) {
                recovery = i
                continue
            }
            if (i - recovery < 2) continue
            val first = if (recovery == anchor + 1) recovery + 1 else recovery
            if (!bridge(first)) runStart = first
            val result = checkNotNull(output)
            for (j in first..i) result[j] = points[j]
            recovery = -1
            anchor = i
            freezeOrigin = i
            freezeExpected = 0.0
        }
        return output ?: points
    }

    private fun distance(a: RideAnalyticsTrackPoint, b: RideAnalyticsTrackPoint) =
        RideAnalyticsGeoMath.haversineMeters(a.latitude, a.longitude, b.latitude, b.longitude)

    private fun travel(a: RideAnalyticsTrackPoint, b: RideAnalyticsTrackPoint) =
        (a.speedKmh + b.speedKmh) * (b.timestamp - a.timestamp) / 7.2

    private fun plausible(a: RideAnalyticsTrackPoint, b: RideAnalyticsTrackPoint, step: Double): Boolean {
        if (step > (b.timestamp - a.timestamp) * 160 / 3.6) return false
        if (!a.hasValidSpeed || !b.hasValidSpeed) return true
        val expected = travel(a, b)
        if (expected >= 3 && step < expected * 0.18) return false
        val noise = max(a.horizontalAccuracyMeters ?: 12.0, b.horizontalAccuracyMeters ?: 12.0).coerceIn(6.0, 15.0)
        return step <= expected * 1.5 + noise
    }
}

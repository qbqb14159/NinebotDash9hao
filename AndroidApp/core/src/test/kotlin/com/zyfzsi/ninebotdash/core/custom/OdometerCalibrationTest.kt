// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import com.zyfzsi.ninebotdash.core.hottheme.MiniJson
import java.io.File
import kotlin.math.abs
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class OdometerCalibrationTest {

    private fun resolveVectorFile(filename: String): File {
        val candidates = listOf(
            File("../../Custom/test_vectors/$filename"),
            File("../Custom/test_vectors/$filename"),
            File("Custom/test_vectors/$filename")
        )
        return candidates.firstOrNull { it.exists() }
            ?: error("Cannot locate shared golden vector $filename from cwd=${File(".").absolutePath}")
    }

    @Test
    fun goldenVectors_all9ScenariosPassWithinTolerance() {
        val file = resolveVectorFile("odometer_calibration_vectors.json")
        val root = MiniJson.parseObject(file.readText(Charsets.UTF_8))
        val tol = (root["tolerance"] as? Number)?.toDouble() ?: 1e-3
        @Suppress("UNCHECKED_CAST")
        val scenarios = root["scenarios"] as List<Map<String, Any?>>
        assertEquals(9, scenarios.size, "Expected 9 odometer calibration golden scenarios")

        for (sc in scenarios) {
            val name = sc["name"] as String
            val currentMult = (sc["currentEffectiveMultiplier"] as Number).toDouble()
            val recordedSummaryKm = (sc["recordedSummaryKm"] as Number).toDouble()
            val tripDurationOverride = (sc["tripDurationSec"] as? Number)?.toDouble()

            @Suppress("UNCHECKED_CAST")
            val snapMap = sc["snapshot"] as? Map<String, Any?>
            val snapshot = snapMap?.let { RideTripOdometerSnapshot.fromJsonMap(it) }

            @Suppress("UNCHECKED_CAST")
            val trackMap = sc["gpsTrack"] as Map<String, Any?>
            val startLat = (trackMap["startLat"] as Number).toDouble()
            val startLon = (trackMap["startLon"] as Number).toDouble()
            val stepLatDeg = (trackMap["stepLatDeg"] as Number).toDouble()
            val pointCount = (trackMap["pointCount"] as Number).toInt()
            val dtSec = (trackMap["dtSec"] as Number).toDouble()
            val speedKmh = (trackMap["speedKmh"] as Number).toDouble()

            val baseTs = 1_700_000_000.0
            val pts = ArrayList<RideAnalyticsTrackPoint>(pointCount)
            for (i in 0 until pointCount) {
                pts.add(
                    RideAnalyticsTrackPoint(
                        timestamp = baseTs + i * dtSec,
                        latitude = startLat + i * stepLatDeg,
                        longitude = startLon,
                        altitudeMeters = 10.0,
                        speedKmh = speedKmh
                    )
                )
            }
            val trackSpan = (pointCount - 1) * dtSec
            val durSec = tripDurationOverride ?: trackSpan
            val trip = RideAnalyticsTrip(
                summary = RideAnalyticsSummary(
                    id = "vec-$name",
                    startedAt = baseTs,
                    endedAt = baseTs + durSec,
                    durationSec = durSec,
                    distanceKm = recordedSummaryKm,
                    maxSpeedKmh = speedKmh,
                    avgSpeedKmh = speedKmh
                ),
                trackPoints = pts
            )

            val report = OdometerCalibrationAnalyzer.analyze(
                trip = trip,
                snapshot = snapshot,
                currentEffectiveMultiplier = currentMult
            )

            @Suppress("UNCHECKED_CAST")
            val expected = sc["expected"] as Map<String, Any?>
            assertEquals(expected["isAvailable"] as Boolean, report.isAvailable, "[$name] isAvailable mismatch")
            assertEquals(expected["unavailableReason"] as? String, report.unavailableReason?.rawValue, "[$name] unavailableReason mismatch")
            assertEquals(expected["credibility"] as String, report.credibility.rawValue, "[$name] credibility mismatch")

            val expCal = (expected["calibratedVehicleOdoKm"] as? Number)?.toDouble()
            if (expCal == null) {
                assertNull(report.calibratedVehicleOdoKm, "[$name] expected null calibratedVehicleOdoKm")
            } else {
                val actualCal = assertNotNull(report.calibratedVehicleOdoKm, "[$name] expected non-null calibratedVehicleOdoKm")
                assertTrue(
                    abs(actualCal - expCal) <= tol,
                    "[$name] calibratedVehicleOdoKm=$actualCal != $expCal"
                )
            }

            val expSug = (expected["suggestedMultiplier"] as? Number)?.toDouble()
            if (expSug == null) {
                assertNull(report.suggestedMultiplier, "[$name] expected null suggestedMultiplier, got ${report.suggestedMultiplier}")
            } else {
                val actualSug = assertNotNull(report.suggestedMultiplier, "[$name] expected non-null suggestedMultiplier")
                assertTrue(
                    abs(actualSug - expSug) <= tol,
                    "[$name] suggestedMultiplier=$actualSug != $expSug"
                )
            }

            if (expected["expectFullTripDiffNil"] == true) {
                assertNull(report.rawDeltaVsGpsKm, "[$name] expected rawDeltaVsGpsKm == null")
                assertNull(report.rawDeltaVsGpsPercent, "[$name] expected rawDeltaVsGpsPercent == null")
                assertNull(report.calibratedDeltaVsGpsKm, "[$name] expected calibratedDeltaVsGpsKm == null")
                assertNull(report.calibratedDeltaVsGpsPercent, "[$name] expected calibratedDeltaVsGpsPercent == null")
            }

            val expPairedRawPct = (expected["pairedRawDeltaVsGpsPercent"] as? Number)?.toDouble()
            if (expPairedRawPct != null) {
                val actualPairedPct = assertNotNull(report.pairedRawDeltaVsGpsPercent, "[$name] expected non-null pairedRawDeltaVsGpsPercent")
                assertTrue(
                    abs(actualPairedPct - expPairedRawPct) <= tol,
                    "[$name] pairedRawDeltaVsGpsPercent=$actualPairedPct != $expPairedRawPct"
                )
            }
        }
    }

    @Test
    fun configClampingAndFollowHallBehavior() {
        val follow = OdometerCalibrationConfig(followHallSpeedMultiplier = true, independentMultiplier = 0.88)
        assertEquals(1.05, follow.effectiveMultiplier(1.05), 1e-6)
        assertEquals(1.50, follow.effectiveMultiplier(2.2), 1e-6)
        assertEquals(0.50, follow.effectiveMultiplier(0.1), 1e-6)
        assertEquals(1.00, follow.effectiveMultiplier(Double.NaN), 1e-6)

        val independent = OdometerCalibrationConfig(followHallSpeedMultiplier = false, independentMultiplier = 0.88)
        assertEquals(0.88, independent.effectiveMultiplier(1.12), 1e-6)

        val clampedLow = OdometerCalibrationConfig(followHallSpeedMultiplier = false, independentMultiplier = 0.10)
        assertEquals(0.50, clampedLow.independentMultiplier, 1e-6)
    }

    @Test
    fun accumulator_normalBleDisconnectResetAndMidTripMultiplierLock() {
        val acc = RideSessionOdometerAccumulator(appliedMultiplier = 0.92, followHallMultiplier = false)
        val t0 = 1_700_000_000.0
        // First anchor
        acc.recordVehicleTripOdometer(10.0, timestamp = t0)
        acc.recordGpsPoint(31.2300, 121.4700, speedKmh = 30.0, timestamp = t0)
        // Ride 0.5 km (5 steps of 0.1 km)
        for (i in 1..5) {
            val ts = t0 + i * 10.0
            acc.recordGpsPoint(31.2300 + i * 0.0009, 121.4700, speedKmh = 36.0, timestamp = ts)
            acc.recordVehicleTripOdometer(10.0 + i * 0.1, timestamp = ts)
        }
        assertEquals(0.5, acc.rawVehicleOdoKm, 1e-6)
        assertEquals(0.5 * 0.92, acc.calibratedVehicleOdoKm, 1e-6)

        // BLE disconnect & reconnect re-anchors without spurious delta
        acc.markVehicleBleDisconnected()
        acc.recordVehicleTripOdometer(10.8, timestamp = t0 + 60.0)
        assertEquals(0.5, acc.rawVehicleOdoKm, 1e-6)
        assertEquals(1, acc.bleDisconnectCount)

        // Abnormal jump (> 2.0 km) re-anchors and increments resetOrJumpCount
        acc.recordVehicleTripOdometer(15.0, timestamp = t0 + 70.0)
        assertEquals(0.5, acc.rawVehicleOdoKm, 1e-6)
        assertEquals(1, acc.resetOrJumpCount)

        // Negative reset re-anchors and increments resetOrJumpCount
        acc.recordVehicleTripOdometer(0.2, timestamp = t0 + 80.0)
        assertEquals(0.5, acc.rawVehicleOdoKm, 1e-6)
        assertEquals(2, acc.resetOrJumpCount)

        // Mid-trip multiplier change marks flag without mutating locked appliedMultiplier
        acc.markMultiplierChangedMidTrip()
        val snap = acc.makeSnapshot()
        assertNotNull(snap)
        assertTrue(snap.midTripMultiplierChanged)
        assertEquals(0.92, snap.appliedMultiplier, 1e-6)
        assertEquals(1, snap.bleDisconnectCount)
        assertEquals(2, snap.resetOrJumpCount)
        assertEquals(0.5, snap.rawVehicleOdoKm!!, 1e-6)
    }

    @Test
    fun accumulator_detectsUnclosedTailIntervalAndLeadingUnpairedInterval() {
        val acc = RideSessionOdometerAccumulator(appliedMultiplier = 1.0, followHallMultiplier = true)
        val t0 = 1_700_000_000.0
        // Leading GPS before any BLE odometer -> leading unpaired interval
        acc.recordGpsPoint(31.2300, 121.4700, speedKmh = 30.0, timestamp = t0)
        acc.recordGpsPoint(31.2305, 121.4700, speedKmh = 30.0, timestamp = t0 + 2.0)

        // Anchor BLE and ride paired segment
        acc.recordVehicleTripOdometer(1.0, timestamp = t0 + 2.0)
        acc.recordGpsPoint(31.2310, 121.4700, speedKmh = 30.0, timestamp = t0 + 4.0)
        acc.recordVehicleTripOdometer(1.1, timestamp = t0 + 4.0)

        // Tail GPS without another BLE odometer tick -> unclosed tail interval
        acc.recordGpsPoint(31.2315, 121.4700, speedKmh = 30.0, timestamp = t0 + 6.0)
        acc.recordGpsPoint(31.2320, 121.4700, speedKmh = 30.0, timestamp = t0 + 8.0)

        val snap = acc.makeSnapshot()
        assertNotNull(snap)
        assertEquals(true, snap.hasLeadingUnpairedInterval)
        assertEquals(true, snap.hasUnclosedTailInterval)
        assertTrue((snap.unclosedTailGpsKm ?: 0.0) > 0.05)
        assertTrue((snap.unclosedTailDurationSec ?: 0.0) >= 4.0)
    }

    @Test
    fun sidecarStore_roundTripOdometerSnapshotAndLegacyJsonBackwardCompat() {
        val mem = InMemoryRideSidecarStorage()
        // Seed legacy JSON without odometerSnapshot
        val legacyJson = """{"trip-legacy":{"tags":["commute"],"vehicleSnapshotName":"Ninebot E300P"}}"""
        mem.putString(RideTripSidecarStore.DEFAULT_STORAGE_KEY, legacyJson)

        val store = RideTripSidecarStore(storage = mem)
        val legacy = store.metadata("trip-legacy")
        assertEquals(listOf("commute"), legacy.tags)
        assertEquals("Ninebot E300P", legacy.vehicleSnapshotName)
        assertNull(legacy.odometerSnapshot)

        val snap = RideTripOdometerSnapshot(
            rawVehicleOdoKm = 12.4,
            appliedMultiplier = 0.94,
            followHallMultiplierAtArchive = false,
            pairedValidOdoKm = 12.4,
            pairedValidGpsKm = 11.7,
            pairedValidDurationSec = 1200.0,
            pairedSegmentCount = 1,
            midTripMultiplierChanged = false,
            resetOrJumpCount = 0,
            bleDisconnectCount = 0,
            hasLeadingUnpairedInterval = false,
            hasUnclosedTailInterval = false,
            pairedIntervalDisruptionCount = 0,
            unclosedTailGpsKm = 0.0,
            unclosedTailDurationSec = 0.0
        )
        store.updateMetadata("trip-new") { it.copy(odometerSnapshot = snap) }

        // Reload fresh store from backing storage
        val reloaded = RideTripSidecarStore(storage = mem)
        assertNull(reloaded.metadata("trip-legacy").odometerSnapshot)
        val restored = reloaded.metadata("trip-new").odometerSnapshot
        assertNotNull(restored)
        assertEquals(snap, restored)
    }

    @Test
    fun independentGpsDistance_filtersDriftAndStationaryJitterButKeepsLowSpeedRiding() {
        val base = 1_700_000_000.0
        val pts = listOf(
            // Low-speed continuous riding (~7 km/h -> ~2 m/s, > 0.5m step)
            RideAnalyticsTrackPoint(base + 0.0, 31.23000, 121.47000, 0.0, 7.0),
            RideAnalyticsTrackPoint(base + 1.0, 31.23002, 121.47000, 0.0, 7.0),
            // Stationary jitter (< 2 km/h, < 8m) -> rejected
            RideAnalyticsTrackPoint(base + 2.0, 31.23004, 121.47000, 0.0, 0.5),
            RideAnalyticsTrackPoint(base + 3.0, 31.23006, 121.47000, 0.0, 0.5),
            // Teleportation drift (> 160 km/h) -> rejected
            RideAnalyticsTrackPoint(base + 4.0, 31.24000, 121.47000, 0.0, 30.0)
        )
        val res = OdometerCalibrationAnalyzer.computeIndependentGpsDistance(pts)
        assertTrue(res.validDistanceKm > 0.001, "Low speed riding segment should be preserved")
        assertEquals(1, res.rejectedDriftSegmentCount)
        assertTrue(res.rejectedStationarySegmentCount >= 1)
    }

    @Test
    fun accumulator_ignoresCachedPreSessionOdometerAndAcceptsFreshSameValueAndAsyncSteps() {
        val sessionStart = 500.0
        val acc = RideSessionOdometerAccumulator(
            appliedMultiplier = 1.0,
            followHallMultiplier = true,
            sessionStartUptimeSec = sessionStart
        )

        // 1. Pre-session cached packet from previous trip (odoUpdateUptime < sessionStart) MUST be ignored
        acc.recordGpsPoint(31.2300, 121.4700, speedKmh = 25.0, timestamp = sessionStart, fixUptimeSec = sessionStart)
        acc.recordVehicleTripOdometer(rawOdoKm = 12.3, timestamp = sessionStart, odoUpdateUptime = 492.0)
        assertEquals(0.0, acc.rawVehicleOdoKm, 1e-6)
        assertNull(acc.makeSnapshot(), "Ignored pre-session packet must not establish anchor or count as disruption")

        // 2. Fresh in-session packet with the SAME numeric value (12.3 km) but fresh timestamp (>= sessionStart)
        //    establishes the new session baseline cleanly
        acc.recordGpsPoint(31.2301, 121.4700, speedKmh = 25.0, timestamp = 502.0, fixUptimeSec = 502.0)
        acc.recordVehicleTripOdometer(rawOdoKm = 12.3, timestamp = 502.0, odoUpdateUptime = 502.0)
        assertEquals(0.0, acc.rawVehicleOdoKm, 1e-6)

        // 3. Continuous GPS fixes (< 5s gap) followed by async 100m step in-session -> increments raw & paired accurately
        acc.recordGpsPoint(31.2304, 121.4700, speedKmh = 28.0, timestamp = 505.0, fixUptimeSec = 505.0)
        acc.recordGpsPoint(31.2307, 121.4700, speedKmh = 28.0, timestamp = 508.0, fixUptimeSec = 508.0)
        acc.recordGpsPoint(31.2310, 121.4700, speedKmh = 28.0, timestamp = 511.0, fixUptimeSec = 511.0)
        acc.recordVehicleTripOdometer(rawOdoKm = 12.4, timestamp = 511.4, odoUpdateUptime = 511.4)
        assertEquals(0.1, acc.rawVehicleOdoKm, 1e-6)
        assertEquals(0.1, acc.pairedValidOdoKm, 1e-6)
        assertTrue(acc.pairedValidGpsKm > 0.05)
        assertEquals(0, acc.resetOrJumpCount)
        assertEquals(0, acc.bleDisconnectCount)
    }
}

// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class RideTrackCorrectionTest {
    private fun track(vararg metres: Int, speed: Double = 36.0) = metres.mapIndexed { i, m ->
        RideAnalyticsTrackPoint(
            timestamp = i.toDouble(), latitude = 30 + m / 111195.0, longitude = 120.0,
            speedKmh = speed, powerWatts = i * 50.0, horizontalAccuracyMeters = 5.0
        )
    }

    private fun playback(points: List<RideAnalyticsTrackPoint>, breaks: Set<Int> = emptySet()) =
        RidePlaybackEngine(RideAnalyticsTrip(RideAnalyticsSummary(), points, breaks))

    @Test
    fun straightSpikeUsesConfirmedFixWithoutChangingTelemetryOrSource() {
        val raw = track(0, 10, 299, 30, 40, 50)
        val display = RideTrackCorrection.displayPoints(raw)
        assertEquals(30 + 20 / 111195.0, display[2].latitude, 1e-7)
        assertNull(display[2].horizontalAccuracyMeters)
        assertEquals(raw[2].copy(latitude = display[2].latitude, horizontalAccuracyMeters = null), display[2])
        assertEquals(raw.drop(3), display.drop(3))
        val engine = playback(raw)
        assertEquals(display[2].latitude, engine.frame(2.0).latitude, 1e-7)
        assertEquals(30 + 25 / 111195.0, engine.frame(2.5).latitude, 1e-7)
        assertEquals(30 + 299 / 111195.0, engine.trip.trackPoints[2].latitude, 1e-7)
        assertEquals(0.05, engine.frame(5.0).distanceKm, 1e-7)
    }

    @Test
    fun longFreezeAndReacquisitionNeverDrawCatchUpLine() {
        val raw = track(0, 10, 10, 10, 10, 10, 10, 70, 80, 90)
        val display = RideTrackCorrection.displayPoints(raw)
        assertTrue(display.subList(2, 7).none { it.hasValidCoordinate })
        val engine = playback(raw)
        assertEquals(listOf(2, 3), engine.routeCoordinateSegments.map { it.size })
        assertFalse(engine.frame(6.5).hasValidCoordinate)
        assertEquals(raw[1].latitude, engine.frame(6.5).lastKnownLatitude!!, 1e-7)
        assertEquals(raw[7].latitude, engine.routeCoordinateSegments.last().first().first, 1e-7)
    }

    @Test
    fun stationaryDriftAndUnconfirmedRecovery() {
        val stopped = track(0, 138, 120, 112, speed = 0.0)
        assertTrue(RideTrackCorrection.displayPoints(stopped).all { it.latitude == stopped.first().latitude })
        val unknown = track(0, 100, 110, speed = -1.0)
        assertTrue(RideTrackCorrection.displayPoints(unknown).drop(1).none { it.hasValidCoordinate })
    }

    @Test
    fun alternatingFreezeAndCatchUpPreservesRoute() {
        val display = RideTrackCorrection.displayPoints(track(0, 1, 20, 21, 40, 41))
        for (i in 0..4) assertEquals(30 + i * 10 / 111195.0, display[i].latitude, 1e-7)
        assertFalse(display.last().hasValidCoordinate)
    }

    @Test
    fun neverProjectAcrossTurnsOrMissingFixes() {
        val turn = track(0, 10, 200, -10, -20, -30).toMutableList()
        assertFalse(RideTrackCorrection.displayPoints(turn)[2].hasValidCoordinate)
        turn[2] = RideAnalyticsTrackPoint(timestamp = 2.0, speedKmh = 36.0)
        assertEquals(turn, RideTrackCorrection.displayPoints(turn))
    }

    @Test
    fun segmentBreakSurvivesDiscardedTimestampAndStopsInterpolationAndHistory() {
        val points = track(0, 10, 20, 30, 40).toMutableList()
        points[2] = points[2].copy(timestamp = 1.0)
        val engine = playback(points, setOf(2))
        assertEquals(listOf(2, 2), engine.routeCoordinateSegments.map { it.size })
        val rows = RideChartDownsampler.buildRows(points, setOf(2))
        assertTrue(rows[2].isGapBreakBefore)
        assertEquals(0.02, rows.last().distanceKm, 1e-6)
        assertTrue(engine.frame(2.0).isSegmentBreak)
        assertTrue(engine.frame(2.0).isTelemetryGap)
        assertFalse(engine.frame(3.0).isTelemetryGap)
        assertEquals(0.02, engine.frame(4.0).distanceKm, 1e-6)
        assertEquals(listOf(150.0, 200.0), engine.powerWaveformWindow(4.0, sampleStepSec = 1.0))
        assertEquals(listOf(36.0), engine.speedHistoryWindow(4.0, sampleStepSec = 3.0))
    }

    @Test
    fun singleUsablePointAndConsecutiveGapsKeepExactEndpoints() {
        val single = playback(track(0, 10, 20).mapIndexed { i, point ->
            point.copy(timestamp = listOf(Double.NaN, 10.0, 5.0)[i])
        })
        assertTrue(single.isPlayable)
        assertTrue(single.frame(0.0).isTelemetryGap)
        assertEquals(50.0, single.frame(10.0).powerWatts!!, 1e-6)
        val times = listOf(0.0, 1.0, 20.0, 21.0, 50.0, 51.0)
        val engine = playback(track(0, 10, 200, 210, 500, 510).mapIndexed { i, point ->
            point.copy(timestamp = times[i])
        })
        assertEquals(listOf(2, 2, 2), engine.routeCoordinateSegments.map { it.size })
        for (time in times) assertFalse(engine.frame(time).isTelemetryGap)
        assertTrue(engine.makeTelemetrySnapshot(engine.frame(19.0)).speedHistory.isEmpty())
        assertEquals(listOf(36.0), engine.makeTelemetrySnapshot(engine.frame(50.0)).speedHistory)
    }

    @Test
    fun missingSpeedUsesPlausibleRawGpsDistanceButDoesNotInventTelemetry() {
        val points = track(0, 30).toMutableList()
        points[1] = points[1].copy(timestamp = 3.0, speedKmh = -1.0, powerWatts = null)
        val engine = playback(points)
        assertEquals(0.03, engine.frame(3.0).distanceKm, 1e-5)
        assertEquals(0.0, engine.frame(1.0).speedKmh, 1e-6)
        assertNull(engine.frame(1.0).powerWatts)
        assertTrue(engine.powerWaveformWindow(3.0).isEmpty())
    }
}

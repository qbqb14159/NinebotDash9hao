// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.sensor

import com.zyfzsi.ninebotdash.core.custom.CustomDiagLevel
import com.zyfzsi.ninebotdash.core.custom.CustomDiagModule
import com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticLogStore
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.nio.file.Files
import kotlin.math.abs

class GpsSpeedMonitorTest {
    private val monitor = GpsSpeedMonitor<Double> { a, b -> abs(a - b) }

    private fun fix(
        time: Double, meters: Double, mps: Double? = null, context: GpsContext = GpsContext(),
        age: Double = 0.0, speedAccuracy: Double? = null
    ) = monitor.observe(meters, time, age, 4.0, mps, speedAccuracy, context)

    @Test
    fun fiveHzWithoutSystemSpeedAccumulatesDistanceWithoutDoubleCounting() {
        var travel = 0.0
        var accepted = 0
        for (i in 0..25) {
            val sample = fix(10.0 + i * 0.2, i.toDouble())
            travel += monitor.tripStepM
            if (sample.mps != null) {
                assertEquals(5.0, sample.mps, 0.001)
                accepted++
            }
        }
        assertEquals(1.0, monitor.stepM!!, 0.001)
        assertEquals(25.0, travel, 2.0)
        org.junit.Assert.assertTrue(accepted >= 8)
    }

    @Test
    fun onlyConnectedFreshWheelCanVetoGpsSpeed() {
        val wheel = GpsContext(bleConnected = true, bleKmh = 0.0, bleAgeSec = 0.1)
        assertNull(fix(1.0, 0.0, 12.0, wheel).mps)
        assertEquals(12.0, fix(2.0, 12.0, 12.0, wheel.copy(bleAgeSec = 1.6)).mps!!, 0.001)
        assertEquals(12.0, fix(3.0, 24.0, 12.0, wheel.copy(bleConnected = false)).mps!!, 0.001)
        assertEquals(12.0, fix(4.0, 36.0, 12.0, wheel.copy(bleAgeSec = -0.1)).mps!!, 0.001)
    }

    @Test
    fun invalidAndReorderedSpeedsCannotReplaceLastAcceptedSample() {
        fix(10.0, 0.0, 2.0)
        assertEquals("time_order", fix(9.0, 1.0, 15.0).reason)
        assertEquals("time_order", fix(9.5, 1.5, 15.0).reason)
        assertEquals("system_speed", fix(10.5, 2.0, 15.0).reason)
        assertEquals("speed_accuracy", fix(11.0, 3.0, 2.0, speedAccuracy = 5.1).reason)
        assertEquals("fix_age", fix(12.0, 4.0, 2.0, age = 3.1).reason)
        assertNull(fix(13.0, 9.0).mps)
        assertEquals(5.0, fix(14.0, 14.0).mps!!, 0.001)
    }

    @Test
    fun jumpPreservesDopplerButNeitherLegFeedsDisplacementSpeedOrDistance() {
        fix(1.0, 0.0, 5.0)
        val jump = fix(2.0, 250.0, 5.0)
        assertEquals("position_jump", jump.reason)
        assertEquals(5.0, jump.mps!!, 0.001)
        assertEquals(0.0, monitor.tripStepM, 0.001)
        assertNull(fix(3.0, 10.0).mps)
        assertEquals(240.0, monitor.stepM!!, 0.001)
        assertEquals(0.0, monitor.tripStepM, 0.001)
        assertEquals(5.0, fix(4.0, 15.0).mps!!, 0.001)
        assertEquals(5.0, monitor.tripStepM, 0.001)
    }

    @Test
    fun highSpeedDisplacementNeedsNetProgressAfterColdStartOrReset() {
        fix(1.0, 0.0)
        assertNull(fix(2.0, 15.0).mps)
        assertNull(fix(3.0, 0.0).mps)
        monitor.reset()
        assertNull(fix(4.0, 15.0).mps)
        assertNull(fix(5.0, 30.0).mps)
        assertEquals(15.0, fix(6.0, 45.0).mps!!, 0.001)
    }

    @Test
    fun diagnosticFieldsRemainSafeWithoutRedactionAndStaleSignalsAreNotReused() {
        val dir = Files.createTempDirectory("GpsDiagnostics-").toFile()
        val store = CustomDiagnosticLogStore(directory = dir)
        try {
            val diagnostics = GpsDiagnostics()
            val context = GpsContext(GpsContext.WiFi.dashboard, true, true, true, true, 18.0, 0.2)
            val signal = GnssSignal(10.0, 23, 11, 32.5)
            val normal = GpsSpeedDecision(5.0, 0.5, "system")
            fun report(time: Double, decision: GpsSpeedDecision = normal) {
                diagnostics.report(context, time, age = 0.1, dt = 1.0, step = 5.0, accuracy = 5.0,
                    systemMps = 5.0, speedAccuracy = 0.5, decision = decision, fusedKmh = 18.0,
                    signal = signal, store = store)
            }
            report(10.0)
            report(10.2)
            report(13.1)
            val rejected = GpsSpeedDecision(reason = "system_speed")
            report(13.2, rejected)
            report(13.3, rejected)
            report(14.3, rejected)
            val events = store.recentEvents(module = CustomDiagModule.GPS, redacted = false)
            assertEquals(listOf("gps_sample", "gps_sample", "gps_anomaly", "gps_anomaly"), events.map { it.evt })
            val fields = events.first().kv!!
            assertEquals(setOf(
                "dashWiFi", "streaming", "streamReady", "background", "dtSec", "ageSec", "accuracyM",
                "stepM", "deltaKmh", "systemKmh", "speedAccuracyMps", "source", "acceptedKmh", "fusedKmh",
                "bleConnected", "bleKmh", "bleAgeSec", "bleFresh", "reason", "action", "satellitesVisible",
                "satellitesUsed", "meanCn0DbHz", "gnssAgeSec"
            ), fields.keys)
            assertEquals("dashboard", fields["dashWiFi"])
            assertEquals("true", fields["background"])
            assertEquals("true", fields["streamReady"])
            assertEquals("true", fields["bleFresh"])
            assertEquals("18.00", fields["bleKmh"])
            assertEquals("23", fields["satellitesVisible"])
            assertEquals("11", fields["satellitesUsed"])
            assertEquals("32.50", fields["meanCn0DbHz"])
            assertEquals("-", events[1].kv!!["satellitesUsed"])
            assertEquals("-", events[1].kv!!["meanCn0DbHz"])
            assertEquals(CustomDiagLevel.WARN, events.last().lvl)
            assertEquals("skip_speed", events.last().kv!!["action"])
        } finally {
            store.shutdown()
            dir.deleteRecursively()
        }
    }
}

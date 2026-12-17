// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import com.zyfzsi.ninebotdash.core.bms.BMSTelemetry
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySnapshot
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySource
import com.zyfzsi.ninebotdash.core.telemetry.TirePressureReading
import kotlin.math.floor
import com.zyfzsi.ninebotdash.renderer.DashCanvas
import com.zyfzsi.ninebotdash.renderer.DashColor
import com.zyfzsi.ninebotdash.renderer.DashFontDesign
import com.zyfzsi.ninebotdash.renderer.DashFontWeight
import com.zyfzsi.ninebotdash.renderer.DashLineCap
import com.zyfzsi.ninebotdash.renderer.DashLineJoin
import com.zyfzsi.ninebotdash.renderer.DashPath
import com.zyfzsi.ninebotdash.renderer.DashRect
import com.zyfzsi.ninebotdash.renderer.DashScreenProfile
import com.zyfzsi.ninebotdash.renderer.DashTextAlign
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CustomStage1HubAndOverlayTests {

    // MARK: - #4 Energy Integration, Rolling Wh/km & Dynamic Range

    @Test
    fun energyIntegrationDeadbandAndNanFiltering() {
        val hub = CustomRideSessionHub()

        val s0 = TelemetrySnapshot(
            timestampMs = 1_000_000L,
            telemetrySource = TelemetrySource.VEHICLE_BLE,
            bleConnected = true,
            speedKmh = 36.0,
            tripDistanceKm = 0.0,
            vehiclePowerWatts = 10.0 // inside ±15W deadband
        )
        hub.ingestTelemetry(LiveRideTelemetryInput(snapshot = s0, monotonicUptimeSec = 1000.0))

        val s1 = s0.copy(timestampMs = 1_001_000L, vehiclePowerWatts = -12.0) // inside ±15W deadband
        hub.ingestTelemetry(LiveRideTelemetryInput(snapshot = s1, monotonicUptimeSec = 1001.0))

        val s2 = s1.copy(timestampMs = 1_002_000L, vehiclePowerWatts = Double.NaN) // invalid NaN
        hub.ingestTelemetry(LiveRideTelemetryInput(snapshot = s2, monotonicUptimeSec = 1002.0))

        val s3 = s2.copy(timestampMs = 1_003_000L, vehiclePowerWatts = Double.POSITIVE_INFINITY) // invalid Inf
        val mDead = hub.ingestTelemetry(LiveRideTelemetryInput(snapshot = s3, monotonicUptimeSec = 1003.0))
        assertEquals(0.0, mDead.consumedWh, 1e-6)
        assertEquals(0.0, mDead.regenWh, 1e-6)

        // +3600W at t=1004 after NaN/Inf at 1002..1003 (last valid sample at 1001 is >2.5s stale -> fallback to 3600W = +1.0 Wh)
        val s4 = s3.copy(timestampMs = 1_004_000L, vehiclePowerWatts = 3600.0)
        hub.ingestTelemetry(LiveRideTelemetryInput(snapshot = s4, monotonicUptimeSec = 1004.0))

        // -1800W at t=1005 after +3600W at t=1004: trapezoidal zero-crossing splits 1s into
        // 2/3s discharge triangle (+1/3 Wh -> 1.3333 Wh total) and 1/3s regen triangle (+1/12 Wh -> 0.0833 Wh)
        val s5 = s4.copy(timestampMs = 1_005_000L, vehiclePowerWatts = -1800.0)
        val mActive = hub.ingestTelemetry(LiveRideTelemetryInput(snapshot = s5, monotonicUptimeSec = 1005.0))
        assertEquals(1.0 + (1.0 / 3.0), mActive.consumedWh, 1e-4)
        assertEquals(1.0 / 12.0, mActive.regenWh, 1e-4)
    }

    @Test
    fun rollingWhPerKmMinDistanceThresholdAndDynamicRange() {
        val hub = CustomRideSessionHub(
            config = CustomRideSessionConfig(fallbackNominalPackWh = 2160.0)
        )
        var bms = BMSTelemetry(
            socPercent = 70,
            packVoltageVolts = 74.0,
            remainingCapacityAh = 20.0, // 20Ah * 72V = 1440 Wh
            designCapacityAh = 30.0,
            dischargePowerWatts = 1080.0,
            lastUpdatedUptimeSec = 1000.0
        )
        hub.updateBMSTelemetry(bms, connected = true, atTimestampSec = 1000.0, monotonicUptimeSec = 1000.0)

        // Ride at 36 km/h (0.01 km/s) @ 1080W => 30 Wh/km with realistic 100m-quantized vehicle odometer
        // and fresh 1 Hz BMS updates.
        // First 20s = 0.20 km (< 0.30 km threshold) -> whPerKm must be null ("-- Wh/km")
        var lastMetrics = CustomEnergyMetrics()
        for (sec in 0..20) {
            val t = 1000.0 + sec.toDouble()
            bms = bms.copy(lastUpdatedUptimeSec = t, powerUpdatedUptimeSec = t)
            hub.updateBMSTelemetry(bms, connected = true, atTimestampSec = t, monotonicUptimeSec = t)
            val snap = TelemetrySnapshot(
                timestampMs = (1000L + sec) * 1000L,
                telemetrySource = TelemetrySource.VEHICLE_BLE,
                bleConnected = true,
                speedKmh = 36.0,
                tripDistanceKm = floor((sec * 0.01) / 0.1) * 0.1,
                vehiclePowerWatts = 1080.0,
                batteryNominalVoltage = 72,
                vehicleBatteryPercent = 70
            )
            lastMetrics = hub.ingestTelemetry(LiveRideTelemetryInput(snapshot = snap, monotonicUptimeSec = t))
        }
        assertNull(lastMetrics.whPerKm)
        assertNull(lastMetrics.dynamicRangeKm)
        assertEquals("-- Wh/km", lastMetrics.compactOverlayLabel)

        // Continue to 100s = 1.00 km -> whPerKm ~ 30 Wh/km, range ~ 1440 / 30 = 48 km
        for (sec in 21..100) {
            val t = 1000.0 + sec.toDouble()
            bms = bms.copy(lastUpdatedUptimeSec = t, powerUpdatedUptimeSec = t)
            hub.updateBMSTelemetry(bms, connected = true, atTimestampSec = t, monotonicUptimeSec = t)
            val snap = TelemetrySnapshot(
                timestampMs = (1000L + sec) * 1000L,
                telemetrySource = TelemetrySource.VEHICLE_BLE,
                bleConnected = true,
                speedKmh = 36.0,
                tripDistanceKm = floor((sec * 0.01) / 0.1) * 0.1,
                vehiclePowerWatts = 1080.0,
                batteryNominalVoltage = 72,
                vehicleBatteryPercent = 70
            )
            lastMetrics = hub.ingestTelemetry(LiveRideTelemetryInput(snapshot = snap, monotonicUptimeSec = t))
        }
        assertNotNull(lastMetrics.whPerKm)
        assertEquals(30.0, lastMetrics.whPerKm ?: 0.0, 0.8)
        assertEquals(48.0, lastMetrics.dynamicRangeKm ?: 0.0, 1.5)
        assertEquals("30 Wh/km · 剩 48 km", lastMetrics.compactOverlayLabel)
    }

    // MARK: - #2 SafetyGuardianOverlay (YYBMS & Factory TPMS)

    @Test
    fun safetyGuardianZeroFootprintWhenHealthyAndDebouncesCellDelta() {
        val guardian = SafetyGuardianState()
        val config = SafetyGuardianConfig(
            cellDeltaThresholdMv = 50,
            displayDurationSec = 5.0,
            debounceSec = 1.5,
            cooldownSec = 30.0
        )

        val snap = TelemetrySnapshot()
        var bms = BMSTelemetry(
            deltaCellMillivolts = 32,
            temperaturesC = listOf(31.0, 32.5),
            mosfetTempC = 42.0,
            packVoltageVolts = 76.0,
            currentAmps = -10.0
        )

        // Healthy -> null (0 footprint)
        assertNull(guardian.evaluate(snap, bms, bmsConnected = true, config = config, atTimestampSec = 100.0))

        // Spike above 50 mV -> not triggered before 1.5s debounce
        bms = bms.copy(deltaCellMillivolts = 68)
        assertNull(guardian.evaluate(snap, bms, bmsConnected = true, config = config, atTimestampSec = 101.0))
        assertNull(guardian.evaluate(snap, bms, bmsConnected = true, config = config, atTimestampSec = 102.0))

        // At 1.5s+ -> triggered
        val active = guardian.evaluate(snap, bms, bmsConnected = true, config = config, atTimestampSec = 102.6)
        assertEquals(SafetyAlertKind.BMS_CELL_DELTA_HIGH, active?.alert?.kind)
        assertEquals(SafetyAlertSeverity.WARNING, active?.alert?.severity)
        assertTrue(active?.alert?.bannerText?.contains("68 mV") == true)

        // Remains visible during 5s display window
        val stillActive = guardian.evaluate(snap, bms, bmsConnected = true, config = config, atTimestampSec = 105.0)
        assertEquals(SafetyAlertKind.BMS_CELL_DELTA_HIGH, stillActive?.alert?.kind)

        // After 5s display expires -> enters 30s cooldown (returns null even if delta stays high)
        assertNull(guardian.evaluate(snap, bms, bmsConnected = true, config = config, atTimestampSec = 107.7))
        assertNull(guardian.evaluate(snap, bms, bmsConnected = true, config = config, atTimestampSec = 120.0))

        // Higher-priority protection flag fires after debounce
        bms = bms.copy(faultCode = 0x04L, faultSummary = "过流保护")
        guardian.evaluate(snap, bms, bmsConnected = true, config = config, atTimestampSec = 121.0)
        val critical = guardian.evaluate(snap, bms, bmsConnected = true, config = config, atTimestampSec = 122.6)
        assertEquals(SafetyAlertKind.BMS_PROTECTION_FLAG, critical?.alert?.kind)
        assertEquals(SafetyAlertSeverity.CRITICAL, critical?.alert?.severity)
    }

    @Test
    fun safetyGuardianDetectsVoltageSagAndTPMSButIgnoresSamplePreview() {
        val guardian = SafetyGuardianState()
        val config = SafetyGuardianConfig(
            voltageSagDropVolts = 5.0,
            voltageSagMinDischargeAmps = 25.0,
            tireLowBar = 1.8,
            tireHighBar = 3.2,
            tireTempThresholdC = 65.0,
            displayDurationSec = 5.0,
            debounceSec = 1.0,
            cooldownSec = 10.0
        )

        // Sample preview TPMS must NEVER trigger alerts
        val sampleSnap = TelemetrySnapshot(
            tirePressure = TirePressureReading(
                frontPressureBar = 1.2,
                frontTemperatureC = 80.0,
                rearPressureBar = 3.8,
                rearTemperatureC = 80.0,
                isSamplePreview = true
            )
        )
        assertNull(guardian.evaluate(sampleSnap, bms = null, bmsConnected = false, config = config, atTimestampSec = 10.0))
        assertNull(guardian.evaluate(sampleSnap, bms = null, bmsConnected = false, config = config, atTimestampSec = 12.0))

        // Real low tire pressure triggers critical alert
        val realSnap = TelemetrySnapshot(
            tirePressure = TirePressureReading(
                frontPressureBar = 1.55,
                frontTemperatureC = 28.0,
                rearPressureBar = 2.5,
                rearTemperatureC = 30.0,
                isSamplePreview = false
            )
        )
        guardian.evaluate(realSnap, bms = null, bmsConnected = false, config = config, atTimestampSec = 20.0)
        val tpmsAlert = guardian.evaluate(realSnap, bms = null, bmsConnected = false, config = config, atTimestampSec = 21.1)
        assertEquals(SafetyAlertKind.TIRE_PRESSURE_LOW, tpmsAlert?.alert?.kind)
        assertEquals(SafetyAlertSeverity.CRITICAL, tpmsAlert?.alert?.severity)

        // Voltage sag detection on a fresh guardian
        val sagGuardian = SafetyGuardianState()
        val restingBms = BMSTelemetry(
            packVoltageVolts = 78.0,
            currentAmps = -5.0 // light load establishes 78V baseline
        )
        sagGuardian.evaluate(TelemetrySnapshot(), restingBms, bmsConnected = true, config = config, atTimestampSec = 100.0)

        val loadBms = restingBms.copy(
            packVoltageVolts = 71.5, // 6.5V sag under 40A load
            currentAmps = -40.0
        )
        sagGuardian.evaluate(TelemetrySnapshot(), loadBms, bmsConnected = true, config = config, atTimestampSec = 101.0)
        val sagAlert = sagGuardian.evaluate(TelemetrySnapshot(), loadBms, bmsConnected = true, config = config, atTimestampSec = 102.1)
        assertEquals(SafetyAlertKind.BMS_VOLTAGE_SAG, sagAlert?.alert?.kind)
    }

    // MARK: - #10 Power-Off / BLE-Disconnect 5s Debounced Auto-Stop & Archive

    @Test
    fun powerOffAutoStopDebounces5SecondsAndCancelsOnReconnect() {
        val hub = CustomRideSessionHub(
            config = CustomRideSessionConfig(
                autoStopOnPowerOffEnabled = true,
                powerOffDebounceSec = 5.0,
                minimumArchiveDistanceKm = 0.10
            )
        )

        // Before ever seeing vehicle online, disconnect must NOT trigger
        assertNull(
            hub.evaluatePowerOffAutoStop(
                isStreaming = true,
                bleConnected = false,
                vehicleMainPowerOn = null,
                isSimulated = false,
                atTimestampSec = 100.0
            )
        )

        // Vehicle comes online and rides 0.50 km (36 km/h for 50s -> 0.50 km via speed integration)
        assertNull(
            hub.evaluatePowerOffAutoStop(
                isStreaming = true,
                bleConnected = true,
                vehicleMainPowerOn = true,
                isSimulated = false,
                atTimestampSec = 110.0
            )
        )
        for (sec in 0..50) {
            val t = 110.0 + sec.toDouble()
            val s = TelemetrySnapshot(
                timestampMs = (t * 1000.0).toLong(),
                telemetrySource = TelemetrySource.VEHICLE_BLE,
                bleConnected = true,
                speedKmh = 36.0,
                tripDistanceKm = floor((sec * 0.01) / 0.1) * 0.1,
                vehiclePowerWatts = 1000.0
            )
            hub.ingestTelemetry(LiveRideTelemetryInput(snapshot = s, monotonicUptimeSec = t, isStreaming = true))
        }

        // Vehicle powers off briefly for 3s then turns back on -> cancelled
        assertNull(
            hub.evaluatePowerOffAutoStop(
                isStreaming = true,
                bleConnected = true,
                vehicleMainPowerOn = false,
                isSimulated = false,
                atTimestampSec = 120.0
            )
        )
        assertTrue(hub.isPowerOffCountdownActive)
        assertNull(
            hub.evaluatePowerOffAutoStop(
                isStreaming = true,
                bleConnected = true,
                vehicleMainPowerOn = false,
                isSimulated = false,
                atTimestampSec = 123.0
            )
        )
        assertNull(
            hub.evaluatePowerOffAutoStop(
                isStreaming = true,
                bleConnected = true,
                vehicleMainPowerOn = true,
                isSimulated = false,
                atTimestampSec = 123.5
            )
        )
        assertFalse(hub.isPowerOffCountdownActive)

        // BLE disconnects and stays disconnected for 5.0s -> triggers once with stop + archive
        assertNull(
            hub.evaluatePowerOffAutoStop(
                isStreaming = true,
                bleConnected = false,
                vehicleMainPowerOn = null,
                isSimulated = false,
                atTimestampSec = 130.0
            )
        )
        assertNull(
            hub.evaluatePowerOffAutoStop(
                isStreaming = true,
                bleConnected = false,
                vehicleMainPowerOn = null,
                isSimulated = false,
                atTimestampSec = 134.9
            )
        )
        val action = hub.evaluatePowerOffAutoStop(
            isStreaming = true,
            bleConnected = false,
            vehicleMainPowerOn = null,
            isSimulated = false,
            atTimestampSec = 135.0
        )
        assertNotNull(action)
        assertEquals(true, action?.shouldStopStreaming)
        assertEquals(PowerOffAutoStopReason.BLE_DISCONNECTED, action?.reason)
        assertNotNull(action?.archivedTrip)
        assertEquals(0.50, action?.archivedTrip?.distanceKm ?: 0.0, 0.01)
        assertTrue(action?.archivedTrip?.toJsonString()?.contains("\"archiveReason\": \"ble_disconnected\"") == true)

        // Subsequent ticks while still disconnected must NOT trigger again
        assertNull(
            hub.evaluatePowerOffAutoStop(
                isStreaming = false,
                bleConnected = false,
                vehicleMainPowerOn = null,
                isSimulated = false,
                atTimestampSec = 145.0
            )
        )
    }

    @Test
    fun powerOffAutoStopDiscardsShortMovesUnder100mAndIgnoresDemoMode() {
        val hub = CustomRideSessionHub(
            config = CustomRideSessionConfig(
                autoStopOnPowerOffEnabled = true,
                powerOffDebounceSec = 5.0,
                minimumArchiveDistanceKm = 0.10
            )
        )

        // Online + short move of 0.04 km (40m: 36 km/h for 4s)
        hub.evaluatePowerOffAutoStop(
            isStreaming = true,
            bleConnected = true,
            vehicleMainPowerOn = true,
            isSimulated = false,
            atTimestampSec = 200.0
        )
        for (sec in 0..4) {
            val t = 200.0 + sec.toDouble()
            val s = TelemetrySnapshot(
                timestampMs = (t * 1000.0).toLong(),
                telemetrySource = TelemetrySource.VEHICLE_BLE,
                bleConnected = true,
                speedKmh = 36.0,
                tripDistanceKm = 0.0
            )
            hub.ingestTelemetry(LiveRideTelemetryInput(snapshot = s, monotonicUptimeSec = t, isStreaming = true))
        }

        // Demo mode never triggers
        assertNull(
            hub.evaluatePowerOffAutoStop(
                isStreaming = true,
                bleConnected = false,
                vehicleMainPowerOn = false,
                isSimulated = true,
                atTimestampSec = 210.0
            )
        )

        // Real power-off confirms after 5s: stops stream, discards < 100m trip
        hub.evaluatePowerOffAutoStop(
            isStreaming = true,
            bleConnected = true,
            vehicleMainPowerOn = false,
            isSimulated = false,
            atTimestampSec = 220.0
        )
        val action = hub.evaluatePowerOffAutoStop(
            isStreaming = true,
            bleConnected = true,
            vehicleMainPowerOn = false,
            isSimulated = false,
            atTimestampSec = 225.1
        )
        assertEquals(true, action?.shouldStopStreaming)
        assertEquals(PowerOffAutoStopReason.VEHICLE_POWERED_OFF, action?.reason)
        assertNull(action?.archivedTrip)
    }

    // MARK: - CustomOverlayHub Unified Dispatch

    @Test
    fun customOverlayHubDrawsWaveformEnergyAndSafetyCapsuleViaSingleGateway() {
        val prevWaveform = GlobalPowerWaveformOverlay.isEnabled
        val prevSafety = GlobalSafetyGuardian.config
        try {
            GlobalPowerWaveformOverlay.isEnabled = true
            GlobalSafetyGuardian.config = SafetyGuardianConfig(
                isEnabled = true,
                cellDeltaThresholdMv = 50,
                displayDurationSec = 5.0,
                debounceSec = 0.0,
                cooldownSec = 30.0
            )

            val sessionHub = CustomRideSessionHub()
            val overlayHub = CustomOverlayHub()
            val mockCanvas = RecordingMockDashCanvas(DashScreenProfile.FIVE_INCH)

            val bms = BMSTelemetry(
                deltaCellMillivolts = 85,
                socPercent = 80,
                remainingCapacityAh = 24.0,
                dischargePowerWatts = 1200.0
            )
            sessionHub.updateBMSTelemetry(bms, connected = true, atTimestampSec = 500.0)

            val snap = TelemetrySnapshot(
                timestampMs = 500_000L,
                telemetrySource = TelemetrySource.VEHICLE_BLE,
                bleConnected = true,
                speedKmh = 40.0,
                vehiclePowerWatts = 1200.0,
                peakPowerWatts = 1800.0,
                batteryNominalVoltage = 72,
                vehicleBatteryPercent = 80
            )

            overlayHub.drawPostFrame(
                canvas = mockCanvas,
                snapshot = snap,
                isLightTheme = false,
                sessionHub = sessionHub,
                isPreview = false,
                monotonicUptimeSec = 500.0
            )

            assertTrue(mockCanvas.drawnTexts.any { it.contains("Wh/km") })
            assertTrue(mockCanvas.drawnTexts.any { it.contains("单体压差过大") && it.contains("85 mV") })
            assertTrue(mockCanvas.pillCount >= 1)
        } finally {
            GlobalPowerWaveformOverlay.isEnabled = prevWaveform
            GlobalSafetyGuardian.config = prevSafety
        }
    }
}

private class RecordingMockDashCanvas(
    override val screen: DashScreenProfile
) : DashCanvas {
    val drawnTexts = mutableListOf<String>()
    var pillCount: Int = 0

    override fun save() {}
    override fun restore() {}
    override fun translate(dx: Double, dy: Double) {}
    override fun scale(sx: Double, sy: Double) {}
    override fun clipRect(rect: DashRect) {}
    override fun clipPath(path: DashPath, evenOdd: Boolean) {}
    override fun clipStrokedPath(path: DashPath, lineWidth: Double, cap: DashLineCap, join: DashLineJoin) {}
    override fun clipOutKeepouts() {}
    override fun setShadow(blur: Double, color: DashColor) {}
    override fun clearShadow() {}
    override fun setFontDesign(design: DashFontDesign) {}
    override fun fillRect(rect: DashRect, color: DashColor) {}
    override fun fillPath(path: DashPath, color: DashColor) {}
    override fun strokePath(
        path: DashPath,
        color: DashColor,
        lineWidth: Double,
        cap: DashLineCap,
        join: DashLineJoin,
        dash: List<Double>?
    ) {}
    override fun fillCircle(cx: Double, cy: Double, radius: Double, color: DashColor) {}
    override fun drawLine(
        x1: Double,
        y1: Double,
        x2: Double,
        y2: Double,
        color: DashColor,
        width: Double,
        cap: DashLineCap
    ) {}
    override fun drawArc(
        cx: Double,
        cy: Double,
        radius: Double,
        startDeg: Double,
        endDeg: Double,
        color: DashColor,
        lineWidth: Double,
        cap: DashLineCap
    ) {}
    override fun drawPill(rect: DashRect, fill: DashColor, stroke: DashColor, radius: Double) {
        pillCount += 1
    }
    override fun drawSolidCard(rect: DashRect, fill: DashColor, stroke: DashColor, radius: Double) {}
    override fun drawGlassCard(rect: DashRect) {}
    override fun fillLinearGradient(
        rect: DashRect,
        x1: Double,
        y1: Double,
        x2: Double,
        y2: Double,
        colors: List<DashColor>,
        locations: List<Double>?
    ) {}
    override fun drawRadialGlow(cx: Double, cy: Double, radius: Double, innerColor: DashColor, outerColor: DashColor) {}
    override fun drawRadialGradient(
        cx: Double,
        cy: Double,
        radius: Double,
        colors: List<DashColor>,
        locations: List<Double>
    ) {}
    override fun drawText(
        text: String,
        x: Double,
        y: Double,
        size: Double,
        weight: DashFontWeight,
        color: DashColor,
        align: DashTextAlign,
        monoDigits: Boolean,
        glowColor: DashColor?,
        skew: Double,
        kern: Double,
        strokeColor: DashColor?,
        strokeWidthPercent: Double
    ) {
        drawnTexts.add(text)
    }
    override fun drawGradientText(
        text: String,
        x: Double,
        y: Double,
        size: Double,
        colors: List<DashColor>,
        glowColor: DashColor,
        skew: Double,
        align: DashTextAlign,
        kern: Double,
        horizontal: Boolean
    ) {
        drawnTexts.add(text)
    }
    override fun drawImage(
        name: String,
        cx: Double,
        cy: Double,
        width: Double,
        height: Double,
        anchorX: Double,
        anchorY: Double,
        rotationDeg: Double,
        scaleX: Double,
        scaleY: Double,
        alpha: Double,
        additive: Boolean
    ) {}
}

// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import com.zyfzsi.ninebotdash.core.ble.VehicleBLETelemetry
import com.zyfzsi.ninebotdash.core.bms.BMSConnectionState
import com.zyfzsi.ninebotdash.core.bms.BMSLiveUpdateEnvelope
import com.zyfzsi.ninebotdash.core.bms.BMSTelemetry
import com.zyfzsi.ninebotdash.core.custom.GlobalNavigationEnergyOverlay
import com.zyfzsi.ninebotdash.core.custom.HistoricalEnergyBaseline
import com.zyfzsi.ninebotdash.core.custom.NavigationEnergyBaselineScope
import com.zyfzsi.ninebotdash.core.navigation.NavigationHUDState
import com.zyfzsi.ninebotdash.core.navigation.NavigationStatus
import com.zyfzsi.ninebotdash.core.navigation.NavigationTravelMode
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySnapshot
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySource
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

class Batch2PipelineAlignmentTest {

    // MARK: - NAV-02 / NAV-03 / NAV-05 / NAV-06 / NAV-08 / NAV-11C

    @Test
    fun bmsLiveEnvelopeGuardsMonotonicGenerationAndBumpsNavOverlayRevision() {
        val hub = CustomRideSessionHub()
        val rev0 = GlobalNavigationEnergyOverlay.contextRevision

        val bmsGen2 = BMSTelemetry(
            socPercent = 82,
            packVoltageVolts = 76.0,
            remainingCapacityAh = 41.0,
            designCapacityAh = 50.0,
            dischargePowerWatts = 900.0,
            lastUpdatedUptimeSec = 100.0,
            powerUpdatedUptimeSec = 100.0,
            socUpdatedUptimeSec = 100.0,
            remainingCapacityUpdatedUptimeSec = 100.0,
            sourceDeviceUUID = "AA:BB:CC:DD:EE:01",
            connectionGeneration = 2L
        )
        hub.updateBMSLiveEnvelope(
            BMSLiveUpdateEnvelope(
                telemetry = bmsGen2,
                state = BMSConnectionState.Connected("YY-BMS"),
                deviceUUID = "AA:BB:CC:DD:EE:01",
                connectionGeneration = 2L,
                capturedUptimeSec = 100.0
            )
        )
        val rev1 = GlobalNavigationEnergyOverlay.contextRevision
        assertTrue("BMS envelope update should bump contextRevision", rev1 > rev0)

        // NAV-11C: Stale generation envelope (gen 1 < gen 2) MUST be dropped without clobbering 82% SOC
        val staleGen1 = bmsGen2.copy(
            socPercent = 15,
            remainingCapacityAh = 7.5,
            sourceDeviceUUID = "AA:BB:CC:DD:EE:99",
            connectionGeneration = 1L
        )
        hub.updateBMSLiveEnvelope(
            BMSLiveUpdateEnvelope(
                telemetry = staleGen1,
                state = BMSConnectionState.Connected("OLD-BMS"),
                deviceUUID = "AA:BB:CC:DD:EE:99",
                connectionGeneration = 1L,
                capturedUptimeSec = 101.0
            )
        )
        val inputAt102 = hub.currentBatteryEnergyInput(
            snapshot = TelemetrySnapshot(batteryNominalVoltage = 72),
            atMonotonicUptimeSec = 102.0
        )
        assertEquals(82, inputAt102.bmsSocPercent)
        assertEquals(41.0, inputAt102.bmsRemainingAh ?: 0.0, 0.01)
        assertEquals("AA:BB:CC:DD:EE:01", inputAt102.activeDeviceUUID)

        // NAV-08: After >15s without SOC refresh, BMS SOC becomes stale even if power was updated
        val inputAt125 = hub.currentBatteryEnergyInput(
            snapshot = TelemetrySnapshot(batteryNominalVoltage = 72),
            atMonotonicUptimeSec = 125.0
        )
        assertNull("Stale BMS SOC (>15s) must not be fed to navigation energy predictor", inputAt125.bmsSocPercent)
        assertNull("Stale BMS remAh (>15s) must not be fed to navigation energy predictor", inputAt125.bmsRemainingAh)
    }

    @Test
    fun vehicleBleFreshSocFallbackAndZeroPercentBmsGuard() {
        val hub = CustomRideSessionHub(
            config = CustomRideSessionConfig(fallbackNominalPackWh = 2160.0)
        )
        val revBefore = GlobalNavigationEnergyOverlay.contextRevision
        hub.updateVehicleBLEConnection(connected = true, deviceId = "11:22:33:44:55:01")
        assertTrue(GlobalNavigationEnergyOverlay.contextRevision > revBefore)

        hub.updateVehicleBLEBatteryState(
            connected = true,
            deviceId = "11:22:33:44:55:01",
            rawSocPercent = 66,
            socUpdatedUptimeSec = 200.0
        )

        // With BMS offline, currentBatteryEnergyInput exposes pure fresh vehicle BLE SOC
        val bleInput = hub.currentBatteryEnergyInput(
            snapshot = TelemetrySnapshot(batteryNominalVoltage = 72),
            atMonotonicUptimeSec = 202.0
        )
        assertFalse(bleInput.bmsConnected)
        assertTrue(bleInput.vehicleBleConnected)
        assertEquals(66, bleInput.vehicleSocPercent)
        assertEquals("11:22:33:44:55:01", bleInput.activeDeviceUUID)

        // NAV-13: BMS at 0% SOC must NOT fall through to vehicle BLE 66% when estimating remaining Wh
        val zeroBms = BMSTelemetry(
            socPercent = 0,
            packVoltageVolts = 62.0,
            remainingCapacityAh = 0.0,
            designCapacityAh = 30.0,
            dischargePowerWatts = 600.0,
            lastUpdatedUptimeSec = 205.0,
            powerUpdatedUptimeSec = 205.0,
            socUpdatedUptimeSec = 205.0,
            remainingCapacityUpdatedUptimeSec = 205.0,
            sourceDeviceUUID = "BMS-ZERO",
            connectionGeneration = 3L
        )
        hub.updateBMSLiveEnvelope(
            BMSLiveUpdateEnvelope(
                telemetry = zeroBms,
                state = BMSConnectionState.Connected("YY-ZERO"),
                deviceUUID = "BMS-ZERO",
                connectionGeneration = 3L,
                capturedUptimeSec = 205.0
            )
        )
        val zeroSnap = TelemetrySnapshot(
            timestampMs = 205_000L,
            telemetrySource = TelemetrySource.VEHICLE_BLE,
            bleConnected = true,
            speedKmh = 36.0,
            vehiclePowerWatts = 600.0,
            batteryNominalVoltage = 72,
            vehicleBatteryPercent = 66
        )
        // Ride 1.0 km so whPerKm is computed, then verify dynamicRangeKm == 0.0 (not computed from 66% BLE!)
        var lastMetrics = CustomEnergyMetrics()
        for (sec in 0..100) {
            val t = 205.0 + sec.toDouble()
            hub.updateBMSLiveEnvelope(
                BMSLiveUpdateEnvelope(
                    telemetry = zeroBms.copy(
                        lastUpdatedUptimeSec = t,
                        powerUpdatedUptimeSec = t,
                        socUpdatedUptimeSec = t,
                        remainingCapacityUpdatedUptimeSec = t
                    ),
                    state = BMSConnectionState.Connected("YY-ZERO"),
                    deviceUUID = "BMS-ZERO",
                    connectionGeneration = 3L,
                    capturedUptimeSec = t
                )
            )
            lastMetrics = hub.ingestTelemetry(
                LiveRideTelemetryInput(
                    snapshot = zeroSnap.copy(timestampMs = (t * 1000L).toLong(), tripDistanceKm = sec * 0.01),
                    monotonicUptimeSec = t
                )
            )
        }
        assertNotNull(lastMetrics.whPerKm)
        // With 0% BMS SOC / 0.0 Wh remaining, dynamicRangeKm must be null (1:1 with Swift remWh > 0 gate, NEVER falling back to 66% BLE!)
        assertNull(lastMetrics.dynamicRangeKm)
    }

    // MARK: - DIST-02 / DIST-03 / DIST-05 / DIST-07 / DIST-09 / DIST-10 / DIST-11 / DIST-12

    @Test
    fun liveTelemetrySchedulerFeedsOdometerAccumulatorAndFreezesSnapshot() {
        val hub = CustomRideSessionHub()
        val scheduler = LiveTelemetryScheduler(sessionHub = hub)

        hub.updateOdometerCalibrationSetting(
            effectiveMultiplier = 1.0,
            followsHall = true
        )

        // Feed 10 seconds of Ninebot BLE + GPS samples via LiveTelemetryScheduler
        for (sec in 0..10) {
            val t = 500.0 + sec.toDouble()
            val nbTel = VehicleBLETelemetry(
                speedKmh = 36.0,
                lastSpeedUpdatedUptimeSec = t,
                batteryPercent = 78,
                lastBatteryUpdatedUptimeSec = t,
                tripDistanceKm = sec * 0.01,
                lastTripDistanceUpdatedUptimeSec = t
            )
            val baseGps = TelemetrySnapshot(
                timestampMs = (t * 1000L).toLong(),
                telemetrySource = TelemetrySource.GPS_IMU,
                hasGPSFix = true,
                speedKmh = 36.0,
                tripDistanceKm = sec * 0.01,
                batteryNominalVoltage = 72
            )
            scheduler.sampleAndIngest(
                LiveTelemetryScheduler.RawSampleInput(
                    baseGpsSnapshot = baseGps,
                    monotonicUptimeSec = t,
                    wallTimestampSec = 1_700_000_000.0 + sec,
                    isDemoMode = false,
                    isStreaming = true,
                    preferNinebotBLE = true,
                    ninebotConnected = true,
                    onlineNinebotDeviceId = "22:33:44:55:66:01",
                    ninebotTelemetry = nbTel,
                    ninebotSpeedHz = 10.0,
                    bmsEnabled = false,
                    bmsUsePowerFallback = false,
                    bmsConnected = false,
                    bmsTelemetry = BMSTelemetry(),
                    gpsSpeedValid = true,
                    gpsAgeSeconds = 0.2
                )
            )
        }

        val liveOdo = hub.currentOdometerSnapshot()
        assertNotNull(liveOdo)
        assertTrue(
            "Expected positive raw vehicle odometer distance, got ${liveOdo?.rawVehicleOdoKm}",
            (liveOdo?.rawVehicleOdoKm ?: 0.0) > 0.0
        )

        // Pure Ninebot BLE battery state must also have been updated by LiveTelemetryScheduler
        val batInput = hub.currentBatteryEnergyInput(
            snapshot = TelemetrySnapshot(batteryNominalVoltage = 72),
            atMonotonicUptimeSec = 511.0
        )
        assertEquals(78, batInput.vehicleSocPercent)
        assertEquals("22:33:44:55:66:01", batInput.activeDeviceUUID)

        // Unknown session ID returns null frozen snapshot
        assertNull(hub.peekFrozenOdometerSnapshot("non-existent-session"))
    }

    // MARK: - NAV-07 / NAV-09 / NAV-10 CustomOverlayHub Navigation Energy Pill

    @Test
    fun customOverlayHubDrawsNavigationEnergyPillWhenNavigatingAndSkipsInDemoMode() {
        val prevNavEnabled = GlobalNavigationEnergyOverlay.isEnabled
        val prevBaseline = GlobalNavigationEnergyOverlay.cachedBaseline
        val prevWaveform = GlobalPowerWaveformOverlay.isEnabled
        try {
            GlobalPowerWaveformOverlay.isEnabled = false
            GlobalNavigationEnergyOverlay.isEnabled = true
            GlobalNavigationEnergyOverlay.cachedBaseline = HistoricalEnergyBaseline(
                scope = NavigationEnergyBaselineScope.EXACT_UUID,
                weightedWhPerKm = 28.0,
                sampleTripCount = 6,
                sampleDistanceKm = 60.0
            )
            GlobalNavigationEnergyOverlay.beginNavigationSession(
                sessionID = 42L,
                destinationName = "世纪公园",
                initialTotalDistanceMeters = 10_000.0
            )

            val hub = CustomRideSessionHub(
                config = CustomRideSessionConfig(fallbackNominalPackWh = 2160.0)
            )
            val bms = BMSTelemetry(
                socPercent = 80,
                packVoltageVolts = 74.0,
                remainingCapacityAh = 24.0,
                designCapacityAh = 30.0,
                dischargePowerWatts = 800.0,
                lastUpdatedUptimeSec = 1000.0,
                powerUpdatedUptimeSec = 1000.0,
                socUpdatedUptimeSec = 1000.0,
                remainingCapacityUpdatedUptimeSec = 1000.0,
                sourceDeviceUUID = "BMS-NAV-01",
                connectionGeneration = 1L
            )
            hub.updateBMSLiveEnvelope(
                BMSLiveUpdateEnvelope(
                    telemetry = bms,
                    state = BMSConnectionState.Connected("YY-NAV"),
                    deviceUUID = "BMS-NAV-01",
                    connectionGeneration = 1L,
                    capturedUptimeSec = 1000.0
                )
            )

            val navHud = NavigationHUDState(
                status = NavigationStatus.NAVIGATING,
                travelMode = NavigationTravelMode.ELECTROBIKE,
                destinationName = "世纪公园",
                remainingDistanceMeters = 8_000.0,
                remainingDurationSeconds = 900.0,
                routeProgress = 0.20,
                isDemoRoute = false
            )
            val snap = TelemetrySnapshot(
                timestampMs = 1_000_000L,
                telemetrySource = TelemetrySource.VEHICLE_BLE,
                bleConnected = true,
                speedKmh = 32.0,
                batteryNominalVoltage = 72,
                vehicleBatteryPercent = 80,
                navigation = navHud
            )

            val overlayHub = CustomOverlayHub()
            val liveCanvas = Batch2RecordingDashCanvas(DashScreenProfile.FIVE_INCH)
            overlayHub.drawPostFrame(
                canvas = liveCanvas,
                snapshot = snap,
                isLightTheme = false,
                sessionHub = hub,
                isPreview = false,
                monotonicUptimeSec = 1001.0
            )
            assertTrue(
                "Expected navigation arrival pill text, drawn=${liveCanvas.drawnTexts}",
                liveCanvas.drawnTexts.any { it.contains("到") && it.contains("%") }
            )

            // Demo mode MUST skip navigation energy pill
            val demoCanvas = Batch2RecordingDashCanvas(DashScreenProfile.FIVE_INCH)
            overlayHub.drawPostFrame(
                canvas = demoCanvas,
                snapshot = snap.copy(isSimulated = true),
                isLightTheme = false,
                sessionHub = hub,
                isPreview = false,
                monotonicUptimeSec = 1002.0
            )
            assertFalse(
                "Demo mode must not draw navigation arrival pill",
                demoCanvas.drawnTexts.any { it.contains("到") && it.contains("%") }
            )
        } finally {
            GlobalNavigationEnergyOverlay.endNavigationSession()
            GlobalNavigationEnergyOverlay.isEnabled = prevNavEnabled
            GlobalNavigationEnergyOverlay.cachedBaseline = prevBaseline
            GlobalPowerWaveformOverlay.isEnabled = prevWaveform
        }
    }
}

private class Batch2RecordingDashCanvas(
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

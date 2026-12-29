// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import android.content.pm.ServiceInfo
import android.os.Build
import com.zyfzsi.ninebotdash.core.battery.BatterySourceKind
import com.zyfzsi.ninebotdash.core.bms.BMSTelemetry
import com.zyfzsi.ninebotdash.core.controller.TelemetryPowerSource
import com.zyfzsi.ninebotdash.core.custom.ReconnectBackoffPolicy
import com.zyfzsi.ninebotdash.core.custom.RideAltitudeSource
import com.zyfzsi.ninebotdash.core.custom.RideChartDownsampler
import com.zyfzsi.ninebotdash.core.custom.RideChartMetricKind
import com.zyfzsi.ninebotdash.core.custom.RideDataQualityAnalyzer
import com.zyfzsi.ninebotdash.core.custom.RidePlaybackEngine
import com.zyfzsi.ninebotdash.core.custom.RidePowerEnergyAnalyzer
import com.zyfzsi.ninebotdash.core.custom.RideSharePrivacyHelper
import com.zyfzsi.ninebotdash.core.custom.RideSplitAnalyzer
import com.zyfzsi.ninebotdash.core.custom.RideSplitConfig
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySnapshot
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySource
import com.zyfzsi.ninebotdash.service.DashboardForegroundService
import com.zyfzsi.ninebotdash.service.DashboardRuntime
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.util.UUID
import kotlin.math.cos
import kotlin.math.min
import kotlin.math.sin

/**
 * 1:1 Android `:app` production-path remediation tests aligned with iOS `.handoff.md` §35
 * (`RideRecordingRemediationTests.swift`):
 * - Suite 1 (App): 70s GPS dropout with 5 Hz BLE replay
 * - Suite 2: Historical Schema v2 backward compatibility
 * - Suite 3: GPS dropout distance & energy conservation
 * - Suite 4 (App): Live vs. split elevation parity
 * - Suite 5: Tri-state vehicle power, standby wake-up & `stop_streaming` decoupling
 * - Suite 7 (App): Coordinate-less `(0,0)` & `-1.0` full chain (JSON/GPX/CSV/map/privacy/chart/playback/quality)
 * - Suite 9: Exact 2026-12-24 real-log timeline replay
 * - Suite 10: P1-1 unified valid-vehicle trip flag (external controller, standalone BMS, UNKNOWN BLE + speed, autoStop disabled)
 * - Suite 11: P1-2 duplicate cached GPS within freshness window & jittery background timer
 * - Suite 12: P2-3 unified 3.0m hysteresis barometric + source switch live vs. split parity
 * - Suite 13: P2-4 multi-`<trkseg>` GPX export -> import regression
 */
class RideRecordingRemediationAppTest {

    private fun makeIsolatedHub(): CustomRideSessionHub = CustomRideSessionHub()

    private fun makeSnapshot(
        speedKmh: Double,
        powerWatts: Double? = null,
        voltageV: Double? = null,
        soc: Int? = null,
        altitudeMeters: Double = 0.0,
        hasValidAltitude: Boolean? = null,
        altitudeSource: RideAltitudeSource = RideAltitudeSource.UNKNOWN,
        hasGPSFix: Boolean = true,
        vehicleMainPowerOn: Boolean? = true,
        bleConnected: Boolean = true,
        dashboardConnected: Boolean = false,
        telemetrySource: TelemetrySource = TelemetrySource.VEHICLE_BLE,
        timestamp: Double
    ): TelemetrySnapshot = TelemetrySnapshot(
        speedKmh = speedKmh,
        altitudeMeters = altitudeMeters,
        hasValidAltitude = hasValidAltitude,
        altitudeSource = altitudeSource,
        gpsAccuracyMeters = if (hasGPSFix) 6.0 else -1.0,
        hasGPSFix = hasGPSFix,
        telemetrySource = telemetrySource,
        vehiclePowerWatts = powerWatts,
        vehicleBatteryPercent = soc,
        vehicleBatteryVoltage = voltageV,
        batterySourceKind = if (soc != null) BatterySourceKind.VEHICLE_BLE else BatterySourceKind.NONE,
        vehicleMainPowerOn = vehicleMainPowerOn,
        bleConnected = bleConnected,
        timestampMs = (timestamp * 1000.0).toLong(),
        isSimulated = false,
        dashboardConnected = dashboardConnected
    )

    // MARK: - Suite 1 (App): 70s GPS Dropout @ 5Hz BLE Replay

    @Test
    fun replay70sGpsDropoutWith5HzBleTelemetryPreservesContinuousRecord() {
        val hub = makeIsolatedHub()
        val baseWall = 1_766_552_200.0
        val baseUptime = 1000.0

        val totalTicks = (28 + 70 + 22) * 5
        for (tick in 0 until totalTicks) {
            val elapsed = tick * 0.2
            val inDropout = elapsed >= 28.0 && elapsed < 98.0
            val speed = if (inDropout) {
                30.0 + 17.0 * (0.5 + 0.5 * sin(elapsed * 0.25))
            } else {
                35.0
            }
            val power = if (inDropout) {
                1000.0 + 1300.0 * (0.5 + 0.5 * cos(elapsed * 0.3))
            } else {
                1350.0
            }
            val wall = baseWall + elapsed
            val uptime = baseUptime + elapsed

            val coord = if (inDropout) {
                null
            } else {
                LiveTrackCoordinateSample(
                    latitude = 31.2300 + elapsed * 0.00009,
                    longitude = 121.4700 + elapsed * 0.00004,
                    altitudeMeters = 15.0,
                    fixUptimeSec = uptime,
                    sampleTimestampSec = wall,
                    isValidFix = true
                )
            }

            val snap = makeSnapshot(
                speedKmh = speed,
                powerWatts = power,
                voltageV = 74.2,
                soc = 82,
                altitudeMeters = if (inDropout) 0.0 else 15.0,
                hasValidAltitude = !inDropout,
                altitudeSource = if (inDropout) RideAltitudeSource.UNKNOWN else RideAltitudeSource.GPS,
                hasGPSFix = !inDropout,
                vehicleMainPowerOn = true,
                bleConnected = true,
                timestamp = wall
            )

            hub.ingestTelemetry(
                LiveRideTelemetryInput(
                    snapshot = snap,
                    monotonicUptimeSec = uptime,
                    wallTimestampSec = wall,
                    isStreaming = true,
                    isLiveSession = true,
                    gpsSpeedValid = !inDropout,
                    gpsAgeSeconds = if (inDropout) 99.0 else 0.2,
                    ninebotBleConnected = true,
                    powerSource = TelemetryPowerSource.VEHICLE_BLE,
                    powerAgeSeconds = 0.2,
                    coordinateSample = coord,
                    vehiclePowerState = VehiclePowerState.POWERED_ON
                )
            )
        }

        val trip = hub.finalizeAndArchiveRecordedTrip(atTimestampSec = baseWall + 121.0, reason = "test_replay")
        assertNotNull(trip)
        val recorded = trip!!

        val zeroPoints = recorded.trackPoints.filter { !it.hasValidCoordinate }
        assertTrue("Expected >= 60 zero points, got ${zeroPoints.size}", zeroPoints.size >= 60)
        assertTrue("Expected <= 75 zero points, got ${zeroPoints.size}", zeroPoints.size <= 75)
        assertTrue(zeroPoints.all { it.altitudeMeters == 0.0 && it.hasValidSpeed && it.powerWatts != null })

        val dq = RideDataQualityAnalyzer.analyze(recorded.toCoreTrip())
        assertTrue("Expected powerCoverageRatio > 0.90, got ${dq.powerCoverageRatio}", dq.powerCoverageRatio > 0.90)
        assertTrue("Expected voltageCoverageRatio > 0.90, got ${dq.voltageCoverageRatio}", dq.voltageCoverageRatio > 0.90)
        assertTrue("Expected validGpsRatio in (0.20, 0.70), got ${dq.validGpsRatio}", dq.validGpsRatio in 0.20..0.70)
    }

    // MARK: - Suite 2: Historical Schema v2 Backward Compatibility

    @Test
    fun historicalSchemaV2DecodeStatsSplitsExportAndPrivacyCompatible() {
        val legacyJson = """
        {
          "schemaVersion": 2,
          "summary": {
            "id": "legacy-trip-001",
            "startedAt": 1766400000,
            "endedAt": 1766400120,
            "durationSec": 120,
            "distanceKm": 1.2,
            "avgSpeedKmh": 36.0,
            "maxSpeedKmh": 42.0,
            "consumedWh": 30.0,
            "regenWh": 1.5,
            "avgWhPerKm": 23.75,
            "peakPowerWatts": 1800,
            "peakRegenWatts": -300,
            "archiveReason": "legacy_v2"
          },
          "trackPoints": [
            {"timestamp": 1766400000, "latitude": 31.2300, "longitude": 121.4700, "speedKmh": 36.0, "powerWatts": 1200, "voltageV": 74.0, "altitudeMeters": 10.0},
            {"timestamp": 1766400002, "latitude": 31.2320, "longitude": 121.4700, "speedKmh": 36.0, "powerWatts": 1200, "voltageV": 73.9, "altitudeMeters": 11.0},
            {"timestamp": 1766400004, "latitude": 31.2340, "longitude": 121.4700, "speedKmh": 36.0, "powerWatts": 1200, "voltageV": 73.8, "altitudeMeters": 16.0},
            {"timestamp": 1766400006, "latitude": 31.2360, "longitude": 121.4700, "speedKmh": 36.0, "powerWatts": 1200, "voltageV": 73.7, "altitudeMeters": 16.0},
            {"timestamp": 1766400008, "latitude": 31.2380, "longitude": 121.4700, "speedKmh": 36.0, "powerWatts": 1200, "voltageV": 73.6, "altitudeMeters": 12.0},
            {"timestamp": 1766400010, "latitude": 31.2400, "longitude": 121.4700, "speedKmh": 36.0, "powerWatts": 1200, "voltageV": 73.5, "altitudeMeters": 12.0}
          ]
        }
        """.trimIndent()

        val decoded = TripJsonCodec.decodeRecordedTripOrLegacy(legacyJson)
        assertNotNull(decoded)
        val trip = decoded!!
        assertEquals(2, trip.schemaVersion)
        assertEquals(6, trip.trackPoints.size)

        val coreTrip = trip.toCoreTrip()
        val splits = RideSplitAnalyzer.analyze(coreTrip)
        assertFalse(splits.segments.isEmpty())

        val gpx = TripExportFormatter.makeGPX(trip)
        assertTrue(gpx.contains("<trkseg>"))
        assertTrue(gpx.contains("</trkseg>"))

        val csv = TripExportFormatter.makeCSV(trip)
        assertTrue(csv.contains("timestamp_iso"))

        val masked = RideSharePrivacyHelper.maskedSegments(coreTrip.trackPoints, maskStartEndRegion = true, maskRadiusMeters = 250.0)
        assertFalse(masked.isEmpty())
    }

    // MARK: - Suite 3: GPS Dropout Distance & Energy Conservation

    @Test
    fun gpsDropoutDistanceAndEnergyConservation() {
        val hub = makeIsolatedHub()
        val baseWall = 1_766_560_000.0
        val baseUptime = 2000.0

        for (sec in 0..100) {
            val elapsed = sec.toDouble()
            val inDropout = sec in 15..84
            val wall = baseWall + elapsed
            val uptime = baseUptime + elapsed
            val coord = if (inDropout) {
                null
            } else {
                LiveTrackCoordinateSample(
                    latitude = 31.2300 + (elapsed * 10.0) / 111_000.0,
                    longitude = 121.4700,
                    altitudeMeters = 12.0,
                    fixUptimeSec = uptime,
                    sampleTimestampSec = wall,
                    isValidFix = true
                )
            }
            val snap = makeSnapshot(
                speedKmh = 36.0,
                powerWatts = 1440.0,
                voltageV = 72.0,
                soc = 80,
                altitudeMeters = if (inDropout) 0.0 else 12.0,
                hasValidAltitude = !inDropout,
                altitudeSource = if (inDropout) RideAltitudeSource.UNKNOWN else RideAltitudeSource.GPS,
                hasGPSFix = !inDropout,
                timestamp = wall
            )
            hub.ingestTelemetry(
                LiveRideTelemetryInput(
                    snapshot = snap,
                    monotonicUptimeSec = uptime,
                    wallTimestampSec = wall,
                    isStreaming = true,
                    isLiveSession = true,
                    gpsSpeedValid = !inDropout,
                    gpsAgeSeconds = if (inDropout) 50.0 else 0.2,
                    ninebotBleConnected = true,
                    powerSource = TelemetryPowerSource.VEHICLE_BLE,
                    powerAgeSeconds = 0.2,
                    coordinateSample = coord,
                    vehiclePowerState = VehiclePowerState.POWERED_ON
                )
            )
        }

        val trip = hub.finalizeAndArchiveRecordedTrip(atTimestampSec = baseWall + 101.0, reason = "test_conservation")!!
        assertEquals(1.0, trip.summary.distanceKm, 0.05)
        assertEquals(40.0, trip.summary.consumedWh - trip.summary.regenWh, 2.0)

        val coreTrip = trip.toCoreTrip()
        val splitReport = RideSplitAnalyzer.analyze(coreTrip, RideSplitConfig.create(splitLengthKm = 0.5))
        val splitDistSum = splitReport.segments.sumOf { it.actualDistanceKm }
        assertEquals(trip.summary.distanceKm, splitDistSum, 0.08)

        val powerReport = RidePowerEnergyAnalyzer.analyze(coreTrip)
        assertEquals(40.0, powerReport.energy.trackNetWh, 2.0)
    }

    // MARK: - Suite 4 (App): Live vs. Split Elevation Parity

    @Test
    fun liveVsSplitElevationParityOnGpsProfile() {
        val hub = makeIsolatedHub()
        val baseWall = 1_766_570_000.0
        val baseUptime = 3000.0
        val alts = listOf(10.0, 12.0, 15.0, 19.0, 18.0, 14.0, 10.0, 10.5, 16.0, 21.0)

        for ((i, alt) in alts.withIndex()) {
            val wall = baseWall + i * 2.0
            val uptime = baseUptime + i * 2.0
            val coord = LiveTrackCoordinateSample(
                latitude = 31.2300 + i * 0.0002,
                longitude = 121.4700,
                altitudeMeters = alt,
                fixUptimeSec = uptime,
                sampleTimestampSec = wall,
                isValidFix = true
            )
            val snap = makeSnapshot(
                speedKmh = 36.0,
                powerWatts = 1000.0,
                voltageV = 72.0,
                altitudeMeters = alt,
                hasValidAltitude = true,
                altitudeSource = RideAltitudeSource.GPS,
                hasGPSFix = true,
                timestamp = wall
            )
            hub.ingestTelemetry(
                LiveRideTelemetryInput(
                    snapshot = snap,
                    monotonicUptimeSec = uptime,
                    wallTimestampSec = wall,
                    isStreaming = true,
                    isLiveSession = true,
                    gpsSpeedValid = true,
                    gpsAgeSeconds = 0.2,
                    ninebotBleConnected = true,
                    powerSource = TelemetryPowerSource.VEHICLE_BLE,
                    powerAgeSeconds = 0.2,
                    coordinateSample = coord,
                    vehiclePowerState = VehiclePowerState.POWERED_ON
                )
            )
        }

        val trip = hub.finalizeAndArchiveRecordedTrip(atTimestampSec = baseWall + 20.0, reason = "test_parity")!!
        val splitReport = RideSplitAnalyzer.analyze(trip.toCoreTrip(), RideSplitConfig.create(splitLengthKm = 5.0))
        val splitGain = splitReport.segments.mapNotNull { it.elevationGainMeters }.sum()
        val splitLoss = splitReport.segments.mapNotNull { it.elevationLossMeters }.sum()

        assertEquals(trip.summary.elevationGainMeters ?: 0.0, splitGain, 0.5)
        assertEquals(trip.summary.elevationLossMeters ?: 0.0, splitLoss, 0.5)
    }

    // MARK: - Suite 5: Tri-State Vehicle Power, Standby Wake-Up & Stop-Streaming Decoupling

    @Test
    fun triStateVehiclePowerStandbyWakeUpAndStopStreamingDecoupling() {
        val hub = makeIsolatedHub()
        val baseWall = 1_766_580_000.0
        val baseUptime = 4000.0

        // 1. UNKNOWN power on BLE connect alone (stationary) MUST NOT start a trip
        hub.ingestTelemetry(
            LiveRideTelemetryInput(
                snapshot = makeSnapshot(speedKmh = 0.0, vehicleMainPowerOn = null, bleConnected = true, timestamp = baseWall),
                monotonicUptimeSec = baseUptime,
                wallTimestampSec = baseWall,
                isStreaming = false,
                isLiveSession = true,
                ninebotBleConnected = true,
                vehiclePowerState = VehiclePowerState.UNKNOWN
            )
        )
        assertFalse(hub.isSessionActive)

        // 2. Explicitly POWERED_OFF (locked bike) MUST NOT start a trip across ALL entry points
        hub.ingestTelemetry(
            LiveRideTelemetryInput(
                snapshot = makeSnapshot(
                    speedKmh = 0.0,
                    vehicleMainPowerOn = false,
                    bleConnected = true,
                    dashboardConnected = true,
                    timestamp = baseWall + 2.0
                ),
                monotonicUptimeSec = baseUptime + 2.0,
                wallTimestampSec = baseWall + 2.0,
                isStreaming = true,
                isLiveSession = true,
                ninebotBleConnected = true,
                vehiclePowerState = VehiclePowerState.POWERED_OFF
            )
        )
        assertFalse(hub.isSessionActive)

        // 3. Bike unlocks & powers ON -> starts trip cleanly and marks valid-vehicle session
        hub.ingestTelemetry(
            LiveRideTelemetryInput(
                snapshot = makeSnapshot(
                    speedKmh = 12.0,
                    powerWatts = 800.0,
                    voltageV = 74.0,
                    vehicleMainPowerOn = true,
                    bleConnected = true,
                    timestamp = baseWall + 10.0
                ),
                monotonicUptimeSec = baseUptime + 10.0,
                wallTimestampSec = baseWall + 10.0,
                isStreaming = true,
                isLiveSession = true,
                ninebotBleConnected = true,
                powerSource = TelemetryPowerSource.VEHICLE_BLE,
                powerAgeSeconds = 0.2,
                vehiclePowerState = VehiclePowerState.POWERED_ON
            )
        )
        assertTrue(hub.isSessionActive)
        assertTrue(hub.hasEverConnectedValidVehicleInCurrentSession)
        assertFalse(hub.shouldArchiveOnStopStreaming)

        // 4. 5s debounce + auto-archive toggle preserved on POWERED_OFF
        hub.config = hub.config.copy(autoStopOnPowerOffEnabled = true)
        assertNull(
            hub.evaluatePowerOffAutoStop(
                isStreaming = true,
                bleConnected = true,
                vehicleMainPowerOn = true,
                isSimulated = false,
                atTimestampSec = baseUptime + 18.0
            )
        )
        assertNull(
            hub.evaluatePowerOffAutoStop(
                isStreaming = true,
                bleConnected = true,
                vehicleMainPowerOn = false,
                isSimulated = false,
                atTimestampSec = baseUptime + 20.0
            )
        )
        assertNull(
            hub.evaluatePowerOffAutoStop(
                isStreaming = true,
                bleConnected = true,
                vehicleMainPowerOn = false,
                isSimulated = false,
                atTimestampSec = baseUptime + 23.0
            )
        )
        // Auto-stop disabled -> must not trigger even after > 5s
        hub.config = hub.config.copy(autoStopOnPowerOffEnabled = false)
        assertNull(
            hub.evaluatePowerOffAutoStop(
                isStreaming = true,
                bleConnected = true,
                vehicleMainPowerOn = false,
                isSimulated = false,
                atTimestampSec = baseUptime + 26.0
            )
        )
        // Re-enable -> triggers after 5s sustain
        hub.config = hub.config.copy(autoStopOnPowerOffEnabled = true)
        assertNull(
            hub.evaluatePowerOffAutoStop(
                isStreaming = true,
                bleConnected = true,
                vehicleMainPowerOn = true,
                isSimulated = false,
                atTimestampSec = baseUptime + 28.0
            )
        )
        assertNull(
            hub.evaluatePowerOffAutoStop(
                isStreaming = true,
                bleConnected = true,
                vehicleMainPowerOn = false,
                isSimulated = false,
                atTimestampSec = baseUptime + 30.0
            )
        )
        val trigger = hub.evaluatePowerOffAutoStop(
            isStreaming = true,
            bleConnected = true,
            vehicleMainPowerOn = false,
            isSimulated = false,
            atTimestampSec = baseUptime + 35.5
        )
        assertEquals(PowerOffAutoStopReason.VEHICLE_POWERED_OFF, trigger?.reason)

        // 5. Pure GPS session (never connected to valid vehicle) SHOULD archive on stop_streaming
        hub.resetSession()
        hub.ingestTelemetry(
            LiveRideTelemetryInput(
                snapshot = makeSnapshot(
                    speedKmh = 25.0,
                    vehicleMainPowerOn = null,
                    bleConnected = false,
                    telemetrySource = TelemetrySource.GPS_IMU,
                    timestamp = baseWall + 50.0
                ),
                monotonicUptimeSec = baseUptime + 50.0,
                wallTimestampSec = baseWall + 50.0,
                isStreaming = true,
                isLiveSession = true,
                ninebotBleConnected = false,
                vehiclePowerState = VehiclePowerState.UNKNOWN
            )
        )
        assertTrue(hub.isSessionActive)
        assertFalse(hub.hasEverConnectedValidVehicleInCurrentSession)
        assertTrue(hub.shouldArchiveOnStopStreaming)
    }

    // MARK: - Suite 7 (App): Coordinate-less (0,0) Full Chain

    @Test
    fun coordinateLessZeroZeroFullChain() {
        val baseTs = 1_766_590_000.0
        val points = listOf(
            TripTrackPoint(timestamp = baseTs + 0, latitude = 0.0, longitude = 0.0, altitudeMeters = 0.0, speedKmh = 20.0, powerWatts = 800.0, voltageV = 74.0),
            TripTrackPoint(timestamp = baseTs + 1, latitude = 31.2300, longitude = 121.4700, altitudeMeters = 12.0, speedKmh = 30.0, powerWatts = 1000.0, voltageV = 74.0, horizontalAccuracyMeters = 5.0),
            TripTrackPoint(timestamp = baseTs + 2, latitude = 31.23008, longitude = 121.4700, altitudeMeters = 12.5, speedKmh = 32.0, powerWatts = 1100.0, voltageV = 73.9),
            TripTrackPoint(timestamp = baseTs + 3, latitude = 31.23016, longitude = 121.4700, altitudeMeters = 13.0, speedKmh = 34.0, powerWatts = 1150.0, voltageV = 73.8),
            TripTrackPoint(timestamp = baseTs + 4, latitude = 0.0, longitude = 0.0, altitudeMeters = 0.0, speedKmh = TripTrackPoint.MISSING_SPEED_SENTINEL, powerWatts = 1200.0, voltageV = 73.7),
            TripTrackPoint(timestamp = baseTs + 5, latitude = 0.0, longitude = 0.0, altitudeMeters = 0.0, speedKmh = 36.0, powerWatts = 1250.0, voltageV = 73.6),
            TripTrackPoint(timestamp = baseTs + 6, latitude = 31.2420, longitude = 121.4700, altitudeMeters = 14.0, speedKmh = 35.0, powerWatts = 1100.0, voltageV = 73.5),
            TripTrackPoint(timestamp = baseTs + 7, latitude = 31.24208, longitude = 121.4700, altitudeMeters = 14.5, speedKmh = 33.0, powerWatts = 1050.0, voltageV = 73.4),
            TripTrackPoint(timestamp = baseTs + 8, latitude = 31.24216, longitude = 121.4700, altitudeMeters = 15.0, speedKmh = 30.0, powerWatts = 950.0, voltageV = 73.3),
            TripTrackPoint(timestamp = baseTs + 9, latitude = 0.0, longitude = 0.0, altitudeMeters = 0.0, speedKmh = 0.0, powerWatts = 50.0, voltageV = 73.2)
        )

        // 1. Missing speed sentinel semantics
        assertFalse(points[4].hasValidSpeed)
        assertNull(points[4].validSpeedKmh)
        assertTrue(points[5].hasValidSpeed)

        // 2. Map segmentation splits into 2 contiguous valid segments
        val segs = TripGeoMath.splitIntoValidCoordinateSegments(points)
        assertEquals(2, segs.size)
        assertEquals(3, segs[0].size)
        assertEquals(3, segs[1].size)

        // 3. Persistence round-trip (JSON) + GPX multi-<trkseg> + CSV empty missing speed
        val summary = CustomTripArchiveSummary(
            id = "zero-zero-chain-001",
            startedAt = baseTs,
            endedAt = baseTs + 9,
            distanceKm = 0.25,
            durationSec = 9.0,
            maxSpeedKmh = 36.0,
            avgSpeedKmh = 30.0,
            peakPowerWatts = 1250.0,
            peakRegenWatts = 0.0,
            consumedWh = 2.5,
            regenWh = 0.0,
            avgWhPerKm = 10.0,
            maxCellDeltaMv = null,
            maxCellTempC = null,
            maxMosTempC = null,
            archiveReason = "test",
            elevationGainMeters = 3.0,
            elevationLossMeters = 0.0,
            startSocPercent = 80,
            endSocPercent = 79
        )
        val trip = RecordedTrip(summary = summary, trackPoints = points)
        val roundTripped = TripJsonCodec.decodeRecordedTripOrLegacy(TripJsonCodec.encodeRecordedTrip(trip))!!
        assertEquals(points.size, roundTripped.trackPoints.size)
        assertEquals(TripTrackPoint.MISSING_SPEED_SENTINEL, roundTripped.trackPoints[4].speedKmh, 1e-6)

        val gpx = TripExportFormatter.makeGPX(roundTripped)
        val trksegCount = gpx.split("<trkseg>").size - 1
        assertEquals(2, trksegCount)

        val csv = TripExportFormatter.makeCSV(roundTripped)
        val csvLines = csv.split("\n")
        assertFalse(csvLines[5].contains("-1.00"))

        val coreTrip = roundTripped.toCoreTrip()
        val chartRows = RideChartDownsampler.buildRows(coreTrip.trackPoints)
        assertNull(chartRows[4].values[RideChartMetricKind.SPEED])
        assertEquals(36.0, chartRows[5].values[RideChartMetricKind.SPEED]!!, 1e-6)

        assertEquals(5.0, coreTrip.trackPoints[1].horizontalAccuracyMeters!!, 1e-6)
        val playback = RidePlaybackEngine(coreTrip)
        assertEquals(2, playback.routeCoordinateSegments.size)

        val dq = RideDataQualityAnalyzer.analyze(coreTrip)
        assertEquals(0.6, dq.validGpsRatio, 0.01)
        assertTrue(dq.powerCoverageRatio > 0.95)
        assertTrue(dq.voltageCoverageRatio > 0.95)
    }

    // MARK: - Suite 9: Exact Real-Log Timeline Replay (2026-12-24)

    @Test
    fun realLog20261224TimelineReplay() {
        val hub = makeIsolatedHub()
        hub.config = hub.config.copy(autoStopOnPowerOffEnabled = true)
        val t0 = 1_766_552_042.0
        val u0 = 5000.0

        // 12:54:02 ~ 12:54:03: BLE authenticated, power UNKNOWN -> MUST NOT start trip
        hub.ingestTelemetry(
            LiveRideTelemetryInput(
                snapshot = makeSnapshot(speedKmh = 0.0, vehicleMainPowerOn = null, bleConnected = true, timestamp = t0),
                monotonicUptimeSec = u0,
                wallTimestampSec = t0,
                isStreaming = false,
                isLiveSession = true,
                ninebotBleConnected = true,
                vehiclePowerState = VehiclePowerState.UNKNOWN
            )
        )
        assertFalse(hub.isSessionActive)

        // 12:54:03: POWERED_OFF (locked) even with streaming/dashboard -> MUST NOT start trip
        hub.ingestTelemetry(
            LiveRideTelemetryInput(
                snapshot = makeSnapshot(
                    speedKmh = 0.0,
                    vehicleMainPowerOn = false,
                    bleConnected = true,
                    dashboardConnected = true,
                    timestamp = t0 + 1.5
                ),
                monotonicUptimeSec = u0 + 1.5,
                wallTimestampSec = t0 + 1.5,
                isStreaming = true,
                isLiveSession = true,
                ninebotBleConnected = true,
                vehiclePowerState = VehiclePowerState.POWERED_OFF
            )
        )
        assertFalse(hub.isSessionActive)

        // 12:55:23: Standby wake-up -> POWERED_ON -> starts trip without requiring streaming
        val rideStartOffset = 81.0
        hub.ingestTelemetry(
            LiveRideTelemetryInput(
                snapshot = makeSnapshot(
                    speedKmh = 1.0,
                    powerWatts = 0.0,
                    voltageV = 50.6,
                    soc = 80,
                    altitudeMeters = 12.0,
                    hasValidAltitude = true,
                    altitudeSource = RideAltitudeSource.GPS,
                    hasGPSFix = true,
                    vehicleMainPowerOn = true,
                    bleConnected = true,
                    timestamp = t0 + rideStartOffset
                ),
                monotonicUptimeSec = u0 + rideStartOffset,
                wallTimestampSec = t0 + rideStartOffset,
                isStreaming = false,
                isLiveSession = true,
                gpsSpeedValid = true,
                gpsAgeSeconds = 0.1,
                ninebotBleConnected = true,
                powerSource = TelemetryPowerSource.VEHICLE_BLE,
                powerAgeSeconds = 0.1,
                coordinateSample = LiveTrackCoordinateSample(
                    latitude = 31.2300,
                    longitude = 121.4700,
                    altitudeMeters = 12.0,
                    fixUptimeSec = u0 + rideStartOffset,
                    sampleTimestampSec = t0 + rideStartOffset,
                    isValidFix = true
                ),
                vehiclePowerState = VehiclePowerState.POWERED_ON
            )
        )
        assertTrue(hub.isSessionActive)
        assertTrue(hub.hasEverConnectedValidVehicleInCurrentSession)
        assertFalse(hub.shouldArchiveOnStopStreaming)

        // 12:57:08 ~ 12:58:18 (70s GPS dropout)
        val dropoutSamples = listOf(
            30.0 to 1200.0, 33.0 to 1000.0, 33.0 to 1000.0, 31.0 to 817.0, 30.0 to 810.0,
            35.0 to 1800.0, 41.0 to 2100.0, 44.0 to 2200.0, 44.0 to 2300.0, 45.0 to 2200.0,
            47.0 to 2200.0, 46.0 to 1000.0, 33.0 to 603.0, 24.0 to -301.0, 11.0 to 431.0
        )
        for (sec in 0 until 70) {
            val offset = rideStartOffset + 10.0 + sec.toDouble()
            val pair = dropoutSamples[min(sec / 5, dropoutSamples.size - 1)]
            hub.ingestTelemetry(
                LiveRideTelemetryInput(
                    snapshot = makeSnapshot(
                        speedKmh = pair.first,
                        powerWatts = pair.second,
                        voltageV = 50.2,
                        soc = 79,
                        altitudeMeters = 0.0,
                        hasValidAltitude = false,
                        altitudeSource = RideAltitudeSource.UNKNOWN,
                        hasGPSFix = false,
                        vehicleMainPowerOn = true,
                        bleConnected = true,
                        timestamp = t0 + offset
                    ),
                    monotonicUptimeSec = u0 + offset,
                    wallTimestampSec = t0 + offset,
                    isStreaming = true,
                    isLiveSession = true,
                    gpsSpeedValid = false,
                    gpsAgeSeconds = (sec + 1).toDouble(),
                    ninebotBleConnected = true,
                    powerSource = TelemetryPowerSource.VEHICLE_BLE,
                    powerAgeSeconds = 0.1,
                    coordinateSample = null,
                    vehiclePowerState = VehiclePowerState.POWERED_ON
                )
            )
        }

        // 12:58:18: GPS recovers
        val recoverOffset = rideStartOffset + 80.0
        hub.ingestTelemetry(
            LiveRideTelemetryInput(
                snapshot = makeSnapshot(
                    speedKmh = 21.0,
                    powerWatts = 1200.0,
                    voltageV = 50.0,
                    soc = 78,
                    altitudeMeters = 12.5,
                    hasValidAltitude = true,
                    altitudeSource = RideAltitudeSource.GPS,
                    hasGPSFix = true,
                    vehicleMainPowerOn = true,
                    bleConnected = true,
                    timestamp = t0 + recoverOffset
                ),
                monotonicUptimeSec = u0 + recoverOffset,
                wallTimestampSec = t0 + recoverOffset,
                isStreaming = true,
                isLiveSession = true,
                gpsSpeedValid = true,
                gpsAgeSeconds = 0.1,
                ninebotBleConnected = true,
                powerSource = TelemetryPowerSource.VEHICLE_BLE,
                powerAgeSeconds = 0.1,
                coordinateSample = LiveTrackCoordinateSample(
                    latitude = 31.2360,
                    longitude = 121.4700,
                    altitudeMeters = 12.5,
                    fixUptimeSec = u0 + recoverOffset,
                    sampleTimestampSec = t0 + recoverOffset,
                    isValidFix = true
                ),
                vehiclePowerState = VehiclePowerState.POWERED_ON
            )
        )

        // 12:59:41: stop_streaming -> vehicle-backed session MUST NOT archive on stop_streaming
        assertFalse(hub.shouldArchiveOnStopStreaming)
        assertNull(
            hub.evaluatePowerOffAutoStop(
                isStreaming = false,
                bleConnected = true,
                vehicleMainPowerOn = true,
                isSimulated = false,
                atTimestampSec = u0 + recoverOffset + 1.0
            )
        )

        // 12:59:44: POWERED_OFF -> archives after 5s debounce
        assertNull(
            hub.evaluatePowerOffAutoStop(
                isStreaming = false,
                bleConnected = true,
                vehicleMainPowerOn = false,
                isSimulated = false,
                atTimestampSec = u0 + recoverOffset + 4.0
            )
        )
        val action = hub.evaluatePowerOffAutoStop(
            isStreaming = false,
            bleConnected = true,
            vehicleMainPowerOn = false,
            isSimulated = false,
            atTimestampSec = u0 + recoverOffset + 9.5
        )
        assertEquals(PowerOffAutoStopReason.VEHICLE_POWERED_OFF, action?.reason)
        assertNotNull(action?.archivedTrip)
        assertFalse(hub.isSessionActive)

        // 13:03:34: Reconnect with UNKNOWN -> MUST NOT false-start
        hub.ingestTelemetry(
            LiveRideTelemetryInput(
                snapshot = makeSnapshot(speedKmh = 0.0, vehicleMainPowerOn = null, bleConnected = true, timestamp = t0 + 572.0),
                monotonicUptimeSec = u0 + 572.0,
                wallTimestampSec = t0 + 572.0,
                isStreaming = false,
                isLiveSession = true,
                ninebotBleConnected = true,
                vehiclePowerState = VehiclePowerState.UNKNOWN
            )
        )
        assertFalse(hub.isSessionActive)
    }

    // MARK: - Suite 10: P1-1 Unified Valid-Vehicle Trip Flag & Auto-Archive Eligibility

    @Test
    fun externalControllerTripStopStreamingThenDisconnectAutoArchivesAfter5s() {
        val hub = makeIsolatedHub()
        hub.config = hub.config.copy(autoStopOnPowerOffEnabled = true)
        val baseWall = 1_766_600_000.0
        val baseUptime = 6000.0

        for (sec in 0 until 25) {
            val wall = baseWall + sec.toDouble()
            val uptime = baseUptime + sec.toDouble()
            hub.ingestTelemetry(
                LiveRideTelemetryInput(
                    snapshot = makeSnapshot(
                        speedKmh = 28.0,
                        powerWatts = 1100.0,
                        voltageV = 72.0,
                        vehicleMainPowerOn = null,
                        bleConnected = false,
                        telemetrySource = TelemetrySource.EXTERNAL_CONTROLLER,
                        timestamp = wall
                    ),
                    monotonicUptimeSec = uptime,
                    wallTimestampSec = wall,
                    isStreaming = true,
                    isLiveSession = true,
                    bmsConnected = false,
                    ninebotBleConnected = false,
                    powerSource = TelemetryPowerSource.EXTERNAL_CONTROLLER,
                    powerAgeSeconds = 0.2,
                    vehiclePowerState = VehiclePowerState.UNKNOWN
                )
            )
        }

        assertTrue(hub.isSessionActive)
        assertTrue(hub.hasEverConnectedValidVehicleInCurrentSession)
        assertFalse(hub.shouldArchiveOnStopStreaming)

        assertNull(
            hub.evaluatePowerOffAutoStop(
                isStreaming = false,
                bleConnected = false,
                vehicleMainPowerOn = null,
                isSimulated = false,
                atTimestampSec = baseUptime + 26.0,
                externalControllerConnected = true
            )
        )
        assertTrue(hub.isSessionActive)

        assertNull(
            hub.evaluatePowerOffAutoStop(
                isStreaming = false,
                bleConnected = false,
                vehicleMainPowerOn = null,
                isSimulated = false,
                atTimestampSec = baseUptime + 30.0,
                externalControllerConnected = false
            )
        )
        assertNull(
            hub.evaluatePowerOffAutoStop(
                isStreaming = false,
                bleConnected = false,
                vehicleMainPowerOn = null,
                isSimulated = false,
                atTimestampSec = baseUptime + 33.0,
                externalControllerConnected = false
            )
        )
        val triggered = hub.evaluatePowerOffAutoStop(
            isStreaming = false,
            bleConnected = false,
            vehicleMainPowerOn = null,
            isSimulated = false,
            atTimestampSec = baseUptime + 35.5,
            externalControllerConnected = false
        )
        assertEquals(PowerOffAutoStopReason.BLE_DISCONNECTED, triggered?.reason)
        assertNotNull(triggered?.archivedTrip)
        assertFalse(hub.isSessionActive)
    }

    @Test
    fun standaloneBmsTripStopStreamingThenDisconnectAutoArchivesAfter5s() {
        val hub = makeIsolatedHub()
        hub.config = hub.config.copy(autoStopOnPowerOffEnabled = true)
        val baseWall = 1_766_601_000.0
        val baseUptime = 6200.0

        for (sec in 0 until 25) {
            val wall = baseWall + sec.toDouble()
            val uptime = baseUptime + sec.toDouble()
            val bmsTel = BMSTelemetry(
                socPercent = 85,
                packVoltageVolts = 73.5,
                currentAmps = -12.0,
                dischargePowerWatts = 900.0,
                lastUpdatedUptimeSec = uptime,
                powerUpdatedUptimeSec = uptime
            )
            hub.updateBMSTelemetry(bmsTel, connected = true, atTimestampSec = wall, monotonicUptimeSec = uptime)

            hub.ingestTelemetry(
                LiveRideTelemetryInput(
                    snapshot = makeSnapshot(
                        speedKmh = 22.0,
                        powerWatts = 900.0,
                        voltageV = 73.5,
                        soc = 85,
                        vehicleMainPowerOn = null,
                        bleConnected = false,
                        telemetrySource = TelemetrySource.GPS_IMU,
                        timestamp = wall
                    ),
                    monotonicUptimeSec = uptime,
                    wallTimestampSec = wall,
                    isStreaming = true,
                    isLiveSession = true,
                    gpsSpeedValid = true,
                    gpsAgeSeconds = 0.2,
                    bmsConnected = true,
                    ninebotBleConnected = false,
                    powerSource = TelemetryPowerSource.SMART_BMS,
                    powerAgeSeconds = 0.2,
                    vehiclePowerState = VehiclePowerState.UNKNOWN
                )
            )
        }

        assertTrue(hub.isSessionActive)
        assertTrue(hub.hasEverConnectedValidVehicleInCurrentSession)
        assertFalse(hub.shouldArchiveOnStopStreaming)

        assertNull(
            hub.evaluatePowerOffAutoStop(
                isStreaming = false,
                bleConnected = false,
                vehicleMainPowerOn = null,
                isSimulated = false,
                atTimestampSec = baseUptime + 26.0,
                bmsConnected = true
            )
        )
        assertTrue(hub.isSessionActive)

        assertNull(
            hub.evaluatePowerOffAutoStop(
                isStreaming = false,
                bleConnected = false,
                vehicleMainPowerOn = null,
                isSimulated = false,
                atTimestampSec = baseUptime + 30.0,
                bmsConnected = false
            )
        )
        val triggered = hub.evaluatePowerOffAutoStop(
            isStreaming = false,
            bleConnected = false,
            vehicleMainPowerOn = null,
            isSimulated = false,
            atTimestampSec = baseUptime + 35.5,
            bmsConnected = false
        )
        assertEquals(PowerOffAutoStopReason.BLE_DISCONNECTED, triggered?.reason)
        assertNotNull(triggered?.archivedTrip)
        assertFalse(hub.isSessionActive)
    }

    @Test
    fun unknownPowerVehicleBleWithValidSpeedStopStreamingThenDisconnectAutoArchivesAfter5s() {
        val hub = makeIsolatedHub()
        hub.config = hub.config.copy(autoStopOnPowerOffEnabled = true)
        val baseWall = 1_766_602_000.0
        val baseUptime = 6400.0

        for (sec in 0 until 25) {
            val wall = baseWall + sec.toDouble()
            val uptime = baseUptime + sec.toDouble()
            hub.ingestTelemetry(
                LiveRideTelemetryInput(
                    snapshot = makeSnapshot(
                        speedKmh = 20.0,
                        powerWatts = 750.0,
                        voltageV = 54.0,
                        vehicleMainPowerOn = null,
                        bleConnected = true,
                        telemetrySource = TelemetrySource.VEHICLE_BLE,
                        timestamp = wall
                    ),
                    monotonicUptimeSec = uptime,
                    wallTimestampSec = wall,
                    isStreaming = true,
                    isLiveSession = true,
                    ninebotBleConnected = true,
                    powerSource = TelemetryPowerSource.VEHICLE_BLE,
                    powerAgeSeconds = 0.2,
                    vehiclePowerState = VehiclePowerState.UNKNOWN
                )
            )
        }

        assertTrue(hub.isSessionActive)
        assertTrue(hub.hasEverConnectedValidVehicleInCurrentSession)
        assertFalse(hub.shouldArchiveOnStopStreaming)

        assertNull(
            hub.evaluatePowerOffAutoStop(
                isStreaming = false,
                bleConnected = true,
                vehicleMainPowerOn = null,
                isSimulated = false,
                atTimestampSec = baseUptime + 26.0,
                hasValidVehicleSpeed = true
            )
        )
        assertTrue(hub.isSessionActive)

        assertNull(
            hub.evaluatePowerOffAutoStop(
                isStreaming = false,
                bleConnected = false,
                vehicleMainPowerOn = null,
                isSimulated = false,
                atTimestampSec = baseUptime + 30.0,
                hasValidVehicleSpeed = false
            )
        )
        val triggered = hub.evaluatePowerOffAutoStop(
            isStreaming = false,
            bleConnected = false,
            vehicleMainPowerOn = null,
            isSimulated = false,
            atTimestampSec = baseUptime + 35.5,
            hasValidVehicleSpeed = false
        )
        assertEquals(PowerOffAutoStopReason.BLE_DISCONNECTED, triggered?.reason)
        assertNotNull(triggered?.archivedTrip)
        assertFalse(hub.isSessionActive)
    }

    @Test
    fun autoStopDisabledNeverAutoArchivesOnExternalControllerDisconnect() {
        val hub = makeIsolatedHub()
        hub.config = hub.config.copy(autoStopOnPowerOffEnabled = false)
        val baseWall = 1_766_603_000.0
        val baseUptime = 6600.0

        hub.ingestTelemetry(
            LiveRideTelemetryInput(
                snapshot = makeSnapshot(
                    speedKmh = 25.0,
                    powerWatts = 1000.0,
                    voltageV = 72.0,
                    vehicleMainPowerOn = null,
                    bleConnected = false,
                    telemetrySource = TelemetrySource.EXTERNAL_CONTROLLER,
                    timestamp = baseWall
                ),
                monotonicUptimeSec = baseUptime,
                wallTimestampSec = baseWall,
                isStreaming = true,
                isLiveSession = true,
                ninebotBleConnected = false,
                powerSource = TelemetryPowerSource.EXTERNAL_CONTROLLER,
                powerAgeSeconds = 0.1,
                vehiclePowerState = VehiclePowerState.UNKNOWN
            )
        )
        assertTrue(hub.isSessionActive)

        assertNull(
            hub.evaluatePowerOffAutoStop(
                isStreaming = false,
                bleConnected = false,
                vehicleMainPowerOn = null,
                isSimulated = false,
                atTimestampSec = baseUptime + 2.0,
                externalControllerConnected = false
            )
        )
        assertNull(
            hub.evaluatePowerOffAutoStop(
                isStreaming = false,
                bleConnected = false,
                vehicleMainPowerOn = null,
                isSimulated = false,
                atTimestampSec = baseUptime + 15.0,
                externalControllerConnected = false
            )
        )
        assertTrue(hub.isSessionActive)
    }

    // MARK: - Suite 11: P1-2 Duplicate Cached GPS Within Freshness Window & Jittery Background Timer

    @Test
    fun duplicateCachedGpsWithinFreshnessWindowAndJitteryTimerPreserve1HzTelemetry() {
        val hub = makeIsolatedHub()
        val baseWall = 1_766_604_000.0
        val baseUptime = 7000.0

        val cachedCoord = LiveTrackCoordinateSample(
            latitude = 31.2300,
            longitude = 121.4700,
            altitudeMeters = 15.0,
            fixUptimeSec = baseUptime,
            sampleTimestampSec = baseWall,
            isValidFix = true
        )
        for (tick in 0..15) {
            val elapsed = tick * 0.2
            val wall = baseWall + elapsed
            val uptime = baseUptime + elapsed
            val snap = makeSnapshot(
                speedKmh = 30.0 + elapsed,
                powerWatts = 1200.0 + elapsed * 50.0,
                voltageV = 74.0,
                altitudeMeters = 15.0,
                hasValidAltitude = true,
                altitudeSource = RideAltitudeSource.GPS,
                hasGPSFix = true,
                timestamp = wall
            )
            hub.ingestTelemetry(
                LiveRideTelemetryInput(
                    snapshot = snap,
                    monotonicUptimeSec = uptime,
                    wallTimestampSec = wall,
                    isStreaming = true,
                    isLiveSession = true,
                    gpsSpeedValid = true,
                    gpsAgeSeconds = elapsed,
                    ninebotBleConnected = true,
                    powerSource = TelemetryPowerSource.VEHICLE_BLE,
                    powerAgeSeconds = 0.1,
                    coordinateSample = cachedCoord,
                    vehiclePowerState = VehiclePowerState.POWERED_ON
                )
            )
        }

        val jitterSteps = listOf(0.8, 1.3, 2.2, 0.8, 1.3, 2.2)
        var cursor = 3.0
        for (step in jitterSteps) {
            cursor += step
            val wall = baseWall + cursor
            val uptime = baseUptime + cursor
            val snap = makeSnapshot(
                speedKmh = 34.0,
                powerWatts = 1300.0,
                voltageV = 73.8,
                altitudeMeters = 0.0,
                hasValidAltitude = false,
                altitudeSource = RideAltitudeSource.UNKNOWN,
                hasGPSFix = false,
                timestamp = wall
            )
            hub.ingestTelemetry(
                LiveRideTelemetryInput(
                    snapshot = snap,
                    monotonicUptimeSec = uptime,
                    wallTimestampSec = wall,
                    isStreaming = true,
                    isLiveSession = true,
                    gpsSpeedValid = false,
                    gpsAgeSeconds = cursor,
                    ninebotBleConnected = true,
                    powerSource = TelemetryPowerSource.VEHICLE_BLE,
                    powerAgeSeconds = 0.1,
                    coordinateSample = null,
                    vehiclePowerState = VehiclePowerState.POWERED_ON
                )
            )
        }

        val trip = hub.finalizeAndArchiveRecordedTrip(atTimestampSec = baseWall + cursor + 1.0, reason = "test_dup_gps")!!
        val phaseAPoints = trip.trackPoints.filter { it.timestamp <= baseWall + 3.05 }
        assertEquals(4, phaseAPoints.size)
        assertTrue(phaseAPoints[0].hasValidCoordinate)
        assertFalse(phaseAPoints[1].hasValidCoordinate)
        assertFalse(phaseAPoints[2].hasValidCoordinate)
        assertFalse(phaseAPoints[3].hasValidCoordinate)

        for (i in 1 until trip.trackPoints.size) {
            val dt = trip.trackPoints[i].timestamp - trip.trackPoints[i - 1].timestamp
            assertTrue("Expected dt >= 0.95s, got $dt", dt >= 0.95)
        }
        val phaseBPoints = trip.trackPoints.filter { it.timestamp > baseWall + 3.05 }
        assertTrue("Expected phaseBPoints in 4..9, got ${phaseBPoints.size}", phaseBPoints.size in 4..9)
    }

    // MARK: - Suite 12 (App): P2-3 Unified 3.0m Hysteresis Barometric + Source Switch Parity

    @Test
    fun unified3mHysteresisBarometricAndSourceSwitchLiveVsSplitParity() {
        val hub = makeIsolatedHub()
        val baseWall = 1_766_605_000.0
        val baseUptime = 7500.0

        val profile = listOf(
            20.0 to RideAltitudeSource.BAROMETRIC,
            21.5 to RideAltitudeSource.BAROMETRIC,
            23.2 to RideAltitudeSource.BAROMETRIC,
            25.0 to RideAltitudeSource.BAROMETRIC,
            26.7 to RideAltitudeSource.BAROMETRIC,
            25.0 to RideAltitudeSource.BAROMETRIC,
            23.3 to RideAltitudeSource.BAROMETRIC,
            23.3 to RideAltitudeSource.GPS,
            25.5 to RideAltitudeSource.GPS,
            27.3 to RideAltitudeSource.GPS
        )

        for ((i, step) in profile.withIndex()) {
            val wall = baseWall + i * 2.0
            val uptime = baseUptime + i * 2.0
            val coord = LiveTrackCoordinateSample(
                latitude = 31.2300 + i * 0.0002,
                longitude = 121.4700,
                altitudeMeters = step.first,
                fixUptimeSec = uptime,
                sampleTimestampSec = wall,
                isValidFix = true
            )
            val snap = makeSnapshot(
                speedKmh = 36.0,
                powerWatts = 1000.0,
                voltageV = 72.0,
                altitudeMeters = step.first,
                hasValidAltitude = true,
                altitudeSource = step.second,
                hasGPSFix = true,
                timestamp = wall
            )
            hub.ingestTelemetry(
                LiveRideTelemetryInput(
                    snapshot = snap,
                    monotonicUptimeSec = uptime,
                    wallTimestampSec = wall,
                    isStreaming = true,
                    isLiveSession = true,
                    gpsSpeedValid = true,
                    gpsAgeSeconds = 0.1,
                    ninebotBleConnected = true,
                    powerSource = TelemetryPowerSource.VEHICLE_BLE,
                    powerAgeSeconds = 0.1,
                    coordinateSample = coord,
                    vehiclePowerState = VehiclePowerState.POWERED_ON
                )
            )
        }

        val trip = hub.finalizeAndArchiveRecordedTrip(atTimestampSec = baseWall + 20.0, reason = "test_baro_parity")!!
        val splitReport = RideSplitAnalyzer.analyze(trip.toCoreTrip(), RideSplitConfig.create(splitLengthKm = 5.0))
        val splitGain = splitReport.segments.mapNotNull { it.elevationGainMeters }.sum()
        val splitLoss = splitReport.segments.mapNotNull { it.elevationLossMeters }.sum()

        assertEquals(10.7, trip.summary.elevationGainMeters ?: 0.0, 0.05)
        assertEquals(3.4, trip.summary.elevationLossMeters ?: 0.0, 0.05)
        assertEquals(trip.summary.elevationGainMeters ?: 0.0, splitGain, 0.05)
        assertEquals(trip.summary.elevationLossMeters ?: 0.0, splitLoss, 0.05)
    }

    private fun historyTrip(vararg samples: Triple<Int, Double, Int>) = RecordedTrip(
        schemaVersion = 1,
        summary = CustomTripArchiveSummary(
            id = "history", startedAt = 0.0, endedAt = 60.0, distanceKm = 0.3, durationSec = 60.0,
            maxSpeedKmh = 66.8, avgSpeedKmh = 18.0, peakPowerWatts = 500.0, peakRegenWatts = 0.0,
            consumedWh = 3.0, regenWh = 0.0, avgWhPerKm = 10.0, maxCellDeltaMv = 55,
            maxCellTempC = null, maxMosTempC = null, archiveReason = "manual",
            elevationGainMeters = 99.0, elevationLossMeters = 88.0, note = "original", updatedAt = 70.0
        ),
        trackPoints = samples.map { (time, speed, altitude) ->
            TripTrackPoint(time.toDouble(), 31.0, 121.0, altitude.toDouble(), speed, cellDeltaMv = 55)
        }
    )

    @Test
    fun historyRepairsIsolatedSpikesWithoutChangingArchiveOrTelemetry() {
        for (index in 0..2) {
            val samples = Array(3) { Triple(it, 20.0, 100) }
            samples[index] = Triple(index, 66.8, if (index == 2) 90 else 110)
            val original = historyTrip(*samples).copy(
                editLineage = TripEditLineage("edit", "split", 60.0, listOf("source"))
            )
            val digest = TripRecorderStore.localPersistenceDigestHexThrowing(original)
            val repaired = original.recalculatingHistoryMetrics()
            assertEquals(original.copy(summary = original.summary.copy(
                maxSpeedKmh = 20.0, elevationGainMeters = 0.0, elevationLossMeters = 0.0
            )), repaired)
            assertTrue(original.trackPoints === repaired.trackPoints)
            assertEquals(repaired, repaired.recalculatingHistoryMetrics())
            assertEquals(digest, TripRecorderStore.localPersistenceDigestHexThrowing(original))
        }
    }

    @Test
    fun historyNeverBorrowsSpikeWitnessesAcrossEditBoundaries() {
        val trip = historyTrip(
            Triple(0, 20.0, 100), Triple(1, 20.0, 100), Triple(2, 66.8, 108),
            Triple(3, 66.8, 108), Triple(4, 20.0, 116), Triple(5, 20.0, 116)
        ).copy(segments = listOf(
            TripSegmentDescriptor("a", null, 0.0, 2.0, 0, 3, 0.1, 2.0),
            TripSegmentDescriptor("b", null, 3.0, 5.0, 3, 3, 0.2, 2.0)
        ))
        val repaired = trip.recalculatingHistoryMetrics()
        assertEquals(20.0, repaired.summary.maxSpeedKmh, 0.0)
        assertEquals(0.0, repaired.summary.elevationGainMeters)
        assertEquals(0.0, repaired.summary.elevationLossMeters)
        assertEquals(trip.segments, repaired.segments)
    }

    @Test
    fun historyKeepsSustainedPeakAndRespectsStopsAndGaps() {
        val trip = historyTrip(
            Triple(0, 20.0, 10), Triple(1, 66.8, 11), Triple(2, 65.0, 14), Triple(3, 20.0, 15),
            Triple(4, 20.0, 25), Triple(5, 20.0, 21), Triple(6, 0.0, 20), Triple(7, 20.0, 16),
            Triple(21, 20.0, 26), Triple(22, 20.0, 29)
        ).copy(segments = listOf(
            TripSegmentDescriptor("a", null, 0.0, 3.0, 0, 4, 0.1, 3.0),
            TripSegmentDescriptor("b", null, 4.0, 22.0, 4, 6, 0.2, 4.0)
        ))
        val summary = trip.recalculatingHistoryMetrics().summary
        assertEquals(66.8, summary.maxSpeedKmh, 0.0)
        assertEquals(7.0, summary.elevationGainMeters)
        assertEquals(4.0, summary.elevationLossMeters)
    }

    @Test
    fun historyPreservesUnsupportedMetricsAndRebuildsElevationWithoutSpeed() {
        for (trip in listOf(
            historyTrip(), historyTrip(Triple(0, 20.0, 100)),
            historyTrip(Triple(0, 66.8, 0), Triple(1, 20.0, 0)),
            historyTrip(Triple(0, 20.0, 100), Triple(1, -1.0, 0), Triple(2, 20.0, 110)),
            historyTrip(Triple(0, 20.0, 100), Triple(10, 21.0, 110), Triple(10, 22.0, 115))
        )) assertEquals(trip, trip.recalculatingHistoryMetrics())

        val summary = historyTrip(
            Triple(0, -1.0, 20), Triple(1, -1.0, 4), Triple(2, -1.0, 24), Triple(3, -1.0, 21)
        ).recalculatingHistoryMetrics().summary
        assertEquals(66.8, summary.maxSpeedKmh, 0.0)
        assertEquals(4.0, summary.elevationGainMeters)
        assertEquals(3.0, summary.elevationLossMeters)
    }

    // MARK: - Suite 13: P2-4 Multi-<trkseg> GPX Export -> Import Regression

    @Test
    fun multiSegmentGpxExportImportPreventsCrossSegmentDistanceSpeedAndElevationPollution() {
        val baseTs = 1_766_606_000.0
        val points = listOf(
            TripTrackPoint(timestamp = baseTs + 0, latitude = 31.2300, longitude = 121.4700, altitudeMeters = 10.0, speedKmh = TripTrackPoint.MISSING_SPEED_SENTINEL),
            TripTrackPoint(timestamp = baseTs + 1, latitude = 31.2301, longitude = 121.4700, altitudeMeters = 10.5, speedKmh = TripTrackPoint.MISSING_SPEED_SENTINEL),
            TripTrackPoint(timestamp = baseTs + 2, latitude = 31.2302, longitude = 121.4700, altitudeMeters = 11.0, speedKmh = TripTrackPoint.MISSING_SPEED_SENTINEL),
            TripTrackPoint(timestamp = baseTs + 3, latitude = 0.0, longitude = 0.0, altitudeMeters = 0.0, speedKmh = 30.0, powerWatts = 1000.0),
            TripTrackPoint(timestamp = baseTs + 4, latitude = 0.0, longitude = 0.0, altitudeMeters = 0.0, speedKmh = 30.0, powerWatts = 1000.0),
            TripTrackPoint(timestamp = baseTs + 5, latitude = 31.2362, longitude = 121.4700, altitudeMeters = 39.0, speedKmh = TripTrackPoint.MISSING_SPEED_SENTINEL),
            TripTrackPoint(timestamp = baseTs + 6, latitude = 31.2363, longitude = 121.4700, altitudeMeters = 39.5, speedKmh = TripTrackPoint.MISSING_SPEED_SENTINEL),
            TripTrackPoint(timestamp = baseTs + 7, latitude = 31.2364, longitude = 121.4700, altitudeMeters = 40.0, speedKmh = TripTrackPoint.MISSING_SPEED_SENTINEL)
        )

        val summary = CustomTripArchiveSummary(
            id = "multi-seg-gpx-001",
            startedAt = baseTs,
            endedAt = baseTs + 7,
            distanceKm = 0.05,
            durationSec = 7.0,
            maxSpeedKmh = 40.0,
            avgSpeedKmh = 30.0,
            peakPowerWatts = 1000.0,
            peakRegenWatts = 0.0,
            consumedWh = 1.0,
            regenWh = 0.0,
            avgWhPerKm = null,
            maxCellDeltaMv = null,
            maxCellTempC = null,
            maxMosTempC = null,
            archiveReason = "test_multi_seg"
        )
        val original = RecordedTrip(summary = summary, trackPoints = points)

        val gpx = TripExportFormatter.makeGPX(original)
        val trksegCount = gpx.split("<trkseg>").size - 1
        assertEquals(2, trksegCount)

        val tempDir = File("/tmp/nd_multi_seg_gpx_${UUID.randomUUID()}")
        try {
            val store = TripRecorderStore(storageDir = tempDir, minimumDistanceKm = 0.0)
            val report = TripArchiveTransfer.importData(gpx.toByteArray(Charsets.UTF_8), "multi_seg.gpx", store)
            assertEquals(1, report.importedCount)
            val importedTrips = store.loadAll()
            assertEquals(1, importedTrips.size)
            val imported = importedTrips.first()

            // 1. Zero cross-segment distance
            assertTrue("Expected distanceKm < 0.08, got ${imported.summary.distanceKm}", imported.summary.distanceKm < 0.08)

            // 2. Zero cross-segment derived speed spike
            assertEquals(6, imported.trackPoints.size)
            assertEquals(0.0, imported.trackPoints[3].speedKmh, 1e-6)
            assertTrue("Expected maxSpeedKmh < 60.0, got ${imported.summary.maxSpeedKmh}", imported.summary.maxSpeedKmh < 60.0)

            // 3. Zero cross-segment elevation jump
            assertEquals(0.0, imported.summary.elevationGainMeters ?: 0.0, 1e-6)
            assertEquals(0.0, imported.summary.elevationLossMeters ?: 0.0, 1e-6)
        } finally {
            tempDir.deleteRecursively()
        }
    }

    // MARK: - Suite 14: Foreground Service Lifecycle Decoupled from Streaming

    @Test
    fun foregroundServiceLifecycleUnifiedTruthTableAndTransitions() {
        // 1. Unified keep-alive truth table: keepAliveEnabled && (isStreaming || navigationActive || vehicleRideActive)
        for (keepAlive in listOf(false, true)) {
            for (streaming in listOf(false, true)) {
                for (nav in listOf(false, true)) {
                    for (ride in listOf(false, true)) {
                        val expected = keepAlive && (streaming || nav || ride)
                        assertEquals(
                            "keepAlive=$keepAlive streaming=$streaming nav=$nav ride=$ride",
                            expected,
                            DashboardForegroundService.shouldKeepForegroundService(
                                keepAliveEnabled = keepAlive,
                                isStreaming = streaming,
                                navigationActive = nav,
                                vehicleRideActive = ride
                            )
                        )
                    }
                }
            }
        }

        // 2. Independent vehicle ride (no streaming, no nav) starts FGS
        val rideOnly = DashboardForegroundService.KeepAliveReasons(
            isStreaming = false,
            navigationActive = false,
            vehicleRideActive = true
        )
        assertEquals(
            DashboardRuntime.ForegroundServiceAction.START,
            DashboardRuntime.resolveForegroundServiceAction(
                keepAliveEnabled = true,
                reasons = rideOnly,
                serviceActiveOrPending = false,
                appForeground = true,
                hasLocationPermission = true,
                lastStartedWithLocation = false,
                previousReasons = null,
                backgroundStartDenied = false
            )
        )

        // 3. Stopping streaming mid-ride while vehicle ride is still active MUST keep FGS alive and update notification
        val streamingAndRide = DashboardForegroundService.KeepAliveReasons(
            isStreaming = true,
            navigationActive = false,
            vehicleRideActive = true
        )
        assertEquals(
            DashboardRuntime.ForegroundServiceAction.UPDATE_NOTIFICATION,
            DashboardRuntime.resolveForegroundServiceAction(
                keepAliveEnabled = true,
                reasons = rideOnly,
                serviceActiveOrPending = true,
                appForeground = false,
                hasLocationPermission = true,
                lastStartedWithLocation = true,
                previousReasons = streamingAndRide,
                backgroundStartDenied = false
            )
        )

        // 4. Stopping navigation while vehicle ride is still active MUST keep FGS alive and update notification
        val navAndRide = DashboardForegroundService.KeepAliveReasons(
            isStreaming = false,
            navigationActive = true,
            vehicleRideActive = true
        )
        assertEquals(
            DashboardRuntime.ForegroundServiceAction.UPDATE_NOTIFICATION,
            DashboardRuntime.resolveForegroundServiceAction(
                keepAliveEnabled = true,
                reasons = rideOnly,
                serviceActiveOrPending = true,
                appForeground = false,
                hasLocationPermission = true,
                lastStartedWithLocation = true,
                previousReasons = navAndRide,
                backgroundStartDenied = false
            )
        )

        // 5. Once archived (vehicleRideActive=false) and neither streaming nor navigation active -> STOP
        val idle = DashboardForegroundService.KeepAliveReasons()
        assertEquals(
            DashboardRuntime.ForegroundServiceAction.STOP,
            DashboardRuntime.resolveForegroundServiceAction(
                keepAliveEnabled = true,
                reasons = idle,
                serviceActiveOrPending = true,
                appForeground = false,
                hasLocationPermission = true,
                lastStartedWithLocation = true,
                previousReasons = rideOnly,
                backgroundStartDenied = false
            )
        )

        // 6. Disabling keepAliveEnabled releases FGS immediately even if riding
        assertEquals(
            DashboardRuntime.ForegroundServiceAction.STOP,
            DashboardRuntime.resolveForegroundServiceAction(
                keepAliveEnabled = false,
                reasons = rideOnly,
                serviceActiveOrPending = true,
                appForeground = true,
                hasLocationPermission = true,
                lastStartedWithLocation = true,
                previousReasons = rideOnly,
                backgroundStartDenied = false
            )
        )
    }

    @Test
    fun foregroundServiceRespectsBackgroundStartLimitsAndLocationPromotion() {
        val rideOnly = DashboardForegroundService.KeepAliveReasons(vehicleRideActive = true)

        // Background start once denied must NOT spam START retries on subsequent 1 Hz ticks while still in background
        assertEquals(
            DashboardRuntime.ForegroundServiceAction.NONE,
            DashboardRuntime.resolveForegroundServiceAction(
                keepAliveEnabled = true,
                reasons = rideOnly,
                serviceActiveOrPending = false,
                appForeground = false,
                hasLocationPermission = true,
                lastStartedWithLocation = false,
                previousReasons = null,
                backgroundStartDenied = true
            )
        )

        // Returning to foreground retries START even if previously denied in background
        assertEquals(
            DashboardRuntime.ForegroundServiceAction.START,
            DashboardRuntime.resolveForegroundServiceAction(
                keepAliveEnabled = true,
                reasons = rideOnly,
                serviceActiveOrPending = false,
                appForeground = true,
                hasLocationPermission = true,
                lastStartedWithLocation = false,
                previousReasons = null,
                backgroundStartDenied = true
            )
        )

        // Running FGS that lost LOCATION type in background is promoted when returning to foreground with permission
        assertEquals(
            DashboardRuntime.ForegroundServiceAction.UPGRADE_LOCATION,
            DashboardRuntime.resolveForegroundServiceAction(
                keepAliveEnabled = true,
                reasons = rideOnly,
                serviceActiveOrPending = true,
                appForeground = true,
                hasLocationPermission = true,
                lastStartedWithLocation = false,
                previousReasons = rideOnly,
                backgroundStartDenied = false,
                forceLocationUpgradeCheck = true
            )
        )

        // Android 14+ candidate fallback order keeps LOCATION separate from CONNECTED_DEVICE and ends in SPECIAL_USE
        val candidates = DashboardForegroundService.foregroundServiceTypeCandidates(
            sdkInt = Build.VERSION_CODES.UPSIDE_DOWN_CAKE,
            hasLocationPermission = true,
            hasConnectedDevicePermission = true
        )
        assertEquals(
            listOf(
                ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE or ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
            ),
            candidates
        )
    }

    @Test
    fun foregroundServicePowerLockPolicyKeepsWakeLockForRideAndNavWithoutHeartbeat() {
        val pastGraceMs = ReconnectBackoffPolicy.WAKE_LOCK_RELEASE_NO_HEARTBEAT_MS + 10_000L

        // 1. Independent vehicle ride (no streaming): WakeLock stays held past 60s without 5013 heartbeat; WifiLock stays off
        val rideOnlyLock = DashboardForegroundService.evaluatePowerLocks(
            reasons = DashboardForegroundService.KeepAliveReasons(vehicleRideActive = true),
            hasStreamHeartbeat = false,
            noHeartbeatElapsedMs = pastGraceMs
        )
        assertTrue(rideOnlyLock.holdWakeLock)
        assertFalse(rideOnlyLock.holdWifiLock)

        // 2. Navigation only: WakeLock stays held; WifiLock stays off
        val navOnlyLock = DashboardForegroundService.evaluatePowerLocks(
            reasons = DashboardForegroundService.KeepAliveReasons(navigationActive = true),
            hasStreamHeartbeat = false,
            noHeartbeatElapsedMs = pastGraceMs
        )
        assertTrue(navOnlyLock.holdWakeLock)
        assertFalse(navOnlyLock.holdWifiLock)

        // 3. Streaming + active vehicle ride, 5013 heartbeat missing > 60s: WifiLock released, WakeLock KEPT for ride
        val streamAndRideNoHb = DashboardForegroundService.evaluatePowerLocks(
            reasons = DashboardForegroundService.KeepAliveReasons(isStreaming = true, vehicleRideActive = true),
            hasStreamHeartbeat = false,
            noHeartbeatElapsedMs = pastGraceMs
        )
        assertTrue(streamAndRideNoHb.holdWakeLock)
        assertFalse(streamAndRideNoHb.holdWifiLock)

        // 4. Streaming only, 5013 heartbeat missing > 60s: both WakeLock and WifiLock released to save power
        val streamOnlyNoHb = DashboardForegroundService.evaluatePowerLocks(
            reasons = DashboardForegroundService.KeepAliveReasons(isStreaming = true),
            hasStreamHeartbeat = false,
            noHeartbeatElapsedMs = pastGraceMs
        )
        assertFalse(streamOnlyNoHb.holdWakeLock)
        assertFalse(streamOnlyNoHb.holdWifiLock)

        // 5. Streaming with active heartbeat: both WakeLock and WifiLock held
        val streamWithHb = DashboardForegroundService.evaluatePowerLocks(
            reasons = DashboardForegroundService.KeepAliveReasons(isStreaming = true),
            hasStreamHeartbeat = true,
            noHeartbeatElapsedMs = 0L
        )
        assertTrue(streamWithHb.holdWakeLock)
        assertTrue(streamWithHb.holdWifiLock)
    }

    // MARK: - Suite 15: 1 Hz Sampling Interval Jitter Tolerance Regression

    @Test
    fun oneHzSamplingJitterDoesNotDropPointsToHalfHzWhileTenHzRemainsThrottled() {
        val hub = makeIsolatedHub()
        val baseWall = 1_766_607_000.0
        val baseUptime = 8000.0

        // Phase A: 10 consecutive background 1 Hz ticks arriving slightly early (dt = 0.97s..0.99s)
        // with coordinate-less (0,0) BLE telemetry must ALL persist (no drop to 0.5 Hz).
        var wall = baseWall
        var uptime = baseUptime
        val jitterDts = listOf(0.0, 0.985, 0.97, 0.99, 0.98, 0.96, 0.995, 0.975, 0.985, 0.99)
        for (dt in jitterDts) {
            wall += dt
            uptime += dt
            val snap = makeSnapshot(
                speedKmh = 50.0,
                powerWatts = 1100.0,
                voltageV = 72.0,
                altitudeMeters = 0.0,
                hasValidAltitude = false,
                altitudeSource = RideAltitudeSource.UNKNOWN,
                hasGPSFix = false,
                timestamp = wall
            )
            hub.ingestTelemetry(
                LiveRideTelemetryInput(
                    snapshot = snap,
                    monotonicUptimeSec = uptime,
                    wallTimestampSec = wall,
                    isStreaming = false,
                    isLiveSession = true,
                    gpsSpeedValid = false,
                    gpsAgeSeconds = null,
                    ninebotBleConnected = true,
                    powerSource = TelemetryPowerSource.VEHICLE_BLE,
                    powerAgeSeconds = 0.1,
                    coordinateSample = null,
                    vehiclePowerState = VehiclePowerState.POWERED_ON
                )
            )
        }

        // Phase B: 10 Hz high-rate ticks over 1.0s (dt = 0.1s each) must still throttle to ~1 point,
        // NOT write 10 duplicate points.
        for (k in 1..10) {
            wall += 0.1
            uptime += 0.1
            val snap = makeSnapshot(
                speedKmh = 50.0,
                powerWatts = 1100.0,
                voltageV = 72.0,
                altitudeMeters = 0.0,
                hasValidAltitude = false,
                altitudeSource = RideAltitudeSource.UNKNOWN,
                hasGPSFix = false,
                timestamp = wall
            )
            hub.ingestTelemetry(
                LiveRideTelemetryInput(
                    snapshot = snap,
                    monotonicUptimeSec = uptime,
                    wallTimestampSec = wall,
                    isStreaming = false,
                    isLiveSession = true,
                    gpsSpeedValid = false,
                    gpsAgeSeconds = null,
                    ninebotBleConnected = true,
                    powerSource = TelemetryPowerSource.VEHICLE_BLE,
                    powerAgeSeconds = 0.1,
                    coordinateSample = null,
                    vehiclePowerState = VehiclePowerState.POWERED_ON
                )
            )
        }

        val trip = hub.finalizeAndArchiveRecordedTrip(atTimestampSec = wall + 1.0, reason = "test_1hz_jitter")!!
        // 10 jittered 1 Hz points + 1 throttled point from the 1.0s 10 Hz burst = 11 points
        assertEquals(11, trip.trackPoints.size)
        for (i in 1 until trip.trackPoints.size) {
            val dt = trip.trackPoints[i].timestamp - trip.trackPoints[i - 1].timestamp
            assertTrue("Expected dt >= 0.95s, got $dt", dt >= 0.95)
        }
    }
}

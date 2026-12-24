// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import com.zyfzsi.ninebotdash.core.bms.BMSTelemetry
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySnapshot
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySource
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.xml.sax.InputSource
import java.io.File
import java.io.StringReader
import java.util.UUID
import javax.xml.parsers.DocumentBuilderFactory

class CustomStage2TripAndHealthTests {

    // MARK: - #5 YYBMS Session Extremes

    @Test
    fun testYYBMSSessionExtremesTrackDeltaTempPowerAndCurrents() {
        val hub = CustomRideSessionHub()

        // Activate a real ride session first (inactive sessions must not accumulate session extremes).
        val startSnap = TelemetrySnapshot(
            telemetrySource = TelemetrySource.VEHICLE_BLE,
            bleConnected = true,
            speedKmh = 20.0
        )
        hub.ingestTelemetry(
            LiveRideTelemetryInput(snapshot = startSnap, monotonicUptimeSec = 99.0, wallTimestampSec = 99.0, isStreaming = true)
        )

        val bms1 = BMSTelemetry(
            packVoltageVolts = 76.0,
            currentAmps = -32.5, // discharging 32.5A
            dischargePowerWatts = 2470.0,
            deltaCellMillivolts = 28,
            temperaturesC = listOf(32.0, 35.5),
            mosfetTempC = 48.0,
            lastUpdatedUptimeSec = 100.0,
            powerUpdatedUptimeSec = 100.0
        )
        hub.updateBMSTelemetry(bms1, connected = true, atTimestampSec = 100.0, monotonicUptimeSec = 100.0)

        val bms2 = bms1.copy(
            currentAmps = 14.2, // regen / charging 14.2A
            dischargePowerWatts = -1080.0,
            deltaCellMillivolts = 64,
            temperaturesC = listOf(34.0, 41.2),
            mosfetTempC = 61.5,
            lastUpdatedUptimeSec = 102.0,
            powerUpdatedUptimeSec = 102.0
        )
        hub.updateBMSTelemetry(bms2, connected = true, atTimestampSec = 102.0, monotonicUptimeSec = 102.0)

        val ext = hub.currentSessionBMSExtremes()
        assertEquals(64, ext.maxCellDeltaMv)
        assertEquals(41.2, ext.maxCellTempC ?: 0.0, 0.01)
        assertEquals(61.5, ext.maxMosTempC ?: 0.0, 0.01)
        assertEquals(2470.0, ext.peakPowerWatts, 0.1)
        assertEquals(1080.0, ext.peakRegenWatts, 0.1)
        assertEquals(32.5, ext.peakDischargeCurrentA, 0.01)
        assertEquals(14.2, ext.peakChargeCurrentA, 0.01)

        hub.resetSession()
        val cleared = hub.currentSessionBMSExtremes()
        assertNull(cleared.maxCellDeltaMv)
        assertNull(cleared.maxCellTempC)
        assertNull(cleared.maxMosTempC)
        assertEquals(0.0, cleared.peakDischargeCurrentA, 0.001)
        assertEquals(0.0, cleared.peakChargeCurrentA, 0.001)
    }

    // MARK: - #6 Track Point Downsampling (1 Hz or >= 5m) & Filtering

    @Test
    fun testTrackPointDownsamplingByOneHzOrFiveMetersAndFiltersInvalidCoords() {
        val hub = CustomRideSessionHub(
            config = CustomRideSessionConfig(minimumArchiveDistanceKm = 0.10)
        )

        var bms = BMSTelemetry(
            deltaCellMillivolts = 35,
            dischargePowerWatts = 900.0,
            lastUpdatedUptimeSec = 1000.0,
            powerUpdatedUptimeSec = 1000.0
        )
        hub.updateBMSTelemetry(bms, connected = true, atTimestampSec = 1000.0, monotonicUptimeSec = 1000.0)

        // Null-island (0, 0) GPS is not treated as a valid coordinate, while fresh BLE/BMS telemetry
        // is preserved as a 1 Hz Schema v2 `(0, 0)` coordinate-less telemetry point.
        hub.updateLiveCoordinate(latitude = 0.0, longitude = 0.0, altitudeMeters = 10.0, fixUptimeSec = 1000.0)
        val s0 = TelemetrySnapshot(
            timestampMs = 1_000_000L,
            telemetrySource = TelemetrySource.VEHICLE_BLE,
            bleConnected = true,
            hasGPSFix = true,
            speedKmh = 36.0,
            tripDistanceKm = 0.0,
            isSimulated = false
        )
        hub.ingestTelemetry(LiveRideTelemetryInput(snapshot = s0, monotonicUptimeSec = 1000.0, isStreaming = true))
        assertEquals(0, hub.captureActiveDraftSnapshot()?.unflushedTrackPoints?.count { it.point.hasValidCoordinate })
        assertEquals(1, hub.currentSessionTrackPointCount)

        // Valid start point (Beijing) -> recorded immediately (#1 valid GPS)
        hub.updateLiveCoordinate(latitude = 39.904200, longitude = 116.407400, altitudeMeters = 43.0, fixUptimeSec = 1000.2, sampleTimestampSec = 1000.2)
        val s1 = s0.copy(timestampMs = 1_000_200L)
        hub.ingestTelemetry(LiveRideTelemetryInput(snapshot = s1, monotonicUptimeSec = 1000.2, isStreaming = true))
        assertEquals(1, hub.captureActiveDraftSnapshot()?.unflushedTrackPoints?.count { it.point.hasValidCoordinate })

        // 0.3s later and only ~1m away -> skipped
        hub.updateLiveCoordinate(latitude = 39.904209, longitude = 116.407400, altitudeMeters = 43.0, fixUptimeSec = 1000.5, sampleTimestampSec = 1000.5)
        val s2 = s1.copy(timestampMs = 1_000_500L)
        hub.ingestTelemetry(LiveRideTelemetryInput(snapshot = s2, monotonicUptimeSec = 1000.5, isStreaming = true))
        assertEquals(1, hub.captureActiveDraftSnapshot()?.unflushedTrackPoints?.count { it.point.hasValidCoordinate })

        // 0.6s later but moved ~11m (>= 5m) -> recorded (#2 valid GPS)
        hub.updateLiveCoordinate(latitude = 39.904300, longitude = 116.407400, altitudeMeters = 44.0, fixUptimeSec = 1000.8, sampleTimestampSec = 1000.8)
        val s3 = s2.copy(timestampMs = 1_000_800L)
        hub.ingestTelemetry(LiveRideTelemetryInput(snapshot = s3, monotonicUptimeSec = 1000.8, isStreaming = true))
        assertEquals(2, hub.captureActiveDraftSnapshot()?.unflushedTrackPoints?.count { it.point.hasValidCoordinate })

        // 1.1s later with fresh GPS fix at same spot (>= 1 Hz) -> recorded (#3 valid GPS)
        hub.updateLiveCoordinate(latitude = 39.904300, longitude = 116.407400, altitudeMeters = 44.0, fixUptimeSec = 1001.9, sampleTimestampSec = 1001.9)
        val s4 = s3.copy(timestampMs = 1_001_900L)
        hub.ingestTelemetry(LiveRideTelemetryInput(snapshot = s4, monotonicUptimeSec = 1001.9, isStreaming = true))
        assertEquals(3, hub.captureActiveDraftSnapshot()?.unflushedTrackPoints?.count { it.point.hasValidCoordinate })

        // Continue riding at 36 km/h for 12s without GPS coordinates -> 1 Hz `(0, 0)` BLE/BMS telemetry points recorded,
        // while valid GPS coordinate count stays strictly 3.
        hub.updateLiveCoordinate(latitude = null, longitude = null)
        for (sec in 2..14) {
            val t = 1000.0 + sec.toDouble()
            bms = bms.copy(lastUpdatedUptimeSec = t, powerUpdatedUptimeSec = t)
            hub.updateBMSTelemetry(bms, connected = true, atTimestampSec = t, monotonicUptimeSec = t)
            val s = s4.copy(timestampMs = (t * 1000.0).toLong())
            hub.ingestTelemetry(LiveRideTelemetryInput(snapshot = s, monotonicUptimeSec = t, isStreaming = true))
        }

        val countBeforeSim = hub.currentSessionTrackPointCount
        // Simulated frame must NOT append track points or pollute distance
        hub.updateLiveCoordinate(latitude = 39.905000, longitude = 116.407400, altitudeMeters = 44.0, fixUptimeSec = 1015.0, sampleTimestampSec = 1015.0)
        val sim = s4.copy(timestampMs = 1_015_000L, isSimulated = true)
        hub.ingestTelemetry(LiveRideTelemetryInput(snapshot = sim, monotonicUptimeSec = 1015.0, isStreaming = true))
        assertEquals(countBeforeSim, hub.currentSessionTrackPointCount)

        // Archive full recorded trip
        val recorded = hub.finalizeAndArchiveRecordedTrip(atTimestampSec = 1015.0, reason = "manual")
        assertNotNull(recorded)
        assertEquals(3, recorded?.trackPoints?.count { it.hasValidCoordinate })
        assertEquals(countBeforeSim - 3, recorded?.trackPoints?.count { !it.hasValidCoordinate })
        assertEquals(35, recorded?.trackPoints?.firstOrNull { it.hasValidCoordinate }?.cellDeltaMv)
        assertTrue((recorded?.summary?.distanceKm ?: 0.0) >= 0.12)
        assertEquals(0, hub.currentSessionTrackPointCount)
    }

    // MARK: - #6 Persistence, Legacy Compatibility & <100m Discard

    @Test
    fun testTripRecorderStorePersistsLoadsLegacyAndDiscardsShortMoves() {
        val tempDir = File(System.getProperty("java.io.tmpdir"), "NinebotDashStage2Tests_${UUID.randomUUID()}")
        try {
            val store = TripRecorderStore(storageDir = tempDir, minimumDistanceKm = 0.10)

            // Short move (0.05 km < 0.10 km) must be discarded
            val shortTrip = RecordedTrip(
                summary = CustomTripArchiveSummary(
                    id = "short-move",
                    startedAt = 1700000000.0,
                    endedAt = 1700000030.0,
                    distanceKm = 0.05,
                    durationSec = 30.0,
                    maxSpeedKmh = 8.0,
                    avgSpeedKmh = 6.0,
                    peakPowerWatts = 300.0,
                    peakRegenWatts = 0.0,
                    consumedWh = 1.5,
                    regenWh = 0.0,
                    avgWhPerKm = null,
                    maxCellDeltaMv = 18,
                    maxCellTempC = 28.0,
                    maxMosTempC = 32.0,
                    archiveReason = "manual"
                ),
                trackPoints = emptyList()
            )
            assertNull(store.save(shortTrip))
            assertTrue(store.loadAll().isEmpty())

            // Valid trip saved atomically
            val validTrip = RecordedTrip(
                summary = CustomTripArchiveSummary(
                    id = "trip-valid-001",
                    startedAt = 1700001000.0,
                    endedAt = 1700001600.0,
                    distanceKm = 4.2,
                    durationSec = 600.0,
                    maxSpeedKmh = 48.5,
                    avgSpeedKmh = 25.2,
                    peakPowerWatts = 2400.0,
                    peakRegenWatts = 850.0,
                    consumedWh = 145.0,
                    regenWh = 15.0,
                    avgWhPerKm = 31.0,
                    maxCellDeltaMv = 42,
                    maxCellTempC = 38.5,
                    maxMosTempC = 51.0,
                    archiveReason = "vehicle_powered_off"
                ),
                trackPoints = listOf(
                    TripTrackPoint(1700001000.0, 31.2304, 121.4737, 12.0, 20.0, 800.0, 22),
                    TripTrackPoint(1700001005.0, 31.2310, 121.4742, 12.5, 36.0, 1500.0, 38)
                )
            )
            val savedFile = store.save(validTrip)
            assertNotNull(savedFile)
            assertTrue(savedFile!!.exists())

            // Legacy Stage-1 summary-only JSON file + corrupted JSON file
            val legacySummary = CustomTripArchiveSummary(
                id = "legacy-001",
                startedAt = 1700000500.0,
                endedAt = 1700000800.0,
                distanceKm = 1.5,
                durationSec = 300.0,
                maxSpeedKmh = 32.0,
                avgSpeedKmh = 18.0,
                peakPowerWatts = 1100.0,
                peakRegenWatts = 300.0,
                consumedWh = 50.0,
                regenWh = 5.0,
                avgWhPerKm = 30.0,
                maxCellDeltaMv = 25,
                maxCellTempC = 33.0,
                maxMosTempC = 44.0,
                archiveReason = "ble_disconnected"
            )
            File(tempDir, "trip_legacy.json").writeText(legacySummary.toJsonString(), Charsets.UTF_8)
            File(tempDir, "broken.json").writeText("{corrupted json", Charsets.UTF_8)

            val loaded = store.loadAll()
            assertEquals(2, loaded.size)
            // Sorted newest-first
            assertEquals("trip-valid-001", loaded[0].id)
            assertEquals(2, loaded[0].trackPoints.size)
            assertEquals("legacy-001", loaded[1].id)
            assertTrue(loaded[1].trackPoints.isEmpty())

            // Delete works
            store.delete("trip-valid-001")
            val afterDelete = store.loadAll()
            assertEquals(1, afterDelete.size)
            assertEquals("legacy-001", afterDelete[0].id)
        } finally {
            tempDir.deleteRecursively()
        }
    }

    // MARK: - #6 GPX 1.1 & CSV Export Validation

    @Test
    fun testGPXAndCSVExportFormatAndXMLValidity() {
        val trip = RecordedTrip(
            summary = CustomTripArchiveSummary(
                id = "export-001",
                startedAt = 1700001000.0,
                endedAt = 1700001120.0,
                distanceKm = 1.25,
                durationSec = 120.0,
                maxSpeedKmh = 45.0,
                avgSpeedKmh = 37.5,
                peakPowerWatts = 2100.0,
                peakRegenWatts = 600.0,
                consumedWh = 42.0,
                regenWh = 4.0,
                avgWhPerKm = 30.4,
                maxCellDeltaMv = 44,
                maxCellTempC = 37.0,
                maxMosTempC = 49.0,
                archiveReason = "manual"
            ),
            trackPoints = listOf(
                TripTrackPoint(1700001000.0, 39.904200, 116.407400, 43.2, 28.5, 920.5, 24),
                TripTrackPoint(1700001002.0, 39.904500, 116.407900, 43.8, 45.0, -320.0, 44)
            )
        )

        // 1. GPX 1.1 XML validity via DocumentBuilderFactory
        val gpx = TripExportFormatter.makeGPX(trip, title = "九号 & 测速 <Test>")
        assertTrue(gpx.contains("<?xml version=\"1.0\" encoding=\"UTF-8\"?>"))
        assertTrue(gpx.contains("xmlns=\"http://www.topografix.com/GPX/1/1\""))
        assertTrue(gpx.contains("九号 &amp; 测速 &lt;Test&gt;"))
        assertTrue(gpx.contains("lat=\"39.904200\" lon=\"116.407400\""))
        assertTrue(gpx.contains("<nd:speed_kmh>28.50</nd:speed_kmh>"))
        assertTrue(gpx.contains("<nd:power_w>-320.0</nd:power_w>"))
        assertTrue(gpx.contains("<nd:cell_delta_mv>44</nd:cell_delta_mv>"))

        val factory = DocumentBuilderFactory.newInstance().apply { isNamespaceAware = true }
        val doc = factory.newDocumentBuilder().parse(InputSource(StringReader(gpx)))
        val trkpts = doc.getElementsByTagName("trkpt")
        assertEquals(2, trkpts.length)

        // 2. CSV structure & 8-column values
        val csv = TripExportFormatter.makeCSV(trip)
        val lines = csv.trim().split("\n")
        assertEquals(3, lines.size)
        assertEquals(
            "timestamp_iso,timestamp_unix,latitude,longitude,altitude_m,speed_kmh,power_w,cell_delta_mv",
            lines[0]
        )
        val cols1 = lines[1].split(",")
        assertEquals(8, cols1.size)
        assertEquals("39.904200", cols1[2])
        assertEquals("116.407400", cols1[3])
        assertEquals("28.50", cols1[5])
        assertEquals("920.5", cols1[6])
        assertEquals("24", cols1[7])

        // 3. File export round-trip
        val exportDir = File(System.getProperty("java.io.tmpdir"), "NinebotDashExportsTest_${UUID.randomUUID()}")
        try {
            val store = TripRecorderStore(storageDir = exportDir)
            val gpxFile = store.exportGPXFile(trip, exportDir)
            val csvFile = store.exportCSVFile(trip, exportDir)
            assertEquals("gpx", gpxFile.extension)
            assertEquals("csv", csvFile.extension)
            assertTrue(gpxFile.exists())
            assertTrue(csvFile.exists())
        } finally {
            exportDir.deleteRecursively()
        }
    }
}

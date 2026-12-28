// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import com.zyfzsi.ninebotdash.core.bms.BMSTelemetry
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySnapshot
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySource
import com.zyfzsi.ninebotdash.core.telemetry.TirePressureReading
import com.zyfzsi.ninebotdash.core.telemetry.VehicleGearReading
import com.zyfzsi.ninebotdash.core.telemetry.VehicleGearSource
import com.zyfzsi.ninebotdash.core.telemetry.WeatherReading
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.util.UUID

/**
 * Batch 5B unit tests:
 * 1. Schema v1 legacy JSON backward compatibility
 * 2. Schema v2 dimension collection in CustomRideSessionHub + JSON/GPX/CSV round-trip
 * 3. Plan B TripFolderSyncEngine bidirectional push/pull, freshness conflict resolution & idempotency
 * 4. Tombstone anti-resurrection & corrupted remote file isolation
 * 5. Cross-platform TripArchiveTransfer single JSON & TripBackupBundle (including simulated iOS payload)
 * 6. External GPX 1.1 XML import & deterministic ID idempotency
 */
class TripV2SyncAndTransferTest {

    private fun makeTempDir(prefix: String): File {
        val dir = File(System.getProperty("java.io.tmpdir"), "${prefix}_${UUID.randomUUID()}")
        dir.mkdirs()
        return dir
    }

    private fun makeSampleTrip(
        id: String,
        startedAt: Double = 1710000000.0,
        endedAt: Double = 1710000600.0,
        distanceKm: Double = 5.0,
        note: String? = null,
        updatedAt: Double? = null,
        schemaVersion: Int = RecordedTrip.CURRENT_SCHEMA_VERSION,
        trackPoints: List<TripTrackPoint> = listOf(
            TripTrackPoint(
                timestamp = startedAt,
                latitude = 31.230400,
                longitude = 121.473700,
                altitudeMeters = 12.0,
                speedKmh = 25.0,
                powerWatts = 850.0,
                cellDeltaMv = 20,
                voltageV = 79.2,
                currentA = -10.8,
                socPercent = 88,
                gearRaw = 2
            ),
            TripTrackPoint(
                timestamp = endedAt,
                latitude = 31.235000,
                longitude = 121.478000,
                altitudeMeters = 28.0,
                speedKmh = 42.0,
                powerWatts = 1950.0,
                cellDeltaMv = 36,
                voltageV = 77.6,
                currentA = -25.1,
                socPercent = 82,
                gearRaw = 3
            )
        )
    ): RecordedTrip {
        val summary = CustomTripArchiveSummary(
            id = id,
            startedAt = startedAt,
            endedAt = endedAt,
            distanceKm = distanceKm,
            durationSec = endedAt - startedAt,
            maxSpeedKmh = 48.0,
            avgSpeedKmh = 30.0,
            peakPowerWatts = 2400.0,
            peakRegenWatts = 650.0,
            consumedWh = 150.0,
            regenWh = 12.0,
            avgWhPerKm = 27.6,
            maxCellDeltaMv = 36,
            maxCellTempC = 36.5,
            maxMosTempC = 49.0,
            archiveReason = "manual",
            movingDurationSec = 520.0,
            movingAvgSpeedKmh = 34.6,
            elevationGainMeters = 18.5,
            elevationLossMeters = 6.0,
            startSocPercent = 88,
            endSocPercent = 82,
            startVoltageV = 79.2,
            endVoltageV = 77.6,
            peakDischargeCurrentA = 31.5,
            peakChargeCurrentA = 9.2,
            minFrontTireBar = 2.35,
            minRearTireBar = 2.55,
            weatherText = "晴",
            ambientTempC = 22.0,
            bmsConsumedAhDelta = 2.15,
            note = note,
            updatedAt = updatedAt
        )
        return RecordedTrip(
            schemaVersion = schemaVersion,
            summary = summary,
            trackPoints = trackPoints
        )
    }

    // MARK: - 1. Schema v1 Legacy JSON Backward Compatibility

    @Test
    fun testV1LegacyJsonDecodesWithoutDataLoss() {
        val v1Json = """
            {
              "schemaVersion": 1,
              "summary": {
                "id": "legacy-v1-trip",
                "startedAt": 1700001000.0,
                "endedAt": 1700001300.0,
                "distanceKm": 2.4,
                "durationSec": 300.0,
                "maxSpeedKmh": 40.0,
                "avgSpeedKmh": 28.8,
                "peakPowerWatts": 1800.0,
                "peakRegenWatts": 400.0,
                "consumedWh": 72.0,
                "regenWh": 6.0,
                "avgWhPerKm": 27.5,
                "maxCellDeltaMv": 28,
                "maxCellTempC": 34.0,
                "maxMosTempC": 45.0,
                "archiveReason": "vehicle_powered_off"
              },
              "trackPoints": [
                {
                  "timestamp": 1700001000.0,
                  "latitude": 39.9042,
                  "longitude": 116.4074,
                  "altitudeMeters": 43.0,
                  "speedKmh": 25.0,
                  "powerWatts": 900.0,
                  "cellDeltaMv": 22
                }
              ]
            }
        """.trimIndent()

        val decoded = TripRecorderStore.decodeValidTrip(v1Json.toByteArray(Charsets.UTF_8))
        assertNotNull(decoded)
        assertEquals(1, decoded!!.schemaVersion)
        assertEquals("legacy-v1-trip", decoded.id)
        assertEquals(2.4, decoded.summary.distanceKm, 0.001)
        assertNull(decoded.summary.movingDurationSec)
        assertNull(decoded.summary.elevationGainMeters)
        assertNull(decoded.summary.startSocPercent)
        assertNull(decoded.summary.note)
        assertNull(decoded.summary.updatedAt)
        assertEquals(1, decoded.trackPoints.size)
        assertNull(decoded.trackPoints[0].voltageV)
        assertNull(decoded.trackPoints[0].gearRaw)
        assertNull(decoded.trackPoints[0].cellDeltaSampleTimestamp)
    }

    // MARK: - 2. Schema v2 Collection, JSON Round-Trip, Note Update & GPX/CSV Exports

    @Test
    fun testV2SessionDimensionCollectionAndExportFormats() {
        val hub = CustomRideSessionHub(
            config = CustomRideSessionConfig(minimumArchiveDistanceKm = 0.05)
        )

        val bmsStart = BMSTelemetry(
            packVoltageVolts = 79.4,
            currentAmps = -28.0,
            socPercent = 90,
            remainingCapacityAh = 45.0,
            dischargePowerWatts = 2223.2,
            deltaCellMillivolts = 25,
            cellDeltaSampleTimestamp = 1710000099.875,
            temperaturesC = listOf(31.0, 33.0),
            mosfetTempC = 44.0,
            lastUpdatedUptimeSec = 100.0,
            powerUpdatedUptimeSec = 100.0
        )
        hub.updateBMSTelemetry(bmsStart, connected = true, atTimestampSec = 1710000100.0, monotonicUptimeSec = 100.0)

        // Frame 1: moving at 36 km/h, alt 10.0m, valid tire pressure & weather & gear
        hub.updateLiveCoordinate(31.2304, 121.4737, altitudeMeters = 10.0, fixUptimeSec = 100.0, sampleTimestampSec = 1710000100.0)
        val snap1 = TelemetrySnapshot(
            timestampMs = 1710000100_000L,
            telemetrySource = TelemetrySource.VEHICLE_BLE,
            bleConnected = true,
            hasGPSFix = true,
            speedKmh = 36.0,
            altitudeMeters = 10.0,
            vehicleBatteryPercent = 90,
            vehicleBatteryVoltage = 79.4,
            tirePressure = TirePressureReading(frontPressureBar = 2.40, rearPressureBar = 2.60, isSamplePreview = false),
            weather = WeatherReading(conditionText = "多云", temperatureC = 23.5),
            vehicleGear = VehicleGearReading(rawValue = 3, label = "S", source = VehicleGearSource.NINEBOT_BLE, isSamplePreview = false)
        )
        hub.ingestTelemetry(LiveRideTelemetryInput(snapshot = snap1, monotonicUptimeSec = 100.0, wallTimestampSec = 1710000100.0, isStreaming = true))

        // Ride for 12s climbing to 16.0m (+6.0m >= 3.0m) then descending to 11.2m (-4.8m >= 3.0m) with lower tire pressure 2.30 / 2.50
        for (sec in 1..12) {
            val u = 100.0 + sec
            val w = 1710000100.0 + sec
            val alt = if (sec <= 6) 10.0 + sec * 1.0 else 16.0 - (sec - 6) * 0.8
            val bmsStep = bmsStart.copy(
                packVoltageVolts = 78.2,
                currentAmps = if (sec == 10) 11.5 else -32.0,
                socPercent = 87,
                remainingCapacityAh = 44.2,
                dischargePowerWatts = if (sec == 10) -899.0 else 2500.0,
                lastUpdatedUptimeSec = u,
                powerUpdatedUptimeSec = u
            )
            hub.updateBMSTelemetry(bmsStep, connected = true, atTimestampSec = w, monotonicUptimeSec = u)
            hub.updateLiveCoordinate(31.2304 + sec * 0.0001, 121.4737, altitudeMeters = alt, fixUptimeSec = u, sampleTimestampSec = w)
            val snap = snap1.copy(
                timestampMs = (w * 1000.0).toLong(),
                altitudeMeters = alt,
                vehicleBatteryPercent = 87,
                vehicleBatteryVoltage = 78.2,
                tirePressure = TirePressureReading(frontPressureBar = 2.30, rearPressureBar = 2.50, isSamplePreview = false)
            )
            hub.ingestTelemetry(LiveRideTelemetryInput(snapshot = snap, monotonicUptimeSec = u, wallTimestampSec = w, isStreaming = true))
        }

        // Stopped for 3s (speed = 0.0 km/h -> must NOT add to movingDurationSec)
        for (sec in 13..15) {
            val u = 100.0 + sec
            val w = 1710000100.0 + sec
            val snapStop = snap1.copy(timestampMs = (w * 1000.0).toLong(), speedKmh = 0.0)
            hub.ingestTelemetry(LiveRideTelemetryInput(snapshot = snapStop, monotonicUptimeSec = u, wallTimestampSec = w, isStreaming = true))
        }

        val recorded = hub.finalizeAndArchiveRecordedTrip(atTimestampSec = 1710000115.0, reason = "manual")
        assertNotNull(recorded)
        val trip = recorded!!
        assertEquals(RecordedTrip.CURRENT_SCHEMA_VERSION, trip.schemaVersion)
        assertTrue((trip.summary.movingDurationSec ?: 0.0) in 11.5..12.5)
        assertTrue((trip.summary.movingAvgSpeedKmh ?: 0.0) > 30.0)
        assertTrue((trip.summary.elevationGainMeters ?: 0.0) >= 3.5)
        assertTrue((trip.summary.elevationLossMeters ?: 0.0) >= 2.0)
        assertEquals(90, trip.summary.startSocPercent)
        assertEquals(87, trip.summary.endSocPercent)
        assertEquals(79.4, trip.summary.startVoltageV ?: 0.0, 0.01)
        assertEquals(78.2, trip.summary.endVoltageV ?: 0.0, 0.01)
        assertEquals(32.0, trip.summary.peakDischargeCurrentA ?: 0.0, 0.01)
        assertEquals(11.5, trip.summary.peakChargeCurrentA ?: 0.0, 0.01)
        assertEquals(2.30, trip.summary.minFrontTireBar ?: 0.0, 0.01)
        assertEquals(2.50, trip.summary.minRearTireBar ?: 0.0, 0.01)
        assertEquals("多云", trip.summary.weatherText)
        assertEquals(23.5, trip.summary.ambientTempC ?: 0.0, 0.01)
        assertEquals(0.8, trip.summary.bmsConsumedAhDelta ?: 0.0, 0.05)
        assertEquals(3, trip.trackPoints.first().gearRaw)
        assertEquals(90, trip.trackPoints.first().socPercent)

        // Store round-trip + updateNote
        val tempDir = makeTempDir("TripV2RoundTrip")
        try {
            val store = TripRecorderStore(storageDir = tempDir, minimumDistanceKm = 0.05)
            store.save(trip)
            val updated = store.updateNote(trip.id, "  夜骑滨江测试  ", updatedAt = 1710009999.0)
            assertNotNull(updated)
            assertEquals("夜骑滨江测试", updated!!.summary.note)
            assertEquals(1710009999.0, updated.summary.updatedAt ?: 0.0, 0.01)

            val reloaded = store.loadAll().first()
            assertEquals("夜骑滨江测试", reloaded.summary.note)
            assertEquals(90, reloaded.summary.startSocPercent)
            val corePoints = reloaded.toCoreTrip().trackPoints
            assertEquals(1710000099.875, corePoints.first().cellDeltaSampleTimestamp)
            assertEquals(1710000099.875, corePoints.last { it.cellDeltaMv != null }.cellDeltaSampleTimestamp)
            assertEquals(2.30, reloaded.summary.minFrontTireBar ?: 0.0, 0.01)

            // Default CSV stays 8-column compatible; extended CSV is 12-column; GPX has v2 extensions
            val csvDefaultHeader = TripExportFormatter.makeCSV(reloaded).lines().first()
            assertEquals(8, csvDefaultHeader.split(",").size)
            val csvV2Header = TripExportFormatter.makeCSV(reloaded, includeExtendedV2Columns = true).lines().first()
            assertEquals(12, csvV2Header.split(",").size)
            assertTrue(csvV2Header.contains("voltage_v,current_a,soc_pct,gear_raw"))

            val summaryCsv = TripExportFormatter.makeSummaryCSV(reloaded)
            assertTrue(summaryCsv.contains("moving_duration_sec"))
            assertTrue(summaryCsv.contains("夜骑滨江测试"))

            val gpx = TripExportFormatter.makeGPX(reloaded)
            assertTrue(gpx.contains("<nd:moving_duration_sec>"))
            assertTrue(gpx.contains("<nd:note>夜骑滨江测试</nd:note>"))
            assertTrue(gpx.contains("<nd:voltage_v>"))
            assertTrue(gpx.contains("<nd:gear_raw>3</nd:gear_raw>"))
        } finally {
            tempDir.deleteRecursively()
        }
    }

    // MARK: - 3. Plan B Bidirectional Sync, Conflict Resolution & Idempotency

    @Test
    fun testFolderSyncBidirectionalConflictResolutionAndIdempotency() {
        val localDir = makeTempDir("SyncLocal")
        val remoteDir = makeTempDir("SyncRemote")
        try {
            val store = TripRecorderStore(storageDir = localDir, minimumDistanceKm = 0.05)
            val backend = FileSyncFolderBackend(remoteDir)

            val localOnly = makeSampleTrip(id = "trip-local-only", startedAt = 1710001000.0, endedAt = 1710001600.0)
            val remoteOnly = makeSampleTrip(id = "trip-remote-only", startedAt = 1710002000.0, endedAt = 1710002600.0)
            val conflictLocal = makeSampleTrip(
                id = "trip-conflict",
                startedAt = 1710003000.0,
                endedAt = 1710003600.0,
                note = "本地旧备注",
                updatedAt = 1710003700.0
            )
            val conflictRemoteNewer = conflictLocal.updatingNote("云端新备注", at = 1710004500.0)

            store.save(localOnly)
            store.save(conflictLocal)
            assertTrue(TripFolderSyncEngine.pushTrip(remoteOnly, backend))
            assertTrue(TripFolderSyncEngine.pushTrip(conflictRemoteNewer, backend))

            // 1st sync: push localOnly, pull remoteOnly, update local conflict with remote newer note
            val r1 = TripFolderSyncEngine.syncNow(store, backend, nowSec = 1710005000.0)
            assertEquals(1, r1.pushedCount)
            assertEquals(1, r1.pulledCount)
            assertEquals(1, r1.updatedLocalCount)
            assertEquals(0, r1.updatedRemoteCount)
            assertEquals(0, r1.failedCount)

            val loaded = store.loadAll().associateBy { it.id }
            assertEquals(3, loaded.size)
            assertEquals("云端新备注", loaded["trip-conflict"]?.summary?.note)
            assertTrue(File(remoteDir, "trip_trip-local-only.json").exists())

            // 2nd sync: 100% idempotent
            val r2 = TripFolderSyncEngine.syncNow(store, backend, nowSec = 1710005010.0)
            assertEquals(0, r2.totalChangedCount)
            assertEquals(3, r2.skippedCount)
            assertEquals(0, r2.failedCount)

            // Local edit note -> fresher updatedAt wins and updates remote
            store.updateNote("trip-conflict", "Android 二次修改", updatedAt = 1710006000.0)
            val r3 = TripFolderSyncEngine.syncNow(store, backend, nowSec = 1710006010.0)
            assertEquals(1, r3.updatedRemoteCount)
            assertEquals(0, r3.updatedLocalCount)
            val remoteDecoded = TripRecorderStore.decodeValidTrip(
                File(remoteDir, "trip_trip-conflict.json").readBytes()
            )
            assertEquals("Android 二次修改", remoteDecoded?.summary?.note)
        } finally {
            localDir.deleteRecursively()
            remoteDir.deleteRecursively()
        }
    }

    // MARK: - 4. Tombstone Anti-Resurrection & Corrupted File Isolation

    @Test
    fun testFolderSyncTombstoneAntiResurrectionAndCorruptedIsolation() {
        val localDir = makeTempDir("SyncTombLocal")
        val remoteDir = makeTempDir("SyncTombRemote")
        try {
            val store = TripRecorderStore(storageDir = localDir, minimumDistanceKm = 0.05)
            val backend = FileSyncFolderBackend(remoteDir)

            val doomed = makeSampleTrip(id = "trip-doomed", startedAt = 1710010000.0, endedAt = 1710010600.0)
            val healthy = makeSampleTrip(id = "trip-healthy", startedAt = 1710020000.0, endedAt = 1710020600.0)
            store.save(doomed)
            assertTrue(TripFolderSyncEngine.pushTrip(doomed, backend))
            assertTrue(TripFolderSyncEngine.pushTrip(healthy, backend))

            // Remote deletes doomed (Tombstone-first) and a corrupted JSON file is present in remote folder
            TripFolderSyncEngine.pushDeletion(doomed.id, backend, nowSec = 1710030000.0)
            File(remoteDir, "trip_corrupted.json").writeText("{not valid json!!!", Charsets.UTF_8)

            val report = TripFolderSyncEngine.syncNow(store, backend, nowSec = 1710030100.0)
            assertEquals(1, report.deletedLocalCount)
            assertEquals(1, report.pulledCount)
            assertEquals(1, report.failedCount)
            assertTrue(report.errors.any { it.contains("trip_corrupted.json") })

            // Local store has ONLY healthy; per-scope confirmed deletion prevents resurrection without polluting CustomTrips/Deleted/ (R2-01)
            val loadedIds = store.loadAll().map { it.id }
            assertEquals(listOf("trip-healthy"), loadedIds)
            val confirmedOutcome = TripSyncOutboxStore(localDir)
                .readConfirmedDeletionsOutcome(TripSyncOutboxStore.scopeIdFor(backend.scopeKey))
            assertTrue(confirmedOutcome is TripTombstoneReadOutcome.Loaded)
            assertTrue((confirmedOutcome as TripTombstoneReadOutcome.Loaded).sessionIds.contains("trip-doomed"))
            assertFalse(TripFolderSyncEngine.readLocalTombstones(localDir).contains("trip-doomed"))

            // Attempting to push doomed again must be blocked by remote tombstone
            assertFalse(TripFolderSyncEngine.pushTrip(doomed, backend))
        } finally {
            localDir.deleteRecursively()
            remoteDir.deleteRecursively()
        }
    }

    // MARK: - 5. Cross-Platform TripArchiveTransfer (Single JSON + iOS Bundle + Tombstone/Dedup)

    @Test
    fun testArchiveTransferSingleJsonAndCrossPlatformIosBundle() {
        val sourceDir = makeTempDir("TransferSrc")
        val targetDir = makeTempDir("TransferDst")
        try {
            val srcStore = TripRecorderStore(storageDir = sourceDir, minimumDistanceKm = 0.05)
            val dstStore = TripRecorderStore(storageDir = targetDir, minimumDistanceKm = 0.05)

            val t1 = makeSampleTrip(id = "trip-xplat-1", startedAt = 1710100000.0, endedAt = 1710100500.0, note = "来自 Android")
            val original = makeSampleTrip(id = "trip-xplat-2", startedAt = 1710200000.0, endedAt = 1710200500.0, note = "第二趟")
            val t2 = original.copy(
                trackPoints = original.trackPoints.map { it.copy(cellDeltaSampleTimestamp = it.timestamp - 0.125) },
                segments = TripSegmentDescriptor.buildFromSegmentIds(original.trackPoints, listOf(0, 1))
            )
            srcStore.save(t1)
            srcStore.save(t2)

            // 1. Export & import single JSON
            val singleBytes = TripArchiveTransfer.exportSingleTripJson(t1)
            val rSingle = TripArchiveTransfer.importData(singleBytes, fileName = "t1.json", store = dstStore)
            assertEquals("single_trip", rSingle.detectedFormat)
            assertEquals(1, rSingle.importedCount)
            assertEquals(0, rSingle.failedCount)

            // Re-importing same single JSON -> skippedDuplicateCount = 1
            val rDup = TripArchiveTransfer.importData(singleBytes, fileName = "t1.json", store = dstStore)
            assertEquals(1, rDup.skippedDuplicateCount)
            assertEquals(0, rDup.importedCount)

            // 2. Simulate iOS-exported .ndtrips.json bundle (sourcePlatform = "ios")
            val bundleBytes = TripArchiveTransfer.exportBackupBundleJson(
                store = srcStore,
                sourcePlatform = "ios",
                exportedAt = 1710300000.0
            )
            assertTrue(String(bundleBytes, Charsets.UTF_8).contains("\"sourcePlatform\": \"ios\""))

            // Mark t2 as tombstoned in dstStore -> skippedDeletedCount = 1 unless allowOverwrite = true
            TripFolderSyncEngine.writeLocalTombstone(t2.id, targetDir, nowSec = 1710250000.0)
            val rBundle = TripArchiveTransfer.importData(bundleBytes, fileName = "backup.ndtrips.json", store = dstStore, allowOverwrite = false)
            assertEquals("backup_bundle", rBundle.detectedFormat)
            assertEquals(1, rBundle.skippedDuplicateCount)
            assertEquals(1, rBundle.skippedDeletedCount)
            assertEquals(0, rBundle.importedCount)

            // With allowOverwrite = true, tombstoned t2 can be force-restored and t1 updated
            val rForce = TripArchiveTransfer.importData(bundleBytes, fileName = "backup.ndtrips.json", store = dstStore, allowOverwrite = true)
            assertEquals(1, rForce.updatedCount)
            assertEquals(1, rForce.importedCount)
            val restored = dstStore.loadAll()
            assertEquals(2, restored.size)
            val coreTrip = restored.single { it.id == t2.id }.toCoreTrip()
            assertEquals(setOf(0, 1), coreTrip.segmentStartIndices)
            assertEquals(1710199999.875, coreTrip.trackPoints.first().cellDeltaSampleTimestamp)
            assertEquals(1710200499.875, coreTrip.trackPoints.last().cellDeltaSampleTimestamp)

            // Corrupted payload is safely isolated
            val rBad = TripArchiveTransfer.importData("not-json-or-xml".toByteArray(Charsets.UTF_8), fileName = "bad.bin", store = dstStore)
            assertEquals(1, rBad.failedCount)
        } finally {
            sourceDir.deleteRecursively()
            targetDir.deleteRecursively()
        }
    }

    // MARK: - 6. External GPX 1.1 XML Import & Deterministic Idempotency

    @Test
    fun testExternalGpxImportAndIdempotency() {
        val tempDir = makeTempDir("GpxImport")
        try {
            val store = TripRecorderStore(storageDir = tempDir, minimumDistanceKm = 0.05)
            val gpxXml = """
                <?xml version="1.0" encoding="UTF-8"?>
                <gpx version="1.1" creator="ExternalTracker" xmlns="http://www.topografix.com/GPX/1/1" xmlns:nd="https://github.com/qbqb14159/NinebotDash9hao/gpx/1">
                  <metadata>
                    <name>外滩夜骑</name>
                    <extensions>
                      <nd:note>测试外部 GPX 导入</nd:note>
                    </extensions>
                  </metadata>
                  <trk>
                    <trkseg>
                      <trkpt lat="31.230400" lon="121.473700">
                        <ele>10.0</ele>
                        <time>2026-04-01T12:00:00.000Z</time>
                        <extensions>
                          <nd:speed_kmh>30.0</nd:speed_kmh>
                          <nd:power_w>1100.0</nd:power_w>
                          <nd:voltage_v>78.5</nd:voltage_v>
                          <nd:soc_pct>85</nd:soc_pct>
                        </extensions>
                      </trkpt>
                      <trkpt lat="31.231400" lon="121.473700">
                        <ele>13.0</ele>
                        <time>2026-04-01T12:00:15.000Z</time>
                        <extensions>
                          <nd:speed_kmh>35.0</nd:speed_kmh>
                          <nd:power_w>-250.0</nd:power_w>
                          <nd:voltage_v>78.1</nd:voltage_v>
                          <nd:soc_pct>84</nd:soc_pct>
                        </extensions>
                      </trkpt>
                    </trkseg>
                  </trk>
                </gpx>
            """.trimIndent()

            val r1 = TripArchiveTransfer.importData(
                data = gpxXml.toByteArray(Charsets.UTF_8),
                fileName = "bund_night.gpx",
                store = store
            )
            assertEquals("gpx", r1.detectedFormat)
            assertEquals(1, r1.importedCount)
            assertEquals(0, r1.failedCount)
            assertTrue(r1.importedIds.first().startsWith("gpx-"))

            val imported = store.loadAll().first()
            assertEquals("gpx_import", imported.summary.archiveReason)
            assertEquals("测试外部 GPX 导入", imported.summary.note)
            assertEquals(2, imported.trackPoints.size)
            assertTrue(imported.summary.distanceKm > 0.10)
            assertEquals(3.0, imported.summary.elevationGainMeters ?: 0.0, 0.1)
            assertEquals(85, imported.summary.startSocPercent)
            assertEquals(84, imported.summary.endSocPercent)
            assertEquals(1100.0, imported.summary.peakPowerWatts, 0.1)
            assertEquals(250.0, imported.summary.peakRegenWatts, 0.1)

            // Re-importing the exact same GPX must be 100% idempotent (deterministic FNV-1a ID)
            val r2 = TripArchiveTransfer.importData(
                data = gpxXml.toByteArray(Charsets.UTF_8),
                fileName = "bund_night.gpx",
                store = store
            )
            assertEquals(0, r2.importedCount)
            assertEquals(1, r2.skippedDuplicateCount)
            assertEquals(1, store.loadAll().size)
        } finally {
            tempDir.deleteRecursively()
        }
    }
}

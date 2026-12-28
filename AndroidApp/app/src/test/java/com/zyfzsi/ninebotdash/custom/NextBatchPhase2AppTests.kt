// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import com.zyfzsi.ninebotdash.core.custom.ParkingCaptureDecision
import com.zyfzsi.ninebotdash.core.custom.ParkingCaptureTrigger
import com.zyfzsi.ninebotdash.core.custom.ParkingLocationStorageState
import com.zyfzsi.ninebotdash.core.custom.PrivacyMaskingPolicy
import com.zyfzsi.ninebotdash.core.custom.PrivacyZone
import com.zyfzsi.ninebotdash.core.custom.RideSidecarKeyValueStorage
import com.zyfzsi.ninebotdash.core.custom.RideTripOdometerSnapshot
import com.zyfzsi.ninebotdash.core.custom.RideTripSidecarMetadata
import com.zyfzsi.ninebotdash.core.custom.RideTripSidecarStore
import com.zyfzsi.ninebotdash.core.custom.TripManualMarker
import com.zyfzsi.ninebotdash.core.custom.TripManualMarkerKind
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.io.IOException
import java.util.UUID

private class Phase2FaultTripFileSystem : TripFileSystem {
    private val base = DefaultTripFileSystem()
    private val lock = Any()

    var writeAtomicHook: ((File, ByteArray) -> Unit)? = null
    var readDataHook: ((File) -> Unit)? = null

    override fun createDirectory(dir: File, fileProtection: Boolean) = base.createDirectory(dir, fileProtection)
    override fun writeAtomic(data: ByteArray, to: File, fileProtection: Boolean) {
        synchronized(lock) { writeAtomicHook }?.invoke(to, data)
        base.writeAtomic(data, to, fileProtection)
    }
    override fun appendAndSync(data: ByteArray, to: File, fileProtection: Boolean) = base.appendAndSync(data, to, fileProtection)
    override fun truncateFile(file: File, toLength: Long) = base.truncateFile(file, toLength)
    override fun readData(from: File): ByteArray {
        synchronized(lock) { readDataHook }?.invoke(from)
        return base.readData(from)
    }
    override fun contentsOfDirectory(dir: File): List<File> = base.contentsOfDirectory(dir)
    override fun probeFileExistence(file: File): FileExistenceOutcome = base.probeFileExistence(file)
    override fun fileExists(file: File): Boolean = base.fileExists(file)
    override fun removeItem(file: File) = base.removeItem(file)
    override fun moveItem(from: File, to: File) = base.moveItem(from, to)
}

private class InMemoryKeyValueStore : RideSidecarKeyValueStorage {
    private val map = LinkedHashMap<String, String>()
    override fun getString(key: String): String? = synchronized(map) { map[key] }
    override fun putString(key: String, value: String) = synchronized(map) { map[key] = value }
}

/**
 * Android Batch 2 (`:app`) end-to-end verification tests for F05, F06, and F07.
 * Strictly uses isolated `java.io.tmpdir` directories and synthetic data.
 */
class NextBatchPhase2AppTests {

    private lateinit var tempDir: File

    @Before
    fun setUp() {
        val base = File(System.getProperty("java.io.tmpdir"))
        tempDir = File(base, "NinebotDashPhase2Tests-${UUID.randomUUID()}")
        assertTrue(tempDir.mkdirs())
    }

    @After
    fun tearDown() {
        if (::tempDir.isInitialized) {
            BackupRestoreSyncGate.resetForTesting(tempDir)
            tempDir.deleteRecursively()
        }
    }

    private fun makeSyntheticTrip(
        id: String,
        startedAt: Double = 1_700_000_000.0,
        pointCount: Int = 30,
        baseLat: Double = 31.2000,
        accuracyMeters: Double? = 6.5,
        distanceKm: Double = 3.2
    ): RecordedTrip {
        val pts = (0 until pointCount).map { i ->
            TripTrackPoint(
                timestamp = startedAt + i * 10.0,
                latitude = baseLat + i * 0.0010,
                longitude = 121.4700,
                altitudeMeters = 12.0,
                speedKmh = 36.0,
                powerWatts = 720.0,
                horizontalAccuracyMeters = accuracyMeters
            )
        }
        return RecordedTrip(
            summary = CustomTripArchiveSummary(
                id = id,
                startedAt = startedAt,
                endedAt = startedAt + (pointCount - 1) * 10.0,
                durationSec = (pointCount - 1) * 10.0,
                distanceKm = distanceKm,
                avgSpeedKmh = 36.0,
                maxSpeedKmh = 42.0,
                consumedWh = distanceKm * 20.0,
                regenWh = 2.0,
                avgWhPerKm = 20.0,
                peakPowerWatts = 950.0,
                peakRegenWatts = 150.0,
                maxCellDeltaMv = 15,
                maxCellTempC = 32.0,
                maxMosTempC = 38.0,
                archiveReason = "manual"
            ),
            trackPoints = pts
        )
    }

    // =========================================================================
    // F05: ParkingLocationStore — Per-Vehicle Isolation, Real Accuracy, Anti-Overwrite, Fail-Closed
    // =========================================================================

    @Test
    fun f05_perVehicleIsolationRealAccuracyTimestampGuardAndFailClosedStorage() {
        val fs = Phase2FaultTripFileSystem()
        val store = ParkingLocationStore(storageDir = tempDir, fileSystem = fs)
        assertEquals(ParkingLocationStorageState.Healthy, store.storageState)

        // 1. Trip WITHOUT real horizontalAccuracyMeters MUST be rejected (never fabricate default accuracy)
        val tripNoAcc = makeSyntheticTrip("t-no-acc", accuracyMeters = null)
        val candNoAcc = parkingCaptureCandidateFromRecordedTrip(tripNoAcc, vehicleKey = "veh-A", vehicleName = "M95c")!!
        val (decNoAcc, outNoAcc) = store.recordFromCandidate(ParkingCaptureTrigger.RIDE_ARCHIVED, candNoAcc)
        assertTrue(decNoAcc is ParkingCaptureDecision.Rejected)
        assertNull(outNoAcc)
        assertTrue(store.allRecords().isEmpty())

        // 2. Two vehicles saved independently without cross-overwrite
        val tripA = makeSyntheticTrip("t-veh-a", startedAt = 1_700_001_000.0, baseLat = 31.2100, accuracyMeters = 8.0)
        val tripB = makeSyntheticTrip("t-veh-b", startedAt = 1_700_002_000.0, baseLat = 31.2500, accuracyMeters = 12.0)
        val candA = parkingCaptureCandidateFromRecordedTrip(tripA, vehicleKey = "veh-A", vehicleName = "M95c")!!
        val candB = parkingCaptureCandidateFromRecordedTrip(tripB, vehicleKey = "veh-B", vehicleName = "E110L")!!
        assertEquals(ParkingLocationSaveOutcome.SAVED, store.recordFromCandidate(ParkingCaptureTrigger.RIDE_ARCHIVED, candA).second)
        assertEquals(ParkingLocationSaveOutcome.SAVED, store.recordFromCandidate(ParkingCaptureTrigger.RIDE_ARCHIVED, candB).second)
        assertEquals(2, store.allRecords().size)
        assertEquals(31.2390, store.recordForVehicle("veh-A")!!.latitudeWGS84, 1e-4)
        assertEquals(31.2790, store.recordForVehicle("veh-B")!!.latitudeWGS84, 1e-4)

        // 3. Older trip timestamp MUST NOT overwrite newer parking spot for veh-A
        val olderTripA = makeSyntheticTrip("t-veh-a-old", startedAt = 1_699_000_000.0, baseLat = 31.1000, accuracyMeters = 5.0)
        val candOldA = parkingCaptureCandidateFromRecordedTrip(olderTripA, vehicleKey = "veh-A", vehicleName = "M95c")!!
        assertEquals(ParkingLocationSaveOutcome.IGNORED_OLDER, store.recordFromCandidate(ParkingCaptureTrigger.RIDE_ARCHIVED, candOldA).second)
        assertEquals(31.2390, store.recordForVehicle("veh-A")!!.latitudeWGS84, 1e-4)

        // 4. ENOSPC write failure must not corrupt in-memory state
        fs.writeAtomicHook = { _, _ -> throw IOException("No space left on device") }
        var threw = false
        try {
            store.saveManualOverride("veh-A", "M95c", 31.3000, 121.5000, 5.0, parkedAt = 1_700_010_000.0)
        } catch (_: ParkingLocationStoreError) {
            threw = true
        }
        assertTrue(threw)
        assertEquals(31.2390, store.recordForVehicle("veh-A")!!.latitudeWGS84, 1e-4)
        fs.writeAtomicHook = null

        // 5. Corrupted file enters fail-closed state and refuses overwrite
        val corruptDir = File(tempDir, "parking-corrupt").apply { mkdirs() }
        File(corruptDir, ParkingLocationStore.FILE_NAME).writeText("{corrupted-json")
        val corruptStore = ParkingLocationStore(storageDir = corruptDir)
        assertTrue(corruptStore.storageState is ParkingLocationStorageState.Corrupted)
        var blockedWrite = false
        try {
            corruptStore.saveManualOverride("veh-X", "X", 31.2, 121.4, 10.0)
        } catch (_: ParkingLocationStoreError.StorageUnavailable) {
            blockedWrite = true
        }
        assertTrue(blockedWrite)
        assertEquals("{corrupted-json", File(corruptDir, ParkingLocationStore.FILE_NAME).readText())
    }

    // =========================================================================
    // F06: PrivacyZoneStore + Real GPX/CSV Masked Export + Fail-Closed + Separation from Private Backup
    // =========================================================================

    @Test
    fun f06_realGpxCsvMaskedExportsHideCustomZoneAndStartEndFailClosedAndStaySeparateFromFullBackup() {
        val storeDir = File(tempDir, "f06-trips").apply { mkdirs() }
        val exportDir = File(tempDir, "f06-exports").apply { mkdirs() }
        val recorder = TripRecorderStore(storageDir = storeDir)
        val privacyStore = PrivacyZoneStore(storageDir = storeDir)

        // Add custom privacy zone at midpoint (31.2150, 121.4700), radius 500m
        val homeZone = privacyStore.upsertZone(
            PrivacyZone(
                id = "zone-home-secret",
                name = "我家小区秘密坐标",
                centerLatitude = 31.2150,
                centerLongitude = 121.4700,
                radiusMeters = 500.0,
                isEnabled = true
            )
        )
        assertEquals(1, privacyStore.allZones().size)

        val trip = makeSyntheticTrip("trip-f06-export", pointCount = 35, baseLat = 31.2000) // 31.2000..31.2340
        recorder.save(trip, bypassMinimumDistance = true)

        val policy = PrivacyMaskingPolicy(
            maskStartEndRegion = true,
            startEndRadiusMeters = 300.0,
            customZones = privacyStore.allZones(),
            isStorageHealthy = privacyStore.storageState.isHealthy
        )

        // 1. Real GPX masked export: must split into 2 <trkseg> and NEVER contain 31.2150 or 31.2000 or zone name
        val gpxFile = recorder.exportMaskedGPXFile(trip, policy, exportDir).getOrThrow()
        val gpxText = gpxFile.readText()
        assertTrue(gpxText.contains("<trkseg>"))
        val trksegCount = Regex("<trkseg>").findAll(gpxText).count()
        assertEquals("Track crossing custom privacy circle must split into 2 <trkseg>", 2, trksegCount)
        assertFalse("Hidden custom zone midpoint coordinate leaked into GPX!", gpxText.contains("31.2150"))
        assertFalse("Start 300m coordinate leaked into GPX!", gpxText.contains("31.2000"))
        assertFalse("Privacy zone name leaked into GPX!", gpxText.contains("我家小区秘密坐标"))

        // 2. Real CSV masked export: must contain segment_index 0 & 1 and NEVER leak hidden coords or zone name
        val csvFile = recorder.exportMaskedCSVFile(trip, policy, exportDir).getOrThrow()
        val csvText = csvFile.readText()
        assertTrue(csvText.contains("segment_index"))
        assertFalse("Hidden custom zone midpoint coordinate leaked into CSV!", csvText.contains("31.2150"))
        assertFalse("Start 300m coordinate leaked into CSV!", csvText.contains("31.2000"))
        assertFalse("Privacy zone name leaked into CSV!", csvText.contains("我家小区秘密坐标"))

        // 3. Fail-Closed when privacy storage is unhealthy -> GPX & CSV export MUST fail (never fall back to unmasked!)
        val unhealthyPolicy = policy.copy(isStorageHealthy = false)
        assertTrue(recorder.exportMaskedGPXFile(trip, unhealthyPolicy, exportDir).isFailure)
        assertTrue(recorder.exportMaskedCSVFile(trip, unhealthyPolicy, exportDir).isFailure)

        // 4. Fail-Closed when entire track is inside a huge privacy circle -> MUST fail
        val allHiddenPolicy = PrivacyMaskingPolicy(
            maskStartEndRegion = true,
            customZones = listOf(homeZone.copy(radiusMeters = 5000.0)),
            isStorageHealthy = true
        )
        assertTrue(recorder.exportMaskedGPXFile(trip, allHiddenPolicy, exportDir).isFailure)
        assertTrue(recorder.exportMaskedCSVFile(trip, allHiddenPolicy, exportDir).isFailure)

        // 5. Private full `.ndtrips.json` backup stays separate: preserves full unmasked track AND never exports privacy zone config!
        val fullBackupBytes = TripArchiveTransfer.exportBackupBundleJson(store = recorder)
        val fullBackupText = fullBackupBytes.toString(Charsets.UTF_8)
        assertTrue("Private full backup preserves unmasked coordinates", fullBackupText.contains("31.215"))
        assertFalse("Privacy zone config MUST NEVER be exported into .ndtrips.json!", fullBackupText.contains("我家小区秘密坐标"))
        assertFalse("Privacy zone ID MUST NEVER be exported into .ndtrips.json!", fullBackupText.contains("zone-home-secret"))
    }

    // =========================================================================
    // F07: Cross-Platform iOS<->Android v2 Bundle, 6 Categories, GPX/CSV, Malformed JSON
    // =========================================================================

    @Test
    fun f07_crossPlatformIosV2BundleBidirectionalRoundtripSixCategoriesGpxCsvAndMalformedJsonGuard() {
        val storeDir = File(tempDir, "f07-cross").apply { mkdirs() }
        val recorder = TripRecorderStore(storageDir = storeDir)
        val sidecarStore = RideTripSidecarStore(InMemoryKeyValueStore())
        val markerStore = TripManualMarkerStore(storageDir = storeDir, debounceIntervalSec = 0.0)
        val vehicleStore = VehicleProfileRegistryStore(storageDir = storeDir)

        try {
            // Seed local state:
            // - trip-dup: exact duplicate
            // - trip-conflict: same ID, different distance
            // - trip-deleted: deleted tombstone in Deleted/
            val tripDup = makeSyntheticTrip("trip-dup", startedAt = 1_700_010_000.0, distanceKm = 2.5)
            val tripConflictLocal = makeSyntheticTrip("trip-conflict", startedAt = 1_700_020_000.0, distanceKm = 2.0)
            recorder.save(tripDup, bypassMinimumDistance = true)
            recorder.save(tripConflictLocal, bypassMinimumDistance = true)
            TripFolderSyncEngine.writeLocalTombstone("trip-deleted", storeDir)

            // Construct a realistic iOS-authored v2 `.ndtrips.json` bundle with trips, sidecars (incl. odometerSnapshot),
            // manualMarkers, vehicleProfiles, AND a non-object corrupted element in trips array!
            val tripNewIos = makeSyntheticTrip("trip-ios-new", startedAt = 1_700_030_000.0, distanceKm = 5.4, accuracyMeters = 4.2)
            val tripConflictIos = makeSyntheticTrip("trip-conflict", startedAt = 1_700_020_000.0, distanceKm = 4.8)
            val tripDeletedIos = makeSyntheticTrip("trip-deleted", startedAt = 1_700_040_000.0, distanceKm = 3.1)

            val iosJson = """
            {
              "bundleVersion": 2,
              "exportedAt": 1700050000.0,
              "sourcePlatform": "ios",
              "deletedSessionIds": ["ios-remote-del-1"],
              "vehicleProfiles": {"veh-ios-1": "九号 M95c iOS"},
              "sidecars": {
                "trip-ios-new": {
                  "tags": ["通勤", "跨端"],
                  "vehicleSnapshotName": "九号 M95c iOS",
                  "batteryNominalWh": 3600.0,
                  "odometerSnapshot": {
                    "gpsDistanceKm": 5.4,
                    "calibratedDistanceKm": 5.45,
                    "multiplier": 1.009,
                    "source": "gps_calibrated"
                  }
                }
              },
              "manualMarkers": [
                {
                  "id": "marker-ios-1",
                  "tripId": "trip-ios-new",
                  "timestamp": 1700030050.0,
                  "kind": "scenic",
                  "note": "来自 iOS 的打卡点",
                  "createdAt": 1700030050.0,
                  "updatedAt": 1700030050.0
                }
              ],
              "trips": [
                ${TripJsonCodec.encodeRecordedTrip(tripNewIos)},
                ${TripJsonCodec.encodeRecordedTrip(tripDup)},
                ${TripJsonCodec.encodeRecordedTrip(tripConflictIos)},
                ${TripJsonCodec.encodeRecordedTrip(tripDeletedIos)},
                12345,
                "not-an-object"
              ]
            }
            """.trimIndent()

            // 1. Read-only inspection classifies all categories without crashing on non-object JSON items!
            val preview = BackupRestorePreviewEngine.inspectBackup(
                data = iosJson.toByteArray(Charsets.UTF_8),
                fileName = "ios_export.ndtrips.json",
                store = recorder,
                sidecarStore = sidecarStore,
                manualMarkerStore = markerStore
            )
            assertEquals("ios", preview.sourcePlatform)
            assertEquals(2, preview.bundleVersion)
            assertEquals(1, preview.newItems.size)
            assertEquals("trip-ios-new", preview.newItems.first().id)
            assertEquals(1, preview.exactDuplicateItems.size)
            assertEquals(1, preview.idConflictItems.size)
            assertEquals(1, preview.deletedLocallyItems.size)
            assertEquals(2, preview.corruptedOrUnsupportedItems.size)

            // 2. Default safe restore imports ONLY NEW (never silently overwrites trip-conflict or resurrects trip-deleted)
            val safeExec = BackupRestorePreviewEngine.executeRestore(
                preview = preview,
                plan = BackupRestorePlan.DEFAULT_SAFE,
                store = recorder,
                sidecarStore = sidecarStore,
                manualMarkerStore = markerStore,
                vehicleProfileStore = vehicleStore
            )
            assertTrue(safeExec.committed)
            assertEquals(1, safeExec.importedCount)
            assertEquals(0, safeExec.overwrittenCount)
            // Conflict trip untouched at local 2.0 km
            val localConflictAfter = (recorder.findValidFormalTrip("trip-conflict") as TripFileReadOutcome.Valid).value
            assertEquals(2.0, localConflictAfter.summary.distanceKm, 1e-4)
            // Deleted trip still deleted
            assertTrue(recorder.findValidFormalTrip("trip-deleted") is TripFileReadOutcome.NotFound)
            // iOS sidecar (incl. tags + odometerSnapshot), marker, and vehicleProfile all restored!
            val restoredSidecar = sidecarStore.metadata("trip-ios-new")
            assertEquals(listOf("通勤", "跨端"), restoredSidecar.tags)
            assertEquals("九号 M95c iOS", restoredSidecar.vehicleSnapshotName)
            assertNotNull(restoredSidecar.odometerSnapshot)
            assertEquals(1, markerStore.markersForTripId("trip-ios-new").size)
            assertEquals("来自 iOS 的打卡点", markerStore.markersForTripId("trip-ios-new").first().note)
            assertEquals("九号 M95c iOS", vehicleStore.rawProfile("veh-ios-1"))

            // 3. Re-export from Android via official TripArchiveTransfer and re-inspect cleanly (bidirectional roundtrip!)
            val androidExportBytes = TripArchiveTransfer.exportBackupBundleJson(
                store = recorder,
                sidecarStore = sidecarStore,
                manualMarkerStore = markerStore,
                vehicleProfiles = vehicleStore.allProfiles(),
                bundleVersion = ExtendedTripBackupBundle.MAX_SUPPORTED_BUNDLE_VERSION
            )
            val reInspect = BackupRestorePreviewEngine.inspectBackup(
                data = androidExportBytes,
                fileName = "android_roundtrip.ndtrips.json",
                store = recorder,
                sidecarStore = sidecarStore,
                manualMarkerStore = markerStore
            )
            assertEquals("android", reInspect.sourcePlatform)
            assertEquals(2, reInspect.bundleVersion)
            assertEquals(0, reInspect.corruptedOrUnsupportedItems.size)
            assertEquals("九号 M95c iOS", reInspect.vehicleProfilesInBackup["VEH-IOS-1"])
            assertTrue(reInspect.manualMarkersInBackup.any { it.id == "marker-ios-1" })

            // 4. GPX & CSV read-only preview both succeed cleanly
            val exportTmpDir = File(tempDir, "f07-gpx-csv").apply { mkdirs() }
            val gpxBytes = recorder.exportGPXFile(tripNewIos, exportTmpDir).readBytes()
            val gpxPreview = BackupRestorePreviewEngine.inspectBackup(gpxBytes, "route.gpx", recorder)
            assertEquals("gpx", gpxPreview.detectedFormat)
            assertEquals(1, gpxPreview.totalTripCount)

            val csvBytes = recorder.exportCSVFile(tripNewIos, exportTmpDir).readBytes()
            val csvPreview = BackupRestorePreviewEngine.inspectBackup(csvBytes, "route.csv", recorder)
            assertEquals("csv", csvPreview.detectedFormat)
            assertEquals(1, csvPreview.totalTripCount)
        } finally {
            markerStore.shutdown()
        }
    }

    // =========================================================================
    // F07: Deleted Trip Restore Assigns New UUID & Survives Cloud Sync Without Resurrection
    // =========================================================================

    @Test
    fun f07_restoreDeletedTripAssignsDeterministicNewUuidAndSurvivesCloudSync() {
        val storeDir = File(tempDir, "f07-del-sync").apply { mkdirs() }
        val remoteDir = File(tempDir, "f07-remote").apply { mkdirs() }
        val recorder = TripRecorderStore(storageDir = storeDir)
        val markerStore = TripManualMarkerStore(storageDir = storeDir, debounceIntervalSec = 0.0)
        try {
            val origId = "trip-cloud-deleted-1"
            TripFolderSyncEngine.writeLocalTombstone(origId, storeDir)

            // Also seed remote tombstone in cloud folder (Deleted/<origId>.deleted)
            val remoteDeletedDir = File(remoteDir, "Deleted").apply { mkdirs() }
            File(remoteDeletedDir, "$origId.deleted").writeText("""{"schemaVersion":1,"sessionId":"$origId"}""")

            val srcTrip = makeSyntheticTrip(origId, startedAt = 1_700_050_000.0, distanceKm = 4.2)
            val json = """
            {
              "bundleVersion": 2,
              "exportedAt": 1700060000.0,
              "sourcePlatform": "android",
              "trips": [${TripJsonCodec.encodeRecordedTrip(srcTrip)}]
            }
            """.trimIndent()

            val preview = BackupRestorePreviewEngine.inspectBackup(json.toByteArray(), "del.ndtrips.json", recorder)
            assertEquals(1, preview.deletedLocallyItems.size)

            val exec = BackupRestorePreviewEngine.executeRestore(
                preview = preview,
                plan = BackupRestorePlan(
                    decisionsByTripId = mapOf(origId to BackupConflictDecision.RESTORE_IGNORING_LOCAL_DELETION)
                ),
                store = recorder,
                manualMarkerStore = markerStore
            )
            assertTrue(exec.committed)
            assertEquals(1, exec.importedAsCopyCount)
            // Original ID remains deleted (tombstone intact), restored trip got a brand-new UUID!
            assertTrue(TripFolderSyncEngine.readLocalTombstones(storeDir).contains(origId))
            assertTrue(recorder.findValidFormalTrip(origId) is TripFileReadOutcome.NotFound)
            val allLocal = recorder.loadAll()
            assertEquals(1, allLocal.size)
            val newId = allLocal.first().id
            assertNotEquals(origId, newId)

            // Run real TripFolderSyncEngine against remote folder containing remote tombstone for origId ->
            // restored trip with newId MUST SURVIVE cloud sync!
            val syncResult = TripFolderSyncEngine.syncNow(
                localStore = recorder,
                backend = FileSyncFolderBackend(remoteDir),
                scopeId = "scope-f07-test"
            )
            assertTrue("Cloud sync should succeed: ${syncResult.errors}", syncResult.errors.isEmpty())
            assertTrue("Restored trip ($newId) MUST survive cloud sync!", recorder.findValidFormalTrip(newId) is TripFileReadOutcome.Valid)
            assertTrue("Original deleted ID ($origId) MUST NOT resurrect!", recorder.findValidFormalTrip(origId) is TripFileReadOutcome.NotFound)
        } finally {
            markerStore.shutdown()
        }
    }

    // =========================================================================
    // F07: Crash-Restart Recovery, .committed Failure, Untouched Trip Protection,
    //      Concurrent External Edit Protection & Bidirectional Sync Gate
    // =========================================================================

    @Test
    fun f07_crashRestartProtectsUntouchedTripsCommitFailureRollsBackAndSyncGateBlocksBidirectionally() {
        val storeDir = File(tempDir, "f07-tx-safety").apply { mkdirs() }
        val remoteDir = File(tempDir, "f07-tx-remote").apply { mkdirs() }
        val recorder = TripRecorderStore(storageDir = storeDir)
        val sidecarStore = RideTripSidecarStore(InMemoryKeyValueStore())
        val markerStore = TripManualMarkerStore(storageDir = storeDir, debounceIntervalSec = 0.0)
        val vehicleStore = VehicleProfileRegistryStore(storageDir = storeDir)

        try {
            // Seed 3 existing local trips A, B, C
            val tripAOrig = makeSyntheticTrip("trip-A", startedAt = 1_700_100_000.0, distanceKm = 1.1)
            val tripBOrig = makeSyntheticTrip("trip-B", startedAt = 1_700_110_000.0, distanceKm = 2.2)
            val tripCOrig = makeSyntheticTrip("trip-C", startedAt = 1_700_120_000.0, distanceKm = 3.3)
            recorder.save(tripAOrig, bypassMinimumDistance = true)
            recorder.save(tripBOrig, bypassMinimumDistance = true)
            recorder.save(tripCOrig, bypassMinimumDistance = true)
            vehicleStore.upsertProfile("veh-1", "原始车名")

            // Backup wants to overwrite A, B, C with new distances
            val tripANew = makeSyntheticTrip("trip-A", startedAt = 1_700_100_000.0, distanceKm = 9.1)
            val tripBNew = makeSyntheticTrip("trip-B", startedAt = 1_700_110_000.0, distanceKm = 9.2)
            val tripCNew = makeSyntheticTrip("trip-C", startedAt = 1_700_120_000.0, distanceKm = 9.3)
            val json = """
            {
              "bundleVersion": 2,
              "exportedAt": 1700130000.0,
              "sourcePlatform": "android",
              "vehicleProfiles": {"veh-1": "备份车名"},
              "trips": [
                ${TripJsonCodec.encodeRecordedTrip(tripANew)},
                ${TripJsonCodec.encodeRecordedTrip(tripBNew)},
                ${TripJsonCodec.encodeRecordedTrip(tripCNew)}
              ]
            }
            """.trimIndent()

            val preview = BackupRestorePreviewEngine.inspectBackup(json.toByteArray(), "crash.ndtrips.json", recorder)
            val overwritePlan = BackupRestorePlan(
                decisionsByTripId = mapOf(
                    "trip-A" to BackupConflictDecision.OVERWRITE_LOCAL,
                    "trip-B" to BackupConflictDecision.OVERWRITE_LOCAL,
                    "trip-C" to BackupConflictDecision.OVERWRITE_LOCAL
                )
            )

            // 1. Simulate force-kill crash right after item 0 (trip-A overwritten; trip-B and trip-C UNTOUCHED!)
            val crashExec = BackupRestorePreviewEngine.executeRestore(
                preview = preview,
                plan = overwritePlan,
                store = recorder,
                sidecarStore = sidecarStore,
                manualMarkerStore = markerStore,
                vehicleProfileStore = vehicleStore,
                faultInjector = BackupRestoreFaultInjector(onSimulateCrashAfterItemIndex = 0)
            )
            assertFalse(crashExec.committed)
            // Unresolved RestoreTransactions/ directory exists on disk -> cloud sync MUST be blocked even after gate reset!
            BackupRestoreSyncGate.resetForTesting(storeDir)
            assertTrue("Unresolved on-disk RestoreTransactions MUST block cloud sync!", BackupRestoreSyncGate.isSyncBlocked(storeDir))
            val blockedSync = TripFolderSyncEngine.syncNow(
                localStore = recorder,
                backend = FileSyncFolderBackend(remoteDir),
                scopeId = "scope-blocked"
            )
            assertTrue("Cloud sync MUST fail/block while unresolved tx is on disk", blockedSync.errors.isNotEmpty())

            // 2. Cold restart recovery MUST restore trip-A to 1.1 km AND MUST NOT delete untouched trip-B (2.2) & trip-C (3.3)!
            val recovery = BackupRestorePreviewEngine.performStartupRecovery(
                store = recorder,
                sidecarStore = sidecarStore,
                manualMarkerStore = markerStore,
                vehicleProfileStore = vehicleStore
            )
            assertTrue("Startup recovery should clear cleanly: ${recovery.errors}", recovery.errors.isEmpty())
            assertEquals(1.1, (recorder.findValidFormalTrip("trip-A") as TripFileReadOutcome.Valid).value.summary.distanceKm, 1e-4)
            assertEquals(2.2, (recorder.findValidFormalTrip("trip-B") as TripFileReadOutcome.Valid).value.summary.distanceKm, 1e-4)
            assertEquals(3.3, (recorder.findValidFormalTrip("trip-C") as TripFileReadOutcome.Valid).value.summary.distanceKm, 1e-4)
            assertEquals("原始车名", vehicleStore.rawProfile("veh-1"))
            // After recovery clears transaction dir, cloud sync is unblocked!
            assertFalse(BackupRestoreSyncGate.isSyncBlocked(storeDir))

            // 3. `.committed` manifest persist failure MUST NOT report committed=true and MUST roll back!
            val preview2 = BackupRestorePreviewEngine.inspectBackup(json.toByteArray(), "commit_fail.ndtrips.json", recorder)
            val commitFailExec = BackupRestorePreviewEngine.executeRestore(
                preview = preview2,
                plan = BackupRestorePlan(decisionsByTripId = mapOf("trip-A" to BackupConflictDecision.OVERWRITE_LOCAL)),
                store = recorder,
                sidecarStore = sidecarStore,
                manualMarkerStore = markerStore,
                vehicleProfileStore = vehicleStore,
                faultInjector = BackupRestoreFaultInjector(
                    onBeforeCommitPersist = { throw IOException("ENOSPC on .committed manifest") }
                )
            )
            assertFalse("Failed .committed persist MUST NEVER return committed=true!", commitFailExec.committed)
            assertTrue(commitFailExec.rolledBack)
            assertEquals(1.1, (recorder.findValidFormalTrip("trip-A") as TripFileReadOutcome.Valid).value.summary.distanceKm, 1e-4)

            // 4. Bidirectional mutex: holding SyncLease blocks executeRestore; holding RestoreLease blocks sync!
            val syncLease = BackupRestoreSyncGate.tryAcquireSync(storeDir)
            assertNotNull(syncLease)
            try {
                val blockedRestore = BackupRestorePreviewEngine.executeRestore(
                    preview = preview2,
                    plan = BackupRestorePlan.DEFAULT_SAFE,
                    store = recorder
                )
                assertFalse(blockedRestore.committed)
                assertTrue(blockedRestore.errors.isNotEmpty())
            } finally {
                syncLease!!.close()
            }
        } finally {
            markerStore.shutdown()
        }
    }

    // =========================================================================
    // QA Round-2 Group 1: Uncommitted trips NEVER leak to cloud outbox; drainOutbox respects SyncGate
    // =========================================================================

    @Test
    fun f07_qa1_uncommittedTripsNeverLeakToCloudOutboxAndDrainOutboxRespectsSyncGate() {
        val storeDir = File(tempDir, "qa1-store").apply { mkdirs() }
        val remoteDir = File(tempDir, "qa1-remote").apply { mkdirs() }
        val recorder = TripRecorderStore(storageDir = storeDir)
        val outbox = TripSyncOutboxStore(storageDir = storeDir)
        val backend = FileSyncFolderBackend(remoteDir)
        val scopeId = TripSyncOutboxStore.scopeIdFor(backend.scopeKey)

        // Wire real production onTripSaved hook -> writes to outbox
        recorder.onTripSaved = { savedTrip ->
            outbox.recordPendingSave(savedTrip.id, scopeId)
        }

        val newTrip = makeSyntheticTrip("qa1-trip-uncommitted", startedAt = 1_700_200_000.0, distanceKm = 3.5)
        val json = """
        {
          "bundleVersion": 2,
          "exportedAt": 1700210000.0,
          "sourcePlatform": "android",
          "trips": [${TripJsonCodec.encodeRecordedTrip(newTrip)}]
        }
        """.trimIndent()
        val preview = BackupRestorePreviewEngine.inspectBackup(json.toByteArray(), "qa1.ndtrips.json", recorder)

        var sawBlockedDrainMidTx = false
        var sawZeroOutboxMidTx = false
        val failedCommit = BackupRestorePreviewEngine.executeRestore(
            preview = preview,
            plan = BackupRestorePlan.DEFAULT_SAFE,
            store = recorder,
            faultInjector = BackupRestoreFaultInjector(
                onAfterTripSave = { _, _ ->
                    // Barrier: AFTER trip written to disk, BEFORE .committed persisted!
                    val pendingNow = (outbox.readPendingSaveEntriesOutcome(scopeId) as TripOutboxReadOutcome.Loaded).value
                    sawZeroOutboxMidTx = pendingNow.isEmpty()
                    val drainMid = TripFolderSyncEngine.drainOutbox(recorder, backend, outbox, scopeId)
                    sawBlockedDrainMidTx = drainMid.failedCount > 0 && drainMid.pushedSaves == 0
                },
                onBeforeCommitPersist = { throw IOException("ENOSPC on commit") }
            )
        )
        assertFalse(failedCommit.committed)
        assertTrue("Uncommitted trip MUST NOT write to outbox before commit!", sawZeroOutboxMidTx)
        assertTrue("drainOutbox MUST be blocked by SyncGate during active restore!", sawBlockedDrainMidTx)
        assertTrue(
            "Rolled-back restore MUST NOT pollute outbox!",
            (outbox.readPendingSaveEntriesOutcome(scopeId) as TripOutboxReadOutcome.Loaded).value.isEmpty()
        )
        assertTrue(
            "Remote folder MUST have 0 trips after rolled-back restore!",
            remoteDir.walkTopDown().none { it.isFile && it.name.startsWith("trip_") && it.name.endsWith(".json") }
        )

        // Now execute clean commit -> onTripSaved publishes AFTER .committed + lease release, then drainOutbox pushes!
        val preview2 = BackupRestorePreviewEngine.inspectBackup(json.toByteArray(), "qa1.ndtrips.json", recorder)
        val okCommit = BackupRestorePreviewEngine.executeRestore(
            preview = preview2,
            plan = BackupRestorePlan.DEFAULT_SAFE,
            store = recorder
        )
        assertTrue(okCommit.committed)
        val pendingAfterCommit = (outbox.readPendingSaveEntriesOutcome(scopeId) as TripOutboxReadOutcome.Loaded).value
        assertTrue("Committed trip MUST publish to outbox after commit!", pendingAfterCommit.containsKey(newTrip.id))
        val drainAfter = TripFolderSyncEngine.drainOutbox(recorder, backend, outbox, scopeId)
        assertEquals(0, drainAfter.failedCount)
        assertEquals(1, drainAfter.pushedSaves)
    }

    // =========================================================================
    // QA Round-2 Group 2: CAS Protects Concurrent Create/Edit/Delete, Marker Ownership & Snapshot Collisions
    // =========================================================================

    @Test
    fun f07_qa2_casProtectsConcurrentCreateEditDeleteMarkerOwnershipAndSnapshotCollisions() {
        val storeDir = File(tempDir, "qa2-cas").apply { mkdirs() }
        val recorder = TripRecorderStore(storageDir = storeDir)
        val markerStore = TripManualMarkerStore(storageDir = storeDir, debounceIntervalSec = 0.0)
        try {
            // 1. Concurrent CREATE during IMPORT_AS_NEW_ONLY via onBeforeTripSave -> CAS saveIfNotExists rejects overwrite!
            val targetId = "qa2-race-new"
            val backupTrip = makeSyntheticTrip(targetId, startedAt = 1_700_300_000.0, distanceKm = 5.0)
            val concurrentTrip = makeSyntheticTrip(targetId, startedAt = 1_700_300_000.0, distanceKm = 9.9)
            val json1 = """{"bundleVersion":2,"exportedAt":1700310000.0,"sourcePlatform":"android","trips":[${TripJsonCodec.encodeRecordedTrip(backupTrip)}]}"""
            val p1 = BackupRestorePreviewEngine.inspectBackup(json1.toByteArray(), "r1.ndtrips.json", recorder)
            val exec1 = BackupRestorePreviewEngine.executeRestore(
                preview = p1,
                plan = BackupRestorePlan.DEFAULT_SAFE,
                store = recorder,
                faultInjector = BackupRestoreFaultInjector(
                    onBeforeTripSave = { _, _ -> recorder.save(concurrentTrip, bypassMinimumDistance = true, notifySyncHooks = false) }
                )
            )
            assertFalse("CAS saveIfNotExists must reject concurrent create!", exec1.committed)
            val preserved1 = (recorder.findValidFormalTrip(targetId) as TripFileReadOutcome.Valid).value
            assertEquals("Concurrent external create (9.9 km) MUST be preserved!", 9.9, preserved1.summary.distanceKm, 1e-4)

            // 2. Concurrent EDIT during OVERWRITE_LOCAL via onBeforeTripSave -> CAS saveIfMatchingLocalDigest rejects overwrite!
            val p2 = BackupRestorePreviewEngine.inspectBackup(json1.toByteArray(), "r2.ndtrips.json", recorder)
            val newerExternal = makeSyntheticTrip(targetId, startedAt = 1_700_300_000.0, distanceKm = 12.3)
            val exec2 = BackupRestorePreviewEngine.executeRestore(
                preview = p2,
                plan = BackupRestorePlan(decisionsByTripId = mapOf(targetId to BackupConflictDecision.OVERWRITE_LOCAL)),
                store = recorder,
                faultInjector = BackupRestoreFaultInjector(
                    onBeforeTripSave = { _, _ -> recorder.save(newerExternal, bypassMinimumDistance = true, notifySyncHooks = false) }
                )
            )
            assertFalse("CAS saveIfMatchingLocalDigest must reject concurrent edit!", exec2.committed)
            val preserved2 = (recorder.findValidFormalTrip(targetId) as TripFileReadOutcome.Valid).value
            assertEquals("Concurrent external edit (12.3 km) MUST be preserved!", 12.3, preserved2.summary.distanceKm, 1e-4)

            // 3. Default-new import MUST NOT steal a marker ID already owned by another trip!
            val existingOwnerTrip = "trip-existing-owner"
            markerStore.addHistoricalMarker(existingOwnerTrip, TripManualMarkerKind.SCENIC, timestamp = 1_700_300_010.0, note = "原属打点").getOrThrow()
            val ownedMarkerId = markerStore.markersForTripId(existingOwnerTrip).first().id
            val newTripWithStolenMarker = makeSyntheticTrip("qa2-new-trip-2", startedAt = 1_700_320_000.0, distanceKm = 4.0)
            val jsonSteal = """
            {
              "bundleVersion": 2,
              "exportedAt": 1700330000.0,
              "sourcePlatform": "android",
              "manualMarkers": [
                {"id":"$ownedMarkerId","tripId":"qa2-new-trip-2","timestamp":1700320010.0,"kind":"general","note":"试图抢占","createdAt":1700320010.0,"updatedAt":1700320010.0}
              ],
              "trips": [${TripJsonCodec.encodeRecordedTrip(newTripWithStolenMarker)}]
            }
            """.trimIndent()
            val pSteal = BackupRestorePreviewEngine.inspectBackup(jsonSteal.toByteArray(), "steal.ndtrips.json", recorder, manualMarkerStore = markerStore)
            val execSteal = BackupRestorePreviewEngine.executeRestore(
                preview = pSteal,
                plan = BackupRestorePlan.DEFAULT_SAFE,
                store = recorder,
                manualMarkerStore = markerStore
            )
            assertTrue(execSteal.committed)
            val markerAfter = markerStore.allMarkers().first { it.id == ownedMarkerId }
            assertEquals("Default-new MUST NOT steal another trip's marker!", existingOwnerTrip, markerAfter.tripId)
            assertEquals("原属打点", markerAfter.note)
        } finally {
            markerStore.shutdown()
        }
    }

    // =========================================================================
    // QA Round-2 Group 3: Tombstone Read IOFailure Blocks Restore & Finalized Cleanup Does Not Block Sync
    // =========================================================================

    @Test
    fun f07_qa3_tombstoneReadFailureBlocksRestoreAndCommittedCleanupDoesNotBlockSync() {
        val storeDir = File(tempDir, "qa3-scope").apply { mkdirs() }
        val remoteDir = File(tempDir, "qa3-remote").apply { mkdirs() }
        val fs = Phase2FaultTripFileSystem()
        val recorder = TripRecorderStore(storageDir = storeDir, underlyingFileSystem = fs)
        val outbox = TripSyncOutboxStore(storageDir = storeDir, fileSystem = fs)
        val scopeId = "scope-qa3"

        val trip = makeSyntheticTrip("qa3-trip-1", startedAt = 1_700_400_000.0, distanceKm = 3.0)
        val json = """{"bundleVersion":2,"exportedAt":1700410000.0,"sourcePlatform":"android","trips":[${TripJsonCodec.encodeRecordedTrip(trip)}]}"""

        // 1. Seed a scope-level confirmed deletion AFTER preview -> executeRestore re-verification blocks resurrection!
        val previewOk = BackupRestorePreviewEngine.inspectBackup(
            data = json.toByteArray(),
            fileName = "qa3.ndtrips.json",
            store = recorder,
            outboxStore = outbox,
            activeSyncScopeId = scopeId
        )
        assertFalse(previewOk.isLocalStateUncertain)
        outbox.recordConfirmedDeletion(trip.id, scopeId)
        val blockedByScopeDel = BackupRestorePreviewEngine.executeRestore(
            preview = previewOk,
            plan = BackupRestorePlan.DEFAULT_SAFE,
            store = recorder,
            outboxStore = outbox,
            activeSyncScopeId = scopeId
        )
        assertEquals("Scope confirmed deletion added after preview MUST block import!", 0, blockedByScopeDel.importedCount)
        assertEquals(1, blockedByScopeDel.skippedDeletedCount)
        assertTrue(recorder.findValidFormalTrip(trip.id) is TripFileReadOutcome.NotFound)

        // 2. Finalized COMMITTED manifest dir left on disk MUST NOT block cloud sync!
        val txDir = File(File(storeDir, "RestoreTransactions"), "tx-committed-residue").apply { mkdirs() }
        File(txDir, "manifest.json").writeText("""{"schemaVersion":1,"txId":"tx-committed-residue","phase":"committed","createdAt":1.0,"updatedAt":1.0}""")
        assertFalse("Already-committed tx dir MUST NOT block cloud sync!", BackupRestoreSyncGate.isSyncBlocked(storeDir))
        val syncOk = TripFolderSyncEngine.syncNow(recorder, FileSyncFolderBackend(remoteDir), scopeId = scopeId)
        assertTrue("Sync should succeed despite finalized committed residue dir: ${syncOk.errors}", syncOk.errors.isEmpty())
    }

    // =========================================================================
    // QA Round-2 Group 4: Swift Wire Compatibility (segments + editLineage) & Multi-Segment GPX/CSV Roundtrip
    // =========================================================================

    @Test
    fun f07_qa4_swiftWireCompatSegmentsEditLineageAndMultiSegmentGpxCsvRoundtrip() {
        val storeDir = File(tempDir, "qa4-compat").apply { mkdirs() }
        val exportDir = File(tempDir, "qa4-export").apply { mkdirs() }
        val recorder = TripRecorderStore(storageDir = storeDir)

        // 1. Swift-encoded v2 bundle with segments + editLineage + horizontalAccuracyMeters
        val swiftJson = """
        {
          "bundleVersion": 2,
          "exportedAt": 1700500000.0,
          "sourcePlatform": "ios",
          "trips": [
            {
              "schemaVersion": 2,
              "summary": {
                "id": "swift-merged-trip-1",
                "startedAt": 1700490000.0,
                "endedAt": 1700490600.0,
                "distanceKm": 2.4,
                "durationSec": 600.0,
                "maxSpeedKmh": 40.0,
                "avgSpeedKmh": 30.0,
                "peakPowerWatts": 900.0,
                "peakRegenWatts": 120.0,
                "consumedWh": 48.0,
                "regenWh": 4.0,
                "avgWhPerKm": 20.0,
                "archiveReason": "manual",
                "note": "Swift 合并行程"
              },
              "trackPoints": [
                {"timestamp":1700490000.0,"latitude":31.2000,"longitude":121.4700,"altitudeMeters":10.0,"speedKmh":30.0,"horizontalAccuracyMeters":5.5},
                {"timestamp":1700490010.0,"latitude":31.2010,"longitude":121.4700,"altitudeMeters":10.0,"speedKmh":30.0,"horizontalAccuracyMeters":5.5},
                {"timestamp":1700490500.0,"latitude":31.2200,"longitude":121.4700,"altitudeMeters":10.0,"speedKmh":32.0,"horizontalAccuracyMeters":6.0},
                {"timestamp":1700490510.0,"latitude":31.2210,"longitude":121.4700,"altitudeMeters":10.0,"speedKmh":32.0,"horizontalAccuracyMeters":6.0}
              ],
              "segments": [
                {"id":"seg-1","sourceTripId":"src-a","startedAt":1700490000.0,"endedAt":1700490010.0,"pointStartIndex":0,"pointCount":2,"distanceKm":0.11,"movingDurationSec":10.0},
                {"id":"seg-2","sourceTripId":"src-b","startedAt":1700490500.0,"endedAt":1700490510.0,"pointStartIndex":2,"pointCount":2,"distanceKm":0.11,"movingDurationSec":10.0,"stopGapBeforeSec":490.0}
              ],
              "editLineage": {
                "editId": "edit-swift-99",
                "kind": "merged",
                "editedAt": 1700495000.0,
                "sourceTripIds": ["src-a", "src-b"],
                "siblingResultIds": ["swift-merged-trip-1"]
              }
            }
          ]
        }
        """.trimIndent()

        val pSwift = BackupRestorePreviewEngine.inspectBackup(swiftJson.toByteArray(), "swift_v2.ndtrips.json", recorder)
        assertEquals(1, pSwift.newItems.size)
        val execSwift = BackupRestorePreviewEngine.executeRestore(pSwift, BackupRestorePlan.DEFAULT_SAFE, recorder)
        assertTrue(execSwift.committed)

        // Reload from disk (cold restart) -> segments, editLineage, horizontalAccuracyMeters MUST survive!
        val reloaded = (recorder.findValidFormalTrip("swift-merged-trip-1") as TripFileReadOutcome.Valid).value
        assertEquals(2, reloaded.segments?.size)
        assertEquals("src-a", reloaded.segments?.first()?.sourceTripId)
        assertEquals(490.0, reloaded.segments?.last()?.stopGapBeforeSec!!, 1e-3)
        assertEquals("merged", reloaded.editLineage?.kind)
        assertEquals(listOf("src-a", "src-b"), reloaded.editLineage?.sourceTripIds)
        assertEquals(5.5, reloaded.trackPoints.first().horizontalAccuracyMeters!!, 1e-3)

        // Re-export GPX from reloaded multi-segment trip -> MUST emit 2 disjoint <trkseg> (never connect across gap!)
        val reGpx = recorder.exportGPXFile(reloaded, exportDir).readText()
        assertEquals(2, Regex("<trkseg>").findAll(reGpx).count())

        // 2. Multi-segment CSV import -> persist -> reload -> re-export masked CSV -> still 2 disjoint segments!
        val multiSegCsv = """
            segment_index,timestamp_unix,latitude,longitude,altitude_m,speed_kmh
            1,1700600000,31.2000,121.4700,10,30
            1,1700600010,31.2010,121.4700,10,30
            2,1700600500,31.2200,121.4700,10,32
            2,1700600510,31.2210,121.4700,10,32
        """.trimIndent()
        val pCsv = BackupRestorePreviewEngine.inspectBackup(multiSegCsv.toByteArray(), "multi.csv", recorder)
        assertEquals(1, pCsv.newItems.size)
        val execCsv = BackupRestorePreviewEngine.executeRestore(pCsv, BackupRestorePlan.DEFAULT_SAFE, recorder)
        assertTrue(execCsv.committed)
        val csvTripId = execCsv.importedIds.first()
        val reloadedCsv = (recorder.findValidFormalTrip(csvTripId) as TripFileReadOutcome.Valid).value
        assertEquals("CSV multi-segment boundaries MUST persist across restart!", 2, reloadedCsv.segments?.size)
        val reCsv = recorder.exportMaskedCSVFile(
            reloadedCsv,
            PrivacyMaskingPolicy(maskStartEndRegion = false, customZones = emptyList(), isStorageHealthy = true),
            exportDir
        ).getOrThrow().readText()
        assertTrue(reCsv.contains("\n1,"))
        assertTrue(reCsv.contains("\n2,"))
    }

    // =========================================================================
    // QA Round-2 Group 5: Masked GPX/CSV MUST Strip Free-Text Note While Private Backup Preserves It
    // =========================================================================

    @Test
    fun f06_qa5_maskedGpxAndCsvStripFreeTextNoteWhilePrivateBackupPreservesIt() {
        val storeDir = File(tempDir, "qa5-note").apply { mkdirs() }
        val exportDir = File(tempDir, "qa5-export").apply { mkdirs() }
        val recorder = TripRecorderStore(storageDir = storeDir)

        val secretAddress = "浦东新区张江路888号3单元502"
        val baseTrip = makeSyntheticTrip("qa5-note-trip", pointCount = 30, baseLat = 31.2000)
        val tripWithNote = baseTrip.updatingNote("回家路线：$secretAddress")
        recorder.save(tripWithNote, bypassMinimumDistance = true)

        val policy = PrivacyMaskingPolicy(maskStartEndRegion = true, startEndRadiusMeters = 300.0, customZones = emptyList(), isStorageHealthy = true)
        val maskedGpx = recorder.exportMaskedGPXFile(tripWithNote, policy, exportDir).getOrThrow().readText()
        val maskedCsv = recorder.exportMaskedCSVFile(tripWithNote, policy, exportDir).getOrThrow().readText()
        assertFalse("Masked GPX MUST NOT leak user free-text note!", maskedGpx.contains(secretAddress))
        assertFalse("Masked GPX MUST NOT emit <nd:note>!", maskedGpx.contains("<nd:note>"))
        assertFalse("Masked CSV MUST NOT leak user free-text note!", maskedCsv.contains(secretAddress))

        val privateBackup = TripArchiveTransfer.exportBackupBundleJson(store = recorder).toString(Charsets.UTF_8)
        assertTrue("Private full .ndtrips.json backup MUST preserve user note!", privateBackup.contains(secretAddress))
    }

    // =========================================================================
    // QA Round-2 Group 6: Frozen Vehicle Identity Survives Vehicle Switch & Unconfirmed BLE Disconnect Rejected
    // =========================================================================

    @Test
    fun f05_qa6_frozenVehicleIdentitySurvivesVehicleSwitchAndUnconfirmedBleDisconnectRejected() {
        val storeDir = File(tempDir, "qa6-parking").apply { mkdirs() }
        val store = ParkingLocationStore(storageDir = storeDir)

        // 1. Unconfirmed BLE disconnect trigger (TEMPORARY_DISCONNECT) MUST be rejected and NEVER overwrite
        val tripValid = makeSyntheticTrip("qa6-trip-a", startedAt = 1_700_700_000.0, baseLat = 31.2200, accuracyMeters = 7.0)
        val candA = parkingCaptureCandidateFromRecordedTrip(tripValid, vehicleKey = "BLE-VEH-A", vehicleName = "九号 M95c")!!
        assertEquals(ParkingLocationSaveOutcome.SAVED, store.recordFromCandidate(ParkingCaptureTrigger.RIDE_ARCHIVED, candA).second)

        val tripBleDrop = makeSyntheticTrip("qa6-trip-drop", startedAt = 1_700_705_000.0, baseLat = 31.2900, accuracyMeters = 6.0)
        val candDrop = parkingCaptureCandidateFromRecordedTrip(tripBleDrop, vehicleKey = "BLE-VEH-A", vehicleName = "九号 M95c")!!
        val (dropDec, dropOut) = store.recordFromCandidate(ParkingCaptureTrigger.TEMPORARY_DISCONNECT, candDrop)
        assertTrue("Unconfirmed BLE disconnect MUST be rejected!", dropDec is ParkingCaptureDecision.Rejected)
        assertNull(dropOut)
        assertEquals(31.2490, store.recordForVehicle("BLE-VEH-A")!!.latitudeWGS84, 1e-4)

        // 2. Confirmed IGNITION_POWER_OFF with real fixTimestamp, stationary speed (0 km/h) & motion evidence succeeds
        //    for frozen vehicle A, leaving vehicle B untouched!
        val tripPowerOffRaw = makeSyntheticTrip("qa6-trip-off", startedAt = 1_700_710_000.0, baseLat = 31.2600, accuracyMeters = 9.0, distanceKm = 2.0)
        val tripPowerOff = tripPowerOffRaw.copy(
            trackPoints = tripPowerOffRaw.trackPoints.dropLast(1) + tripPowerOffRaw.trackPoints.last().copy(speedKmh = 0.0)
        )
        val candOff = parkingCaptureCandidateFromRecordedTrip(tripPowerOff, vehicleKey = "BLE-VEH-A", vehicleName = "九号 M95c")!!
        assertEquals(ParkingLocationSaveOutcome.SAVED, store.recordFromCandidate(ParkingCaptureTrigger.IGNITION_POWER_OFF, candOff).second)
        assertEquals(31.2890, store.recordForVehicle("BLE-VEH-A")!!.latitudeWGS84, 1e-4)
        assertNull("Vehicle B must NOT be polluted by Vehicle A's retry/power-off!", store.recordForVehicle("BLE-VEH-B"))
    }

    // =========================================================================
    // QA Round-3 Group 1 (P0 F07): Multi-item Overwrite TOCTOU & Marker Ownership
    // =========================================================================

    @Test
    fun f07_qa3_group1_multiItemOverwriteTOCTOUAndMarkerOwnershipProtection() {
        val baseDir = File(tempDir, "qa3-g1").apply { mkdirs() }
        val recorder = TripRecorderStore(storageDir = baseDir)
        val sidecars = RideTripSidecarStore(storage = InMemoryKeyValueStore())
        val markers = TripManualMarkerStore(storageDir = baseDir, debounceIntervalSec = 0.0)
        val vehicles = VehicleProfileRegistryStore(storageDir = baseDir)
        val outbox = TripSyncOutboxStore(storageDir = baseDir)
        val scopeId = "scope-qa3-g1"
        try {
            fun loadTrip(id: String): RecordedTrip? =
                (recorder.findValidFormalTrip(id) as? TripFileReadOutcome.Valid)?.value

            // A is newer than B so loadAll() exports [A, B] and executeRestore processes A FIRST, then B!
            val origA = makeSyntheticTrip("qa3-g1-A", startedAt = 1_701_010_000.0, distanceKm = 2.0).updatingNote("local-A")
            val origB = makeSyntheticTrip("qa3-g1-B", startedAt = 1_701_000_000.0, distanceKm = 2.5).updatingNote("local-B")
            recorder.save(origA, bypassMinimumDistance = true)
            recorder.save(origB, bypassMinimumDistance = true)

            val backupA = origA.updatingNote("backup-A-v2", at = 1_701_000_500.0)
            val backupB = origB.updatingNote("backup-B-v2", at = 1_701_010_500.0)
            val srcDir = File(tempDir, "qa3-g1-src").apply { mkdirs() }
            val srcStore = TripRecorderStore(storageDir = srcDir)
            srcStore.save(backupA, bypassMinimumDistance = true)
            srcStore.save(backupB, bypassMinimumDistance = true)
            val backupBytes = TripArchiveTransfer.exportBackupBundleJson(store = srcStore)

            val overwritePlan = BackupRestorePlan(
                decisionsByTripId = mapOf(
                    "qa3-g1-A" to BackupConflictDecision.OVERWRITE_LOCAL,
                    "qa3-g1-B" to BackupConflictDecision.OVERWRITE_LOCAL
                )
            )

            // 1a. Both A and B selected for OVERWRITE_LOCAL; after A is saved, B is externally modified -> MUST reject B & roll back A!
            val preview1 = BackupRestorePreviewEngine.inspectBackup(backupBytes, "g1a.ndtrips.json", recorder, sidecars, markers, outbox, scopeId)
            val extModB = origB.updatingNote("external-user-edit-B", at = 1_701_010_999.0)
            val res1 = BackupRestorePreviewEngine.executeRestore(
                preview = preview1,
                plan = overwritePlan,
                store = recorder,
                sidecarStore = sidecars,
                manualMarkerStore = markers,
                vehicleProfileStore = vehicles,
                outboxStore = outbox,
                activeSyncScopeId = scopeId,
                faultInjector = BackupRestoreFaultInjector(
                    onAfterTripSave = { savedId, _ ->
                        if (savedId == "qa3-g1-A") {
                            recorder.save(extModB, bypassMinimumDistance = true, notifySyncHooks = false)
                        }
                    }
                )
            )
            assertTrue("Multi-item overwrite MUST fail and roll back when B changed after A!", res1.rolledBack)
            assertEquals("local-A", loadTrip("qa3-g1-A")?.summary?.note)
            assertEquals("external-user-edit-B", loadTrip("qa3-g1-B")?.summary?.note)

            // 1b. After A is saved, B is externally deleted -> MUST NOT downgrade to saveIfNotExists; B stays deleted, A rolls back!
            recorder.save(origB, bypassMinimumDistance = true, notifySyncHooks = false)
            val preview2 = BackupRestorePreviewEngine.inspectBackup(backupBytes, "g1b.ndtrips.json", recorder, sidecars, markers, outbox, scopeId)
            val res2 = BackupRestorePreviewEngine.executeRestore(
                preview = preview2,
                plan = overwritePlan,
                store = recorder,
                sidecarStore = sidecars,
                manualMarkerStore = markers,
                vehicleProfileStore = vehicles,
                outboxStore = outbox,
                activeSyncScopeId = scopeId,
                faultInjector = BackupRestoreFaultInjector(
                    onAfterTripSave = { savedId, _ ->
                        if (savedId == "qa3-g1-A") {
                            recorder.delete("qa3-g1-B", notifySyncHooks = false)
                        }
                    }
                )
            )
            assertTrue("Multi-item overwrite MUST fail when B was deleted after A!", res2.rolledBack)
            assertEquals("local-A", loadTrip("qa3-g1-A")?.summary?.note)
            assertNull("Externally deleted B MUST NOT be resurrected!", loadTrip("qa3-g1-B"))

            // 1c. After A is saved, deletion tombstone is written for B -> MUST fail & roll back!
            recorder.save(origB, bypassMinimumDistance = true, notifySyncHooks = false)
            val preview3 = BackupRestorePreviewEngine.inspectBackup(backupBytes, "g1c.ndtrips.json", recorder, sidecars, markers, outbox, scopeId)
            val res3 = BackupRestorePreviewEngine.executeRestore(
                preview = preview3,
                plan = overwritePlan,
                store = recorder,
                sidecarStore = sidecars,
                manualMarkerStore = markers,
                vehicleProfileStore = vehicles,
                outboxStore = outbox,
                activeSyncScopeId = scopeId,
                faultInjector = BackupRestoreFaultInjector(
                    onAfterTripSave = { savedId, _ ->
                        if (savedId == "qa3-g1-A") {
                            outbox.recordPendingDeletion("qa3-g1-B", scopeId)
                        }
                    }
                )
            )
            assertTrue("Multi-item overwrite MUST fail when deletion tombstone appeared for B!", res3.rolledBack)
            assertEquals("local-A", loadTrip("qa3-g1-A")?.summary?.note)

            // 1d. Marker ownership protection: OVERWRITE_LOCAL MUST NEVER steal live (tripId==null) or another trip's marker!
            val liveAdded = markers.addLiveMarker(
                rideSessionId = "active-live-sess",
                kind = TripManualMarkerKind.GENERAL,
                timestamp = 1_701_000_010.0,
                note = "live-note"
            ).getOrThrow()
            val otherAdded = markers.addHistoricalMarker(
                tripId = "other-trip-xyz",
                kind = TripManualMarkerKind.VEHICLE_ANOMALY,
                timestamp = 1_701_000_020.0,
                note = "other-note"
            ).getOrThrow()

            val stolenMarkersJson = """
            {
              "bundleVersion": 2,
              "exportedAt": 1701000600.0,
              "sourcePlatform": "android",
              "manualMarkers": [
                {"id":"${liveAdded.id}","tripId":"qa3-g1-A","timestamp":1701000010.0,"kind":"general","note":"hijacked-live","createdAt":1701000010.0,"updatedAt":1701000010.0},
                {"id":"${otherAdded.id}","tripId":"qa3-g1-A","timestamp":1701000020.0,"kind":"vehicle_anomaly","note":"hijacked-other","createdAt":1701000020.0,"updatedAt":1701000020.0}
              ],
              "trips": [${TripJsonCodec.encodeRecordedTrip(backupA)}]
            }
            """.trimIndent().toByteArray(Charsets.UTF_8)

            val preview4 = BackupRestorePreviewEngine.inspectBackup(stolenMarkersJson, "g1d.ndtrips.json", recorder, sidecars, markers)
            val res4 = BackupRestorePreviewEngine.executeRestore(
                preview = preview4,
                plan = BackupRestorePlan(decisionsByTripId = mapOf("qa3-g1-A" to BackupConflictDecision.OVERWRITE_LOCAL)),
                store = recorder,
                sidecarStore = sidecars,
                manualMarkerStore = markers,
                vehicleProfileStore = vehicles
            )
            assertFalse(res4.rolledBack)
            assertNull("Live marker (tripId==null) MUST NOT be stolen!", markers.allMarkers().first { it.id == liveAdded.id }.tripId)
            assertEquals("other-trip-xyz", markers.allMarkers().first { it.id == otherAdded.id }.tripId)
            assertTrue(
                "Marker ownership conflict MUST be visibly reported in errors! errors=${res4.errors}",
                res4.errors.any { it.contains(liveAdded.id) } && res4.errors.any { it.contains(otherAdded.id) }
            )
        } finally {
            markers.shutdown()
        }
    }

    // =========================================================================
    // QA Round-3 Group 2 (P1 F07): Manifest-First Init, Strict JSON Gate & Empty Subdir Recovery
    // =========================================================================

    @Test
    fun f07_qa3_group2_manifestFirstInitCorruptedGateAndEmptyLegacySubdirRecovery() {
        val baseDir = File(tempDir, "qa3-g2").apply { mkdirs() }
        val recorder = TripRecorderStore(storageDir = baseDir)
        val sidecars = RideTripSidecarStore(storage = InMemoryKeyValueStore())
        val markers = TripManualMarkerStore(storageDir = baseDir, debounceIntervalSec = 0.0)
        val vehicles = VehicleProfileRegistryStore(storageDir = baseDir)
        try {
            fun isSyncBlocked(): Boolean {
                val lease = BackupRestoreSyncGate.tryAcquireSync(baseDir)
                return if (lease != null) {
                    lease.close()
                    false
                } else {
                    true
                }
            }

            // 2a. First manifest.json write fails (ENOSPC) -> leaves empty txDir (no subdirs created before manifest);
            //     restart recovery cleans it cleanly without permanent block.
            val trip = makeSyntheticTrip("qa3-g2-trip", startedAt = 1_701_100_000.0)
            val srcDir = File(tempDir, "qa3-g2-src").apply { mkdirs() }
            val srcStore = TripRecorderStore(storageDir = srcDir)
            srcStore.save(trip, bypassMinimumDistance = true)
            val backupBytes = TripArchiveTransfer.exportBackupBundleJson(store = srcStore)
            val preview = BackupRestorePreviewEngine.inspectBackup(backupBytes, "g2.ndtrips.json", recorder, sidecars, markers)
            val fs = Phase2FaultTripFileSystem()
            fs.writeAtomicHook = { to, _ ->
                if (to.name == "manifest.json") throw IOException("ENOSPC on initial manifest.json")
            }
            val failingRecorder = TripRecorderStore(storageDir = baseDir, underlyingFileSystem = fs)
            val resEnospc = BackupRestorePreviewEngine.executeRestore(
                preview = preview,
                store = failingRecorder,
                sidecarStore = sidecars,
                manualMarkerStore = markers,
                vehicleProfileStore = vehicles
            )
            assertTrue(resEnospc.errors.isNotEmpty())
            val recAfterEnospc = BackupRestorePreviewEngine.performStartupRecovery(recorder, sidecars, markers, vehicles)
            assertTrue("Initial manifest ENOSPC must NOT permanently block startup!", recAfterEnospc.blockedTxIds.isEmpty())
            assertFalse(isSyncBlocked())

            // 2b. Legacy manifest-less dir with ONLY empty known subdirs cleans up; dir with real snapshot file stays blocked!
            val txRoot = File(baseDir, BackupRestorePreviewEngine.TX_ROOT_DIR).apply { mkdirs() }
            val legacyEmptyTx = File(txRoot, "legacy-empty-tx").apply { mkdirs() }
            listOf("Originals", "Sidecars", "Markers", "Vehicles").forEach { File(legacyEmptyTx, it).mkdirs() }
            val realDataTx = File(txRoot, "real-data-no-manifest-tx").apply { mkdirs() }
            File(realDataTx, "Originals").apply { mkdirs() }.let { File(it, "snap_1.json").writeText("{}") }

            val recMixed = BackupRestorePreviewEngine.performStartupRecovery(recorder, sidecars, markers, vehicles)
            assertFalse("Legacy empty-subdirs dir must be cleaned!", legacyEmptyTx.exists())
            assertTrue("Dir with real snapshot data must be preserved!", realDataTx.exists())
            assertTrue(recMixed.blockedTxIds.contains("real-data-no-manifest-tx"))
            assertTrue(isSyncBlocked())
            realDataTx.deleteRecursively()
            BackupRestoreSyncGate.resetForTesting(baseDir)

            // 2c. Corrupted JSON manifest containing substring `"phase":"committed"` MUST STILL BLOCK SyncGate!
            val corruptTx = File(txRoot, "corrupt-substring-tx").apply { mkdirs() }
            File(corruptTx, "manifest.json").writeText("{ broken_json \"phase\":\"committed\" ")
            assertTrue(
                "Corrupted JSON manifest MUST block SyncGate even if it contains \"phase\":\"committed\" substring!",
                isSyncBlocked()
            )
            corruptTx.deleteRecursively()
            assertFalse(isSyncBlocked())
        } finally {
            markers.shutdown()
        }
    }

    // =========================================================================
    // QA Round-3 Group 3 (P1 F05): Real Session VehicleKey Persists Across Draft, PendingRetry, Switch & Restart
    // =========================================================================

    @Test
    fun f05_qa3_group3_realSessionVehicleKeyPersistsAcrossDraftPendingRetrySwitchAndRestart() {
        val baseDir = File(tempDir, "qa3-g3").apply { mkdirs() }
        val parkingDir = File(tempDir, "qa3-g3-parking").apply { mkdirs() }
        val parkingStore1 = ParkingLocationStore(storageDir = parkingDir)
        val hub = CustomRideSessionHub()

        val vehA = "AA:BB:CC:DD:EE:01"
        val vehB = "AA:BB:CC:DD:EE:02"

        // Vehicle B ("九号 M95c") already has an existing parking spot
        val existingTripB = makeSyntheticTrip("qa3-g3-trip-b", startedAt = 1_701_200_000.0, baseLat = 31.2800, accuracyMeters = 6.0)
        val candB = parkingCaptureCandidateFromRecordedTrip(existingTripB, vehicleKey = vehB, vehicleName = "九号 M95c")!!
        assertEquals(ParkingLocationSaveOutcome.SAVED, parkingStore1.recordFromCandidate(ParkingCaptureTrigger.RIDE_ARCHIVED, candB).second)
        val originalBLat = parkingStore1.recordForVehicle(vehB)!!.latitudeWGS84

        // Real ride session starts on Vehicle A (same display name "九号 M95c", different stable BLE MAC)
        hub.updateVehicleBLEConnection(connected = true, deviceId = vehA)
        val t0 = 1_701_210_000.0
        for (i in 0..25) {
            val ts = t0 + i * 3.0
            val snap = com.zyfzsi.ninebotdash.core.telemetry.TelemetrySnapshot(
                speedKmh = if (i == 25) 0.0 else 26.0,
                altitudeMeters = 10.0,
                hasGPSFix = true,
                timestampMs = (ts * 1000.0).toLong()
            )
            hub.ingestTelemetry(
                LiveRideTelemetryInput(
                    snapshot = snap,
                    monotonicUptimeSec = 100.0 + i * 3.0,
                    wallTimestampSec = ts,
                    isStreaming = true,
                    vehiclePowerState = VehiclePowerState.POWERED_ON,
                    ninebotBleConnected = true,
                    coordinateSample = LiveTrackCoordinateSample(
                        latitude = 31.2200 + i * 0.0005,
                        longitude = 121.4200 + i * 0.0003,
                        altitudeMeters = 10.0,
                        horizontalAccuracyMeters = 7.5,
                        fixUptimeSec = 100.0 + i * 3.0
                    )
                )
            )
        }
        val activeSnap = hub.captureActiveDraftSnapshot()
        assertNotNull(activeSnap)
        assertEquals(vehA, activeSnap!!.vehicleKey)

        // Persist draft + simulate initial archive failure into PendingRetries
        val failSaveFs = Phase2FaultTripFileSystem()
        var failFormalSave = true
        failSaveFs.writeAtomicHook = { to, _ ->
            if (failFormalSave && to.name.startsWith("trip_")) {
                throw IOException("Simulated ENOSPC on formal trip save")
            }
        }
        val failingRecorder = TripRecorderStore(storageDir = baseDir, underlyingFileSystem = failSaveFs)
        val coord1 = TripDraftCoordinator(sessionHub = hub, recorderStore = failingRecorder)
        coord1.flushActiveDraftSync(bypassBackoff = true)

        val frozen = hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = t0 + 80.0, reason = "vehicle_powered_off", bypassMinimumDistance = true)
        assertNotNull(frozen)
        assertEquals(vehA, frozen!!.summary.vehicleKey)
        coord1.archiveFrozenPacketSync(frozen)
        assertTrue("Failed formal archive must enter PendingRetries!", coord1.currentState().pendingFailedTrips.any { it.id == frozen.sessionId })

        // Confirm PendingRetries/<sessionId>.json was persisted on disk before process restart!
        val pendingFileOnDisk = File(File(baseDir, "PendingRetries"), "${frozen.sessionId}.json")
        assertTrue("PendingRetry file MUST exist on disk before process restart!", pendingFileOnDisk.exists() && pendingFileOnDisk.length() > 0L)

        // User switches to Vehicle B ("九号 M95c"), then process restarts!
        hub.updateVehicleBLEConnection(connected = true, deviceId = vehB)
        failFormalSave = false

        val recorder2 = TripRecorderStore(storageDir = baseDir)
        val coord2 = TripDraftCoordinator(sessionHub = hub, recorderStore = recorder2)
        coord2.performStartupRecoverySync()
        val retriedTrip = (recorder2.findValidFormalTrip(frozen.sessionId) as? TripFileReadOutcome.Valid)?.value
            ?: coord2.retryFailedTripSync(frozen.sessionId).getOrThrow()
        assertEquals("Frozen vehicleKey MUST survive PendingRetry + cold restart!", vehA, retriedTrip.summary.vehicleKey)

        // Feed retried trip into production parking capture key resolution
        val parkingStore2 = ParkingLocationStore(storageDir = parkingDir)
        val resolvedKey = com.zyfzsi.ninebotdash.core.custom.ParkingLocationCaptureEngine.normalizeVehicleKey(retriedTrip.summary.vehicleKey)
        assertEquals(vehA, resolvedKey)
        val candA = parkingCaptureCandidateFromRecordedTrip(retriedTrip, vehicleKey = resolvedKey, vehicleName = "九号 M95c")!!
        val (_, saveOutcome) = parkingStore2.recordFromCandidate(ParkingCaptureTrigger.IGNITION_POWER_OFF, candA)
        assertEquals(ParkingLocationSaveOutcome.SAVED, saveOutcome)
        assertNotNull(parkingStore2.recordForVehicle(vehA))
        assertEquals(
            "Vehicle B's existing parking spot MUST remain untouched after Vehicle A's delayed retry!",
            originalBLat,
            parkingStore2.recordForVehicle(vehB)!!.latitudeWGS84,
            1e-6
        )
    }

    // =========================================================================
    // QA Round-3 Group 4 (P1 F06): Whole-Trip Fixed Start/End 300m Circles Across Multi-Segment GPX & CSV
    // =========================================================================

    @Test
    fun f06_qa3_group4_multiSegmentWholeTripStartEndMaskAppliesAcrossAllSegments() {
        val storeDir = File(tempDir, "qa3-g4").apply { mkdirs() }
        val exportDir = File(tempDir, "qa3-g4-out").apply { mkdirs() }
        val recorder = TripRecorderStore(storageDir = storeDir)

        val baseTs = 1_701_300_000.0
        val seg1Pts = listOf(
            TripTrackPoint(baseTs + 0, 31.2000, 121.4000, 10.0, 20.0),
            TripTrackPoint(baseTs + 30, 31.2055, 121.4000, 10.0, 25.0),
            TripTrackPoint(baseTs + 60, 31.2110, 121.4000, 10.0, 25.0)
        )
        val seg2Pts = listOf(
            TripTrackPoint(baseTs + 200, 31.2110, 121.4100, 10.0, 25.0),
            TripTrackPoint(baseTs + 230, 31.20045, 121.4000, 10.0, 25.0),
            TripTrackPoint(baseTs + 260, 31.2150, 121.4100, 10.0, 25.0),
            TripTrackPoint(baseTs + 290, 31.2200, 121.4100, 10.0, 20.0)
        )
        val allPts = seg1Pts + seg2Pts
        val trip = RecordedTrip(
            summary = CustomTripArchiveSummary(
                id = "qa3-g4-multiseg",
                startedAt = baseTs,
                endedAt = baseTs + 290,
                distanceKm = 4.5,
                durationSec = 290.0,
                maxSpeedKmh = 25.0,
                avgSpeedKmh = 23.0,
                peakPowerWatts = 600.0,
                peakRegenWatts = 0.0,
                consumedWh = 90.0,
                regenWh = 0.0,
                avgWhPerKm = 20.0,
                maxCellDeltaMv = 10,
                maxCellTempC = 28.0,
                maxMosTempC = 35.0,
                archiveReason = "manual"
            ),
            trackPoints = allPts,
            segments = listOf(
                TripSegmentDescriptor("s1", "src1", baseTs, baseTs + 60, 0, 3, 1.2, 60.0, null),
                TripSegmentDescriptor("s2", "src2", baseTs + 200, baseTs + 290, 3, 4, 3.3, 90.0, 140.0)
            )
        )

        val policy = PrivacyMaskingPolicy(
            maskStartEndRegion = true,
            startEndRadiusMeters = 300.0,
            customZones = emptyList(),
            isStorageHealthy = true
        )
        val gpx = recorder.exportMaskedGPXFile(trip, policy, exportDir).getOrThrow().readText()
        val csv = recorder.exportMaskedCSVFile(trip, policy, exportDir).getOrThrow().readText()

        assertFalse("Masked GPX MUST strip seg2 point within 50m of seg1 trip start!", gpx.contains("31.20045"))
        assertFalse("Masked CSV MUST strip seg2 point within 50m of seg1 trip start!", csv.contains("31.20045"))
        assertTrue("Safe midpoint outside 300m circles should survive in GPX!", gpx.contains("31.205500"))
        assertTrue("Safe midpoint outside 300m circles should survive in CSV!", csv.contains("31.205500"))
    }

    // =========================================================================
    // QA Round-3 Group 5 (P1 F07): Segment Int-Overflow Validation + Real SwiftPM <-> Android Roundtrip
    // =========================================================================

    @Test
    fun f07_qa3_group5_segmentIntOverflowValidationAndRealSwiftToAndroidRoundtrip() {
        val baseDir = File(tempDir, "qa3-g5").apply { mkdirs() }
        val sidecarKv = InMemoryKeyValueStore()
        val recorder = TripRecorderStore(storageDir = baseDir)
        val sidecars = RideTripSidecarStore(storage = sidecarKv)
        val markers = TripManualMarkerStore(storageDir = baseDir, debounceIntervalSec = 0.0)
        val vehicles = VehicleProfileRegistryStore(storageDir = baseDir)
        try {
            // 5a. Int-overflow & out-of-bounds segments MUST be rejected as CORRUPTED_OR_UNSUPPORTED and NEVER crash subList!
            val overflowJson = """
                {
                  "bundleVersion": 2,
                  "exportedAt": 1701400000,
                  "sourcePlatform": "ios",
                  "trips": [
                    {
                      "schemaVersion": 2,
                      "summary": {
                        "id": "qa3-g5-overflow",
                        "startedAt": 1701400000,
                        "endedAt": 1701400100,
                        "distanceKm": 1.5,
                        "durationSec": 100,
                        "maxSpeedKmh": 25,
                        "avgSpeedKmh": 20,
                        "peakPowerWatts": 500,
                        "peakRegenWatts": 0,
                        "consumedWh": 30,
                        "regenWh": 0,
                        "archiveReason": "manual"
                      },
                      "trackPoints": [
                        {"timestamp": 1701400000, "latitude": 31.21, "longitude": 121.41, "altitudeMeters": 10, "speedKmh": 20},
                        {"timestamp": 1701400050, "latitude": 31.22, "longitude": 121.42, "altitudeMeters": 10, "speedKmh": 20}
                      ],
                      "segments": [
                        {"id": "seg-overflow", "startedAt": 1701400000, "endedAt": 1701400100, "pointStartIndex": 2147483647, "pointCount": 10, "distanceKm": 1.5, "movingDurationSec": 100}
                      ]
                    }
                  ]
                }
            """.trimIndent().toByteArray(Charsets.UTF_8)
            val overflowPreview = BackupRestorePreviewEngine.inspectBackup(overflowJson, "overflow.ndtrips.json", recorder, sidecars, markers)
            assertEquals(1, overflowPreview.corruptedOrUnsupportedItems.size)
            assertEquals(0, overflowPreview.newItems.size)

            val oobJson = String(overflowJson, Charsets.UTF_8).replace("2147483647", "5").toByteArray(Charsets.UTF_8)
            val oobPreview = BackupRestorePreviewEngine.inspectBackup(oobJson, "oob.ndtrips.json", recorder, sidecars, markers)
            assertEquals(1, oobPreview.corruptedOrUnsupportedItems.size)

            val memOverflowTrip = makeSyntheticTrip("mem-ovf", pointCount = 3).copy(
                segments = listOf(TripSegmentDescriptor("s-ovf", null, 1_700_000_000.0, 1_700_000_100.0, Int.MAX_VALUE, 10, 1.0, 60.0, null))
            )
            assertFalse(TripRecorderStore.isValidRecordedTrip(memOverflowTrip))
            assertEquals(1, memOverflowTrip.segmentedTrackPoints().size)

            // 5b. Self-contained SwiftPM-exported .ndtrips.json (bundled in test resources — zero /tmp dependency!)
            //     -> Android formal restore -> cold reload -> verify timestamps & elapsedSec -> add Android native &
            //     legacy historical markers -> Android formal re-export into isolated tempDir!
            val resourceStream = javaClass.classLoader!!.getResourceAsStream("swift_exported_v2_sample.ndtrips.json")
            assertNotNull("Bundled Swift v2 sample resource MUST exist in test resources!", resourceStream)
            val swiftBytes = resourceStream!!.use { it.readBytes() }
            assertTrue(swiftBytes.isNotEmpty())

            val swiftPreview = BackupRestorePreviewEngine.inspectBackup(swiftBytes, "swift_exported_v2_sample.ndtrips.json", recorder, sidecars, markers)
            assertEquals("ios", swiftPreview.sourcePlatform)
            assertEquals(2, swiftPreview.bundleVersion)
            assertEquals(0, swiftPreview.corruptedOrUnsupportedItems.size)
            assertEquals(1, swiftPreview.newItems.size)
            assertTrue(swiftPreview.deletedSessionIdsInBackup.contains("swift-deleted-tombstone-01"))

            val restoreRes = BackupRestorePreviewEngine.executeRestore(
                preview = swiftPreview,
                store = recorder,
                sidecarStore = sidecars,
                manualMarkerStore = markers,
                vehicleProfileStore = vehicles
            )
            assertFalse("Swift -> Android restore must succeed without rollback! errors=${restoreRes.errors}", restoreRes.rolledBack)
            assertEquals(1, restoreRes.importedCount)

            // Cold reload from disk and verify ALL fields (including timestamps, elapsedSec 30/120, isHistoricalManual) survived
            val baseTs = 1_710_200_000.0
            val recorderReload = TripRecorderStore(storageDir = baseDir)
            val sidecarsReload = RideTripSidecarStore(storage = sidecarKv)
            val markersReload = TripManualMarkerStore(storageDir = baseDir, debounceIntervalSec = 0.0)
            val vehiclesReload = VehicleProfileRegistryStore(storageDir = baseDir)
            try {
                val loaded = (recorderReload.findValidFormalTrip("ios-swift-roundtrip-trip-01") as? TripFileReadOutcome.Valid)?.value
                assertNotNull(loaded)
                assertEquals("Swift 真实导出备注-含双段与打点", loaded!!.summary.note)
                assertEquals(6, loaded.trackPoints.size)
                assertEquals(5.5, loaded.trackPoints[0].horizontalAccuracyMeters!!, 1e-3)
                assertEquals(2, loaded.segments?.size)
                assertEquals("swift-seg-1", loaded.segments!![0].id)
                assertEquals("swift-seg-2", loaded.segments!![1].id)
                assertEquals(30.0, loaded.segments!![1].stopGapBeforeSec!!, 1e-3)
                assertEquals("swift-edit-merge-777", loaded.editLineage?.editId)
                assertEquals("merged", loaded.editLineage?.kind)
                assertEquals(listOf("orig-src-a", "orig-src-b"), loaded.editLineage?.sourceTripIds)

                val sc = sidecarsReload.metadata("ios-swift-roundtrip-trip-01")
                assertEquals(listOf("通勤", "高速测试"), sc.tags)
                assertEquals("九号 M95c Swift版", sc.vehicleSnapshotName)
                assertEquals("BMS-SWIFT-UUID-99", sc.batteryDeviceUUID)
                assertEquals(3240.0, sc.batteryNominalWh!!, 1e-3)
                assertEquals("直驱控制器", sc.modTag)

                val mkMap = markersReload.allMarkers().associateBy { it.id }
                assertEquals(2, mkMap.size)
                val mkGen = mkMap["swift-mk-general"]!!
                assertEquals(TripManualMarkerKind.GENERAL, mkGen.kind)
                assertEquals(false, mkGen.isHistoricalManual)
                assertEquals(baseTs + 30.0, mkGen.timestamp, 1e-3)
                assertEquals(baseTs + 30.0, mkGen.createdAt, 1e-3)
                assertEquals(30.0, mkGen.elapsedSec!!, 1e-3)

                val mkAnom = mkMap["swift-mk-anomaly"]!!
                assertEquals(TripManualMarkerKind.VEHICLE_ANOMALY, mkAnom.kind)
                assertEquals(true, mkAnom.isHistoricalManual)
                assertEquals(baseTs + 120.0, mkAnom.timestamp, 1e-3)
                assertEquals(baseTs + 120.0, mkAnom.createdAt, 1e-3)
                assertEquals(120.0, mkAnom.elapsedSec!!, 1e-3)
                assertEquals("九号 M95c Swift版", vehiclesReload.allProfiles()["VEH-SWIFT-01"])

                // Android-native historical marker added TODAY for a past trip moment (baseTs + 75.0):
                // MUST set isHistoricalManual=true, preserve selected point moment in timestamp & createdAt, and persist elapsedSec!
                val andHist = markersReload.addHistoricalMarker(
                    tripId = "ios-swift-roundtrip-trip-01",
                    kind = TripManualMarkerKind.SCENIC,
                    timestamp = baseTs + 75.0,
                    elapsedSec = 75.0,
                    note = "Android 原生历史补点",
                    id = "android-hist-mk-01"
                ).getOrThrow()
                assertEquals(true, andHist.isHistoricalManual)
                assertEquals(baseTs + 75.0, andHist.timestamp, 1e-3)
                assertEquals(baseTs + 75.0, andHist.createdAt, 1e-3)
                assertEquals(75.0, andHist.elapsedSec!!, 1e-3)

                // Legacy Android historical marker (timestamp=baseTs+45.0, createdAt=today wall clock):
                // Local store preserves local createdAt verbatim, while external backup export emits createdAt=timestamp for Swift!
                val legacyNowWall = System.currentTimeMillis() / 1000.0
                val legacyMarker = TripManualMarker(
                    id = "android-legacy-hist-mk-02",
                    tripId = "ios-swift-roundtrip-trip-01",
                    timestamp = baseTs + 45.0,
                    kind = TripManualMarkerKind.ROAD_HAZARD,
                    note = "Android 旧历史补点",
                    createdAt = legacyNowWall,
                    updatedAt = legacyNowWall,
                    isHistoricalManual = false
                )
                markersReload.importBundle(
                    com.zyfzsi.ninebotdash.core.custom.TripManualMarkerBundle(markers = listOf(legacyMarker)),
                    replaceExisting = false
                ).getOrThrow()

                // Cold reload markers again to confirm elapsedSec + isHistoricalManual + legacy createdAt persisted cleanly
                val markersReload2 = TripManualMarkerStore(storageDir = baseDir, debounceIntervalSec = 0.0)
                try {
                    val mkMap2 = markersReload2.allMarkers().associateBy { it.id }
                    assertEquals(4, mkMap2.size)
                    assertEquals(75.0, mkMap2["android-hist-mk-01"]!!.elapsedSec!!, 1e-3)
                    assertEquals(true, mkMap2["android-hist-mk-01"]!!.isHistoricalManual)
                    assertEquals(legacyNowWall, mkMap2["android-legacy-hist-mk-02"]!!.createdAt, 1e-2)

                    // Re-export via Android's real production TripArchiveTransfer.exportBackupBundleFile into isolated tempDir!
                    val isolatedExportDir = File(tempDir, "qa3-g5-export").apply { mkdirs() }
                    val exportedFile = TripArchiveTransfer.exportBackupBundleFile(
                        store = recorderReload,
                        exportDir = isolatedExportDir,
                        sidecarStore = sidecarsReload,
                        manualMarkerStore = markersReload2,
                        vehicleProfiles = vehiclesReload.allProfiles()
                    )
                    assertTrue(exportedFile.exists() && exportedFile.length() > 0L)

                    // Optional explicit CLI verification export path (only written when explicitly requested)
                    val explicitOutPath = (System.getProperty("roundtrip.exportOut") ?: System.getenv("ROUNDTRIP_EXPORT_OUT"))
                        ?.trim()?.takeIf { it.isNotEmpty() }
                    if (explicitOutPath != null) {
                        val explicitOut = File(explicitOutPath)
                        explicitOut.parentFile?.mkdirs()
                        exportedFile.copyTo(explicitOut, overwrite = true)
                    }
                } finally {
                    markersReload2.shutdown()
                }
            } finally {
                markersReload.shutdown()
            }
        } finally {
            markers.shutdown()
        }
    }

    // =========================================================================
    // QA Round-3 Closure: Marker with elapsedSec Written Before Crash -> Cold Restart Rollback Succeeds Without False Block
    // =========================================================================

    @Test
    fun f07_qa3_elapsedSecMarkerCrashRestartRollbackDoesNotFalseBlock() {
        val baseDir = File(tempDir, "qa3-elapsed-crash").apply { mkdirs() }
        val recorder1 = TripRecorderStore(storageDir = baseDir)
        val sidecars1 = RideTripSidecarStore(storage = InMemoryKeyValueStore())
        val markers1 = TripManualMarkerStore(storageDir = baseDir, debounceIntervalSec = 0.0)
        val vehicles1 = VehicleProfileRegistryStore(storageDir = baseDir)
        try {
            val resourceStream = javaClass.classLoader!!.getResourceAsStream("swift_exported_v2_sample.ndtrips.json")!!
            val swiftBytes = resourceStream.use { it.readBytes() }
            val preview = BackupRestorePreviewEngine.inspectBackup(swiftBytes, "swift_exported_v2_sample.ndtrips.json", recorder1, sidecars1, markers1)

            // Simulate sudden process crash right after item 0 (trip + markers with elapsedSec=30/120 written to disk;
            // manifest stays in APPLYING state on disk without running inline rollback).
            val crashRes = BackupRestorePreviewEngine.executeRestore(
                preview = preview,
                store = recorder1,
                sidecarStore = sidecars1,
                manualMarkerStore = markers1,
                vehicleProfileStore = vehicles1,
                faultInjector = BackupRestoreFaultInjector(onSimulateCrashAfterItemIndex = 0)
            )
            assertFalse("Simulated hard crash must NOT commit!", crashRes.committed)
            assertFalse("Simulated hard crash must NOT run inline rollback!", crashRes.rolledBack)
            assertEquals("Markers with elapsedSec must be on disk before restart!", 2, markers1.allMarkers().size)
        } finally {
            markers1.shutdown()
        }

        // Cold restart: fresh stores read from disk (manual_markers.json MUST preserve elapsedSec=30/120 so
        // rollback digest matches postWriteDigest and does NOT falsely block as external modification!)
        BackupRestoreSyncGate.resetForTesting(baseDir)
        val recorder2 = TripRecorderStore(storageDir = baseDir)
        val sidecars2 = RideTripSidecarStore(storage = InMemoryKeyValueStore())
        val markers2 = TripManualMarkerStore(storageDir = baseDir, debounceIntervalSec = 0.0)
        val vehicles2 = VehicleProfileRegistryStore(storageDir = baseDir)
        try {
            val rec = BackupRestorePreviewEngine.performStartupRecovery(recorder2, sidecars2, markers2, vehicles2)
            assertTrue("Rollback MUST NOT falsely block on elapsedSec digest mismatch! blocked=${rec.blockedTxIds} errors=${rec.errors}", rec.blockedTxIds.isEmpty())
            assertTrue("Rollback errors must be empty! errors=${rec.errors}", rec.errors.isEmpty())
            assertTrue("Uncommitted transaction must be recovered!", rec.recoveredTxIds.isNotEmpty())
            assertTrue("All uncommitted markers with elapsedSec must be cleanly rolled back!", markers2.allMarkers().isEmpty())
            assertTrue("Uncommitted trip must be cleanly rolled back!", recorder2.loadAll().isEmpty())
        } finally {
            markers2.shutdown()
        }
    }
}

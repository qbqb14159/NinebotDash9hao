// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import com.zyfzsi.ninebotdash.core.custom.RideAnalyticsSummary
import com.zyfzsi.ninebotdash.core.custom.RideAnalyticsTrackPoint
import com.zyfzsi.ninebotdash.core.custom.RideAnalyticsTrip
import com.zyfzsi.ninebotdash.core.custom.TripManualMarker
import com.zyfzsi.ninebotdash.core.custom.TripManualMarkerKind
import com.zyfzsi.ninebotdash.core.custom.TripRangeSelectionEngine
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.io.IOException
import java.nio.file.AccessDeniedException
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

private class MarkerFaultTripFileSystem : TripFileSystem {
    private val base = DefaultTripFileSystem()
    private val lock = Any()

    var writeAtomicHook: ((File, ByteArray) -> Unit)? = null
    var readDataHook: ((File) -> Unit)? = null

    override fun createDirectory(dir: File, fileProtection: Boolean) = base.createDirectory(dir, fileProtection)

    override fun writeAtomic(data: ByteArray, to: File, fileProtection: Boolean) {
        synchronized(lock) { writeAtomicHook }?.invoke(to, data)
        base.writeAtomic(data, to, fileProtection)
    }

    override fun appendAndSync(data: ByteArray, to: File, fileProtection: Boolean) =
        base.appendAndSync(data, to, fileProtection)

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

class NextBatchPhase1MarkerStoreTests {

    private lateinit var tempDir: File

    @Before
    fun setUp() {
        val base = File(System.getProperty("java.io.tmpdir"))
        tempDir = File(base, "NinebotDashManualMarkerTests-${UUID.randomUUID()}")
        assertTrue(tempDir.mkdirs())
    }

    @After
    fun tearDown() {
        if (::tempDir.isInitialized) {
            tempDir.deleteRecursively()
        }
    }

    @Test
    fun f04_freshEnoentIsHealthyAndCrudReloadRoundtrip() {
        var now = 1_760_000_000.0
        val store = TripManualMarkerStore(
            storageDir = tempDir,
            debounceIntervalSec = 1.5,
            nowProvider = { now }
        )
        try {
            assertTrue(store.storageState is TripManualMarkerStore.StorageState.Healthy)
            assertTrue(store.allMarkers().isEmpty())

            // Add live marker
            val r1 = store.addLiveMarker(
                rideSessionId = "session-1",
                kind = TripManualMarkerKind.TEST_START,
                timestamp = now,
                note = "长坡起点",
                speedKmh = 32.0,
                powerWatts = 1400.0,
                socPercent = 78
            )
            assertTrue(r1.isSuccess)
            val m1 = r1.getOrThrow()
            assertNull("Live marker must NOT pre-bind to tripId", m1.tripId)
            assertEquals("session-1", m1.rideSessionId)

            // Debounce within 1.5s rejects rapid duplicate
            now += 0.8
            val debounced = store.addLiveMarker(rideSessionId = "session-1", kind = TripManualMarkerKind.GENERAL)
            assertTrue(debounced.isFailure)
            assertTrue(debounced.exceptionOrNull() is TripManualMarkerStore.MarkerStoreError.Debounced)

            // After debounce window succeeds
            now += 1.0
            val r2 = store.addLiveMarker(rideSessionId = "session-1", kind = TripManualMarkerKind.TEST_END)
            assertTrue(r2.isSuccess)

            // Update note & kind
            val updated = store.updateMarker(m1.id, kind = TripManualMarkerKind.VEHICLE_ANOMALY, note = "压差观察")
            assertTrue(updated.isSuccess)
            assertEquals(TripManualMarkerKind.VEHICLE_ANOMALY, updated.getOrThrow().kind)
            assertEquals("压差观察", updated.getOrThrow().note)

            // Cold reload from disk verifies persistence
            val reloaded = TripManualMarkerStore(storageDir = tempDir)
            try {
                assertTrue(reloaded.storageState is TripManualMarkerStore.StorageState.Healthy)
                assertEquals(2, reloaded.allMarkers().size)
                assertEquals("压差观察", reloaded.markerById(m1.id)?.note)
            } finally {
                reloaded.shutdown()
            }
        } finally {
            store.shutdown()
        }
    }

    @Test
    fun f04_writeBeforeCommitProtectsMemoryOnEnospc() {
        val faultFs = MarkerFaultTripFileSystem()
        val store = TripManualMarkerStore(
            storageDir = tempDir,
            fileSystem = faultFs,
            debounceIntervalSec = 0.0
        )
        try {
            val ok = store.addHistoricalMarker("trip-1", TripManualMarkerKind.GENERAL, timestamp = 100.0)
            assertTrue(ok.isSuccess)
            val revBefore = store.revision
            val bytesBefore = store.storageFile.readBytes()

            // Inject ENOSPC on next write
            faultFs.writeAtomicHook = { file, _ ->
                if (file.name == TripManualMarkerStore.STORAGE_FILE_NAME) {
                    throw IOException("No space left on device (ENOSPC)")
                }
            }

            val failedAdd = store.addHistoricalMarker("trip-1", TripManualMarkerKind.ROAD_HAZARD, timestamp = 120.0)
            assertTrue(failedAdd.isFailure)
            assertTrue(failedAdd.exceptionOrNull() is TripManualMarkerStore.MarkerStoreError.PersistenceFailed)
            assertEquals("In-memory map must NOT mutate on write failure", 1, store.allMarkers().size)
            assertEquals("Revision must NOT advance on write failure", revBefore, store.revision)
            assertArrayEquals("Original file on disk must stay intact", bytesBefore, store.storageFile.readBytes())
        } finally {
            store.shutdown()
        }
    }

    @Test
    fun f04_failClosedOnZeroByteMalformedJsonDuplicateIdAndTransientReadError() {
        val cases = listOf(
            "zero_byte" to ByteArray(0),
            "malformed_json" to "{not valid json".toByteArray(Charsets.UTF_8),
            "duplicate_id" to """
                {"schemaVersion":1,"exportedAt":100,"markers":[
                  {"id":"dup-1","timestamp":10,"kind":"checkpoint","createdAt":10,"updatedAt":10},
                  {"id":"dup-1","timestamp":20,"kind":"rest_stop","createdAt":20,"updatedAt":20}
                ]}
            """.trimIndent().toByteArray(Charsets.UTF_8)
        )

        for ((label, payload) in cases) {
            val dir = File(tempDir, "corrupt-$label").apply { mkdirs() }
            val file = File(dir, TripManualMarkerStore.STORAGE_FILE_NAME)
            file.writeBytes(payload)

            val store = TripManualMarkerStore(storageDir = dir, debounceIntervalSec = 0.0)
            try {
                assertTrue("[$label] must enter Corrupted state", store.storageState is TripManualMarkerStore.StorageState.Corrupted)
                val addRes = store.addHistoricalMarker("trip-x", TripManualMarkerKind.GENERAL, timestamp = 50.0)
                assertTrue("[$label] writes must be blocked", addRes.isFailure)
                assertTrue(addRes.exceptionOrNull() is TripManualMarkerStore.MarkerStoreError.StorageBlocked)
                assertArrayEquals("[$label] original file bytes must never be clobbered", payload, file.readBytes())
            } finally {
                store.shutdown()
            }
        }

        // Transient EACCES read error -> ReadFailed (not Corrupted, not Healthy) -> blocks writes
        val dirPerm = File(tempDir, "read-failed").apply { mkdirs() }
        val faultFs = MarkerFaultTripFileSystem()
        faultFs.readDataHook = { file ->
            if (file.name == TripManualMarkerStore.STORAGE_FILE_NAME) {
                throw AccessDeniedException(file.absolutePath)
            }
        }
        val storePerm = TripManualMarkerStore(storageDir = dirPerm, fileSystem = faultFs, debounceIntervalSec = 0.0)
        try {
            assertTrue(storePerm.storageState is TripManualMarkerStore.StorageState.ReadFailed)
            assertTrue(storePerm.addHistoricalMarker("trip-x", TripManualMarkerKind.GENERAL, timestamp = 50.0).isFailure)
        } finally {
            storePerm.shutdown()
        }
    }

    @Test
    fun f04_asyncFifoRaceEliminationAndBindOnlyAfterFormalArchiveAndStartupRecovery() {
        val store = TripManualMarkerStore(storageDir = tempDir, debounceIntervalSec = 0.0)
        try {
            val sid = "ride-session-fifo"
            val bindCountRef = AtomicReference<Int>(-1)
            val latch = CountDownLatch(1)

            // Queue live marker add followed immediately by formal archive bind on FIFO serial executor
            store.addLiveMarkerAsync(rideSessionId = sid, kind = TripManualMarkerKind.SCENIC, timestamp = 100.0)
            store.addLiveMarkerAsync(rideSessionId = sid, kind = TripManualMarkerKind.GENERAL, timestamp = 150.0)
            store.bindRideSessionAsync(rideSessionId = sid, toTripId = sid) { res ->
                bindCountRef.set(res.getOrDefault(-1))
                latch.countDown()
            }

            assertTrue(latch.await(5, TimeUnit.SECONDS))
            assertEquals("FIFO executor must bind both markers added immediately before archive", 2, bindCountRef.get())
            assertEquals(2, store.markersForTripId(sid).size)
            assertTrue(store.markersForRideSessionId(sid).isEmpty())

            // Simulate archive retry / app restart recovery: live markers remain unbound while archive hasn't committed
            val sid2 = "ride-session-retry"
            assertTrue(store.addLiveMarker(rideSessionId = sid2, kind = TripManualMarkerKind.ROAD_HAZARD, timestamp = 200.0).isSuccess)
            assertEquals(0, store.markersForTripId(sid2).size)
            assertEquals(1, store.unboundLiveMarkers().size)

            // Cold restart & startup recovery auto-binds once sid2 is in archivedTripIds
            val store2 = TripManualMarkerStore(storageDir = tempDir, debounceIntervalSec = 0.0)
            try {
                val report = store2.recoverUnboundLiveMarkers(archivedTripIds = setOf(sid, sid2)).getOrThrow()
                assertEquals(1, report.boundCount)
                assertEquals(0, report.detachedCount)
                assertEquals(1, store2.markersForTripId(sid2).size)
                assertTrue(store2.unboundLiveMarkers().isEmpty())
            } finally {
                store2.shutdown()
            }
        } finally {
            store.shutdown()
        }
    }

    @Test
    fun f04_discardDraftWriteFailurePersistsCompensationQueueAndRecoversToUnassigned() {
        val faultFs = MarkerFaultTripFileSystem()
        val store1 = TripManualMarkerStore(storageDir = tempDir, fileSystem = faultFs, debounceIntervalSec = 0.0)
        try {
            val discardedSid = "draft-discard-session"
            val m1 = store1.addLiveMarker(
                rideSessionId = discardedSid,
                kind = TripManualMarkerKind.VEHICLE_ANOMALY,
                timestamp = 300.0,
                note = "掉电测试"
            ).getOrThrow()

            // Inject ENOSPC ONLY on manual_markers.json during discard-draft detach, allowing compensation queue write
            faultFs.writeAtomicHook = { file, _ ->
                if (file.name == TripManualMarkerStore.STORAGE_FILE_NAME) {
                    throw IOException("No space left on device")
                }
            }

            val detachFail = store1.detachMarkersForDiscardedSession(discardedSid)
            assertTrue("Detach must report failure when manual_markers.json write fails", detachFail.isFailure)
            assertTrue(
                "Compensation queue file must persist discarded sessionId",
                store1.pendingDiscardsFile.exists()
            )
            assertTrue(store1.pendingDiscardCompensations().contains(discardedSid))
            // Marker is still unbound live in memory (write-before-commit)
            assertEquals(discardedSid, store1.markerById(m1.id)?.rideSessionId)

            // Clear fault and simulate cold start recovery
            faultFs.writeAtomicHook = null
            val store2 = TripManualMarkerStore(storageDir = tempDir, fileSystem = faultFs, debounceIntervalSec = 0.0)
            try {
                assertTrue(store2.pendingDiscardCompensations().contains(discardedSid))
                val recovery = store2.recoverUnboundLiveMarkers(archivedTripIds = emptySet()).getOrThrow()
                assertEquals(0, recovery.boundCount)
                assertEquals(1, recovery.detachedCount)
                assertFalse("Compensation queue must be cleared after replay", store2.pendingDiscardsFile.exists())

                val unassigned = store2.unassignedMarkers()
                assertEquals(1, unassigned.size)
                assertEquals(m1.id, unassigned[0].id)
                assertTrue(unassigned[0].isUnassigned)
                assertTrue(unassigned[0].isUnassignedFromRevert)

                // Unassigned management: reassign to another trip & verify
                val reassigned = store2.reassignMarker(m1.id, toTripId = "trip-target-99").getOrThrow()
                assertEquals("trip-target-99", reassigned.tripId)
                assertFalse(reassigned.isUnassigned)
                assertTrue(store2.unassignedMarkers().isEmpty())
                assertEquals(1, store2.markersForTripId("trip-target-99").size)

                // Delete marker
                assertEquals(true, store2.deleteMarker(m1.id).getOrThrow())
                assertTrue(store2.allMarkers().isEmpty())
            } finally {
                store2.shutdown()
            }
        } finally {
            store1.shutdown()
        }
    }

    @Test
    fun f04_mergeSplitRevertHooksBundleImportExportAndDualMarkerToF03Range() {
        val store = TripManualMarkerStore(storageDir = tempDir, debounceIntervalSec = 0.0)
        try {
            val mA = store.addHistoricalMarker("trip-A", TripManualMarkerKind.TEST_START, timestamp = 1_010.0).getOrThrow()
            val mB = store.addHistoricalMarker("trip-B", TripManualMarkerKind.TEST_END, timestamp = 1_050.0).getOrThrow()

            // Merge trip-A + trip-B -> trip-M
            assertEquals(2, store.rebindMarkersForMerge(listOf("trip-A", "trip-B"), "trip-M").getOrThrow())
            assertEquals(2, store.markersForTripId("trip-M").size)

            // Split trip-M at t=1030 -> trip-S1 (<1030), trip-S2 (>=1030)
            assertEquals(2, store.rebindMarkersForSplit("trip-M", 1_030.0, "trip-S1", "trip-S2").getOrThrow())
            assertEquals(listOf(mA.id), store.markersForTripId("trip-S1").map { it.id })
            assertEquals(listOf(mB.id), store.markersForTripId("trip-S2").map { it.id })

            // Revert trip-S2 -> mB becomes unassigned
            assertEquals(1, store.detachMarkersForRevert(setOf("trip-S2")).getOrThrow())
            assertEquals(listOf(mB.id), store.unassignedMarkers().map { it.id })

            // JSON export & import roundtrip into a fresh store
            val exported = store.exportJson()
            val dir2 = File(tempDir, "import-target").apply { mkdirs() }
            val store2 = TripManualMarkerStore(storageDir = dir2, debounceIntervalSec = 0.0)
            try {
                assertEquals(2, store2.importJson(exported).getOrThrow())
                assertEquals(2, store2.allMarkers().size)
            } finally {
                store2.shutdown()
            }

            // Dual markers directly drive F03 TripRangeSelectionEngine
            val range = TripManualMarker.rangeFromMarkers(mA, mB)
            assertNotNull(range)
            val pts = (0..60).map { i ->
                RideAnalyticsTrackPoint(
                    timestamp = 1_000.0 + i,
                    latitude = 31.23 + i * 0.0001,
                    longitude = 121.47,
                    altitudeMeters = 10.0,
                    speedKmh = 36.0,
                    powerWatts = 720.0
                )
            }
            val coreTrip = RideAnalyticsTrip(
                summary = RideAnalyticsSummary(
                    id = "trip-M",
                    startedAt = 1_000.0,
                    endedAt = 1_060.0,
                    durationSec = 60.0,
                    distanceKm = 0.6,
                    avgSpeedKmh = 36.0,
                    maxSpeedKmh = 36.0,
                    consumedWh = 12.0,
                    regenWh = 0.0,
                    avgWhPerKm = 20.0,
                    peakPowerWatts = 720.0,
                    peakRegenWatts = 0.0,
                    maxCellDeltaMv = null,
                    archiveReason = "manual"
                ),
                trackPoints = pts
            )
            val analysis = TripRangeSelectionEngine.analyze(
                trip = coreTrip,
                startTimestamp = range!!.first,
                endTimestamp = range.second,
                manualMarkers = listOf(mA, mB)
            )
            assertEquals(40.0, analysis.elapsedDurationSec, 1e-6)
            assertEquals(0.4, analysis.distanceKm, 0.01)
            assertEquals(2, analysis.manualMarkers.size)
        } finally {
            store.shutdown()
        }
    }

    // =========================================================================
    // QA Regression 1: Real TripDraftCoordinator transactional discard + double ENOSPC + restart + preserve formal/pending
    // =========================================================================

    @Test
    fun f04_qaCoordinator_wholeTripAndOrphanDiscardDoubleEnospcRecoversAfterRestartWithoutCloudPollution() {
        val tripsDir = File(tempDir, "coord-trips").apply { mkdirs() }
        val markersDir = File(tempDir, "coord-markers").apply { mkdirs() }

        val markerFs = MarkerFaultTripFileSystem()
        val tripFs = DefaultTripFileSystem()
        val recorder = TripRecorderStore(storageDir = tripsDir, underlyingFileSystem = tripFs)
        val hub = CustomRideSessionHub()
        val coord = TripDraftCoordinator(sessionHub = hub, recorderStore = recorder)
        val markerStore = TripManualMarkerStore(storageDir = markersDir, fileSystem = markerFs, debounceIntervalSec = 0.0)

        var cloudDeleteHookCalls = 0
        coord.setCloudDeletionTransactionHooks(
            CloudDeletionTransactionHooks(
                prepare = { cloudDeleteHookCalls += 1 },
                commit = { cloudDeleteHookCalls += 1 },
                rollback = { cloudDeleteHookCalls += 1 }
            )
        )
        coord.setMarkerDetachHook { sid -> markerStore.detachMarkersForDiscardedSessionBarrier(sid) }

        try {
            // 1. Orphan / short-trip draft with live marker -> double ENOSPC on BOTH markers.json AND pending_discards.json!
            val orphanSid = "orphan-sess-qa"
            val draftDir = coord.draftDirectory(orphanSid)
            draftDir.mkdirs()
            File(draftDir, "meta.json").writeText("""{"schemaVersion":1,"sessionId":"$orphanSid","startedAt":1000.0,"lastUpdatedAt":1050.0,"pointCount":5}""")
            val mOrphan = markerStore.addLiveMarker(orphanSid, TripManualMarkerKind.GENERAL, note = "孤立草稿打点").getOrThrow()

            // Inject ENOSPC on ALL markerStore writes (both markers file & pending discards file)
            markerFs.writeAtomicHook = { _, _ -> throw IOException("No space left on device") }
            val orphanDiscardRes = coord.discardDraftSync(orphanSid, forceDiscardWholeTrip = false)
            assertTrue("Double ENOSPC during orphan discard must fail loudly", orphanDiscardRes.isFailure)
            // Isolated orphan-draft marker MUST remain in DraftDiscards/ and MUST NOT pollute whole-trip Deleted/!
            assertTrue(coord.draftDiscardMarkerFile(orphanSid).exists())
            assertFalse("Orphan draft discard must NOT write whole-trip Deleted/ tombstone", coord.deletedMarkerFile(orphanSid).exists())
            // Orphan draft discard MUST NOT invoke cloud deletion hooks!
            assertEquals(0, cloudDeleteHookCalls)

            // 2. Simulate app restart after disk space recovers
            markerFs.writeAtomicHook = null
            val markerStoreRestarted = TripManualMarkerStore(storageDir = markersDir, fileSystem = markerFs, debounceIntervalSec = 0.0)
            val coordRestarted = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = recorder)
            coordRestarted.setMarkerDetachHook { sid -> markerStoreRestarted.detachMarkersForDiscardedSessionBarrier(sid) }
            try {
                val report = coordRestarted.performStartupRecoverySync()
                assertTrue("Recovery errors should be empty after fault clears: ${report.errors}", report.errors.isEmpty())
                assertFalse("Draft-discard marker must be cleaned only AFTER marker detach succeeds", coordRestarted.draftDiscardMarkerFile(orphanSid).exists())
                val detached = markerStoreRestarted.unassignedMarkers()
                assertEquals(listOf(mOrphan.id), detached.map { it.id })
                assertNull(detached.first().rideSessionId)
                assertNull(detached.first().tripId)
            } finally {
                markerStoreRestarted.shutdown()
                coordRestarted.stopMonitoring()
            }

            // 2b. Whole-trip discard (forceDiscardWholeTrip = true) with double ENOSPC + restart recovery
            val wholeSid = "whole-trip-qa"
            val wholeTrip = RecordedTrip(
                summary = CustomTripArchiveSummary(
                    id = wholeSid,
                    startedAt = 1_500.0,
                    endedAt = 1_620.0,
                    durationSec = 120.0,
                    distanceKm = 1.2,
                    avgSpeedKmh = 36.0,
                    maxSpeedKmh = 40.0,
                    consumedWh = 24.0,
                    regenWh = 0.0,
                    avgWhPerKm = 20.0,
                    peakPowerWatts = 800.0,
                    peakRegenWatts = 0.0,
                    maxCellDeltaMv = null,
                    maxCellTempC = null,
                    maxMosTempC = null,
                    archiveReason = "manual"
                ),
                trackPoints = listOf(
                    TripTrackPoint(timestamp = 1_500.0, latitude = 31.23, longitude = 121.47, speedKmh = 36.0),
                    TripTrackPoint(timestamp = 1_620.0, latitude = 31.24, longitude = 121.47, speedKmh = 36.0)
                )
            )
            recorder.save(wholeTrip, bypassMinimumDistance = true)
            val markerStoreWhole = TripManualMarkerStore(storageDir = markersDir, fileSystem = markerFs, debounceIntervalSec = 0.0)
            val coordWhole = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = recorder)
            coordWhole.setMarkerDetachHook { sid -> markerStoreWhole.detachMarkersForDiscardedSessionBarrier(sid) }
            try {
                val mWhole = markerStoreWhole.addLiveMarker(wholeSid, TripManualMarkerKind.VEHICLE_ANOMALY, note = "整趟放弃打点").getOrThrow()
                markerFs.writeAtomicHook = { _, _ -> throw IOException("No space left on device") }
                val wholeRes = coordWhole.discardDraftSync(wholeSid, forceDiscardWholeTrip = true)
                assertTrue("Double ENOSPC during whole-trip discard must fail loudly", wholeRes.isFailure)
                assertTrue("Whole-trip tombstone must remain on disk", coordWhole.deletedMarkerFile(wholeSid).exists())
                assertTrue("Formal trip must already be deleted", recorder.findValidFormalTrip(wholeSid) is TripFileReadOutcome.NotFound)

                // Restart after ENOSPC clears -> marker detaches and formal trip NEVER resurrects
                markerFs.writeAtomicHook = null
                val markerStoreWhole2 = TripManualMarkerStore(storageDir = markersDir, fileSystem = markerFs, debounceIntervalSec = 0.0)
                val coordWhole2 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = recorder)
                coordWhole2.setMarkerDetachHook { sid -> markerStoreWhole2.detachMarkersForDiscardedSessionBarrier(sid) }
                try {
                    val rep = coordWhole2.performStartupRecoverySync()
                    assertTrue("Whole-trip restart recovery should succeed: ${rep.errors}", rep.errors.isEmpty())
                    assertFalse(coordWhole2.deletedMarkerFile(wholeSid).exists())
                    assertTrue(recorder.findValidFormalTrip(wholeSid) is TripFileReadOutcome.NotFound)
                    assertTrue(markerStoreWhole2.unassignedMarkers().any { it.id == mWhole.id })
                } finally {
                    markerStoreWhole2.shutdown()
                    coordWhole2.stopMonitoring()
                }
            } finally {
                markerStoreWhole.shutdown()
                coordWhole.stopMonitoring()
            }

            // 3. Priority 1: Formal trip exists + redundant draft discarded -> MUST NOT detach markers!
            val formalSid = "formal-keep-qa"
            val formalTrip = RecordedTrip(
                summary = CustomTripArchiveSummary(
                    id = formalSid,
                    startedAt = 2_000.0,
                    endedAt = 2_120.0,
                    durationSec = 120.0,
                    distanceKm = 1.5,
                    avgSpeedKmh = 36.0,
                    maxSpeedKmh = 42.0,
                    consumedWh = 30.0,
                    regenWh = 0.0,
                    avgWhPerKm = 20.0,
                    peakPowerWatts = 900.0,
                    peakRegenWatts = 0.0,
                    maxCellDeltaMv = null,
                    maxCellTempC = null,
                    maxMosTempC = null,
                    archiveReason = "manual"
                ),
                trackPoints = listOf(
                    TripTrackPoint(timestamp = 2_000.0, latitude = 31.23, longitude = 121.47, speedKmh = 36.0),
                    TripTrackPoint(timestamp = 2_120.0, latitude = 31.24, longitude = 121.47, speedKmh = 36.0)
                )
            )
            recorder.save(formalTrip, bypassMinimumDistance = true)
            val formalDraftDir = coord.draftDirectory(formalSid)
            formalDraftDir.mkdirs()
            File(formalDraftDir, "meta.json").writeText("""{"schemaVersion":1,"sessionId":"$formalSid","startedAt":2000.0,"lastUpdatedAt":2120.0,"pointCount":2}""")

            val markerStore3 = TripManualMarkerStore(storageDir = markersDir, fileSystem = markerFs, debounceIntervalSec = 0.0)
            val coord3 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = recorder)
            coord3.setMarkerDetachHook { sid -> markerStore3.detachMarkersForDiscardedSessionBarrier(sid) }
            try {
                val mFormal = markerStore3.addLiveMarker(formalSid, TripManualMarkerKind.SCENIC).getOrThrow()
                val formalDraftDiscardRes = coord3.discardDraftSync(formalSid, forceDiscardWholeTrip = false)
                assertTrue(formalDraftDiscardRes.isSuccess)
                assertFalse(formalDraftDir.exists())
                val stillBoundToSession = markerStore3.allMarkers().first { it.id == mFormal.id }
                assertEquals(formalSid, stillBoundToSession.rideSessionId)
                assertFalse(stillBoundToSession.isUnassignedFromRevert)
                assertEquals(1, markerStore3.bindRideSessionBarrier(formalSid, formalSid).getOrThrow())
                assertEquals(listOf(mFormal.id), markerStore3.markersForTripId(formalSid).map { it.id })

                // 4. Priority 2: Independent PendingRetry exists (no draft track dependency) + redundant draft discarded -> MUST NOT detach markers!
                val pendingSid = "pending-keep-qa"
                val pendingTrip = formalTrip.copy(summary = formalTrip.summary.copy(id = pendingSid))
                val pendingRecord = PendingRetryTripRecord(
                    trip = pendingTrip,
                    frozenPacket = null, // independent pending retry (dependsOnDraftTrack == false)
                    retryCount = 1,
                    lastErrorMessage = "simulated transient io"
                )
                val pendingDir = File(tripsDir, "PendingRetries").apply { mkdirs() }
                File(pendingDir, "$pendingSid.json").writeText(TripJsonCodec.encodePendingRetryRecord(pendingRecord))
                val pendingDraftDir = coord3.draftDirectory(pendingSid)
                pendingDraftDir.mkdirs()
                File(pendingDraftDir, "meta.json").writeText("""{"schemaVersion":1,"sessionId":"$pendingSid","startedAt":2000.0,"lastUpdatedAt":2120.0,"pointCount":2}""")

                val mPending = markerStore3.addLiveMarker(pendingSid, TripManualMarkerKind.ROAD_HAZARD).getOrThrow()
                val pendingDraftDiscardRes = coord3.discardDraftSync(pendingSid, forceDiscardWholeTrip = false)
                assertTrue(pendingDraftDiscardRes.isSuccess)
                assertFalse(pendingDraftDir.exists())
                val stillBoundPending = markerStore3.allMarkers().first { it.id == mPending.id }
                assertEquals(pendingSid, stillBoundPending.rideSessionId)
                assertFalse(stillBoundPending.isUnassignedFromRevert)

                // 5. Immediate end-ride (async marker + barrier bind) with transient failure on bind then retry
                val immSid = "immediate-end-qa"
                val writeCount = java.util.concurrent.atomic.AtomicInteger(0)
                markerFs.writeAtomicHook = { _, _ ->
                    // Allow 1st write (async live marker), fail 2nd write (immediate barrier bind) with ENOSPC
                    if (writeCount.incrementAndGet() == 2) {
                        throw IOException("No space left on device")
                    }
                }
                markerStore3.addLiveMarkerAsync(immSid, TripManualMarkerKind.TEST_START, timestamp = 3000.0)
                val failBind = markerStore3.bindRideSessionBarrier(immSid, immSid)
                assertTrue("Bind under ENOSPC must report failure", failBind.isFailure)
                markerFs.writeAtomicHook = null
                val retryBind = markerStore3.bindRideSessionBarrier(immSid, immSid)
                assertTrue(retryBind.isSuccess)
                assertEquals(1, markerStore3.markersForTripId(immSid).size)
            } finally {
                markerStore3.shutdown()
                coord3.stopMonitoring()
            }
        } finally {
            markerStore.shutdown()
            coord.stopMonitoring()
        }
    }

    // =========================================================================
    // QA Round-3 P1: Single-authority full startup recovery chain (`performStartupRecoveryWithMarkersSync`)
    // Covers: main-file-only ENOSPC (no dual compensation write), double ENOSPC, legacy pending_discards compatibility,
    // formal trip / PendingRetry / uncertain read / true orphan, final marker ownership & second-restart idempotence.
    // =========================================================================

    @Test
    fun f04_qaDraftDiscardScope_formalOrPendingAppearingBeforeRestartIsNeverDeletedAndUncertainReadPreservesEvidence() {
        val tripsDir = File(tempDir, "scope-trips").apply { mkdirs() }
        val markersDir = File(tempDir, "scope-markers").apply { mkdirs() }

        val tripFs = MarkerFaultTripFileSystem()
        val markerFs = MarkerFaultTripFileSystem()
        val recorder = TripRecorderStore(storageDir = tripsDir, underlyingFileSystem = tripFs)
        val coord = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = recorder)
        val markerStore = TripManualMarkerStore(storageDir = markersDir, fileSystem = markerFs, debounceIntervalSec = 0.0)
        coord.setMarkerDetachHook { sid -> markerStore.detachMarkersForDiscardedSessionBarrier(sid) }

        fun makeTrip(sid: String): RecordedTrip = RecordedTrip(
            summary = CustomTripArchiveSummary(
                id = sid,
                startedAt = 4_000.0,
                endedAt = 4_120.0,
                durationSec = 120.0,
                distanceKm = 1.6,
                avgSpeedKmh = 38.0,
                maxSpeedKmh = 45.0,
                consumedWh = 32.0,
                regenWh = 0.0,
                avgWhPerKm = 20.0,
                peakPowerWatts = 950.0,
                peakRegenWatts = 0.0,
                maxCellDeltaMv = null,
                maxCellTempC = null,
                maxMosTempC = null,
                archiveReason = "manual"
            ),
            trackPoints = listOf(
                TripTrackPoint(timestamp = 4_000.0, latitude = 31.23, longitude = 121.47, speedKmh = 38.0),
                TripTrackPoint(timestamp = 4_120.0, latitude = 31.24, longitude = 121.47, speedKmh = 38.0)
            )
        )

        fun writeLegacyPendingDiscards(sessionIds: List<String>) {
            val arr = sessionIds.joinToString(",") { "\"$it\"" }
            File(markersDir, TripManualMarkerStore.PENDING_DISCARDS_FILE_NAME)
                .writeText("""{"schemaVersion":1,"sessionIds":[$arr]}""")
        }

        try {
            // Case A: ONLY manual_markers.json fails (manual_markers_pending_discards.json writable!) ->
            // coordinator MUST NOT create second compensation queue; formal trip appears before restart ->
            // full production startup chain (`performStartupRecoveryWithMarkersSync`) preserves formal trip AND BINDS marker!
            // Also seed legacy pending_discards.json with sidFormal to prove formal trip wins over legacy compensation!
            val sidFormal = "orphan-then-formal-qa"
            coord.draftDirectory(sidFormal).apply { mkdirs() }
            File(coord.draftDirectory(sidFormal), "meta.json").writeText("""{"schemaVersion":1,"sessionId":"$sidFormal","startedAt":4000.0,"lastUpdatedAt":4120.0,"pointCount":2}""")
            val mFormal = markerStore.addLiveMarker(sidFormal, TripManualMarkerKind.SCENIC).getOrThrow()

            // Fail ONLY manual_markers.json (allow pending_discards.json)
            markerFs.writeAtomicHook = { file, _ ->
                if (file.name == TripManualMarkerStore.STORAGE_FILE_NAME) {
                    throw IOException("No space left on device")
                }
            }
            assertTrue(coord.discardDraftSync(sidFormal, forceDiscardWholeTrip = false).isFailure)
            assertTrue(coord.draftDiscardMarkerFile(sidFormal).exists())
            assertFalse(coord.deletedMarkerFile(sidFormal).exists())
            assertFalse(
                "Coordinator-driven detach failure must NOT write duplicate pending_discards queue",
                markerStore.pendingDiscardsFile.exists()
            )

            // Seed a legacy pending_discards file AND land the formal trip before restart
            markerFs.writeAtomicHook = null
            writeLegacyPendingDiscards(listOf(sidFormal))
            recorder.save(makeTrip(sidFormal), bypassMinimumDistance = true)

            val markerStoreA1 = TripManualMarkerStore(storageDir = markersDir, fileSystem = markerFs, debounceIntervalSec = 0.0)
            val coordA1 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = recorder)
            coordA1.setMarkerDetachHook { sid -> markerStoreA1.detachMarkersForDiscardedSessionBarrier(sid) }
            try {
                val (repA1, mResA1) = coordA1.performStartupRecoveryWithMarkersSync(markerStoreA1)
                assertTrue("Recovery should succeed cleanly: ${repA1.errors}", repA1.errors.isEmpty())
                assertTrue(mResA1.isSuccess)
                assertTrue("Formal trip MUST be preserved", recorder.findValidFormalTrip(sidFormal) is TripFileReadOutcome.Valid)
                assertFalse(coordA1.draftDiscardMarkerFile(sidFormal).exists())
                assertFalse("Legacy pending discard must be retired once bound to formal trip", markerStoreA1.pendingDiscardsFile.exists())
                val boundMarker = markerStoreA1.allMarkers().first { it.id == mFormal.id }
                assertEquals("Full startup chain MUST bind marker to formal tripId (never detach!)", sidFormal, boundMarker.tripId)
                assertNull(boundMarker.rideSessionId)
                assertFalse(boundMarker.isUnassignedFromRevert)
            } finally {
                markerStoreA1.shutdown()
                coordA1.stopMonitoring()
            }

            // Second restart idempotence check for Case A
            val markerStoreA2 = TripManualMarkerStore(storageDir = markersDir, fileSystem = markerFs, debounceIntervalSec = 0.0)
            val coordA2 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = recorder)
            coordA2.setMarkerDetachHook { sid -> markerStoreA2.detachMarkersForDiscardedSessionBarrier(sid) }
            try {
                val (repA2, mResA2) = coordA2.performStartupRecoveryWithMarkersSync(markerStoreA2)
                assertTrue(repA2.errors.isEmpty())
                assertEquals(0, mResA2.getOrThrow().boundCount)
                assertEquals(0, mResA2.getOrThrow().detachedCount)
                assertEquals(sidFormal, markerStoreA2.allMarkers().first { it.id == mFormal.id }.tripId)
            } finally {
                markerStoreA2.shutdown()
                coordA2.stopMonitoring()
            }

            // Case B: ONLY manual_markers.json fails -> independent PendingRetry appears before restart
            // (keep PendingRetry unpromoted by failing formal save during startup) + legacy pending_discards seeded ->
            // full startup chain MUST preserve PendingRetry AND MUST NOT detach marker!
            val sidPending = "orphan-then-pending-qa"
            coord.draftDirectory(sidPending).apply { mkdirs() }
            File(coord.draftDirectory(sidPending), "meta.json").writeText("""{"schemaVersion":1,"sessionId":"$sidPending","startedAt":4000.0,"lastUpdatedAt":4120.0,"pointCount":2}""")
            val mPending = markerStore.addLiveMarker(sidPending, TripManualMarkerKind.ROAD_HAZARD).getOrThrow()

            markerFs.writeAtomicHook = { file, _ ->
                if (file.name == TripManualMarkerStore.STORAGE_FILE_NAME) {
                    throw IOException("No space left on device")
                }
            }
            assertTrue(coord.discardDraftSync(sidPending, forceDiscardWholeTrip = false).isFailure)
            assertTrue(coord.draftDiscardMarkerFile(sidPending).exists())
            assertFalse(markerStore.pendingDiscardsFile.exists())

            markerFs.writeAtomicHook = null
            writeLegacyPendingDiscards(listOf(sidPending))
            val pendingDir = File(tripsDir, "PendingRetries").apply { mkdirs() }
            val pendingRecord = PendingRetryTripRecord(
                trip = makeTrip(sidPending),
                frozenPacket = null,
                retryCount = 1,
                lastErrorMessage = "transient"
            )
            File(pendingDir, "$sidPending.json").writeText(TripJsonCodec.encodePendingRetryRecord(pendingRecord))
            // Keep PendingRetry in PendingRetries (fail formal trip_*.json write) so we test live PendingRetry protection!
            tripFs.writeAtomicHook = { file, _ ->
                if (file.name.startsWith("trip_")) throw IOException("No space left on device")
            }

            val markerStoreB1 = TripManualMarkerStore(storageDir = markersDir, fileSystem = markerFs, debounceIntervalSec = 0.0)
            val coordB1 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = recorder)
            coordB1.setMarkerDetachHook { sid -> markerStoreB1.detachMarkersForDiscardedSessionBarrier(sid) }
            try {
                val (repB1, mResB1) = coordB1.performStartupRecoveryWithMarkersSync(markerStoreB1)
                assertTrue(mResB1.isSuccess)
                assertTrue("PendingRetry must remain protected", File(pendingDir, "$sidPending.json").exists())
                assertTrue(repB1.pendingFailedTrips.any { it.id == sidPending })
                assertFalse(coordB1.draftDiscardMarkerFile(sidPending).exists())
                val keptPendingMarker = markerStoreB1.allMarkers().first { it.id == mPending.id }
                assertEquals("Full startup chain MUST NOT detach marker while PendingRetry is alive", sidPending, keptPendingMarker.rideSessionId)
                assertNull(keptPendingMarker.tripId)
                assertFalse(keptPendingMarker.isUnassignedFromRevert)
            } finally {
                tripFs.writeAtomicHook = null
                markerStoreB1.shutdown()
                coordB1.stopMonitoring()
            }

            // Second restart for Case B with disk space restored -> PendingRetry promotes to formal & marker binds cleanly!
            val markerStoreB2 = TripManualMarkerStore(storageDir = markersDir, fileSystem = markerFs, debounceIntervalSec = 0.0)
            val coordB2 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = recorder)
            coordB2.setMarkerDetachHook { sid -> markerStoreB2.detachMarkersForDiscardedSessionBarrier(sid) }
            try {
                val (repB2, mResB2) = coordB2.performStartupRecoveryWithMarkersSync(markerStoreB2)
                assertTrue(repB2.errors.isEmpty())
                assertTrue(mResB2.isSuccess)
                assertTrue(recorder.findValidFormalTrip(sidPending) is TripFileReadOutcome.Valid)
                assertEquals(sidPending, markerStoreB2.allMarkers().first { it.id == mPending.id }.tripId)
            } finally {
                markerStoreB2.shutdown()
                coordB2.stopMonitoring()
            }

            // Case C: Uncertain read (IOFailure on PendingRetries/<sidUncertain>.json) + legacy pending_discards seeded ->
            // full startup chain MUST NOT detach marker AND MUST preserve BOTH .draftdiscard AND legacy pending_discards!
            // After IO error clears with no formal/pending present -> next full startup detaches marker & clears all evidence;
            // subsequent restart is idempotent!
            val sidUncertain = "orphan-uncertain-io-qa"
            coord.draftDirectory(sidUncertain).apply { mkdirs() }
            File(coord.draftDirectory(sidUncertain), "meta.json").writeText("""{"schemaVersion":1,"sessionId":"$sidUncertain","startedAt":4000.0,"lastUpdatedAt":4120.0,"pointCount":2}""")
            val mUncertain = markerStore.addLiveMarker(sidUncertain, TripManualMarkerKind.GENERAL).getOrThrow()

            // Double ENOSPC (all marker files fail)
            markerFs.writeAtomicHook = { _, _ -> throw IOException("No space left on device") }
            assertTrue(coord.discardDraftSync(sidUncertain, forceDiscardWholeTrip = false).isFailure)
            assertTrue(coord.draftDiscardMarkerFile(sidUncertain).exists())
            markerFs.writeAtomicHook = null
            writeLegacyPendingDiscards(listOf(sidUncertain))

            File(pendingDir, "$sidUncertain.json").writeText("placeholder")
            tripFs.readDataHook = { f ->
                if (f.name == "$sidUncertain.json") throw AccessDeniedException(f.absolutePath)
            }
            val markerStoreC1 = TripManualMarkerStore(storageDir = markersDir, fileSystem = markerFs, debounceIntervalSec = 0.0)
            val coordC1 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = recorder)
            coordC1.setMarkerDetachHook { sid -> markerStoreC1.detachMarkersForDiscardedSessionBarrier(sid) }
            try {
                val (repC1, mResC1) = coordC1.performStartupRecoveryWithMarkersSync(markerStoreC1)
                assertTrue("Uncertain read must report recovery error", repC1.errors.isNotEmpty())
                assertTrue(repC1.uncertainSessionIds.contains(sidUncertain))
                assertTrue(mResC1.isSuccess)
                assertEquals("Uncertain session MUST NOT be detached", 0, mResC1.getOrThrow().detachedCount)
                assertTrue("Draft-discard evidence MUST be preserved on uncertain read", coordC1.draftDiscardMarkerFile(sidUncertain).exists())
                assertTrue(
                    "Legacy pending discard MUST NOT be evicted while session state is uncertain",
                    markerStoreC1.pendingDiscardCompensations().contains(sidUncertain)
                )
                val stillLive = markerStoreC1.allMarkers().first { it.id == mUncertain.id }
                assertEquals(sidUncertain, stillLive.rideSessionId)
                assertFalse(stillLive.isUnassignedFromRevert)
            } finally {
                markerStoreC1.shutdown()
                coordC1.stopMonitoring()
            }

            // Clear IO error and remove placeholder -> confirmed true orphan -> full startup chain detaches & clears all evidence
            tripFs.readDataHook = null
            File(pendingDir, "$sidUncertain.json").delete()
            val markerStoreC2 = TripManualMarkerStore(storageDir = markersDir, fileSystem = markerFs, debounceIntervalSec = 0.0)
            val coordC2 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = recorder)
            coordC2.setMarkerDetachHook { sid -> markerStoreC2.detachMarkersForDiscardedSessionBarrier(sid) }
            try {
                val (repC2, mResC2) = coordC2.performStartupRecoveryWithMarkersSync(markerStoreC2)
                assertTrue("Confirmed orphan recovery should succeed: ${repC2.errors}", repC2.errors.isEmpty())
                assertTrue(mResC2.isSuccess)
                assertFalse(coordC2.draftDiscardMarkerFile(sidUncertain).exists())
                assertFalse(markerStoreC2.pendingDiscardsFile.exists())
                val unassigned = markerStoreC2.unassignedMarkers().first { it.id == mUncertain.id }
                assertNull(unassigned.tripId)
                assertNull(unassigned.rideSessionId)
                assertTrue(unassigned.isUnassignedFromRevert)
            } finally {
                markerStoreC2.shutdown()
                coordC2.stopMonitoring()
            }

            // Second restart idempotence check for Case C (true orphan stays unassigned cleanly, 0 errors)
            val markerStoreC3 = TripManualMarkerStore(storageDir = markersDir, fileSystem = markerFs, debounceIntervalSec = 0.0)
            val coordC3 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = recorder)
            coordC3.setMarkerDetachHook { sid -> markerStoreC3.detachMarkersForDiscardedSessionBarrier(sid) }
            try {
                val (repC3, mResC3) = coordC3.performStartupRecoveryWithMarkersSync(markerStoreC3)
                assertTrue(repC3.errors.isEmpty())
                assertEquals(0, mResC3.getOrThrow().boundCount)
                assertEquals(0, mResC3.getOrThrow().detachedCount)
                assertTrue(markerStoreC3.unassignedMarkers().any { it.id == mUncertain.id })
            } finally {
                markerStoreC3.shutdown()
                coordC3.stopMonitoring()
            }
        } finally {
            tripFs.readDataHook = null
            tripFs.writeAtomicHook = null
            markerFs.writeAtomicHook = null
            markerStore.shutdown()
            coord.stopMonitoring()
        }
    }

    // =========================================================================
    // QA Round-2 P2: F03 Unified TripRangeEndpointState (swap, 4 nudge buttons before/after swap, reset, clamping, repeat trigger)
    // =========================================================================

    @Test
    fun f03_qaEndpointState_swapNudgeResetClampingAndRepeatTrigger() {
        val minTs = 0.0
        val maxTs = 100.0
        val initial = com.zyfzsi.ninebotdash.ui.custom.TripRangeEndpointState.fromEndpoints(
            pointATs = 10.0,
            pointBTs = 30.0,
            minTs = minTs,
            maxTs = maxTs
        )
        assertFalse(initial.isSwapped)
        assertEquals("A", initial.leftLabel)
        assertEquals("B", initial.rightLabel)
        assertEquals(10.0, initial.normalizedStartTs, 1e-6)
        assertEquals(30.0, initial.normalizedEndTs, 1e-6)

        // 1. Before swap: test all 4 nudge buttons
        val aMinus = initial.nudgeA(-5.0, minTs, maxTs)
        assertEquals(5.0, aMinus.pointATs, 1e-6)
        assertEquals(30.0, aMinus.pointBTs, 1e-6)

        val aPlus = initial.nudgeA(+5.0, minTs, maxTs)
        assertEquals(15.0, aPlus.pointATs, 1e-6)
        assertEquals(30.0, aPlus.pointBTs, 1e-6)

        val bMinus = initial.nudgeB(-5.0, minTs, maxTs)
        assertEquals(10.0, bMinus.pointATs, 1e-6)
        assertEquals(25.0, bMinus.pointBTs, 1e-6)

        val bPlus = initial.nudgeB(+5.0, minTs, maxTs)
        assertEquals(10.0, bPlus.pointATs, 1e-6)
        assertEquals(35.0, bPlus.pointBTs, 1e-6)

        // 2. Swap 10..30 -> displays B: 10s, A: 30s
        val swapped = initial.swap()
        assertTrue(swapped.isSwapped)
        assertEquals("B", swapped.leftLabel)
        assertEquals("A", swapped.rightLabel)
        assertEquals(30.0, swapped.pointATs, 1e-6)
        assertEquals(10.0, swapped.pointBTs, 1e-6)
        assertEquals(10.0, swapped.normalizedStartTs, 1e-6)
        assertEquals(30.0, swapped.normalizedEndTs, 1e-6)

        // Exact QA counterexample: after swap (B:10, A:30), tapping "A -5s" MUST yield B:10, A:25 (NOT B:5, A:30)!
        val swappedAMinus = swapped.nudgeA(-5.0, minTs, maxTs)
        assertTrue(swappedAMinus.isSwapped)
        assertEquals(25.0, swappedAMinus.pointATs, 1e-6)
        assertEquals(10.0, swappedAMinus.pointBTs, 1e-6)
        assertEquals(10.0, swappedAMinus.normalizedStartTs, 1e-6)
        assertEquals(25.0, swappedAMinus.normalizedEndTs, 1e-6)

        val swappedAPlus = swapped.nudgeA(+5.0, minTs, maxTs)
        assertEquals(35.0, swappedAPlus.pointATs, 1e-6)
        assertEquals(10.0, swappedAPlus.pointBTs, 1e-6)

        val swappedBMinus = swapped.nudgeB(-5.0, minTs, maxTs)
        assertEquals(30.0, swappedBMinus.pointATs, 1e-6)
        assertEquals(5.0, swappedBMinus.pointBTs, 1e-6)

        val swappedBPlus = swapped.nudgeB(+5.0, minTs, maxTs)
        assertEquals(30.0, swappedBPlus.pointATs, 1e-6)
        assertEquals(15.0, swappedBPlus.pointBTs, 1e-6)

        // 3. Out-of-bounds & minimum-span clamping (before & after swap)
        val clampMinA = com.zyfzsi.ninebotdash.ui.custom.TripRangeEndpointState(2.0, 30.0).nudgeA(-5.0, minTs, maxTs)
        assertEquals(0.0, clampMinA.pointATs, 1e-6)
        val clampCrossA = com.zyfzsi.ninebotdash.ui.custom.TripRangeEndpointState(28.0, 30.0).nudgeA(+5.0, minTs, maxTs)
        assertEquals(29.0, clampCrossA.pointATs, 1e-6) // respects minSpanSec=1.0, never crosses B

        val clampMaxSwappedA = com.zyfzsi.ninebotdash.ui.custom.TripRangeEndpointState(98.0, 10.0).nudgeA(+5.0, minTs, maxTs)
        assertEquals(100.0, clampMaxSwappedA.pointATs, 1e-6)
        val clampCrossSwappedA = com.zyfzsi.ninebotdash.ui.custom.TripRangeEndpointState(30.0, 28.0).nudgeA(-5.0, minTs, maxTs)
        assertEquals(29.0, clampCrossSwappedA.pointATs, 1e-6) // respects minSpanSec=1.0, never crosses B
        val clampMinSwappedB = com.zyfzsi.ninebotdash.ui.custom.TripRangeEndpointState(30.0, 2.0).nudgeB(-5.0, minTs, maxTs)
        assertEquals(0.0, clampMinSwappedB.pointBTs, 1e-6)

        // 4. Slider update preserves swap orientation
        val sliderSwapped = swapped.withNormalizedSlider(12.0, 48.0, minTs, maxTs)
        assertTrue(sliderSwapped.isSwapped)
        assertEquals(48.0, sliderSwapped.pointATs, 1e-6)
        assertEquals(12.0, sliderSwapped.pointBTs, 1e-6)

        // 5. Reset restores full unswapped range
        val reset = com.zyfzsi.ninebotdash.ui.custom.TripRangeEndpointState.full(minTs, maxTs)
        assertFalse(reset.isSwapped)
        assertEquals(minTs, reset.pointATs, 1e-6)
        assertEquals(maxTs, reset.pointBTs, 1e-6)

        // 6. Repeat external range trigger emits distinct requestId for same timestamps
        val req1 = com.zyfzsi.ninebotdash.ui.custom.TripRangeExternalRequest(1L, 10.0, 30.0)
        val req2 = com.zyfzsi.ninebotdash.ui.custom.TripRangeExternalRequest(2L, 10.0, 30.0)
        assertTrue(req1 != req2)
    }

    // =========================================================================
    // QA Regression 2: Fresh vs Stale GPS Coordinate Freshness Check
    // =========================================================================

    @Test
    fun f04_qaLocationFreshness_staleGpsReturnsNullAndMarkerSavesWithoutCoordinates() {
        val store = TripManualMarkerStore(storageDir = tempDir, debounceIntervalSec = 0.0)
        try {
            val liveFix = com.zyfzsi.ninebotdash.sensor.AndroidLocationMotionProvider.LiveGpsCoordinate(
                latitude = 31.2304,
                longitude = 121.4737,
                accuracyMeters = 6.0,
                bearingDegrees = 90.0,
                fixUptimeSec = 100.0
            )

            // Fresh coordinate (age = 1.0s <= 3.0s) via production resolver -> saved with coordinates
            val freshCoord = com.zyfzsi.ninebotdash.sensor.AndroidLocationMotionProvider.resolveFreshValidCoordinate(
                coord = liveFix,
                atUptimeSec = 101.0,
                maxAgeSec = 3.0
            )
            assertNotNull(freshCoord)
            val mFresh = store.addLiveMarker(
                rideSessionId = "gps-fresh-sess",
                kind = TripManualMarkerKind.GENERAL,
                latitude = freshCoord!!.latitude,
                longitude = freshCoord.longitude,
                speedKmh = 30.0
            ).getOrThrow()
            assertEquals(31.2304, mFresh.latitude!!, 1e-6)
            assertEquals(121.4737, mFresh.longitude!!, 1e-6)

            // Stale coordinate (age = 8.5s > 3.0s) via production resolver -> returns null, marker still saved without coordinates!
            val staleCoord = com.zyfzsi.ninebotdash.sensor.AndroidLocationMotionProvider.resolveFreshValidCoordinate(
                coord = liveFix,
                atUptimeSec = 108.5,
                maxAgeSec = 3.0
            )
            assertNull(staleCoord)
            val mStale = store.addLiveMarker(
                rideSessionId = "gps-fresh-sess",
                kind = TripManualMarkerKind.ROAD_HAZARD,
                latitude = staleCoord?.latitude,
                longitude = staleCoord?.longitude,
                speedKmh = 25.0
            ).getOrThrow()
            assertNull(mStale.latitude)
            assertNull(mStale.longitude)
            assertEquals(25.0, mStale.speedKmh!!, 1e-6)

            // Invalid coordinates (NaN / 0,0) -> rejected
            val invalidFix = liveFix.copy(latitude = Double.NaN)
            assertNull(
                com.zyfzsi.ninebotdash.sensor.AndroidLocationMotionProvider.resolveFreshValidCoordinate(
                    coord = invalidFix,
                    atUptimeSec = 100.5,
                    maxAgeSec = 3.0
                )
            )
            val zeroFix = liveFix.copy(latitude = 0.0, longitude = 0.0)
            assertNull(
                com.zyfzsi.ninebotdash.sensor.AndroidLocationMotionProvider.resolveFreshValidCoordinate(
                    coord = zeroFix,
                    atUptimeSec = 100.5,
                    maxAgeSec = 3.0
                )
            )
        } finally {
            store.shutdown()
        }
    }
}

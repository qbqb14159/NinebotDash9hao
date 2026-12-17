// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.nio.file.Files
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import kotlin.math.sign

/**
 * Codex Round 2 (R2-01 ~ R2-06) comprehensive regression test suite for Android.
 * Covers all 6 pre-fix reproductions plus multi-threaded concurrency, 2-phase crash recovery,
 * SAF fault-injection & recovery, and cross-platform SHA-256 golden vector parity.
 */
class CodexRev2RegressionTest {

    private fun makeTrip(
        id: String,
        startedAt: Double = 1710000000.0,
        endedAt: Double = 1710000600.0,
        updatedAt: Double? = null,
        distanceKm: Double = 3.5,
        note: String? = null,
        trackPoints: List<TripTrackPoint> = listOf(
            TripTrackPoint(timestamp = startedAt, latitude = 31.2304, longitude = 121.4737, altitudeMeters = 10.0, speedKmh = 25.0),
            TripTrackPoint(timestamp = startedAt + 60.0, latitude = 31.2314, longitude = 121.4747, altitudeMeters = 12.0, speedKmh = 30.0),
            TripTrackPoint(timestamp = endedAt, latitude = 31.2324, longitude = 121.4757, altitudeMeters = 11.0, speedKmh = 20.0)
        )
    ): RecordedTrip {
        return RecordedTrip(
            schemaVersion = 2,
            summary = CustomTripArchiveSummary(
                id = id,
                startedAt = startedAt,
                endedAt = endedAt,
                distanceKm = distanceKm,
                durationSec = endedAt - startedAt,
                maxSpeedKmh = 35.0,
                avgSpeedKmh = 25.0,
                peakPowerWatts = 1200.0,
                peakRegenWatts = 200.0,
                consumedWh = 55.0,
                regenWh = 5.0,
                avgWhPerKm = 14.3,
                maxCellDeltaMv = 15,
                maxCellTempC = 32.0,
                maxMosTempC = 45.0,
                archiveReason = "manual",
                note = note,
                updatedAt = updatedAt
            ),
            trackPoints = trackPoints
        )
    }

    // =========================================================================
    // R2-01: Per-Scope Deletion Isolation (Folder A -> Folder B -> Folder A)
    // =========================================================================

    @Test
    fun r2_01_repro_deletingInFolderAMustNotDeleteTripXInFolderB() {
        val root = Files.createTempDirectory("r2_01_repro").toFile()
        try {
            val localDir = File(root, "local")
            val folderA = File(root, "folderA")
            val folderB = File(root, "folderB")
            val localStore = TripRecorderStore(localDir)
            val outbox = TripSyncOutboxStore(localDir)
            val backendA = FileSyncFolderBackend(folderA)
            val backendB = FileSyncFolderBackend(folderB)
            val scopeA = TripSyncOutboxStore.scopeIdFor(backendA.scopeKey)
            val scopeB = TripSyncOutboxStore.scopeIdFor(backendB.scopeKey)

            val tripX = makeTrip(id = "trip-x-cross-scope", updatedAt = 1710001000.0, note = "original")
            localStore.save(tripX, bypassMinimumDistance = true, notifySyncHooks = false)

            TripFolderSyncEngine.syncNow(localStore, backendA, outbox, scopeA, nowSec = 1710002000.0)
            TripFolderSyncEngine.pushTrip(tripX, backendB)
            assertEquals(1, backendB.listJsonFiles().size)

            outbox.recordPendingDeletion(tripX.id, scopeA, nowSec = 1710002100.0)
            localStore.delete(tripX.id, notifySyncHooks = false)

            // Sync #1 & #2 with Folder A
            TripFolderSyncEngine.syncNow(localStore, backendA, outbox, scopeA, nowSec = 1710002200.0)
            assertTrue("Folder A should have tombstone for tripX", backendA.hasTombstone(tripX.id))
            assertEquals("Folder A should have deleted tripX", 0, backendA.listJsonFiles().size)
            TripFolderSyncEngine.syncNow(localStore, backendA, outbox, scopeA, nowSec = 1710002250.0)

            // Switch to Folder B and sync
            TripFolderSyncEngine.syncNow(localStore, backendB, outbox, scopeB, nowSec = 1710002300.0)

            assertFalse("Folder B MUST NOT receive tombstone for tripX deleted in Folder A", backendB.hasTombstone(tripX.id))
            assertEquals("Folder B MUST still contain tripX", 1, backendB.listJsonFiles().size)
            assertTrue("Local store should pull tripX from Folder B", localStore.findValidFormalTrip(tripX.id) is TripFileReadOutcome.Valid)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r2_01_eightStepFolderSwitchAToBToA_noPollutionAndNoResurrection() {
        val root = Files.createTempDirectory("r2_01_8step").toFile()
        try {
            val localDir = File(root, "local")
            val folderA = File(root, "folderA")
            val folderB = File(root, "folderB")
            val localStore = TripRecorderStore(localDir)
            val outbox = TripSyncOutboxStore(localDir)
            val backendA = FileSyncFolderBackend(folderA)
            val backendB = FileSyncFolderBackend(folderB)
            val scopeA = TripSyncOutboxStore.scopeIdFor(backendA.scopeKey)
            val scopeB = TripSyncOutboxStore.scopeIdFor(backendB.scopeKey)

            val tripX = makeTrip(id = "trip-x-8step", updatedAt = 1000.0, note = "shared")
            val tripAOnly = makeTrip(id = "trip-a-only", updatedAt = 1001.0)
            val tripBOnly = makeTrip(id = "trip-b-only", updatedAt = 1002.0)

            // Step 1: Seed Folder A (tripX + tripAOnly) and Folder B (tripX + tripBOnly)
            TripFolderSyncEngine.pushTrip(tripX, backendA)
            TripFolderSyncEngine.pushTrip(tripAOnly, backendA)
            TripFolderSyncEngine.pushTrip(tripX, backendB)
            TripFolderSyncEngine.pushTrip(tripBOnly, backendB)

            // Step 2: Sync with Folder A -> local gets tripX & tripAOnly
            TripFolderSyncEngine.syncNow(localStore, backendA, outbox, scopeA, nowSec = 2000.0)
            assertTrue(localStore.findValidFormalTrip(tripX.id) is TripFileReadOutcome.Valid)

            // Step 3: Delete tripX locally while bound to Folder A (2-phase)
            outbox.preparePendingDeletion(tripX.id, scopeA, nowSec = 2100.0)
            localStore.delete(tripX.id, notifySyncHooks = false)
            outbox.commitPendingDeletion(tripX.id, scopeA, nowSec = 2101.0)

            // Step 4: Switch to Folder B WITHOUT wiping scopeA's outbox/confirmed deletions!
            // Sync with Folder B -> Folder B's tripX MUST NOT be deleted or tombstoned, and is pulled locally.
            TripFolderSyncEngine.syncNow(localStore, backendB, outbox, scopeB, nowSec = 2200.0)
            assertFalse("Folder B must NOT tombstone tripX", backendB.hasTombstone(tripX.id))
            assertTrue("Folder B must still keep tripX", backendB.listJsonFiles().any { it.name.contains(tripX.id) })
            assertTrue("Local pulled tripX from Folder B", localStore.findValidFormalTrip(tripX.id) is TripFileReadOutcome.Valid)
            assertTrue("Local pulled tripBOnly from Folder B", localStore.findValidFormalTrip(tripBOnly.id) is TripFileReadOutcome.Valid)

            // Step 5: Verify pending deletion for scopeA was NOT wiped when switching to Folder B!
            val scopeAPending = outbox.readPendingDeletionsOutcome(scopeA)
            assertTrue(scopeAPending is TripTombstoneReadOutcome.Loaded)
            assertTrue("scopeA pending deletion must survive folder switch", tripX.id in (scopeAPending as TripTombstoneReadOutcome.Loaded).sessionIds)

            // Step 6: Switch back to Folder A and sync -> scopeA pending deletion executes on Folder A!
            TripFolderSyncEngine.syncNow(localStore, backendA, outbox, scopeA, nowSec = 2300.0)
            assertTrue("Folder A must tombstone tripX after switching back", backendA.hasTombstone(tripX.id))
            assertFalse("Folder A must remove tripX json", backendA.listJsonFiles().any { it.name.contains(tripX.id) })

            // Step 7: Local CustomTrips/Deleted/ must NOT have been polluted by cloud sync
            assertFalse(
                "Stage 2 CustomTrips/Deleted/ must stay isolated from cloud sync confirmed deletions",
                tripX.id in TripFolderSyncEngine.readLocalTombstones(localDir)
            )

            // Step 8: Confirmed deletion in scopeA recorded; Folder B remains completely intact
            val scopeAConfirmed = outbox.readConfirmedDeletionsOutcome(scopeA)
            assertTrue(scopeAConfirmed is TripTombstoneReadOutcome.Loaded)
            assertTrue(tripX.id in (scopeAConfirmed as TripTombstoneReadOutcome.Loaded).sessionIds)
            assertFalse("Folder B still has no tombstone for tripX", backendB.hasTombstone(tripX.id))
            assertTrue("Folder B still keeps tripX", backendB.listJsonFiles().any { it.name.contains(tripX.id) })
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r2_01_normalizedScopeIdAndShouldAbortEpochGuard() {
        val root = Files.createTempDirectory("r2_01_scope_abort").toFile()
        try {
            val folderA = File(root, "folderA").apply { mkdirs() }
            val id1 = TripSyncOutboxStore.scopeIdFor(folderA.absolutePath)
            val id2 = TripSyncOutboxStore.scopeIdFor(folderA.absolutePath + "/")
            val id3 = TripSyncOutboxStore.scopeIdFor("file://" + folderA.absolutePath + "///")
            assertEquals("Trailing slash must normalize to identical scopeId", id1, id2)
            assertEquals("file:// prefix must normalize to identical scopeId", id1, id3)

            val saf1 = TripSyncOutboxStore.scopeIdFor("content://com.android.externalstorage.documents/tree/primary%3ATrips")
            val saf2 = TripSyncOutboxStore.scopeIdFor("content://com.android.externalstorage.documents/tree/primary%3ATrips/")
            assertEquals("SAF URI trailing slash must normalize identically", saf1, saf2)

            // shouldAbort halts syncNow immediately without mutating remote
            val localDir = File(root, "local")
            val localStore = TripRecorderStore(localDir)
            localStore.save(makeTrip(id = "trip-abort-test"), bypassMinimumDistance = true, notifySyncHooks = false)
            val backendA = FileSyncFolderBackend(folderA)
            val report = TripFolderSyncEngine.syncNow(
                localStore = localStore,
                backend = backendA,
                shouldAbort = { true }
            )
            assertEquals(0, report.pushedCount)
            assertEquals(0, backendA.listJsonFiles().size)
        } finally {
            root.deleteRecursively()
        }
    }

    // =========================================================================
    // R2-02: CAS Concurrency Protection & Outbox `opSeq`
    // =========================================================================

    @Test
    fun r2_02_repro_staleSyncNowMustNotOverwriteConcurrentLocalEdit() {
        val root = Files.createTempDirectory("r2_02_repro").toFile()
        try {
            val localDir = File(root, "local")
            val remoteDir = File(root, "remote")
            val localStore = TripRecorderStore(localDir)
            val realBackend = FileSyncFolderBackend(remoteDir)

            val localV1 = makeTrip(id = "trip-race", updatedAt = 1000.0, note = "local-v1")
            val remoteV2 = makeTrip(id = "trip-race", updatedAt = 2000.0, note = "remote-v2")
            localStore.save(localV1, bypassMinimumDistance = true, notifySyncHooks = false)
            TripFolderSyncEngine.pushTrip(remoteV2, realBackend)

            var injected = false
            val racingBackend = object : SyncFolderBackend by realBackend {
                override fun readFile(entry: SyncFolderEntry): ByteArray {
                    val bytes = realBackend.readFile(entry)
                    if (!injected) {
                        injected = true
                        localStore.updateNote("trip-race", "local-v3", updatedAt = 3000.0, notifySyncHooks = false)
                    }
                    return bytes
                }
            }

            TripFolderSyncEngine.syncNow(localStore, racingBackend, nowSec = 4000.0)

            val after = localStore.findValidFormalTrip("trip-race")
            assertTrue(after is TripFileReadOutcome.Valid)
            val actualNote = (after as TripFileReadOutcome.Valid).value.summary.note
            assertEquals("Concurrent local edit local-v3 MUST NOT be overwritten by stale remote-v2", "local-v3", actualNote)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r2_02_countDownLatchConcurrentSyncVsUpdateNote_preservesNewerNoteAndOpSeq() {
        val root = Files.createTempDirectory("r2_02_latch").toFile()
        try {
            val localDir = File(root, "local")
            val remoteDir = File(root, "remote")
            val localStore = TripRecorderStore(localDir)
            val outbox = TripSyncOutboxStore(localDir)
            val realBackend = FileSyncFolderBackend(remoteDir)
            val scopeId = TripSyncOutboxStore.scopeIdFor(realBackend.scopeKey)

            val localV1 = makeTrip(id = "trip-latch", updatedAt = 1000.0, note = "local-v1")
            val remoteV2 = makeTrip(id = "trip-latch", updatedAt = 2000.0, note = "remote-v2")
            localStore.save(localV1, bypassMinimumDistance = true, notifySyncHooks = false)
            val opSeq1 = outbox.recordPendingSave(localV1.id, scopeId, nowSec = 1000.0)
            TripFolderSyncEngine.pushTrip(remoteV2, realBackend)

            val syncEnteredRemoteRead = CountDownLatch(1)
            val localEditFinished = CountDownLatch(1)
            val enteredOnce = AtomicBoolean(false)

            val pausingBackend = object : SyncFolderBackend by realBackend {
                override fun readFile(entry: SyncFolderEntry): ByteArray {
                    val data = realBackend.readFile(entry)
                    if (enteredOnce.compareAndSet(false, true)) {
                        syncEnteredRemoteRead.countDown()
                        assertTrue("Timed out waiting for concurrent local edit", localEditFinished.await(5, TimeUnit.SECONDS))
                    }
                    return data
                }
            }

            val syncReportRef = AtomicReference<TripFolderSyncReport?>()
            val syncErrorRef = AtomicReference<Throwable?>()
            val syncThread = Thread {
                try {
                    syncReportRef.set(TripFolderSyncEngine.syncNow(localStore, pausingBackend, outbox, scopeId, nowSec = 4000.0))
                } catch (t: Throwable) {
                    syncErrorRef.set(t)
                }
            }
            syncThread.start()

            assertTrue("Sync thread did not reach remote read", syncEnteredRemoteRead.await(5, TimeUnit.SECONDS))
            val updated = localStore.updateNote("trip-latch", "local-v3-concurrent", updatedAt = 3000.0, notifySyncHooks = false)
            assertNotNull(updated)
            val opSeq2 = outbox.recordPendingSave("trip-latch", scopeId, nowSec = 3000.0)
            assertTrue("Monotonic opSeq must strictly increase", opSeq2 > opSeq1)
            localEditFinished.countDown()

            syncThread.join(5000)
            assertEquals("Sync thread must not throw", null, syncErrorRef.get())

            // 1. Local note MUST still be local-v3-concurrent (CAS skipped stale overwrite)
            val localAfter = localStore.findValidFormalTrip("trip-latch")
            assertTrue(localAfter is TripFileReadOutcome.Valid)
            assertEquals("local-v3-concurrent", (localAfter as TripFileReadOutcome.Valid).value.summary.note)

            // 2. Pending save with opSeq2 MUST still be in outbox (not cleared by opSeq1!)
            val pendingAfter = outbox.readPendingSaveEntriesOutcome(scopeId)
            assertTrue(pendingAfter is TripOutboxReadOutcome.Loaded)
            assertEquals(opSeq2, (pendingAfter as TripOutboxReadOutcome.Loaded).value["trip-latch"])

            // 3. Subsequent drainOutbox pushes local-v3-concurrent to remote and clears outbox
            val drain = TripFolderSyncEngine.drainOutbox(localStore, realBackend, outbox, scopeId, nowSec = 4100.0)
            assertEquals(1, drain.pushedSaves)
            val remoteBytes = realBackend.readTripFileIfPresent(TripFolderSyncEngine.remoteTripFileName("trip-latch"))
            assertNotNull(remoteBytes)
            assertEquals("local-v3-concurrent", TripRecorderStore.decodeValidTrip(remoteBytes!!)?.summary?.note)
            val pendingFinal = outbox.readPendingSaveEntriesOutcome(scopeId) as TripOutboxReadOutcome.Loaded
            assertTrue("Pending save should be cleared after uploading opSeq2", pendingFinal.value.isEmpty())
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r2_02_corruptedLocalFileProtectedFromBlindSyncOverwrite() {
        val root = Files.createTempDirectory("r2_02_corrupted").toFile()
        try {
            val localDir = File(root, "local")
            val remoteDir = File(root, "remote")
            val localStore = TripRecorderStore(localDir)
            val backend = FileSyncFolderBackend(remoteDir)

            val trip = makeTrip(id = "abcd1234-corrupt-test", updatedAt = 2000.0, note = "remote-good")
            TripFolderSyncEngine.pushTrip(trip, backend)

            // Create a corrupted local file matching the trip's 8-char prefix
            localDir.mkdirs()
            val corruptedFile = File(localDir, "trip_1710000000_abcd1234.json")
            val corruptedBytes = "{BROKEN_LOCAL_JSON".toByteArray(Charsets.UTF_8)
            corruptedFile.writeBytes(corruptedBytes)

            val report = TripFolderSyncEngine.syncNow(localStore, backend, nowSec = 3000.0)
            assertEquals("Sync must NOT pull over corrupted local file", 0, report.pulledCount)
            assertTrue("Sync must report failure for protected corrupted local file", report.failedCount >= 1)
            assertArrayEquals("Corrupted local file bytes must remain untouched for recovery", corruptedBytes, corruptedFile.readBytes())
        } finally {
            root.deleteRecursively()
        }
    }

    // =========================================================================
    // R2-03: Two-Phase Pending Deletion & Crash Recovery + Archive Transfer Guard
    // =========================================================================

    @Test
    fun r2_03_repro_pendingDeletionWriteFailureMustNotResurrectOnNextSync() {
        val root = Files.createTempDirectory("r2_03_repro").toFile()
        try {
            val localDir = File(root, "local")
            val remoteDir = File(root, "remote")
            val realFs = DefaultTripFileSystem()
            var failPendingDeletionsWrite = false
            val faultFs = object : TripFileSystem by realFs {
                override fun writeAtomic(data: ByteArray, to: File, fileProtection: Boolean) {
                    if (failPendingDeletionsWrite && to.absolutePath.contains(TripSyncOutboxStore.PENDING_DELETIONS_DIR_NAME)) {
                        throw IOException("ENOSPC: No space left on device")
                    }
                    realFs.writeAtomic(data, to, fileProtection)
                }
            }
            val localStore = TripRecorderStore(localDir, underlyingFileSystem = faultFs)
            val hub = CustomRideSessionHub()
            val coordinator = TripDraftCoordinator(hub, localStore)
            val outbox = TripSyncOutboxStore(localDir, faultFs)
            val backend = FileSyncFolderBackend(remoteDir)
            val scopeId = TripSyncOutboxStore.scopeIdFor(backend.scopeKey)

            val trip = makeTrip(id = "trip-r203", updatedAt = 1000.0)
            localStore.save(trip, bypassMinimumDistance = true, notifySyncHooks = false)
            TripFolderSyncEngine.syncNow(localStore, backend, outbox, scopeId)
            assertEquals(1, backend.listJsonFiles().size)

            coordinator.setCloudDeletionTransactionHooks(
                CloudDeletionTransactionHooks(
                    prepare = { id -> outbox.preparePendingDeletion(id, scopeId) },
                    commit = { id -> outbox.commitPendingDeletion(id, scopeId) },
                    rollback = { id -> outbox.rollbackPendingDeletion(id, scopeId) }
                )
            )

            failPendingDeletionsWrite = true
            val deleteResult = coordinator.deleteFormalTripSync(trip.id)
            failPendingDeletionsWrite = false

            assertTrue("deleteFormalTripSync MUST fail when preparePendingDeletion fails", deleteResult.isFailure)
            assertTrue(
                "Local trip MUST remain intact when preparePendingDeletion fails",
                localStore.findValidFormalTrip(trip.id) is TripFileReadOutcome.Valid
            )
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r2_03_twoPhaseDelete_localDeleteFailureRollsBackPreparing() {
        val root = Files.createTempDirectory("r2_03_rollback").toFile()
        try {
            val localDir = File(root, "local")
            val realFs = DefaultTripFileSystem()
            var failDeletedMarkerWrite = false
            val faultFs = object : TripFileSystem by realFs {
                override fun writeAtomic(data: ByteArray, to: File, fileProtection: Boolean) {
                    if (failDeletedMarkerWrite && to.parentFile?.name == TripFolderSyncEngine.DELETED_DIR_NAME) {
                        throw IOException("EACCES: simulated Step 2 local deletion marker failure")
                    }
                    realFs.writeAtomic(data, to, fileProtection)
                }
            }
            val localStore = TripRecorderStore(localDir, underlyingFileSystem = faultFs)
            val hub = CustomRideSessionHub()
            val coordinator = TripDraftCoordinator(hub, localStore)
            val outbox = TripSyncOutboxStore(localDir, faultFs)
            val scopeId = "scope-rollback-test"

            val trip = makeTrip(id = "trip-r203-rb", updatedAt = 1000.0)
            localStore.save(trip, bypassMinimumDistance = true, notifySyncHooks = false)

            coordinator.setCloudDeletionTransactionHooks(
                CloudDeletionTransactionHooks(
                    prepare = { id -> outbox.preparePendingDeletion(id, scopeId) },
                    commit = { id -> outbox.commitPendingDeletion(id, scopeId) },
                    rollback = { id -> outbox.rollbackPendingDeletion(id, scopeId) }
                )
            )

            failDeletedMarkerWrite = true
            val deleteResult = coordinator.deleteFormalTripSync(trip.id)
            failDeletedMarkerWrite = false

            assertTrue("deleteFormalTripSync must fail when pre-commit local delete step fails", deleteResult.isFailure)
            assertTrue("Local trip must still exist", localStore.findValidFormalTrip(trip.id) is TripFileReadOutcome.Valid)
            val entries = outbox.readPendingDeletionEntriesOutcome(scopeId) as TripOutboxReadOutcome.Loaded
            assertTrue("PREPARING entry must be rolled back on pre-commit delete failure", entries.value.isEmpty())
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r2_03_twoPhaseDelete_crashRecoveryReconcilesPreparingBeforeAndAfterDelete() {
        val root = Files.createTempDirectory("r2_03_crash_reconcile").toFile()
        try {
            val localDir = File(root, "local")
            val remoteDir = File(root, "remote")
            val localStore = TripRecorderStore(localDir)
            val outbox = TripSyncOutboxStore(localDir)
            val backend = FileSyncFolderBackend(remoteDir)
            val scopeId = TripSyncOutboxStore.scopeIdFor(backend.scopeKey)

            // Case A: Crash AFTER Step 2 local delete intent & local delete BEFORE commit ->
            // PREPARING + matching Deleted/ marker -> upgrades to COMMITTED
            val tripDeleted = makeTrip(id = "trip-crash-after-del", updatedAt = 1000.0)
            TripFolderSyncEngine.pushTrip(tripDeleted, backend)
            val txAfterDel = "tx-r203-after-del"
            outbox.preparePendingDeletion(tripDeleted.id, scopeId, nowSec = 1100.0, transactionId = txAfterDel)
            val deletedDir = File(localDir, TripFolderSyncEngine.DELETED_DIR_NAME).apply { mkdirs() }
            File(deletedDir, "${tripDeleted.id}.${TripFolderSyncEngine.TOMBSTONE_EXT}").writeText(
                """{"sessionId":"${tripDeleted.id}","deletedAt":1100.0,"scopeId":"$scopeId","transactionId":"$txAfterDel","stage":"local_delete_intent"}"""
            )

            // Case B: Crash BEFORE local delete -> PREPARING + local still exists -> rolls back PREPARING
            val tripIntact = makeTrip(id = "trip-crash-before-del", updatedAt = 1000.0)
            localStore.save(tripIntact, bypassMinimumDistance = true, notifySyncHooks = false)
            TripFolderSyncEngine.pushTrip(tripIntact, backend)
            outbox.preparePendingDeletion(tripIntact.id, scopeId, nowSec = 1100.0)

            // Fresh outbox instance simulates new process after crash (empty activePreparedTransactions)
            val outboxAfterCrash = TripSyncOutboxStore(localDir)
            TripFolderSyncEngine.syncNow(localStore, backend, outboxAfterCrash, scopeId, nowSec = 1200.0)

            // Case A verified: upgraded to committed, remote deleted & tombstoned, did NOT resurrect locally
            assertTrue(backend.hasTombstone(tripDeleted.id))
            assertTrue(localStore.findValidFormalTrip(tripDeleted.id) is TripFileReadOutcome.NotFound)

            // Case B verified: rolled back, intact on both local and remote
            assertFalse(backend.hasTombstone(tripIntact.id))
            assertTrue(localStore.findValidFormalTrip(tripIntact.id) is TripFileReadOutcome.Valid)
            assertTrue(backend.listJsonFiles().any { it.name.contains(tripIntact.id) })
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r2_03_archiveTransferBlocksActiveScopeDeletedTripAndCorruptedLocalFile() {
        val root = Files.createTempDirectory("r2_03_archive").toFile()
        try {
            val localDir = File(root, "local")
            val localStore = TripRecorderStore(localDir)
            val outbox = TripSyncOutboxStore(localDir)
            val scopeId = "active-scope-archive"

            val deletedTrip = makeTrip(id = "trip-deleted-in-scope", updatedAt = 1000.0)
            val corruptedTrip = makeTrip(id = "deadbeef-corrupt-imp", updatedAt = 1000.0)
            val goodTrip = makeTrip(id = "trip-good-import", updatedAt = 1000.0)

            outbox.recordConfirmedDeletion(deletedTrip.id, scopeId, nowSec = 1100.0)
            localDir.mkdirs()
            val corruptedLocalFile = File(localDir, "trip_1710000000_deadbeef.json")
            val badBytes = "{CORRUPTED".toByteArray(Charsets.UTF_8)
            corruptedLocalFile.writeBytes(badBytes)

            val srcStore = TripRecorderStore(File(root, "src"))
            srcStore.save(deletedTrip, bypassMinimumDistance = true, notifySyncHooks = false)
            srcStore.save(corruptedTrip, bypassMinimumDistance = true, notifySyncHooks = false)
            srcStore.save(goodTrip, bypassMinimumDistance = true, notifySyncHooks = false)
            val bundleBytes = TripArchiveTransfer.exportBackupBundleJson(srcStore)
            val report = TripArchiveTransfer.importData(
                data = bundleBytes,
                store = localStore,
                allowOverwrite = false,
                outboxStore = outbox,
                activeSyncScopeId = scopeId
            )

            assertEquals("Only goodTrip should be imported", 1, report.importedCount)
            assertTrue("deletedTrip must NOT be imported", localStore.findValidFormalTrip(deletedTrip.id) is TripFileReadOutcome.NotFound)
            assertTrue("goodTrip must be imported", localStore.findValidFormalTrip(goodTrip.id) is TripFileReadOutcome.Valid)
            assertArrayEquals("Corrupted local file must NOT be overwritten when !allowOverwrite", badBytes, corruptedLocalFile.readBytes())
            assertTrue("Corrupted local file should be reported as failed", report.failedCount >= 1)
        } finally {
            root.deleteRecursively()
        }
    }

    // =========================================================================
    // R2-04: Remote Deletion Strictly Gated on Confirmed Remote Tombstone
    // =========================================================================

    @Test
    fun r2_04_repro_writeTombstoneFailureMustNotDeleteRemoteTripFile() {
        val root = Files.createTempDirectory("r2_04_repro").toFile()
        try {
            val localDir = File(root, "local")
            val remoteDir = File(root, "remote")
            val localStore = TripRecorderStore(localDir)
            val outbox = TripSyncOutboxStore(localDir)
            val realBackend = FileSyncFolderBackend(remoteDir)
            val scopeId = TripSyncOutboxStore.scopeIdFor(realBackend.scopeKey)

            val trip = makeTrip(id = "trip-r204", updatedAt = 1000.0)
            localStore.save(trip, bypassMinimumDistance = true, notifySyncHooks = false)
            TripFolderSyncEngine.pushTrip(trip, realBackend)

            outbox.recordPendingDeletion(trip.id, scopeId, nowSec = 1100.0)
            localStore.delete(trip.id, notifySyncHooks = false)

            val deleteCalls = AtomicInteger(0)
            val faultBackend = object : SyncFolderBackend by realBackend {
                override fun writeTombstone(sessionId: String, payload: ByteArray) {
                    throw IOException("ENOSPC: remote writeTombstone failed")
                }

                override fun deleteFile(entry: SyncFolderEntry) {
                    deleteCalls.incrementAndGet()
                    realBackend.deleteFile(entry)
                }

                override fun deleteTripFileByName(fileName: String) {
                    deleteCalls.incrementAndGet()
                    realBackend.deleteTripFileByName(fileName)
                }
            }

            val report = TripFolderSyncEngine.syncNow(localStore, faultBackend, outbox, scopeId, nowSec = 1200.0)

            assertEquals("deleteFile MUST NOT be called when writeTombstone failed", 0, deleteCalls.get())
            assertEquals("deletedRemoteCount MUST be 0 when writeTombstone failed", 0, report.deletedRemoteCount)
            assertEquals("Remote trip file MUST remain untouched", 1, realBackend.listJsonFiles().size)
            val remainingPending = outbox.readPendingDeletionsOutcome(scopeId) as TripTombstoneReadOutcome.Loaded
            assertTrue("Pending deletion MUST remain queued for retry", trip.id in remainingPending.sessionIds)
        } finally {
            root.deleteRecursively()
        }
    }

    // =========================================================================
    // R2-05: SAF Interruption Safety, Zero "wt" Fallback & Crash Recovery (6 Scenarios)
    // =========================================================================

    private class FakeSafOps(
        initialFiles: Map<String, ByteArray> = emptyMap(),
        var failStagingWrite: Boolean = false,
        var renameBehavior: (doc: SafChildDoc, newName: String) -> RenameAction = { _, _ -> RenameAction.ALLOW },
        var failDeletePredicate: (doc: SafChildDoc) -> Boolean = { false }
    ) : SafDocumentOps {
        enum class RenameAction { ALLOW, UNSUPPORTED_NULL, THROW_IO }

        val files = LinkedHashMap<String, ByteArray>().apply {
            for ((k, v) in initialFiles) put(k, v.copyOf())
        }
        val wtOpenCount = AtomicInteger(0)
        override val rootDocId: String = "root"
        override val rootToken: Any = "root"
        override val scopeKey: String = "content://fake/tree/saf-test"

        override fun ensureRoot() = Unit

        override fun listChildren(parentDocId: String): List<SafChildDoc> =
            files.keys.map { name -> SafChildDoc(docId = name, displayName = name, mimeType = "application/json", token = name) }

        override fun createDocument(parent: SafChildDoc?, mimeType: String, displayName: String): SafChildDoc {
            files[displayName] = ByteArray(0)
            return SafChildDoc(docId = displayName, displayName = displayName, mimeType = mimeType, token = displayName)
        }

        override fun openInputStream(doc: SafChildDoc): InputStream {
            val data = files[doc.displayName] ?: throw IOException("ENOENT: ${doc.displayName}")
            return ByteArrayInputStream(data)
        }

        override fun openOutputStream(doc: SafChildDoc, mode: String): OutputStream {
            if (mode == "wt") {
                wtOpenCount.incrementAndGet()
                files[doc.displayName] = ByteArray(0)
                return object : OutputStream() {
                    override fun write(b: Int) {
                        throw IOException("EIO: simulated failure during wt write")
                    }
                }
            }
            if (failStagingWrite && doc.displayName.startsWith(SafSyncFolderBackend.STAGING_PREFIX)) {
                return object : OutputStream() {
                    override fun write(b: Int) {
                        throw IOException("ENOSPC: staging write failed")
                    }
                }
            }
            val baos = ByteArrayOutputStream()
            return object : OutputStream() {
                override fun write(b: Int) = baos.write(b)
                override fun write(b: ByteArray, off: Int, len: Int) = baos.write(b, off, len)
                override fun close() {
                    files[doc.displayName] = baos.toByteArray()
                }
            }
        }

        override fun deleteDocument(doc: SafChildDoc): Boolean {
            if (failDeletePredicate(doc)) throw IOException("EIO: delete failed for ${doc.displayName}")
            return files.remove(doc.displayName) != null
        }

        override fun renameDocument(doc: SafChildDoc, newDisplayName: String): SafChildDoc? {
            return when (renameBehavior(doc, newDisplayName)) {
                RenameAction.UNSUPPORTED_NULL -> null
                RenameAction.THROW_IO -> throw IOException("EIO: rename failed ${doc.displayName} -> $newDisplayName")
                RenameAction.ALLOW -> {
                    val data = files.remove(doc.displayName) ?: throw IOException("ENOENT: ${doc.displayName}")
                    files[newDisplayName] = data
                    SafChildDoc(docId = newDisplayName, displayName = newDisplayName, mimeType = doc.mimeType, token = newDisplayName)
                }
            }
        }
    }

    @Test
    fun r2_05_repro_safUnsupportedRenameMustNotFallbackToDestructiveWt() {
        val originalBytes = TripJsonCodec.encodeRecordedTrip(makeTrip(id = "trip-saf-orig")).toByteArray(Charsets.UTF_8)
        val ops = FakeSafOps(
            initialFiles = mapOf("trip_saf.json" to originalBytes),
            renameBehavior = { _, _ -> FakeSafOps.RenameAction.UNSUPPORTED_NULL }
        )
        val backend = SafSyncFolderBackend(ops)
        var threw = false
        try {
            backend.writeTripFile("trip_saf.json", TripJsonCodec.encodeRecordedTrip(makeTrip(id = "trip-saf-new")).toByteArray(Charsets.UTF_8))
        } catch (_: IOException) {
            threw = true
        }
        assertTrue("writeTripFile MUST throw IOException when rename is unsupported on existing target", threw)
        assertEquals("openOutputStream(existing, \"wt\") MUST NEVER be called", 0, ops.wtOpenCount.get())
        assertArrayEquals("Original target bytes MUST remain 100% untouched", originalBytes, ops.files["trip_saf.json"])
        assertTrue("Staging .tmp_ must be cleaned up", ops.files.keys.none { it.startsWith(".tmp_") })
    }

    @Test
    fun r2_05_safStagingWriteFailureLeavesExistingUntouchedAndCleansTmp() {
        val originalBytes = TripJsonCodec.encodeRecordedTrip(makeTrip(id = "trip-saf-1")).toByteArray(Charsets.UTF_8)
        val ops = FakeSafOps(
            initialFiles = mapOf("trip_saf.json" to originalBytes),
            failStagingWrite = true
        )
        val backend = SafSyncFolderBackend(ops)
        var threw = false
        try {
            backend.writeTripFile("trip_saf.json", TripJsonCodec.encodeRecordedTrip(makeTrip(id = "trip-saf-2")).toByteArray(Charsets.UTF_8))
        } catch (_: IOException) {
            threw = true
        }
        assertTrue(threw)
        assertArrayEquals(originalBytes, ops.files["trip_saf.json"])
        assertEquals(setOf("trip_saf.json"), ops.files.keys)
    }

    @Test
    fun r2_05_safPromotionFailureRollsBackBackupToOriginal() {
        val originalBytes = TripJsonCodec.encodeRecordedTrip(makeTrip(id = "trip-saf-orig")).toByteArray(Charsets.UTF_8)
        val ops = FakeSafOps(
            initialFiles = mapOf("trip_saf.json" to originalBytes),
            renameBehavior = { doc, _ ->
                if (doc.displayName.startsWith(SafSyncFolderBackend.STAGING_PREFIX)) {
                    FakeSafOps.RenameAction.THROW_IO
                } else {
                    FakeSafOps.RenameAction.ALLOW
                }
            }
        )
        val backend = SafSyncFolderBackend(ops)
        var threw = false
        try {
            backend.writeTripFile("trip_saf.json", TripJsonCodec.encodeRecordedTrip(makeTrip(id = "trip-saf-new")).toByteArray(Charsets.UTF_8))
        } catch (_: IOException) {
            threw = true
        }
        assertTrue(threw)
        assertArrayEquals("Backup must be rolled back to original filename", originalBytes, ops.files["trip_saf.json"])
        assertTrue("No leftover .bak_ or .tmp_ after clean rollback", ops.files.keys == setOf("trip_saf.json"))
    }

    @Test
    fun r2_05_safPromotionAndRollbackBothFailPreservesBackupAndThrowsRecoveryError() {
        val originalBytes = TripJsonCodec.encodeRecordedTrip(makeTrip(id = "trip-saf-orig")).toByteArray(Charsets.UTF_8)
        val ops = FakeSafOps(
            initialFiles = mapOf("trip_saf.json" to originalBytes),
            renameBehavior = { doc, _ ->
                when {
                    doc.displayName == "trip_saf.json" -> FakeSafOps.RenameAction.ALLOW // backup succeeds
                    doc.displayName.startsWith(SafSyncFolderBackend.STAGING_PREFIX) -> FakeSafOps.RenameAction.THROW_IO // promote fails
                    doc.displayName.startsWith(SafSyncFolderBackend.BACKUP_PREFIX) -> FakeSafOps.RenameAction.THROW_IO // rollback fails
                    else -> FakeSafOps.RenameAction.ALLOW
                }
            }
        )
        val backend = SafSyncFolderBackend(ops)
        var errorMsg: String? = null
        try {
            backend.writeTripFile("trip_saf.json", TripJsonCodec.encodeRecordedTrip(makeTrip(id = "trip-saf-new")).toByteArray(Charsets.UTF_8))
        } catch (e: IOException) {
            errorMsg = e.message
        }
        assertNotNull("Must throw explicit recovery-failure IOException", errorMsg)
        assertTrue("Error message must indicate rollback failure / backup preserved", errorMsg!!.contains("回滚") && errorMsg.contains("备份"))
        val backupKey = ops.files.keys.firstOrNull { it.startsWith(SafSyncFolderBackend.BACKUP_PREFIX) }
        assertNotNull("Backup file MUST be preserved when rollback fails", backupKey)
        assertArrayEquals("Preserved backup bytes must match original", originalBytes, ops.files[backupKey])
    }

    @Test
    fun r2_05_safPromotionSucceedsButBackupDeleteFails_subsequentRecoveryCleansBackup() {
        val originalBytes = TripJsonCodec.encodeRecordedTrip(makeTrip(id = "trip-saf-orig", note = "v1")).toByteArray(Charsets.UTF_8)
        val newBytes = TripJsonCodec.encodeRecordedTrip(makeTrip(id = "trip-saf-orig", note = "v2")).toByteArray(Charsets.UTF_8)
        var failBakDelete = true
        val ops = FakeSafOps(
            initialFiles = mapOf("trip_saf.json" to originalBytes),
            failDeletePredicate = { doc -> failBakDelete && doc.displayName.startsWith(SafSyncFolderBackend.BACKUP_PREFIX) }
        )
        val backend = SafSyncFolderBackend(ops)
        backend.writeTripFile("trip_saf.json", newBytes)

        assertArrayEquals("New bytes must be live at target", newBytes, ops.files["trip_saf.json"])
        assertTrue("Leftover .bak_ exists temporarily because delete failed", ops.files.keys.any { it.startsWith(".bak_") })

        // Subsequent recovery cleans leftover .bak_ once target is verified valid
        failBakDelete = false
        backend.recoverInterruptedWrites()
        assertEquals(setOf("trip_saf.json"), ops.files.keys)
        assertArrayEquals(newBytes, ops.files["trip_saf.json"])
    }

    @Test
    fun r2_05_safProcessKillRecoveryRestoresBackupOrTempAndNeverDeletesSoleValidCopy() {
        val validOrig = TripJsonCodec.encodeRecordedTrip(makeTrip(id = "trip-recover-1", note = "from-bak")).toByteArray(Charsets.UTF_8)
        val validTmp = TripJsonCodec.encodeRecordedTrip(makeTrip(id = "trip-recover-2", note = "from-tmp")).toByteArray(Charsets.UTF_8)

        // Subcase A: target missing, valid .bak_ present -> restored to target
        val opsA = FakeSafOps(initialFiles = mapOf(".bak_12345678_trip_a.json" to validOrig, ".tmp_12345678_trip_a.json" to "{PARTIAL".toByteArray()))
        val backendA = SafSyncFolderBackend(opsA)
        val listedA = backendA.listJsonFiles()
        assertEquals(listOf("trip_a.json"), listedA.map { it.name })
        assertArrayEquals(validOrig, opsA.files["trip_a.json"])
        assertEquals(setOf("trip_a.json"), opsA.files.keys)

        // Subcase B: target & .bak_ missing, valid .tmp_ present -> restored to target
        val opsB = FakeSafOps(initialFiles = mapOf(".tmp_abcdef12_trip_b.json" to validTmp))
        val backendB = SafSyncFolderBackend(opsB)
        val listedB = backendB.listJsonFiles()
        assertEquals(listOf("trip_b.json"), listedB.map { it.name })
        assertArrayEquals(validTmp, opsB.files["trip_b.json"])

        // Subcase C: target missing, sole valid .bak_ present, rename fails -> MUST NOT delete sole valid copy!
        val opsC = FakeSafOps(
            initialFiles = mapOf(".bak_99999999_trip_c.json" to validOrig),
            renameBehavior = { _, _ -> FakeSafOps.RenameAction.THROW_IO }
        )
        val backendC = SafSyncFolderBackend(opsC)
        backendC.recoverInterruptedWrites()
        assertArrayEquals("Sole valid .bak_ MUST NEVER be deleted when restore rename fails", validOrig, opsC.files[".bak_99999999_trip_c.json"])
    }

    // =========================================================================
    // R2-06: NDTRIP-CANON-V2 Streaming SHA-256 & Cross-Platform Golden Vectors
    // =========================================================================

    @Test
    fun r2_06_repro_canonicalHashMustBeSha256AndDetectMiddleTrackPointChange() {
        val base = makeTrip(
            id = "trip-hash-repro",
            startedAt = 1710000000.0,
            endedAt = 1710000600.0,
            updatedAt = 1710000600.0,
            note = "same-note"
        )
        val mutatedPoints = base.trackPoints.toMutableList()
        mutatedPoints[1] = mutatedPoints[1].copy(latitude = mutatedPoints[1].latitude + 0.005)
        val diffMiddle = base.copy(trackPoints = mutatedPoints)

        val h1 = TripFolderSyncEngine.canonicalContentHashHex(base)
        val h2 = TripFolderSyncEngine.canonicalContentHashHex(diffMiddle)

        assertEquals("canonicalContentHashHex MUST be 64-char SHA-256 hex", 64, h1.length)
        assertNotEquals("Changing middle trackPoint coordinate MUST change canonical hash", h1, h2)
    }

    @Test
    fun r2_06_goldenVectorsCrossPlatformSha256AndPairOrderingParity() {
        val vectorFile = locateRepoFile("Custom/test_vectors/canonical_trip_hash_vectors.json")
        assertTrue("Golden vector file must exist at ${vectorFile.absolutePath}", vectorFile.isFile)
        val raw = vectorFile.readText(Charsets.UTF_8)

        val casesJsonList = extractJsonArrayObjects(raw, "cases")
        assertEquals("Golden vector file must contain all 11 cases", 11, casesJsonList.size)

        val tripsByName = LinkedHashMap<String, RecordedTrip>()
        for (caseJson in casesJsonList) {
            val name = extractJsonStringField(caseJson, "name")!!
            val expectedHex = extractJsonStringField(caseJson, "expectedSha256Hex")!!
            val expectedByteCount = extractJsonIntField(caseJson, "expectedCanonicalByteCount")!!
            val tripJson = extractJsonObjectField(caseJson, "trip")!!
            val trip = TripRecorderStore.decodeValidTrip(tripJson.toByteArray(Charsets.UTF_8))
            assertNotNull("Failed to decode golden vector trip '$name'", trip)

            val actualBytes = TripFolderSyncEngine.canonicalBytes(trip!!)
            val actualHex = TripFolderSyncEngine.canonicalContentHashHex(trip)
            assertEquals("Canonical byte count mismatch for case '$name'", expectedByteCount, actualBytes.size)
            assertEquals("SHA-256 hex mismatch for case '$name'", expectedHex, actualHex)
            tripsByName[name] = trip
        }

        val pairJsonList = extractJsonArrayObjects(raw, "pairCases")
        assertEquals("Golden vector file must contain all 8 pairCases", 8, pairJsonList.size)
        for (pairJson in pairJsonList) {
            val pairName = extractJsonStringField(pairJson, "name")!!
            val lhsName = extractJsonStringField(pairJson, "lhs")!!
            val rhsName = extractJsonStringField(pairJson, "rhs")!!
            val expectedSign = extractJsonIntField(pairJson, "expectedCompareSign")!!
            val expectedEqual = extractJsonBooleanField(pairJson, "expectedHashesEqual")!!

            val lhs = tripsByName[lhsName]!!
            val rhs = tripsByName[rhsName]!!
            val cmp = TripFolderSyncEngine.compareCanonicalContentHash(lhs, rhs)
            assertEquals("Compare sign mismatch for pair '$pairName'", expectedSign, cmp.sign)
            assertEquals(
                "Hashes-equal mismatch for pair '$pairName'",
                expectedEqual,
                TripFolderSyncEngine.canonicalContentHashHex(lhs) == TripFolderSyncEngine.canonicalContentHashHex(rhs)
            )
            // Antisymmetry check
            assertEquals("Antisymmetry failed for pair '$pairName'", -expectedSign, TripFolderSyncEngine.compareCanonicalContentHash(rhs, lhs).sign)
        }
    }

    @Test
    fun r2_06_repeatedSyncConvergesDeterministicallyOnEqualTimestampDiffContent() {
        val root = Files.createTempDirectory("r2_06_converge").toFile()
        try {
            val dev1Dir = File(root, "dev1")
            val dev2Dir = File(root, "dev2")
            val cloudDir = File(root, "cloud")
            val store1 = TripRecorderStore(dev1Dir)
            val store2 = TripRecorderStore(dev2Dir)
            val backend = FileSyncFolderBackend(cloudDir)

            val tripA = makeTrip(id = "trip-tie", startedAt = 1000.0, endedAt = 1600.0, updatedAt = 2000.0, note = "same")
            val ptsB = tripA.trackPoints.toMutableList()
            ptsB[1] = ptsB[1].copy(powerWatts = 1850.0)
            val tripB = tripA.copy(trackPoints = ptsB)

            assertEquals("Freshness must be tied", 0, TripFolderSyncEngine.compareFreshness(tripA, tripB))
            val expectedWinner = if (TripFolderSyncEngine.compareCanonicalContentHash(tripA, tripB) > 0) tripA else tripB

            store1.save(tripA, bypassMinimumDistance = true, notifySyncHooks = false)
            store2.save(tripB, bypassMinimumDistance = true, notifySyncHooks = false)

            // Alternate syncs between Device 1 and Device 2
            TripFolderSyncEngine.syncNow(store1, backend, nowSec = 3000.0)
            TripFolderSyncEngine.syncNow(store2, backend, nowSec = 3001.0)
            TripFolderSyncEngine.syncNow(store1, backend, nowSec = 3002.0)

            val final1 = (store1.findValidFormalTrip("trip-tie") as TripFileReadOutcome.Valid).value
            val final2 = (store2.findValidFormalTrip("trip-tie") as TripFileReadOutcome.Valid).value
            assertEquals("Device 1 must converge to deterministic winner", expectedWinner, final1)
            assertEquals("Device 2 must converge to deterministic winner", expectedWinner, final2)

            // Idempotent no-op on subsequent syncs
            val r1 = TripFolderSyncEngine.syncNow(store1, backend, nowSec = 3003.0)
            val r2 = TripFolderSyncEngine.syncNow(store2, backend, nowSec = 3004.0)
            assertEquals(0, r1.totalChangedCount)
            assertEquals(0, r2.totalChangedCount)
        } finally {
            root.deleteRecursively()
        }
    }

    // --- Minimal pure-Kotlin JSON helpers for loading golden vectors without org.json ---

    private fun locateRepoFile(relativePath: String): File {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").canonicalFile
        repeat(6) {
            val candidate = File(dir, relativePath)
            if (candidate.isFile) return candidate
            dir = dir?.parentFile
        }
        return File(relativePath)
    }

    private fun findTopLevelValueStart(json: String, key: String): Int {
        val needle = "\"$key\""
        var idx = 0
        var depth = 0
        var inStr = false
        var escape = false
        while (idx < json.length) {
            val ch = json[idx]
            if (inStr) {
                if (escape) escape = false
                else if (ch == '\\') escape = true
                else if (ch == '"') inStr = false
            } else {
                when (ch) {
                    '"' -> {
                        if (depth == 1 && json.startsWith(needle, idx)) {
                            var j = idx + needle.length
                            while (j < json.length && json[j].isWhitespace()) j++
                            if (j < json.length && json[j] == ':') {
                                j++
                                while (j < json.length && json[j].isWhitespace()) j++
                                return j
                            }
                        }
                        inStr = true
                    }
                    '{', '[' -> depth++
                    '}', ']' -> depth--
                }
            }
            idx++
        }
        return -1
    }

    private fun findMatchingClose(json: String, startIdx: Int, openCh: Char, closeCh: Char): Int {
        var depth = 0
        var inStr = false
        var escape = false
        for (i in startIdx until json.length) {
            val ch = json[i]
            if (inStr) {
                if (escape) escape = false
                else if (ch == '\\') escape = true
                else if (ch == '"') inStr = false
            } else {
                when (ch) {
                    '"' -> inStr = true
                    openCh -> depth++
                    closeCh -> {
                        depth--
                        if (depth == 0) return i
                    }
                }
            }
        }
        return -1
    }

    private fun extractJsonArrayObjects(json: String, key: String): List<String> {
        val arrStart = findTopLevelValueStart(json, key)
        if (arrStart < 0 || json[arrStart] != '[') return emptyList()
        val arrEnd = findMatchingClose(json, arrStart, '[', ']')
        if (arrEnd < 0) return emptyList()
        val result = mutableListOf<String>()
        var i = arrStart + 1
        while (i < arrEnd) {
            while (i < arrEnd && (json[i].isWhitespace() || json[i] == ',')) i++
            if (i < arrEnd && json[i] == '{') {
                val objEnd = findMatchingClose(json, i, '{', '}')
                if (objEnd < 0) break
                result.add(json.substring(i, objEnd + 1))
                i = objEnd + 1
            } else {
                i++
            }
        }
        return result
    }

    private fun extractJsonObjectField(json: String, key: String): String? {
        val start = findTopLevelValueStart(json, key)
        if (start < 0 || json[start] != '{') return null
        val end = findMatchingClose(json, start, '{', '}')
        return if (end > start) json.substring(start, end + 1) else null
    }

    private fun extractJsonStringField(json: String, key: String): String? {
        val start = findTopLevelValueStart(json, key)
        if (start < 0 || json[start] != '"') return null
        val sb = StringBuilder()
        var i = start + 1
        while (i < json.length) {
            val ch = json[i]
            if (ch == '\\' && i + 1 < json.length) {
                i++
                sb.append(json[i])
            } else if (ch == '"') {
                return sb.toString()
            } else {
                sb.append(ch)
            }
            i++
        }
        return null
    }

    private fun extractJsonIntField(json: String, key: String): Int? {
        val start = findTopLevelValueStart(json, key)
        if (start < 0) return null
        var end = start
        while (end < json.length && (json[end] == '-' || json[end].isDigit())) end++
        return json.substring(start, end).toIntOrNull()
    }

    private fun extractJsonBooleanField(json: String, key: String): Boolean? {
        val start = findTopLevelValueStart(json, key)
        if (start < 0) return null
        return when {
            json.startsWith("true", start) -> true
            json.startsWith("false", start) -> false
            else -> null
        }
    }
}

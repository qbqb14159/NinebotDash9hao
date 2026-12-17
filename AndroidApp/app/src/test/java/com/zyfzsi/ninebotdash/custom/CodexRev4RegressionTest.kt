// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.util.concurrent.CountDownLatch
import java.util.concurrent.CyclicBarrier
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference

/**
 * Codex Round 4 (R4-01 & R4-02) full 20-case regression test suite for Android
 * (1:1 parity with Swift `CodexRev4RegressionTests.swift`).
 *
 * - R4-01 (8 cases): 3-state cloud binding (`Unbound` / `BoundPendingResolution` / `Bound`),
 *   fail-closed delete/import guards, legacy scopeId backfill, stale resolution rejection,
 *   and persisted-vs-resolved mismatch convergence without outbox migration.
 * - R4-02 (12 cases): Deterministic crash recovery across Order A, Order B, concurrent
 *   interleaving (`CyclicBarrier`), `drainOutbox`-first, Step 2/Step 3 boundaries, cross-scope
 *   isolation, legacy unattributed/mismatched markers, whole-trip discard, EIO/corrupted JSON
 *   fail-closed, and active in-process transaction protection.
 */
class CodexRev4RegressionTest {

    private fun makeTrip(
        id: String,
        startedAt: Double = 1710000000.0,
        endedAt: Double = 1710000600.0,
        updatedAt: Double? = 1000.0,
        distanceKm: Double = 3.5,
        note: String? = null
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
            trackPoints = listOf(
                TripTrackPoint(timestamp = startedAt, latitude = 31.2304, longitude = 121.4737, altitudeMeters = 10.0, speedKmh = 25.0),
                TripTrackPoint(timestamp = endedAt, latitude = 31.2324, longitude = 121.4757, altitudeMeters = 11.0, speedKmh = 20.0)
            )
        )
    }

    private fun writeAttributedDeletedMarker(
        localDir: File,
        sessionId: String,
        scopeId: String,
        transactionId: String,
        deletedAt: Double = 1010.0,
        stage: String = "local_delete_intent"
    ) {
        val deletedDir = File(localDir, TripFolderSyncEngine.DELETED_DIR_NAME).apply { mkdirs() }
        File(deletedDir, "$sessionId.${TripFolderSyncEngine.TOMBSTONE_EXT}").writeText(
            """{"sessionId":"$sessionId","deletedAt":$deletedAt,"scopeId":"$scopeId","transactionId":"$transactionId","stage":"$stage"}"""
        )
    }

    // =========================================================================
    // R4-01 (8 Cases): 3-State Binding & Legacy Scope Backfill
    // =========================================================================

    @Test
    fun r4_01_01_pendingResolutionBlocksDeletionFailClosed() {
        val root = Files.createTempDirectory("r4_01_01").toFile()
        try {
            val localDir = File(root, "local")
            val localStore = TripRecorderStore(localDir)
            val outbox = TripSyncOutboxStore(localDir)
            val bindingState = TripCloudBindingState()
            val snap = bindingState.restorePersistedBinding(hasPersistedFolder = true, persistedScopeId = null)

            assertTrue(snap.isBound)
            assertTrue(snap.isPendingResolution)
            assertNull(snap.scopeId)

            val trip = makeTrip(id = "trip-r401-01")
            localStore.save(trip, bypassMinimumDistance = true, notifySyncHooks = false)

            val coordinator = TripDraftCoordinator(CustomRideSessionHub(), localStore)
            coordinator.setCloudDeletionTransactionHooks(outbox.makeCloudDeletionTransactionHooks(bindingState))

            val result = coordinator.deleteFormalTripSync(trip.id)
            assertTrue("Deletion MUST fail closed under BoundPendingResolution", result.isFailure)
            assertTrue(
                "Original local trip MUST remain intact",
                localStore.findValidFormalTrip(trip.id) is TripFileReadOutcome.Valid
            )
            assertEquals(
                LocalDeletionMarkerReadOutcome.NotFound,
                TripFolderSyncEngine.readLocalDeletionMarkerOutcome(localStore, trip.id)
            )
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r4_01_02_pendingResolutionBlocksImportFailClosed() {
        val root = Files.createTempDirectory("r4_01_02").toFile()
        try {
            val localDir = File(root, "local")
            val localStore = TripRecorderStore(localDir)
            val outbox = TripSyncOutboxStore(localDir)
            val bindingState = TripCloudBindingState()
            bindingState.restorePersistedBinding(hasPersistedFolder = true, persistedScopeId = null)

            val trip = makeTrip(id = "trip-r401-02")
            val payload = TripArchiveTransfer.exportSingleTripJson(trip)
            val report = TripArchiveTransfer.importData(
                data = payload,
                store = localStore,
                allowOverwrite = true,
                bindingState = bindingState,
                outboxStore = outbox
            )

            assertEquals("Import MUST import 0 trips under BoundPendingResolution", 0, report.importedCount)
            assertTrue("Import MUST report failure under BoundPendingResolution", report.failedCount >= 1)
            assertTrue(report.errors.any { it.contains("首次解析") || it.contains("初始化") })
            assertTrue(localStore.findValidFormalTrip(trip.id) is TripFileReadOutcome.NotFound)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r4_01_03_pendingResolutionSaveThenResolveAndSync() {
        val root = Files.createTempDirectory("r4_01_03").toFile()
        try {
            val localDir = File(root, "local")
            val remoteDir = File(root, "remote")
            val localStore = TripRecorderStore(localDir)
            val outbox = TripSyncOutboxStore(localDir)
            val backend = FileSyncFolderBackend(remoteDir)
            val resolvedScope = TripSyncOutboxStore.scopeIdFor(backend.scopeKey)

            val bindingState = TripCloudBindingState()
            val pendingSnap = bindingState.restorePersistedBinding(hasPersistedFolder = true, persistedScopeId = null)
            assertTrue(pendingSnap.isPendingResolution)

            // Local save succeeds even while pending resolution
            val trip = makeTrip(id = "trip-r401-03", updatedAt = 1000.0)
            localStore.save(trip, bypassMinimumDistance = true, notifySyncHooks = false)

            // Resolve folder scope & backfill
            val persisted = AtomicReference<String?>()
            val outcome = bindingState.applyResolvedBookmarkScope(
                resolvedScopeId = resolvedScope,
                expectedEpoch = pendingSnap.epoch
            ) { persisted.set(it) }

            assertEquals(BookmarkResolutionApplyOutcome.Backfilled(pendingSnap.epoch, resolvedScope), outcome)
            assertEquals(resolvedScope, persisted.get())
            assertEquals(TripCloudBindingStatus.Bound(resolvedScope), bindingState.currentStatus())

            // Full sync pushes the locally saved trip to remote
            val report = TripFolderSyncEngine.syncNow(localStore, backend, outbox, resolvedScope, nowSec = 1050.0)
            assertEquals(1, report.pushedCount)
            assertEquals(1, backend.listJsonFiles().size)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r4_01_04_legacyMissingScopeIdBackfilledThenDeleteAndSyncNoResurrection() {
        val root = Files.createTempDirectory("r4_01_04").toFile()
        try {
            val localDir = File(root, "local")
            val remoteDir = File(root, "remote")
            val localStore = TripRecorderStore(localDir)
            val outbox = TripSyncOutboxStore(localDir)
            val backend = FileSyncFolderBackend(remoteDir)
            val resolvedScope = TripSyncOutboxStore.scopeIdFor(backend.scopeKey)

            val trip = makeTrip(id = "trip-r401-04-legacy", updatedAt = 1000.0)
            localStore.save(trip, bypassMinimumDistance = true, notifySyncHooks = false)
            TripFolderSyncEngine.pushTrip(trip, backend)

            // Legacy restart: folder exists, persistedScopeId missing -> BoundPendingResolution
            val bindingState = TripCloudBindingState()
            val pendingSnap = bindingState.restorePersistedBinding(hasPersistedFolder = true, persistedScopeId = null)
            val coordinator = TripDraftCoordinator(CustomRideSessionHub(), localStore)
            coordinator.setCloudDeletionTransactionHooks(outbox.makeCloudDeletionTransactionHooks(bindingState))

            // Before resolution, deletion is blocked
            assertTrue(coordinator.deleteFormalTripSync(trip.id).isFailure)

            // First sync resolves and backfills scopeId
            val persistedScope = AtomicReference<String?>()
            val apply = bindingState.applyResolvedBookmarkScope(resolvedScope, pendingSnap.epoch) {
                persistedScope.set(it)
            }
            assertTrue(apply is BookmarkResolutionApplyOutcome.Backfilled)
            assertEquals(resolvedScope, persistedScope.get())
            TripFolderSyncEngine.syncNow(localStore, backend, outbox, resolvedScope, nowSec = 1010.0)

            // Same-process deletion now succeeds and commits into resolvedScope outbox
            val delResult = coordinator.deleteFormalTripSync(trip.id)
            assertTrue("Deletion after backfill MUST succeed", delResult.isSuccess)

            val syncAfterDelete = TripFolderSyncEngine.syncNow(localStore, backend, outbox, resolvedScope, nowSec = 1020.0)
            assertEquals("pulledCount must be 0", 0, syncAfterDelete.pulledCount)
            assertEquals("local trips must be 0", 0, localStore.loadAll().size)
            assertFalse("remote trip must be deleted", backend.listJsonFiles().any { it.name.contains(trip.id.take(8)) })
            assertTrue("remote tombstone must exist", backend.hasTombstone(trip.id))
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r4_01_05_switchToBOrUnbindDuringResolutionRejectsStaleBackfill() {
        // Subcase A: Switch to Scope B during resolution
        val stateA = TripCloudBindingState()
        val snapA = stateA.restorePersistedBinding(hasPersistedFolder = true, persistedScopeId = null)
        val persistCallsA = AtomicInteger(0)

        // User switches to Folder B before legacy resolution finishes
        val snapB = stateA.update("scope-B")
        val outcomeA = stateA.applyResolvedBookmarkScope("scope-A", expectedEpoch = snapA.epoch) {
            persistCallsA.incrementAndGet()
        }
        assertTrue("Stale resolution after switch MUST return RejectedStale", outcomeA is BookmarkResolutionApplyOutcome.RejectedStale)
        assertEquals(0, persistCallsA.get())
        assertEquals(TripCloudBindingStatus.Bound("scope-B"), stateA.currentStatus())
        assertEquals(snapB.epoch, stateA.currentEpoch())

        // Subcase B: Unbind during resolution
        val stateU = TripCloudBindingState()
        val snapU = stateU.restorePersistedBinding(hasPersistedFolder = true, persistedScopeId = null)
        val persistCallsU = AtomicInteger(0)

        val unboundSnap = stateU.update(null)
        val outcomeU = stateU.applyResolvedBookmarkScope("scope-A", expectedEpoch = snapU.epoch) {
            persistCallsU.incrementAndGet()
        }
        assertTrue("Stale resolution after unbind MUST return RejectedStale", outcomeU is BookmarkResolutionApplyOutcome.RejectedStale)
        assertEquals(0, persistCallsU.get())
        assertEquals(TripCloudBindingStatus.Unbound, stateU.currentStatus())
        assertEquals(unboundSnap.epoch, stateU.currentEpoch())
    }

    @Test
    fun r4_01_06_resolutionFailureKeepsPendingStatusAndOutbox() {
        val root = Files.createTempDirectory("r4_01_06").toFile()
        try {
            val localDir = File(root, "local")
            val localStore = TripRecorderStore(localDir)
            val outbox = TripSyncOutboxStore(localDir)
            val scopeA = "scope-a-preserved"
            outbox.commitPendingDeletion("trip-existing-outbox", scopeA, nowSec = 900.0)

            val bindingState = TripCloudBindingState()
            val pendingSnap = bindingState.restorePersistedBinding(hasPersistedFolder = true, persistedScopeId = null)

            // Simulate failed/empty resolution attempt
            val outcome = bindingState.applyResolvedBookmarkScope("   ", expectedEpoch = pendingSnap.epoch)
            assertTrue(outcome is BookmarkResolutionApplyOutcome.RejectedStale)
            assertEquals(TripCloudBindingStatus.BoundPendingResolution, bindingState.currentStatus())
            assertEquals(pendingSnap.epoch, bindingState.currentEpoch())

            // Existing outbox entries are untouched
            val pendingA = outbox.readPendingDeletionsOutcome(scopeA) as TripTombstoneReadOutcome.Loaded
            assertTrue("Existing outbox entry must be preserved", "trip-existing-outbox" in pendingA.sessionIds)

            // Deletion remains blocked fail-closed
            val trip = makeTrip(id = "trip-r401-06")
            localStore.save(trip, bypassMinimumDistance = true, notifySyncHooks = false)
            val coordinator = TripDraftCoordinator(CustomRideSessionHub(), localStore)
            coordinator.setCloudDeletionTransactionHooks(outbox.makeCloudDeletionTransactionHooks(bindingState))
            assertTrue(coordinator.deleteFormalTripSync(trip.id).isFailure)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r4_01_07_persistedScopeIdMismatchConvergesWithoutMigratingOldOutbox() {
        val root = Files.createTempDirectory("r4_01_07").toFile()
        try {
            val localDir = File(root, "local")
            val outbox = TripSyncOutboxStore(localDir)
            val oldScope = "scope-old-persisted"
            val realScope = "scope-real-resolved"

            // Seed pending deletion in oldScope
            outbox.commitPendingDeletion("trip-old-del", oldScope, nowSec = 900.0)

            val bindingState = TripCloudBindingState()
            val restored = bindingState.restorePersistedBinding(hasPersistedFolder = true, persistedScopeId = oldScope)
            assertEquals(TripCloudBindingStatus.Bound(oldScope), restored.status)

            val persistedRef = AtomicReference<String?>()
            val outcome = bindingState.applyResolvedBookmarkScope(realScope, expectedEpoch = restored.epoch) {
                persistedRef.set(it)
            }

            assertEquals(
                BookmarkResolutionApplyOutcome.UpdatedMismatch(
                    previousScopeId = oldScope,
                    newEpoch = restored.epoch + 1L,
                    scopeId = realScope
                ),
                outcome
            )
            assertEquals(realScope, persistedRef.get())
            assertEquals(TripCloudBindingStatus.Bound(realScope), bindingState.currentStatus())
            assertEquals(restored.epoch + 1L, bindingState.currentEpoch())

            // Old scope pending deletion MUST NOT be cleared or migrated to realScope
            val oldPending = outbox.readPendingDeletionsOutcome(oldScope) as TripTombstoneReadOutcome.Loaded
            val realPending = outbox.readPendingDeletionEntriesOutcome(realScope) as TripOutboxReadOutcome.Loaded
            assertTrue("Old scope pending deletion must remain intact", "trip-old-del" in oldPending.sessionIds)
            assertTrue("Real scope outbox must NOT receive migrated old deletions", realPending.value.isEmpty())
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r4_01_08_trueUnboundAllowsNormalDeleteImportAndSave() {
        val root = Files.createTempDirectory("r4_01_08").toFile()
        try {
            val localDir = File(root, "local")
            val localStore = TripRecorderStore(localDir)
            val outbox = TripSyncOutboxStore(localDir)
            val bindingState = TripCloudBindingState()
            val unboundSnap = bindingState.restorePersistedBinding(hasPersistedFolder = false, persistedScopeId = null)
            assertEquals(TripCloudBindingStatus.Unbound, unboundSnap.status)
            assertFalse(unboundSnap.isBound)
            assertFalse(unboundSnap.isPendingResolution)

            val tripSave = makeTrip(id = "trip-r401-08-save", startedAt = 1710000000.0, endedAt = 1710000600.0)
            localStore.save(tripSave, bypassMinimumDistance = true, notifySyncHooks = false)

            val tripImport = makeTrip(id = "trip-r401-08-imp", startedAt = 1710001000.0, endedAt = 1710001600.0)
            val impReport = TripArchiveTransfer.importData(
                data = TripArchiveTransfer.exportSingleTripJson(tripImport),
                store = localStore,
                bindingState = bindingState,
                outboxStore = outbox
            )
            assertEquals(1, impReport.importedCount)

            val coordinator = TripDraftCoordinator(CustomRideSessionHub(), localStore)
            coordinator.setCloudDeletionTransactionHooks(outbox.makeCloudDeletionTransactionHooks(bindingState))
            val delRes = coordinator.deleteFormalTripSync(tripSave.id)
            assertTrue("Unbound deletion MUST succeed", delRes.isSuccess)
            assertTrue(localStore.findValidFormalTrip(tripSave.id) is TripFileReadOutcome.NotFound)
        } finally {
            root.deleteRecursively()
        }
    }

    // =========================================================================
    // R4-02 (12 Cases): Deterministic Crash Recovery & 6-Row Truth Table
    // =========================================================================

    @Test
    fun r4_02_01_orderA_syncNowBeforeStartupRecovery_zeroResurrection() {
        val root = Files.createTempDirectory("r4_02_01_order_a").toFile()
        try {
            val localDir = File(root, "local")
            val remoteDir = File(root, "remote")
            val store1 = TripRecorderStore(localDir)
            val outbox1 = TripSyncOutboxStore(localDir)
            val backend = FileSyncFolderBackend(remoteDir)
            val scopeA = TripSyncOutboxStore.scopeIdFor(backend.scopeKey)

            val trip = makeTrip(id = "trip-r402-01-order-a", updatedAt = 1000.0)
            store1.save(trip, bypassMinimumDistance = true, notifySyncHooks = false)
            TripFolderSyncEngine.pushTrip(trip, backend)

            // Process 1: Step 1.5 PREPARING + Step 2 attributed Deleted/<id>.deleted, crash before Step 3
            val txId = "tx-r402-01"
            outbox1.preparePendingDeletion(trip.id, scopeA, nowSec = 1010.0, transactionId = txId)
            writeAttributedDeletedMarker(localDir, trip.id, scopeA, txId, deletedAt = 1010.0)

            // Process 2 (fresh instances): Order A -> syncNow -> performStartupRecovery -> syncNow
            val store2 = TripRecorderStore(localDir)
            val outbox2 = TripSyncOutboxStore(localDir)
            val coordinator2 = TripDraftCoordinator(CustomRideSessionHub(), store2)

            val sync1 = TripFolderSyncEngine.syncNow(store2, backend, outbox2, scopeA, nowSec = 1020.0)
            coordinator2.performStartupRecoverySync(nowSec = 1021.0)
            val sync2 = TripFolderSyncEngine.syncNow(store2, backend, outbox2, scopeA, nowSec = 1022.0)

            assertEquals(0, store2.loadAll().size)
            assertFalse(backend.listJsonFiles().any { it.name.contains(trip.id.take(8)) })
            assertTrue(backend.hasTombstone(trip.id))
            assertEquals(0, sync1.pulledCount)
            assertEquals(0, sync2.pulledCount)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r4_02_02_orderB_startupRecoveryBeforeSyncNow_zeroResurrection() {
        val root = Files.createTempDirectory("r4_02_02_order_b").toFile()
        try {
            val localDir = File(root, "local")
            val remoteDir = File(root, "remote")
            val store1 = TripRecorderStore(localDir)
            val outbox1 = TripSyncOutboxStore(localDir)
            val backend = FileSyncFolderBackend(remoteDir)
            val scopeA = TripSyncOutboxStore.scopeIdFor(backend.scopeKey)

            val trip = makeTrip(id = "trip-r402-02-order-b", updatedAt = 1000.0)
            store1.save(trip, bypassMinimumDistance = true, notifySyncHooks = false)
            TripFolderSyncEngine.pushTrip(trip, backend)

            val txId = "tx-r402-02"
            outbox1.preparePendingDeletion(trip.id, scopeA, nowSec = 1010.0, transactionId = txId)
            writeAttributedDeletedMarker(localDir, trip.id, scopeA, txId, deletedAt = 1010.0)

            // Process 2 (fresh instances): Order B -> performStartupRecovery -> syncNow
            val store2 = TripRecorderStore(localDir)
            val outbox2 = TripSyncOutboxStore(localDir)
            val coordinator2 = TripDraftCoordinator(CustomRideSessionHub(), store2)

            coordinator2.performStartupRecoverySync(nowSec = 1020.0)
            val sync1 = TripFolderSyncEngine.syncNow(store2, backend, outbox2, scopeA, nowSec = 1021.0)

            assertEquals(0, store2.loadAll().size)
            assertFalse(backend.listJsonFiles().any { it.name.contains(trip.id.take(8)) })
            assertTrue(backend.hasTombstone(trip.id))
            assertEquals(0, sync1.pulledCount)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r4_02_03_concurrentInterleaved_syncNowAndStartupRecovery_zeroResurrection() {
        val root = Files.createTempDirectory("r4_02_03_concurrent").toFile()
        try {
            val localDir = File(root, "local")
            val remoteDir = File(root, "remote")
            val store1 = TripRecorderStore(localDir)
            val outbox1 = TripSyncOutboxStore(localDir)
            val backend = FileSyncFolderBackend(remoteDir)
            val scopeA = TripSyncOutboxStore.scopeIdFor(backend.scopeKey)

            val trip = makeTrip(id = "trip-r402-03-conc", updatedAt = 1000.0)
            store1.save(trip, bypassMinimumDistance = true, notifySyncHooks = false)
            TripFolderSyncEngine.pushTrip(trip, backend)

            val txId = "tx-r402-03"
            outbox1.preparePendingDeletion(trip.id, scopeA, nowSec = 1010.0, transactionId = txId)
            writeAttributedDeletedMarker(localDir, trip.id, scopeA, txId, deletedAt = 1010.0)

            // Process 2 (fresh instances): run syncNow and performStartupRecovery concurrently via CyclicBarrier
            val store2 = TripRecorderStore(localDir)
            val outbox2 = TripSyncOutboxStore(localDir)
            val coordinator2 = TripDraftCoordinator(CustomRideSessionHub(), store2)

            val barrier = CyclicBarrier(2)
            val errorRef = AtomicReference<Throwable?>()
            val sync1Ref = AtomicReference<TripFolderSyncReport?>()

            val tSync = Thread {
                try {
                    barrier.await(5, TimeUnit.SECONDS)
                    sync1Ref.set(TripFolderSyncEngine.syncNow(store2, backend, outbox2, scopeA, nowSec = 1020.0))
                } catch (t: Throwable) {
                    errorRef.compareAndSet(null, t)
                }
            }
            val tRecover = Thread {
                try {
                    barrier.await(5, TimeUnit.SECONDS)
                    coordinator2.performStartupRecoverySync(nowSec = 1020.0)
                } catch (t: Throwable) {
                    errorRef.compareAndSet(null, t)
                }
            }
            tSync.start()
            tRecover.start()
            tSync.join(5000)
            tRecover.join(5000)

            assertNull("Concurrent threads must not throw", errorRef.get())
            val sync2 = TripFolderSyncEngine.syncNow(store2, backend, outbox2, scopeA, nowSec = 1025.0)
            assertEquals(0, store2.loadAll().size)
            assertFalse(backend.listJsonFiles().any { it.name.contains(trip.id.take(8)) })
            assertTrue(backend.hasTombstone(trip.id))
            assertEquals(0, sync1Ref.get()?.pulledCount ?: 0)
            assertEquals(0, sync2.pulledCount)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r4_02_04_drainOutboxBeforeStartupRecovery_zeroResurrection() {
        val root = Files.createTempDirectory("r4_02_04_drain").toFile()
        try {
            val localDir = File(root, "local")
            val remoteDir = File(root, "remote")
            val store1 = TripRecorderStore(localDir)
            val outbox1 = TripSyncOutboxStore(localDir)
            val backend = FileSyncFolderBackend(remoteDir)
            val scopeA = TripSyncOutboxStore.scopeIdFor(backend.scopeKey)

            val trip = makeTrip(id = "trip-r402-04-drain", updatedAt = 1000.0)
            store1.save(trip, bypassMinimumDistance = true, notifySyncHooks = false)
            TripFolderSyncEngine.pushTrip(trip, backend)

            val txId = "tx-r402-04"
            outbox1.preparePendingDeletion(trip.id, scopeA, nowSec = 1010.0, transactionId = txId)
            writeAttributedDeletedMarker(localDir, trip.id, scopeA, txId, deletedAt = 1010.0)

            // Process 2 (fresh instances): drainOutbox -> performStartupRecovery -> syncNow
            val store2 = TripRecorderStore(localDir)
            val outbox2 = TripSyncOutboxStore(localDir)
            val coordinator2 = TripDraftCoordinator(CustomRideSessionHub(), store2)

            val drain = TripFolderSyncEngine.drainOutbox(store2, backend, outbox2, scopeA, nowSec = 1020.0)
            assertEquals("drainOutbox must upgrade PREPARING and push remote deletion", 1, drain.pushedDeletions)
            coordinator2.performStartupRecoverySync(nowSec = 1021.0)
            val sync = TripFolderSyncEngine.syncNow(store2, backend, outbox2, scopeA, nowSec = 1022.0)

            assertEquals(0, store2.loadAll().size)
            assertFalse(backend.listJsonFiles().any { it.name.contains(trip.id.take(8)) })
            assertTrue(backend.hasTombstone(trip.id))
            assertEquals(0, sync.pulledCount)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r4_02_05_crashAfterPrepareBeforeDeletedMarker_safelyRollsBackAndProtectsTrip() {
        val root = Files.createTempDirectory("r4_02_05_pre_step2").toFile()
        try {
            val localDir = File(root, "local")
            val remoteDir = File(root, "remote")
            val store1 = TripRecorderStore(localDir)
            val outbox1 = TripSyncOutboxStore(localDir)
            val backend = FileSyncFolderBackend(remoteDir)
            val scopeA = TripSyncOutboxStore.scopeIdFor(backend.scopeKey)

            val trip = makeTrip(id = "trip-r402-05-pre2", updatedAt = 1000.0)
            store1.save(trip, bypassMinimumDistance = true, notifySyncHooks = false)
            TripFolderSyncEngine.pushTrip(trip, backend)

            // Process 1: Step 1.5 PREPARING written, CRASH BEFORE Step 2 Deleted/ marker
            outbox1.preparePendingDeletion(trip.id, scopeA, nowSec = 1010.0, transactionId = "tx-r402-05")

            // Process 2 (fresh instances): syncNow safely rolls back PREPARING and keeps both sides intact
            val store2 = TripRecorderStore(localDir)
            val outbox2 = TripSyncOutboxStore(localDir)
            TripFolderSyncEngine.syncNow(store2, backend, outbox2, scopeA, nowSec = 1020.0)

            assertTrue(store2.findValidFormalTrip(trip.id) is TripFileReadOutcome.Valid)
            assertFalse(backend.hasTombstone(trip.id))
            assertEquals(1, backend.listJsonFiles().size)
            val entries = outbox2.readPendingDeletionEntriesOutcome(scopeA) as TripOutboxReadOutcome.Loaded
            assertTrue("PREPARING must be rolled back", entries.value.isEmpty())
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r4_02_06_step3RemoveFailureKeepsPreparingAndConvergesAfterRestart() {
        val root = Files.createTempDirectory("r4_02_06_step3_fail").toFile()
        try {
            val localDir = File(root, "local")
            val remoteDir = File(root, "remote")
            val realFs = DefaultTripFileSystem()
            val failRemoveJson = AtomicBoolean(false)
            val faultFs = object : TripFileSystem by realFs {
                override fun removeItem(at: File) {
                    if (failRemoveJson.get() && at.extension.equals("json", ignoreCase = true)) {
                        throw IOException("EACCES: simulated Step 3 formal delete failure")
                    }
                    realFs.removeItem(at)
                }
            }

            val store1 = TripRecorderStore(localDir, underlyingFileSystem = faultFs)
            val outbox1 = TripSyncOutboxStore(localDir, faultFs)
            val backend = FileSyncFolderBackend(remoteDir)
            val scopeA = TripSyncOutboxStore.scopeIdFor(backend.scopeKey)
            val bindingState1 = TripCloudBindingState(initialScopeId = scopeA)

            val trip = makeTrip(id = "trip-r402-06-step3", updatedAt = 1000.0)
            store1.save(trip, bypassMinimumDistance = true, notifySyncHooks = false)
            TripFolderSyncEngine.pushTrip(trip, backend)

            val coordinator1 = TripDraftCoordinator(CustomRideSessionHub(), store1)
            coordinator1.setCloudDeletionTransactionHooks(outbox1.makeCloudDeletionTransactionHooks(bindingState1))

            failRemoveJson.set(true)
            val delRes = coordinator1.deleteFormalTripSync(trip.id)
            failRemoveJson.set(false)

            assertTrue("Step 3 failure must return failure", delRes.isFailure)
            // Crucial R4-02 invariants:
            // 1. PREPARING MUST NOT be rolled back because Deleted/<id>.deleted is already persisted!
            val entriesAfterFail = outbox1.readPendingDeletionEntriesOutcome(scopeA) as TripOutboxReadOutcome.Loaded
            assertEquals(PendingDeletionState.PREPARING, entriesAfterFail.value[trip.id]?.state)
            // 2. Active lease MUST be released so reconciliation can pick it up.
            assertFalse(outbox1.isActivePreparedTransaction(trip.id, scopeA))
            // 3. Attributed local deletion marker exists on disk.
            val marker = TripFolderSyncEngine.readLocalDeletionMarkerOutcome(store1, trip.id)
            assertTrue(marker is LocalDeletionMarkerReadOutcome.Loaded)
            assertTrue((marker as LocalDeletionMarkerReadOutcome.Loaded).marker.matchesTransaction(scopeA, entriesAfterFail.value[trip.id]?.transactionId))

            // Process 2 (fresh instances, fault cleared): Order A converges to double-deleted
            val store2 = TripRecorderStore(localDir)
            val outbox2 = TripSyncOutboxStore(localDir)
            val coordinator2 = TripDraftCoordinator(CustomRideSessionHub(), store2)

            val sync1 = TripFolderSyncEngine.syncNow(store2, backend, outbox2, scopeA, nowSec = 1030.0)
            coordinator2.performStartupRecoverySync(nowSec = 1031.0)
            val sync2 = TripFolderSyncEngine.syncNow(store2, backend, outbox2, scopeA, nowSec = 1032.0)

            assertEquals(0, store2.loadAll().size)
            assertFalse(backend.listJsonFiles().any { it.name.contains(trip.id.take(8)) })
            assertTrue(backend.hasTombstone(trip.id))
            assertEquals(0, sync1.pulledCount)
            assertEquals(0, sync2.pulledCount)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r4_02_07_step2DeletedMarkerWriteFailure_rollsBackAndPreservesBothSides() {
        val root = Files.createTempDirectory("r4_02_07_step2_fail").toFile()
        try {
            val localDir = File(root, "local")
            val remoteDir = File(root, "remote")
            val realFs = DefaultTripFileSystem()
            val failStep2 = AtomicBoolean(false)
            val faultFs = object : TripFileSystem by realFs {
                override fun writeAtomic(data: ByteArray, to: File, fileProtection: Boolean) {
                    if (failStep2.get() && to.parentFile?.name == TripFolderSyncEngine.DELETED_DIR_NAME) {
                        throw IOException("ENOSPC: simulated Step 2 Deleted/ write failure")
                    }
                    realFs.writeAtomic(data, to, fileProtection)
                }
            }

            val store = TripRecorderStore(localDir, underlyingFileSystem = faultFs)
            val outbox = TripSyncOutboxStore(localDir, faultFs)
            val backend = FileSyncFolderBackend(remoteDir)
            val scopeA = TripSyncOutboxStore.scopeIdFor(backend.scopeKey)
            val bindingState = TripCloudBindingState(initialScopeId = scopeA)

            val trip = makeTrip(id = "trip-r402-07-step2", updatedAt = 1000.0)
            store.save(trip, bypassMinimumDistance = true, notifySyncHooks = false)
            TripFolderSyncEngine.pushTrip(trip, backend)

            val coordinator = TripDraftCoordinator(CustomRideSessionHub(), store)
            coordinator.setCloudDeletionTransactionHooks(outbox.makeCloudDeletionTransactionHooks(bindingState))

            failStep2.set(true)
            val delRes = coordinator.deleteFormalTripSync(trip.id)
            failStep2.set(false)

            assertTrue(delRes.isFailure)
            val entries = outbox.readPendingDeletionEntriesOutcome(scopeA) as TripOutboxReadOutcome.Loaded
            assertTrue("Step 2 failure MUST roll back PREPARING", entries.value.isEmpty())
            assertFalse(outbox.isActivePreparedTransaction(trip.id, scopeA))

            TripFolderSyncEngine.syncNow(store, backend, outbox, scopeA, nowSec = 1030.0)
            assertTrue(store.findValidFormalTrip(trip.id) is TripFileReadOutcome.Valid)
            assertFalse(backend.hasTombstone(trip.id))
            assertEquals(1, backend.listJsonFiles().size)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r4_02_08_crossScopeIsolation_scopeACrashRestartBoundToScopeB_neverDeletesScopeB() {
        val root = Files.createTempDirectory("r4_02_08_cross_scope").toFile()
        try {
            val localDir = File(root, "local")
            val folderA = File(root, "folderA")
            val folderB = File(root, "folderB")
            val store1 = TripRecorderStore(localDir)
            val outbox1 = TripSyncOutboxStore(localDir)
            val backendA = FileSyncFolderBackend(folderA)
            val backendB = FileSyncFolderBackend(folderB)
            val scopeA = TripSyncOutboxStore.scopeIdFor(backendA.scopeKey)
            val scopeB = TripSyncOutboxStore.scopeIdFor(backendB.scopeKey)

            val trip = makeTrip(id = "trip-r402-08-cross", updatedAt = 1000.0)
            store1.save(trip, bypassMinimumDistance = true, notifySyncHooks = false)
            TripFolderSyncEngine.pushTrip(trip, backendA)
            TripFolderSyncEngine.pushTrip(trip, backendB)

            // Crash in Scope A after Step 1.5 + Step 2
            val txA = "tx-r402-08-a"
            outbox1.preparePendingDeletion(trip.id, scopeA, nowSec = 1010.0, transactionId = txA)
            writeAttributedDeletedMarker(localDir, trip.id, scopeA, txA, deletedAt = 1010.0)

            // Process 2 (fresh instances) restarts bound to Scope B
            val store2 = TripRecorderStore(localDir)
            val outbox2 = TripSyncOutboxStore(localDir)
            val coordinator2 = TripDraftCoordinator(CustomRideSessionHub(), store2)

            coordinator2.performStartupRecoverySync(nowSec = 1020.0)
            TripFolderSyncEngine.syncNow(store2, backendB, outbox2, scopeB, nowSec = 1021.0)

            assertFalse("Folder B MUST NOT receive tombstone from Scope A crash", backendB.hasTombstone(trip.id))
            assertEquals("Folder B MUST still contain trip", 1, backendB.listJsonFiles().size)
            val pendingB = outbox2.readPendingDeletionEntriesOutcome(scopeB) as TripOutboxReadOutcome.Loaded
            assertTrue("Scope B outbox must stay empty", pendingB.value.isEmpty())
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r4_02_09_legacyUnattributedOrMismatchedTxDeletedMarker_neverMatchesNewPreparingOrDeletesScopeB() {
        val root = Files.createTempDirectory("r4_02_09_unattributed").toFile()
        try {
            val localDir = File(root, "local")
            val folderB = File(root, "folderB")
            val store = TripRecorderStore(localDir)
            val outbox = TripSyncOutboxStore(localDir)
            val backendB = FileSyncFolderBackend(folderB)
            val scopeB = TripSyncOutboxStore.scopeIdFor(backendB.scopeKey)

            // Subcase A: Legacy unattributed Deleted/<id>.deleted (no scopeId/transactionId) + PREPARING(scopeB, txB) + valid local trip
            val tripLegacy = makeTrip(id = "trip-r402-09-legacy", updatedAt = 1000.0)
            store.save(tripLegacy, bypassMinimumDistance = true, notifySyncHooks = false)
            TripFolderSyncEngine.pushTrip(tripLegacy, backendB)
            val deletedDir = File(localDir, TripFolderSyncEngine.DELETED_DIR_NAME).apply { mkdirs() }
            File(deletedDir, "${tripLegacy.id}.deleted").writeText("""{"sessionId":"${tripLegacy.id}","deletedAt":999.0}""")
            outbox.preparePendingDeletion(tripLegacy.id, scopeB, nowSec = 1010.0, transactionId = "tx-b-new")

            val markerLegacy = TripFolderSyncEngine.readLocalDeletionMarkerOutcome(store, tripLegacy.id)
            assertTrue(markerLegacy is LocalDeletionMarkerReadOutcome.Loaded)
            assertFalse((markerLegacy as LocalDeletionMarkerReadOutcome.Loaded).marker.matchesTransaction(scopeB, "tx-b-new"))

            // Subcase B: Deleted/<id>.deleted with DIFFERENT transactionId + PREPARING(scopeB, txCurrent) + valid local trip
            val tripMismatch = makeTrip(id = "trip-r402-09-mismatch", startedAt = 1710001000.0, endedAt = 1710001600.0, updatedAt = 1000.0)
            store.save(tripMismatch, bypassMinimumDistance = true, notifySyncHooks = false)
            TripFolderSyncEngine.pushTrip(tripMismatch, backendB)
            writeAttributedDeletedMarker(localDir, tripMismatch.id, scopeB, "tx-b-old", deletedAt = 999.0)
            outbox.preparePendingDeletion(tripMismatch.id, scopeB, nowSec = 1010.0, transactionId = "tx-b-current")

            // Fresh outbox simulates restart: neither marker matches its PREPARING txId, and formal files are valid -> both safely rolled back!
            val outbox2 = TripSyncOutboxStore(localDir)
            TripFolderSyncEngine.syncNow(store, backendB, outbox2, scopeB, nowSec = 1020.0)

            assertFalse("Folder B MUST NOT tombstone legacy-marker trip", backendB.hasTombstone(tripLegacy.id))
            assertFalse("Folder B MUST NOT tombstone mismatched-tx trip", backendB.hasTombstone(tripMismatch.id))
            assertEquals("Folder B MUST preserve both trips", 2, backendB.listJsonFiles().size)
            val entriesB = outbox2.readPendingDeletionEntriesOutcome(scopeB) as TripOutboxReadOutcome.Loaded
            assertTrue("Both non-matching PREPARING entries must roll back", entriesB.value.isEmpty())
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r4_02_10_wholeTripDiscardCrashAfterStep2_orderAAndOrderB_zeroResurrection() {
        fun runScenario(orderA: Boolean) {
            val root = Files.createTempDirectory(if (orderA) "r4_02_10_a" else "r4_02_10_b").toFile()
            try {
                val localDir = File(root, "local")
                val remoteDir = File(root, "remote")
                val realFs = DefaultTripFileSystem()
                val failStep3 = AtomicBoolean(false)
                val faultFs = object : TripFileSystem by realFs {
                    override fun removeItem(at: File) {
                        if (failStep3.get() && at.extension.equals("json", ignoreCase = true)) {
                            throw IOException("EIO: simulated crash at Step 3 of whole-trip discard")
                        }
                        realFs.removeItem(at)
                    }
                }

                val store1 = TripRecorderStore(localDir, underlyingFileSystem = faultFs)
                val outbox1 = TripSyncOutboxStore(localDir, faultFs)
                val backend = FileSyncFolderBackend(remoteDir)
                val scopeA = TripSyncOutboxStore.scopeIdFor(backend.scopeKey)
                val binding1 = TripCloudBindingState(initialScopeId = scopeA)

                val trip = makeTrip(id = if (orderA) "trip-r402-10-a" else "trip-r402-10-b", updatedAt = 1000.0)
                store1.save(trip, bypassMinimumDistance = true, notifySyncHooks = false)
                TripFolderSyncEngine.pushTrip(trip, backend)

                val coordinator1 = TripDraftCoordinator(CustomRideSessionHub(), store1)
                coordinator1.setCloudDeletionTransactionHooks(outbox1.makeCloudDeletionTransactionHooks(binding1))

                failStep3.set(true)
                val discardRes = coordinator1.discardDraftSync(trip.id, forceDiscardWholeTrip = true)
                failStep3.set(false)
                assertTrue(discardRes.isFailure)

                // Process 2 (fresh instances)
                val store2 = TripRecorderStore(localDir)
                val outbox2 = TripSyncOutboxStore(localDir)
                val coordinator2 = TripDraftCoordinator(CustomRideSessionHub(), store2)

                if (orderA) {
                    val s1 = TripFolderSyncEngine.syncNow(store2, backend, outbox2, scopeA, nowSec = 1030.0)
                    coordinator2.performStartupRecoverySync(nowSec = 1031.0)
                    val s2 = TripFolderSyncEngine.syncNow(store2, backend, outbox2, scopeA, nowSec = 1032.0)
                    assertEquals(0, s1.pulledCount)
                    assertEquals(0, s2.pulledCount)
                } else {
                    coordinator2.performStartupRecoverySync(nowSec = 1030.0)
                    val s1 = TripFolderSyncEngine.syncNow(store2, backend, outbox2, scopeA, nowSec = 1031.0)
                    assertEquals(0, s1.pulledCount)
                }

                assertEquals(0, store2.loadAll().size)
                assertFalse(backend.listJsonFiles().any { it.name.contains(trip.id.take(8)) })
                assertTrue(backend.hasTombstone(trip.id))
            } finally {
                root.deleteRecursively()
            }
        }

        runScenario(orderA = true)
        runScenario(orderA = false)
    }

    @Test
    fun r4_02_11_reconcileLocalDeletedMarkerEioOrCorruptedJson_failsClosed() {
        val root = Files.createTempDirectory("r4_02_11_fail_closed").toFile()
        try {
            // Subcase A: EIO reading Deleted/<id>.deleted -> fail-closed
            val dirA = File(root, "readfail")
            val remoteA = File(root, "remoteA").apply { mkdirs() }
            val realFs = DefaultTripFileSystem()
            val throwEio = AtomicBoolean(false)
            val eioFs = object : TripFileSystem by realFs {
                override fun readData(from: File): ByteArray {
                    if (throwEio.get() && from.parentFile?.name == TripFolderSyncEngine.DELETED_DIR_NAME) {
                        throw IOException("EIO: simulated read failure on Deleted/ marker")
                    }
                    return realFs.readData(from)
                }
            }
            val storeA = TripRecorderStore(dirA, underlyingFileSystem = eioFs)
            val outboxA = TripSyncOutboxStore(dirA, eioFs)
            val backendA = FileSyncFolderBackend(remoteA)
            val scopeA = TripSyncOutboxStore.scopeIdFor(backendA.scopeKey)
            val tripA = makeTrip(id = "trip-r402-11-readfail", updatedAt = 1000.0)
            storeA.save(tripA, bypassMinimumDistance = true, notifySyncHooks = false)
            TripFolderSyncEngine.pushTrip(tripA, backendA)
            outboxA.preparePendingDeletion(tripA.id, scopeA, nowSec = 1010.0, transactionId = "tx-eio")
            writeAttributedDeletedMarker(dirA, tripA.id, scopeA, "tx-eio")

            val outboxA2 = TripSyncOutboxStore(dirA, eioFs)
            throwEio.set(true)
            val reconcileEio = outboxA2.reconcilePreparedDeletions(scopeA, storeA, nowSec = 1020.0)
            val syncEio = TripFolderSyncEngine.syncNow(storeA, backendA, outboxA2, scopeA, nowSec = 1020.0)
            throwEio.set(false)

            assertTrue("EIO on Deleted/ must fail closed", reconcileEio is TripOutboxReadOutcome.IOFailure)
            assertTrue("syncNow must fail closed on Deleted/ EIO", syncEio.failedCount >= 1)
            val entriesA = outboxA2.readPendingDeletionEntriesOutcome(scopeA) as TripOutboxReadOutcome.Loaded
            assertEquals("PREPARING must remain preserved on EIO", PendingDeletionState.PREPARING, entriesA.value[tripA.id]?.state)
            assertEquals(1, backendA.listJsonFiles().size)

            // Subcase B: Corrupted JSON in Deleted/<id>.deleted -> fail-closed
            val dirB = File(root, "corrupt_marker")
            val storeB = TripRecorderStore(dirB)
            val outboxB = TripSyncOutboxStore(dirB)
            val scopeB = "scope-b-corrupt"
            val tripB = makeTrip(id = "trip-r402-11-corrupt", updatedAt = 1000.0)
            storeB.save(tripB, bypassMinimumDistance = true, notifySyncHooks = false)
            outboxB.preparePendingDeletion(tripB.id, scopeB, nowSec = 1010.0, transactionId = "tx-corrupt")
            File(dirB, TripFolderSyncEngine.DELETED_DIR_NAME).apply { mkdirs() }
                .let { File(it, "${tripB.id}.deleted").writeText("{BROKEN_MARKER_JSON") }

            val outboxB2 = TripSyncOutboxStore(dirB)
            val reconcileCorrupt = outboxB2.reconcilePreparedDeletions(scopeB, storeB, nowSec = 1020.0)
            assertTrue("Corrupted Deleted/ marker must fail closed", reconcileCorrupt is TripOutboxReadOutcome.IOFailure)
            assertTrue((reconcileCorrupt as TripOutboxReadOutcome.IOFailure).error is TripPersistenceError.CorruptedFile)
            val entriesB = outboxB2.readPendingDeletionEntriesOutcome(scopeB) as TripOutboxReadOutcome.Loaded
            assertEquals(PendingDeletionState.PREPARING, entriesB.value[tripB.id]?.state)

            // Subcase C: Corrupted formal trip file + PREPARING + no Deleted/ marker -> fail-closed (Row 6)
            val dirC = File(root, "corrupt_formal")
            val storeC = TripRecorderStore(dirC)
            val outboxC = TripSyncOutboxStore(dirC)
            val scopeC = "scope-c-corrupt-formal"
            val tripIdC = "deadbeef-r402-11-formal"
            dirC.mkdirs()
            File(dirC, "trip_1710000000_deadbeef.json").writeText("{CORRUPTED_FORMAL")
            outboxC.preparePendingDeletion(tripIdC, scopeC, nowSec = 1010.0, transactionId = "tx-formal-corrupt")

            val outboxC2 = TripSyncOutboxStore(dirC)
            val reconcileFormalCorrupt = outboxC2.reconcilePreparedDeletions(scopeC, storeC, nowSec = 1020.0)
            assertTrue("Corrupted formal trip must fail closed", reconcileFormalCorrupt is TripOutboxReadOutcome.IOFailure)
            assertTrue((reconcileFormalCorrupt as TripOutboxReadOutcome.IOFailure).error is TripPersistenceError.CorruptedFile)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r4_02_12_crashAfterFormalDeleteBeforeCommit_andActiveTransactionConcurrencyGuard() {
        val root = Files.createTempDirectory("r4_02_12_after_del_and_active").toFile()
        try {
            // Subcase A (aligned with R5-01):
            // - keepDeletedMarker == true: crash after formal delete BEFORE commit while Step 2 Deleted/ marker
            //   still exists -> upgrades PREPARING -> COMMITTED and deletes remote without resurrection.
            // - keepDeletedMarker == false: PREPARING + local formal absent WITHOUT matching Deleted/ marker ->
            //   R5-01 P0 fail-safe rolls back PREPARING and preserves remote trip!
            for (keepDeletedMarker in listOf(false, true)) {
                val dirA = File(root, "subA_$keepDeletedMarker")
                val remoteA = File(root, "remoteA_$keepDeletedMarker").apply { mkdirs() }
                val outboxA1 = TripSyncOutboxStore(dirA)
                val backendA = FileSyncFolderBackend(remoteA)
                val scopeA = TripSyncOutboxStore.scopeIdFor(backendA.scopeKey)

                val tripA = makeTrip(id = "trip-r402-12-after-del-$keepDeletedMarker", updatedAt = 1000.0)
                TripFolderSyncEngine.pushTrip(tripA, backendA)
                val txIdA = "tx-12-a-$keepDeletedMarker"
                outboxA1.preparePendingDeletion(tripA.id, scopeA, nowSec = 1010.0, transactionId = txIdA)
                if (keepDeletedMarker) {
                    writeAttributedDeletedMarker(dirA, tripA.id, scopeA, txIdA, deletedAt = 1010.0)
                }

                // Fresh instances after crash
                val storeA2 = TripRecorderStore(dirA)
                val outboxA2 = TripSyncOutboxStore(dirA)
                val syncA = TripFolderSyncEngine.syncNow(storeA2, backendA, outboxA2, scopeA, nowSec = 1020.0)
                if (keepDeletedMarker) {
                    assertEquals(0, syncA.pulledCount)
                    assertEquals(0, storeA2.loadAll().size)
                    assertTrue(backendA.hasTombstone(tripA.id))
                    assertEquals(0, backendA.listJsonFiles().size)
                } else {
                    assertEquals(0, syncA.deletedRemoteCount)
                    assertFalse(backendA.hasTombstone(tripA.id))
                    assertEquals(1, backendA.listJsonFiles().size)
                    val entriesA = outboxA2.readPendingDeletionEntriesOutcome(scopeA) as TripOutboxReadOutcome.Loaded
                    assertTrue("PREPARING without matching Deleted/ marker must roll back", entriesA.value.isEmpty())
                }
            }

            // Subcase B: Active in-process PREPARING paused between Step 2 (Deleted/ written) and Step 3 ->
            // concurrent reconcilePreparedDeletions MUST skip it!
            val dirB = File(root, "subB")
            val realFs = DefaultTripFileSystem()
            val pausedAfterStep2 = CountDownLatch(1)
            val allowStep3 = CountDownLatch(1)
            val pauseOnce = AtomicBoolean(true)

            val pausingFs = object : TripFileSystem by realFs {
                override fun removeItem(at: File) {
                    if (at.extension.equals("json", ignoreCase = true) && pauseOnce.compareAndSet(true, false)) {
                        pausedAfterStep2.countDown()
                        assertTrue("Timed out waiting for concurrent reconcile check", allowStep3.await(5, TimeUnit.SECONDS))
                    }
                    realFs.removeItem(at)
                }
            }

            val storeB = TripRecorderStore(dirB, underlyingFileSystem = pausingFs)
            val outboxB = TripSyncOutboxStore(dirB, pausingFs)
            val scopeB = "scope-b-active-guard"
            val bindingB = TripCloudBindingState(initialScopeId = scopeB)
            val coordinatorB = TripDraftCoordinator(CustomRideSessionHub(), storeB)
            coordinatorB.setCloudDeletionTransactionHooks(outboxB.makeCloudDeletionTransactionHooks(bindingB))

            val tripB = makeTrip(id = "trip-r402-12-active", updatedAt = 1000.0)
            storeB.save(tripB, bypassMinimumDistance = true, notifySyncHooks = false)

            val delRef = AtomicReference<Result<TripDeletionOutcome>?>()
            val delThread = Thread {
                delRef.set(coordinatorB.deleteFormalTripSync(tripB.id))
            }
            delThread.start()

            assertTrue("Delete thread did not reach Step 3", pausedAfterStep2.await(5, TimeUnit.SECONDS))
            val recOutcome = outboxB.reconcilePreparedDeletions(scopeB, storeB, nowSec = 1050.0)
            assertTrue(recOutcome is TripOutboxReadOutcome.Loaded)
            assertFalse(
                "Active in-process PREPARING MUST NOT be prematurely committed during reconcile",
                tripB.id in (recOutcome as TripOutboxReadOutcome.Loaded).value
            )
            val midEntries = outboxB.readPendingDeletionEntriesOutcome(scopeB) as TripOutboxReadOutcome.Loaded
            assertEquals(PendingDeletionState.PREPARING, midEntries.value[tripB.id]?.state)

            allowStep3.countDown()
            delThread.join(5000)

            assertTrue(delRef.get()?.isSuccess == true)
            val finalEntries = outboxB.readPendingDeletionEntriesOutcome(scopeB) as TripOutboxReadOutcome.Loaded
            assertEquals(PendingDeletionState.COMMITTED, finalEntries.value[tripB.id]?.state)
            assertFalse(outboxB.isActivePreparedTransaction(tripB.id, scopeB))
        } finally {
            root.deleteRecursively()
        }
    }
}

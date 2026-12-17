// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference

/**
 * Codex Round 3 (R3-01 ~ R3-04) full regression test suite for Android (1:1 parity with Swift Core + iOS).
 * Uses production shared callbacks ([TripCloudBindingState], [TripSyncOutboxStore.makeCloudDeletionTransactionHooks],
 * and [TripArchiveTransfer.importData] with [TripCloudBindingState]) and deterministic [CountDownLatch] gates
 * (zero `Thread.sleep`).
 */
class CodexRev3RegressionTest {

    private fun makeTrip(
        id: String,
        startedAt: Double = 1710000000.0,
        endedAt: Double = 1710000600.0,
        updatedAt: Double? = null,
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

    // =========================================================================
    // R3-01 (P0): Fixed Transaction Context (scopeId, epoch, txId) & Active Registry
    // =========================================================================

    @Test
    fun r3_01_prepareInScopeASwitchToScopeBCommitStaysInScopeAAndNeverPollutesScopeB() {
        val root = Files.createTempDirectory("r3_01_switch_commit").toFile()
        try {
            val localDir = File(root, "local")
            val folderA = File(root, "folderA")
            val folderB = File(root, "folderB")
            val realFs = DefaultTripFileSystem()
            val reachedLocalDelete = CountDownLatch(1)
            val switchedToB = CountDownLatch(1)
            val pauseOnce = AtomicBoolean(true)

            val racingFs = object : TripFileSystem by realFs {
                override fun removeItem(at: File) {
                    if (at.extension.equals("json", ignoreCase = true) && pauseOnce.compareAndSet(true, false)) {
                        reachedLocalDelete.countDown()
                        assertTrue("Timed out waiting for folder switch to B", switchedToB.await(5, TimeUnit.SECONDS))
                    }
                    realFs.removeItem(at)
                }
            }

            val localStore = TripRecorderStore(localDir, underlyingFileSystem = racingFs)
            val outbox = TripSyncOutboxStore(localDir, racingFs)
            val backendA = FileSyncFolderBackend(folderA)
            val backendB = FileSyncFolderBackend(folderB)
            val scopeA = TripSyncOutboxStore.scopeIdFor(backendA.scopeKey)
            val scopeB = TripSyncOutboxStore.scopeIdFor(backendB.scopeKey)

            val tripX = makeTrip(id = "trip-x-r301-switch", updatedAt = 1000.0)
            localStore.save(tripX, bypassMinimumDistance = true, notifySyncHooks = false)
            TripFolderSyncEngine.pushTrip(tripX, backendA)
            TripFolderSyncEngine.pushTrip(tripX, backendB)

            val bindingState = TripCloudBindingState(initialScopeId = scopeA)
            val committedCallbackMatches = AtomicReference<Boolean?>()
            val hub = CustomRideSessionHub()
            val coordinator = TripDraftCoordinator(hub, localStore)
            coordinator.setCloudDeletionTransactionHooks(
                outbox.makeCloudDeletionTransactionHooks(bindingState) { _, stillMatches ->
                    committedCallbackMatches.set(stillMatches)
                }
            )

            val deleteResultRef = AtomicReference<Result<TripDeletionOutcome>?>()
            val deleteThread = Thread {
                deleteResultRef.set(coordinator.deleteFormalTripSync(tripX.id))
            }
            deleteThread.start()

            assertTrue("Delete thread did not reach local removeItem", reachedLocalDelete.await(5, TimeUnit.SECONDS))
            // User switches bound folder from A -> B mid-deletion!
            bindingState.update(scopeB)
            switchedToB.countDown()

            deleteThread.join(5000)
            assertTrue("Delete must succeed", deleteResultRef.get()?.isSuccess == true)
            assertEquals("onCommitted must report stillMatchesBinding=false after switch", false, committedCallbackMatches.get())

            // Scope A MUST have COMMITTED pending deletion; Scope B MUST be 100% clean!
            val pendingA = outbox.readPendingDeletionsOutcome(scopeA) as TripTombstoneReadOutcome.Loaded
            val pendingB = outbox.readPendingDeletionEntriesOutcome(scopeB) as TripOutboxReadOutcome.Loaded
            assertTrue("Scope A must have committed pending deletion", tripX.id in pendingA.sessionIds)
            assertTrue("Scope B must have ZERO pending deletions", pendingB.value.isEmpty())

            // Syncing Folder B MUST NOT delete or tombstone tripX in Folder B
            TripFolderSyncEngine.syncNow(localStore, backendB, outbox, scopeB, nowSec = 2000.0)
            assertFalse("Folder B must NOT have tombstone for tripX", backendB.hasTombstone(tripX.id))
            assertEquals("Folder B must still contain tripX", 1, backendB.listJsonFiles().size)

            // Switching back to Folder A and syncing executes scopeA's committed pending deletion on Folder A!
            TripFolderSyncEngine.syncNow(localStore, backendA, outbox, scopeA, nowSec = 2100.0)
            assertTrue("Folder A must tombstone tripX after switch back", backendA.hasTombstone(tripX.id))
            assertEquals("Folder A must delete tripX", 0, backendA.listJsonFiles().size)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r3_01_prepareInScopeASwitchToScopeBLocalDeleteFailRollsBackScopeANotScopeB() {
        val root = Files.createTempDirectory("r3_01_switch_rollback").toFile()
        try {
            val localDir = File(root, "local")
            val realFs = DefaultTripFileSystem()
            val reachedDeletedMarkerWrite = CountDownLatch(1)
            val switchedToB = CountDownLatch(1)
            val failOnce = AtomicBoolean(true)

            val racingFs = object : TripFileSystem by realFs {
                override fun writeAtomic(data: ByteArray, to: File, fileProtection: Boolean) {
                    if (to.parentFile?.name == TripFolderSyncEngine.DELETED_DIR_NAME && failOnce.compareAndSet(true, false)) {
                        reachedDeletedMarkerWrite.countDown()
                        assertTrue("Timed out waiting for switch to B", switchedToB.await(5, TimeUnit.SECONDS))
                        throw IOException("EACCES: simulated Step 2 local deletion marker failure after switch")
                    }
                    realFs.writeAtomic(data, to, fileProtection)
                }
            }

            val localStore = TripRecorderStore(localDir, underlyingFileSystem = racingFs)
            val outbox = TripSyncOutboxStore(localDir, racingFs)
            val scopeA = "scope-a-rb"
            val scopeB = "scope-b-rb"

            val tripX = makeTrip(id = "trip-x-r301-rb", updatedAt = 1000.0)
            localStore.save(tripX, bypassMinimumDistance = true, notifySyncHooks = false)
            // Seed an unrelated committed pending deletion in Scope B to prove Scope B is untouched
            outbox.commitPendingDeletion(tripX.id, scopeB, nowSec = 900.0)

            val bindingState = TripCloudBindingState(initialScopeId = scopeA)
            val hub = CustomRideSessionHub()
            val coordinator = TripDraftCoordinator(hub, localStore)
            coordinator.setCloudDeletionTransactionHooks(outbox.makeCloudDeletionTransactionHooks(bindingState))

            val deleteResultRef = AtomicReference<Result<TripDeletionOutcome>?>()
            val deleteThread = Thread {
                deleteResultRef.set(coordinator.deleteFormalTripSync(tripX.id))
            }
            deleteThread.start()

            assertTrue(reachedDeletedMarkerWrite.await(5, TimeUnit.SECONDS))
            bindingState.update(scopeB)
            switchedToB.countDown()

            deleteThread.join(5000)
            assertTrue("Delete must fail when Step 2 local deletion marker write throws", deleteResultRef.get()?.isFailure == true)

            val entriesA = outbox.readPendingDeletionEntriesOutcome(scopeA) as TripOutboxReadOutcome.Loaded
            val entriesB = outbox.readPendingDeletionEntriesOutcome(scopeB) as TripOutboxReadOutcome.Loaded
            assertTrue("Scope A PREPARING must be rolled back", entriesA.value.isEmpty())
            assertEquals("Scope B COMMITTED must remain untouched", PendingDeletionState.COMMITTED, entriesB.value[tripX.id]?.state)
            assertFalse("Active transaction registry must be cleaned up after rollback", outbox.isActivePreparedTransaction(tripX.id, scopeA))
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r3_01_unboundAtBeginThenBindScopeBMidDeleteNeverPollutesScopeB() {
        val root = Files.createTempDirectory("r3_01_unbound_to_b").toFile()
        try {
            val localDir = File(root, "local")
            val realFs = DefaultTripFileSystem()
            val reachedLocalDelete = CountDownLatch(1)
            val boundB = CountDownLatch(1)
            val pauseOnce = AtomicBoolean(true)

            val racingFs = object : TripFileSystem by realFs {
                override fun removeItem(at: File) {
                    if (at.extension.equals("json", ignoreCase = true) && pauseOnce.compareAndSet(true, false)) {
                        reachedLocalDelete.countDown()
                        assertTrue(boundB.await(5, TimeUnit.SECONDS))
                    }
                    realFs.removeItem(at)
                }
            }

            val localStore = TripRecorderStore(localDir, underlyingFileSystem = racingFs)
            val outbox = TripSyncOutboxStore(localDir, racingFs)
            val scopeB = "scope-b-newly-bound"

            val tripX = makeTrip(id = "trip-x-unbound-start", updatedAt = 1000.0)
            localStore.save(tripX, bypassMinimumDistance = true, notifySyncHooks = false)

            val bindingState = TripCloudBindingState(initialScopeId = null)
            val hub = CustomRideSessionHub()
            val coordinator = TripDraftCoordinator(hub, localStore)
            coordinator.setCloudDeletionTransactionHooks(outbox.makeCloudDeletionTransactionHooks(bindingState))

            val deleteResultRef = AtomicReference<Result<TripDeletionOutcome>?>()
            val deleteThread = Thread {
                deleteResultRef.set(coordinator.deleteFormalTripSync(tripX.id))
            }
            deleteThread.start()

            assertTrue(reachedLocalDelete.await(5, TimeUnit.SECONDS))
            bindingState.update(scopeB)
            boundB.countDown()

            deleteThread.join(5000)
            assertTrue(deleteResultRef.get()?.isSuccess == true)
            val entriesB = outbox.readPendingDeletionEntriesOutcome(scopeB) as TripOutboxReadOutcome.Loaded
            assertTrue("Binding Folder B mid-delete MUST NOT pollute Folder B", entriesB.value.isEmpty())
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r3_01_boundToScopeAThenUnbindMidDeleteStillCommitsScopeA() {
        val root = Files.createTempDirectory("r3_01_a_to_unbound").toFile()
        try {
            val localDir = File(root, "local")
            val realFs = DefaultTripFileSystem()
            val reachedLocalDelete = CountDownLatch(1)
            val unbound = CountDownLatch(1)
            val pauseOnce = AtomicBoolean(true)

            val racingFs = object : TripFileSystem by realFs {
                override fun removeItem(at: File) {
                    if (at.extension.equals("json", ignoreCase = true) && pauseOnce.compareAndSet(true, false)) {
                        reachedLocalDelete.countDown()
                        assertTrue(unbound.await(5, TimeUnit.SECONDS))
                    }
                    realFs.removeItem(at)
                }
            }

            val localStore = TripRecorderStore(localDir, underlyingFileSystem = racingFs)
            val outbox = TripSyncOutboxStore(localDir, racingFs)
            val scopeA = "scope-a-unbind"

            val tripX = makeTrip(id = "trip-x-unbind-mid", updatedAt = 1000.0)
            localStore.save(tripX, bypassMinimumDistance = true, notifySyncHooks = false)

            val bindingState = TripCloudBindingState(initialScopeId = scopeA)
            val stillMatchedRef = AtomicReference<Boolean?>()
            val hub = CustomRideSessionHub()
            val coordinator = TripDraftCoordinator(hub, localStore)
            coordinator.setCloudDeletionTransactionHooks(
                outbox.makeCloudDeletionTransactionHooks(bindingState) { _, stillMatches ->
                    stillMatchedRef.set(stillMatches)
                }
            )

            val deleteResultRef = AtomicReference<Result<TripDeletionOutcome>?>()
            val deleteThread = Thread {
                deleteResultRef.set(coordinator.deleteFormalTripSync(tripX.id))
            }
            deleteThread.start()

            assertTrue(reachedLocalDelete.await(5, TimeUnit.SECONDS))
            bindingState.update(null)
            unbound.countDown()

            deleteThread.join(5000)
            assertTrue(deleteResultRef.get()?.isSuccess == true)
            assertEquals(false, stillMatchedRef.get())

            val pendingA = outbox.readPendingDeletionsOutcome(scopeA) as TripTombstoneReadOutcome.Loaded
            assertTrue("Scope A MUST still commit pending deletion even after unbind", tripX.id in pendingA.sessionIds)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r3_01_concurrentReconcileMustNotRollbackLiveInProcessPreparing() {
        val root = Files.createTempDirectory("r3_01_reconcile_live").toFile()
        try {
            val localDir = File(root, "local")
            val realFs = DefaultTripFileSystem()
            val preparedStarted = CountDownLatch(1)
            val reconcileFinished = CountDownLatch(1)
            val pauseDeleteOnce = AtomicBoolean(true)

            val racingFs = object : TripFileSystem by realFs {
                override fun removeItem(at: File) {
                    if (at.extension.equals("json", ignoreCase = true) && pauseDeleteOnce.compareAndSet(true, false)) {
                        preparedStarted.countDown()
                        assertTrue("Timed out waiting for concurrent reconcile", reconcileFinished.await(5, TimeUnit.SECONDS))
                    }
                    realFs.removeItem(at)
                }
            }

            val localStore = TripRecorderStore(localDir, underlyingFileSystem = racingFs)
            val outbox = TripSyncOutboxStore(localDir, racingFs)
            val scopeA = "scope-a-r301-live"
            val bindingState = TripCloudBindingState(initialScopeId = scopeA)
            val hub = CustomRideSessionHub()
            val coordinator = TripDraftCoordinator(hub, localStore)
            coordinator.setCloudDeletionTransactionHooks(outbox.makeCloudDeletionTransactionHooks(bindingState))

            val trip = makeTrip(id = "trip-r301-live-prep", updatedAt = 1000.0)
            localStore.save(trip, bypassMinimumDistance = true, notifySyncHooks = false)

            val deleteOutcome = AtomicReference<Result<TripDeletionOutcome>?>()
            val deleteThread = Thread {
                deleteOutcome.set(coordinator.deleteFormalTripSync(trip.id))
            }
            deleteThread.start()

            assertTrue("Delete thread did not reach local removeItem", preparedStarted.await(5, TimeUnit.SECONDS))
            val reconciled = outbox.reconcilePreparedDeletions(scopeA, localStore)
            assertTrue(reconciled is TripOutboxReadOutcome.Loaded)
            assertFalse("Live PREPARING must not be prematurely reported as committed", trip.id in (reconciled as TripOutboxReadOutcome.Loaded).value)

            val entriesDuringDelete = outbox.readPendingDeletionEntriesOutcome(scopeA) as TripOutboxReadOutcome.Loaded
            assertEquals(
                "Live in-process PREPARING entry MUST remain PREPARING while delete transaction is active",
                PendingDeletionState.PREPARING,
                entriesDuringDelete.value[trip.id]?.state
            )
            reconcileFinished.countDown()

            deleteThread.join(5000)
            assertTrue(deleteOutcome.get()?.isSuccess == true)

            val entriesAfterDelete = outbox.readPendingDeletionEntriesOutcome(scopeA) as TripOutboxReadOutcome.Loaded
            assertEquals(PendingDeletionState.COMMITTED, entriesAfterDelete.value[trip.id]?.state)
            assertFalse("Active transaction registry must be empty after commit", outbox.isActivePreparedTransaction(trip.id, scopeA))
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r3_01_reconcileStillHandlesOrphanedCrashPreparingAfterProcessRestart() {
        val root = Files.createTempDirectory("r3_01_orphan_restart").toFile()
        try {
            val localDir = File(root, "local")
            val localStore = TripRecorderStore(localDir)
            val outboxProcess1 = TripSyncOutboxStore(localDir)
            val scopeA = "scope-a-restart"

            val tripIntact = makeTrip(id = "trip-orphan-intact", updatedAt = 1000.0)
            localStore.save(tripIntact, bypassMinimumDistance = true, notifySyncHooks = false)
            outboxProcess1.preparePendingDeletion(tripIntact.id, scopeA, nowSec = 1100.0, transactionId = "tx-crashed-1")
            outboxProcess1.preparePendingDeletion("trip-orphan-deleted", scopeA, nowSec = 1101.0, transactionId = "tx-crashed-2")
            val deletedDir = File(localDir, TripFolderSyncEngine.DELETED_DIR_NAME).apply { mkdirs() }
            File(deletedDir, "trip-orphan-deleted.${TripFolderSyncEngine.TOMBSTONE_EXT}").writeText(
                """{"sessionId":"trip-orphan-deleted","deletedAt":1101.0,"scopeId":"$scopeA","transactionId":"tx-crashed-2","stage":"local_delete_intent"}"""
            )

            // Fresh outbox instance simulates new process after crash (empty activePreparedTransactions)
            val outboxProcess2 = TripSyncOutboxStore(localDir)
            val reconciled = outboxProcess2.reconcilePreparedDeletions(scopeA, localStore, nowSec = 1200.0)
            assertTrue(reconciled is TripOutboxReadOutcome.Loaded)
            val committed = (reconciled as TripOutboxReadOutcome.Loaded).value
            assertFalse("Orphaned PREPARING with intact local trip must roll back", tripIntact.id in committed)
            assertTrue("Orphaned PREPARING with deleted local trip must upgrade to COMMITTED", "trip-orphan-deleted" in committed)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r3_01_rollbackMustNeverDeleteCommittedOrMismatchedTransactionId() {
        val root = Files.createTempDirectory("r3_01_txid_guard").toFile()
        try {
            val localDir = File(root, "local")
            val outbox = TripSyncOutboxStore(localDir)
            val scopeA = "scope-a-txguard"

            // 1. Mismatched transactionId must NOT roll back a newer PREPARING transaction
            outbox.preparePendingDeletion("trip-tx-1", scopeA, nowSec = 1000.0, transactionId = "tx-new")
            outbox.rollbackPendingDeletion("trip-tx-1", scopeA, transactionId = "tx-old")
            val afterMismatch = outbox.readPendingDeletionEntriesOutcome(scopeA) as TripOutboxReadOutcome.Loaded
            assertEquals(PendingDeletionState.PREPARING, afterMismatch.value["trip-tx-1"]?.state)
            assertEquals("tx-new", afterMismatch.value["trip-tx-1"]?.transactionId)

            // 2. Rollback must NEVER delete a COMMITTED entry
            outbox.commitPendingDeletion("trip-tx-1", scopeA, nowSec = 1001.0, transactionId = "tx-new")
            outbox.rollbackPendingDeletion("trip-tx-1", scopeA, transactionId = "tx-new")
            val afterCommitRb = outbox.readPendingDeletionEntriesOutcome(scopeA) as TripOutboxReadOutcome.Loaded
            assertEquals(PendingDeletionState.COMMITTED, afterCommitRb.value["trip-tx-1"]?.state)
        } finally {
            root.deleteRecursively()
        }
    }

    // =========================================================================
    // R3-02 (P0): Startup Recovery Deleted/ Cleanup & Whole-Trip Discard Isolation
    // =========================================================================

    @Test
    fun r3_02_startupRecoveryDeletedCleanupMustNotFireOnTripDeletedIntoFolderB() {
        val root = Files.createTempDirectory("r3_02_startup").toFile()
        try {
            val localDir = File(root, "local")
            val localStore = TripRecorderStore(localDir)
            val outbox = TripSyncOutboxStore(localDir)
            val scopeB = "scope-b-r302"

            val trip = makeTrip(id = "trip-r302-startup-tombstone", updatedAt = 1000.0)
            localStore.save(trip, bypassMinimumDistance = true, notifySyncHooks = false)
            TripFolderSyncEngine.writeLocalTombstone(trip.id, localDir, nowSec = 1001.0)

            val onTripDeletedCalls = AtomicInteger(0)
            localStore.onTripDeleted = { deletedId ->
                onTripDeletedCalls.incrementAndGet()
                outbox.recordPendingDeletion(deletedId, scopeB)
            }

            val hub = CustomRideSessionHub()
            val coordinator = TripDraftCoordinator(hub, localStore)
            coordinator.performStartupRecoverySync(nowSec = 1002.0)

            assertEquals("performStartupRecoverySync MUST NOT trigger onTripDeleted", 0, onTripDeletedCalls.get())
            assertTrue("Local formal trip should be cleaned up", localStore.findValidFormalTrip(trip.id) is TripFileReadOutcome.NotFound)
            val scopeBPending = outbox.readPendingDeletionsOutcome(scopeB) as TripTombstoneReadOutcome.Loaded
            assertFalse("Folder B outbox MUST NOT be polluted", trip.id in scopeBPending.sessionIds)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r3_02_wholeTripDiscardInterleavedWithFolderSwitchStaysIsolatedToScopeA() {
        val root = Files.createTempDirectory("r3_02_discard_switch").toFile()
        try {
            val localDir = File(root, "local")
            val realFs = DefaultTripFileSystem()
            val reachedLocalDelete = CountDownLatch(1)
            val switchedToB = CountDownLatch(1)
            val pauseOnce = AtomicBoolean(true)

            val racingFs = object : TripFileSystem by realFs {
                override fun removeItem(at: File) {
                    if (at.extension.equals("json", ignoreCase = true) && pauseOnce.compareAndSet(true, false)) {
                        reachedLocalDelete.countDown()
                        assertTrue(switchedToB.await(5, TimeUnit.SECONDS))
                    }
                    realFs.removeItem(at)
                }
            }

            val localStore = TripRecorderStore(localDir, underlyingFileSystem = racingFs)
            val outbox = TripSyncOutboxStore(localDir, racingFs)
            val scopeA = "scope-a-discard"
            val scopeB = "scope-b-discard"

            val trip = makeTrip(id = "trip-r302-discard", updatedAt = 1000.0)
            localStore.save(trip, bypassMinimumDistance = true, notifySyncHooks = false)

            val bindingState = TripCloudBindingState(initialScopeId = scopeA)
            val hub = CustomRideSessionHub()
            val coordinator = TripDraftCoordinator(hub, localStore)
            coordinator.setCloudDeletionTransactionHooks(outbox.makeCloudDeletionTransactionHooks(bindingState))

            val discardResultRef = AtomicReference<Result<Unit>?>()
            val discardThread = Thread {
                discardResultRef.set(coordinator.discardDraftSync(trip.id, forceDiscardWholeTrip = true))
            }
            discardThread.start()

            assertTrue(reachedLocalDelete.await(5, TimeUnit.SECONDS))
            bindingState.update(scopeB)
            switchedToB.countDown()

            discardThread.join(5000)
            assertTrue(discardResultRef.get()?.isSuccess == true)

            val pendingA = outbox.readPendingDeletionsOutcome(scopeA) as TripTombstoneReadOutcome.Loaded
            val pendingB = outbox.readPendingDeletionEntriesOutcome(scopeB) as TripOutboxReadOutcome.Loaded
            assertTrue("Whole-trip discard must commit to original Scope A", trip.id in pendingA.sessionIds)
            assertTrue("Whole-trip discard must NEVER pollute Scope B", pendingB.value.isEmpty())
        } finally {
            root.deleteRecursively()
        }
    }

    // =========================================================================
    // R3-03 (P1): Import Guard (allowOverwrite, PREPARING/COMMITTED, Mid-Import Switch)
    // =========================================================================

    @Test
    fun r3_03_allowOverwriteTrueMustStillBlockActiveCommittedPendingDeletion() {
        val root = Files.createTempDirectory("r3_03_overwrite_committed").toFile()
        try {
            val localDir = File(root, "local")
            val localStore = TripRecorderStore(localDir)
            val outbox = TripSyncOutboxStore(localDir)
            val scopeA = "scope-a-r303"
            val bindingState = TripCloudBindingState(initialScopeId = scopeA)

            val trip = makeTrip(id = "trip-r303-pending-del", updatedAt = 1000.0)
            outbox.commitPendingDeletion(trip.id, scopeA, nowSec = 1100.0)

            val payload = TripArchiveTransfer.exportSingleTripJson(trip)
            val report = TripArchiveTransfer.importData(
                data = payload,
                store = localStore,
                allowOverwrite = true,
                bindingState = bindingState,
                outboxStore = outbox
            )

            assertEquals(0, report.importedCount)
            assertEquals(1, report.skippedDeletedCount)
            assertTrue(localStore.findValidFormalTrip(trip.id) is TripFileReadOutcome.NotFound)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r3_03_allowOverwriteTrueMustStillBlockActivePreparingPendingDeletionWithoutRollback() {
        val root = Files.createTempDirectory("r3_03_overwrite_preparing").toFile()
        try {
            val localDir = File(root, "local")
            val localStore = TripRecorderStore(localDir)
            val outbox = TripSyncOutboxStore(localDir)
            val scopeA = "scope-a-r303-prep"
            val bindingState = TripCloudBindingState(initialScopeId = scopeA)

            val trip = makeTrip(id = "trip-r303-preparing", updatedAt = 1000.0, note = "old")
            val newerTrip = makeTrip(id = "trip-r303-preparing", updatedAt = 2000.0, note = "new-import")
            localStore.save(trip, bypassMinimumDistance = true, notifySyncHooks = false)
            outbox.preparePendingDeletion(trip.id, scopeA, nowSec = 1500.0, transactionId = "tx-active")

            val payload = TripArchiveTransfer.exportSingleTripJson(newerTrip)
            val report = TripArchiveTransfer.importData(
                data = payload,
                store = localStore,
                allowOverwrite = true,
                bindingState = bindingState,
                outboxStore = outbox
            )

            assertEquals(0, report.updatedCount)
            assertEquals(1, report.skippedDeletedCount)
            val entries = outbox.readPendingDeletionEntriesOutcome(scopeA) as TripOutboxReadOutcome.Loaded
            assertEquals(PendingDeletionState.PREPARING, entries.value[trip.id]?.state)
            assertEquals("tx-active", entries.value[trip.id]?.transactionId)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r3_03_allowOverwriteTrueAllowsRestoringSettledLocalDeletedAndConfirmedDeletions() {
        val root = Files.createTempDirectory("r3_03_settled_override").toFile()
        try {
            val localDir = File(root, "local")
            val localStore = TripRecorderStore(localDir)
            val outbox = TripSyncOutboxStore(localDir)
            val scopeA = "scope-a-settled"
            val bindingState = TripCloudBindingState(initialScopeId = scopeA)

            val tripLocalDel = makeTrip(id = "local-del-settled", startedAt = 1710000000.0, endedAt = 1710000600.0, updatedAt = 1000.0)
            val tripConfirmedDel = makeTrip(id = "conf-del-settled", startedAt = 1710001000.0, endedAt = 1710001600.0, updatedAt = 1001.0)
            TripFolderSyncEngine.writeLocalTombstone(tripLocalDel.id, localDir, nowSec = 1100.0)
            outbox.recordConfirmedDeletion(tripConfirmedDel.id, scopeA, nowSec = 1101.0)

            val srcStore = TripRecorderStore(File(root, "src"))
            srcStore.save(tripLocalDel, bypassMinimumDistance = true, notifySyncHooks = false)
            srcStore.save(tripConfirmedDel, bypassMinimumDistance = true, notifySyncHooks = false)
            val bundleBytes = TripArchiveTransfer.exportBackupBundleJson(srcStore)

            // allowOverwrite = false -> both skipped
            val reportNoOverwrite = TripArchiveTransfer.importData(
                data = bundleBytes,
                store = localStore,
                allowOverwrite = false,
                bindingState = bindingState,
                outboxStore = outbox
            )
            assertEquals(0, reportNoOverwrite.importedCount)
            assertEquals(2, reportNoOverwrite.skippedDeletedCount)

            // allowOverwrite = true -> settled tombstones may be explicitly restored
            val reportOverwrite = TripArchiveTransfer.importData(
                data = bundleBytes,
                store = localStore,
                allowOverwrite = true,
                bindingState = bindingState,
                outboxStore = outbox
            )
            assertEquals(2, reportOverwrite.importedCount)
            assertEquals(0, reportOverwrite.skippedDeletedCount)
            assertTrue(localStore.findValidFormalTrip(tripLocalDel.id) is TripFileReadOutcome.Valid)
            assertTrue(localStore.findValidFormalTrip(tripConfirmedDel.id) is TripFileReadOutcome.Valid)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r3_03_midImportFolderSwitchAbortsBeforeSavingRemainingTrips() {
        val root = Files.createTempDirectory("r3_03_mid_switch").toFile()
        try {
            val localDir = File(root, "local")
            val realFs = DefaultTripFileSystem()
            val scopeA = "scope-a-import"
            val scopeB = "scope-b-import"
            val bindingState = TripCloudBindingState(initialScopeId = scopeA)
            val writesObserved = AtomicInteger(0)

            val switchingFs = object : TripFileSystem by realFs {
                override fun writeAtomic(data: ByteArray, to: File, fileProtection: Boolean) {
                    realFs.writeAtomic(data, to, fileProtection)
                    if (to.extension.equals("json", ignoreCase = true) && writesObserved.incrementAndGet() == 1) {
                        // Switch folder immediately after 1st trip is saved!
                        bindingState.update(scopeB)
                    }
                }
            }

            val localStore = TripRecorderStore(localDir, underlyingFileSystem = switchingFs)
            val outbox = TripSyncOutboxStore(localDir, switchingFs)

            val srcStore = TripRecorderStore(File(root, "src"))
            srcStore.save(makeTrip(id = "trip-imp-1", startedAt = 1710000000.0, endedAt = 1710000600.0), bypassMinimumDistance = true, notifySyncHooks = false)
            srcStore.save(makeTrip(id = "trip-imp-2", startedAt = 1710001000.0, endedAt = 1710001600.0), bypassMinimumDistance = true, notifySyncHooks = false)
            srcStore.save(makeTrip(id = "trip-imp-3", startedAt = 1710002000.0, endedAt = 1710002600.0), bypassMinimumDistance = true, notifySyncHooks = false)
            val bundleBytes = TripArchiveTransfer.exportBackupBundleJson(srcStore)

            val report = TripArchiveTransfer.importData(
                data = bundleBytes,
                store = localStore,
                allowOverwrite = false,
                bindingState = bindingState,
                outboxStore = outbox
            )

            assertEquals("Only the 1st trip before folder switch should be imported", 1, report.importedCount)
            assertTrue("Mid-import folder switch must report failure", report.failedCount >= 1)
            assertTrue("Error message must explain folder switch abort", report.errors.any { it.contains("切换") || it.contains("解绑") })
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r3_03_gpxImportHonorsBindingStateAndBlocksActivePendingDeletion() {
        val root = Files.createTempDirectory("r3_03_gpx").toFile()
        try {
            val localDir = File(root, "local")
            val localStore = TripRecorderStore(localDir)
            val outbox = TripSyncOutboxStore(localDir)
            val scopeA = "scope-a-gpx"
            val bindingState = TripCloudBindingState(initialScopeId = scopeA)

            val gpxXml = """
                <?xml version="1.0" encoding="UTF-8"?>
                <gpx version="1.1" creator="NinebotDashTest">
                  <trk><name>Test GPX</name><trkseg>
                    <trkpt lat="31.23040" lon="121.47370"><ele>10.0</ele><time>2024-03-10T00:00:00Z</time></trkpt>
                    <trkpt lat="31.23240" lon="121.47570"><ele>11.0</ele><time>2024-03-10T00:10:00Z</time></trkpt>
                  </trkseg></trk>
                </gpx>
            """.trimIndent().toByteArray(Charsets.UTF_8)

            // First determine deterministic GPX sessionId via dry import into temp store
            val probeStore = TripRecorderStore(File(root, "probe"))
            val probeReport = TripArchiveTransfer.importData(gpxXml, fileName = "ride.gpx", store = probeStore)
            assertEquals(1, probeReport.importedCount)
            val gpxSessionId = probeReport.importedIds.first()

            // Queue active pending deletion for that GPX sessionId in Scope A
            outbox.commitPendingDeletion(gpxSessionId, scopeA, nowSec = 2000.0)

            val report = TripArchiveTransfer.importData(
                data = gpxXml,
                fileName = "ride.gpx",
                store = localStore,
                allowOverwrite = true,
                bindingState = bindingState,
                outboxStore = outbox
            )
            assertEquals("gpx", report.detectedFormat)
            assertEquals(0, report.importedCount)
            assertEquals(1, report.skippedDeletedCount)
            assertTrue(localStore.findValidFormalTrip(gpxSessionId) is TripFileReadOutcome.NotFound)
        } finally {
            root.deleteRecursively()
        }
    }

    // =========================================================================
    // R3-04 (P1): exportBackupBundleJson EIO & Corrupted Marker Fail-Closed
    // =========================================================================

    @Test
    fun r3_04_exportBackupBundleJsonThrowsOnTombstoneDirEIO_andSucceedsWhenIncludeTombstonesFalse() {
        val root = Files.createTempDirectory("r3_04_export_eio").toFile()
        try {
            val localDir = File(root, "local")
            val realFs = DefaultTripFileSystem()
            val faultFs = object : TripFileSystem by realFs {
                override fun contentsOfDirectory(dir: File): List<File> {
                    if (dir.name == TripFolderSyncEngine.DELETED_DIR_NAME) {
                        throw IOException("EIO: simulated Deleted/ directory read failure")
                    }
                    return realFs.contentsOfDirectory(dir)
                }
            }
            val localStore = TripRecorderStore(localDir, underlyingFileSystem = faultFs)
            localStore.save(makeTrip(id = "trip-r304-export"), bypassMinimumDistance = true, notifySyncHooks = false)

            try {
                TripArchiveTransfer.exportBackupBundleJson(localStore, includeTombstones = true)
                fail("exportBackupBundleJson(includeTombstones=true) MUST throw TripPersistenceError on Deleted/ EIO")
            } catch (_: TripPersistenceError) {
                // Expected
            }

            // includeTombstones = false should still succeed
            val bytes = TripArchiveTransfer.exportBackupBundleJson(localStore, includeTombstones = false)
            assertTrue(bytes.isNotEmpty())
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r3_04_corruptedLocalDeletedMarkerFailsClosedInReadExportAndImport() {
        val root = Files.createTempDirectory("r3_04_deleted_corrupt").toFile()
        try {
            val localDir = File(root, "local")
            val deletedDir = File(localDir, TripFolderSyncEngine.DELETED_DIR_NAME).apply { mkdirs() }
            val localStore = TripRecorderStore(localDir)

            // Case 1: Truncated/malformed JSON
            val marker = File(deletedDir, "trip-corrupt.deleted")
            marker.writeBytes("{TRUNCATED_JSON".toByteArray(Charsets.UTF_8))

            val outcome1 = TripFolderSyncEngine.readLocalTombstonesOutcome(localDir)
            assertTrue(outcome1 is TripTombstoneReadOutcome.IOFailure)
            assertTrue((outcome1 as TripTombstoneReadOutcome.IOFailure).error is TripPersistenceError.CorruptedFile)

            try {
                TripArchiveTransfer.exportBackupBundleJson(localStore, includeTombstones = true)
                fail("exportBackupBundleJson must throw on corrupted Deleted/ marker")
            } catch (e: TripPersistenceError) {
                assertTrue(e is TripPersistenceError.CorruptedFile)
            }

            val payload = TripArchiveTransfer.exportSingleTripJson(makeTrip(id = "trip-new-imp"))
            val impReport = TripArchiveTransfer.importData(payload, store = localStore)
            assertEquals(0, impReport.importedCount)
            assertTrue(impReport.failedCount >= 1)

            // Case 2: Valid JSON but sessionId mismatched with filename
            marker.writeBytes("{\"sessionId\":\"different-id\",\"deletedAt\":1000.0}\n".toByteArray(Charsets.UTF_8))
            val outcome2 = TripFolderSyncEngine.readLocalTombstonesOutcome(localDir)
            assertTrue(outcome2 is TripTombstoneReadOutcome.IOFailure)
            assertTrue((outcome2 as TripTombstoneReadOutcome.IOFailure).error is TripPersistenceError.CorruptedFile)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r3_04_corruptedPendingAndConfirmedOutboxMarkerFailClosedInReadSyncAndImport() {
        val root = Files.createTempDirectory("r3_04_outbox_corrupt").toFile()
        try {
            val localDir = File(root, "local")
            val remoteDir = File(root, "remote")
            val localStore = TripRecorderStore(localDir)
            val outbox = TripSyncOutboxStore(localDir)
            val backend = FileSyncFolderBackend(remoteDir)
            val scopeA = TripSyncOutboxStore.scopeIdFor(backend.scopeKey)
            val bindingState = TripCloudBindingState(initialScopeId = scopeA)

            // 1. Corrupted SyncPendingDeletions/*.pending
            val pendingDir = outbox.pendingDeletionsDir(scopeA).apply { mkdirs() }
            val pendingFile = File(pendingDir, "trip-bad-pending.pending")
            pendingFile.writeBytes("{BROKEN_PENDING".toByteArray(Charsets.UTF_8))

            val pendingOutcome = outbox.readPendingDeletionEntriesOutcome(scopeA)
            assertTrue(pendingOutcome is TripOutboxReadOutcome.IOFailure)
            assertTrue((pendingOutcome as TripOutboxReadOutcome.IOFailure).error is TripPersistenceError.CorruptedFile)

            val syncReport1 = TripFolderSyncEngine.syncNow(localStore, backend, outbox, scopeA)
            assertTrue("syncNow must fail closed on corrupted pending deletion marker", syncReport1.failedCount >= 1)

            val payload = TripArchiveTransfer.exportSingleTripJson(makeTrip(id = "trip-imp-ok"))
            val impReport1 = TripArchiveTransfer.importData(payload, store = localStore, bindingState = bindingState, outboxStore = outbox)
            assertEquals(0, impReport1.importedCount)
            assertTrue(impReport1.failedCount >= 1)

            // 2. Invalid state value in SyncPendingDeletions/*.pending
            pendingFile.writeBytes("{\"sessionId\":\"trip-bad-pending\",\"state\":\"bogus\",\"updatedAt\":1000.0}\n".toByteArray(Charsets.UTF_8))
            val invalidStateOutcome = outbox.readPendingDeletionEntriesOutcome(scopeA)
            assertTrue(invalidStateOutcome is TripOutboxReadOutcome.IOFailure)

            // Clean up pendingFile so we can isolate confirmed marker corruption
            pendingFile.delete()

            // 3. Corrupted SyncConfirmedDeletions/*.deleted
            val confirmedDir = outbox.confirmedDeletionsDir(scopeA).apply { mkdirs() }
            val confirmedFile = File(confirmedDir, "trip-bad-confirmed.deleted")
            confirmedFile.writeBytes("{BROKEN_CONFIRMED".toByteArray(Charsets.UTF_8))

            val confirmedOutcome = outbox.readConfirmedDeletionsOutcome(scopeA)
            assertTrue(confirmedOutcome is TripTombstoneReadOutcome.IOFailure)
            assertTrue((confirmedOutcome as TripTombstoneReadOutcome.IOFailure).error is TripPersistenceError.CorruptedFile)

            val syncReport2 = TripFolderSyncEngine.syncNow(localStore, backend, outbox, scopeA)
            assertTrue("syncNow must fail closed on corrupted confirmed deletion marker", syncReport2.failedCount >= 1)

            val impReport2 = TripArchiveTransfer.importData(payload, store = localStore, bindingState = bindingState, outboxStore = outbox)
            assertEquals(0, impReport2.importedCount)
            assertTrue(impReport2.failedCount >= 1)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r3_01_prepareInScopeASwitchToBAndBackToA_epochMismatchCommitsScopeAWithoutTriggeringNewEpochDrain() {
        val root = Files.createTempDirectory("r3_01_aba_epoch").toFile()
        try {
            val localDir = File(root, "local")
            val realFs = DefaultTripFileSystem()
            val reachedLocalDelete = CountDownLatch(1)
            val abaDone = CountDownLatch(1)
            val pauseOnce = AtomicBoolean(true)

            val racingFs = object : TripFileSystem by realFs {
                override fun removeItem(at: File) {
                    if (at.extension.equals("json", ignoreCase = true) && pauseOnce.compareAndSet(true, false)) {
                        reachedLocalDelete.countDown()
                        assertTrue(abaDone.await(5, TimeUnit.SECONDS))
                    }
                    realFs.removeItem(at)
                }
            }

            val localStore = TripRecorderStore(localDir, underlyingFileSystem = racingFs)
            val outbox = TripSyncOutboxStore(localDir, racingFs)
            val scopeA = "scope-a-aba"
            val scopeB = "scope-b-aba"
            val bindingState = TripCloudBindingState(initialScopeId = scopeA)
            val initialEpoch = bindingState.currentEpoch()
            val stillMatchedRef = AtomicReference<Boolean?>()

            val trip = makeTrip(id = "trip-r301-aba", updatedAt = 1000.0)
            localStore.save(trip, bypassMinimumDistance = true, notifySyncHooks = false)

            val hub = CustomRideSessionHub()
            val coordinator = TripDraftCoordinator(hub, localStore)
            coordinator.setCloudDeletionTransactionHooks(
                outbox.makeCloudDeletionTransactionHooks(bindingState) { _, stillMatches ->
                    stillMatchedRef.set(stillMatches)
                }
            )

            val deleteResultRef = AtomicReference<Result<TripDeletionOutcome>?>()
            val deleteThread = Thread {
                deleteResultRef.set(coordinator.deleteFormalTripSync(trip.id))
            }
            deleteThread.start()

            assertTrue(reachedLocalDelete.await(5, TimeUnit.SECONDS))
            // A -> B -> A (same scopeId, incremented epoch)
            bindingState.update(scopeB)
            bindingState.update(scopeA)
            assertEquals(initialEpoch + 2, bindingState.currentEpoch())
            abaDone.countDown()

            deleteThread.join(5000)
            assertTrue(deleteResultRef.get()?.isSuccess == true)
            assertEquals("ABA switch increments epoch so stillMatchesBinding must be false", false, stillMatchedRef.get())

            val pendingA = outbox.readPendingDeletionsOutcome(scopeA) as TripTombstoneReadOutcome.Loaded
            val pendingB = outbox.readPendingDeletionEntriesOutcome(scopeB) as TripOutboxReadOutcome.Loaded
            assertTrue("Scope A must still have committed pending deletion", trip.id in pendingA.sessionIds)
            assertTrue("Scope B must remain completely clean", pendingB.value.isEmpty())
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r3_02_startupRecoveryBeforeAndAfterCallbackRegistration_andMissingFormalFile_neverFiresOnTripDeleted() {
        val root = Files.createTempDirectory("r3_02_order_and_missing").toFile()
        try {
            val localDir = File(root, "local")
            val store = TripRecorderStore(localDir)
            TripFolderSyncEngine.writeLocalTombstone("trip-already-gone", localDir, nowSec = 1000.0)
            val coordinator = TripDraftCoordinator(CustomRideSessionHub(), store)
            // 1. Startup recovery BEFORE registering cloud callback + missing formal file
            coordinator.performStartupRecoverySync(nowSec = 1001.0)

            val lateDeletedCalls = AtomicInteger(0)
            store.onTripDeleted = { lateDeletedCalls.incrementAndGet() }
            // 2. Startup recovery AFTER registering cloud callback
            coordinator.performStartupRecoverySync(nowSec = 1002.0)
            assertEquals(0, lateDeletedCalls.get())
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r3_02_startupRecoveryConcurrentWithCloudSync_andPendingDeletionInScopeAWhenRestartedInScopeB() {
        val root = Files.createTempDirectory("r3_02_concurrent_and_restart").toFile()
        try {
            val localDir = File(root, "local")
            val folderB = File(root, "folderB")
            val localStore = TripRecorderStore(localDir)
            val outbox = TripSyncOutboxStore(localDir)
            val backendB = FileSyncFolderBackend(folderB)
            val scopeA = "scope-a-prior"
            val scopeB = TripSyncOutboxStore.scopeIdFor(backendB.scopeKey)

            val tripPrior = makeTrip(id = "trip-prior-a", updatedAt = 1000.0)
            localStore.save(tripPrior, bypassMinimumDistance = true, notifySyncHooks = false)
            TripFolderSyncEngine.writeLocalTombstone(tripPrior.id, localDir, nowSec = 1001.0)
            outbox.commitPendingDeletion(tripPrior.id, scopeA, nowSec = 1001.0)
            TripFolderSyncEngine.pushTrip(tripPrior, backendB)

            val onTripDeletedCalls = AtomicInteger(0)
            localStore.onTripDeleted = {
                onTripDeletedCalls.incrementAndGet()
                outbox.recordPendingDeletion(it, scopeB)
            }

            val coordinator = TripDraftCoordinator(CustomRideSessionHub(), localStore)
            val startGate = CountDownLatch(1)
            val doneGate = CountDownLatch(2)

            Thread {
                startGate.await(5, TimeUnit.SECONDS)
                coordinator.performStartupRecoverySync(nowSec = 1005.0)
                doneGate.countDown()
            }.start()
            Thread {
                startGate.await(5, TimeUnit.SECONDS)
                TripFolderSyncEngine.syncNow(localStore, backendB, outbox, scopeB, nowSec = 1005.0)
                doneGate.countDown()
            }.start()

            startGate.countDown()
            assertTrue(doneGate.await(5, TimeUnit.SECONDS))
            assertEquals("Concurrent startup recovery + cloud sync must never fire onTripDeleted", 0, onTripDeletedCalls.get())
            assertFalse("Folder B must NOT receive tombstone from Scope A's deletion", backendB.hasTombstone(tripPrior.id))
            val pendingB = outbox.readPendingDeletionEntriesOutcome(scopeB) as TripOutboxReadOutcome.Loaded
            assertTrue("Scope B outbox must stay empty", pendingB.value.isEmpty())
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r3_03_importNormalScopeRules_confirmedBlocked_otherScopeAllowed_unboundAllowed() {
        val root = Files.createTempDirectory("r3_03_scope_rules").toFile()
        try {
            val localDir = File(root, "local")
            val localStore = TripRecorderStore(localDir)
            val outbox = TripSyncOutboxStore(localDir)
            val scopeA = "scope-a-rules"
            val scopeB = "scope-b-rules"

            val tripConfirmedA = makeTrip(id = "conf-a-trip", startedAt = 1710000000.0, endedAt = 1710000600.0)
            val tripPendingB = makeTrip(id = "pend-b-trip", startedAt = 1710001000.0, endedAt = 1710001600.0)
            val tripUnbound = makeTrip(id = "unbound-trip", startedAt = 1710002000.0, endedAt = 1710002600.0)

            outbox.recordConfirmedDeletion(tripConfirmedA.id, scopeA, nowSec = 1100.0)
            outbox.commitPendingDeletion(tripPendingB.id, scopeB, nowSec = 1100.0)

            val bindingA = TripCloudBindingState(initialScopeId = scopeA)
            val rConfirmed = TripArchiveTransfer.importData(
                data = TripArchiveTransfer.exportSingleTripJson(tripConfirmedA),
                store = localStore,
                allowOverwrite = false,
                bindingState = bindingA,
                outboxStore = outbox
            )
            assertEquals(0, rConfirmed.importedCount)
            assertEquals(1, rConfirmed.skippedDeletedCount)

            val rOtherScope = TripArchiveTransfer.importData(
                data = TripArchiveTransfer.exportSingleTripJson(tripPendingB),
                store = localStore,
                allowOverwrite = false,
                bindingState = bindingA,
                outboxStore = outbox
            )
            assertEquals("Deletion in other Scope B must not block import while bound to Scope A", 1, rOtherScope.importedCount)

            val bindingUnbound = TripCloudBindingState(initialScopeId = null)
            val rUnbound = TripArchiveTransfer.importData(
                data = TripArchiveTransfer.exportSingleTripJson(tripUnbound),
                store = localStore,
                allowOverwrite = false,
                bindingState = bindingUnbound,
                outboxStore = outbox
            )
            assertEquals(1, rUnbound.importedCount)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun r3_04_missingTombstoneDirsENOENT_andUnreadableEACCES_handledCorrectly() {
        val root = Files.createTempDirectory("r3_04_enoent_eacces").toFile()
        try {
            // 1. ENOENT: non-existent Deleted/ and outbox dirs return Loaded(empty) and allow import
            val cleanDir = File(root, "clean")
            val cleanStore = TripRecorderStore(cleanDir)
            val cleanOutbox = TripSyncOutboxStore(cleanDir)
            val scopeA = "scope-a-enoent"
            val bindingState = TripCloudBindingState(initialScopeId = scopeA)

            val enoentLocal = TripFolderSyncEngine.readLocalTombstonesOutcome(cleanDir)
            assertTrue(enoentLocal is TripTombstoneReadOutcome.Loaded && enoentLocal.sessionIds.isEmpty())
            val enoentPending = cleanOutbox.readPendingDeletionEntriesOutcome(scopeA)
            assertTrue(enoentPending is TripOutboxReadOutcome.Loaded && enoentPending.value.isEmpty())
            val enoentConfirmed = cleanOutbox.readConfirmedDeletionsOutcome(scopeA)
            assertTrue(enoentConfirmed is TripTombstoneReadOutcome.Loaded && enoentConfirmed.sessionIds.isEmpty())

            val trip = makeTrip(id = "trip-enoent-ok")
            val payload = TripArchiveTransfer.exportSingleTripJson(trip)
            val impOk = TripArchiveTransfer.importData(payload, store = cleanStore, bindingState = bindingState, outboxStore = cleanOutbox)
            assertEquals(1, impOk.importedCount)

            // 2. EACCES on outbox pending/confirmed directories: fail-closed with 0 writes
            val eaccesDir = File(root, "eacces")
            val realFs = DefaultTripFileSystem()
            val eaccesFs = object : TripFileSystem by realFs {
                override fun contentsOfDirectory(dir: File): List<File> {
                    if (dir.parentFile?.name == TripSyncOutboxStore.PENDING_DELETIONS_DIR_NAME ||
                        dir.parentFile?.name == TripSyncOutboxStore.CONFIRMED_DELETIONS_DIR_NAME
                    ) {
                        throw IOException("EACCES: Permission denied reading ${dir.name}")
                    }
                    return realFs.contentsOfDirectory(dir)
                }
            }
            val eaccesStore = TripRecorderStore(eaccesDir, underlyingFileSystem = eaccesFs)
            val eaccesOutbox = TripSyncOutboxStore(eaccesDir, eaccesFs)
            eaccesOutbox.pendingDeletionsDir(scopeA).mkdirs()
            eaccesOutbox.confirmedDeletionsDir(scopeA).mkdirs()

            val impBlocked = TripArchiveTransfer.importData(payload, store = eaccesStore, bindingState = bindingState, outboxStore = eaccesOutbox)
            assertEquals("EACCES on outbox must fail closed with 0 imported", 0, impBlocked.importedCount)
            assertTrue("EACCES on outbox must record failure", impBlocked.failedCount >= 1)
            assertTrue(eaccesStore.findValidFormalTrip(trip.id) is TripFileReadOutcome.NotFound)
        } finally {
            root.deleteRecursively()
        }
    }
}

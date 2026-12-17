// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.io.IOException
import java.nio.file.Files

/**
 * Codex Rev 7 Independent Audit P0 Regression Tests for Android
 * (1:1 parity with Swift `CodexRev7RegressionTests.swift`).
 *
 * - R7-01 (P0): Cross-scope retry after an unfinished attributed local deletion MUST NEVER
 *   prepare/commit/rollback a cloud deletion transaction on the newly bound Folder B (zero
 *   outbox contamination in Folder B, Folder B's independent valid trip with the same `sessionId`
 *   remains intact, and Folder A's original transaction is promoted and deletes Folder A on rebind).
 *   In addition, same-scope retries MUST reuse the original `transactionId` end-to-end across
 *   `prepare`, `commit`, `rollback`, `releaseActive`, and `onCommitted`, and MUST call
 *   `releaseActive` (never `rollback`) if Step 2 fails on a same-scope retry.
 *
 * Covers both `deleteFormalTrip*` and `discardDraft*(forceDiscardWholeTrip = true)`,
 * and both `syncNow` and `drainOutbox`. Zero `Thread.sleep` calls.
 */
class CodexRev7RegressionTest {

    // =========================================================================
    // Fault-Injecting FileSystem & Helpers
    // =========================================================================

    private class FaultingFileSystem : TripFileSystem {
        private val base = DefaultTripFileSystem()
        private val lock = Any()

        @Volatile var failReadData: ((File) -> Throwable?)? = null
        @Volatile var failWriteAtomic: ((File) -> Throwable?)? = null
        @Volatile var failRemoveItem: ((File) -> Throwable?)? = null
        @Volatile var onWriteAtomicSuccess: ((File) -> Unit)? = null

        override fun fileExists(file: File): Boolean = base.fileExists(file)

        override fun probeFileExistence(file: File): FileExistenceOutcome = base.probeFileExistence(file)

        override fun createDirectory(dir: File, fileProtection: Boolean) {
            base.createDirectory(dir, fileProtection)
        }

        override fun contentsOfDirectory(dir: File): List<File> = base.contentsOfDirectory(dir)

        override fun readData(file: File): ByteArray {
            val err = synchronized(lock) { failReadData }?.invoke(file)
            if (err != null) throw err
            return base.readData(file)
        }

        override fun writeAtomic(data: ByteArray, file: File, fileProtection: Boolean) {
            val err = synchronized(lock) { failWriteAtomic }?.invoke(file)
            if (err != null) throw err
            base.writeAtomic(data, file, fileProtection)
            synchronized(lock) { onWriteAtomicSuccess }?.invoke(file)
        }

        override fun appendAndSync(data: ByteArray, file: File, fileProtection: Boolean) {
            base.appendAndSync(data, file, fileProtection)
        }

        override fun truncateFile(file: File, length: Long) {
            base.truncateFile(file, length)
        }

        override fun removeItem(file: File) {
            val err = synchronized(lock) { failRemoveItem }?.invoke(file)
            if (err != null) throw err
            base.removeItem(file)
        }

        override fun moveItem(src: File, dst: File) {
            base.moveItem(src, dst)
        }
    }

    private data class UnrelatedScopeBSnapshot(
        val saveSid: String,
        val delSid: String,
        val confSid: String,
        val saveBytes: ByteArray,
        val delBytes: ByteArray,
        val confBytes: ByteArray
    )

    private fun makeTempDir(label: String): File =
        Files.createTempDirectory("NinebotDashRev7_${label}_").toFile()

    private fun makeTrip(
        id: String,
        startedAtSec: Double = 1_767_000_000.0,
        note: String = "rev7-trip",
        updatedAtSec: Double? = null
    ): RecordedTrip {
        val summary = CustomTripArchiveSummary(
            id = id,
            startedAt = startedAtSec,
            endedAt = startedAtSec + 600.0,
            distanceKm = 8.4,
            durationSec = 600.0,
            maxSpeedKmh = 46.0,
            avgSpeedKmh = 37.0,
            peakPowerWatts = 2700.0,
            peakRegenWatts = 500.0,
            consumedWh = 225.0,
            regenWh = 30.0,
            avgWhPerKm = 23.2,
            maxCellDeltaMv = 11,
            maxCellTempC = 31.0,
            maxMosTempC = 42.0,
            archiveReason = "manual",
            note = note,
            updatedAt = updatedAtSec ?: (startedAtSec + 600.0)
        )
        val points = listOf(
            TripTrackPoint(timestamp = startedAtSec, latitude = 31.2304, longitude = 121.4737, altitudeMeters = 10.0, speedKmh = 24.0),
            TripTrackPoint(timestamp = startedAtSec + 300.0, latitude = 31.2360, longitude = 121.4820, altitudeMeters = 16.0, speedKmh = 41.0),
            TripTrackPoint(timestamp = startedAtSec + 600.0, latitude = 31.2420, longitude = 121.4890, altitudeMeters = 13.0, speedKmh = 21.0)
        )
        return RecordedTrip(summary = summary, trackPoints = points)
    }

    private fun pendingDeletionFileFor(outbox: TripSyncOutboxStore, sessionId: String, scopeId: String): File =
        File(outbox.pendingDeletionsDir(scopeId), "${TripFolderSyncEngine.sanitizeSessionId(sessionId)}.${TripSyncOutboxStore.PENDING_EXT}")

    private fun confirmedDeletionFileFor(outbox: TripSyncOutboxStore, sessionId: String, scopeId: String): File =
        File(outbox.confirmedDeletionsDir(scopeId), "${TripFolderSyncEngine.sanitizeSessionId(sessionId)}.${TripFolderSyncEngine.TOMBSTONE_EXT}")

    private fun pendingSaveFileFor(outbox: TripSyncOutboxStore, sessionId: String, scopeId: String): File =
        File(outbox.pendingSavesDir(scopeId), "${TripFolderSyncEngine.sanitizeSessionId(sessionId)}.${TripSyncOutboxStore.PENDING_SAVE_EXT}")

    private fun seedUnrelatedScopeBOutbox(
        outbox: TripSyncOutboxStore,
        scopeB: String,
        tag: String
    ): UnrelatedScopeBSnapshot {
        val saveSid = "unrelated-b-save-$tag"
        val delSid = "unrelated-b-del-$tag"
        val confSid = "unrelated-b-conf-$tag"
        outbox.recordPendingSave(saveSid, scopeB, nowSec = 1_767_000_100.0)
        outbox.preparePendingDeletion(delSid, scopeB, nowSec = 1_767_000_101.0, transactionId = "tx-unrelated-b-$tag")
        outbox.recordConfirmedDeletion(confSid, scopeB, nowSec = 1_767_000_102.0)

        return UnrelatedScopeBSnapshot(
            saveSid = saveSid,
            delSid = delSid,
            confSid = confSid,
            saveBytes = pendingSaveFileFor(outbox, saveSid, scopeB).readBytes(),
            delBytes = pendingDeletionFileFor(outbox, delSid, scopeB).readBytes(),
            confBytes = confirmedDeletionFileFor(outbox, confSid, scopeB).readBytes()
        )
    }

    private fun assertScopeBZeroContaminationForTarget(
        outbox: TripSyncOutboxStore,
        folderB: File,
        backendB: FileSyncFolderBackend,
        scopeB: String,
        sid: String,
        expectedTripBHash: String,
        unrelated: UnrelatedScopeBSnapshot,
        checkUnrelatedOutboxByteExact: Boolean = true
    ) {
        assertFalse(
            "R7-01: SyncPendingDeletions/<scopeB>/<sid>.pending MUST NOT exist",
            pendingDeletionFileFor(outbox, sid, scopeB).exists()
        )
        assertFalse(
            "R7-01: SyncConfirmedDeletions/<scopeB>/<sid>.deleted MUST NOT exist",
            confirmedDeletionFileFor(outbox, sid, scopeB).exists()
        )
        assertFalse(
            "R7-01: Folder B remote tombstone for $sid MUST NOT exist",
            backendB.hasTombstone(sid)
        )
        val tripsInB = TripRecorderStore(folderB).loadAll().filter { it.id == sid }
        assertEquals("R7-01: Folder B's independent trip must remain intact", 1, tripsInB.size)
        assertEquals(
            "R7-01: Folder B's independent trip content hash must be unchanged",
            expectedTripBHash,
            TripFolderSyncEngine.canonicalContentHashHex(tripsInB.first())
        )
        if (checkUnrelatedOutboxByteExact) {
            assertArrayEquals(
                "Pre-existing unrelated pendingSave in Scope B must remain byte-for-byte untouched",
                unrelated.saveBytes,
                pendingSaveFileFor(outbox, unrelated.saveSid, scopeB).readBytes()
            )
            assertArrayEquals(
                "Pre-existing unrelated pendingDeletion in Scope B must remain byte-for-byte untouched",
                unrelated.delBytes,
                pendingDeletionFileFor(outbox, unrelated.delSid, scopeB).readBytes()
            )
            assertArrayEquals(
                "Pre-existing unrelated confirmedDeletion in Scope B must remain byte-for-byte untouched",
                unrelated.confBytes,
                confirmedDeletionFileFor(outbox, unrelated.confSid, scopeB).readBytes()
            )
        }
    }

    private fun assertRebindADeletesAWithoutResurrection(
        localDir: File,
        folderA: File,
        backendA: FileSyncFolderBackend,
        scopeA: String,
        sid: String,
        useDrain: Boolean,
        nowSec: Double = 1_767_001_000.0
    ) {
        val store = TripRecorderStore(localDir)
        val outbox = TripSyncOutboxStore(localDir)
        val coord = TripDraftCoordinator(CustomRideSessionHub(), store)
        coord.performStartupRecoverySync(nowSec = nowSec)

        if (useDrain) {
            val drain = TripFolderSyncEngine.drainOutbox(store, backendA, outbox, scopeA, nowSec = nowSec + 10.0)
            assertEquals("Expected 0 drain failures on Folder A", 0, drain.failedCount)
            assertEquals("Expected Folder A trip deleted via drainOutbox", 1, drain.pushedDeletions)
        } else {
            val sync = TripFolderSyncEngine.syncNow(store, backendA, outbox, scopeA, nowSec = nowSec + 10.0)
            assertEquals("Expected 0 sync failures on Folder A", 0, sync.failedCount)
            assertEquals("Expected Folder A trip deleted via syncNow", 1, sync.deletedRemoteCount)
        }

        assertTrue("Folder A must no longer contain trip $sid", TripRecorderStore(folderA).loadAll().none { it.id == sid })
        assertTrue("Folder A must contain remote tombstone for $sid", backendA.hasTombstone(sid))

        // Repeat sync on A guarantees zero resurrection.
        val repeatA = TripFolderSyncEngine.syncNow(store, backendA, outbox, scopeA, nowSec = nowSec + 20.0)
        assertEquals("Repeat sync on Folder A must not resurrect trip", 0, repeatA.pulledCount)
        assertEquals(0, repeatA.failedCount)
        assertTrue("Local store must not resurrect Folder A trip", store.loadAll().none { it.id == sid && it.summary.note == "folder-A-origin" })
    }

    // =========================================================================
    // R7-01-01: Switch Folder + Retry Success (Formal Delete)
    // =========================================================================

    @Test
    fun r7_01_01_switchFolderRetrySuccess_formalDelete_preservesFolderBAndDeletesFolderA() {
        for (useDrain in listOf(false, true)) {
            val localDir = makeTempDir("R7_01_01_Local_$useDrain")
            val folderA = makeTempDir("R7_01_01_FolderA_$useDrain")
            val folderB = makeTempDir("R7_01_01_FolderB_$useDrain")
            try {
                val sid = "r7-01-01-formal-$useDrain"
                val tripA = makeTrip(id = sid, note = "folder-A-origin", updatedAtSec = 1_767_000_600.0)
                val tripB = makeTrip(id = sid, note = "folder-B-independent", updatedAtSec = 1_767_000_900.0)
                val tripBHash = TripFolderSyncEngine.canonicalContentHashHex(tripB)

                val backendA = FileSyncFolderBackend(folderA)
                val backendB = FileSyncFolderBackend(folderB)
                val scopeA = TripSyncOutboxStore.scopeIdFor(backendA.scopeKey)
                val scopeB = TripSyncOutboxStore.scopeIdFor(backendB.scopeKey)

                val unrelatedB: UnrelatedScopeBSnapshot
                run {
                    val fs = FaultingFileSystem()
                    val s1 = TripRecorderStore(localDir, underlyingFileSystem = fs)
                    val o1 = TripSyncOutboxStore(localDir, fs)
                    val binding = TripCloudBindingState(initialScopeId = scopeA)
                    val c1 = TripDraftCoordinator(CustomRideSessionHub(), s1)
                    c1.setCloudDeletionTransactionHooks(o1.makeCloudDeletionTransactionHooks(binding))

                    s1.save(tripA, bypassMinimumDistance = true, notifySyncHooks = false)
                    TripFolderSyncEngine.pushTrip(tripA, backendA)
                    TripFolderSyncEngine.pushTrip(tripB, backendB)
                    unrelatedB = seedUnrelatedScopeBOutbox(o1, scopeB, "01-$useDrain")

                    // Attempt 1 in Folder A: Step 1.5 + Step 2 succeed, Step 3 fails with EIO.
                    fs.failRemoveItem = { file ->
                        if (file.name.startsWith("trip_")) IOException("EIO: simulated Step 3 failure") else null
                    }
                    assertTrue(c1.deleteFormalTripSync(sid).isFailure)

                    // Switch to Folder B and retry successfully.
                    binding.update(newScopeId = scopeB)
                    fs.failRemoveItem = null
                    assertTrue("Cross-scope retry formal delete must succeed", c1.deleteFormalTripSync(sid).isSuccess)
                    assertTrue("Local formal trip must be deleted", s1.loadAll().isEmpty())

                    // Immediately verify zero contamination in Scope B & unrelated outbox intact.
                    assertScopeBZeroContaminationForTarget(
                        outbox = o1,
                        folderB = folderB,
                        backendB = backendB,
                        scopeB = scopeB,
                        sid = sid,
                        expectedTripBHash = tripBHash,
                        unrelated = unrelatedB,
                        checkUnrelatedOutboxByteExact = true
                    )
                }

                // Sync / drain Folder B first: must NOT delete Folder B's independent trip!
                val sB = TripRecorderStore(localDir)
                val oB = TripSyncOutboxStore(localDir)
                if (useDrain) {
                    val drainB = TripFolderSyncEngine.drainOutbox(sB, backendB, oB, scopeB, nowSec = 1_767_000_950.0)
                    assertEquals(0, drainB.failedCount)
                    assertEquals("drainOutbox on Folder B must not delete Folder B's trip", 0, drainB.pushedDeletions)
                } else {
                    val syncB = TripFolderSyncEngine.syncNow(sB, backendB, oB, scopeB, nowSec = 1_767_000_950.0)
                    assertEquals(0, syncB.failedCount)
                    assertEquals("syncNow on Folder B must not delete Folder B's trip", 0, syncB.deletedRemoteCount)
                }
                assertScopeBZeroContaminationForTarget(
                    outbox = oB,
                    folderB = folderB,
                    backendB = backendB,
                    scopeB = scopeB,
                    sid = sid,
                    expectedTripBHash = tripBHash,
                    unrelated = unrelatedB,
                    checkUnrelatedOutboxByteExact = false
                )

                // Rebind Folder A: must delete Folder A's trip with zero resurrection.
                assertRebindADeletesAWithoutResurrection(localDir, folderA, backendA, scopeA, sid, useDrain)

                // Folder B's independent trip remains intact after Folder A sync.
                assertScopeBZeroContaminationForTarget(
                    outbox = TripSyncOutboxStore(localDir),
                    folderB = folderB,
                    backendB = backendB,
                    scopeB = scopeB,
                    sid = sid,
                    expectedTripBHash = tripBHash,
                    unrelated = unrelatedB,
                    checkUnrelatedOutboxByteExact = false
                )
            } finally {
                localDir.deleteRecursively()
                folderA.deleteRecursively()
                folderB.deleteRecursively()
            }
        }
    }

    // =========================================================================
    // R7-01-02: Switch Folder + Retry Success (Whole-Trip Discard)
    // =========================================================================

    @Test
    fun r7_01_02_switchFolderRetrySuccess_wholeTripDiscard_preservesFolderBAndDeletesFolderA() {
        for (useDrain in listOf(false, true)) {
            val localDir = makeTempDir("R7_01_02_Local_$useDrain")
            val folderA = makeTempDir("R7_01_02_FolderA_$useDrain")
            val folderB = makeTempDir("R7_01_02_FolderB_$useDrain")
            try {
                val sid = "r7-01-02-discard-$useDrain"
                val tripA = makeTrip(id = sid, note = "folder-A-origin", updatedAtSec = 1_767_000_600.0)
                val tripB = makeTrip(id = sid, note = "folder-B-independent", updatedAtSec = 1_767_000_900.0)
                val tripBHash = TripFolderSyncEngine.canonicalContentHashHex(tripB)

                val backendA = FileSyncFolderBackend(folderA)
                val backendB = FileSyncFolderBackend(folderB)
                val scopeA = TripSyncOutboxStore.scopeIdFor(backendA.scopeKey)
                val scopeB = TripSyncOutboxStore.scopeIdFor(backendB.scopeKey)

                val unrelatedB: UnrelatedScopeBSnapshot
                run {
                    val fs = FaultingFileSystem()
                    val s1 = TripRecorderStore(localDir, underlyingFileSystem = fs)
                    val o1 = TripSyncOutboxStore(localDir, fs)
                    val binding = TripCloudBindingState(initialScopeId = scopeA)
                    val c1 = TripDraftCoordinator(CustomRideSessionHub(), s1)
                    c1.setCloudDeletionTransactionHooks(o1.makeCloudDeletionTransactionHooks(binding))

                    s1.save(tripA, bypassMinimumDistance = true, notifySyncHooks = false)
                    TripFolderSyncEngine.pushTrip(tripA, backendA)
                    TripFolderSyncEngine.pushTrip(tripB, backendB)
                    unrelatedB = seedUnrelatedScopeBOutbox(o1, scopeB, "02-$useDrain")

                    fs.failRemoveItem = { file ->
                        if (file.name.startsWith("trip_")) IOException("EIO: simulated Step 3 failure") else null
                    }
                    assertTrue(c1.discardDraftSync(sid, forceDiscardWholeTrip = true).isFailure)

                    binding.update(newScopeId = scopeB)
                    fs.failRemoveItem = null
                    assertTrue(c1.discardDraftSync(sid, forceDiscardWholeTrip = true).isSuccess)
                    assertTrue(s1.loadAll().isEmpty())

                    assertScopeBZeroContaminationForTarget(
                        outbox = o1,
                        folderB = folderB,
                        backendB = backendB,
                        scopeB = scopeB,
                        sid = sid,
                        expectedTripBHash = tripBHash,
                        unrelated = unrelatedB,
                        checkUnrelatedOutboxByteExact = true
                    )
                }

                val sB = TripRecorderStore(localDir)
                val oB = TripSyncOutboxStore(localDir)
                if (useDrain) {
                    val drainB = TripFolderSyncEngine.drainOutbox(sB, backendB, oB, scopeB, nowSec = 1_767_000_950.0)
                    assertEquals(0, drainB.failedCount)
                    assertEquals(0, drainB.pushedDeletions)
                } else {
                    val syncB = TripFolderSyncEngine.syncNow(sB, backendB, oB, scopeB, nowSec = 1_767_000_950.0)
                    assertEquals(0, syncB.failedCount)
                    assertEquals(0, syncB.deletedRemoteCount)
                }
                assertScopeBZeroContaminationForTarget(
                    outbox = oB,
                    folderB = folderB,
                    backendB = backendB,
                    scopeB = scopeB,
                    sid = sid,
                    expectedTripBHash = tripBHash,
                    unrelated = unrelatedB,
                    checkUnrelatedOutboxByteExact = false
                )

                assertRebindADeletesAWithoutResurrection(localDir, folderA, backendA, scopeA, sid, useDrain)
            } finally {
                localDir.deleteRecursively()
                folderA.deleteRecursively()
                folderB.deleteRecursively()
            }
        }
    }

    // =========================================================================
    // R7-01-03: Switch Folder + Retry Failure -> Zero Contamination in B
    // =========================================================================

    @Test
    fun r7_01_03_switchFolderRetryFailure_formalAndDiscard_zeroContaminationInB_rebindADeletesA() {
        for (useWholeTripDiscard in listOf(false, true)) {
            for (useDrain in listOf(false, true)) {
                val localDir = makeTempDir("R7_01_03_Local_${useWholeTripDiscard}_$useDrain")
                val folderA = makeTempDir("R7_01_03_FolderA_${useWholeTripDiscard}_$useDrain")
                val folderB = makeTempDir("R7_01_03_FolderB_${useWholeTripDiscard}_$useDrain")
                try {
                    val sid = "r7-01-03-$useWholeTripDiscard-$useDrain"
                    val tripA = makeTrip(id = sid, note = "folder-A-origin", updatedAtSec = 1_767_000_600.0)
                    val tripB = makeTrip(id = sid, note = "folder-B-independent", updatedAtSec = 1_767_000_900.0)
                    val tripBHash = TripFolderSyncEngine.canonicalContentHashHex(tripB)

                    val backendA = FileSyncFolderBackend(folderA)
                    val backendB = FileSyncFolderBackend(folderB)
                    val scopeA = TripSyncOutboxStore.scopeIdFor(backendA.scopeKey)
                    val scopeB = TripSyncOutboxStore.scopeIdFor(backendB.scopeKey)

                    val unrelatedB: UnrelatedScopeBSnapshot
                    run {
                        val fs = FaultingFileSystem()
                        val s1 = TripRecorderStore(localDir, underlyingFileSystem = fs)
                        val o1 = TripSyncOutboxStore(localDir, fs)
                        val binding = TripCloudBindingState(initialScopeId = scopeA)
                        val c1 = TripDraftCoordinator(CustomRideSessionHub(), s1)
                        c1.setCloudDeletionTransactionHooks(o1.makeCloudDeletionTransactionHooks(binding))

                        s1.save(tripA, bypassMinimumDistance = true, notifySyncHooks = false)
                        TripFolderSyncEngine.pushTrip(tripA, backendA)
                        TripFolderSyncEngine.pushTrip(tripB, backendB)
                        unrelatedB = seedUnrelatedScopeBOutbox(o1, scopeB, "03-$useWholeTripDiscard-$useDrain")

                        fs.failRemoveItem = { file ->
                            if (file.name.startsWith("trip_")) IOException("EIO: simulated Step 3 failure") else null
                        }
                        if (useWholeTripDiscard) {
                            assertTrue(c1.discardDraftSync(sid, forceDiscardWholeTrip = true).isFailure)
                        } else {
                            assertTrue(c1.deleteFormalTripSync(sid).isFailure)
                        }

                        // Switch to B and retry while Step 3 still fails.
                        var wroteScopeBOutbox = false
                        fs.onWriteAtomicSuccess = { file ->
                            if (file.absolutePath.contains(scopeB) && file.name.contains(sid)) {
                                wroteScopeBOutbox = true
                            }
                        }
                        binding.update(newScopeId = scopeB)
                        if (useWholeTripDiscard) {
                            assertTrue(c1.discardDraftSync(sid, forceDiscardWholeTrip = true).isFailure)
                        } else {
                            assertTrue(c1.deleteFormalTripSync(sid).isFailure)
                        }
                        assertFalse("R7-01: Cross-scope retry must NEVER write to Scope B outbox", wroteScopeBOutbox)
                        assertScopeBZeroContaminationForTarget(
                            outbox = o1,
                            folderB = folderB,
                            backendB = backendB,
                            scopeB = scopeB,
                            sid = sid,
                            expectedTripBHash = tripBHash,
                            unrelated = unrelatedB,
                            checkUnrelatedOutboxByteExact = true
                        )
                        assertTrue("Scope A PREPARING must remain intact", pendingDeletionFileFor(o1, sid, scopeA).exists())
                    }

                    // Cold start: startup recovery cleans local + promotes A, then sync B & rebind A.
                    val s2 = TripRecorderStore(localDir)
                    val o2 = TripSyncOutboxStore(localDir)
                    val c2 = TripDraftCoordinator(CustomRideSessionHub(), s2)
                    c2.performStartupRecoverySync(nowSec = 1_767_000_950.0)
                    assertTrue(s2.loadAll().isEmpty())

                    if (useDrain) {
                        val drainB = TripFolderSyncEngine.drainOutbox(s2, backendB, o2, scopeB, nowSec = 1_767_000_960.0)
                        assertEquals(0, drainB.failedCount)
                        assertEquals(0, drainB.pushedDeletions)
                    } else {
                        val syncB = TripFolderSyncEngine.syncNow(s2, backendB, o2, scopeB, nowSec = 1_767_000_960.0)
                        assertEquals(0, syncB.failedCount)
                        assertEquals(0, syncB.deletedRemoteCount)
                    }
                    assertScopeBZeroContaminationForTarget(
                        outbox = o2,
                        folderB = folderB,
                        backendB = backendB,
                        scopeB = scopeB,
                        sid = sid,
                        expectedTripBHash = tripBHash,
                        unrelated = unrelatedB,
                        checkUnrelatedOutboxByteExact = false
                    )

                    assertRebindADeletesAWithoutResurrection(localDir, folderA, backendA, scopeA, sid, useDrain)
                } finally {
                    localDir.deleteRecursively()
                    folderA.deleteRecursively()
                    folderB.deleteRecursively()
                }
            }
        }
    }

    // =========================================================================
    // R7-01-04: Switch Folder + Process Interrupted Mid-Retry -> Zero Contamination in B
    // =========================================================================

    @Test
    fun r7_01_04_switchFolderProcessInterrupted_zeroContaminationInB_rebindADeletesA() {
        for (useWholeTripDiscard in listOf(false, true)) {
            for (useDrain in listOf(false, true)) {
                val localDir = makeTempDir("R7_01_04_Local_${useWholeTripDiscard}_$useDrain")
                val folderA = makeTempDir("R7_01_04_FolderA_${useWholeTripDiscard}_$useDrain")
                val folderB = makeTempDir("R7_01_04_FolderB_${useWholeTripDiscard}_$useDrain")
                try {
                    val sid = "r7-01-04-$useWholeTripDiscard-$useDrain"
                    val tripA = makeTrip(id = sid, note = "folder-A-origin", updatedAtSec = 1_767_000_600.0)
                    val tripB = makeTrip(id = sid, note = "folder-B-independent", updatedAtSec = 1_767_000_900.0)
                    val tripBHash = TripFolderSyncEngine.canonicalContentHashHex(tripB)

                    val backendA = FileSyncFolderBackend(folderA)
                    val backendB = FileSyncFolderBackend(folderB)
                    val scopeA = TripSyncOutboxStore.scopeIdFor(backendA.scopeKey)
                    val scopeB = TripSyncOutboxStore.scopeIdFor(backendB.scopeKey)

                    val unrelatedB: UnrelatedScopeBSnapshot
                    run {
                        val fs = FaultingFileSystem()
                        val s1 = TripRecorderStore(localDir, underlyingFileSystem = fs)
                        val o1 = TripSyncOutboxStore(localDir, fs)
                        val binding = TripCloudBindingState(initialScopeId = scopeA)
                        val c1 = TripDraftCoordinator(CustomRideSessionHub(), s1)
                        c1.setCloudDeletionTransactionHooks(o1.makeCloudDeletionTransactionHooks(binding))

                        s1.save(tripA, bypassMinimumDistance = true, notifySyncHooks = false)
                        TripFolderSyncEngine.pushTrip(tripA, backendA)
                        TripFolderSyncEngine.pushTrip(tripB, backendB)
                        unrelatedB = seedUnrelatedScopeBOutbox(o1, scopeB, "04-$useWholeTripDiscard-$useDrain")

                        // Attempt 1 fails at Step 3 (leaving Scope A PREPARING + attributed Deleted/<sid>.deleted).
                        fs.failRemoveItem = { file ->
                            if (file.name.startsWith("trip_")) IOException("EIO: simulated Step 3 failure") else null
                        }
                        if (useWholeTripDiscard) {
                            assertTrue(c1.discardDraftSync(sid, forceDiscardWholeTrip = true).isFailure)
                        } else {
                            assertTrue(c1.deleteFormalTripSync(sid).isFailure)
                        }

                        // Switch to B. Attempt 2 deletes local file, then simulated crash/EIO during Step 3.6 promotion
                        // leaves Deleted/<sid>.deleted + Scope A PREPARING on disk (simulating process killed mid-retry).
                        binding.update(newScopeId = scopeB)
                        fs.failRemoveItem = null
                        fs.failWriteAtomic = { file ->
                            if (file.absolutePath.contains(scopeA) && file.name.endsWith(".pending")) {
                                IOException("EIO: simulated crash during Scope A promote")
                            } else {
                                null
                            }
                        }
                        if (useWholeTripDiscard) {
                            assertTrue(c1.discardDraftSync(sid, forceDiscardWholeTrip = true).isFailure)
                        } else {
                            val outcome = c1.deleteFormalTripSync(sid).getOrThrow()
                            assertNotNull("Expected cloud commit/promote error surfaced", outcome.auxiliaryCleanupError)
                            assertTrue("Marker must remain persisted for recovery", outcome.tombstonePersisted)
                        }

                        // Even while interrupted mid-retry, Scope B must have ZERO contamination!
                        assertScopeBZeroContaminationForTarget(
                            outbox = o1,
                            folderB = folderB,
                            backendB = backendB,
                            scopeB = scopeB,
                            sid = sid,
                            expectedTripBHash = tripBHash,
                            unrelated = unrelatedB,
                            checkUnrelatedOutboxByteExact = true
                        )
                    }

                    // Cold start: sync B first (before or after recovery) must NOT touch Folder B's trip.
                    val s2 = TripRecorderStore(localDir)
                    val o2 = TripSyncOutboxStore(localDir)
                    if (useDrain) {
                        val drainB = TripFolderSyncEngine.drainOutbox(s2, backendB, o2, scopeB, nowSec = 1_767_000_950.0)
                        assertEquals(0, drainB.failedCount)
                        assertEquals(0, drainB.pushedDeletions)
                    } else {
                        val syncB = TripFolderSyncEngine.syncNow(s2, backendB, o2, scopeB, nowSec = 1_767_000_950.0)
                        assertEquals(0, syncB.failedCount)
                        assertEquals(0, syncB.deletedRemoteCount)
                    }
                    assertScopeBZeroContaminationForTarget(
                        outbox = o2,
                        folderB = folderB,
                        backendB = backendB,
                        scopeB = scopeB,
                        sid = sid,
                        expectedTripBHash = tripBHash,
                        unrelated = unrelatedB,
                        checkUnrelatedOutboxByteExact = false
                    )

                    assertRebindADeletesAWithoutResurrection(localDir, folderA, backendA, scopeA, sid, useDrain)
                } finally {
                    localDir.deleteRecursively()
                    folderA.deleteRecursively()
                    folderB.deleteRecursively()
                }
            }
        }
    }

    // =========================================================================
    // R7-01-05: Unbind Control -> Bind B & Rebind A
    // =========================================================================

    @Test
    fun r7_01_05_unbindControl_formalAndDiscard_thenBindBAndRebindA_preservesBAndDeletesA() {
        for (useWholeTripDiscard in listOf(false, true)) {
            for (useDrain in listOf(false, true)) {
                val localDir = makeTempDir("R7_01_05_Local_${useWholeTripDiscard}_$useDrain")
                val folderA = makeTempDir("R7_01_05_FolderA_${useWholeTripDiscard}_$useDrain")
                val folderB = makeTempDir("R7_01_05_FolderB_${useWholeTripDiscard}_$useDrain")
                try {
                    val sid = "r7-01-05-$useWholeTripDiscard-$useDrain"
                    val tripA = makeTrip(id = sid, note = "folder-A-origin", updatedAtSec = 1_767_000_600.0)
                    val tripB = makeTrip(id = sid, note = "folder-B-independent", updatedAtSec = 1_767_000_900.0)
                    val tripBHash = TripFolderSyncEngine.canonicalContentHashHex(tripB)

                    val backendA = FileSyncFolderBackend(folderA)
                    val backendB = FileSyncFolderBackend(folderB)
                    val scopeA = TripSyncOutboxStore.scopeIdFor(backendA.scopeKey)
                    val scopeB = TripSyncOutboxStore.scopeIdFor(backendB.scopeKey)

                    val unrelatedB: UnrelatedScopeBSnapshot
                    run {
                        val fs = FaultingFileSystem()
                        val s1 = TripRecorderStore(localDir, underlyingFileSystem = fs)
                        val o1 = TripSyncOutboxStore(localDir, fs)
                        val binding = TripCloudBindingState(initialScopeId = scopeA)
                        val c1 = TripDraftCoordinator(CustomRideSessionHub(), s1)
                        c1.setCloudDeletionTransactionHooks(o1.makeCloudDeletionTransactionHooks(binding))

                        s1.save(tripA, bypassMinimumDistance = true, notifySyncHooks = false)
                        TripFolderSyncEngine.pushTrip(tripA, backendA)
                        TripFolderSyncEngine.pushTrip(tripB, backendB)
                        unrelatedB = seedUnrelatedScopeBOutbox(o1, scopeB, "05-$useWholeTripDiscard-$useDrain")

                        fs.failRemoveItem = { file ->
                            if (file.name.startsWith("trip_")) IOException("EIO: simulated Step 3 failure") else null
                        }
                        if (useWholeTripDiscard) {
                            assertTrue(c1.discardDraftSync(sid, forceDiscardWholeTrip = true).isFailure)
                        } else {
                            assertTrue(c1.deleteFormalTripSync(sid).isFailure)
                        }

                        // Unbind completely (scopeId = null), retry succeeds.
                        binding.update(newScopeId = null)
                        fs.failRemoveItem = null
                        if (useWholeTripDiscard) {
                            assertTrue(c1.discardDraftSync(sid, forceDiscardWholeTrip = true).isSuccess)
                        } else {
                            assertTrue(c1.deleteFormalTripSync(sid).isSuccess)
                        }
                        assertTrue(s1.loadAll().isEmpty())

                        assertScopeBZeroContaminationForTarget(
                            outbox = o1,
                            folderB = folderB,
                            backendB = backendB,
                            scopeB = scopeB,
                            sid = sid,
                            expectedTripBHash = tripBHash,
                            unrelated = unrelatedB,
                            checkUnrelatedOutboxByteExact = true
                        )
                    }

                    // Bind B and sync/drain -> B preserved.
                    val s2 = TripRecorderStore(localDir)
                    val o2 = TripSyncOutboxStore(localDir)
                    if (useDrain) {
                        val drainB = TripFolderSyncEngine.drainOutbox(s2, backendB, o2, scopeB, nowSec = 1_767_000_950.0)
                        assertEquals(0, drainB.failedCount)
                        assertEquals(0, drainB.pushedDeletions)
                    } else {
                        val syncB = TripFolderSyncEngine.syncNow(s2, backendB, o2, scopeB, nowSec = 1_767_000_950.0)
                        assertEquals(0, syncB.failedCount)
                        assertEquals(0, syncB.deletedRemoteCount)
                    }
                    assertScopeBZeroContaminationForTarget(
                        outbox = o2,
                        folderB = folderB,
                        backendB = backendB,
                        scopeB = scopeB,
                        sid = sid,
                        expectedTripBHash = tripBHash,
                        unrelated = unrelatedB,
                        checkUnrelatedOutboxByteExact = false
                    )

                    // Rebind A -> A deleted without resurrection.
                    assertRebindADeletesAWithoutResurrection(localDir, folderA, backendA, scopeA, sid, useDrain)
                } finally {
                    localDir.deleteRecursively()
                    folderA.deleteRecursively()
                    folderB.deleteRecursively()
                }
            }
        }
    }

    // =========================================================================
    // R7-01-06: Same-Scope Retry transactionId Consistency & Cross-Scope Zero-Hook Spy
    // =========================================================================

    @Test
    fun r7_01_06_sameScopeRetry_transactionIdConsistency_acrossPrepareCommitRollbackReleaseActive() {
        // Subcase 1: Same-scope Step 3 EIO -> Step 2 ENOSPC -> Step 3 EIO -> Success
        for (useWholeTripDiscard in listOf(false, true)) {
            val localDir = makeTempDir("R7_01_06_Sub1_$useWholeTripDiscard")
            val folderA = makeTempDir("R7_01_06_FolderA_$useWholeTripDiscard")
            try {
                val sid = "r7-01-06-same-scope-$useWholeTripDiscard"
                val trip = makeTrip(id = sid, note = "same-scope-tx")
                val backendA = FileSyncFolderBackend(folderA)
                val scopeA = TripSyncOutboxStore.scopeIdFor(backendA.scopeKey)

                val fs = FaultingFileSystem()
                val store = TripRecorderStore(localDir, underlyingFileSystem = fs)
                val outbox = TripSyncOutboxStore(localDir, fs)
                val binding = TripCloudBindingState(initialScopeId = scopeA)
                val coord = TripDraftCoordinator(CustomRideSessionHub(), store)

                val prepareTxs = mutableListOf<String>()
                val commitTxs = mutableListOf<String>()
                val rollbackTxs = mutableListOf<String>()
                val releaseActiveTxs = mutableListOf<String>()
                val onCommittedTxs = mutableListOf<String>()

                val realHooks = outbox.makeCloudDeletionTransactionHooks(binding) { ctx, stillMatches ->
                    assertTrue(stillMatches)
                    onCommittedTxs.add(ctx.transactionId)
                }
                val spyHooks = CloudDeletionTransactionHooks(
                    begin = { s -> realHooks.begin(s) },
                    prepare = { ctx ->
                        prepareTxs.add(ctx.transactionId)
                        realHooks.prepare(ctx)
                    },
                    commit = { ctx ->
                        commitTxs.add(ctx.transactionId)
                        realHooks.commit(ctx)
                    },
                    rollback = { ctx ->
                        rollbackTxs.add(ctx.transactionId)
                        realHooks.rollback(ctx)
                    },
                    releaseActive = { ctx ->
                        releaseActiveTxs.add(ctx.transactionId)
                        realHooks.releaseActive?.invoke(ctx)
                    }
                )
                coord.setCloudDeletionTransactionHooks(spyHooks)

                store.save(trip, bypassMinimumDistance = true, notifySyncHooks = false)
                TripFolderSyncEngine.pushTrip(trip, backendA)

                fun invokeDelete(): Boolean = if (useWholeTripDiscard) {
                    coord.discardDraftSync(sid, forceDiscardWholeTrip = true).isSuccess
                } else {
                    coord.deleteFormalTripSync(sid).isSuccess
                }

                // Attempt 1: Step 3 EIO
                fs.failRemoveItem = { file ->
                    if (file.name.startsWith("trip_")) IOException("EIO: attempt 1") else null
                }
                assertFalse(invokeDelete())
                assertEquals(1, prepareTxs.size)
                val origTx = prepareTxs.first()

                // Attempt 2: Step 2 ENOSPC (same-scope retry -> MUST call releaseActive(origTx), NEVER rollback!)
                fs.failRemoveItem = null
                fs.failWriteAtomic = { file ->
                    if (file.parentFile?.name == "Deleted") IOException("ENOSPC: attempt 2") else null
                }
                assertFalse(invokeDelete())

                // Attempt 3: Step 3 EIO again
                fs.failWriteAtomic = null
                fs.failRemoveItem = { file ->
                    if (file.name.startsWith("trip_")) IOException("EIO: attempt 3") else null
                }
                assertFalse(invokeDelete())

                // Attempt 4: Success
                fs.failRemoveItem = null
                assertTrue(invokeDelete())

                // Verify exact hook counts & transactionId consistency
                assertEquals("Expected 4 prepares across 4 attempts", 4, prepareTxs.size)
                assertEquals("Expected 3 releaseActive calls (attempts 1, 2, 3)", 3, releaseActiveTxs.size)
                assertEquals("Expected 1 commit call (attempt 4)", 1, commitTxs.size)
                assertEquals("Expected 1 onCommitted callback", 1, onCommittedTxs.size)
                assertEquals("Expected 0 rollbacks for same-scope retries after Step 2 committed", 0, rollbackTxs.size)

                assertTrue("All prepare calls must reuse origTx", prepareTxs.all { it == origTx })
                assertTrue("All releaseActive calls must reuse origTx", releaseActiveTxs.all { it == origTx })
                assertEquals("commit must use origTx", listOf(origTx), commitTxs)
                assertEquals("onCommitted must use origTx", listOf(origTx), onCommittedTxs)

                // Verify on-disk outbox entry is COMMITTED with origTx
                val entriesOutcome = outbox.readPendingDeletionEntriesOutcome(scopeA)
                assertTrue(entriesOutcome is TripOutboxReadOutcome.Loaded)
                val entry = (entriesOutcome as TripOutboxReadOutcome.Loaded).value[sid]
                assertNotNull("Expected COMMITTED pending deletion entry on disk", entry)
                assertEquals(PendingDeletionState.COMMITTED, entry!!.state)
                assertEquals("On-disk COMMITTED record must preserve origTx", origTx, entry.transactionId)
            } finally {
                localDir.deleteRecursively()
                folderA.deleteRecursively()
            }
        }

        // Subcase 2: Fresh Step 2 ENOSPC -> rollback receives exact same transactionId as prepare
        run {
            val localDir = makeTempDir("R7_01_06_Sub2")
            val folderA = makeTempDir("R7_01_06_Sub2_FolderA")
            try {
                val sid = "r7-01-06-fresh-step2-fail"
                val trip = makeTrip(id = sid)
                val backendA = FileSyncFolderBackend(folderA)
                val scopeA = TripSyncOutboxStore.scopeIdFor(backendA.scopeKey)

                val fs = FaultingFileSystem()
                val store = TripRecorderStore(localDir, underlyingFileSystem = fs)
                val outbox = TripSyncOutboxStore(localDir, fs)
                val binding = TripCloudBindingState(initialScopeId = scopeA)
                val coord = TripDraftCoordinator(CustomRideSessionHub(), store)

                val prepareTxs = mutableListOf<String>()
                val rollbackTxs = mutableListOf<String>()
                val releaseActiveTxs = mutableListOf<String>()
                val realHooks = outbox.makeCloudDeletionTransactionHooks(binding)
                coord.setCloudDeletionTransactionHooks(
                    CloudDeletionTransactionHooks(
                        begin = { s -> realHooks.begin(s) },
                        prepare = { ctx ->
                            prepareTxs.add(ctx.transactionId)
                            realHooks.prepare(ctx)
                        },
                        commit = { ctx -> realHooks.commit(ctx) },
                        rollback = { ctx ->
                            rollbackTxs.add(ctx.transactionId)
                            realHooks.rollback(ctx)
                        },
                        releaseActive = { ctx ->
                            releaseActiveTxs.add(ctx.transactionId)
                            realHooks.releaseActive?.invoke(ctx)
                        }
                    )
                )

                store.save(trip, bypassMinimumDistance = true, notifySyncHooks = false)
                fs.failWriteAtomic = { file ->
                    if (file.parentFile?.name == "Deleted") IOException("ENOSPC: fresh Step 2") else null
                }
                val res2 = coord.deleteFormalTripSync(sid)
                assertTrue("Expected failure on fresh Step 2 ENOSPC", res2.isFailure)
                assertEquals("Expected 1 prepare before Step 2 ENOSPC; err=${res2.exceptionOrNull()}", 1, prepareTxs.size)
                assertEquals("Rollback must match prepare txId", prepareTxs, rollbackTxs)
                assertEquals("Fresh Step 2 ENOSPC must not call releaseActive", 0, releaseActiveTxs.size)
                assertFalse(pendingDeletionFileFor(outbox, sid, scopeA).exists())
            } finally {
                localDir.deleteRecursively()
                folderA.deleteRecursively()
            }
        }

        // Subcase 3: Cross-scope retry spy confirms ZERO hook calls targeting scopeB
        run {
            val localDir = makeTempDir("R7_01_06_Sub3")
            val folderA = makeTempDir("R7_01_06_Sub3_FolderA")
            val folderB = makeTempDir("R7_01_06_Sub3_FolderB")
            try {
                val sid = "r7-01-06-cross-scope-spy"
                val trip = makeTrip(id = sid)
                val backendA = FileSyncFolderBackend(folderA)
                val backendB = FileSyncFolderBackend(folderB)
                val scopeA = TripSyncOutboxStore.scopeIdFor(backendA.scopeKey)
                val scopeB = TripSyncOutboxStore.scopeIdFor(backendB.scopeKey)

                val fs = FaultingFileSystem()
                val store = TripRecorderStore(localDir, underlyingFileSystem = fs)
                val outbox = TripSyncOutboxStore(localDir, fs)
                val binding = TripCloudBindingState(initialScopeId = scopeA)
                val coord = TripDraftCoordinator(CustomRideSessionHub(), store)

                val scopeBHookEvents = mutableListOf<String>()
                val realHooks = outbox.makeCloudDeletionTransactionHooks(binding)
                coord.setCloudDeletionTransactionHooks(
                    CloudDeletionTransactionHooks(
                        begin = { s -> realHooks.begin(s) },
                        prepare = { ctx ->
                            if (ctx.scopeId == scopeB) scopeBHookEvents.add("prepare:${ctx.transactionId}")
                            realHooks.prepare(ctx)
                        },
                        commit = { ctx ->
                            if (ctx.scopeId == scopeB) scopeBHookEvents.add("commit:${ctx.transactionId}")
                            realHooks.commit(ctx)
                        },
                        rollback = { ctx ->
                            if (ctx.scopeId == scopeB) scopeBHookEvents.add("rollback:${ctx.transactionId}")
                            realHooks.rollback(ctx)
                        },
                        releaseActive = { ctx ->
                            if (ctx.scopeId == scopeB) scopeBHookEvents.add("releaseActive:${ctx.transactionId}")
                            realHooks.releaseActive?.invoke(ctx)
                        }
                    )
                )

                store.save(trip, bypassMinimumDistance = true, notifySyncHooks = false)
                fs.failRemoveItem = { file ->
                    if (file.name.startsWith("trip_")) IOException("EIO: attempt 1 in A") else null
                }
                assertTrue(coord.deleteFormalTripSync(sid).isFailure)

                // Switch to B, retry once failing and once succeeding -> ZERO hook calls targeting scopeB!
                binding.update(newScopeId = scopeB)
                assertTrue(coord.deleteFormalTripSync(sid).isFailure)
                fs.failRemoveItem = null
                assertTrue(coord.deleteFormalTripSync(sid).isSuccess)

                assertTrue(
                    "R7-01: Cross-scope retry MUST emit ZERO hook calls targeting scopeB, got: $scopeBHookEvents",
                    scopeBHookEvents.isEmpty()
                )
            } finally {
                localDir.deleteRecursively()
                folderA.deleteRecursively()
                folderB.deleteRecursively()
            }
        }
    }
}

// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

/**
 * Codex Rev 8 Phase 2 (Android) Regression Tests — Batch 1 (Red-Light Suite).
 *
 * Aligns 1:1 with Swift Phase 1.4 (`Tests/NinebotDashCoreTests/CodexRev8RegressionTests.swift`)
 * plus Codex-mandated Android P0/P1 regressions (`testR8_32`, `testR8_33`).
 *
 * Zero `Thread.sleep` calls: all fault injection and concurrent interleavings are driven
 * deterministically via [InterceptingTripFileSystem].
 */
class CodexRev8RegressionTest {

    // =========================================================================
    // Deterministic Fault-Injecting FileSystem & Test Helpers (Zero Thread.sleep)
    // =========================================================================

    private class InterceptingTripFileSystem(
        private val delegate: TripFileSystem = DefaultTripFileSystem()
    ) : TripFileSystem {
        @Volatile var failReadData: ((File) -> Throwable?)? = null
        @Volatile var failWriteAtomic: ((File) -> Throwable?)? = null
        @Volatile var failRemoveItem: ((File) -> Throwable?)? = null
        @Volatile var onAfterReadData: ((File, ByteArray) -> Unit)? = null
        @Volatile var onAfterProbeExistence: ((File, FileExistenceOutcome) -> Unit)? = null
        @Volatile var onBeforeWriteAtomic: ((File, ByteArray) -> Unit)? = null

        override fun createDirectory(dir: File, fileProtection: Boolean) {
            delegate.createDirectory(dir, fileProtection)
        }

        override fun writeAtomic(data: ByteArray, to: File, fileProtection: Boolean) {
            onBeforeWriteAtomic?.invoke(to, data)
            failWriteAtomic?.invoke(to)?.let { throw it }
            delegate.writeAtomic(data, to, fileProtection)
        }

        override fun appendAndSync(data: ByteArray, to: File, fileProtection: Boolean) {
            delegate.appendAndSync(data, to, fileProtection)
        }

        override fun truncateFile(file: File, toLength: Long) {
            delegate.truncateFile(file, toLength)
        }

        override fun readData(from: File): ByteArray {
            failReadData?.invoke(from)?.let { throw it }
            val bytes = delegate.readData(from)
            onAfterReadData?.invoke(from, bytes)
            return bytes
        }

        override fun contentsOfDirectory(dir: File): List<File> {
            return delegate.contentsOfDirectory(dir)
        }

        override fun probeFileExistence(file: File): FileExistenceOutcome {
            val outcome = delegate.probeFileExistence(file)
            onAfterProbeExistence?.invoke(file, outcome)
            return outcome
        }

        override fun removeItem(file: File) {
            failRemoveItem?.invoke(file)?.let { throw it }
            delegate.removeItem(file)
        }

        override fun moveItem(from: File, to: File) {
            delegate.moveItem(from, to)
        }
    }

    private class InterceptingSyncFolderBackend(
        private val delegate: SyncFolderBackend
    ) : SyncFolderBackend {
        @Volatile var onDeleteFile: ((String) -> Unit)? = null

        override val scopeKey: String
            get() = delegate.scopeKey

        override fun ensureRoot() = delegate.ensureRoot()

        override fun recoverInterruptedWrites() = delegate.recoverInterruptedWrites()

        override fun listJsonFiles(): List<SyncFolderEntry> = delegate.listJsonFiles()

        override fun listTombstoneSessionIds(): Set<String> = delegate.listTombstoneSessionIds()

        override fun hasTombstone(sessionId: String): Boolean = delegate.hasTombstone(sessionId)

        override fun writeTombstone(sessionId: String, payload: ByteArray) = delegate.writeTombstone(sessionId, payload)

        override fun readFile(entry: SyncFolderEntry): ByteArray = delegate.readFile(entry)

        override fun readTripFileIfPresent(fileName: String): ByteArray? = delegate.readTripFileIfPresent(fileName)

        override fun writeTripFile(fileName: String, data: ByteArray) = delegate.writeTripFile(fileName, data)

        override fun deleteFile(entry: SyncFolderEntry) {
            onDeleteFile?.invoke(entry.name)
            delegate.deleteFile(entry)
        }

        override fun deleteTripFileByName(fileName: String) {
            onDeleteFile?.invoke(fileName)
            delegate.deleteTripFileByName(fileName)
        }
    }

    private fun makeTempDir(prefix: String): File =
        Files.createTempDirectory("NinebotDash_${prefix}_").toFile()

    private fun makeTrip(
        id: String,
        startedAtSec: Double = 1_767_000_000.0,
        note: String = "rev8-trip",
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

    private fun legacyPendingDeletionFileFor(outbox: TripSyncOutboxStore, sessionId: String, scopeId: String): File =
        File(outbox.pendingDeletionsDir(scopeId), "${TripFolderSyncEngine.sanitizeSessionId(sessionId)}.${TripFolderSyncEngine.TOMBSTONE_EXT}")

    private fun confirmedDeletionFileFor(outbox: TripSyncOutboxStore, sessionId: String, scopeId: String): File =
        File(outbox.confirmedDeletionsDir(scopeId), "${TripFolderSyncEngine.sanitizeSessionId(sessionId)}.${TripFolderSyncEngine.TOMBSTONE_EXT}")

    private fun pendingSaveFileFor(outbox: TripSyncOutboxStore, sessionId: String, scopeId: String): File =
        File(outbox.pendingSavesDir(scopeId), "${TripFolderSyncEngine.sanitizeSessionId(sessionId)}.${TripSyncOutboxStore.PENDING_SAVE_EXT}")

    private fun localDeletionMarkerFile(localDir: File, sessionId: String): File =
        File(TripFolderSyncEngine.deletedDir(localDir), "${TripFolderSyncEngine.sanitizeSessionId(sessionId)}.${TripFolderSyncEngine.TOMBSTONE_EXT}")

    private fun writeLocalDeletionMarker(
        localDir: File,
        sessionId: String,
        nowSec: Double = 1_767_000_200.0,
        scopeId: String? = null,
        transactionId: String? = null
    ) {
        val dir = TripFolderSyncEngine.deletedDir(localDir)
        dir.mkdirs()
        val payload = if (!scopeId.isNullOrBlank() && !transactionId.isNullOrBlank()) {
            val safeId = TripFolderSyncEngine.sanitizeSessionId(sessionId)
            val escapedScope = TripJsonCodec.escapeJsonString(scopeId)
            val escapedTx = TripJsonCodec.escapeJsonString(transactionId)
            String.format(
                java.util.Locale.US,
                "{\"sessionId\":\"%s\",\"deletedAt\":%.4f,\"scopeId\":\"%s\",\"transactionId\":\"%s\",\"stage\":\"local_delete_intent\"}\n",
                safeId,
                nowSec,
                escapedScope,
                escapedTx
            ).toByteArray(Charsets.UTF_8)
        } else {
            TripFolderSyncEngine.tombstonePayload(sessionId, nowSec)
        }
        localDeletionMarkerFile(localDir, sessionId).writeBytes(payload)
    }

    private fun readLoadedEntry(outbox: TripSyncOutboxStore, scopeId: String, sessionId: String): PendingDeletionEntry? {
        val outcome = outbox.readPendingDeletionEntriesOutcome(scopeId)
        assertTrue("Expected Loaded outcome, got $outcome", outcome is TripOutboxReadOutcome.Loaded)
        return (outcome as TripOutboxReadOutcome.Loaded).value[sessionId]
    }

    // =========================================================================
    // 01. Stale Commit After Superseded By tx2 Must Not Overwrite tx2
    // =========================================================================

    @Test
    fun testR8_01_staleCommitAfterSupersededByTx2_doesNotOverwriteTx2() {
        val dir = makeTempDir("R8_01")
        try {
            val outbox = TripSyncOutboxStore(dir)
            val scope = "scope-r8-01"
            val sid = "trip-r8-01"

            assertTrue(outbox.preparePendingDeletion(sid, scope, nowSec = 1000.0, transactionId = "tx-1"))
            assertTrue(outbox.preparePendingDeletion(sid, scope, nowSec = 1001.0, transactionId = "tx-2"))

            // Stale commit for tx-1 MUST NOT overwrite tx-2's PREPARING record
            assertFalse("R8-01: stale commit(tx-1) must return false", outbox.commitPendingDeletion(sid, scope, nowSec = 1002.0, transactionId = "tx-1"))

            val entry = readLoadedEntry(outbox, scope, sid)
            assertNotNull("R8-01: tx-2 pending deletion must still exist", entry)
            assertEquals("R8-01: stale commit(tx-1) must not flip tx-2 to COMMITTED", PendingDeletionState.PREPARING, entry!!.state)
            assertEquals("R8-01: disk transactionId must remain tx-2", "tx-2", entry.transactionId)
        } finally {
            dir.deleteRecursively()
        }
    }

    // =========================================================================
    // 02. Stale Commit Preserves tx2 Active Lease
    // =========================================================================

    @Test
    fun testR8_02_staleCommitPreservesTx2ActiveLease() {
        val dir = makeTempDir("R8_02")
        try {
            val localStore = TripRecorderStore(dir)
            val outbox = TripSyncOutboxStore(dir)
            val scope = "scope-r8-02"
            val sid = "trip-r8-02"

            localStore.save(makeTrip(id = sid), bypassMinimumDistance = true, notifySyncHooks = false)
            assertTrue(outbox.preparePendingDeletion(sid, scope, nowSec = 1000.0, transactionId = "tx-1"))
            assertTrue(outbox.preparePendingDeletion(sid, scope, nowSec = 1001.0, transactionId = "tx-2"))

            // Stale commit(tx-1) must leave tx-2's active lease completely intact
            assertFalse("R8-02: stale commit(tx-1) must return false", outbox.commitPendingDeletion(sid, scope, nowSec = 1002.0, transactionId = "tx-1"))

            assertTrue("R8-02: tx-2 active lease must remain active", outbox.isActivePreparedTransaction(sid, scope, "tx-2"))
            assertFalse("R8-02: superseded tx-1 must no longer be active", outbox.isActivePreparedTransaction(sid, scope, "tx-1"))

            // Reconcile must skip active tx-2 (must neither promote nor rollback)
            val rec = outbox.reconcilePreparedDeletions(scope, localStore, nowSec = 1003.0)
            assertTrue(rec is TripOutboxReadOutcome.Loaded)
            assertFalse("R8-02: reconcile must skip active tx-2", sid in (rec as TripOutboxReadOutcome.Loaded).value)

            val entry = readLoadedEntry(outbox, scope, sid)
            assertNotNull("R8-02: tx-2 pending file must survive reconcile", entry)
            assertEquals(PendingDeletionState.PREPARING, entry!!.state)
            assertEquals("tx-2", entry.transactionId)
        } finally {
            dir.deleteRecursively()
        }
    }

    // =========================================================================
    // 03. Stale Commit Preserves SyncPendingSaves
    // =========================================================================

    @Test
    fun testR8_03_staleCommitPreservesSyncPendingSaves() {
        val dir = makeTempDir("R8_03")
        try {
            val outbox = TripSyncOutboxStore(dir)
            val scope = "scope-r8-03"
            val sid = "trip-r8-03"

            assertTrue(outbox.preparePendingDeletion(sid, scope, nowSec = 1000.0, transactionId = "tx-1"))
            assertTrue(outbox.preparePendingDeletion(sid, scope, nowSec = 1001.0, transactionId = "tx-2"))
            outbox.recordPendingSave(sid, scope, nowSec = 1002.0)

            val saveFile = pendingSaveFileFor(outbox, sid, scope)
            assertTrue(saveFile.exists())
            val expectedSaveBytes = saveFile.readBytes()

            assertFalse("R8-03: stale commit(tx-1) must return false", outbox.commitPendingDeletion(sid, scope, nowSec = 1003.0, transactionId = "tx-1"))

            assertTrue("R8-03: stale commit(tx-1) must NOT delete SyncPendingSaves", saveFile.exists())
            assertArrayEquals("R8-03: SyncPendingSaves bytes must remain untouched", expectedSaveBytes, saveFile.readBytes())
        } finally {
            dir.deleteRecursively()
        }
    }

    // =========================================================================
    // 04. Reconcile TOCTOU: Transaction Replaced After Marker Read Preserves tx2 & Saves
    // =========================================================================

    @Test
    fun testR8_04_reconcileTOCTOU_transactionReplacedAfterMarkerRead_preservesTx2AndSaves() {
        val dir = makeTempDir("R8_04")
        try {
            val fs = InterceptingTripFileSystem()
            val localStore = TripRecorderStore(dir, underlyingFileSystem = fs)
            val outbox = TripSyncOutboxStore(dir, fs)
            val scope = "scope-r8-04"
            val sid = "trip-r8-04"

            // Seed interrupted PREPARING(tx-1) with no active lease + local deletion marker
            assertTrue(outbox.preparePendingDeletion(sid, scope, nowSec = 1000.0, transactionId = "tx-1"))
            outbox.releaseActivePreparedTransaction(sid, scope, "tx-1")
            writeLocalDeletionMarker(dir, sid, nowSec = 1001.0, scopeId = scope, transactionId = "tx-1")

            val markerFile = localDeletionMarkerFile(dir, sid)
            val injected = AtomicBoolean(false)
            val saveBytesHolder = arrayOfNulls<ByteArray>(1)

            // Deterministically replace tx-1 with active tx-2 + new pendingSave right after reconcile reads marker
            // (matches Swift testR8_04 L259-261: clear marker so R6-02a permits tx-2 to supersede tx-1)
            fs.onAfterReadData = { file, _ ->
                if (file.canonicalPath == markerFile.canonicalPath && injected.compareAndSet(false, true)) {
                    assertTrue("R8-04: marker must be cleared before tx-2 supersedes tx-1", markerFile.delete())
                    assertTrue("R8-04: tx-2 must supersede tx-1", outbox.preparePendingDeletion(sid, scope, nowSec = 1002.0, transactionId = "tx-2"))
                    outbox.recordPendingSave(sid, scope, nowSec = 1003.0)
                    saveBytesHolder[0] = pendingSaveFileFor(outbox, sid, scope).readBytes()
                }
            }

            val rec = outbox.reconcilePreparedDeletions(scope, localStore, nowSec = 1004.0)
            fs.onAfterReadData = null

            assertTrue("R8-04: hook must have fired", injected.get())
            assertTrue("R8-04: reconcile must return Loaded", rec is TripOutboxReadOutcome.Loaded)
            assertFalse("R8-04: reconcile must NOT report replaced tx-2 as committed", sid in (rec as TripOutboxReadOutcome.Loaded).value)

            val entry = readLoadedEntry(outbox, scope, sid)
            assertNotNull(entry)
            assertEquals("R8-04: tx-2 must remain PREPARING", PendingDeletionState.PREPARING, entry!!.state)
            assertEquals("R8-04: disk transactionId must remain tx-2", "tx-2", entry.transactionId)
            assertTrue("R8-04: tx-2 lease must remain active", outbox.isActivePreparedTransaction(sid, scope, "tx-2"))

            val saveFile = pendingSaveFileFor(outbox, sid, scope)
            assertTrue("R8-04: pendingSave queued with tx-2 must be preserved", saveFile.exists())
            assertArrayEquals(saveBytesHolder[0], saveFile.readBytes())
        } finally {
            dir.deleteRecursively()
        }
    }

    // =========================================================================
    // 05. Reconcile TOCTOU: Same Transaction Reacquires Active Lease After Marker Read
    // =========================================================================

    @Test
    fun testR8_05_reconcileTOCTOU_sameTransactionReacquiresActiveLeaseAfterMarkerRead_skipsPromotion() {
        val dir = makeTempDir("R8_05")
        try {
            val fs = InterceptingTripFileSystem()
            val localStore = TripRecorderStore(dir, underlyingFileSystem = fs)
            val outbox = TripSyncOutboxStore(dir, fs)
            val scope = "scope-r8-05"
            val sid = "trip-r8-05"

            assertTrue(outbox.preparePendingDeletion(sid, scope, nowSec = 1000.0, transactionId = "tx-1"))
            outbox.releaseActivePreparedTransaction(sid, scope, "tx-1")
            writeLocalDeletionMarker(dir, sid, nowSec = 1001.0, scopeId = scope, transactionId = "tx-1")

            val markerFile = localDeletionMarkerFile(dir, sid)
            val reacquired = AtomicBoolean(false)

            fs.onAfterReadData = { file, _ ->
                if (file.canonicalPath == markerFile.canonicalPath && reacquired.compareAndSet(false, true)) {
                    // Same tx-1 reacquires active lease before promote executes
                    outbox.preparePendingDeletion(sid, scope, nowSec = 1002.0, transactionId = "tx-1")
                }
            }

            val rec = outbox.reconcilePreparedDeletions(scope, localStore, nowSec = 1003.0)
            fs.onAfterReadData = null

            assertTrue("R8-05: hook must have fired", reacquired.get())
            assertTrue(rec is TripOutboxReadOutcome.Loaded)
            assertFalse("R8-05: reconcile must skip promotion once tx-1 reacquires lease", sid in (rec as TripOutboxReadOutcome.Loaded).value)

            val entry = readLoadedEntry(outbox, scope, sid)
            assertNotNull(entry)
            assertEquals("R8-05: disk state must stay PREPARING", PendingDeletionState.PREPARING, entry!!.state)
            assertEquals("tx-1", entry.transactionId)
            assertTrue("R8-05: reacquired tx-1 lease must stay active", outbox.isActivePreparedTransaction(sid, scope, "tx-1"))
        } finally {
            dir.deleteRecursively()
        }
    }

    // =========================================================================
    // 06. Nil TransactionId Conflicts With Active Prepared Transaction
    // =========================================================================

    @Test
    fun testR8_06_nilTransactionId_conflictsWithActivePreparedTransaction() {
        val dir = makeTempDir("R8_06")
        try {
            val outbox = TripSyncOutboxStore(dir)
            val scope = "scope-r8-06"
            val sid = "trip-r8-06"

            assertTrue(outbox.preparePendingDeletion(sid, scope, nowSec = 1000.0, transactionId = "tx-active"))

            // Unattributed prepare(null) and recordPendingDeletion must NOT overwrite active attributed tx
            assertFalse("R8-06: prepare(null) must return false against active attributed tx", outbox.preparePendingDeletion(sid, scope, nowSec = 1001.0, transactionId = null))
            assertFalse("R8-06: recordPendingDeletion must return false against active attributed tx", outbox.recordPendingDeletion(sid, scope, nowSec = 1002.0))

            val entry = readLoadedEntry(outbox, scope, sid)
            assertNotNull("R8-06: active prepared entry must remain", entry)
            assertEquals("R8-06: state must stay PREPARING", PendingDeletionState.PREPARING, entry!!.state)
            assertEquals("R8-06: transactionId must stay tx-active", "tx-active", entry.transactionId)
            assertTrue("R8-06: tx-active lease must remain intact", outbox.isActivePreparedTransaction(sid, scope, "tx-active"))
        } finally {
            dir.deleteRecursively()
        }
    }

    // =========================================================================
    // 07. Same TransactionId Duplicate Register And Release Ref-Counted
    // =========================================================================

    @Test
    fun testR8_07_sameTransactionId_duplicateRegisterAndRelease_refCounted() {
        val dir = makeTempDir("R8_07")
        try {
            val outbox = TripSyncOutboxStore(dir)
            val scope = "scope-r8-07"
            val sid = "trip-r8-07"

            outbox.preparePendingDeletion(sid, scope, nowSec = 1000.0, transactionId = "tx-shared")
            outbox.preparePendingDeletion(sid, scope, nowSec = 1001.0, transactionId = "tx-shared")

            // First release must decrement ref-count from 2 -> 1 (still active!)
            outbox.releaseActivePreparedTransaction(sid, scope, "tx-shared")
            assertTrue("R8-07: lease must stay active after first of two releases", outbox.isActivePreparedTransaction(sid, scope, "tx-shared"))

            // Second release decrements 1 -> 0 (now inactive)
            outbox.releaseActivePreparedTransaction(sid, scope, "tx-shared")
            assertFalse("R8-07: lease must be inactive after second release", outbox.isActivePreparedTransaction(sid, scope, "tx-shared"))
        } finally {
            dir.deleteRecursively()
        }
    }

    // =========================================================================
    // 08. Disk Read Failure & Corrupted Data Fail-Closed + Coordinator CAS Propagation
    // =========================================================================

    @Test
    fun testR8_08_diskReadFailureAndCorruptedData_failClosed_andCoordinatorCASPropagation() {
        val dir = makeTempDir("R8_08")
        try {
            val fs = InterceptingTripFileSystem()
            val outbox = TripSyncOutboxStore(dir, fs)
            val scope = "scope-r8-08"
            val sid = "trip-r8-08"

            // --- Part A: Disk read EIO on commit & rollback must fail-closed (throw) ---
            outbox.preparePendingDeletion(sid, scope, nowSec = 1000.0, transactionId = "tx-1")
            val pendingFile = pendingDeletionFileFor(outbox, sid, scope)
            val originalBytes = pendingFile.readBytes()

            fs.failReadData = { file ->
                if (file.canonicalPath == pendingFile.canonicalPath) IOException("EIO: simulated read failure") else null
            }

            var commitThrew = false
            try {
                outbox.commitPendingDeletion(sid, scope, nowSec = 1001.0, transactionId = "tx-1")
            } catch (_: Throwable) {
                commitThrew = true
            }
            assertTrue("R8-08(A): commitPendingDeletion must fail-closed on disk read EIO", commitThrew)

            var rollbackThrew = false
            try {
                outbox.rollbackPendingDeletion(sid, scope, transactionId = "tx-1")
            } catch (_: Throwable) {
                rollbackThrew = true
            }
            assertTrue("R8-08(A): rollbackPendingDeletion must fail-closed on disk read EIO", rollbackThrew)
            fs.failReadData = null
            assertArrayEquals("R8-08(A): .pending file must remain unmodified after read EIO", originalBytes, pendingFile.readBytes())

            // --- Part B: Corrupted JSON on disk must fail-closed on commit & rollback ---
            val corruptBytes = "{corrupted-json".toByteArray(Charsets.UTF_8)
            pendingFile.writeBytes(corruptBytes)

            var corruptCommitThrew = false
            try {
                outbox.commitPendingDeletion(sid, scope, nowSec = 1002.0, transactionId = "tx-1")
            } catch (_: Throwable) {
                corruptCommitThrew = true
            }
            assertTrue("R8-08(B): commitPendingDeletion must fail-closed on corrupted .pending", corruptCommitThrew)

            var corruptRollbackThrew = false
            try {
                outbox.rollbackPendingDeletion(sid, scope, transactionId = "tx-1")
            } catch (_: Throwable) {
                corruptRollbackThrew = true
            }
            assertTrue("R8-08(B): rollbackPendingDeletion must fail-closed on corrupted .pending", corruptRollbackThrew)
            assertTrue("R8-08(B): corrupted .pending file must NOT be deleted on fail-closed", pendingFile.exists())
            assertArrayEquals(corruptBytes, pendingFile.readBytes())

            // --- Part C: Coordinator CAS failure propagation when superseded before Step 3.5 commit ---
            val dirC = makeTempDir("R8_08_Coord")
            try {
                val fsC = InterceptingTripFileSystem()
                val localStore = TripRecorderStore(dirC, underlyingFileSystem = fsC)
                val outboxC = TripSyncOutboxStore(dirC, fsC)
                val binding = TripCloudBindingState(initialScopeId = scope)
                val coordinator = TripDraftCoordinator(CustomRideSessionHub(), localStore)
                val onCommittedCount = AtomicInteger(0)
                coordinator.setCloudDeletionTransactionHooks(
                    outboxC.makeCloudDeletionTransactionHooks(binding) { _, _ ->
                        onCommittedCount.incrementAndGet()
                    }
                )

                val sidC = "trip-r8-08-coord"
                localStore.save(makeTrip(id = sidC), bypassMinimumDistance = true, notifySyncHooks = false)

                val superseded = AtomicBoolean(false)
                val markerFileC = localDeletionMarkerFile(dirC, sidC)
                fsC.onBeforeWriteAtomic = { file, _ ->
                    // Right when Step 2 writes Deleted/<sid>.deleted, supersede Step 1.5's tx with tx-concurrent
                    if (file.canonicalPath == markerFileC.canonicalPath && superseded.compareAndSet(false, true)) {
                        outboxC.preparePendingDeletion(sidC, scope, nowSec = 2000.0, transactionId = "tx-concurrent")
                    }
                }

                val deleteResult = coordinator.deleteFormalTripSync(sidC)
                fsC.onBeforeWriteAtomic = null

                assertTrue("R8-08(C): supersede hook must have fired", superseded.get())
                val outcomeC = deleteResult.getOrNull()
                assertTrue(
                    "R8-08(C): Coordinator must propagate CAS failure on Step 3.5 commit (either Result.failure or auxiliaryCleanupError)",
                    deleteResult.isFailure || (outcomeC?.auxiliaryCleanupError != null && outcomeC.tombstonePersisted)
                )
                assertTrue("R8-08(C): CAS rejection must preserve Deleted/<sid>.deleted marker", markerFileC.exists())
                assertEquals("R8-08(C): onCommitted must NOT fire when CAS rejected", 0, onCommittedCount.get())

                val entryC = readLoadedEntry(outboxC, scope, sidC)
                assertNotNull(entryC)
                assertEquals("R8-08(C): tx-concurrent must stay PREPARING", PendingDeletionState.PREPARING, entryC!!.state)
                assertEquals("tx-concurrent", entryC.transactionId)
            } finally {
                dirC.deleteRecursively()
            }
        } finally {
            dir.deleteRecursively()
        }
    }

    // =========================================================================
    // 09. Normal Commit And Duplicate Commit Idempotency (Zero Side Effects)
    // =========================================================================

    @Test
    fun testR8_09_normalCommitAndDuplicateCommitIdempotency() {
        val dir = makeTempDir("R8_09")
        try {
            val outbox = TripSyncOutboxStore(dir)
            val scope = "scope-r8-09"
            val sid = "trip-r8-09"

            assertTrue(outbox.preparePendingDeletion(sid, scope, nowSec = 1000.0, transactionId = "tx-1"))
            outbox.recordPendingSave(sid, scope, nowSec = 1000.5)
            val saveFile = pendingSaveFileFor(outbox, sid, scope)
            assertTrue(saveFile.exists())

            // First commit upgrades PREPARING -> COMMITTED and clears stale pendingSave
            assertTrue("R8-09: first commit must return true", outbox.commitPendingDeletion(sid, scope, nowSec = 1001.0, transactionId = "tx-1"))
            val entry1 = readLoadedEntry(outbox, scope, sid)
            assertNotNull(entry1)
            assertEquals(PendingDeletionState.COMMITTED, entry1!!.state)
            assertEquals("tx-1", entry1.transactionId)
            assertFalse("R8-09: first commit must remove prior pendingSave", saveFile.exists())

            // Queue a NEW pendingSave after commit; duplicate commit(tx-1) must be idempotent with zero side effects
            outbox.recordPendingSave(sid, scope, nowSec = 1002.0)
            assertTrue(saveFile.exists())
            val newSaveBytes = saveFile.readBytes()

            assertTrue("R8-09: duplicate commit must return true idempotently", outbox.commitPendingDeletion(sid, scope, nowSec = 1003.0, transactionId = "tx-1"))

            assertTrue("R8-09: duplicate commit must NOT delete post-commit pendingSave", saveFile.exists())
            assertArrayEquals("R8-09: post-commit pendingSave bytes must stay intact", newSaveBytes, saveFile.readBytes())
            val entry2 = readLoadedEntry(outbox, scope, sid)
            assertEquals(PendingDeletionState.COMMITTED, entry2!!.state)
            assertEquals("tx-1", entry2.transactionId)
        } finally {
            dir.deleteRecursively()
        }
    }

    // =========================================================================
    // 10. Normal Crash Recovery Promotion Upgrades PREPARING To COMMITTED
    // =========================================================================

    @Test
    fun testR8_10_normalCrashRecoveryPromotion_upgradesPreparingToCommitted() {
        val dir = makeTempDir("R8_10")
        try {
            val localStore = TripRecorderStore(dir)
            val outbox = TripSyncOutboxStore(dir)
            val scope = "scope-r8-10"
            val sid = "trip-r8-10"

            assertTrue(outbox.preparePendingDeletion(sid, scope, nowSec = 1000.0, transactionId = "tx-crash"))
            outbox.recordPendingSave(sid, scope, nowSec = 1000.5)
            outbox.releaseActivePreparedTransaction(sid, scope, "tx-crash")
            writeLocalDeletionMarker(dir, sid, nowSec = 1001.0, scopeId = scope, transactionId = "tx-crash")

            val rec = outbox.reconcilePreparedDeletions(scope, localStore, nowSec = 1002.0)
            assertTrue(rec is TripOutboxReadOutcome.Loaded)
            assertTrue("R8-10: crash recovery must promote PREPARING to committed set", sid in (rec as TripOutboxReadOutcome.Loaded).value)

            val entry = readLoadedEntry(outbox, scope, sid)
            assertNotNull(entry)
            assertEquals(PendingDeletionState.COMMITTED, entry!!.state)
            assertEquals("tx-crash", entry.transactionId)
            assertFalse("R8-10: promotion must clear stale pendingSave", pendingSaveFileFor(outbox, sid, scope).exists())
        } finally {
            dir.deleteRecursively()
        }
    }

    // =========================================================================
    // 11. Stale Rollback Safety Preserves tx2 And Lease
    // =========================================================================

    @Test
    fun testR8_11_staleRollbackSafety_preservesTx2AndLease() {
        val dir = makeTempDir("R8_11")
        try {
            val outbox = TripSyncOutboxStore(dir)
            val scope = "scope-r8-11"
            val sid = "trip-r8-11"

            assertTrue(outbox.preparePendingDeletion(sid, scope, nowSec = 1000.0, transactionId = "tx-1"))
            assertTrue(outbox.preparePendingDeletion(sid, scope, nowSec = 1001.0, transactionId = "tx-2"))

            assertFalse("R8-11: stale rollback(tx-1) must return false", outbox.rollbackPendingDeletion(sid, scope, transactionId = "tx-1"))

            val entry = readLoadedEntry(outbox, scope, sid)
            assertNotNull("R8-11: stale rollback(tx-1) must preserve tx-2 pending file", entry)
            assertEquals(PendingDeletionState.PREPARING, entry!!.state)
            assertEquals("tx-2", entry.transactionId)
            assertTrue("R8-11: tx-2 active lease must remain intact", outbox.isActivePreparedTransaction(sid, scope, "tx-2"))
        } finally {
            dir.deleteRecursively()
        }
    }

    // =========================================================================
    // 12. Different Scope And Session Isolation
    // =========================================================================

    @Test
    fun testR8_12_differentScopeAndSessionIsolation() {
        val dir = makeTempDir("R8_12")
        try {
            val outbox = TripSyncOutboxStore(dir)
            val scopeA = "scope-a"
            val scopeB = "scope-b"
            val sid1 = "trip-1"
            val sid2 = "trip-2"

            outbox.preparePendingDeletion(sid1, scopeA, nowSec = 1000.0, transactionId = "tx-shared")
            outbox.preparePendingDeletion(sid1, scopeB, nowSec = 1000.0, transactionId = "tx-shared")
            outbox.preparePendingDeletion(sid2, scopeA, nowSec = 1000.0, transactionId = "tx-shared")

            // Commit (scopeA, sid1) must not affect (scopeB, sid1) or (scopeA, sid2)
            outbox.commitPendingDeletion(sid1, scopeA, nowSec = 1001.0, transactionId = "tx-shared")
            assertEquals(PendingDeletionState.COMMITTED, readLoadedEntry(outbox, scopeA, sid1)!!.state)
            assertEquals(PendingDeletionState.PREPARING, readLoadedEntry(outbox, scopeB, sid1)!!.state)
            assertEquals(PendingDeletionState.PREPARING, readLoadedEntry(outbox, scopeA, sid2)!!.state)
            assertTrue(outbox.isActivePreparedTransaction(sid1, scopeB, "tx-shared"))
            assertTrue(outbox.isActivePreparedTransaction(sid2, scopeA, "tx-shared"))

            // clearScope(scopeA) must not affect scopeB
            outbox.clearScope(scopeA)
            assertNull(readLoadedEntry(outbox, scopeA, sid2))
            assertFalse("R8-12: clearScope(scopeA) must clear scopeA active lease", outbox.isActivePreparedTransaction(sid2, scopeA, "tx-shared"))
            assertEquals(PendingDeletionState.PREPARING, readLoadedEntry(outbox, scopeB, sid1)!!.state)
            assertTrue("R8-12: scopeB lease must remain untouched", outbox.isActivePreparedTransaction(sid1, scopeB, "tx-shared"))
        } finally {
            dir.deleteRecursively()
        }
    }

    // =========================================================================
    // 13. P1-01 Forward ABA: Stale NotFound Marker Must Not Rollback Committed Step 2
    // =========================================================================

    @Test
    fun testR8_13_p1_01_reconcileSameTxABA_staleNotFoundMarker_mustNotRollbackCommittedStep2() {
        val dir = makeTempDir("R8_13")
        try {
            val fs = InterceptingTripFileSystem()
            val localStore = TripRecorderStore(dir, underlyingFileSystem = fs)
            val outbox = TripSyncOutboxStore(dir, fs)
            val scope = "scope-r8-13"
            val sid = "trip-r8-13"

            // Local formal trip exists; PREPARING(tx-1) on disk with no active lease; NO Deleted marker yet
            localStore.save(makeTrip(id = sid), bypassMinimumDistance = true, notifySyncHooks = false)
            outbox.preparePendingDeletion(sid, scope, nowSec = 1000.0, transactionId = "tx-1")
            outbox.releaseActivePreparedTransaction(sid, scope, "tx-1")

            val markerFile = localDeletionMarkerFile(dir, sid)
            val abaTriggered = AtomicBoolean(false)

            // When reconcile observes marker NotFound, deterministically complete Step 2 + commit(tx-1)
            fs.onAfterProbeExistence = { file, outcome ->
                if (file.canonicalPath == markerFile.canonicalPath &&
                    outcome == FileExistenceOutcome.NotFound &&
                    abaTriggered.compareAndSet(false, true)
                ) {
                    writeLocalDeletionMarker(dir, sid, nowSec = 1001.0, scopeId = scope, transactionId = "tx-1")
                    assertTrue(outbox.commitPendingDeletion(sid, scope, nowSec = 1002.0, transactionId = "tx-1"))
                }
            }
            fs.onAfterReadData = { _, _ -> }

            // Also handle case where readLocalDeletionMarkerOutcome calls readData directly (ENOENT)
            val originalFailRead = fs.failReadData
            fs.failReadData = { file ->
                if (file.canonicalPath == markerFile.canonicalPath &&
                    !file.exists() &&
                    abaTriggered.compareAndSet(false, true)
                ) {
                    // Simulate that marker was NotFound to reconcile, then immediately after ENOENT
                    // another thread writes marker + commits tx-1.
                    // We trigger on formal trip probe right after ENOENT below.
                    abaTriggered.set(false)
                }
                originalFailRead?.invoke(file)
            }

            // Deterministic hook on reading the formal trip during reconcile's rollback branch:
            // At that moment reconcile already concluded marker == NotFound and is about to rollback tx-1.
            fs.onAfterReadData = { file, _ ->
                if (file.name.startsWith("trip_") && file.name.endsWith(".json") && abaTriggered.compareAndSet(false, true)) {
                    writeLocalDeletionMarker(dir, sid, nowSec = 1001.0, scopeId = scope, transactionId = "tx-1")
                    assertTrue(outbox.commitPendingDeletion(sid, scope, nowSec = 1002.0, transactionId = "tx-1"))
                }
            }

            val rec = outbox.reconcilePreparedDeletions(scope, localStore, nowSec = 1003.0)
            fs.onAfterReadData = null
            fs.onAfterProbeExistence = null
            fs.failReadData = null

            assertTrue("R8-13: Forward ABA hook must have fired", abaTriggered.get())
            assertTrue(rec is TripOutboxReadOutcome.Loaded)

            val entry = readLoadedEntry(outbox, scope, sid)
            assertNotNull("R8-13: committed tx-1 must NOT be rolled back by stale NotFound marker", entry)
            assertEquals("R8-13: state must remain COMMITTED", PendingDeletionState.COMMITTED, entry!!.state)
            assertEquals("tx-1", entry.transactionId)
        } finally {
            dir.deleteRecursively()
        }
    }

    // =========================================================================
    // 14. P1-01 Reverse ABA: Marker Removed Before Promote Must Not Promote
    // =========================================================================

    @Test
    fun testR8_14_p1_01_reconcileReverseABA_markerRemovedBeforePromote_mustNotPromote() {
        val dir = makeTempDir("R8_14")
        try {
            val fs = InterceptingTripFileSystem()
            val localStore = TripRecorderStore(dir, underlyingFileSystem = fs)
            val outbox = TripSyncOutboxStore(dir, fs)
            val scope = "scope-r8-14"
            val sid = "trip-r8-14"

            assertTrue(outbox.preparePendingDeletion(sid, scope, nowSec = 1000.0, transactionId = "tx-1"))
            outbox.releaseActivePreparedTransaction(sid, scope, "tx-1")
            writeLocalDeletionMarker(dir, sid, nowSec = 1001.0, scopeId = scope, transactionId = "tx-1")

            val markerFile = localDeletionMarkerFile(dir, sid)
            val removed = AtomicBoolean(false)

            // Right after reconcile reads the Deleted marker, remove it before promote acquires store lock
            fs.onAfterReadData = { file, _ ->
                if (file.canonicalPath == markerFile.canonicalPath && removed.compareAndSet(false, true)) {
                    assertTrue(markerFile.delete())
                }
            }

            val rec = outbox.reconcilePreparedDeletions(scope, localStore, nowSec = 1002.0)
            fs.onAfterReadData = null

            assertTrue("R8-14: Reverse ABA hook must have fired", removed.get())
            assertTrue(rec is TripOutboxReadOutcome.Loaded)
            assertFalse("R8-14: reconcile must NOT promote when Deleted marker was removed before lock", sid in (rec as TripOutboxReadOutcome.Loaded).value)

            val entry = readLoadedEntry(outbox, scope, sid)
            assertNotNull(entry)
            assertEquals("R8-14: disk state must remain PREPARING", PendingDeletionState.PREPARING, entry!!.state)
            assertEquals("tx-1", entry.transactionId)
        } finally {
            dir.deleteRecursively()
        }
    }

    // =========================================================================
    // 16. P2-01 Literal Legacy Sentinel TxId Must Not Collide With Nil TransactionId
    // =========================================================================

    @Test
    fun testR8_16_p2_01_literalLegacySentinelTxId_mustNotCollideWithNilTransactionId() {
        val dir = makeTempDir("R8_16")
        try {
            val outbox = TripSyncOutboxStore(dir)
            val scope = "scope-r8-16"
            val sid = "trip-r8-16"
            val sentinel = "__UNATTRIBUTED__"

            outbox.preparePendingDeletion(sid, scope, nowSec = 1000.0, transactionId = sentinel)
            assertTrue(outbox.isActivePreparedTransaction(sid, scope, sentinel))

            // Releasing unattributed (null) lease MUST NOT clear literal sentinel transactionId
            outbox.releaseActivePreparedTransaction(sid, scope, transactionId = null)
            assertTrue(
                "R8-16: releasing null transactionId must NOT wipe literal sentinel '$sentinel'",
                outbox.isActivePreparedTransaction(sid, scope, sentinel)
            )

            // Releasing the literal sentinel itself clears it cleanly
            outbox.releaseActivePreparedTransaction(sid, scope, transactionId = sentinel)
            assertFalse(outbox.isActivePreparedTransaction(sid, scope, sentinel))
        } finally {
            dir.deleteRecursively()
        }
    }

    // =========================================================================
    // 18. P0-01 Strict PendingDeletion Decoding Fail-Closed & Real drainOutbox
    // =========================================================================

    @Test
    fun testR8_18_p0_01_strictPendingDeletionDecoding_failClosedAndDrainOutbox() {
        val invalidPayloads: List<Pair<String, ByteArray>> = listOf(
            "invalid-utf8" to byteArrayOf(0x7B, 0x22, 0xFF.toByte(), 0xFE.toByte(), 0x7D),
            "duplicate-keys" to """{"sessionId":"trip1","state":"committed","state":"preparing","updatedAt":1000.0}""".toByteArray(Charsets.UTF_8),
            "unknown-key" to """{"sessionId":"trip1","state":"committed","updatedAt":1000.0,"extra":1}""".toByteArray(Charsets.UTF_8),
            "non-string-txId" to """{"sessionId":"trip1","state":"committed","updatedAt":1000.0,"transactionId":123}""".toByteArray(Charsets.UTF_8),
            "boolean-updatedAt" to """{"sessionId":"trip1","state":"committed","updatedAt":true}""".toByteArray(Charsets.UTF_8),
            "negative-updatedAt" to """{"sessionId":"trip1","state":"committed","updatedAt":-1.0}""".toByteArray(Charsets.UTF_8),
            "bare-sessionId-only" to """{"sessionId":"trip1"}""".toByteArray(Charsets.UTF_8),
            "missing-state-modern-updatedAt-only" to """{"sessionId":"trip1","updatedAt":1000.0}""".toByteArray(Charsets.UTF_8),
            "stem-mismatch" to """{"sessionId":"other-trip","state":"committed","updatedAt":1000.0}""".toByteArray(Charsets.UTF_8)
        )

        for ((label, payload) in invalidPayloads) {
            val localDir = makeTempDir("R8_18_$label")
            val remoteDir = makeTempDir("R8_18_Remote_$label")
            try {
                val localStore = TripRecorderStore(localDir)
                val backend = FileSyncFolderBackend(remoteDir)
                val outbox = TripSyncOutboxStore(localDir)
                val scope = TripSyncOutboxStore.scopeIdFor(backend.scopeKey)
                val sid = "trip1"

                TripFolderSyncEngine.pushTrip(makeTrip(id = sid), backend)
                val remoteFile = File(remoteDir, TripFolderSyncEngine.remoteTripFileName(sid))
                assertTrue("R8-18($label): remote trip must exist initially", remoteFile.exists())

                val delDir = outbox.pendingDeletionsDir(scope)
                delDir.mkdirs()
                val pendingFile = pendingDeletionFileFor(outbox, sid, scope)
                pendingFile.writeBytes(payload)

                val readOutcome = outbox.readPendingDeletionEntriesOutcome(scope)
                assertTrue(
                    "R8-18($label): strict decoding must fail-closed with IOFailure, got $readOutcome",
                    readOutcome is TripOutboxReadOutcome.IOFailure
                )

                val drain = TripFolderSyncEngine.drainOutbox(localStore, backend, outbox, scope, nowSec = 2000.0)
                assertEquals("R8-18($label): drainOutbox must NOT push deletion", 0, drain.pushedDeletions)
                assertTrue("R8-18($label): drainOutbox must report failure", drain.failedCount > 0)
                assertTrue("R8-18($label): remote trip file must remain intact", remoteFile.exists())
                assertTrue("R8-18($label): invalid .pending file must NOT be silently deleted", pendingFile.exists())
            } finally {
                localDir.deleteRecursively()
                remoteDir.deleteRecursively()
            }
        }
    }

    // =========================================================================
    // 32. P0 Android-Specific: Missing-state `{"sessionId":"trip1","updatedAt":1000.0}`
    //     Must Not Drain Delete Remote + Real Historical `deletedAt` Legacy Compatibility
    //     + Strict Confirmed Deletion Decoding
    // =========================================================================

    @Test
    fun testR8_32_p0_missingStateUpdatedAtOnlyModernRecord_mustNotDrainDeleteRemote() {
        val localDir = makeTempDir("R8_32_Local")
        val remoteDir = makeTempDir("R8_32_Remote")
        try {
            val localStore = TripRecorderStore(localDir)
            val backend = FileSyncFolderBackend(remoteDir)
            val outbox = TripSyncOutboxStore(localDir)
            val scope = TripSyncOutboxStore.scopeIdFor(backend.scopeKey)

            // --- Part A: Modern `.pending` missing `state` MUST fail-closed and NEVER delete remote ---
            val sidMissingState = "trip1"
            TripFolderSyncEngine.pushTrip(makeTrip(id = sidMissingState), backend)
            val remoteMissingStateFile = File(remoteDir, TripFolderSyncEngine.remoteTripFileName(sidMissingState))
            assertTrue(remoteMissingStateFile.exists())

            val pendingDir = outbox.pendingDeletionsDir(scope)
            pendingDir.mkdirs()
            val malformedModernPending = pendingDeletionFileFor(outbox, sidMissingState, scope)
            malformedModernPending.writeBytes("""{"sessionId":"trip1","updatedAt":1000.0}""".toByteArray(Charsets.UTF_8))

            val outcomeA = outbox.readPendingDeletionEntriesOutcome(scope)
            assertTrue("R8-32(A): missing-state .pending must fail-closed", outcomeA is TripOutboxReadOutcome.IOFailure)

            val drainA = TripFolderSyncEngine.drainOutbox(localStore, backend, outbox, scope, nowSec = 2000.0)
            assertEquals("R8-32(A): missing-state .pending must have pushedDeletions == 0", 0, drainA.pushedDeletions)
            assertTrue("R8-32(A): drainOutbox must report failure", drainA.failedCount > 0)
            assertTrue("R8-32(A): remote trip1 must be preserved", remoteMissingStateFile.exists())
            assertTrue("R8-32(A): malformed .pending must be preserved", malformedModernPending.exists())

            // Clean up malformed file to test valid historical legacy `.deleted`
            assertTrue(malformedModernPending.delete())

            // --- Part B: Real Android historical legacy `.deleted` (`{"sessionId":...,"deletedAt":...}` per L1922) ---
            val sidLegacy = "trip-legacy-deletedat"
            TripFolderSyncEngine.pushTrip(makeTrip(id = sidLegacy), backend)
            val remoteLegacyFile = File(remoteDir, TripFolderSyncEngine.remoteTripFileName(sidLegacy))
            assertTrue(remoteLegacyFile.exists())

            val legacyFile = legacyPendingDeletionFileFor(outbox, sidLegacy, scope)
            legacyFile.writeBytes(TripFolderSyncEngine.tombstonePayload(sidLegacy, nowSec = 1000.0))

            val outcomeB = outbox.readPendingDeletionEntriesOutcome(scope)
            assertTrue("R8-32(B): valid historical .deleted with deletedAt must load", outcomeB is TripOutboxReadOutcome.Loaded)
            val legacyEntry = (outcomeB as TripOutboxReadOutcome.Loaded).value[sidLegacy]
            assertNotNull(legacyEntry)
            assertEquals(PendingDeletionState.COMMITTED, legacyEntry!!.state)
            assertNull(legacyEntry.transactionId)

            val drainB = TripFolderSyncEngine.drainOutbox(localStore, backend, outbox, scope, nowSec = 2001.0)
            assertEquals("R8-32(B): valid legacy .deleted must drain and delete remote", 1, drainB.pushedDeletions)
            assertEquals(0, drainB.failedCount)
            assertFalse("R8-32(B): remote legacy trip must be deleted", remoteLegacyFile.exists())
            assertFalse("R8-32(B): legacy .deleted outbox file must be cleaned", legacyFile.exists())

            // Confirmed deletion written by drainB must pass strict readConfirmedDeletionsOutcome
            val confirmedOk = outbox.readConfirmedDeletionsOutcome(scope)
            assertTrue("R8-32(B): valid confirmed deletion must load", confirmedOk is TripTombstoneReadOutcome.Loaded)
            assertTrue(sidLegacy in (confirmedOk as TripTombstoneReadOutcome.Loaded).sessionIds)

            // --- Part C: Confirmed deletion strict decoding must reject bare/unknown-key payloads ---
            val confirmedBadFile = confirmedDeletionFileFor(outbox, "trip-bad-confirmed", scope)
            confirmedBadFile.writeBytes("""{"sessionId":"trip-bad-confirmed"}""".toByteArray(Charsets.UTF_8))
            val confirmedBadOutcome = outbox.readConfirmedDeletionsOutcome(scope)
            assertTrue(
                "R8-32(C): confirmed deletion without valid deletedAt must fail-closed",
                confirmedBadOutcome is TripTombstoneReadOutcome.IOFailure
            )
        } finally {
            localDir.deleteRecursively()
            remoteDir.deleteRecursively()
        }
    }

    // =========================================================================
    // 33. P1 Android-Specific: Lossless transactionId Persistence (No sanitizeSessionId
    //     Mutation, No tx:a vs tx_a Collision, Special/Escaped/Unicode Chars Across Restart)
    // =========================================================================

    @Test
    fun testR8_33_p1_losslessTransactionIdPersistence_specialCharsAndNoCollision() {
        val dir = makeTempDir("R8_33")
        try {
            val scope = "scope-r8-33"

            // --- Part A: Collision test (`tx:a` vs `tx_a`) ---
            val sidCollision = "trip-collision"
            val outbox1 = TripSyncOutboxStore(dir)
            outbox1.preparePendingDeletion(sidCollision, scope, nowSec = 1000.0, transactionId = "tx:a")

            // Reload from disk via fresh store instance (simulates process restart)
            val outboxRestarted = TripSyncOutboxStore(dir)
            val loadedCollision = readLoadedEntry(outboxRestarted, scope, sidCollision)
            assertNotNull(loadedCollision)
            assertEquals("R8-33(A): transactionId 'tx:a' must persist losslessly without sanitizing to 'tx_a'", "tx:a", loadedCollision!!.transactionId)

            // Mutated/colliding tx_a MUST NOT commit or rollback tx:a
            assertFalse("R8-33(A): commit('tx_a') must return false", outboxRestarted.commitPendingDeletion(sidCollision, scope, nowSec = 1001.0, transactionId = "tx_a"))
            val afterWrongCommit = readLoadedEntry(outboxRestarted, scope, sidCollision)
            assertEquals("R8-33(A): commit('tx_a') must NOT commit 'tx:a'", PendingDeletionState.PREPARING, afterWrongCommit!!.state)
            assertEquals("tx:a", afterWrongCommit.transactionId)

            assertFalse("R8-33(A): rollback('tx_a') must return false", outboxRestarted.rollbackPendingDeletion(sidCollision, scope, transactionId = "tx_a"))
            val afterWrongRollback = readLoadedEntry(outboxRestarted, scope, sidCollision)
            assertNotNull("R8-33(A): rollback('tx_a') must NOT delete 'tx:a'", afterWrongRollback)
            assertEquals("tx:a", afterWrongRollback!!.transactionId)

            // Exact 'tx:a' commits cleanly
            assertTrue("R8-33(A): exact commit('tx:a') must return true", outboxRestarted.commitPendingDeletion(sidCollision, scope, nowSec = 1002.0, transactionId = "tx:a"))
            val afterExactCommit = readLoadedEntry(outboxRestarted, scope, sidCollision)
            assertEquals(PendingDeletionState.COMMITTED, afterExactCommit!!.state)
            assertEquals("tx:a", afterExactCommit.transactionId)

            // --- Part B: Special, escaped, whitespace, and Unicode characters across restart ---
            val complexTxId = """tx:a/b "quoted" \backslash 空格 行程🚀"""
            val sidComplexCommit = "trip-complex-commit"
            val sidComplexRollback = "trip-complex-rollback"

            outbox1.preparePendingDeletion(sidComplexCommit, scope, nowSec = 1010.0, transactionId = complexTxId)
            outbox1.preparePendingDeletion(sidComplexRollback, scope, nowSec = 1011.0, transactionId = complexTxId)

            // Simulate process restart
            val outboxAfterRestart = TripSyncOutboxStore(dir)
            val loadedCommitEntry = readLoadedEntry(outboxAfterRestart, scope, sidComplexCommit)
            val loadedRollbackEntry = readLoadedEntry(outboxAfterRestart, scope, sidComplexRollback)
            assertNotNull(loadedCommitEntry)
            assertNotNull(loadedRollbackEntry)
            assertEquals("R8-33(B): complex transactionId must round-trip losslessly (commit case)", complexTxId, loadedCommitEntry!!.transactionId)
            assertEquals("R8-33(B): complex transactionId must round-trip losslessly (rollback case)", complexTxId, loadedRollbackEntry!!.transactionId)

            // Exact complexTxId commits & rolls back after restart
            assertTrue("R8-33(B): exact complex commit must return true", outboxAfterRestart.commitPendingDeletion(sidComplexCommit, scope, nowSec = 1012.0, transactionId = complexTxId))
            assertEquals(PendingDeletionState.COMMITTED, readLoadedEntry(outboxAfterRestart, scope, sidComplexCommit)!!.state)
            assertEquals(complexTxId, readLoadedEntry(outboxAfterRestart, scope, sidComplexCommit)!!.transactionId)

            assertTrue("R8-33(B): exact complex rollback must return true", outboxAfterRestart.rollbackPendingDeletion(sidComplexRollback, scope, transactionId = complexTxId))
            assertNull("R8-33(B): exact complex transactionId must rollback cleanly after restart", readLoadedEntry(outboxAfterRestart, scope, sidComplexRollback))
        } finally {
            dir.deleteRecursively()
        }
    }

    // =========================================================================
    // Batch 2 (Red-Light Suite): Per-Owner LeaseLifecycleHandle, Co-Holder
    // Protection, Cross-Hooks Isolation, Anonymous/Named Isolation
    // =========================================================================

    // =========================================================================
    // 15. P1-02 Same TxId Two Holders: Repeated Commit Failure Must Not Erode Other Holder Lease
    // =========================================================================

    @Test
    fun testR8_15_p1_02_sameTxIdTwoHolders_repeatedCommitFailureMustNotErodeOtherHolderLease() {
        val dir = makeTempDir("R8_15")
        try {
            val fs = InterceptingTripFileSystem()
            val localStore = TripRecorderStore(dir, underlyingFileSystem = fs)
            val outbox = TripSyncOutboxStore(dir, fs)
            val scope = "scope-r8-15"
            val sid = "trip-r8-15"
            val txId = "tx-shared-15"

            val binding = TripCloudBindingState(initialScopeId = scope)
            val onCommittedCount = AtomicInteger(0)
            val hooks = outbox.makeCloudDeletionTransactionHooks(binding) { _, _ ->
                onCommittedCount.incrementAndGet()
            }

            val ctxA = hooks.begin(sid).copy(transactionId = txId)
            val ctxB = hooks.begin(sid).copy(transactionId = txId)
            hooks.prepare(ctxA)
            hooks.prepare(ctxB)

            val pendingFile = pendingDeletionFileFor(outbox, sid, scope)
            fs.failWriteAtomic = { file ->
                if (file.canonicalPath == pendingFile.canonicalPath) IOException("EIO: simulated commit write failure") else null
            }

            // Holder A repeatedly fails commit on write EIO -> MUST NOT erode holder B's lease
            repeat(2) { attempt ->
                var threw = false
                try {
                    hooks.commit(ctxA)
                } catch (_: Throwable) {
                    threw = true
                }
                assertTrue("R8-15: commit(ctxA) attempt #$attempt must throw on write EIO", threw)
            }

            assertEquals("R8-15: onCommitted must not fire on failed commit", 0, onCommittedCount.get())
            assertTrue("R8-15: holder B's active lease must remain intact after holder A's repeated commit EIO", outbox.isActivePreparedTransaction(sid, scope, txId))

            val recDuringFailure = outbox.reconcilePreparedDeletions(scope, localStore, nowSec = 1005.0)
            assertTrue(recDuringFailure is TripOutboxReadOutcome.Loaded)
            assertTrue("R8-15: reconcile must skip while holder B holds active lease", (recDuringFailure as TripOutboxReadOutcome.Loaded).value.isEmpty())
            val entryBeforeRetry = readLoadedEntry(outbox, scope, sid)
            assertNotNull("R8-15: .pending must not be rolled back while holder B is active", entryBeforeRetry)
            assertEquals(PendingDeletionState.PREPARING, entryBeforeRetry!!.state)

            // Clear EIO -> holder B commits cleanly
            fs.failWriteAtomic = null
            hooks.commit(ctxB)
            assertEquals("R8-15: holder B commit must fire onCommitted exactly once", 1, onCommittedCount.get())
            val entryAfterCommit = readLoadedEntry(outbox, scope, sid)
            assertEquals(PendingDeletionState.COMMITTED, entryAfterCommit!!.state)
            assertEquals(txId, entryAfterCommit.transactionId)
        } finally {
            dir.deleteRecursively()
        }
    }

    // =========================================================================
    // 17. P1-02 Coordinator Hooks: Commit IO Failure & Repeated Cleanup Releases Once & Preserves Other Holder
    // =========================================================================

    @Test
    fun testR8_17_p1_02_coordinatorHooks_commitIOFailureAndRepeatedCleanup_releasesOnceAndPreservesOtherHolder() {
        val dir = makeTempDir("R8_17")
        try {
            val fs = InterceptingTripFileSystem()
            val localStore = TripRecorderStore(dir, underlyingFileSystem = fs)
            val outbox = TripSyncOutboxStore(dir, fs)
            val scope = "scope-r8-17"
            val sid = "trip-r8-17"
            val sharedTxId = "tx-r8-17-shared"

            localStore.save(makeTrip(id = sid), bypassMinimumDistance = true, notifySyncHooks = false)
            // Pre-seed attributed Deleted marker so Coordinator reuses `sharedTxId` on retry (R7-01 path)
            writeLocalDeletionMarker(dir, sid, nowSec = 1000.0, scopeId = scope, transactionId = sharedTxId)

            val binding = TripCloudBindingState(initialScopeId = scope)
            val onCommittedA = AtomicInteger(0)
            val onCommittedB = AtomicInteger(0)
            val hooksA = outbox.makeCloudDeletionTransactionHooks(binding) { _, _ -> onCommittedA.incrementAndGet() }
            val hooksB = outbox.makeCloudDeletionTransactionHooks(binding) { _, _ -> onCommittedB.incrementAndGet() }

            // Co-holder B prepares `sharedTxId`
            val ctxB = hooksB.begin(sid).copy(transactionId = sharedTxId)
            hooksB.prepare(ctxB)

            // Coordinator uses hooksA; inject write EIO only on COMMITTED payload write (Step 3.5)
            val pendingFile = pendingDeletionFileFor(outbox, sid, scope)
            fs.failWriteAtomic = { file ->
                if (file.canonicalPath == pendingFile.canonicalPath) {
                    IOException("EIO: simulated Step 3.5 commit write failure")
                } else {
                    null
                }
            }

            val coordinator = TripDraftCoordinator(CustomRideSessionHub(), localStore)
            coordinator.setCloudDeletionTransactionHooks(hooksA)
            val delRes = coordinator.deleteFormalTripSync(sid)
            val outcome = delRes.getOrNull()
            assertTrue(
                "R8-17: Coordinator must surface Step 3.5 commit EIO error",
                delRes.isFailure || outcome?.auxiliaryCleanupError != null
            )
            assertEquals("R8-17: hooksA onCommitted must NOT fire on EIO", 0, onCommittedA.get())

            // Co-holder B's lease and on-disk PREPARING record must remain intact
            assertTrue("R8-17: co-holder B active lease must remain intact after Coordinator Step 3.5 EIO", outbox.isActivePreparedTransaction(sid, scope, sharedTxId))
            val entryMid = readLoadedEntry(outbox, scope, sid)
            assertNotNull(entryMid)
            assertEquals(PendingDeletionState.PREPARING, entryMid!!.state)
            assertEquals(sharedTxId, entryMid.transactionId)

            // Separate independent cleanup idempotency check (repeated releaseActive twice + rollback)
            val sid2 = "trip-r8-17-cleanup"
            val tx2 = "tx-r8-17-cleanup"
            fs.failWriteAtomic = null
            val ctx2A = hooksA.begin(sid2).copy(transactionId = tx2)
            val ctx2B = hooksB.begin(sid2).copy(transactionId = tx2)
            hooksA.prepare(ctx2A)
            hooksB.prepare(ctx2B)

            hooksA.releaseActive?.invoke(ctx2A)
            hooksA.releaseActive?.invoke(ctx2A)
            var rollbackAfterReleaseThrew = false
            try {
                hooksA.rollback(ctx2A)
            } catch (_: Throwable) {
                rollbackAfterReleaseThrew = true
            }
            assertTrue("R8-17: rollback after releaseActive must be rejected", rollbackAfterReleaseThrew)
            assertTrue("R8-17: co-holder B lease on sid2 must stay active after A's repeated release+rollback", outbox.isActivePreparedTransaction(sid2, scope, tx2))
            assertNotNull("R8-17: sid2 .pending file must remain intact for B", readLoadedEntry(outbox, scope, sid2))

            // Now B commits both sid and sid2 cleanly
            hooksB.commit(ctxB)
            hooksB.commit(ctx2B)
            assertEquals("R8-17: hooksB must commit both transactions cleanly", 2, onCommittedB.get())
            assertEquals(PendingDeletionState.COMMITTED, readLoadedEntry(outbox, scope, sid)!!.state)
            assertEquals(PendingDeletionState.COMMITTED, readLoadedEntry(outbox, scope, sid2)!!.state)
        } finally {
            dir.deleteRecursively()
        }
    }

    // =========================================================================
    // 19. P1-02 Rollback Requires Ownership And Protects Shared Transaction File
    // =========================================================================

    @Test
    fun testR8_19_p1_02_rollbackRequiresOwnershipAndProtectsSharedTransactionFile() {
        val dir = makeTempDir("R8_19")
        try {
            val outbox = TripSyncOutboxStore(dir)
            val scope = "scope-r8-19"
            val sid = "trip-r8-19"
            val txId = "tx-r8-19"

            val binding = TripCloudBindingState(initialScopeId = scope)
            val hooksA = outbox.makeCloudDeletionTransactionHooks(binding)
            val hooksB = outbox.makeCloudDeletionTransactionHooks(binding)
            val hooksUnowned = outbox.makeCloudDeletionTransactionHooks(binding)

            val ctxA = hooksA.begin(sid).copy(transactionId = txId)
            val ctxB = hooksB.begin(sid).copy(transactionId = txId)
            val ctxUnowned = hooksUnowned.begin(sid).copy(transactionId = txId)

            hooksA.prepare(ctxA)

            // Unowned Hooks rollback MUST be rejected and preserve disk file + A's lease
            var unownedThrew = false
            try {
                hooksUnowned.rollback(ctxUnowned)
            } catch (_: Throwable) {
                unownedThrew = true
            }
            assertTrue("R8-19: unowned Hooks rollback must throw", unownedThrew)
            assertNotNull("R8-19: unowned rollback must NOT delete .pending file", readLoadedEntry(outbox, scope, sid))
            assertTrue("R8-19: A's lease must remain active", outbox.isActivePreparedTransaction(sid, scope, txId))

            // Co-holder B joins; A rolls back -> releases ONLY A, preserves .pending for B
            hooksB.prepare(ctxB)
            hooksA.rollback(ctxA)
            assertNotNull("R8-19: A's rollback while B is active MUST preserve shared .pending file", readLoadedEntry(outbox, scope, sid))
            assertTrue("R8-19: B's lease must remain active after A's rollback", outbox.isActivePreparedTransaction(sid, scope, txId))

            // Last holder B rolls back -> removes .pending file cleanly
            hooksB.rollback(ctxB)
            assertNull("R8-19: final holder B's rollback must remove .pending file", readLoadedEntry(outbox, scope, sid))
            assertFalse("R8-19: no active lease may remain after final rollback", outbox.isActivePreparedTransaction(sid, scope, txId))
        } finally {
            dir.deleteRecursively()
        }
    }

    // =========================================================================
    // 20. P1-03 Per-Prepare Unique Lease Identity, Idempotency & Retired Token Anti-ABA
    // =========================================================================

    @Test
    fun testR8_20_p1_03_perPrepareUniqueLeaseIdentity_idempotencyAndRetiredTokenAntiABA() {
        val dir = makeTempDir("R8_20")
        try {
            val outbox = TripSyncOutboxStore(dir)
            val scope = "scope-r8-20"
            val sid = "trip-r8-20"
            val txId = "tx-r8-20"

            val binding = TripCloudBindingState(initialScopeId = scope)
            val onCommittedCount = AtomicInteger(0)
            val hooks = outbox.makeCloudDeletionTransactionHooks(binding) { _, _ ->
                onCommittedCount.incrementAndGet()
            }

            // Two distinct contexts with identical 5 public logical fields
            val ctx1 = TripDeleteTransactionContext(sessionId = sid, scopeId = scope, bindingEpoch = 0L, transactionId = txId)
            val ctx2 = TripDeleteTransactionContext(sessionId = sid, scopeId = scope, bindingEpoch = 0L, transactionId = txId)
            assertEquals("R8-20: contexts with identical public fields must remain logically equal", ctx1, ctx2)
            assertEquals("R8-20: hashCode must depend only on public logical fields", ctx1.hashCode(), ctx2.hashCode())

            // Re-preparing the same active ctx1 on the same Hooks is idempotent (no double-counting)
            hooks.prepare(ctx1)
            hooks.prepare(ctx1)
            hooks.rollback(ctx1)
            assertFalse("R8-20: idempotent re-prepare must not double-count; single rollback releases ctx1", outbox.isActivePreparedTransaction(sid, scope, txId))
            assertNull("R8-20: ctx1 rollback must remove .pending", readLoadedEntry(outbox, scope, sid))

            // Re-preparing terminated ctx1 MUST be rejected
            var reprepareTerminatedThrew = false
            try {
                hooks.prepare(ctx1)
            } catch (_: Throwable) {
                reprepareTerminatedThrew = true
            }
            assertTrue("R8-20: re-preparing terminated ctx1 must throw", reprepareTerminatedThrew)

            // Now prepare fresh ctx2 with the same txId; retired ctx1 MUST NOT disrupt ctx2
            hooks.prepare(ctx2)
            assertTrue(outbox.isActivePreparedTransaction(sid, scope, txId))

            hooks.releaseActive?.invoke(ctx1)
            assertTrue("R8-20: retired ctx1 releaseActive must NOT release ctx2", outbox.isActivePreparedTransaction(sid, scope, txId))

            var staleCommitThrew = false
            try {
                hooks.commit(ctx1)
            } catch (_: Throwable) {
                staleCommitThrew = true
            }
            assertTrue("R8-20: retired ctx1 commit must throw", staleCommitThrew)

            var staleRollbackThrew = false
            try {
                hooks.rollback(ctx1)
            } catch (_: Throwable) {
                staleRollbackThrew = true
            }
            assertTrue("R8-20: retired ctx1 rollback must throw", staleRollbackThrew)

            // ctx2 remains completely intact and commits cleanly
            assertEquals(PendingDeletionState.PREPARING, readLoadedEntry(outbox, scope, sid)!!.state)
            assertTrue(outbox.isActivePreparedTransaction(sid, scope, txId))
            hooks.commit(ctx2)
            assertEquals("R8-20: ctx2 commit must succeed and fire onCommitted once", 1, onCommittedCount.get())
            assertEquals(PendingDeletionState.COMMITTED, readLoadedEntry(outbox, scope, sid)!!.state)
        } finally {
            dir.deleteRecursively()
        }
    }

    // =========================================================================
    // 21. P1-03 Anonymous And Named Mixed Holders: No Privilege Escalation
    // =========================================================================

    @Test
    fun testR8_21_p1_03_anonymousAndNamedMixedHolders_noPrivilegeEscalation() {
        val dir = makeTempDir("R8_21")
        try {
            val outbox = TripSyncOutboxStore(dir)
            val scope = "scope-r8-21"
            val sid1 = "trip-r8-21-mixed"
            val tx1 = "tx-r8-21-mixed"

            val binding = TripCloudBindingState(initialScopeId = scope)
            val hooks = outbox.makeCloudDeletionTransactionHooks(binding)

            // Named holder + anonymous direct Store holder on same tx1
            val ctxNamed = hooks.begin(sid1).copy(transactionId = tx1)
            hooks.prepare(ctxNamed)
            assertTrue(outbox.preparePendingDeletion(sid1, scope, nowSec = 1000.0, transactionId = tx1))

            // Anonymous release twice can only decrement anonymous count (1 -> 0); MUST NOT touch named token
            outbox.releaseActivePreparedTransaction(sid1, scope, tx1)
            outbox.releaseActivePreparedTransaction(sid1, scope, tx1)
            assertTrue("R8-21: anonymous release must NOT erode named holder's lease", outbox.isActivePreparedTransaction(sid1, scope, tx1))

            // Anonymous rollback MUST NOT delete .pending while named holder is active
            assertFalse("R8-21: anonymous rollback must return false while named holder is active", outbox.rollbackPendingDeletion(sid1, scope, tx1))
            assertNotNull("R8-21: .pending must remain protected for named holder", readLoadedEntry(outbox, scope, sid1))

            // Named holder commits cleanly
            hooks.commit(ctxNamed)
            assertEquals(PendingDeletionState.COMMITTED, readLoadedEntry(outbox, scope, sid1)!!.state)

            // Reverse direction: ONLY anonymous holder exists; unowned Hooks MUST NOT escalate privilege
            val sid2 = "trip-r8-21-anon-only"
            val tx2 = "tx-r8-21-anon-only"
            assertTrue(outbox.preparePendingDeletion(sid2, scope, nowSec = 1001.0, transactionId = tx2))
            val ctxUnowned = hooks.begin(sid2).copy(transactionId = tx2)

            var unownedCommitThrew = false
            try {
                hooks.commit(ctxUnowned)
            } catch (_: Throwable) {
                unownedCommitThrew = true
            }
            assertTrue("R8-21: unowned Hooks commit must NOT escalate via anonymous lease", unownedCommitThrew)

            var unownedRollbackThrew = false
            try {
                hooks.rollback(ctxUnowned)
            } catch (_: Throwable) {
                unownedRollbackThrew = true
            }
            assertTrue("R8-21: unowned Hooks rollback must NOT escalate via anonymous lease", unownedRollbackThrew)

            assertEquals(PendingDeletionState.PREPARING, readLoadedEntry(outbox, scope, sid2)!!.state)
            assertTrue(outbox.isActivePreparedTransaction(sid2, scope, tx2))
        } finally {
            dir.deleteRecursively()
        }
    }

    // =========================================================================
    // 22. P1-03 Duplicate Commit Zero Side Effects & Cross-Hooks Isolation
    //     (Includes Codex Correction #2: Same Context handed to Hooks A & B)
    // =========================================================================

    @Test
    fun testR8_22_p1_03_duplicateCommitAndCrossHooksIsolation() {
        val dir = makeTempDir("R8_22")
        try {
            val outbox = TripSyncOutboxStore(dir)
            val scope = "scope-r8-22"
            val binding = TripCloudBindingState(initialScopeId = scope)

            val onCommittedA = AtomicInteger(0)
            val onCommittedB = AtomicInteger(0)
            val hooksA = outbox.makeCloudDeletionTransactionHooks(binding) { _, _ -> onCommittedA.incrementAndGet() }
            val hooksB = outbox.makeCloudDeletionTransactionHooks(binding) { _, _ -> onCommittedB.incrementAndGet() }

            // --- Subcase A (Codex Correction #2): Same Context instance handed to Hooks A & Hooks B ---
            val sidShared = "trip-r8-22-shared-ctx"
            val txShared = "tx-r8-22-shared-ctx"
            val sharedCtx = TripDeleteTransactionContext(
                sessionId = sidShared,
                scopeId = scope,
                bindingEpoch = binding.currentEpoch(),
                transactionId = txShared
            )

            hooksA.prepare(sharedCtx)
            hooksB.prepare(sharedCtx)

            // Hooks B releases twice and calls rollback on sharedCtx -> MUST NOT disrupt Hooks A's ownerToken
            hooksB.releaseActive?.invoke(sharedCtx)
            hooksB.releaseActive?.invoke(sharedCtx)
            var bRollbackThrew = false
            try {
                hooksB.rollback(sharedCtx)
            } catch (_: Throwable) {
                bRollbackThrew = true
            }
            assertTrue("R8-22(A): hooksB rollback after releaseActive must be rejected", bRollbackThrew)
            assertTrue("R8-22(A): hooksA lease on sharedCtx must remain active", outbox.isActivePreparedTransaction(sidShared, scope, txShared))
            assertEquals(PendingDeletionState.PREPARING, readLoadedEntry(outbox, scope, sidShared)!!.state)

            // Hooks A MUST still commit sharedCtx cleanly and fire onCommittedA exactly once
            hooksA.commit(sharedCtx)
            assertEquals("R8-22(A): hooksA onCommitted must fire exactly once", 1, onCommittedA.get())
            assertEquals("R8-22(A): hooksB onCommitted must stay 0", 0, onCommittedB.get())
            assertEquals(PendingDeletionState.COMMITTED, readLoadedEntry(outbox, scope, sidShared)!!.state)

            // --- Subcase B: Distinct Contexts cross-Hooks isolation + duplicate commit zero side effects ---
            val sidB = "trip-r8-22-dup-commit"
            val txB = "tx-r8-22-dup-commit"
            val ctxA = hooksA.begin(sidB).copy(transactionId = txB)
            val ctxB = hooksB.begin(sidB).copy(transactionId = txB)

            hooksA.prepare(ctxA)

            // Unprepared hooksB MUST NOT release, commit, or rollback hooksA's lease
            hooksB.releaseActive?.invoke(ctxB)
            assertTrue("R8-22(B): hooksB releaseActive must NOT release hooksA lease", outbox.isActivePreparedTransaction(sidB, scope, txB))

            var bCommitThrew = false
            try {
                hooksB.commit(ctxB)
            } catch (_: Throwable) {
                bCommitThrew = true
            }
            assertTrue("R8-22(B): unowned hooksB commit must throw", bCommitThrew)

            var bRollback2Threw = false
            try {
                hooksB.rollback(ctxB)
            } catch (_: Throwable) {
                bRollback2Threw = true
            }
            assertTrue("R8-22(B): unowned hooksB rollback must throw", bRollback2Threw)

            // hooksA commits cleanly -> onCommittedA becomes 2
            hooksA.commit(ctxA)
            assertEquals("R8-22(B): first hooksA commit must increment onCommittedA", 2, onCommittedA.get())
            assertEquals(PendingDeletionState.COMMITTED, readLoadedEntry(outbox, scope, sidB)!!.state)

            // Queue a NEW pendingSave after commit; duplicate hooksA.commit(ctxA) MUST have zero side effects
            outbox.recordPendingSave(sidB, scope, nowSec = 2000.0)
            val saveFile = pendingSaveFileFor(outbox, sidB, scope)
            assertTrue(saveFile.exists())
            val expectedSaveBytes = saveFile.readBytes()

            hooksA.commit(ctxA)
            assertEquals("R8-22(B): duplicate commit must NOT fire onCommittedA again", 2, onCommittedA.get())
            assertTrue("R8-22(B): duplicate commit must preserve post-commit SyncPendingSaves", saveFile.exists())
            assertArrayEquals("R8-22(B): post-commit SyncPendingSaves bytes must stay intact", expectedSaveBytes, saveFile.readBytes())
        } finally {
            dir.deleteRecursively()
        }
    }

    // =========================================================================
    // Batch 3 (Red-Light Suite): Post-Drain Idempotency, Conditional Clear CAS,
    // Write-EIO Receipt Safety, Bounded Eviction Anti-ABA & Unattributed Guard
    // =========================================================================

    // =========================================================================
    // 23. P1-01 Delayed Co-Holder Commit After drainOutbox Is Idempotent With Zero Side Effects
    // =========================================================================

    @Test
    fun testR8_23_p1_01_delayedCoHolderCommitAfterDrainOutbox_isIdempotentWithZeroSideEffects() {
        val localDir = makeTempDir("R8_23_Local")
        val remoteDir = makeTempDir("R8_23_Remote")
        try {
            val localStore = TripRecorderStore(localDir)
            val backend = FileSyncFolderBackend(remoteDir)
            val outbox = TripSyncOutboxStore(localDir)
            val scope = TripSyncOutboxStore.scopeIdFor(backend.scopeKey)
            val sid = "trip-r8-23"
            val tx1 = "tx-r8-23-1"

            TripFolderSyncEngine.pushTrip(makeTrip(id = sid), backend)
            val remoteFile = File(remoteDir, TripFolderSyncEngine.remoteTripFileName(sid))
            assertTrue(remoteFile.exists())

            val binding = TripCloudBindingState(initialScopeId = scope)
            val onCommittedCount = AtomicInteger(0)
            val hooks = outbox.makeCloudDeletionTransactionHooks(binding) { _, _ ->
                onCommittedCount.incrementAndGet()
            }

            val ctxA = hooks.begin(sid).copy(transactionId = tx1)
            val ctxB = hooks.begin(sid).copy(transactionId = tx1)
            hooks.prepare(ctxA)
            hooks.prepare(ctxB)

            // Co-holder B commits -> real drainOutbox pushes deletion and clears .pending
            hooks.commit(ctxB)
            assertEquals("R8-23: B commit must fire onCommitted once", 1, onCommittedCount.get())

            val drain1 = TripFolderSyncEngine.drainOutbox(localStore, backend, outbox, scope, nowSec = 2000.0)
            assertEquals("R8-23: first drainOutbox must push 1 deletion", 1, drain1.pushedDeletions)
            assertEquals(0, drain1.failedCount)
            assertNull("R8-23: .pending must be cleared after first drainOutbox", readLoadedEntry(outbox, scope, sid))
            assertFalse(remoteFile.exists())

            // Queue new pendingSave + simulate a new cloud file arriving after drain
            outbox.recordPendingSave(sid, scope, nowSec = 2001.0)
            val saveFile = pendingSaveFileFor(outbox, sid, scope)
            assertTrue(saveFile.exists())
            val expectedSaveBytes = saveFile.readBytes()
            remoteFile.writeBytes(TripJsonCodec.encodeRecordedTrip(makeTrip(id = sid, note = "post-drain")).toByteArray(Charsets.UTF_8))
            assertTrue(remoteFile.exists())

            // Co-holder A's delayed commit must be idempotent with zero side effects
            hooks.commit(ctxA)
            assertEquals("R8-23: delayed co-holder commit must NOT fire onCommitted again", 1, onCommittedCount.get())
            assertTrue("R8-23: delayed co-holder commit must preserve new pendingSave", saveFile.exists())
            assertArrayEquals("R8-23: new pendingSave bytes must stay intact", expectedSaveBytes, saveFile.readBytes())
            assertNull("R8-23: delayed co-holder commit must NOT resurrect .pending", readLoadedEntry(outbox, scope, sid))

            // Second real drainOutbox must push 0 deletions and preserve simulated new cloud file
            val drain2 = TripFolderSyncEngine.drainOutbox(localStore, backend, outbox, scope, nowSec = 2002.0)
            assertEquals("R8-23: second drainOutbox must have pushedDeletions == 0", 0, drain2.pushedDeletions)
            assertEquals(0, drain2.failedCount)
            assertTrue("R8-23: simulated new cloud file must remain intact", remoteFile.exists())
        } finally {
            localDir.deleteRecursively()
            remoteDir.deleteRecursively()
        }
    }

    // =========================================================================
    // 24. P1-01 Superseded Tx Delayed Commit After drainOutbox Rejected Without Resurrection
    // =========================================================================

    @Test
    fun testR8_24_p1_01_supersededTxDelayedCommitAfterDrainOutbox_rejectedWithoutResurrection() {
        val localDir = makeTempDir("R8_24_Local")
        val remoteDir = makeTempDir("R8_24_Remote")
        try {
            val localStore = TripRecorderStore(localDir)
            val backend = FileSyncFolderBackend(remoteDir)
            val outbox = TripSyncOutboxStore(localDir)
            val scope = TripSyncOutboxStore.scopeIdFor(backend.scopeKey)
            val sid = "trip-r8-24"

            TripFolderSyncEngine.pushTrip(makeTrip(id = sid), backend)
            val remoteFile = File(remoteDir, TripFolderSyncEngine.remoteTripFileName(sid))
            assertTrue(remoteFile.exists())

            val binding = TripCloudBindingState(initialScopeId = scope)
            val onCommittedCount = AtomicInteger(0)
            val hooks = outbox.makeCloudDeletionTransactionHooks(binding) { _, _ ->
                onCommittedCount.incrementAndGet()
            }

            val ctxA = hooks.begin(sid).copy(transactionId = "tx-r8-24-1")
            val ctxB = hooks.begin(sid).copy(transactionId = "tx-r8-24-2")
            hooks.prepare(ctxA)
            hooks.prepare(ctxB)
            hooks.commit(ctxB)
            assertEquals(1, onCommittedCount.get())

            val drain1 = TripFolderSyncEngine.drainOutbox(localStore, backend, outbox, scope, nowSec = 2000.0)
            assertEquals(1, drain1.pushedDeletions)
            assertNull(readLoadedEntry(outbox, scope, sid))

            outbox.recordPendingSave(sid, scope, nowSec = 2001.0)
            val saveFile = pendingSaveFileFor(outbox, sid, scope)
            assertTrue(saveFile.exists())
            val expectedSaveBytes = saveFile.readBytes()
            remoteFile.writeBytes(TripJsonCodec.encodeRecordedTrip(makeTrip(id = sid, note = "post-drain-24")).toByteArray(Charsets.UTF_8))

            var delayedThrew = false
            try {
                hooks.commit(ctxA)
            } catch (_: Throwable) {
                delayedThrew = true
            }
            assertTrue("R8-24: superseded tx1 delayed commit must throw", delayedThrew)
            assertEquals("R8-24: onCommitted must stay 1", 1, onCommittedCount.get())
            assertTrue("R8-24: new pendingSave must remain intact", saveFile.exists())
            assertArrayEquals(expectedSaveBytes, saveFile.readBytes())
            assertNull("R8-24: pending deletions must remain empty", readLoadedEntry(outbox, scope, sid))

            val drain2 = TripFolderSyncEngine.drainOutbox(localStore, backend, outbox, scope, nowSec = 2002.0)
            assertEquals("R8-24: second drainOutbox must have pushedDeletions == 0", 0, drain2.pushedDeletions)
            assertTrue("R8-24: simulated new cloud file must remain intact", remoteFile.exists())
        } finally {
            localDir.deleteRecursively()
            remoteDir.deleteRecursively()
        }
    }

    // =========================================================================
    // 25. P1-01 Concurrent clearPendingDeletion During drainOutbox Preserves Newer tx2 And Lease
    // =========================================================================

    @Test
    fun testR8_25_p1_01_concurrentClearPendingDeletionDuringDrainOutbox_preservesNewerTx2AndLease() {
        // --- Subcase A: During drainOutbox deleting tx1, concurrent prepare(tx2) ---
        val localDirA = makeTempDir("R8_25A_Local")
        val remoteDirA = makeTempDir("R8_25A_Remote")
        try {
            val localStore = TripRecorderStore(localDirA)
            val rawBackend = FileSyncFolderBackend(remoteDirA)
            val backend = InterceptingSyncFolderBackend(rawBackend)
            val outbox = TripSyncOutboxStore(localDirA)
            val scope = TripSyncOutboxStore.scopeIdFor(backend.scopeKey)
            val sid = "trip-r8-25a"
            val tx1 = "tx-r8-25a-1"
            val tx2 = "tx-r8-25a-2"

            TripFolderSyncEngine.pushTrip(makeTrip(id = sid), backend)
            val binding = TripCloudBindingState(initialScopeId = scope)
            val hooks = outbox.makeCloudDeletionTransactionHooks(binding)
            val ctx1 = hooks.begin(sid).copy(transactionId = tx1)
            hooks.prepare(ctx1)
            hooks.commit(ctx1)

            val injected = AtomicBoolean(false)
            backend.onDeleteFile = { _ ->
                if (injected.compareAndSet(false, true)) {
                    // Simulate newer tx2 arriving concurrently while drainOutbox deletes tx1 remotely
                    val pendingFile = pendingDeletionFileFor(outbox, sid, scope)
                    assertTrue(pendingFile.delete())
                    val ctx2 = hooks.begin(sid).copy(transactionId = tx2)
                    hooks.prepare(ctx2)
                }
            }

            val drain = TripFolderSyncEngine.drainOutbox(localStore, backend, outbox, scope, nowSec = 2000.0)
            backend.onDeleteFile = null

            assertTrue("R8-25(A): onDeleteFile callback must have fired", injected.get())
            assertEquals(1, drain.pushedDeletions)
            val entry = readLoadedEntry(outbox, scope, sid)
            assertNotNull("R8-25(A): drainOutbox conditional clear must preserve newer tx2 .pending", entry)
            assertEquals(PendingDeletionState.PREPARING, entry!!.state)
            assertEquals(tx2, entry.transactionId)
            assertTrue("R8-25(A): newer tx2 active lease must remain intact", outbox.isActivePreparedTransaction(sid, scope, tx2))
        } finally {
            localDirA.deleteRecursively()
            remoteDirA.deleteRecursively()
        }

        // --- Subcase B: During drainOutbox deleting tx1, concurrent prepare(tx2) + commit(tx2) ---
        val localDirB = makeTempDir("R8_25B_Local")
        val remoteDirB = makeTempDir("R8_25B_Remote")
        try {
            val localStore = TripRecorderStore(localDirB)
            val rawBackend = FileSyncFolderBackend(remoteDirB)
            val backend = InterceptingSyncFolderBackend(rawBackend)
            val outbox = TripSyncOutboxStore(localDirB)
            val scope = TripSyncOutboxStore.scopeIdFor(backend.scopeKey)
            val sid = "trip-r8-25b"
            val tx1 = "tx-r8-25b-1"
            val tx2 = "tx-r8-25b-2"

            TripFolderSyncEngine.pushTrip(makeTrip(id = sid), backend)
            val binding = TripCloudBindingState(initialScopeId = scope)
            val hooks = outbox.makeCloudDeletionTransactionHooks(binding)
            val ctx1 = hooks.begin(sid).copy(transactionId = tx1)
            hooks.prepare(ctx1)
            hooks.commit(ctx1)

            val injected = AtomicBoolean(false)
            backend.onDeleteFile = { _ ->
                if (injected.compareAndSet(false, true)) {
                    val pendingFile = pendingDeletionFileFor(outbox, sid, scope)
                    assertTrue(pendingFile.delete())
                    val ctx2 = hooks.begin(sid).copy(transactionId = tx2)
                    hooks.prepare(ctx2)
                    hooks.commit(ctx2)
                }
            }

            val drain = TripFolderSyncEngine.drainOutbox(localStore, backend, outbox, scope, nowSec = 2000.0)
            backend.onDeleteFile = null

            assertTrue("R8-25(B): onDeleteFile callback must have fired", injected.get())
            assertEquals(1, drain.pushedDeletions)
            val entry = readLoadedEntry(outbox, scope, sid)
            assertNotNull("R8-25(B): drainOutbox conditional clear must preserve newer committed tx2 .pending", entry)
            assertEquals(PendingDeletionState.COMMITTED, entry!!.state)
            assertEquals(tx2, entry.transactionId)
        } finally {
            localDirB.deleteRecursively()
            remoteDirB.deleteRecursively()
        }
    }

    // =========================================================================
    // 26. P1-01 Anonymous Explicit TransactionId Commit After drainOutbox Does Not Resurrect
    // =========================================================================

    @Test
    fun testR8_26_p1_01_anonymousExplicitTransactionIdCommitAfterDrainOutbox_doesNotResurrect() {
        val localDir = makeTempDir("R8_26_Local")
        val remoteDir = makeTempDir("R8_26_Remote")
        try {
            val localStore = TripRecorderStore(localDir)
            val backend = FileSyncFolderBackend(remoteDir)
            val outbox = TripSyncOutboxStore(localDir)
            val scope = TripSyncOutboxStore.scopeIdFor(backend.scopeKey)
            val sid = "trip-r8-26"
            val tx1 = "tx-r8-26-1"

            TripFolderSyncEngine.pushTrip(makeTrip(id = sid), backend)
            val remoteFile = File(remoteDir, TripFolderSyncEngine.remoteTripFileName(sid))
            assertTrue(remoteFile.exists())

            assertTrue(outbox.preparePendingDeletion(sid, scope, nowSec = 1000.0, transactionId = tx1))
            assertTrue(outbox.commitPendingDeletion(sid, scope, nowSec = 1001.0, transactionId = tx1))

            val drain1 = TripFolderSyncEngine.drainOutbox(localStore, backend, outbox, scope, nowSec = 2000.0)
            assertEquals(1, drain1.pushedDeletions)
            assertNull(readLoadedEntry(outbox, scope, sid))

            outbox.recordPendingSave(sid, scope, nowSec = 2001.0)
            val saveFile = pendingSaveFileFor(outbox, sid, scope)
            assertTrue(saveFile.exists())
            val expectedSaveBytes = saveFile.readBytes()
            remoteFile.writeBytes(TripJsonCodec.encodeRecordedTrip(makeTrip(id = sid, note = "post-drain-26")).toByteArray(Charsets.UTF_8))

            assertFalse(
                "R8-26: anonymous commit(tx1) after drainOutbox must return false",
                outbox.commitPendingDeletion(sid, scope, nowSec = 2002.0, transactionId = tx1)
            )
            assertNull("R8-26: anonymous commit(tx1) must NOT resurrect .pending", readLoadedEntry(outbox, scope, sid))
            assertTrue("R8-26: new pendingSave must remain intact", saveFile.exists())
            assertArrayEquals(expectedSaveBytes, saveFile.readBytes())

            val drain2 = TripFolderSyncEngine.drainOutbox(localStore, backend, outbox, scope, nowSec = 2003.0)
            assertEquals("R8-26: second drainOutbox must have pushedDeletions == 0", 0, drain2.pushedDeletions)
            assertTrue("R8-26: simulated new cloud file must remain intact", remoteFile.exists())
        } finally {
            localDir.deleteRecursively()
            remoteDir.deleteRecursively()
        }
    }

    // =========================================================================
    // 27. P1-01 Commit Write EIO Does Not Prematurely Finalize Lease Or Receipt; Retry Succeeds
    // =========================================================================

    @Test
    fun testR8_27_p1_01_commitWriteEIO_doesNotPrematurelyFinalizeLeaseOrReceipt_retrySucceeds() {
        val dir = makeTempDir("R8_27")
        try {
            val fs = InterceptingTripFileSystem()
            val outbox = TripSyncOutboxStore(dir, fs)
            val scope = "scope-r8-27"
            val sid = "trip-r8-27"
            val tx1 = "tx-r8-27-1"

            val binding = TripCloudBindingState(initialScopeId = scope)
            val onCommittedCount = AtomicInteger(0)
            val hooks = outbox.makeCloudDeletionTransactionHooks(binding) { _, _ ->
                onCommittedCount.incrementAndGet()
            }

            val ctx = hooks.begin(sid).copy(transactionId = tx1)
            hooks.prepare(ctx)

            val pendingFile = pendingDeletionFileFor(outbox, sid, scope)
            val faultArmed = AtomicBoolean(true)
            fs.failWriteAtomic = { file ->
                if (file.canonicalPath == pendingFile.canonicalPath && faultArmed.compareAndSet(true, false)) {
                    IOException("EIO: single-shot commit write failure")
                } else {
                    null
                }
            }

            var firstCommitThrew = false
            try {
                hooks.commit(ctx)
            } catch (_: Throwable) {
                firstCommitThrew = true
            }
            assertTrue("R8-27: first commit must throw on single-shot write EIO", firstCommitThrew)
            assertEquals("R8-27: onCommitted must NOT fire on write EIO", 0, onCommittedCount.get())
            assertTrue("R8-27: active lease must NOT be prematurely finalized on write EIO", outbox.isActivePreparedTransaction(sid, scope, tx1))
            val entryMid = readLoadedEntry(outbox, scope, sid)
            assertNotNull(entryMid)
            assertEquals(PendingDeletionState.PREPARING, entryMid!!.state)
            assertEquals(tx1, entryMid.transactionId)

            // Retry after single-shot fault clears -> must succeed cleanly
            fs.failWriteAtomic = null
            hooks.commit(ctx)
            assertEquals("R8-27: retry commit must succeed and fire onCommitted once", 1, onCommittedCount.get())
            val entryAfter = readLoadedEntry(outbox, scope, sid)
            assertNotNull(entryAfter)
            assertEquals(PendingDeletionState.COMMITTED, entryAfter!!.state)
            assertEquals(tx1, entryAfter.transactionId)
            assertFalse("R8-27: active lease must be released after successful retry commit", outbox.isActivePreparedTransaction(sid, scope, tx1))
        } finally {
            dir.deleteRecursively()
        }
    }

    // =========================================================================
    // 28. P1-01 Retired Lease Tokens Eviction Still Blocks Stale Context ABA
    // =========================================================================

    @Test
    fun testR8_28_p1_01_retiredLeaseTokensEviction_stillBlocksStaleContextABA() {
        val dir = makeTempDir("R8_28")
        try {
            // Inject bounded retiredLeaseTokensCapacity = 2 to exercise true FIFO eviction boundary.
            val outbox = TripSyncOutboxStore(
                storageDir = dir,
                retiredLeaseTokensCapacity = 2,
                committedLeaseReceiptsCapacity = TripSyncOutboxStore.DEFAULT_COMMITTED_LEASE_RECEIPTS_CAPACITY
            )
            val scope = "scope-r8-28"
            val sid = "trip-r8-28"
            val tx1 = "tx-r8-28-1"

            val binding = TripCloudBindingState(initialScopeId = scope)
            val onCommittedCount = AtomicInteger(0)
            val hooks = outbox.makeCloudDeletionTransactionHooks(binding) { _, _ ->
                onCommittedCount.incrementAndGet()
            }

            val oldCtx = hooks.begin(sid).copy(transactionId = tx1)
            hooks.prepare(oldCtx)
            hooks.rollback(oldCtx)

            // 4 subsequent retirements to exercise bounded retired-token FIFO eviction
            repeat(4) { idx ->
                val otherSid = "trip-r8-28-evict-$idx"
                val otherCtx = hooks.begin(otherSid).copy(transactionId = "tx-r8-28-evict-$idx")
                hooks.prepare(otherCtx)
                hooks.rollback(otherCtx)
            }

            // Fresh newCtx for the same (sid, tx1)
            val newCtx = hooks.begin(sid).copy(transactionId = tx1)
            hooks.prepare(newCtx)
            assertTrue(outbox.isActivePreparedTransaction(sid, scope, tx1))

            // Stale oldCtx must remain blocked across prepare/commit/rollback/releaseActive
            var prepareThrew = false
            try { hooks.prepare(oldCtx) } catch (_: Throwable) { prepareThrew = true }
            assertTrue("R8-28: stale oldCtx prepare must be blocked", prepareThrew)

            var commitThrew = false
            try { hooks.commit(oldCtx) } catch (_: Throwable) { commitThrew = true }
            assertTrue("R8-28: stale oldCtx commit must be blocked", commitThrew)

            var rollbackThrew = false
            try { hooks.rollback(oldCtx) } catch (_: Throwable) { rollbackThrew = true }
            assertTrue("R8-28: stale oldCtx rollback must be blocked", rollbackThrew)

            hooks.releaseActive?.invoke(oldCtx)
            assertTrue("R8-28: stale oldCtx releaseActive must NOT release newCtx", outbox.isActivePreparedTransaction(sid, scope, tx1))
            assertEquals(PendingDeletionState.PREPARING, readLoadedEntry(outbox, scope, sid)!!.state)

            hooks.commit(newCtx)
            assertEquals("R8-28: newCtx commit must succeed once", 1, onCommittedCount.get())
            assertEquals(PendingDeletionState.COMMITTED, readLoadedEntry(outbox, scope, sid)!!.state)
        } finally {
            dir.deleteRecursively()
        }
    }

    // =========================================================================
    // 29. P1-01 Committed Lease Receipts Eviction Degrades Safely Without Resurrection
    // =========================================================================

    @Test
    fun testR8_29_p1_01_committedLeaseReceiptsEviction_degradesSafelyWithoutResurrection() {
        val localDir = makeTempDir("R8_29_Local")
        val remoteDir = makeTempDir("R8_29_Remote")
        try {
            val localStore = TripRecorderStore(localDir)
            val backend = FileSyncFolderBackend(remoteDir)
            // Inject bounded committedLeaseReceiptsCapacity = 2 to exercise true FIFO eviction boundary.
            val outbox = TripSyncOutboxStore(
                storageDir = localDir,
                retiredLeaseTokensCapacity = TripSyncOutboxStore.DEFAULT_RETIRED_LEASE_TOKENS_CAPACITY,
                committedLeaseReceiptsCapacity = 2
            )
            val scope = TripSyncOutboxStore.scopeIdFor(backend.scopeKey)
            val sid = "trip-r8-29"
            val tx1 = "tx-r8-29-1"

            TripFolderSyncEngine.pushTrip(makeTrip(id = sid), backend)
            val remoteFile = File(remoteDir, TripFolderSyncEngine.remoteTripFileName(sid))
            assertTrue(remoteFile.exists())

            val binding = TripCloudBindingState(initialScopeId = scope)
            val onCommittedForTarget = AtomicInteger(0)
            val hooks = outbox.makeCloudDeletionTransactionHooks(binding) { ctx, _ ->
                if (ctx.sessionId == sid) onCommittedForTarget.incrementAndGet()
            }

            val ctxA = hooks.begin(sid).copy(transactionId = tx1)
            val ctxB = hooks.begin(sid).copy(transactionId = tx1)
            hooks.prepare(ctxA)
            hooks.prepare(ctxB)
            hooks.commit(ctxB)
            assertEquals(1, onCommittedForTarget.get())

            val drain1 = TripFolderSyncEngine.drainOutbox(localStore, backend, outbox, scope, nowSec = 2000.0)
            assertEquals(1, drain1.pushedDeletions)
            assertNull(readLoadedEntry(outbox, scope, sid))

            // 4 subsequent commit + drain cycles to exercise bounded committed-receipt FIFO eviction
            repeat(4) { idx ->
                val otherSid = "trip-r8-29-evict-$idx"
                TripFolderSyncEngine.pushTrip(makeTrip(id = otherSid), backend)
                val otherCtx = hooks.begin(otherSid).copy(transactionId = "tx-r8-29-evict-$idx")
                hooks.prepare(otherCtx)
                hooks.commit(otherCtx)
                val d = TripFolderSyncEngine.drainOutbox(localStore, backend, outbox, scope, nowSec = 2010.0 + idx)
                assertEquals(1, d.pushedDeletions)
            }

            // Queue new pendingSave + simulated new cloud file for sid
            outbox.recordPendingSave(sid, scope, nowSec = 3000.0)
            val saveFile = pendingSaveFileFor(outbox, sid, scope)
            assertTrue(saveFile.exists())
            val expectedSaveBytes = saveFile.readBytes()
            remoteFile.writeBytes(TripJsonCodec.encodeRecordedTrip(makeTrip(id = sid, note = "post-evict-29")).toByteArray(Charsets.UTF_8))

            // After FIFO eviction of ctxA's committed receipt and drainOutbox clearing .pending,
            // delayed ctxA commit MUST safely degrade to rejection (throw) with zero resurrection.
            var evictedCommitThrew = false
            try {
                hooks.commit(ctxA)
            } catch (_: Throwable) {
                evictedCommitThrew = true
            }
            assertTrue("R8-29: evicted receipt delayed commit(ctxA) must degrade safely by throwing", evictedCommitThrew)

            assertEquals("R8-29: delayed ctxA commit must NOT fire onCommitted again", 1, onCommittedForTarget.get())
            assertNull("R8-29: delayed ctxA commit must NOT resurrect .pending", readLoadedEntry(outbox, scope, sid))
            assertTrue("R8-29: new pendingSave must remain intact", saveFile.exists())
            assertArrayEquals(expectedSaveBytes, saveFile.readBytes())

            val drainFinal = TripFolderSyncEngine.drainOutbox(localStore, backend, outbox, scope, nowSec = 3001.0)
            assertEquals("R8-29: final drainOutbox must have pushedDeletions == 0", 0, drainFinal.pushedDeletions)
            assertTrue("R8-29: simulated new cloud file must remain intact", remoteFile.exists())
        } finally {
            localDir.deleteRecursively()
            remoteDir.deleteRecursively()
        }
    }

    // =========================================================================
    // 30. P1-01 Explicit Tx Commit Must Not Hijack Unattributed Preparing Record
    // =========================================================================

    @Test
    fun testR8_30_p1_01_explicitTxCommitMustNotHijackUnattributedPreparingRecord() {
        val localDir = makeTempDir("R8_30_Local")
        val remoteDir = makeTempDir("R8_30_Remote")
        try {
            val localStore = TripRecorderStore(localDir)
            val backend = FileSyncFolderBackend(remoteDir)
            val outbox = TripSyncOutboxStore(localDir)
            val scope = TripSyncOutboxStore.scopeIdFor(backend.scopeKey)
            val sid = "trip-r8-30"

            TripFolderSyncEngine.pushTrip(makeTrip(id = sid), backend)
            val remoteFile = File(remoteDir, TripFolderSyncEngine.remoteTripFileName(sid))
            assertTrue(remoteFile.exists())

            assertTrue(outbox.preparePendingDeletion(sid, scope, nowSec = 1000.0, transactionId = "tx-old"))
            assertTrue(outbox.rollbackPendingDeletion(sid, scope, transactionId = "tx-old"))
            assertTrue(outbox.preparePendingDeletion(sid, scope, nowSec = 1001.0, transactionId = null))
            outbox.recordPendingSave(sid, scope, nowSec = 1002.0)

            val pendingFile = pendingDeletionFileFor(outbox, sid, scope)
            assertTrue(pendingFile.exists())
            val expectedPendingBytes = pendingFile.readBytes()
            val saveFile = pendingSaveFileFor(outbox, sid, scope)
            assertTrue(saveFile.exists())
            val expectedSaveBytes = saveFile.readBytes()

            // Check 1: commit("tx-old") must return false
            assertFalse(
                "R8-30: explicit commit(tx-old) must NOT hijack unattributed PREPARING record",
                outbox.commitPendingDeletion(sid, scope, nowSec = 1003.0, transactionId = "tx-old")
            )
            // Check 2: .pending raw bytes unchanged
            assertTrue(pendingFile.exists())
            assertArrayEquals("R8-30: .pending raw bytes must remain unchanged", expectedPendingBytes, pendingFile.readBytes())
            // Check 3: pendingSave preserved
            assertTrue("R8-30: pendingSave must remain intact", saveFile.exists())
            assertArrayEquals(expectedSaveBytes, saveFile.readBytes())

            // Check 4 & 5: real drainOutbox has pushedDeletions == 0 and remote file intact
            val drain = TripFolderSyncEngine.drainOutbox(localStore, backend, outbox, scope, nowSec = 2000.0)
            assertEquals("R8-30: drainOutbox must have pushedDeletions == 0", 0, drain.pushedDeletions)
            assertTrue("R8-30: remote cloud file must remain intact", remoteFile.exists())
        } finally {
            localDir.deleteRecursively()
            remoteDir.deleteRecursively()
        }
    }

    // =========================================================================
    // 31. P1-01 Explicit Tx Rollback Must Not Delete Unattributed Preparing Record
    // =========================================================================

    @Test
    fun testR8_31_p1_01_explicitTxRollbackMustNotDeleteUnattributedPreparingRecord() {
        val dir = makeTempDir("R8_31")
        try {
            val outbox = TripSyncOutboxStore(dir)
            val scope = "scope-r8-31"
            val sid = "trip-r8-31"

            assertTrue(outbox.preparePendingDeletion(sid, scope, nowSec = 1000.0, transactionId = null))
            outbox.releaseActivePreparedTransaction(sid, scope, transactionId = null)

            val pendingFile = pendingDeletionFileFor(outbox, sid, scope)
            assertTrue(pendingFile.exists())
            val expectedPendingBytes = pendingFile.readBytes()

            assertFalse(
                "R8-31: explicit rollback(tx-old) must return false against unattributed PREPARING record",
                outbox.rollbackPendingDeletion(sid, scope, transactionId = "tx-old")
            )
            assertTrue("R8-31: unattributed .pending file must remain intact", pendingFile.exists())
            assertArrayEquals("R8-31: unattributed .pending bytes must remain unchanged", expectedPendingBytes, pendingFile.readBytes())
        } finally {
            dir.deleteRecursively()
        }
    }

    // =========================================================================
    // Phase 2.1 (Red-Light Suite): P1-01 Anonymous Direct Commit Privilege
    // Escalation & P1-02 Rollback I/O Failure Active Lease Leak
    // =========================================================================

    // =========================================================================
    // 34. P1-01 Anonymous Direct Commit Must Not Hijack Named Active Transaction
    // =========================================================================

    @Test
    fun testR8_34_p1_01_anonymousDirectCommitMustNotHijackNamedActiveTransaction() {
        val localDir = makeTempDir("R8_34_Local")
        val remoteDir = makeTempDir("R8_34_Remote")
        try {
            val localStore = TripRecorderStore(localDir)
            val backend = FileSyncFolderBackend(remoteDir)
            val outbox = TripSyncOutboxStore(localDir)
            val scope = TripSyncOutboxStore.scopeIdFor(backend.scopeKey)
            val sid = "trip-r8-34"

            localStore.save(makeTrip(id = sid), bypassMinimumDistance = true, notifySyncHooks = false)
            TripFolderSyncEngine.pushTrip(makeTrip(id = sid), backend)
            val remoteFile = File(remoteDir, TripFolderSyncEngine.remoteTripFileName(sid))
            assertTrue("R8-34: remote trip file must exist initially", remoteFile.exists())

            val binding = TripCloudBindingState(initialScopeId = scope)
            val onCommittedCount = AtomicInteger(0)
            val hooks = outbox.makeCloudDeletionTransactionHooks(binding) { _, _ ->
                onCommittedCount.incrementAndGet()
            }

            val ctx = hooks.begin(sid)
            hooks.prepare(ctx)
            outbox.recordPendingSave(sid, scope, nowSec = 1001.0)

            val pendingFile = pendingDeletionFileFor(outbox, sid, scope)
            val saveFile = pendingSaveFileFor(outbox, sid, scope)
            assertTrue(pendingFile.exists())
            assertTrue(saveFile.exists())
            val expectedPendingBytes = pendingFile.readBytes()
            val expectedSaveBytes = saveFile.readBytes()

            // Anonymous direct commit WITHOUT an anonymous prepare MUST NOT hijack named active transaction
            assertFalse(
                "R8-34: anonymous commitPendingDeletion must return false against named-only active tx",
                outbox.commitPendingDeletion(sid, scope, nowSec = 1002.0, transactionId = ctx.transactionId)
            )
            assertTrue("R8-34: .pending file must remain intact", pendingFile.exists())
            assertArrayEquals("R8-34: .pending raw bytes must remain unchanged (PREPARING)", expectedPendingBytes, pendingFile.readBytes())
            assertEquals(PendingDeletionState.PREPARING, readLoadedEntry(outbox, scope, sid)!!.state)
            assertTrue("R8-34: pendingSave file must remain intact", saveFile.exists())
            assertArrayEquals("R8-34: pendingSave raw bytes must remain unchanged", expectedSaveBytes, saveFile.readBytes())
            assertTrue(
                "R8-34: named holder active lease must remain active",
                outbox.isActivePreparedTransaction(sid, scope, ctx.transactionId)
            )
            assertEquals("R8-34: onCommitted must stay 0", 0, onCommittedCount.get())

            // Real drainOutbox must NOT push deletion or delete remote file
            val drainBeforeCommit = TripFolderSyncEngine.drainOutbox(localStore, backend, outbox, scope, nowSec = 2000.0)
            assertEquals("R8-34: drainOutbox before named commit must have pushedDeletions == 0", 0, drainBeforeCommit.pushedDeletions)
            assertTrue("R8-34: remote trip file must remain intact", remoteFile.exists())

            // Original named holder commits cleanly -> onCommitted fires once -> drainOutbox deletes remote file
            hooks.commit(ctx)
            assertEquals("R8-34: named holder commit must fire onCommitted once", 1, onCommittedCount.get())
            assertEquals(PendingDeletionState.COMMITTED, readLoadedEntry(outbox, scope, sid)!!.state)

            val drainAfterCommit = TripFolderSyncEngine.drainOutbox(localStore, backend, outbox, scope, nowSec = 2001.0)
            assertEquals("R8-34: drainOutbox after named commit must push 1 deletion", 1, drainAfterCommit.pushedDeletions)
            assertEquals(0, drainAfterCommit.failedCount)
            assertFalse("R8-34: remote trip file must be deleted after named commit drain", remoteFile.exists())
        } finally {
            localDir.deleteRecursively()
            remoteDir.deleteRecursively()
        }
    }

    // =========================================================================
    // 35A. P1-02 Single-Holder Rollback removeItem EIO Releases Lease & Reconciles
    // =========================================================================

    @Test
    fun testR8_35_singleHolderRollbackRemoveEioReleasesLease() {
        val dir = makeTempDir("R8_35A")
        try {
            val fs = InterceptingTripFileSystem()
            val localStore = TripRecorderStore(dir, underlyingFileSystem = fs)
            val outbox = TripSyncOutboxStore(dir, fs)
            val scope = "scope-r8-35a"
            val sid = "trip-r8-35a"

            localStore.save(makeTrip(id = sid), bypassMinimumDistance = true, notifySyncHooks = false)
            val binding = TripCloudBindingState(initialScopeId = scope)
            val hooks = outbox.makeCloudDeletionTransactionHooks(binding)

            val ctx = hooks.begin(sid)
            hooks.prepare(ctx)

            val pendingFile = pendingDeletionFileFor(outbox, sid, scope)
            assertTrue(pendingFile.exists())
            fs.failRemoveItem = { file ->
                if (file.canonicalPath == pendingFile.canonicalPath) IOException("EIO: simulated rollback removeItem failure") else null
            }

            var rollbackThrew = false
            try {
                hooks.rollback(ctx)
            } catch (_: Throwable) {
                rollbackThrew = true
            }
            assertTrue("R8-35(A): rollback must propagate removeItem EIO", rollbackThrew)
            fs.failRemoveItem = null

            assertTrue("R8-35(A): .pending disk evidence must remain after removeItem EIO", pendingFile.exists())
            assertFalse(
                "R8-35(A): caller's active lease MUST be released even when rollback removeItem throws EIO",
                outbox.isActivePreparedTransaction(sid, scope, ctx.transactionId)
            )

            // Reconcile must now recover and clean up the residual PREPARING .pending file
            val rec = outbox.reconcilePreparedDeletions(scope, localStore, nowSec = 2000.0)
            assertTrue("R8-35(A): reconcile must succeed after fault clears", rec is TripOutboxReadOutcome.Loaded)
            assertNull("R8-35(A): reconcile must clean up residual .pending entry", readLoadedEntry(outbox, scope, sid))
            assertFalse("R8-35(A): residual .pending file must be deleted by reconcile", pendingFile.exists())
        } finally {
            dir.deleteRecursively()
        }
    }

    // =========================================================================
    // 35B. P1-02 Co-Holder Rollback EIO Releases Only Own Lease & Protects Other Holder
    // =========================================================================

    @Test
    fun testR8_35_coHolderRollbackRemoveEioProtectsOtherHolder() {
        val dir = makeTempDir("R8_35B")
        try {
            val fs = InterceptingTripFileSystem()
            val localStore = TripRecorderStore(dir, underlyingFileSystem = fs)
            val outbox = TripSyncOutboxStore(dir, fs)
            val scope = "scope-r8-35b"
            val sid = "trip-r8-35b"
            val txId = "tx-r8-35b-shared"

            localStore.save(makeTrip(id = sid), bypassMinimumDistance = true, notifySyncHooks = false)
            val binding = TripCloudBindingState(initialScopeId = scope)
            val onCommittedA = AtomicInteger(0)
            val hooksA = outbox.makeCloudDeletionTransactionHooks(binding) { _, _ -> onCommittedA.incrementAndGet() }
            val hooksB = outbox.makeCloudDeletionTransactionHooks(binding)

            val ctxA = hooksA.begin(sid).copy(transactionId = txId)
            val ctxB = hooksB.begin(sid).copy(transactionId = txId)
            hooksA.prepare(ctxA)
            hooksB.prepare(ctxB)

            val pendingFile = pendingDeletionFileFor(outbox, sid, scope)
            assertTrue(pendingFile.exists())
            // Inject both read EIO and removeItem EIO while B attempts rollback
            fs.failReadData = { file ->
                if (file.canonicalPath == pendingFile.canonicalPath) IOException("EIO: simulated co-holder rollback read failure") else null
            }
            fs.failRemoveItem = { file ->
                if (file.canonicalPath == pendingFile.canonicalPath) IOException("EIO: simulated co-holder rollback removeItem failure") else null
            }

            var bRollbackThrew = false
            try {
                hooksB.rollback(ctxB)
            } catch (_: Throwable) {
                bRollbackThrew = true
            }
            fs.failReadData = null
            fs.failRemoveItem = null

            assertTrue("R8-35(B): B rollback must propagate read EIO (or release own lease cleanly)", bRollbackThrew)

            // Repeated rollback(B) and releaseActive(B) must be rejected/no-op and NEVER erode A's active lease
            var bSecondRollbackThrew = false
            try {
                hooksB.rollback(ctxB)
            } catch (_: Throwable) {
                bSecondRollbackThrew = true
            }
            assertTrue("R8-35(B): repeated rollback(B) after B's lease release must be rejected", bSecondRollbackThrew)
            hooksB.releaseActive?.invoke(ctxB)

            assertTrue("R8-35(B): A's active lease must remain intact", outbox.isActivePreparedTransaction(sid, scope, txId))
            assertTrue("R8-35(B): shared .pending file must remain intact", pendingFile.exists())

            // Reconcile must skip while A still protects the transaction
            val rec = outbox.reconcilePreparedDeletions(scope, localStore, nowSec = 2000.0)
            assertTrue(rec is TripOutboxReadOutcome.Loaded)
            assertNotNull("R8-35(B): reconcile must preserve .pending protected by A", readLoadedEntry(outbox, scope, sid))
            assertEquals(PendingDeletionState.PREPARING, readLoadedEntry(outbox, scope, sid)!!.state)

            // A still commits cleanly
            hooksA.commit(ctxA)
            assertEquals("R8-35(B): A commit must succeed and fire onCommittedA once", 1, onCommittedA.get())
            assertEquals(PendingDeletionState.COMMITTED, readLoadedEntry(outbox, scope, sid)!!.state)
        } finally {
            dir.deleteRecursively()
        }
    }

    // =========================================================================
    // 35C. P1-02 Rollback Read EIO, Corrupted JSON & Duplicate Calls Release Own Lease Only
    // =========================================================================

    @Test
    fun testR8_35_rollbackReadEioCorruptJsonAndDuplicateCalls() {
        val dir = makeTempDir("R8_35C")
        try {
            val fs = InterceptingTripFileSystem()
            val localStore = TripRecorderStore(dir, underlyingFileSystem = fs)
            val outbox = TripSyncOutboxStore(dir, fs)
            val scope = "scope-r8-35c"
            val binding = TripCloudBindingState(initialScopeId = scope)
            val hooksA = outbox.makeCloudDeletionTransactionHooks(binding)
            val hooksB = outbox.makeCloudDeletionTransactionHooks(binding)

            // --- Part 1: Single-holder read EIO releases lease and allows reconcile cleanup ---
            val sidRead = "trip-r8-35c-read"
            localStore.save(makeTrip(id = sidRead), bypassMinimumDistance = true, notifySyncHooks = false)
            val ctxRead = hooksA.begin(sidRead)
            hooksA.prepare(ctxRead)
            val pendingRead = pendingDeletionFileFor(outbox, sidRead, scope)
            fs.failReadData = { file ->
                if (file.canonicalPath == pendingRead.canonicalPath) IOException("EIO: simulated read failure") else null
            }

            var readRollbackThrew = false
            try {
                hooksA.rollback(ctxRead)
            } catch (_: Throwable) {
                readRollbackThrew = true
            }
            fs.failReadData = null

            assertTrue("R8-35(C1): rollback must throw on read EIO", readRollbackThrew)
            assertTrue("R8-35(C1): disk .pending evidence must be preserved", pendingRead.exists())
            assertFalse(
                "R8-35(C1): rollback read EIO must still release caller's active lease",
                outbox.isActivePreparedTransaction(sidRead, scope, ctxRead.transactionId)
            )

            // Duplicate rollback / releaseActive must remain rejected / idempotent
            var dupRollbackThrew = false
            try { hooksA.rollback(ctxRead) } catch (_: Throwable) { dupRollbackThrew = true }
            assertTrue("R8-35(C1): duplicate rollback after read EIO must be rejected", dupRollbackThrew)
            hooksA.releaseActive?.invoke(ctxRead)

            val recRead = outbox.reconcilePreparedDeletions(scope, localStore, nowSec = 2000.0)
            assertTrue(recRead is TripOutboxReadOutcome.Loaded)
            assertFalse("R8-35(C1): reconcile must recover residual .pending after read EIO clears", pendingRead.exists())

            // --- Part 2: Corrupted JSON on co-holder rollback releases B's lease only & preserves A + disk ---
            val sidCorrupt = "trip-r8-35c-corrupt"
            val txCorrupt = "tx-r8-35c-corrupt"
            val ctxCA = hooksA.begin(sidCorrupt).copy(transactionId = txCorrupt)
            val ctxCB = hooksB.begin(sidCorrupt).copy(transactionId = txCorrupt)
            hooksA.prepare(ctxCA)
            hooksB.prepare(ctxCB)

            val pendingCorrupt = pendingDeletionFileFor(outbox, sidCorrupt, scope)
            val corruptBytes = "{corrupted-json".toByteArray(Charsets.UTF_8)
            pendingCorrupt.writeBytes(corruptBytes)

            var corruptRollbackThrew = false
            try {
                hooksB.rollback(ctxCB)
            } catch (_: Throwable) {
                corruptRollbackThrew = true
            }
            assertTrue("R8-35(C2): rollback on corrupted .pending must throw (fail-closed)", corruptRollbackThrew)
            assertTrue("R8-35(C2): corrupted .pending file must be preserved on disk", pendingCorrupt.exists())
            assertArrayEquals(corruptBytes, pendingCorrupt.readBytes())

            // B's lease must be released while A's lease stays active; repeated calls on B must not erode A
            var bRepeatThrew = false
            try { hooksB.rollback(ctxCB) } catch (_: Throwable) { bRepeatThrew = true }
            assertTrue("R8-35(C2): repeated rollback(B) after corrupted JSON must be rejected", bRepeatThrew)
            hooksB.releaseActive?.invoke(ctxCB)
            assertTrue("R8-35(C2): co-holder A lease must remain active", outbox.isActivePreparedTransaction(sidCorrupt, scope, txCorrupt))
        } finally {
            dir.deleteRecursively()
        }
    }

    // =========================================================================
    // 35D. P1-02 Coordinator Delete Failure With Rollback EIO Releases Lease & Reconciles
    // =========================================================================

    @Test
    fun testR8_35_coordinatorDeleteFailureWithRollbackEioReleasesLeaseAndReconciles() {
        val dir = makeTempDir("R8_35D")
        try {
            val fs = InterceptingTripFileSystem()
            val localStore = TripRecorderStore(dir, underlyingFileSystem = fs)
            val outbox = TripSyncOutboxStore(dir, fs)
            val scope = "scope-r8-35d"
            val sid = "trip-r8-35d"

            localStore.save(makeTrip(id = sid), bypassMinimumDistance = true, notifySyncHooks = false)
            val binding = TripCloudBindingState(initialScopeId = scope)
            val coordinator = TripDraftCoordinator(CustomRideSessionHub(), localStore)
            coordinator.setCloudDeletionTransactionHooks(outbox.makeCloudDeletionTransactionHooks(binding))

            val markerFile = localDeletionMarkerFile(dir, sid)
            val pendingFile = pendingDeletionFileFor(outbox, sid, scope)

            // Inject Step 2 local deletion marker write EIO (enters Coordinator rollback branch at L1187)
            // AND removeItem EIO on .pending so rollback throws EIO.
            fs.failWriteAtomic = { file ->
                if (file.canonicalPath == markerFile.canonicalPath) IOException("EIO: simulated Step 2 marker write failure") else null
            }
            fs.failRemoveItem = { file ->
                if (file.canonicalPath == pendingFile.canonicalPath) IOException("EIO: simulated rollback removeItem failure") else null
            }

            val deleteResult = coordinator.deleteFormalTripSync(sid)
            fs.failWriteAtomic = null
            fs.failRemoveItem = null

            assertTrue("R8-35(D): Coordinator deleteFormalTripSync must fail on Step 2 marker EIO", deleteResult.isFailure)
            assertTrue("R8-35(D): .pending file remains on disk because rollback removeItem failed", pendingFile.exists())
            assertFalse(
                "R8-35(D): Coordinator rollback EIO must NOT leak active lease",
                outbox.isActivePreparedTransaction(sid, scope)
            )

            // Reconcile after fault clears must recover and clean up the residual .pending file
            val rec = outbox.reconcilePreparedDeletions(scope, localStore, nowSec = 2000.0)
            assertTrue("R8-35(D): reconcile must succeed", rec is TripOutboxReadOutcome.Loaded)
            assertNull("R8-35(D): reconcile must clear residual .pending entry", readLoadedEntry(outbox, scope, sid))
            assertFalse("R8-35(D): residual .pending file must be cleaned up", pendingFile.exists())
        } finally {
            dir.deleteRecursively()
        }
    }
}

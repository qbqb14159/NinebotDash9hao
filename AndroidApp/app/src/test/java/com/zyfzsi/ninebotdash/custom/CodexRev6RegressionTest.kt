// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.io.IOException
import java.nio.file.Files

/**
 * Codex Rev 6 Independent Audit P0 Regression Tests for Android
 * (1:1 parity with Swift `CodexRev6RegressionTests.swift`).
 *
 * - R6-01 (P0): Once Step 2 (`Deleted/<sid>.deleted`) succeeds, Step 3 (`recorderStore.delete`)
 *   failure MUST NEVER roll back `PREPARING`, even when re-reading `Deleted/<sid>.deleted`
 *   simultaneously fails with `EIO` (double-EIO fault). Covers both `deleteFormalTrip*` and
 *   `discardDraft*(forceDiscardWholeTrip = true)`.
 * - R6-02a (P0): Idempotent repeat deletion / `ENOSPC` on retry MUST NEVER overwrite or roll back
 *   an existing unfinished `PREPARING`/`COMMITTED` outbox record or its original attributed
 *   `Deleted/<sid>.deleted` marker.
 * - R6-02b (P0): Unbinding or switching folders after a failed Step 3 deletion and retrying MUST
 *   preserve the original folder's deletion attribution and promote its `PREPARING` transaction
 *   so rebinding the original folder completes remote deletion via both `syncNow` and `drainOutbox`
 *   with zero resurrection.
 *
 * Zero `Thread.sleep` calls. All cold-start recovery checks construct fresh Store / Outbox / Coordinator instances.
 */
class CodexRev6RegressionTest {

    // =========================================================================
    // Fault-Injecting FileSystem & Helpers
    // =========================================================================

    private class FaultingFileSystem : TripFileSystem {
        private val base = DefaultTripFileSystem()
        private val lock = Any()

        @Volatile var failReadData: ((File) -> Throwable?)? = null
        @Volatile var failWriteAtomic: ((File) -> Throwable?)? = null
        @Volatile var failRemoveItem: ((File) -> Throwable?)? = null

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

    private fun makeTempDir(label: String): File =
        Files.createTempDirectory("NinebotDashRev6_${label}_").toFile()

    private fun makeTrip(
        id: String,
        startedAtSec: Double = 1_766_000_000.0,
        note: String = "rev6-trip",
        updatedAtSec: Double? = null
    ): RecordedTrip {
        val summary = CustomTripArchiveSummary(
            id = id,
            startedAt = startedAtSec,
            endedAt = startedAtSec + 600.0,
            distanceKm = 7.2,
            durationSec = 600.0,
            maxSpeedKmh = 45.0,
            avgSpeedKmh = 36.0,
            peakPowerWatts = 2600.0,
            peakRegenWatts = 480.0,
            consumedWh = 210.0,
            regenWh = 28.0,
            avgWhPerKm = 25.3,
            maxCellDeltaMv = 12,
            maxCellTempC = 32.0,
            maxMosTempC = 43.0,
            archiveReason = "manual",
            note = note,
            updatedAt = updatedAtSec ?: (startedAtSec + 600.0)
        )
        val points = listOf(
            TripTrackPoint(timestamp = startedAtSec, latitude = 31.2304, longitude = 121.4737, altitudeMeters = 10.0, speedKmh = 22.0),
            TripTrackPoint(timestamp = startedAtSec + 300.0, latitude = 31.2355, longitude = 121.4810, altitudeMeters = 15.0, speedKmh = 40.0),
            TripTrackPoint(timestamp = startedAtSec + 600.0, latitude = 31.2410, longitude = 121.4870, altitudeMeters = 12.0, speedKmh = 20.0)
        )
        return RecordedTrip(summary = summary, trackPoints = points)
    }

    private fun pendingDeletionFileFor(outbox: TripSyncOutboxStore, sessionId: String, scopeId: String): File =
        File(outbox.pendingDeletionsDir(scopeId), "${TripFolderSyncEngine.sanitizeSessionId(sessionId)}.${TripSyncOutboxStore.PENDING_EXT}")

    private fun assertColdStartDeletesRemoteWithoutResurrection(
        localDir: File,
        folderA: File,
        backendA: FileSyncFolderBackend,
        scopeA: String,
        sid: String,
        useDrain: Boolean
    ) {
        val s2 = TripRecorderStore(localDir)
        val o2 = TripSyncOutboxStore(localDir)
        val c2 = TripDraftCoordinator(CustomRideSessionHub(), s2)
        c2.performStartupRecoverySync(nowSec = 1_766_000_720.0)

        if (useDrain) {
            val drainA = TripFolderSyncEngine.drainOutbox(s2, backendA, o2, scopeA, nowSec = 1_766_000_730.0)
            assertEquals("Expected 0 drain failures", 0, drainA.failedCount)
            assertEquals("Remote trip must be deleted via drainOutbox", 1, drainA.pushedDeletions)
        } else {
            val syncA = TripFolderSyncEngine.syncNow(s2, backendA, o2, scopeA, nowSec = 1_766_000_730.0)
            assertEquals("Expected 0 sync failures", 0, syncA.failedCount)
            assertEquals("Remote trip must be deleted via syncNow", 1, syncA.deletedRemoteCount)
        }

        assertTrue("Remote folder must have no trip", TripRecorderStore(folderA).loadAll().isEmpty())
        assertTrue("Remote tombstone must exist", backendA.hasTombstone(sid))

        // Follow-up syncNow guarantees zero local resurrection
        val followUp = TripFolderSyncEngine.syncNow(s2, backendA, o2, scopeA, nowSec = 1_766_000_740.0)
        assertEquals("Follow-up sync must not resurrect deleted trip", 0, followUp.pulledCount)
        assertTrue("Local store must remain empty after follow-up sync", s2.loadAll().isEmpty())
    }

    // =========================================================================
    // R6-01 (P0): Double-EIO (Step 3 EIO + Marker Read EIO) Never Rolls Back
    // =========================================================================

    @Test
    fun r6_01_01_doubleEIO_formalDelete_neverRollsBack_coldStartDeletesRemoteWithoutResurrection() {
        for (useDrain in listOf(false, true)) {
            val localDir = makeTempDir("R6_01_01_Local_$useDrain")
            val folderA = makeTempDir("R6_01_01_FolderA_$useDrain")
            try {
                val sid = "r6-01-formal-double-ioerr-$useDrain"
                val trip = makeTrip(id = sid)
                val backendA = FileSyncFolderBackend(folderA)
                val scopeA = TripSyncOutboxStore.scopeIdFor(backendA.scopeKey)

                run {
                    val fs = FaultingFileSystem()
                    val s1 = TripRecorderStore(localDir, underlyingFileSystem = fs)
                    val o1 = TripSyncOutboxStore(localDir, fs)
                    val bindingA = TripCloudBindingState(initialScopeId = scopeA)
                    val c1 = TripDraftCoordinator(CustomRideSessionHub(), s1)
                    c1.setCloudDeletionTransactionHooks(o1.makeCloudDeletionTransactionHooks(bindingA))

                    s1.save(trip, bypassMinimumDistance = true, notifySyncHooks = false)
                    TripFolderSyncEngine.pushTrip(trip, backendA)

                    var markerWritten = false
                    fs.failWriteAtomic = { file ->
                        if (file.parentFile?.name == "Deleted" && file.name.endsWith(".deleted")) {
                            markerWritten = true
                        }
                        null
                    }
                    fs.failRemoveItem = { file ->
                        if (file.name.startsWith("trip_")) IOException("EIO: simulated Step 3 formal delete failure") else null
                    }
                    fs.failReadData = { file ->
                        if (markerWritten && file.parentFile?.name == "Deleted" && file.name.endsWith(".deleted")) {
                            IOException("EIO: simulated marker read failure")
                        } else {
                            null
                        }
                    }

                    val res = c1.deleteFormalTripSync(sid)
                    assertTrue("Expected Step 3 EIO failure", res.isFailure)

                    fs.failReadData = null
                    fs.failRemoveItem = null
                    fs.failWriteAtomic = null

                    val pendingFile = pendingDeletionFileFor(o1, sid, scopeA)
                    assertTrue("R6-01: PREPARING MUST NOT be rolled back on double EIO", pendingFile.exists())
                    val markerFile = File(File(localDir, "Deleted"), "$sid.deleted")
                    assertTrue("Deleted/<sid>.deleted must remain on disk", markerFile.exists())
                }

                assertColdStartDeletesRemoteWithoutResurrection(localDir, folderA, backendA, scopeA, sid, useDrain)
            } finally {
                localDir.deleteRecursively()
                folderA.deleteRecursively()
            }
        }
    }

    @Test
    fun r6_01_02_doubleEIO_wholeTripDiscard_neverRollsBack_coldStartDeletesRemoteWithoutResurrection() {
        for (useDrain in listOf(false, true)) {
            val localDir = makeTempDir("R6_01_02_Local_$useDrain")
            val folderA = makeTempDir("R6_01_02_FolderA_$useDrain")
            try {
                val sid = "r6-01-discard-double-ioerr-$useDrain"
                val trip = makeTrip(id = sid)
                val backendA = FileSyncFolderBackend(folderA)
                val scopeA = TripSyncOutboxStore.scopeIdFor(backendA.scopeKey)

                run {
                    val fs = FaultingFileSystem()
                    val s1 = TripRecorderStore(localDir, underlyingFileSystem = fs)
                    val o1 = TripSyncOutboxStore(localDir, fs)
                    val bindingA = TripCloudBindingState(initialScopeId = scopeA)
                    val c1 = TripDraftCoordinator(CustomRideSessionHub(), s1)
                    c1.setCloudDeletionTransactionHooks(o1.makeCloudDeletionTransactionHooks(bindingA))

                    s1.save(trip, bypassMinimumDistance = true, notifySyncHooks = false)
                    TripFolderSyncEngine.pushTrip(trip, backendA)

                    var markerWritten = false
                    fs.failWriteAtomic = { file ->
                        if (file.parentFile?.name == "Deleted" && file.name.endsWith(".deleted")) {
                            markerWritten = true
                        }
                        null
                    }
                    fs.failRemoveItem = { file ->
                        if (file.name.startsWith("trip_")) IOException("EIO: simulated Step 3 formal delete failure") else null
                    }
                    fs.failReadData = { file ->
                        if (markerWritten && file.parentFile?.name == "Deleted" && file.name.endsWith(".deleted")) {
                            IOException("EIO: simulated marker read failure")
                        } else {
                            null
                        }
                    }

                    val res = c1.discardDraftSync(sid, forceDiscardWholeTrip = true)
                    assertTrue("Expected Step 3 EIO failure on whole-trip discard", res.isFailure)

                    fs.failReadData = null
                    fs.failRemoveItem = null
                    fs.failWriteAtomic = null

                    val pendingFile = pendingDeletionFileFor(o1, sid, scopeA)
                    assertTrue("R6-01: whole-trip discard MUST NOT roll back PREPARING on double EIO", pendingFile.exists())
                }

                assertColdStartDeletesRemoteWithoutResurrection(localDir, folderA, backendA, scopeA, sid, useDrain)
            } finally {
                localDir.deleteRecursively()
                folderA.deleteRecursively()
            }
        }
    }

    // =========================================================================
    // R6-02a (P0): Retry ENOSPC Preserves Original Pending Deletion & Marker
    // =========================================================================

    @Test
    fun r6_02a_01_retryENOSPC_formalDelete_preservesOriginalPreparingAndMarker() {
        for (useDrain in listOf(false, true)) {
            val localDir = makeTempDir("R6_02a_01_Local_$useDrain")
            val folderA = makeTempDir("R6_02a_01_FolderA_$useDrain")
            try {
                val sid = "r6-02a-formal-diskfull-$useDrain"
                val trip = makeTrip(id = sid)
                val backendA = FileSyncFolderBackend(folderA)
                val scopeA = TripSyncOutboxStore.scopeIdFor(backendA.scopeKey)

                run {
                    val fs = FaultingFileSystem()
                    val s1 = TripRecorderStore(localDir, underlyingFileSystem = fs)
                    val o1 = TripSyncOutboxStore(localDir, fs)
                    val bindingA = TripCloudBindingState(initialScopeId = scopeA)
                    val c1 = TripDraftCoordinator(CustomRideSessionHub(), s1)
                    c1.setCloudDeletionTransactionHooks(o1.makeCloudDeletionTransactionHooks(bindingA))

                    s1.save(trip, bypassMinimumDistance = true, notifySyncHooks = false)
                    TripFolderSyncEngine.pushTrip(trip, backendA)

                    // Attempt 1: Step 1.5 & Step 2 succeed, Step 3 fails with EIO.
                    fs.failRemoveItem = { file ->
                        if (file.name.startsWith("trip_")) IOException("EIO: simulated Step 3 failure") else null
                    }
                    assertTrue(c1.deleteFormalTripSync(sid).isFailure)

                    val pendingFile = pendingDeletionFileFor(o1, sid, scopeA)
                    val markerFile = File(File(localDir, "Deleted"), "$sid.deleted")
                    val origPendingBytes = pendingFile.readBytes()
                    val origMarkerBytes = markerFile.readBytes()

                    // Attempt 2 (retry in same scope): Step 2 hits ENOSPC.
                    fs.failRemoveItem = null
                    fs.failWriteAtomic = { file ->
                        if (file.parentFile?.name == "Deleted") IOException("ENOSPC: No space left on device") else null
                    }
                    assertTrue(c1.deleteFormalTripSync(sid).isFailure)

                    assertArrayEquals("R6-02a: Retry ENOSPC must preserve original PREPARING intact", origPendingBytes, pendingFile.readBytes())
                    assertArrayEquals("R6-02a: Retry ENOSPC must preserve original Deleted/<sid>.deleted intact", origMarkerBytes, markerFile.readBytes())
                }

                assertColdStartDeletesRemoteWithoutResurrection(localDir, folderA, backendA, scopeA, sid, useDrain)
            } finally {
                localDir.deleteRecursively()
                folderA.deleteRecursively()
            }
        }
    }

    @Test
    fun r6_02a_02_retryENOSPC_wholeTripDiscard_preservesOriginalPreparingAndMarker() {
        for (useDrain in listOf(false, true)) {
            val localDir = makeTempDir("R6_02a_02_Local_$useDrain")
            val folderA = makeTempDir("R6_02a_02_FolderA_$useDrain")
            try {
                val sid = "r6-02a-discard-diskfull-$useDrain"
                val trip = makeTrip(id = sid)
                val backendA = FileSyncFolderBackend(folderA)
                val scopeA = TripSyncOutboxStore.scopeIdFor(backendA.scopeKey)

                run {
                    val fs = FaultingFileSystem()
                    val s1 = TripRecorderStore(localDir, underlyingFileSystem = fs)
                    val o1 = TripSyncOutboxStore(localDir, fs)
                    val bindingA = TripCloudBindingState(initialScopeId = scopeA)
                    val c1 = TripDraftCoordinator(CustomRideSessionHub(), s1)
                    c1.setCloudDeletionTransactionHooks(o1.makeCloudDeletionTransactionHooks(bindingA))

                    s1.save(trip, bypassMinimumDistance = true, notifySyncHooks = false)
                    TripFolderSyncEngine.pushTrip(trip, backendA)

                    fs.failRemoveItem = { file ->
                        if (file.name.startsWith("trip_")) IOException("EIO: simulated Step 3 failure") else null
                    }
                    assertTrue(c1.discardDraftSync(sid, forceDiscardWholeTrip = true).isFailure)

                    val pendingFile = pendingDeletionFileFor(o1, sid, scopeA)
                    val markerFile = File(File(localDir, "Deleted"), "$sid.deleted")
                    val origPendingBytes = pendingFile.readBytes()
                    val origMarkerBytes = markerFile.readBytes()

                    fs.failRemoveItem = null
                    fs.failWriteAtomic = { file ->
                        if (file.parentFile?.name == "Deleted") IOException("ENOSPC: No space left on device") else null
                    }
                    assertTrue(c1.discardDraftSync(sid, forceDiscardWholeTrip = true).isFailure)

                    assertArrayEquals("R6-02a whole-trip discard must preserve original PREPARING", origPendingBytes, pendingFile.readBytes())
                    assertArrayEquals("R6-02a whole-trip discard must preserve original marker", origMarkerBytes, markerFile.readBytes())
                }

                assertColdStartDeletesRemoteWithoutResurrection(localDir, folderA, backendA, scopeA, sid, useDrain)
            } finally {
                localDir.deleteRecursively()
                folderA.deleteRecursively()
            }
        }
    }

    // =========================================================================
    // R6-02b (P0): Unbind / Switch Folder Then Retry Preserves Original Scope
    // =========================================================================

    @Test
    fun r6_02b_01_unbindThenRetry_formalDelete_rebindDeletesRemoteWithoutResurrection() {
        for (useDrain in listOf(false, true)) {
            val localDir = makeTempDir("R6_02b_01_Local_$useDrain")
            val folderA = makeTempDir("R6_02b_01_FolderA_$useDrain")
            try {
                val sid = "r6-02b-unbind-formal-$useDrain"
                val trip = makeTrip(id = sid)
                val backendA = FileSyncFolderBackend(folderA)
                val scopeA = TripSyncOutboxStore.scopeIdFor(backendA.scopeKey)

                run {
                    val fs = FaultingFileSystem()
                    val s1 = TripRecorderStore(localDir, underlyingFileSystem = fs)
                    val o1 = TripSyncOutboxStore(localDir, fs)
                    val binding = TripCloudBindingState(initialScopeId = scopeA)
                    val c1 = TripDraftCoordinator(CustomRideSessionHub(), s1)
                    c1.setCloudDeletionTransactionHooks(o1.makeCloudDeletionTransactionHooks(binding))

                    s1.save(trip, bypassMinimumDistance = true, notifySyncHooks = false)
                    TripFolderSyncEngine.pushTrip(trip, backendA)

                    fs.failRemoveItem = { file ->
                        if (file.name.startsWith("trip_")) IOException("EIO: simulated Step 3 failure") else null
                    }
                    assertTrue(c1.deleteFormalTripSync(sid).isFailure)

                    // Unbind Folder A, then retry delete (succeeds locally).
                    binding.update(newScopeId = null)
                    fs.failRemoveItem = null
                    assertTrue("Unbound retry delete must succeed", c1.deleteFormalTripSync(sid).isSuccess)
                    assertTrue(s1.loadAll().isEmpty())
                }

                assertColdStartDeletesRemoteWithoutResurrection(localDir, folderA, backendA, scopeA, sid, useDrain)
            } finally {
                localDir.deleteRecursively()
                folderA.deleteRecursively()
            }
        }
    }

    @Test
    fun r6_02b_02_switchFolderThenRetry_formalDelete_rebindDeletesRemoteWithoutResurrection() {
        for (useDrain in listOf(false, true)) {
            val localDir = makeTempDir("R6_02b_02_Local_$useDrain")
            val folderA = makeTempDir("R6_02b_02_FolderA_$useDrain")
            val folderB = makeTempDir("R6_02b_02_FolderB_$useDrain")
            try {
                val sid = "r6-02b-switch-formal-$useDrain"
                val trip = makeTrip(id = sid)
                val backendA = FileSyncFolderBackend(folderA)
                val backendB = FileSyncFolderBackend(folderB)
                val scopeA = TripSyncOutboxStore.scopeIdFor(backendA.scopeKey)
                val scopeB = TripSyncOutboxStore.scopeIdFor(backendB.scopeKey)

                run {
                    val fs = FaultingFileSystem()
                    val s1 = TripRecorderStore(localDir, underlyingFileSystem = fs)
                    val o1 = TripSyncOutboxStore(localDir, fs)
                    val binding = TripCloudBindingState(initialScopeId = scopeA)
                    val c1 = TripDraftCoordinator(CustomRideSessionHub(), s1)
                    c1.setCloudDeletionTransactionHooks(o1.makeCloudDeletionTransactionHooks(binding))

                    s1.save(trip, bypassMinimumDistance = true, notifySyncHooks = false)
                    TripFolderSyncEngine.pushTrip(trip, backendA)

                    fs.failRemoveItem = { file ->
                        if (file.name.startsWith("trip_")) IOException("EIO: simulated Step 3 failure") else null
                    }
                    assertTrue(c1.deleteFormalTripSync(sid).isFailure)

                    // Switch to Folder B. Attempt 2 still fails at Step 3 -> Folder B rolled back, Folder A preserved.
                    binding.update(newScopeId = scopeB)
                    assertTrue(c1.deleteFormalTripSync(sid).isFailure)
                    assertFalse(
                        "Failed cross-scope retry should roll back Folder B's fresh PREPARING",
                        pendingDeletionFileFor(o1, sid, scopeB).exists()
                    )
                    assertTrue(
                        "Folder A's original PREPARING must remain intact",
                        pendingDeletionFileFor(o1, sid, scopeA).exists()
                    )

                    // Attempt 3 (still bound to B): Step 3 succeeds -> Folder A promoted to COMMITTED.
                    fs.failRemoveItem = null
                    assertTrue(c1.deleteFormalTripSync(sid).isSuccess)
                    assertTrue(s1.loadAll().isEmpty())
                }

                assertColdStartDeletesRemoteWithoutResurrection(localDir, folderA, backendA, scopeA, sid, useDrain)
            } finally {
                localDir.deleteRecursively()
                folderA.deleteRecursively()
                folderB.deleteRecursively()
            }
        }
    }

    @Test
    fun r6_02b_03_unbindAndSwitchFolderThenRetry_wholeTripDiscard_rebindDeletesRemoteWithoutResurrection() {
        for (switchToB in listOf(false, true)) {
            for (useDrain in listOf(false, true)) {
                val localDir = makeTempDir("R6_02b_03_Local_${switchToB}_$useDrain")
                val folderA = makeTempDir("R6_02b_03_FolderA_${switchToB}_$useDrain")
                val folderB = makeTempDir("R6_02b_03_FolderB_${switchToB}_$useDrain")
                try {
                    val sid = "r6-02b-discard-$switchToB-$useDrain"
                    val trip = makeTrip(id = sid)
                    val backendA = FileSyncFolderBackend(folderA)
                    val backendB = FileSyncFolderBackend(folderB)
                    val scopeA = TripSyncOutboxStore.scopeIdFor(backendA.scopeKey)
                    val scopeB = TripSyncOutboxStore.scopeIdFor(backendB.scopeKey)

                    run {
                        val fs = FaultingFileSystem()
                        val s1 = TripRecorderStore(localDir, underlyingFileSystem = fs)
                        val o1 = TripSyncOutboxStore(localDir, fs)
                        val binding = TripCloudBindingState(initialScopeId = scopeA)
                        val c1 = TripDraftCoordinator(CustomRideSessionHub(), s1)
                        c1.setCloudDeletionTransactionHooks(o1.makeCloudDeletionTransactionHooks(binding))

                        s1.save(trip, bypassMinimumDistance = true, notifySyncHooks = false)
                        TripFolderSyncEngine.pushTrip(trip, backendA)

                        fs.failRemoveItem = { file ->
                            if (file.name.startsWith("trip_")) IOException("EIO: simulated Step 3 failure") else null
                        }
                        assertTrue(c1.discardDraftSync(sid, forceDiscardWholeTrip = true).isFailure)

                        binding.update(newScopeId = if (switchToB) scopeB else null)
                        fs.failRemoveItem = null
                        assertTrue(c1.discardDraftSync(sid, forceDiscardWholeTrip = true).isSuccess)
                        assertTrue(s1.loadAll().isEmpty())
                    }

                    assertColdStartDeletesRemoteWithoutResurrection(localDir, folderA, backendA, scopeA, sid, useDrain)
                } finally {
                    localDir.deleteRecursively()
                    folderA.deleteRecursively()
                    folderB.deleteRecursively()
                }
            }
        }
    }

    // =========================================================================
    // Control Group: Fresh Step 2 Failure Rolls Back & Preserves Remote
    // =========================================================================

    @Test
    fun r6_control_freshStep2ENOSPC_rollsBackPreparingAndPreservesLocalAndRemote() {
        for (useDrain in listOf(false, true)) {
            val localDir = makeTempDir("R6_Control_Local_$useDrain")
            val folderA = makeTempDir("R6_Control_FolderA_$useDrain")
            try {
                val sid = "r6-control-fresh-diskfull-$useDrain"
                val trip = makeTrip(id = sid, note = "control-preserved")
                val expectedHash = TripFolderSyncEngine.canonicalContentHashHex(trip)
                val backendA = FileSyncFolderBackend(folderA)
                val scopeA = TripSyncOutboxStore.scopeIdFor(backendA.scopeKey)

                run {
                    val fs = FaultingFileSystem()
                    val s1 = TripRecorderStore(localDir, underlyingFileSystem = fs)
                    val o1 = TripSyncOutboxStore(localDir, fs)
                    val binding = TripCloudBindingState(initialScopeId = scopeA)
                    val c1 = TripDraftCoordinator(CustomRideSessionHub(), s1)
                    c1.setCloudDeletionTransactionHooks(o1.makeCloudDeletionTransactionHooks(binding))

                    s1.save(trip, bypassMinimumDistance = true, notifySyncHooks = false)
                    TripFolderSyncEngine.pushTrip(trip, backendA)

                    fs.failWriteAtomic = { file ->
                        if (file.parentFile?.name == "Deleted") IOException("ENOSPC: No space left on device") else null
                    }
                    assertTrue(c1.deleteFormalTripSync(sid).isFailure)

                    assertFalse("Fresh Step 2 failure MUST roll back PREPARING", pendingDeletionFileFor(o1, sid, scopeA).exists())
                    assertEquals("Local trip must remain intact", 1, s1.loadAll().size)
                }

                val s2 = TripRecorderStore(localDir)
                val o2 = TripSyncOutboxStore(localDir)
                val c2 = TripDraftCoordinator(CustomRideSessionHub(), s2)
                c2.performStartupRecoverySync(nowSec = 1_766_000_720.0)

                if (useDrain) {
                    val drainA = TripFolderSyncEngine.drainOutbox(s2, backendA, o2, scopeA, nowSec = 1_766_000_730.0)
                    assertEquals(0, drainA.pushedDeletions)
                } else {
                    val syncA = TripFolderSyncEngine.syncNow(s2, backendA, o2, scopeA, nowSec = 1_766_000_730.0)
                    assertEquals(0, syncA.deletedRemoteCount)
                }

                val remoteTrips = TripRecorderStore(folderA).loadAll()
                assertEquals(1, remoteTrips.size)
                assertEquals(expectedHash, TripFolderSyncEngine.canonicalContentHashHex(remoteTrips.first()))
                assertFalse(backendA.hasTombstone(sid))
            } finally {
                localDir.deleteRecursively()
                folderA.deleteRecursively()
            }
        }
    }
}

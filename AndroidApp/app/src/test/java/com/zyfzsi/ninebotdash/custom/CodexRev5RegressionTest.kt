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
 * Codex Rev 5 Phase 2A Regression Tests for Android (1:1 parity with Swift `CodexRev5RegressionTests.swift`).
 *
 * - R5-01 (P0, 9 cases): `PREPARING` transactions MUST NEVER upgrade to `COMMITTED` solely because the local
 *   formal trip file is absent (e.g. deleted by another folder's sync or missing for any reason). Cloud deletion
 *   requires matching durable local deletion intent `(scopeId, sessionId, transactionId, stage == "local_delete_intent")`.
 * - R5-02 (P0, 8 cases): Startup recovery, sync reconciliation, import protection, and backup export MUST share
 *   strict content validation of `Deleted/<sessionId>.deleted`. Corrupted / unreadable / mismatched markers
 *   MUST fail closed across all cold-start execution orders (A/B/C), with or without `PREPARING`, preserving
 *   local/cloud data, `PREPARING` state, and corrupted evidence.
 *
 * Zero `Thread.sleep` calls. All cold-start scenarios construct fresh Store / Outbox / Coordinator instances.
 */
class CodexRev5RegressionTest {

    // =========================================================================
    // Fault-Injecting FileSystem & Helpers
    // =========================================================================

    private class FaultingFileSystem : TripFileSystem {
        private val base = DefaultTripFileSystem()
        private val lock = Any()

        @Volatile
        var overrideFileExists: ((File) -> Boolean?)? = null

        @Volatile
        var overrideProbeFileExistence: ((File) -> FileExistenceOutcome?)? = null

        @Volatile
        var failContentsOfDirectory: ((File) -> IOException?)? = null

        @Volatile
        var failReadData: ((File) -> IOException?)? = null

        @Volatile
        var failWriteAtomic: ((File) -> IOException?)? = null

        @Volatile
        var failRemoveItem: ((File) -> IOException?)? = null

        override fun createDirectory(dir: File, fileProtection: Boolean) {
            base.createDirectory(dir, fileProtection)
        }

        override fun writeAtomic(data: ByteArray, to: File, fileProtection: Boolean) {
            synchronized(lock) { failWriteAtomic }?.invoke(to)?.let { throw it }
            base.writeAtomic(data, to, fileProtection)
        }

        override fun appendAndSync(data: ByteArray, to: File, fileProtection: Boolean) {
            base.appendAndSync(data, to, fileProtection)
        }

        override fun truncateFile(file: File, toLength: Long) {
            base.truncateFile(file, toLength)
        }

        override fun readData(from: File): ByteArray {
            synchronized(lock) { failReadData }?.invoke(from)?.let { throw it }
            return base.readData(from)
        }

        override fun contentsOfDirectory(dir: File): List<File> {
            synchronized(lock) { failContentsOfDirectory }?.invoke(dir)?.let { throw it }
            return base.contentsOfDirectory(dir)
        }

        override fun probeFileExistence(file: File): FileExistenceOutcome {
            synchronized(lock) { overrideProbeFileExistence }?.invoke(file)?.let { return it }
            return base.probeFileExistence(file)
        }

        override fun fileExists(file: File): Boolean {
            synchronized(lock) { overrideFileExists }?.invoke(file)?.let { return it }
            return super.fileExists(file)
        }

        override fun removeItem(file: File) {
            synchronized(lock) { failRemoveItem }?.invoke(file)?.let { throw it }
            base.removeItem(file)
        }

        override fun moveItem(from: File, to: File) {
            base.moveItem(from, to)
        }
    }

    private fun makeTempDir(label: String): File {
        return Files.createTempDirectory("NinebotDashRev5_${label}_").toFile()
    }

    private fun makeTrip(
        id: String,
        startedAt: Double = 1_765_000_000.0,
        note: String = "precious-trip",
        updatedAt: Double? = null
    ): RecordedTrip {
        val endedAt = startedAt + 600.0
        val summary = CustomTripArchiveSummary(
            id = id,
            startedAt = startedAt,
            endedAt = endedAt,
            distanceKm = 6.8,
            durationSec = 600.0,
            maxSpeedKmh = 42.0,
            avgSpeedKmh = 34.0,
            peakPowerWatts = 2500.0,
            peakRegenWatts = 450.0,
            consumedWh = 200.0,
            regenWh = 25.0,
            avgWhPerKm = 25.7,
            maxCellDeltaMv = 14,
            maxCellTempC = 33.0,
            maxMosTempC = 44.0,
            archiveReason = "manual",
            note = note,
            updatedAt = updatedAt ?: endedAt
        )
        val points = listOf(
            TripTrackPoint(timestamp = startedAt, latitude = 31.2304, longitude = 121.4737, altitudeMeters = 10.0, speedKmh = 20.0),
            TripTrackPoint(timestamp = startedAt + 300.0, latitude = 31.2355, longitude = 121.4810, altitudeMeters = 15.0, speedKmh = 38.0),
            TripTrackPoint(timestamp = endedAt, latitude = 31.2410, longitude = 121.4870, altitudeMeters = 12.0, speedKmh = 18.0)
        )
        return RecordedTrip(
            schemaVersion = RecordedTrip.CURRENT_SCHEMA_VERSION,
            summary = summary,
            trackPoints = points
        )
    }

    private fun writeAttributedDeletedMarker(
        localDir: File,
        sessionId: String,
        scopeId: String,
        transactionId: String,
        deletedAt: Double = 1_765_000_100.0,
        stage: String = "local_delete_intent"
    ) {
        val deletedDir = File(localDir, TripFolderSyncEngine.DELETED_DIR_NAME).apply { mkdirs() }
        File(deletedDir, "$sessionId.${TripFolderSyncEngine.TOMBSTONE_EXT}").writeText(
            """{"sessionId":"$sessionId","deletedAt":$deletedAt,"scopeId":"$scopeId","transactionId":"$transactionId","stage":"$stage"}""",
            Charsets.UTF_8
        )
    }

    private fun assertRemoteTripIntact(
        expectedTrip: RecordedTrip,
        expectedHash: String,
        remoteDir: File,
        contextTag: String = ""
    ) {
        val prefix = if (contextTag.isEmpty()) "" else "[$contextTag] "
        val remoteTrips = TripRecorderStore(remoteDir).loadAll()
        assertEquals("${prefix}Remote folder must preserve the trip", 1, remoteTrips.size)
        assertEquals("${prefix}Remote trip content must be unchanged", expectedTrip, remoteTrips.first())
        assertEquals(
            "${prefix}Remote trip canonical hash must be unchanged",
            expectedHash,
            TripFolderSyncEngine.canonicalContentHashHex(remoteTrips.first())
        )
        val backend = FileSyncFolderBackend(remoteDir)
        assertFalse(
            "${prefix}Remote folder MUST NOT receive a deletion tombstone for ${expectedTrip.id}",
            backend.hasTombstone(expectedTrip.id)
        )
        assertFalse(
            "${prefix}Remote tombstone list MUST NOT contain ${expectedTrip.id}",
            expectedTrip.id in backend.listTombstoneSessionIds()
        )
    }

    // =========================================================================
    // R5-01 (P0, 9 Cases): Uncommitted PREPARING Must Never Upgrade on File Absence
    // =========================================================================

    /**
     * R5-01 #1 (Codex original repro):
     * A has PREPARING (no local Deleted/ marker) -> B syncs remote tombstone & deletes local formal file ->
     * A runs `syncNow` -> remote A's valid trip content & hash MUST remain intact with ZERO remote tombstone.
     */
    @Test
    fun r5_01_01_codexRepro_aPreparingWithoutLocalMarker_bDeletesLocal_aSyncNowPreservesRemoteA() {
        val localDir = makeTempDir("R5_01_01_Local")
        val folderA = makeTempDir("R5_01_01_FolderA")
        val folderB = makeTempDir("R5_01_01_FolderB")
        try {
            val sid = "r5-01-codex-repro"
            val tripA = makeTrip(id = sid, note = "folder-A-valid-original")
            val expectedHashA = TripFolderSyncEngine.canonicalContentHashHex(tripA)
            val backendA = FileSyncFolderBackend(folderA)
            val backendB = FileSyncFolderBackend(folderB)
            val scopeA = TripSyncOutboxStore.scopeIdFor(backendA.scopeKey)
            val scopeB = TripSyncOutboxStore.scopeIdFor(backendB.scopeKey)

            // Seed local + Folder A remote with valid tripA; Folder B has a remote deletion tombstone for sid.
            val store1 = TripRecorderStore(localDir)
            val outbox1 = TripSyncOutboxStore(localDir)
            store1.save(tripA, bypassMinimumDistance = true, notifySyncHooks = false)
            TripFolderSyncEngine.pushTrip(tripA, backendA)
            TripFolderSyncEngine.pushDeletion(sid, backendB, nowSec = 1_765_000_700.0)

            // A crashed after Step 1.5 (`preparePendingDeletion`), BEFORE Step 2 (`Deleted/` marker).
            outbox1.preparePendingDeletion(sid, scopeA, nowSec = 1_765_000_710.0, transactionId = "tx-a-uncommitted")

            // User switches to Folder B and syncs -> Folder B's tombstone deletes local formal file!
            val reportB = TripFolderSyncEngine.syncNow(
                localStore = store1,
                backend = backendB,
                outboxStore = outbox1,
                scopeId = scopeB,
                nowSec = 1_765_000_720.0
            )
            assertEquals(1, reportB.deletedLocalCount)
            assertTrue(store1.loadAll().isEmpty())

            // Now user switches back to Folder A and runs syncNow (fresh outbox simulates post-crash process).
            val store2 = TripRecorderStore(localDir)
            val outbox2 = TripSyncOutboxStore(localDir)
            val reportA = TripFolderSyncEngine.syncNow(
                localStore = store2,
                backend = backendA,
                outboxStore = outbox2,
                scopeId = scopeA,
                nowSec = 1_765_000_730.0
            )
            assertEquals(
                "Uncommitted A PREPARING MUST NOT delete Folder A remote",
                0,
                reportA.deletedRemoteCount
            )
            assertRemoteTripIntact(tripA, expectedHashA, folderA)
        } finally {
            localDir.deleteRecursively()
            folderA.deleteRecursively()
            folderB.deleteRecursively()
        }
    }

    /**
     * R5-01 #2: Same Codex repro via `drainOutbox`.
     */
    @Test
    fun r5_01_02_aPreparingWithoutLocalMarker_bDeletesLocal_aDrainOutboxPreservesRemoteA() {
        val localDir = makeTempDir("R5_01_02_Local")
        val folderA = makeTempDir("R5_01_02_FolderA")
        val folderB = makeTempDir("R5_01_02_FolderB")
        try {
            val sid = "r5-01-drain-repro"
            val tripA = makeTrip(id = sid, note = "folder-A-drain-intact")
            val expectedHashA = TripFolderSyncEngine.canonicalContentHashHex(tripA)
            val backendA = FileSyncFolderBackend(folderA)
            val backendB = FileSyncFolderBackend(folderB)
            val scopeA = TripSyncOutboxStore.scopeIdFor(backendA.scopeKey)
            val scopeB = TripSyncOutboxStore.scopeIdFor(backendB.scopeKey)

            val store1 = TripRecorderStore(localDir)
            val outbox1 = TripSyncOutboxStore(localDir)
            store1.save(tripA, bypassMinimumDistance = true, notifySyncHooks = false)
            TripFolderSyncEngine.pushTrip(tripA, backendA)
            TripFolderSyncEngine.pushDeletion(sid, backendB, nowSec = 1_765_000_700.0)
            outbox1.preparePendingDeletion(sid, scopeA, nowSec = 1_765_000_710.0, transactionId = "tx-a-drain")

            TripFolderSyncEngine.syncNow(store1, backendB, outbox1, scopeB, nowSec = 1_765_000_720.0)
            assertTrue(store1.loadAll().isEmpty())

            val store2 = TripRecorderStore(localDir)
            val outbox2 = TripSyncOutboxStore(localDir)
            val drainA = TripFolderSyncEngine.drainOutbox(
                localStore = store2,
                backend = backendA,
                outboxStore = outbox2,
                scopeId = scopeA,
                nowSec = 1_765_000_730.0
            )
            assertEquals(
                "drainOutbox MUST NOT upgrade uncommitted PREPARING on file absence",
                0,
                drainA.pushedDeletions
            )
            assertRemoteTripIntact(tripA, expectedHashA, folderA)
        } finally {
            localDir.deleteRecursively()
            folderA.deleteRecursively()
            folderB.deleteRecursively()
        }
    }

    /**
     * R5-01 #3: A PREPARING -> local file missing for other reason (e.g. external removal) ->
     * both `syncNow` and `drainOutbox` preserve remote A.
     */
    @Test
    fun r5_01_03_aPreparing_localFileMissingForOtherReason_aSyncNowAndDrainOutboxPreserveRemoteA() {
        for (useDrain in listOf(false, true)) {
            val localDir = makeTempDir("R5_01_03_Local_$useDrain")
            val folderA = makeTempDir("R5_01_03_FolderA_$useDrain")
            try {
                val sid = "r5-01-missing-local-$useDrain"
                val tripA = makeTrip(id = sid, note = "missing-local-must-not-delete-cloud")
                val expectedHashA = TripFolderSyncEngine.canonicalContentHashHex(tripA)
                val backendA = FileSyncFolderBackend(folderA)
                val scopeA = TripSyncOutboxStore.scopeIdFor(backendA.scopeKey)

                val store1 = TripRecorderStore(localDir)
                val outbox1 = TripSyncOutboxStore(localDir)
                store1.save(tripA, bypassMinimumDistance = true, notifySyncHooks = false)
                TripFolderSyncEngine.pushTrip(tripA, backendA)
                outbox1.preparePendingDeletion(sid, scopeA, nowSec = 1_765_000_710.0, transactionId = "tx-missing")

                // Local file disappears without any matching Deleted/ transaction intent.
                store1.delete(sid, notifySyncHooks = false)

                val store2 = TripRecorderStore(localDir)
                val outbox2 = TripSyncOutboxStore(localDir)
                if (useDrain) {
                    val report = TripFolderSyncEngine.drainOutbox(store2, backendA, outbox2, scopeA, nowSec = 1_765_000_730.0)
                    assertEquals(0, report.pushedDeletions)
                } else {
                    val report = TripFolderSyncEngine.syncNow(store2, backendA, outbox2, scopeA, nowSec = 1_765_000_730.0)
                    assertEquals(0, report.deletedRemoteCount)
                }
                assertRemoteTripIntact(tripA, expectedHashA, folderA, "useDrain=$useDrain")
            } finally {
                localDir.deleteRecursively()
                folderA.deleteRecursively()
            }
        }
    }

    /**
     * R5-01 #4: A PREPARING -> B deletes local -> cold restart (fresh Store/Outbox/Coordinator) ->
     * A `syncNow` & `drainOutbox` preserve remote A.
     */
    @Test
    fun r5_01_04_aPreparing_bDeletesLocal_coldRestart_aSyncNowAndDrainOutboxPreserveRemoteA() {
        for (useDrain in listOf(false, true)) {
            val localDir = makeTempDir("R5_01_04_Local_$useDrain")
            val folderA = makeTempDir("R5_01_04_FolderA_$useDrain")
            val folderB = makeTempDir("R5_01_04_FolderB_$useDrain")
            try {
                val sid = "r5-01-cold-restart-$useDrain"
                val tripA = makeTrip(id = sid, note = "cold-restart-preserved")
                val expectedHashA = TripFolderSyncEngine.canonicalContentHashHex(tripA)
                val backendA = FileSyncFolderBackend(folderA)
                val backendB = FileSyncFolderBackend(folderB)
                val scopeA = TripSyncOutboxStore.scopeIdFor(backendA.scopeKey)
                val scopeB = TripSyncOutboxStore.scopeIdFor(backendB.scopeKey)

                // Process 1: A prepares, then B deletes local.
                run {
                    val s1 = TripRecorderStore(localDir)
                    val o1 = TripSyncOutboxStore(localDir)
                    s1.save(tripA, bypassMinimumDistance = true, notifySyncHooks = false)
                    TripFolderSyncEngine.pushTrip(tripA, backendA)
                    TripFolderSyncEngine.pushDeletion(sid, backendB, nowSec = 1_765_000_700.0)
                    o1.preparePendingDeletion(sid, scopeA, nowSec = 1_765_000_710.0, transactionId = "tx-cold")
                    TripFolderSyncEngine.syncNow(s1, backendB, o1, scopeB, nowSec = 1_765_000_720.0)
                }

                // Process 2 (cold restart): fresh Store / Outbox / Coordinator
                val s2 = TripRecorderStore(localDir)
                val o2 = TripSyncOutboxStore(localDir)
                val c2 = TripDraftCoordinator(CustomRideSessionHub(), s2)
                c2.performStartupRecoverySync(nowSec = 1_765_000_725.0)

                if (useDrain) {
                    val report = TripFolderSyncEngine.drainOutbox(s2, backendA, o2, scopeA, nowSec = 1_765_000_730.0)
                    assertEquals(0, report.pushedDeletions)
                } else {
                    val report = TripFolderSyncEngine.syncNow(s2, backendA, o2, scopeA, nowSec = 1_765_000_730.0)
                    assertEquals(0, report.deletedRemoteCount)
                }
                assertRemoteTripIntact(tripA, expectedHashA, folderA, "useDrain=$useDrain")
            } finally {
                localDir.deleteRecursively()
                folderA.deleteRecursively()
                folderB.deleteRecursively()
            }
        }
    }

    /**
     * R5-01 #5: A PREPARING -> B deletes local then recreates same ID ->
     * A `syncNow` & `drainOutbox` preserve remote A.
     */
    @Test
    fun r5_01_05_aPreparing_bDeletesAndRecreatesSameId_aSyncNowAndDrainOutboxPreserveRemoteA() {
        for (useDrain in listOf(false, true)) {
            val localDir = makeTempDir("R5_01_05_Local_$useDrain")
            val folderA = makeTempDir("R5_01_05_FolderA_$useDrain")
            val folderB = makeTempDir("R5_01_05_FolderB_$useDrain")
            try {
                val sid = "r5-01-recreate-$useDrain"
                val tripA = makeTrip(id = sid, note = "original-A", updatedAt = 1_765_005_000.0)
                val expectedHashA = TripFolderSyncEngine.canonicalContentHashHex(tripA)
                val tripBRecreated = makeTrip(id = sid, note = "recreated-in-B-older", updatedAt = 1_765_001_000.0)
                val backendA = FileSyncFolderBackend(folderA)
                val backendB = FileSyncFolderBackend(folderB)
                val scopeA = TripSyncOutboxStore.scopeIdFor(backendA.scopeKey)
                val scopeB = TripSyncOutboxStore.scopeIdFor(backendB.scopeKey)

                val s1 = TripRecorderStore(localDir)
                val o1 = TripSyncOutboxStore(localDir)
                s1.save(tripA, bypassMinimumDistance = true, notifySyncHooks = false)
                TripFolderSyncEngine.pushTrip(tripA, backendA)
                TripFolderSyncEngine.pushDeletion(sid, backendB, nowSec = 1_765_000_700.0)
                o1.preparePendingDeletion(sid, scopeA, nowSec = 1_765_000_710.0, transactionId = "tx-recreate")

                // B deletes local, then recreates same ID locally
                TripFolderSyncEngine.syncNow(s1, backendB, o1, scopeB, nowSec = 1_765_000_720.0)
                assertTrue(s1.loadAll().isEmpty())
                s1.save(tripBRecreated, bypassMinimumDistance = true, notifySyncHooks = false)

                val s2 = TripRecorderStore(localDir)
                val o2 = TripSyncOutboxStore(localDir)
                if (useDrain) {
                    val report = TripFolderSyncEngine.drainOutbox(s2, backendA, o2, scopeA, nowSec = 1_765_000_730.0)
                    assertEquals(0, report.pushedDeletions)
                } else {
                    val report = TripFolderSyncEngine.syncNow(s2, backendA, o2, scopeA, nowSec = 1_765_000_730.0)
                    assertEquals(0, report.deletedRemoteCount)
                }
                assertRemoteTripIntact(tripA, expectedHashA, folderA, "useDrain=$useDrain")
            } finally {
                localDir.deleteRecursively()
                folderA.deleteRecursively()
                folderB.deleteRecursively()
            }
        }
    }

    /**
     * R5-01 #6: A reliably committed local delete intent (matching scopeId + txId + stage) ->
     * B syncs & startup recovery runs -> A recovers via BOTH `syncNow` and `drainOutbox`:
     * remote A is reliably deleted, local does NOT resurrect, and B is untouched.
     */
    @Test
    fun r5_01_06_aCommittedLocalDeleteIntent_bSyncs_aRecoversViaSyncNowAndDrainOutbox() {
        for (useDrain in listOf(false, true)) {
            val localDir = makeTempDir("R5_01_06_Local_$useDrain")
            val folderA = makeTempDir("R5_01_06_FolderA_$useDrain")
            val folderB = makeTempDir("R5_01_06_FolderB_$useDrain")
            try {
                val sid = "r5-01-committed-intent-$useDrain"
                val tripA = makeTrip(id = sid, note = "to-be-deleted-in-A")
                val tripB = makeTrip(id = sid, note = "precious-in-B", updatedAt = 1_765_009_000.0)
                val expectedHashB = TripFolderSyncEngine.canonicalContentHashHex(tripB)
                val backendA = FileSyncFolderBackend(folderA)
                val backendB = FileSyncFolderBackend(folderB)
                val scopeA = TripSyncOutboxStore.scopeIdFor(backendA.scopeKey)
                val scopeB = TripSyncOutboxStore.scopeIdFor(backendB.scopeKey)

                // Process 1: A executes Step 1.5 (PREPARING) + Step 2 (Deleted/ with scopeA+txA+stage) then crashes before Step 3.
                run {
                    val fs = FaultingFileSystem()
                    val s1 = TripRecorderStore(localDir, underlyingFileSystem = fs)
                    val o1 = TripSyncOutboxStore(localDir, fs)
                    val bindingA = TripCloudBindingState(initialScopeId = scopeA)
                    val c1 = TripDraftCoordinator(CustomRideSessionHub(), s1)
                    c1.setCloudDeletionTransactionHooks(o1.makeCloudDeletionTransactionHooks(bindingA))

                    s1.save(tripA, bypassMinimumDistance = true, notifySyncHooks = false)
                    TripFolderSyncEngine.pushTrip(tripA, backendA)
                    TripFolderSyncEngine.pushTrip(tripB, backendB)

                    fs.failRemoveItem = { file ->
                        if (file.name.startsWith("trip_")) IOException("EIO: simulated Step 3 formal delete failure") else null
                    }
                    val delRes = c1.deleteFormalTripSync(sid)
                    assertTrue("Expected Step 3 failure", delRes.isFailure)
                }

                // Process 2 (cold restart): Startup recovery runs while bound to B, then B syncs -> B MUST stay intact,
                // and A's transaction evidence MUST NOT be lost before A's outbox is committed!
                val s2 = TripRecorderStore(localDir)
                val o2 = TripSyncOutboxStore(localDir)
                val c2 = TripDraftCoordinator(CustomRideSessionHub(), s2)
                c2.performStartupRecoverySync(nowSec = 1_765_000_720.0)
                TripFolderSyncEngine.syncNow(s2, backendB, o2, scopeB, nowSec = 1_765_000_725.0)
                assertRemoteTripIntact(tripB, expectedHashB, folderB, "after-B-sync useDrain=$useDrain")

                // Process 3: Switch back to Folder A -> A recovers via syncNow or drainOutbox -> deletes remote A, 0 resurrection!
                val s3 = TripRecorderStore(localDir)
                val o3 = TripSyncOutboxStore(localDir)
                if (useDrain) {
                    val drainA = TripFolderSyncEngine.drainOutbox(s3, backendA, o3, scopeA, nowSec = 1_765_000_730.0)
                    assertEquals(0, drainA.failedCount)
                    assertEquals(1, drainA.pushedDeletions)
                } else {
                    val syncA = TripFolderSyncEngine.syncNow(s3, backendA, o3, scopeA, nowSec = 1_765_000_730.0)
                    assertEquals(0, syncA.failedCount)
                    assertEquals(1, syncA.deletedRemoteCount)
                }

                assertTrue(TripRecorderStore(folderA).loadAll().isEmpty())
                assertTrue(backendA.hasTombstone(sid))
                assertRemoteTripIntact(tripB, expectedHashB, folderB, "after-A-recover useDrain=$useDrain")

                // Follow-up syncNow on A guarantees 0 resurrection locally.
                val followUpA = TripFolderSyncEngine.syncNow(s3, backendA, o3, scopeA, nowSec = 1_765_000_740.0)
                assertEquals(0, followUpA.pulledCount)
                assertTrue(s3.loadAll().isEmpty())
            } finally {
                localDir.deleteRecursively()
                folderA.deleteRecursively()
                folderB.deleteRecursively()
            }
        }
    }

    /**
     * R5-01 #7: Local marker belongs to ANOTHER `transactionId` + formal file absent ->
     * `syncNow` & `drainOutbox` MUST NOT delete remote A.
     */
    @Test
    fun r5_01_07_localMarkerOtherTransactionId_formalAbsent_syncNowAndDrainOutboxPreserveRemoteA() {
        for (useDrain in listOf(false, true)) {
            val localDir = makeTempDir("R5_01_07_Local_$useDrain")
            val folderA = makeTempDir("R5_01_07_FolderA_$useDrain")
            try {
                val sid = "r5-01-other-tx-$useDrain"
                val tripA = makeTrip(id = sid, note = "other-tx-must-not-delete")
                val expectedHashA = TripFolderSyncEngine.canonicalContentHashHex(tripA)
                val backendA = FileSyncFolderBackend(folderA)
                val scopeA = TripSyncOutboxStore.scopeIdFor(backendA.scopeKey)

                TripFolderSyncEngine.pushTrip(tripA, backendA)
                val outbox1 = TripSyncOutboxStore(localDir)
                outbox1.preparePendingDeletion(sid, scopeA, nowSec = 1_765_000_710.0, transactionId = "tx-current-A")

                writeAttributedDeletedMarker(
                    localDir = localDir,
                    sessionId = sid,
                    scopeId = scopeA,
                    transactionId = "tx-different-old",
                    deletedAt = 1_765_000_100.0,
                    stage = "local_delete_intent"
                )

                val store2 = TripRecorderStore(localDir)
                val outbox2 = TripSyncOutboxStore(localDir)
                if (useDrain) {
                    val report = TripFolderSyncEngine.drainOutbox(store2, backendA, outbox2, scopeA, nowSec = 1_765_000_730.0)
                    assertEquals(0, report.pushedDeletions)
                } else {
                    val report = TripFolderSyncEngine.syncNow(store2, backendA, outbox2, scopeA, nowSec = 1_765_000_730.0)
                    assertEquals(0, report.deletedRemoteCount)
                }
                assertRemoteTripIntact(tripA, expectedHashA, folderA, "useDrain=$useDrain")
            } finally {
                localDir.deleteRecursively()
                folderA.deleteRecursively()
            }
        }
    }

    /**
     * R5-01 #8: Local marker belongs to ANOTHER `scopeId` + formal file absent ->
     * `syncNow` & `drainOutbox` MUST NOT delete remote A.
     */
    @Test
    fun r5_01_08_localMarkerOtherScopeId_formalAbsent_syncNowAndDrainOutboxPreserveRemoteA() {
        for (useDrain in listOf(false, true)) {
            val localDir = makeTempDir("R5_01_08_Local_$useDrain")
            val folderA = makeTempDir("R5_01_08_FolderA_$useDrain")
            val folderB = makeTempDir("R5_01_08_FolderB_$useDrain")
            try {
                val sid = "r5-01-other-scope-$useDrain"
                val tripA = makeTrip(id = sid, note = "other-scope-must-not-delete")
                val expectedHashA = TripFolderSyncEngine.canonicalContentHashHex(tripA)
                val backendA = FileSyncFolderBackend(folderA)
                val backendB = FileSyncFolderBackend(folderB)
                val scopeA = TripSyncOutboxStore.scopeIdFor(backendA.scopeKey)
                val scopeB = TripSyncOutboxStore.scopeIdFor(backendB.scopeKey)

                TripFolderSyncEngine.pushTrip(tripA, backendA)
                val outbox1 = TripSyncOutboxStore(localDir)
                outbox1.preparePendingDeletion(sid, scopeA, nowSec = 1_765_000_710.0, transactionId = "tx-shared-id")

                writeAttributedDeletedMarker(
                    localDir = localDir,
                    sessionId = sid,
                    scopeId = scopeB,
                    transactionId = "tx-shared-id",
                    deletedAt = 1_765_000_100.0,
                    stage = "local_delete_intent"
                )

                val store2 = TripRecorderStore(localDir)
                val outbox2 = TripSyncOutboxStore(localDir)
                if (useDrain) {
                    val report = TripFolderSyncEngine.drainOutbox(store2, backendA, outbox2, scopeA, nowSec = 1_765_000_730.0)
                    assertEquals(0, report.pushedDeletions)
                } else {
                    val report = TripFolderSyncEngine.syncNow(store2, backendA, outbox2, scopeA, nowSec = 1_765_000_730.0)
                    assertEquals(0, report.deletedRemoteCount)
                }
                assertRemoteTripIntact(tripA, expectedHashA, folderA, "useDrain=$useDrain")
            } finally {
                localDir.deleteRecursively()
                folderA.deleteRecursively()
                folderB.deleteRecursively()
            }
        }
    }

    /**
     * R5-01 #9: Only legacy unattributed marker (`{"sessionId":...,"deletedAt":...}`) exists + formal file absent ->
     * `syncNow` & `drainOutbox` MUST NOT upgrade PREPARING to COMMITTED or delete remote A.
     */
    @Test
    fun r5_01_09_legacyUnattributedMarkerOnly_formalAbsent_syncNowAndDrainOutboxPreserveRemoteA() {
        for (useDrain in listOf(false, true)) {
            val localDir = makeTempDir("R5_01_09_Local_$useDrain")
            val folderA = makeTempDir("R5_01_09_FolderA_$useDrain")
            try {
                val sid = "r5-01-legacy-only-$useDrain"
                val tripA = makeTrip(id = sid, note = "legacy-marker-must-not-upgrade-preparing")
                val expectedHashA = TripFolderSyncEngine.canonicalContentHashHex(tripA)
                val backendA = FileSyncFolderBackend(folderA)
                val scopeA = TripSyncOutboxStore.scopeIdFor(backendA.scopeKey)

                TripFolderSyncEngine.pushTrip(tripA, backendA)
                val outbox1 = TripSyncOutboxStore(localDir)
                outbox1.preparePendingDeletion(sid, scopeA, nowSec = 1_765_000_710.0, transactionId = "tx-legacy-guard")

                val deletedDir = File(localDir, TripFolderSyncEngine.DELETED_DIR_NAME).apply { mkdirs() }
                File(deletedDir, "$sid.${TripFolderSyncEngine.TOMBSTONE_EXT}").writeText(
                    """{"sessionId":"$sid","deletedAt":1765000100}""",
                    Charsets.UTF_8
                )

                val store2 = TripRecorderStore(localDir)
                val outbox2 = TripSyncOutboxStore(localDir)
                if (useDrain) {
                    val report = TripFolderSyncEngine.drainOutbox(store2, backendA, outbox2, scopeA, nowSec = 1_765_000_730.0)
                    assertEquals(0, report.pushedDeletions)
                } else {
                    val report = TripFolderSyncEngine.syncNow(store2, backendA, outbox2, scopeA, nowSec = 1_765_000_730.0)
                    assertEquals(0, report.deletedRemoteCount)
                }
                assertRemoteTripIntact(tripA, expectedHashA, folderA, "useDrain=$useDrain")
            } finally {
                localDir.deleteRecursively()
                folderA.deleteRecursively()
            }
        }
    }

    // =========================================================================
    // R5-02 (P0, 8 Cases): Startup Recovery & Sync Strict Marker Validation Matrix
    // =========================================================================

    private enum class ColdStartOrder {
        ORDER_A_SYNC_RECOVERY_SYNC,
        ORDER_B_RECOVERY_SYNC_RECOVERY,
        ORDER_C_DRAIN_RECOVERY_SYNC
    }

    /**
     * Runs the full R5-02 verification matrix for a given anomaly across:
     * - Order A (`syncNow -> startupRecovery -> syncNow`)
     * - Order B (`startupRecovery -> syncNow -> startupRecovery`)
     * - Order C (`drainOutbox -> startupRecovery -> syncNow`)
     * - Both `hasPreparing == false` and `hasPreparing == true`
     * Verifies every single invariant: local intact, cloud intact, 0 new remote tombstones,
     * `PREPARING` preserved when present, corrupted marker preserved on disk, explicit error reported,
     * and repeated execution idempotent.
     */
    private fun runR5_02Matrix(
        label: String,
        markerBytes: ByteArray?,
        configureFS: ((FaultingFileSystem, File) -> Unit)? = null
    ) {
        for (hasPreparing in listOf(false, true)) {
            for (order in ColdStartOrder.values()) {
                val tag = "${label}_prep${hasPreparing}_${order.name}"
                val localDir = makeTempDir("R5_02_${tag}_Local")
                val remoteDir = makeTempDir("R5_02_${tag}_Remote")
                try {
                    val sid = "r5-02-trip-$label"
                    val trip = makeTrip(id = sid, note = "must-never-be-deleted-$tag")
                    val expectedHash = TripFolderSyncEngine.canonicalContentHashHex(trip)
                    val remoteBackend = FileSyncFolderBackend(remoteDir)
                    val scopeId = TripSyncOutboxStore.scopeIdFor(remoteBackend.scopeKey)

                    // Seed valid local formal trip + valid remote trip
                    val seedStore = TripRecorderStore(localDir)
                    seedStore.save(trip, bypassMinimumDistance = true, notifySyncHooks = false)
                    TripFolderSyncEngine.pushTrip(trip, remoteBackend)

                    if (hasPreparing) {
                        val seedOutbox = TripSyncOutboxStore(localDir)
                        seedOutbox.preparePendingDeletion(sid, scopeId, nowSec = 1_765_000_710.0, transactionId = "tx-r502")
                    }

                    val deletedDir = File(localDir, TripFolderSyncEngine.DELETED_DIR_NAME).apply { mkdirs() }
                    val markerFile = File(deletedDir, "$sid.${TripFolderSyncEngine.TOMBSTONE_EXT}")
                    if (markerBytes != null) {
                        Files.write(markerFile.toPath(), markerBytes)
                    }

                    // Cold start with fresh instances & fault-injecting FS
                    val fs = FaultingFileSystem()
                    configureFS?.invoke(fs, localDir)

                    fun runSync(nowSec: Double): TripFolderSyncReport {
                        val s = TripRecorderStore(localDir, underlyingFileSystem = fs)
                        val o = TripSyncOutboxStore(localDir, fs)
                        return TripFolderSyncEngine.syncNow(s, remoteBackend, o, scopeId, nowSec = nowSec)
                    }

                    fun runDrain(nowSec: Double): TripOutboxDrainReport {
                        val s = TripRecorderStore(localDir, underlyingFileSystem = fs)
                        val o = TripSyncOutboxStore(localDir, fs)
                        return TripFolderSyncEngine.drainOutbox(s, remoteBackend, o, scopeId, nowSec = nowSec)
                    }

                    fun runRecovery(nowSec: Double): Pair<TripRecoveryReport, String?> {
                        val s = TripRecorderStore(localDir, underlyingFileSystem = fs)
                        val c = TripDraftCoordinator(CustomRideSessionHub(), s)
                        val r = c.performStartupRecoverySync(nowSec = nowSec)
                        return r to c.currentState().lastErrorMessage
                    }

                    var sawRecoveryError = false
                    var sawSyncOrDrainError = false

                    when (order) {
                        ColdStartOrder.ORDER_A_SYNC_RECOVERY_SYNC -> {
                            val r1 = runSync(1_765_000_720.0)
                            if (r1.failedCount > 0 || r1.errors.isNotEmpty()) sawSyncOrDrainError = true
                            val rec = runRecovery(1_765_000_721.0)
                            if (rec.first.errors.isNotEmpty() && rec.second != null) sawRecoveryError = true
                            val r2 = runSync(1_765_000_722.0)
                            if (r2.failedCount > 0 || r2.errors.isNotEmpty()) sawSyncOrDrainError = true
                        }
                        ColdStartOrder.ORDER_B_RECOVERY_SYNC_RECOVERY -> {
                            val rec1 = runRecovery(1_765_000_720.0)
                            if (rec1.first.errors.isNotEmpty() && rec1.second != null) sawRecoveryError = true
                            val r1 = runSync(1_765_000_721.0)
                            if (r1.failedCount > 0 || r1.errors.isNotEmpty()) sawSyncOrDrainError = true
                            val rec2 = runRecovery(1_765_000_722.0)
                            if (rec2.first.errors.isNotEmpty() && rec2.second != null) sawRecoveryError = true
                        }
                        ColdStartOrder.ORDER_C_DRAIN_RECOVERY_SYNC -> {
                            val d1 = runDrain(1_765_000_720.0)
                            if (d1.failedCount > 0 || d1.errors.isNotEmpty()) sawSyncOrDrainError = true
                            val rec = runRecovery(1_765_000_721.0)
                            if (rec.first.errors.isNotEmpty() && rec.second != null) sawRecoveryError = true
                            val r1 = runSync(1_765_000_722.0)
                            if (r1.failedCount > 0 || r1.errors.isNotEmpty()) sawSyncOrDrainError = true
                        }
                    }

                    // 1. Local valid formal trip content & hash MUST remain unchanged
                    val localTrips = TripRecorderStore(localDir).loadAll()
                    assertEquals(
                        "[$tag] Local valid formal trip MUST NOT be deleted or mutated",
                        listOf(trip),
                        localTrips
                    )
                    assertEquals(
                        "[$tag] Local trip canonical hash must remain unchanged",
                        expectedHash,
                        TripFolderSyncEngine.canonicalContentHashHex(localTrips.first())
                    )

                    // 2. Cloud valid trip content & hash MUST remain unchanged, ZERO remote tombstones
                    assertRemoteTripIntact(trip, expectedHash, remoteDir, tag)

                    // 3. Corrupted marker evidence MUST remain preserved on disk with exact bytes
                    if (markerBytes != null) {
                        assertTrue(
                            "[$tag] Corrupted marker file MUST remain on disk for diagnosis",
                            markerFile.exists()
                        )
                        val actualMarkerBytes = Files.readAllBytes(markerFile.toPath())
                        assertArrayEquals(
                            "[$tag] Corrupted marker bytes must remain untouched",
                            markerBytes,
                            actualMarkerBytes
                        )
                    }

                    // 4. PREPARING transaction MUST remain preserved (neither rolled back nor upgraded)
                    if (hasPreparing) {
                        val checkOutbox = TripSyncOutboxStore(localDir)
                        val outcome = checkOutbox.readPendingDeletionEntriesOutcome(scopeId)
                        assertTrue("[$tag] Outbox must remain readable", outcome is TripOutboxReadOutcome.Loaded)
                        val entries = (outcome as TripOutboxReadOutcome.Loaded).value
                        assertEquals("[$tag] PREPARING record MUST NOT be cleared", 1, entries.size)
                        val entry = entries[sid]
                        assertNotNull("[$tag] PREPARING entry for $sid must remain", entry)
                        assertEquals(
                            "[$tag] PREPARING MUST NOT be upgraded to COMMITTED",
                            PendingDeletionState.PREPARING,
                            entry?.state
                        )
                        assertEquals("[$tag] PREPARING transactionId must match", "tx-r502", entry?.transactionId)
                        assertTrue(
                            "[$tag] syncNow/drainOutbox must report fail-closed error when PREPARING hits corrupted marker",
                            sawSyncOrDrainError
                        )
                    }

                    // 5. Startup recovery MUST report a clear diagnostic error
                    assertTrue(
                        "[$tag] performStartupRecoverySync MUST report diagnostic error on corrupted/unreadable Deleted/ marker",
                        sawRecoveryError
                    )
                } finally {
                    localDir.deleteRecursively()
                    remoteDir.deleteRecursively()
                }
            }
        }
    }

    /**
     * R5-02 #1 (Codex original repro): Non-UTF-8 bytes `[0xFF, 0xFE]` inside `Deleted/<sid>.deleted`.
     */
    @Test
    fun r5_02_01_codexRepro_nonUTF8Marker_allOrdersWithAndWithoutPreparing() {
        runR5_02Matrix(
            label = "non_utf8",
            markerBytes = byteArrayOf(0xFF.toByte(), 0xFE.toByte())
        )
    }

    /**
     * R5-02 #2: Truncated / syntactically broken JSON inside `Deleted/<sid>.deleted`.
     */
    @Test
    fun r5_02_02_truncatedJsonMarker_allOrdersWithAndWithoutPreparing() {
        runR5_02Matrix(
            label = "truncated_json",
            markerBytes = """{"sessionId":"r5-02-trip-truncated_json","del""".toByteArray(Charsets.UTF_8)
        )
    }

    /**
     * R5-02 #3: Valid JSON with missing required fields / corrupted transaction identity, plus plain-text & empty file.
     */
    @Test
    fun r5_02_03_validJsonMissingFieldsOrCorruptedTxIdentity_allOrdersWithAndWithoutPreparing() {
        // (a) Missing sessionId
        runR5_02Matrix(
            label = "missing_sid",
            markerBytes = """{"deletedAt":1765000100}""".toByteArray(Charsets.UTF_8)
        )
        // (b) Missing deletedAt
        runR5_02Matrix(
            label = "missing_deletedAt",
            markerBytes = """{"sessionId":"r5-02-trip-missing_deletedAt"}""".toByteArray(Charsets.UTF_8)
        )
        // (c) scopeId present without transactionId (corrupted tx identity)
        runR5_02Matrix(
            label = "corrupt_tx_id",
            markerBytes = """{"sessionId":"r5-02-trip-corrupt_tx_id","deletedAt":1765000100,"scopeId":"scope-only","stage":"local_delete_intent"}""".toByteArray(Charsets.UTF_8)
        )
        // (d) Arbitrary non-JSON plain text (MUST NOT be treated as valid legacy authorization!)
        runR5_02Matrix(
            label = "plain_text",
            markerBytes = "deleted-by-arbitrary-text".toByteArray(Charsets.UTF_8)
        )
        // (e) Empty 0-byte file (historical codebase always wrote JSON)
        runR5_02Matrix(
            label = "empty_file",
            markerBytes = ByteArray(0)
        )
    }

    /**
     * R5-02 #4: Valid JSON whose `sessionId` does NOT match the filename stem.
     */
    @Test
    fun r5_02_04_mismatchedSessionIdMarker_allOrdersWithAndWithoutPreparing() {
        runR5_02Matrix(
            label = "mismatch_sid",
            markerBytes = """{"sessionId":"someone-else-trip-id","deletedAt":1765000100}""".toByteArray(Charsets.UTF_8)
        )
    }

    /**
     * R5-02 #5: Valid JSON with unknown `stage`.
     */
    @Test
    fun r5_02_05_unknownStageMarker_allOrdersWithAndWithoutPreparing() {
        runR5_02Matrix(
            label = "unknown_stage",
            markerBytes = """{"sessionId":"r5-02-trip-unknown_stage","deletedAt":1765000100,"stage":"bogus_stage"}""".toByteArray(Charsets.UTF_8)
        )
    }

    /**
     * R5-02 #6: POSIX `EIO` reading `Deleted/<sid>.deleted`.
     * Uses safe label `readfail` (never embeds errno tokens in directory/file paths).
     */
    @Test
    fun r5_02_06_markerReadEIO_allOrdersWithAndWithoutPreparing() {
        val validBytes = """{"sessionId":"r5-02-trip-readfail","deletedAt":1765000100}""".toByteArray(Charsets.UTF_8)
        runR5_02Matrix(label = "readfail", markerBytes = validBytes) { fs, _ ->
            fs.failReadData = { file ->
                if (file.parentFile?.name == TripFolderSyncEngine.DELETED_DIR_NAME) {
                    IOException("EIO: simulated read failure on Deleted/ marker")
                } else {
                    null
                }
            }
        }
    }

    /**
     * R5-02 #7: POSIX `EACCES` reading `Deleted/<sid>.deleted`.
     * Uses safe label `permfail` (never embeds errno tokens in directory/file paths).
     */
    @Test
    fun r5_02_07_markerReadEACCES_allOrdersWithAndWithoutPreparing() {
        val validBytes = """{"sessionId":"r5-02-trip-permfail","deletedAt":1765000100}""".toByteArray(Charsets.UTF_8)
        runR5_02Matrix(label = "permfail", markerBytes = validBytes) { fs, _ ->
            fs.failReadData = { file ->
                if (file.parentFile?.name == TripFolderSyncEngine.DELETED_DIR_NAME) {
                    IOException("EACCES: simulated permission denied on Deleted/ marker")
                } else {
                    null
                }
            }
        }
    }

    /**
     * R5-02 #8: `Deleted/` directory itself unreadable (`EACCES`), including when `fileExists` returns `false`!
     * Uses safe label `dirperm` (never embeds errno tokens in directory/file paths).
     */
    @Test
    fun r5_02_08_deletedDirectoryUnreadable_allOrdersWithAndWithoutPreparing() {
        val validBytes = """{"sessionId":"r5-02-trip-dirperm","deletedAt":1765000100}""".toByteArray(Charsets.UTF_8)
        runR5_02Matrix(label = "dirperm", markerBytes = validBytes) { fs, _ ->
            // Simulate POSIX EACCES where fileExists(Deleted/) returns false AND contentsOfDirectory throws EACCES!
            fs.overrideFileExists = { file ->
                if (file.name == TripFolderSyncEngine.DELETED_DIR_NAME) false else null
            }
            fs.failContentsOfDirectory = { file ->
                if (file.name == TripFolderSyncEngine.DELETED_DIR_NAME) {
                    IOException("EACCES: simulated unreadable Deleted directory")
                } else {
                    null
                }
            }
            fs.failReadData = { file ->
                if (file.parentFile?.name == TripFolderSyncEngine.DELETED_DIR_NAME) {
                    IOException("EACCES: simulated unreadable Deleted marker")
                } else {
                    null
                }
            }
        }
    }
}

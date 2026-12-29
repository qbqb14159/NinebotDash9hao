// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import com.zyfzsi.ninebotdash.service.DashboardRuntime
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.util.UUID

/**
 * Phase 2 Codex review regression tests (app module).
 * Covers Scenarios 1-12, 14 (runtime wiring), 15, 16 from the Phase 2 cross-platform parity contract.
 */
class CodexReviewRegressionTest {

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
        updatedAt: Double? = null
    ): RecordedTrip {
        val summary = CustomTripArchiveSummary(
            id = id,
            startedAt = startedAt,
            endedAt = endedAt,
            distanceKm = distanceKm,
            durationSec = endedAt - startedAt,
            maxSpeedKmh = 45.0,
            avgSpeedKmh = 30.0,
            peakPowerWatts = 2000.0,
            peakRegenWatts = 500.0,
            consumedWh = 120.0,
            regenWh = 10.0,
            avgWhPerKm = 22.0,
            maxCellDeltaMv = 25,
            maxCellTempC = 35.0,
            maxMosTempC = 45.0,
            archiveReason = "manual",
            note = note,
            updatedAt = updatedAt
        )
        return RecordedTrip(
            schemaVersion = RecordedTrip.CURRENT_SCHEMA_VERSION,
            summary = summary,
            trackPoints = listOf(
                TripTrackPoint(startedAt, 31.2304, 121.4737, 10.0, 25.0),
                TripTrackPoint(endedAt, 31.2350, 121.4780, 12.0, 35.0)
            )
        )
    }

    private class FaultInjectingTripFileSystem(
        private val delegate: TripFileSystem = DefaultTripFileSystem(),
        private val failReadPredicate: (File) -> Boolean = { false },
        private val failListDirPredicate: (File) -> Boolean = { false }
    ) : TripFileSystem by delegate {
        override fun readData(from: File): ByteArray {
            if (failReadPredicate(from)) {
                throw IOException("Injected EIO on readData: ${from.name}")
            }
            return delegate.readData(from)
        }

        override fun contentsOfDirectory(at: File): List<File> {
            if (failListDirPredicate(at)) {
                throw IOException("Injected EACCES on contentsOfDirectory: ${at.name}")
            }
            return delegate.contentsOfDirectory(at)
        }
    }

    private class FaultInjectingSyncBackend(
        private val delegate: SyncFolderBackend,
        var failListTombstones: Boolean = false,
        var failHasTombstone: Boolean = false,
        var failWriteTombstone: Boolean = false,
        var failDeleteTrip: Boolean = false,
        var failReadFilePredicate: (String) -> Boolean = { false },
        var onListJsonFiles: (() -> Unit)? = null
    ) : SyncFolderBackend by delegate {
        override val scopeKey: String get() = delegate.scopeKey

        override fun listJsonFiles(): List<SyncFolderEntry> {
            onListJsonFiles?.invoke()
            return delegate.listJsonFiles()
        }

        override fun listTombstoneSessionIds(): Set<String> {
            if (failListTombstones) throw IOException("Injected EIO on listTombstoneSessionIds")
            return delegate.listTombstoneSessionIds()
        }

        override fun hasTombstone(sessionId: String): Boolean {
            if (failHasTombstone) throw IOException("Injected EIO on hasTombstone")
            return delegate.hasTombstone(sessionId)
        }

        override fun writeTombstone(sessionId: String, payload: ByteArray) {
            if (failWriteTombstone) throw IOException("Injected EIO on writeTombstone")
            delegate.writeTombstone(sessionId, payload)
        }

        override fun readFile(entry: SyncFolderEntry): ByteArray {
            if (failReadFilePredicate(entry.name)) throw IOException("Injected EIO on remote readFile: ${entry.name}")
            return delegate.readFile(entry)
        }

        override fun deleteFile(entry: SyncFolderEntry) {
            if (failDeleteTrip) throw IOException("Injected EIO on remote deleteFile: ${entry.name}")
            delegate.deleteFile(entry)
        }

        override fun deleteTripFileByName(fileName: String) {
            if (failDeleteTrip) throw IOException("Injected EIO on remote deleteTripFileByName: $fileName")
            delegate.deleteTripFileByName(fileName)
        }
    }

    /** In-memory SAF document store with fault injection for deterministic JVM testing of SafSyncFolderBackend. */
    private class InMemorySafDocumentOps(
        override val scopeKey: String = "content://com.example.saf/tree/primary:NinebotSync"
    ) : SafDocumentOps {
        private data class Node(
            val docId: String,
            var parentId: String,
            var displayName: String,
            val mimeType: String,
            var bytes: ByteArray = ByteArray(0)
        )

        override val rootDocId: String = "root"
        override val rootToken: Any = "uri://root"

        private val nodes = LinkedHashMap<String, Node>()
        private var seq = 1
        var failMidWriteOnNamePredicate: (String) -> Boolean = { false }

        fun allChildNames(parentId: String = rootDocId): List<String> =
            nodes.values.filter { it.parentId == parentId }.map { it.displayName }

        fun readBytesByName(name: String, parentId: String = rootDocId): ByteArray? =
            nodes.values.firstOrNull { it.parentId == parentId && it.displayName == name }?.bytes?.copyOf()

        override fun ensureRoot() = Unit

        override fun listChildren(parentDocId: String): List<SafChildDoc> =
            nodes.values
                .filter { it.parentId == parentDocId }
                .map { SafChildDoc(it.docId, it.displayName, it.mimeType, it.docId) }

        override fun createDocument(parent: SafChildDoc?, mimeType: String, displayName: String): SafChildDoc {
            val id = "doc_${seq++}"
            val parentId = parent?.docId ?: rootDocId
            val node = Node(id, parentId, displayName, mimeType)
            nodes[id] = node
            return SafChildDoc(id, displayName, mimeType, id)
        }

        override fun openInputStream(doc: SafChildDoc): InputStream {
            val node = nodes[doc.docId] ?: throw IOException("Not found: ${doc.displayName}")
            return ByteArrayInputStream(node.bytes)
        }

        override fun openOutputStream(doc: SafChildDoc, mode: String): OutputStream {
            val node = nodes[doc.docId] ?: throw IOException("Not found: ${doc.displayName}")
            val shouldFail = failMidWriteOnNamePredicate(node.displayName)
            return object : OutputStream() {
                private val buf = ByteArrayOutputStream()
                override fun write(b: Int) {
                    buf.write(b)
                    if (shouldFail && buf.size() >= 8) {
                        throw IOException("Simulated SAF mid-write I/O interruption on ${node.displayName}")
                    }
                }

                override fun write(b: ByteArray, off: Int, len: Int) {
                    if (shouldFail) {
                        val partial = minOf(len, 8)
                        buf.write(b, off, partial)
                        node.bytes = buf.toByteArray()
                        throw IOException("Simulated SAF mid-write I/O interruption on ${node.displayName}")
                    }
                    buf.write(b, off, len)
                }

                override fun flush() {
                    node.bytes = buf.toByteArray()
                }

                override fun close() {
                    node.bytes = buf.toByteArray()
                }
            }
        }

        override fun deleteDocument(doc: SafChildDoc): Boolean = nodes.remove(doc.docId) != null

        override fun renameDocument(doc: SafChildDoc, newDisplayName: String): SafChildDoc? {
            val node = nodes[doc.docId] ?: return null
            node.displayName = newDisplayName
            return SafChildDoc(node.docId, newDisplayName, node.mimeType, node.docId)
        }
    }

    // MARK: - Scenario 1 (P1-01): Local delete + remote failure + restart + syncNow -> zero resurrection

    @Test
    fun p1_01_localDeleteWithRemoteFailurePersistsOutboxAndDeletesRemoteOnRecovery() {
        val localDir = makeTempDir("P101ResurrectLocal")
        val remoteDir = makeTempDir("P101ResurrectRemote")
        try {
            val store = TripRecorderStore(storageDir = localDir, minimumDistanceKm = 0.05)
            val outbox = TripSyncOutboxStore(storageDir = localDir)
            val realBackend = FileSyncFolderBackend(remoteDir)
            val scopeId = TripSyncOutboxStore.scopeIdFor(realBackend.scopeKey)

            // Wire delete hook just like TripCloudFolderManager.start()
            store.onTripDeleted = { sessionId ->
                outbox.recordPendingDeletion(sessionId, scopeId)
            }

            val coordinator = TripDraftCoordinator(
                sessionHub = CustomRideSessionHub(),
                recorderStore = store
            )

            val trip = makeSampleTrip("trip-resurrect-1", updatedAt = 1710001000.0)
            store.save(trip)
            assertTrue(TripFolderSyncEngine.pushTrip(trip, realBackend))

            // User deletes locally via coordinator (which cleans local Deleted/ after local file removal)
            assertTrue(coordinator.deleteFormalTripSync(trip.id).isSuccess)
            assertTrue(store.loadAll().isEmpty())

            // Simulate remote failure during immediate push -> outbox retains pending deletion
            val failingBackend = FaultInjectingSyncBackend(realBackend, failWriteTombstone = true)
            val failedDrain = TripFolderSyncEngine.drainOutbox(store, failingBackend, outbox, scopeId)
            assertTrue(failedDrain.failedCount > 0)
            val stillPending = outbox.readPendingDeletionsOutcome(scopeId) as TripTombstoneReadOutcome.Loaded
            assertTrue("Pending deletion must survive failed remote push", trip.id in stillPending.sessionIds)

            // Simulate app restart (fresh store + fresh outbox instance) and remote recovery
            val restartedStore = TripRecorderStore(storageDir = localDir, minimumDistanceKm = 0.05)
            val restartedOutbox = TripSyncOutboxStore(storageDir = localDir)
            val report = TripFolderSyncEngine.syncNow(
                localStore = restartedStore,
                backend = realBackend,
                outboxStore = restartedOutbox,
                scopeId = scopeId,
                nowSec = 1710003000.0
            )
            assertEquals("Deleted trip must NOT resurrect from remote", 0, report.pulledCount)
            assertEquals("Remote copy must be deleted after recovery", 1, report.deletedRemoteCount)
            assertTrue("Local store must remain empty", restartedStore.loadAll().isEmpty())
            assertFalse("Remote trip JSON must be removed", File(remoteDir, "trip_trip-resurrect-1.json").exists())
            assertTrue("Remote tombstone must exist", realBackend.hasTombstone(trip.id))

            val clearedPending = restartedOutbox.readPendingDeletionsOutcome(scopeId) as TripTombstoneReadOutcome.Loaded
            assertTrue("Outbox pending deletion must be cleared after remote tombstone+delete succeed", clearedPending.sessionIds.isEmpty())
        } finally {
            localDir.deleteRecursively()
            remoteDir.deleteRecursively()
        }
    }

    // MARK: - Scenario 2 (P1-01): Partial remote delete failure retains outbox & retries cleanly

    @Test
    fun p1_01_partialRemoteDeleteFailureRetainsOutboxAndRetriesCleanly() {
        val localDir = makeTempDir("P101PartialLocal")
        val remoteDir = makeTempDir("P101PartialRemote")
        try {
            val store = TripRecorderStore(storageDir = localDir, minimumDistanceKm = 0.05)
            val outbox = TripSyncOutboxStore(storageDir = localDir)
            val realBackend = FileSyncFolderBackend(remoteDir)
            val scopeId = TripSyncOutboxStore.scopeIdFor(realBackend.scopeKey)

            val trip = makeSampleTrip("trip-partial-del", updatedAt = 1710001000.0)
            store.save(trip)
            TripFolderSyncEngine.pushTrip(trip, realBackend)

            store.delete(trip.id)
            outbox.recordPendingDeletion(trip.id, scopeId)

            // Tombstone write succeeds, but remote trip file deletion throws IOException
            val partialBackend = FaultInjectingSyncBackend(realBackend, failDeleteTrip = true)
            val drain1 = TripFolderSyncEngine.drainOutbox(store, partialBackend, outbox, scopeId)
            assertEquals(0, drain1.pushedDeletions)
            assertEquals(1, drain1.failedCount)
            assertTrue("Remote tombstone was written", realBackend.hasTombstone(trip.id))
            assertTrue("Remote trip JSON still exists after partial failure", File(remoteDir, "trip_trip-partial-del.json").exists())

            val pendingAfterPartial = outbox.readPendingDeletionsOutcome(scopeId) as TripTombstoneReadOutcome.Loaded
            assertTrue("Outbox must retain pending deletion after partial failure", trip.id in pendingAfterPartial.sessionIds)

            // Retry after remote recovers
            val drain2 = TripFolderSyncEngine.drainOutbox(store, realBackend, outbox, scopeId)
            assertEquals(1, drain2.pushedDeletions)
            assertEquals(0, drain2.failedCount)
            assertFalse("Remote trip JSON must be deleted on retry", File(remoteDir, "trip_trip-partial-del.json").exists())
            val pendingAfterRetry = outbox.readPendingDeletionsOutcome(scopeId) as TripTombstoneReadOutcome.Loaded
            assertTrue(pendingAfterRetry.sessionIds.isEmpty())
        } finally {
            localDir.deleteRecursively()
            remoteDir.deleteRecursively()
        }
    }

    // MARK: - Scenario 3 (P1-01): Scope isolation across folder switch / unbind

    @Test
    fun p1_01_scopeIsolationPreventsOldFolderOutboxAffectingNewFolder() {
        val localDir = makeTempDir("P101ScopeLocal")
        val folderA = makeTempDir("P101ScopeFolderA")
        val folderB = makeTempDir("P101ScopeFolderB")
        try {
            val store = TripRecorderStore(storageDir = localDir, minimumDistanceKm = 0.05)
            val outbox = TripSyncOutboxStore(storageDir = localDir)
            val backendA = FileSyncFolderBackend(folderA)
            val backendB = FileSyncFolderBackend(folderB)
            val scopeA = TripSyncOutboxStore.scopeIdFor(backendA.scopeKey)
            val scopeB = TripSyncOutboxStore.scopeIdFor(backendB.scopeKey)

            val sharedTrip = makeSampleTrip("trip-scope-shared", note = "Folder B 保留行程", updatedAt = 1710002000.0)
            TripFolderSyncEngine.pushTrip(sharedTrip, backendB)

            // Queue pending deletion & save under Folder A
            outbox.recordPendingDeletion(sharedTrip.id, scopeA)
            outbox.recordPendingSave("trip-only-a", scopeA)
            assertTrue(outbox.hasPendingWork(scopeA))
            assertFalse(outbox.hasPendingWork(scopeB))

            // Switch from Folder A -> Folder B: clear old scope outbox
            outbox.clearScope(scopeA)
            assertFalse(outbox.hasPendingWork(scopeA))

            // Syncing Folder B must NOT delete Folder B's trip; it should pull it cleanly
            val reportB = TripFolderSyncEngine.syncNow(store, backendB, outbox, scopeB, nowSec = 1710005000.0)
            assertEquals(0, reportB.deletedRemoteCount)
            assertEquals(1, reportB.pulledCount)
            assertFalse("Folder B must NOT receive Folder A's tombstone", backendB.hasTombstone(sharedTrip.id))
            assertTrue(File(folderB, "trip_trip-scope-shared.json").exists())
        } finally {
            localDir.deleteRecursively()
            folderA.deleteRecursively()
            folderB.deleteRecursively()
        }
    }

    // MARK: - Scenario 4 (P1-02): Fail-closed on local tombstone directory I/O failure

    @Test
    fun p1_02_failClosedWhenLocalTombstoneDirReadFails() {
        val localDir = makeTempDir("P102LocalTombDir")
        val remoteDir = makeTempDir("P102LocalTombRemote")
        try {
            val realStore = TripRecorderStore(storageDir = localDir, minimumDistanceKm = 0.05)
            val trip = makeSampleTrip("trip-local-tomb-io", updatedAt = 1710001000.0)
            val backend = FileSyncFolderBackend(remoteDir)
            TripFolderSyncEngine.pushTrip(trip, backend)

            val faultyFs = FaultInjectingTripFileSystem(
                failListDirPredicate = {
                    it.name == TripFolderSyncEngine.DELETED_DIR_NAME ||
                        it.parentFile?.name == TripSyncOutboxStore.CONFIRMED_DELETIONS_DIR_NAME
                }
            )
            val faultyStore = TripRecorderStore(
                storageDir = localDir,
                minimumDistanceKm = 0.05,
                underlyingFileSystem = faultyFs
            )

            // 1. syncNow must abort fail-closed
            val syncReport = TripFolderSyncEngine.syncNow(faultyStore, backend, nowSec = 1710002000.0)
            assertEquals(0, syncReport.pulledCount)
            assertEquals(0, syncReport.pushedCount)
            assertTrue(syncReport.failedCount > 0)
            assertTrue(realStore.loadAll().isEmpty())

            // 2. TripArchiveTransfer.importData must also abort fail-closed
            val jsonBytes = TripArchiveTransfer.exportSingleTripJson(trip)
            val importReport = TripArchiveTransfer.importData(jsonBytes, "trip.json", faultyStore)
            assertEquals(0, importReport.importedCount)
            assertTrue(importReport.failedCount > 0)
            assertTrue(realStore.loadAll().isEmpty())
        } finally {
            localDir.deleteRecursively()
            remoteDir.deleteRecursively()
        }
    }

    // MARK: - Scenario 5 (P1-02): Fail-closed on remote tombstone listing/check I/O failure

    @Test
    fun p1_02_failClosedWhenRemoteTombstoneReadFailsInSyncAndPush() {
        val localDir = makeTempDir("P102TombLocal")
        val remoteDir = makeTempDir("P102TombRemote")
        try {
            val store = TripRecorderStore(storageDir = localDir, minimumDistanceKm = 0.05)
            val trip = makeSampleTrip("trip-tomb-fail", updatedAt = 1710001000.0)
            store.save(trip)

            val backend = FaultInjectingSyncBackend(
                delegate = FileSyncFolderBackend(remoteDir),
                failListTombstones = true,
                failHasTombstone = true
            )

            // syncNow fails closed
            val report = TripFolderSyncEngine.syncNow(store, backend, nowSec = 1710002000.0)
            assertEquals("Must not push when remote tombstone listing failed", 0, report.pushedCount)
            assertTrue("Must record failure", report.failedCount > 0)
            assertFalse("Remote file must not be written on tombstone read failure", File(remoteDir, "trip_trip-tomb-fail.json").exists())

            // pushTrip also fails closed by throwing IOException
            try {
                TripFolderSyncEngine.pushTrip(trip, backend)
                fail("pushTrip must throw IOException when remote hasTombstone fails")
            } catch (_: IOException) {
                // expected
            }
            assertFalse(File(remoteDir, "trip_trip-tomb-fail.json").exists())
        } finally {
            localDir.deleteRecursively()
            remoteDir.deleteRecursively()
        }
    }

    // MARK: - Scenario 6 (P1-02): Unreadable local formal trip not overwritten by older remote copy

    @Test
    fun p1_02_syncMustNotOverwriteUnreadableLocalTripWithOlderRemoteCopy() {
        val localDir = makeTempDir("P102LocalIO")
        val remoteDir = makeTempDir("P102RemoteForLocalIO")
        try {
            val realStore = TripRecorderStore(storageDir = localDir, minimumDistanceKm = 0.05)
            val localNewer = makeSampleTrip("trip-local-io", note = "本地新版重要备注", updatedAt = 1710009000.0)
            val savedFile = realStore.save(localNewer)!!

            val remoteOlder = localNewer.updatingNote("云端旧版备注", at = 1710001000.0)
            val backend = FileSyncFolderBackend(remoteDir)
            TripFolderSyncEngine.pushTrip(remoteOlder, backend)

            val faultyFs = FaultInjectingTripFileSystem(
                failReadPredicate = { it.name == savedFile.name }
            )
            val faultyStore = TripRecorderStore(
                storageDir = localDir,
                minimumDistanceKm = 0.05,
                underlyingFileSystem = faultyFs
            )

            val report = TripFolderSyncEngine.syncNow(faultyStore, backend, nowSec = 1710010000.0)
            assertEquals("Must not pull over unreadable local trip", 0, report.pulledCount)
            assertEquals("Must not overwrite unreadable local trip", 0, report.updatedLocalCount)

            val afterLocal = realStore.loadAll().first { it.id == "trip-local-io" }
            assertEquals("本地新版重要备注", afterLocal.summary.note)
        } finally {
            localDir.deleteRecursively()
            remoteDir.deleteRecursively()
        }
    }

    // MARK: - Scenario 7 (P1-02): Unreadable remote trip not overwritten by older local copy

    @Test
    fun p1_02_syncMustNotOverwriteUnreadableRemoteTripWithOlderLocalCopy() {
        val localDir = makeTempDir("P102RemoteIOLocal")
        val remoteDir = makeTempDir("P102RemoteIORemote")
        try {
            val store = TripRecorderStore(storageDir = localDir, minimumDistanceKm = 0.05)
            val localOlder = makeSampleTrip("trip-remote-io", note = "本地旧版", updatedAt = 1710001000.0)
            val remoteNewer = localOlder.updatingNote("云端新版重要备注", at = 1710009000.0)

            store.save(localOlder)
            val realBackend = FileSyncFolderBackend(remoteDir)
            TripFolderSyncEngine.pushTrip(remoteNewer, realBackend)

            val faultyBackend = FaultInjectingSyncBackend(
                delegate = realBackend,
                failReadFilePredicate = { it == "trip_trip-remote-io.json" }
            )

            val report = TripFolderSyncEngine.syncNow(store, faultyBackend, nowSec = 1710010000.0)
            assertEquals("Must not push over unreadable remote trip", 0, report.pushedCount)
            assertEquals("Must not update unreadable remote trip", 0, report.updatedRemoteCount)

            val remoteAfter = TripRecorderStore.decodeValidTrip(
                File(remoteDir, "trip_trip-remote-io.json").readBytes()
            )
            assertEquals("云端新版重要备注", remoteAfter?.summary?.note)
        } finally {
            localDir.deleteRecursively()
            remoteDir.deleteRecursively()
        }
    }

    // MARK: - Scenario 8 (P1-02 Android SAF): Mid-write interruption leaves original file untouched

    @Test
    fun p1_02_safMidWriteInterruptionPreservesOriginalDocumentAndCleansStaging() {
        val ops = InMemorySafDocumentOps()
        val safBackend = SafSyncFolderBackend(ops)

        val fileName = "trip_saf-atomic-1.json"
        val originalPayload = """{"version":1,"note":"original-intact-content"}""".toByteArray(Charsets.UTF_8)
        val newPayload = """{"version":2,"note":"new-payload-that-fails-mid-write"}""".toByteArray(Charsets.UTF_8)

        // Initial clean write succeeds via staging + rename
        safBackend.writeTripFile(fileName, originalPayload)
        assertArrayEquals(originalPayload, ops.readBytesByName(fileName))
        assertEquals(listOf(fileName), ops.allChildNames())

        // Inject mid-write IOException on staging file write
        ops.failMidWriteOnNamePredicate = { it.startsWith(".tmp_") }
        try {
            safBackend.writeTripFile(fileName, newPayload)
            fail("Expected IOException on injected SAF mid-write failure")
        } catch (_: IOException) {
            // expected
        }

        // Original valid target document MUST remain 100% untouched & staging file cleaned up
        assertArrayEquals(
            "Original SAF document must remain intact after mid-write IOException",
            originalPayload,
            ops.readBytesByName(fileName)
        )
        assertEquals(
            "Staging temp file must be cleaned up on failure",
            listOf(fileName),
            ops.allChildNames()
        )

        // Subsequent healthy write replaces cleanly via backup-rename + promote-rename
        ops.failMidWriteOnNamePredicate = { false }
        safBackend.writeTripFile(fileName, newPayload)
        assertArrayEquals(newPayload, ops.readBytesByName(fileName))
        assertEquals(listOf(fileName), ops.allChildNames())
    }

    // MARK: - Scenario 9 (P1-03): pushTrip refuses to overwrite newer remote version

    @Test
    fun p1_03_pushTripMustNotOverwriteNewerRemoteVersion() {
        val remoteDir = makeTempDir("P103PushRemote")
        try {
            val backend = FileSyncFolderBackend(remoteDir)
            val base = makeSampleTrip("trip-push-arb", note = "旧备注", updatedAt = 1710001000.0)
            val newerRemote = base.updatingNote("云端新备注", at = 1710009000.0)

            assertTrue(TripFolderSyncEngine.pushTrip(newerRemote, backend))
            val pushedOlder = TripFolderSyncEngine.pushTrip(base, backend)
            assertFalse("pushTrip must refuse to overwrite newer remote version", pushedOlder)

            val remoteAfter = TripRecorderStore.decodeValidTrip(
                File(remoteDir, "trip_trip-push-arb.json").readBytes()
            )
            assertEquals("云端新备注", remoteAfter?.summary?.note)
        } finally {
            remoteDir.deleteRecursively()
        }
    }

    // MARK: - Scenario 10 (P1-03): Equal-freshness deterministic tie-breaker via canonical hash

    @Test
    fun p1_03_equalFreshnessTieBreakerConvergesDeterministicallyViaCanonicalHash() {
        val localDirA = makeTempDir("P103TieA")
        val localDirB = makeTempDir("P103TieB")
        val remoteDir = makeTempDir("P103TieRemote")
        try {
            val tripA = makeSampleTrip("trip-tie-1", note = "设备A备注", updatedAt = 1710005000.0)
            val tripB = makeSampleTrip("trip-tie-1", note = "设备B备注", updatedAt = 1710005000.0)

            assertEquals("Freshness must be tied", 0, TripFolderSyncEngine.compareFreshness(tripA, tripB))
            val hashCmp = TripFolderSyncEngine.compareCanonicalContentHash(tripA, tripB)
            assertTrue("Canonical content hash must break tie deterministically", hashCmp != 0)
            val winner = if (hashCmp > 0) tripA else tripB
            val loser = if (hashCmp > 0) tripB else tripA

            val backend = FileSyncFolderBackend(remoteDir)
            // Pushing loser then winner upgrades to winner; pushing loser again is refused
            assertTrue(TripFolderSyncEngine.pushTrip(loser, backend))
            assertTrue(TripFolderSyncEngine.pushTrip(winner, backend))
            assertFalse("pushTrip must refuse losing tie-breaker version", TripFolderSyncEngine.pushTrip(loser, backend))

            // Both devices converge to exact same winner on syncNow
            val storeA = TripRecorderStore(storageDir = localDirA, minimumDistanceKm = 0.05)
            val storeB = TripRecorderStore(storageDir = localDirB, minimumDistanceKm = 0.05)
            storeA.save(tripA)
            storeB.save(tripB)

            TripFolderSyncEngine.syncNow(storeA, backend, nowSec = 1710006000.0)
            TripFolderSyncEngine.syncNow(storeB, backend, nowSec = 1710006001.0)
            TripFolderSyncEngine.syncNow(storeA, backend, nowSec = 1710006002.0)

            assertEquals(winner.summary.note, storeA.loadAll().first().summary.note)
            assertEquals(winner.summary.note, storeB.loadAll().first().summary.note)
        } finally {
            localDirA.deleteRecursively()
            localDirB.deleteRecursively()
            remoteDir.deleteRecursively()
        }
    }

    // MARK: - Scenario 11 (P1-03): drainOutbox re-reads latest disk state & skips deleted trips

    @Test
    fun p1_03_drainOutboxReadsLatestDiskStateAndSkipsDeletedTrips() {
        val localDir = makeTempDir("P103OutboxLocal")
        val remoteDir = makeTempDir("P103OutboxRemote")
        try {
            val store = TripRecorderStore(storageDir = localDir, minimumDistanceKm = 0.05)
            val outbox = TripSyncOutboxStore(storageDir = localDir)
            val backend = FileSyncFolderBackend(remoteDir)
            val scopeId = TripSyncOutboxStore.scopeIdFor(backend.scopeKey)

            val tripA = makeSampleTrip("outbox-a-1001", note = "v1旧备注", updatedAt = 1710001000.0)
            val tripB = makeSampleTrip("outbox-b-2002", note = "待删行程", updatedAt = 1710001000.0)
            store.save(tripA)
            store.save(tripB)

            // Queue saves at v1
            outbox.recordPendingSave(tripA.id, scopeId)
            outbox.recordPendingSave(tripB.id, scopeId)

            // Before outbox drains, tripA is updated to v2 on disk, and tripB is deleted locally
            store.updateNote(tripA.id, "v2最新备注", updatedAt = 1710009000.0)
            store.delete(tripB.id)
            outbox.recordPendingDeletion(tripB.id, scopeId)

            val drain = TripFolderSyncEngine.drainOutbox(store, backend, outbox, scopeId)
            assertEquals(1, drain.pushedDeletions)
            assertEquals(1, drain.pushedSaves)
            assertEquals(0, drain.failedCount)

            val remoteA = TripRecorderStore.decodeValidTrip(File(remoteDir, "trip_outbox-a-1001.json").readBytes())
            assertEquals("drainOutbox must push latest disk state, not stale v1 snapshot", "v2最新备注", remoteA?.summary?.note)
            assertFalse("Deleted tripB must NOT be pushed", File(remoteDir, "trip_outbox-b-2002.json").exists())
            assertTrue(backend.hasTombstone(tripB.id))
            assertFalse(outbox.hasPendingWork(scopeId))
        } finally {
            localDir.deleteRecursively()
            remoteDir.deleteRecursively()
        }
    }

    // MARK: - Scenario 12 (P2-02): Timestampless GPX idempotency + 3 Cross-Platform Golden Vectors

    @Test
    fun p2_02_timestamplessGpxRepeatedImportAndCrossPlatformGoldenVectors() {
        // 1. Assert all 3 exact cross-platform GPX golden vectors (1:1 parity with iOS)
        val v1Id = GpxDeterministicFingerprint.sessionId(
            listOf(
                GpxDeterministicFingerprint.Point(31.23, 121.47, 10.0, null),
                GpxDeterministicFingerprint.Point(31.235, 121.475, 15.0, null),
                GpxDeterministicFingerprint.Point(31.24, 121.48, 12.0, null)
            )
        )
        assertEquals("Golden Vector 1 mismatch", "gpx-f0ed223c089f3591", v1Id)

        val v2Id = GpxDeterministicFingerprint.sessionId(
            listOf(
                GpxDeterministicFingerprint.Point(31.23, 121.47, 10.0, null),
                GpxDeterministicFingerprint.Point(31.235, 121.475, 15.0, 1780300860.0),
                GpxDeterministicFingerprint.Point(31.24, 121.48, 12.0, null)
            )
        )
        assertEquals("Golden Vector 2 mismatch", "gpx-810589ed5fbe3198", v2Id)

        val v3Id = GpxDeterministicFingerprint.sessionId(
            listOf(
                GpxDeterministicFingerprint.Point(31.23, 121.47, 10.0, null),
                GpxDeterministicFingerprint.Point(31.238, 121.471, 15.0, null),
                GpxDeterministicFingerprint.Point(31.24, 121.48, 12.0, null)
            )
        )
        assertEquals("Golden Vector 3 mismatch", "gpx-ba6f023bd48f39ac", v3Id)

        // 2. Timed GPX legacy v1 format & v2 collision-resistant sessionId
        val timedPts = listOf(
            GpxDeterministicFingerprint.Point(31.23, 121.47, 10.0, 1780300800.0),
            GpxDeterministicFingerprint.Point(31.24, 121.48, 12.0, 1780300920.0)
        )
        val legacyTimedId = GpxDeterministicFingerprint.legacyV1SessionId(timedPts)
        assertEquals("gpx-${GpxDeterministicFingerprint.fnv1a64Hex("31.23000_121.47000_1780300800_1780300920_2")}", legacyTimedId)
        val timedIdA = GpxDeterministicFingerprint.sessionId(timedPts)
        val timedIdB = GpxDeterministicFingerprint.sessionId(
            listOf(
                GpxDeterministicFingerprint.Point(31.23, 121.47, 10.0, 1780300800.0),
                GpxDeterministicFingerprint.Point(31.29, 121.55, 12.0, 1780300920.0)
            )
        )
        assertTrue(timedIdA != timedIdB)

        // 3. Repeated import across wall-clock tick produces 0 duplicates
        val localDir = makeTempDir("P202GpxNoTime")
        try {
            val store = TripRecorderStore(storageDir = localDir, minimumDistanceKm = 0.05)
            val gpxWithoutTime = """
                <?xml version="1.0" encoding="UTF-8"?>
                <gpx version="1.1" creator="Test">
                  <trk>
                    <trkseg>
                      <trkpt lat="31.23000" lon="121.47000"><ele>10.0</ele></trkpt>
                      <trkpt lat="31.23500" lon="121.47500"><ele>15.0</ele></trkpt>
                      <trkpt lat="31.24000" lon="121.48000"><ele>12.0</ele></trkpt>
                    </trkseg>
                  </trk>
                </gpx>
            """.trimIndent().toByteArray(Charsets.UTF_8)

            val r1 = TripArchiveTransfer.importData(gpxWithoutTime, "no_time.gpx", store)
            assertEquals(1, r1.importedCount)
            assertEquals(listOf("gpx-f0ed223c089f3591"), r1.importedIds)
            Thread.sleep(1100L)
            val r2 = TripArchiveTransfer.importData(gpxWithoutTime, "no_time.gpx", store)
            assertEquals("Repeated import of timestampless GPX must skip duplicate", 1, r2.skippedDuplicateCount)
            assertEquals(0, r2.importedCount)
            assertEquals(0, r2.updatedCount)
            assertEquals(1, store.loadAll().size)
        } finally {
            localDir.deleteRecursively()
        }
    }

    // MARK: - Scenario 14 (P2-01 app runtime): DashboardRuntime.resolveBmsVehicleMoving

    @Test
    fun p2_01_dashboardRuntimeResolveBmsVehicleMovingLogic() {
        assertNull(
            "Demo mode must reset vehicleMoving to null",
            DashboardRuntime.resolveBmsVehicleMoving(isDemoMode = true, bmsConnected = true, speedKmh = 30.0)
        )
        assertNull(
            "Disconnected BMS must reset vehicleMoving to null",
            DashboardRuntime.resolveBmsVehicleMoving(isDemoMode = false, bmsConnected = false, speedKmh = 30.0)
        )
        assertEquals(
            false,
            DashboardRuntime.resolveBmsVehicleMoving(isDemoMode = false, bmsConnected = true, speedKmh = 0.0)
        )
        assertEquals(
            false,
            DashboardRuntime.resolveBmsVehicleMoving(isDemoMode = false, bmsConnected = true, speedKmh = 1.99)
        )
        assertEquals(
            true,
            DashboardRuntime.resolveBmsVehicleMoving(isDemoMode = false, bmsConnected = true, speedKmh = 2.0)
        )
        assertEquals(
            true,
            DashboardRuntime.resolveBmsVehicleMoving(isDemoMode = false, bmsConnected = true, speedKmh = 42.5)
        )
    }

    // MARK: - Scenario 15 (P2-03): Internal sync pull & delete suppress user sync hooks

    @Test
    fun p2_03_internalSyncPullAndDeleteMustNotInvokeUserSyncHooks() {
        val localDir = makeTempDir("P203HookLocal")
        val remoteDir = makeTempDir("P203HookRemote")
        try {
            val store = TripRecorderStore(storageDir = localDir, minimumDistanceKm = 0.05)
            val backend = FileSyncFolderBackend(remoteDir)

            val localToBeDeleted = makeSampleTrip("trip-hook-del", updatedAt = 1710001000.0)
            store.save(localToBeDeleted)
            TripFolderSyncEngine.pushDeletion(localToBeDeleted.id, backend)

            val remoteToPull = makeSampleTrip("trip-hook-pull", updatedAt = 1710005000.0)
            TripFolderSyncEngine.pushTrip(remoteToPull, backend)

            var saveHookCount = 0
            var deleteHookCount = 0
            store.onTripSaved = { saveHookCount += 1 }
            store.onTripDeleted = { deleteHookCount += 1 }

            val report = TripFolderSyncEngine.syncNow(store, backend, nowSec = 1710006000.0)
            assertEquals(1, report.pulledCount)
            assertEquals(1, report.deletedLocalCount)
            assertEquals("Internal sync pull must NOT invoke onTripSaved", 0, saveHookCount)
            assertEquals("Internal sync delete must NOT invoke onTripDeleted", 0, deleteHookCount)
        } finally {
            localDir.deleteRecursively()
            remoteDir.deleteRecursively()
        }
    }

    // MARK: - Scenario 16 (P2-03): Concurrent user mutation during syncNow is captured in outbox & drained

    @Test
    fun p2_03_concurrentUserMutationDuringSyncIsCapturedInOutboxAndDrained() {
        val localDir = makeTempDir("P203ConcurrentLocal")
        val remoteDir = makeTempDir("P203ConcurrentRemote")
        try {
            val store = TripRecorderStore(storageDir = localDir, minimumDistanceKm = 0.05)
            val outbox = TripSyncOutboxStore(storageDir = localDir)
            val realBackend = FileSyncFolderBackend(remoteDir)
            val scopeId = TripSyncOutboxStore.scopeIdFor(realBackend.scopeKey)

            val tripEdit = makeSampleTrip("conc-edit-1001", note = "初始备注", updatedAt = 1710001000.0)
            val tripDel = makeSampleTrip("conc-del-2002", note = "待删行程", updatedAt = 1710001000.0)
            val remotePull = makeSampleTrip("conc-pull-3003", note = "云端新行程", updatedAt = 1710002000.0)
            store.save(tripEdit)
            store.save(tripDel)
            TripFolderSyncEngine.pushTrip(tripEdit, realBackend)
            TripFolderSyncEngine.pushTrip(tripDel, realBackend)
            TripFolderSyncEngine.pushTrip(remotePull, realBackend)

            // Wire user mutation hooks to outbox (no global boolean suppression!)
            store.onTripSaved = { saved -> outbox.recordPendingSave(saved.id, scopeId) }
            store.onTripDeleted = { deletedId -> outbox.recordPendingDeletion(deletedId, scopeId) }

            // Inject concurrent user edit & user delete right in the middle of syncNow()
            var injected = false
            val hookBackend = FaultInjectingSyncBackend(
                delegate = realBackend,
                onListJsonFiles = {
                    if (!injected) {
                        injected = true
                        store.updateNote(tripEdit.id, "同步中并发修改的备注", updatedAt = 1710009000.0)
                        store.delete(tripDel.id)
                    }
                }
            )

            val syncReport = TripFolderSyncEngine.syncNow(store, hookBackend, outbox, scopeId, nowSec = 1710005000.0)
            assertEquals(1, syncReport.pulledCount)

            // Concurrent user mutations MUST have been captured in outbox (NOT dropped!)
            val pendingSaves = outbox.readPendingSavesOutcome(scopeId) as TripTombstoneReadOutcome.Loaded
            val pendingDels = outbox.readPendingDeletionsOutcome(scopeId) as TripTombstoneReadOutcome.Loaded
            assertTrue("Concurrent user edit must be recorded in pending saves", tripEdit.id in pendingSaves.sessionIds)
            assertTrue("Concurrent user delete must be recorded in pending deletions", tripDel.id in pendingDels.sessionIds)
            assertFalse("Internal pull must NOT be queued in pending saves", remotePull.id in pendingSaves.sessionIds)

            // Post-sync outbox drain flushes both concurrent mutations to remote
            val drainReport = TripFolderSyncEngine.drainOutbox(store, realBackend, outbox, scopeId, nowSec = 1710009100.0)
            assertEquals(1, drainReport.pushedSaves)
            assertEquals(1, drainReport.pushedDeletions)
            assertEquals(0, drainReport.failedCount)

            val remoteEdited = TripRecorderStore.decodeValidTrip(File(remoteDir, "trip_conc-edit-1001.json").readBytes())
            assertNotNull(remoteEdited)
            assertEquals("同步中并发修改的备注", remoteEdited?.summary?.note)
            assertFalse(File(remoteDir, "trip_conc-del-2002.json").exists())
            assertTrue(realBackend.hasTombstone(tripDel.id))
        } finally {
            localDir.deleteRecursively()
            remoteDir.deleteRecursively()
        }
    }
}

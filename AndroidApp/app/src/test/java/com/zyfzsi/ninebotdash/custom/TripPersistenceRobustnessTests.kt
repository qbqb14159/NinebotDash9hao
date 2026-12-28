// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySnapshot
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySource
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test
import java.io.File
import java.io.FileNotFoundException
import java.io.FileOutputStream
import java.io.IOException
import java.nio.file.AccessDeniedException
import java.nio.file.Files
import java.nio.file.NoSuchFileException
import java.nio.file.attribute.PosixFilePermissions
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong

/**
 * Fault-injectable [TripFileSystem] wrapper around [DefaultTripFileSystem] for deterministic robustness tests.
 */
private class FaultInjectingTripFileSystem : TripFileSystem {
    private val base = DefaultTripFileSystem()
    private val lock = Any()

    var writeAtomicHook: ((File, ByteArray) -> Unit)? = null
    var afterWriteAtomicHook: ((File, ByteArray) -> Unit)? = null
    var appendAndSyncHook: ((File, ByteArray) -> Unit)? = null
    var readDataHook: ((File) -> Unit)? = null
    var contentsOfDirectoryHook: ((File) -> Unit)? = null
    var probeFileExistenceHook: ((File) -> Unit)? = null
    var removeItemHook: ((File) -> Unit)? = null
    var afterRemoveItemHook: ((File) -> Unit)? = null

    override fun createDirectory(dir: File, fileProtection: Boolean) {
        base.createDirectory(dir, fileProtection)
    }

    override fun writeAtomic(data: ByteArray, to: File, fileProtection: Boolean) {
        val hook = synchronized(lock) { writeAtomicHook }
        hook?.invoke(to, data)
        base.writeAtomic(data, to, fileProtection)
        val afterHook = synchronized(lock) { afterWriteAtomicHook }
        afterHook?.invoke(to, data)
    }

    override fun appendAndSync(data: ByteArray, to: File, fileProtection: Boolean) {
        val hook = synchronized(lock) { appendAndSyncHook }
        hook?.invoke(to, data)
        base.appendAndSync(data, to, fileProtection)
    }

    override fun truncateFile(file: File, toLength: Long) {
        base.truncateFile(file, toLength)
    }

    override fun readData(from: File): ByteArray {
        val hook = synchronized(lock) { readDataHook }
        hook?.invoke(from)
        return base.readData(from)
    }

    override fun contentsOfDirectory(dir: File): List<File> {
        val hook = synchronized(lock) { contentsOfDirectoryHook }
        hook?.invoke(dir)
        return base.contentsOfDirectory(dir)
    }

    override fun probeFileExistence(file: File): FileExistenceOutcome {
        val hook = synchronized(lock) { probeFileExistenceHook }
        if (hook != null) {
            try {
                hook.invoke(file)
            } catch (t: Throwable) {
                return if (TripPersistenceError.isFileNotFoundError(t)) {
                    FileExistenceOutcome.NotFound
                } else {
                    FileExistenceOutcome.IOFailure(TripPersistenceError.classify(t))
                }
            }
        }
        return base.probeFileExistence(file)
    }

    override fun fileExists(file: File): Boolean = probeFileExistence(file) == FileExistenceOutcome.Exists

    override fun removeItem(file: File) {
        val hook = synchronized(lock) { removeItemHook }
        hook?.invoke(file)
        base.removeItem(file)
        val afterHook = synchronized(lock) { afterRemoveItemHook }
        afterHook?.invoke(file)
    }

    override fun moveItem(from: File, to: File) {
        base.moveItem(from, to)
    }
}

class TripPersistenceRobustnessTests {

    private lateinit var tempDir: File

    @Before
    fun setUp() {
        val base = File(System.getProperty("java.io.tmpdir"))
        tempDir = File(base, "NinebotDashTripRobustness-${UUID.randomUUID()}")
        assertTrue(tempDir.mkdirs())
    }

    @After
    fun tearDown() {
        if (::tempDir.isInitialized) {
            tempDir.deleteRecursively()
        }
    }

    private fun enospc(msg: String = "No space left on device"): IOException = IOException(msg)
    private fun eacces(msg: String = "Permission denied"): IOException = AccessDeniedException(msg)
    private fun eio(msg: String = "Input/output error (EIO)"): IOException = IOException(msg)

    private fun listFormalJsonFiles(dir: File): List<File> =
        (dir.listFiles() ?: emptyArray()).filter { it.isFile && it.extension.equals("json", ignoreCase = true) }

    private fun decodeRecordedTripFromFile(file: File): RecordedTrip =
        TripJsonCodec.decodeRecordedTripOrLegacy(file.readText(Charsets.UTF_8))
            ?: error("Failed to decode RecordedTrip from ${file.name}")

    private fun decodeMetaFromFile(file: File): TripDraftMeta =
        TripJsonCodec.decodeTripDraftMeta(file.readText(Charsets.UTF_8))
            ?: error("Failed to decode TripDraftMeta from ${file.name}")

    private fun decodePendingFromFile(file: File): PendingRetryTripRecord =
        TripJsonCodec.decodePendingRetryRecord(file.readText(Charsets.UTF_8))
            ?: error("Failed to decode PendingRetryTripRecord from ${file.name}")

    /**
     * Helper: feed `count` realistic 1-second ride telemetry samples at 36 km/h (10 m/s).
     */
    private fun feedRideSamples(
        hub: CustomRideSessionHub,
        count: Int,
        startUptime: Double = 100.0,
        startWall: Double = 1_760_000_000.0,
        speedKmh: Double = 36.0,
        baseLat: Double = 31.2304,
        baseLon: Double = 121.4737
    ) {
        for (i in 0 until count) {
            val t = i.toDouble()
            val snap = TelemetrySnapshot(
                telemetrySource = TelemetrySource.VEHICLE_BLE,
                bleConnected = true,
                speedKmh = speedKmh,
                hasGPSFix = true
            )
            val coord = LiveTrackCoordinateSample(
                latitude = baseLat + i.toDouble() * 0.0001,
                longitude = baseLon + i.toDouble() * 0.0001,
                altitudeMeters = 12.0,
                fixUptimeSec = startUptime + t,
                sampleTimestampSec = startWall + t,
                isValidFix = true
            )
            hub.ingestTelemetry(
                LiveRideTelemetryInput(
                    snapshot = snap,
                    monotonicUptimeSec = startUptime + t,
                    wallTimestampSec = startWall + t,
                    isStreaming = true,
                    gpsSpeedValid = true,
                    gpsAgeSeconds = 0.1,
                    coordinateSample = coord
                )
            )
        }
    }

    // MARK: - 1. Periodic Draft Flush + Cold-Start Crash Recovery

    @Test
    fun testPeriodicDraftFlushAndCrashRecoveryEndToEnd() {
        val store = TripRecorderStore(storageDir = tempDir)
        val hub1 = CustomRideSessionHub()
        val coord1 = TripDraftCoordinator(
            sessionHub = hub1,
            recorderStore = store,
            config = TripDraftCoordinatorConfig(flushIntervalSec = 15.0, flushPointThreshold = 30)
        )

        feedRideSamples(hub1, count = 40)
        val sessionId = requireNotNull(hub1.currentSessionId)
        assertTrue(coord1.flushActiveDraftSync())
        assertTrue(coord1.draftMetaFile(sessionId).exists())
        assertTrue(coord1.draftTrackFile(sessionId).exists())
        assertEquals("已落盘轨迹点应立即从内存释放", 0, hub1.inMemoryTrackPointCount)
        assertEquals(40, hub1.totalRecordedTrackPointCount)

        // Simulate abrupt app termination (kill -9) and cold-start with brand new hub & coordinator.
        val hub2 = CustomRideSessionHub()
        val coord2 = TripDraftCoordinator(sessionHub = hub2, recorderStore = store)
        val report = coord2.performStartupRecoverySync()
        assertEquals(1, report.recoverableDrafts.size)
        assertEquals(sessionId, report.recoverableDrafts.firstOrNull()?.sessionId)
        assertEquals(40, report.recoverableDrafts.firstOrNull()?.trackPointCount)

        val recoverResult = coord2.recoverDraftSync(sessionId)
        assertTrue("Expected recovery success, got error: ${recoverResult.exceptionOrNull()}", recoverResult.isSuccess)
        val trip = recoverResult.getOrThrow()
        assertEquals(sessionId, trip.id)
        assertEquals("crash_recovery", trip.summary.archiveReason)
        assertEquals(40, trip.trackPoints.size)
        assertTrue(trip.summary.distanceKm > 0.35)

        assertFalse(coord2.draftDirectory(sessionId).exists())
        val loaded = store.loadAll()
        assertEquals(1, loaded.size)
        assertEquals(sessionId, loaded.firstOrNull()?.id)
        assertEquals(40, loaded.firstOrNull()?.trackPoints?.size)
    }

    // MARK: - 2. Archive Concurrency Isolation (New Ride Starts While Old Packet Saves)

    @Test
    fun testArchiveDetachIsolatesNewConcurrentRideSession() {
        val store = TripRecorderStore(storageDir = tempDir)
        val hub = CustomRideSessionHub()
        val coord = TripDraftCoordinator(sessionHub = hub, recorderStore = store)

        feedRideSamples(hub, count = 25, startUptime = 100.0, startWall = 1_760_000_000.0)
        val sessionA = requireNotNull(hub.currentSessionId)
        assertTrue(coord.flushActiveDraftSync())

        // Append 5 tail points before freezing session A.
        feedRideSamples(hub, count = 5, startUptime = 125.0, startWall = 1_760_000_025.0, baseLat = 31.2350)
        val frozenA = requireNotNull(hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_760_000_030.0, reason = "manual"))
        assertEquals(sessionA, frozenA.sessionId)
        assertNull("冻结脱离后活动会话应立刻回到待机态", hub.currentSessionId)

        // Dispatch session A archive asynchronously while immediately starting session B.
        val latchA = CountDownLatch(1)
        var errA: Throwable? = null
        coord.archiveFrozenPacketAsync(frozenA) { result ->
            if (result.isFailure) errA = result.exceptionOrNull()
            latchA.countDown()
        }

        feedRideSamples(hub, count = 20, startUptime = 200.0, startWall = 1_760_001_000.0, baseLat = 31.3000)
        val sessionB = requireNotNull(hub.currentSessionId)
        assertNotEquals("新行程必须生成独立 sessionId", sessionA, sessionB)

        assertTrue(latchA.await(5, TimeUnit.SECONDS))
        assertNull("Session A archive failed: $errA", errA)

        val frozenB = requireNotNull(hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_760_001_020.0, reason = "manual"))
        val resB = coord.archiveFrozenPacketSync(frozenB)
        assertTrue("Session B archive failed: ${resB.exceptionOrNull()}", resB.isSuccess)

        val all = store.loadAll()
        assertEquals(2, all.size)
        val tripA = requireNotNull(all.firstOrNull { it.id == sessionA })
        val tripB = requireNotNull(all.firstOrNull { it.id == sessionB })
        assertEquals(30, tripA.trackPoints.size)
        assertEquals(20, tripB.trackPoints.size)
        assertNotEquals(tripA.trackPoints.first().latitude, tripB.trackPoints.first().latitude, 1e-9)
    }

    // MARK: - 3. Strict Per-SessionId Archive Idempotency (Manual + Stop-Streaming + Power-Off)

    @Test
    fun testArchiveIdempotencyPreventsDuplicateFilesAcrossTriggers() {
        val store = TripRecorderStore(storageDir = tempDir)
        val hub = CustomRideSessionHub()
        val coord = TripDraftCoordinator(sessionHub = hub, recorderStore = store)

        feedRideSamples(hub, count = 25)
        val sessionId = requireNotNull(hub.currentSessionId)

        // Trigger 1: stop_streaming
        val firstFreeze = hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_760_000_030.0, reason = "stop_streaming")
        // Trigger 2: manual
        val secondFreeze = hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_760_000_031.0, reason = "manual")
        // Trigger 3: power-off auto-stop after 5s debounce
        hub.evaluatePowerOffAutoStop(isStreaming = true, bleConnected = false, vehicleMainPowerOn = false, isSimulated = false, atTimestampSec = 1_760_000_032.0)
        val powerOffAction = hub.evaluatePowerOffAutoStop(isStreaming = true, bleConnected = false, vehicleMainPowerOn = false, isSimulated = false, atTimestampSec = 1_760_000_038.0)

        assertNotNull(firstFreeze)
        assertNull("同一会话二次冻结必须幂等返回 null", secondFreeze)
        assertNull("熄火归档对已冻结会话不得生成重复包", powerOffAction?.frozenPacket)

        val packet = requireNotNull(firstFreeze)
        // Even if the same FrozenTripArchivePacket is submitted twice, only 1 formal file is created.
        coord.archiveFrozenPacketSync(packet)
        coord.archiveFrozenPacketSync(packet)

        val all = store.loadAll()
        assertEquals(1, all.size)
        assertEquals(sessionId, all.firstOrNull()?.id)
    }

    // MARK: - 4. Long-Distance Ride (> 20,000 Track Points) Without Truncation & Bounded Memory

    @Test
    fun testLongDistanceRideOver20000PointsPreservesAllPointsAndBoundsMemory() {
        val store = TripRecorderStore(storageDir = tempDir)
        val hub = CustomRideSessionHub()
        val coord = TripDraftCoordinator(
            sessionHub = hub,
            recorderStore = store,
            config = TripDraftCoordinatorConfig(flushIntervalSec = 15.0, flushPointThreshold = 2_500)
        )

        val totalPoints = 25_000
        val batchSize = 2_500
        var maxInMemoryObserved = 0
        for (batch in 0 until (totalPoints / batchSize)) {
            val offset = batch * batchSize
            feedRideSamples(
                hub,
                count = batchSize,
                startUptime = 100.0 + offset.toDouble(),
                startWall = 1_760_000_000.0 + offset.toDouble(),
                speedKmh = 36.0
            )
            maxInMemoryObserved = maxOf(maxInMemoryObserved, hub.inMemoryTrackPointCount)
            assertTrue(coord.flushActiveDraftSync())
            assertEquals(0, hub.inMemoryTrackPointCount)
        }

        assertTrue("增量落盘释放后内存缓冲应远小于总点数", maxInMemoryObserved < 5_000)
        assertEquals(totalPoints, hub.totalRecordedTrackPointCount)

        val frozen = requireNotNull(
            hub.freezeAndDetachActiveSessionForArchive(
                atTimestampSec = 1_760_000_000.0 + totalPoints.toDouble(),
                reason = "manual"
            )
        )
        val result = coord.archiveFrozenPacketSync(frozen)
        assertTrue("Archive > 20,000 points failed: ${result.exceptionOrNull()}", result.isSuccess)
        assertEquals("超长骑行必须突破 20,000 点限制完整保留", totalPoints, result.getOrThrow().trackPoints.size)

        val loaded = store.loadAll()
        assertEquals(1, loaded.size)
        assertEquals(totalPoints, loaded.firstOrNull()?.trackPoints?.size)
    }

    // MARK: - 5. Write-Order Consistency (track.jsonl Ahead of meta.json)

    @Test
    fun testRecoveryHandlesTrackJSONLAheadOfMetaCheckpoint() {
        val store = TripRecorderStore(storageDir = tempDir)
        val hub = CustomRideSessionHub()
        val coord = TripDraftCoordinator(sessionHub = hub, recorderStore = store)

        feedRideSamples(hub, count = 15)
        val sessionId = requireNotNull(hub.currentSessionId)
        assertTrue(coord.flushActiveDraftSync())

        // Simulate crash AFTER track.jsonl appended seq 16..20 & synced, BEFORE meta.json updated.
        val sb = StringBuilder()
        for (seq in 16..20) {
            val pt = TripTrackPoint(
                timestamp = 1_760_000_000.0 + seq.toDouble(),
                latitude = 31.24 + seq.toDouble() * 0.0001,
                longitude = 121.48 + seq.toDouble() * 0.0001,
                altitudeMeters = 10.0,
                speedKmh = 36.0,
                powerWatts = 600.0,
                cellDeltaMv = 20,
                // Two identical cell replies, each reused by several track points.
                cellDeltaSampleTimestamp = if (seq < 19) 1_760_000_015.875 else 1_760_000_018.125
            )
            sb.append(TripJsonCodec.encodeSequencedTrackPoint(SequencedTripTrackPoint(seq = seq, point = pt)))
            sb.append('\n')
        }
        store.underlyingFileSystem.appendAndSync(
            sb.toString().toByteArray(Charsets.UTF_8),
            coord.draftTrackFile(sessionId),
            fileProtection = false
        )

        val freshCoord = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = store)
        val report = freshCoord.performStartupRecoverySync()
        assertEquals(1, report.recoverableDrafts.size)
        assertEquals(20, report.recoverableDrafts.firstOrNull()?.trackPointCount)
        assertEquals(20, report.recoverableDrafts.firstOrNull()?.actualMaxSequence)

        val res = freshCoord.recoverDraftSync(sessionId)
        assertTrue("Expected recovery of all 20 points when track.jsonl is ahead of meta.json", res.isSuccess)
        val recovered = res.getOrThrow().toCoreTrip().trackPoints
        assertEquals(20, recovered.size)
        assertNull(recovered[14].cellDeltaSampleTimestamp)
        assertEquals(
            listOf(1_760_000_015.875, 1_760_000_015.875, 1_760_000_015.875, 1_760_000_018.125, 1_760_000_018.125),
            recovered.drop(15).map { it.cellDeltaSampleTimestamp }
        )
    }

    // MARK: - 6. Corrupted Tail Truncation in track.jsonl

    @Test
    fun testCorruptedTrackJSONLTailIsSafelyTruncatedAndResumable() {
        val store = TripRecorderStore(storageDir = tempDir)
        val hub = CustomRideSessionHub()
        val coord = TripDraftCoordinator(sessionHub = hub, recorderStore = store)

        feedRideSamples(hub, count = 18)
        val sessionId = requireNotNull(hub.currentSessionId)
        assertTrue(coord.flushActiveDraftSync())

        val trackFile = coord.draftTrackFile(sessionId)
        val partialGarbage = "{\"seq\":19,\"point\":{\"timestamp\":17600000".toByteArray(Charsets.UTF_8)
        store.underlyingFileSystem.appendAndSync(partialGarbage, trackFile, fileProtection = false)

        val parsed = coord.parseTrackJSONL(trackFile, truncateCorruptedTail = true)
        assertTrue(parsed.hadCorruptedTail)
        assertEquals(18, parsed.points.size)
        assertEquals(18, parsed.maxValidSequence)

        // Append a new valid line after truncation and verify clean parse.
        val validNext = SequencedTripTrackPoint(
            seq = 19,
            point = TripTrackPoint(
                timestamp = 1_760_000_019.0,
                latitude = 31.25,
                longitude = 121.49,
                altitudeMeters = 10.0,
                speedKmh = 36.0,
                powerWatts = 500.0,
                cellDeltaMv = null
            )
        )
        val lineData = (TripJsonCodec.encodeSequencedTrackPoint(validNext) + "\n").toByteArray(Charsets.UTF_8)
        store.underlyingFileSystem.appendAndSync(lineData, trackFile, fileProtection = false)

        val reparsed = coord.parseTrackJSONL(trackFile, truncateCorruptedTail = false)
        assertFalse(reparsed.hadCorruptedTail)
        assertEquals(19, reparsed.points.size)
        assertEquals(19, reparsed.maxValidSequence)
    }

    // MARK: - 7. Corrupted Formal Trip Quarantined (Never Silently Deleted) + Recovered from Draft

    @Test
    fun testCorruptedFormalTripIsQuarantinedAndRecoveredFromValidDraft() {
        val store = TripRecorderStore(storageDir = tempDir)
        val hub = CustomRideSessionHub()
        val coord = TripDraftCoordinator(sessionHub = hub, recorderStore = store)

        feedRideSamples(hub, count = 22)
        val sessionId = requireNotNull(hub.currentSessionId)
        assertTrue(coord.flushActiveDraftSync())

        // Write a corrupted formal file with the same sessionId.
        val corruptedFormalFile = File(tempDir, "trip_1760000000_$sessionId.json")
        corruptedFormalFile.writeText("{corrupted-json-truncated", Charsets.UTF_8)

        val freshCoord = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = store)
        val report = freshCoord.performStartupRecoverySync()

        // Corrupted formal file must be moved to Quarantine/, not silently deleted.
        assertFalse(corruptedFormalFile.exists())
        assertEquals(1, report.quarantinedArtifacts.size)
        assertTrue(report.quarantinedArtifacts[0].quarantinedFile.exists())
        assertTrue(report.quarantinedArtifacts[0].quarantinedFile.path.contains("Quarantine"))

        // Valid draft must still be surfaced for recovery.
        assertEquals(1, report.recoverableDrafts.size)
        assertEquals(sessionId, report.recoverableDrafts.firstOrNull()?.sessionId)

        val recovered = freshCoord.recoverDraftSync(sessionId)
        assertTrue("Expected recovery from valid draft after quarantining corrupted formal file", recovered.isSuccess)
        assertEquals(sessionId, recovered.getOrThrow().id)
        assertEquals(22, recovered.getOrThrow().trackPoints.size)
    }

    // MARK: - 8. Unified Arbitration Deduplicates Valid Formal File + Stale PendingRetry + Stale Draft

    @Test
    fun testStartupArbitrationCleansRedundantDraftAndPendingRetryWhenFormalTripIsValid() {
        val store = TripRecorderStore(storageDir = tempDir)
        val hub = CustomRideSessionHub()
        val coord = TripDraftCoordinator(sessionHub = hub, recorderStore = store)

        feedRideSamples(hub, count = 25)
        val sessionId = requireNotNull(hub.currentSessionId)
        assertTrue(coord.flushActiveDraftSync())

        val summary = CustomTripArchiveSummary(
            id = sessionId,
            startedAt = 1_760_000_000.0,
            endedAt = 1_760_000_025.0,
            distanceKm = 0.25,
            durationSec = 25.0,
            maxSpeedKmh = 36.0,
            avgSpeedKmh = 36.0,
            peakPowerWatts = 650.0,
            peakRegenWatts = 0.0,
            consumedWh = 5.0,
            regenWh = 0.0,
            avgWhPerKm = 20.0,
            maxCellDeltaMv = null,
            maxCellTempC = null,
            maxMosTempC = null,
            archiveReason = "manual"
        )
        val formalTrip = RecordedTrip(summary = summary, trackPoints = emptyList())
        store.save(formalTrip)

        // Also leave behind a redundant PendingRetries/<sessionId>.json and Drafts/<sessionId>/.
        val pendingDir = File(tempDir, "PendingRetries").apply { mkdirs() }
        val pendingRecord = PendingRetryTripRecord(trip = formalTrip, retryCount = 1, lastErrorMessage = "old")
        File(pendingDir, "$sessionId.json").writeText(TripJsonCodec.encodePendingRetryRecord(pendingRecord), Charsets.UTF_8)

        val freshCoord = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = store)
        val report = freshCoord.performStartupRecoverySync()
        assertTrue(report.cleanedRedundantSessionIds.contains(sessionId))
        assertTrue(report.recoverableDrafts.isEmpty())
        assertTrue(report.pendingFailedTrips.isEmpty())
        assertFalse(coord.draftDirectory(sessionId).exists())
        assertFalse(coord.pendingRetryFile(sessionId).exists())
        assertEquals(1, store.loadAll().size)
    }

    // MARK: - 9. ENOSPC Disk-Full Injection -> PendingRetries -> Auto-Retry Succeeds

    @Test
    fun testENOSPCFailureEnqueuesPendingRetryAndAutoRetriesSuccessfully() {
        val faultFS = FaultInjectingTripFileSystem()
        val counterLock = Any()
        var formalWriteAttempts = 0
        faultFS.writeAtomicHook = { file, _ ->
            if (file.name.startsWith("trip_")) {
                val attempt = synchronized(counterLock) {
                    formalWriteAttempts += 1
                    formalWriteAttempts
                }
                if (attempt <= 2) {
                    throw enospc("No space left on device")
                }
            }
        }

        val store = TripRecorderStore(storageDir = tempDir, underlyingFileSystem = faultFS)
        val hub = CustomRideSessionHub()
        val fastConfig = TripDraftCoordinatorConfig(
            flushIntervalSec = 15.0,
            flushPointThreshold = 30,
            retryBackoffIntervalsSec = listOf(0.05, 0.05, 0.05),
            maxAutoRetries = 3
        )
        val coord = TripDraftCoordinator(sessionHub = hub, recorderStore = store, config = fastConfig)

        val savedLatch = CountDownLatch(1)
        var savedPoints = 0
        coord.setOnTripSaved { saved ->
            savedPoints = saved.trackPoints.size
            savedLatch.countDown()
        }

        feedRideSamples(hub, count = 20)
        val packet = requireNotNull(hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_760_000_025.0, reason = "manual"))
        val initialResult = coord.archiveFrozenPacketSync(packet)
        assertTrue("Expected initial ENOSPC failure", initialResult.isFailure)
        val err = initialResult.exceptionOrNull()
        assertTrue("Expected OutOfSpace, got $err", err is TripPersistenceError.OutOfSpace)
        assertTrue((err as TripPersistenceError).userFacingMessage.contains("存储空间不足"))

        assertEquals(1, coord.currentState().pendingFailedTrips.size)
        assertTrue(coord.pendingRetryFile(packet.sessionId).exists())

        assertTrue("auto retry should succeed on 3rd attempt", savedLatch.await(5, TimeUnit.SECONDS))
        assertEquals(20, savedPoints)
        coord.waitForPendingIO()

        assertTrue(coord.currentState().pendingFailedTrips.isEmpty())
        assertNull(coord.currentState().lastErrorMessage)
        assertEquals(1, store.loadAll().size)
    }

    // MARK: - 10. Total Disk Unwritable -> In-Memory Fallback + Chinese Error Banner + Manual Retry

    @Test
    fun testUnwritableDiskKeepsInMemoryPendingTripAndManualRetrySucceeds() {
        val faultFS = FaultInjectingTripFileSystem()
        val lock = Any()
        var blockAllWrites = true
        faultFS.writeAtomicHook = { _, _ ->
            if (synchronized(lock) { blockAllWrites }) {
                throw eacces("Permission denied")
            }
        }

        val store = TripRecorderStore(storageDir = tempDir, underlyingFileSystem = faultFS)
        val hub = CustomRideSessionHub()
        val coord = TripDraftCoordinator(
            sessionHub = hub,
            recorderStore = store,
            config = TripDraftCoordinatorConfig(
                flushIntervalSec = 15.0,
                flushPointThreshold = 30,
                retryBackoffIntervalsSec = listOf(0.02),
                maxAutoRetries = 0
            )
        )

        feedRideSamples(hub, count = 20)
        val packet = requireNotNull(hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_760_000_025.0, reason = "manual"))
        val first = coord.archiveFrozenPacketSync(packet)
        assertTrue("Expected failure when disk is unwritable", first.isFailure)

        val state = coord.currentState()
        assertEquals("磁盘完全不可写时必须保留内存兜底记录", 1, state.pendingFailedTrips.size)
        assertNotNull(state.lastErrorMessage)
        assertTrue(state.lastErrorMessage?.contains("权限") == true)

        // Restore write permission and invoke manual retry.
        synchronized(lock) { blockAllWrites = false }
        val retryResult = coord.retryFailedTripSync(packet.sessionId)
        assertTrue("Manual retry should succeed after permission restored, got: ${retryResult.exceptionOrNull()}", retryResult.isSuccess)
        val saved = retryResult.getOrThrow()
        assertEquals(packet.sessionId, saved.id)
        assertEquals(20, saved.trackPoints.size)

        assertTrue(coord.currentState().pendingFailedTrips.isEmpty())
        assertNull(coord.currentState().lastErrorMessage)
        assertEquals(1, store.loadAll().size)
    }

    // MARK: - 11. Legacy Backward Compatibility (Stage 1 Summary-Only & Stage 2 schemaVersion = 1)

    @Test
    fun testLegacyStage1AndStage2FilesLoadExportDeleteWithoutRewriting() {
        val store = TripRecorderStore(storageDir = tempDir)

        // Stage 1 summary-only JSON (no schemaVersion, no trackPoints).
        val stage1Summary = CustomTripArchiveSummary(
            id = "LEGACY-STAGE1-001",
            startedAt = 1_750_000_000.0,
            endedAt = 1_750_000_600.0,
            distanceKm = 5.2,
            durationSec = 600.0,
            maxSpeedKmh = 45.0,
            avgSpeedKmh = 31.2,
            peakPowerWatts = 1800.0,
            peakRegenWatts = 300.0,
            consumedWh = 120.0,
            regenWh = 10.0,
            avgWhPerKm = 21.15,
            maxCellDeltaMv = 32,
            maxCellTempC = 39.0,
            maxMosTempC = 52.0,
            archiveReason = "stop_stream"
        )
        val stage1File = File(tempDir, "trip_1750000000_LEGACY-STAGE1-001.json")
        val stage1Bytes = stage1Summary.toJsonString().toByteArray(Charsets.UTF_8)
        stage1File.writeBytes(stage1Bytes)

        // Stage 2 schemaVersion = 1 RecordedTrip JSON.
        val stage2Summary = CustomTripArchiveSummary(
            id = "LEGACY-STAGE2-002",
            startedAt = 1_750_100_000.0,
            endedAt = 1_750_100_300.0,
            distanceKm = 2.8,
            durationSec = 300.0,
            maxSpeedKmh = 42.0,
            avgSpeedKmh = 33.6,
            peakPowerWatts = 1500.0,
            peakRegenWatts = 250.0,
            consumedWh = 65.0,
            regenWh = 5.0,
            avgWhPerKm = 21.4,
            maxCellDeltaMv = 25,
            maxCellTempC = 36.0,
            maxMosTempC = 48.0,
            archiveReason = "manual"
        )
        val stage2Trip = RecordedTrip(
            schemaVersion = 1,
            summary = stage2Summary,
            trackPoints = listOf(
                TripTrackPoint(
                    timestamp = 1_750_100_010.0,
                    latitude = 31.23,
                    longitude = 121.47,
                    altitudeMeters = 10.0,
                    speedKmh = 32.0,
                    powerWatts = 700.0,
                    cellDeltaMv = 22
                )
            )
        )
        val stage2File = File(tempDir, "trip_1750100000_LEGACY-STAGE2-002.json")
        val stage2Bytes = TripJsonCodec.encodeRecordedTrip(stage2Trip).toByteArray(Charsets.UTF_8)
        stage2File.writeBytes(stage2Bytes)

        // Startup recovery must not rewrite or quarantine legacy files.
        val coord = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = store)
        val report = coord.performStartupRecoverySync()
        assertTrue(report.quarantinedArtifacts.isEmpty())
        assertArrayEquals(stage1Bytes, stage1File.readBytes())
        assertArrayEquals(stage2Bytes, stage2File.readBytes())

        val loaded = store.loadAll()
        assertEquals(2, loaded.size)
        assertEquals("LEGACY-STAGE2-002", loaded.first().id)
        assertEquals("LEGACY-STAGE1-001", loaded.last().id)

        // GPX & CSV export + delete work cleanly.
        val exportDir = File(tempDir, "exports").apply { mkdirs() }
        val gpxFile = store.exportGPXFile(stage2Trip, exportDir)
        val csvFile = store.exportCSVFile(stage2Trip, exportDir)
        assertTrue(gpxFile.exists())
        assertTrue(csvFile.exists())
        store.delete("LEGACY-STAGE1-001")
        assertEquals(1, store.loadAll().size)
    }

    // MARK: - 12. Pure In-Memory Mode & Short-Move (< 100m) Filtering

    @Test
    fun testPureInMemoryHubWorksWithoutCoordinatorAndFiltersShortMoves() {
        // Pure in-memory mode (no TripDraftCoordinator attached).
        val hub = CustomRideSessionHub()
        feedRideSamples(hub, count = 25)
        val recorded = requireNotNull(hub.finalizeAndArchiveRecordedTrip(atTimestampSec = 1_760_000_030.0, reason = "manual"))
        assertEquals(25, recorded.trackPoints.size)
        assertTrue(recorded.summary.distanceKm > 0.2)

        // Short move (< 100m, e.g. 5 seconds at 18 km/h = 25 meters) should be filtered out and draft cleaned.
        val store = TripRecorderStore(storageDir = tempDir)
        val hub2 = CustomRideSessionHub()
        val coord = TripDraftCoordinator(sessionHub = hub2, recorderStore = store)
        coord.startMonitoring()

        feedRideSamples(hub2, count = 5, speedKmh = 18.0)
        val shortSessionId = requireNotNull(hub2.currentSessionId)
        assertTrue(coord.flushActiveDraftSync())
        assertTrue(coord.draftDirectory(shortSessionId).exists())

        val frozenShort = hub2.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_760_000_010.0, reason = "manual")
        assertNull("短于 100 米的挪车不应生成正式归档包", frozenShort)
        coord.waitForPendingIO()

        assertTrue(store.loadAll().isEmpty())
        assertFalse(coord.draftDirectory(shortSessionId).exists())
        coord.stopMonitoring()
    }

    // MARK: - 13. Previous Trip Save Failure Must Not Block New Ride Session

    @Test
    fun testPreviousTripSaveFailureDoesNotBlockNewRideSession() {
        val faultFS = FaultInjectingTripFileSystem()
        val lock = Any()
        var failFormalWrites = true
        faultFS.writeAtomicHook = { file, _ ->
            if (synchronized(lock) { failFormalWrites } && file.name.startsWith("trip_")) {
                throw enospc("No space left on device for session A")
            }
        }

        val store = TripRecorderStore(storageDir = tempDir, underlyingFileSystem = faultFS)
        val hub = CustomRideSessionHub()
        val coord = TripDraftCoordinator(
            sessionHub = hub,
            recorderStore = store,
            config = TripDraftCoordinatorConfig(
                flushIntervalSec = 15.0,
                flushPointThreshold = 30,
                retryBackoffIntervalsSec = listOf(0.05),
                maxAutoRetries = 0
            )
        )

        // Ride A fails to save
        feedRideSamples(hub, count = 20, startUptime = 100.0, startWall = 1_760_000_000.0, baseLat = 31.20)
        val sessionA = requireNotNull(hub.currentSessionId)
        val packetA = requireNotNull(hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_760_000_025.0, reason = "manual"))
        assertTrue("Session A should fail to save", coord.archiveFrozenPacketSync(packetA).isFailure)
        assertEquals(1, coord.currentState().pendingFailedTrips.size)

        // Disk recovers; Ride B starts immediately and saves cleanly without being blocked by Ride A's failure
        synchronized(lock) { failFormalWrites = false }
        feedRideSamples(hub, count = 25, startUptime = 200.0, startWall = 1_760_001_000.0, baseLat = 31.30)
        val sessionB = requireNotNull(hub.currentSessionId)
        assertNotEquals(sessionA, sessionB)
        val packetB = requireNotNull(hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_760_001_030.0, reason = "manual"))
        val resB = coord.archiveFrozenPacketSync(packetB)
        assertTrue("Session B must not be blocked by Session A failure: ${resB.exceptionOrNull()}", resB.isSuccess)
        assertEquals(sessionB, resB.getOrThrow().id)
        assertEquals(25, resB.getOrThrow().trackPoints.size)

        // Manually retry Session A -> both trips coexist independently
        val retryA = coord.retryFailedTripSync(sessionA)
        assertTrue("Retry of Session A should succeed: ${retryA.exceptionOrNull()}", retryA.isSuccess)
        val all = store.loadAll()
        assertEquals(2, all.size)
        assertEquals(setOf(sessionA, sessionB), all.map { it.id }.toSet())
    }

    // MARK: - 14. Consecutive Multi-Crash Recovery with Coexisting Corrupted Artifact

    @Test
    fun testConsecutiveMultiCrashRecoveryWithCoexistingCorruptedFile() {
        val store = TripRecorderStore(storageDir = tempDir)

        // Crash 1 leaves Draft 1
        val hub1 = CustomRideSessionHub()
        val coord1 = TripDraftCoordinator(sessionHub = hub1, recorderStore = store)
        feedRideSamples(hub1, count = 20, startUptime = 100.0, startWall = 1_760_000_000.0, baseLat = 31.21)
        val s1 = requireNotNull(hub1.currentSessionId)
        assertTrue(coord1.flushActiveDraftSync())

        // Crash 2 leaves Draft 2
        val hub2 = CustomRideSessionHub()
        val coord2 = TripDraftCoordinator(sessionHub = hub2, recorderStore = store)
        feedRideSamples(hub2, count = 30, startUptime = 50.0, startWall = 1_760_003_600.0, baseLat = 31.25)
        val s2 = requireNotNull(hub2.currentSessionId)
        assertNotEquals(s1, s2)
        assertTrue(coord2.flushActiveDraftSync())

        // Also leave a corrupted formal file for an unrelated session
        val brokenFile = File(tempDir, "trip_1760000100_BROKEN-999.json")
        brokenFile.writeText("{not-valid-json", Charsets.UTF_8)

        // Cold start 3: unified arbitration must surface BOTH drafts independently and quarantine broken file
        val coord3 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = store)
        val report = coord3.performStartupRecoverySync()
        assertEquals(1, report.quarantinedArtifacts.size)
        assertEquals(2, report.recoverableDrafts.size)
        assertEquals(setOf(s1, s2), report.recoverableDrafts.map { it.sessionId }.toSet())

        assertTrue("Recover s1 failed", coord3.recoverDraftSync(s1).isSuccess)
        assertTrue("Recover s2 failed", coord3.recoverDraftSync(s2).isSuccess)

        val all = store.loadAll()
        assertEquals(2, all.size)
        val t1 = requireNotNull(all.firstOrNull { it.id == s1 })
        val t2 = requireNotNull(all.firstOrNull { it.id == s2 })
        assertEquals(20, t1.trackPoints.size)
        assertEquals(30, t2.trackPoints.size)
    }

    // MARK: - 15. Cross-Reboot Monotonic Clock Reset Preserves Active Duration Without Crash Gap

    @Test
    fun testCrossRebootMonotonicClockResetPreservesActiveDurationWithoutCrashGap() {
        val store = TripRecorderStore(storageDir = tempDir)
        val hub1 = CustomRideSessionHub()
        val coord1 = TripDraftCoordinator(sessionHub = hub1, recorderStore = store)

        // Ride for 30 seconds (29s of active intervals) at wall clock T=1_760_000_000, uptime=5000..5029
        feedRideSamples(hub1, count = 30, startUptime = 5000.0, startWall = 1_760_000_000.0)
        val sessionId = requireNotNull(hub1.currentSessionId)
        val recordedDurationBeforeCrash = hub1.currentSessionDurationSec
        assertEquals(29.0, recordedDurationBeforeCrash, 0.5)
        assertTrue(coord1.flushActiveDraftSync())

        // Simulate device reboot 2 hours later (wall clock +7200s, monotonic uptime reset to 10s).
        val rebootTime = 1_760_007_200.0
        val coord2 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = store)
        val report = coord2.performStartupRecoverySync(nowSec = rebootTime)
        val draft = requireNotNull(report.recoverableDrafts.firstOrNull { it.sessionId == sessionId })
        assertEquals("崩溃/重启间隔 2 小时绝不能计入有效骑行时长", 29.0, draft.durationSec, 0.5)

        val recovered = coord2.recoverDraftSync(sessionId)
        assertTrue("Recovery failed: ${recovered.exceptionOrNull()}", recovered.isSuccess)
        val trip = recovered.getOrThrow()
        assertEquals(29.0, trip.summary.durationSec, 0.5)
        assertTrue(trip.summary.durationSec < 60.0)
    }

    // MARK: - 16. Rev 2: Partial 17-Byte JSONL Write + ENOSPC -> Backoff -> Rescan/Truncate -> Full Archive

    @Test
    fun testPartial17ByteJSONLWriteThenENOSPCRescansTruncatesAndCompletesArchive() {
        val faultFS = FaultInjectingTripFileSystem()
        val baseFS = DefaultTripFileSystem()
        val lock = Any()
        var injectPartialENOSPC = false
        var appendCallCount = 0
        faultFS.appendAndSyncHook = { file, data ->
            val shouldInject = synchronized(lock) {
                appendCallCount += 1
                injectPartialENOSPC
            }
            if (shouldInject) {
                // Actually write the first 17 bytes of partial JSONL to disk, then fail with ENOSPC!
                val partial = data.copyOfRange(0, minOf(17, data.size))
                baseFS.appendAndSync(partial, file, fileProtection = false)
                throw enospc("No space left on device after 17 bytes")
            }
        }

        val store = TripRecorderStore(storageDir = tempDir, underlyingFileSystem = faultFS)
        val hub = CustomRideSessionHub()
        val coord = TripDraftCoordinator(
            sessionHub = hub,
            recorderStore = store,
            config = TripDraftCoordinatorConfig(
                flushIntervalSec = 15.0,
                flushPointThreshold = 30,
                draftFlushFailureBackoffSec = listOf(5.0, 15.0, 30.0)
            )
        )

        // Flush first 10 points cleanly.
        feedRideSamples(hub, count = 10, startUptime = 100.0, startWall = 1_760_000_000.0)
        val sid = requireNotNull(hub.currentSessionId)
        assertTrue(coord.flushActiveDraftSync(nowSec = 1_760_000_010.0))
        assertEquals(0, hub.inMemoryTrackPointCount)

        // Feed 15 more points (seq 11..25) and trigger partial 17-byte write + ENOSPC.
        feedRideSamples(hub, count = 15, startUptime = 110.0, startWall = 1_760_000_010.0, baseLat = 31.2314)
        synchronized(lock) { injectPartialENOSPC = true }
        val failedFlush = coord.flushActiveDraftSync(nowSec = 1_760_000_025.0)
        assertFalse("部分写入 17 字节后 ENOSPC 必须返回失败", failedFlush)

        // Verify: meta.json checkpointSequence MUST stay at 10, memory points NOT released, error banner visible.
        val metaAfterFail = decodeMetaFromFile(coord.draftMetaFile(sid))
        assertEquals("写入失败绝不能推进 checkpointSequence", 10, metaAfterFail.checkpointSequence)
        assertEquals("未确认落盘的内存点绝不能被释放", 15, hub.inMemoryTrackPointCount)
        assertTrue(coord.currentState().lastErrorMessage?.contains("存储空间不足") == true)

        // Verify backoff throttling: calling flush 1s later (within 5s cooldown) must skip disk I/O.
        val callsBeforeCooldown = synchronized(lock) { appendCallCount }
        assertFalse(coord.flushActiveDraftSync(nowSec = 1_760_000_026.0))
        assertEquals("冷却期内必须跳过重复刷盘", callsBeforeCooldown, synchronized(lock) { appendCallCount })

        // Clear ENOSPC fault and retry after 5s cooldown -> must rescan, truncate 17-byte tail, append 11..25.
        synchronized(lock) { injectPartialENOSPC = false }
        assertTrue(coord.flushActiveDraftSync(nowSec = 1_760_000_031.0))
        assertEquals(0, hub.inMemoryTrackPointCount)
        assertNull(coord.currentState().lastErrorMessage)

        val metaAfterRecovery = decodeMetaFromFile(coord.draftMetaFile(sid))
        assertEquals(25, metaAfterRecovery.checkpointSequence)

        // Freeze & archive, then read actual formal JSON directly from disk to verify all 25 points intact.
        val packet = requireNotNull(hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_760_000_035.0, reason = "manual"))
        val archiveRes = coord.archiveFrozenPacketSync(packet)
        assertTrue("Expected archive success after ENOSPC recovery, got: ${archiveRes.exceptionOrNull()}", archiveRes.isSuccess)

        val formalFiles = listFormalJsonFiles(tempDir)
        assertEquals(1, formalFiles.size)
        val diskTrip = decodeRecordedTripFromFile(formalFiles[0])
        assertEquals(sid, diskTrip.id)
        assertEquals("正式文件必须完整包含全部 25 个连续轨迹点", 25, diskTrip.trackPoints.size)
        assertEquals(31.2304, diskTrip.trackPoints.first().latitude, 1e-6)
        assertEquals(31.2314, diskTrip.trackPoints[10].latitude, 1e-6)
        assertEquals(31.2314 + 14.0 * 0.0001, diskTrip.trackPoints.last().latitude, 1e-6)
    }

    // MARK: - 17. Rev 2: 40 Flushed + 10 Tail Points with EIO Read Failure -> Preserve Draft -> Retry Merges All 50

    @Test
    fun testArchiveWith40FlushedAnd10TailPointsHandlesEIOReadFailureAndRetriesToFull50Points() {
        val faultFS = FaultInjectingTripFileSystem()
        val lock = Any()
        var injectTrackEIO = false
        faultFS.readDataHook = { file ->
            if (synchronized(lock) { injectTrackEIO } && file.name == "track.jsonl") {
                throw eio()
            }
        }

        val store = TripRecorderStore(storageDir = tempDir, underlyingFileSystem = faultFS)
        val hub = CustomRideSessionHub()
        val coord = TripDraftCoordinator(
            sessionHub = hub,
            recorderStore = store,
            config = TripDraftCoordinatorConfig(retryBackoffIntervalsSec = listOf(0.05), maxAutoRetries = 0)
        )

        // Flush 40 points to track.jsonl, then accumulate 10 more points in memory tail.
        feedRideSamples(hub, count = 40, startUptime = 100.0, startWall = 1_760_000_000.0)
        val sid = requireNotNull(hub.currentSessionId)
        assertTrue(coord.flushActiveDraftSync())
        assertEquals(0, hub.inMemoryTrackPointCount)

        feedRideSamples(hub, count = 10, startUptime = 140.0, startWall = 1_760_000_040.0, baseLat = 31.2344)
        assertEquals(10, hub.inMemoryTrackPointCount)
        val packet = requireNotNull(hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_760_000_055.0, reason = "manual"))
        assertEquals(40, packet.lastFlushedSequence)
        assertEquals(10, packet.tailTrackPoints.size)
        assertEquals(50, packet.totalTrackPointCount)

        // Inject EIO when reading track.jsonl during archive.
        synchronized(lock) { injectTrackEIO = true }
        val failedResult = coord.archiveFrozenPacketSync(packet)
        assertTrue("track.jsonl 发生 EIO 读取失败时绝不能误报归档成功", failedResult.isFailure)

        // Verify: NO partial formal file written, draft preserved untouched, Quarantine empty, error visible.
        assertTrue("严禁写入仅含 10 点的残缺正式文件", listFormalJsonFiles(tempDir).isEmpty())
        assertTrue("原草稿目录必须完整保留", coord.draftTrackFile(sid).exists())
        assertFalse("EIO 读取失败绝不能移入 Quarantine", store.quarantineDir.exists())
        assertEquals(1, coord.currentState().pendingFailedTrips.size)
        assertNotNull(coord.currentState().lastErrorMessage)

        // Clear EIO fault and retry -> must merge all 50 points and write complete formal file.
        synchronized(lock) { injectTrackEIO = false }
        val retryRes = coord.retryFailedTripSync(sid)
        assertTrue("解除 EIO 后重试应完整合并 50 点，实际失败：${retryRes.exceptionOrNull()}", retryRes.isSuccess)
        assertEquals(50, retryRes.getOrThrow().trackPoints.size)

        // Verify actual formal file on disk contains all 50 consecutive points, and draft is now cleaned up.
        val formalFilesAfterRetry = listFormalJsonFiles(tempDir)
        assertEquals(1, formalFilesAfterRetry.size)
        val diskTrip = decodeRecordedTripFromFile(formalFilesAfterRetry[0])
        assertEquals(sid, diskTrip.id)
        assertEquals(50, diskTrip.trackPoints.size)
        assertEquals(31.2304, diskTrip.trackPoints.first().latitude, 1e-6)
        assertEquals(31.2344, diskTrip.trackPoints[40].latitude, 1e-6)
        assertFalse(coord.draftDirectory(sid).exists())
        assertFalse(coord.pendingRetryFile(sid).exists())
    }

    // MARK: - 18. Rev 2: Cross-Instance Idempotent Archive by Full sessionId Never Overwrites Formal File

    @Test
    fun testCrossInstanceIdempotentArchiveByFullSessionIdNeverOverwritesFormalTrip() {
        val store = TripRecorderStore(storageDir = tempDir)
        val hub1 = CustomRideSessionHub()
        val coord1 = TripDraftCoordinator(sessionHub = hub1, recorderStore = store)

        feedRideSamples(hub1, count = 50, startUptime = 100.0, startWall = 1_760_000_000.0)
        val sid = requireNotNull(hub1.currentSessionId)
        val packet1 = requireNotNull(hub1.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_760_000_060.0, reason = "manual"))
        assertTrue("Initial 50-point archive failed", coord1.archiveFrozenPacketSync(packet1).isSuccess)

        // Recreate a brand-new TripDraftCoordinator (empty in-memory archivedSuccessSessionIds)
        // and submit a duplicate packet with the same full sessionId but only 5 tail points.
        val coord2 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = store)
        val shortDuplicatePacket = FrozenTripArchivePacket(
            sessionId = sid,
            summary = packet1.summary,
            tailTrackPoints = packet1.tailTrackPoints.takeLast(5),
            lastFlushedSequence = 0,
            totalTrackPointCount = 5,
            reason = "manual",
            frozenAt = 1_760_000_065.0
        )
        val res2 = coord2.archiveFrozenPacketSync(shortDuplicatePacket)
        assertTrue("Cross-instance idempotent archive should return existing trip, got: ${res2.exceptionOrNull()}", res2.isSuccess)
        assertEquals(sid, res2.getOrThrow().id)
        assertEquals("跨实例幂等必须返回已有完整 50 点行程", 50, res2.getOrThrow().trackPoints.size)

        // Verify actual disk file is still 1 file with all 50 original points (never overwritten with 5 points).
        val formalFiles = listFormalJsonFiles(tempDir)
        assertEquals(1, formalFiles.size)
        val diskTrip = decodeRecordedTripFromFile(formalFiles[0])
        assertEquals(50, diskTrip.trackPoints.size)
    }

    // MARK: - 19. Rev 2: I/O Read Failure Never Quarantines or Deletes Valid Formal Files or Drafts

    @Test
    fun testIOReadFailureDuringStartupRecoveryNeverQuarantinesOrDeletesValidFiles() {
        val faultFS = FaultInjectingTripFileSystem()
        val lock = Any()
        var injectReadFailures = false
        faultFS.readDataHook = { file ->
            if (synchronized(lock) { injectReadFailures }) {
                if (file.name.startsWith("trip_")) {
                    throw eio()
                }
                if (file.name == "track.jsonl") {
                    throw eacces("Permission denied reading track")
                }
            }
        }

        val store = TripRecorderStore(storageDir = tempDir, underlyingFileSystem = faultFS)
        val hub1 = CustomRideSessionHub()
        val coord1 = TripDraftCoordinator(sessionHub = hub1, recorderStore = store)

        // Create 1 valid formal trip (session A, 25 points) and 1 valid draft (session B, 20 points).
        feedRideSamples(hub1, count = 25, startUptime = 100.0, startWall = 1_760_000_000.0)
        val sidA = requireNotNull(hub1.currentSessionId)
        val packetA = requireNotNull(hub1.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_760_000_030.0, reason = "manual"))
        coord1.archiveFrozenPacketSync(packetA)

        feedRideSamples(hub1, count = 20, startUptime = 200.0, startWall = 1_760_000_200.0, baseLat = 31.25)
        val sidB = requireNotNull(hub1.currentSessionId)
        assertTrue(coord1.flushActiveDraftSync())

        val formalFilesBefore = listFormalJsonFiles(tempDir)
        assertEquals(1, formalFilesBefore.size)
        val formalFile = formalFilesBefore[0]

        // Inject EIO on formal file & permissionDenied on draft track.jsonl, then run cold-start recovery.
        synchronized(lock) { injectReadFailures = true }
        val coord2 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = store)
        val report = coord2.performStartupRecoverySync()

        assertTrue("I/O 读取失败绝不能将有效文件移入 Quarantine", report.quarantinedArtifacts.isEmpty())
        assertFalse(store.quarantineDir.exists())
        assertTrue("有效正式文件必须保留在原路径", formalFile.exists())
        assertTrue("有效草稿必须保留在原路径", coord2.draftTrackFile(sidB).exists())
        assertNotNull("I/O 读取错误必须上报可见错误信息", coord2.currentState().lastErrorMessage)

        // Clear read failures and verify both session A and session B recover completely.
        synchronized(lock) { injectReadFailures = false }
        val reportAfter = coord2.performStartupRecoverySync()
        assertTrue(reportAfter.quarantinedArtifacts.isEmpty())
        assertEquals(sidA, store.loadAll().firstOrNull()?.id)
        assertEquals(25, store.loadAll().firstOrNull()?.trackPoints?.size)
        val recoveredB = coord2.recoverDraftSync(sidB)
        assertTrue("解除 I/O 故障后草稿 B 应成功恢复", recoveredB.isSuccess)
        assertEquals(20, recoveredB.getOrThrow().trackPoints.size)
    }

    // MARK: - 20. Rev 2: discardDraft Failure Preserves Draft & Surfaces Error Until Resolved

    @Test
    fun testDiscardDraftRemoveFailurePreservesDraftAndSurfacesErrorUntilResolved() {
        val faultFS = FaultInjectingTripFileSystem()
        val lock = Any()
        var failRemove = false
        faultFS.removeItemHook = { file ->
            if (synchronized(lock) { failRemove } && file.path.contains("Drafts")) {
                throw eacces("Cannot delete draft directory")
            }
        }

        val store = TripRecorderStore(storageDir = tempDir, underlyingFileSystem = faultFS)
        val hub1 = CustomRideSessionHub()
        val coord1 = TripDraftCoordinator(sessionHub = hub1, recorderStore = store)
        feedRideSamples(hub1, count = 20)
        val sid = requireNotNull(hub1.currentSessionId)
        assertTrue(coord1.flushActiveDraftSync())

        val coord2 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = store)
        val report = coord2.performStartupRecoverySync()
        assertEquals(1, report.recoverableDrafts.size)

        // Inject removal failure -> discardDraftSync must return failure, keep draft in list & on disk, show error.
        synchronized(lock) { failRemove = true }
        val failedDiscard = coord2.discardDraftSync(sid)
        assertTrue("删除草稿目录失败时绝不能静默返回成功", failedDiscard.isFailure)
        assertEquals("删除失败时 recoverableDrafts 必须保留该草稿", 1, coord2.currentState().recoverableDrafts.size)
        assertTrue(coord2.currentState().lastErrorMessage?.contains("放弃草稿失败") == true)
        assertTrue(coord2.draftDirectory(sid).exists())

        // Resolve fault -> discardDraftSync returns success and removes both disk dir and list item.
        synchronized(lock) { failRemove = false }
        val okDiscard = coord2.discardDraftSync(sid)
        assertTrue("解除故障后放弃草稿应成功，实际失败：${okDiscard.exceptionOrNull()}", okDiscard.isSuccess)
        assertTrue(coord2.currentState().recoverableDrafts.isEmpty())
        assertNull(coord2.currentState().lastErrorMessage)
        assertFalse(coord2.draftDirectory(sid).exists())
    }

    // MARK: - 21. Rev 3 (P0-1 Scene A): Formal 50pt EIO on Startup + 40pt Draft -> Recover Keeps 50pt Formal Trip

    @Test
    fun testP0_1FormalTripEIOOnStartupThenRecoverDraftPreserves50PointFormalTrip() {
        val faultFS = FaultInjectingTripFileSystem()
        val lock = Any()
        var failFormalRead = false
        faultFS.readDataHook = { file ->
            if (synchronized(lock) { failFormalRead } && file.name.startsWith("trip_")) {
                throw eio()
            }
        }

        val store = TripRecorderStore(storageDir = tempDir, underlyingFileSystem = faultFS)
        val hub = CustomRideSessionHub()
        val coord1 = TripDraftCoordinator(sessionHub = hub, recorderStore = store)

        // Flush 40 points into draft, then record 10 more and write 50pt formal trip directly while keeping 40pt draft.
        feedRideSamples(hub, count = 40, startUptime = 100.0, startWall = 1_760_000_000.0)
        val sid = requireNotNull(hub.currentSessionId)
        assertTrue(coord1.flushActiveDraftSync())

        // Snapshot 40pt draft files before archiving so we can simulate residual 40pt draft after formal save.
        val draftDir = coord1.draftDirectory(sid)
        val savedMeta = coord1.draftMetaFile(sid).readBytes()
        val savedTrack = coord1.draftTrackFile(sid).readBytes()

        feedRideSamples(hub, count = 10, startUptime = 140.0, startWall = 1_760_000_040.0, baseLat = 31.2344)
        val packet = requireNotNull(hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_760_000_055.0, reason = "manual"))
        assertTrue("Expected 50pt formal archive to succeed", coord1.archiveFrozenPacketSync(packet).isSuccess)

        // Restore residual 40pt draft on disk (simulating crash before draft cleanup).
        draftDir.mkdirs()
        coord1.draftMetaFile(sid).writeBytes(savedMeta)
        coord1.draftTrackFile(sid).writeBytes(savedTrack)

        // Startup scan with formal file EIO.
        synchronized(lock) { failFormalRead = true }
        val coord2 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = store)
        val report = coord2.performStartupRecoverySync()
        assertTrue("EIO 不得隔离正式文件", report.quarantinedArtifacts.isEmpty())
        assertNotNull(coord2.currentState().lastErrorMessage)

        // While formal file is still EIO, clicking recoverDraft MUST fail and MUST NOT overwrite formal trip.
        assertTrue("正式文件仍处于 EIO 不确定状态时，禁止低优先级草稿写入覆盖", coord2.recoverDraftSync(sid).isFailure)

        // Restore permission -> click recoverDraft -> MUST preserve 50pt formal trip and clean residual 40pt draft.
        synchronized(lock) { failFormalRead = false }
        val recoveredRes = coord2.recoverDraftSync(sid)
        assertTrue("恢复权限后应返回已有 50 点正式行程，实际失败：${recoveredRes.exceptionOrNull()}", recoveredRes.isSuccess)
        val recovered = recoveredRes.getOrThrow()
        assertEquals(sid, recovered.id)
        assertEquals("必须返回并保留 50 点正式行程，严禁被 40 点草稿覆盖", 50, recovered.trackPoints.size)

        val formalFiles = listFormalJsonFiles(tempDir)
        assertEquals(1, formalFiles.size)
        val diskTrip = decodeRecordedTripFromFile(formalFiles[0])
        assertEquals(sid, diskTrip.id)
        assertEquals("磁盘正式文件必须保持完整 50 点", 50, diskTrip.trackPoints.size)
        assertFalse("确认正式行程有效后应清理冗余 40 点草稿", draftDir.exists())
    }

    // MARK: - 22. Rev 3 (P0-1 Scene B): Full 50pt PendingRetry EIO on Startup + 40pt Draft -> Never Overwrite/Delete 50pt Copy

    @Test
    fun testP0_1FullPendingRetryEIOOnStartupThenRecoverNeverOverwritesWith40PointDraft() {
        val faultFS = FaultInjectingTripFileSystem()
        val lock = Any()
        var failPendingRead = false
        faultFS.readDataHook = { file ->
            if (synchronized(lock) { failPendingRead } && file.path.contains("PendingRetries")) {
                throw eio()
            }
        }

        val store = TripRecorderStore(storageDir = tempDir, underlyingFileSystem = faultFS)
        val hub = CustomRideSessionHub()
        val coord1 = TripDraftCoordinator(sessionHub = hub, recorderStore = store)

        // Create 40pt draft on disk.
        feedRideSamples(hub, count = 40, startUptime = 100.0, startWall = 1_760_000_000.0)
        val sid = requireNotNull(hub.currentSessionId)
        assertTrue(coord1.flushActiveDraftSync())

        // Also place a higher-priority 50pt full PendingRetry copy on disk.
        feedRideSamples(hub, count = 10, startUptime = 140.0, startWall = 1_760_000_040.0, baseLat = 31.2344)
        val packet = requireNotNull(hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_760_000_055.0, reason = "manual"))
        val full50Points = coord1.parseTrackJSONL(coord1.draftTrackFile(sid)).points.map { it.point } +
            packet.tailTrackPoints.map { it.point }
        assertEquals(50, full50Points.size)
        val fullRecord = PendingRetryTripRecord(
            trip = RecordedTrip(summary = packet.summary, trackPoints = full50Points),
            frozenPacket = null,
            retryCount = 1,
            lastErrorMessage = "磁盘曾满"
        )
        coord1.pendingRetriesRootDir.mkdirs()
        coord1.pendingRetryFile(sid).writeText(TripJsonCodec.encodePendingRetryRecord(fullRecord), Charsets.UTF_8)

        // Startup scan with PendingRetry EIO.
        synchronized(lock) { failPendingRead = true }
        val coord2 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = store)
        val report = coord2.performStartupRecoverySync()
        assertTrue("PendingRetry EIO 绝不得被隔离", report.quarantinedArtifacts.isEmpty())
        assertTrue(coord2.pendingRetryFile(sid).exists())

        // While PendingRetry is still EIO, clicking recoverDraft MUST fail & MUST preserve 50pt PendingRetry!
        assertTrue("PendingRetry 处于 EIO 不确定状态时，绝不得用 40 点草稿覆盖", coord2.recoverDraftSync(sid).isFailure)
        assertTrue("50 点待重试副本不得被删除", coord2.pendingRetryFile(sid).exists())

        // Restore PendingRetry read permission -> recoverDraft MUST promote 50pt PendingRetry instead of 40pt draft.
        synchronized(lock) { failPendingRead = false }
        val res = coord2.recoverDraftSync(sid)
        assertTrue("恢复权限后应成功保存 50 点行程，实际失败：${res.exceptionOrNull()}", res.isSuccess)
        assertEquals(sid, res.getOrThrow().id)
        assertEquals("必须恢复 50 点 PendingRetry 而非 40 点草稿", 50, res.getOrThrow().trackPoints.size)

        val formalFiles = listFormalJsonFiles(tempDir)
        assertEquals(1, formalFiles.size)
        val diskTrip = decodeRecordedTripFromFile(formalFiles[0])
        assertEquals("磁盘正式文件必须包含完整 50 点", 50, diskTrip.trackPoints.size)
        assertFalse(coord2.pendingRetryFile(sid).exists())
        assertFalse(coord2.draftDirectory(sid).exists())
    }

    // MARK: - 23. Rev 3 (P0-1 Scene C): FrozenPacket PendingRetry EIO on Startup + 40pt Draft -> Merges Full 50 Points

    @Test
    fun testP0_1FrozenPacketPendingRetryEIOOnStartupThenRecoverMergesFull50Points() {
        val faultFS = FaultInjectingTripFileSystem()
        val lock = Any()
        var failPendingRead = false
        faultFS.readDataHook = { file ->
            if (synchronized(lock) { failPendingRead } && file.path.contains("PendingRetries")) {
                throw eio()
            }
        }

        val store = TripRecorderStore(storageDir = tempDir, underlyingFileSystem = faultFS)
        val hub = CustomRideSessionHub()
        val coord1 = TripDraftCoordinator(sessionHub = hub, recorderStore = store)

        // Flush 40 points to draft, add 10 tail points, detach frozenPacket, and persist frozenPacket PendingRetry.
        feedRideSamples(hub, count = 40, startUptime = 100.0, startWall = 1_760_000_000.0)
        val sid = requireNotNull(hub.currentSessionId)
        assertTrue(coord1.flushActiveDraftSync())
        feedRideSamples(hub, count = 10, startUptime = 140.0, startWall = 1_760_000_040.0, baseLat = 31.2344)
        val packet = requireNotNull(hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_760_000_055.0, reason = "manual"))
        assertEquals(40, packet.lastFlushedSequence)
        assertEquals(10, packet.tailTrackPoints.size)

        val frozenRecord = PendingRetryTripRecord(
            trip = RecordedTrip(summary = packet.summary, trackPoints = emptyList()),
            frozenPacket = packet,
            retryCount = 1,
            lastErrorMessage = "先前读取草稿失败"
        )
        coord1.pendingRetriesRootDir.mkdirs()
        coord1.pendingRetryFile(sid).writeText(TripJsonCodec.encodePendingRetryRecord(frozenRecord), Charsets.UTF_8)

        // Startup scan with PendingRetry EIO.
        synchronized(lock) { failPendingRead = true }
        val coord2 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = store)
        coord2.performStartupRecoverySync()
        assertTrue(coord2.pendingRetryFile(sid).exists())
        assertTrue(coord2.draftTrackFile(sid).exists())

        // While EIO persists, recoverDraft must fail and keep both PendingRetry and draft intact.
        assertTrue("frozenPacket PendingRetry 不可读时，不得降级为 40 点草稿", coord2.recoverDraftSync(sid).isFailure)

        // Restore permission -> recoverDraft MUST merge 40pt draft + 10pt frozenPacket tail into full 50pt formal trip.
        synchronized(lock) { failPendingRead = false }
        val mergedRes = coord2.recoverDraftSync(sid)
        assertTrue("恢复权限后 frozenPacket 待重试应合并成功，实际失败：${mergedRes.exceptionOrNull()}", mergedRes.isSuccess)
        assertEquals(sid, mergedRes.getOrThrow().id)
        assertEquals("frozenPacket 待重试必须合并出完整 50 点", 50, mergedRes.getOrThrow().trackPoints.size)

        val formalFiles = listFormalJsonFiles(tempDir)
        assertEquals(1, formalFiles.size)
        val diskTrip = decodeRecordedTripFromFile(formalFiles[0])
        assertEquals(50, diskTrip.trackPoints.size)
        assertFalse(coord2.pendingRetryFile(sid).exists())
        assertFalse(coord2.draftDirectory(sid).exists())
    }

    // MARK: - 24. Rev 3 (P0-2 Variant 1): Complete 41st JSON Object Written Without Trailing '\n' Then ENOSPC -> Full 50 Points

    @Test
    fun testP0_2PartialWriteMissingNewlineAfter41stObjectThenENOSPCToFull50Points() {
        val faultFS = FaultInjectingTripFileSystem()
        val lock = Any()
        var injectMissingNewlineENOSPC = false
        faultFS.appendAndSyncHook = { file, data ->
            if (synchronized(lock) { injectMissingNewlineENOSPC } && file.name == "track.jsonl") {
                // Find the first '\n' in the batch (end of 41st complete JSON object) and write ONLY the JSON object WITHOUT '\n'.
                val nlIdx = data.indexOf(0x0A.toByte())
                if (nlIdx >= 0) {
                    FileOutputStream(file, true).use { fos ->
                        fos.write(data, 0, nlIdx)
                        fos.fd.sync()
                    }
                }
                throw enospc("No space left on device after writing 41st JSON without newline")
            }
        }

        val store = TripRecorderStore(storageDir = tempDir, underlyingFileSystem = faultFS)
        val hub = CustomRideSessionHub()
        val coord = TripDraftCoordinator(
            sessionHub = hub,
            recorderStore = store,
            config = TripDraftCoordinatorConfig(flushIntervalSec = 15.0, flushPointThreshold = 1000, draftFlushFailureBackoffSec = listOf(0.0))
        )

        // Flush first 40 points cleanly.
        feedRideSamples(hub, count = 40, startUptime = 100.0, startWall = 1_760_000_000.0)
        val sid = requireNotNull(hub.currentSessionId)
        assertTrue(coord.flushActiveDraftSync(nowSec = 1_760_000_040.0))

        // Add 10 more points (41..50); inject partial write of complete 41st JSON without '\n' + ENOSPC.
        feedRideSamples(hub, count = 10, startUptime = 140.0, startWall = 1_760_000_040.0, baseLat = 31.2344)
        synchronized(lock) { injectMissingNewlineENOSPC = true }
        assertFalse(coord.flushActiveDraftSync(nowSec = 1_760_000_050.0, bypassBackoff = true))

        // Verify checkpointSequence did NOT advance past 40 and memory points 41..50 were NOT evicted.
        val metaAfterFail = decodeMetaFromFile(coord.draftMetaFile(sid))
        assertEquals("缺失换行符的部分写入失败绝不得推进 checkpoint", 40, metaAfterFail.checkpointSequence)
        val snapAfterFail = requireNotNull(hub.captureActiveDraftSnapshot())
        assertEquals("内存 41..50 点绝不得提前释放", (41..50).toList(), snapAfterFail.unflushedTrackPoints.map { it.seq })

        // Verify parser treats unterminated 41st JSON object as incomplete tail (maxValidSequence == 40).
        val readFail = coord.readTrackJSONL(coord.draftTrackFile(sid), truncateCorruptedTail = false)
        assertTrue("Expected Valid parse with unterminated tail flag, got $readFail", readFail is TripFileReadOutcome.Valid)
        val parsedFail = (readFail as TripFileReadOutcome.Valid).value
        assertEquals(40, parsedFail.maxValidSequence)
        assertTrue(parsedFail.hadCorruptedTail)

        // Clear ENOSPC -> flush again -> must truncate unterminated 41st object, append 41..50 with '\n', and archive full 50 points.
        synchronized(lock) { injectMissingNewlineENOSPC = false }
        assertTrue(coord.flushActiveDraftSync(nowSec = 1_760_000_055.0, bypassBackoff = true))

        val metaAfterFix = decodeMetaFromFile(coord.draftMetaFile(sid))
        assertEquals(50, metaAfterFix.checkpointSequence)

        val packet = requireNotNull(hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_760_000_060.0, reason = "manual"))
        val archRes = coord.archiveFrozenPacketSync(packet)
        assertTrue("Expected 50pt archive to succeed, got: ${archRes.exceptionOrNull()}", archRes.isSuccess)
        assertEquals(50, archRes.getOrThrow().trackPoints.size)

        val formalFiles = listFormalJsonFiles(tempDir)
        assertEquals(1, formalFiles.size)
        val diskTrip = decodeRecordedTripFromFile(formalFiles[0])
        assertEquals(50, diskTrip.trackPoints.size)
        for (i in 0 until 50) {
            assertEquals(1_760_000_000.0 + i.toDouble(), diskTrip.trackPoints[i].timestamp, 0.001)
        }
    }

    // MARK: - 25. Rev 3 (P0-2 Variants 2 & 3): Complete Line + Multi-Line With Corrupt Tail Then ENOSPC -> Full 50 Points

    @Test
    fun testP0_2PartialWriteCompleteLineAndMultiLinePlusCorruptTailThenENOSPCToFull50Points() {
        for (mode in listOf("complete_one_line", "multi_line_plus_corrupt_tail")) {
            val subDir = File(tempDir, mode).apply { mkdirs() }
            val faultFS = FaultInjectingTripFileSystem()
            val lock = Any()
            var injectFault = false
            faultFS.appendAndSyncHook = { file, data ->
                if (synchronized(lock) { injectFault } && file.name == "track.jsonl") {
                    val newlineIndices = mutableListOf<Int>()
                    for (idx in data.indices) {
                        if (data[idx] == 0x0A.toByte()) newlineIndices.add(idx)
                    }
                    FileOutputStream(file, true).use { fos ->
                        if (mode == "complete_one_line" && newlineIndices.isNotEmpty()) {
                            fos.write(data, 0, newlineIndices[0] + 1)
                        } else if (mode == "multi_line_plus_corrupt_tail" && newlineIndices.size >= 3) {
                            val afterThirdNL = newlineIndices[2] + 1
                            val corruptEnd = minOf(data.size, afterThirdNL + 19)
                            fos.write(data, 0, corruptEnd)
                        }
                        fos.fd.sync()
                    }
                    throw enospc("No space left on device")
                }
            }

            val store = TripRecorderStore(storageDir = subDir, underlyingFileSystem = faultFS)
            val hub = CustomRideSessionHub()
            val coord = TripDraftCoordinator(
                sessionHub = hub,
                recorderStore = store,
                config = TripDraftCoordinatorConfig(flushIntervalSec = 15.0, flushPointThreshold = 1000, draftFlushFailureBackoffSec = listOf(0.0))
            )

            feedRideSamples(hub, count = 40, startUptime = 100.0, startWall = 1_760_000_000.0)
            val sid = requireNotNull(hub.currentSessionId)
            assertTrue(coord.flushActiveDraftSync(nowSec = 1_760_000_040.0))

            feedRideSamples(hub, count = 10, startUptime = 140.0, startWall = 1_760_000_040.0, baseLat = 31.2344)
            synchronized(lock) { injectFault = true }
            assertFalse(coord.flushActiveDraftSync(nowSec = 1_760_000_050.0, bypassBackoff = true))

            // Checkpoint must remain 40 and memory points must not be evicted on error.
            val metaFail = decodeMetaFromFile(coord.draftMetaFile(sid))
            assertEquals("mode=$mode 失败时不得推进 checkpoint", 40, metaFail.checkpointSequence)
            assertEquals(10, hub.captureActiveDraftSnapshot()?.unflushedTrackPoints?.size)

            // Resolve ENOSPC -> retry flush & archive -> verify exact 50 consecutive points on disk.
            synchronized(lock) { injectFault = false }
            assertTrue(coord.flushActiveDraftSync(nowSec = 1_760_000_055.0, bypassBackoff = true))

            val packet = requireNotNull(hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_760_000_060.0, reason = "manual"))
            val archRes = coord.archiveFrozenPacketSync(packet)
            assertTrue("mode=$mode 解除 ENOSPC 后应归档成功，实际失败：${archRes.exceptionOrNull()}", archRes.isSuccess)

            val formalFiles = listFormalJsonFiles(subDir)
            assertEquals(1, formalFiles.size)
            val diskTrip = decodeRecordedTripFromFile(formalFiles[0])
            assertEquals("mode=$mode 磁盘正式文件必须包含完整 50 点", 50, diskTrip.trackPoints.size)
            for (i in 0 until 50) {
                assertEquals(1_760_000_000.0 + i.toDouble(), diskTrip.trackPoints[i].timestamp, 0.001)
            }
        }
    }

    // MARK: - 26. Rev 3 (P1-1): Mid-File Corruption at Line 10 MUST NOT Truncate Lines 11..40

    @Test
    fun testP1_1MidFileCorruptionAtLine10NeverTruncatesLines11To40AndReportsError() {
        val store = TripRecorderStore(storageDir = tempDir)
        val hub = CustomRideSessionHub()
        val coord1 = TripDraftCoordinator(sessionHub = hub, recorderStore = store)

        feedRideSamples(hub, count = 40, startUptime = 100.0, startWall = 1_760_000_000.0)
        val sid = requireNotNull(hub.currentSessionId)
        assertTrue(coord1.flushActiveDraftSync())

        val trackFile = coord1.draftTrackFile(sid)
        val originalString = trackFile.readText(Charsets.UTF_8)
        val lines = originalString.split('\n').toMutableList()
        assertTrue(lines.size >= 40)

        // Corrupt ONLY line #10 (index 9), keeping lines 11..40 completely intact.
        lines[9] = "{\"seq\":10,\"point\":{\"BROKEN_MID_FILE"
        val corruptedData = lines.joinToString("\n").toByteArray(Charsets.UTF_8)
        trackFile.writeBytes(corruptedData)

        // Run cold-start scan (which calls parseTrackJSONLOnIOQueue with truncateCorruptedTail = true).
        val coord2 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = store)
        coord2.performStartupRecoverySync()

        // Verify disk file bytes are 100% preserved (lines 11..40 NOT destroyed/truncated!) and error is surfaced.
        assertArrayEquals("中间行损坏绝不得物理截断删除第 11～40 行", corruptedData, trackFile.readBytes())
        assertNotNull("中间行损坏必须显式报错", coord2.currentState().lastErrorMessage)

        // Direct read with truncateCorruptedTail = true must also return Corrupted without mutating the file.
        val readOutcome = coord2.readTrackJSONL(trackFile, truncateCorruptedTail = true)
        assertTrue("中间行损坏必须返回 Corrupted, got $readOutcome", readOutcome is TripFileReadOutcome.Corrupted)
        assertTrue("错误信息应包含损坏行号", (readOutcome as TripFileReadOutcome.Corrupted).reason.contains("10"))
        assertArrayEquals(corruptedData, trackFile.readBytes())
    }

    // MARK: - 27. Rev 3 (P1-2): Idempotent Lookup Skips Unrelated History, Isolates Unrelated EIO, Supports Legacy

    @Test
    fun testP1_2IdempotentLookupSkipsUnrelatedHistoryAndIsolatesUnrelatedEIOAndSupportsLegacy() {
        val faultFS = FaultInjectingTripFileSystem()
        val lock = Any()
        val readFileNames = mutableListOf<String>()
        var eioTargetFileName: String? = null

        faultFS.readDataHook = { file ->
            val name = file.name
            val failTarget = synchronized(lock) {
                readFileNames.add(name)
                eioTargetFileName
            }
            if (failTarget != null && name == failTarget) {
                throw eio()
            }
        }

        val store = TripRecorderStore(storageDir = tempDir, underlyingFileSystem = faultFS)

        // Seed 5 unrelated historical formal trips + 1 legacy non-standard named JSON file.
        val unrelatedFiles = mutableListOf<File>()
        for (i in 0 until 5) {
            val oldSummary = CustomTripArchiveSummary(
                id = "OLDHIST$i-1111-2222-3333-44444444444$i",
                startedAt = 1_750_000_000.0 + (i * 1000).toDouble(),
                endedAt = 1_750_000_500.0 + (i * 1000).toDouble(),
                distanceKm = 5.0,
                durationSec = 500.0,
                maxSpeedKmh = 40.0,
                avgSpeedKmh = 36.0,
                peakPowerWatts = 1000.0,
                peakRegenWatts = 100.0,
                consumedWh = 150.0,
                regenWh = 10.0,
                avgWhPerKm = 28.0,
                maxCellDeltaMv = null,
                maxCellTempC = null,
                maxMosTempC = null,
                archiveReason = "manual"
            )
            val savedFile = requireNotNull(store.save(RecordedTrip(summary = oldSummary, trackPoints = emptyList())))
            unrelatedFiles.add(savedFile)
        }

        val legacyId = "LEGACY-CUSTOM-NAME-SESSION-001"
        val legacySummary = CustomTripArchiveSummary(
            id = legacyId,
            startedAt = 1_740_000_000.0,
            endedAt = 1_740_000_300.0,
            distanceKm = 3.0,
            durationSec = 300.0,
            maxSpeedKmh = 38.0,
            avgSpeedKmh = 36.0,
            peakPowerWatts = 900.0,
            peakRegenWatts = 80.0,
            consumedWh = 90.0,
            regenWh = 8.0,
            avgWhPerKm = 27.0,
            maxCellDeltaMv = null,
            maxCellTempC = null,
            maxMosTempC = null,
            archiveReason = "manual"
        )
        val legacyFile = File(tempDir, "legacy_export_custom.json")
        legacyFile.writeText(legacySummary.toJsonString(), Charsets.UTF_8)

        // Inject EIO on one unrelated standard historical trip file.
        val brokenUnrelatedName = unrelatedFiles[0].name
        synchronized(lock) {
            readFileNames.clear()
            eioTargetFileName = brokenUnrelatedName
        }

        // Archive a brand-new trip: MUST NOT read any unrelated standard historical files and MUST NOT be blocked by unrelated EIO!
        val hub = CustomRideSessionHub()
        val coord = TripDraftCoordinator(sessionHub = hub, recorderStore = store)
        feedRideSamples(hub, count = 20, startUptime = 100.0, startWall = 1_760_000_000.0)
        val newSid = requireNotNull(hub.currentSessionId)
        val newPacket = requireNotNull(hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_760_000_025.0, reason = "manual"))

        val archRes = coord.archiveFrozenPacketSync(newPacket)
        assertTrue("无关历史文件 EIO 绝不得阻塞新行程归档，实际失败：${archRes.exceptionOrNull()}", archRes.isSuccess)
        assertEquals(newSid, archRes.getOrThrow().id)
        assertEquals(20, archRes.getOrThrow().trackPoints.size)

        val readsDuringNewArchive = synchronized(lock) { readFileNames.toList() }
        for (file in unrelatedFiles) {
            assertFalse(
                "幂等查询不应打开或解码无关标准命名历史文件：${file.name}",
                readsDuringNewArchive.contains(file.name)
            )
        }

        // Verify legacy non-standard filename is still discoverable via findValidFormalTrip!
        val foundLegacy = store.findValidFormalTrip(legacyId)
        assertTrue("旧版异名历史文件必须保持幂等查询兼容", foundLegacy is TripFileReadOutcome.Valid)
        assertEquals(legacyId, (foundLegacy as TripFileReadOutcome.Valid).value.id)
    }

    // MARK: - 28. Rev 4 (P0): Discard Draft MUST Protect FrozenPacket-Dependent Track Across PendingRetry EIO & Recovery

    @Test
    fun testRev4_P0DiscardDraftProtectsFrozenPacketDependencyAcrossPendingRetryEIOAndRecovery() {
        val scenarios = listOf("pendingStillEIOOnDiscard", "pendingRestoredOnDiscard", "explicitWholeTripDiscard")

        for (scenario in scenarios) {
            val subDir = File(tempDir, "rev4-p0-$scenario").apply { mkdirs() }
            val faultFS = FaultInjectingTripFileSystem()
            val lock = Any()
            var failPendingRead = false

            faultFS.readDataHook = { file ->
                if (synchronized(lock) { failPendingRead } && file.path.contains("${File.separator}PendingRetries${File.separator}")) {
                    throw eio()
                }
            }

            val store = TripRecorderStore(storageDir = subDir, underlyingFileSystem = faultFS)
            val hub = CustomRideSessionHub()
            val config = TripDraftCoordinatorConfig(maxAutoRetries = 0)
            val coord1 = TripDraftCoordinator(sessionHub = hub, recorderStore = store, config = config)

            // 1. Flush 40 points to draft, then add 10 more points in memory and freeze as frozenPacket.
            feedRideSamples(hub, count = 40, startUptime = 100.0, startWall = 1_760_000_000.0)
            val sid = requireNotNull(hub.currentSessionId)
            assertTrue(coord1.flushActiveDraftSync())

            feedRideSamples(hub, count = 10, startUptime = 140.0, startWall = 1_760_000_040.0)
            val packet = requireNotNull(hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_760_000_055.0, reason = "manual"))
            assertEquals(40, packet.lastFlushedSequence)
            assertEquals(10, packet.tailTrackPoints.size)
            assertEquals(50, packet.totalTrackPointCount)

            // 2. Persist PendingRetry carrying frozenPacket (depends on 40-point draft track).
            val pendingRecord = PendingRetryTripRecord(
                trip = RecordedTrip(summary = packet.summary, trackPoints = emptyList()),
                frozenPacket = packet,
                retryCount = 1,
                lastErrorMessage = "磁盘空间不足"
            )
            coord1.pendingRetriesRootDir.mkdirs()
            val pendingFile = coord1.pendingRetryFile(sid)
            pendingFile.writeText(TripJsonCodec.encodePendingRetryRecord(pendingRecord), Charsets.UTF_8)

            // 3. Cold-start scan while PendingRetry read throws EIO.
            synchronized(lock) { failPendingRead = true }
            val coord2 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = store, config = config)
            val report = coord2.performStartupRecoverySync()
            assertEquals("[$scenario] PendingRetry EIO 时草稿可被发现但不得覆盖", 1, report.recoverableDrafts.size)
            assertTrue(coord2.draftTrackFile(sid).exists())
            assertTrue(pendingFile.exists())

            when (scenario) {
                "pendingStillEIOOnDiscard" -> {
                    // Click discard while PendingRetry is STILL EIO -> MUST fail and preserve both draft & PendingRetry!
                    assertTrue("PendingRetry 仍 EIO 时绝不得允许删除草稿", coord2.discardDraftSync(sid).isFailure)
                    assertTrue("草稿轨迹必须保留", coord2.draftTrackFile(sid).exists())
                    assertTrue("PendingRetry 必须保留", pendingFile.exists())

                    // Restore permission -> full 50-point recovery must succeed!
                    synchronized(lock) { failPendingRead = false }
                    val recovered = coord2.recoverDraftSync(sid)
                    assertTrue("权限恢复后应可完整恢复 50 点，实际失败：${recovered.exceptionOrNull()}", recovered.isSuccess)
                    assertEquals(50, recovered.getOrThrow().trackPoints.size)
                    val loaded = store.loadAll()
                    assertEquals(1, loaded.size)
                    assertEquals(50, loaded[0].trackPoints.size)
                    for (i in 0 until 50) {
                        assertEquals(1_760_000_000.0 + i.toDouble(), loaded[0].trackPoints[i].timestamp, 0.001)
                    }
                }

                "pendingRestoredOnDiscard" -> {
                    // Restore permission BEFORE clicking discard -> PendingRetry holds frozenPacket depending on draft -> MUST refuse!
                    synchronized(lock) { failPendingRead = false }
                    val discardRes = coord2.discardDraftSync(sid)
                    assertTrue("PendingRetry 持有依赖草稿的 frozenPacket 时，单独放弃草稿必须被拒绝", discardRes.isFailure)
                    val errMsg = (discardRes.exceptionOrNull() as? TripPersistenceError)?.userFacingMessage.orEmpty()
                    assertTrue(errMsg.contains("依赖") || errMsg.contains("放弃"))
                    assertTrue("草稿轨迹必须完整保留", coord2.draftTrackFile(sid).exists())
                    assertTrue("PendingRetry 必须完整保留", pendingFile.exists())

                    // Retrying the pending trip must still merge and produce all 50 consecutive points!
                    val retryRes = coord2.retryFailedTripSync(sid)
                    assertTrue("拒绝单独放弃草稿后，重试必须完整恢复 50 点，实际失败：${retryRes.exceptionOrNull()}", retryRes.isSuccess)
                    assertEquals(50, retryRes.getOrThrow().trackPoints.size)
                    val loaded = store.loadAll()
                    assertEquals(1, loaded.size)
                    assertEquals(50, loaded[0].trackPoints.size)
                    for (i in 0 until 50) {
                        assertEquals(1_760_000_000.0 + i.toDouble(), loaded[0].trackPoints[i].timestamp, 0.001)
                    }
                }

                "explicitWholeTripDiscard" -> {
                    // Restore permission and explicitly confirm discarding the ENTIRE trip -> both cleaned!
                    synchronized(lock) { failPendingRead = false }
                    val forceRes = coord2.discardDraftSync(sid, forceDiscardWholeTrip = true)
                    assertTrue("用户明确确认放弃整趟行程时应清理成功，实际失败：${forceRes.exceptionOrNull()}", forceRes.isSuccess)
                    assertFalse(coord2.draftDirectory(sid).exists())
                    assertFalse(pendingFile.exists())

                    val coord3 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = store, config = config)
                    val postReport = coord3.performStartupRecoverySync()
                    assertEquals(0, store.loadAll().size)
                    assertTrue(postReport.recoverableDrafts.isEmpty())
                    assertTrue(postReport.pendingFailedTrips.isEmpty())
                }
            }
        }
    }

    // MARK: - 29. Rev 4 (P1): User-Deleted Trip MUST NOT Resurrect When Auxiliary Cleanup Fails

    @Test
    fun testRev4_P1DeletedTripNeverResurrectsWhenAuxiliaryCleanupFailsOnArchiveAndDelete() {
        val faultFS = FaultInjectingTripFileSystem()
        val lock = Any()
        var failFormalWrite = true
        var failAuxRemove = false

        faultFS.writeAtomicHook = { file, _ ->
            if (synchronized(lock) { failFormalWrite } && file.name.startsWith("trip_")) {
                throw enospc()
            }
        }
        faultFS.removeItemHook = { file ->
            if (synchronized(lock) { failAuxRemove } &&
                (file.path.contains("${File.separator}PendingRetries${File.separator}") ||
                    file.path.contains("${File.separator}Drafts${File.separator}"))
            ) {
                throw eacces()
            }
        }

        val store = TripRecorderStore(storageDir = tempDir, underlyingFileSystem = faultFS)
        val hub = CustomRideSessionHub()
        val config = TripDraftCoordinatorConfig(maxAutoRetries = 0)
        val coord1 = TripDraftCoordinator(sessionHub = hub, recorderStore = store, config = config)

        // 1. Flush draft + first archive fails -> creates PendingRetry on disk.
        feedRideSamples(hub, count = 35, startUptime = 100.0, startWall = 1_760_000_000.0)
        val sid = requireNotNull(hub.currentSessionId)
        assertTrue(coord1.flushActiveDraftSync())
        val packet = requireNotNull(hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_760_000_040.0, reason = "manual"))

        assertTrue("首次归档应因 ENOSPC 失败", coord1.archiveFrozenPacketSync(packet).isFailure)
        assertTrue(coord1.pendingRetryFile(sid).exists())
        assertTrue(coord1.draftDirectory(sid).exists())

        // 2. Retry succeeds writing formal file, BUT auxiliary cleanup (PendingRetries & Drafts) fails with EACCES!
        synchronized(lock) {
            failFormalWrite = false
            failAuxRemove = true
        }
        val retryRes = coord1.retryFailedTripSync(sid)
        assertTrue("重试保存正式行程应成功，实际失败：${retryRes.exceptionOrNull()}", retryRes.isSuccess)
        assertEquals(35, retryRes.getOrThrow().trackPoints.size)
        assertEquals(1, store.loadAll().size)
        // Residual auxiliary files remain on disk due to EACCES.
        assertTrue(coord1.pendingRetryFile(sid).exists())
        assertTrue(coord1.draftDirectory(sid).exists())

        // 3. User deletes the formal trip through coordinator while auxiliary cleanup STILL fails with EACCES.
        val delRes = coord1.deleteFormalTripSync(sid)
        assertTrue("正式文件可删除时删除入口应完成正式删除并暴露辅助清理状态，实际失败：${delRes.exceptionOrNull()}", delRes.isSuccess)
        val outcome = delRes.getOrThrow()
        assertEquals(sid, outcome.sessionId)
        assertNotNull("辅助文件清理失败必须暴露明确状态", outcome.auxiliaryCleanupError)
        assertTrue("辅助文件清理失败时必须持久化删除标记防复活", outcome.tombstonePersisted)
        assertEquals(0, store.loadAll().size)
        assertNotNull("辅助文件清理失败必须对 UI 可见", coord1.currentState().lastErrorMessage)

        // 4. Cold-start recovery while EACCES still blocks auxiliary deletion -> MUST stay 0 formal trips!
        val coord2 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = store, config = config)
        val reportWhileBlocked = coord2.performStartupRecoverySync()
        assertEquals("已删除行程绝不得在重启恢复时复活（EACCES 持续）", 0, store.loadAll().size)
        assertTrue(reportWhileBlocked.autoRecoveredTripIds.isEmpty())
        assertTrue(reportWhileBlocked.recoverableDrafts.isEmpty())
        assertTrue(reportWhileBlocked.pendingFailedTrips.isEmpty())

        // 5. Cold-start recovery after EACCES clears -> MUST stay 0 formal trips and clean up residuals & tombstone!
        synchronized(lock) { failAuxRemove = false }
        val coord3 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = store, config = config)
        val reportAfterCleared = coord3.performStartupRecoverySync()
        assertEquals("已删除行程绝不得在权限恢复重启后复活", 0, store.loadAll().size)
        assertTrue(reportAfterCleared.autoRecoveredTripIds.isEmpty())
        assertTrue(reportAfterCleared.recoverableDrafts.isEmpty())
        assertTrue(reportAfterCleared.pendingFailedTrips.isEmpty())
        assertFalse(coord3.pendingRetryFile(sid).exists())
        assertFalse(coord3.draftDirectory(sid).exists())
        assertFalse(coord3.deletedMarkerFile(sid).exists())
    }

    // MARK: - 30. Rev 4 (P1): Formal Trip Delete MUST Fail on EIO & Preserve Original File Until Restored

    @Test
    fun testRev4_P1FormalTripDeleteFailsOnEIOAndPreservesFileUntilPermissionRestored() {
        val faultFS = FaultInjectingTripFileSystem()
        val lock = Any()
        var failFormalRead = false
        var failFormalRemove = false

        faultFS.readDataHook = { file ->
            if (synchronized(lock) { failFormalRead } && file.name.startsWith("trip_")) {
                throw eio()
            }
        }
        faultFS.removeItemHook = { file ->
            if (synchronized(lock) { failFormalRemove } && file.name.startsWith("trip_")) {
                throw eio()
            }
        }

        val store = TripRecorderStore(storageDir = tempDir, underlyingFileSystem = faultFS)
        val hub = CustomRideSessionHub()
        val coord = TripDraftCoordinator(sessionHub = hub, recorderStore = store)

        // Create a 50-point formal trip.
        feedRideSamples(hub, count = 50, startUptime = 100.0, startWall = 1_760_000_000.0)
        val sid = requireNotNull(hub.currentSessionId)
        val packet = requireNotNull(hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_760_000_055.0, reason = "manual"))
        val initRes = coord.archiveFrozenPacketSync(packet)
        assertTrue("初始 50 点正式行程保存失败：${initRes.exceptionOrNull()}", initRes.isSuccess)
        assertEquals(50, initRes.getOrThrow().trackPoints.size)

        val formalFilesBefore = listFormalJsonFiles(tempDir)
        assertEquals(1, formalFilesBefore.size)
        val formalFile = formalFilesBefore[0]

        // Case A: EIO during readData inside delete(tripId) -> MUST throw & preserve file!
        synchronized(lock) { failFormalRead = true }
        try {
            store.delete(sid)
            fail("目标正式文件读取 EIO 时 delete(tripId) 必须抛出错误，禁止误报成功")
        } catch (e: TripPersistenceError) {
            // Expected
        }
        val delFailA = coord.deleteFormalTripSync(sid)
        assertTrue("目标正式文件读取 EIO 时 deleteFormalTripSync 必须失败", delFailA.isFailure)
        assertFalse((delFailA.exceptionOrNull() as TripPersistenceError).userFacingMessage.isEmpty())
        assertNotNull(coord.currentState().lastErrorMessage)
        assertTrue("删除失败时必须保留原 50 点正式文件", formalFile.exists())

        // Case B: EIO during removeItem inside delete(tripId) -> MUST throw & preserve file!
        synchronized(lock) {
            failFormalRead = false
            failFormalRemove = true
        }
        try {
            store.delete(sid)
            fail("目标正式文件移除 EIO 时 delete(tripId) 必须抛出错误")
        } catch (e: TripPersistenceError) {
            // Expected
        }
        assertTrue("目标正式文件移除 EIO 时 deleteFormalTripSync 必须失败", coord.deleteFormalTripSync(sid).isFailure)
        assertTrue("移除失败时必须保留原 50 点正式文件", formalFile.exists())
        val stillIntact = decodeRecordedTripFromFile(formalFile)
        assertEquals(50, stillIntact.trackPoints.size)

        // Case C: Restore permission -> delete succeeds and removes formal file completely!
        synchronized(lock) {
            failFormalRead = false
            failFormalRemove = false
        }
        val okDel = coord.deleteFormalTripSync(sid)
        assertTrue("权限恢复后重新删除应成功，实际失败：${okDel.exceptionOrNull()}", okDel.isSuccess)
        assertNull(okDel.getOrThrow().auxiliaryCleanupError)
        assertFalse(okDel.getOrThrow().tombstonePersisted)
        assertFalse(formalFile.exists())
        assertEquals(0, store.loadAll().size)
    }

    // MARK: - 31. Rev 5 (Group A): Deletion Transaction Crash-Consistency Snapshots Across Every Disk Boundary

    @Test
    fun testRev5_P1DeletionTransactionCrashSnapshotsAcrossEveryDiskBoundary() {
        fun cloneDirectory(src: File, label: String): File {
            val dst = File(tempDir, "snap-$label-${UUID.randomUUID()}")
            src.copyRecursively(dst, overwrite = true)
            return dst
        }

        fun seedFullSessionArtifacts(dir: File): String {
            dir.mkdirs()
            val faultFS = FaultInjectingTripFileSystem()
            val lock = Any()
            var failFormalWrite = true
            var failAuxRemove = false
            faultFS.writeAtomicHook = { file, _ ->
                if (synchronized(lock) { failFormalWrite } && file.name.startsWith("trip_")) {
                    throw enospc()
                }
            }
            faultFS.removeItemHook = { file ->
                if (synchronized(lock) { failAuxRemove } &&
                    (file.path.contains("${File.separator}PendingRetries${File.separator}") ||
                        file.path.contains("${File.separator}Drafts${File.separator}"))
                ) {
                    throw eacces()
                }
            }

            val store = TripRecorderStore(storageDir = dir, underlyingFileSystem = faultFS)
            val hub = CustomRideSessionHub()
            val coord = TripDraftCoordinator(sessionHub = hub, recorderStore = store, config = TripDraftCoordinatorConfig(maxAutoRetries = 0))

            feedRideSamples(hub, count = 35, startUptime = 100.0, startWall = 1_760_000_000.0)
            val sid = requireNotNull(hub.currentSessionId)
            assertTrue(coord.flushActiveDraftSync())
            val packet = requireNotNull(hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_760_000_040.0, reason = "manual"))
            coord.archiveFrozenPacketSync(packet)

            synchronized(lock) {
                failFormalWrite = false
                failAuxRemove = true
            }
            val seedRetry = coord.retryFailedTripSync(sid)
            assertTrue("Seeding formal trip failed: ${seedRetry.exceptionOrNull()}", seedRetry.isSuccess)
            assertEquals(1, store.loadAll().size)
            assertTrue(coord.pendingRetryFile(sid).exists())
            assertTrue(coord.draftDirectory(sid).exists())
            return sid
        }

        // Part 1: Capture snapshots at every critical disk boundary during deleteFormalTripSync.
        val liveDir = File(tempDir, "rev5-groupA-delete-live")
        val sid = seedFullSessionArtifacts(liveDir)

        val observeFS = FaultInjectingTripFileSystem()
        val snapLock = Any()
        val snapshots = mutableMapOf<String, File>()
        val opOrder = mutableListOf<String>()

        observeFS.writeAtomicHook = { file, _ ->
            if (file.path.contains("${File.separator}Deleted${File.separator}")) {
                synchronized(snapLock) {
                    opOrder.add("write_tombstone")
                    snapshots["1_beforeTombstoneWrite"] = cloneDirectory(liveDir, "1_beforeTombstone")
                }
            }
        }
        observeFS.afterWriteAtomicHook = { file, _ ->
            if (file.path.contains("${File.separator}Deleted${File.separator}")) {
                synchronized(snapLock) {
                    snapshots["2_afterTombstoneBeforeFormalDelete"] = cloneDirectory(liveDir, "2_afterTombstone")
                }
            }
        }
        observeFS.afterRemoveItemHook = { file ->
            synchronized(snapLock) {
                when {
                    file.name.startsWith("trip_") -> {
                        opOrder.add("remove_formal")
                        snapshots["3_afterFormalDeleteBeforeAuxCleanup"] = cloneDirectory(liveDir, "3_afterFormalDelete")
                    }
                    file.path.contains("${File.separator}PendingRetries${File.separator}") -> {
                        opOrder.add("remove_pending")
                        snapshots["4_afterPendingRemovedBeforeDraftCleanup"] = cloneDirectory(liveDir, "4_afterPending")
                    }
                    file.path.contains("${File.separator}Drafts${File.separator}") -> {
                        opOrder.add("remove_draft")
                        snapshots["5_afterAuxCleanupBeforeTombstoneRemoval"] = cloneDirectory(liveDir, "5_afterAuxCleanup")
                    }
                    file.path.contains("${File.separator}Deleted${File.separator}") -> {
                        opOrder.add("remove_tombstone")
                    }
                }
            }
        }

        val liveStore = TripRecorderStore(storageDir = liveDir, underlyingFileSystem = observeFS)
        val liveCoord = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = liveStore, config = TripDraftCoordinatorConfig(maxAutoRetries = 0))
        val delRes = liveCoord.deleteFormalTripSync(sid)
        assertTrue("正常删除事务应成功，实际失败：${delRes.exceptionOrNull()}", delRes.isSuccess)
        assertNull(delRes.getOrThrow().auxiliaryCleanupError)
        assertFalse(delRes.getOrThrow().tombstonePersisted)

        // Verify strict disk write/remove ordering: Tombstone FIRST -> formal -> aux -> remove Tombstone LAST.
        val recordedOrder = synchronized(snapLock) { opOrder.toList() }
        assertEquals("必须先原子持久化 Tombstone 再执行任何破坏性删除", "write_tombstone", recordedOrder.firstOrNull())
        assertEquals("必须在所有文件确认清理后最后移除 Tombstone", "remove_tombstone", recordedOrder.lastOrNull())
        val tombIdx = recordedOrder.indexOf("write_tombstone")
        val formalIdx = recordedOrder.indexOf("remove_formal")
        assertTrue("缺少预期的写 Tombstone 或删正式文件操作序列：$recordedOrder", tombIdx >= 0 && formalIdx >= 0)
        assertTrue("Tombstone 落盘必须严格早于正式文件删除", tombIdx < formalIdx)

        // Snapshot 1 (BEFORE Tombstone persisted): restart MUST preserve intact 35-point formal trip.
        val snap1 = requireNotNull(synchronized(snapLock) { snapshots["1_beforeTombstoneWrite"] })
        val store1 = TripRecorderStore(storageDir = snap1)
        val coord1 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = store1, config = TripDraftCoordinatorConfig(maxAutoRetries = 0))
        coord1.performStartupRecoverySync()
        val trips1 = store1.loadAll()
        assertEquals("Tombstone 尚未落盘前重启，原始行程必须完整保留", 1, trips1.size)
        assertEquals(sid, trips1.first().id)
        assertEquals(35, trips1.first().trackPoints.size)
        assertFalse(coord1.deletedMarkerFile(sid).exists())

        // Clone Snapshot 2 BEFORE the clean-restart loop mutates it so we can also test EIO retention during startup recovery.
        val snap2Raw = requireNotNull(synchronized(snapLock) { snapshots["2_afterTombstoneBeforeFormalDelete"] })
        val snap2RetryDir = cloneDirectory(snap2Raw, "2_retry_eio")

        // Snapshots 2..5 (AFTER Tombstone persisted): restart on EVERY boundary MUST complete deletion cleanly with 0 resurrection!
        val postCommitKeys = listOf(
            "2_afterTombstoneBeforeFormalDelete",
            "3_afterFormalDeleteBeforeAuxCleanup",
            "4_afterPendingRemovedBeforeDraftCleanup",
            "5_afterAuxCleanupBeforeTombstoneRemoval"
        )
        for (key in postCommitKeys) {
            val snapDir = requireNotNull(synchronized(snapLock) { snapshots[key] }) { "Missing snapshot for $key" }
            val snapStore = TripRecorderStore(storageDir = snapDir)
            val freshCoord = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = snapStore, config = TripDraftCoordinatorConfig(maxAutoRetries = 0))
            val report = freshCoord.performStartupRecoverySync()
            assertEquals("[$key] Tombstone 落盘后任意中断点重启绝不得导致历史行程重新出现", 0, snapStore.loadAll().size)
            assertTrue("[$key] 不得自动恢复已提交删除的行程", report.autoRecoveredTripIds.isEmpty())
            assertTrue("[$key] 不得将已删除行程草稿暴露为待恢复", report.recoverableDrafts.isEmpty())
            assertTrue("[$key] 不得保留已删除行程的待重试条目", report.pendingFailedTrips.isEmpty())
            assertFalse("[$key] PendingRetry 必须清理干净", freshCoord.pendingRetryFile(sid).exists())
            assertFalse("[$key] Draft 必须清理干净", freshCoord.draftDirectory(sid).exists())
            assertFalse("[$key] 全部补清后必须移除 Tombstone", freshCoord.deletedMarkerFile(sid).exists())
        }

        // Extra check on Snapshot 2: if formal delete hits EIO during startup recovery, Tombstone MUST stay until next clean restart.
        val eioFS = FaultInjectingTripFileSystem()
        val eioLock = Any()
        var blockFormalRemove = true
        eioFS.removeItemHook = { file ->
            if (synchronized(eioLock) { blockFormalRemove } && file.name.startsWith("trip_")) {
                throw eio()
            }
        }
        val eioStore = TripRecorderStore(storageDir = snap2RetryDir, underlyingFileSystem = eioFS)
        val eioCoord1 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = eioStore, config = TripDraftCoordinatorConfig(maxAutoRetries = 0))
        eioCoord1.performStartupRecoverySync()
        assertTrue("启动补清正式文件失败时必须保留 Tombstone", eioCoord1.deletedMarkerFile(sid).exists())
        assertNotNull(eioCoord1.currentState().lastErrorMessage)

        synchronized(eioLock) { blockFormalRemove = false }
        val eioCoord2 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = eioStore, config = TripDraftCoordinatorConfig(maxAutoRetries = 0))
        eioCoord2.performStartupRecoverySync()
        assertEquals(0, eioStore.loadAll().size)
        assertFalse(eioCoord2.deletedMarkerFile(sid).exists())

        // Part 2: Verify forceDiscardWholeTrip == true obeys the exact same Tombstone-first crash-consistency law.
        val discardDir = File(tempDir, "rev5-groupA-forceDiscard-live")
        val discardSid = seedFullSessionArtifacts(discardDir)
        val discardFS = FaultInjectingTripFileSystem()
        var discardSnapAfterTombstone: File? = null
        val discardOps = mutableListOf<String>()
        discardFS.writeAtomicHook = { file, _ ->
            if (file.path.contains("${File.separator}Deleted${File.separator}")) {
                synchronized(snapLock) { discardOps.add("write_tombstone") }
            }
        }
        discardFS.afterWriteAtomicHook = { file, _ ->
            if (file.path.contains("${File.separator}Deleted${File.separator}")) {
                synchronized(snapLock) {
                    discardSnapAfterTombstone = cloneDirectory(discardDir, "forceDiscard_afterTombstone")
                }
            }
        }
        discardFS.afterRemoveItemHook = { file ->
            synchronized(snapLock) {
                if (file.name.startsWith("trip_")) {
                    discardOps.add("remove_formal")
                } else if (file.path.contains("${File.separator}Deleted${File.separator}")) {
                    discardOps.add("remove_tombstone")
                }
            }
        }
        val discardStore = TripRecorderStore(storageDir = discardDir, underlyingFileSystem = discardFS)
        val discardCoord = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = discardStore, config = TripDraftCoordinatorConfig(maxAutoRetries = 0))
        val discardRes = discardCoord.discardDraftSync(discardSid, forceDiscardWholeTrip = true)
        assertTrue("forceDiscardWholeTrip 应成功，实际失败：${discardRes.exceptionOrNull()}", discardRes.isSuccess)
        val recordedDiscardOps = synchronized(snapLock) { discardOps.toList() }
        assertEquals("forceDiscardWholeTrip 必须先写 Tombstone", "write_tombstone", recordedDiscardOps.firstOrNull())
        assertEquals("forceDiscardWholeTrip 必须在全部清理后移除 Tombstone", "remove_tombstone", recordedDiscardOps.lastOrNull())

        val discardSnap = requireNotNull(synchronized(snapLock) { discardSnapAfterTombstone })
        val discardSnapStore = TripRecorderStore(storageDir = discardSnap)
        val discardFreshCoord = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = discardSnapStore, config = TripDraftCoordinatorConfig(maxAutoRetries = 0))
        val discardReport = discardFreshCoord.performStartupRecoverySync()
        assertEquals(0, discardSnapStore.loadAll().size)
        assertTrue(discardReport.recoverableDrafts.isEmpty())
        assertTrue(discardReport.pendingFailedTrips.isEmpty())
        assertFalse(discardFreshCoord.deletedMarkerFile(discardSid).exists())
    }

    // MARK: - 32. Rev 5 (Group B): Compound Fault Tombstone ENOSPC + Aux Cleanup EACCES

    @Test
    fun testRev5_P1CompoundFaultTombstoneENOSPCAndAuxEACCESPreservesDataAndNoMisleadingBanner() {
        val faultFS = FaultInjectingTripFileSystem()
        val lock = Any()
        var failFormalWrite = true
        var failTombstoneENOSPC = false
        var failAuxEACCES = false

        faultFS.writeAtomicHook = { file, _ ->
            val (formalFull, tombFull) = synchronized(lock) { failFormalWrite to failTombstoneENOSPC }
            if (formalFull && file.name.startsWith("trip_")) {
                throw enospc()
            }
            if (tombFull && file.path.contains("${File.separator}Deleted${File.separator}")) {
                throw enospc()
            }
        }
        faultFS.removeItemHook = { file ->
            if (synchronized(lock) { failAuxEACCES } &&
                (file.path.contains("${File.separator}PendingRetries${File.separator}") ||
                    file.path.contains("${File.separator}Drafts${File.separator}"))
            ) {
                throw eacces()
            }
        }

        val store = TripRecorderStore(storageDir = tempDir, underlyingFileSystem = faultFS)
        val hub = CustomRideSessionHub()
        val config = TripDraftCoordinatorConfig(maxAutoRetries = 0)
        val coord = TripDraftCoordinator(sessionHub = hub, recorderStore = store, config = config)

        // 1. Seed a complete 45-point formal trip together with residual PendingRetry & Draft on disk.
        feedRideSamples(hub, count = 45, startUptime = 100.0, startWall = 1_760_000_000.0)
        val sid = requireNotNull(hub.currentSessionId)
        assertTrue(coord.flushActiveDraftSync())
        val packet = requireNotNull(hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_760_000_050.0, reason = "manual"))
        coord.archiveFrozenPacketSync(packet)

        synchronized(lock) {
            failFormalWrite = false
            failAuxEACCES = true
        }
        assertTrue("Seeding 45pt formal trip failed", coord.retryFailedTripSync(sid).isSuccess)
        assertEquals(1, store.loadAll().size)
        assertEquals(45, store.loadAll().first().trackPoints.size)
        assertTrue(coord.pendingRetryFile(sid).exists())
        assertTrue(coord.draftDirectory(sid).exists())

        // 2. Inject compound fault: Tombstone write ENOSPC + auxiliary cleanup EACCES.
        synchronized(lock) {
            failTombstoneENOSPC = true
            failAuxEACCES = true
        }

        val delRes = coord.deleteFormalTripSync(sid)
        assertTrue("Tombstone 写入 ENOSPC 失败时绝不得误报删除成功", delRes.isFailure)
        val delErr = delRes.exceptionOrNull()
        assertTrue("预期返回 OutOfSpace，实际返回：$delErr", delErr is TripPersistenceError.OutOfSpace)
        val delErrMsg = (delErr as TripPersistenceError).userFacingMessage
        assertFalse("错误文案严禁误导用户以为删除标记已落盘", delErrMsg.contains("已标记防恢复"))
        assertFalse("错误文案严禁误导用户以为删除标记已落盘", delErrMsg.contains("已记录防恢复"))

        val bannerAfterDeleteFail = requireNotNull(coord.currentState().lastErrorMessage)
        assertFalse("tombstonePersisted == false 时绝不得出现『已标记防恢复』", bannerAfterDeleteFail.contains("已标记防恢复"))
        assertFalse("tombstonePersisted == false 时绝不得出现『已记录防恢复』", bannerAfterDeleteFail.contains("已记录防恢复"))
        assertFalse("删除标记写入 ENOSPC 绝不得复用保存专用『待重试队列』文案", bannerAfterDeleteFail.contains("待重试队列"))
        assertFalse("删除标记写入 ENOSPC 绝不得复用保存专用『暂存』文案", bannerAfterDeleteFail.contains("暂存"))
        assertTrue("删除标记写入 ENOSPC 必须给出准确的磁盘空间不足提示", bannerAfterDeleteFail.contains("存储空间不足"))
        assertFalse("ENOSPC 失败时磁盘不得存在 Tombstone", coord.deletedMarkerFile(sid).exists())

        // Verify original 45-point formal trip and auxiliary files are ALL completely preserved on disk.
        val preservedTrips = store.loadAll()
        assertEquals("删除未提交时原始正式行程必须完好保留", 1, preservedTrips.size)
        assertEquals(sid, preservedTrips.first().id)
        assertEquals("原始行程全部 45 个轨迹点必须完好保留", 45, preservedTrips.first().trackPoints.size)
        assertTrue("删除未提交时辅助 PendingRetry 必须保留", coord.pendingRetryFile(sid).exists())
        assertTrue("删除未提交时辅助 Draft 必须保留", coord.draftDirectory(sid).exists())

        // 3. Also verify forceDiscardWholeTrip under the exact same compound fault.
        val discardRes = coord.discardDraftSync(sid, forceDiscardWholeTrip = true)
        assertTrue("Tombstone 写入 ENOSPC 失败时 forceDiscardWholeTrip 绝不得误报成功", discardRes.isFailure)
        val discardErrMsg = (discardRes.exceptionOrNull() as TripPersistenceError).userFacingMessage
        assertFalse(discardErrMsg.contains("已标记防恢复"))
        assertFalse(discardErrMsg.contains("已记录防恢复"))

        val bannerAfterDiscardFail = requireNotNull(coord.currentState().lastErrorMessage)
        assertFalse(bannerAfterDiscardFail.contains("已标记防恢复"))
        assertFalse(bannerAfterDiscardFail.contains("已记录防恢复"))
        assertFalse("放弃整趟行程删除标记 ENOSPC 绝不得复用『待重试队列』文案", bannerAfterDiscardFail.contains("待重试队列"))
        assertFalse("放弃整趟行程删除标记 ENOSPC 绝不得复用『暂存』文案", bannerAfterDiscardFail.contains("暂存"))
        assertTrue(bannerAfterDiscardFail.contains("存储空间不足"))
        assertFalse(coord.deletedMarkerFile(sid).exists())
        assertEquals(45, store.loadAll().first().trackPoints.size)
        assertTrue(coord.pendingRetryFile(sid).exists())
        assertTrue(coord.draftDirectory(sid).exists())

        // 4. Clear both faults and retry delete -> MUST succeed and clean everything completely!
        synchronized(lock) {
            failTombstoneENOSPC = false
            failAuxEACCES = false
        }
        val okDel = coord.deleteFormalTripSync(sid)
        assertTrue("解除故障后重试删除应彻底成功，实际失败：${okDel.exceptionOrNull()}", okDel.isSuccess)
        assertEquals(sid, okDel.getOrThrow().sessionId)
        assertNull(okDel.getOrThrow().auxiliaryCleanupError)
        assertFalse(okDel.getOrThrow().tombstonePersisted)
        assertNull(coord.currentState().lastErrorMessage)
        assertEquals(0, store.loadAll().size)
        assertFalse(coord.pendingRetryFile(sid).exists())
        assertFalse(coord.draftDirectory(sid).exists())
        assertFalse(coord.deletedMarkerFile(sid).exists())

        // Fresh restart confirms clean disk state and zero resurrection.
        val freshCoord = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = store, config = config)
        val postReport = freshCoord.performStartupRecoverySync()
        assertEquals(0, store.loadAll().size)
        assertTrue(postReport.recoverableDrafts.isEmpty())
        assertTrue(postReport.pendingFailedTrips.isEmpty())
    }

    // MARK: - 33. Rev 5 Follow-up: Deleted Directory EIO Blocks Auto-Recovery & Preserves PendingRetry Until Cleared

    @Test
    fun testRev5FollowUp_TombstoneDirectoryEIOBlocksAutoRecoveryAndPreservesPendingRetryUntilCleared() {
        val faultFS = FaultInjectingTripFileSystem()
        val lock = Any()
        var failFormalWrite = true
        var failAuxRemove = false
        var failDeletedDirListEIO = false

        faultFS.writeAtomicHook = { file, _ ->
            if (synchronized(lock) { failFormalWrite } && file.name.startsWith("trip_")) {
                throw enospc()
            }
        }
        faultFS.removeItemHook = { file ->
            if (synchronized(lock) { failAuxRemove } &&
                (file.path.contains("${File.separator}PendingRetries${File.separator}") ||
                    file.path.contains("${File.separator}Drafts${File.separator}"))
            ) {
                throw eacces()
            }
        }
        faultFS.contentsOfDirectoryHook = { dir ->
            if (synchronized(lock) { failDeletedDirListEIO } && dir.name == "Deleted") {
                throw eio()
            }
        }

        val store = TripRecorderStore(storageDir = tempDir, underlyingFileSystem = faultFS)
        val hub = CustomRideSessionHub()
        val config = TripDraftCoordinatorConfig(maxAutoRetries = 0)
        val coord1 = TripDraftCoordinator(sessionHub = hub, recorderStore = store, config = config)

        // 1. Seed a complete 35-point trip -> initial archive fails with ENOSPC (persisting full 35-point PendingRetry).
        feedRideSamples(hub, count = 35, startUptime = 100.0, startWall = 1_760_000_000.0)
        val sid = requireNotNull(hub.currentSessionId)
        assertTrue(coord1.flushActiveDraftSync())
        val packet = requireNotNull(hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_760_000_040.0, reason = "manual"))
        assertTrue("首次归档应因 ENOSPC 失败并生成完整 PendingRetry", coord1.archiveFrozenPacketSync(packet).isFailure)

        // Verify PendingRetry holds full 35-point RecordedTrip.
        val pendingRecordOnDisk = decodePendingFromFile(coord1.pendingRetryFile(sid))
        assertEquals("PendingRetry 应包含完整 35 点轨迹", 35, pendingRecordOnDisk.trip.trackPoints.size)

        // Retry succeeds writing formal file while EACCES keeps PendingRetry + Draft on disk.
        synchronized(lock) {
            failFormalWrite = false
            failAuxRemove = true
        }
        assertTrue("重试写入正式行程应成功", coord1.retryFailedTripSync(sid).isSuccess)
        assertEquals(1, store.loadAll().size)

        // Delete formal trip while EACCES blocks auxiliary cleanup -> formal deleted, tombstone persisted, PendingRetry retained.
        val delRes = coord1.deleteFormalTripSync(sid)
        assertTrue("删除正式文件应成功并保留防恢复删除标记，实际失败：${delRes.exceptionOrNull()}", delRes.isSuccess)
        assertNotNull(delRes.getOrThrow().auxiliaryCleanupError)
        assertTrue(delRes.getOrThrow().tombstonePersisted)
        assertTrue("正式行程应已删除", store.loadAll().isEmpty())
        assertTrue("删除标记文件必须存在", coord1.deletedMarkerFile(sid).exists())
        assertTrue("辅助清理失败后完整 PendingRetry 残留", coord1.pendingRetryFile(sid).exists())
        assertTrue("辅助清理失败后 Draft 残留", coord1.draftDirectory(sid).exists())

        // 2. Clear aux EACCES, and inject EIO ONLY on contentsOfDirectory(Deleted) (single-file tombstone checks still work).
        synchronized(lock) {
            failAuxRemove = false
            failDeletedDirListEIO = true
        }

        // 3. Cold-start recovery with brand-new coordinator during Deleted directory EIO.
        val coord2 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = store, config = config)
        val reportDuringEIO = coord2.performStartupRecoverySync()

        assertTrue("Deleted 目录 EIO 时绝不得复活任何已删除行程", store.loadAll().isEmpty())
        assertTrue("Deleted 目录 EIO 时禁止自动恢复任何会话", reportDuringEIO.autoRecoveredTripIds.isEmpty())
        assertTrue("删除标记文件必须保留在磁盘", coord2.deletedMarkerFile(sid).exists())
        val errorMsgDuringEIO = requireNotNull(coord2.currentState().lastErrorMessage) { "Deleted 目录 EIO 必须暴露可见错误" }
        assertFalse(errorMsgDuringEIO.isEmpty())
        assertTrue("Deleted 目录不可读时必须保留残留 PendingRetry 副本", coord2.pendingRetryFile(sid).exists())
        assertTrue("Deleted 目录不可读时必须保留残留 Draft 副本", coord2.draftDirectory(sid).exists())

        // Extra strict guard verification: manual retry / recover / archive MUST also be blocked by tombstone guard!
        assertTrue("存在删除标记时手动重试必须被拦截，绝不得写回正式文件", coord2.retryFailedTripSync(sid).isFailure)
        assertTrue("存在删除标记时手动恢复草稿必须被拦截，绝不得写回正式文件", coord2.recoverDraftSync(sid).isFailure)
        assertTrue("存在删除标记时归档旧 packet 必须被拦截，绝不得写回正式文件", coord2.archiveFrozenPacketSync(packet).isFailure)
        assertTrue("所有重试与恢复尝试被拦截后，正式行程仍必须保持 0 条", store.loadAll().isEmpty())
        assertTrue(coord2.deletedMarkerFile(sid).exists())
        assertTrue(coord2.pendingRetryFile(sid).exists())

        // 4. Clear Deleted directory EIO -> cold-start recovery with brand-new coordinator cleans everything cleanly.
        synchronized(lock) { failDeletedDirListEIO = false }
        val coord3 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = store, config = config)
        val reportAfterCleared = coord3.performStartupRecoverySync()

        assertFalse("故障解除重启后残余 PendingRetry 应已清理", coord3.pendingRetryFile(sid).exists())
        assertFalse("故障解除重启后残余 Draft 应已清理", coord3.draftDirectory(sid).exists())
        assertFalse("全部清理后删除标记应已移除", coord3.deletedMarkerFile(sid).exists())
        assertTrue("正式行程仍必须为 0 条", store.loadAll().isEmpty())
        assertTrue("自动恢复仍必须为 0 条", reportAfterCleared.autoRecoveredTripIds.isEmpty())
        assertNull("故障解除清理完成后状态应无残留错误", coord3.currentState().lastErrorMessage)
    }

    // MARK: - 34. Android Rev 2 (P0): Strict isFileNotFoundError & classify Matrix (ENOENT vs EACCES/EIO/Unknown FNFE)

    private class ErrnoException(message: String, @JvmField val errno: Int) : Exception(message)

    @Test
    fun testRev2_P0IsFileNotFoundErrorStrictlyDistinguishesENOENTFromEACCESAndUnknownFNFE() {
        // Non-ENOENT FileNotFoundException variants thrown by Android FileInputStream MUST return false.
        val eaccesFnfe = FileNotFoundException("open failed: EACCES (Permission denied)")
        assertFalse(TripPersistenceError.isFileNotFoundError(eaccesFnfe))
        assertTrue(TripPersistenceError.classify(eaccesFnfe) is TripPersistenceError.PermissionDenied)

        val epermFnfe = FileNotFoundException("open failed: EPERM (Operation not permitted)")
        assertFalse(TripPersistenceError.isFileNotFoundError(epermFnfe))
        assertTrue(TripPersistenceError.classify(epermFnfe) is TripPersistenceError.PermissionDenied)

        val eioFnfe = FileNotFoundException("open failed: EIO (Input/output error)")
        assertFalse(TripPersistenceError.isFileNotFoundError(eioFnfe))
        assertTrue(TripPersistenceError.classify(eioFnfe) is TripPersistenceError.IOFailed)

        val eisdirFnfe = FileNotFoundException("open failed: EISDIR (Is a directory)")
        assertFalse(TripPersistenceError.isFileNotFoundError(eisdirFnfe))

        val erofsFnfe = FileNotFoundException("open failed: EROFS (Read-only file system)")
        assertFalse(TripPersistenceError.isFileNotFoundError(erofsFnfe))
        assertTrue(TripPersistenceError.classify(erofsFnfe) is TripPersistenceError.PermissionDenied)

        val enospcFnfe = FileNotFoundException("open failed: ENOSPC (No space left on device)")
        assertFalse(TripPersistenceError.isFileNotFoundError(enospcFnfe))
        assertTrue(TripPersistenceError.classify(enospcFnfe) is TripPersistenceError.OutOfSpace)

        // Unknown / ambiguous FileNotFoundException without ENOENT evidence MUST conservatively return false.
        assertFalse(TripPersistenceError.isFileNotFoundError(FileNotFoundException("open failed: unknown error")))
        assertFalse(TripPersistenceError.isFileNotFoundError(FileNotFoundException("")))
        assertFalse(TripPersistenceError.isFileNotFoundError(FileNotFoundException("/data/user/0/app/files/trip.json")))

        // Non-ENOENT cause in chain MUST override outer message.
        val wrappedEacces = FileNotFoundException("open failed: ENOENT").apply {
            initCause(ErrnoException("open", 13)) // EACCES
        }
        assertFalse(TripPersistenceError.isFileNotFoundError(wrappedEacces))
        assertTrue(TripPersistenceError.classify(wrappedEacces) is TripPersistenceError.PermissionDenied)

        val wrappedAccessDenied = FileNotFoundException("open failed: ENOENT").apply {
            initCause(AccessDeniedException("/tmp/trip.json"))
        }
        assertFalse(TripPersistenceError.isFileNotFoundError(wrappedAccessDenied))

        // Confirmed ENOENT cases MUST return true.
        assertTrue(TripPersistenceError.isFileNotFoundError(FileNotFoundException("open failed: ENOENT (No such file or directory)")))
        assertTrue(TripPersistenceError.isFileNotFoundError(NoSuchFileException("/tmp/missing_trip.json")))
        assertTrue(TripPersistenceError.isFileNotFoundError(FileNotFoundException("ENOENT: No such file /tmp/snap-2_retry_eio/trip.json")))

        val wrappedEnoentErrno = FileNotFoundException("open failed").apply {
            initCause(ErrnoException("open", 2)) // ENOENT
        }
        assertTrue(TripPersistenceError.isFileNotFoundError(wrappedEnoentErrno))
    }

    // MARK: - 35. Android Rev 2 (P0 Core Repro): 40-pt Draft + 50-pt PendingRetry with FNFE(EACCES) Refuses Downgrade

    @Test
    fun testRev2_P0PendingRetryFileNotFoundExceptionEACCESRefusesDowngradeAndRecoversFull50Points() {
        val faultFS = FaultInjectingTripFileSystem()
        val lock = Any()
        var failPendingWithFnfeEacces = false
        faultFS.readDataHook = { file ->
            if (synchronized(lock) { failPendingWithFnfeEacces } && file.path.contains("${File.separator}PendingRetries${File.separator}")) {
                throw FileNotFoundException("${file.absolutePath}: open failed: EACCES (Permission denied)")
            }
        }

        val store = TripRecorderStore(storageDir = tempDir, underlyingFileSystem = faultFS)
        val hub = CustomRideSessionHub()
        val coord1 = TripDraftCoordinator(sessionHub = hub, recorderStore = store)

        // Create 40-pt draft on disk.
        feedRideSamples(hub, count = 40, startUptime = 100.0, startWall = 1_760_000_000.0)
        val sid = requireNotNull(hub.currentSessionId)
        assertTrue(coord1.flushActiveDraftSync())

        // Create higher-priority 50-pt PendingRetry on disk.
        feedRideSamples(hub, count = 10, startUptime = 140.0, startWall = 1_760_000_040.0, baseLat = 31.2344)
        val packet = requireNotNull(hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_760_000_055.0, reason = "manual"))
        val full50Points = coord1.parseTrackJSONL(coord1.draftTrackFile(sid)).points.map { it.point } +
            packet.tailTrackPoints.map { it.point }
        assertEquals(50, full50Points.size)
        val fullRecord = PendingRetryTripRecord(
            trip = RecordedTrip(summary = packet.summary, trackPoints = full50Points),
            frozenPacket = null,
            retryCount = 1,
            lastErrorMessage = "先前空间不足"
        )
        coord1.pendingRetriesRootDir.mkdirs()
        coord1.pendingRetryFile(sid).writeText(TripJsonCodec.encodePendingRetryRecord(fullRecord), Charsets.UTF_8)

        // Inject Android FileNotFoundException("open failed: EACCES (Permission denied)") on PendingRetry read.
        synchronized(lock) { failPendingWithFnfeEacces = true }
        val coord2 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = store)
        val report = coord2.performStartupRecoverySync()
        assertTrue("FNFE(EACCES) 绝不得隔离 PendingRetry", report.quarantinedArtifacts.isEmpty())
        assertTrue(coord2.pendingRetryFile(sid).exists())
        assertNotNull("FNFE(EACCES) 必须上报可见错误", coord2.currentState().lastErrorMessage)

        // Recovering draft while PendingRetry throws FNFE(EACCES) MUST fail and MUST NOT downgrade to 40 pts!
        val downgradeAttempt = coord2.recoverDraftSync(sid)
        assertTrue("PendingRetry 抛出 FNFE(EACCES) 时必须拒绝 40 点草稿降级覆盖", downgradeAttempt.isFailure)
        assertTrue("50 点 PendingRetry 副本必须完好保留", coord2.pendingRetryFile(sid).exists())
        assertTrue("严禁写入 40 点降级正式文件", listFormalJsonFiles(tempDir).isEmpty())

        // Clear fault -> recoverDraftSync MUST promote the full 50-pt PendingRetry copy.
        synchronized(lock) { failPendingWithFnfeEacces = false }
        val recovered = coord2.recoverDraftSync(sid)
        assertTrue("解除 FNFE(EACCES) 后应恢复完整 50 点，实际失败：${recovered.exceptionOrNull()}", recovered.isSuccess)
        assertEquals(50, recovered.getOrThrow().trackPoints.size)
        assertEquals(50, decodeRecordedTripFromFile(listFormalJsonFiles(tempDir).single()).trackPoints.size)
        assertFalse(coord2.pendingRetryFile(sid).exists())
        assertFalse(coord2.draftDirectory(sid).exists())
    }

    // MARK: - 36. Android Rev 2 (P0): Frozen PendingRetry with FNFE(EACCES) Preserves Draft & Merges Full 50 Points

    @Test
    fun testRev2_P0FrozenPendingRetryFileNotFoundExceptionEACCESPreservesAndMergesFull50Points() {
        val faultFS = FaultInjectingTripFileSystem()
        val lock = Any()
        var failPendingWithFnfeEacces = false
        faultFS.readDataHook = { file ->
            if (synchronized(lock) { failPendingWithFnfeEacces } && file.path.contains("${File.separator}PendingRetries${File.separator}")) {
                throw FileNotFoundException("${file.absolutePath}: open failed: EACCES (Permission denied)")
            }
        }

        val store = TripRecorderStore(storageDir = tempDir, underlyingFileSystem = faultFS)
        val hub = CustomRideSessionHub()
        val coord1 = TripDraftCoordinator(sessionHub = hub, recorderStore = store)

        feedRideSamples(hub, count = 40, startUptime = 100.0, startWall = 1_760_000_000.0)
        val sid = requireNotNull(hub.currentSessionId)
        assertTrue(coord1.flushActiveDraftSync())
        feedRideSamples(hub, count = 10, startUptime = 140.0, startWall = 1_760_000_040.0, baseLat = 31.2344)
        val packet = requireNotNull(hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_760_000_055.0, reason = "manual"))

        val frozenRecord = PendingRetryTripRecord(
            trip = RecordedTrip(summary = packet.summary, trackPoints = emptyList()),
            frozenPacket = packet,
            retryCount = 1,
            lastErrorMessage = "先前读取草稿失败"
        )
        coord1.pendingRetriesRootDir.mkdirs()
        coord1.pendingRetryFile(sid).writeText(TripJsonCodec.encodePendingRetryRecord(frozenRecord), Charsets.UTF_8)

        synchronized(lock) { failPendingWithFnfeEacces = true }
        val coord2 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = store)
        coord2.performStartupRecoverySync()

        // Both recoverDraftSync and discardDraftSync MUST fail while frozen PendingRetry throws FNFE(EACCES).
        assertTrue("frozen PendingRetry 抛出 FNFE(EACCES) 时不得降级为 40 点", coord2.recoverDraftSync(sid).isFailure)
        assertTrue("frozen PendingRetry 抛出 FNFE(EACCES) 时不得删除被依赖的草稿", coord2.discardDraftSync(sid).isFailure)
        assertTrue(coord2.pendingRetryFile(sid).exists())
        assertTrue(coord2.draftTrackFile(sid).exists())

        // Clear fault -> recovers & merges all 50 consecutive points.
        synchronized(lock) { failPendingWithFnfeEacces = false }
        val merged = coord2.recoverDraftSync(sid)
        assertTrue("解除故障后 frozen PendingRetry 应合并 50 点，实际失败：${merged.exceptionOrNull()}", merged.isSuccess)
        assertEquals(50, merged.getOrThrow().trackPoints.size)
        assertEquals(50, decodeRecordedTripFromFile(listFormalJsonFiles(tempDir).single()).trackPoints.size)
    }

    // MARK: - 37. Android Rev 2 (P0): FormalTrip with FNFE(EACCES) & Unknown FNFE Never Overwrite or Quarantine

    @Test
    fun testRev2_P0FormalTripFileNotFoundExceptionEACCESAndUnknownNeverOverwriteOrQuarantine() {
        val faultFS = FaultInjectingTripFileSystem()
        val lock = Any()
        var formalReadError: Throwable? = null
        faultFS.readDataHook = { file ->
            val err = synchronized(lock) { formalReadError }
            if (err != null && file.name.startsWith("trip_")) {
                throw err
            }
        }

        val store = TripRecorderStore(storageDir = tempDir, underlyingFileSystem = faultFS)
        val hub = CustomRideSessionHub()
        val coord1 = TripDraftCoordinator(sessionHub = hub, recorderStore = store)

        feedRideSamples(hub, count = 40, startUptime = 100.0, startWall = 1_760_000_000.0)
        val sid = requireNotNull(hub.currentSessionId)
        assertTrue(coord1.flushActiveDraftSync())
        val savedMeta = coord1.draftMetaFile(sid).readBytes()
        val savedTrack = coord1.draftTrackFile(sid).readBytes()

        feedRideSamples(hub, count = 10, startUptime = 140.0, startWall = 1_760_000_040.0, baseLat = 31.2344)
        val packet = requireNotNull(hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_760_000_055.0, reason = "manual"))
        assertTrue(coord1.archiveFrozenPacketSync(packet).isSuccess)

        // Restore residual 40-pt draft alongside 50-pt formal trip.
        coord1.draftDirectory(sid).mkdirs()
        coord1.draftMetaFile(sid).writeBytes(savedMeta)
        coord1.draftTrackFile(sid).writeBytes(savedTrack)

        // Case A: FNFE(EACCES) on formal trip.
        synchronized(lock) {
            formalReadError = FileNotFoundException("open failed: EACCES (Permission denied)")
        }
        val coord2 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = store)
        val reportA = coord2.performStartupRecoverySync()
        assertTrue("FNFE(EACCES) 绝不得隔离正式文件", reportA.quarantinedArtifacts.isEmpty())
        assertTrue("正式文件抛出 FNFE(EACCES) 时绝不得被 40 点草稿覆盖", coord2.recoverDraftSync(sid).isFailure)

        // Case B: Unknown / ambiguous FNFE without ENOENT evidence -> conservatively treated as IOFailure.
        synchronized(lock) {
            formalReadError = FileNotFoundException("open failed: unknown error")
        }
        val coord3 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = store)
        val reportB = coord3.performStartupRecoverySync()
        assertTrue("未知 FNFE 绝不得隔离正式文件", reportB.quarantinedArtifacts.isEmpty())
        assertTrue("正式文件抛出未知 FNFE 时绝不得被 40 点草稿覆盖", coord3.recoverDraftSync(sid).isFailure)

        // Clear fault -> returns intact 50-pt formal trip and cleans residual 40-pt draft.
        synchronized(lock) { formalReadError = null }
        val recovered = coord3.recoverDraftSync(sid)
        assertTrue("解除故障后应保留并返回完整 50 点正式行程，实际失败：${recovered.exceptionOrNull()}", recovered.isSuccess)
        assertEquals(50, recovered.getOrThrow().trackPoints.size)
        assertEquals(50, decodeRecordedTripFromFile(listFormalJsonFiles(tempDir).single()).trackPoints.size)
        assertFalse(coord3.draftDirectory(sid).exists())
    }

    // MARK: - 38. Android Rev 2 (P0): Tombstone & track.jsonl with FNFE(EACCES) Never Resurrect or Truncate

    @Test
    fun testRev2_P0TombstoneAndTrackJSONLFileNotFoundExceptionEACCESNeverResurrectOrTruncate() {
        // Part A: Tombstone Deleted/ directory throws FNFE(EACCES) -> must NOT resurrect deleted trip.
        run {
            val subDir = File(tempDir, "p0-tombstone-fnfe").apply { mkdirs() }
            val faultFS = FaultInjectingTripFileSystem()
            val lock = Any()
            var failFormalWrite = true
            var failAuxRemove = false
            var failDeletedDirFnfeEacces = false

            faultFS.writeAtomicHook = { file, _ ->
                if (synchronized(lock) { failFormalWrite } && file.name.startsWith("trip_")) throw enospc()
            }
            faultFS.removeItemHook = { file ->
                if (synchronized(lock) { failAuxRemove } &&
                    (file.path.contains("${File.separator}PendingRetries${File.separator}") ||
                        file.path.contains("${File.separator}Drafts${File.separator}"))
                ) throw eacces()
            }
            faultFS.contentsOfDirectoryHook = { dir ->
                if (synchronized(lock) { failDeletedDirFnfeEacces } && dir.name == "Deleted") {
                    throw FileNotFoundException("${dir.absolutePath}: open failed: EACCES (Permission denied)")
                }
            }

            val store = TripRecorderStore(storageDir = subDir, underlyingFileSystem = faultFS)
            val hub = CustomRideSessionHub()
            val config = TripDraftCoordinatorConfig(maxAutoRetries = 0)
            val coord1 = TripDraftCoordinator(sessionHub = hub, recorderStore = store, config = config)

            feedRideSamples(hub, count = 35, startUptime = 100.0, startWall = 1_760_000_000.0)
            val sid = requireNotNull(hub.currentSessionId)
            assertTrue(coord1.flushActiveDraftSync())
            val packet = requireNotNull(hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_760_000_040.0, reason = "manual"))
            assertTrue(coord1.archiveFrozenPacketSync(packet).isFailure)

            synchronized(lock) {
                failFormalWrite = false
                failAuxRemove = true
            }
            assertTrue(coord1.retryFailedTripSync(sid).isSuccess)
            val delRes = coord1.deleteFormalTripSync(sid)
            assertTrue(delRes.isSuccess)
            assertTrue(delRes.getOrThrow().tombstonePersisted)

            synchronized(lock) {
                failAuxRemove = false
                failDeletedDirFnfeEacces = true
            }
            val coord2 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = store, config = config)
            val reportDuringFault = coord2.performStartupRecoverySync()
            assertTrue("Deleted 目录抛出 FNFE(EACCES) 时绝不得复活已删除行程", store.loadAll().isEmpty())
            assertTrue(reportDuringFault.autoRecoveredTripIds.isEmpty())
            assertNotNull(coord2.currentState().lastErrorMessage)
            assertTrue(coord2.deletedMarkerFile(sid).exists())

            synchronized(lock) { failDeletedDirFnfeEacces = false }
            val coord3 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = store, config = config)
            coord3.performStartupRecoverySync()
            assertTrue(store.loadAll().isEmpty())
            assertFalse(coord3.deletedMarkerFile(sid).exists())
            assertFalse(coord3.pendingRetryFile(sid).exists())
            assertFalse(coord3.draftDirectory(sid).exists())
        }

        // Part B: track.jsonl throws FNFE(EACCES) during archive -> must refuse partial 10-pt write and recover full 50 pts.
        run {
            val subDir = File(tempDir, "p0-track-fnfe").apply { mkdirs() }
            val faultFS = FaultInjectingTripFileSystem()
            val lock = Any()
            var failTrackFnfeEacces = false
            faultFS.readDataHook = { file ->
                if (synchronized(lock) { failTrackFnfeEacces } && file.name == "track.jsonl") {
                    throw FileNotFoundException("${file.absolutePath}: open failed: EACCES (Permission denied)")
                }
            }

            val store = TripRecorderStore(storageDir = subDir, underlyingFileSystem = faultFS)
            val hub = CustomRideSessionHub()
            val coord = TripDraftCoordinator(
                sessionHub = hub,
                recorderStore = store,
                config = TripDraftCoordinatorConfig(maxAutoRetries = 0)
            )

            feedRideSamples(hub, count = 40, startUptime = 100.0, startWall = 1_760_000_000.0)
            val sid = requireNotNull(hub.currentSessionId)
            assertTrue(coord.flushActiveDraftSync())
            feedRideSamples(hub, count = 10, startUptime = 140.0, startWall = 1_760_000_040.0, baseLat = 31.2344)
            val packet = requireNotNull(hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_760_000_055.0, reason = "manual"))

            synchronized(lock) { failTrackFnfeEacces = true }
            assertTrue("track.jsonl 抛出 FNFE(EACCES) 时归档必须失败", coord.archiveFrozenPacketSync(packet).isFailure)
            assertTrue("绝不得写入残缺 10 点正式文件", listFormalJsonFiles(subDir).isEmpty())
            assertTrue("草稿 track.jsonl 必须保留", coord.draftTrackFile(sid).exists())

            synchronized(lock) { failTrackFnfeEacces = false }
            val retryRes = coord.retryFailedTripSync(sid)
            assertTrue("解除 track.jsonl FNFE(EACCES) 后应合并完整 50 点，实际失败：${retryRes.exceptionOrNull()}", retryRes.isSuccess)
            assertEquals(50, retryRes.getOrThrow().trackPoints.size)
            assertEquals(50, decodeRecordedTripFromFile(listFormalJsonFiles(subDir).single()).trackPoints.size)
        }
    }

    // MARK: - 39. Android Rev 2 (P1-1): Unified HTTP & UI reset_trip Gateway Archives Once With reason == "reset_trip"

    @Test
    fun testRev2_P1_1UnifiedResetTripGatewayArchivesOnceWithResetTripReasonAcrossHttpAndUI() {
        val store = TripRecorderStore(storageDir = tempDir)
        val hub = CustomRideSessionHub()
        val coord = TripDraftCoordinator(sessionHub = hub, recorderStore = store)
        val counterResetCalls = AtomicInteger(0)

        val gateway = UnifiedTripResetGateway(
            archiveBeforeReset = { reason ->
                val packet = hub.freezeAndDetachActiveSessionForArchive(reason = reason)
                if (packet != null) {
                    coord.archiveFrozenPacketSync(packet)
                }
                packet
            },
            performCounterReset = {
                counterResetCalls.incrementAndGet()
            }
        )

        // Path A: HTTP /api/action?name=reset_trip archives active ride with reason == "reset_trip".
        feedRideSamples(hub, count = 25, startUptime = 100.0, startWall = 1_760_000_000.0)
        val sessionA = requireNotNull(hub.currentSessionId)
        assertTrue(gateway.handleHttpAction("reset_trip"))
        assertEquals(1, counterResetCalls.get())

        // Immediately invoking UI resetTrip() after HTTP reset MUST NOT produce a duplicate formal file.
        assertNull(gateway.resetTrip())
        assertEquals(2, counterResetCalls.get())

        val afterHttp = store.loadAll()
        assertEquals("HTTP reset_trip 后应仅生成 1 份正式行程文件", 1, afterHttp.size)
        assertEquals(sessionA, afterHttp[0].id)
        assertEquals("reset_trip", afterHttp[0].summary.archiveReason)
        assertEquals(25, afterHttp[0].trackPoints.size)

        // Path B: UI resetTrip() uses the exact same gateway & reason == "reset_trip".
        feedRideSamples(hub, count = 20, startUptime = 200.0, startWall = 1_760_001_000.0, baseLat = 31.30)
        val sessionB = requireNotNull(hub.currentSessionId)
        val uiPacket = gateway.resetTrip()
        assertNotNull(uiPacket)
        assertEquals("reset_trip", uiPacket?.reason)
        assertEquals(3, counterResetCalls.get())

        // Follow-up HTTP reset_trip MUST NOT double-archive sessionB.
        assertTrue(gateway.handleHttpAction("reset_trip"))
        assertEquals(4, counterResetCalls.get())

        val afterBoth = store.loadAll()
        assertEquals("HTTP 与 UI 各自清零一次后应严格存在 2 份正式行程，无重复归档", 2, afterBoth.size)
        val tripB = requireNotNull(afterBoth.firstOrNull { it.id == sessionB })
        assertEquals("reset_trip", tripB.summary.archiveReason)
        assertEquals(20, tripB.trackPoints.size)

        // Unrelated HTTP actions are ignored by the reset gateway.
        assertFalse(gateway.handleHttpAction("zero_lean"))
    }

    // MARK: - 40. Android Rev 2 (P1-2): Foreground Service Lifecycle Flush Deduplication & Bounded Timeout

    @Test
    fun testRev2_P1_2LifecycleFlushDeduplicatesRapidTriggersAndEnforcesBoundedTimeout() {
        val faultFS = FaultInjectingTripFileSystem()
        val appendCalls = AtomicInteger(0)
        val blockAppendLatch = CountDownLatch(1)
        val appendStartedLatch = CountDownLatch(1)
        val blockNextAppend = AtomicBoolean(false)

        faultFS.appendAndSyncHook = { file, _ ->
            if (file.name == "track.jsonl") {
                appendCalls.incrementAndGet()
                if (blockNextAppend.get()) {
                    appendStartedLatch.countDown()
                    blockAppendLatch.await(5, TimeUnit.SECONDS)
                }
            }
        }

        val fakeClockMs = AtomicLong(10_000L)
        val store = TripRecorderStore(storageDir = tempDir, underlyingFileSystem = faultFS)
        val hub = CustomRideSessionHub()
        val coord = TripDraftCoordinator(
            sessionHub = hub,
            recorderStore = store,
            monotonicMillisProvider = { fakeClockMs.get() }
        )

        // Part A: No active draft -> immediate NO_ACTIVE_DRAFT without touching disk.
        assertEquals(LifecycleFlushResult.NO_ACTIVE_DRAFT, coord.flushActiveDraftBestEffort())
        assertEquals(0, appendCalls.get())

        // Part B: First lifecycle trigger (e.g., onTaskRemoved) flushes 20 pts; immediate second trigger
        // (e.g., onDestroy 100ms later) is deduplicated with ZERO extra disk writes.
        feedRideSamples(hub, count = 20, startUptime = 100.0, startWall = 1_760_000_000.0)
        val sid = requireNotNull(hub.currentSessionId)
        assertEquals(LifecycleFlushResult.FLUSHED, coord.flushActiveDraftBestEffort(timeoutMs = 1_000L, dedupWindowMs = 1_000L))
        assertEquals(0, hub.inMemoryTrackPointCount)
        assertEquals(1, appendCalls.get())

        fakeClockMs.addAndGet(100L)
        assertEquals(LifecycleFlushResult.DEDUPLICATED, coord.flushActiveDraftBestEffort(timeoutMs = 1_000L, dedupWindowMs = 1_000L))
        assertEquals("去重窗口内无新增点位时不得重复落盘", 1, appendCalls.get())

        // Part C: New points added within dedup window ARE flushed (never dropped by dedup).
        feedRideSamples(hub, count = 5, startUptime = 120.0, startWall = 1_760_000_020.0, baseLat = 31.2324)
        fakeClockMs.addAndGet(100L)
        assertEquals(LifecycleFlushResult.FLUSHED, coord.flushActiveDraftBestEffort(timeoutMs = 1_000L, dedupWindowMs = 1_000L))
        assertEquals(2, appendCalls.get())
        assertEquals(25, coord.parseTrackJSONL(coord.draftTrackFile(sid)).points.size)

        // Part D: Slow disk I/O enforces bounded timeout (no ANR) and follow-up onDestroy does NOT stack another wait.
        feedRideSamples(hub, count = 5, startUptime = 125.0, startWall = 1_760_000_025.0, baseLat = 31.2330)
        blockNextAppend.set(true)
        val t0 = System.nanoTime()
        val firstTimeoutResult = coord.flushActiveDraftBestEffort(timeoutMs = 120L, dedupWindowMs = 1_000L)
        val firstElapsedMs = (System.nanoTime() - t0) / 1_000_000L
        assertEquals(LifecycleFlushResult.TIMED_OUT, firstTimeoutResult)
        assertTrue("超时必须受限，不应长时间阻塞主线程（实际 ${firstElapsedMs}ms）", firstElapsedMs < 800L)
        assertTrue(appendStartedLatch.await(1, TimeUnit.SECONDS))

        // Immediate follow-up call (e.g., onDestroy right after onTaskRemoved timed out) must return DEDUPLICATED quickly.
        val t1 = System.nanoTime()
        val secondResult = coord.flushActiveDraftBestEffort(timeoutMs = 120L, dedupWindowMs = 1_000L)
        val secondElapsedMs = (System.nanoTime() - t1) / 1_000_000L
        assertEquals(LifecycleFlushResult.DEDUPLICATED, secondResult)
        assertTrue("已超时的在途刷盘二次触发应立即去重返回，不叠加超时等待（实际 ${secondElapsedMs}ms）", secondElapsedMs < 80L)

        // Unblock IO and confirm background serial task finishes writing all 30 points cleanly.
        blockNextAppend.set(false)
        blockAppendLatch.countDown()
        coord.waitForPendingIO()
        assertEquals(30, coord.parseTrackJSONL(coord.draftTrackFile(sid)).points.size)
    }

    // MARK: - Rev 3 Real POSIX Permission Helpers

    private fun isRealPosixPermissionEnforced(): Boolean {
        val probeDir = File(tempDir, "posix-probe-${UUID.randomUUID()}").apply { mkdirs() }
        val probeFile = File(probeDir, "probe.txt")
        probeFile.writeText("ok", Charsets.UTF_8)
        return try {
            Files.setPosixFilePermissions(probeDir.toPath(), emptySet())
            val outcome = DefaultTripFileSystem().probeFileExistence(probeFile)
            outcome is FileExistenceOutcome.IOFailure
        } catch (_: UnsupportedOperationException) {
            false
        } catch (_: Throwable) {
            false
        } finally {
            runCatching {
                Files.setPosixFilePermissions(probeDir.toPath(), PosixFilePermissions.fromString("rwx------"))
            }
            probeDir.deleteRecursively()
        }
    }

    private fun <T> withRevokedPosixPermissions(
        target: File,
        restoreMode: String = "rwx------",
        block: () -> T
    ): T {
        Files.setPosixFilePermissions(target.toPath(), emptySet())
        return try {
            block()
        } finally {
            Files.setPosixFilePermissions(target.toPath(), PosixFilePermissions.fromString(restoreMode))
        }
    }

    // MARK: - 41. Android Rev 3 (P0 Core Repro): Real POSIX chmod 000 PendingRetries Refuses 40-pt Downgrade & Preserves 50 Points

    @Test
    fun testRev3_P0RealPosixPendingRetriesDirNoExecRefuses40PtDowngradeAndPreserves50Points() {
        val subDir = File(tempDir, "rev3-posix-pending").apply { mkdirs() }
        val realPosix = isRealPosixPermissionEnforced()
        val isNonRootUnix = System.getProperty("user.name") != "root" &&
            !System.getProperty("os.name").lowercase().contains("win")
        if (isNonRootUnix) {
            assertTrue("当前非 root macOS/Linux 宿主必须真实生效 POSIX 权限测试", realPosix)
        }

        val faultFS = if (realPosix) null else FaultInjectingTripFileSystem()
        val fs: TripFileSystem = faultFS ?: DefaultTripFileSystem()
        val store = TripRecorderStore(storageDir = subDir, underlyingFileSystem = fs)
        val hub = CustomRideSessionHub()
        val coord1 = TripDraftCoordinator(sessionHub = hub, recorderStore = store)

        // 1. Flush 40-pt draft to disk.
        feedRideSamples(hub, count = 40, startUptime = 100.0, startWall = 1_760_000_000.0)
        val sid = requireNotNull(hub.currentSessionId)
        assertTrue(coord1.flushActiveDraftSync())

        // 2. Write higher-priority 50-pt PendingRetry copy on disk.
        feedRideSamples(hub, count = 10, startUptime = 140.0, startWall = 1_760_000_040.0, baseLat = 31.2344)
        val packet = requireNotNull(hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_760_000_055.0, reason = "manual"))
        val full50Points = coord1.parseTrackJSONL(coord1.draftTrackFile(sid)).points.map { it.point } +
            packet.tailTrackPoints.map { it.point }
        assertEquals(50, full50Points.size)
        val fullRecord = PendingRetryTripRecord(
            trip = RecordedTrip(summary = packet.summary, trackPoints = full50Points),
            frozenPacket = null,
            retryCount = 1,
            lastErrorMessage = "先前磁盘空间不足"
        )
        coord1.pendingRetriesRootDir.mkdirs()
        val pendingFile = coord1.pendingRetryFile(sid)
        pendingFile.writeText(TripJsonCodec.encodePendingRetryRecord(fullRecord), Charsets.UTF_8)

        val runLockedAssertions = {
            // Confirm three-state probe returns IOFailure(PermissionDenied) rather than NotFound.
            val probeOutcome = fs.probeFileExistence(pendingFile)
            assertTrue("父目录撤销遍历权限后 probeFileExistence 必须返回 IOFailure，实际：$probeOutcome", probeOutcome is FileExistenceOutcome.IOFailure)
            assertTrue((probeOutcome as FileExistenceOutcome.IOFailure).error is TripPersistenceError.PermissionDenied)

            // Cold-start scan while PendingRetries dir has 0000 permissions.
            val coord2 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = store)
            val report = coord2.performStartupRecoverySync()
            assertTrue("目录权限受限时不得隔离任何文件", report.quarantinedArtifacts.isEmpty())
            assertNotNull("PendingRetries 权限受限必须上报可见错误", coord2.currentState().lastErrorMessage)

            // Attempt to recover 40-pt draft while PendingRetries is unreadable -> MUST refuse downgrade!
            val recoverDuringLocked = coord2.recoverDraftSync(sid)
            assertTrue("PendingRetries 目录无遍历权限时必须拒绝 40 点草稿降级恢复", recoverDuringLocked.isFailure)
            assertTrue("严禁写出 40 点降级正式文件", listFormalJsonFiles(subDir).isEmpty())
        }

        if (realPosix) {
            withRevokedPosixPermissions(coord1.pendingRetriesRootDir, restoreMode = "rwx------") {
                // Verify the exact File.exists() trap that Rev 3 fixes: File.exists() silently returns false!
                assertFalse("前置验证：撤销父目录 +x 后 File.exists() 会静默返回 false", pendingFile.exists())
                runLockedAssertions()
            }
        } else {
            val f = requireNotNull(faultFS)
            f.probeFileExistenceHook = { if (it.path.contains("${File.separator}PendingRetries")) throw eacces() }
            f.contentsOfDirectoryHook = { if (it.name == "PendingRetries") throw eacces() }
            f.readDataHook = { if (it.path.contains("${File.separator}PendingRetries${File.separator}")) throw eacces() }
            try {
                runLockedAssertions()
            } finally {
                f.probeFileExistenceHook = null
                f.contentsOfDirectoryHook = null
                f.readDataHook = null
            }
        }

        // 3. After restoring permissions, restart fresh coordinator -> MUST preserve full 50 points and clean PendingRetries!
        assertTrue("恢复权限后 50 点 PendingRetry 副本必须完好存在", pendingFile.exists())
        val coord3 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = store)
        val postReport = coord3.performStartupRecoverySync()
        assertTrue("重启后应自动恢复 50 点 PendingRetry", postReport.autoRecoveredTripIds.contains(sid))

        val formalFiles = listFormalJsonFiles(subDir)
        assertEquals(1, formalFiles.size)
        val diskTrip = decodeRecordedTripFromFile(formalFiles[0])
        assertEquals(sid, diskTrip.id)
        assertEquals("恢复权限重启后磁盘正式文件必须保留完整 50 点", 50, diskTrip.trackPoints.size)
        assertFalse("50 点正式文件落盘后 PendingRetry 应干净清理", pendingFile.exists())
        assertFalse("50 点正式文件落盘后 40 点草稿应干净清理", coord3.draftDirectory(sid).exists())
    }

    // MARK: - 42. Android Rev 3 (P0): Real POSIX chmod 000 Deleted Dir Blocks Resurrection Across Startup & Manual Actions

    @Test
    fun testRev3_P0RealPosixDeletedDirNoExecBlocksResurrectionAcrossStartupAndManualActions() {
        val subDir = File(tempDir, "rev3-posix-deleted").apply { mkdirs() }
        val realPosix = isRealPosixPermissionEnforced()
        val faultFS = if (realPosix) null else FaultInjectingTripFileSystem()
        val fs: TripFileSystem = faultFS ?: DefaultTripFileSystem()
        val store = TripRecorderStore(storageDir = subDir, underlyingFileSystem = fs)
        val config = TripDraftCoordinatorConfig(maxAutoRetries = 0)

        // Seed 35-pt draft + 35-pt PendingRetry + Deleted tombstone (simulating deleted trip with residual aux files).
        val hub = CustomRideSessionHub()
        val coord1 = TripDraftCoordinator(sessionHub = hub, recorderStore = store, config = config)
        feedRideSamples(hub, count = 35, startUptime = 100.0, startWall = 1_760_000_000.0)
        val sid = requireNotNull(hub.currentSessionId)
        assertTrue(coord1.flushActiveDraftSync())
        val packet = requireNotNull(hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_760_000_040.0, reason = "manual"))
        val fullPoints = coord1.parseTrackJSONL(coord1.draftTrackFile(sid)).points.map { it.point }
        assertEquals(35, fullPoints.size)

        coord1.pendingRetriesRootDir.mkdirs()
        coord1.pendingRetryFile(sid).writeText(
            TripJsonCodec.encodePendingRetryRecord(
                PendingRetryTripRecord(
                    trip = RecordedTrip(summary = packet.summary, trackPoints = fullPoints),
                    retryCount = 1,
                    lastErrorMessage = "old"
                )
            ),
            Charsets.UTF_8
        )
        coord1.deletedMarkersRootDir.mkdirs()
        val markerFile = coord1.deletedMarkerFile(sid)
        markerFile.writeText("{\"sessionId\":\"$sid\",\"deletedAt\":1760000050.0}\n", Charsets.UTF_8)

        val runLockedAssertions = {
            assertTrue(fs.probeFileExistence(markerFile) is FileExistenceOutcome.IOFailure)

            val coord2 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = store, config = config)
            val reportDuringLocked = coord2.performStartupRecoverySync()
            assertTrue("Deleted 目录无遍历权限时绝不得复活已删除行程", store.loadAll().isEmpty())
            assertTrue(reportDuringLocked.autoRecoveredTripIds.isEmpty())
            assertNotNull("Deleted 目录无遍历权限必须上报可见错误", coord2.currentState().lastErrorMessage)

            // Manual retry / recover / archive MUST all be blocked when tombstone probe returns IOFailure.
            assertTrue("Tombstone IOFailure 时手动 retry 必须被阻断", coord2.retryFailedTripSync(sid).isFailure)
            assertTrue("Tombstone IOFailure 时手动 recover 必须被阻断", coord2.recoverDraftSync(sid).isFailure)
            assertTrue("Tombstone IOFailure 时手动 archive 必须被阻断", coord2.archiveFrozenPacketSync(packet).isFailure)
            assertTrue("所有手动操作被阻断后正式行程仍为 0", store.loadAll().isEmpty())
            assertTrue("不确定状态下不得盲删残留 PendingRetry", coord2.pendingRetryFile(sid).exists())
            assertTrue("不确定状态下不得盲删残留 Draft", coord2.draftDirectory(sid).exists())
        }

        if (realPosix) {
            withRevokedPosixPermissions(coord1.deletedMarkersRootDir, restoreMode = "rwx------") {
                assertFalse(markerFile.exists())
                runLockedAssertions()
            }
        } else {
            val f = requireNotNull(faultFS)
            f.probeFileExistenceHook = { if (it.path.contains("${File.separator}Deleted")) throw eacces() }
            f.contentsOfDirectoryHook = { if (it.name == "Deleted") throw eacces() }
            try {
                runLockedAssertions()
            } finally {
                f.probeFileExistenceHook = null
                f.contentsOfDirectoryHook = null
            }
        }

        // Restore permissions and restart -> 0 formal trips, all residuals and tombstone cleanly removed.
        val coord3 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = store, config = config)
        val postReport = coord3.performStartupRecoverySync()
        assertTrue(store.loadAll().isEmpty())
        assertTrue(postReport.autoRecoveredTripIds.isEmpty())
        assertFalse(coord3.pendingRetryFile(sid).exists())
        assertFalse(coord3.draftDirectory(sid).exists())
        assertFalse(markerFile.exists())
        assertNull(coord3.currentState().lastErrorMessage)
    }

    // MARK: - 43. Android Rev 3 (P0): Real POSIX chmod 000 Draft Dir / track.jsonl Never Writes Partial Formal Trip

    @Test
    fun testRev3_P0RealPosixDraftDirAndTrackJSONLNoExecNeverWritesPartialFormalTrip() {
        val subDir = File(tempDir, "rev3-posix-draft").apply { mkdirs() }
        val realPosix = isRealPosixPermissionEnforced()
        val faultFS = if (realPosix) null else FaultInjectingTripFileSystem()
        val fs: TripFileSystem = faultFS ?: DefaultTripFileSystem()
        val store = TripRecorderStore(storageDir = subDir, underlyingFileSystem = fs)
        val hub = CustomRideSessionHub()
        val coord = TripDraftCoordinator(
            sessionHub = hub,
            recorderStore = store,
            config = TripDraftCoordinatorConfig(maxAutoRetries = 0)
        )

        // Flush 40 points to Drafts/<sid>/track.jsonl, accumulate 10 tail points in memory, freeze packet.
        feedRideSamples(hub, count = 40, startUptime = 100.0, startWall = 1_760_000_000.0)
        val sid = requireNotNull(hub.currentSessionId)
        assertTrue(coord.flushActiveDraftSync())
        feedRideSamples(hub, count = 10, startUptime = 140.0, startWall = 1_760_000_040.0, baseLat = 31.2344)
        val packet = requireNotNull(hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_760_000_055.0, reason = "manual"))
        assertEquals(40, packet.lastFlushedSequence)
        assertEquals(10, packet.tailTrackPoints.size)

        val draftDir = coord.draftDirectory(sid)
        val trackFile = coord.draftTrackFile(sid)

        val runLockedAssertions = {
            assertTrue(fs.probeFileExistence(trackFile) is FileExistenceOutcome.IOFailure)

            // Archive MUST fail instead of treating track.jsonl as NotFound and writing a partial 10-pt formal trip!
            val archRes = coord.archiveFrozenPacketSync(packet)
            assertTrue("Drafts/<sid> 无遍历权限时归档必须失败", archRes.isFailure)
            assertTrue("严禁将不可读 track.jsonl 视为不存在而写出仅含 10 点的残缺正式文件", listFormalJsonFiles(subDir).isEmpty())
            assertEquals(1, coord.currentState().pendingFailedTrips.size)
            assertNotNull(coord.currentState().lastErrorMessage)

            // Discard draft MUST also fail while directory cannot be removed/verified.
            assertTrue(coord.discardDraftSync(sid).isFailure)
        }

        if (realPosix) {
            withRevokedPosixPermissions(draftDir, restoreMode = "rwx------") {
                assertFalse(trackFile.exists())
                runLockedAssertions()
            }
        } else {
            val f = requireNotNull(faultFS)
            f.probeFileExistenceHook = { if (it.path.contains("${File.separator}Drafts${File.separator}")) throw eacces() }
            f.readDataHook = { if (it.name == "track.jsonl") throw eacces() }
            f.removeItemHook = { if (it.path.contains("${File.separator}Drafts${File.separator}")) throw eacces() }
            try {
                runLockedAssertions()
            } finally {
                f.probeFileExistenceHook = null
                f.readDataHook = null
                f.removeItemHook = null
            }
        }

        // Restore permissions -> retry merges full 50 points cleanly!
        val retryRes = coord.retryFailedTripSync(sid)
        assertTrue("恢复草稿目录权限后重试应合并完整 50 点，实际失败：${retryRes.exceptionOrNull()}", retryRes.isSuccess)
        assertEquals(50, retryRes.getOrThrow().trackPoints.size)
        val formalFiles = listFormalJsonFiles(subDir)
        assertEquals(1, formalFiles.size)
        assertEquals(50, decodeRecordedTripFromFile(formalFiles[0]).trackPoints.size)
        assertFalse(draftDir.exists())
        assertFalse(coord.pendingRetryFile(sid).exists())
    }

    // MARK: - 44. Android Rev 3 (P0): Real POSIX Formal Trip & Storage Dir Permission Denied Never Downgrades or Deletes

    @Test
    fun testRev3_P0RealPosixFormalTripsPermissionDeniedRefusesDowngradeAndPreserves50Points() {
        val subDir = File(tempDir, "rev3-posix-formal").apply { mkdirs() }
        val realPosix = isRealPosixPermissionEnforced()
        val faultFS = if (realPosix) null else FaultInjectingTripFileSystem()
        val fs: TripFileSystem = faultFS ?: DefaultTripFileSystem()
        val store = TripRecorderStore(storageDir = subDir, underlyingFileSystem = fs)
        val hub = CustomRideSessionHub()
        val coord1 = TripDraftCoordinator(sessionHub = hub, recorderStore = store)

        // Create 40-pt draft snapshot, then archive full 50-pt formal trip, then restore residual 40-pt draft.
        feedRideSamples(hub, count = 40, startUptime = 100.0, startWall = 1_760_000_000.0)
        val sid = requireNotNull(hub.currentSessionId)
        assertTrue(coord1.flushActiveDraftSync())
        val savedMeta = coord1.draftMetaFile(sid).readBytes()
        val savedTrack = coord1.draftTrackFile(sid).readBytes()

        feedRideSamples(hub, count = 10, startUptime = 140.0, startWall = 1_760_000_040.0, baseLat = 31.2344)
        val packet = requireNotNull(hub.freezeAndDetachActiveSessionForArchive(atTimestampSec = 1_760_000_055.0, reason = "manual"))
        assertTrue(coord1.archiveFrozenPacketSync(packet).isSuccess)

        val formalFile = listFormalJsonFiles(subDir).single()
        coord1.draftDirectory(sid).mkdirs()
        coord1.draftMetaFile(sid).writeBytes(savedMeta)
        coord1.draftTrackFile(sid).writeBytes(savedTrack)

        // Part A: chmod 000 on formal trip file -> must NOT quarantine, must refuse 40-pt draft downgrade!
        val runFormalFileLocked = {
            val coord2 = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = store)
            val report = coord2.performStartupRecoverySync()
            assertTrue("正式文件权限受限时绝不得移入 Quarantine", report.quarantinedArtifacts.isEmpty())
            assertNotNull(coord2.currentState().lastErrorMessage)
            assertTrue("正式文件不可读时必须拒绝 40 点草稿降级覆盖", coord2.recoverDraftSync(sid).isFailure)
        }

        if (realPosix) {
            withRevokedPosixPermissions(formalFile, restoreMode = "rw-------") {
                runFormalFileLocked()
            }
        } else {
            val f = requireNotNull(faultFS)
            f.readDataHook = { if (it.name.startsWith("trip_")) throw eacces() }
            try {
                runFormalFileLocked()
            } finally {
                f.readDataHook = null
            }
        }

        // Restore formal file read permission -> recoverDraftSync returns intact 50-pt formal trip & cleans 40-pt draft.
        val coordAfterA = TripDraftCoordinator(sessionHub = CustomRideSessionHub(), recorderStore = store)
        val recA = coordAfterA.recoverDraftSync(sid)
        assertTrue("恢复正式文件权限后应保留 50 点正式行程，实际失败：${recA.exceptionOrNull()}", recA.isSuccess)
        assertEquals(50, recA.getOrThrow().trackPoints.size)
        assertFalse(coordAfterA.draftDirectory(sid).exists())

        // Part B: chmod 000 on storageDir -> findValidFormalTrip returns IOFailure & delete throws PermissionDenied!
        val runStorageDirLocked = {
            val lookup = store.findValidFormalTrip(sid)
            assertTrue("正式目录无遍历权限时 findValidFormalTrip 必须返回 IOFailure，实际：$lookup", lookup is TripFileReadOutcome.IOFailure)
            assertTrue((lookup as TripFileReadOutcome.IOFailure).error is TripPersistenceError.PermissionDenied)
            try {
                store.delete(sid)
                fail("正式目录无遍历权限时 delete(sid) 必须抛出 PermissionDenied")
            } catch (e: TripPersistenceError.PermissionDenied) {
                // Expected
            }
        }

        if (realPosix) {
            withRevokedPosixPermissions(subDir, restoreMode = "rwx------") {
                runStorageDirLocked()
            }
        } else {
            val f = requireNotNull(faultFS)
            f.contentsOfDirectoryHook = { if (it == subDir) throw eacces() }
            try {
                runStorageDirLocked()
            } finally {
                f.contentsOfDirectoryHook = null
            }
        }

        // After restoring storageDir permissions, 50-pt formal trip is 100% intact.
        val finalTrips = store.loadAll()
        assertEquals(1, finalTrips.size)
        assertEquals(50, finalTrips[0].trackPoints.size)
    }
}

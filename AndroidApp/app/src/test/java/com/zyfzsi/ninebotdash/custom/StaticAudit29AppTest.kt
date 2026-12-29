// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import android.Manifest
import com.zyfzsi.ninebotdash.core.hottheme.HotThemeSourceKind
import com.zyfzsi.ninebotdash.renderer.hottheme.AndroidHotThemeStore
import com.zyfzsi.ninebotdash.renderer.hottheme.FluxCompiler
import com.zyfzsi.ninebotdash.sensor.GpsContext
import com.zyfzsi.ninebotdash.sensor.GpsSpeedMonitor
import com.zyfzsi.ninebotdash.sensor.LocationPermissionPolicy
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files
import kotlin.math.abs

class StaticAudit29AppTest {

    @Test
    fun item01_02_gpsMonitorDoesNotAccumulateUnconfirmedDriftOr60sGap() {
        val monitor = GpsSpeedMonitor<Double> { a, b -> abs(a - b) }
        fun fix(time: Double, meters: Double, mps: Double? = null) =
            monitor.observe(meters, time, 0.0, 5.0, mps, null, GpsContext())

        // 01: No-speed 15m drift and snap-back must accumulate 0m (not 30m)
        fix(1.0, 0.0)
        fix(2.0, 15.0)
        assertEquals(0.0, monitor.tripStepM, 0.001)
        fix(3.0, 0.0)
        assertEquals(0.0, monitor.tripStepM, 0.001)

        // 02: 60s gap with 80m offset must accumulate 0m
        monitor.reset()
        fix(10.0, 0.0, 5.0)
        val gapDec = fix(70.0, 80.0, 5.0)
        assertEquals("gap", gapDec.reason)
        assertEquals(0.0, monitor.tripStepM, 0.001)
    }

    @Test
    fun item06_16_csvHardcodedGoldenIdsAndLegacyCompat() {
        val dir = Files.createTempDirectory("Audit0616-").toFile()
        try {
            val store = TripRecorderStore(storageDir = dir, minimumDistanceKm = 0.01)
            // Single-segment CSV with HALF_EVEN rounding boundaries & missing speed
            val csv1 = """
                timestamp_iso,timestamp_unix,latitude,longitude,altitude_m,speed_kmh
                2026-06-01T08:00:00Z,1780300800.0625,31.23000,121.47000,10.25,
                2026-06-01T08:00:01Z,1780300801.0000,31.23010,121.47000,10.35,
                2026-06-01T08:00:02Z,1780300802.0000,31.23020,121.47000,11.00,
            """.trimIndent()
            val report1 = BackupRestorePreviewEngine.inspectBackup(
                data = csv1.toByteArray(Charsets.UTF_8),
                fileName = "self_export.csv",
                store = store
            )
            assertEquals("csv", report1.detectedFormat)
            assertEquals(1, report1.newItems.size)
            val trip1 = report1.newItems.first().trip!!
            assertTrue(trip1.trackPoints.all { !it.hasValidSpeed })
            // Hardcoded cross-platform golden ID (verified independently in Python & iOS)
            assertEquals("csv-2895420b402efe56", trip1.id)

            // Multi-segment CSV with rounding boundaries -> hardcoded cross-platform golden ID
            val csv2 = """
                segment_index,timestamp_unix,latitude,longitude,altitude_m,speed_kmh
                0,1780300800,31.23000,121.47000,10.25,20.0
                0,1780300801,31.23010,121.47000,10.35,21.0
                1,1780300900,31.24000,121.48000,12.50,22.0
                1,1780300901,31.24010,121.48000,12.75,23.0
            """.trimIndent()
            val report2 = BackupRestorePreviewEngine.inspectBackup(
                data = csv2.toByteArray(Charsets.UTF_8),
                fileName = "multi_seg.csv",
                store = store
            )
            val trip2 = report2.newItems.first().trip!!
            assertEquals(2, trip2.segments?.size)
            assertEquals("csv-afe9e64a1dbe93ff", trip2.id)

            // Legacy Android CSV ID compatibility: same trajectory under old Android CSV ID is deduped,
            // while a different route sharing the same (count, start, end, segCount) is NOT swallowed!
            val legacyAndroidCsvId = "csv-${GpxDeterministicFingerprint.fnv1a64Hex("${trip1.trackPoints.size}|${trip1.summary.startedAt}|${trip1.summary.endedAt}|1")}"
            store.save(trip1.copy(summary = trip1.summary.copy(id = legacyAndroidCsvId)), bypassMinimumDistance = true)

            val reimportSame = BackupRestorePreviewEngine.inspectBackup(
                data = csv1.toByteArray(Charsets.UTF_8),
                fileName = "same.csv",
                store = store
            )
            assertEquals(1, reimportSame.exactDuplicateItems.size)
            assertEquals(0, reimportSame.newItems.size)

            val diffRouteSameLegacyKey = """
                timestamp_iso,timestamp_unix,latitude,longitude,altitude_m,speed_kmh
                2026-06-01T08:00:00Z,1780300800.0625,31.23000,121.47000,10.25,
                2026-06-01T08:00:01Z,1780300801.0000,31.25000,121.49000,10.35,
                2026-06-01T08:00:02Z,1780300802.0000,31.26000,121.50000,11.00,
            """.trimIndent()
            val importDiff = BackupRestorePreviewEngine.inspectBackup(
                data = diffRouteSameLegacyKey.toByteArray(Charsets.UTF_8),
                fileName = "diff.csv",
                store = store
            )
            assertEquals(1, importDiff.newItems.size)
            assertEquals(0, importDiff.exactDuplicateItems.size)
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun item11_fluxCompilerRejectsDuplicateStructField() {
        val src = """
            struct BadStruct {
                let x: Double
                let x: Double
                var y: Double { x }
            }
            func drawBad(canvas: DashCanvas, powerFX: PowerFXState, reactiveFX: ReactiveThemeState, s: TelemetrySnapshot) {}
        """.trimIndent()
        var threw = false
        try {
            FluxCompiler.compile(src, "drawBad", null)
        } catch (_: Throwable) {
            threw = true
        }
        assertTrue("Expected compile error on duplicate struct field", threw)
    }

    @Test
    fun item12_hotThemeStoreTransactionalSafetyAndStartupRecovery() {
        val dir = Files.createTempDirectory("HotStore12-").toFile()
        try {
            val store = AndroidHotThemeStore(dir)
            val sameSwift = "func drawDemo(canvas: DashCanvas, powerFX: PowerFXState, reactiveFX: ReactiveThemeState, s: TelemetrySnapshot) {}\n"
            val m1 = """{"schemaVersion":1,"id":"rollback_demo","version":"1.0.0","name":"V1","entryFile":"Demo.swift","entry":"drawDemo","assets":["assets/badge.png"]}"""
            val m2 = """{"schemaVersion":1,"id":"rollback_demo","version":"2.0.0","name":"V2","entryFile":"Demo.swift","entry":"drawDemo","assets":["assets/badge.png"]}"""
            fun makePng(w: Byte) = byteArrayOf(
                0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
                0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
                0, 0, 0, w, 0, 0, 0, 16, 8, 6, 0, 0, 0, 0, 0, 0, 0
            )
            val assetV1 = makePng(16)
            val assetV2 = makePng(32)

            val rec1 = store.installFromFileMap(
                mapOf("theme.json" to m1.toByteArray(), "Demo.swift" to sameSwift.toByteArray(), "assets/badge.png" to assetV1),
                sourceKind = HotThemeSourceKind.DIRECTORY,
                ownerSlug = "tester"
            )
            assertEquals("1.0.0", rec1.manifest.version)
            assertTrue(!rec1.installTxId.isNullOrEmpty())
            val targetDir = File(dir, rec1.installId)
            val backupDir = store.backupDir(rec1.installId)

            // Legitimate sibling directory ending in `.bak` must never be treated as a transaction backup.
            val legitDotBak = File(dir, "legit_theme.bak").apply { mkdirs() }

            // 1. Staging write failure must NOT delete original targetDir!
            store.faultBeforeStagingWrite = { throw java.io.IOException("simulated staging write failure") }
            var failed1 = false
            try {
                store.installFromFileMap(
                    mapOf("theme.json" to m2.toByteArray(), "Demo.swift" to sameSwift.toByteArray(), "assets/badge.png" to assetV2),
                    sourceKind = HotThemeSourceKind.DIRECTORY,
                    ownerSlug = "tester"
                )
            } catch (_: Throwable) { failed1 = true }
            store.faultBeforeStagingWrite = null
            assertTrue(failed1)
            assertTrue(targetDir.isDirectory)
            assertTrue(File(targetDir, "theme.json").readText().contains("1.0.0"))

            // 2. Backup move failure must abort without touching original targetDir!
            store.faultBeforeBackupMove = { throw java.io.IOException("simulated backup move failure") }
            var failed2 = false
            try {
                store.installFromFileMap(
                    mapOf("theme.json" to m2.toByteArray(), "Demo.swift" to sameSwift.toByteArray(), "assets/badge.png" to assetV2),
                    sourceKind = HotThemeSourceKind.DIRECTORY,
                    ownerSlug = "tester"
                )
            } catch (_: Throwable) { failed2 = true }
            store.faultBeforeBackupMove = null
            assertTrue(failed2)
            assertTrue(targetDir.isDirectory)
            assertTrue(File(targetDir, "theme.json").readText().contains("1.0.0"))

            // 3. Target move failure must atomically restore backupDir -> targetDir!
            store.faultBeforeTargetMove = { throw java.io.IOException("simulated target move failure") }
            var failed3 = false
            try {
                store.installFromFileMap(
                    mapOf("theme.json" to m2.toByteArray(), "Demo.swift" to sameSwift.toByteArray(), "assets/badge.png" to assetV2),
                    sourceKind = HotThemeSourceKind.DIRECTORY,
                    ownerSlug = "tester"
                )
            } catch (_: Throwable) { failed3 = true }
            store.faultBeforeTargetMove = null
            assertTrue(failed3)
            assertEquals("1.0.0", store.installedTheme(rec1.installId)?.manifest?.version)
            assertTrue(File(targetDir, "assets/badge.png").readBytes().contentEquals(assetV1))

            // 4. Index write failure rolls back to V1
            store.faultBeforeIndexCommit = { throw java.io.IOException("simulated index commit failure") }
            var failed4 = false
            try {
                store.installFromFileMap(
                    mapOf("theme.json" to m2.toByteArray(), "Demo.swift" to sameSwift.toByteArray(), "assets/badge.png" to assetV2),
                    sourceKind = HotThemeSourceKind.DIRECTORY,
                    ownerSlug = "tester"
                )
            } catch (_: Throwable) { failed4 = true }
            store.faultBeforeIndexCommit = null
            assertTrue(failed4)
            assertEquals("1.0.0", store.installedTheme(rec1.installId)?.manifest?.version)
            assertTrue(File(targetDir, "assets/badge.png").readBytes().contentEquals(assetV1))

            // 5. Same-source (identical theme.swift) V1->V2 asset/manifest upgrade interrupted BEFORE index commit:
            //    startup MUST roll back to V1 (not fooled by matching theme.swift SHA-256!).
            assertTrue(targetDir.renameTo(backupDir))
            File(targetDir, "assets").mkdirs()
            File(targetDir, ".install_tx_id").writeText("uncommitted-tx-2")
            File(targetDir, "theme.json").writeText(m2)
            File(targetDir, "theme.swift").writeText(sameSwift)
            File(targetDir, "assets/badge.png").writeBytes(assetV2)

            val restartedUncommitted = AndroidHotThemeStore(dir)
            assertEquals("1.0.0", restartedUncommitted.installedTheme(rec1.installId)?.manifest?.version)
            assertTrue(File(targetDir, "theme.json").readText().contains("1.0.0"))
            assertTrue(File(targetDir, "assets/badge.png").readBytes().contentEquals(assetV1))
            assertFalse(backupDir.exists())
            assertTrue(legitDotBak.isDirectory)

            // 6. Same-source V1->V2 asset/manifest upgrade interrupted AFTER index commit (leftover backup in `.tx/backups/`):
            //    startup MUST keep V2 and clean up old backup.
            val rec2 = restartedUncommitted.installFromFileMap(
                mapOf("theme.json" to m2.toByteArray(), "Demo.swift" to sameSwift.toByteArray(), "assets/badge.png" to assetV2),
                sourceKind = HotThemeSourceKind.DIRECTORY,
                ownerSlug = "tester"
            )
            assertEquals("2.0.0", rec2.manifest.version)
            assertNotEquals(rec1.installTxId, rec2.installTxId)
            backupDir.mkdirs()
            File(backupDir, "theme.json").writeText(m1)

            val restartedCommitted = AndroidHotThemeStore(dir)
            assertEquals("2.0.0", restartedCommitted.installedTheme(rec2.installId)?.manifest?.version)
            assertTrue(File(targetDir, "assets/badge.png").readBytes().contentEquals(assetV2))
            assertFalse(backupDir.exists())
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun item14_15_17_gpxTimeOrderMissingEleIdAndLegacyCompat() {
        val dir = Files.createTempDirectory("AuditGPX-").toFile()
        try {
            val store = TripRecorderStore(storageDir = dir, minimumDistanceKm = 0.01)

            // 14: Missing first <time> followed by historical <time>
            val gpx14 = """
                <?xml version="1.0" encoding="UTF-8"?>
                <gpx version="1.1" creator="Test"><trk><trkseg>
                  <trkpt lat="31.23000" lon="121.47000"></trkpt>
                  <trkpt lat="31.23100" lon="121.47000"><time>2025-01-01T08:00:10Z</time></trkpt>
                  <trkpt lat="31.23200" lon="121.47000"><time>2025-01-01T08:00:20Z</time></trkpt>
                </trkseg></trk></gpx>
            """.trimIndent()
            val r14 = TripArchiveTransfer.importData(gpx14.toByteArray(), "t0.gpx", store)
            assertEquals(1, r14.importedCount)
            val t14 = store.loadAll().first { it.id == r14.importedIds.first() }
            assertTrue(t14.trackPoints[0].timestamp < t14.trackPoints[1].timestamp)
            assertTrue(t14.trackPoints[1].timestamp < t14.trackPoints[2].timestamp)

            // 15: Missing time & ele GPX matches exact Swift canonical v2 string
            val id15 = GpxDeterministicFingerprint.sessionId(
                listOf(
                    GpxDeterministicFingerprint.Point(31.23, 121.47, null, null),
                    GpxDeterministicFingerprint.Point(31.24, 121.48, null, null)
                )
            )
            val expected15 = "gpx-${GpxDeterministicFingerprint.fnv1a64Hex("v2|n=2|31.23000,121.47000,,;31.24000,121.48000,,")}"
            assertEquals(expected15, id15)

            // 17: Different all-timed routes with same first coord/start/end/count are not deduplicated
            val routeA = """
                <?xml version="1.0" encoding="UTF-8"?>
                <gpx version="1.1" creator="Test"><trk><trkseg>
                  <trkpt lat="31.23000" lon="121.47000"><ele>10.0</ele><time>2025-02-01T08:00:00Z</time></trkpt>
                  <trkpt lat="31.23500" lon="121.47500"><ele>10.0</ele><time>2025-02-01T08:01:00Z</time></trkpt>
                  <trkpt lat="31.24000" lon="121.48000"><ele>10.0</ele><time>2025-02-01T08:02:00Z</time></trkpt>
                </trkseg></trk></gpx>
            """.trimIndent()
            val routeB = """
                <?xml version="1.0" encoding="UTF-8"?>
                <gpx version="1.1" creator="Test"><trk><trkseg>
                  <trkpt lat="31.23000" lon="121.47000"><ele>10.0</ele><time>2025-02-01T08:00:00Z</time></trkpt>
                  <trkpt lat="31.25000" lon="121.49000"><ele>10.0</ele><time>2025-02-01T08:01:00Z</time></trkpt>
                  <trkpt lat="31.26000" lon="121.50000"><ele>10.0</ele><time>2025-02-01T08:02:00Z</time></trkpt>
                </trkseg></trk></gpx>
            """.trimIndent()
            val rA = TripArchiveTransfer.importData(routeA.toByteArray(), "a.gpx", store)
            val rB = TripArchiveTransfer.importData(routeB.toByteArray(), "b.gpx", store)
            assertEquals(1, rA.importedCount)
            assertEquals(1, rB.importedCount)
            assertNotEquals(rA.importedIds.first(), rB.importedIds.first())

            // Legacy v1 compatibility
            val legacyDir = Files.createTempDirectory("AuditGPXLegacy-").toFile()
            try {
                val legacyStore = TripRecorderStore(storageDir = legacyDir, minimumDistanceKm = 0.01)
                val tripA = store.loadAll().first { it.id == rA.importedIds.first() }
                val legacyV1Id = GpxDeterministicFingerprint.legacyV1SessionIdFromTrackPoints(tripA.trackPoints)!!
                legacyStore.save(tripA.copy(summary = tripA.summary.copy(id = legacyV1Id)), bypassMinimumDistance = true)

                val reA = TripArchiveTransfer.importData(routeA.toByteArray(), "a.gpx", legacyStore)
                assertEquals(1, reA.skippedDuplicateCount)
                assertEquals(0, reA.importedCount)

                val impB = TripArchiveTransfer.importData(routeB.toByteArray(), "b.gpx", legacyStore)
                assertEquals(1, impB.importedCount)
            } finally {
                legacyDir.deleteRecursively()
            }
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun item20_android12CoarseToFineUpgradeRequestsBothTogether() {
        val grantedOnlyCoarse = setOf(Manifest.permission.ACCESS_COARSE_LOCATION)
        val req31 = LocationPermissionPolicy.missingForegroundPermissions(31, grantedOnlyCoarse)
        assertTrue(Manifest.permission.ACCESS_FINE_LOCATION in req31)
        assertTrue(Manifest.permission.ACCESS_COARSE_LOCATION in req31)

        val req30 = LocationPermissionPolicy.missingForegroundPermissions(30, grantedOnlyCoarse)
        assertTrue(Manifest.permission.ACCESS_FINE_LOCATION in req30)
        assertFalse(Manifest.permission.ACCESS_COARSE_LOCATION in req30)
    }
}

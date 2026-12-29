// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import com.zyfzsi.ninebotdash.core.telemetry.DiagnosticLogStore
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.File
import java.nio.file.Files
import java.util.Date
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong
import java.util.zip.ZipInputStream

class CustomDiagnosticLogTests {
    private lateinit var tempDir: File
    private lateinit var exportDir: File

    private class InMemoryPersistence : CustomDiagPersistence {
        private val strings = HashMap<String, String>()
        private val doubles = HashMap<String, Double>()

        override fun getString(key: String): String? = strings[key]
        override fun putString(key: String, value: String) { strings[key] = value }
        override fun getDouble(key: String): Double? = doubles[key]
        override fun putDouble(key: String, value: Double) { doubles[key] = value }
        override fun remove(key: String) {
            strings.remove(key)
            doubles.remove(key)
        }
    }

    @Before
    fun setUp() {
        tempDir = Files.createTempDirectory("CustomDiagTests-").toFile()
        exportDir = Files.createTempDirectory("CustomDiagExports-").toFile()
    }

    @After
    fun tearDown() {
        tempDir.deleteRecursively()
        exportDir.deleteRecursively()
    }

    // MARK: - 1. Constants & Rotating Disk Ring (5 x 512KB Cap)

    @Test
    fun testConstantsMatchCrossPlatformSpec() {
        assertEquals(1, CustomDiagnosticConstants.SCHEMA_VERSION)
        assertEquals(500, CustomDiagnosticConstants.MEMORY_RING_CAPACITY)
        assertEquals(256, CustomDiagnosticConstants.ASYNC_QUEUE_CAPACITY)
        assertEquals(32, CustomDiagnosticConstants.BATCH_FLUSH_COUNT)
        assertEquals(3_000L, CustomDiagnosticConstants.BATCH_FLUSH_INTERVAL_MS)
        assertEquals(512 * 1024, CustomDiagnosticConstants.SEGMENT_MAX_BYTES)
        assertEquals(5, CustomDiagnosticConstants.SEGMENT_COUNT)
        assertEquals(86_400.0, CustomDiagnosticConstants.DEBUG_TTL_SECONDS, 1e-6)
        assertEquals(CustomDiagModule.GPS, CustomDiagModule.fromWireName("GPS"))
    }

    @Test
    fun testRotatingFiveSegmentsNeverExceedsTotalCapAndPreservesOrder() {
        val segMax = 2048 // 2 KB per segment -> 5 * 2 KB = 10 KB cap
        val store = CustomDiagnosticLogStore(
            directory = tempDir,
            persistence = null,
            segmentMaxBytes = segMax,
            maxSegmentCount = 5,
            batchFlushCount = 8,
            bootId = "a1b2c3d4"
        )
        try {
            val payload = "x".repeat(160)
            for (i in 1..180) {
                store.info(CustomDiagModule.RIDE_HUB, "stress_evt", "idx=$i $payload")
            }
            assertTrue(store.flushSync(timeoutMs = 3000L))

            val jsonlFiles = tempDir.listFiles { f -> f.isFile && f.name.endsWith(".jsonl") } ?: emptyArray()
            assertTrue("Must never keep more than 5 segments, got ${jsonlFiles.size}", jsonlFiles.size <= 5)

            val totalBytes = store.diskUsageBytes()
            assertTrue("Disk usage must be > 0", totalBytes > 0L)
            assertTrue("Total disk usage $totalBytes must not exceed ${segMax * 5}", totalBytes <= segMax.toLong() * 5L)

            val lines = store.collectAllJSONLines(redacted = false)
            assertTrue(lines.isNotEmpty())
            val seqRegex = Regex(""""seq":(\d+)""")
            var prevSeq = 0L
            for (line in lines) {
                assertTrue("Line must start with schema v=1: $line", line.startsWith("{\"v\":1,\"ts\":\""))
                assertTrue("Line must contain bootId", line.contains("\"boot\":\"a1b2c3d4\""))
                val m = seqRegex.find(line)
                assertNotNull("Line must contain seq: $line", m)
                val seq = m!!.groupValues[1].toLong()
                assertTrue("Sequence numbers must be strictly increasing ($seq > $prevSeq)", seq > prevSeq)
                prevSeq = seq
            }
        } finally {
            store.shutdown()
        }
    }

    // MARK: - 2. Bounded Queue Drops DEBUG Without Blocking

    @Test
    fun testBoundedQueueDropsDebugWithoutBlocking() {
        val store = CustomDiagnosticLogStore(
            directory = tempDir,
            persistence = null,
            pendingQueueCapacity = 16,
            batchFlushCount = 1000, // prevent batch trigger before overflow
            batchFlushIntervalMs = 60_000L,
            bootId = "deadbeef"
        )
        try {
            store.setMinLevel(CustomDiagLevel.DEBUG)
            for (i in 0 until 200) {
                store.debug(CustomDiagModule.SCHED, "tick_debug", "n=$i")
            }
            assertTrue("Overflowing bounded queue must drop DEBUG events", store.droppedDebugCount > 0L)
            assertTrue(store.flushSync(timeoutMs = 3000L))
        } finally {
            store.shutdown()
        }
    }

    // MARK: - 3. 24-Hour DEBUG TTL Auto-Revert

    @Test
    fun testDebugTTLAutoRevertsToInfoAfter24Hours() {
        val fakeNowMs = AtomicLong(1_766_600_000_000L)
        val persistence = InMemoryPersistence()

        val store = CustomDiagnosticLogStore(
            directory = tempDir,
            persistence = persistence,
            debugTTLSeconds = 86_400.0,
            bootId = "12345678",
            nowEpochMsProvider = { fakeNowMs.get() }
        )
        try {
            assertEquals(CustomDiagLevel.INFO, store.minLevel)
            store.setMinLevel(CustomDiagLevel.DEBUG)
            assertEquals(CustomDiagLevel.DEBUG, store.minLevel)
            assertNotNull(store.debugEnabledAtEpochSec)

            // Advance 23h 59m -> still DEBUG
            fakeNowMs.addAndGet(86_340_000L)
            assertFalse(store.checkAndExpireDebugTTLIfNeeded())
            assertEquals(CustomDiagLevel.DEBUG, store.minLevel)

            // Advance past 24h -> auto-reverts to INFO and writes debug_ttl_expired
            fakeNowMs.addAndGet(120_000L)
            assertTrue(store.checkAndExpireDebugTTLIfNeeded())
            assertEquals(CustomDiagLevel.INFO, store.minLevel)
            assertNull(store.debugEnabledAtEpochSec)

            val events = store.recentEvents(module = CustomDiagModule.SCHED, redacted = false)
            assertTrue(events.any { it.evt == "debug_ttl_expired" })

            // Cold-start persistence check: re-enable DEBUG, advance 25h, instantiate new store
            store.setMinLevel(CustomDiagLevel.DEBUG)
            fakeNowMs.addAndGet(90_000_000L)
            val coldStore = CustomDiagnosticLogStore(
                directory = tempDir,
                persistence = persistence,
                debugTTLSeconds = 86_400.0,
                bootId = "87654321",
                nowEpochMsProvider = { fakeNowMs.get() }
            )
            try {
                assertEquals(CustomDiagLevel.INFO, coldStore.minLevel)
                assertTrue(
                    coldStore.recentEvents(module = CustomDiagModule.SCHED, redacted = false)
                        .any { it.evt == "debug_ttl_expired" }
                )
            } finally {
                coldStore.shutdown()
            }
        } finally {
            store.shutdown()
        }
    }

    // MARK: - 4. Double-Layer Privacy Sanitization Golden Vectors

    @Test
    fun testDoubleSanitizationGoldenVectors() {
        val raw =
            "path=/Users/alice/Documents/Trips/2026.gpx " +
                "ios=/var/mobile/Containers/Data/Application/12345678-1234-1234-1234-1234567890AB/Library/App " +
                "android=/data/user/0/com.zyfzsi.ninebotdash/files/Trips " +
                "sdcard=/storage/emulated/0/Documents/MySecretTrips " +
                "saf=content://com.android.externalstorage.documents/tree/primary%3ATrips " +
                "icloud=/var/mobile/Library/Mobile Documents/iCloud~com~ninebot/Trips/ride.json " +
                "bookmark=file:///Users/alice/iCloud/Trips " +
                "mac=AA:BB:CC:DD:EE:FF api_key=sk_live_9876543210abcdef " +
                "lat=31.230416,121.473701 SN=N2GXA2412C0001"
        val sanitized = CustomDiagnosticSanitizer.redact(raw)

        assertFalse("macOS username must be redacted", sanitized.contains("alice"))
        assertFalse("Container UUID must be redacted", sanitized.contains("12345678-1234-1234-1234-1234567890AB"))
        assertFalse("Android app package path must be redacted", sanitized.contains("com.zyfzsi.ninebotdash"))
        assertFalse("Android SAF tree URI must be redacted", sanitized.contains("primary%3ATrips"))
        assertFalse("iCloud Mobile Documents segment must be redacted", sanitized.contains("iCloud~com~ninebot"))
        assertFalse("API key must be redacted", sanitized.contains("sk_live_9876543210abcdef"))
        assertFalse("MAC must be redacted", sanitized.contains("AA:BB:CC:DD:EE:FF"))
        assertFalse("GPS latitude must be redacted", sanitized.contains("31.230416"))
        assertFalse("Vehicle SN must be redacted", sanitized.contains("N2GXA2412C0001"))
        assertTrue(sanitized.contains("/Users/<redacted>"))
        assertTrue(sanitized.contains("Mobile Documents/<redacted>"))
        assertTrue(sanitized.contains("content://<redacted_uri>"))

        // Battery target hardware UUID fingerprinting -> irreversible dev#<6hex>
        val uuid = "12345678-1234-1234-1234-1234567890AB"
        val fp1 = CustomDiagnosticSanitizer.fingerprintDeviceID(uuid)
        val fp2 = CustomDiagnosticSanitizer.fingerprintDeviceID(uuid.lowercase())
        assertEquals("Fingerprint must be deterministic and case-insensitive", fp1, fp2)
        assertTrue(fp1.startsWith("dev#"))
        assertEquals(10, fp1.length) // "dev#" + 6 hex chars
        assertFalse(fp1.contains("123456"))

        val targetFp = CustomDiagnosticSanitizer.fingerprintTarget("online_bms", uuid)
        assertEquals("online_bms:$fp1", targetFp)
        assertEquals("global_default", CustomDiagnosticSanitizer.fingerprintTarget("global_default", null))
    }

    // MARK: - 5. 30s Aggregator (Zero Spam on 0 Errors / 1 Summary on >0 Errors)

    @Test
    fun testAggregatorZeroErrorsNoSpamAndSummaryOnErrors() {
        val store = CustomDiagnosticLogStore(directory = tempDir, persistence = null, bootId = "11112222")
        try {
            val agg = CustomDiagnosticAggregator(
                module = CustomDiagModule.YYBMS,
                eventName = "crc_mismatch_summary",
                level = CustomDiagLevel.WARN,
                windowSec = 30.0,
                store = store
            )

            // Healthy 65s period -> 0 logs emitted
            var t = 0.0
            while (t <= 65.0) {
                assertFalse(agg.recordSample(atUptime = t))
                t += 5.0
            }
            assertEquals(0, store.recentEvents(module = CustomDiagModule.YYBMS).size)

            // Inject errors within a 30s window
            assertFalse(agg.recordError(category = "crc16_mismatch", atUptime = 70.0))
            assertFalse(agg.recordError(category = "crc16_mismatch", atUptime = 75.0))
            assertFalse(agg.recordError(category = "out_of_bounds", atUptime = 80.0))
            assertEquals(0, store.recentEvents(module = CustomDiagModule.YYBMS).size)

            // Window expires at >= 100.0 -> emits exactly 1 summary
            assertTrue(agg.recordSample(atUptime = 101.0))
            val events = store.recentEvents(module = CustomDiagModule.YYBMS, redacted = false)
            assertEquals(1, events.size)
            assertEquals("crc_mismatch_summary", events[0].evt)
            assertEquals("3", events[0].kv?.get("error_total"))
            assertEquals("2", events[0].kv?.get("cat_crc16_mismatch"))
            assertEquals("1", events[0].kv?.get("cat_out_of_bounds"))

            // Disconnect flush with 1 error -> emits 1 more summary
            assertFalse(agg.recordError(category = "crc16_mismatch", atUptime = 105.0))
            assertTrue(agg.flush(reason = "ble_disconnect", atUptime = 106.0))
            assertEquals(2, store.recentEvents(module = CustomDiagModule.YYBMS, redacted = false).size)
        } finally {
            store.shutdown()
        }
    }

    // MARK: - 6. ZIP Bundle Three-Piece Verification & Readable Text

    @Test
    fun testZipBundleContainsThreeValidEntriesAndReadableText() {
        val store = CustomDiagnosticLogStore(directory = tempDir, persistence = null, bootId = "cafe0001")
        try {
            store.info(
                CustomDiagModule.RIDE_HUB,
                "session_started",
                "骑行会话启动 trigger=powered_on",
                sessionId = "sess-001",
                kv = mapOf("trigger" to "powered_on")
            )
            store.warn(
                CustomDiagModule.TRIP_IO,
                "corrupt_tail_truncated",
                "截断损坏尾行 /Users/secretuser/trip.jsonl",
                kv = mapOf("lines" to "2")
            )
            assertTrue(store.flushSync(timeoutMs = 3000L))

            val upstream = DiagnosticLogStore()
            upstream.append("BLE connected SN=N2GXA2412C0001", category = "BLE")

            val ctx = CustomDiagnosticManifestContext(
                appVersion = "1.7.2-custom.6",
                buildNumber = "42",
                deviceModel = "Pixel 9",
                osVersion = "Android 15 (API 35)",
                activeDraftCount = 1,
                pendingRetryCount = 2,
                tombstoneCount = 3,
                featureFlags = mapOf("autoStop" to "true", "cloudPath" to "/Users/secretuser/iCloud")
            )

            val zipFile = CustomDiagnosticBundleExporter.exportZipBundle(
                exportDir = exportDir,
                store = store,
                context = ctx,
                upstreamLogStore = upstream,
                upstreamMetadata = listOf("App" to "NinebotDash"),
                redacted = true,
                exportedAt = Date(1_766_600_000_000L)
            )
            assertTrue(zipFile.exists())
            val entries = readZipEntries(zipFile.readBytes())
            assertEquals(setOf("manifest.json", "custom-diag.jsonl", "upstream-recent.txt"), entries.keys)

            val manifestText = entries["manifest.json"]!!.toString(Charsets.UTF_8)
            assertTrue(manifestText.contains("\"appVersion\": \"1.7.2-custom.6\""))
            assertTrue(manifestText.contains("\"redacted\": true"))
            assertTrue(manifestText.contains("\"activeDraftCount\": 1"))
            assertTrue(manifestText.contains("\"pendingRetryCount\": 2"))
            assertTrue(manifestText.contains("\"tombstoneCount\": 3"))
            assertFalse("Manifest featureFlags must redact username", manifestText.contains("secretuser"))

            val jsonlText = entries["custom-diag.jsonl"]!!.toString(Charsets.UTF_8)
            assertTrue(jsonlText.contains("\"evt\":\"session_started\""))
            assertFalse("Exported JSONL must redact username", jsonlText.contains("secretuser"))

            val upstreamText = entries["upstream-recent.txt"]!!.toString(Charsets.UTF_8)
            assertTrue(upstreamText.contains("NinebotDash 诊断日志"))
            assertFalse(upstreamText.contains("N2GXA2412C0001"))

            // Readable text export
            val txtFile = CustomDiagnosticBundleExporter.exportReadableTextFile(
                exportDir = exportDir,
                store = store,
                context = ctx,
                redacted = true
            )
            val txtContent = txtFile.readText(Charsets.UTF_8)
            assertTrue(txtContent.contains("NinebotDash 定制模块诊断日志"))
            assertTrue(txtContent.contains("[RIDE_HUB] session_started"))
            assertFalse(txtContent.contains("secretuser"))
        } finally {
            store.shutdown()
        }
    }

    // MARK: - 7. Concurrent Write Stress Test

    @Test
    fun testConcurrentWritesThreadSafety() {
        val store = CustomDiagnosticLogStore(
            directory = tempDir,
            persistence = null,
            memoryRingCapacity = 500,
            pendingQueueCapacity = 512,
            bootId = "77778888"
        )
        val pool = Executors.newFixedThreadPool(6)
        try {
            val latch = CountDownLatch(6)
            for (qIdx in 0 until 6) {
                pool.execute {
                    try {
                        for (i in 0 until 60) {
                            store.info(
                                CustomDiagModule.SCHED,
                                "concurrent_evt",
                                "q=$qIdx i=$i",
                                kv = mapOf("q" to qIdx.toString())
                            )
                        }
                    } finally {
                        latch.countDown()
                    }
                }
            }
            assertTrue(latch.await(10L, TimeUnit.SECONDS))
            assertTrue(store.flushSync(timeoutMs = 3000L))

            val events = store.recentEvents(limit = 500, redacted = false)
            assertEquals(360, events.size)
            val seqs = events.map { it.seq }.toSet()
            assertEquals("All sequence numbers must be unique under concurrency", 360, seqs.size)
        } finally {
            pool.shutdownNow()
            store.shutdown()
        }
    }

    // MARK: - 8. QA P0/P1 Regression Tests (Deadlock & Key-Aware Redaction)

    @Test
    fun testActiveSessionIdPushAndExternalProviderNeverDeadlockUnderBusinessLock() {
        val store = CustomDiagnosticLogStore(directory = tempDir, persistence = null, bootId = "dead10c0")
        val businessLock = Any()
        var currentSid: String? = "sess-qa-01"
        val pool = Executors.newFixedThreadPool(2)
        try {
            store.setActiveSessionId(currentSid)
            val pushedEv = store.log(CustomDiagLevel.INFO, CustomDiagModule.RIDE_HUB, "push_sid", "ok", sessionId = null)
            assertEquals("sess-qa-01", pushedEv?.sid)

            store.setCurrentSessionIdProvider {
                synchronized(businessLock) { currentSid }
            }

            val latch = CountDownLatch(2)
            pool.execute {
                try {
                    for (i in 0 until 80) {
                        synchronized(businessLock) {
                            currentSid = "sess-$i"
                            store.setActiveSessionId(currentSid)
                            store.log(CustomDiagLevel.INFO, CustomDiagModule.RIDE_HUB, "locked_emit", "i=$i", sessionId = currentSid)
                        }
                    }
                } finally {
                    latch.countDown()
                }
            }
            pool.execute {
                try {
                    for (i in 0 until 80) {
                        store.log(CustomDiagLevel.INFO, CustomDiagModule.SCHED, "provider_emit", "i=$i", sessionId = null)
                    }
                } finally {
                    latch.countDown()
                }
            }

            assertTrue("Must never AB-BA deadlock", latch.await(5L, TimeUnit.SECONDS))
            assertTrue(store.flushSync(timeoutMs = 2000L))
        } finally {
            pool.shutdownNow()
            store.shutdown()
        }
    }

    @Test
    fun testKeyAwareRedactionAcrossEventJSONLManifestAndUpstreamExport() {
        val store = CustomDiagnosticLogStore(directory = tempDir, persistence = null, bootId = "reda0001")
        try {
            store.info(
                CustomDiagModule.CLOUD_SYNC,
                "sensitive_kv_test",
                "sync state",
                kv = mapOf(
                    "bookmark" to "opaque-bookmark-token-123",
                    "folder_path" to "MyPrivateTripFolder",
                    "saf_uri" to "content://com.android.externalstorage.documents/tree/primary%3ATrips",
                    "sn" to "N2GXA2412C9999",
                    "lat" to "31.230416",
                    "api_key" to "amap_secret_987654",
                    "safe_count" to "42"
                )
            )
            assertTrue(store.flushSync(timeoutMs = 3000L))

            val ev = store.recentEvents(limit = 10, redacted = true).last()
            assertEquals("<redacted_path>", ev.kv?.get("bookmark"))
            assertEquals("<redacted_path>", ev.kv?.get("folder_path"))
            assertEquals("<redacted_path>", ev.kv?.get("saf_uri"))
            assertEquals("<redacted>", ev.kv?.get("sn"))
            assertEquals("<redacted>", ev.kv?.get("lat"))
            assertEquals("<redacted>", ev.kv?.get("api_key"))
            assertEquals("42", ev.kv?.get("safe_count"))

            val joined = store.collectAllJSONLines(redacted = true).joinToString("\n")
            assertFalse(joined.contains("opaque-bookmark-token-123"))
            assertFalse(joined.contains("MyPrivateTripFolder"))
            assertFalse(joined.contains("N2GXA2412C9999"))
            assertFalse(joined.contains("31.230416"))
            assertFalse(joined.contains("amap_secret_987654"))
            assertTrue(joined.contains("\"safe_count\":\"42\""))

            val upstream = DiagnosticLogStore()
            upstream.append("Backup path /data/user/0/com.secret/files and content://com.example/tree/123", category = "IO")
            val ctx = CustomDiagnosticManifestContext(
                appVersion = "1.7.2",
                buildNumber = "42",
                featureFlags = mapOf(
                    "api_key" to "flag_secret_key",
                    "folder_path" to "MyCloudFolder",
                    "normal_flag" to "enabled"
                )
            )
            val zipFile = CustomDiagnosticBundleExporter.exportZipBundle(
                exportDir = exportDir,
                store = store,
                context = ctx,
                upstreamLogStore = upstream,
                redacted = true
            )
            val entries = readZipEntries(zipFile.readBytes())
            val manifestStr = entries["manifest.json"]!!.toString(Charsets.UTF_8)
            assertFalse(manifestStr.contains("flag_secret_key"))
            assertFalse(manifestStr.contains("MyCloudFolder"))
            assertTrue(manifestStr.contains("enabled"))

            val upstreamStr = entries["upstream-recent.txt"]!!.toString(Charsets.UTF_8)
            assertFalse(upstreamStr.contains("com.secret"))
            assertFalse(upstreamStr.contains("com.example/tree/123"))
            assertTrue(upstreamStr.contains("/data/user/0/<redacted>"))
            assertTrue(upstreamStr.contains("content://<redacted_uri>"))
        } finally {
            store.shutdown()
        }
    }

    private fun readZipEntries(bytes: ByteArray): Map<String, ByteArray> {
        val result = LinkedHashMap<String, ByteArray>()
        ZipInputStream(ByteArrayInputStream(bytes)).use { zis ->
            while (true) {
                val entry = zis.nextEntry ?: break
                result[entry.name] = zis.readBytes()
                zis.closeEntry()
            }
        }
        return result
    }
}

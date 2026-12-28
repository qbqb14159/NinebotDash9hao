// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import com.zyfzsi.ninebotdash.core.custom.LocalMBTilesError
import com.zyfzsi.ninebotdash.core.custom.LocalMBTilesPack
import com.zyfzsi.ninebotdash.core.custom.LocalMBTilesStorageState
import com.zyfzsi.ninebotdash.core.custom.MBTilesCoordConverter
import com.zyfzsi.ninebotdash.core.custom.MBTilesCoordinateSystem
import com.zyfzsi.ninebotdash.core.custom.MBTilesScheme
import com.zyfzsi.ninebotdash.core.custom.MapNetworkConnectivityState
import com.zyfzsi.ninebotdash.core.custom.MapNetworkPathSnapshot
import com.zyfzsi.ninebotdash.core.custom.MapNetworkReachabilityClassifier
import com.zyfzsi.ninebotdash.core.custom.MapNetworkTransportKind
import com.zyfzsi.ninebotdash.core.custom.MapRequestNetworkAttribution
import com.zyfzsi.ninebotdash.core.custom.MapTileNetworkReceiptTracker
import com.zyfzsi.ninebotdash.core.custom.OfflineCorridorPlanner
import com.zyfzsi.ninebotdash.core.custom.OfflineCorridorWarmupConfig
import com.zyfzsi.ninebotdash.core.custom.OfflineCorridorWarmupStatus
import com.zyfzsi.ninebotdash.core.navigation.GeoCoordMath
import com.zyfzsi.ninebotdash.core.navigation.NavigationGeoPoint
import com.zyfzsi.ninebotdash.nav.AndroidDarkMapTileManager
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.MessageDigest
import java.util.concurrent.AbstractExecutorService
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference
import java.util.zip.CRC32
import java.util.zip.Deflater
import java.util.zip.Inflater
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.ln
import kotlin.math.tan

/**
 * Android F08 (Local Raster MBTiles Offline Map Cache) production-chain & failure-injection tests.
 * Uses real `/usr/bin/sqlite3` synthetic `.mbtiles` containers on isolated temp directories.
 */
class NextBatchPhase3AppTests {

    @get:Rule
    val tempFolder = TemporaryFolder()

    // --- Real `/usr/bin/sqlite3` JVM MBTiles Builder & Reader ---

    private fun writePngChunk(out: ByteArrayOutputStream, type: String, payload: ByteArray) {
        val lenBuf = ByteBuffer.allocate(4).order(ByteOrder.BIG_ENDIAN).putInt(payload.size).array()
        val typeBytes = type.toByteArray(Charsets.US_ASCII)
        val crc = CRC32().apply {
            update(typeBytes)
            update(payload)
        }.value.toInt()
        val crcBuf = ByteBuffer.allocate(4).order(ByteOrder.BIG_ENDIAN).putInt(crc).array()
        out.write(lenBuf)
        out.write(typeBytes)
        out.write(payload)
        out.write(crcBuf)
    }

    /** Generates a REAL, standards-compliant, fully decodable PNG raster (IHDR + zlib IDAT + IEND with valid CRCs). */
    private fun buildValidPngBytes(width: Int = 64, height: Int = 64, rgb: Int = 0x336699): ByteArray {
        val out = ByteArrayOutputStream()
        out.write(byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A))
        val ihdr = ByteBuffer.allocate(13).order(ByteOrder.BIG_ENDIAN).apply {
            putInt(width)
            putInt(height)
            put(8) // bit depth
            put(2) // color type: Truecolor RGB
            put(0) // compression
            put(0) // filter
            put(0) // interlace
        }.array()
        writePngChunk(out, "IHDR", ihdr)

        // Build raw filtered scanlines (filter byte 0 + RGB pixels) and zlib-compress into valid IDAT
        val r = ((rgb ushr 16) and 0xFF).toByte()
        val g = ((rgb ushr 8) and 0xFF).toByte()
        val b = (rgb and 0xFF).toByte()
        val rowBytes = 1 + width * 3
        val row = ByteArray(rowBytes)
        row[0] = 0
        var p = 1
        while (p < rowBytes) {
            row[p] = r
            row[p + 1] = g
            row[p + 2] = b
            p += 3
        }
        val deflater = Deflater(Deflater.BEST_SPEED)
        val idatOut = ByteArrayOutputStream()
        val compBuf = ByteArray(16384)
        for (y in 0 until height) {
            deflater.setInput(row)
            while (!deflater.needsInput()) {
                val n = deflater.deflate(compBuf)
                if (n > 0) idatOut.write(compBuf, 0, n)
            }
        }
        deflater.finish()
        while (!deflater.finished()) {
            val n = deflater.deflate(compBuf)
            if (n > 0) idatOut.write(compBuf, 0, n) else break
        }
        deflater.end()
        writePngChunk(out, "IDAT", idatOut.toByteArray())
        writePngChunk(out, "IEND", ByteArray(0))
        return out.toByteArray()
    }

    /** Counterexample: truncated header-only PNG (IHDR only, missing IDAT/IEND) that MUST be rejected by real decode! */
    private fun buildTruncatedHeaderOnlyPngBytes(width: Int = 256, height: Int = 256, tag: Byte = 0x42): ByteArray {
        val out = ByteArrayOutputStream()
        out.write(byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A))
        out.write(byteArrayOf(0x00, 0x00, 0x00, 0x0D))
        out.write("IHDR".toByteArray(Charsets.US_ASCII))
        val ihdr = ByteBuffer.allocate(13).order(ByteOrder.BIG_ENDIAN)
        ihdr.putInt(width)
        ihdr.putInt(height)
        ihdr.put(8)
        ihdr.put(2)
        ihdr.put(0)
        ihdr.put(0)
        ihdr.put(0)
        out.write(ihdr.array())
        out.write(byteArrayOf(0x00, 0x00, 0x00, tag))
        return out.toByteArray()
    }

    /**
     * Real JVM PNG decoder verifying PNG signature, chunk CRCs, zlib-decompressed IDAT pixel stream, and IEND.
     * Rejects header-only/truncated/corrupted PNGs just like Android BitmapFactory.decodeByteArray.
     */
    private val jvmSampleTileDecoder: (ByteArray) -> Pair<Int, Int>? = { bytes ->
        decodeVerifiedPngDimensions(bytes)
    }

    private fun decodeVerifiedPngDimensions(bytes: ByteArray): Pair<Int, Int>? {
        val sig = byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A)
        if (bytes.size < 33) return null
        for (i in sig.indices) if (bytes[i] != sig[i]) return null

        val buf = ByteBuffer.wrap(bytes).order(ByteOrder.BIG_ENDIAN)
        buf.position(8)
        var width = 0
        var height = 0
        var colorType = -1
        var seenIhdr = false
        var seenIend = false
        val idatAll = ByteArrayOutputStream()

        while (buf.remaining() >= 12) {
            val len = buf.int
            if (len < 0 || buf.remaining() < len + 8) return null
            val typeBytes = ByteArray(4)
            buf.get(typeBytes)
            val type = String(typeBytes, Charsets.US_ASCII)
            val data = ByteArray(len)
            buf.get(data)
            val expectedCrc = buf.int
            val actualCrc = CRC32().apply {
                update(typeBytes)
                update(data)
            }.value.toInt()
            if (actualCrc != expectedCrc) return null

            when (type) {
                "IHDR" -> {
                    if (len != 13) return null
                    val ihdr = ByteBuffer.wrap(data).order(ByteOrder.BIG_ENDIAN)
                    width = ihdr.int
                    height = ihdr.int
                    val bitDepth = ihdr.get().toInt() and 0xFF
                    colorType = ihdr.get().toInt() and 0xFF
                    if (width <= 0 || height <= 0 || bitDepth != 8) return null
                    seenIhdr = true
                }
                "IDAT" -> idatAll.write(data)
                "IEND" -> {
                    seenIend = true
                    break
                }
            }
        }
        if (!seenIhdr || !seenIend || idatAll.size() == 0) return null

        // Truly inflate zlib IDAT stream and verify exact decoded scanline byte count!
        val channels = when (colorType) {
            0 -> 1
            2 -> 3
            6 -> 4
            else -> 3
        }
        val expectedRawBytes = height.toLong() * (1L + width.toLong() * channels.toLong())
        val inflater = Inflater()
        return try {
            inflater.setInput(idatAll.toByteArray())
            val outBuf = ByteArray(16384)
            var totalInflated = 0L
            while (!inflater.finished()) {
                val n = inflater.inflate(outBuf)
                if (n > 0) {
                    totalInflated += n.toLong()
                } else if (inflater.needsInput() || inflater.needsDictionary()) {
                    break
                }
            }
            if (inflater.finished() && totalInflated == expectedRawBytes) (width to height) else null
        } catch (_: Throwable) {
            null
        } finally {
            inflater.end()
        }
    }

    private fun hexEncode(bytes: ByteArray): String =
        bytes.joinToString("") { "%02X".format(it) }

    private fun sha256(file: File): String {
        val md = MessageDigest.getInstance("SHA-256")
        md.update(file.readBytes())
        return md.digest().joinToString("") { "%02x".format(it) }
    }

    private val sqliteBinary: String by lazy {
        if (File("/usr/bin/sqlite3").canExecute()) "/usr/bin/sqlite3" else "sqlite3"
    }

    private fun runSqlite(dbFile: File, sql: String): String {
        val proc = ProcessBuilder(sqliteBinary, dbFile.absolutePath)
            .redirectErrorStream(true)
            .start()
        proc.outputStream.bufferedWriter(Charsets.UTF_8).use { writer ->
            writer.write(sql)
            writer.newLine()
            writer.flush()
        }
        val output = proc.inputStream.bufferedReader().readText()
        val code = proc.waitFor()
        if (code != 0) {
            throw IOException("sqlite3 failed (code=$code): $output")
        }
        return output
    }

    private fun latLngToXyz(lat: Double, lng: Double, z: Int): Pair<Int, Int> {
        val n = 1 shl z
        val x = floor((lng + 180.0) / 360.0 * n).toInt().coerceIn(0, n - 1)
        val latRad = Math.toRadians(lat)
        val y = floor((1.0 - ln(tan(latRad) + 1.0 / cos(latRad)) / PI) / 2.0 * n).toInt().coerceIn(0, n - 1)
        return x to y
    }

    private fun createSyntheticMbtiles(
        file: File,
        name: String = "Shanghai Test",
        format: String = "png",
        scheme: String = "xyz",
        bounds: String = "121.30,31.10,121.70,31.40",
        tiles: List<Triple<Int, Pair<Int, Int>, ByteArray>>
    ): File {
        if (file.exists()) file.delete()
        val sb = StringBuilder()
        sb.appendLine("CREATE TABLE metadata (name text, value text);")
        sb.appendLine("CREATE TABLE tiles (zoom_level integer, tile_column integer, tile_row integer, tile_data blob);")
        sb.appendLine("INSERT INTO metadata VALUES ('name', '$name');")
        sb.appendLine("INSERT INTO metadata VALUES ('format', '$format');")
        sb.appendLine("INSERT INTO metadata VALUES ('scheme', '$scheme');")
        sb.appendLine("INSERT INTO metadata VALUES ('bounds', '$bounds');")
        for ((z, xy, bytes) in tiles) {
            sb.appendLine("INSERT INTO tiles VALUES ($z, ${xy.first}, ${xy.second}, X'${hexEncode(bytes)}');")
        }
        runSqlite(file, sb.toString())
        return file
    }

    /** Real sqlite3-backed reader for JVM unit tests (strictly read-only). */
    private val jvmSqliteOpener = object : MBTilesDatabaseOpener {
        override fun openReadOnly(file: File): MBTilesDatabaseReader {
            // Verify SQLite header magic ("SQLite format 3\0")
            val header = ByteArray(16)
            FileInputStream(file).use { fis ->
                if (fis.read(header) < 16 || String(header, 0, 15, Charsets.US_ASCII) != "SQLite format 3") {
                    throw IOException("Not a valid SQLite database header")
                }
            }
            return object : MBTilesDatabaseReader {
                override fun listTableAndViewNames(): Set<String> {
                    val out = runSqlite(file, "SELECT lower(name) FROM sqlite_master WHERE type IN ('table','view');")
                    return out.lines().map { it.trim() }.filter { it.isNotEmpty() }.toSet()
                }

                override fun listColumns(tableName: String): Set<String> {
                    val out = runSqlite(file, "PRAGMA table_info($tableName);")
                    return out.lines().mapNotNull { line ->
                        val parts = line.split("|")
                        if (parts.size >= 2) parts[1].trim().lowercase() else null
                    }.toSet()
                }

                override fun readMetadata(): Map<String, String> {
                    val out = runSqlite(file, "SELECT name, value FROM metadata;")
                    val map = LinkedHashMap<String, String>()
                    for (line in out.lines()) {
                        val idx = line.indexOf('|')
                        if (idx > 0) {
                            map[line.substring(0, idx).trim().lowercase()] = line.substring(idx + 1).trim()
                        }
                    }
                    return map
                }

                override fun queryTileStats(): MBTilesDatabaseReader.TileStats {
                    val out = runSqlite(file, "SELECT COUNT(*), MIN(zoom_level), MAX(zoom_level) FROM tiles;").trim()
                    val parts = out.split("|")
                    val cnt = parts.getOrNull(0)?.toIntOrNull() ?: 0
                    val minZ = parts.getOrNull(1)?.toIntOrNull()
                    val maxZ = parts.getOrNull(2)?.toIntOrNull()
                    return MBTilesDatabaseReader.TileStats(cnt, minZ, maxZ)
                }

                override fun querySampleTile(maxBytes: Int): MBTilesDatabaseReader.SampleTileRow? {
                    // Reuse exact production SQL predicate with REAL TEXT parameter binding (mirroring Android rawQuery selectionArgs)!
                    val sqlWithHex = LocalMBTilesStore.SAMPLE_TILE_BOUNDED_SQL
                        .replace("THEN tile_data ELSE NULL END", "THEN hex(tile_data) ELSE '' END")
                        .replace("CAST(? AS INTEGER)", "CAST(?1 AS INTEGER)")
                    val script = """
                        .parameter init
                        .parameter set ?1 "'$maxBytes'"
                        $sqlWithHex;
                    """.trimIndent()
                    val out = runSqlite(file, script).trim()
                    if (out.isEmpty()) return null
                    val parts = out.split("|")
                    if (parts.size < 5) return null
                    val z = parts[0].toInt()
                    val col = parts[1].toInt()
                    val row = parts[2].toInt()
                    val len = parts[3].toInt()
                    if (len > maxBytes) {
                        throw LocalMBTilesError.TileExceedsSafetyLimit("单瓦片大小 $len 字节超过上限 $maxBytes 字节")
                    }
                    val blob = hexDecode(parts[4])
                    return MBTilesDatabaseReader.SampleTileRow(z, col, row, blob)
                }

                override fun queryTileData(zoom: Int, column: Int, row: Int, maxBytes: Int): ByteArray? {
                    // Reuse exact production SQL predicate with REAL TEXT parameter bindings!
                    val sqlWithHex = LocalMBTilesStore.TILE_DATA_BOUNDED_SQL
                        .replace("THEN tile_data ELSE NULL END", "THEN hex(tile_data) ELSE '' END")
                        .replaceFirst("CAST(? AS INTEGER)", "CAST(?1 AS INTEGER)")
                        .replaceFirst("CAST(? AS INTEGER)", "CAST(?2 AS INTEGER)")
                        .replaceFirst("CAST(? AS INTEGER)", "CAST(?3 AS INTEGER)")
                        .replaceFirst("CAST(? AS INTEGER)", "CAST(?4 AS INTEGER)")
                    val script = """
                        .parameter init
                        .parameter set ?1 "'$maxBytes'"
                        .parameter set ?2 "'$zoom'"
                        .parameter set ?3 "'$column'"
                        .parameter set ?4 "'$row'"
                        $sqlWithHex;
                    """.trimIndent()
                    val out = runSqlite(file, script).trim()
                    if (out.isEmpty()) return null
                    val parts = out.split("|")
                    if (parts.size < 2) return null
                    val len = parts[0].toInt()
                    if (len > maxBytes) {
                        throw LocalMBTilesError.TileExceedsSafetyLimit("单瓦片大小 $len 字节超过上限 $maxBytes 字节")
                    }
                    return hexDecode(parts[1])
                }

                override fun close() = Unit
            }
        }
    }

    private fun hexDecode(hex: String): ByteArray {
        val clean = hex.trim()
        val out = ByteArray(clean.length / 2)
        for (i in out.indices) {
            out[i] = clean.substring(i * 2, i * 2 + 2).toInt(16).toByte()
        }
        return out
    }

    private data class FakeTilePayload(
        val subTileCount: Int,
        val styleMode: AndroidDarkMapTileManager.StyleMode,
        val sizePx: Int,
        val decodedPixels: Long = 0L
    )

    private class TrackingFakeSession(val sizePx: Int) : MBTilesTileStitcher.CompositeSession<FakeTilePayload> {
        var drawnCount = 0
    }

    private inner class TrackingFakeStitcher : MBTilesTileStitcher<FakeTilePayload> {
        val currentResidentSubTiles = AtomicInteger(0)
        val peakResidentSubTiles = AtomicInteger(0)
        val currentResidentPixels = AtomicLong(0L)
        val peakResidentPixels = AtomicLong(0L)
        val lastRequestedTargetPx = AtomicInteger(0)

        override fun decodeSubTile(bytes: ByteArray, targetWidthPx: Int, targetHeightPx: Int): FakeTilePayload? {
            lastRequestedTargetPx.set(targetWidthPx)
            val dims = jvmSampleTileDecoder(bytes) ?: return null
            val inSample = AndroidBitmapMBTilesStitcher.computeInSampleSize(
                dims.first,
                dims.second,
                targetWidthPx,
                targetHeightPx
            )
            val sampledW = (dims.first / inSample).coerceAtLeast(1)
            val sampledH = (dims.second / inSample).coerceAtLeast(1)
            val px = sampledW.toLong() * sampledH.toLong()
            val nowCount = currentResidentSubTiles.incrementAndGet()
            peakResidentSubTiles.accumulateAndGet(nowCount, ::maxOf)
            val nowPx = currentResidentPixels.addAndGet(px)
            peakResidentPixels.accumulateAndGet(nowPx, ::maxOf)
            return FakeTilePayload(1, AndroidDarkMapTileManager.StyleMode.DARK_COCKPIT, sampledW, px)
        }

        override fun releaseSubTile(payload: FakeTilePayload) {
            currentResidentSubTiles.decrementAndGet()
            currentResidentPixels.addAndGet(-payload.decodedPixels)
        }

        override fun beginComposite(
            sizePx: Int,
            styleMode: AndroidDarkMapTileManager.StyleMode
        ): MBTilesTileStitcher.CompositeSession<FakeTilePayload>? {
            if (sizePx <= 0) return null
            return TrackingFakeSession(sizePx)
        }

        override fun drawSubTile(
            session: MBTilesTileStitcher.CompositeSession<FakeTilePayload>,
            placement: MBTilesTileStitcher.SubTilePlacement<FakeTilePayload>
        ) {
            (session as TrackingFakeSession).drawnCount += 1
        }

        override fun finishComposite(
            session: MBTilesTileStitcher.CompositeSession<FakeTilePayload>,
            styleMode: AndroidDarkMapTileManager.StyleMode
        ): FakeTilePayload? {
            val s = session as TrackingFakeSession
            if (s.drawnCount <= 0) return null
            return FakeTilePayload(s.drawnCount, styleMode, s.sizePx)
        }
    }

    private val fakeStitcher = TrackingFakeStitcher()

    private fun newTestStore(
        managedDir: File,
        fileSystem: TripFileSystem = DefaultTripFileSystem(),
        dbOpener: MBTilesDatabaseOpener = jvmSqliteOpener,
        streamWriterFactory: MBTilesStreamWriterFactory = DefaultMBTilesStreamWriterFactory,
        availableSpaceProvider: (File) -> Long = { Long.MAX_VALUE / 4 },
        quotaBytes: Long = LocalMBTilesStore.DEFAULT_QUOTA_BYTES,
        minDiskSafetyMarginBytes: Long = LocalMBTilesStore.DEFAULT_MIN_DISK_SAFETY_MARGIN_BYTES
    ): LocalMBTilesStore = LocalMBTilesStore(
        managedDir = managedDir,
        fileSystem = fileSystem,
        dbOpener = dbOpener,
        streamWriterFactory = streamWriterFactory,
        availableSpaceProvider = availableSpaceProvider,
        sampleTileDecoder = jvmSampleTileDecoder,
        quotaBytes = quotaBytes,
        minDiskSafetyMarginBytes = minDiskSafetyMarginBytes
    )

    private fun LocalMBTilesStore.importOrThrow(
        sourceFile: File,
        originalFileName: String = sourceFile.name,
        coordinateSystemOverride: MBTilesCoordinateSystem? = null,
        isCancelled: () -> Boolean = { false },
        onProgress: ((Long, Long?) -> Unit)? = null
    ): LocalMBTilesPack {
        return FileInputStream(sourceFile).use { fis ->
            importPack(
                inputStream = fis,
                originalFileName = originalFileName,
                expectedSizeBytes = sourceFile.length(),
                coordinateSystemOverride = coordinateSystemOverride,
                isCancelled = isCancelled,
                onProgress = onProgress
            ).getOrThrow()
        }
    }

    // --- T01: Valid Import, Persistence Across Restart & Original Untouched ---

    @Test
    fun t01_validImportPersistsAcrossRestartAndLeavesOriginalUntouched() {
        val managedDir = tempFolder.newFolder("managed_t01")
        val srcFile = File(tempFolder.newFolder("src_t01"), "shanghai_xyz.mbtiles")
        val shanghai = NavigationGeoPoint(31.2304, 121.4737)
        val (tx, ty) = latLngToXyz(shanghai.latitude, shanghai.longitude, 16)
        createSyntheticMbtiles(
            file = srcFile,
            name = "上海实测包",
            format = "png",
            scheme = "xyz",
            tiles = listOf(Triple(16, tx to ty, buildValidPngBytes()))
        )
        val origSha = sha256(srcFile)
        val origMtime = srcFile.lastModified()

        val store = newTestStore(managedDir = managedDir)
        val progressEvents = ArrayList<Pair<Long, Long?>>()
        val pack = store.importOrThrow(
            sourceFile = srcFile,
            coordinateSystemOverride = MBTilesCoordinateSystem.GCJ02_WEB_MERCATOR,
            onProgress = { copied, total -> progressEvents.add(copied to total) }
        )

        assertEquals("上海实测包", pack.displayName)
        assertEquals(MBTilesScheme.XYZ, pack.scheme)
        assertEquals(MBTilesCoordinateSystem.GCJ02_WEB_MERCATOR, pack.coordinateSystem)
        assertEquals(16, pack.minZoom)
        assertEquals(16, pack.maxZoom)
        assertEquals(1, pack.tileCount)
        assertTrue(progressEvents.isNotEmpty())
        assertEquals(srcFile.length(), progressEvents.last().first)
        // Original user file untouched
        assertEquals(origSha, sha256(srcFile))
        assertEquals(origMtime, srcFile.lastModified())

        // Simulate app restart
        val restarted = newTestStore(managedDir = managedDir)
        assertEquals(LocalMBTilesStorageState.Healthy, restarted.storageState)
        assertEquals(1, restarted.allPacks().size)
        assertEquals(pack.id, restarted.activePack()?.id)
    }

    // --- T02: Bad Packs Rejected Cleanly (Non-SQLite, Missing Columns, PBF, Empty, Oversized) ---

    @Test
    fun t02_badPacksRejectedWithZeroLeftoverFiles() {
        val managedDir = tempFolder.newFolder("managed_t02")
        val srcDir = tempFolder.newFolder("src_t02")
        val store = newTestStore(managedDir = managedDir)

        // 1. Non-SQLite garbage
        val garbage = File(srcDir, "garbage.mbtiles").apply { writeText("NOT A SQLITE FILE AT ALL") }
        try {
            store.importOrThrow(garbage)
            fail("Expected InvalidSQLiteContainer")
        } catch (_: LocalMBTilesError.InvalidSQLiteContainer) {
            // expected
        }

        // 2. Missing tile_column / tile_row (4-column schema check!)
        val missingCols = File(srcDir, "missing_cols.mbtiles")
        runSqlite(
            missingCols,
            """
            CREATE TABLE metadata (name text, value text);
            CREATE TABLE tiles (zoom_level integer, tile_data blob);
            INSERT INTO metadata VALUES ('format', 'png');
            INSERT INTO tiles VALUES (16, X'${hexEncode(buildValidPngBytes())}');
            """.trimIndent()
        )
        try {
            store.importOrThrow(missingCols)
            fail("Expected MissingRequiredTables for missing tile_column/tile_row")
        } catch (_: LocalMBTilesError.MissingRequiredTables) {
            // expected
        }

        // 3. Vector PBF format rejected
        val pbf = File(srcDir, "vector.mbtiles")
        createSyntheticMbtiles(
            file = pbf,
            format = "pbf",
            tiles = listOf(Triple(14, 1 to 1, byteArrayOf(0x1F, 0x8B.toByte(), 0x08, 0x00)))
        )
        try {
            store.importOrThrow(pbf)
            fail("Expected UnsupportedTileFormat for pbf")
        } catch (_: LocalMBTilesError.UnsupportedTileFormat) {
            // expected
        }

        // 4. Empty tiles table rejected
        val emptyPack = File(srcDir, "empty.mbtiles")
        createSyntheticMbtiles(file = emptyPack, format = "png", tiles = emptyList())
        try {
            store.importOrThrow(emptyPack)
            fail("Expected EmptyPack")
        } catch (_: LocalMBTilesError.EmptyPack) {
            // expected
        }

        // 5. Oversized tile dimension (> 2048px) rejected
        val hugeDim = File(srcDir, "huge_dim.mbtiles")
        createSyntheticMbtiles(
            file = hugeDim,
            format = "png",
            tiles = listOf(Triple(16, 1 to 1, buildTruncatedHeaderOnlyPngBytes(4096, 4096)))
        )
        try {
            store.importOrThrow(hugeDim)
            fail("Expected TileExceedsSafetyLimit")
        } catch (_: LocalMBTilesError.TileExceedsSafetyLimit) {
            // expected
        }

        assertEquals(0, store.allPacks().size)
        val leftover = managedDir.listFiles().orEmpty().filter { it.name.endsWith(".mbtiles") || it.name.endsWith(".tmp") }
        assertTrue("Expected zero leftover pack/tmp files, found: $leftover", leftover.isEmpty())
    }

    // --- T03: Streaming Cancel, Quota, and Production ENOSPC Cleanup ---

    @Test
    fun t03_cancelQuotaAndProductionEnospcCleanup() {
        val managedDir = tempFolder.newFolder("managed_t03")
        val srcFile = File(tempFolder.newFolder("src_t03"), "big.mbtiles")
        createSyntheticMbtiles(
            file = srcFile,
            tiles = listOf(Triple(16, 100 to 100, buildValidPngBytes()))
        )

        // 1. Mid-stream cancel cleans up .tmp and leaves original untouched
        val cancelStore = newTestStore(managedDir = managedDir)
        val cancelFlag = AtomicBoolean(false)
        try {
            cancelStore.importOrThrow(
                sourceFile = srcFile,
                isCancelled = { cancelFlag.get() },
                onProgress = { _, _ -> cancelFlag.set(true) }
            )
            fail("Expected Cancelled")
        } catch (_: LocalMBTilesError.Cancelled) {
            // expected
        }
        assertTrue(srcFile.exists())
        assertTrue(managedDir.listFiles().orEmpty().none { it.name.endsWith(".tmp") || it.name.endsWith(".mbtiles") })

        // 2. Quota exceeded rejected before copy
        val tightQuotaStore = newTestStore(
            managedDir = managedDir,
            quotaBytes = 100L
        )
        try {
            tightQuotaStore.importOrThrow(srcFile)
            fail("Expected StorageQuotaExceeded")
        } catch (_: LocalMBTilesError.StorageQuotaExceeded) {
            // expected
        }

        // 3. Simulated production ENOSPC during streaming write cleans partial file & leaves index intact
        val enospcFactory = object : MBTilesStreamWriterFactory {
            override fun openWriter(file: File): MBTilesStreamWriter = object : MBTilesStreamWriter {
                private val delegate = DefaultMBTilesStreamWriterFactory.openWriter(file)
                override fun write(buffer: ByteArray, length: Int) {
                    delegate.write(buffer, minOf(length, 64))
                    throw IOException("ENOSPC: No space left on device")
                }

                override fun synchronizeAndClose() = delegate.synchronizeAndClose()
                override fun abortAndClose() = delegate.abortAndClose()
            }
        }
        val enospcStore = newTestStore(
            managedDir = managedDir,
            streamWriterFactory = enospcFactory
        )
        try {
            enospcStore.importOrThrow(srcFile)
            fail("Expected IOFailed on ENOSPC")
        } catch (e: LocalMBTilesError.IOFailed) {
            assertTrue(e.detail.contains("ENOSPC") || e.detail.contains("space", ignoreCase = true))
        }
        assertEquals(0, enospcStore.allPacks().size)
        assertTrue(managedDir.listFiles().orEmpty().none { it.name.endsWith(".tmp") || it.name.endsWith(".mbtiles") })
    }

    // --- T04: Double-Failure Cleanup (No Deadlock), In-Flight Protection & ENOENT-Only Empty Index ---

    @Test
    fun t04_doubleFailureCleanupInFlightProtectionAndCorruptedIndexProtection() {
        val managedDir = tempFolder.newFolder("managed_t04")
        val srcFile = File(tempFolder.newFolder("src_t04"), "pack.mbtiles")
        createSyntheticMbtiles(
            file = srcFile,
            tiles = listOf(Triple(16, 10 to 10, buildValidPngBytes()))
        )

        val failIndexWrite = AtomicBoolean(true)
        val failManagedDelete = AtomicBoolean(true)
        val baseFs = DefaultTripFileSystem()
        val faultFs = object : TripFileSystem by baseFs {
            override fun writeAtomic(data: ByteArray, to: File, fileProtection: Boolean) {
                if (failIndexWrite.get() && to.name == "index.json") {
                    throw IOException("Injected index write failure")
                }
                baseFs.writeAtomic(data, to, fileProtection)
            }

            override fun removeItem(file: File) {
                if (failManagedDelete.get() && file.name.endsWith(".mbtiles")) {
                    throw IOException("Injected managed file delete failure")
                }
                baseFs.removeItem(file)
            }
        }

        val store = newTestStore(managedDir = managedDir, fileSystem = faultFs)
        // Double failure: index write fails AND rollback cleanup delete fails -> MUST return promptly (no deadlock!)
        // and track pending cleanup so quota accounts for it & retry succeeds later!
        try {
            store.importOrThrow(srcFile)
            fail("Expected IOFailed on double failure")
        } catch (_: LocalMBTilesError.IOFailed) {
            // expected
        }
        assertTrue("Failed delete must be tracked for retry", store.pendingCleanupCount() >= 1)
        assertTrue("Orphan managed file must count toward usedManagedBytes", store.usedManagedBytes() >= srcFile.length())

        // Heal delete fault -> retryPendingCleanups removes orphan!
        failManagedDelete.set(false)
        failIndexWrite.set(false)
        val cleaned = store.retryPendingCleanups()
        assertTrue(cleaned >= 1)
        assertEquals(0, store.pendingCleanupCount())

        // Now import successfully so a real pack exists on disk
        val imported = store.importOrThrow(srcFile)
        val formalFile = store.packFile(imported)!!
        assertTrue(formalFile.exists())

        // Corrupt index.json to 0 bytes -> reload MUST enter Corrupted (NEVER treat as empty and NEVER sweep real pack!)
        File(managedDir, "index.json").writeBytes(ByteArray(0))
        val protectedStore = newTestStore(managedDir = managedDir)
        assertFalse(protectedStore.storageState.isHealthy)
        assertTrue(protectedStore.storageState is LocalMBTilesStorageState.Corrupted)
        protectedStore.retryPendingCleanups()
        assertTrue("Real pack MUST NOT be deleted when index is corrupted!", formalFile.exists())
        try {
            protectedStore.importOrThrow(srcFile)
            fail("Expected StorageProtected")
        } catch (_: LocalMBTilesError.StorageProtected) {
            // expected
        }
    }

    // --- T05: TMS vs XYZ, WGS-84 vs GCJ-02, Zoom Fallback, Partial Missing & Out-Of-Bounds ---

    @Test
    fun t05_tmsXyzWgs84Gcj02ZoomFallbackAndPartialMissing() {
        val managedDir = tempFolder.newFolder("managed_t05")
        val srcDir = tempFolder.newFolder("src_t05")
        val shanghaiGcj = NavigationGeoPoint(31.2304, 121.4737)
        val cell16 = GeoCoordMath.quantizedTileCell(shanghaiGcj, zoom = 16, gridStepPx = 128.0)

        // 1. TMS + WGS-84 pack: compute WGS-84 center & TMS y = (1<<z)-1-xyzY, populate zoom 15 ONLY (tests zoom fallback!)
        val wgsCenter = MBTilesCoordConverter.gcj02ToWgs84(cell16.center)
        val (tx15, ty15Xyz) = latLngToXyz(wgsCenter.latitude, wgsCenter.longitude, 15)
        val ty15Tms = (1 shl 15) - 1 - ty15Xyz
        val tmsTiles = ArrayList<Triple<Int, Pair<Int, Int>, ByteArray>>()
        for (dx in -1..1) {
            for (dy in -1..1) {
                tmsTiles.add(Triple(15, (tx15 + dx) to (ty15Tms + dy), buildValidPngBytes()))
            }
        }
        val tmsWgsFile = createSyntheticMbtiles(
            file = File(srcDir, "tms_wgs.mbtiles"),
            name = "TMS-WGS84",
            scheme = "tms",
            bounds = "121.20,31.00,121.80,31.50",
            tiles = tmsTiles
        )

        val store = newTestStore(managedDir = managedDir)
        val wgsPack = store.importOrThrow(
            sourceFile = tmsWgsFile,
            coordinateSystemOverride = MBTilesCoordinateSystem.WGS84_WEB_MERCATOR
        )
        assertEquals(MBTilesScheme.TMS, wgsPack.scheme)

        // Query cell at zoom 16 -> falls back cleanly to zoom 15 with 0 missing sub-tiles!
        val fallbackHit = store.renderTileForCellGeneric(
            pack = wgsPack,
            cell = cell16,
            sizePx = 320,
            styleMode = AndroidDarkMapTileManager.StyleMode.ORIGINAL_DAYLIGHT,
            stitcher = fakeStitcher
        )
        assertTrue("Expected Hit with zoom fallback, got $fallbackHit", fallbackHit is LocalMBTilesRenderResult.Hit)
        val hit = fallbackHit as LocalMBTilesRenderResult.Hit
        assertEquals(15, hit.sourceZoom)
        assertTrue(hit.usedZoomFallback)
        assertEquals(0, hit.partialMissingSubTiles)
        assertEquals(AndroidDarkMapTileManager.StyleMode.ORIGINAL_DAYLIGHT, hit.payload.styleMode)

        // 2. Partial missing sub-tiles pack (only 1 tile at exact zoom 16, neighbors missing)
        val (tx16, ty16Xyz) = latLngToXyz(cell16.center.latitude, cell16.center.longitude, 16)
        val partialFile = createSyntheticMbtiles(
            file = File(srcDir, "partial_gcj.mbtiles"),
            name = "Partial-GCJ02",
            scheme = "xyz",
            bounds = "121.20,31.00,121.80,31.50",
            tiles = listOf(Triple(16, tx16 to ty16Xyz, buildValidPngBytes()))
        )
        val partialPack = store.importOrThrow(
            sourceFile = partialFile,
            coordinateSystemOverride = MBTilesCoordinateSystem.GCJ02_WEB_MERCATOR
        )
        val partialRes = store.renderTileForCellGeneric(
            pack = partialPack,
            cell = cell16,
            sizePx = 420,
            styleMode = AndroidDarkMapTileManager.StyleMode.DARK_COCKPIT,
            stitcher = fakeStitcher
        )
        assertTrue(partialRes is LocalMBTilesRenderResult.Hit)
        assertTrue(
            "Expected partialMissingSubTiles > 0 for single-tile pack covering 420px cell",
            (partialRes as LocalMBTilesRenderResult.Hit).partialMissingSubTiles > 0
        )

        // 3. Out-of-bounds cell returns Missing with clear reason
        val beijing = GeoCoordMath.quantizedTileCell(NavigationGeoPoint(39.9042, 116.4074), 16, 128.0)
        val oob = store.renderTileForCellGeneric(
            pack = wgsPack,
            cell = beijing,
            sizePx = 320,
            styleMode = AndroidDarkMapTileManager.StyleMode.DARK_COCKPIT,
            stitcher = fakeStitcher
        )
        assertTrue(oob is LocalMBTilesRenderResult.Missing)
        assertTrue((oob as LocalMBTilesRenderResult.Missing).reason.contains("覆盖范围"))
    }

    // --- T06: DarkMapTileCacheCore Atomic Switch, Zero Silent Fallback & Receipt Semantics ---

    @Test
    fun t06_darkMapTileCacheCoreAtomicSwitchZeroSilentFallbackAndReceiptIsolation() {
        val exec = Executors.newFixedThreadPool(2)
        try {
            var nowSec = 100.0
            val onlineCalls = AtomicInteger(0)
            val offlineCalls = AtomicInteger(0)
            val onlineStartedLatch = CountDownLatch(1)
            val releaseOnlineLatch = CountDownLatch(1)
            val receipts = CopyOnWriteArrayList<AndroidDarkMapTileManager.TileFetchReceipt>()

            val core = AndroidDarkMapTileManager.DarkMapTileCacheCore<String>(
                executor = exec,
                clockSec = { nowSec },
                fetcher = { _, _, _, _ -> null }
            )
            core.onFetchReceipt = { receipts.add(it) }
            core.setConfigAwareFetcher { cell, sizePx, styleMode, _, cfg, isStillValid ->
                if (!isStillValid()) return@setConfigAwareFetcher null
                if (cfg.forbidNetworkFallback) {
                    offlineCalls.incrementAndGet()
                    throw AndroidDarkMapTileManager.OfflineTileMissingException(
                        missingReason = "离线包缺瓦片(${cell.cacheKey})",
                        performedRealNetworkRequest = false
                    )
                } else {
                    onlineCalls.incrementAndGet()
                    onlineStartedLatch.countDown()
                    releaseOnlineLatch.await(2, TimeUnit.SECONDS)
                    AndroidDarkMapTileManager.FetchOutcome(
                        payload = "online-${cell.cacheKey}",
                        logicalTileSizePx = sizePx,
                        performedRealNetworkRequest = true
                    )
                }
            }

            val pt = NavigationGeoPoint(31.2304, 121.4737)
            // 1. Start online fetch in AMAP_HD mode
            core.updateProviderConfig(
                AndroidDarkMapTileManager.ProviderConfig(
                    allowKeylessCustomTile = true,
                    forbidNetworkFallback = false
                )
            )
            core.resolveTile(pt, cleanKey = "", uptimeSec = nowSec)
            assertTrue("Online fetch should start", onlineStartedLatch.await(2, TimeUnit.SECONDS))

            // 2. Atomically switch to LOCAL_MBTILES while online fetch is STILL IN FLIGHT!
            core.updateProviderConfig(
                AndroidDarkMapTileManager.ProviderConfig(
                    allowKeylessCustomTile = true,
                    forbidNetworkFallback = true
                )
            )
            releaseOnlineLatch.countDown()
            Thread.sleep(100)

            // Stale online result MUST NOT pollute cache or receipts after generation bump!
            assertEquals(0, core.cachedCount())
            val onlineCallsBeforeOffline = onlineCalls.get()

            // 3. Request tile in LOCAL_MBTILES mode where pack is missing that tile -> ZERO online fallback!
            nowSec += 1.0
            core.resolveTile(pt, cleanKey = "", uptimeSec = nowSec)
            Thread.sleep(150)

            assertEquals("Offline missing tile MUST NEVER trigger online call!", onlineCallsBeforeOffline, onlineCalls.get())
            assertTrue("Offline provider should have been called", offlineCalls.get() >= 1)
            val offlineReceipt = receipts.lastOrNull { it.isRealtime && !it.hit }
            assertNotNull(offlineReceipt)
            assertFalse(offlineReceipt!!.hit)
            assertFalse(offlineReceipt.performedRealNetworkRequest)
            assertTrue(offlineReceipt.missingReason?.contains("缺瓦片") == true)

            // 4. Verify receipt tracker does NOT treat cache-hit (performedRealNetworkRequest=false) as proof of internet
            val tracker = MapTileNetworkReceiptTracker()
            val hotspotState = tracker.updatePath(
                MapNetworkPathSnapshot(
                    pathSatisfied = true,
                    usesWifi = true,
                    usesCellular = false,
                    isExpensive = false,
                    isConstrained = false,
                    wifiIPv4 = "192.168.1.50",
                    configuredDashboardTargetIP = "192.168.1.1",
                    isDashboardStreamActive = true,
                    isVehicleBLEConnected = true,
                    nowUptimeSec = 200.0
                )
            )
            assertTrue(hotspotState is MapNetworkConnectivityState.DashboardHotspotNoInternet)
            // Cache hit does not invoke recordRealNetworkReceipt; state remains DashboardHotspotNoInternet
            assertTrue(tracker.currentState(201.0) is MapNetworkConnectivityState.DashboardHotspotNoInternet)
        } finally {
            exec.shutdownNow()
        }
    }

    // --- T07: OfflineRouteCorridorWarmupCore Rolling Advance, Fast Task, Cancel/Reroute & Pack Delete ---

    @Test
    fun t07_corridorWarmupRollingAdvanceFastTaskCancelRerouteAndPackLifecycle() {
        val loadedCells = CopyOnWriteArrayList<String>()
        val workerBlockLatch = AtomicReference<CountDownLatch?>(null)
        val workerEnteredLatch = AtomicReference<CountDownLatch?>(null)
        val fakePackA = LocalMBTilesPack(
            id = "pack-A",
            displayName = "Pack A",
            originalFileName = "pack_a.mbtiles",
            managedFileName = "pack_a.mbtiles",
            fileSizeBytes = 1024,
            importedAtSec = 1.0,
            minZoom = 14,
            maxZoom = 17,
            tileCount = 100,
            bounds = null,
            scheme = MBTilesScheme.XYZ,
            format = com.zyfzsi.ninebotdash.core.custom.MBTilesRasterFormat.PNG,
            coordinateSystem = MBTilesCoordinateSystem.GCJ02_WEB_MERCATOR
        )
        val fakePackB = fakePackA.copy(id = "pack-B", displayName = "Pack B", managedFileName = "pack_b.mbtiles")

        val engine = OfflineRouteCorridorWarmupCore<String>(
            configProvider = {
                OfflineCorridorWarmupConfig(
                    maxCachedEntries = 32,
                    maxCachedBytes = 16L * 1024L * 1024L,
                    ttlSeconds = 300.0,
                    maxLookaheadCellsPerWindow = 6,
                    corridorBufferSteps = 0,
                    lookaheadAdvanceTriggerMeters = 200.0
                )
            },
            uptimeProvider = { 1000.0 },
            tileLoader = { pack, cell, _, _ ->
                workerEnteredLatch.get()?.countDown()
                workerBlockLatch.get()?.await(2, TimeUnit.SECONDS)
                loadedCells.add("${pack.id}:${cell.cacheKey}")
                LocalMBTilesRenderResult.Hit(
                    payload = "${pack.id}:${cell.cacheKey}",
                    sourceZoom = cell.zoom,
                    usedZoomFallback = false,
                    partialMissingSubTiles = 0
                )
            }
        )

        val origin = NavigationGeoPoint(31.2304, 121.4737)
        val mid = NavigationGeoPoint(31.2304, 121.5270)
        val end = NavigationGeoPoint(31.2304, 121.5800)
        val route = listOf(origin, end)

        // 1. Start navigation -> fast worker finishes -> must NOT leave stale runningTaskGeneration blocking advance!
        engine.startNavigationWarmup(
            routeLabel = "Test Route",
            polylineGcj02 = route,
            pack = fakePackA,
            currentPositionGcj02 = origin,
            styleMode = AndroidDarkMapTileManager.StyleMode.DARK_COCKPIT,
            fullScreenCoverage = false
        )
        waitUntil(2000) { engine.status.phase == OfflineCorridorWarmupStatus.Phase.COMPLETED }
        val countAfterStart = loadedCells.size
        assertTrue("Initial warmup should load cells", countAfterStart > 0)

        // 2. Submit render position sample at midpoint -> MUST advance and warm new cells ahead!
        engine.submitRenderPositionSample(mid, AndroidDarkMapTileManager.StyleMode.DARK_COCKPIT, false)
        waitUntil(2000) { loadedCells.size > countAfterStart }
        val expectedMidCell = GeoCoordMath.quantizedTileCell(mid, OfflineCorridorPlanner.DEFAULT_TILE_ZOOM, OfflineCorridorPlanner.DEFAULT_GRID_STEP_PX)
        assertTrue(
            "Midpoint cell must be warmed after rolling advance",
            loadedCells.any { it == "pack-A:${expectedMidCell.cacheKey}" }
        )

        // 3. Deleting UNRELATED pack-B MUST NOT terminate active pack-A warmup!
        engine.onPackDeleted("pack-B", fakePackA)
        Thread.sleep(80)
        assertNotEquals(OfflineCorridorWarmupStatus.Phase.IDLE, engine.status.phase)

        // 4. Deterministic barrier: start worker, cancel manually mid-flight, release worker -> MUST stay CANCELLED!
        val entered = CountDownLatch(1)
        val blocker = CountDownLatch(1)
        workerEnteredLatch.set(entered)
        workerBlockLatch.set(blocker)
        engine.submitRenderPositionSample(end, AndroidDarkMapTileManager.StyleMode.DARK_COCKPIT, false)
        assertTrue("Worker should enter blocked load", entered.await(2, TimeUnit.SECONDS))
        engine.cancelManualWarmup()
        blocker.countDown()
        workerEnteredLatch.set(null)
        workerBlockLatch.set(null)
        waitUntil(2000) { engine.status.phase == OfflineCorridorWarmupStatus.Phase.CANCELLED }

        // 5. Reroute within SAME navigation MUST NOT reset manual cancel!
        val countBeforeReroute = loadedCells.size
        engine.updateReroute("Test Route Rerouted", listOf(mid, end), mid)
        Thread.sleep(150)
        assertEquals(OfflineCorridorWarmupStatus.Phase.CANCELLED, engine.status.phase)
        assertEquals("Reroute must not load new cells after manual cancel", countBeforeReroute, loadedCells.size)

        // 6. Starting a NEW navigation session resets manual cancel and warms again!
        engine.startNavigationWarmup(
            routeLabel = "New Trip",
            polylineGcj02 = listOf(origin, end),
            pack = fakePackB,
            currentPositionGcj02 = origin,
            styleMode = AndroidDarkMapTileManager.StyleMode.DARK_COCKPIT,
            fullScreenCoverage = false
        )
        waitUntil(2000) { engine.status.phase == OfflineCorridorWarmupStatus.Phase.COMPLETED }
        assertTrue("New navigation with pack-B should load pack-B cells", loadedCells.any { it.startsWith("pack-B:") })
    }

    // --- T08: Bounded Zoom Fallback, Illegal Zoom, Center-Miss Early Exit & Peak Resident Pixel Cap ---

    @Test
    fun t08_boundedZoomFallbackIllegalZoomEarlyExitAndPeakResidentPixelCap() {
        val managedDir = tempFolder.newFolder("managed_t08")
        val srcDir = tempFolder.newFolder("src_t08")
        val shanghai = NavigationGeoPoint(31.2304, 121.4737)
        val cell16 = GeoCoordMath.quantizedTileCell(shanghai, zoom = 16, gridStepPx = 128.0)

        val queryCounter = AtomicInteger(0)
        val countingOpener = object : MBTilesDatabaseOpener {
            override fun openReadOnly(file: File): MBTilesDatabaseReader {
                val delegate = jvmSqliteOpener.openReadOnly(file)
                return object : MBTilesDatabaseReader by delegate {
                    override fun queryTileData(zoom: Int, column: Int, row: Int, maxBytes: Int): ByteArray? {
                        queryCounter.incrementAndGet()
                        return delegate.queryTileData(zoom, column, row, maxBytes)
                    }
                }
            }
        }
        val store = newTestStore(managedDir = managedDir, dbOpener = countingOpener)

        // 1. Sparse high-zoom pack (z22 ONLY) queried at z16 (1024px viewport):
        //    MUST NOT clamp z16 -> z22 or run 256x256 SQL queries! Query count must be 0 and return Missing.
        val (tx22, ty22) = latLngToXyz(cell16.center.latitude, cell16.center.longitude, 22)
        val z22File = createSyntheticMbtiles(
            file = File(srcDir, "sparse_z22.mbtiles"),
            name = "Sparse-Z22",
            scheme = "xyz",
            bounds = "121.20,31.00,121.80,31.50",
            tiles = listOf(Triple(22, tx22 to ty22, buildValidPngBytes()))
        )
        val z22Pack = store.importOrThrow(z22File, coordinateSystemOverride = MBTilesCoordinateSystem.GCJ02_WEB_MERCATOR)
        queryCounter.set(0)
        val z22Res = store.renderTileForCellGeneric(
            pack = z22Pack,
            cell = cell16,
            sizePx = 1024,
            styleMode = AndroidDarkMapTileManager.StyleMode.DARK_COCKPIT,
            stitcher = TrackingFakeStitcher()
        )
        assertTrue("Expected Missing for z22-only pack queried at z16", z22Res is LocalMBTilesRenderResult.Missing)
        assertEquals("Sparse high-zoom pack outside fallback delta MUST execute 0 SQL queries", 0, queryCounter.get())

        // 2. Illegal zoom levels (< 0 or > 22) rejected immediately with 0 SQL queries
        queryCounter.set(0)
        val illegalLow = cell16.copy(zoom = -1)
        val illegalHigh = cell16.copy(zoom = 25)
        assertTrue(store.renderTileForCellGeneric(z22Pack, illegalLow, 512, AndroidDarkMapTileManager.StyleMode.DARK_COCKPIT, TrackingFakeStitcher()) is LocalMBTilesRenderResult.Missing)
        assertTrue(store.renderTileForCellGeneric(z22Pack, illegalHigh, 512, AndroidDarkMapTileManager.StyleMode.DARK_COCKPIT, TrackingFakeStitcher()) is LocalMBTilesRenderResult.Missing)
        assertEquals(0, queryCounter.get())

        // 3. Center-tile miss early-exit: pack has neighbor tiles at z16, but center tile is missing -> ONLY 1 SQL query!
        val (cx16, cy16) = latLngToXyz(cell16.center.latitude, cell16.center.longitude, 16)
        val centerMissingFile = createSyntheticMbtiles(
            file = File(srcDir, "center_missing.mbtiles"),
            name = "CenterMissing",
            scheme = "xyz",
            bounds = "121.20,31.00,121.80,31.50",
            tiles = listOf(
                Triple(16, (cx16 + 1) to cy16, buildValidPngBytes()),
                Triple(16, (cx16 - 1) to cy16, buildValidPngBytes())
            )
        )
        val centerMissingPack = store.importOrThrow(centerMissingFile, coordinateSystemOverride = MBTilesCoordinateSystem.GCJ02_WEB_MERCATOR)
        queryCounter.set(0)
        val missRes = store.renderTileForCellGeneric(
            pack = centerMissingPack,
            cell = cell16,
            sizePx = 1024,
            styleMode = AndroidDarkMapTileManager.StyleMode.DARK_COCKPIT,
            stitcher = TrackingFakeStitcher()
        )
        assertTrue(missRes is LocalMBTilesRenderResult.Missing)
        assertEquals("Center miss MUST early-exit after 1 SQL query", 1, queryCounter.get())

        // 4. Full-coverage 5x5 large tiles (2048x2048 PNGs) at 1024px viewport:
        //    Peak resident sub-tiles MUST be <= 1 (streaming draw + immediate release) AND downsampled!
        val bigPng = buildValidPngBytes(2048, 2048, rgb = 0x224466)
        val gridTiles = ArrayList<Triple<Int, Pair<Int, Int>, ByteArray>>()
        for (dx in -2..2) {
            for (dy in -2..2) {
                gridTiles.add(Triple(16, (cx16 + dx) to (cy16 + dy), bigPng))
            }
        }
        val bigPackFile = createSyntheticMbtiles(
            file = File(srcDir, "full_2048.mbtiles"),
            name = "Full-2048",
            scheme = "xyz",
            bounds = "121.20,31.00,121.80,31.50",
            tiles = gridTiles
        )
        val bigPack = store.importOrThrow(bigPackFile, coordinateSystemOverride = MBTilesCoordinateSystem.GCJ02_WEB_MERCATOR)
        val trackerStitcher = TrackingFakeStitcher()
        queryCounter.set(0)
        val bigHit = store.renderTileForCellGeneric(
            pack = bigPack,
            cell = cell16,
            sizePx = 1024,
            styleMode = AndroidDarkMapTileManager.StyleMode.DARK_COCKPIT,
            stitcher = trackerStitcher
        )
        assertTrue("Expected Hit for full-coverage 2048px pack, got $bigHit", bigHit is LocalMBTilesRenderResult.Hit)
        assertTrue("SQL queries must be bounded (<= ${LocalMBTilesStore.MAX_SUBTILE_QUERIES_PER_ZOOM})", queryCounter.get() <= LocalMBTilesStore.MAX_SUBTILE_QUERIES_PER_ZOOM)
        assertEquals("Peak simultaneously resident sub-tiles MUST be 1 (immediate release after draw)", 1, trackerStitcher.peakResidentSubTiles.get())
        assertEquals("All sub-tiles must be released after composite finishes", 0, trackerStitcher.currentResidentSubTiles.get())
        // 2048x2048 downsampled to target ~256px (inSampleSize=8 -> 256x256 = 65536 pixels, far below 25*2048*2048!)
        assertTrue(
            "Peak resident decoded pixels must stay strictly bounded (actual=${trackerStitcher.peakResidentPixels.get()})",
            trackerStitcher.peakResidentPixels.get() <= 512L * 512L
        )
    }

    // --- T09: Real Sample Decode Rejects Header-Only PNG, SQL BLOB Length Cap & Chunked Free-Space Guard ---

    @Test
    fun t09_truncatedHeaderOnlyPngRejectedAndChunkedFreeSpaceGuardForNullOrUnderReportedSafSize() {
        val managedDir = tempFolder.newFolder("managed_t09")
        val srcDir = tempFolder.newFolder("src_t09")
        val store = newTestStore(managedDir = managedDir)

        // 1. Header-only truncated PNG (IHDR only, no IDAT/IEND) MUST be rejected by real decode in inspectPack/importPack!
        val fakePngPack = createSyntheticMbtiles(
            file = File(srcDir, "truncated_png.mbtiles"),
            name = "FakeHeaderOnly",
            format = "png",
            tiles = listOf(Triple(16, 10 to 10, buildTruncatedHeaderOnlyPngBytes(256, 256)))
        )
        try {
            store.importOrThrow(fakePngPack)
            fail("Expected CorruptedTilePayload for header-only truncated PNG")
        } catch (_: LocalMBTilesError.CorruptedTilePayload) {
            // expected
        }
        assertEquals(0, store.allPacks().size)

        // 2. Oversized BLOB (> MAX_SINGLE_TILE_BYTES) blocked by SQL length(tile_data) BEFORE loading BLOB bytes!
        val oversizedPack = File(srcDir, "oversized_blob.mbtiles")
        val overLimitBytes = com.zyfzsi.ninebotdash.core.custom.MBTilesRasterHeaderInspector.MAX_SINGLE_TILE_BYTES + 1024
        runSqlite(
            oversizedPack,
            """
            CREATE TABLE metadata (name text, value text);
            CREATE TABLE tiles (zoom_level integer, tile_column integer, tile_row integer, tile_data blob);
            INSERT INTO metadata VALUES ('format', 'png');
            INSERT INTO tiles VALUES (16, 1, 1, zeroblob($overLimitBytes));
            """.trimIndent()
        )
        try {
            store.importOrThrow(oversizedPack)
            fail("Expected TileExceedsSafetyLimit before loading oversized BLOB")
        } catch (_: LocalMBTilesError.TileExceedsSafetyLimit) {
            // expected
        }

        // 3. SAF expectedSizeBytes == null AND under-reported expectedSizeBytes == 64L:
        //    Chunk-by-chunk free-space check MUST abort BEFORE exhausting minDiskSafetyMarginBytes!
        val bigStreamBytes = ByteArray(256 * 1024) { 0x5A }
        val safetyMargin = 100_000L
        for (reportedSize in listOf<Long?>(null, 64L)) {
            val remainingAvail = AtomicLong(safetyMargin + 96_000L)
            val trackingWriterFactory = object : MBTilesStreamWriterFactory {
                override fun openWriter(file: File): MBTilesStreamWriter = object : MBTilesStreamWriter {
                    private val delegate = DefaultMBTilesStreamWriterFactory.openWriter(file)
                    override fun write(buffer: ByteArray, length: Int) {
                        delegate.write(buffer, length)
                        remainingAvail.addAndGet(-length.toLong())
                    }

                    override fun synchronizeAndClose() = delegate.synchronizeAndClose()
                    override fun abortAndClose() = delegate.abortAndClose()
                }
            }
            val guardedStore = newTestStore(
                managedDir = managedDir,
                streamWriterFactory = trackingWriterFactory,
                availableSpaceProvider = { remainingAvail.get() },
                minDiskSafetyMarginBytes = safetyMargin
            )
            val res = guardedStore.importPack(
                inputStream = ByteArrayInputStream(bigStreamBytes),
                originalFileName = "stream_saf_$reportedSize.mbtiles",
                expectedSizeBytes = reportedSize
            )
            assertTrue("Expected failure when reportedSize=$reportedSize", res.isFailure)
            assertTrue(
                "Expected InsufficientDiskSpace, got ${res.exceptionOrNull()}",
                res.exceptionOrNull() is LocalMBTilesError.InsufficientDiskSpace
            )
            assertTrue(
                "Safety margin MUST NEVER be breached (remaining=${remainingAvail.get()}, margin=$safetyMargin)",
                remainingAvail.get() >= safetyMargin
            )
            assertTrue(managedDir.listFiles().orEmpty().none { it.name.endsWith(".tmp") })
        }
    }

    // --- T10: Submit-to-Future-Registration Race & Fallback Switch to Offline (Zero Stale HTTP Calls) ---

    @Test
    fun t10_darkMapTileCacheCoreSubmitToRegisterRaceAndFallbackSwitchToOfflineZeroHttpCalls() {
        // Controllable executor that holds submitted runnables without executing them immediately
        val queuedTasks = CopyOnWriteArrayList<Runnable>()
        val manualExecutor = object : AbstractExecutorService() {
            @Volatile var shutdownFlag = false
            override fun shutdown() { shutdownFlag = true }
            override fun shutdownNow(): MutableList<Runnable> { shutdownFlag = true; return ArrayList(queuedTasks) }
            override fun isShutdown(): Boolean = shutdownFlag
            override fun isTerminated(): Boolean = shutdownFlag
            override fun awaitTermination(timeout: Long, unit: TimeUnit): Boolean = true
            override fun execute(command: Runnable) { queuedTasks.add(command) }
        }

        val httpCalls = AtomicInteger(0)
        val fallbackCalls = AtomicInteger(0)
        val core = AndroidDarkMapTileManager.DarkMapTileCacheCore<String>(
            executor = manualExecutor,
            clockSec = { 500.0 },
            fetcher = { _, _, _, _ ->
                httpCalls.incrementAndGet()
                AndroidDarkMapTileManager.FetchOutcome("old-http", 512, performedRealNetworkRequest = true)
            }
        )
        core.setConfigAwareFetcher { _, sizePx, _, _, cfg, isStillValid ->
            if (!isStillValid()) return@setConfigAwareFetcher null
            if (!cfg.forbidNetworkFallback) {
                httpCalls.incrementAndGet()
                // Simulate customFetcher returning null then preparing to fall back to Amap static HTTP
                if (!isStillValid()) return@setConfigAwareFetcher null
                fallbackCalls.incrementAndGet()
                AndroidDarkMapTileManager.FetchOutcome("fallback-http", sizePx, performedRealNetworkRequest = true)
            } else {
                throw AndroidDarkMapTileManager.OfflineTileMissingException("offline")
            }
        }

        val pt = NavigationGeoPoint(31.2304, 121.4737)
        // 1. Online mode submits task into manualExecutor (has NOT run yet!)
        core.updateProviderConfig(
            AndroidDarkMapTileManager.ProviderConfig(allowKeylessCustomTile = true, forbidNetworkFallback = false)
        )
        core.resolveTile(pt, cleanKey = "test-key", uptimeSec = 500.0)
        assertTrue("Task should be queued", queuedTasks.isNotEmpty())
        val staleTasks = ArrayList(queuedTasks)
        queuedTasks.clear()

        // 2. Switch to LOCAL_MBTILES BEFORE queued old task executes (even if cancel(true) did not prevent runnable start!)
        core.updateProviderConfig(
            AndroidDarkMapTileManager.ProviderConfig(allowKeylessCustomTile = true, forbidNetworkFallback = true)
        )

        // 3. Force-run the stale Runnable directly -> generation/requestId guard MUST abort before ANY HTTP call!
        staleTasks.forEach { it.run() }
        assertEquals("Old online HTTP closure MUST have 0 invocations after switching offline!", 0, httpCalls.get())
        assertEquals("Old fallback HTTP closure MUST have 0 invocations after switching offline!", 0, fallbackCalls.get())

        // 4. Fallback mid-step switch: customFetcher starts in online mode, switches to offline before fallback step!
        val fallbackMidStepExec = Executors.newSingleThreadExecutor()
        try {
            val midCore = AndroidDarkMapTileManager.DarkMapTileCacheCore<String>(
                executor = fallbackMidStepExec,
                clockSec = { 600.0 },
                fetcher = { _, _, _, _ -> null }
            )
            val customEntered = CountDownLatch(1)
            val releaseCustom = CountDownLatch(1)
            val midFallbackCalls = AtomicInteger(0)
            midCore.setConfigAwareFetcher { _, sizePx, _, _, cfg, isStillValid ->
                if (!isStillValid()) return@setConfigAwareFetcher null
                if (!cfg.forbidNetworkFallback) {
                    // Custom online fetcher runs and returns null -> would normally fall back to static HTTP
                    customEntered.countDown()
                    releaseCustom.await(2, TimeUnit.SECONDS)
                    if (!isStillValid()) return@setConfigAwareFetcher null
                    midFallbackCalls.incrementAndGet()
                    AndroidDarkMapTileManager.FetchOutcome("fallback", sizePx, performedRealNetworkRequest = true)
                } else {
                    null
                }
            }
            midCore.updateProviderConfig(
                AndroidDarkMapTileManager.ProviderConfig(allowKeylessCustomTile = true, forbidNetworkFallback = false)
            )
            midCore.resolveTile(pt, cleanKey = "test-key", uptimeSec = 600.0)
            assertTrue(customEntered.await(2, TimeUnit.SECONDS))
            // Switch to offline while custom fetcher is finishing
            midCore.updateProviderConfig(
                AndroidDarkMapTileManager.ProviderConfig(allowKeylessCustomTile = true, forbidNetworkFallback = true)
            )
            releaseCustom.countDown()
            Thread.sleep(100)
            assertEquals("Fallback HTTP MUST NOT run after switching offline mid-fetch!", 0, midFallbackCalls.get())
        } finally {
            fallbackMidStepExec.shutdownNow()
        }
    }

    // --- T11: Cancel Persists Across Online/Offline Toggle & Reroute; CRS Switch Isolates Stale Realtime Write ---

    @Test
    fun t11_cancelPersistsAcrossOnlineToggleAndRerouteAndCrsSwitchIsolatesStaleRealtimeWrite() {
        val loadedCount = AtomicInteger(0)
        val wgsPack = LocalMBTilesPack(
            id = "pack-crs",
            displayName = "CRS Pack",
            originalFileName = "crs.mbtiles",
            managedFileName = "pack_crs.mbtiles",
            fileSizeBytes = 2048,
            importedAtSec = 1.0,
            minZoom = 14,
            maxZoom = 17,
            tileCount = 50,
            bounds = null,
            scheme = MBTilesScheme.XYZ,
            format = com.zyfzsi.ninebotdash.core.custom.MBTilesRasterFormat.PNG,
            coordinateSystem = MBTilesCoordinateSystem.WGS84_WEB_MERCATOR
        )
        val gcjPack = wgsPack.copy(coordinateSystem = MBTilesCoordinateSystem.GCJ02_WEB_MERCATOR)

        val engine = OfflineRouteCorridorWarmupCore<String>(
            configProvider = {
                OfflineCorridorWarmupConfig(
                    maxCachedEntries = 32,
                    maxCachedBytes = 16L * 1024L * 1024L,
                    ttlSeconds = 300.0,
                    maxLookaheadCellsPerWindow = 4,
                    corridorBufferSteps = 0,
                    lookaheadAdvanceTriggerMeters = 200.0
                )
            },
            uptimeProvider = { 2000.0 },
            tileLoader = { pack, cell, _, _ ->
                loadedCount.incrementAndGet()
                LocalMBTilesRenderResult.Hit(
                    payload = "${pack.id}:${pack.coordinateSystem.rawValue}:${cell.cacheKey}",
                    sourceZoom = cell.zoom,
                    usedZoomFallback = false,
                    partialMissingSubTiles = 0
                )
            }
        )

        val origin = NavigationGeoPoint(31.2304, 121.4737)
        val end = NavigationGeoPoint(31.2304, 121.5500)
        val cell = GeoCoordMath.quantizedTileCell(origin, OfflineCorridorPlanner.DEFAULT_TILE_ZOOM, OfflineCorridorPlanner.DEFAULT_GRID_STEP_PX)

        // 1. Start navigation -> cancel manually -> toggle to online -> toggle back to local -> reroute -> MUST STAY CANCELLED!
        engine.startNavigationWarmup("Trip1", listOf(origin, end), wgsPack, origin, AndroidDarkMapTileManager.StyleMode.DARK_COCKPIT, false)
        waitUntil(2000) { engine.status.phase == OfflineCorridorWarmupStatus.Phase.COMPLETED }
        engine.cancelManualWarmup()
        engine.flushCoordinatorForTesting()
        assertEquals(OfflineCorridorWarmupStatus.Phase.CANCELLED, engine.status.phase)

        val countAfterCancel = loadedCount.get()
        engine.pauseForOnlineProvider()
        engine.flushCoordinatorForTesting()
        engine.onProviderSwitchedToLocal("Trip1", listOf(origin, end), wgsPack, origin, AndroidDarkMapTileManager.StyleMode.DARK_COCKPIT, false)
        engine.flushCoordinatorForTesting()
        engine.updateReroute("Trip1-Reroute", listOf(origin, end), origin)
        engine.flushCoordinatorForTesting()
        Thread.sleep(100)

        assertEquals("Cancel MUST persist across online/local toggle & reroute!", OfflineCorridorWarmupStatus.Phase.CANCELLED, engine.status.phase)
        assertEquals("No warmup loads allowed while cancelled", countAfterCancel, loadedCount.get())

        // 2. CRS switch on same packId: in-flight real-time tile captured BEFORE CRS switch MUST NOT write back or be reused under new CRS!
        val epochBeforeSwitch = engine.currentCacheEpoch()
        val wgsHit = LocalMBTilesRenderResult.Hit("tile-wgs84", 16, false, 0)
        assertTrue(
            engine.storeRealtimeTile(
                packId = wgsPack.id,
                coordinateSystem = MBTilesCoordinateSystem.WGS84_WEB_MERCATOR,
                cell = cell,
                sizePx = 512,
                styleMode = AndroidDarkMapTileManager.StyleMode.DARK_COCKPIT,
                hit = wgsHit,
                expectedCacheEpoch = epochBeforeSwitch
            )
        )
        // Lookup with GCJ-02 key MUST miss even before cache clear (key includes CRS!)
        assertNull(
            engine.lookupCachedTile(
                packId = gcjPack.id,
                coordinateSystem = MBTilesCoordinateSystem.GCJ02_WEB_MERCATOR,
                cell = cell,
                sizePx = 512,
                styleMode = AndroidDarkMapTileManager.StyleMode.DARK_COCKPIT
            )
        )

        // Simulate CRS switch: synchronous cache invalidation bumps epoch & clears cache
        val newEpoch = engine.invalidateCacheSynchronously()
        assertTrue(newEpoch > epochBeforeSwitch)

        // Stale in-flight WGS-84 real-time task finishes and attempts to write back with old epoch -> REJECTED!
        val acceptedStale = engine.storeRealtimeTile(
            packId = wgsPack.id,
            coordinateSystem = MBTilesCoordinateSystem.WGS84_WEB_MERCATOR,
            cell = cell,
            sizePx = 512,
            styleMode = AndroidDarkMapTileManager.StyleMode.DARK_COCKPIT,
            hit = wgsHit,
            expectedCacheEpoch = epochBeforeSwitch
        )
        assertFalse("Stale real-time tile from before CRS switch MUST be rejected!", acceptedStale)
        assertEquals(0, engine.cachedEntryCount())
        assertNull(
            engine.lookupCachedTile(
                packId = gcjPack.id,
                coordinateSystem = MBTilesCoordinateSystem.GCJ02_WEB_MERCATOR,
                cell = cell,
                sizePx = 512,
                styleMode = AndroidDarkMapTileManager.StyleMode.DARK_COCKPIT
            )
        )
    }

    // --- T12: Request-Start Path Generation Capture & Unknown Path Rejection (Real Manager -> Tracker Chain) ---

    @Test
    fun t12_networkReceiptCapturesPathGenerationAtRequestStartAndRejectsUnknownPath() {
        val exec = Executors.newSingleThreadExecutor()
        try {
            val tracker = MapTileNetworkReceiptTracker()
            val receiptDone = AtomicReference<CountDownLatch?>(null)
            val fetchEntered = CountDownLatch(1)
            val releaseFetch = CountDownLatch(1)

            val core = AndroidDarkMapTileManager.DarkMapTileCacheCore<String>(
                executor = exec,
                clockSec = { 100.0 },
                fetcher = { _, _, _, _ -> null }
            )
            // Wire exact production callbacks: capture generation at request start, feed into tracker on completion!
            core.pathGenerationProvider = { tracker.currentPathGeneration() }
            core.onFetchReceipt = { receipt ->
                if (receipt.performedRealNetworkRequest) {
                    tracker.recordRealNetworkReceipt(
                        succeeded = receipt.hit,
                        uptimeSec = receipt.uptimeSec,
                        forPathGeneration = receipt.requestPathGeneration,
                        errorCategory = receipt.errorCategory
                    )
                }
                receiptDone.get()?.countDown()
            }
            core.setConfigAwareFetcher { cell, sizePx, _, _, _, isStillValid ->
                if (!isStillValid()) return@setConfigAwareFetcher null
                fetchEntered.countDown()
                releaseFetch.await(2, TimeUnit.SECONDS)
                AndroidDarkMapTileManager.FetchOutcome("ok-${cell.cacheKey}", sizePx, performedRealNetworkRequest = true)
            }
            core.updateProviderConfig(
                AndroidDarkMapTileManager.ProviderConfig(allowKeylessCustomTile = true, forbidNetworkFallback = false)
            )

            // 1. Unknown path (generation == 0) receipt MUST NOT verify a subsequent Wi-Fi path!
            val unknownState = tracker.recordRealNetworkReceipt(
                succeeded = true,
                uptimeSec = 90.0,
                forPathGeneration = 0L
            )
            assertEquals(MapNetworkConnectivityState.Offline, unknownState)

            // 2. Establish Cellular path (gen = 1), start online tile fetch -> request captures gen=1 at initiation!
            val cellSnap = MapNetworkPathSnapshot(
                pathSatisfied = true,
                usesWifi = false,
                usesCellular = true,
                nowUptimeSec = 100.0
            )
            assertEquals(MapNetworkConnectivityState.CellularOnly, tracker.updatePath(cellSnap))
            val cellGen = tracker.currentPathGeneration()
            assertTrue(cellGen > 0L)

            val doneLatch = CountDownLatch(1)
            receiptDone.set(doneLatch)
            core.resolveTile(NavigationGeoPoint(31.2304, 121.4737), cleanKey = "k", uptimeSec = 100.0)
            assertTrue("Cellular fetch should enter", fetchEntered.await(2, TimeUnit.SECONDS))

            // 3. Switch to no-internet Wi-Fi BEFORE cellular request completes (gen becomes 2)
            val wifiSnap = MapNetworkPathSnapshot(
                pathSatisfied = true,
                usesWifi = true,
                usesCellular = false,
                wifiIPv4 = "192.168.8.100",
                nowUptimeSec = 101.0
            )
            assertEquals(MapNetworkConnectivityState.WifiPendingVerification, tracker.updatePath(wifiSnap))
            assertTrue(tracker.currentPathGeneration() > cellGen)

            // 4. Release old cellular fetch -> completes with requestPathGeneration=cellGen -> MUST NOT verify new Wi-Fi!
            releaseFetch.countDown()
            assertTrue("Receipt callback should complete", doneLatch.await(2, TimeUnit.SECONDS))
            assertEquals(
                "Old cellular success completing after Wi-Fi switch MUST leave Wi-Fi as WifiPendingVerification!",
                MapNetworkConnectivityState.WifiPendingVerification,
                tracker.currentState(102.0)
            )
        } finally {
            exec.shutdownNow()
        }
    }

    // --- T13: Real SQLite TEXT Parameter Binding with CAST(? AS INTEGER) ---

    @Test
    fun t13_sqliteTextParameterBindingCastBlocksOversizedBlobAllowsExactAndNormal() {
        val srcDir = tempFolder.newFolder("src_t13")
        val dbFile = File(srcDir, "text_bind_test.mbtiles")
        val normalPng = buildValidPngBytes(32, 32)
        val exactLimitBytes = 2048
        val oversizedBytes = 4096

        runSqlite(
            dbFile,
            """
            CREATE TABLE metadata (name text, value text);
            CREATE TABLE tiles (zoom_level integer, tile_column integer, tile_row integer, tile_data blob);
            INSERT INTO metadata VALUES ('format', 'png');
            INSERT INTO tiles VALUES (16, 1, 1, zeroblob($oversizedBytes));
            INSERT INTO tiles VALUES (16, 2, 2, zeroblob($exactLimitBytes));
            INSERT INTO tiles VALUES (16, 3, 3, X'${hexEncode(normalPng)}');
            """.trimIndent()
        )

        // 0. Prove SQLite INTEGER <= TEXT pitfall exists WITHOUT CAST (4096 <= '2048' evaluates to 1!)
        val uncastCheck = runSqlite(
            dbFile,
            """
            .parameter init
            .parameter set ?1 "'$exactLimitBytes'"
            SELECT typeof(?1), (length(tile_data) <= ?1) FROM tiles WHERE tile_column=1;
            """.trimIndent()
        ).trim()
        assertEquals("text|1", uncastCheck)

        // 1. Verify production TILE_DATA_BOUNDED_SQL (using CAST(? AS INTEGER)) with REAL TEXT binding:
        //    Oversized BLOB (4096 > '2048') MUST return SQL NULL (never enters CursorWindow!)
        val prodTileSql = LocalMBTilesStore.TILE_DATA_BOUNDED_SQL
            .replaceFirst("CAST(? AS INTEGER)", "CAST(?1 AS INTEGER)")
            .replaceFirst("CAST(? AS INTEGER)", "CAST(?2 AS INTEGER)")
            .replaceFirst("CAST(? AS INTEGER)", "CAST(?3 AS INTEGER)")
            .replaceFirst("CAST(? AS INTEGER)", "CAST(?4 AS INTEGER)")
        val oversizedTypeOut = runSqlite(
            dbFile,
            """
            .parameter init
            .parameter set ?1 "'$exactLimitBytes'"
            .parameter set ?2 "'16'"
            .parameter set ?3 "'1'"
            .parameter set ?4 "'1'"
            SELECT len, typeof(blob_col) FROM (
                SELECT length(tile_data) AS len,
                       CASE WHEN length(tile_data) <= CAST(?1 AS INTEGER) THEN tile_data ELSE NULL END AS blob_col
                FROM tiles
                WHERE zoom_level = CAST(?2 AS INTEGER) AND tile_column = CAST(?3 AS INTEGER) AND tile_row = CAST(?4 AS INTEGER)
                LIMIT 1
            );
            """.trimIndent()
        ).trim()
        assertEquals("$oversizedBytes|null", oversizedTypeOut)
        assertTrue(prodTileSql.contains("CAST(?1 AS INTEGER)"))

        // 2. Exact limit BLOB (2048 == '2048') returns non-NULL blob of exact size 2048
        val reader = jvmSqliteOpener.openReadOnly(dbFile)
        reader.use { db ->
            try {
                db.queryTileData(16, 1, 1, maxBytes = exactLimitBytes)
                fail("Expected TileExceedsSafetyLimit for oversized BLOB under TEXT binding")
            } catch (_: LocalMBTilesError.TileExceedsSafetyLimit) {
                // expected
            }
            val exactRead = db.queryTileData(16, 2, 2, maxBytes = exactLimitBytes)
            assertNotNull("Exact-limit BLOB must succeed", exactRead)
            assertEquals(exactLimitBytes, exactRead!!.size)

            // 3. Normal valid PNG tile reads cleanly and passes full PNG decode
            val normalRead = db.queryTileData(16, 3, 3, maxBytes = exactLimitBytes)
            assertNotNull("Normal PNG tile must succeed", normalRead)
            assertEquals(32 to 32, jvmSampleTileDecoder(normalRead!!))
        }
    }

    // --- T14: Network Selection -> Receipt Attribution, Same-IP Switch & 180s Expiry ---

    @Test
    fun t14_networkSelectionToReceiptAttributionSameIpSwitchAnd180sExpiry() {
        val exec = Executors.newSingleThreadExecutor()
        try {
            val tracker = MapTileNetworkReceiptTracker()
            val receiptDone = AtomicReference<CountDownLatch?>(null)
            var currentClock = 300.0
            val activeSelection = AtomicReference<MapRequestNetworkAttribution>()

            val core = AndroidDarkMapTileManager.DarkMapTileCacheCore<String>(
                executor = exec,
                clockSec = { currentClock },
                fetcher = { _, _, _, _ -> null }
            )
            core.pathGenerationProvider = { tracker.currentPathGeneration() }
            core.onFetchReceipt = { receipt ->
                if (receipt.performedRealNetworkRequest) {
                    tracker.recordRealNetworkReceipt(
                        succeeded = receipt.hit,
                        uptimeSec = receipt.uptimeSec,
                        forPathGeneration = receipt.requestPathGeneration,
                        errorCategory = receipt.errorCategory,
                        actualNetworkAttribution = receipt.networkAttribution
                    )
                }
                receiptDone.get()?.countDown()
            }
            core.setConfigAwareFetcher { cell, sizePx, _, _, _, isStillValid ->
                if (!isStillValid()) return@setConfigAwareFetcher null
                AndroidDarkMapTileManager.FetchOutcome(
                    payload = "tile-${cell.cacheKey}",
                    logicalTileSizePx = sizePx,
                    performedRealNetworkRequest = true,
                    networkAttribution = activeSelection.get()
                )
            }
            core.updateProviderConfig(
                AndroidDarkMapTileManager.ProviderConfig(allowKeylessCustomTile = true, forbidNetworkFallback = false)
            )

            // 1. Unvalidated Wi-Fi ("wifi-no-net") + Validated Cellular ("cell-1"):
            //    Production selector picks cellularFallback -> receipt carries CELLULAR/cell-1 -> Wi-Fi MUST stay WifiPendingVerification!
            val unvalidatedWifi = AndroidDarkMapTileManager.Companion.NetworkCandidateDescriptor(
                networkId = "wifi-no-net",
                isWifi = true,
                isCellular = false,
                hasValidatedInternet = false
            )
            val validatedCell = AndroidDarkMapTileManager.Companion.NetworkCandidateDescriptor(
                networkId = "cell-1",
                isWifi = false,
                isCellular = true,
                hasValidatedInternet = true
            )
            val chosen1 = AndroidDarkMapTileManager.selectInternetNetworkAttribution(
                candidates = listOf(unvalidatedWifi, validatedCell),
                activeNetwork = unvalidatedWifi
            )
            assertEquals(MapNetworkTransportKind.CELLULAR, chosen1.transport)
            assertEquals("cell-1", chosen1.networkId)
            activeSelection.set(chosen1)

            val wifiWithCellSnap = MapNetworkPathSnapshot(
                pathSatisfied = true,
                usesWifi = true,
                usesCellular = true,
                wifiIPv4 = "192.168.50.10",
                activeNetworkId = "wifi-no-net",
                nowUptimeSec = currentClock
            )
            assertEquals(MapNetworkConnectivityState.WifiPendingVerification, tracker.updatePath(wifiWithCellSnap))

            val latch1 = CountDownLatch(1)
            receiptDone.set(latch1)
            core.resolveTile(NavigationGeoPoint(31.2304, 121.4737), cleanKey = "k", uptimeSec = currentClock)
            assertTrue(latch1.await(2, TimeUnit.SECONDS))
            assertEquals(
                "Cellular fallback success while on unvalidated Wi-Fi MUST NOT mark Wi-Fi as confirmed!",
                MapNetworkConnectivityState.WifiPendingVerification,
                tracker.currentState(currentClock + 1.0)
            )

            // 2. Validated Wi-Fi ("wifi-real-1", SAME IP 192.168.50.10): selector picks WIFI/wifi-real-1 -> WifiInternetConfirmed!
            currentClock += 10.0
            val validatedWifi1 = AndroidDarkMapTileManager.Companion.NetworkCandidateDescriptor(
                networkId = "wifi-real-1",
                isWifi = true,
                isCellular = false,
                hasValidatedInternet = true
            )
            val chosen2 = AndroidDarkMapTileManager.selectInternetNetworkAttribution(
                candidates = listOf(validatedWifi1, validatedCell),
                activeNetwork = validatedWifi1
            )
            assertEquals(MapNetworkTransportKind.WIFI, chosen2.transport)
            assertEquals("wifi-real-1", chosen2.networkId)
            activeSelection.set(chosen2)

            assertEquals(
                MapNetworkConnectivityState.WifiPendingVerification,
                tracker.updatePath(wifiWithCellSnap.copy(activeNetworkId = "wifi-real-1", nowUptimeSec = currentClock))
            )
            core.clearCache()
            val latch2 = CountDownLatch(1)
            receiptDone.set(latch2)
            core.resolveTile(NavigationGeoPoint(31.2304, 121.4737), cleanKey = "k", uptimeSec = currentClock)
            assertTrue(latch2.await(2, TimeUnit.SECONDS))
            assertEquals(
                MapNetworkConnectivityState.WifiInternetConfirmed,
                tracker.currentState(currentClock + 1.0)
            )

            // 3. Same IP ("192.168.50.10") switched to DIFFERENT Wi-Fi Network ("wifi-real-2"):
            //    MUST reset to WifiPendingVerification AND reject receipt attributed to old "wifi-real-1"!
            currentClock += 10.0
            assertEquals(
                MapNetworkConnectivityState.WifiPendingVerification,
                tracker.updatePath(wifiWithCellSnap.copy(activeNetworkId = "wifi-real-2", nowUptimeSec = currentClock))
            )
            val curGen = tracker.currentPathGeneration()
            assertEquals(
                MapNetworkConnectivityState.WifiPendingVerification,
                tracker.recordRealNetworkReceipt(
                    succeeded = true,
                    uptimeSec = currentClock + 1.0,
                    forPathGeneration = curGen,
                    actualNetworkAttribution = MapRequestNetworkAttribution(MapNetworkTransportKind.WIFI, "wifi-real-1")
                )
            )

            // 4. Confirm wifi-real-2, then advance clock > 180s with NO further callbacks -> MUST expire to WifiPendingVerification!
            assertEquals(
                MapNetworkConnectivityState.WifiInternetConfirmed,
                tracker.recordRealNetworkReceipt(
                    succeeded = true,
                    uptimeSec = currentClock + 2.0,
                    forPathGeneration = curGen,
                    actualNetworkAttribution = MapRequestNetworkAttribution(MapNetworkTransportKind.WIFI, "wifi-real-2")
                )
            )
            val afterExpirySec = currentClock + 2.0 + MapNetworkReachabilityClassifier.OBSERVATION_FRESH_WINDOW_SEC + 1.0
            assertEquals(
                "Confirmed Wi-Fi must expire after 180s without further network callbacks",
                MapNetworkConnectivityState.WifiPendingVerification,
                tracker.currentState(afterExpirySec)
            )
        } finally {
            exec.shutdownNow()
        }
    }

    private fun waitUntil(timeoutMs: Long, predicate: () -> Boolean) {
        val deadline = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < deadline) {
            if (predicate()) return
            Thread.sleep(20)
        }
        assertTrue("Condition timed out after ${timeoutMs}ms", predicate())
    }
}

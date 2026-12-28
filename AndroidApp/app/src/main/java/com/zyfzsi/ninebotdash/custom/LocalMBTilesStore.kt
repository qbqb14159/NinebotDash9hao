// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import android.database.sqlite.SQLiteDatabase
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.RectF
import com.zyfzsi.ninebotdash.core.custom.LocalMBTilesError
import com.zyfzsi.ninebotdash.core.custom.LocalMBTilesInspection
import com.zyfzsi.ninebotdash.core.custom.LocalMBTilesPack
import com.zyfzsi.ninebotdash.core.custom.LocalMBTilesStorageState
import com.zyfzsi.ninebotdash.core.custom.MBTilesBounds
import com.zyfzsi.ninebotdash.core.custom.MBTilesCoordConverter
import com.zyfzsi.ninebotdash.core.custom.MBTilesCoordinateSystem
import com.zyfzsi.ninebotdash.core.custom.MBTilesRasterFormat
import com.zyfzsi.ninebotdash.core.custom.MBTilesRasterHeaderInspector
import com.zyfzsi.ninebotdash.core.custom.MBTilesScheme
import com.zyfzsi.ninebotdash.core.hottheme.MiniJson
import com.zyfzsi.ninebotdash.core.navigation.GeoCoordMath
import com.zyfzsi.ninebotdash.core.navigation.NavigationGeoPoint
import com.zyfzsi.ninebotdash.nav.AndroidDarkMapTileManager
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.util.UUID
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min

/** Read-only abstraction over an MBTiles SQLite container (Android SQLiteDatabase in prod; CLI sqlite3 in JVM tests). */
interface MBTilesDatabaseReader : AutoCloseable {
    fun listTableAndViewNames(): Set<String>
    fun listColumns(tableName: String): Set<String>
    fun readMetadata(): Map<String, String>
    fun queryTileStats(): TileStats
    fun querySampleTile(maxBytes: Int = MBTilesRasterHeaderInspector.MAX_SINGLE_TILE_BYTES): SampleTileRow?
    fun queryTileData(
        zoom: Int,
        column: Int,
        row: Int,
        maxBytes: Int = MBTilesRasterHeaderInspector.MAX_SINGLE_TILE_BYTES
    ): ByteArray?

    data class TileStats(
        val tileCount: Int,
        val minZoom: Int?,
        val maxZoom: Int?
    )

    data class SampleTileRow(
        val zoom: Int,
        val column: Int,
        val row: Int,
        val data: ByteArray
    )
}

interface MBTilesDatabaseOpener {
    @Throws(Exception::class)
    fun openReadOnly(file: File): MBTilesDatabaseReader
}

/** Production Android read-only SQLite opener (NEVER modifies user's original or managed MBTiles). */
object AndroidSQLiteMBTilesDatabaseOpener : MBTilesDatabaseOpener {
    override fun openReadOnly(file: File): MBTilesDatabaseReader {
        val db = SQLiteDatabase.openDatabase(
            file.absolutePath,
            null,
            SQLiteDatabase.OPEN_READONLY or SQLiteDatabase.NO_LOCALIZED_COLLATORS
        )
        return object : MBTilesDatabaseReader {
            override fun listTableAndViewNames(): Set<String> {
                val names = HashSet<String>()
                db.rawQuery("SELECT lower(name) FROM sqlite_master WHERE type IN ('table','view')", null).use { c ->
                    while (c.moveToNext()) {
                        c.getString(0)?.let { names.add(it) }
                    }
                }
                return names
            }

            override fun listColumns(tableName: String): Set<String> {
                val cols = HashSet<String>()
                db.rawQuery("PRAGMA table_info($tableName)", null).use { c ->
                    val nameIdx = c.getColumnIndex("name")
                    while (c.moveToNext()) {
                        if (nameIdx >= 0) {
                            c.getString(nameIdx)?.lowercase()?.let { cols.add(it) }
                        }
                    }
                }
                return cols
            }

            override fun readMetadata(): Map<String, String> {
                val map = LinkedHashMap<String, String>()
                db.rawQuery("SELECT name, value FROM metadata", null).use { c ->
                    while (c.moveToNext()) {
                        val k = c.getString(0)?.trim()?.lowercase()
                        val v = c.getString(1)
                        if (!k.isNullOrEmpty() && v != null) map[k] = v
                    }
                }
                return map
            }

            override fun queryTileStats(): MBTilesDatabaseReader.TileStats {
                db.rawQuery("SELECT COUNT(*), MIN(zoom_level), MAX(zoom_level) FROM tiles", null).use { c ->
                    if (!c.moveToFirst()) return MBTilesDatabaseReader.TileStats(0, null, null)
                    val cnt = c.getInt(0)
                    val minZ = if (c.isNull(1)) null else c.getInt(1)
                    val maxZ = if (c.isNull(2)) null else c.getInt(2)
                    return MBTilesDatabaseReader.TileStats(cnt, minZ, maxZ)
                }
            }

            override fun querySampleTile(maxBytes: Int): MBTilesDatabaseReader.SampleTileRow? {
                db.rawQuery(
                    LocalMBTilesStore.SAMPLE_TILE_BOUNDED_SQL,
                    arrayOf(maxBytes.toString())
                ).use { c ->
                    if (!c.moveToFirst()) return null
                    val z = c.getInt(0)
                    val col = c.getInt(1)
                    val row = c.getInt(2)
                    val len = c.getInt(3)
                    if (len > maxBytes) {
                        throw LocalMBTilesError.TileExceedsSafetyLimit("单瓦片大小 $len 字节超过上限 $maxBytes 字节")
                    }
                    val blob = c.getBlob(4) ?: return null
                    return MBTilesDatabaseReader.SampleTileRow(z, col, row, blob)
                }
            }

            override fun queryTileData(zoom: Int, column: Int, row: Int, maxBytes: Int): ByteArray? {
                db.rawQuery(
                    LocalMBTilesStore.TILE_DATA_BOUNDED_SQL,
                    arrayOf(maxBytes.toString(), zoom.toString(), column.toString(), row.toString())
                ).use { c ->
                    if (!c.moveToFirst()) return null
                    val len = c.getInt(0)
                    if (len > maxBytes) {
                        throw LocalMBTilesError.TileExceedsSafetyLimit("单瓦片大小 $len 字节超过上限 $maxBytes 字节")
                    }
                    return c.getBlob(1)
                }
            }

            override fun close() {
                runCatching { db.close() }
            }
        }
    }
}

/** Production streaming writer interface (allows deterministic ENOSPC/EIO fault injection without test bypasses). */
interface MBTilesStreamWriter {
    @Throws(IOException::class)
    fun write(buffer: ByteArray, length: Int)

    @Throws(IOException::class)
    fun synchronizeAndClose()

    fun abortAndClose()
}

interface MBTilesStreamWriterFactory {
    @Throws(IOException::class)
    fun openWriter(file: File): MBTilesStreamWriter
}

object DefaultMBTilesStreamWriterFactory : MBTilesStreamWriterFactory {
    override fun openWriter(file: File): MBTilesStreamWriter = object : MBTilesStreamWriter {
        private val out = FileOutputStream(file)
        private var closed = false

        override fun write(buffer: ByteArray, length: Int) {
            out.write(buffer, 0, length)
        }

        override fun synchronizeAndClose() {
            if (closed) return
            closed = true
            try {
                out.flush()
                out.fd.sync()
            } catch (t: Throwable) {
                runCatching { out.close() }
                throw t
            }
            out.close()
        }

        override fun abortAndClose() {
            if (closed) return
            closed = true
            runCatching { out.close() }
        }
    }
}

/** Result of rendering a single quantized dashboard cell from a local MBTiles pack. */
sealed class LocalMBTilesRenderResult<out T : Any> {
    data class Hit<T : Any>(
        val payload: T,
        val sourceZoom: Int,
        val usedZoomFallback: Boolean,
        val partialMissingSubTiles: Int
    ) : LocalMBTilesRenderResult<T>()

    data class Missing(val reason: String) : LocalMBTilesRenderResult<Nothing>()
}

/**
 * Streaming sub-tile stitcher so both Android Bitmap production rendering and JVM tests share exact math,
 * display-size downsampling, and immediate per-tile release (NEVER retains all decoded sub-tiles simultaneously!).
 */
interface MBTilesTileStitcher<T : Any> {
    interface CompositeSession<T : Any>

    fun decodeSubTile(bytes: ByteArray, targetWidthPx: Int = 256, targetHeightPx: Int = 256): T?
    fun releaseSubTile(payload: T) {}
    fun beginComposite(sizePx: Int, styleMode: AndroidDarkMapTileManager.StyleMode): CompositeSession<T>?
    fun drawSubTile(session: CompositeSession<T>, placement: SubTilePlacement<T>)
    fun finishComposite(session: CompositeSession<T>, styleMode: AndroidDarkMapTileManager.StyleMode): T?
    fun abortComposite(session: CompositeSession<T>) {}

    data class SubTilePlacement<T : Any>(
        val payload: T,
        val srcLeftFrac: Double,
        val srcTopFrac: Double,
        val srcRightFrac: Double,
        val srcBottomFrac: Double,
        val dstLeftPx: Double,
        val dstTopPx: Double,
        val dstRightPx: Double,
        val dstBottomPx: Double
    )
}

/** Production Android Bitmap stitcher with display-size downsampling, immediate sub-tile recycle & dark cockpit recoloring. */
object AndroidBitmapMBTilesStitcher : MBTilesTileStitcher<Bitmap> {
    private class BitmapCompositeSession(
        val outBmp: Bitmap,
        val canvas: Canvas,
        val paint: Paint
    ) : MBTilesTileStitcher.CompositeSession<Bitmap>

    /** Truly decodes a sample tile via BitmapFactory and validates positive bounded dimensions. */
    fun verifyDecodableSample(bytes: ByteArray): Pair<Int, Int>? {
        runCatching { MBTilesRasterHeaderInspector.inspectAndValidate(bytes) }.getOrNull() ?: return null
        val opts = BitmapFactory.Options().apply {
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        val bmp = runCatching { BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts) }.getOrNull() ?: return null
        val w = bmp.width
        val h = bmp.height
        if (!bmp.isRecycled) bmp.recycle()
        if (w <= 0 || h <= 0 ||
            w > MBTilesRasterHeaderInspector.MAX_SINGLE_TILE_DIMENSION_PX ||
            h > MBTilesRasterHeaderInspector.MAX_SINGLE_TILE_DIMENSION_PX
        ) {
            return null
        }
        return w to h
    }

    internal fun computeInSampleSize(srcW: Int, srcH: Int, reqW: Int, reqH: Int): Int {
        val safeReqW = max(1, reqW)
        val safeReqH = max(1, reqH)
        var inSampleSize = 1
        while ((srcW / (inSampleSize * 2)) >= safeReqW && (srcH / (inSampleSize * 2)) >= safeReqH) {
            inSampleSize *= 2
        }
        return max(1, inSampleSize)
    }

    override fun decodeSubTile(bytes: ByteArray, targetWidthPx: Int, targetHeightPx: Int): Bitmap? {
        // Validate header & dimension cap BEFORE allocating pixel memory
        val header = runCatching { MBTilesRasterHeaderInspector.inspectAndValidate(bytes) }.getOrNull() ?: return null
        val boundsOpts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        runCatching { BitmapFactory.decodeByteArray(bytes, 0, bytes.size, boundsOpts) }.getOrNull()
        val rawW = if (boundsOpts.outWidth > 0) boundsOpts.outWidth else header.widthPx
        val rawH = if (boundsOpts.outHeight > 0) boundsOpts.outHeight else header.heightPx
        if (rawW <= 0 || rawH <= 0 ||
            rawW > MBTilesRasterHeaderInspector.MAX_SINGLE_TILE_DIMENSION_PX ||
            rawH > MBTilesRasterHeaderInspector.MAX_SINGLE_TILE_DIMENSION_PX
        ) {
            return null
        }
        val opts = BitmapFactory.Options().apply {
            inPreferredConfig = Bitmap.Config.ARGB_8888
            inSampleSize = computeInSampleSize(rawW, rawH, targetWidthPx, targetHeightPx)
        }
        val bmp = runCatching { BitmapFactory.decodeByteArray(bytes, 0, bytes.size, opts) }.getOrNull() ?: return null
        if (bmp.width <= 0 || bmp.height <= 0 ||
            bmp.width > MBTilesRasterHeaderInspector.MAX_SINGLE_TILE_DIMENSION_PX ||
            bmp.height > MBTilesRasterHeaderInspector.MAX_SINGLE_TILE_DIMENSION_PX
        ) {
            bmp.recycle()
            return null
        }
        return bmp
    }

    override fun releaseSubTile(payload: Bitmap) {
        if (!payload.isRecycled) payload.recycle()
    }

    override fun beginComposite(
        sizePx: Int,
        styleMode: AndroidDarkMapTileManager.StyleMode
    ): MBTilesTileStitcher.CompositeSession<Bitmap>? {
        if (sizePx <= 0 || sizePx > LocalMBTilesStore.MAX_RENDER_SIZE_PX) return null
        val outBmp = runCatching {
            Bitmap.createBitmap(sizePx, sizePx, Bitmap.Config.ARGB_8888)
        }.getOrNull() ?: return null
        val canvas = Canvas(outBmp)
        if (styleMode == AndroidDarkMapTileManager.StyleMode.DARK_COCKPIT) {
            canvas.drawColor(Color.rgb(9, 13, 20))
        } else {
            canvas.drawColor(Color.rgb(240, 242, 245))
        }
        val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
        return BitmapCompositeSession(outBmp, canvas, paint)
    }

    override fun drawSubTile(
        session: MBTilesTileStitcher.CompositeSession<Bitmap>,
        placement: MBTilesTileStitcher.SubTilePlacement<Bitmap>
    ) {
        val s = session as? BitmapCompositeSession ?: return
        val bmp = placement.payload
        if (bmp.isRecycled) return
        val w = bmp.width
        val h = bmp.height
        val src = Rect(
            (placement.srcLeftFrac * w).toInt().coerceIn(0, w),
            (placement.srcTopFrac * h).toInt().coerceIn(0, h),
            (placement.srcRightFrac * w).toInt().coerceIn(0, w),
            (placement.srcBottomFrac * h).toInt().coerceIn(0, h)
        )
        val dst = RectF(
            placement.dstLeftPx.toFloat(),
            placement.dstTopPx.toFloat(),
            placement.dstRightPx.toFloat(),
            placement.dstBottomPx.toFloat()
        )
        s.canvas.drawBitmap(bmp, src, dst, s.paint)
    }

    override fun finishComposite(
        session: MBTilesTileStitcher.CompositeSession<Bitmap>,
        styleMode: AndroidDarkMapTileManager.StyleMode
    ): Bitmap? {
        val s = session as? BitmapCompositeSession ?: return null
        val outBmp = s.outBmp
        return try {
            if (styleMode == AndroidDarkMapTileManager.StyleMode.DARK_COCKPIT) {
                val sizePx = outBmp.width
                val pixels = IntArray(sizePx * sizePx)
                outBmp.getPixels(pixels, 0, sizePx, 0, 0, sizePx, sizePx)
                for (i in pixels.indices) {
                    val px = pixels[i]
                    val r = (px ushr 16) and 0xFF
                    val g = (px ushr 8) and 0xFF
                    val b = px and 0xFF
                    pixels[i] = AndroidDarkMapTileManager.transformDaylightMapPixel(r, g, b)
                }
                outBmp.setPixels(pixels, 0, sizePx, 0, 0, sizePx, sizePx)
            }
            outBmp
        } catch (_: Throwable) {
            if (!outBmp.isRecycled) outBmp.recycle()
            null
        }
    }

    override fun abortComposite(session: MBTilesTileStitcher.CompositeSession<Bitmap>) {
        val s = session as? BitmapCompositeSession ?: return
        if (!s.outBmp.isRecycled) s.outBmp.recycle()
    }
}

/**
 * Managed local raster MBTiles store for Android F08:
 * - Strictly read-only on user's original files; copies into managed `OfflineMapPacks/` with real streaming progress & cancel.
 * - Enforces quota, available disk space margin, SQLite 4-column schema, raster header/size/dimension limits.
 * - Lock-separated cleanup + in-flight filename protection + ENOENT-only empty-index policy (never mis-deletes real packs).
 */
class LocalMBTilesStore(
    val managedDir: File,
    val fileSystem: TripFileSystem = DefaultTripFileSystem(),
    private val dbOpener: MBTilesDatabaseOpener = AndroidSQLiteMBTilesDatabaseOpener,
    private val streamWriterFactory: MBTilesStreamWriterFactory = DefaultMBTilesStreamWriterFactory,
    private val availableSpaceProvider: (File) -> Long = { dir ->
        val probe = if (dir.exists()) dir else (dir.parentFile ?: dir)
        probe.usableSpace
    },
    private val sampleTileDecoder: (ByteArray) -> Pair<Int, Int>? = { bytes ->
        AndroidBitmapMBTilesStitcher.verifyDecodableSample(bytes)
    },
    private val nowSecProvider: () -> Double = { System.currentTimeMillis() / 1000.0 },
    var quotaBytes: Long = DEFAULT_QUOTA_BYTES,
    var minDiskSafetyMarginBytes: Long = DEFAULT_MIN_DISK_SAFETY_MARGIN_BYTES
) {
    private val lock = ReentrantLock()
    private val packsById = LinkedHashMap<String, LocalMBTilesPack>()
    private var activePackId: String? = null
    private val pendingCleanupFileNames = LinkedHashSet<String>()
    private val inFlightManagedFileNames = HashSet<String>()
    private var _storageState: LocalMBTilesStorageState = LocalMBTilesStorageState.Healthy

    private val indexFile: File get() = File(managedDir, INDEX_FILE_NAME)
    private val pendingCleanupsFile: File get() = File(managedDir, PENDING_CLEANUPS_FILE_NAME)

    init {
        reloadFromDisk()
    }

    val storageState: LocalMBTilesStorageState
        get() = lock.withLock { _storageState }

    fun allPacks(): List<LocalMBTilesPack> = lock.withLock {
        if (!_storageState.isHealthy) return@withLock emptyList()
        packsById.values.sortedByDescending { it.importedAtSec }
    }

    fun activePack(): LocalMBTilesPack? = lock.withLock {
        if (!_storageState.isHealthy) return@withLock null
        activePackId?.let { packsById[it] } ?: packsById.values.firstOrNull()
    }

    fun packFile(pack: LocalMBTilesPack): File? {
        if (!isValidManagedFileName(pack.managedFileName)) return null
        return File(managedDir, pack.managedFileName)
    }

    fun pendingCleanupCount(): Int = lock.withLock { pendingCleanupFileNames.size }

    fun usedManagedBytes(): Long = lock.withLock {
        var total = 0L
        val counted = HashSet<String>()
        for (p in packsById.values) {
            if (isValidManagedFileName(p.managedFileName)) {
                val f = File(managedDir, p.managedFileName)
                val size = if (f.exists()) f.length() else p.fileSizeBytes
                total += max(0L, size)
                counted.add(p.managedFileName)
            }
        }
        // Include pending cleanup & orphan managed files so failed deletes still count against quota
        val entries = runCatching { fileSystem.contentsOfDirectory(managedDir) }.getOrNull().orEmpty()
        for (entry in entries) {
            val name = entry.name
            if (isValidManagedFileName(name) && counted.add(name) && entry.isFile) {
                total += max(0L, entry.length())
            }
        }
        total
    }

    fun reloadFromDisk(): LocalMBTilesStorageState {
        lock.withLock {
            packsById.clear()
            activePackId = null
            pendingCleanupFileNames.clear()

            // Load pending cleanups best-effort
            runCatching {
                val bytes = fileSystem.readData(pendingCleanupsFile)
                val obj = TripJsonCodec.parseJsonObject(String(bytes, Charsets.UTF_8))
                val arr = obj?.get("files") as? List<*>
                arr?.forEach { item ->
                    val name = item as? String
                    if (name != null && isValidManagedFileName(name)) {
                        pendingCleanupFileNames.add(name)
                    }
                }
            }

            val data = try {
                fileSystem.readData(indexFile)
            } catch (t: Throwable) {
                if (TripPersistenceError.isFileNotFoundError(t)) {
                    _storageState = LocalMBTilesStorageState.Healthy
                    return _storageState
                }
                _storageState = LocalMBTilesStorageState.ReadFailed(t.message ?: t.javaClass.simpleName)
                return _storageState
            }

            if (data.isEmpty()) {
                _storageState = LocalMBTilesStorageState.Corrupted("离线地图索引为空（0 字节）")
                return _storageState
            }

            val parsed = parseIndexStrict(String(data, Charsets.UTF_8))
            if (parsed == null) {
                _storageState = LocalMBTilesStorageState.Corrupted("离线地图索引 JSON 解析或校验失败")
                return _storageState
            }
            for (p in parsed.first) {
                packsById[p.id] = p
            }
            activePackId = parsed.second?.takeIf { packsById.containsKey(it) }
            _storageState = LocalMBTilesStorageState.Healthy
            return _storageState
        }
    }

    /** Strictly inspects an MBTiles SQLite file (4 columns, raster format, non-empty, real sample tile + header/dimension cap). */
    @Throws(LocalMBTilesError::class)
    fun inspectPack(file: File): LocalMBTilesInspection {
        if (!file.exists() || !file.isFile) throw LocalMBTilesError.SourceFileNotFound
        val header = try {
            file.inputStream().use { inp ->
                val buf = ByteArray(16)
                val n = inp.read(buf)
                if (n < 16) "" else String(buf, 0, 16, Charsets.US_ASCII)
            }
        } catch (t: Throwable) {
            throw LocalMBTilesError.IOFailed(t.message ?: "无法读取文件头")
        }
        if (header != "SQLite format 3\u0000") {
            throw LocalMBTilesError.InvalidSQLiteContainer("文件头非 SQLite3 格式")
        }

        val reader = try {
            dbOpener.openReadOnly(file)
        } catch (t: Throwable) {
            throw LocalMBTilesError.InvalidSQLiteContainer(t.message ?: t.javaClass.simpleName)
        }

        return reader.use { db ->
            val tables = try {
                db.listTableAndViewNames()
            } catch (t: Throwable) {
                throw LocalMBTilesError.InvalidSQLiteContainer("读取数据库表结构失败：${t.message}")
            }
            if ("metadata" !in tables || "tiles" !in tables) {
                throw LocalMBTilesError.MissingRequiredTables("必须同时包含 metadata 与 tiles 表")
            }

            val tileCols = try {
                db.listColumns("tiles")
            } catch (t: Throwable) {
                throw LocalMBTilesError.MissingRequiredTables("无法读取 tiles 列信息：${t.message}")
            }
            val requiredCols = setOf("zoom_level", "tile_column", "tile_row", "tile_data")
            val missingCols = requiredCols - tileCols
            if (missingCols.isNotEmpty()) {
                throw LocalMBTilesError.MissingRequiredTables("tiles 缺少必需列：${missingCols.sorted().joinToString()}")
            }

            val metadata = try {
                db.readMetadata()
            } catch (t: Throwable) {
                throw LocalMBTilesError.MissingRequiredTables("读取 metadata 失败：${t.message}")
            }

            val declaredFormatRaw = metadata["format"]?.trim()
            if (!declaredFormatRaw.isNullOrEmpty() && MBTilesRasterFormat.parse(declaredFormatRaw) == null) {
                throw LocalMBTilesError.UnsupportedTileFormat(declaredFormatRaw)
            }

            val stats = try {
                db.queryTileStats()
            } catch (t: Throwable) {
                throw LocalMBTilesError.InvalidSQLiteContainer("统计瓦片失败：${t.message}")
            }
            if (stats.tileCount <= 0 || stats.minZoom == null || stats.maxZoom == null) {
                throw LocalMBTilesError.EmptyPack
            }

            val sample = try {
                db.querySampleTile(MBTilesRasterHeaderInspector.MAX_SINGLE_TILE_BYTES)
            } catch (e: LocalMBTilesError) {
                throw e
            } catch (t: Throwable) {
                throw LocalMBTilesError.CorruptedTilePayload("查询样本瓦片失败：${t.message}")
            } ?: throw LocalMBTilesError.EmptyPack

            // Verify real tile query by exact (z, col, row) with BLOB length guard BEFORE loading bytes
            val verifiedBytes = try {
                db.queryTileData(sample.zoom, sample.column, sample.row, MBTilesRasterHeaderInspector.MAX_SINGLE_TILE_BYTES)
            } catch (e: LocalMBTilesError) {
                throw e
            } catch (t: Throwable) {
                throw LocalMBTilesError.CorruptedTilePayload("按坐标读取瓦片失败：${t.message}")
            } ?: throw LocalMBTilesError.CorruptedTilePayload("无法按 (z,col,row) 读取已存在的瓦片")

            val headerInfo = MBTilesRasterHeaderInspector.inspectAndValidate(verifiedBytes)
            // Production import MUST truly decode the sample raster payload (header-only/truncated PNG MUST be rejected!)
            val decodedDims = sampleTileDecoder(verifiedBytes)
                ?: throw LocalMBTilesError.CorruptedTilePayload("样本瓦片无法实际解码为有效栅格图像（可能已截断或损坏）")
            if (decodedDims.first <= 0 || decodedDims.second <= 0 ||
                decodedDims.first > MBTilesRasterHeaderInspector.MAX_SINGLE_TILE_DIMENSION_PX ||
                decodedDims.second > MBTilesRasterHeaderInspector.MAX_SINGLE_TILE_DIMENSION_PX
            ) {
                throw LocalMBTilesError.TileExceedsSafetyLimit(
                    "样本瓦片尺寸 ${decodedDims.first}×${decodedDims.second}px 超出上限 ${MBTilesRasterHeaderInspector.MAX_SINGLE_TILE_DIMENSION_PX}px"
                )
            }
            val resolvedFormat = MBTilesRasterFormat.parse(declaredFormatRaw) ?: headerInfo.format
            val scheme = MBTilesScheme.fromRaw(metadata["scheme"])
            val crs = MBTilesCoordinateSystem.fromRaw(metadata["crs"] ?: metadata["coordinate_system"])
            val bounds = MBTilesBounds.parse(metadata["bounds"])
            val metaMinZ = metadata["minzoom"]?.toIntOrNull()
            val metaMaxZ = metadata["maxzoom"]?.toIntOrNull()
            val minZ = metaMinZ?.coerceAtMost(stats.minZoom) ?: stats.minZoom
            val maxZ = metaMaxZ?.coerceAtLeast(stats.maxZoom) ?: stats.maxZoom
            val name = metadata["name"]?.trim()?.takeIf { it.isNotEmpty() }
                ?: file.nameWithoutExtension.ifBlank { "未命名离线地图包" }

            LocalMBTilesInspection(
                name = name,
                format = resolvedFormat,
                scheme = scheme,
                coordinateSystem = crs,
                minZoom = minZ,
                maxZoom = maxZ,
                tileCount = stats.tileCount,
                bounds = bounds
            )
        }
    }

    /**
     * Streams a user-supplied MBTiles source into managed storage with real progress, cancellation,
     * quota & free-space checks, in-flight file protection, and lock-separated cleanup on failure.
     */
    fun importPack(
        inputStream: InputStream,
        originalFileName: String,
        expectedSizeBytes: Long? = null,
        displayNameOverride: String? = null,
        coordinateSystemOverride: MBTilesCoordinateSystem? = null,
        isCancelled: () -> Boolean = { false },
        onProgress: ((copiedBytes: Long, totalBytes: Long?) -> Unit)? = null
    ): Result<LocalMBTilesPack> {
        val packId = UUID.randomUUID().toString().replace("-", "").take(16)
        val finalName = "pack_$packId.mbtiles"
        val tmpName = "$finalName.tmp"
        val tmpFile = File(managedDir, tmpName)
        val finalFile = File(managedDir, finalName)

        // Step 1: Pre-checks & register in-flight filenames under lock
        try {
            lock.withLock {
                if (!_storageState.isHealthy) {
                    throw LocalMBTilesError.StorageProtected("索引处于 ${_storageState} 状态")
                }
                fileSystem.createDirectory(managedDir, fileProtection = true)
                val currentUsed = usedManagedBytes()
                if (expectedSizeBytes != null && expectedSizeBytes > 0L) {
                    if (currentUsed + expectedSizeBytes > quotaBytes) {
                        throw LocalMBTilesError.StorageQuotaExceeded(expectedSizeBytes, quotaBytes, currentUsed)
                    }
                    val avail = availableSpaceProvider(managedDir)
                    val required = expectedSizeBytes + minDiskSafetyMarginBytes
                    if (avail < required) {
                        throw LocalMBTilesError.InsufficientDiskSpace(required, avail)
                    }
                }
                inFlightManagedFileNames.add(tmpName)
                inFlightManagedFileNames.add(finalName)
            }
        } catch (e: LocalMBTilesError) {
            return Result.failure(e)
        } catch (t: Throwable) {
            return Result.failure(LocalMBTilesError.IOFailed(t.message ?: t.javaClass.simpleName))
        }

        var copiedBytes = 0L
        var movedToFinal = false
        try {
            val currentUsedSnapshot = lock.withLock { usedManagedBytes() }
            val writer = streamWriterFactory.openWriter(tmpFile)
            try {
                val buf = ByteArray(64 * 1024)
                while (true) {
                    if (isCancelled()) {
                        writer.abortAndClose()
                        throw LocalMBTilesError.Cancelled
                    }
                    val n = inputStream.read(buf)
                    if (n <= 0) break
                    copiedBytes += n
                    if (currentUsedSnapshot + copiedBytes > quotaBytes) {
                        writer.abortAndClose()
                        throw LocalMBTilesError.StorageQuotaExceeded(copiedBytes, quotaBytes, currentUsedSnapshot)
                    }
                    // Chunk-by-chunk free-space guard so SAF expectedSizeBytes == null or under-reported size
                    // can NEVER exhaust minDiskSafetyMarginBytes!
                    val availNow = availableSpaceProvider(managedDir)
                    val requiredAfterChunk = n.toLong() + minDiskSafetyMarginBytes
                    if (availNow < requiredAfterChunk) {
                        writer.abortAndClose()
                        throw LocalMBTilesError.InsufficientDiskSpace(requiredAfterChunk, availNow)
                    }
                    writer.write(buf, n)
                    onProgress?.invoke(copiedBytes, expectedSizeBytes)
                }
                if (isCancelled()) {
                    writer.abortAndClose()
                    throw LocalMBTilesError.Cancelled
                }
                writer.synchronizeAndClose()
            } catch (t: Throwable) {
                writer.abortAndClose()
                throw t
            }

            // Re-check actual copied bytes against quota & disk space
            val actualSize = tmpFile.length()
            if (actualSize <= 0L) {
                throw LocalMBTilesError.EmptyPack
            }
            if (currentUsedSnapshot + actualSize > quotaBytes) {
                throw LocalMBTilesError.StorageQuotaExceeded(actualSize, quotaBytes, currentUsedSnapshot)
            }

            // Inspect SQLite container, 4 columns, raster format & sample tile BEFORE committing
            val inspection = inspectPack(tmpFile)
            if (isCancelled()) throw LocalMBTilesError.Cancelled

            // Move temp file to managed final path
            fileSystem.moveItem(tmpFile, finalFile)
            movedToFinal = true

            val pack = LocalMBTilesPack(
                id = packId,
                displayName = displayNameOverride?.trim()?.takeIf { it.isNotEmpty() } ?: inspection.name,
                managedFileName = finalName,
                originalFileName = originalFileName,
                fileSizeBytes = actualSize,
                format = inspection.format,
                scheme = inspection.scheme,
                coordinateSystem = coordinateSystemOverride ?: inspection.coordinateSystem,
                minZoom = inspection.minZoom,
                maxZoom = inspection.maxZoom,
                tileCount = inspection.tileCount,
                bounds = inspection.bounds,
                importedAtSec = nowSecProvider()
            )

            // Persist index atomically under lock; if index write fails, DO NOT cleanup inside lock (deadlock-free!)
            var indexError: Throwable? = null
            lock.withLock {
                if (!_storageState.isHealthy) {
                    indexError = LocalMBTilesError.StorageProtected("索引处于异常保护状态")
                } else {
                    val nextPacks = LinkedHashMap(packsById)
                    nextPacks[pack.id] = pack
                    val nextActive = activePackId ?: pack.id
                    try {
                        persistIndexLocked(nextPacks, nextActive)
                        packsById.clear()
                        packsById.putAll(nextPacks)
                        activePackId = nextActive
                    } catch (t: Throwable) {
                        indexError = t
                    }
                }
            }
            if (indexError != null) {
                throw indexError!!
            }
            return Result.success(pack)
        } catch (t: Throwable) {
            // Lock-separated cleanup OUTSIDE lock so double-failure can safely record pending cleanup!
            if (movedToFinal) {
                cleanupManagedFileOutsideLock(finalName)
            } else {
                cleanupManagedFileOutsideLock(tmpName)
            }
            val err = when (t) {
                is LocalMBTilesError -> t
                else -> LocalMBTilesError.IOFailed(t.message ?: t.javaClass.simpleName)
            }
            return Result.failure(err)
        } finally {
            lock.withLock {
                inFlightManagedFileNames.remove(tmpName)
                inFlightManagedFileNames.remove(finalName)
            }
        }
    }

    fun selectActivePack(packId: String?): Result<LocalMBTilesPack?> {
        return lock.withLock {
            if (!_storageState.isHealthy) {
                return@withLock Result.failure(LocalMBTilesError.StorageProtected("索引异常，无法切换激活包"))
            }
            val target = if (packId == null) null else {
                packsById[packId] ?: return@withLock Result.failure(LocalMBTilesError.PackNotFound(packId))
            }
            try {
                persistIndexLocked(packsById, target?.id)
                activePackId = target?.id
                Result.success(target)
            } catch (t: Throwable) {
                Result.failure(LocalMBTilesError.IOFailed(t.message ?: t.javaClass.simpleName))
            }
        }
    }

    fun updateCoordinateSystem(packId: String, crs: MBTilesCoordinateSystem): Result<LocalMBTilesPack> {
        return lock.withLock {
            if (!_storageState.isHealthy) {
                return@withLock Result.failure(LocalMBTilesError.StorageProtected("索引异常，无法修改坐标系"))
            }
            val existing = packsById[packId] ?: return@withLock Result.failure(LocalMBTilesError.PackNotFound(packId))
            val updated = existing.copy(coordinateSystem = crs)
            val nextPacks = LinkedHashMap(packsById)
            nextPacks[packId] = updated
            try {
                persistIndexLocked(nextPacks, activePackId)
                packsById[packId] = updated
                Result.success(updated)
            } catch (t: Throwable) {
                Result.failure(LocalMBTilesError.IOFailed(t.message ?: t.javaClass.simpleName))
            }
        }
    }

    /**
     * Deletes a managed pack. If the physical file deletion fails, records it in `pending_cleanups.json`
     * and returns a failure so UI knows cleanup is pending (and quota still counts the file until retried!).
     */
    fun deletePack(packId: String): Result<Unit> {
        val fileNameToDelete: String = lock.withLock {
            if (!_storageState.isHealthy) {
                return Result.failure(LocalMBTilesError.StorageProtected("索引异常，禁止删除"))
            }
            val existing = packsById[packId] ?: return Result.failure(LocalMBTilesError.PackNotFound(packId))
            val nextPacks = LinkedHashMap(packsById)
            nextPacks.remove(packId)
            val nextActive = if (activePackId == packId) nextPacks.keys.firstOrNull() else activePackId
            try {
                persistIndexLocked(nextPacks, nextActive)
                packsById.clear()
                packsById.putAll(nextPacks)
                activePackId = nextActive
            } catch (t: Throwable) {
                return Result.failure(LocalMBTilesError.IOFailed("更新离线包索引失败：${t.message}"))
            }
            existing.managedFileName
        }

        val cleanupErr = cleanupManagedFileOutsideLock(fileNameToDelete)
        return if (cleanupErr != null) {
            Result.failure(LocalMBTilesError.IOFailed("索引已移除，但离线包文件删除失败（已登记待重试清理）：${cleanupErr.message}"))
        } else {
            Result.success(Unit)
        }
    }

    /**
     * Retries pending cleanups AND sweeps unmanaged orphan `.mbtiles`/`.tmp` files strictly inside [managedDir],
     * skipping any [inFlightManagedFileNames] and NEVER sweeping orphans when storage state is unhealthy!
     */
    fun retryPendingCleanups(): Int {
        val candidates = LinkedHashSet<String>()
        lock.withLock {
            candidates.addAll(pendingCleanupFileNames)
            if (_storageState.isHealthy) {
                val indexedNames = packsById.values.mapTo(HashSet()) { it.managedFileName }
                val entries = runCatching { fileSystem.contentsOfDirectory(managedDir) }.getOrNull().orEmpty()
                for (entry in entries) {
                    val name = entry.name
                    if (isValidManagedFileName(name) && name !in indexedNames && name !in inFlightManagedFileNames) {
                        candidates.add(name)
                    }
                }
            }
            candidates.removeAll(inFlightManagedFileNames)
        }

        var cleanedCount = 0
        for (fileName in candidates) {
            if (!isValidManagedFileName(fileName)) continue
            val stillInFlight = lock.withLock { fileName in inFlightManagedFileNames }
            if (stillInFlight) continue
            val f = File(managedDir, fileName)
            val removed = try {
                if (fileSystem.fileExists(f)) {
                    fileSystem.removeItem(f)
                }
                true
            } catch (t: Throwable) {
                TripPersistenceError.isFileNotFoundError(t)
            }
            if (removed) {
                cleanedCount += 1
                lock.withLock {
                    if (pendingCleanupFileNames.remove(fileName)) {
                        runCatching { persistPendingCleanupsLocked() }
                    }
                }
            }
        }
        return cleanedCount
    }

    /** Renders a quantized GCJ-02 dashboard cell from a local MBTiles pack using production Android Bitmap stitching. */
    fun renderTileForCell(
        pack: LocalMBTilesPack,
        cell: GeoCoordMath.QuantizedTileCell,
        sizePx: Int,
        styleMode: AndroidDarkMapTileManager.StyleMode
    ): LocalMBTilesRenderResult<Bitmap> = renderTileForCellGeneric(
        pack = pack,
        cell = cell,
        sizePx = sizePx,
        styleMode = styleMode,
        stitcher = AndroidBitmapMBTilesStitcher
    )

    /**
     * Core TMS/XYZ + WGS-84/GCJ-02 + zoom-fallback tile renderer (generic over [T] for full JVM testability).
     * NEVER initiates any network request on missing tiles!
     */
    fun <T : Any> renderTileForCellGeneric(
        pack: LocalMBTilesPack,
        cell: GeoCoordMath.QuantizedTileCell,
        sizePx: Int,
        styleMode: AndroidDarkMapTileManager.StyleMode,
        stitcher: MBTilesTileStitcher<T>
    ): LocalMBTilesRenderResult<T> {
        val file = packFile(pack) ?: return LocalMBTilesRenderResult.Missing("离线包受管路径无效")
        if (!file.exists() || !file.isFile) {
            return LocalMBTilesRenderResult.Missing("离线包文件不存在或已被移除")
        }

        // Convert GCJ-02 dashboard cell center to pack's native CRS
        val targetCoord: NavigationGeoPoint = when (pack.coordinateSystem) {
            MBTilesCoordinateSystem.WGS84_WEB_MERCATOR -> MBTilesCoordConverter.gcj02ToWgs84(cell.center)
            MBTilesCoordinateSystem.GCJ02_WEB_MERCATOR -> cell.center
        }

        val packBounds = pack.bounds
        if (packBounds != null && !packBounds.contains(targetCoord.latitude, targetCoord.longitude, marginDegrees = 0.02)) {
            return LocalMBTilesRenderResult.Missing("当前位置超出离线包「${pack.displayName}」覆盖范围")
        }

        val requestedZoom = cell.zoom
        if (requestedZoom !in MIN_LEGAL_ZOOM..MAX_LEGAL_ZOOM) {
            return LocalMBTilesRenderResult.Missing("请求的缩放层级 z$requestedZoom 超出合法范围（z$MIN_LEGAL_ZOOM–z$MAX_LEGAL_ZOOM）")
        }
        if (sizePx <= 0 || sizePx > MAX_RENDER_SIZE_PX) {
            return LocalMBTilesRenderResult.Missing("请求的视口尺寸 ${sizePx}px 超出安全上限")
        }

        val effectivePackMinZ = pack.minZoom.coerceIn(MIN_LEGAL_ZOOM, MAX_LEGAL_ZOOM)
        val effectivePackMaxZ = pack.maxZoom.coerceIn(MIN_LEGAL_ZOOM, MAX_LEGAL_ZOOM)
        if (effectivePackMinZ > effectivePackMaxZ) {
            return LocalMBTilesRenderResult.Missing("离线包「${pack.displayName}」缩放层级元数据无效")
        }

        // Bounded zoom fallback ONLY within [z - MAX_ZOOM_FALLBACK_DOWN .. z + MAX_ZOOM_FALLBACK_UP]
        // NEVER clamp e.g. z16 unconditionally to z22 (which would cause 256x256 SQL explosion!).
        val candidateZooms = buildList {
            if (requestedZoom in effectivePackMinZ..effectivePackMaxZ) add(requestedZoom)
            for (delta in 1..MAX_ZOOM_FALLBACK_DOWN) {
                val lower = requestedZoom - delta
                if (lower in effectivePackMinZ..effectivePackMaxZ && lower !in this) add(lower)
            }
            for (delta in 1..MAX_ZOOM_FALLBACK_UP) {
                val higher = requestedZoom + delta
                if (higher in effectivePackMinZ..effectivePackMaxZ && higher !in this) add(higher)
            }
        }
        if (candidateZooms.isEmpty()) {
            return LocalMBTilesRenderResult.Missing(
                "离线包「${pack.displayName}」层级范围（z${pack.minZoom}–z${pack.maxZoom}）与当前请求 z$requestedZoom 差距过大"
            )
        }

        val reader = try {
            dbOpener.openReadOnly(file)
        } catch (t: Throwable) {
            return LocalMBTilesRenderResult.Missing("无法打开离线包：${t.message ?: t.javaClass.simpleName}")
        }

        return reader.use { db ->
            for (sourceZoom in candidateZooms) {
                val zoomScale = Math.pow(2.0, (requestedZoom - sourceZoom).toDouble())
                val centerWorldAtSource = GeoCoordMath.latLngToWorldPx(targetCoord, sourceZoom)
                val halfSourcePx = (sizePx / zoomScale) * 0.5
                val minWx = centerWorldAtSource.x - halfSourcePx
                val maxWx = centerWorldAtSource.x + halfSourcePx
                val minWy = centerWorldAtSource.y - halfSourcePx
                val maxWy = centerWorldAtSource.y + halfSourcePx

                val maxTileIndex = (1 shl sourceZoom) - 1
                val minTx = floor(minWx / 256.0).toInt().coerceIn(0, maxTileIndex)
                val maxTx = floor((maxWx - 1e-6) / 256.0).toInt().coerceIn(0, maxTileIndex)
                val minTy = floor(minWy / 256.0).toInt().coerceIn(0, maxTileIndex)
                val maxTy = floor((maxWy - 1e-6) / 256.0).toInt().coerceIn(0, maxTileIndex)

                val gridCols = (maxTx - minTx + 1).toLong()
                val gridRows = (maxTy - minTy + 1).toLong()
                if (gridCols <= 0L || gridRows <= 0L || gridCols * gridRows > MAX_SUBTILE_QUERIES_PER_ZOOM.toLong()) {
                    continue
                }

                val centerTx = floor(centerWorldAtSource.x / 256.0).toInt().coerceIn(0, maxTileIndex)
                val centerTy = floor(centerWorldAtSource.y / 256.0).toInt().coerceIn(0, maxTileIndex)

                fun queryAndDecodeTile(tx: Int, ty: Int): T? {
                    val dbRow = when (pack.scheme) {
                        MBTilesScheme.TMS -> maxTileIndex - ty
                        MBTilesScheme.XYZ -> ty
                    }
                    val bytes = runCatching {
                        db.queryTileData(sourceZoom, tx, dbRow, MBTilesRasterHeaderInspector.MAX_SINGLE_TILE_BYTES)
                    }.getOrNull() ?: return null
                    val targetTileDisplayPx = max(64, (256.0 * zoomScale).toInt().coerceAtMost(sizePx))
                    return stitcher.decodeSubTile(bytes, targetTileDisplayPx, targetTileDisplayPx)
                }

                fun buildPlacement(tx: Int, ty: Int, payload: T): MBTilesTileStitcher.SubTilePlacement<T>? {
                    val tileLeft = tx * 256.0
                    val tileTop = ty * 256.0
                    val tileRight = tileLeft + 256.0
                    val tileBottom = tileTop + 256.0

                    val visLeft = max(tileLeft, minWx)
                    val visTop = max(tileTop, minWy)
                    val visRight = min(tileRight, maxWx)
                    val visBottom = min(tileBottom, maxWy)
                    if (visRight <= visLeft || visBottom <= visTop) return null

                    return MBTilesTileStitcher.SubTilePlacement(
                        payload = payload,
                        srcLeftFrac = ((visLeft - tileLeft) / 256.0).coerceIn(0.0, 1.0),
                        srcTopFrac = ((visTop - tileTop) / 256.0).coerceIn(0.0, 1.0),
                        srcRightFrac = ((visRight - tileLeft) / 256.0).coerceIn(0.0, 1.0),
                        srcBottomFrac = ((visBottom - tileTop) / 256.0).coerceIn(0.0, 1.0),
                        dstLeftPx = (visLeft - minWx) * zoomScale,
                        dstTopPx = (visTop - minWy) * zoomScale,
                        dstRightPx = (visRight - minWx) * zoomScale,
                        dstBottomPx = (visBottom - minWy) * zoomScale
                    )
                }

                // Early-exit on center tile miss BEFORE scanning any surrounding tiles!
                val centerDecoded = queryAndDecodeTile(centerTx, centerTy) ?: continue
                val centerPlacement = buildPlacement(centerTx, centerTy, centerDecoded)
                if (centerPlacement == null) {
                    stitcher.releaseSubTile(centerDecoded)
                    continue
                }

                val session = stitcher.beginComposite(sizePx, styleMode)
                if (session == null) {
                    stitcher.releaseSubTile(centerDecoded)
                    continue
                }

                var totalRequired = 1
                var hitCount = 1
                var compositeResult: T? = null
                try {
                    // Draw center tile and IMMEDIATELY release it so peak resident sub-tiles <= 1!
                    stitcher.drawSubTile(session, centerPlacement)
                    stitcher.releaseSubTile(centerDecoded)

                    var queriesExecuted = 1
                    outer@ for (tx in minTx..maxTx) {
                        for (ty in minTy..maxTy) {
                            if (tx == centerTx && ty == centerTy) continue
                            if (queriesExecuted >= MAX_SUBTILE_QUERIES_PER_ZOOM) break@outer
                            totalRequired += 1
                            queriesExecuted += 1
                            val decoded = queryAndDecodeTile(tx, ty) ?: continue
                            try {
                                val placement = buildPlacement(tx, ty, decoded)
                                if (placement != null) {
                                    stitcher.drawSubTile(session, placement)
                                    hitCount += 1
                                }
                            } finally {
                                stitcher.releaseSubTile(decoded)
                            }
                        }
                    }

                    compositeResult = stitcher.finishComposite(session, styleMode)
                } catch (_: Throwable) {
                    stitcher.abortComposite(session)
                    compositeResult = null
                }

                if (compositeResult != null) {
                    val missingSub = max(0, totalRequired - hitCount)
                    return@use LocalMBTilesRenderResult.Hit(
                        payload = compositeResult,
                        sourceZoom = sourceZoom,
                        usedZoomFallback = (sourceZoom != requestedZoom),
                        partialMissingSubTiles = missingSub
                    )
                }
            }
            LocalMBTilesRenderResult.Missing("离线包「${pack.displayName}」缺少当前区域 z$requestedZoom 瓦片")
        }
    }

    // --- Internal Persistence & Lock-Separated Cleanup ---

    private fun cleanupManagedFileOutsideLock(fileName: String): Throwable? {
        if (!isValidManagedFileName(fileName)) return null
        val target = File(managedDir, fileName)
        return try {
            if (fileSystem.fileExists(target)) {
                fileSystem.removeItem(target)
            }
            lock.withLock {
                if (pendingCleanupFileNames.remove(fileName)) {
                    runCatching { persistPendingCleanupsLocked() }
                }
            }
            null
        } catch (t: Throwable) {
            if (TripPersistenceError.isFileNotFoundError(t)) {
                lock.withLock {
                    if (pendingCleanupFileNames.remove(fileName)) {
                        runCatching { persistPendingCleanupsLocked() }
                    }
                }
                null
            } else {
                lock.withLock {
                    pendingCleanupFileNames.add(fileName)
                    runCatching { persistPendingCleanupsLocked() }
                }
                t
            }
        }
    }

    private fun persistIndexLocked(packs: Map<String, LocalMBTilesPack>, activeId: String?) {
        fileSystem.createDirectory(managedDir, fileProtection = true)
        val root = LinkedHashMap<String, Any?>()
        root["schemaVersion"] = INDEX_SCHEMA_VERSION
        root["activePackId"] = activeId
        root["packs"] = packs.values.map { p ->
            val m = LinkedHashMap<String, Any?>()
            m["id"] = p.id
            m["displayName"] = p.displayName
            m["managedFileName"] = p.managedFileName
            m["originalFileName"] = p.originalFileName
            m["fileSizeBytes"] = p.fileSizeBytes
            m["format"] = p.format.rawValue
            m["scheme"] = p.scheme.rawValue
            m["coordinateSystem"] = p.coordinateSystem.rawValue
            m["minZoom"] = p.minZoom
            m["maxZoom"] = p.maxZoom
            m["tileCount"] = p.tileCount
            p.bounds?.let { b ->
                m["bounds"] = mapOf(
                    "minLon" to b.minLon,
                    "minLat" to b.minLat,
                    "maxLon" to b.maxLon,
                    "maxLat" to b.maxLat
                )
            }
            m["importedAtSec"] = p.importedAtSec
            m
        }
        val bytes = MiniJson.stringify(root).toByteArray(Charsets.UTF_8)
        fileSystem.writeAtomic(bytes, indexFile, fileProtection = true)
    }

    private fun persistPendingCleanupsLocked() {
        fileSystem.createDirectory(managedDir, fileProtection = true)
        val root = mapOf("files" to pendingCleanupFileNames.toList())
        val bytes = MiniJson.stringify(root).toByteArray(Charsets.UTF_8)
        fileSystem.writeAtomic(bytes, pendingCleanupsFile, fileProtection = true)
    }

    @Suppress("UNCHECKED_CAST")
    private fun parseIndexStrict(raw: String): Pair<List<LocalMBTilesPack>, String?>? {
        val root = runCatching { TripJsonCodec.parseJsonObjectStrict(raw) }.getOrNull() ?: return null
        val schema = (root["schemaVersion"] as? Number)?.toInt() ?: return null
        if (schema != INDEX_SCHEMA_VERSION) return null
        val activeId = root["activePackId"] as? String
        val rawPacks = root["packs"] as? List<Any?> ?: return null
        val seenIds = HashSet<String>(rawPacks.size)
        val out = ArrayList<LocalMBTilesPack>(rawPacks.size)
        for (item in rawPacks) {
            val m = item as? Map<String, Any?> ?: return null
            val id = (m["id"] as? String)?.trim()?.takeIf { it.isNotEmpty() } ?: return null
            if (!seenIds.add(id)) return null
            val displayName = (m["displayName"] as? String)?.trim()?.takeIf { it.isNotEmpty() } ?: return null
            val managedFileName = (m["managedFileName"] as? String)?.trim() ?: return null
            if (!isValidManagedFileName(managedFileName)) return null
            val originalFileName = (m["originalFileName"] as? String) ?: managedFileName
            val fileSizeBytes = (m["fileSizeBytes"] as? Number)?.toLong() ?: return null
            val format = MBTilesRasterFormat.parse(m["format"] as? String) ?: return null
            val scheme = MBTilesScheme.fromRaw(m["scheme"] as? String)
            val crs = MBTilesCoordinateSystem.fromRaw(m["coordinateSystem"] as? String)
            val minZoom = (m["minZoom"] as? Number)?.toInt() ?: return null
            val maxZoom = (m["maxZoom"] as? Number)?.toInt() ?: return null
            val tileCount = (m["tileCount"] as? Number)?.toInt() ?: return null
            val importedAtSec = (m["importedAtSec"] as? Number)?.toDouble() ?: 0.0
            val boundsObj = m["bounds"] as? Map<String, Any?>
            val bounds = boundsObj?.let { b ->
                val minLon = (b["minLon"] as? Number)?.toDouble()
                val minLat = (b["minLat"] as? Number)?.toDouble()
                val maxLon = (b["maxLon"] as? Number)?.toDouble()
                val maxLat = (b["maxLat"] as? Number)?.toDouble()
                if (minLon != null && minLat != null && maxLon != null && maxLat != null) {
                    MBTilesBounds(minLon, minLat, maxLon, maxLat)
                } else null
            }
            out.add(
                LocalMBTilesPack(
                    id = id,
                    displayName = displayName,
                    managedFileName = managedFileName,
                    originalFileName = originalFileName,
                    fileSizeBytes = fileSizeBytes,
                    format = format,
                    scheme = scheme,
                    coordinateSystem = crs,
                    minZoom = minZoom,
                    maxZoom = maxZoom,
                    tileCount = tileCount,
                    bounds = bounds,
                    importedAtSec = importedAtSec
                )
            )
        }
        return out to activeId
    }

    companion object {
        const val DEFAULT_QUOTA_BYTES: Long = 2L * 1024L * 1024L * 1024L // 2 GiB
        const val DEFAULT_MIN_DISK_SAFETY_MARGIN_BYTES: Long = 128L * 1024L * 1024L // 128 MiB
        const val MIN_LEGAL_ZOOM: Int = 0
        const val MAX_LEGAL_ZOOM: Int = 22
        const val MAX_ZOOM_FALLBACK_DOWN: Int = 2
        const val MAX_ZOOM_FALLBACK_UP: Int = 1
        const val MAX_SUBTILE_QUERIES_PER_ZOOM: Int = 36
        const val MAX_RENDER_SIZE_PX: Int = 2048
        /**
         * Shared bounded SQL predicates using explicit `CAST(? AS INTEGER)` so Android `rawQuery` TEXT selectionArgs
         * compare numerically against `length(tile_data)` and NEVER load oversized BLOBs into CursorWindow!
         */
        const val SAMPLE_TILE_BOUNDED_SQL: String =
            "SELECT zoom_level, tile_column, tile_row, length(tile_data), " +
                "CASE WHEN length(tile_data) <= CAST(? AS INTEGER) THEN tile_data ELSE NULL END " +
                "FROM tiles WHERE tile_data IS NOT NULL LIMIT 1"
        const val TILE_DATA_BOUNDED_SQL: String =
            "SELECT length(tile_data), " +
                "CASE WHEN length(tile_data) <= CAST(? AS INTEGER) THEN tile_data ELSE NULL END " +
                "FROM tiles WHERE zoom_level = CAST(? AS INTEGER) AND tile_column = CAST(? AS INTEGER) AND tile_row = CAST(? AS INTEGER) LIMIT 1"
        private const val INDEX_SCHEMA_VERSION: Int = 1
        private const val INDEX_FILE_NAME: String = "index.json"
        private const val PENDING_CLEANUPS_FILE_NAME: String = "pending_cleanups.json"
        private val MANAGED_FILE_REGEX = Regex("^pack_[A-Za-z0-9_-]+\\.mbtiles(\\.tmp)?$")

        fun isValidManagedFileName(name: String): Boolean =
            !name.contains('/') && !name.contains('\\') && !name.contains("..") && MANAGED_FILE_REGEX.matches(name)
    }
}

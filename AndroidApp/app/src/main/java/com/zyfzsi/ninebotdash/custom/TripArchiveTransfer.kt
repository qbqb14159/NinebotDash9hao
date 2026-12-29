// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import org.w3c.dom.Element
import org.w3c.dom.Node
import java.io.ByteArrayInputStream
import java.io.File
import java.text.SimpleDateFormat
import java.time.Instant
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import javax.xml.parsers.DocumentBuilderFactory
import com.zyfzsi.ninebotdash.core.custom.CustomDiagLevel
import com.zyfzsi.ninebotdash.core.custom.CustomDiagModule
import com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticLogStore
import com.zyfzsi.ninebotdash.core.custom.RideAltitudeSource
import com.zyfzsi.ninebotdash.core.custom.RideElevationAccumulator
import kotlin.math.abs
import kotlin.math.max

/**
 * Cross-platform lossless backup bundle format (`.ndtrips.json`) shared 1:1 between iOS and Android.
 * Zero third-party ZIP dependency; plain UTF-8 JSON.
 */
data class TripBackupBundle(
    val bundleVersion: Int = CURRENT_BUNDLE_VERSION,
    val exportedAt: Double = System.currentTimeMillis() / 1000.0,
    val sourcePlatform: String = "android",
    val trips: List<RecordedTrip>,
    val deletedSessionIds: List<String> = emptyList()
) {
    companion object {
        const val CURRENT_BUNDLE_VERSION: Int = 1
    }
}

/**
 * Detailed result of importing JSON / `.ndtrips.json` / `.gpx` data into [TripRecorderStore].
 */
data class TripImportReport(
    val detectedFormat: String,
    val importedCount: Int = 0,
    val updatedCount: Int = 0,
    val skippedDuplicateCount: Int = 0,
    val skippedDeletedCount: Int = 0,
    val failedCount: Int = 0,
    val importedIds: List<String> = emptyList(),
    val errors: List<String> = emptyList()
) {
    val summaryText: String
        get() {
            val parts = mutableListOf<String>()
            if (importedCount > 0) parts.add("新增 $importedCount 条")
            if (updatedCount > 0) parts.add("更新 $updatedCount 条")
            if (skippedDuplicateCount > 0) parts.add("跳过重复 $skippedDuplicateCount 条")
            if (skippedDeletedCount > 0) parts.add("跳过已删除 $skippedDeletedCount 条")
            if (failedCount > 0) parts.add("失败 $failedCount 条")
            if (parts.isEmpty()) return "未导入任何新行程"
            return parts.joinToString(" · ")
        }
}

/**
 * Cross-platform import/export engine (1:1 port of iOS `TripArchiveTransfer`) supporting:
 * 1. Single [RecordedTrip] JSON (v1/v2 & legacy summary)
 * 2. Full [TripBackupBundle] JSON (`.ndtrips.json`)
 * 3. Standard external GPX 1.1 XML (`.gpx`)
 */
object TripArchiveTransfer {

    // MARK: - Export

    fun exportSingleTripJson(trip: RecordedTrip): ByteArray {
        return TripJsonCodec.encodeRecordedTrip(trip).toByteArray(Charsets.UTF_8)
    }

    @Throws(TripPersistenceError::class)
    fun exportSingleTripFile(
        trip: RecordedTrip,
        exportDir: File,
        fileSystem: TripFileSystem = DefaultTripFileSystem()
    ): File {
        return try {
            fileSystem.createDirectory(exportDir, fileProtection = false)
            val target = File(exportDir, TripExportFormatter.suggestedFileName(trip, "json"))
            val bytes = exportSingleTripJson(trip)
            fileSystem.writeAtomic(bytes, target, fileProtection = false)
            target
        } catch (t: Throwable) {
            throw TripPersistenceError.classify(t)
        }
    }

    @Throws(TripPersistenceError::class)
    fun exportBackupBundleJson(
        store: TripRecorderStore,
        includeTombstones: Boolean = true,
        sourcePlatform: String = "android",
        exportedAt: Double = System.currentTimeMillis() / 1000.0,
        sidecarStore: com.zyfzsi.ninebotdash.core.custom.RideTripSidecarStore? = null,
        manualMarkerStore: TripManualMarkerStore? = null,
        vehicleProfiles: Map<String, String>? = null,
        bundleVersion: Int = if (sidecarStore != null || manualMarkerStore != null || !vehicleProfiles.isNullOrEmpty()) {
            ExtendedTripBackupBundle.MAX_SUPPORTED_BUNDLE_VERSION
        } else {
            TripBackupBundle.CURRENT_BUNDLE_VERSION
        }
    ): ByteArray {
        if (sidecarStore != null || manualMarkerStore != null || !vehicleProfiles.isNullOrEmpty() || bundleVersion >= 2) {
            return BackupRestorePreviewEngine.exportExtendedBackupBundleJson(
                store = store,
                sidecarStore = sidecarStore,
                manualMarkerStore = manualMarkerStore,
                vehicleProfiles = vehicleProfiles,
                includeTombstones = includeTombstones,
                sourcePlatform = sourcePlatform,
                exportedAt = exportedAt,
                bundleVersion = bundleVersion
            )
        }
        val trips = store.loadAll()
        val tombstones = if (includeTombstones) {
            when (val tombOutcome = TripFolderSyncEngine.readLocalTombstonesOutcome(store.storageDir, store.underlyingFileSystem)) {
                is TripTombstoneReadOutcome.Loaded -> tombOutcome.sessionIds.sorted()
                is TripTombstoneReadOutcome.IOFailure -> throw tombOutcome.error
            }
        } else {
            emptyList()
        }
        val bundle = TripBackupBundle(
            bundleVersion = TripBackupBundle.CURRENT_BUNDLE_VERSION,
            exportedAt = exportedAt,
            sourcePlatform = sourcePlatform,
            trips = trips,
            deletedSessionIds = tombstones
        )
        return TripJsonCodec.encodeTripBackupBundle(bundle).toByteArray(Charsets.UTF_8)
    }

    @Throws(TripPersistenceError::class)
    fun exportBackupBundleFile(
        store: TripRecorderStore,
        exportDir: File,
        includeTombstones: Boolean = true,
        sourcePlatform: String = "android",
        exportedAt: Double = System.currentTimeMillis() / 1000.0,
        fileSystem: TripFileSystem = DefaultTripFileSystem(),
        sidecarStore: com.zyfzsi.ninebotdash.core.custom.RideTripSidecarStore? = null,
        manualMarkerStore: TripManualMarkerStore? = null,
        vehicleProfiles: Map<String, String>? = null,
        bundleVersion: Int = if (sidecarStore != null || manualMarkerStore != null || !vehicleProfiles.isNullOrEmpty()) {
            ExtendedTripBackupBundle.MAX_SUPPORTED_BUNDLE_VERSION
        } else {
            TripBackupBundle.CURRENT_BUNDLE_VERSION
        }
    ): File {
        return try {
            fileSystem.createDirectory(exportDir, fileProtection = false)
            val df = SimpleDateFormat("yyyyMMdd_HHmmss", Locale.US).apply {
                timeZone = TimeZone.getDefault()
            }
            val stamp = df.format(Date((exportedAt * 1000.0).toLong()))
            val target = File(exportDir, "NinebotDash_Backup_$stamp.ndtrips.json")
            val bytes = exportBackupBundleJson(
                store = store,
                includeTombstones = includeTombstones,
                sourcePlatform = sourcePlatform,
                exportedAt = exportedAt,
                sidecarStore = sidecarStore,
                manualMarkerStore = manualMarkerStore,
                vehicleProfiles = vehicleProfiles,
                bundleVersion = bundleVersion
            )
            fileSystem.writeAtomic(bytes, target, fileProtection = false)
            target
        } catch (t: Throwable) {
            throw TripPersistenceError.classify(t)
        }
    }

    // MARK: - Import

    fun importData(
        data: ByteArray,
        fileName: String? = null,
        store: TripRecorderStore,
        allowOverwrite: Boolean = false,
        outboxStore: TripSyncOutboxStore? = null,
        activeSyncScopeId: String? = null
    ): TripImportReport = importData(
        data = data,
        fileName = fileName,
        store = store,
        allowOverwrite = allowOverwrite,
        bindingState = TripCloudBindingState(initialScopeId = activeSyncScopeId),
        outboxStore = outboxStore
    )

    /**
     * Production binding-epoch-aware import entry point (R3-03).
     * - Snapshots [bindingState] at start and aborts immediately if the sync folder is switched or unbound mid-import.
     * - Strictly blocks active unpushed `SyncPendingDeletions/<scopeId>/` (`PREPARING` + `COMMITTED`) EVEN when `allowOverwrite = true`.
     * - Never mutates/rolls back `PREPARING` pending deletions during import.
     * - Allows `allowOverwrite = true` to override settled tombstones (`Deleted/` and `SyncConfirmedDeletions`).
     */
    fun importData(
        data: ByteArray,
        fileName: String? = null,
        store: TripRecorderStore,
        allowOverwrite: Boolean = false,
        bindingState: TripCloudBindingState,
        outboxStore: TripSyncOutboxStore? = null
    ): TripImportReport {
        if (data.isEmpty()) {
            return TripImportReport(
                detectedFormat = "unknown",
                failedCount = 1,
                errors = listOf("导入文件为空")
            )
        }

        val prefixLen = minOf(data.size, 64)
        val trimmedPrefix = String(data, 0, prefixLen, Charsets.UTF_8).trim()
        val ext = fileName?.substringAfterLast('.', "")?.lowercase(Locale.US).orEmpty()

        // 1. JSON path (TripBackupBundle or single RecordedTrip)
        if (trimmedPrefix.startsWith("{") || ext == "json") {
            val raw = runCatching { String(data, Charsets.UTF_8) }.getOrNull()
            if (raw != null) {
                val bundle = TripJsonCodec.decodeTripBackupBundle(raw)
                if (bundle != null && bundle.bundleVersion >= 1) {
                    return ingestTrips(
                        trips = bundle.trips,
                        detectedFormat = "backup_bundle",
                        store = store,
                        allowOverwrite = allowOverwrite,
                        bindingState = bindingState,
                        outboxStore = outboxStore
                    )
                }
                val singleTrip = TripRecorderStore.decodeValidTrip(data)
                if (singleTrip != null) {
                    return ingestTrips(
                        trips = listOf(singleTrip),
                        detectedFormat = "single_trip",
                        store = store,
                        allowOverwrite = allowOverwrite,
                        bindingState = bindingState,
                        outboxStore = outboxStore
                    )
                }
            }
            if (!trimmedPrefix.startsWith("<")) {
                return TripImportReport(
                    detectedFormat = "unknown",
                    failedCount = 1,
                    errors = listOf("JSON 解析失败或不符合 NinebotDash 行程/备份包格式")
                )
            }
        }

        // 2. GPX 1.1 XML path
        if (trimmedPrefix.startsWith("<") || ext == "gpx") {
            return GpxTripParser.parse(data, fileName).fold(
                onSuccess = { gpxTrip ->
                    ingestTrips(
                        trips = listOf(gpxTrip),
                        detectedFormat = "gpx",
                        store = store,
                        allowOverwrite = allowOverwrite,
                        bindingState = bindingState,
                        outboxStore = outboxStore
                    )
                },
                onFailure = { err ->
                    TripImportReport(
                        detectedFormat = "gpx",
                        failedCount = 1,
                        errors = listOf(err.message ?: "GPX XML 解析失败")
                    )
                }
            )
        }

        return TripImportReport(
            detectedFormat = "unknown",
            failedCount = 1,
            errors = listOf("不支持的文件格式（仅支持单条行程 JSON、.ndtrips.json 备份包或标准 GPX 文件）")
        )
    }

    private fun ingestTrips(
        trips: List<RecordedTrip>,
        detectedFormat: String,
        store: TripRecorderStore,
        allowOverwrite: Boolean,
        bindingState: TripCloudBindingState,
        outboxStore: TripSyncOutboxStore? = null
    ): TripImportReport {
        val initialBinding = bindingState.snapshot()
        if (initialBinding.isPendingResolution) {
            return TripImportReport(
                detectedFormat = detectedFormat,
                failedCount = max(1, trips.size),
                errors = listOf("同步文件夹尚未完成首次解析，请先完成同步初始化后再导入行程以防止误复活已删除行程")
            )
        }
        val activeSyncScopeId = initialBinding.scopeId

        val localTombstones = when (val tombOutcome = TripFolderSyncEngine.readLocalTombstonesOutcome(
            store.storageDir,
            store.underlyingFileSystem
        )) {
            is TripTombstoneReadOutcome.Loaded -> tombOutcome.sessionIds
            is TripTombstoneReadOutcome.IOFailure -> {
                return TripImportReport(
                    detectedFormat = detectedFormat,
                    failedCount = max(1, trips.size),
                    errors = listOf("读取本地删除标记失败，已中止导入以防止误复活已删行程：${tombOutcome.error.userFacingMessage}")
                )
            }
        }

        val settledDeletedIds = LinkedHashSet<String>(localTombstones)
        val activePendingDeletionIds = LinkedHashSet<String>()
        if (activeSyncScopeId != null) {
            val effectiveOutbox = outboxStore ?: TripSyncOutboxStore(store.storageDir, store.underlyingFileSystem)
            // R3-03: Read raw pending deletion entries WITHOUT mutating/rolling back live PREPARING transactions.
            // Both PREPARING and COMMITTED active pending deletions block import even when allowOverwrite=true.
            when (val pendingOutcome = effectiveOutbox.readPendingDeletionEntriesOutcome(activeSyncScopeId)) {
                is TripOutboxReadOutcome.Loaded -> activePendingDeletionIds.addAll(pendingOutcome.value.keys)
                is TripOutboxReadOutcome.IOFailure -> {
                    return TripImportReport(
                        detectedFormat = detectedFormat,
                        failedCount = max(1, trips.size),
                        errors = listOf("读取当前同步作用域待删队列失败，已中止导入以防止误复活已删行程：${pendingOutcome.error.userFacingMessage}")
                    )
                }
            }
            when (val confirmedOutcome = effectiveOutbox.readConfirmedDeletionsOutcome(activeSyncScopeId)) {
                is TripTombstoneReadOutcome.Loaded -> settledDeletedIds.addAll(confirmedOutcome.sessionIds)
                is TripTombstoneReadOutcome.IOFailure -> {
                    return TripImportReport(
                        detectedFormat = detectedFormat,
                        failedCount = max(1, trips.size),
                        errors = listOf("读取当前同步作用域已确认删除记录失败，已中止导入以防止误复活已删行程：${confirmedOutcome.error.userFacingMessage}")
                    )
                }
            }
        }

        if (bindingState.currentEpoch() != initialBinding.epoch) {
            return TripImportReport(
                detectedFormat = detectedFormat,
                failedCount = max(1, trips.size),
                errors = listOf("导入期间同步文件夹已切换或解绑，已中止导入以避免跨目录污染")
            )
        }

        var importedCount = 0
        var updatedCount = 0
        var skippedDuplicateCount = 0
        var skippedDeletedCount = 0
        var failedCount = 0
        val importedIds = mutableListOf<String>()
        val errors = mutableListOf<String>()

        for (trip in trips) {
            if (bindingState.currentEpoch() != initialBinding.epoch) {
                failedCount += 1
                errors.add("导入期间同步文件夹已切换或解绑，已中止剩余行程导入(${trip.id})")
                break
            }

            if (!TripRecorderStore.isValidRecordedTrip(trip)) {
                failedCount += 1
                errors.add("行程字段校验失败（id: ${trip.id}）")
                continue
            }

            // R3-03: Active unpushed pending deletions (PREPARING + COMMITTED) are NEVER overridden by allowOverwrite=true.
            if (trip.id in activePendingDeletionIds) {
                skippedDeletedCount += 1
                continue
            }

            if (trip.id in settledDeletedIds && !allowOverwrite) {
                skippedDeletedCount += 1
                continue
            }

            when (val outcome = store.findValidFormalTrip(trip.id)) {
                is TripFileReadOutcome.Valid -> {
                    val shouldOverwrite = if (detectedFormat == "gpx") {
                        allowOverwrite
                    } else {
                        allowOverwrite || TripFolderSyncEngine.compareFreshness(trip, outcome.value) > 0
                    }
                    if (shouldOverwrite) {
                        if (bindingState.currentEpoch() != initialBinding.epoch) {
                            failedCount += 1
                            errors.add("导入期间同步文件夹已切换或解绑，已中止写入(${trip.id})")
                            break
                        }
                        try {
                            store.save(trip, bypassMinimumDistance = true)
                            updatedCount += 1
                            importedIds.add(trip.id)
                        } catch (t: Throwable) {
                            failedCount += 1
                            val err = t.message ?: t.javaClass.simpleName
                            errors.add("更新行程失败(${trip.id}): $err")
                            CustomDiagnosticLogStore.shared.log(
                                CustomDiagLevel.WARN,
                                CustomDiagModule.TRIP_IO,
                                "trip_import_item_failed",
                                kv = mapOf("format" to detectedFormat, "stage" to "update", "error" to err)
                            )
                        }
                    } else {
                        skippedDuplicateCount += 1
                    }
                }

                is TripFileReadOutcome.NotFound -> {
                    if (detectedFormat == "gpx") {
                        val legacyId = GpxDeterministicFingerprint.legacyV1SessionIdFromTrackPoints(trip.trackPoints)
                        if (legacyId != null && legacyId != trip.id) {
                            val legacyOutcome = store.findValidFormalTrip(legacyId)
                            if (legacyOutcome is TripFileReadOutcome.Valid &&
                                GpxDeterministicFingerprint.matchesSameTrajectory(trip, legacyOutcome.value)
                            ) {
                                if (allowOverwrite) {
                                    if (bindingState.currentEpoch() != initialBinding.epoch) {
                                        failedCount += 1
                                        errors.add("导入期间同步文件夹已切换或解绑，已中止写入($legacyId)")
                                        break
                                    }
                                    try {
                                        val updatedLegacy = trip.copy(summary = trip.summary.copy(id = legacyId))
                                        store.save(updatedLegacy, bypassMinimumDistance = true)
                                        updatedCount += 1
                                        importedIds.add(legacyId)
                                    } catch (t: Throwable) {
                                        failedCount += 1
                                        errors.add("更新行程失败($legacyId): ${t.message ?: t.javaClass.simpleName}")
                                    }
                                } else {
                                    skippedDuplicateCount += 1
                                }
                                continue
                            }
                        }
                    }
                    if (bindingState.currentEpoch() != initialBinding.epoch) {
                        failedCount += 1
                        errors.add("导入期间同步文件夹已切换或解绑，已中止写入(${trip.id})")
                        break
                    }
                    try {
                        store.save(trip, bypassMinimumDistance = true)
                        importedCount += 1
                        importedIds.add(trip.id)
                    } catch (t: Throwable) {
                        failedCount += 1
                        val err = t.message ?: t.javaClass.simpleName
                        errors.add("保存行程失败(${trip.id}): $err")
                        CustomDiagnosticLogStore.shared.log(
                            CustomDiagLevel.WARN,
                            CustomDiagModule.TRIP_IO,
                            "trip_import_item_failed",
                            kv = mapOf("format" to detectedFormat, "stage" to "save", "error" to err)
                        )
                    }
                }

                is TripFileReadOutcome.Corrupted -> {
                    if (allowOverwrite) {
                        if (bindingState.currentEpoch() != initialBinding.epoch) {
                            failedCount += 1
                            errors.add("导入期间同步文件夹已切换或解绑，已中止写入(${trip.id})")
                            break
                        }
                        try {
                            store.save(trip, bypassMinimumDistance = true)
                            importedCount += 1
                            importedIds.add(trip.id)
                        } catch (t: Throwable) {
                            failedCount += 1
                            val err = t.message ?: t.javaClass.simpleName
                            errors.add("覆盖损坏行程失败(${trip.id}): $err")
                            CustomDiagnosticLogStore.shared.log(
                                CustomDiagLevel.WARN,
                                CustomDiagModule.TRIP_IO,
                                "trip_import_item_failed",
                                kv = mapOf("format" to detectedFormat, "stage" to "overwrite_corrupted", "error" to err)
                            )
                        }
                    } else {
                        failedCount += 1
                        errors.add("本地行程文件已损坏，已跳过盲覆盖以保留现场(${trip.id}): ${outcome.reason}")
                        CustomDiagnosticLogStore.shared.log(
                            CustomDiagLevel.WARN,
                            CustomDiagModule.TRIP_IO,
                            "trip_import_item_failed",
                            kv = mapOf("format" to detectedFormat, "stage" to "corrupted_conflict", "error" to outcome.reason)
                        )
                    }
                }

                is TripFileReadOutcome.IOFailure -> {
                    failedCount += 1
                    errors.add("读取本地行程冲突状态失败(${trip.id}): ${outcome.error.userFacingMessage}")
                    CustomDiagnosticLogStore.shared.log(
                        CustomDiagLevel.WARN,
                        CustomDiagModule.TRIP_IO,
                        "trip_import_item_failed",
                        kv = mapOf("format" to detectedFormat, "stage" to "conflict_check", "error" to outcome.error.userFacingMessage)
                    )
                }
            }
        }

        CustomDiagnosticLogStore.shared.log(
            if (failedCount > 0) CustomDiagLevel.WARN else CustomDiagLevel.INFO,
            CustomDiagModule.TRIP_IO,
            "trip_import_completed",
            kv = mapOf(
                "format" to detectedFormat,
                "imported" to importedCount.toString(),
                "updated" to updatedCount.toString(),
                "skippedDup" to skippedDuplicateCount.toString(),
                "skippedDel" to skippedDeletedCount.toString(),
                "failed" to failedCount.toString()
            )
        )

        return TripImportReport(
            detectedFormat = detectedFormat,
            importedCount = importedCount,
            updatedCount = updatedCount,
            skippedDuplicateCount = skippedDuplicateCount,
            skippedDeletedCount = skippedDeletedCount,
            failedCount = failedCount,
            importedIds = importedIds,
            errors = errors
        )
    }
}

/**
 * Pure JDK DOM GPX 1.1 XML parser (works identically in Android runtime & JVM JUnit tests).
 * Exact 1:1 parity with iOS `GPXTripParser` (including deterministic FNV-1a 64-bit session ID).
 */
private object GpxTripParser {
    private data class RawPoint(
        val lat: Double,
        val lon: Double,
        val ele: Double = 0.0,
        val hasEle: Boolean = false,
        val time: Double? = null,
        val speedKmh: Double? = null,
        val powerWatts: Double? = null,
        val cellDeltaMv: Int? = null,
        val voltageV: Double? = null,
        val currentA: Double? = null,
        val socPercent: Int? = null,
        val gearRaw: Int? = null,
        val segmentIndex: Int = 0
    )

    fun parse(data: ByteArray, fileName: String?): Result<RecordedTrip> {
        val doc = try {
            val factory = DocumentBuilderFactory.newInstance().apply {
                isNamespaceAware = false
                runCatching { setFeature("http://apache.org/xml/features/disallow-doctype-decl", true) }
                runCatching { setFeature("http://xml.org/sax/features/external-general-entities", false) }
                runCatching { setFeature("http://xml.org/sax/features/external-parameter-entities", false) }
            }
            factory.newDocumentBuilder().parse(ByteArrayInputStream(data))
        } catch (_: Throwable) {
            return Result.failure(IllegalArgumentException("GPX XML 解析失败"))
        }

        var metadataNote: String? = null
        var metadataTitle: String? = null
        val metadataNodes = doc.getElementsByTagName("metadata")
        if (metadataNodes.length > 0) {
            val metaEl = metadataNodes.item(0) as? Element
            if (metaEl != null) {
                walkElements(metaEl) { el ->
                    val local = stripNamespace(el.tagName)
                    val text = el.textContent?.trim().orEmpty()
                    if (local == "note" && text.isNotEmpty() && metadataNote == null) {
                        metadataNote = text
                    } else if (local == "name" && text.isNotEmpty() && metadataTitle == null) {
                        metadataTitle = text
                    }
                }
            }
        }

        val rawPoints = ArrayList<RawPoint>()
        val trksegNodes = doc.getElementsByTagName("trkseg")
        if (trksegNodes.length > 0) {
            for (segIdx in 0 until trksegNodes.length) {
                val segEl = trksegNodes.item(segIdx) as? Element ?: continue
                val segTrkpts = segEl.getElementsByTagName("trkpt")
                for (i in 0 until segTrkpts.length) {
                    val el = segTrkpts.item(i) as? Element ?: continue
                    parseTrkptElement(el, segmentIndex = segIdx)?.let { rawPoints.add(it) }
                }
            }
        } else {
            val trkptNodes = doc.getElementsByTagName("trkpt")
            for (i in 0 until trkptNodes.length) {
                val el = trkptNodes.item(i) as? Element ?: continue
                parseTrkptElement(el, segmentIndex = 0)?.let { rawPoints.add(it) }
            }
        }

        if (rawPoints.isEmpty()) {
            return Result.failure(IllegalArgumentException("GPX 文件中未找到有效的经纬度轨迹点"))
        }

        return Result.success(buildRecordedTrip(rawPoints, metadataNote, metadataTitle, fileName))
    }

    private fun parseTrkptElement(el: Element, segmentIndex: Int): RawPoint? {
        val lat = el.getAttribute("lat").toDoubleOrNull() ?: return null
        val lon = el.getAttribute("lon").toDoubleOrNull() ?: return null
        if (!TripGeoMath.isValidCoordinate(lat, lon)) return null

        var ele = 0.0
        var hasEle = false
        var time: Double? = null
        var speedKmh: Double? = null
        var powerWatts: Double? = null
        var cellDeltaMv: Int? = null
        var voltageV: Double? = null
        var currentA: Double? = null
        var socPercent: Int? = null
        var gearRaw: Int? = null

        walkElements(el) { child ->
            val local = stripNamespace(child.tagName)
            val text = child.textContent?.trim().orEmpty()
            if (text.isEmpty()) return@walkElements
            when (local) {
                "ele" -> text.toDoubleOrNull()?.takeIf { it.isFinite() }?.let {
                    ele = it
                    hasEle = true
                }
                "time" -> parseIso8601(text)?.let { time = it }
                "speed_kmh" -> text.toDoubleOrNull()?.takeIf { it.isFinite() && it >= 0.0 }?.let {
                    speedKmh = it
                }
                "power_w" -> text.toDoubleOrNull()?.takeIf { it.isFinite() }?.let {
                    powerWatts = it
                }
                "cell_delta_mv" -> text.toIntOrNull()?.takeIf { it >= 0 }?.let {
                    cellDeltaMv = it
                }
                "voltage_v" -> text.toDoubleOrNull()?.takeIf { it.isFinite() }?.let {
                    voltageV = it
                }
                "current_a" -> text.toDoubleOrNull()?.takeIf { it.isFinite() }?.let {
                    currentA = it
                }
                "soc_pct" -> text.toIntOrNull()?.let { socPercent = it }
                "gear_raw" -> text.toIntOrNull()?.let { gearRaw = it }
            }
        }

        return RawPoint(
            lat = lat,
            lon = lon,
            ele = ele,
            hasEle = hasEle,
            time = time,
            speedKmh = speedKmh,
            powerWatts = powerWatts,
            cellDeltaMv = cellDeltaMv,
            voltageV = voltageV,
            currentA = currentA,
            socPercent = socPercent,
            gearRaw = gearRaw,
            segmentIndex = segmentIndex
        )
    }

    private fun buildRecordedTrip(
        rawPoints: List<RawPoint>,
        metadataNote: String?,
        metadataTitle: String?,
        fileName: String?
    ): RecordedTrip {
        val fallbackStart = System.currentTimeMillis() / 1000.0 - rawPoints.size
        val resolvedTimestamps = resolveTimestamps(rawPoints.map { it.time }, fallbackStart)

        val trackPoints = ArrayList<TripTrackPoint>(rawPoints.size)
        var totalDistanceMeters = 0.0
        var movingDurationSec = 0.0
        var maxSpeedKmh = 0.0
        var peakPowerW = 0.0
        var peakRegenW = 0.0
        var maxCellDeltaMv: Int? = null
        val elevAccumulator = RideElevationAccumulator(
            hysteresisOverrideMeters = RideElevationAccumulator.DEFAULT_ELEVATION_HYSTERESIS_METERS,
            maxContinuousGapSec = 120.0
        )

        var prevLat = 0.0
        var prevLon = 0.0
        var prevTs = 0.0
        var prevSegmentIndex: Int? = null
        var hasPrev = false

        rawPoints.forEachIndexed { idx, raw ->
            val ts = resolvedTimestamps[idx]
            if (prevSegmentIndex != null && prevSegmentIndex != raw.segmentIndex) {
                hasPrev = false
                elevAccumulator.breakContinuity()
            }
            prevSegmentIndex = raw.segmentIndex
            var speedKmh = raw.speedKmh ?: 0.0

            if (hasPrev) {
                val segMeters = TripGeoMath.haversineMeters(prevLat, prevLon, raw.lat, raw.lon)
                val dt = max(0.0, ts - prevTs)
                if (segMeters < 5000.0) {
                    totalDistanceMeters += segMeters
                }
                if (raw.speedKmh == null && dt > 0.2) {
                    val derived = (segMeters / dt) * 3.6
                    if (derived.isFinite() && derived <= 160.0) {
                        speedKmh = derived
                    }
                }
                if (speedKmh >= 2.0 && dt > 0.0 && dt <= 60.0) {
                    movingDurationSec += dt
                }
            }

            val eleValid = raw.hasEle && raw.ele.isFinite() && abs(raw.ele) > 0.01
            elevAccumulator.ingest(
                altitudeMeters = if (eleValid) raw.ele else null,
                source = if (eleValid) RideAltitudeSource.GPS else RideAltitudeSource.UNKNOWN,
                speedKmh = speedKmh,
                timestamp = ts,
                treatZeroAsInvalid = true
            )

            if (speedKmh > maxSpeedKmh) maxSpeedKmh = speedKmh
            raw.powerWatts?.let { p ->
                if (p > peakPowerW) peakPowerW = p
                if (p < 0.0 && (-p) > peakRegenW) peakRegenW = -p
            }
            raw.cellDeltaMv?.let { dmv ->
                maxCellDeltaMv = max(maxCellDeltaMv ?: 0, dmv)
            }

            trackPoints.add(
                TripTrackPoint(
                    timestamp = ts,
                    latitude = raw.lat,
                    longitude = raw.lon,
                    altitudeMeters = raw.ele,
                    speedKmh = speedKmh,
                    powerWatts = raw.powerWatts,
                    cellDeltaMv = raw.cellDeltaMv,
                    voltageV = raw.voltageV,
                    currentA = raw.currentA,
                    socPercent = raw.socPercent,
                    gearRaw = raw.gearRaw
                )
            )
            prevLat = raw.lat
            prevLon = raw.lon
            prevTs = ts
            hasPrev = true
        }
        val hasElevation = elevAccumulator.validSampleCount > 0
        val elevationGain = elevAccumulator.gainMeters
        val elevationLoss = elevAccumulator.lossMeters

        val startedAt = trackPoints.first().timestamp
        val endedAt = max(startedAt, trackPoints.last().timestamp)
        val durationSec = max(0.0, endedAt - startedAt)
        val distanceKm = totalDistanceMeters / 1000.0
        val avgSpeedKmh = if (durationSec >= 1.0) distanceKm / (durationSec / 3600.0) else 0.0
        val movingAvg = if (movingDurationSec >= 1.0) distanceKm / (movingDurationSec / 3600.0) else null

        val startSoc = trackPoints.firstOrNull { it.socPercent != null }?.socPercent
        val endSoc = trackPoints.lastOrNull { it.socPercent != null }?.socPercent
        val startVoltage = trackPoints.firstOrNull { it.voltageV != null }?.voltageV
        val endVoltage = trackPoints.lastOrNull { it.voltageV != null }?.voltageV

        val sessionId = GpxDeterministicFingerprint.sessionId(
            rawPoints.map { pt ->
                GpxDeterministicFingerprint.Point(
                    latitude = pt.lat,
                    longitude = pt.lon,
                    altitudeMeters = if (pt.hasEle) pt.ele else null,
                    timestamp = pt.time
                )
            }
        )

        val resolvedNote = when {
            !metadataNote.isNullOrEmpty() -> metadataNote
            !metadataTitle.isNullOrEmpty() -> "GPX 导入：$metadataTitle"
            !fileName.isNullOrEmpty() -> "GPX 导入：$fileName"
            else -> "外部 GPX 导入"
        }

        val summary = CustomTripArchiveSummary(
            id = sessionId,
            startedAt = startedAt,
            endedAt = endedAt,
            distanceKm = distanceKm,
            durationSec = durationSec,
            maxSpeedKmh = maxSpeedKmh,
            avgSpeedKmh = avgSpeedKmh,
            peakPowerWatts = peakPowerW,
            peakRegenWatts = peakRegenW,
            consumedWh = 0.0,
            regenWh = 0.0,
            avgWhPerKm = null,
            maxCellDeltaMv = maxCellDeltaMv,
            maxCellTempC = null,
            maxMosTempC = null,
            archiveReason = "gpx_import",
            movingDurationSec = if (movingDurationSec > 0.0) movingDurationSec else null,
            movingAvgSpeedKmh = movingAvg,
            elevationGainMeters = if (hasElevation) elevationGain else null,
            elevationLossMeters = if (hasElevation) elevationLoss else null,
            startSocPercent = startSoc,
            endSocPercent = endSoc,
            startVoltageV = startVoltage,
            endVoltageV = endVoltage,
            peakDischargeCurrentA = null,
            peakChargeCurrentA = null,
            minFrontTireBar = null,
            minRearTireBar = null,
            weatherText = null,
            ambientTempC = null,
            bmsConsumedAhDelta = null,
            note = resolvedNote,
            updatedAt = endedAt
        )
        val segmentDescriptors = TripSegmentDescriptor.buildFromSegmentIds(
            points = trackPoints,
            segmentIds = rawPoints.map { it.segmentIndex }
        )
        return RecordedTrip(
            schemaVersion = RecordedTrip.CURRENT_SCHEMA_VERSION,
            summary = summary,
            trackPoints = trackPoints,
            segments = segmentDescriptors
        )
    }

    private fun resolveTimestamps(rawTimes: List<Double?>, fallbackStart: Double): DoubleArray {
        val out = DoubleArray(rawTimes.size)
        if (rawTimes.isEmpty()) return out
        val firstTimedIdx = rawTimes.indexOfFirst { it != null && it.isFinite() }
        if (firstTimedIdx < 0) {
            for (i in rawTimes.indices) out[i] = fallbackStart + i.toDouble()
            return out
        }
        val firstTime = rawTimes[firstTimedIdx]!!
        for (i in 0 until firstTimedIdx) {
            out[i] = firstTime - (firstTimedIdx - i).toDouble()
        }
        var lastTimedIdx = firstTimedIdx
        out[firstTimedIdx] = firstTime
        var i = firstTimedIdx + 1
        while (i < rawTimes.size) {
            val t = rawTimes[i]
            if (t != null && t.isFinite()) {
                out[i] = t
                lastTimedIdx = i
                i += 1
            } else {
                var nextTimedIdx = i + 1
                while (nextTimedIdx < rawTimes.size) {
                    val nt = rawTimes[nextTimedIdx]
                    if (nt != null && nt.isFinite()) break
                    nextTimedIdx += 1
                }
                val prevTime = out[lastTimedIdx]
                val nextTime = if (nextTimedIdx < rawTimes.size) rawTimes[nextTimedIdx] else null
                if (nextTime != null && nextTime.isFinite() && nextTime > prevTime) {
                    val span = (nextTimedIdx - lastTimedIdx).toDouble()
                    for (j in i until nextTimedIdx) {
                        out[j] = prevTime + (nextTime - prevTime) * (j - lastTimedIdx).toDouble() / span
                    }
                } else {
                    for (j in i until nextTimedIdx) {
                        out[j] = prevTime + (j - lastTimedIdx).toDouble()
                    }
                }
                i = nextTimedIdx
            }
        }
        return out
    }

    private fun walkElements(parent: Element, visitor: (Element) -> Unit) {
        val children = parent.childNodes
        for (i in 0 until children.length) {
            val node = children.item(i)
            if (node.nodeType == Node.ELEMENT_NODE && node is Element) {
                visitor(node)
                walkElements(node, visitor)
            }
        }
    }

    private fun stripNamespace(tagName: String): String {
        val idx = tagName.lastIndexOf(':')
        return if (idx >= 0 && idx + 1 < tagName.length) {
            tagName.substring(idx + 1).lowercase(Locale.US)
        } else {
            tagName.lowercase(Locale.US)
        }
    }

    private fun parseIso8601(raw: String): Double? {
        runCatching {
            val inst = Instant.parse(raw)
            return inst.epochSecond + inst.nano / 1_000_000_000.0
        }
        val patterns = listOf(
            "yyyy-MM-dd'T'HH:mm:ss.SSSXXX",
            "yyyy-MM-dd'T'HH:mm:ssXXX",
            "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'",
            "yyyy-MM-dd'T'HH:mm:ss'Z'"
        )
        for (pattern in patterns) {
            val parsed = runCatching {
                val fmt = SimpleDateFormat(pattern, Locale.US).apply {
                    timeZone = TimeZone.getTimeZone("UTC")
                }
                fmt.parse(raw)?.time
            }.getOrNull()
            if (parsed != null) return parsed / 1000.0
        }
        return null
    }

}

/**
 * Deterministic cross-platform GPX session ID generator (1:1 parity with iOS `GPXDeterministicFingerprint`).
 * - When all points have explicit `<time>`, preserves v1 format `%.5f_%.5f_%.0f_%.0f_%d`.
 * - When any point lacks `<time>`, computes a wall-clock-independent v2 trajectory fingerprint
 *   `v2|n=<count>|lat5,lon5,ele1,time3;...` using FNV-1a 64-bit so repeated imports are 100% idempotent.
 */
object GpxDeterministicFingerprint {
    data class Point(
        val latitude: Double,
        val longitude: Double,
        val altitudeMeters: Double? = null,
        val timestamp: Double? = null
    )

    private fun formatFixedHalfEven(value: Double, decimals: Int): String {
        val clean = if (!value.isFinite() || value == 0.0) 0.0 else value
        return java.math.BigDecimal.valueOf(clean)
            .setScale(decimals, java.math.RoundingMode.HALF_EVEN)
            .toPlainString()
    }

    fun sessionId(points: List<Point>): String {
        if (points.isEmpty()) {
            return "gpx-empty"
        }
        val raw = buildString(points.size * 36 + 16) {
            append("v2|n=").append(points.size).append('|')
            points.forEachIndexed { idx, pt ->
                if (idx > 0) append(';')
                val latStr = formatFixedHalfEven(pt.latitude, 5)
                val lonStr = formatFixedHalfEven(pt.longitude, 5)
                val eleStr = pt.altitudeMeters?.takeIf { it.isFinite() }?.let { formatFixedHalfEven(it, 1) } ?: ""
                val timeStr = pt.timestamp?.takeIf { it.isFinite() }?.let { formatFixedHalfEven(it, 3) } ?: ""
                append(latStr).append(',').append(lonStr).append(',').append(eleStr).append(',').append(timeStr)
            }
        }
        return "gpx-${fnv1a64Hex(raw)}"
    }

    fun legacyV1SessionId(points: List<Point>): String? {
        if (points.isEmpty()) return null
        if (!points.all { it.timestamp != null && it.timestamp.isFinite() }) return null
        val first = points.first()
        val startedAt = first.timestamp!!
        val endedAt = max(startedAt, points.last().timestamp!!)
        val legacy = String.format(
            Locale.US,
            "%.5f_%.5f_%.0f_%.0f_%d",
            first.latitude,
            first.longitude,
            startedAt,
            endedAt,
            points.size
        )
        return "gpx-${fnv1a64Hex(legacy)}"
    }

    fun legacyV1SessionIdFromTrackPoints(points: List<TripTrackPoint>): String? {
        return legacyV1SessionId(
            points.map {
                Point(
                    latitude = it.latitude,
                    longitude = it.longitude,
                    altitudeMeters = it.altitudeMeters,
                    timestamp = it.timestamp
                )
            }
        )
    }

    fun matchesSameTrajectory(a: RecordedTrip, b: RecordedTrip): Boolean {
        if (a.trackPoints.size != b.trackPoints.size || a.trackPoints.isEmpty()) return false
        for (i in a.trackPoints.indices) {
            val pa = a.trackPoints[i]
            val pb = b.trackPoints[i]
            if (abs(pa.latitude - pb.latitude) > 1e-5) return false
            if (abs(pa.longitude - pb.longitude) > 1e-5) return false
            if (abs(pa.altitudeMeters - pb.altitudeMeters) > 0.15) return false
            if (abs(pa.timestamp - pb.timestamp) > 0.002) return false
        }
        return true
    }

    internal fun fnv1a64Hex(input: String): String {
        var hash: ULong = 0xcbf29ce484222325uL
        for (b in input.toByteArray(Charsets.UTF_8)) {
            hash = hash xor (b.toUByte().toULong())
            hash *= 0x100000001b3uL
        }
        return hash.toString(16).padStart(16, '0')
    }
}

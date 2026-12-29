// Copyright (c) 2026 Fancy (zyfzsi) <https://github.com/zyfzsi/NinebotDash>
// SPDX-License-Identifier: GPL-3.0-only
// Licensed under the GNU General Public License v3.0 with additional terms under Section 7 (see NOTICE).

package com.zyfzsi.ninebotdash.renderer.hottheme

import android.content.Context
import com.zyfzsi.ninebotdash.core.hottheme.*
import com.zyfzsi.ninebotdash.core.telemetry.DashboardTheme
import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySnapshot
import com.zyfzsi.ninebotdash.renderer.*
import com.zyfzsi.ninebotdash.renderer.generated.PowerFXState
import com.zyfzsi.ninebotdash.renderer.generated.ReactiveThemeState
import java.io.File
import java.util.UUID

/**
 * Thread-safe sandbox storage and in-memory [FluxModuleInstance] cache for Android hot-loaded themes.
 */
class AndroidHotThemeStore(private val baseDir: File) {
    constructor(context: Context) : this(File(context.applicationContext.filesDir, "hot_themes"))

    companion object {
        private const val TX_NAMESPACE_NAME = ".tx"
        private const val TX_ID_FILE_NAME = ".install_tx_id"
    }

    private val lock = Any()
    private val txRootDir = File(baseDir, TX_NAMESPACE_NAME)
    private val txStagingRootDir = File(txRootDir, "staging")
    private val txBackupsRootDir = File(txRootDir, "backups")
    private val indexFile = File(baseDir, "installed_index.json")
    private val indexBackupFile = File(txRootDir, "index.bak")
    private val indexTmpFile = File(txRootDir, "index.tmp")
    private val installedMap = LinkedHashMap<String, InstalledHotTheme>()
    private val installedOrder = ArrayList<String>()
    private val runtimeInstances = HashMap<String, FluxModuleInstance>()
    private val lastErrors = HashMap<String, String>()
    private val assetFileCache = HashMap<String, Map<String, File>>()

    var onChange: ((String) -> Unit)? = null

    /** Optional test-only fault hooks for transactional failure & crash-recovery verification. */
    internal var faultBeforeStagingWrite: (() -> Unit)? = null
    internal var faultBeforeBackupMove: (() -> Unit)? = null
    internal var faultBeforeTargetMove: (() -> Unit)? = null
    internal var faultBeforeIndexCommit: (() -> Unit)? = null

    init {
        baseDir.mkdirs()
        txStagingRootDir.mkdirs()
        txBackupsRootDir.mkdirs()
        recoverPendingTransactionsOnStartup()
        loadIndexFromDisk()
    }

    fun installedThemes(): List<InstalledHotTheme> = synchronized(lock) {
        installedOrder.mapNotNull { installedMap[it] }
    }

    fun installedTheme(installId: String): InstalledHotTheme? = synchronized(lock) {
        installedMap[installId]
    }

    fun isInstalled(installId: String): Boolean = synchronized(lock) {
        installedMap.containsKey(installId)
    }

    fun descriptorFor(selection: ThemeSelection): AnyThemeDescriptor = when (selection) {
        is ThemeSelection.Builtin -> AnyThemeDescriptor.fromBuiltin(selection.theme)
        is ThemeSelection.Hot -> installedTheme(selection.installId)
            ?.let { AnyThemeDescriptor.fromHot(it) }
            ?: AnyThemeDescriptor.fromBuiltin(DashboardTheme.CYBER_SPORT)
    }

    fun allDescriptors(updateVersions: Map<String, String> = emptyMap()): List<AnyThemeDescriptor> {
        val list = ArrayList<AnyThemeDescriptor>()
        DashboardTheme.entries.forEach { list.add(AnyThemeDescriptor.fromBuiltin(it)) }
        for (item in installedThemes()) {
            val upd = updateVersions[item.installId]
            list.add(AnyThemeDescriptor.fromHot(item, hasUpdate = upd != null, availableUpdateVersion = upd))
        }
        return list
    }

    fun lastRuntimeError(installId: String): String? = synchronized(lock) { lastErrors[installId] }

    fun recordRuntimeError(installId: String, message: String?) {
        synchronized(lock) {
            if (message.isNullOrEmpty()) lastErrors.remove(installId) else lastErrors[installId] = message
        }
    }

    fun previewFile(installId: String): File? {
        val dir = themeDir(installId)
        for (ext in listOf("jpg", "jpeg", "png", "webp")) {
            val f = File(dir, "preview.$ext")
            if (f.isFile && f.length() > 0L) return f
        }
        return null
    }

    fun resolveAssetFile(scopedKey: String): File? {
        val prefix = "__hot__/"
        if (!scopedKey.startsWith(prefix)) return null
        val rest = scopedKey.removePrefix(prefix)
        val slash = rest.indexOf('/')
        if (slash <= 0 || slash >= rest.length - 1) return null
        val installId = rest.substring(0, slash)
        val spriteName = rest.substring(slash + 1)
        if (spriteName.contains("..") || spriteName.contains('/') || spriteName.contains('\\')) return null

        val cached = synchronized(lock) { assetFileCache[installId]?.get(spriteName) }
        if (cached != null) return cached

        val assetsDir = File(themeDir(installId), "assets")
        val map = HashMap<String, File>()
        assetsDir.listFiles()?.forEach { f ->
            if (f.isFile && f.extension.lowercase() in HotThemeQuota.ALLOWED_IMAGE_EXTENSIONS) {
                map.putIfAbsent(f.nameWithoutExtension, f)
            }
        }
        synchronized(lock) { assetFileCache[installId] = map }
        return map[spriteName]
    }

    fun executable(installId: String): FluxModuleInstance? {
        synchronized(lock) { runtimeInstances[installId] }?.let { return it }
        val record = installedTheme(installId) ?: return null
        val swiftFile = File(themeDir(installId), "theme.swift")
        if (!swiftFile.isFile) {
            recordRuntimeError(installId, "无法读取主题源码文件")
            return null
        }
        return try {
            val source = swiftFile.readText(Charsets.UTF_8)
            val prog = FluxCompiler.compile(source, record.manifest.entry, record.manifest.nitroEntry)
            val inst = FluxRuntime.instantiate(prog)
            synchronized(lock) {
                runtimeInstances[installId] = inst
                lastErrors.remove(installId)
            }
            inst
        } catch (t: Throwable) {
            recordRuntimeError(installId, t.message ?: t.javaClass.simpleName)
            null
        }
    }

    fun installFromZipData(
        zipData: ByteArray,
        sourceKind: HotThemeSourceKind = HotThemeSourceKind.ZIP,
        sourceUrl: String? = null,
        ownerSlug: String? = null,
        subpath: String? = null,
        sourceRef: String? = null,
        commitSha: String? = null,
        overrideInstallId: String? = null,
        allowReservedIdsForTesting: Boolean = false
    ): InstalledHotTheme {
        val files = SafeZipExtractor.extractFiles(zipData)
        return installFromFileMap(
            files = files,
            sourceKind = sourceKind,
            sourceUrl = sourceUrl,
            ownerSlug = ownerSlug,
            subpath = subpath,
            sourceRef = sourceRef,
            commitSha = commitSha,
            overrideInstallId = overrideInstallId,
            allowReservedIdsForTesting = allowReservedIdsForTesting
        )
    }

    fun installFromFileMap(
        files: Map<String, ByteArray>,
        sourceKind: HotThemeSourceKind,
        sourceUrl: String? = null,
        ownerSlug: String? = null,
        subpath: String? = null,
        originSubpath: String? = null,
        sourceRef: String? = null,
        commitSha: String? = null,
        overrideInstallId: String? = null,
        allowReservedIdsForTesting: Boolean = false
    ): InstalledHotTheme {
        val parsed = HotThemePackageParser.parse(files, subpath, allowReservedIdsForTesting)
        return installParsedPackage(
            parsed = parsed,
            sourceKind = sourceKind,
            sourceUrl = sourceUrl,
            ownerSlug = ownerSlug,
            subpath = originSubpath ?: subpath,
            sourceRef = sourceRef,
            commitSha = commitSha,
            overrideInstallId = overrideInstallId
        )
    }

    fun installParsedPackage(
        parsed: ParsedHotThemePackage,
        sourceKind: HotThemeSourceKind,
        sourceUrl: String? = null,
        ownerSlug: String? = null,
        subpath: String? = null,
        sourceRef: String? = null,
        commitSha: String? = null,
        overrideInstallId: String? = null
    ): InstalledHotTheme {
        val manifest = parsed.manifest
        val installId = if (!overrideInstallId.isNullOrEmpty() && overrideInstallId.startsWith(ThemeSelection.HOT_PREFIX)) {
            overrideInstallId
        } else {
            HotThemeNaming.makeInstallId(ownerSlug, manifest.id)
        }

        val program = FluxCompiler.compile(parsed.swiftSource, manifest.entry, manifest.nitroEntry)
        val instance = FluxRuntime.instantiate(program)
        val smokeErr = FluxRuntime.renderTheme(
            instance = instance,
            installId = installId,
            canvas = NoOpDashCanvas(),
            powerFX = PowerFXState(),
            reactiveFX = ReactiveThemeState(),
            snapshot = TelemetrySnapshot(speedKmh = 45.0, vehiclePowerWatts = 1200.0, vehicleBatteryPercent = 80, bleConnected = true)
        )
        if (smokeErr != null) throw smokeErr

        val txId = UUID.randomUUID().toString()
        val stagingDir = File(txStagingRootDir, txId)
        val targetDir = themeDir(installId)
        val backupDir = backupDir(installId)

        // Phase 1: Stage new files inside reserved `.tx/staging/<txId>` without touching targetDir.
        try {
            txStagingRootDir.mkdirs()
            txBackupsRootDir.mkdirs()
            if (!stagingDir.mkdirs() && !stagingDir.isDirectory) {
                throw java.io.IOException("Failed to create staging directory: ${stagingDir.absolutePath}")
            }
            faultBeforeStagingWrite?.invoke()
            File(stagingDir, TX_ID_FILE_NAME).writeText(txId, Charsets.UTF_8)
            File(stagingDir, "theme.json").writeText(MiniJson.stringify(manifest.toJsonMap()), Charsets.UTF_8)
            File(stagingDir, "theme.swift").writeText(parsed.swiftSource, Charsets.UTF_8)
            parsed.previewData?.let { prev ->
                val ext = ImageHeaderInspector.inspect(prev)?.format ?: "jpg"
                File(stagingDir, "preview.$ext").writeBytes(prev)
            }
            if (parsed.assets.isNotEmpty()) {
                val assetsDir = File(stagingDir, "assets").apply { mkdirs() }
                for ((spriteKey, asset) in parsed.assets) {
                    val ext = asset.relativePath.substringAfterLast('.', "png").lowercase()
                    val safeExt = if (ext in HotThemeQuota.ALLOWED_IMAGE_EXTENSIONS) ext else "png"
                    File(assetsDir, "$spriteKey.$safeExt").writeBytes(asset.data)
                }
            }
        } catch (t: Throwable) {
            stagingDir.deleteRecursively()
            throw t
        }

        // Phase 2: Atomically move existing targetDir into reserved `.tx/backups/<safeId>`.
        // Never downgrade to non-atomic copy+delete; abort immediately without touching targetDir on failure.
        var movedOldToBackup = false
        if (targetDir.exists()) {
            if (backupDir.exists()) {
                val committedTxId = synchronized(lock) { installedMap[installId]?.installTxId }
                if (isDirectoryCommitted(targetDir, committedTxId)) {
                    backupDir.deleteRecursively()
                } else {
                    stagingDir.deleteRecursively()
                    throw java.io.IOException("Existing unrecovered backup present for $installId")
                }
            }
            try {
                faultBeforeBackupMove?.invoke()
                if (!targetDir.renameTo(backupDir)) {
                    throw java.io.IOException("Atomic move failed moving targetDir to backupDir: ${targetDir.absolutePath}")
                }
                movedOldToBackup = true
            } catch (t: Throwable) {
                stagingDir.deleteRecursively()
                throw t
            }
        }

        // Phase 3: Atomically move stagingDir -> targetDir.
        // Never downgrade to non-atomic copy+delete; on failure restore backupDir atomically without deleting surviving backup.
        try {
            faultBeforeTargetMove?.invoke()
            if (!stagingDir.renameTo(targetDir)) {
                throw java.io.IOException("Atomic move failed moving stagingDir to targetDir: ${targetDir.absolutePath}")
            }
        } catch (t: Throwable) {
            stagingDir.deleteRecursively()
            if (movedOldToBackup && !targetDir.exists() && backupDir.exists()) {
                restoreBackupDirAtomically(backupDir, targetDir)
            }
            throw t
        }

        val record = InstalledHotTheme(
            installId = installId,
            manifest = manifest,
            sourceKind = sourceKind,
            sourceUrl = sourceUrl,
            sourceSubpath = subpath,
            sourceRef = sourceRef,
            commitSha = commitSha,
            sourceSha256 = program.sourceSha256,
            installedAtEpochSec = System.currentTimeMillis() / 1000.0,
            packageByteSize = parsed.totalPackageBytes,
            installTxId = txId
        )

        // Phase 4: Commit index durably; roll back in-memory state and atomically restore backupDir on failure.
        try {
            synchronized(lock) {
                val prevRecord = installedMap[installId]
                val prevOrder = ArrayList(installedOrder)
                val prevInstance = runtimeInstances[installId]
                val prevAssets = assetFileCache[installId]
                val prevError = lastErrors[installId]

                if (prevRecord == null) installedOrder.add(installId)
                installedMap[installId] = record
                runtimeInstances[installId] = instance
                assetFileCache.remove(installId)
                lastErrors.remove(installId)
                try {
                    faultBeforeIndexCommit?.invoke()
                    saveIndexLockedThrowing()
                } catch (t: Throwable) {
                    installedOrder.clear()
                    installedOrder.addAll(prevOrder)
                    if (prevRecord != null) installedMap[installId] = prevRecord else installedMap.remove(installId)
                    if (prevInstance != null) runtimeInstances[installId] = prevInstance else runtimeInstances.remove(installId)
                    if (prevAssets != null) assetFileCache[installId] = prevAssets
                    if (prevError != null) lastErrors[installId] = prevError
                    throw t
                }
            }
        } catch (t: Throwable) {
            if (targetDir.exists()) targetDir.deleteRecursively()
            if (movedOldToBackup && !targetDir.exists() && backupDir.exists()) {
                restoreBackupDirAtomically(backupDir, targetDir)
            }
            throw t
        }
        if (movedOldToBackup && backupDir.exists()) {
            backupDir.deleteRecursively()
        }
        onChange?.invoke(installId)
        return record
    }

    fun uninstall(installId: String) {
        themeDir(installId).deleteRecursively()
        synchronized(lock) {
            installedMap.remove(installId)
            installedOrder.remove(installId)
            runtimeInstances.remove(installId)
            assetFileCache.remove(installId)
            lastErrors.remove(installId)
            saveIndexLocked()
        }
        onChange?.invoke(installId)
    }

    private fun safeDirName(installId: String): String =
        installId.replace('/', '_').replace("..", "_")

    private fun themeDir(installId: String): File =
        File(baseDir, safeDirName(installId))

    internal fun backupDir(installId: String): File =
        File(txBackupsRootDir, safeDirName(installId))

    /** Atomically restores backupDir -> targetDir; never deletes backupDir if move fails. */
    private fun restoreBackupDirAtomically(backupDir: File, targetDir: File): Boolean =
        backupDir.renameTo(targetDir)

    private fun readDirectoryTxId(dir: File): String? {
        val marker = File(dir, TX_ID_FILE_NAME)
        if (!marker.isFile) return null
        return runCatching { marker.readText(Charsets.UTF_8).trim().ifEmpty { null } }.getOrNull()
    }

    private fun isDirectoryCommitted(dir: File, expectedTxId: String?): Boolean {
        if (expectedTxId.isNullOrEmpty()) return false
        val actual = readDirectoryTxId(dir) ?: return false
        return actual == expectedTxId
    }

    /**
     * Recovers from interrupted theme replacements or index writes on startup.
     * Uses explicit transaction IDs (`<themeDir>/.install_tx_id` vs `installed_index.json.installTxId`)
     * and a reserved `.tx/` namespace so legitimate themes are never mistaken for backups and
     * same-source asset/manifest upgrades are never falsely treated as committed before index write.
     */
    private fun recoverPendingTransactionsOnStartup() {
        if (!indexFile.isFile && indexBackupFile.isFile) {
            // Never delete indexBackupFile if atomic restore fails.
            indexBackupFile.renameTo(indexFile)
        }
        if (indexTmpFile.isFile) runCatching { indexTmpFile.delete() }

        // Clean up orphaned staging directories inside reserved `.tx/staging/`.
        txStagingRootDir.listFiles()?.forEach { entry ->
            runCatching { entry.deleteRecursively() }
        }

        val committedTxByDirName = HashMap<String, String?>()
        if (indexFile.isFile) {
            val parsed = runCatching { MiniJson.parse(indexFile.readText(Charsets.UTF_8)) as? List<*> }.getOrNull()
            parsed?.forEach { raw ->
                val obj = raw as? Map<*, *> ?: return@forEach
                val id = obj["installId"] as? String ?: return@forEach
                val txId = (obj["installTxId"] as? String)?.trim()?.ifEmpty { null }
                committedTxByDirName[safeDirName(id)] = txId
            }
        }

        txBackupsRootDir.listFiles()?.forEach { backupEntry ->
            if (!backupEntry.isDirectory) return@forEach
            val targetName = backupEntry.name
            val target = File(baseDir, targetName)
            if (!target.exists()) {
                // Never delete backupEntry if restore fails.
                restoreBackupDirAtomically(backupEntry, target)
            } else {
                val committedTxId = committedTxByDirName[targetName]
                if (isDirectoryCommitted(target, committedTxId)) {
                    runCatching { backupEntry.deleteRecursively() }
                } else {
                    if (runCatching { target.deleteRecursively() }.getOrDefault(false)) {
                        restoreBackupDirAtomically(backupEntry, target)
                    }
                }
            }
        }
    }

    @Suppress("UNCHECKED_CAST")
    private fun loadIndexFromDisk() {
        if (!indexFile.isFile) return
        val parsed = runCatching { MiniJson.parse(indexFile.readText(Charsets.UTF_8)) as? List<*> }.getOrNull() ?: return
        synchronized(lock) {
            installedMap.clear()
            installedOrder.clear()
            for (raw in parsed) {
                val obj = raw as? Map<String, Any?> ?: continue
                val installId = obj["installId"] as? String ?: continue
                val mObj = obj["manifest"] as? Map<String, Any?> ?: continue
                val manifest = runCatching {
                    HotThemePackageParser.parseThemeJson(MiniJson.stringify(mObj).toByteArray(Charsets.UTF_8))
                }.getOrNull() ?: continue
                if (!File(themeDir(installId), "theme.swift").isFile) continue
                val rec = InstalledHotTheme(
                    installId = installId,
                    manifest = manifest,
                    sourceKind = HotThemeSourceKind.fromRaw(obj["sourceKind"] as? String),
                    sourceUrl = obj["sourceUrl"] as? String,
                    sourceSubpath = obj["sourceSubpath"] as? String,
                    sourceRef = obj["sourceRef"] as? String,
                    commitSha = obj["commitSha"] as? String,
                    sourceSha256 = (obj["sourceSha256"] as? String).orEmpty(),
                    installedAtEpochSec = (obj["installedAtEpochSec"] as? Number)?.toDouble() ?: 0.0,
                    packageByteSize = (obj["packageByteSize"] as? Number)?.toInt() ?: 0,
                    installTxId = (obj["installTxId"] as? String)?.trim()?.ifEmpty { null }
                )
                installedMap[installId] = rec
                installedOrder.add(installId)
            }
        }
    }

    private fun saveIndexLocked() {
        runCatching { saveIndexLockedThrowing() }
    }

    private fun saveIndexLockedThrowing() {
        val list = installedOrder.mapNotNull { installedMap[it]?.toJsonMap() }
        val payload = MiniJson.stringify(list)
        if (indexFile.isDirectory) {
            throw java.io.IOException("HotTheme index path is a directory: ${indexFile.absolutePath}")
        }
        txRootDir.mkdirs()
        val hadIndex = indexFile.isFile
        if (hadIndex) {
            indexFile.copyTo(indexBackupFile, overwrite = true)
        }
        try {
            indexTmpFile.writeText(payload, Charsets.UTF_8)
            if (!indexTmpFile.renameTo(indexFile)) {
                throw java.io.IOException("Atomic rename failed for HotTheme index: ${indexFile.absolutePath}")
            }
            if (indexBackupFile.isFile) {
                runCatching { indexBackupFile.delete() }
            }
        } catch (t: Throwable) {
            runCatching { indexTmpFile.delete() }
            // Restore indexBackupFile -> indexFile atomically if indexFile was lost; NEVER delete indexBackupFile if restore fails!
            if (hadIndex && !indexFile.isFile && indexBackupFile.isFile) {
                indexBackupFile.renameTo(indexFile)
            }
            throw t
        }
    }

    private class NoOpDashCanvas : DashCanvas {
        override val screen: DashScreenProfile = DashScreenProfile.FIVE_INCH
        override fun save() {}
        override fun restore() {}
        override fun translate(dx: Double, dy: Double) {}
        override fun scale(sx: Double, sy: Double) {}
        override fun clipRect(rect: DashRect) {}
        override fun clipPath(path: DashPath, evenOdd: Boolean) {}
        override fun clipStrokedPath(path: DashPath, lineWidth: Double, cap: DashLineCap, join: DashLineJoin) {}
        override fun clipOutKeepouts() {}
        override fun setShadow(blur: Double, color: DashColor) {}
        override fun clearShadow() {}
        override fun fillRect(rect: DashRect, color: DashColor) {}
        override fun fillPath(path: DashPath, color: DashColor) {}
        override fun strokePath(path: DashPath, color: DashColor, lineWidth: Double, cap: DashLineCap, join: DashLineJoin, dash: List<Double>?) {}
        override fun fillCircle(cx: Double, cy: Double, radius: Double, color: DashColor) {}
        override fun drawLine(x1: Double, y1: Double, x2: Double, y2: Double, color: DashColor, width: Double, cap: DashLineCap) {}
        override fun drawArc(cx: Double, cy: Double, radius: Double, startDeg: Double, endDeg: Double, color: DashColor, lineWidth: Double, cap: DashLineCap) {}
        override fun drawPill(rect: DashRect, fill: DashColor, stroke: DashColor, radius: Double) {}
        override fun drawSolidCard(rect: DashRect, fill: DashColor, stroke: DashColor, radius: Double) {}
        override fun drawGlassCard(rect: DashRect) {}
        override fun fillLinearGradient(rect: DashRect, x1: Double, y1: Double, x2: Double, y2: Double, colors: List<DashColor>, locations: List<Double>?) {}
        override fun drawRadialGlow(cx: Double, cy: Double, radius: Double, innerColor: DashColor, outerColor: DashColor) {}
        override fun drawRadialGradient(cx: Double, cy: Double, radius: Double, colors: List<DashColor>, locations: List<Double>) {}
        override fun drawText(text: String, x: Double, y: Double, size: Double, weight: DashFontWeight, color: DashColor, align: DashTextAlign, monoDigits: Boolean, glowColor: DashColor?, skew: Double, kern: Double, strokeColor: DashColor?, strokeWidthPercent: Double) {}
        override fun drawGradientText(text: String, x: Double, y: Double, size: Double, colors: List<DashColor>, glowColor: DashColor, skew: Double, align: DashTextAlign, kern: Double, horizontal: Boolean) {}
        override fun drawImage(name: String, cx: Double, cy: Double, width: Double, height: Double, anchorX: Double, anchorY: Double, rotationDeg: Double, scaleX: Double, scaleY: Double, alpha: Double, additive: Boolean) {}
    }
}

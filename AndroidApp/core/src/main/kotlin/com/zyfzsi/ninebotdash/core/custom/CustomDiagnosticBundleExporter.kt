// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import com.zyfzsi.ninebotdash.core.telemetry.DiagnosticLogStore
import java.io.BufferedOutputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

/** Metadata snapshot embedded into `manifest.json` inside exported ZIP bundles and readable reports. */
data class CustomDiagnosticManifestContext(
    val appVersion: String = "unknown",
    val buildNumber: String = "0",
    val deviceModel: String = "Android",
    val osVersion: String = System.getProperty("os.version") ?: "unknown",
    val activeDraftCount: Int = 0,
    val pendingRetryCount: Int = 0,
    val tombstoneCount: Int = 0,
    val featureFlags: Map<String, String> = emptyMap()
)

/**
 * Dual-channel exporter for custom diagnostic logs (pure JVM, zero reflection):
 * 1. Standard deflated ZIP bundle (`manifest.json` + `custom-diag.jsonl` + optional `upstream-recent.txt`).
 * 2. Compact human-readable plain-text report (`.txt` file + in-memory string for clipboard copy).
 */
object CustomDiagnosticBundleExporter {
    private const val EXPORT_PREFIX = "NinebotDash-CustomDiag-"

    /** Removes stale diagnostic export files inside [exportDir] without touching unrelated exports. */
    fun cleanStaleDiagnosticExports(exportDir: File) {
        if (!exportDir.exists()) {
            exportDir.mkdirs()
            return
        }
        val children = exportDir.listFiles() ?: return
        for (child in children) {
            if (child.isFile && child.name.startsWith(EXPORT_PREFIX)) {
                runCatching { child.delete() }
            }
        }
    }

    /** Builds deterministic `manifest.json` bytes with zero reflection serialization. */
    fun buildManifestData(
        store: CustomDiagnosticLogStore,
        context: CustomDiagnosticManifestContext,
        redacted: Boolean,
        exportedAt: Date = Date()
    ): ByteArray {
        val df = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.US).apply {
            timeZone = TimeZone.getTimeZone("UTC")
        }
        val freeDiskBytes = runCatching { store.directory.usableSpace }.getOrDefault(-1L)
        val safeFlags = context.featureFlags.entries
            .sortedBy { it.key }
            .associate { (k, v) -> k to if (redacted) CustomDiagnosticSanitizer.redactKeyValue(k, v) else v }

        val sb = StringBuilder(512)
        sb.append("{\n")
        sb.append("  \"appVersion\": \"").append(CustomDiagEvent.escapeJSON(context.appVersion)).append("\",\n")
        sb.append("  \"bootId\": \"").append(CustomDiagEvent.escapeJSON(store.bootId)).append("\",\n")
        sb.append("  \"buildNumber\": \"").append(CustomDiagEvent.escapeJSON(context.buildNumber)).append("\",\n")
        sb.append("  \"deviceModel\": \"").append(CustomDiagEvent.escapeJSON(context.deviceModel)).append("\",\n")
        sb.append("  \"diagDiskUsageBytes\": ").append(store.diskUsageBytes()).append(",\n")
        sb.append("  \"droppedDebugCount\": ").append(store.droppedDebugCount).append(",\n")
        sb.append("  \"droppedNonDebugCount\": ").append(store.droppedNonDebugCount).append(",\n")
        sb.append("  \"exportedAt\": \"").append(CustomDiagEvent.escapeJSON(df.format(exportedAt))).append("\",\n")
        sb.append("  \"featureFlags\": {")
        if (safeFlags.isNotEmpty()) {
            sb.append('\n')
            val entries = safeFlags.entries.toList()
            for (i in entries.indices) {
                val (k, v) = entries[i]
                sb.append("    \"").append(CustomDiagEvent.escapeJSON(k)).append("\": \"")
                    .append(CustomDiagEvent.escapeJSON(v)).append('"')
                if (i < entries.lastIndex) sb.append(',')
                sb.append('\n')
            }
            sb.append("  ")
        }
        sb.append("},\n")
        sb.append("  \"freeDiskBytes\": ").append(freeDiskBytes).append(",\n")
        sb.append("  \"minLevel\": \"").append(store.minLevel.wireName).append("\",\n")
        sb.append("  \"osVersion\": \"").append(CustomDiagEvent.escapeJSON(context.osVersion)).append("\",\n")
        sb.append("  \"redacted\": ").append(redacted).append(",\n")
        sb.append("  \"schemaVersion\": ").append(CustomDiagnosticConstants.SCHEMA_VERSION).append(",\n")
        sb.append("  \"tripDraftCoordinator\": {\n")
        sb.append("    \"activeDraftCount\": ").append(context.activeDraftCount).append(",\n")
        sb.append("    \"pendingRetryCount\": ").append(context.pendingRetryCount).append(",\n")
        sb.append("    \"tombstoneCount\": ").append(context.tombstoneCount).append("\n")
        sb.append("  }\n")
        sb.append("}\n")
        return sb.toString().toByteArray(Charsets.UTF_8)
    }

    /**
     * Exports a complete ZIP diagnostic bundle (`NinebotDash-CustomDiag-<yyyyMMdd-HHmmss>.zip`)
     * into [exportDir] (on Android: `File(context.applicationContext.cacheDir, "exports")`).
     */
    fun exportZipBundle(
        exportDir: File,
        store: CustomDiagnosticLogStore = CustomDiagnosticLogStore.shared,
        context: CustomDiagnosticManifestContext = CustomDiagnosticManifestContext(),
        upstreamLogStore: DiagnosticLogStore? = null,
        upstreamMetadata: List<Pair<String, String>> = emptyList(),
        redacted: Boolean? = null,
        exportedAt: Date = Date()
    ): File {
        cleanStaleDiagnosticExports(exportDir)
        if (!exportDir.exists()) exportDir.mkdirs()

        val shouldRedact = redacted ?: store.isRedactionEnabled
        val manifestData = buildManifestData(store, context, shouldRedact, exportedAt)
        val jsonLines = store.collectAllJSONLines(redacted = shouldRedact)
        val jsonlText = if (jsonLines.isEmpty()) "" else jsonLines.joinToString("\n") + "\n"
        val jsonlData = jsonlText.toByteArray(Charsets.UTF_8)

        val entries = ArrayList<Pair<String, ByteArray>>(3)
        entries.add("manifest.json" to manifestData)
        entries.add("custom-diag.jsonl" to jsonlData)
        if (upstreamLogStore != null) {
            val rawUpstream = upstreamLogStore.buildExportText(upstreamMetadata, redacted = shouldRedact)
            val upstreamText = if (shouldRedact) CustomDiagnosticSanitizer.redact(rawUpstream) else rawUpstream
            entries.add("upstream-recent.txt" to upstreamText.toByteArray(Charsets.UTF_8))
        }

        val zipBytes = buildStandardZip(entries)
        val stamp = SimpleDateFormat("yyyyMMdd-HHmmss", Locale.US).format(exportedAt)
        val outFile = File(exportDir, "$EXPORT_PREFIX$stamp.zip")
        FileOutputStream(outFile).use { fos ->
            fos.write(zipBytes)
            fos.flush()
        }
        return outFile
    }

    /** Builds a compact, human-readable plain-text diagnostic report for clipboard copy or text sharing. */
    fun buildReadableText(
        store: CustomDiagnosticLogStore = CustomDiagnosticLogStore.shared,
        context: CustomDiagnosticManifestContext = CustomDiagnosticManifestContext(),
        redacted: Boolean? = null,
        maxLines: Int = CustomDiagnosticConstants.MEMORY_RING_CAPACITY,
        exportedAt: Date = Date()
    ): String {
        val shouldRedact = redacted ?: store.isRedactionEnabled
        val df = SimpleDateFormat("yyyy-MM-dd HH:mm:ss Z", Locale.US)
        val events = store.recentEvents(limit = maxLines, redacted = shouldRedact)
        val diskKB = store.diskUsageBytes().toDouble() / 1024.0

        val sb = StringBuilder(events.size * 96 + 512)
        sb.appendLine("============== NinebotDash 定制模块诊断日志 ==============")
        sb.appendLine("导出时间: ${df.format(exportedAt)}")
        sb.appendLine("版本: ${context.appVersion} (Build ${context.buildNumber}) | 机型: ${context.deviceModel}")
        sb.appendLine(
            "隐私脱敏: ${if (shouldRedact) "已开启" else "未开启（含原始敏感信息）"} | 日志级别: ${store.minLevel.wireName}"
        )
        sb.appendLine(
            String.format(
                Locale.US,
                "磁盘占用: %.1f KB | 丢弃DEBUG: %d | 草稿:%d 待重试:%d 墓碑:%d",
                diskKB,
                store.droppedDebugCount,
                context.activeDraftCount,
                context.pendingRetryCount,
                context.tombstoneCount
            )
        )
        sb.appendLine("记录条数: ${events.size}")
        sb.appendLine("==========================================================")
        sb.appendLine()
        for (ev in events) {
            sb.appendLine(ev.formattedReadableLine(redacted = false))
        }
        sb.appendLine()
        return sb.toString()
    }

    /** Writes the readable plain-text report to a `.txt` file inside [exportDir]. */
    fun exportReadableTextFile(
        exportDir: File,
        store: CustomDiagnosticLogStore = CustomDiagnosticLogStore.shared,
        context: CustomDiagnosticManifestContext = CustomDiagnosticManifestContext(),
        redacted: Boolean? = null,
        maxLines: Int = CustomDiagnosticConstants.MEMORY_RING_CAPACITY,
        exportedAt: Date = Date()
    ): File {
        cleanStaleDiagnosticExports(exportDir)
        if (!exportDir.exists()) exportDir.mkdirs()
        val stamp = SimpleDateFormat("yyyyMMdd-HHmmss", Locale.US).format(exportedAt)
        val outFile = File(exportDir, "$EXPORT_PREFIX$stamp.txt")
        val text = buildReadableText(store, context, redacted, maxLines, exportedAt)
        outFile.writeText(text, Charsets.UTF_8)
        return outFile
    }

    private fun buildStandardZip(entries: List<Pair<String, ByteArray>>): ByteArray {
        val baos = ByteArrayOutputStream(8192)
        ZipOutputStream(BufferedOutputStream(baos)).use { zos ->
            for ((name, data) in entries) {
                val entry = ZipEntry(name)
                zos.putNextEntry(entry)
                zos.write(data)
                zos.closeEntry()
            }
        }
        return baos.toByteArray()
    }
}

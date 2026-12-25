// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Thread-safe tumbling-window counter for high-frequency rejection / corrupt-frame events.
 *
 * Guarantees:
 * - Zero disk or formatting I/O during hot-path [recordSample] / [recordError] calls.
 * - Emits at most 1 aggregated structured log event per [windowSec] (default 30s or 60s),
 *   and ONLY when `errorCount > 0` (zero log spam during healthy operation).
 * - Supports explicit [flush] on disconnect / session end.
 */
class CustomDiagnosticAggregator(
    val module: CustomDiagModule,
    val eventName: String,
    val level: CustomDiagLevel = CustomDiagLevel.WARN,
    windowSec: Double = 30.0,
    private val store: CustomDiagnosticLogStore = CustomDiagnosticLogStore.shared
) {
    val windowSec: Double = max(1.0, windowSec)

    private val lock = Any()
    private var windowStartUptime: Double? = null
    private var totalSamples: Int = 0
    private var totalErrors: Int = 0
    private val categoryCounts: MutableMap<String, Int> = HashMap()

    private data class Summary(
        val total: Int,
        val errors: Int,
        val cats: Map<String, Int>
    )

    /**
     * Records a normal (non-error) sample so the aggregated summary includes total sample denominator.
     * If the window has elapsed and errors were accumulated, flushes 1 summary event.
     */
    fun recordSample(atUptime: Double = System.nanoTime() / 1_000_000_000.0): Boolean {
        val pending = synchronized(lock) {
            if (windowStartUptime == null) {
                windowStartUptime = atUptime
            }
            totalSamples += 1
            popSummaryIfWindowElapsedLocked(atUptime)
        }
        return emitIfNeeded(pending)
    }

    /**
     * Records an error/rejection under [category] (also increments `totalSamples` when [countAsSample] is true).
     * Returns `true` if a window summary was emitted.
     */
    fun recordError(
        category: String,
        countAsSample: Boolean = true,
        atUptime: Double = System.nanoTime() / 1_000_000_000.0
    ): Boolean {
        val pending = synchronized(lock) {
            if (windowStartUptime == null) {
                windowStartUptime = atUptime
            }
            if (countAsSample) {
                totalSamples += 1
            }
            totalErrors += 1
            categoryCounts[category] = (categoryCounts[category] ?: 0) + 1
            popSummaryIfWindowElapsedLocked(atUptime)
        }
        return emitIfNeeded(pending)
    }

    /**
     * Flushes the current window immediately (e.g., on BLE disconnect or session stop).
     * Emits 1 summary log iff `totalErrors > 0`.
     */
    fun flush(
        reason: String? = null,
        atUptime: Double = System.nanoTime() / 1_000_000_000.0
    ): Boolean {
        val pending = synchronized(lock) {
            val result = if (totalErrors > 0) {
                Summary(totalSamples, totalErrors, HashMap(categoryCounts))
            } else {
                null
            }
            windowStartUptime = atUptime
            totalSamples = 0
            totalErrors = 0
            categoryCounts.clear()
            result
        }
        return emitIfNeeded(pending, flushReason = reason)
    }

    /** Resets all counters without emitting. */
    fun reset() {
        synchronized(lock) {
            windowStartUptime = null
            totalSamples = 0
            totalErrors = 0
            categoryCounts.clear()
        }
    }

    private fun popSummaryIfWindowElapsedLocked(atUptime: Double): Summary? {
        val start = windowStartUptime ?: return null
        if (atUptime - start < windowSec) return null
        val snapshotTotal = totalSamples
        val snapshotErrors = totalErrors
        val snapshotCats = HashMap(categoryCounts)
        windowStartUptime = atUptime
        totalSamples = 0
        totalErrors = 0
        categoryCounts.clear()
        return if (snapshotErrors > 0) Summary(snapshotTotal, snapshotErrors, snapshotCats) else null
    }

    private fun emitIfNeeded(summary: Summary?, flushReason: String? = null): Boolean {
        if (summary == null || summary.errors <= 0) return false
        val winInt = windowSec.roundToInt()
        val kv = LinkedHashMap<String, String>()
        kv["window_sec"] = winInt.toString()
        kv["total_samples"] = summary.total.toString()
        kv["error_total"] = summary.errors.toString()
        if (!flushReason.isNullOrEmpty()) {
            kv["flush_reason"] = flushReason
        }
        for ((cat, count) in summary.cats) {
            kv["cat_$cat"] = count.toString()
        }
        val breakdown = summary.cats.keys.sorted().joinToString(",") { "$it=${summary.cats[it] ?: 0}" }
        val msg = "${winInt}s 窗口异常聚合 ${summary.errors}/${summary.total} ($breakdown)"
        store.log(level = level, module = module, event = eventName, message = msg, kv = kv)
        return true
    }
}

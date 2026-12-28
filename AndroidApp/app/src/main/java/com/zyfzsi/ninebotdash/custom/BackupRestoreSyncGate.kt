// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import java.io.File
import java.util.concurrent.locks.ReentrantLock

/**
 * F07: Bidirectional mutual exclusion gate between backup/restore transactions and cloud folder sync.
 *
 * Invariants:
 * - While a restore or startup recovery holds a [RestoreLease], cloud sync MUST NOT start.
 * - While a cloud sync holds a [SyncLease], restore execution MUST NOT start.
 * - Whenever a storage directory has any unresolved or blocked transaction ID registered
 *   (e.g. `ROLLBACK_INCOMPLETE`, missing post-write digest mismatch, or failed `.committed` persist),
 *   cloud sync remains continuously blocked until recovery resolves and clears the transaction.
 */
object BackupRestoreSyncGate {

    data class SyncLease internal constructor(
        val storageKey: String,
        internal val token: Long
    ) : AutoCloseable {
        override fun close() {
            releaseSync(this)
        }
    }

    data class RestoreLease internal constructor(
        val storageKey: String,
        internal val token: Long
    ) : AutoCloseable {
        override fun close() {
            releaseRestore(this)
        }
    }

    private class DirState {
        var activeSyncCount: Int = 0
        var activeRestoreCount: Int = 0
        val blockedTransactions: LinkedHashMap<String, String> = LinkedHashMap()
    }

    private val lock = ReentrantLock()
    private val states = HashMap<String, DirState>()
    private var nextToken = 1L

    private fun normalizeKey(storageDir: File): String =
        runCatching { storageDir.canonicalPath }.getOrDefault(storageDir.absolutePath)

    private fun stateFor(key: String): DirState = states.getOrPut(key) { DirState() }

    /**
     * Checks on-disk `RestoreTransactions/` directory for any genuinely unresolved transaction
     * left behind by a crash/force-kill prior to startup recovery completing.
     * Parses `manifest.json` strictly via JSON parser (NEVER substring `.contains`):
     * - Corrupted/unparseable manifest -> fail-closed BLOCKED.
     * - Valid JSON with `phase` == `"committed"` or `"rolled_back"` -> finalized cleanup residue, NOT blocked.
     * - Missing manifest with ONLY empty known subdirs (`Originals`/`Sidecars`/`Markers`/`Vehicles`) -> NOT blocked;
     *   any actual file or unreadable subdir -> fail-closed BLOCKED.
     */
    private fun hasUnresolvedDiskTransactions(storageDir: File): Boolean {
        val txRoot = File(storageDir, "RestoreTransactions")
        if (!txRoot.exists() || !txRoot.isDirectory) return false
        val children = txRoot.listFiles() ?: return true // unreadable directory -> fail-closed block
        val knownEmptySubdirs = setOf("Originals", "Sidecars", "Markers", "Vehicles")
        for (child in children) {
            if (child.name.startsWith(".") || !child.isDirectory) continue
            val manifestFile = File(child, "manifest.json")
            if (!manifestFile.exists()) {
                val sub = child.listFiles() ?: return true
                val onlyEmptyKnown = sub.all { entry ->
                    entry.isDirectory && entry.name in knownEmptySubdirs &&
                        (entry.listFiles()?.none { !it.name.startsWith(".") } == true)
                }
                if (!onlyEmptyKnown) return true
                continue
            }
            val raw = runCatching { manifestFile.readText(Charsets.UTF_8) }.getOrNull() ?: return true
            val parsed = TripJsonCodec.parseJsonObject(raw) ?: return true // corrupted JSON -> fail-closed BLOCKED!
            val phase = parsed["phase"] as? String ?: return true
            val isFinalized = phase == "committed" || phase == "rolled_back"
            if (!isFinalized) return true
        }
        return false
    }

    /**
     * Attempts to acquire a cloud sync lease for [storageDir].
     * Returns `null` if a restore is currently active, any transaction is unresolved/blocked in memory,
     * or any uncleaned transaction directory exists on disk in `RestoreTransactions/`.
     */
    fun tryAcquireSync(storageDir: File): SyncLease? {
        val key = normalizeKey(storageDir)
        lock.lock()
        try {
            val st = stateFor(key)
            if (st.activeRestoreCount > 0 || st.blockedTransactions.isNotEmpty() || hasUnresolvedDiskTransactions(storageDir)) {
                return null
            }
            st.activeSyncCount += 1
            return SyncLease(storageKey = key, token = nextToken++)
        } finally {
            lock.unlock()
        }
    }

    fun releaseSync(lease: SyncLease) {
        lock.lock()
        try {
            val st = states[lease.storageKey] ?: return
            if (st.activeSyncCount > 0) st.activeSyncCount -= 1
            cleanupIfIdle(lease.storageKey, st)
        } finally {
            lock.unlock()
        }
    }

    /**
     * Attempts to acquire a restore/recovery lease for [storageDir].
     * - Returns `null` if cloud sync is currently active on the same storage directory.
     * - When [isStartupRecovery] is `false`, ALSO rejects if any unresolved/blocked transaction
     *   exists in memory or on disk (only startup recovery may proceed to resolve it).
     */
    fun tryAcquireRestore(storageDir: File, isStartupRecovery: Boolean = false): RestoreLease? {
        val key = normalizeKey(storageDir)
        lock.lock()
        try {
            val st = stateFor(key)
            if (st.activeSyncCount > 0) {
                return null
            }
            if (!isStartupRecovery && (st.blockedTransactions.isNotEmpty() || hasUnresolvedDiskTransactions(storageDir))) {
                return null
            }
            st.activeRestoreCount += 1
            return RestoreLease(storageKey = key, token = nextToken++)
        } finally {
            lock.unlock()
        }
    }

    fun releaseRestore(lease: RestoreLease) {
        lock.lock()
        try {
            val st = states[lease.storageKey] ?: return
            if (st.activeRestoreCount > 0) st.activeRestoreCount -= 1
            cleanupIfIdle(lease.storageKey, st)
        } finally {
            lock.unlock()
        }
    }

    fun markTransactionBlocked(storageDir: File, txId: String, reason: String) {
        val key = normalizeKey(storageDir)
        lock.lock()
        try {
            stateFor(key).blockedTransactions[txId] = reason
        } finally {
            lock.unlock()
        }
    }

    fun clearTransactionBlocked(storageDir: File, txId: String) {
        val key = normalizeKey(storageDir)
        lock.lock()
        try {
            val st = states[key] ?: return
            st.blockedTransactions.remove(txId)
            cleanupIfIdle(key, st)
        } finally {
            lock.unlock()
        }
    }

    fun isSyncBlocked(storageDir: File): Boolean {
        val key = normalizeKey(storageDir)
        lock.lock()
        try {
            val st = states[key]
            if (st != null && (st.activeRestoreCount > 0 || st.blockedTransactions.isNotEmpty())) {
                return true
            }
            return hasUnresolvedDiskTransactions(storageDir)
        } finally {
            lock.unlock()
        }
    }

    fun blockedSyncReason(storageDir: File): String? {
        val key = normalizeKey(storageDir)
        lock.lock()
        try {
            val st = states[key]
            if (st != null) {
                if (st.activeRestoreCount > 0) {
                    return "备份恢复或事务启动恢复正在进行中，已暂停云同步以避免数据竞争"
                }
                val first = st.blockedTransactions.entries.firstOrNull()
                if (first != null) {
                    return "存在未决或阻塞的恢复事务（${first.key}）：${first.value}"
                }
            }
            if (hasUnresolvedDiskTransactions(storageDir)) {
                return "检测到未清理的恢复事务目录（RestoreTransactions），等待启动恢复完成后再允许云同步"
            }
            return null
        } finally {
            lock.unlock()
        }
    }

    fun blockedTransactionIds(storageDir: File): Set<String> {
        val key = normalizeKey(storageDir)
        lock.lock()
        try {
            val st = states[key] ?: return emptySet()
            return LinkedHashSet(st.blockedTransactions.keys)
        } finally {
            lock.unlock()
        }
    }

    /** Test-only helper to reset state for a specific isolated temp directory. */
    internal fun resetForTesting(storageDir: File) {
        val key = normalizeKey(storageDir)
        lock.lock()
        try {
            states.remove(key)
        } finally {
            lock.unlock()
        }
    }

    private fun cleanupIfIdle(key: String, st: DirState) {
        if (st.activeSyncCount == 0 && st.activeRestoreCount == 0 && st.blockedTransactions.isEmpty()) {
            states.remove(key)
        }
    }
}

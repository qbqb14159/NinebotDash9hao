// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import com.zyfzsi.ninebotdash.core.custom.CustomDiagLevel
import com.zyfzsi.ninebotdash.core.custom.CustomDiagModule
import com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticLogStore
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/** Observable UI state for Plan B SAF folder auto-sync. */
data class TripCloudFolderState(
    val isBound: Boolean = false,
    val folderDisplayName: String? = null,
    val isSyncing: Boolean = false,
    val lastSyncedAtSec: Double? = null,
    val lastSyncSummary: String? = null,
    val lastSyncError: String? = null
)

/**
 * Manages the user-selected Android SAF tree URI (`ACTION_OPEN_DOCUMENT_TREE`) for Plan B
 * automatic folder sync:
 * - Persists the tree URI and takes persistable read/write permissions.
 * - Uses monotonic [bindingEpoch] + `shouldAbort` so stale syncs abort cleanly on bind/unbind/switch,
 *   while preserving per-scope outbox & confirmed deletion history across switches (R2-01).
 * - Registers two-phase [CloudDeletionTransactionHooks] on [TripDraftCoordinator] so cloud deletion
 *   intent is durably prepared BEFORE local deletion (R2-03).
 * - Internal sync writes/deletes pass `notifySyncHooks = false` at call sites to prevent loops.
 */
class TripCloudFolderManager(
    context: Context,
    private val tripRecorderStore: TripRecorderStore,
    private val onLocalTripsChanged: () -> Unit
) {
    private val appContext = context.applicationContext
    private val prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val syncMutex = Mutex()
    private val outboxStore = TripSyncOutboxStore(
        storageDir = tripRecorderStore.storageDir,
        fileSystem = tripRecorderStore.underlyingFileSystem
    )
    val bindingState: TripCloudBindingState

    @Volatile
    private var boundTreeUri: Uri? = null

    private val _state: MutableStateFlow<TripCloudFolderState>
    val state: StateFlow<TripCloudFolderState>

    val syncOutboxStore: TripSyncOutboxStore
        get() = outboxStore

    init {
        val savedUriStr = prefs.getString(KEY_TREE_URI, null)?.takeIf { it.isNotBlank() }
        val savedUri = savedUriStr?.let { runCatching { Uri.parse(it) }.getOrNull() }
        val savedScopeId = prefs.getString(KEY_SCOPE_ID, null)?.takeIf { it.isNotBlank() }
        val savedName = prefs.getString(KEY_DISPLAY_NAME, null)
        val savedLastAt = if (prefs.contains(KEY_LAST_SYNCED_AT)) {
            prefs.getLong(KEY_LAST_SYNCED_AT, 0L).takeIf { it > 0L }?.toDouble()
        } else {
            null
        }
        val savedSummary = prefs.getString(KEY_LAST_SYNC_SUMMARY, null)
        boundTreeUri = savedUri
        bindingState = TripCloudBindingState()
        bindingState.restorePersistedBinding(
            hasPersistedFolder = savedUri != null,
            persistedScopeId = savedScopeId
        )

        _state = MutableStateFlow(
            TripCloudFolderState(
                isBound = savedUri != null,
                folderDisplayName = savedName,
                isSyncing = false,
                lastSyncedAtSec = savedLastAt,
                lastSyncSummary = savedSummary,
                lastSyncError = null
            )
        )
        state = _state.asStateFlow()
    }

    private fun currentScopeId(uri: Uri? = boundTreeUri): String? =
        uri?.toString()?.let { TripSyncOutboxStore.scopeIdFor(it) }

    fun activeScopeId(): String? = bindingState.currentScopeId()

    fun currentBindingEpoch(): Long = bindingState.currentEpoch()

    /**
     * Permanently wires two-phase cloud deletion transaction hooks into [coordinator] (R2-03, R3-01).
     * Shares [TripSyncOutboxStore.makeCloudDeletionTransactionHooks] with unit tests so
     * `(scopeId, bindingEpoch, transactionId)` is frozen once at `begin` and never misrouted on folder switch.
     */
    fun attachDraftCoordinator(coordinator: TripDraftCoordinator) {
        coordinator.setCloudDeletionTransactionHooks(
            outboxStore.makeCloudDeletionTransactionHooks(bindingState) { ctx, stillMatchesBinding ->
                if (stillMatchesBinding) {
                    val uri = boundTreeUri
                    val sid = ctx.scopeId
                    if (uri != null && sid != null && currentScopeId(uri) == sid) {
                        drainOutboxInBackground(uri, sid, ctx.bindingEpoch)
                    }
                }
            }
        )
    }

    /** Attaches [TripRecorderStore] write/delete hooks and performs initial sync if bound. */
    fun start() {
        tripRecorderStore.onTripSaved = { savedTrip ->
            val snap = bindingState.snapshot()
            val uri = boundTreeUri
            when (val status = snap.status) {
                TripCloudBindingStatus.Unbound -> Unit
                TripCloudBindingStatus.BoundPendingResolution -> {
                    if (uri != null) {
                        syncNow()
                    }
                }
                is TripCloudBindingStatus.Bound -> {
                    val sid = status.scopeId
                    if (uri != null && currentScopeId(uri) == sid) {
                        runCatching { outboxStore.recordPendingSave(savedTrip.id, sid) }
                        drainOutboxInBackground(uri, sid, snap.epoch)
                    }
                }
            }
        }
        tripRecorderStore.onTripDeleted = { deletedId ->
            val snap = bindingState.snapshot()
            val uri = boundTreeUri
            when (val status = snap.status) {
                TripCloudBindingStatus.Unbound -> Unit
                TripCloudBindingStatus.BoundPendingResolution -> {
                    val err = TripPersistenceError.IOFailed(
                        "同步文件夹尚未完成首次解析，请先完成同步初始化后再删除行程（原始数据已保留）"
                    )
                    _state.update { it.copy(lastSyncError = err.userFacingMessage) }
                    throw err
                }
                is TripCloudBindingStatus.Bound -> {
                    val sid = status.scopeId
                    if (uri != null && currentScopeId(uri) == sid) {
                        // R2-03 + R8: Never silently swallow deletion outbox write failures; only drain if committed.
                        if (outboxStore.recordPendingDeletion(deletedId, sid)) {
                            drainOutboxInBackground(uri, sid, snap.epoch)
                        }
                    }
                }
            }
        }
        if (boundTreeUri != null) {
            syncNow()
        }
    }

    /**
     * Binds a user-chosen SAF directory URI and immediately kicks off a full bidirectional sync.
     * Increments [bindingEpoch] so any in-flight sync for a previous folder aborts cleanly,
     * while preserving per-scope outbox & confirmed deletion history for all scopes (R2-01).
     */
    fun bindFolder(treeUri: Uri) {
        val flags = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
        val oldUri = boundTreeUri
        val takeResult = runCatching {
            appContext.contentResolver.takePersistableUriPermission(treeUri, flags)
        }
        if (takeResult.isFailure) {
            val err = takeResult.exceptionOrNull()
            val errMsg = err?.message ?: err?.javaClass?.simpleName ?: "unknown"
            CustomDiagnosticLogStore.shared.log(
                CustomDiagLevel.WARN,
                CustomDiagModule.CLOUD_SYNC,
                "saf_permission_lost",
                kv = mapOf("stage" to "bind_take_perm", "error" to errMsg)
            )
            _state.update {
                it.copy(lastSyncError = "无法获取新同步目录的持久读写权限，已保留原绑定：$errMsg")
            }
            return
        }
        val displayName = resolveDisplayName(treeUri)
        val newScopeId = currentScopeId(treeUri)
        boundTreeUri = treeUri
        bindingState.update(newScopeId)
        prefs.edit()
            .putString(KEY_TREE_URI, treeUri.toString())
            .putString(KEY_DISPLAY_NAME, displayName)
            .apply {
                if (newScopeId != null) putString(KEY_SCOPE_ID, newScopeId) else remove(KEY_SCOPE_ID)
            }
            .apply()
        if (oldUri != null && oldUri.toString() != treeUri.toString()) {
            runCatching {
                appContext.contentResolver.releasePersistableUriPermission(oldUri, flags)
            }
        }
        _state.update {
            it.copy(
                isBound = true,
                folderDisplayName = displayName,
                lastSyncError = null
            )
        }
        syncNow()
    }

    /**
     * Unbinds the current sync folder without deleting any local/remote trip files or
     * per-scope outbox/confirmed deletion history (R2-01).
     */
    fun unbindFolder() {
        val oldUri = boundTreeUri
        boundTreeUri = null
        bindingState.update(null)
        if (oldUri != null) {
            val flags = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
            runCatching {
                appContext.contentResolver.releasePersistableUriPermission(oldUri, flags)
            }
        }
        prefs.edit()
            .remove(KEY_TREE_URI)
            .remove(KEY_SCOPE_ID)
            .remove(KEY_DISPLAY_NAME)
            .remove(KEY_LAST_SYNCED_AT)
            .remove(KEY_LAST_SYNC_SUMMARY)
            .apply()
        _state.value = TripCloudFolderState()
    }

    /** Runs a full idempotent bidirectional sync in the background. */
    fun syncNow(onComplete: ((TripFolderSyncReport) -> Unit)? = null) {
        val snap = bindingState.snapshot()
        val uri = boundTreeUri ?: return
        if (!snap.isBound) return
        val expectedEpoch = snap.epoch
        scope.launch {
            syncMutex.withLock {
                if (bindingState.currentEpoch() != expectedEpoch || boundTreeUri?.toString() != uri.toString()) {
                    return@withLock
                }
                val resolvedScopeId = currentScopeId(uri) ?: return@withLock
                val applyOutcome = bindingState.applyResolvedBookmarkScope(
                    resolvedScopeId = resolvedScopeId,
                    expectedEpoch = expectedEpoch
                ) { persisted ->
                    prefs.edit().putString(KEY_SCOPE_ID, persisted).apply()
                }
                val (activeEpoch, scopeId) = when (applyOutcome) {
                    is BookmarkResolutionApplyOutcome.Backfilled -> applyOutcome.epoch to applyOutcome.scopeId
                    is BookmarkResolutionApplyOutcome.Unchanged -> applyOutcome.epoch to applyOutcome.scopeId
                    is BookmarkResolutionApplyOutcome.UpdatedMismatch -> applyOutcome.newEpoch to applyOutcome.scopeId
                    is BookmarkResolutionApplyOutcome.RejectedStale -> return@withLock
                }
                val shouldAbort: () -> Boolean = {
                    bindingState.currentEpoch() != activeEpoch || boundTreeUri?.toString() != uri.toString()
                }
                _state.update { it.copy(isSyncing = true, lastSyncError = null) }
                val report = try {
                    val backend = SafSyncFolderBackend(appContext, uri)
                    val syncReport = TripFolderSyncEngine.syncNow(
                        localStore = tripRecorderStore,
                        backend = backend,
                        outboxStore = outboxStore,
                        scopeId = scopeId,
                        shouldAbort = shouldAbort
                    )
                    // Drain any concurrent user mutations queued while syncNow was executing.
                    if (!shouldAbort() && outboxStore.hasPendingWork(scopeId)) {
                        TripFolderSyncEngine.drainOutbox(
                            localStore = tripRecorderStore,
                            backend = backend,
                            outboxStore = outboxStore,
                            scopeId = scopeId,
                            shouldAbort = shouldAbort
                        )
                    }
                    syncReport
                } catch (ce: CancellationException) {
                    throw ce
                } catch (t: Throwable) {
                    val isPermErr = t is SecurityException
                    CustomDiagnosticLogStore.shared.log(
                        CustomDiagLevel.ERROR,
                        CustomDiagModule.CLOUD_SYNC,
                        if (isPermErr) "saf_permission_lost" else "cloud_sync_failed",
                        kv = mapOf("error" to (t.message ?: t.javaClass.simpleName))
                    )
                    TripFolderSyncReport(
                        failedCount = 1,
                        errors = listOf("同步失败：${t.message ?: t.javaClass.simpleName}")
                    )
                }

                if (shouldAbort()) {
                    _state.update { it.copy(isSyncing = false) }
                    return@withLock
                }

                val errMsg = report.errors.firstOrNull()
                if (report.failedCount > 0 || errMsg != null) {
                    CustomDiagnosticLogStore.shared.log(
                        CustomDiagLevel.WARN,
                        CustomDiagModule.CLOUD_SYNC,
                        "cloud_sync_failed",
                        kv = mapOf(
                            "failed" to report.failedCount.toString(),
                            "error" to (errMsg ?: "unknown")
                        )
                    )
                } else {
                    CustomDiagnosticLogStore.shared.log(
                        CustomDiagLevel.INFO,
                        CustomDiagModule.CLOUD_SYNC,
                        "cloud_sync_completed",
                        kv = mapOf(
                            "pulled" to report.pulledCount.toString(),
                            "pushed" to report.pushedCount.toString(),
                            "updated" to report.updatedLocalCount.toString(),
                            "deleted" to report.deletedLocalCount.toString()
                        )
                    )
                }
                prefs.edit()
                    .putLong(KEY_LAST_SYNCED_AT, report.syncedAt.toLong())
                    .putString(KEY_LAST_SYNC_SUMMARY, report.summaryText)
                    .apply()
                _state.update {
                    it.copy(
                        isSyncing = false,
                        lastSyncedAtSec = report.syncedAt,
                        lastSyncSummary = report.summaryText,
                        lastSyncError = errMsg
                    )
                }

                if (report.pulledCount > 0 || report.updatedLocalCount > 0 || report.deletedLocalCount > 0) {
                    onLocalTripsChanged()
                }
                onComplete?.invoke(report)
            }
        }
    }

    private fun drainOutboxInBackground(uri: Uri, scopeId: String, expectedEpoch: Long) {
        scope.launch {
            syncMutex.withLock {
                if (bindingState.currentEpoch() != expectedEpoch || boundTreeUri?.toString() != uri.toString()) {
                    return@withLock
                }
                val resolvedScopeId = currentScopeId(uri) ?: return@withLock
                val applyOutcome = bindingState.applyResolvedBookmarkScope(
                    resolvedScopeId = resolvedScopeId,
                    expectedEpoch = expectedEpoch
                ) { persisted ->
                    prefs.edit().putString(KEY_SCOPE_ID, persisted).apply()
                }
                val (activeEpoch, activeScopeId) = when (applyOutcome) {
                    is BookmarkResolutionApplyOutcome.Backfilled -> applyOutcome.epoch to applyOutcome.scopeId
                    is BookmarkResolutionApplyOutcome.Unchanged -> applyOutcome.epoch to applyOutcome.scopeId
                    is BookmarkResolutionApplyOutcome.UpdatedMismatch -> applyOutcome.newEpoch to applyOutcome.scopeId
                    is BookmarkResolutionApplyOutcome.RejectedStale -> return@withLock
                }
                val shouldAbort: () -> Boolean = {
                    bindingState.currentEpoch() != activeEpoch || boundTreeUri?.toString() != uri.toString()
                }
                try {
                    val backend = SafSyncFolderBackend(appContext, uri)
                    val drain = TripFolderSyncEngine.drainOutbox(
                        localStore = tripRecorderStore,
                        backend = backend,
                        outboxStore = outboxStore,
                        scopeId = activeScopeId,
                        shouldAbort = shouldAbort
                    )
                    if (!shouldAbort() && drain.failedCount > 0) {
                        _state.update { it.copy(lastSyncError = drain.errors.firstOrNull() ?: "自动同步队列重试失败") }
                    }
                } catch (ce: CancellationException) {
                    throw ce
                } catch (t: Throwable) {
                    if (!shouldAbort()) {
                        _state.update { it.copy(lastSyncError = "自动同步队列失败：${t.message}") }
                    }
                }
            }
        }
    }

    private fun resolveDisplayName(treeUri: Uri): String {
        val docId = runCatching { DocumentsContract.getTreeDocumentId(treeUri) }.getOrNull()
        if (!docId.isNullOrBlank()) {
            val cleaned = docId.substringAfter(':', docId).trim('/')
            if (cleaned.isNotEmpty()) return cleaned
        }
        return treeUri.lastPathSegment?.substringAfter(':', treeUri.lastPathSegment ?: "同步文件夹")
            ?.ifBlank { "同步文件夹" }
            ?: "同步文件夹"
    }

    companion object {
        private const val PREFS_NAME = "ninebotdash_trip_sync_prefs"
        private const val KEY_TREE_URI = "sync.treeUri"
        private const val KEY_SCOPE_ID = "sync.scopeId"
        private const val KEY_DISPLAY_NAME = "sync.displayName"
        private const val KEY_LAST_SYNCED_AT = "sync.lastSyncedAt"
        private const val KEY_LAST_SYNC_SUMMARY = "sync.lastSyncSummary"
    }
}

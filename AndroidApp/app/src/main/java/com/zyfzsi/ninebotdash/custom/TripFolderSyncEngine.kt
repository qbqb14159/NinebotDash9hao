// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.custom

import android.content.Context
import android.net.Uri
import android.provider.DocumentsContract
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction
import java.security.MessageDigest
import java.util.Locale
import java.util.UUID
import kotlin.math.abs

/**
 * Strict read outcome for tombstone / outbox directories.
 * Separates confirmed empty/missing directory from permission/I/O failures so sync fails closed.
 */
sealed class TripTombstoneReadOutcome {
    data class Loaded(val sessionIds: Set<String>) : TripTombstoneReadOutcome()
    data class IOFailure(val error: TripPersistenceError) : TripTombstoneReadOutcome()
}

/**
 * Generic fail-closed read outcome for structured outbox entries (pending saves with `opSeq`,
 * two-phase pending deletions, etc.).
 */
sealed class TripOutboxReadOutcome<out T> {
    data class Loaded<T>(val value: T) : TripOutboxReadOutcome<T>()
    data class IOFailure(val error: TripPersistenceError) : TripOutboxReadOutcome<Nothing>()
}

/** Three-state cloud sync folder binding status (R4-01). */
sealed class TripCloudBindingStatus {
    abstract val scopeId: String?

    val isBound: Boolean
        get() = this !is Unbound

    val isPendingResolution: Boolean
        get() = this is BoundPendingResolution

    data object Unbound : TripCloudBindingStatus() {
        override val scopeId: String?
            get() = null
    }

    data object BoundPendingResolution : TripCloudBindingStatus() {
        override val scopeId: String?
            get() = null
    }

    data class Bound(override val scopeId: String) : TripCloudBindingStatus()
}

/** Result of applying a freshly resolved folder scope ID back to [TripCloudBindingState] (R4-01). */
sealed class BookmarkResolutionApplyOutcome {
    data class Backfilled(val epoch: Long, val scopeId: String) : BookmarkResolutionApplyOutcome()
    data class Unchanged(val epoch: Long, val scopeId: String) : BookmarkResolutionApplyOutcome()
    data class UpdatedMismatch(
        val previousScopeId: String,
        val newEpoch: Long,
        val scopeId: String
    ) : BookmarkResolutionApplyOutcome()
    data class RejectedStale(
        val currentEpoch: Long,
        val currentStatus: TripCloudBindingStatus
    ) : BookmarkResolutionApplyOutcome()
}

/** Immutable snapshot of the currently bound cloud sync folder scope and monotonic epoch (R3-01, R3-03, R4-01). */
data class TripCloudBindingSnapshot(
    val epoch: Long,
    val status: TripCloudBindingStatus
) {
    constructor(epoch: Long, scopeId: String?) : this(
        epoch = epoch,
        status = scopeId?.trim()?.takeIf { it.isNotEmpty() }
            ?.let { TripCloudBindingStatus.Bound(it) }
            ?: TripCloudBindingStatus.Unbound
    )

    val scopeId: String?
        get() = status.scopeId

    val isBound: Boolean
        get() = status.isBound

    val isPendingResolution: Boolean
        get() = status.isPendingResolution
}

/**
 * Thread-safe single source of truth for the currently bound cloud sync folder status, scope, and epoch
 * (R3-01, R3-03, R4-01). Shared directly by [TripCloudFolderManager],
 * [TripSyncOutboxStore.makeCloudDeletionTransactionHooks], and [TripArchiveTransfer.importData]
 * so production and tests execute the exact same state machine.
 */
class TripCloudBindingState(
    initialStatus: TripCloudBindingStatus,
    initialEpoch: Long = 0L
) {
    private val lock = Any()
    private var epoch: Long = initialEpoch
    private var status: TripCloudBindingStatus = normalizeStatus(initialStatus)

    constructor(initialScopeId: String? = null) : this(
        initialStatus = initialScopeId?.trim()?.takeIf { it.isNotEmpty() }
            ?.let { TripCloudBindingStatus.Bound(it) }
            ?: TripCloudBindingStatus.Unbound,
        initialEpoch = 0L
    )

    fun snapshot(): TripCloudBindingSnapshot = synchronized(lock) {
        TripCloudBindingSnapshot(epoch = epoch, status = status)
    }

    fun currentEpoch(): Long = synchronized(lock) { epoch }

    fun currentStatus(): TripCloudBindingStatus = synchronized(lock) { status }

    fun currentScopeId(): String? = synchronized(lock) { status.scopeId }

    fun update(newScopeId: String?): TripCloudBindingSnapshot {
        val newStatus = newScopeId?.trim()?.takeIf { it.isNotEmpty() }
            ?.let { TripCloudBindingStatus.Bound(it) }
            ?: TripCloudBindingStatus.Unbound
        return update(newStatus)
    }

    fun update(newStatus: TripCloudBindingStatus): TripCloudBindingSnapshot = synchronized(lock) {
        epoch += 1L
        status = normalizeStatus(newStatus)
        TripCloudBindingSnapshot(epoch = epoch, status = status)
    }

    /**
     * Restores persisted binding state on startup (R4-01):
     * - No persisted folder -> [TripCloudBindingStatus.Unbound]
     * - Persisted folder + non-blank [persistedScopeId] -> [TripCloudBindingStatus.Bound]
     * - Persisted folder + missing/blank [persistedScopeId] -> [TripCloudBindingStatus.BoundPendingResolution]
     */
    fun restorePersistedBinding(
        hasPersistedFolder: Boolean,
        persistedScopeId: String?
    ): TripCloudBindingSnapshot = synchronized(lock) {
        epoch += 1L
        val trimmed = persistedScopeId?.trim()?.takeIf { it.isNotEmpty() }
        status = when {
            !hasPersistedFolder -> TripCloudBindingStatus.Unbound
            trimmed != null -> TripCloudBindingStatus.Bound(trimmed)
            else -> TripCloudBindingStatus.BoundPendingResolution
        }
        TripCloudBindingSnapshot(epoch = epoch, status = status)
    }

    /**
     * Atomically applies a resolved folder scope ID under [lock], guarding against stale
     * concurrent folder switches or unbinds via [expectedEpoch] (R4-01).
     */
    fun applyResolvedBookmarkScope(
        resolvedScopeId: String,
        expectedEpoch: Long,
        persistScopeId: ((String) -> Unit)? = null
    ): BookmarkResolutionApplyOutcome = synchronized(lock) {
        val trimmed = resolvedScopeId.trim()
        if (trimmed.isEmpty() || epoch != expectedEpoch) {
            return@synchronized BookmarkResolutionApplyOutcome.RejectedStale(
                currentEpoch = epoch,
                currentStatus = status
            )
        }
        when (val current = status) {
            TripCloudBindingStatus.Unbound -> {
                BookmarkResolutionApplyOutcome.RejectedStale(
                    currentEpoch = epoch,
                    currentStatus = current
                )
            }
            TripCloudBindingStatus.BoundPendingResolution -> {
                status = TripCloudBindingStatus.Bound(trimmed)
                persistScopeId?.invoke(trimmed)
                BookmarkResolutionApplyOutcome.Backfilled(epoch = epoch, scopeId = trimmed)
            }
            is TripCloudBindingStatus.Bound -> {
                if (current.scopeId == trimmed) {
                    persistScopeId?.invoke(trimmed)
                    BookmarkResolutionApplyOutcome.Unchanged(epoch = epoch, scopeId = trimmed)
                } else {
                    epoch += 1L
                    status = TripCloudBindingStatus.Bound(trimmed)
                    persistScopeId?.invoke(trimmed)
                    BookmarkResolutionApplyOutcome.UpdatedMismatch(
                        previousScopeId = current.scopeId,
                        newEpoch = epoch,
                        scopeId = trimmed
                    )
                }
            }
        }
    }

    private fun normalizeStatus(raw: TripCloudBindingStatus): TripCloudBindingStatus = when (raw) {
        is TripCloudBindingStatus.Bound -> {
            val trimmed = raw.scopeId.trim()
            if (trimmed.isEmpty()) TripCloudBindingStatus.Unbound else TripCloudBindingStatus.Bound(trimmed)
        }
        else -> raw
    }
}

/**
 * Structured representation of a local crash-safe deletion marker (`CustomTrips/Deleted/<id>.deleted`) (R4-02, R5-02).
 */
data class LocalDeletionMarkerRecord(
    val sessionId: String,
    val deletedAt: Double? = null,
    val scopeId: String? = null,
    val transactionId: String? = null,
    val stage: String? = null
) {
    /** Returns `true` iff this marker carries a complete attributed cloud-deletion transaction (`scopeId` + `transactionId` + `stage == local_delete_intent`). */
    val hasAttributedTransaction: Boolean
        get() = !scopeId.isNullOrBlank() && !transactionId.isNullOrBlank() && stage == VALID_LOCAL_DELETE_INTENT_STAGE

    /**
     * Strict attribution match: returns `true` ONLY when `stage == "local_delete_intent"` and both
     * `scopeId` and `transactionId` are non-blank and equal to the expected values.
     * Missing, blank, or mismatched fields ALWAYS return `false`.
     */
    fun matchesTransaction(scopeId: String, transactionId: String?): Boolean {
        if (stage != VALID_LOCAL_DELETE_INTENT_STAGE) return false
        val expectedScope = scopeId.trim()
        val expectedTx = transactionId?.trim().orEmpty()
        val actualScope = this.scopeId?.trim().orEmpty()
        val actualTx = this.transactionId?.trim().orEmpty()
        if (expectedScope.isEmpty() || expectedTx.isEmpty() || actualScope.isEmpty() || actualTx.isEmpty()) {
            return false
        }
        return actualScope == expectedScope && actualTx == expectedTx
    }

    companion object {
        const val VALID_LOCAL_DELETE_INTENT_STAGE: String = "local_delete_intent"
    }
}

/** Fail-closed read outcome for a single local deletion marker in `CustomTrips/Deleted/` (R4-02, R5-02). */
sealed class LocalDeletionMarkerReadOutcome {
    data object NotFound : LocalDeletionMarkerReadOutcome()
    data class Loaded(val marker: LocalDeletionMarkerRecord) : LocalDeletionMarkerReadOutcome()
    data class IOFailure(val error: TripPersistenceError) : LocalDeletionMarkerReadOutcome()
}

/** Per-file failure entry produced when scanning `CustomTrips/Deleted/` (R5-02). */
data class LocalDeletionMarkerFailure(
    val fileName: String,
    val fileStem: String,
    val error: TripPersistenceError
)

/** Fail-closed directory scan outcome for `CustomTrips/Deleted/` (R5-02). */
sealed class LocalDeletionMarkerScanOutcome {
    data class Scanned(
        val validMarkers: List<LocalDeletionMarkerRecord>,
        val failures: List<LocalDeletionMarkerFailure>
    ) : LocalDeletionMarkerScanOutcome()

    data class DirectoryFailure(val error: TripPersistenceError) : LocalDeletionMarkerScanOutcome()
}

/**
 * Immutable transaction context captured ONCE at the start of a user-initiated local deletion (R3-01, R4-01).
 * Guarantees `prepare`, `commit`, `rollback`, and `releaseActive` always target the exact original
 * `scopeId`, `bindingEpoch`, `transactionId`, and `bindingStatus` even if the user switches or unbinds folders.
 */
/** Per-owner lifecycle state for an in-process deletion lease (R8 Phase 2, Codex Correction #2). */
internal enum class LeaseLifecycleState {
    UNPREPARED,
    ACTIVE,
    RELEASED,
    COMMITTED,
    ROLLED_BACK,
    SUPERSEDED,
    CLEARED
}

/**
 * Per-`ownerToken` lease lifecycle tracker attached to a [TripDeleteTransactionContext].
 * All reads and writes MUST execute while holding [TripSyncOutboxStore.lock] (zero nested locks).
 */
internal class LeaseLifecycleHandle {
    private val statesByOwner = HashMap<String, LeaseLifecycleState>()

    fun stateFor(ownerToken: String): LeaseLifecycleState =
        statesByOwner[ownerToken] ?: LeaseLifecycleState.UNPREPARED

    fun markActive(ownerToken: String) {
        statesByOwner[ownerToken] = LeaseLifecycleState.ACTIVE
    }

    fun markTerminated(ownerToken: String, terminalState: LeaseLifecycleState) {
        statesByOwner[ownerToken] = terminalState
    }
}

data class TripDeleteTransactionContext(
    val sessionId: String,
    val scopeId: String?,
    val bindingEpoch: Long,
    val transactionId: String = UUID.randomUUID().toString(),
    val bindingStatus: TripCloudBindingStatus = scopeId?.trim()?.takeIf { it.isNotEmpty() }
        ?.let { TripCloudBindingStatus.Bound(it) }
        ?: TripCloudBindingStatus.Unbound
) {
    /**
     * Per-instance lease identity placed in the class body (NOT primary constructor) so 5-field
     * `equals`/`hashCode` remain unchanged and `.copy(...)` allocates a fresh lease identity.
     */
    internal val leaseToken: String = UUID.randomUUID().toString()
    internal val leaseLifecycle: LeaseLifecycleHandle = LeaseLifecycleHandle()
}

/** Two-phase state of a durable cloud-sync pending deletion entry (R2-03, R3-01). */
enum class PendingDeletionState(val rawValue: String) {
    PREPARING("preparing"),
    COMMITTED("committed");

    companion object {
        fun fromRawStrict(raw: String?): PendingDeletionState? = when {
            raw.equals("preparing", ignoreCase = true) -> PREPARING
            raw.equals("committed", ignoreCase = true) -> COMMITTED
            else -> null
        }

        fun fromRaw(raw: String?): PendingDeletionState =
            if (raw.equals("preparing", ignoreCase = true)) PREPARING else COMMITTED
    }
}

data class PendingDeletionEntry(
    val sessionId: String,
    val state: PendingDeletionState,
    val updatedAt: Double,
    val transactionId: String? = null
)

/**
 * Outcome summary of a bidirectional folder sync run ([TripFolderSyncEngine.syncNow]).
 * 1:1 port of iOS `TripFolderSyncReport`.
 */
data class TripFolderSyncReport(
    val pushedCount: Int = 0,
    val pulledCount: Int = 0,
    val updatedLocalCount: Int = 0,
    val updatedRemoteCount: Int = 0,
    val deletedLocalCount: Int = 0,
    val deletedRemoteCount: Int = 0,
    val skippedCount: Int = 0,
    val failedCount: Int = 0,
    val errors: List<String> = emptyList(),
    val syncedAt: Double = System.currentTimeMillis() / 1000.0
) {
    val totalChangedCount: Int
        get() = pushedCount + pulledCount + updatedLocalCount + updatedRemoteCount +
            deletedLocalCount + deletedRemoteCount

    val summaryText: String
        get() {
            val parts = mutableListOf<String>()
            if (pushedCount > 0) parts.add("上传 $pushedCount")
            if (pulledCount > 0) parts.add("拉取 $pulledCount")
            if (updatedLocalCount > 0) parts.add("更新本地 $updatedLocalCount")
            if (updatedRemoteCount > 0) parts.add("更新云端 $updatedRemoteCount")
            val totalDeleted = deletedLocalCount + deletedRemoteCount
            if (totalDeleted > 0) parts.add("同步删除 $totalDeleted")
            if (failedCount > 0) parts.add("异常 $failedCount")
            if (parts.isEmpty()) {
                return if (skippedCount > 0) "已是最新（核对 $skippedCount 条）" else "已是最新"
            }
            return parts.joinToString(" · ")
        }
}

/** Outcome of draining persistent outbox saves/deletions to a bound sync folder. */
data class TripOutboxDrainReport(
    val pushedDeletions: Int = 0,
    val pushedSaves: Int = 0,
    val skippedCount: Int = 0,
    val failedCount: Int = 0,
    val errors: List<String> = emptyList()
)

/**
 * Per-scope durable sync outbox & confirmed-deletion store (1:1 port of iOS `TripSyncOutboxStore`).
 *
 * Strictly isolated from Stage 2 local crash-safe `CustomTrips/Deleted/` (R2-01):
 * - `SyncPendingDeletions/<scopeId>/<safeId>.pending` (2-phase `PREPARING` / `COMMITTED` intent; R2-03)
 * - `SyncConfirmedDeletions/<scopeId>/<safeId>.deleted` (per-scope confirmed remote tombstone history; R2-01)
 * - `SyncPendingSaves/<scopeId>/<safeId>.pending` (monotonic `opSeq` for CAS clear; R2-02)
 */
internal sealed class ActiveTransactionLeaseKey {
    data class Attributed(val transactionId: String) : ActiveTransactionLeaseKey()
    object UnattributedLegacy : ActiveTransactionLeaseKey()
}

/**
 * Lease slot strictly separating named (`ownerToken`-bearing) holders from anonymous direct-Store holders
 * (R8 Phase 2). Anonymous releases/rollbacks can never consume named tokens or delete a shared `.pending` file.
 */
internal class LeaseSlot {
    val tokens = LinkedHashMap<String, LeaseLifecycleHandle?>()
    var anonymousCount: Int = 0

    fun hasNamedHolders(): Boolean = tokens.isNotEmpty()

    fun hasAnonymousHolders(): Boolean = anonymousCount > 0

    fun hasAnyHolders(): Boolean = tokens.isNotEmpty() || anonymousCount > 0

    fun hasOtherActiveHolders(excludingOwnerToken: String?): Boolean {
        return if (excludingOwnerToken != null) {
            anonymousCount > 0 || tokens.keys.any { it != excludingOwnerToken }
        } else {
            tokens.isNotEmpty() || anonymousCount > 1
        }
    }

    val isEmpty: Boolean
        get() = tokens.isEmpty() && anonymousCount <= 0
}

internal enum class CommitPendingDeletionOutcome {
    COMMITTED_NOW,
    ALREADY_COMMITTED,
    REJECTED
}

internal enum class RollbackPendingDeletionOutcome {
    ROLLED_BACK_DISK,
    RELEASED_OWN_LEASE_SHARED,
    REJECTED_NOT_OWNED,
    NOOP_MISMATCH
}

/** O(1) FIFO-evicting bounded token set for retired lease tokens (R8 Batch 3). */
internal class BoundedTokenSet(private val maxCapacity: Int) {
    private val items = LinkedHashSet<String>()

    fun insert(token: String) {
        if (maxCapacity <= 0) return
        if (token in items) return
        while (items.size >= maxCapacity) {
            val oldest = items.iterator().next()
            items.remove(oldest)
        }
        items.add(token)
    }

    operator fun contains(token: String): Boolean = token in items
}

internal data class CommittedLeaseReceipt(
    val scopeId: String,
    val sessionId: String,
    val transactionId: String?
)

/** O(1) FIFO-evicting bounded token map for committed lease receipts (R8 Batch 3). */
internal class BoundedTokenMap<V>(private val maxCapacity: Int) {
    private val items = LinkedHashMap<String, V>()

    fun put(token: String, value: V) {
        if (maxCapacity <= 0) return
        if (token in items) {
            items[token] = value
            return
        }
        while (items.size >= maxCapacity) {
            val oldestKey = items.keys.iterator().next()
            items.remove(oldestKey)
        }
        items[token] = value
    }

    operator fun get(token: String): V? = items[token]

    fun removeIf(predicate: (Map.Entry<String, V>) -> Boolean) {
        val it = items.entries.iterator()
        while (it.hasNext()) {
            if (predicate(it.next())) {
                it.remove()
            }
        }
    }
}

class TripSyncOutboxStore internal constructor(
    val storageDir: File,
    private val fileSystem: TripFileSystem = DefaultTripFileSystem(),
    retiredLeaseTokensCapacity: Int,
    committedLeaseReceiptsCapacity: Int
) {
    constructor(
        storageDir: File,
        fileSystem: TripFileSystem = DefaultTripFileSystem()
    ) : this(
        storageDir = storageDir,
        fileSystem = fileSystem,
        retiredLeaseTokensCapacity = DEFAULT_RETIRED_LEASE_TOKENS_CAPACITY,
        committedLeaseReceiptsCapacity = DEFAULT_COMMITTED_LEASE_RECEIPTS_CAPACITY
    )

    private val lock = Any()
    private var nextOpSeq: Long = 0L
    private val activePreparedTransactions = HashMap<String, MutableMap<ActiveTransactionLeaseKey, LeaseSlot>>()
    private val activeLeaseGeneration = HashMap<String, Long>()
    private val retiredLeaseTokens = BoundedTokenSet(retiredLeaseTokensCapacity)
    private val committedLeaseReceipts = BoundedTokenMap<CommittedLeaseReceipt>(committedLeaseReceiptsCapacity)

    private fun activeTxKey(scopeId: String, sessionId: String): String =
        "${sanitizeScopeId(scopeId)}::${TripFolderSyncEngine.sanitizeSessionId(sessionId)}"

    private fun normalizeTransactionId(transactionId: String?): String? =
        transactionId?.takeIf { it.isNotBlank() }

    private fun leaseKeyFor(transactionId: String?): ActiveTransactionLeaseKey {
        val tx = normalizeTransactionId(transactionId)
        return if (tx != null) ActiveTransactionLeaseKey.Attributed(tx) else ActiveTransactionLeaseKey.UnattributedLegacy
    }

    private fun bumpGenerationLocked(key: String) {
        activeLeaseGeneration[key] = (activeLeaseGeneration[key] ?: 0L) + 1L
    }

    private fun hasAnyActiveLeaseLocked(key: String): Boolean =
        activePreparedTransactions[key]?.values?.any { it.hasAnyHolders() } == true

    private fun hasAnyAttributedActiveLeaseLocked(key: String): Boolean =
        activePreparedTransactions[key]?.any { (k, slot) ->
            k is ActiveTransactionLeaseKey.Attributed && slot.hasAnyHolders()
        } == true

    private fun registerActivePreparedTransactionLocked(
        sessionId: String,
        scopeId: String,
        transactionId: String?,
        ownerToken: String? = null,
        lifecycleHandle: LeaseLifecycleHandle? = null
    ) {
        val key = activeTxKey(scopeId, sessionId)
        val leaseKey = leaseKeyFor(transactionId)
        val slots = activePreparedTransactions.getOrPut(key) { LinkedHashMap() }
        val slot = slots.getOrPut(leaseKey) { LeaseSlot() }
        if (ownerToken != null) {
            if (ownerToken !in slot.tokens) {
                slot.tokens[ownerToken] = lifecycleHandle
                lifecycleHandle?.markActive(ownerToken)
                bumpGenerationLocked(key)
            } else {
                lifecycleHandle?.markActive(ownerToken)
            }
        } else {
            slot.anonymousCount += 1
            bumpGenerationLocked(key)
        }
    }

    private fun unregisterActivePreparedTransactionLocked(
        sessionId: String,
        scopeId: String,
        transactionId: String?,
        ownerToken: String? = null,
        lifecycleHandle: LeaseLifecycleHandle? = null,
        terminalState: LeaseLifecycleState = LeaseLifecycleState.RELEASED
    ) {
        val key = activeTxKey(scopeId, sessionId)
        val leaseKey = leaseKeyFor(transactionId)
        val slots = activePreparedTransactions[key]
        val slot = slots?.get(leaseKey)
        if (ownerToken != null) {
            if (slot != null && ownerToken in slot.tokens) {
                val storedHandle = slot.tokens.remove(ownerToken)
                (storedHandle ?: lifecycleHandle)?.markTerminated(ownerToken, terminalState)
                retiredLeaseTokens.insert(ownerToken)
                if (slot.isEmpty) {
                    slots.remove(leaseKey)
                }
                if (slots.isEmpty()) {
                    activePreparedTransactions.remove(key)
                }
                bumpGenerationLocked(key)
            } else if (lifecycleHandle != null && lifecycleHandle.stateFor(ownerToken) == LeaseLifecycleState.ACTIVE) {
                lifecycleHandle.markTerminated(ownerToken, terminalState)
                retiredLeaseTokens.insert(ownerToken)
            }
            return
        }
        // Anonymous release: strictly touches anonymousCount only, never named tokens.
        if (slot != null && slot.anonymousCount > 0) {
            slot.anonymousCount -= 1
            if (slot.isEmpty) {
                slots.remove(leaseKey)
            }
            if (slots.isEmpty()) {
                activePreparedTransactions.remove(key)
            }
            bumpGenerationLocked(key)
        }
    }

    private fun terminateSlotLocked(
        sessionId: String,
        scopeId: String,
        leaseKey: ActiveTransactionLeaseKey,
        terminalState: LeaseLifecycleState
    ) {
        val key = activeTxKey(scopeId, sessionId)
        val slots = activePreparedTransactions[key] ?: return
        val removed = slots.remove(leaseKey) ?: return
        val sanitizedScope = sanitizeScopeId(scopeId)
        val safeId = TripFolderSyncEngine.sanitizeSessionId(sessionId)
        val txId = (leaseKey as? ActiveTransactionLeaseKey.Attributed)?.transactionId
        for ((tok, handle) in removed.tokens) {
            handle?.markTerminated(tok, terminalState)
            retiredLeaseTokens.insert(tok)
            if (terminalState == LeaseLifecycleState.COMMITTED) {
                committedLeaseReceipts.put(
                    tok,
                    CommittedLeaseReceipt(scopeId = sanitizedScope, sessionId = safeId, transactionId = txId)
                )
            }
        }
        if (slots.isEmpty()) {
            activePreparedTransactions.remove(key)
        }
        bumpGenerationLocked(key)
    }

    private fun supersedeOtherActiveLeasesLocked(
        sessionId: String,
        scopeId: String,
        keepKey: ActiveTransactionLeaseKey
    ) {
        val key = activeTxKey(scopeId, sessionId)
        val slots = activePreparedTransactions[key] ?: return
        var removedAny = false
        val it = slots.entries.iterator()
        while (it.hasNext()) {
            val entry = it.next()
            if (entry.key != keepKey) {
                for ((tok, handle) in entry.value.tokens) {
                    handle?.markTerminated(tok, LeaseLifecycleState.SUPERSEDED)
                    retiredLeaseTokens.insert(tok)
                }
                it.remove()
                removedAny = true
            }
        }
        if (slots.isEmpty()) {
            activePreparedTransactions.remove(key)
        }
        if (removedAny) {
            bumpGenerationLocked(key)
        }
    }

    fun isActivePreparedTransaction(sessionId: String, scopeId: String, transactionId: String? = null): Boolean =
        synchronized(lock) {
            val slots = activePreparedTransactions[activeTxKey(scopeId, sessionId)] ?: return@synchronized false
            val tx = normalizeTransactionId(transactionId)
            if (tx == null) {
                slots.values.any { it.hasAnyHolders() }
            } else {
                slots[ActiveTransactionLeaseKey.Attributed(tx)]?.hasAnyHolders() == true
            }
        }

    /**
     * Releases an in-process active prepared lease (anonymous ref-counted per [ActiveTransactionLeaseKey], R8).
     * Releasing `transactionId = null` only decrements [ActiveTransactionLeaseKey.UnattributedLegacy]
     * and never wipes attributed transactions (including literal sentinel strings like `"__UNATTRIBUTED__"`),
     * nor does anonymous release ever touch named `Hooks` tokens.
     */
    fun releaseActivePreparedTransaction(
        sessionId: String,
        scopeId: String,
        transactionId: String? = null
    ) = releaseActivePreparedTransactionInternal(
        sessionId = sessionId,
        scopeId = scopeId,
        transactionId = transactionId
    )

    internal fun releaseActivePreparedTransactionInternal(
        sessionId: String,
        scopeId: String,
        transactionId: String? = null,
        ownerToken: String? = null,
        lifecycleHandle: LeaseLifecycleHandle? = null
    ) = synchronized(lock) {
        unregisterActivePreparedTransactionLocked(
            sessionId = sessionId,
            scopeId = scopeId,
            transactionId = transactionId,
            ownerToken = ownerToken,
            lifecycleHandle = lifecycleHandle,
            terminalState = LeaseLifecycleState.RELEASED
        )
    }

    fun pendingDeletionsDir(scopeId: String): File =
        File(File(storageDir, PENDING_DELETIONS_DIR_NAME), sanitizeScopeId(scopeId))

    fun confirmedDeletionsDir(scopeId: String): File =
        File(File(storageDir, CONFIRMED_DELETIONS_DIR_NAME), sanitizeScopeId(scopeId))

    fun pendingSavesDir(scopeId: String): File =
        File(File(storageDir, PENDING_SAVES_DIR_NAME), sanitizeScopeId(scopeId))

    private fun pendingDeletionFile(sessionId: String, scopeId: String): File {
        val safeId = TripFolderSyncEngine.sanitizeSessionId(sessionId)
        return File(pendingDeletionsDir(scopeId), "$safeId.$PENDING_EXT")
    }

    private fun legacyPendingDeletionFile(sessionId: String, scopeId: String): File {
        val safeId = TripFolderSyncEngine.sanitizeSessionId(sessionId)
        return File(pendingDeletionsDir(scopeId), "$safeId.${TripFolderSyncEngine.TOMBSTONE_EXT}")
    }

    private fun confirmedDeletionFile(sessionId: String, scopeId: String): File {
        val safeId = TripFolderSyncEngine.sanitizeSessionId(sessionId)
        return File(confirmedDeletionsDir(scopeId), "$safeId.${TripFolderSyncEngine.TOMBSTONE_EXT}")
    }

    private fun pendingSaveFile(sessionId: String, scopeId: String): File {
        val safeId = TripFolderSyncEngine.sanitizeSessionId(sessionId)
        return File(pendingSavesDir(scopeId), "$safeId.$PENDING_EXT")
    }

    // MARK: - Two-Phase Pending Deletions (R2-03, R3-01, R8)

    /**
     * Builds production two-phase [CloudDeletionTransactionHooks] bound to [bindingState] (R3-01 + R8).
     * Captures `(scopeId, bindingEpoch, transactionId)` ONCE in `begin` so mid-deletion folder switches
     * or unbinds can never misroute `commit` / `rollback` into a newly bound folder.
     * Each `makeCloudDeletionTransactionHooks` call generates a unique `hooksInstanceId`, isolating
     * per-`ownerToken` lease ownership and lifecycle states even when the same context is shared.
     */
    fun makeCloudDeletionTransactionHooks(
        bindingState: TripCloudBindingState,
        onCommitted: ((context: TripDeleteTransactionContext, stillMatchesBinding: Boolean) -> Unit)? = null
    ): CloudDeletionTransactionHooks {
        val hooksInstanceId = UUID.randomUUID().toString()
        fun ownerTokenFor(ctx: TripDeleteTransactionContext): String = "$hooksInstanceId::${ctx.leaseToken}"

        return CloudDeletionTransactionHooks(
            begin = { sessionId ->
                val snap = bindingState.snapshot()
                TripDeleteTransactionContext(
                    sessionId = sessionId,
                    scopeId = snap.scopeId,
                    bindingEpoch = snap.epoch,
                    bindingStatus = snap.status
                )
            },
            prepare = { ctx ->
                if (ctx.bindingStatus.isPendingResolution) {
                    throw TripPersistenceError.IOFailed(
                        "同步文件夹尚未完成首次解析，请先完成同步初始化后再删除行程（原始数据已保留）"
                    )
                }
                val sid = ctx.scopeId ?: return@CloudDeletionTransactionHooks
                preparePendingDeletionInternal(
                    sessionId = ctx.sessionId,
                    scopeId = sid,
                    transactionId = ctx.transactionId,
                    ownerToken = ownerTokenFor(ctx),
                    lifecycleHandle = ctx.leaseLifecycle
                )
            },
            commit = { ctx ->
                val sid = ctx.scopeId ?: return@CloudDeletionTransactionHooks
                val outcome = commitPendingDeletionInternal(
                    sessionId = ctx.sessionId,
                    scopeId = sid,
                    transactionId = ctx.transactionId,
                    ownerToken = ownerTokenFor(ctx),
                    lifecycleHandle = ctx.leaseLifecycle,
                    requireOwnedLease = true
                )
                when (outcome) {
                    CommitPendingDeletionOutcome.COMMITTED_NOW -> {
                        val stillMatches = bindingState.currentEpoch() == ctx.bindingEpoch &&
                            bindingState.currentScopeId() == sid
                        onCommitted?.invoke(ctx, stillMatches)
                    }
                    CommitPendingDeletionOutcome.ALREADY_COMMITTED -> Unit
                    CommitPendingDeletionOutcome.REJECTED -> {
                        throw TripPersistenceError.IOFailed(
                            "云同步删除事务提交被 CAS 拒绝（事务已被新事务取代、未持有有效租约或状态不匹配）"
                        )
                    }
                }
            },
            rollback = { ctx ->
                val sid = ctx.scopeId ?: return@CloudDeletionTransactionHooks
                val outcome = rollbackPendingDeletionInternal(
                    sessionId = ctx.sessionId,
                    scopeId = sid,
                    transactionId = ctx.transactionId,
                    ownerToken = ownerTokenFor(ctx),
                    lifecycleHandle = ctx.leaseLifecycle,
                    requireOwnedLease = true
                )
                if (outcome == RollbackPendingDeletionOutcome.REJECTED_NOT_OWNED) {
                    throw TripPersistenceError.IOFailed(
                        "云同步删除事务回滚被拒绝（当前句柄未持有有效活跃租约）"
                    )
                }
            },
            releaseActive = { ctx ->
                val sid = ctx.scopeId ?: return@CloudDeletionTransactionHooks
                releaseActivePreparedTransactionInternal(
                    sessionId = ctx.sessionId,
                    scopeId = sid,
                    transactionId = ctx.transactionId,
                    ownerToken = ownerTokenFor(ctx),
                    lifecycleHandle = ctx.leaseLifecycle
                )
            }
        )
    }

    @Throws(IOException::class)
    fun preparePendingDeletion(
        sessionId: String,
        scopeId: String,
        nowSec: Double = System.currentTimeMillis() / 1000.0,
        transactionId: String? = null
    ): Boolean = preparePendingDeletionInternal(
        sessionId = sessionId,
        scopeId = scopeId,
        nowSec = nowSec,
        transactionId = transactionId
    )

    @Throws(IOException::class)
    internal fun preparePendingDeletionInternal(
        sessionId: String,
        scopeId: String,
        nowSec: Double = System.currentTimeMillis() / 1000.0,
        transactionId: String? = null,
        ownerToken: String? = null,
        lifecycleHandle: LeaseLifecycleHandle? = null
    ): Boolean = synchronized(lock) {
        val safeId = TripFolderSyncEngine.sanitizeSessionId(sessionId)
        val normalizedTx = normalizeTransactionId(transactionId)
        val key = activeTxKey(scopeId, sessionId)
        val leaseKey = leaseKeyFor(normalizedTx)

        // R8 Phase 2/3: Per-ownerToken retired-token & lifecycle check (idempotent ACTIVE re-prepare vs terminated anti-ABA).
        if (ownerToken != null) {
            if (ownerToken in retiredLeaseTokens) {
                throw TripPersistenceError.IOFailed("删除事务租约已退役，禁止重复激活")
            }
            if (lifecycleHandle != null) {
                val ownerState = lifecycleHandle.stateFor(ownerToken)
                when (ownerState) {
                    LeaseLifecycleState.UNPREPARED -> Unit
                    LeaseLifecycleState.ACTIVE -> {
                        val slot = activePreparedTransactions[key]?.get(leaseKey)
                        if (slot != null && ownerToken in slot.tokens) {
                            return@synchronized true
                        }
                        throw TripPersistenceError.IOFailed("删除事务租约已失效，禁止重复激活")
                    }
                    else -> {
                        throw TripPersistenceError.IOFailed("删除事务租约已终结($ownerState)，禁止重复激活")
                    }
                }
            }
        }

        // R8-06: Unattributed prepare(null) MUST NOT overwrite or disrupt an active attributed transaction.
        if (normalizedTx == null && hasAnyAttributedActiveLeaseLocked(key)) {
            return@synchronized false
        }

        // R6-02a: Idempotent check against legacy `.deleted` outbox marker.
        val legacyFile = legacyPendingDeletionFile(sessionId, scopeId)
        val legacyData = try {
            fileSystem.readData(legacyFile)
        } catch (t: Throwable) {
            if (!TripPersistenceError.isFileNotFoundError(t)) {
                throw TripPersistenceError.classify(t)
            }
            null
        }
        if (legacyData != null) {
            val legacySid = TripFolderSyncEngine.decodeTombstoneSessionIdStrict(legacyData, expectedFileId = safeId)
                ?: throw TripPersistenceError.CorruptedFile(legacyFile.name, "遗留待删除标记 JSON 损坏，无法准备新的删除事务")
            if (legacySid == safeId || legacySid == sessionId) {
                return@synchronized false
            }
            throw TripPersistenceError.CorruptedFile(legacyFile.name, "遗留待删除标记 sessionId 不匹配")
        }

        // R6-02a + R3-01 + R8: Never downgrade COMMITTED, preserve an existing PREPARING record
        // if it already crossed Step 2 (`Deleted/<sid>.deleted`). Otherwise allow newer tx to supersede it cleanly.
        val targetFile = pendingDeletionFile(sessionId, scopeId)
        val existingData = try {
            fileSystem.readData(targetFile)
        } catch (t: Throwable) {
            if (!TripPersistenceError.isFileNotFoundError(t)) {
                throw TripPersistenceError.classify(t)
            }
            null
        }
        if (existingData != null) {
            val existing = decodePendingDeletionPayloadStrict(existingData, expectedFileId = safeId)
                ?: throw TripPersistenceError.CorruptedFile(targetFile.name, "现有待删除事务文件 JSON 损坏，无法准备新的删除事务")
            if (existing.sessionId != safeId && existing.sessionId != sessionId) {
                throw TripPersistenceError.CorruptedFile(targetFile.name, "现有待删除事务文件 sessionId 不匹配")
            }
            if (existing.state == PendingDeletionState.COMMITTED) {
                return@synchronized false
            }
            val existingTx = normalizeTransactionId(existing.transactionId)
            if (existingTx != null) {
                if (existingTx == normalizedTx) {
                    registerActivePreparedTransactionLocked(
                        sessionId = sessionId,
                        scopeId = scopeId,
                        transactionId = normalizedTx,
                        ownerToken = ownerToken,
                        lifecycleHandle = lifecycleHandle
                    )
                    return@synchronized true
                }
                when (val markerOutcome = TripFolderSyncEngine.readLocalDeletionMarkerOutcome(
                    sessionId = sessionId,
                    baseDir = storageDir,
                    fileSystem = fileSystem
                )) {
                    is LocalDeletionMarkerReadOutcome.IOFailure -> throw markerOutcome.error
                    is LocalDeletionMarkerReadOutcome.Loaded -> {
                        if (markerOutcome.marker.matchesTransaction(scopeId, existingTx)) {
                            return@synchronized false
                        }
                    }
                    is LocalDeletionMarkerReadOutcome.NotFound -> Unit
                }
            }
        }

        val delDir = pendingDeletionsDir(scopeId)
        fileSystem.createDirectory(delDir, fileProtection = true)
        val payload = encodePendingDeletionPayload(safeId, PendingDeletionState.PREPARING, nowSec, normalizedTx)
        fileSystem.writeAtomic(payload, targetFile, fileProtection = true)

        // Only AFTER atomic disk write succeeds: supersede old active leases and register the new lease.
        supersedeOtherActiveLeasesLocked(sessionId, scopeId, keepKey = leaseKey)
        registerActivePreparedTransactionLocked(
            sessionId = sessionId,
            scopeId = scopeId,
            transactionId = normalizedTx,
            ownerToken = ownerToken,
            lifecycleHandle = lifecycleHandle
        )
        true
    }

    @Throws(IOException::class)
    fun commitPendingDeletion(
        sessionId: String,
        scopeId: String,
        nowSec: Double = System.currentTimeMillis() / 1000.0,
        transactionId: String? = null
    ): Boolean = commitPendingDeletionInternal(
        sessionId = sessionId,
        scopeId = scopeId,
        nowSec = nowSec,
        transactionId = transactionId
    ) != CommitPendingDeletionOutcome.REJECTED

    @Throws(IOException::class)
    internal fun commitPendingDeletionInternal(
        sessionId: String,
        scopeId: String,
        nowSec: Double = System.currentTimeMillis() / 1000.0,
        transactionId: String? = null,
        ownerToken: String? = null,
        lifecycleHandle: LeaseLifecycleHandle? = null,
        requireOwnedLease: Boolean = false,
        requireInactiveLease: Boolean = false,
        expectedLeaseGeneration: Long? = null,
        localMarkerRecheck: (() -> Boolean)? = null,
        allowDirectRecord: Boolean = false
    ): CommitPendingDeletionOutcome = synchronized(lock) {
        val safeId = TripFolderSyncEngine.sanitizeSessionId(sessionId)
        val normalizedTx = normalizeTransactionId(transactionId)
        val key = activeTxKey(scopeId, sessionId)
        val leaseKey = leaseKeyFor(normalizedTx)

        var isPreviouslyCommittedOwner = false
        if (requireOwnedLease) {
            if (ownerToken == null || normalizedTx == null) {
                return@synchronized CommitPendingDeletionOutcome.REJECTED
            }
            val ownerState = lifecycleHandle?.stateFor(ownerToken) ?: LeaseLifecycleState.UNPREPARED
            when (ownerState) {
                LeaseLifecycleState.COMMITTED -> {
                    isPreviouslyCommittedOwner = true
                }
                LeaseLifecycleState.ACTIVE -> {
                    val slot = activePreparedTransactions[key]?.get(leaseKey)
                    if (slot == null || ownerToken !in slot.tokens) {
                        return@synchronized CommitPendingDeletionOutcome.REJECTED
                    }
                }
                else -> {
                    return@synchronized CommitPendingDeletionOutcome.REJECTED
                }
            }
        }

        if (requireInactiveLease) {
            if (hasAnyActiveLeaseLocked(key)) {
                return@synchronized CommitPendingDeletionOutcome.REJECTED
            }
            if (expectedLeaseGeneration != null && (activeLeaseGeneration[key] ?: 0L) != expectedLeaseGeneration) {
                return@synchronized CommitPendingDeletionOutcome.REJECTED
            }
        }
        if (localMarkerRecheck != null && !localMarkerRecheck.invoke()) {
            return@synchronized CommitPendingDeletionOutcome.REJECTED
        }

        val target = pendingDeletionFile(sessionId, scopeId)
        val existingData = try {
            fileSystem.readData(target)
        } catch (t: Throwable) {
            if (TripPersistenceError.isFileNotFoundError(t)) {
                null
            } else {
                throw TripPersistenceError.classify(t)
            }
        }

        val existing: PendingDeletionEntry? = if (existingData != null) {
            val decoded = decodePendingDeletionPayloadStrict(existingData, expectedFileId = safeId)
                ?: throw TripPersistenceError.CorruptedFile(target.name, "待提交删除事务文件 JSON 损坏或状态非法")
            if (decoded.sessionId != safeId && decoded.sessionId != sessionId) {
                throw TripPersistenceError.CorruptedFile(target.name, "待提交删除事务文件 sessionId 不匹配")
            }
            decoded
        } else {
            null
        }

        if (normalizedTx != null) {
            if (existing == null) {
                if (requireOwnedLease && isPreviouslyCommittedOwner && ownerToken != null) {
                    val receipt = committedLeaseReceipts[ownerToken]
                    if (receipt != null &&
                        receipt.scopeId == sanitizeScopeId(scopeId) &&
                        receipt.sessionId == safeId &&
                        receipt.transactionId == normalizedTx
                    ) {
                        return@synchronized CommitPendingDeletionOutcome.ALREADY_COMMITTED
                    }
                }
                return@synchronized CommitPendingDeletionOutcome.REJECTED
            }
            val existingTx = normalizeTransactionId(existing.transactionId)
            if (existing.state == PendingDeletionState.COMMITTED) {
                return@synchronized if (existingTx == normalizedTx) {
                    terminateSlotLocked(sessionId, scopeId, leaseKey, LeaseLifecycleState.COMMITTED)
                    CommitPendingDeletionOutcome.ALREADY_COMMITTED
                } else {
                    CommitPendingDeletionOutcome.REJECTED
                }
            }
            if (isPreviouslyCommittedOwner) {
                return@synchronized CommitPendingDeletionOutcome.REJECTED
            }
            if (existingTx != normalizedTx) {
                return@synchronized CommitPendingDeletionOutcome.REJECTED
            }
            // P1-01 (1:1 parity with Swift Phase 1.4 L1523):
            // Anonymous direct API (!requireOwnedLease && ownerToken == null) MUST NOT hijack a
            // PREPARING transaction protected by named holders when anonymousCount == 0.
            if (!requireOwnedLease && ownerToken == null) {
                val activeSlot = activePreparedTransactions[key]?.get(leaseKey)
                if (activeSlot != null && activeSlot.hasNamedHolders() && !activeSlot.hasAnonymousHolders()) {
                    return@synchronized CommitPendingDeletionOutcome.REJECTED
                }
            }
        } else {
            // Unattributed commit / direct record path (1:1 parity with Swift Phase 1.4 L1555-1602):
            // Reject if any active attributed transaction holds a lease; idempotent if already COMMITTED;
            // otherwise allow direct COMMITTED(null) write even when no prior `.pending` file exists
            // (preserving Rev3/Rev4 direct `commitPendingDeletion(sid, scope)` & `recordPendingDeletion` callers).
            if (hasAnyAttributedActiveLeaseLocked(key)) {
                return@synchronized CommitPendingDeletionOutcome.REJECTED
            }
            if (existing != null && existing.state == PendingDeletionState.COMMITTED) {
                terminateSlotLocked(
                    sessionId,
                    scopeId,
                    ActiveTransactionLeaseKey.UnattributedLegacy,
                    LeaseLifecycleState.COMMITTED
                )
                return@synchronized CommitPendingDeletionOutcome.ALREADY_COMMITTED
            }
            if (existing == null) {
                val legacyFile = legacyPendingDeletionFile(sessionId, scopeId)
                val legacyData = try {
                    fileSystem.readData(legacyFile)
                } catch (t: Throwable) {
                    if (TripPersistenceError.isFileNotFoundError(t)) null else throw TripPersistenceError.classify(t)
                }
                if (legacyData != null) {
                    TripFolderSyncEngine.decodeTombstoneSessionIdStrict(legacyData, expectedFileId = safeId)
                        ?: throw TripPersistenceError.CorruptedFile(legacyFile.name, "遗留待删除标记 JSON 损坏")
                    return@synchronized CommitPendingDeletionOutcome.ALREADY_COMMITTED
                }
            }
        }

        val delDir = pendingDeletionsDir(scopeId)
        fileSystem.createDirectory(delDir, fileProtection = true)
        val payload = encodePendingDeletionPayload(safeId, PendingDeletionState.COMMITTED, nowSec, normalizedTx)
        // On writeAtomic I/O failure, throw without terminating handles or releasing any co-holder leases.
        fileSystem.writeAtomic(payload, target, fileProtection = true)

        runCatching { fileSystem.removeItem(legacyPendingDeletionFile(sessionId, scopeId)) }
        runCatching { fileSystem.removeItem(pendingSaveFile(sessionId, scopeId)) }
        terminateSlotLocked(sessionId, scopeId, leaseKey, LeaseLifecycleState.COMMITTED)
        bumpGenerationLocked(key)
        CommitPendingDeletionOutcome.COMMITTED_NOW
    }

    fun rollbackPendingDeletion(
        sessionId: String,
        scopeId: String,
        transactionId: String? = null
    ): Boolean = rollbackPendingDeletionInternal(
        sessionId = sessionId,
        scopeId = scopeId,
        transactionId = transactionId
    ) == RollbackPendingDeletionOutcome.ROLLED_BACK_DISK

    internal fun rollbackPendingDeletionInternal(
        sessionId: String,
        scopeId: String,
        transactionId: String? = null,
        ownerToken: String? = null,
        lifecycleHandle: LeaseLifecycleHandle? = null,
        requireOwnedLease: Boolean = false,
        requireInactiveLease: Boolean = false,
        expectedLeaseGeneration: Long? = null,
        localMarkerAbsentRecheck: (() -> Boolean)? = null
    ): RollbackPendingDeletionOutcome = synchronized(lock) {
        val safeId = TripFolderSyncEngine.sanitizeSessionId(sessionId)
        val normalizedTx = normalizeTransactionId(transactionId)
        val key = activeTxKey(scopeId, sessionId)
        val leaseKey = leaseKeyFor(normalizedTx)

        if (requireOwnedLease) {
            if (ownerToken == null || normalizedTx == null) {
                return@synchronized RollbackPendingDeletionOutcome.REJECTED_NOT_OWNED
            }
            val ownerState = lifecycleHandle?.stateFor(ownerToken) ?: LeaseLifecycleState.UNPREPARED
            val slot = activePreparedTransactions[key]?.get(leaseKey)
            if (ownerState != LeaseLifecycleState.ACTIVE || slot == null || ownerToken !in slot.tokens) {
                return@synchronized RollbackPendingDeletionOutcome.REJECTED_NOT_OWNED
            }
        }

        if (requireInactiveLease) {
            if (hasAnyActiveLeaseLocked(key)) {
                return@synchronized RollbackPendingDeletionOutcome.NOOP_MISMATCH
            }
            if (expectedLeaseGeneration != null && (activeLeaseGeneration[key] ?: 0L) != expectedLeaseGeneration) {
                return@synchronized RollbackPendingDeletionOutcome.NOOP_MISMATCH
            }
        }
        if (localMarkerAbsentRecheck != null && !localMarkerAbsentRecheck.invoke()) {
            return@synchronized RollbackPendingDeletionOutcome.NOOP_MISMATCH
        }

        // P1-02 (1:1 parity with Swift Phase 1.4 L1680 `defer`): once ownership check passes,
        // ALWAYS release only the caller's own lease in `finally` even if read/decode/removeItem throws,
        // preventing active lease leaks while keeping disk evidence and co-holder leases intact.
        try {
            val target = pendingDeletionFile(sessionId, scopeId)
            val data = try {
                fileSystem.readData(target)
            } catch (t: Throwable) {
                if (TripPersistenceError.isFileNotFoundError(t)) {
                    return@synchronized RollbackPendingDeletionOutcome.NOOP_MISMATCH
                }
                throw TripPersistenceError.classify(t)
            }

            val entry = decodePendingDeletionPayloadStrict(data, expectedFileId = safeId)
                ?: throw TripPersistenceError.CorruptedFile(target.name, "待回滚删除标记 JSON 损坏或状态非法")
            if (entry.sessionId != safeId && entry.sessionId != sessionId) {
                throw TripPersistenceError.CorruptedFile(target.name, "待回滚删除标记 sessionId 不匹配")
            }
            if (entry.state != PendingDeletionState.PREPARING) {
                return@synchronized RollbackPendingDeletionOutcome.NOOP_MISMATCH
            }
            val entryTx = normalizeTransactionId(entry.transactionId)
            if (entryTx != normalizedTx) {
                return@synchronized RollbackPendingDeletionOutcome.NOOP_MISMATCH
            }

            // Co-holder protection: if ANY other active holder (named or anonymous) holds this leaseKey,
            // release ONLY our own lease in `finally` and preserve the on-disk `.pending` file.
            val currentSlot = activePreparedTransactions[key]?.get(leaseKey)
            if (currentSlot != null && currentSlot.hasOtherActiveHolders(excludingOwnerToken = ownerToken)) {
                return@synchronized RollbackPendingDeletionOutcome.RELEASED_OWN_LEASE_SHARED
            }

            try {
                fileSystem.removeItem(target)
            } catch (t: Throwable) {
                if (!TripPersistenceError.isFileNotFoundError(t)) {
                    throw IOException(t.message ?: "回滚待同步删除标记失败", t)
                }
            }
            bumpGenerationLocked(key)
            RollbackPendingDeletionOutcome.ROLLED_BACK_DISK
        } finally {
            if (!requireInactiveLease) {
                unregisterActivePreparedTransactionLocked(
                    sessionId = sessionId,
                    scopeId = scopeId,
                    transactionId = normalizedTx,
                    ownerToken = ownerToken,
                    lifecycleHandle = lifecycleHandle,
                    terminalState = LeaseLifecycleState.ROLLED_BACK
                )
            }
        }
    }

    @Throws(IOException::class)
    fun recordPendingDeletion(
        sessionId: String,
        scopeId: String,
        nowSec: Double = System.currentTimeMillis() / 1000.0
    ): Boolean = commitPendingDeletionInternal(
        sessionId = sessionId,
        scopeId = scopeId,
        nowSec = nowSec,
        transactionId = null,
        allowDirectRecord = true
    ) != CommitPendingDeletionOutcome.REJECTED

    fun clearPendingDeletion(sessionId: String, scopeId: String) = synchronized(lock) {
        val key = activeTxKey(scopeId, sessionId)
        for (target in listOf(
            pendingDeletionFile(sessionId, scopeId),
            legacyPendingDeletionFile(sessionId, scopeId)
        )) {
            try {
                fileSystem.removeItem(target)
            } catch (t: Throwable) {
                if (!TripPersistenceError.isFileNotFoundError(t)) {
                    throw IOException(t.message ?: "清理待同步删除标记失败", t)
                }
            }
        }
        bumpGenerationLocked(key)
    }

    /**
     * Snapshot-guarded conditional clear for a drained pending deletion (R8 Batch 3).
     * Re-reads disk under [lock] (supporting modern `.pending` and legacy `.deleted`; missing returns `false`,
     * corrupted fails closed by throwing) and deletes ONLY if the on-disk record is still `COMMITTED`,
     * matches [expectedEntry]'s `(sessionId, transactionId, updatedAt)`, and no active `PREPARING` lease exists.
     */
    @Throws(IOException::class)
    fun clearPendingDeletionIfMatching(
        sessionId: String,
        scopeId: String?,
        expectedEntry: PendingDeletionEntry
    ): Boolean = synchronized(lock) {
        val trimmedScope = scopeId?.trim()?.takeIf { it.isNotEmpty() } ?: return@synchronized false
        val safeId = TripFolderSyncEngine.sanitizeSessionId(sessionId)
        val key = activeTxKey(trimmedScope, sessionId)
        if (hasAnyActiveLeaseLocked(key)) {
            return@synchronized false
        }

        val pendingFile = pendingDeletionFile(sessionId, trimmedScope)
        val legacyFile = legacyPendingDeletionFile(sessionId, trimmedScope)

        val pendingData = try {
            fileSystem.readData(pendingFile)
        } catch (t: Throwable) {
            if (TripPersistenceError.isFileNotFoundError(t)) null
            else throw TripPersistenceError.classify(t)
        }
        if (pendingData != null) {
            val current = decodePendingDeletionPayloadStrict(pendingData, expectedFileId = safeId)
                ?: throw TripPersistenceError.CorruptedFile(pendingFile.name, "待清理删除标记 JSON 损坏或状态非法")
            val matches = current.state == PendingDeletionState.COMMITTED &&
                current.sessionId == expectedEntry.sessionId &&
                normalizeTransactionId(current.transactionId) == normalizeTransactionId(expectedEntry.transactionId) &&
                abs(current.updatedAt - expectedEntry.updatedAt) <= 1e-4
            if (!matches) {
                return@synchronized false
            }
            try {
                fileSystem.removeItem(pendingFile)
            } catch (t: Throwable) {
                if (!TripPersistenceError.isFileNotFoundError(t)) {
                    throw IOException(t.message ?: "清理待同步删除标记失败", t)
                }
            }
            runCatching { fileSystem.removeItem(legacyFile) }
            bumpGenerationLocked(key)
            return@synchronized true
        }

        val legacyData = try {
            fileSystem.readData(legacyFile)
        } catch (t: Throwable) {
            if (TripPersistenceError.isFileNotFoundError(t)) null
            else throw TripPersistenceError.classify(t)
        }
        if (legacyData != null) {
            val parsed = TripFolderSyncEngine.decodeTombstoneEntryStrict(legacyData, expectedFileId = safeId)
                ?: throw TripPersistenceError.CorruptedFile(legacyFile.name, "遗留待清理删除标记 JSON 损坏或 sessionId 不匹配")
            val matches = expectedEntry.state == PendingDeletionState.COMMITTED &&
                parsed.first == expectedEntry.sessionId &&
                normalizeTransactionId(expectedEntry.transactionId) == null &&
                abs(parsed.second - expectedEntry.updatedAt) <= 1e-4
            if (!matches) {
                return@synchronized false
            }
            try {
                fileSystem.removeItem(legacyFile)
            } catch (t: Throwable) {
                if (!TripPersistenceError.isFileNotFoundError(t)) {
                    throw IOException(t.message ?: "清理遗留待同步删除标记失败", t)
                }
            }
            bumpGenerationLocked(key)
            return@synchronized true
        }

        false
    }

    fun readPendingDeletionEntriesOutcome(scopeId: String): TripOutboxReadOutcome<Map<String, PendingDeletionEntry>> =
        synchronized(lock) {
            readPendingDeletionEntriesLocked(scopeId)
        }

    private fun readPendingDeletionEntriesLocked(scopeId: String): TripOutboxReadOutcome<Map<String, PendingDeletionEntry>> {
        val dir = pendingDeletionsDir(scopeId)
        val files = try {
            fileSystem.contentsOfDirectory(dir)
        } catch (t: Throwable) {
            if (TripPersistenceError.isFileNotFoundError(t)) {
                return TripOutboxReadOutcome.Loaded(emptyMap())
            }
            return TripOutboxReadOutcome.IOFailure(TripPersistenceError.classify(t))
        }
        val result = LinkedHashMap<String, PendingDeletionEntry>()
        for (file in files) {
            if (file.name.startsWith(".")) continue
            val isPending = file.extension.equals(PENDING_EXT, ignoreCase = true)
            val isLegacyDeleted = file.extension.equals(TripFolderSyncEngine.TOMBSTONE_EXT, ignoreCase = true)
            if (!isPending && !isLegacyDeleted) continue
            val expectedId = file.nameWithoutExtension
            if (expectedId.isEmpty()) continue

            val data = try {
                fileSystem.readData(file)
            } catch (t: Throwable) {
                if (TripPersistenceError.isFileNotFoundError(t)) continue
                return TripOutboxReadOutcome.IOFailure(TripPersistenceError.classify(t))
            }
            val entry = if (isLegacyDeleted) {
                val parsed = TripFolderSyncEngine.decodeTombstoneEntryStrict(data, expectedFileId = expectedId)
                    ?: return TripOutboxReadOutcome.IOFailure(
                        TripPersistenceError.CorruptedFile(file.name, "待同步删除标记 JSON 损坏或 sessionId 不匹配")
                    )
                PendingDeletionEntry(parsed.first, PendingDeletionState.COMMITTED, parsed.second, transactionId = null)
            } else {
                decodePendingDeletionPayloadStrict(data, expectedFileId = expectedId)
                    ?: return TripOutboxReadOutcome.IOFailure(
                        TripPersistenceError.CorruptedFile(file.name, "待同步删除标记 JSON 损坏或状态非法")
                    )
            }
            val existing = result[entry.sessionId]
            if (existing == null || entry.state == PendingDeletionState.COMMITTED) {
                result[entry.sessionId] = entry
            }
        }
        return TripOutboxReadOutcome.Loaded(result)
    }

    fun readPendingDeletionsOutcome(scopeId: String): TripTombstoneReadOutcome {
        return when (val outcome = readPendingDeletionEntriesOutcome(scopeId)) {
            is TripOutboxReadOutcome.IOFailure -> TripTombstoneReadOutcome.IOFailure(outcome.error)
            is TripOutboxReadOutcome.Loaded -> TripTombstoneReadOutcome.Loaded(
                outcome.value.values
                    .filter { it.state == PendingDeletionState.COMMITTED }
                    .mapTo(LinkedHashSet()) { it.sessionId }
            )
        }
    }

    /**
     * Transaction-scoped promotion of an existing `PREPARING` outbox entry to `COMMITTED` (R5-01 + R8).
     */
    @Throws(TripPersistenceError::class)
    fun promotePreparedDeletionIfMatching(
        sessionId: String,
        scopeId: String,
        transactionId: String,
        nowSec: Double = System.currentTimeMillis() / 1000.0
    ): Boolean = synchronized(lock) {
        val trimmedScope = scopeId.trim()
        val normalizedTx = normalizeTransactionId(transactionId)
        if (trimmedScope.isEmpty() || normalizedTx == null) {
            return@synchronized false
        }
        val safeId = TripFolderSyncEngine.sanitizeSessionId(sessionId)
        val target = pendingDeletionFile(sessionId, trimmedScope)
        val data = try {
            fileSystem.readData(target)
        } catch (t: Throwable) {
            if (TripPersistenceError.isFileNotFoundError(t)) { return@synchronized false }
            throw TripPersistenceError.classify(t)
        }
        val existing = decodePendingDeletionPayloadStrict(data, expectedFileId = safeId)
            ?: throw TripPersistenceError.CorruptedFile(target.name, "待同步删除标记 JSON 损坏或状态非法")
        if (existing.state != PendingDeletionState.PREPARING) {
            return@synchronized false
        }
        if (existing.sessionId != safeId && existing.sessionId != sessionId) {
            return@synchronized false
        }
        if (normalizeTransactionId(existing.transactionId) != normalizedTx) {
            return@synchronized false
        }
        try {
            val delDir = pendingDeletionsDir(trimmedScope)
            fileSystem.createDirectory(delDir, fileProtection = true)
            val payload = encodePendingDeletionPayload(safeId, PendingDeletionState.COMMITTED, nowSec, normalizedTx)
            fileSystem.writeAtomic(payload, target, fileProtection = true)
        } catch (t: Throwable) {
            throw TripPersistenceError.classify(t)
        }
        runCatching { fileSystem.removeItem(legacyPendingDeletionFile(sessionId, trimmedScope)) }
        runCatching { fileSystem.removeItem(pendingSaveFile(sessionId, trimmedScope)) }
        terminateSlotLocked(
            sessionId,
            trimmedScope,
            ActiveTransactionLeaseKey.Attributed(normalizedTx),
            LeaseLifecycleState.COMMITTED
        )
        bumpGenerationLocked(activeTxKey(trimmedScope, sessionId))
        true
    }

    /**
     * Deterministic crash-recovery reconciliation for interrupted 2-phase deletions (R2-03, R3-01, R4-02, R5-01, R8):
     * Captures `(entry, observedGeneration, isActive)` under a single lock acquisition and enforces
     * `requireInactiveLease + expectedLeaseGeneration + lock-held Deleted/<id>.deleted recheck`
     * on both promotion and rollback to eliminate Forward ABA, Reverse ABA, and TOCTOU races.
     */
    fun reconcilePreparedDeletions(
        scopeId: String,
        localStore: TripRecorderStore,
        nowSec: Double = System.currentTimeMillis() / 1000.0
    ): TripOutboxReadOutcome<Set<String>> {
        val snapshot: Triple<Map<String, PendingDeletionEntry>, Map<String, Long>, Set<String>> = synchronized(lock) {
            when (val entriesOutcome = readPendingDeletionEntriesLocked(scopeId)) {
                is TripOutboxReadOutcome.IOFailure -> return entriesOutcome
                is TripOutboxReadOutcome.Loaded -> {
                    val gens = HashMap<String, Long>()
                    val actives = HashSet<String>()
                    for (sessionId in entriesOutcome.value.keys) {
                        val key = activeTxKey(scopeId, sessionId)
                        gens[sessionId] = activeLeaseGeneration[key] ?: 0L
                        if (hasAnyActiveLeaseLocked(key)) {
                            actives.add(sessionId)
                        }
                    }
                    Triple(entriesOutcome.value, gens, actives)
                }
            }
        }
        val entries = snapshot.first
        val observedGens = snapshot.second
        val activeSessions = snapshot.third

        val committed = LinkedHashSet<String>()
        for ((sessionId, entry) in entries) {
            when (entry.state) {
                PendingDeletionState.COMMITTED -> committed.add(sessionId)
                PendingDeletionState.PREPARING -> {
                    if (sessionId in activeSessions) {
                        continue
                    }
                    val observedGen = observedGens[sessionId] ?: 0L
                    when (val markerOutcome = TripFolderSyncEngine.readLocalDeletionMarkerOutcome(localStore, sessionId)) {
                        is LocalDeletionMarkerReadOutcome.IOFailure -> {
                            return TripOutboxReadOutcome.IOFailure(markerOutcome.error)
                        }
                        is LocalDeletionMarkerReadOutcome.Loaded -> {
                            if (markerOutcome.marker.matchesTransaction(scopeId, entry.transactionId)) {
                                try {
                                    val outcome = commitPendingDeletionInternal(
                                        sessionId = sessionId,
                                        scopeId = scopeId,
                                        nowSec = nowSec,
                                        transactionId = entry.transactionId,
                                        requireInactiveLease = true,
                                        expectedLeaseGeneration = observedGen,
                                        localMarkerRecheck = {
                                            when (val recheck = TripFolderSyncEngine.readLocalDeletionMarkerOutcome(localStore, sessionId)) {
                                                is LocalDeletionMarkerReadOutcome.IOFailure -> throw recheck.error
                                                is LocalDeletionMarkerReadOutcome.Loaded ->
                                                    recheck.marker.matchesTransaction(scopeId, entry.transactionId)
                                                LocalDeletionMarkerReadOutcome.NotFound -> false
                                            }
                                        }
                                    )
                                    if (outcome != CommitPendingDeletionOutcome.REJECTED) {
                                        committed.add(sessionId)
                                    }
                                } catch (t: Throwable) {
                                    return TripOutboxReadOutcome.IOFailure(TripPersistenceError.classify(t))
                                }
                                continue
                            }
                        }
                        LocalDeletionMarkerReadOutcome.NotFound -> Unit
                    }
                    when (val localCheck = localStore.findValidFormalTrip(sessionId)) {
                        is TripFileReadOutcome.Valid, is TripFileReadOutcome.NotFound -> {
                            try {
                                rollbackPendingDeletionInternal(
                                    sessionId = sessionId,
                                    scopeId = scopeId,
                                    transactionId = entry.transactionId,
                                    requireInactiveLease = true,
                                    expectedLeaseGeneration = observedGen,
                                    localMarkerAbsentRecheck = {
                                        when (val recheck = TripFolderSyncEngine.readLocalDeletionMarkerOutcome(localStore, sessionId)) {
                                            is LocalDeletionMarkerReadOutcome.IOFailure -> throw recheck.error
                                            is LocalDeletionMarkerReadOutcome.Loaded ->
                                                !recheck.marker.matchesTransaction(scopeId, entry.transactionId)
                                            LocalDeletionMarkerReadOutcome.NotFound -> true
                                        }
                                    }
                                )
                            } catch (t: Throwable) {
                                return TripOutboxReadOutcome.IOFailure(TripPersistenceError.classify(t))
                            }
                        }
                        is TripFileReadOutcome.Corrupted -> {
                            return TripOutboxReadOutcome.IOFailure(
                                TripPersistenceError.CorruptedFile(
                                    "trip_${TripFolderSyncEngine.sanitizeSessionId(sessionId)}.json",
                                    "待恢复删除对应的本地正式行程已损坏，已中止校准以保留现场：${localCheck.reason}"
                                )
                            )
                        }
                        is TripFileReadOutcome.IOFailure -> {
                            return TripOutboxReadOutcome.IOFailure(localCheck.error)
                        }
                    }
                }
            }
        }
        return TripOutboxReadOutcome.Loaded(committed)
    }

    // MARK: - Per-Scope Confirmed Deletions (R2-01)

    @Throws(IOException::class)
    fun recordConfirmedDeletion(
        sessionId: String,
        scopeId: String,
        nowSec: Double = System.currentTimeMillis() / 1000.0
    ) = synchronized(lock) {
        val dir = confirmedDeletionsDir(scopeId)
        fileSystem.createDirectory(dir, fileProtection = true)
        fileSystem.writeAtomic(
            TripFolderSyncEngine.tombstonePayload(sessionId, nowSec),
            confirmedDeletionFile(sessionId, scopeId),
            fileProtection = true
        )
    }

    fun readConfirmedDeletionsOutcome(scopeId: String): TripTombstoneReadOutcome = synchronized(lock) {
        TripFolderSyncEngine.readValidatedTombstoneDirOutcome(confirmedDeletionsDir(scopeId), fileSystem)
    }

    // MARK: - Pending Saves with Monotonic `opSeq` (R2-02)

    @Throws(IOException::class)
    fun recordPendingSave(
        sessionId: String,
        scopeId: String,
        nowSec: Double = System.currentTimeMillis() / 1000.0
    ): Long = synchronized(lock) {
        val safeId = TripFolderSyncEngine.sanitizeSessionId(sessionId)
        val saveDir = pendingSavesDir(scopeId)
        fileSystem.createDirectory(saveDir, fileProtection = true)
        val target = pendingSaveFile(sessionId, scopeId)
        val existingOpSeq = runCatching {
            decodePendingSaveOpSeq(fileSystem.readData(target))
        }.getOrDefault(0L)
        val opSeq = maxOf(nextOpSeq + 1L, existingOpSeq + 1L)
        nextOpSeq = opSeq
        val payload = String.format(
            Locale.US,
            "{\"sessionId\":\"%s\",\"opSeq\":%d,\"queuedAt\":%.4f}\n",
            safeId,
            opSeq,
            nowSec
        ).toByteArray(Charsets.UTF_8)
        fileSystem.writeAtomic(payload, target, fileProtection = true)
        opSeq
    }

    fun clearPendingSave(sessionId: String, scopeId: String) = synchronized(lock) {
        val target = pendingSaveFile(sessionId, scopeId)
        try {
            fileSystem.removeItem(target)
        } catch (t: Throwable) {
            if (!TripPersistenceError.isFileNotFoundError(t)) {
                throw IOException(t.message ?: "清理待同步保存标记失败", t)
            }
        }
    }

    /**
     * Atomically clears a pending save ONLY if its persisted `opSeq` still equals [expectedOpSeq] (R2-02).
     * Returns `true` if cleared or already absent; `false` if a newer concurrent edit superseded it.
     */
    fun clearPendingSaveIfMatching(
        sessionId: String,
        scopeId: String,
        expectedOpSeq: Long
    ): Boolean = synchronized(lock) {
        val target = pendingSaveFile(sessionId, scopeId)
        val data = try {
            fileSystem.readData(target)
        } catch (t: Throwable) {
            if (TripPersistenceError.isFileNotFoundError(t)) return@synchronized true
            throw IOException(t.message ?: "读取待同步保存序号失败", t)
        }
        val currentOpSeq = decodePendingSaveOpSeq(data)
        if (currentOpSeq != expectedOpSeq) {
            return@synchronized false
        }
        try {
            fileSystem.removeItem(target)
        } catch (t: Throwable) {
            if (!TripPersistenceError.isFileNotFoundError(t)) {
                throw IOException(t.message ?: "清理待同步保存标记失败", t)
            }
        }
        true
    }

    fun readPendingSaveEntriesOutcome(scopeId: String): TripOutboxReadOutcome<Map<String, Long>> =
        synchronized(lock) {
            val dir = pendingSavesDir(scopeId)
            val files = try {
                fileSystem.contentsOfDirectory(dir)
            } catch (t: Throwable) {
                if (TripPersistenceError.isFileNotFoundError(t)) {
                    return@synchronized TripOutboxReadOutcome.Loaded(emptyMap())
                }
                return@synchronized TripOutboxReadOutcome.IOFailure(TripPersistenceError.classify(t))
            }
            val result = LinkedHashMap<String, Long>()
            for (file in files) {
                if (file.name.startsWith(".")) continue
                if (!file.extension.equals(PENDING_EXT, ignoreCase = true)) continue
                val id = file.nameWithoutExtension
                if (id.isEmpty()) continue
                val data = try {
                    fileSystem.readData(file)
                } catch (t: Throwable) {
                    if (TripPersistenceError.isFileNotFoundError(t)) continue
                    return@synchronized TripOutboxReadOutcome.IOFailure(TripPersistenceError.classify(t))
                }
                result[id] = decodePendingSaveOpSeq(data)
            }
            TripOutboxReadOutcome.Loaded(result)
        }

    fun readPendingSavesOutcome(scopeId: String): TripTombstoneReadOutcome {
        return when (val outcome = readPendingSaveEntriesOutcome(scopeId)) {
            is TripOutboxReadOutcome.IOFailure -> TripTombstoneReadOutcome.IOFailure(outcome.error)
            is TripOutboxReadOutcome.Loaded -> TripTombstoneReadOutcome.Loaded(LinkedHashSet(outcome.value.keys))
        }
    }

    fun hasPendingWork(scopeId: String): Boolean {
        val dels = readPendingDeletionEntriesOutcome(scopeId)
        if (dels is TripOutboxReadOutcome.IOFailure || (dels is TripOutboxReadOutcome.Loaded && dels.value.isNotEmpty())) {
            return true
        }
        val saves = readPendingSaveEntriesOutcome(scopeId)
        return saves is TripOutboxReadOutcome.IOFailure || (saves is TripOutboxReadOutcome.Loaded && saves.value.isNotEmpty())
    }

    fun clearScope(scopeId: String) = synchronized(lock) {
        val sanitizedScope = sanitizeScopeId(scopeId)
        val prefix = "$sanitizedScope::"
        val it = activePreparedTransactions.entries.iterator()
        while (it.hasNext()) {
            val (key, slots) = it.next()
            if (key.startsWith(prefix)) {
                for (slot in slots.values) {
                    for ((tok, handle) in slot.tokens) {
                        handle?.markTerminated(tok, LeaseLifecycleState.CLEARED)
                        retiredLeaseTokens.insert(tok)
                    }
                }
                it.remove()
            }
        }
        activeLeaseGeneration.keys.removeAll { it.startsWith(prefix) }
        committedLeaseReceipts.removeIf { it.value.scopeId == sanitizedScope }
        for (dir in listOf(
            pendingDeletionsDir(scopeId),
            confirmedDeletionsDir(scopeId),
            pendingSavesDir(scopeId)
        )) {
            try {
                fileSystem.removeItem(dir)
            } catch (t: Throwable) {
                if (!TripPersistenceError.isFileNotFoundError(t)) {
                    // Best-effort cleanup
                }
            }
        }
    }

    private fun readSessionIdDirOutcome(dir: File, expectedExt: String): TripTombstoneReadOutcome {
        val files = try {
            fileSystem.contentsOfDirectory(dir)
        } catch (t: Throwable) {
            if (TripPersistenceError.isFileNotFoundError(t)) {
                return TripTombstoneReadOutcome.Loaded(emptySet())
            }
            return TripTombstoneReadOutcome.IOFailure(TripPersistenceError.classify(t))
        }
        val result = LinkedHashSet<String>()
        for (file in files) {
            if (!file.name.startsWith(".") && file.extension.equals(expectedExt, ignoreCase = true)) {
                val id = file.nameWithoutExtension
                if (id.isNotEmpty()) {
                    result.add(id)
                }
            }
        }
        return TripTombstoneReadOutcome.Loaded(result)
    }

    private fun encodePendingDeletionPayload(
        safeId: String,
        state: PendingDeletionState,
        nowSec: Double,
        transactionId: String? = null
    ): ByteArray {
        val escapedSid = TripJsonCodec.escapeJsonString(safeId)
        val normalizedTx = normalizeTransactionId(transactionId)
        val raw = if (normalizedTx != null) {
            val escapedTx = TripJsonCodec.escapeJsonString(normalizedTx)
            String.format(
                Locale.US,
                "{\"sessionId\":\"%s\",\"state\":\"%s\",\"updatedAt\":%.4f,\"transactionId\":\"%s\"}\n",
                escapedSid,
                state.rawValue,
                nowSec,
                escapedTx
            )
        } else {
            String.format(
                Locale.US,
                "{\"sessionId\":\"%s\",\"state\":\"%s\",\"updatedAt\":%.4f}\n",
                escapedSid,
                state.rawValue,
                nowSec
            )
        }
        return raw.toByteArray(Charsets.UTF_8)
    }

    /**
     * Strictly decodes a modern `.pending` deletion record (R8-P0 + R8-P1).
     * - Strict UTF-8 + strict JSON object parsing (no duplicate keys, no trailing garbage).
     * - Whitelist keys only: `sessionId`, (`state` XOR `phase`), (`updatedAt` XOR `recordedAt`), optional `transactionId`.
     * - Missing `state`/`phase` (e.g. `{"sessionId":"trip1","updatedAt":1000.0}`) MUST fail-closed (returns `null`).
     * - `transactionId` is preserved losslessly (non-blank String or explicit JSON null).
     */
    private fun decodePendingDeletionPayloadStrict(data: ByteArray, expectedFileId: String): PendingDeletionEntry? {
        val raw = TripFolderSyncEngine.decodeStrictUtf8(data)?.trim() ?: return null
        val obj = try {
            TripJsonCodec.parseJsonObjectStrict(raw)
        } catch (_: Throwable) {
            return null
        }
        if (obj.keys.any { it !in MODERN_PENDING_ALLOWED_KEYS }) {
            return null
        }
        val sid = (obj["sessionId"] as? String)?.takeIf { it.isNotEmpty() } ?: return null
        if (sid != expectedFileId && TripFolderSyncEngine.sanitizeSessionId(sid) != expectedFileId) {
            return null
        }
        val hasState = obj.containsKey("state")
        val hasPhase = obj.containsKey("phase")
        if (hasState == hasPhase) {
            // Must have exactly one of `state` or `phase`; missing both fails closed.
            return null
        }
        val stateRaw = (if (hasState) obj["state"] else obj["phase"]) as? String ?: return null
        val state = PendingDeletionState.fromRawStrict(stateRaw) ?: return null

        val hasUpdatedAt = obj.containsKey("updatedAt")
        val hasRecordedAt = obj.containsKey("recordedAt")
        if (hasUpdatedAt == hasRecordedAt) {
            return null
        }
        val tsNum = (if (hasUpdatedAt) obj["updatedAt"] else obj["recordedAt"]) as? Number ?: return null
        val updatedAt = tsNum.toDouble()
        if (!updatedAt.isFinite() || updatedAt < 0.0) {
            return null
        }

        val txId: String? = if (obj.containsKey("transactionId")) {
            val rawTx = obj["transactionId"]
            if (rawTx == null) {
                null
            } else {
                val txStr = rawTx as? String ?: return null
                txStr.takeIf { it.isNotBlank() } ?: return null
            }
        } else {
            null
        }
        return PendingDeletionEntry(sessionId = sid, state = state, updatedAt = updatedAt, transactionId = txId)
    }

    private fun decodePendingSaveOpSeq(data: ByteArray): Long {
        val raw = runCatching { String(data, Charsets.UTF_8) }.getOrNull() ?: return 0L
        return JSON_LONG_OP_SEQ.find(raw)?.groupValues?.getOrNull(1)?.toLongOrNull() ?: 0L
    }

    companion object {
        const val PENDING_DELETIONS_DIR_NAME: String = "SyncPendingDeletions"
        const val CONFIRMED_DELETIONS_DIR_NAME: String = "SyncConfirmedDeletions"
        const val PENDING_SAVES_DIR_NAME: String = "SyncPendingSaves"
        const val PENDING_SAVE_EXT: String = "pending"
        const val PENDING_EXT: String = "pending"
        internal const val DEFAULT_RETIRED_LEASE_TOKENS_CAPACITY: Int = 4096
        internal const val DEFAULT_COMMITTED_LEASE_RECEIPTS_CAPACITY: Int = 1024

        private val MODERN_PENDING_ALLOWED_KEYS = setOf(
            "sessionId", "state", "phase", "updatedAt", "recordedAt", "transactionId"
        )
        private val JSON_LONG_OP_SEQ = Regex("\"opSeq\"\\s*:\\s*(\\d+)")

        /**
         * Normalizes local filesystem paths (via `canonicalFile`, stripping trailing `/`) and
         * Android SAF URIs (stripping trailing `/`) before hashing so re-binding the same folder
         * always maps to the exact same `scopeId` (R2-01).
         */
        fun normalizeScopeIdentifier(rawScopeIdentifier: String): String {
            val trimmed = rawScopeIdentifier.trim()
            if (trimmed.isEmpty()) return ""
            val isLocalPath = trimmed.startsWith("/") || trimmed.startsWith("file://", ignoreCase = true)
            return if (isLocalPath) {
                val path = if (trimmed.startsWith("file://", ignoreCase = true)) {
                    trimmed.removePrefix("file://").removePrefix("FILE://")
                } else {
                    trimmed
                }
                val canonical = runCatching { File(path).canonicalFile.path }
                    .getOrElse { File(path).absolutePath }
                val stripped = canonical.trimEnd('/')
                if (stripped.isEmpty()) "/" else stripped
            } else {
                trimmed.trimEnd('/')
            }
        }

        fun scopeIdFor(rawScopeIdentifier: String): String =
            GpxDeterministicFingerprint.fnv1a64Hex(normalizeScopeIdentifier(rawScopeIdentifier))

        private fun sanitizeScopeId(scopeId: String): String {
            val trimmed = scopeId.trim()
            if (trimmed.isEmpty()) return "default"
            return buildString(trimmed.length) {
                for (ch in trimmed) {
                    if (ch.isLetterOrDigit() || ch == '-' || ch == '_') append(ch) else append('_')
                }
            }
        }
    }
}

/** Opaque handle to a remote file inside a [SyncFolderBackend]. */
data class SyncFolderEntry(
    val name: String,
    val token: Any
)

/**
 * Minimal storage backend abstraction for Plan B folder sync.
 * Allows both standard filesystem directories ([FileSyncFolderBackend], used in JVM unit tests
 * and local paths) and Android SAF tree URIs ([SafSyncFolderBackend], zero extra Gradle deps).
 */
interface SyncFolderBackend {
    val scopeKey: String
        get() = javaClass.name

    @Throws(IOException::class)
    fun ensureRoot()

    /**
     * Optional crash-recovery hook invoked before scanning/syncing (implemented by [SafSyncFolderBackend]
     * to restore interrupted `.bak_`/`.tmp_` swaps without ever deleting the sole valid copy).
     */
    @Throws(IOException::class)
    fun recoverInterruptedWrites() {}

    @Throws(IOException::class)
    fun listJsonFiles(): List<SyncFolderEntry>

    @Throws(IOException::class)
    fun listTombstoneSessionIds(): Set<String>

    @Throws(IOException::class)
    fun hasTombstone(sessionId: String): Boolean

    @Throws(IOException::class)
    fun writeTombstone(sessionId: String, payload: ByteArray)

    @Throws(IOException::class)
    fun readFile(entry: SyncFolderEntry): ByteArray

    /**
     * Reads `<root>/<fileName>` if it exists, returning `null` ONLY when confirmed missing (`ENOENT`).
     * Throws [IOException] on any permission or I/O failure (fail-closed).
     */
    @Throws(IOException::class)
    fun readTripFileIfPresent(fileName: String): ByteArray? {
        val match = listJsonFiles().firstOrNull { it.name.equals(fileName, ignoreCase = true) } ?: return null
        return try {
            readFile(match)
        } catch (t: Throwable) {
            if (TripPersistenceError.isFileNotFoundError(t)) null
            else if (t is IOException) throw t
            else throw IOException(t.message ?: "读取远端行程失败($fileName)", t)
        }
    }

    @Throws(IOException::class)
    fun writeTripFile(fileName: String, data: ByteArray)

    @Throws(IOException::class)
    fun deleteFile(entry: SyncFolderEntry)

    @Throws(IOException::class)
    fun deleteTripFileByName(fileName: String)
}

/**
 * Standard [File]-backed sync folder backend (uses [TripFileSystem] for atomic writes).
 */
class FileSyncFolderBackend(
    val rootDir: File,
    private val fileSystem: TripFileSystem = DefaultTripFileSystem()
) : SyncFolderBackend {

    override val scopeKey: String
        get() = TripSyncOutboxStore.normalizeScopeIdentifier(
            runCatching { rootDir.canonicalFile.path }.getOrElse { rootDir.absolutePath }
        )

    private val deletedDir: File get() = File(rootDir, TripFolderSyncEngine.DELETED_DIR_NAME)

    override fun ensureRoot() {
        fileSystem.createDirectory(rootDir, fileProtection = false)
    }

    override fun listJsonFiles(): List<SyncFolderEntry> {
        val files = try {
            fileSystem.contentsOfDirectory(rootDir)
        } catch (t: Throwable) {
            if (TripPersistenceError.isFileNotFoundError(t)) return emptyList()
            throw IOException(t.message ?: "无法列出同步目录", t)
        }
        return files
            .filter { !it.name.startsWith(".") && it.extension.equals("json", ignoreCase = true) }
            .map { SyncFolderEntry(name = it.name, token = it) }
    }

    override fun listTombstoneSessionIds(): Set<String> {
        val files = try {
            fileSystem.contentsOfDirectory(deletedDir)
        } catch (t: Throwable) {
            if (TripPersistenceError.isFileNotFoundError(t)) return emptySet()
            throw IOException(t.message ?: "无法列出删除标记目录", t)
        }
        val result = LinkedHashSet<String>()
        for (file in files) {
            if (!file.name.startsWith(".") && file.extension.equals(TripFolderSyncEngine.TOMBSTONE_EXT, ignoreCase = true)) {
                val id = file.nameWithoutExtension
                if (id.isNotEmpty()) {
                    result.add(id)
                }
            }
        }
        return result
    }

    override fun hasTombstone(sessionId: String): Boolean {
        val safeId = TripFolderSyncEngine.sanitizeSessionId(sessionId)
        val file = File(deletedDir, "$safeId.${TripFolderSyncEngine.TOMBSTONE_EXT}")
        return when (val probe = fileSystem.probeFileExistence(file)) {
            FileExistenceOutcome.Exists -> true
            FileExistenceOutcome.NotFound -> false
            is FileExistenceOutcome.IOFailure -> throw IOException(
                "读取云端删除标记失败($safeId): ${probe.error.userFacingMessage}",
                probe.error
            )
        }
    }

    override fun writeTombstone(sessionId: String, payload: ByteArray) {
        val safeId = TripFolderSyncEngine.sanitizeSessionId(sessionId)
        fileSystem.createDirectory(deletedDir, fileProtection = false)
        val target = File(deletedDir, "$safeId.${TripFolderSyncEngine.TOMBSTONE_EXT}")
        fileSystem.writeAtomic(payload, target, fileProtection = false)
    }

    override fun readFile(entry: SyncFolderEntry): ByteArray {
        val file = entry.token as? File ?: throw IOException("无效的本地文件句柄：${entry.name}")
        return fileSystem.readData(file)
    }

    override fun readTripFileIfPresent(fileName: String): ByteArray? {
        val file = File(rootDir, fileName)
        return try {
            fileSystem.readData(file)
        } catch (t: Throwable) {
            if (TripPersistenceError.isFileNotFoundError(t)) {
                null
            } else if (t is IOException) {
                throw t
            } else {
                throw IOException(t.message ?: "读取云端行程失败($fileName)", t)
            }
        }
    }

    override fun writeTripFile(fileName: String, data: ByteArray) {
        fileSystem.createDirectory(rootDir, fileProtection = false)
        fileSystem.writeAtomic(data, File(rootDir, fileName), fileProtection = false)
    }

    override fun deleteFile(entry: SyncFolderEntry) {
        val file = entry.token as? File ?: return
        try {
            fileSystem.removeItem(file)
        } catch (t: Throwable) {
            if (!TripPersistenceError.isFileNotFoundError(t)) {
                throw IOException(t.message ?: "删除云端文件失败", t)
            }
        }
    }

    override fun deleteTripFileByName(fileName: String) {
        val file = File(rootDir, fileName)
        when (val probe = fileSystem.probeFileExistence(file)) {
            FileExistenceOutcome.NotFound -> return
            is FileExistenceOutcome.IOFailure -> throw IOException(
                "探测云端文件状态失败($fileName): ${probe.error.userFacingMessage}",
                probe.error
            )
            FileExistenceOutcome.Exists -> Unit
        }
        try {
            fileSystem.removeItem(file)
        } catch (t: Throwable) {
            if (!TripPersistenceError.isFileNotFoundError(t)) {
                throw IOException(t.message ?: "删除云端文件失败", t)
            }
        }
    }
}

/**
 * Internal SAF document entry & injectable operations seam so [SafSyncFolderBackend]'s
 * staging-write + atomic-swap protection, rollback, and crash recovery can be verified
 * deterministically in pure JVM unit tests without Robolectric.
 */
internal data class SafChildDoc(
    val docId: String,
    val displayName: String,
    val mimeType: String,
    val token: Any
)

internal interface SafDocumentOps {
    val rootDocId: String
    val rootToken: Any
    val scopeKey: String

    @Throws(IOException::class)
    fun ensureRoot()

    @Throws(IOException::class)
    fun listChildren(parentDocId: String): List<SafChildDoc>

    @Throws(IOException::class)
    fun createDocument(parent: SafChildDoc?, mimeType: String, displayName: String): SafChildDoc

    @Throws(IOException::class)
    fun openInputStream(doc: SafChildDoc): InputStream

    @Throws(IOException::class)
    fun openOutputStream(doc: SafChildDoc, mode: String): OutputStream

    @Throws(IOException::class)
    fun deleteDocument(doc: SafChildDoc): Boolean

    /**
     * Renames [doc] to [newDisplayName] in the same parent directory.
     * Returns `null` ONLY when the underlying SAF DocumentsProvider does not support rename.
     * Must throw [IOException] on permission or I/O errors.
     */
    @Throws(IOException::class)
    fun renameDocument(doc: SafChildDoc, newDisplayName: String): SafChildDoc?
}

internal class AndroidSafDocumentOps(
    context: Context,
    private val treeUri: Uri
) : SafDocumentOps {
    private val resolver = context.applicationContext.contentResolver
    override val rootDocId: String = DocumentsContract.getTreeDocumentId(treeUri)
    override val rootToken: Any = DocumentsContract.buildDocumentUriUsingTree(treeUri, rootDocId)
    override val scopeKey: String = TripSyncOutboxStore.normalizeScopeIdentifier(treeUri.toString())

    override fun ensureRoot() {
        val projection = arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
        val rootUri = rootToken as Uri
        try {
            resolver.query(rootUri, projection, null, null, null)?.use { cursor ->
                if (!cursor.moveToFirst()) {
                    throw IOException("同步目录不可访问或已被移除")
                }
            } ?: throw IOException("无法查询同步目录权限")
        } catch (se: SecurityException) {
            throw IOException("同步目录授权已失效，请重新选择文件夹", se)
        }
    }

    override fun listChildren(parentDocId: String): List<SafChildDoc> {
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, parentDocId)
        val projection = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE
        )
        val result = ArrayList<SafChildDoc>()
        try {
            val cursor = resolver.query(childrenUri, projection, null, null, null)
                ?: throw IOException("同步目录查询返回空游标")
            cursor.use { c ->
                val idIdx = c.getColumnIndex(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
                val nameIdx = c.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
                val mimeIdx = c.getColumnIndex(DocumentsContract.Document.COLUMN_MIME_TYPE)
                while (c.moveToNext()) {
                    val docId = if (idIdx >= 0) c.getString(idIdx) else null
                    val name = if (nameIdx >= 0) c.getString(nameIdx) else null
                    val mime = if (mimeIdx >= 0) c.getString(mimeIdx) else null
                    if (docId.isNullOrEmpty() || name.isNullOrEmpty()) continue
                    result.add(
                        SafChildDoc(
                            docId = docId,
                            displayName = name,
                            mimeType = mime.orEmpty(),
                            token = DocumentsContract.buildDocumentUriUsingTree(treeUri, docId)
                        )
                    )
                }
            }
        } catch (se: SecurityException) {
            throw IOException("同步目录读取权限不足", se)
        }
        return result
    }

    override fun createDocument(parent: SafChildDoc?, mimeType: String, displayName: String): SafChildDoc {
        val parentUri = (parent?.token ?: rootToken) as Uri
        val createdUri = try {
            DocumentsContract.createDocument(resolver, parentUri, mimeType, displayName)
        } catch (t: Throwable) {
            throw IOException("创建同步文件失败($displayName)：${t.message}", t)
        } ?: throw IOException("无法创建同步文件：$displayName")
        val docId = DocumentsContract.getDocumentId(createdUri)
        return SafChildDoc(
            docId = docId,
            displayName = displayName,
            mimeType = mimeType,
            token = createdUri
        )
    }

    override fun openInputStream(doc: SafChildDoc): InputStream {
        val uri = doc.token as? Uri ?: throw IOException("无效的 SAF 文件句柄：${doc.displayName}")
        return try {
            resolver.openInputStream(uri) ?: throw IOException("无法打开文件输入流：${doc.displayName}")
        } catch (se: SecurityException) {
            throw IOException("读取同步文件权限不足：${doc.displayName}", se)
        }
    }

    override fun openOutputStream(doc: SafChildDoc, mode: String): OutputStream {
        val uri = doc.token as? Uri ?: throw IOException("无效的 SAF 文件句柄：${doc.displayName}")
        return try {
            resolver.openOutputStream(uri, mode)
                ?: resolver.openOutputStream(uri, "w")
                ?: throw IOException("无法打开写入流：${doc.displayName}")
        } catch (se: SecurityException) {
            throw IOException("写入同步文件权限不足：${doc.displayName}", se)
        }
    }

    override fun deleteDocument(doc: SafChildDoc): Boolean {
        val uri = doc.token as? Uri ?: return false
        return try {
            DocumentsContract.deleteDocument(resolver, uri)
        } catch (t: Throwable) {
            if (TripPersistenceError.isFileNotFoundError(t)) false
            else throw IOException("删除同步文件失败：${doc.displayName}", t)
        }
    }

    override fun renameDocument(doc: SafChildDoc, newDisplayName: String): SafChildDoc? {
        val uri = doc.token as? Uri ?: return null
        return try {
            val renamedUri = DocumentsContract.renameDocument(resolver, uri, newDisplayName) ?: return null
            val newDocId = DocumentsContract.getDocumentId(renamedUri)
            SafChildDoc(
                docId = newDocId,
                displayName = newDisplayName,
                mimeType = doc.mimeType,
                token = renamedUri
            )
        } catch (_: UnsupportedOperationException) {
            null
        } catch (se: SecurityException) {
            throw IOException("重命名同步文件权限不足：${doc.displayName}", se)
        } catch (ioe: IOException) {
            throw ioe
        } catch (t: Throwable) {
            throw IOException("重命名同步文件失败(${doc.displayName} -> $newDisplayName)：${t.message}", t)
        }
    }
}

/**
 * Pure Android Storage Access Framework (SAF) backend built directly on system
 * [DocumentsContract] + [android.content.ContentResolver] (zero `androidx.documentfile` dependency).
 *
 * Crash/interruption safety (R2-05):
 * - Writes new bytes into a hidden staging document (`.tmp_<rand>_<name>`) FIRST before touching
 *   any existing target document, then performs safe backup-rename + promote-rename with rollback.
 * - NEVER falls back to destructive `openOutputStream(existing, "wt")` when `renameDocument` is
 *   unsupported: cleans up `.tmp_`, leaves existing target untouched, and throws explicit [IOException].
 * - Distinguishes rollback success vs rollback failure (never deletes `.bak_` if rollback fails).
 * - Recovers interrupted `.bak_`/`.tmp_` swaps before listing/syncing without ever deleting the
 *   sole valid copy.
 */
class SafSyncFolderBackend internal constructor(
    private val ops: SafDocumentOps
) : SyncFolderBackend {

    constructor(context: Context, treeUri: Uri) : this(AndroidSafDocumentOps(context, treeUri))

    override val scopeKey: String
        get() = TripSyncOutboxStore.normalizeScopeIdentifier(ops.scopeKey)

    override fun ensureRoot() {
        ops.ensureRoot()
    }

    override fun recoverInterruptedWrites() {
        recoverDirectory(ops.rootDocId, isTombstoneDir = false)
        val deletedDir = findDeletedDir()
        if (deletedDir != null) {
            recoverDirectory(deletedDir.docId, isTombstoneDir = true)
        }
    }

    override fun listJsonFiles(): List<SyncFolderEntry> {
        recoverDirectory(ops.rootDocId, isTombstoneDir = false)
        return ops.listChildren(ops.rootDocId)
            .filter { child ->
                child.mimeType != MIME_TYPE_DIR &&
                    !isTempOrBackupName(child.displayName) &&
                    child.displayName.lowercase(Locale.US).endsWith(".json")
            }
            .map { SyncFolderEntry(name = it.displayName, token = it) }
    }

    override fun listTombstoneSessionIds(): Set<String> {
        val deletedDir = findDeletedDir() ?: return emptySet()
        recoverDirectory(deletedDir.docId, isTombstoneDir = true)
        val suffix = ".${TripFolderSyncEngine.TOMBSTONE_EXT}"
        val result = LinkedHashSet<String>()
        for (child in ops.listChildren(deletedDir.docId)) {
            if (child.mimeType == MIME_TYPE_DIR || isTempOrBackupName(child.displayName)) continue
            val name = child.displayName
            if (name.lowercase(Locale.US).endsWith(suffix) && name.length > suffix.length) {
                result.add(name.substring(0, name.length - suffix.length))
            }
        }
        return result
    }

    override fun hasTombstone(sessionId: String): Boolean {
        val safeId = TripFolderSyncEngine.sanitizeSessionId(sessionId)
        val targetName = "$safeId.${TripFolderSyncEngine.TOMBSTONE_EXT}"
        val deletedDir = findDeletedDir() ?: return false
        recoverDirectory(deletedDir.docId, isTombstoneDir = true)
        return ops.listChildren(deletedDir.docId).any {
            it.mimeType != MIME_TYPE_DIR &&
                !isTempOrBackupName(it.displayName) &&
                it.displayName.equals(targetName, ignoreCase = true)
        }
    }

    override fun writeTombstone(sessionId: String, payload: ByteArray) {
        val safeId = TripFolderSyncEngine.sanitizeSessionId(sessionId)
        val deletedDir = findOrCreateDeletedDir()
        val fileName = "$safeId.${TripFolderSyncEngine.TOMBSTONE_EXT}"
        writeChildDocumentSafely(
            parent = deletedDir,
            parentDocId = deletedDir.docId,
            fileName = fileName,
            mimeType = "application/octet-stream",
            data = payload
        )
    }

    override fun readFile(entry: SyncFolderEntry): ByteArray {
        val doc = entry.token as? SafChildDoc
            ?: throw IOException("无效的 SAF 文件句柄：${entry.name}")
        return ops.openInputStream(doc).use { it.readBytes() }
    }

    override fun writeTripFile(fileName: String, data: ByteArray) {
        writeChildDocumentSafely(
            parent = null,
            parentDocId = ops.rootDocId,
            fileName = fileName,
            mimeType = "application/json",
            data = data
        )
    }

    override fun deleteFile(entry: SyncFolderEntry) {
        val doc = entry.token as? SafChildDoc ?: return
        ops.deleteDocument(doc)
    }

    override fun deleteTripFileByName(fileName: String) {
        val existing = ops.listChildren(ops.rootDocId).firstOrNull {
            it.mimeType != MIME_TYPE_DIR &&
                it.displayName.equals(fileName, ignoreCase = true)
        } ?: return
        ops.deleteDocument(existing)
    }

    private fun findDeletedDir(): SafChildDoc? {
        return ops.listChildren(ops.rootDocId).firstOrNull {
            it.mimeType == MIME_TYPE_DIR &&
                it.displayName == TripFolderSyncEngine.DELETED_DIR_NAME
        }
    }

    private fun findOrCreateDeletedDir(): SafChildDoc {
        findDeletedDir()?.let { return it }
        return ops.createDocument(
            parent = null,
            mimeType = MIME_TYPE_DIR,
            displayName = TripFolderSyncEngine.DELETED_DIR_NAME
        )
    }

    /**
     * Recovers interrupted `.bak_`/`.tmp_` artifacts inside [parentDocId]:
     * - If target exists and is valid -> clean up redundant `.bak_`/`.tmp_` files for that target.
     * - If target is missing -> restore a valid `.bak_` (preferred) or valid `.tmp_` back to target
     *   before deleting any other redundant artifacts. NEVER deletes the sole valid copy!
     */
    private fun recoverDirectory(parentDocId: String, isTombstoneDir: Boolean) {
        val children = ops.listChildren(parentDocId)
        val normalByLowerName = LinkedHashMap<String, SafChildDoc>()
        val backupsByTargetLower = LinkedHashMap<String, MutableList<SafChildDoc>>()
        val tempsByTargetLower = LinkedHashMap<String, MutableList<SafChildDoc>>()
        val targetDisplayNameByLower = LinkedHashMap<String, String>()

        for (child in children) {
            if (child.mimeType == MIME_TYPE_DIR) continue
            val name = child.displayName
            when {
                name.startsWith(BACKUP_PREFIX) -> {
                    val target = extractTargetNameFromArtifact(name, BACKUP_PREFIX) ?: continue
                    val key = target.lowercase(Locale.US)
                    targetDisplayNameByLower.putIfAbsent(key, target)
                    backupsByTargetLower.getOrPut(key) { mutableListOf() }.add(child)
                }
                name.startsWith(STAGING_PREFIX) -> {
                    val target = extractTargetNameFromArtifact(name, STAGING_PREFIX) ?: continue
                    val key = target.lowercase(Locale.US)
                    targetDisplayNameByLower.putIfAbsent(key, target)
                    tempsByTargetLower.getOrPut(key) { mutableListOf() }.add(child)
                }
                !name.startsWith(".") -> {
                    normalByLowerName[name.lowercase(Locale.US)] = child
                }
            }
        }

        val affectedKeys = LinkedHashSet<String>().apply {
            addAll(backupsByTargetLower.keys)
            addAll(tempsByTargetLower.keys)
        }
        if (affectedKeys.isEmpty()) return

        for (key in affectedKeys) {
            val targetName = targetDisplayNameByLower[key] ?: continue
            val backups = backupsByTargetLower[key].orEmpty()
            val temps = tempsByTargetLower[key].orEmpty()
            val normalDoc = normalByLowerName[key]

            if (normalDoc != null) {
                val normalValid = isRecoverableDocumentValid(normalDoc, targetName, isTombstoneDir)
                if (normalValid == true) {
                    for (doc in backups) runCatching { ops.deleteDocument(doc) }
                    for (doc in temps) runCatching { ops.deleteDocument(doc) }
                }
                // If normalValid == null (I/O error) or false (corrupted target), keep backups/temps untouched.
                continue
            }

            // Target is missing: prefer restoring a valid `.bak_`, otherwise a valid `.tmp_`.
            var restoredFrom: SafChildDoc? = null
            val candidates = backups + temps
            for (candidate in candidates) {
                val valid = isRecoverableDocumentValid(candidate, targetName, isTombstoneDir)
                if (valid == true) {
                    val renamed = runCatching { ops.renameDocument(candidate, targetName) }.getOrNull()
                    if (renamed != null) {
                        restoredFrom = candidate
                        break
                    }
                    // Rename failed: keep this valid candidate intact (never delete sole valid copy).
                }
            }

            if (restoredFrom != null) {
                for (doc in candidates) {
                    if (doc.docId != restoredFrom.docId) {
                        runCatching { ops.deleteDocument(doc) }
                    }
                }
            } else {
                // Only remove staging `.tmp_` files confirmed to be invalid/partial; never delete `.bak_` or unreadable files.
                for (tmp in temps) {
                    val valid = isRecoverableDocumentValid(tmp, targetName, isTombstoneDir)
                    if (valid == false) {
                        runCatching { ops.deleteDocument(tmp) }
                    }
                }
            }
        }
    }

    /**
     * Returns `true` if [doc] decodes as a valid trip/tombstone, `false` if confirmed corrupted/empty,
     * or `null` if reading failed with an I/O error (so recovery stays fail-safe).
     */
    private fun isRecoverableDocumentValid(
        doc: SafChildDoc,
        targetName: String,
        isTombstoneDir: Boolean
    ): Boolean? {
        val bytes = try {
            ops.openInputStream(doc).use { it.readBytes() }
        } catch (_: Throwable) {
            return null
        }
        if (bytes.isEmpty()) return false
        return if (isTombstoneDir) {
            if (!targetName.lowercase(Locale.US).endsWith(".${TripFolderSyncEngine.TOMBSTONE_EXT}")) {
                false
            } else {
                val text = runCatching { String(bytes, Charsets.UTF_8) }.getOrNull() ?: return false
                TOMBSTONE_SESSION_ID_REGEX.containsMatchIn(text)
            }
        } else {
            if (!targetName.lowercase(Locale.US).endsWith(".json")) {
                false
            } else {
                TripRecorderStore.decodeValidTrip(bytes) != null
            }
        }
    }

    /**
     * Interruption-safe SAF write (R2-05):
     * 1. Creates `.tmp_<rand>_<fileName>` and writes all bytes BEFORE touching any existing target.
     * 2. If `existing == null`: promotes `.tmp_` via `renameDocument` (or direct create if rename unsupported).
     * 3. If `existing != null`: moves `existing` to `.bak_<rand>_<fileName>`, then promotes `.tmp_` to `fileName`.
     *    - NEVER falls back to `openOutputStream(existing, "wt")`.
     *    - If backup rename returns `null` (unsupported) or throws -> cleans `.tmp_`, leaves `existing` intact, throws.
     *    - If promotion fails (returns `null` OR throws) -> rolls back `.bak_` -> `fileName`.
     *    - If rollback fails (returns `null` OR throws) -> keeps `.bak_` intact and throws explicit recovery-failure error.
     */
    private fun writeChildDocumentSafely(
        parent: SafChildDoc?,
        parentDocId: String,
        fileName: String,
        mimeType: String,
        data: ByteArray
    ) {
        val existing = ops.listChildren(parentDocId).firstOrNull {
            it.mimeType != MIME_TYPE_DIR &&
                it.displayName.equals(fileName, ignoreCase = true)
        }

        val token = UUID.randomUUID().toString().take(8)
        val stagingName = "$STAGING_PREFIX${token}_$fileName"
        val stagingDoc = ops.createDocument(parent, mimeType, stagingName)

        // Step 1: Write complete payload into staging document BEFORE touching existing file.
        try {
            ops.openOutputStream(stagingDoc, "w").use { out ->
                out.write(data)
                out.flush()
            }
        } catch (t: Throwable) {
            runCatching { ops.deleteDocument(stagingDoc) }
            if (t is IOException) throw t
            throw IOException("写入同步暂存文件失败($fileName)：${t.message}", t)
        }

        // Step 2: New file creation (no existing target at risk).
        if (existing == null) {
            val promoted = try {
                ops.renameDocument(stagingDoc, fileName)
            } catch (t: Throwable) {
                runCatching { ops.deleteDocument(stagingDoc) }
                throw if (t is IOException) t else IOException("提交新同步文件失败($fileName)：${t.message}", t)
            }
            if (promoted != null) return
            // Provider doesn't support rename for new files: create target directly and clean up staging on success.
            val directDoc = ops.createDocument(parent, mimeType, fileName)
            try {
                ops.openOutputStream(directDoc, "w").use { out ->
                    out.write(data)
                    out.flush()
                }
                runCatching { ops.deleteDocument(stagingDoc) }
            } catch (t: Throwable) {
                runCatching { ops.deleteDocument(directDoc) }
                runCatching { ops.deleteDocument(stagingDoc) }
                if (t is IOException) throw t
                throw IOException("写入同步目标文件失败($fileName)：${t.message}", t)
            }
            return
        }

        // Step 3: Existing target present -> backup-rename + promote-rename with strict rollback (ZERO "wt" fallback).
        val backupName = "$BACKUP_PREFIX${token}_$fileName"
        val backupDoc = try {
            ops.renameDocument(existing, backupName)
        } catch (t: Throwable) {
            runCatching { ops.deleteDocument(stagingDoc) }
            throw if (t is IOException) t else IOException("备份同步目标文件失败($fileName)：${t.message}", t)
        }
        if (backupDoc == null) {
            runCatching { ops.deleteDocument(stagingDoc) }
            throw IOException("当前 SAF 目录提供方不支持原子重命名替换($fileName)，已保留原文件以避免截断破坏数据")
        }

        var promoteError: Throwable? = null
        val promoted = try {
            ops.renameDocument(stagingDoc, fileName)
        } catch (t: Throwable) {
            promoteError = t
            null
        }
        if (promoted != null) {
            // Promotion succeeded; best-effort delete backup (subsequent recoverInterruptedWrites cleans leftovers).
            runCatching { ops.deleteDocument(backupDoc) }
            return
        }

        // Promotion failed (null or exception) -> MUST roll back backupDoc to original filename!
        val rolledBack = try {
            ops.renameDocument(backupDoc, fileName) != null
        } catch (rbErr: Throwable) {
            // Rollback failed -> NEVER delete backupDoc! Surface explicit recovery-failure error.
            runCatching { ops.deleteDocument(stagingDoc) }
            throw IOException(
                "替换同步目标文件失败且回滚原文件失败($fileName)，已保留备份文件(${backupDoc.displayName})待后续恢复：${rbErr.message}",
                rbErr
            )
        }
        runCatching { ops.deleteDocument(stagingDoc) }
        if (!rolledBack) {
            // Rollback returned null -> NEVER delete backupDoc!
            throw IOException(
                "替换同步目标文件失败且回滚原文件失败($fileName)，已保留备份文件(${backupDoc.displayName})待后续恢复"
            )
        }
        throw IOException(
            "替换同步目标文件失败($fileName)，已回滚并保留原文件${promoteError?.message?.let { "：$it" } ?: ""}",
            promoteError
        )
    }

    companion object {
        private const val MIME_TYPE_DIR: String = DocumentsContract.Document.MIME_TYPE_DIR
        private val TOMBSTONE_SESSION_ID_REGEX = Regex("\"sessionId\"\\s*:\\s*\"([^\"]+)\"")
        internal const val STAGING_PREFIX: String = ".tmp_"
        internal const val BACKUP_PREFIX: String = ".bak_"

        internal fun isTempOrBackupName(name: String): Boolean =
            name.startsWith(STAGING_PREFIX) || name.startsWith(BACKUP_PREFIX) || name.startsWith(".")

        internal fun extractTargetNameFromArtifact(artifactName: String, prefix: String): String? {
            if (!artifactName.startsWith(prefix)) return null
            val rest = artifactName.substring(prefix.length)
            val sep = rest.indexOf('_')
            if (sep <= 0 || sep + 1 >= rest.length) return null
            return rest.substring(sep + 1)
        }
    }
}

/**
 * Plan B: Zero-dependency, folder-based bidirectional trip sync engine.
 * 1:1 cross-platform parity with iOS `TripFolderSyncEngine`.
 *
 * Folder layout (100% compatible with iOS):
 * - `<folder>/trip_<sessionId>.json`
 * - `<folder>/Deleted/<sessionId>.deleted` (Tombstone-first anti-resurrection)
 */
object TripFolderSyncEngine {
    const val DELETED_DIR_NAME: String = "Deleted"
    const val TOMBSTONE_EXT: String = "deleted"
    private val CANONICAL_V2_PREFIX: ByteArray = "NDTRIP-CANON-V2\u0000".toByteArray(Charsets.US_ASCII)

    fun deletedDir(baseDir: File): File = File(baseDir, DELETED_DIR_NAME)

    fun sanitizeSessionId(sessionId: String): String {
        val trimmed = sessionId.trim()
        if (trimmed.isEmpty()) return "unknown"
        return buildString(trimmed.length) {
            for (ch in trimmed) {
                if (ch.isLetterOrDigit() || ch == '-' || ch == '_') {
                    append(ch)
                } else {
                    append('_')
                }
            }
        }
    }

    fun remoteTripFileName(sessionId: String): String =
        "trip_${sanitizeSessionId(sessionId)}.json"

    internal fun extractRemoteSessionIdHint(fileName: String): String? {
        if (!fileName.startsWith("trip_") || !fileName.endsWith(".json", ignoreCase = true)) {
            return null
        }
        val body = fileName.substring(5, fileName.length - 5)
        return body.takeIf { it.isNotEmpty() }
    }

    fun tombstonePayload(
        sessionId: String,
        nowSec: Double = System.currentTimeMillis() / 1000.0
    ): ByteArray {
        val safeId = sanitizeSessionId(sessionId)
        val raw = String.format(Locale.US, "{\"sessionId\":\"%s\",\"deletedAt\":%.4f}\n", safeId, nowSec)
        return raw.toByteArray(Charsets.UTF_8)
    }

    /**
     * Strict read of `<baseDir>/Deleted/<sessionId>.deleted` (Stage 2 local crash-safe recovery directory).
     * Cloud sync MUST NOT use this directory; cloud sync uses [TripSyncOutboxStore.readConfirmedDeletionsOutcome].
     */
    internal fun decodeStrictUtf8(data: ByteArray): String? {
        if (data.isEmpty()) return null
        return try {
            val decoder = Charsets.UTF_8.newDecoder()
                .onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT)
            decoder.decode(ByteBuffer.wrap(data)).toString()
        } catch (_: CharacterCodingException) {
            null
        } catch (_: Throwable) {
            null
        }
    }

    /**
     * Verifies [data] is valid strict UTF-8 forming a strict JSON object `{...}` without duplicate keys
     * or trailing garbage (fail-closed, R3-04 + R8-P0).
     */
    internal fun decodeStrictJsonObjectText(data: ByteArray): String? {
        val raw = decodeStrictUtf8(data)?.trim() ?: return null
        if (raw.length < 2 || raw.first() != '{' || raw.last() != '}') return null
        return try {
            TripJsonCodec.parseJsonObjectStrict(raw)
            raw
        } catch (_: Throwable) {
            null
        }
    }

    /**
     * Strictly decodes a historical `.deleted` tombstone file (`{"sessionId":"...","deletedAt":<finite >= 0>}`)
     * and verifies `sessionId` matches [expectedFileId] (R3-04 + R8-P0).
     * Rejects invalid UTF-8, duplicate keys, unknown keys, non-numeric/negative `deletedAt`,
     * and bare `{"sessionId":"..."}` objects.
     */
    internal fun decodeTombstoneEntryStrict(data: ByteArray, expectedFileId: String): Pair<String, Double>? {
        val raw = decodeStrictUtf8(data)?.trim() ?: return null
        val obj = try {
            TripJsonCodec.parseJsonObjectStrict(raw)
        } catch (_: Throwable) {
            return null
        }
        val allowedKeys = setOf("sessionId", "deletedAt")
        if (obj.keys.any { it !in allowedKeys }) return null
        val sid = (obj["sessionId"] as? String)?.takeIf { it.isNotEmpty() } ?: return null
        if (sid != expectedFileId && sanitizeSessionId(sid) != expectedFileId) {
            return null
        }
        val deletedAtNum = obj["deletedAt"] as? Number ?: return null
        val deletedAt = deletedAtNum.toDouble()
        if (!deletedAt.isFinite() || deletedAt < 0.0) return null
        return sid to deletedAt
    }

    /**
     * Strictly decodes a `.deleted` tombstone file and verifies `sessionId` matches [expectedFileId] (R3-04 + R8-P0).
     */
    internal fun decodeTombstoneSessionIdStrict(data: ByteArray, expectedFileId: String): String? =
        decodeTombstoneEntryStrict(data, expectedFileId)?.first

    /**
     * Reads and validates every `*.deleted` marker inside [dir], failing closed with [TripPersistenceError.CorruptedFile]
     * if any marker file has corrupted JSON or mismatched `sessionId` (R3-04).
     */
    internal fun readValidatedTombstoneDirOutcome(
        dir: File,
        fileSystem: TripFileSystem = DefaultTripFileSystem()
    ): TripTombstoneReadOutcome {
        val files = try {
            fileSystem.contentsOfDirectory(dir)
        } catch (t: Throwable) {
            if (TripPersistenceError.isFileNotFoundError(t)) {
                return TripTombstoneReadOutcome.Loaded(emptySet())
            }
            return TripTombstoneReadOutcome.IOFailure(TripPersistenceError.classify(t))
        }
        val result = LinkedHashSet<String>()
        for (file in files) {
            if (!file.name.startsWith(".") && file.extension.equals(TOMBSTONE_EXT, ignoreCase = true)) {
                val expectedId = file.nameWithoutExtension
                if (expectedId.isEmpty()) continue
                val data = try {
                    fileSystem.readData(file)
                } catch (t: Throwable) {
                    if (TripPersistenceError.isFileNotFoundError(t)) continue
                    return TripTombstoneReadOutcome.IOFailure(TripPersistenceError.classify(t))
                }
                val sid = decodeTombstoneSessionIdStrict(data, expectedFileId = expectedId)
                    ?: return TripTombstoneReadOutcome.IOFailure(
                        TripPersistenceError.CorruptedFile(file.name, "删除标记 JSON 损坏或 sessionId 不匹配")
                    )
                result.add(sid)
            }
        }
        return TripTombstoneReadOutcome.Loaded(result)
    }

    /**
     * Single-source-of-truth strict parser for local deletion marker files (`CustomTrips/Deleted/<id>.deleted`) (R5-02).
     * Enforces strict UTF-8 decoding, strict JSON object parsing, non-empty `sessionId`, valid finite `deletedAt >= 0`,
     * and strict transaction-identity consistency (`scopeId` / `transactionId` / `stage`).
     */
    fun parseDeletionMarkerData(
        data: ByteArray,
        expectedSessionId: String? = null,
        fileName: String
    ): LocalDeletionMarkerReadOutcome {
        if (data.isEmpty()) {
            return LocalDeletionMarkerReadOutcome.IOFailure(
                TripPersistenceError.CorruptedFile(fileName, "删除标记文件为空（0 字节）")
            )
        }
        val text = try {
            Charsets.UTF_8.newDecoder()
                .onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT)
                .decode(ByteBuffer.wrap(data))
                .toString()
        } catch (_: CharacterCodingException) {
            return LocalDeletionMarkerReadOutcome.IOFailure(
                TripPersistenceError.CorruptedFile(fileName, "删除标记文件包含非法非 UTF-8 字节")
            )
        }
        if (text.trim().isEmpty()) {
            return LocalDeletionMarkerReadOutcome.IOFailure(
                TripPersistenceError.CorruptedFile(fileName, "删除标记文件仅包含空白字符")
            )
        }
        val dict = TripJsonCodec.parseJsonObject(text)
            ?: return LocalDeletionMarkerReadOutcome.IOFailure(
                TripPersistenceError.CorruptedFile(fileName, "删除标记 JSON 解析失败或非对象")
            )
        val sid = (dict["sessionId"] as? String)?.trim().orEmpty()
        if (sid.isEmpty()) {
            return LocalDeletionMarkerReadOutcome.IOFailure(
                TripPersistenceError.CorruptedFile(fileName, "删除标记缺少合法 sessionId")
            )
        }
        if (expectedSessionId != null) {
            val expectedSafe = sanitizeSessionId(expectedSessionId)
            if (sid != expectedSessionId && sanitizeSessionId(sid) != expectedSafe) {
                return LocalDeletionMarkerReadOutcome.IOFailure(
                    TripPersistenceError.CorruptedFile(fileName, "删除标记 sessionId 与文件名不匹配")
                )
            }
        }
        val deletedAt = (dict["deletedAt"] as? Number)?.toDouble()?.takeIf { it.isFinite() && it >= 0.0 }
            ?: return LocalDeletionMarkerReadOutcome.IOFailure(
                TripPersistenceError.CorruptedFile(fileName, "删除标记缺少合法 deletedAt")
            )

        fun parseOptionalNonEmptyString(key: String): Pair<Boolean, String?> {
            if (!dict.containsKey(key) || dict[key] == null) return true to null
            val raw = dict[key] as? String ?: return false to null
            val trimmed = raw.trim()
            if (trimmed.isEmpty()) return false to null
            return true to trimmed
        }

        val (scopeOk, scopeId) = parseOptionalNonEmptyString("scopeId")
        if (!scopeOk) {
            return LocalDeletionMarkerReadOutcome.IOFailure(
                TripPersistenceError.CorruptedFile(fileName, "删除标记字段 scopeId 类型非法或为空")
            )
        }
        val (txOk, txId) = parseOptionalNonEmptyString("transactionId")
        if (!txOk) {
            return LocalDeletionMarkerReadOutcome.IOFailure(
                TripPersistenceError.CorruptedFile(fileName, "删除标记字段 transactionId 类型非法或为空")
            )
        }
        val (stageOk, stage) = parseOptionalNonEmptyString("stage")
        if (!stageOk) {
            return LocalDeletionMarkerReadOutcome.IOFailure(
                TripPersistenceError.CorruptedFile(fileName, "删除标记字段 stage 类型非法或为空")
            )
        }
        if (stage != null && stage != LocalDeletionMarkerRecord.VALID_LOCAL_DELETE_INTENT_STAGE) {
            return LocalDeletionMarkerReadOutcome.IOFailure(
                TripPersistenceError.CorruptedFile(fileName, "删除标记 stage 非法：$stage")
            )
        }
        if (scopeId != null) {
            if (txId == null || stage != LocalDeletionMarkerRecord.VALID_LOCAL_DELETE_INTENT_STAGE) {
                return LocalDeletionMarkerReadOutcome.IOFailure(
                    TripPersistenceError.CorruptedFile(fileName, "删除标记事务归属字段不完整（含 scopeId 但缺少合法 transactionId/stage）")
                )
            }
        } else if (txId != null) {
            if (stage != LocalDeletionMarkerRecord.VALID_LOCAL_DELETE_INTENT_STAGE) {
                return LocalDeletionMarkerReadOutcome.IOFailure(
                    TripPersistenceError.CorruptedFile(fileName, "删除标记事务归属字段不完整（含 transactionId 但缺少合法 stage）")
                )
            }
        }
        return LocalDeletionMarkerReadOutcome.Loaded(
            LocalDeletionMarkerRecord(
                sessionId = sid,
                deletedAt = deletedAt,
                scopeId = scopeId,
                transactionId = txId,
                stage = stage
            )
        )
    }

    /**
     * Fail-closed single-marker reader for `CustomTrips/Deleted/<sessionId>.deleted` (R4-02, R5-02).
     * Distinguishes `ENOENT` ([LocalDeletionMarkerReadOutcome.NotFound]), strictly valid JSON markers,
     * corrupted/empty/non-UTF-8/schema-invalid markers, and real `EIO`/`EACCES`.
     */
    fun readLocalDeletionMarkerOutcome(
        localStore: TripRecorderStore,
        sessionId: String
    ): LocalDeletionMarkerReadOutcome = readLocalDeletionMarkerOutcome(
        sessionId = sessionId,
        baseDir = localStore.storageDir,
        fileSystem = localStore.underlyingFileSystem
    )

    fun readLocalDeletionMarkerOutcome(
        sessionId: String,
        baseDir: File,
        fileSystem: TripFileSystem = DefaultTripFileSystem()
    ): LocalDeletionMarkerReadOutcome {
        val dir = deletedDir(baseDir)
        val safeId = sanitizeSessionId(sessionId)
        val candidates = if (safeId == sessionId) {
            listOf(File(dir, "$sessionId.$TOMBSTONE_EXT"))
        } else {
            listOf(File(dir, "$sessionId.$TOMBSTONE_EXT"), File(dir, "$safeId.$TOMBSTONE_EXT"))
        }
        for (file in candidates) {
            val data = try {
                fileSystem.readData(file)
            } catch (t: Throwable) {
                if (TripPersistenceError.isFileNotFoundError(t)) continue
                return LocalDeletionMarkerReadOutcome.IOFailure(TripPersistenceError.classify(t))
            }
            return parseDeletionMarkerData(data, expectedSessionId = sessionId, fileName = file.name)
        }
        return LocalDeletionMarkerReadOutcome.NotFound
    }

    /**
     * Fail-closed directory scanner for `CustomTrips/Deleted/` (R5-02).
     * Directly calls `contentsOfDirectory` without a `fileExists` pre-check so EACCES/EIO is never masked as ENOENT.
     */
    fun scanLocalDeletionMarkersOutcome(
        baseDir: File,
        fileSystem: TripFileSystem = DefaultTripFileSystem()
    ): LocalDeletionMarkerScanOutcome {
        val dir = deletedDir(baseDir)
        val files = try {
            fileSystem.contentsOfDirectory(dir)
        } catch (t: Throwable) {
            if (TripPersistenceError.isFileNotFoundError(t)) {
                return LocalDeletionMarkerScanOutcome.Scanned(emptyList(), emptyList())
            }
            return LocalDeletionMarkerScanOutcome.DirectoryFailure(TripPersistenceError.classify(t))
        }
        val validMarkers = mutableListOf<LocalDeletionMarkerRecord>()
        val failures = mutableListOf<LocalDeletionMarkerFailure>()
        for (file in files) {
            if (file.name.startsWith(".")) continue
            if (!file.extension.equals(TOMBSTONE_EXT, ignoreCase = true)) continue
            val stem = file.nameWithoutExtension
            if (stem.isEmpty()) continue
            val data = try {
                fileSystem.readData(file)
            } catch (t: Throwable) {
                if (TripPersistenceError.isFileNotFoundError(t)) continue
                failures.add(LocalDeletionMarkerFailure(file.name, stem, TripPersistenceError.classify(t)))
                continue
            }
            when (val parsed = parseDeletionMarkerData(data, expectedSessionId = stem, fileName = file.name)) {
                is LocalDeletionMarkerReadOutcome.Loaded -> validMarkers.add(parsed.marker)
                is LocalDeletionMarkerReadOutcome.IOFailure ->
                    failures.add(LocalDeletionMarkerFailure(file.name, stem, parsed.error))
                LocalDeletionMarkerReadOutcome.NotFound -> Unit
            }
        }
        return LocalDeletionMarkerScanOutcome.Scanned(validMarkers = validMarkers, failures = failures)
    }

    fun readLocalTombstonesOutcome(
        baseDir: File,
        fileSystem: TripFileSystem = DefaultTripFileSystem()
    ): TripTombstoneReadOutcome = when (val outcome = scanLocalDeletionMarkersOutcome(baseDir, fileSystem)) {
        is LocalDeletionMarkerScanOutcome.DirectoryFailure -> TripTombstoneReadOutcome.IOFailure(outcome.error)
        is LocalDeletionMarkerScanOutcome.Scanned -> {
            if (outcome.failures.isNotEmpty()) {
                TripTombstoneReadOutcome.IOFailure(outcome.failures.first().error)
            } else {
                TripTombstoneReadOutcome.Loaded(outcome.validMarkers.mapTo(LinkedHashSet()) { it.sessionId })
            }
        }
    }

    /** Convenience helper returning loaded local recovery tombstones. */
    fun readLocalTombstones(
        baseDir: File,
        fileSystem: TripFileSystem = DefaultTripFileSystem()
    ): Set<String> = when (val outcome = readLocalTombstonesOutcome(baseDir, fileSystem)) {
        is TripTombstoneReadOutcome.Loaded -> outcome.sessionIds
        is TripTombstoneReadOutcome.IOFailure -> emptySet()
    }

    /** Atomically writes `<baseDir>/Deleted/<sessionId>.deleted`. */
    @Throws(IOException::class)
    fun writeLocalTombstone(
        sessionId: String,
        baseDir: File,
        fileProtection: Boolean = true,
        fileSystem: TripFileSystem = DefaultTripFileSystem(),
        nowSec: Double = System.currentTimeMillis() / 1000.0
    ) {
        val dir = deletedDir(baseDir)
        fileSystem.createDirectory(dir, fileProtection = fileProtection)
        val safeId = sanitizeSessionId(sessionId)
        val target = File(dir, "$safeId.$TOMBSTONE_EXT")
        fileSystem.writeAtomic(tombstonePayload(sessionId, nowSec), target, fileProtection = fileProtection)
    }

    // MARK: - Canonical Content Hash `NDTRIP-CANON-V2` (Streaming SHA-256; R2-06)

    internal fun formatCanonicalDouble(value: Double): String {
        if (value.isNaN()) return "NaN"
        if (value.isInfinite()) return if (value > 0.0) "Inf" else "-Inf"
        if (value == 0.0 || abs(value) < 0.5e-6) return "0.000000"
        val formatted = String.format(Locale.US, "%.6f", value)
        return if (formatted == "-0.000000") "0.000000" else formatted
    }

    private fun interface ByteSink {
        fun write(bytes: ByteArray, offset: Int, length: Int)
        fun writeByte(b: Int) {
            write(byteArrayOf(b.toByte()), 0, 1)
        }
    }

    private fun writeUInt32BE(sink: ByteSink, value: Int) {
        val buf = byteArrayOf(
            ((value ushr 24) and 0xFF).toByte(),
            ((value ushr 16) and 0xFF).toByte(),
            ((value ushr 8) and 0xFF).toByte(),
            (value and 0xFF).toByte()
        )
        sink.write(buf, 0, 4)
    }

    private fun writeInt64BE(sink: ByteSink, value: Long) {
        val buf = byteArrayOf(
            ((value ushr 56) and 0xFFL).toByte(),
            ((value ushr 48) and 0xFFL).toByte(),
            ((value ushr 40) and 0xFFL).toByte(),
            ((value ushr 32) and 0xFFL).toByte(),
            ((value ushr 24) and 0xFFL).toByte(),
            ((value ushr 16) and 0xFFL).toByte(),
            ((value ushr 8) and 0xFFL).toByte(),
            (value and 0xFFL).toByte()
        )
        sink.write(buf, 0, 8)
    }

    private fun writeRequiredString(sink: ByteSink, value: String) {
        val utf8 = value.toByteArray(Charsets.UTF_8)
        sink.writeByte(0x01)
        writeUInt32BE(sink, utf8.size)
        if (utf8.isNotEmpty()) {
            sink.write(utf8, 0, utf8.size)
        }
    }

    private fun writeOptionalString(sink: ByteSink, value: String?) {
        if (value == null) {
            sink.writeByte(0x00)
        } else {
            writeRequiredString(sink, value)
        }
    }

    private fun writeRequiredInt(sink: ByteSink, value: Int) {
        sink.writeByte(0x01)
        writeInt64BE(sink, value.toLong())
    }

    private fun writeOptionalInt(sink: ByteSink, value: Int?) {
        if (value == null) {
            sink.writeByte(0x00)
        } else {
            writeRequiredInt(sink, value)
        }
    }

    private fun writeRequiredDouble(sink: ByteSink, value: Double) {
        writeRequiredString(sink, formatCanonicalDouble(value))
    }

    private fun writeOptionalDouble(sink: ByteSink, value: Double?) {
        if (value == null) {
            sink.writeByte(0x00)
        } else {
            writeRequiredDouble(sink, value)
        }
    }

    private fun streamCanonicalTrip(trip: RecordedTrip, sink: ByteSink) {
        val s = trip.summary
        sink.write(CANONICAL_V2_PREFIX, 0, CANONICAL_V2_PREFIX.size)
        writeRequiredInt(sink, trip.schemaVersion)
        writeRequiredString(sink, s.id)

        // 15 base summary fields
        writeRequiredDouble(sink, s.startedAt)
        writeRequiredDouble(sink, s.endedAt)
        writeRequiredDouble(sink, s.distanceKm)
        writeRequiredDouble(sink, s.durationSec)
        writeRequiredDouble(sink, s.maxSpeedKmh)
        writeRequiredDouble(sink, s.avgSpeedKmh)
        writeRequiredDouble(sink, s.peakPowerWatts)
        writeRequiredDouble(sink, s.peakRegenWatts)
        writeRequiredDouble(sink, s.consumedWh)
        writeRequiredDouble(sink, s.regenWh)
        writeOptionalDouble(sink, s.avgWhPerKm)
        writeOptionalInt(sink, s.maxCellDeltaMv)
        writeOptionalDouble(sink, s.maxCellTempC)
        writeOptionalDouble(sink, s.maxMosTempC)
        writeRequiredString(sink, s.archiveReason)

        // 17 v2 summary fields
        writeOptionalDouble(sink, s.movingDurationSec)
        writeOptionalDouble(sink, s.movingAvgSpeedKmh)
        writeOptionalDouble(sink, s.elevationGainMeters)
        writeOptionalDouble(sink, s.elevationLossMeters)
        writeOptionalInt(sink, s.startSocPercent)
        writeOptionalInt(sink, s.endSocPercent)
        writeOptionalDouble(sink, s.startVoltageV)
        writeOptionalDouble(sink, s.endVoltageV)
        writeOptionalDouble(sink, s.peakDischargeCurrentA)
        writeOptionalDouble(sink, s.peakChargeCurrentA)
        writeOptionalDouble(sink, s.minFrontTireBar)
        writeOptionalDouble(sink, s.minRearTireBar)
        writeOptionalString(sink, s.weatherText)
        writeOptionalDouble(sink, s.ambientTempC)
        writeOptionalDouble(sink, s.bmsConsumedAhDelta)
        writeOptionalString(sink, s.note)
        writeOptionalDouble(sink, s.updatedAt)

        // Track points count + 11 fields per point
        writeUInt32BE(sink, trip.trackPoints.size)
        for (pt in trip.trackPoints) {
            writeRequiredDouble(sink, pt.timestamp)
            writeRequiredDouble(sink, pt.latitude)
            writeRequiredDouble(sink, pt.longitude)
            writeRequiredDouble(sink, pt.altitudeMeters)
            writeRequiredDouble(sink, pt.speedKmh)
            writeOptionalDouble(sink, pt.powerWatts)
            writeOptionalInt(sink, pt.cellDeltaMv)
            writeOptionalDouble(sink, pt.voltageV)
            writeOptionalDouble(sink, pt.currentA)
            writeOptionalInt(sink, pt.socPercent)
            writeOptionalInt(sink, pt.gearRaw)
        }
    }

    internal fun canonicalBytes(trip: RecordedTrip): ByteArray {
        val baos = ByteArrayOutputStream(256 + trip.trackPoints.size * 96)
        streamCanonicalTrip(trip) { bytes, offset, length ->
            baos.write(bytes, offset, length)
        }
        return baos.toByteArray()
    }

    /**
     * Full-field streaming SHA-256 canonical content hash (`NDTRIP-CANON-V2`),
     * 100% bit-exact with iOS `TripFolderSyncEngine.canonicalContentHash` (R2-06).
     */
    fun canonicalContentHashHex(trip: RecordedTrip): String {
        val digest = MessageDigest.getInstance("SHA-256")
        streamCanonicalTrip(trip) { bytes, offset, length ->
            digest.update(bytes, offset, length)
        }
        val hashBytes = digest.digest()
        val hex = StringBuilder(hashBytes.size * 2)
        for (b in hashBytes) {
            val v = b.toInt() and 0xFF
            hex.append(HEX_CHARS[v ushr 4])
            hex.append(HEX_CHARS[v and 0x0F])
        }
        return hex.toString()
    }

    fun compareCanonicalContentHash(lhs: RecordedTrip, rhs: RecordedTrip): Int {
        val cmp = canonicalContentHashHex(lhs).compareTo(canonicalContentHashHex(rhs))
        if (cmp != 0) return cmp
        // Theoretical SHA-256 collision fallback: unsigned lexicographic byte comparison.
        val lhsBytes = canonicalBytes(lhs)
        val rhsBytes = canonicalBytes(rhs)
        val minLen = minOf(lhsBytes.size, rhsBytes.size)
        for (i in 0 until minLen) {
            val a = lhsBytes[i].toInt() and 0xFF
            val b = rhsBytes[i].toInt() and 0xFF
            if (a != b) return a.compareTo(b)
        }
        return lhsBytes.size.compareTo(rhsBytes.size)
    }

    private val HEX_CHARS: CharArray = "0123456789abcdef".toCharArray()

    /**
     * Pushes a single [RecordedTrip] to `<folder>/trip_<sessionId>.json`.
     * - Fail-closed on remote tombstone or remote read I/O errors.
     * - Refuses to resurrect tombstoned trips.
     * - Reads any existing remote version and runs [compareFreshness] + [compareCanonicalContentHash]
     *   so an older/stale push NEVER overwrites a newer remote version.
     */
    @Throws(IOException::class)
    fun pushTrip(trip: RecordedTrip, backend: SyncFolderBackend): Boolean {
        backend.ensureRoot()
        if (backend.hasTombstone(trip.id)) {
            return false
        }
        val fileName = remoteTripFileName(trip.id)
        val existingBytes = backend.readTripFileIfPresent(fileName)
        if (existingBytes != null) {
            val existingRemote = TripRecorderStore.decodeValidTrip(existingBytes)
            if (existingRemote != null && existingRemote.id == trip.id) {
                if (existingRemote == trip) {
                    return false
                }
                val cmp = compareFreshness(trip, existingRemote)
                if (cmp < 0) {
                    return false
                }
                if (cmp == 0 && compareCanonicalContentHash(trip, existingRemote) <= 0) {
                    return false
                }
            }
        }
        val data = TripJsonCodec.encodeRecordedTrip(trip).toByteArray(Charsets.UTF_8)
        backend.writeTripFile(fileName, data)
        return true
    }

    /**
     * Tombstone-first deletion in the sync folder (fail-closed, R2-04):
     * 1. Writes `Deleted/<sessionId>.deleted` FIRST. If this fails, throws immediately WITHOUT
     *    deleting any remote trip file.
     * 2. Removes `trip_<sessionId>.json` and any legacy `.json` file matching `sessionId`.
     */
    @Throws(IOException::class)
    fun pushDeletion(
        sessionId: String,
        backend: SyncFolderBackend,
        nowSec: Double = System.currentTimeMillis() / 1000.0
    ) {
        backend.ensureRoot()
        backend.writeTombstone(sessionId, tombstonePayload(sessionId, nowSec))
        backend.deleteTripFileByName(remoteTripFileName(sessionId))
        val entries = backend.listJsonFiles()
        for (entry in entries) {
            val data = try {
                backend.readFile(entry)
            } catch (t: Throwable) {
                if (TripPersistenceError.isFileNotFoundError(t)) continue
                throw if (t is IOException) t else IOException("读取云端文件失败(${entry.name}): ${t.message}", t)
            }
            val decoded = TripRecorderStore.decodeValidTrip(data) ?: continue
            if (decoded.id == sessionId) {
                backend.deleteFile(entry)
            }
        }
    }

    /**
     * Drains persistent outbox mutations (reconciled deletions first, then latest-on-disk saves) for [scopeId].
     * - Reconciles any crash-interrupted `PREPARING` deletions first (R2-03).
     * - Uses `clearPendingSaveIfMatching(sessionId, scopeId, expectedOpSeq)` so concurrent newer edits
     *   are NEVER cleared by an older upload (R2-02).
     * - Respects [shouldAbort] for epoch-safe folder switches/unbinds (R2-01).
     */
    fun drainOutbox(
        localStore: TripRecorderStore,
        backend: SyncFolderBackend,
        outboxStore: TripSyncOutboxStore,
        scopeId: String = TripSyncOutboxStore.scopeIdFor(backend.scopeKey),
        nowSec: Double = System.currentTimeMillis() / 1000.0,
        shouldAbort: () -> Boolean = { false }
    ): TripOutboxDrainReport {
        val syncLease = BackupRestoreSyncGate.tryAcquireSync(localStore.storageDir)
        if (syncLease == null) {
            val reason = BackupRestoreSyncGate.blockedSyncReason(localStore.storageDir)
                ?: "备份恢复事务正在进行中，已暂停云同步出站队列"
            return TripOutboxDrainReport(
                failedCount = 1,
                errors = listOf(reason)
            )
        }
        return syncLease.use {
            drainOutboxWithLease(
                localStore = localStore,
                backend = backend,
                outboxStore = outboxStore,
                scopeId = scopeId,
                nowSec = nowSec,
                shouldAbort = shouldAbort
            )
        }
    }

    private fun drainOutboxWithLease(
        localStore: TripRecorderStore,
        backend: SyncFolderBackend,
        outboxStore: TripSyncOutboxStore,
        scopeId: String,
        nowSec: Double,
        shouldAbort: () -> Boolean
    ): TripOutboxDrainReport {
        var pushedDeletions = 0
        var pushedSaves = 0
        var skippedCount = 0
        var failedCount = 0
        val errors = mutableListOf<String>()

        if (shouldAbort()) return TripOutboxDrainReport()

        try {
            backend.ensureRoot()
            backend.recoverInterruptedWrites()
        } catch (t: Throwable) {
            return TripOutboxDrainReport(
                failedCount = 1,
                errors = listOf("无法访问同步文件夹：${t.message ?: t.javaClass.simpleName}")
            )
        }

        if (shouldAbort()) return TripOutboxDrainReport()

        // 1. Reconcile & drain pending deletions first (fail-closed, snapshot-guarded conditional clear)
        val pendingDeletions = when (val outcome = outboxStore.reconcilePreparedDeletions(scopeId, localStore, nowSec)) {
            is TripOutboxReadOutcome.Loaded -> outcome.value
            is TripOutboxReadOutcome.IOFailure -> {
                return TripOutboxDrainReport(
                    failedCount = 1,
                    errors = listOf("读取待同步删除队列失败：${outcome.error.userFacingMessage}")
                )
            }
        }
        val pendingDeletionEntriesSnapshot = when (val outcome = outboxStore.readPendingDeletionEntriesOutcome(scopeId)) {
            is TripOutboxReadOutcome.Loaded -> outcome.value.filterValues { it.state == PendingDeletionState.COMMITTED }
            is TripOutboxReadOutcome.IOFailure -> {
                return TripOutboxDrainReport(
                    failedCount = 1,
                    errors = listOf("读取待同步删除快照失败：${outcome.error.userFacingMessage}")
                )
            }
        }

        val remainingDeletions = LinkedHashSet(pendingDeletions)
        for (sessionId in pendingDeletions.sorted()) {
            if (shouldAbort()) break
            try {
                val expectedEntry = pendingDeletionEntriesSnapshot[sessionId]
                pushDeletion(sessionId, backend, nowSec)
                outboxStore.recordConfirmedDeletion(sessionId, scopeId, nowSec)
                if (expectedEntry != null) {
                    outboxStore.clearPendingDeletionIfMatching(sessionId, scopeId, expectedEntry)
                }
                remainingDeletions.remove(sessionId)
                pushedDeletions += 1
            } catch (t: Throwable) {
                failedCount += 1
                errors.add("推送删除失败($sessionId): ${t.message ?: t.javaClass.simpleName}")
            }
        }

        if (shouldAbort()) {
            return TripOutboxDrainReport(
                pushedDeletions = pushedDeletions,
                pushedSaves = pushedSaves,
                skippedCount = skippedCount,
                failedCount = failedCount,
                errors = errors
            )
        }

        // 2. Drain pending saves (snapshot opSeq BEFORE reading/uploading for CAS clear; R2-02)
        val pendingSaveEntries = when (val outcome = outboxStore.readPendingSaveEntriesOutcome(scopeId)) {
            is TripOutboxReadOutcome.Loaded -> outcome.value
            is TripOutboxReadOutcome.IOFailure -> {
                return TripOutboxDrainReport(
                    pushedDeletions = pushedDeletions,
                    failedCount = failedCount + 1,
                    errors = errors + "读取待同步保存队列失败：${outcome.error.userFacingMessage}"
                )
            }
        }

        if (pendingSaveEntries.isEmpty()) {
            return TripOutboxDrainReport(
                pushedDeletions = pushedDeletions,
                pushedSaves = pushedSaves,
                skippedCount = skippedCount,
                failedCount = failedCount,
                errors = errors
            )
        }

        val confirmedDeletions = when (val outcome = outboxStore.readConfirmedDeletionsOutcome(scopeId)) {
            is TripTombstoneReadOutcome.Loaded -> outcome.sessionIds
            is TripTombstoneReadOutcome.IOFailure -> {
                return TripOutboxDrainReport(
                    pushedDeletions = pushedDeletions,
                    failedCount = failedCount + 1,
                    errors = errors + "读取已确认云端删除记录失败：${outcome.error.userFacingMessage}"
                )
            }
        }

        val remoteTombstones = try {
            backend.listTombstoneSessionIds()
        } catch (t: Throwable) {
            return TripOutboxDrainReport(
                pushedDeletions = pushedDeletions,
                failedCount = failedCount + 1,
                errors = errors + "读取云端删除标记失败：${t.message ?: t.javaClass.simpleName}"
            )
        }

        for (sessionId in pendingSaveEntries.keys.sorted()) {
            if (shouldAbort()) break
            val expectedOpSeq = pendingSaveEntries[sessionId] ?: 0L
            if (sessionId in remainingDeletions || sessionId in confirmedDeletions || sessionId in remoteTombstones) {
                runCatching { outboxStore.clearPendingSaveIfMatching(sessionId, scopeId, expectedOpSeq) }
                skippedCount += 1
                continue
            }
            when (val diskOutcome = localStore.findValidFormalTrip(sessionId)) {
                is TripFileReadOutcome.Valid -> {
                    try {
                        if (pushTrip(diskOutcome.value, backend)) {
                            pushedSaves += 1
                        } else {
                            skippedCount += 1
                        }
                        outboxStore.clearPendingSaveIfMatching(sessionId, scopeId, expectedOpSeq)
                    } catch (t: Throwable) {
                        failedCount += 1
                        errors.add("推送行程失败($sessionId): ${t.message ?: t.javaClass.simpleName}")
                    }
                }
                is TripFileReadOutcome.NotFound -> {
                    runCatching { outboxStore.clearPendingSaveIfMatching(sessionId, scopeId, expectedOpSeq) }
                    skippedCount += 1
                }
                is TripFileReadOutcome.Corrupted -> {
                    failedCount += 1
                    errors.add("本地行程已损坏，跳过上传($sessionId): ${diskOutcome.reason}")
                }
                is TripFileReadOutcome.IOFailure -> {
                    failedCount += 1
                    errors.add("读取本地行程失败，保留待重试($sessionId): ${diskOutcome.error.userFacingMessage}")
                }
            }
        }

        if (pushedDeletions > 0 || pushedSaves > 0 || failedCount > 0) {
            val lvl = if (failedCount > 0) {
                com.zyfzsi.ninebotdash.core.custom.CustomDiagLevel.WARN
            } else {
                com.zyfzsi.ninebotdash.core.custom.CustomDiagLevel.INFO
            }
            com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticLogStore.shared.log(
                level = lvl,
                module = com.zyfzsi.ninebotdash.core.custom.CustomDiagModule.CLOUD_SYNC,
                event = "outbox_drained",
                message = "同步待发队列已排空",
                kv = mapOf(
                    "pushedDel" to pushedDeletions.toString(),
                    "pushedSave" to pushedSaves.toString(),
                    "skipped" to skippedCount.toString(),
                    "failed" to failedCount.toString()
                )
            )
        }
        return TripOutboxDrainReport(
            pushedDeletions = pushedDeletions,
            pushedSaves = pushedSaves,
            skippedCount = skippedCount,
            failedCount = failedCount,
            errors = errors
        )
    }

    /**
     * Compares two versions of the same trip.
     * Returns `> 0` if [lhs] is strictly fresher than [rhs], `< 0` if [rhs] is fresher, `0` if tied.
     * Exact 1:1 parity with iOS `TripFolderSyncEngine.compareFreshness`.
     */
    fun compareFreshness(lhs: RecordedTrip, rhs: RecordedTrip): Int {
        val lhsTime = lhs.summary.updatedAt ?: lhs.summary.endedAt
        val rhsTime = rhs.summary.updatedAt ?: rhs.summary.endedAt
        if (abs(lhsTime - rhsTime) > 1e-3) {
            return if (lhsTime > rhsTime) 1 else -1
        }
        if (lhs.schemaVersion != rhs.schemaVersion) {
            return if (lhs.schemaVersion > rhs.schemaVersion) 1 else -1
        }
        if (lhs.trackPoints.size != rhs.trackPoints.size) {
            return if (lhs.trackPoints.size > rhs.trackPoints.size) 1 else -1
        }
        val lhsHasNote = !lhs.summary.note.isNullOrEmpty()
        val rhsHasNote = !rhs.summary.note.isNullOrEmpty()
        if (lhsHasNote != rhsHasNote) {
            return if (lhsHasNote) 1 else -1
        }
        return 0
    }

    /** Convenience overload for standard local [File] directories (used in JVM unit tests). */
    fun syncNow(
        localStore: TripRecorderStore,
        folderDir: File,
        remoteFileSystem: TripFileSystem = DefaultTripFileSystem(),
        outboxStore: TripSyncOutboxStore? = null,
        scopeId: String? = null,
        nowSec: Double = System.currentTimeMillis() / 1000.0,
        shouldAbort: () -> Boolean = { false }
    ): TripFolderSyncReport {
        val backend = FileSyncFolderBackend(folderDir, remoteFileSystem)
        return syncNow(
            localStore = localStore,
            backend = backend,
            outboxStore = outboxStore,
            scopeId = scopeId,
            nowSec = nowSec,
            shouldAbort = shouldAbort
        )
    }

    /**
     * Performs a full idempotent bidirectional sync between [localStore] and [backend].
     * - Strictly isolated from Stage 2 `CustomTrips/Deleted/` (uses per-scope `SyncPendingDeletions`
     *   and `SyncConfirmedDeletions`; R2-01).
     * - Reconciles crash-interrupted 2-phase deletions before merging (R2-03).
     * - Never deletes a remote trip unless its remote tombstone is confirmed present or written (R2-04).
     * - Uses atomic CAS write-back (`saveFromSyncIfUnchanged` / `deleteFromSyncIfUnchanged`) and
     *   `clearPendingSaveIfMatching` so concurrent user edits/deletes are never clobbered (R2-02).
     * - Uses `NDTRIP-CANON-V2` streaming SHA-256 tie-breaking (R2-06).
     */
    fun syncNow(
        localStore: TripRecorderStore,
        backend: SyncFolderBackend,
        outboxStore: TripSyncOutboxStore? = null,
        scopeId: String? = null,
        nowSec: Double = System.currentTimeMillis() / 1000.0,
        shouldAbort: () -> Boolean = { false }
    ): TripFolderSyncReport {
        val syncLease = BackupRestoreSyncGate.tryAcquireSync(localStore.storageDir)
        if (syncLease == null) {
            val reason = BackupRestoreSyncGate.blockedSyncReason(localStore.storageDir)
                ?: "备份恢复事务正在进行中，已暂停云同步"
            return TripFolderSyncReport(
                failedCount = 1,
                errors = listOf(reason),
                syncedAt = nowSec
            )
        }
        return syncLease.use {
            syncNowWithLease(
                localStore = localStore,
                backend = backend,
                outboxStore = outboxStore,
                scopeId = scopeId,
                nowSec = nowSec,
                shouldAbort = shouldAbort
            )
        }
    }

    private fun syncNowWithLease(
        localStore: TripRecorderStore,
        backend: SyncFolderBackend,
        outboxStore: TripSyncOutboxStore? = null,
        scopeId: String? = null,
        nowSec: Double = System.currentTimeMillis() / 1000.0,
        shouldAbort: () -> Boolean = { false }
    ): TripFolderSyncReport {
        val localFS = localStore.underlyingFileSystem
        val effectiveOutbox = outboxStore ?: TripSyncOutboxStore(localStore.storageDir, localFS)
        val effectiveScopeId = scopeId ?: TripSyncOutboxStore.scopeIdFor(backend.scopeKey)

        var pushedCount = 0
        var pulledCount = 0
        var updatedLocalCount = 0
        var updatedRemoteCount = 0
        var deletedLocalCount = 0
        var deletedRemoteCount = 0
        var skippedCount = 0
        var failedCount = 0
        val errors = mutableListOf<String>()

        if (shouldAbort()) {
            return TripFolderSyncReport(syncedAt = nowSec)
        }

        com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticLogStore.shared.info(
            module = com.zyfzsi.ninebotdash.core.custom.CustomDiagModule.CLOUD_SYNC,
            event = "sync_started",
            message = "开始双向目录同步",
            kv = mapOf("scope" to effectiveScopeId.take(12))
        )
        try {
            backend.ensureRoot()
            backend.recoverInterruptedWrites()
        } catch (t: Throwable) {
            com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticLogStore.shared.warn(
                module = com.zyfzsi.ninebotdash.core.custom.CustomDiagModule.CLOUD_SYNC,
                event = "sync_root_failed",
                message = "同步目录访问失败：${t.message ?: t.javaClass.simpleName}",
                kv = mapOf("scope" to effectiveScopeId.take(12))
            )
            return TripFolderSyncReport(
                failedCount = 1,
                errors = listOf("无法访问同步文件夹：${t.message ?: t.javaClass.simpleName}"),
                syncedAt = nowSec
            )
        }

        if (shouldAbort()) {
            return TripFolderSyncReport(syncedAt = nowSec)
        }

        // 1. Fail-closed per-scope confirmed deletions, remote tombstones, and reconciled outbox reads (R2-01, R2-03)
        val confirmedDeletions = when (val outcome = effectiveOutbox.readConfirmedDeletionsOutcome(effectiveScopeId)) {
            is TripTombstoneReadOutcome.Loaded -> outcome.sessionIds
            is TripTombstoneReadOutcome.IOFailure -> {
                return TripFolderSyncReport(
                    failedCount = 1,
                    errors = listOf("读取已确认云端删除记录失败，已中止本次同步：${outcome.error.userFacingMessage}"),
                    syncedAt = nowSec
                )
            }
        }

        val remoteTombstones = try {
            backend.listTombstoneSessionIds()
        } catch (t: Throwable) {
            return TripFolderSyncReport(
                failedCount = 1,
                errors = listOf("读取云端删除标记失败，已中止本次同步：${t.message ?: t.javaClass.simpleName}"),
                syncedAt = nowSec
            )
        }

        val pendingDeletions = when (val outcome = effectiveOutbox.reconcilePreparedDeletions(effectiveScopeId, localStore, nowSec)) {
            is TripOutboxReadOutcome.Loaded -> outcome.value
            is TripOutboxReadOutcome.IOFailure -> {
                return TripFolderSyncReport(
                    failedCount = 1,
                    errors = listOf("读取待同步删除队列失败，已中止本次同步：${outcome.error.userFacingMessage}"),
                    syncedAt = nowSec
                )
            }
        }
        val pendingDeletionEntriesSnapshot = when (val outcome = effectiveOutbox.readPendingDeletionEntriesOutcome(effectiveScopeId)) {
            is TripOutboxReadOutcome.Loaded -> outcome.value.filterValues { it.state == PendingDeletionState.COMMITTED }
            is TripOutboxReadOutcome.IOFailure -> {
                return TripFolderSyncReport(
                    failedCount = 1,
                    errors = listOf("读取待同步删除快照失败，已中止本次同步：${outcome.error.userFacingMessage}"),
                    syncedAt = nowSec
                )
            }
        }

        val pendingSaveOpSeqs = when (val outcome = effectiveOutbox.readPendingSaveEntriesOutcome(effectiveScopeId)) {
            is TripOutboxReadOutcome.Loaded -> outcome.value
            is TripOutboxReadOutcome.IOFailure -> {
                return TripFolderSyncReport(
                    failedCount = 1,
                    errors = listOf("读取待同步保存队列失败，已中止本次同步：${outcome.error.userFacingMessage}"),
                    syncedAt = nowSec
                )
            }
        }

        val allTombstones = LinkedHashSet<String>().apply {
            addAll(confirmedDeletions)
            addAll(remoteTombstones)
            addAll(pendingDeletions)
        }

        val localConfirmedWriteSucceeded = LinkedHashSet<String>(confirmedDeletions)
        val remoteTombstoneWriteSucceeded = LinkedHashSet<String>(remoteTombstones)

        for (sessionId in allTombstones) {
            if (shouldAbort()) break
            if (sessionId !in confirmedDeletions) {
                try {
                    effectiveOutbox.recordConfirmedDeletion(sessionId, effectiveScopeId, nowSec)
                    localConfirmedWriteSucceeded.add(sessionId)
                } catch (t: Throwable) {
                    failedCount += 1
                    errors.add("写入本地已确认删除记录失败($sessionId): ${t.message ?: t.javaClass.simpleName}")
                }
            }
            if (sessionId !in remoteTombstones) {
                try {
                    backend.writeTombstone(sessionId, tombstonePayload(sessionId, nowSec))
                    remoteTombstoneWriteSucceeded.add(sessionId)
                } catch (t: Throwable) {
                    failedCount += 1
                    errors.add("写入云端删除标记失败($sessionId): ${t.message ?: t.javaClass.simpleName}")
                }
            }
        }

        if (shouldAbort()) {
            return TripFolderSyncReport(
                failedCount = failedCount,
                errors = errors,
                syncedAt = nowSec
            )
        }

        // 2. Scan local valid trips with per-session mutation revisions (R2-02)
        val localSnapshot = localStore.scanFormalTripFilesWithRevision()
        val localScan = localSnapshot.scan
        val localTrips = LinkedHashMap<String, RecordedTrip>()
        for ((id, entry) in localScan.validBySessionId) {
            localTrips[id] = entry.trip
        }
        val uncertainLocalPrefixes = LinkedHashSet<String>()
        var hasUnclassifiedLocalIOFailure = false
        for (ioFail in localScan.ioFailures) {
            failedCount += 1
            errors.add("读取本地行程文件失败(${ioFail.file.name}): ${ioFail.error.userFacingMessage}")
            val hint = ioFail.sessionIdPrefixHint
            if (hint != null) {
                uncertainLocalPrefixes.add(hint)
            } else {
                hasUnclassifiedLocalIOFailure = true
            }
        }
        // Protect corrupted local files from blind overwrite during sync (R2-02)
        val corruptedLocalPrefixes = LinkedHashSet<String>()
        for (corrupted in localScan.corruptedFiles) {
            val hint = extractRemoteSessionIdHint(corrupted.file.name)?.take(8)
                ?: TripRecorderStore.extractSessionIdPrefixHint(corrupted.file)
            if (hint != null) {
                corruptedLocalPrefixes.add(hint)
            }
        }

        fun isLocalUncertain(sessionId: String): Boolean {
            if (hasUnclassifiedLocalIOFailure) return true
            val rawPrefix = sessionId.take(8)
            val safePrefix = sanitizeSessionId(sessionId).take(8)
            return rawPrefix in uncertainLocalPrefixes || safePrefix in uncertainLocalPrefixes
        }

        fun isLocalCorruptedProtected(sessionId: String): Boolean {
            val rawPrefix = sessionId.take(8)
            val safePrefix = sanitizeSessionId(sessionId).take(8)
            return rawPrefix in corruptedLocalPrefixes || safePrefix in corruptedLocalPrefixes
        }

        // 3. Scan remote .json files & track unreadable remote files as uncertain
        data class RemoteTripBucket(
            var trip: RecordedTrip,
            val entries: MutableList<SyncFolderEntry>
        )

        val remoteEntries = try {
            backend.listJsonFiles()
        } catch (t: Throwable) {
            return TripFolderSyncReport(
                failedCount = failedCount + 1,
                errors = errors + "读取同步文件夹列表失败：${t.message ?: t.javaClass.simpleName}",
                syncedAt = nowSec
            )
        }

        val remoteTrips = LinkedHashMap<String, RemoteTripBucket>()
        val uncertainRemoteIds = LinkedHashSet<String>()
        var hasUnclassifiedRemoteIOFailure = false

        for (entry in remoteEntries) {
            if (shouldAbort()) break
            val data = try {
                backend.readFile(entry)
            } catch (t: Throwable) {
                if (TripPersistenceError.isFileNotFoundError(t)) continue
                failedCount += 1
                errors.add("读取云端文件失败(${entry.name}): ${t.message ?: t.javaClass.simpleName}")
                val hintId = extractRemoteSessionIdHint(entry.name)
                if (hintId != null) {
                    uncertainRemoteIds.add(hintId)
                } else {
                    hasUnclassifiedRemoteIOFailure = true
                }
                continue
            }
            val decoded = TripRecorderStore.decodeValidTrip(data)
            if (decoded == null) {
                failedCount += 1
                errors.add("云端文件损坏已跳过(${entry.name})")
                continue
            }
            val existing = remoteTrips[decoded.id]
            if (existing != null) {
                existing.entries.add(entry)
                if (compareFreshness(decoded, existing.trip) > 0) {
                    existing.trip = decoded
                }
            } else {
                remoteTrips[decoded.id] = RemoteTripBucket(decoded, mutableListOf(entry))
            }
        }

        if (shouldAbort()) {
            return TripFolderSyncReport(
                failedCount = failedCount,
                errors = errors,
                syncedAt = nowSec
            )
        }

        fun isRemoteUncertain(sessionId: String): Boolean {
            if (hasUnclassifiedRemoteIOFailure) return true
            return sessionId in uncertainRemoteIds || sanitizeSessionId(sessionId) in uncertainRemoteIds
        }

        // 4. Enforce tombstones by purging any remaining trip files on both sides (R2-04 guarded!)
        for (sessionId in allTombstones) {
            if (shouldAbort()) break

            if (localTrips.containsKey(sessionId) && sessionId in localConfirmedWriteSucceeded) {
                try {
                    val expectedRev = localSnapshot.sessionRevision(sessionId)
                    when (localStore.deleteFromSyncIfUnchanged(sessionId, expectedSessionRevision = expectedRev)) {
                        SyncStoreWriteOutcome.APPLIED -> {
                            localTrips.remove(sessionId)
                            deletedLocalCount += 1
                        }
                        SyncStoreWriteOutcome.SKIPPED_CONCURRENT_MUTATION -> {
                            skippedCount += 1
                        }
                        else -> Unit
                    }
                } catch (t: Throwable) {
                    failedCount += 1
                    errors.add("同步删除本地行程失败($sessionId): ${t.message ?: t.javaClass.simpleName}")
                }
            }

            // R2-04: NEVER delete remote trip files unless remote tombstone is confirmed present/written!
            val canDeleteRemote = sessionId in remoteTombstoneWriteSucceeded
            var remoteDeleteSucceeded = canDeleteRemote && !isRemoteUncertain(sessionId)
            val remoteBucket = remoteTrips[sessionId]
            if (remoteBucket != null) {
                if (canDeleteRemote) {
                    var removedAny = false
                    for (entry in remoteBucket.entries) {
                        try {
                            backend.deleteFile(entry)
                            removedAny = true
                        } catch (t: Throwable) {
                            if (!TripPersistenceError.isFileNotFoundError(t)) {
                                remoteDeleteSucceeded = false
                                failedCount += 1
                                errors.add("同步删除云端行程失败(${entry.name}): ${t.message ?: t.javaClass.simpleName}")
                            }
                        }
                    }
                    if (removedAny) {
                        deletedRemoteCount += 1
                    }
                } else {
                    remoteDeleteSucceeded = false
                }
                remoteTrips.remove(sessionId)
            }

            if (sessionId in pendingDeletions &&
                sessionId in remoteTombstoneWriteSucceeded &&
                remoteDeleteSucceeded
            ) {
                val expectedEntry = pendingDeletionEntriesSnapshot[sessionId]
                if (expectedEntry != null) {
                    runCatching {
                        effectiveOutbox.clearPendingDeletionIfMatching(sessionId, effectiveScopeId, expectedEntry)
                    }
                }
            }
            val expectedSaveOpSeq = pendingSaveOpSeqs[sessionId]
            if (expectedSaveOpSeq != null && sessionId in remoteTombstoneWriteSucceeded) {
                runCatching {
                    effectiveOutbox.clearPendingSaveIfMatching(sessionId, effectiveScopeId, expectedSaveOpSeq)
                }
            }
        }

        // 5. Merge non-deleted trips (skipping uncertain/corrupted IDs, using CAS write-back; R2-02)
        val allIds = (localTrips.keys + remoteTrips.keys).sorted()
        for (sessionId in allIds) {
            if (shouldAbort()) break
            if (sessionId in allTombstones) continue
            if (isLocalUncertain(sessionId) || isRemoteUncertain(sessionId)) {
                skippedCount += 1
                continue
            }

            val localTrip = localTrips[sessionId]
            val remoteTrip = remoteTrips[sessionId]?.trip
            val expectedRev = localSnapshot.sessionRevision(sessionId)
            val expectedSaveOpSeq = pendingSaveOpSeqs[sessionId]

            when {
                localTrip != null && remoteTrip == null -> {
                    try {
                        if (pushTrip(localTrip, backend)) {
                            pushedCount += 1
                        } else {
                            skippedCount += 1
                        }
                        if (expectedSaveOpSeq != null) {
                            runCatching {
                                effectiveOutbox.clearPendingSaveIfMatching(sessionId, effectiveScopeId, expectedSaveOpSeq)
                            }
                        }
                    } catch (t: Throwable) {
                        failedCount += 1
                        errors.add("上传行程失败($sessionId): ${t.message ?: t.javaClass.simpleName}")
                    }
                }

                localTrip == null && remoteTrip != null -> {
                    if (isLocalCorruptedProtected(sessionId)) {
                        failedCount += 1
                        errors.add("本地存在损坏行程文件，已保护并跳过覆盖($sessionId)")
                        continue
                    }
                    try {
                        when (
                            localStore.saveFromSyncIfUnchanged(
                                trip = remoteTrip,
                                expectedSessionRevision = expectedRev,
                                expectedExistedAtScan = false,
                                isIncomingFresher = { _, _ -> true }
                            )
                        ) {
                            SyncStoreWriteOutcome.APPLIED -> pulledCount += 1
                            SyncStoreWriteOutcome.SKIPPED_CONCURRENT_MUTATION,
                            SyncStoreWriteOutcome.SKIPPED_LOCAL_NEWER -> skippedCount += 1
                            SyncStoreWriteOutcome.SKIPPED_LOCAL_CORRUPTED -> {
                                failedCount += 1
                                errors.add("本地存在损坏行程文件，已保护并跳过覆盖($sessionId)")
                            }
                        }
                    } catch (t: Throwable) {
                        failedCount += 1
                        errors.add("拉取行程到本地失败($sessionId): ${t.message ?: t.javaClass.simpleName}")
                    }
                }

                localTrip != null && remoteTrip != null -> {
                    if (localTrip == remoteTrip) {
                        skippedCount += 1
                        if (expectedSaveOpSeq != null) {
                            runCatching {
                                effectiveOutbox.clearPendingSaveIfMatching(sessionId, effectiveScopeId, expectedSaveOpSeq)
                            }
                        }
                        continue
                    }
                    val cmp = compareFreshness(localTrip, remoteTrip)
                    val resolvedCmp = if (cmp != 0) cmp else compareCanonicalContentHash(localTrip, remoteTrip)
                    when {
                        resolvedCmp > 0 -> {
                            try {
                                if (pushTrip(localTrip, backend)) {
                                    updatedRemoteCount += 1
                                } else {
                                    skippedCount += 1
                                }
                                if (expectedSaveOpSeq != null) {
                                    runCatching {
                                        effectiveOutbox.clearPendingSaveIfMatching(sessionId, effectiveScopeId, expectedSaveOpSeq)
                                    }
                                }
                            } catch (t: Throwable) {
                                failedCount += 1
                                errors.add("更新云端行程失败($sessionId): ${t.message ?: t.javaClass.simpleName}")
                            }
                        }

                        resolvedCmp < 0 -> {
                            try {
                                when (
                                    localStore.saveFromSyncIfUnchanged(
                                        trip = remoteTrip,
                                        expectedSessionRevision = expectedRev,
                                        expectedExistedAtScan = true,
                                        isIncomingFresher = { incoming, currentLocal ->
                                            val c = compareFreshness(incoming, currentLocal)
                                            (if (c != 0) c else compareCanonicalContentHash(incoming, currentLocal)) > 0
                                        }
                                    )
                                ) {
                                    SyncStoreWriteOutcome.APPLIED -> {
                                        updatedLocalCount += 1
                                        if (expectedSaveOpSeq != null) {
                                            runCatching {
                                                effectiveOutbox.clearPendingSaveIfMatching(
                                                    sessionId,
                                                    effectiveScopeId,
                                                    expectedSaveOpSeq
                                                )
                                            }
                                        }
                                    }
                                    SyncStoreWriteOutcome.SKIPPED_CONCURRENT_MUTATION,
                                    SyncStoreWriteOutcome.SKIPPED_LOCAL_NEWER -> {
                                        // Concurrent edit won; do NOT clear pending save!
                                        skippedCount += 1
                                    }
                                    SyncStoreWriteOutcome.SKIPPED_LOCAL_CORRUPTED -> {
                                        failedCount += 1
                                        errors.add("本地存在损坏行程文件，已保护并跳过覆盖($sessionId)")
                                    }
                                }
                            } catch (t: Throwable) {
                                failedCount += 1
                                errors.add("更新本地行程失败($sessionId): ${t.message ?: t.javaClass.simpleName}")
                            }
                        }

                        else -> {
                            skippedCount += 1
                            if (expectedSaveOpSeq != null) {
                                runCatching {
                                    effectiveOutbox.clearPendingSaveIfMatching(sessionId, effectiveScopeId, expectedSaveOpSeq)
                                }
                            }
                        }
                    }
                }
            }
        }

        val report = TripFolderSyncReport(
            pushedCount = pushedCount,
            pulledCount = pulledCount,
            updatedLocalCount = updatedLocalCount,
            updatedRemoteCount = updatedRemoteCount,
            deletedLocalCount = deletedLocalCount,
            deletedRemoteCount = deletedRemoteCount,
            skippedCount = skippedCount,
            failedCount = failedCount,
            errors = errors,
            syncedAt = nowSec
        )
        val completeLevel = if (failedCount > 0) {
            com.zyfzsi.ninebotdash.core.custom.CustomDiagLevel.WARN
        } else {
            com.zyfzsi.ninebotdash.core.custom.CustomDiagLevel.INFO
        }
        com.zyfzsi.ninebotdash.core.custom.CustomDiagnosticLogStore.shared.log(
            level = completeLevel,
            module = com.zyfzsi.ninebotdash.core.custom.CustomDiagModule.CLOUD_SYNC,
            event = "sync_completed",
            message = "双向目录同步完成：${report.summaryText}",
            kv = mapOf(
                "pushed" to pushedCount.toString(),
                "pulled" to pulledCount.toString(),
                "updLocal" to updatedLocalCount.toString(),
                "updRemote" to updatedRemoteCount.toString(),
                "delLocal" to deletedLocalCount.toString(),
                "delRemote" to deletedRemoteCount.toString(),
                "skipped" to skippedCount.toString(),
                "failed" to failedCount.toString()
            )
        )
        return report
    }
}

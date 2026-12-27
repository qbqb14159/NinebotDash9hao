// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

#if os(iOS)
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

#if canImport(NinebotDashCore)
import NinebotDashCore
#endif

/// Plan B: Zero-entitlement iCloud Drive / local folder auto-sync manager.
/// Uses standard iOS `UIDocumentPickerViewController` + Security-Scoped Bookmark stored in `UserDefaults`,
/// requiring ZERO iCloud/CloudKit entitlements (100% compatible with 7-day free sideloading & TrollStore).
///
/// Rev 2 Guarantees:
/// - `bindingEpoch` generational token prevents an in-flight sync for Folder A from mutating state,
///   bookmarks, or files after switching to Folder B (or unbinding).
/// - Switching folders A -> B retains A's `SyncPendingDeletions/<scopeA>/` and `SyncConfirmedDeletions/<scopeA>/`
///   untouched; switching back to A continues A's pending deletions without cross-folder contamination.
/// - Registers two-phase cloud deletion transaction hooks (`prepare` -> local delete -> `commit`, or `rollback`)
///   with `TripDraftCoordinator.shared` so pending-deletion write failure (`ENOSPC`/`EIO`/`EACCES`) aborts
///   local deletion and preserves the original local record intact.
@MainActor
final class TripCloudFolderManager: ObservableObject {
    static let shared = TripCloudFolderManager()

    private enum Keys {
        static let folderBookmark = "custom.tripCloudFolder.bookmark.v1"
        static let folderDisplayName = "custom.tripCloudFolder.displayName.v1"
        static let folderScopeId = "custom.tripCloudFolder.scopeId.v1"
        static let lastSyncedAt = "custom.tripCloudFolder.lastSyncedAt.v1"
        static let lastSyncSummary = "custom.tripCloudFolder.lastSyncSummary.v1"
    }

    /// Shared thread-safe binding state & outbox store (nonisolated for background import/delete paths).
    nonisolated static let sharedBindingState = TripCloudBindingState()
    nonisolated static let sharedOutboxStore = TripSyncOutboxStore(
        storageDirectory: TripRecorderStore.shared.directoryURL
    )

    @Published private(set) var isBound: Bool = false
    @Published private(set) var folderDisplayName: String? = nil
    @Published private(set) var isSyncing: Bool = false
    @Published private(set) var lastSyncedAt: Date? = nil
    @Published private(set) var lastSyncSummary: String? = nil
    @Published private(set) var lastSyncError: String? = nil

    private let syncQueue = DispatchQueue(label: "com.ninebotdash9hao.trip.cloudsync", qos: .utility)
    private var outboxStore: TripSyncOutboxStore { Self.sharedOutboxStore }
    private var bindingState: TripCloudBindingState { Self.sharedBindingState }
    private var foregroundObserver: NSObjectProtocol?
    private var hasStarted: Bool = false

    /// Current active sync scope ID (if bound), usable by import/transfer paths.
    nonisolated var activeSyncScopeId: String? {
        Self.sharedBindingState.currentScopeId()
    }

    private init() {
        restorePersistedState()
    }

    /// Starts observing `TripRecorderStore` save hooks, registers 2-phase deletion hooks with
    /// `TripDraftCoordinator.shared`, observes foreground transitions, and performs an initial
    /// background `syncNow` if a folder bookmark is already bound.
    func start() {
        guard !hasStarted else { return }
        hasStarted = true

        let outbox = self.outboxStore
        let state = self.bindingState

        TripRecorderStore.shared.onTripSaved = { [weak self] trip in
            guard let self else { return }
            let snap = state.snapshot()
            switch snap.status {
            case .unbound:
                return
            case .boundPendingResolution:
                Task { @MainActor in
                    self.syncNow()
                }
                return
            case .bound(let scopeId):
                do {
                    _ = try outbox.recordPendingSave(sessionId: trip.id, scopeId: scopeId)
                    Task { @MainActor in
                        self.drainOutboxInBackground(expectedEpoch: snap.epoch)
                    }
                } catch {
                    let err = TripPersistenceError.classify(error)
                    Task { @MainActor in
                        self.lastSyncError = "记录云端待同步保存失败：\(err.userFacingMessage)"
                    }
                }
            }
        }

        // Fallback hook when someone deletes directly via `TripRecorderStore.shared.delete` outside `TripDraftCoordinator`.
        TripRecorderStore.shared.onTripDeleted = { [weak self] sessionId in
            guard let self else { return }
            let snap = state.snapshot()
            switch snap.status {
            case .unbound:
                return
            case .boundPendingResolution:
                Task { @MainActor in
                    self.lastSyncError = "同步文件夹尚未完成首次解析，请先完成同步初始化后再删除行程"
                }
                return
            case .bound(let scopeId):
                do {
                    let recorded = try outbox.recordPendingDeletion(sessionId: sessionId, scopeId: scopeId)
                    if recorded {
                        Task { @MainActor in
                            self.drainOutboxInBackground(expectedEpoch: snap.epoch)
                        }
                    } else {
                        Task { @MainActor in
                            self.lastSyncError = "当前行程存在活跃删除事务，已跳过冲突的云端待删除记录以保护进行中的事务"
                        }
                    }
                } catch {
                    let err = TripPersistenceError.classify(error)
                    Task { @MainActor in
                        self.lastSyncError = "记录云端待删除标记失败：\(err.userFacingMessage)"
                    }
                }
            }
        }

        // R3-01: Permanently register the Core-built transaction hooks (bound to `sharedBindingState`).
        // Even when unbound at `begin`, hooks stay registered so `notifySyncHooks` stays `false` and an
        // unbound delete can never fall through to `onTripDeleted` if a folder is bound mid-delete.
        let hooks = outbox.makeCloudDeletionTransactionHooks(
            bindingState: state
        ) { [weak self] context, stillSameBinding in
            guard stillSameBinding else { return }
            Task { @MainActor in
                self?.drainOutboxInBackground(expectedEpoch: context.bindingEpoch)
            }
        }
        TripDraftCoordinator.shared.setCloudDeletionTransactionHooks(hooks)

        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isBound, !self.isSyncing else { return }
                self.syncNow()
            }
        }

        if isBound {
            syncNow()
        }
    }

    private func restorePersistedState() {
        let ud = UserDefaults.standard
        let bookmark = ud.data(forKey: Keys.folderBookmark)
        let hasBookmark = (bookmark != nil && !(bookmark!.isEmpty))
        let persistedScope = ud.string(forKey: Keys.folderScopeId)
        let restored = bindingState.restorePersistedBinding(
            hasBookmark: hasBookmark,
            persistedScopeId: persistedScope
        )
        if restored.isBound {
            isBound = true
            folderDisplayName = ud.string(forKey: Keys.folderDisplayName) ?? "已绑定同步文件夹"
        } else {
            isBound = false
            folderDisplayName = nil
        }
        let ts = ud.double(forKey: Keys.lastSyncedAt)
        if ts > 0 {
            lastSyncedAt = Date(timeIntervalSince1970: ts)
        }
        lastSyncSummary = ud.string(forKey: Keys.lastSyncSummary)
    }

    /// Binds a user-picked folder URL from `UIDocumentPickerViewController` and saves its security-scoped bookmark.
    /// Does NOT delete the previous folder's per-scope outbox or confirmed deletions (R2-01), and bumps
    /// `bindingEpoch` so any in-flight sync for the old folder aborts without mutating the new folder's state.
    func bindFolder(url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }

        do {
            let bookmarkData = try url.bookmarkData(
                options: .minimalBookmark,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            let displayName = url.lastPathComponent.isEmpty ? "同步文件夹" : url.lastPathComponent
            let newScopeId = TripSyncOutboxStore.scopeId(for: url)
            let ud = UserDefaults.standard
            ud.set(bookmarkData, forKey: Keys.folderBookmark)
            ud.set(displayName, forKey: Keys.folderDisplayName)
            ud.set(newScopeId, forKey: Keys.folderScopeId)

            bindingState.update(scopeId: newScopeId)
            isBound = true
            isSyncing = false
            folderDisplayName = displayName
            lastSyncError = nil
            syncNow()
        } catch {
            lastSyncError = "保存文件夹访问授权失败：\(error.localizedDescription)"
        }
    }

    /// Removes the saved folder bookmark without deleting any local/remote trip files or per-scope outbox state.
    /// Bumps `bindingEpoch` so any in-flight sync aborts cleanly.
    func unbindFolder() {
        let ud = UserDefaults.standard
        ud.removeObject(forKey: Keys.folderBookmark)
        ud.removeObject(forKey: Keys.folderDisplayName)
        ud.removeObject(forKey: Keys.folderScopeId)
        ud.removeObject(forKey: Keys.lastSyncedAt)
        ud.removeObject(forKey: Keys.lastSyncSummary)
        bindingState.update(scopeId: nil)
        isBound = false
        isSyncing = false
        folderDisplayName = nil
        lastSyncedAt = nil
        lastSyncSummary = nil
        lastSyncError = nil
    }

    /// Triggers a full bidirectional idempotent sync between `TripRecorderStore.shared` and the bound folder.
    func syncNow(completion: ((TripFolderSyncReport?) -> Void)? = nil) {
        if case .failure(let blockErr) = BackupRestoreSyncGate.shared.canRunCloudSync() {
            lastSyncError = blockErr.userFacingMessage
            completion?(nil)
            return
        }
        guard isBound, !isSyncing else {
            completion?(nil)
            return
        }
        guard let bookmarkData = UserDefaults.standard.data(forKey: Keys.folderBookmark) else {
            isBound = false
            bindingState.update(scopeId: nil)
            completion?(nil)
            return
        }

        let expectedEpoch = bindingState.currentEpoch()
        isSyncing = true
        lastSyncError = nil

        let outbox = self.outboxStore
        let state = self.bindingState
        syncQueue.async { [weak self] in
            guard let self else { return }
            guard state.currentEpoch() == expectedEpoch else {
                DispatchQueue.main.async { completion?(nil) }
                return
            }

            var isStale = false
            let resolvedURL: URL
            do {
                resolvedURL = try URL(
                    resolvingBookmarkData: bookmarkData,
                    options: [],
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                )
            } catch {
                CustomDiagnosticLogStore.shared.log(
                    level: .error,
                    module: .cloudSync,
                    event: "bookmark_resolve_failed",
                    message: "Failed to resolve cloud folder security-scoped bookmark: \(error.localizedDescription)",
                    kv: ["error": error.localizedDescription]
                )
                DispatchQueue.main.async {
                    guard state.currentEpoch() == expectedEpoch else {
                        completion?(nil)
                        return
                    }
                    self.isSyncing = false
                    self.lastSyncError = "无法解析同步文件夹书签，请重新选择文件夹：\(error.localizedDescription)"
                    completion?(nil)
                }
                return
            }

            let accessed = resolvedURL.startAccessingSecurityScopedResource()
            defer {
                if accessed {
                    resolvedURL.stopAccessingSecurityScopedResource()
                }
            }

            guard state.currentEpoch() == expectedEpoch else {
                DispatchQueue.main.async { completion?(nil) }
                return
            }

            if isStale {
                do {
                    let refreshed = try resolvedURL.bookmarkData(
                        options: .minimalBookmark,
                        includingResourceValuesForKeys: nil,
                        relativeTo: nil
                    )
                    if state.currentEpoch() == expectedEpoch {
                        UserDefaults.standard.set(refreshed, forKey: Keys.folderBookmark)
                        CustomDiagnosticLogStore.shared.log(
                            level: .info,
                            module: .cloudSync,
                            event: "bookmark_refreshed",
                            message: "Refreshed stale security-scoped bookmark for cloud sync folder"
                        )
                    }
                } catch {
                    CustomDiagnosticLogStore.shared.log(
                        level: .warn,
                        module: .cloudSync,
                        event: "bookmark_refresh_failed",
                        message: "Failed to refresh stale cloud folder bookmark: \(error.localizedDescription)",
                        kv: ["error": error.localizedDescription]
                    )
                }
            }

            let scopeId = TripSyncOutboxStore.scopeId(for: resolvedURL)
            let applyOutcome = state.applyResolvedBookmarkScope(
                scopeId,
                expectedEpoch: expectedEpoch,
                persistScopeId: { persisted in
                    UserDefaults.standard.set(persisted, forKey: Keys.folderScopeId)
                }
            )
            let activeEpoch: UInt64
            switch applyOutcome {
            case .backfilled(let epoch, _), .unchanged(let epoch, _):
                activeEpoch = epoch
            case .updatedMismatch(_, let newEpoch, _):
                activeEpoch = newEpoch
            case .rejectedStale:
                DispatchQueue.main.async { completion?(nil) }
                return
            }

            let shouldAbort: @Sendable () -> Bool = {
                state.currentEpoch() != activeEpoch
            }

            var report = TripFolderSyncEngine.syncNow(
                localStore: TripRecorderStore.shared,
                folderURL: resolvedURL,
                outboxStore: outbox,
                syncScopeId: scopeId,
                shouldAbort: shouldAbort
            )

            // Immediately drain any external user mutations queued while `syncNow` was running.
            if !shouldAbort() {
                let hasPendingDel: Bool = {
                    if case .loaded(let set) = outbox.pendingDeletionsOutcome(scopeId: scopeId) {
                        return !set.isEmpty
                    }
                    return true // fail-closed: trigger drainOutbox to surface I/O error
                }()
                let hasPendingSave: Bool = {
                    if case .loaded(let set) = outbox.pendingSavesOutcome(scopeId: scopeId) {
                        return !set.isEmpty
                    }
                    return true
                }()
                if hasPendingDel || hasPendingSave {
                    let comp = TripFolderSyncEngine.drainOutbox(
                        localStore: TripRecorderStore.shared,
                        folderURL: resolvedURL,
                        outboxStore: outbox,
                        syncScopeId: scopeId,
                        shouldAbort: shouldAbort
                    )
                    report = TripFolderSyncReport(
                        pushedCount: report.pushedCount + comp.pushedCount,
                        pulledCount: report.pulledCount,
                        updatedLocalCount: report.updatedLocalCount,
                        updatedRemoteCount: report.updatedRemoteCount,
                        deletedLocalCount: report.deletedLocalCount,
                        deletedRemoteCount: report.deletedRemoteCount + comp.deletedRemoteCount,
                        skippedCount: report.skippedCount + comp.skippedCount,
                        failedCount: report.failedCount + comp.failedCount,
                        errors: report.errors + comp.errors,
                        syncedAt: max(report.syncedAt, comp.syncedAt)
                    )
                }
            }

            DispatchQueue.main.async {
                guard state.currentEpoch() == activeEpoch else {
                    completion?(nil)
                    return
                }
                self.isSyncing = false
                let syncedDate = Date(timeIntervalSince1970: report.syncedAt)
                self.lastSyncedAt = syncedDate
                self.lastSyncSummary = report.summaryText
                if !report.errors.isEmpty {
                    self.lastSyncError = report.errors.first
                } else {
                    self.lastSyncError = nil
                }
                CustomDiagnosticLogStore.shared.log(
                    level: report.errors.isEmpty ? .info : .warn,
                    module: .cloudSync,
                    event: "cloud_sync_completed",
                    message: "Cloud folder sync completed: \(report.summaryText)",
                    kv: [
                        "pushed": "\(report.pushedCount)",
                        "pulled": "\(report.pulledCount)",
                        "updated_local": "\(report.updatedLocalCount)",
                        "updated_remote": "\(report.updatedRemoteCount)",
                        "deleted_local": "\(report.deletedLocalCount)",
                        "deleted_remote": "\(report.deletedRemoteCount)",
                        "errors": "\(report.errors.count)"
                    ]
                )
                let ud = UserDefaults.standard
                ud.set(report.syncedAt, forKey: Keys.lastSyncedAt)
                ud.set(report.summaryText, forKey: Keys.lastSyncSummary)

                if report.pulledCount > 0 || report.updatedLocalCount > 0 || report.deletedLocalCount > 0 {
                    CustomFeatureStore.shared.reloadRecordedTrips()
                }
                completion?(report)
            }
        }
    }

    private func drainOutboxInBackground(expectedEpoch: UInt64? = nil) {
        if case .failure(let blockErr) = BackupRestoreSyncGate.shared.canRunCloudSync() {
            lastSyncError = blockErr.userFacingMessage
            return
        }
        let targetEpoch = expectedEpoch ?? bindingState.currentEpoch()
        guard isBound,
              bindingState.currentEpoch() == targetEpoch,
              let bookmarkData = UserDefaults.standard.data(forKey: Keys.folderBookmark) else {
            return
        }
        let outbox = self.outboxStore
        let state = self.bindingState
        syncQueue.async { [weak self] in
            guard let self, state.currentEpoch() == targetEpoch else { return }
            var isStale = false
            guard let resolvedURL = try? URL(
                resolvingBookmarkData: bookmarkData,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) else {
                return
            }
            let accessed = resolvedURL.startAccessingSecurityScopedResource()
            defer {
                if accessed {
                    resolvedURL.stopAccessingSecurityScopedResource()
                }
            }
            let scopeId = TripSyncOutboxStore.scopeId(for: resolvedURL)
            let applyOutcome = state.applyResolvedBookmarkScope(
                scopeId,
                expectedEpoch: targetEpoch,
                persistScopeId: { persisted in
                    UserDefaults.standard.set(persisted, forKey: Keys.folderScopeId)
                }
            )
            let activeEpoch: UInt64
            switch applyOutcome {
            case .backfilled(let epoch, _), .unchanged(let epoch, _):
                activeEpoch = epoch
            case .updatedMismatch(_, let newEpoch, _):
                activeEpoch = newEpoch
            case .rejectedStale:
                return
            }
            let report = TripFolderSyncEngine.drainOutbox(
                localStore: TripRecorderStore.shared,
                folderURL: resolvedURL,
                outboxStore: outbox,
                syncScopeId: scopeId,
                shouldAbort: { state.currentEpoch() != activeEpoch }
            )
            DispatchQueue.main.async {
                guard state.currentEpoch() == activeEpoch else { return }
                if !report.errors.isEmpty {
                    self.lastSyncError = report.errors.first
                } else if report.pushedCount > 0 || report.deletedRemoteCount > 0 {
                    self.lastSyncedAt = Date(timeIntervalSince1970: report.syncedAt)
                    self.lastSyncSummary = report.summaryText
                    self.lastSyncError = nil
                    UserDefaults.standard.set(report.syncedAt, forKey: Keys.lastSyncedAt)
                    UserDefaults.standard.set(report.summaryText, forKey: Keys.lastSyncSummary)
                }
            }
        }
    }

    /// Incrementally pushes a newly archived or note-updated trip to the bound sync folder in the background.
    func pushTripInBackground(_ trip: RecordedTrip) {
        let snap = bindingState.snapshot()
        switch snap.status {
        case .unbound:
            return
        case .boundPendingResolution:
            syncNow()
        case .bound(let scopeId):
            do {
                _ = try outboxStore.recordPendingSave(sessionId: trip.id, scopeId: scopeId)
                drainOutboxInBackground(expectedEpoch: snap.epoch)
            } catch {
                let err = TripPersistenceError.classify(error)
                lastSyncError = "记录云端待同步保存失败：\(err.userFacingMessage)"
            }
        }
    }

    /// Incrementally pushes a tombstone deletion to the bound sync folder in the background.
    func pushDeletionInBackground(sessionId: String) throws {
        let snap = bindingState.snapshot()
        switch snap.status {
        case .unbound:
            return
        case .boundPendingResolution:
            let err = TripPersistenceError.ioFailed(
                underlyingMessage: "同步文件夹尚未完成首次解析，请先完成同步初始化后再删除行程"
            )
            lastSyncError = err.userFacingMessage
            throw err
        case .bound(let scopeId):
            let recorded = try outboxStore.recordPendingDeletion(sessionId: sessionId, scopeId: scopeId)
            guard recorded else {
                let err = TripPersistenceError.ioFailed(
                    underlyingMessage: "当前行程存在活跃删除事务，已拒绝冲突的云端待删除记录"
                )
                lastSyncError = err.userFacingMessage
                throw err
            }
            drainOutboxInBackground(expectedEpoch: snap.epoch)
        }
    }
}

/// SwiftUI wrapper around `UIDocumentPickerViewController` for selecting an iCloud Drive or local sync folder.
struct TripFolderPickerSheet: UIViewControllerRepresentable {
    let onPicked: (URL) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPicked: onPicked)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPicked: (URL) -> Void

        init(onPicked: @escaping (URL) -> Void) {
            self.onPicked = onPicked
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let first = urls.first {
                onPicked(first)
            }
        }
    }
}
#endif

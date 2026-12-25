// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

/// Thread-safe tumbling-window counter for high-frequency rejection / corrupt-frame events.
///
/// Guarantees:
/// - Zero disk or formatting I/O during hot-path `record(...)` / `recordSample(...)` calls.
/// - Emits at most 1 aggregated structured log event per `windowSec` (default 30s or 60s),
///   and ONLY when `errorCount > 0` (zero log spam during healthy operation).
/// - Supports explicit `flush(...)` on disconnect / session end.
public final class CustomDiagnosticAggregator: @unchecked Sendable {
    public let module: CustomDiagModule
    public let eventName: String
    public let level: CustomDiagLevel
    public let windowSec: TimeInterval
    private weak var store: CustomDiagnosticLogStore?

    private let lock = NSLock()
    private var windowStartUptime: TimeInterval?
    private var totalSamples: Int = 0
    private var totalErrors: Int = 0
    private var categoryCounts: [String: Int] = [:]

    public init(
        module: CustomDiagModule,
        eventName: String,
        level: CustomDiagLevel = .warn,
        windowSec: TimeInterval = 30.0,
        store: CustomDiagnosticLogStore = .shared
    ) {
        self.module = module
        self.eventName = eventName
        self.level = level
        self.windowSec = max(1.0, windowSec)
        self.store = store
    }

    /// Records a normal (non-error) sample so the aggregated summary includes total sample denominator.
    /// If the window has elapsed and errors were accumulated, flushes 1 summary event.
    @discardableResult
    public func recordSample(atUptime uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        let pending = lock.withLock { () -> (total: Int, errors: Int, cats: [String: Int])? in
            if windowStartUptime == nil {
                windowStartUptime = uptime
            }
            totalSamples += 1
            return popSummaryIfWindowElapsedLocked(atUptime: uptime)
        }
        return emitIfNeeded(pending)
    }

    /// Records an error/rejection under `category` (also increments `totalSamples` when `countAsSample` is true).
    /// Returns `true` if a window summary was emitted.
    @discardableResult
    public func recordError(
        category: String,
        countAsSample: Bool = true,
        atUptime uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Bool {
        let pending = lock.withLock { () -> (total: Int, errors: Int, cats: [String: Int])? in
            if windowStartUptime == nil {
                windowStartUptime = uptime
            }
            if countAsSample {
                totalSamples += 1
            }
            totalErrors += 1
            categoryCounts[category, default: 0] += 1
            return popSummaryIfWindowElapsedLocked(atUptime: uptime)
        }
        return emitIfNeeded(pending)
    }

    /// Flushes the current window immediately (e.g., on BLE disconnect or session stop).
    /// Emits 1 summary log iff `totalErrors > 0`.
    @discardableResult
    public func flush(
        reason: String? = nil,
        atUptime uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Bool {
        let pending = lock.withLock { () -> (total: Int, errors: Int, cats: [String: Int])? in
            defer {
                windowStartUptime = uptime
                totalSamples = 0
                totalErrors = 0
                categoryCounts.removeAll(keepingCapacity: true)
            }
            guard totalErrors > 0 else { return nil }
            return (totalSamples, totalErrors, categoryCounts)
        }
        return emitIfNeeded(pending, flushReason: reason)
    }

    /// Resets all counters without emitting.
    public func reset() {
        lock.withLock {
            windowStartUptime = nil
            totalSamples = 0
            totalErrors = 0
            categoryCounts.removeAll(keepingCapacity: false)
        }
    }

    // MARK: - Private Helpers

    private func popSummaryIfWindowElapsedLocked(
        atUptime uptime: TimeInterval
    ) -> (total: Int, errors: Int, cats: [String: Int])? {
        guard let start = windowStartUptime, uptime - start >= windowSec else {
            return nil
        }
        let snapshotTotal = totalSamples
        let snapshotErrors = totalErrors
        let snapshotCats = categoryCounts
        windowStartUptime = uptime
        totalSamples = 0
        totalErrors = 0
        categoryCounts.removeAll(keepingCapacity: true)
        guard snapshotErrors > 0 else { return nil }
        return (snapshotTotal, snapshotErrors, snapshotCats)
    }

    private func emitIfNeeded(
        _ summary: (total: Int, errors: Int, cats: [String: Int])?,
        flushReason: String? = nil
    ) -> Bool {
        guard let summary, summary.errors > 0 else { return false }
        var kv: [String: String] = [
            "window_sec": "\(Int(windowSec.rounded()))",
            "total_samples": "\(summary.total)",
            "error_total": "\(summary.errors)",
        ]
        if let reason = flushReason, !reason.isEmpty {
            kv["flush_reason"] = reason
        }
        for (cat, count) in summary.cats {
            kv["cat_\(cat)"] = "\(count)"
        }
        let breakdown = summary.cats.keys.sorted().map { "\($0)=\(summary.cats[$0] ?? 0)" }.joined(separator: ",")
        let msg = "\(Int(windowSec.rounded()))s 窗口异常聚合 \(summary.errors)/\(summary.total) (\(breakdown))"
        store?.log(level: level, module: module, event: eventName, message: msg, kv: kv)
        return true
    }
}

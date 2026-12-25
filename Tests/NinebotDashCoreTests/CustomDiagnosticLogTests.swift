// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import XCTest
import zlib
@testable import NinebotDashCore

final class CustomDiagnosticLogTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CustomDiagTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let dir = tempDir {
            try? FileManager.default.removeItem(at: dir)
        }
        try super.tearDownWithError()
    }

    // MARK: - 1. Rotating Disk Ring (5 x 512KB Cap)

    func testConstantsMatchCrossPlatformSpec() {
        XCTAssertEqual(CustomDiagnosticConstants.schemaVersion, 1)
        XCTAssertEqual(CustomDiagnosticConstants.memoryRingCapacity, 500)
        XCTAssertEqual(CustomDiagnosticConstants.asyncQueueCapacity, 256)
        XCTAssertEqual(CustomDiagnosticConstants.batchFlushCount, 32)
        XCTAssertEqual(CustomDiagnosticConstants.segmentMaxBytes, 512 * 1024)
        XCTAssertEqual(CustomDiagnosticConstants.segmentCount, 5)
        XCTAssertEqual(CustomDiagnosticConstants.debugTTLSeconds, 86_400)
    }

    func testRotatingFiveSegmentsNeverExceedsTotalCap() throws {
        let segMax = 2048 // 2 KB per segment -> 5 * 2 KB = 10 KB cap
        let store = CustomDiagnosticLogStore(
            directoryURL: tempDir,
            userDefaults: nil,
            segmentMaxBytes: segMax,
            maxSegmentCount: 5,
            batchFlushCount: 8,
            bootId: "a1b2c3d4"
        )

        let payload = String(repeating: "x", count: 160)
        for i in 1...180 {
            store.info(.rideHub, "stress_evt", "idx=\(i) \(payload)")
        }
        XCTAssertTrue(store.flushSync(timeoutMs: 2000))

        let fm = FileManager.default
        let files = try fm.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: [.fileSizeKey])
            .filter { $0.pathExtension == "jsonl" }
        XCTAssertLessThanOrEqual(files.count, 5, "Must never keep more than 5 segments")

        let totalBytes = store.diskUsageBytes()
        XCTAssertGreaterThan(totalBytes, 0)
        XCTAssertLessThanOrEqual(totalBytes, Int64(segMax * 5), "Total disk usage must not exceed 5 x segmentMaxBytes")

        // Verify directory has isExcludedFromBackup = true
        let vals = try tempDir.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(vals.isExcludedFromBackup, true)

        // Verify chronological ordering of collected JSONL lines
        let lines = store.collectAllJSONLines(redacted: false)
        XCTAssertFalse(lines.isEmpty)
        var prevSeq: Int64 = 0
        for line in lines {
            let data = try XCTUnwrap(line.data(using: .utf8))
            let ev = try JSONDecoder().decode(CustomDiagEvent.self, from: data)
            XCTAssertGreaterThan(ev.seq, prevSeq)
            XCTAssertEqual(ev.boot, "a1b2c3d4")
            XCTAssertEqual(ev.v, 1)
            prevSeq = ev.seq
        }
    }

    // MARK: - 2. Bounded Queue Drops DEBUG Without Blocking

    func testBoundedQueueDropsDebugWithoutBlocking() {
        let store = CustomDiagnosticLogStore(
            directoryURL: tempDir,
            userDefaults: nil,
            pendingQueueCapacity: 16,
            batchFlushCount: 1000, // prevent batch trigger before overflow
            batchFlushIntervalSec: 60.0,
            bootId: "deadbeef"
        )
        store.setMinLevel(.debug)
        // Flood with 200 DEBUG events faster than delayed flush
        for i in 0..<200 {
            store.debug(.sched, "tick_debug", "n=\(i)")
        }
        XCTAssertGreaterThan(store.droppedDebugCount, 0, "Overflowing bounded queue must drop DEBUG events")
        XCTAssertTrue(store.flushSync(timeoutMs: 2000))
    }

    // MARK: - 3. 24-Hour DEBUG TTL Auto-Revert

    func testDebugTTLAutoRevertsToInfoAfter24Hours() {
        var fakeNow = Date(timeIntervalSince1970: 1_766_600_000)
        let suiteName = "CustomDiagTTLTest-\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suiteName)!
        defer { ud.removePersistentDomain(forName: suiteName) }

        let store = CustomDiagnosticLogStore(
            directoryURL: tempDir,
            userDefaults: ud,
            debugTTLSeconds: 86_400,
            bootId: "12345678",
            nowProvider: { fakeNow }
        )

        XCTAssertEqual(store.minLevel, .info)
        store.setMinLevel(.debug)
        XCTAssertEqual(store.minLevel, .debug)
        XCTAssertNotNil(store.debugEnabledAtEpochSec)

        // Advance 23h 59m -> still DEBUG
        fakeNow = fakeNow.addingTimeInterval(86_340)
        XCTAssertFalse(store.checkAndExpireDebugTTLIfNeeded())
        XCTAssertEqual(store.minLevel, .debug)

        // Advance past 24h -> auto-reverts to INFO and writes debug_ttl_expired
        fakeNow = fakeNow.addingTimeInterval(120)
        XCTAssertTrue(store.checkAndExpireDebugTTLIfNeeded())
        XCTAssertEqual(store.minLevel, .info)
        XCTAssertNil(store.debugEnabledAtEpochSec)

        let events = store.recentEvents(module: .sched, redacted: false)
        XCTAssertTrue(events.contains(where: { $0.evt == "debug_ttl_expired" }))

        // Cold-start persistence check: re-enable DEBUG, advance 25h, instantiate new store
        store.setMinLevel(.debug)
        fakeNow = fakeNow.addingTimeInterval(90_000)
        let coldStore = CustomDiagnosticLogStore(
            directoryURL: tempDir,
            userDefaults: ud,
            debugTTLSeconds: 86_400,
            bootId: "87654321",
            nowProvider: { fakeNow }
        )
        XCTAssertEqual(coldStore.minLevel, .info)
        XCTAssertTrue(coldStore.recentEvents(module: .sched, redacted: false).contains(where: { $0.evt == "debug_ttl_expired" }))
    }

    // MARK: - 4. Double-Layer Privacy Sanitization Golden Vectors

    func testDoubleSanitizationGoldenVectors() {
        let raw = """
        path=/Users/alice/Documents/Trips/2026.gpx \
        ios=/var/mobile/Containers/Data/Application/12345678-1234-1234-1234-1234567890AB/Library/App \
        icloud=/var/mobile/Library/Mobile Documents/iCloud~com~ninebot/Trips/ride.json \
        bookmark=file:///Users/alice/iCloud/Trips \
        mac=AA:BB:CC:DD:EE:FF api_key=sk_live_9876543210abcdef \
        lat=31.230416,121.473701 SN=N2GXA2412C0001
        """
        let sanitized = CustomDiagnosticSanitizer.redact(raw)

        XCTAssertFalse(sanitized.contains("alice"), "macOS username must be redacted")
        XCTAssertFalse(sanitized.contains("12345678-1234-1234-1234-1234567890AB"), "Container UUID must be redacted")
        XCTAssertFalse(sanitized.contains("iCloud~com~ninebot"), "iCloud Mobile Documents segment must be redacted")
        XCTAssertFalse(sanitized.contains("sk_live_9876543210abcdef"), "API key must be redacted")
        XCTAssertFalse(sanitized.contains("AA:BB:CC:DD:EE:FF"), "MAC must be redacted")
        XCTAssertFalse(sanitized.contains("31.230416"), "GPS latitude must be redacted")
        XCTAssertFalse(sanitized.contains("N2GXA2412C0001"), "Vehicle SN must be redacted")
        XCTAssertTrue(sanitized.contains("/Users/<redacted>"))
        XCTAssertTrue(sanitized.contains("Mobile Documents/<redacted>"))

        // Battery target hardware UUID fingerprinting -> irreversible dev#<6hex>
        let uuid = "12345678-1234-1234-1234-1234567890AB"
        let fp1 = CustomDiagnosticSanitizer.fingerprintDeviceID(uuid)
        let fp2 = CustomDiagnosticSanitizer.fingerprintDeviceID(uuid.lowercased())
        XCTAssertEqual(fp1, fp2, "Fingerprint must be deterministic and case-insensitive")
        XCTAssertTrue(fp1.hasPrefix("dev#"))
        XCTAssertEqual(fp1.count, 10) // "dev#" + 6 hex chars
        XCTAssertFalse(fp1.contains("123456"))

        let targetFp = CustomDiagnosticSanitizer.fingerprintTarget(.onlineBMS(uuid))
        XCTAssertEqual(targetFp, "online_bms:\(fp1)")
        XCTAssertEqual(CustomDiagnosticSanitizer.fingerprintTarget(.globalDefault), "global_default")
    }

    // MARK: - 5. 30s Aggregator (Zero Spam on 0 Errors / 1 Summary on >0 Errors)

    func testAggregatorZeroErrorsNoSpamAndSummaryOnErrors() {
        let store = CustomDiagnosticLogStore(directoryURL: tempDir, userDefaults: nil, bootId: "11112222")
        let agg = CustomDiagnosticAggregator(
            module: .yybms,
            eventName: "yybms_frame_errors",
            level: .warn,
            windowSec: 30.0,
            store: store
        )

        // Healthy 60s period -> 0 logs emitted
        for t in stride(from: 0.0, through: 65.0, by: 5.0) {
            XCTAssertFalse(agg.recordSample(atUptime: t))
        }
        XCTAssertEqual(store.recentEvents(module: .yybms).count, 0)

        // Inject errors within a 30s window
        XCTAssertFalse(agg.recordError(category: "crc16_mismatch", atUptime: 70.0))
        XCTAssertFalse(agg.recordError(category: "crc16_mismatch", atUptime: 75.0))
        XCTAssertFalse(agg.recordError(category: "out_of_bounds", atUptime: 80.0))
        XCTAssertEqual(store.recentEvents(module: .yybms).count, 0)

        // Window expires at >= 100.0 -> emits exactly 1 summary
        XCTAssertTrue(agg.recordSample(atUptime: 101.0))
        let events = store.recentEvents(module: .yybms, redacted: false)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].evt, "yybms_frame_errors")
        XCTAssertEqual(events[0].kv?["error_total"], "3")
        XCTAssertEqual(events[0].kv?["cat_crc16_mismatch"], "2")
        XCTAssertEqual(events[0].kv?["cat_out_of_bounds"], "1")

        // Disconnect flush with 1 error -> emits 1 more summary
        XCTAssertFalse(agg.recordError(category: "crc16_mismatch", atUptime: 105.0))
        XCTAssertTrue(agg.flush(reason: "ble_disconnect", atUptime: 106.0))
        XCTAssertEqual(store.recentEvents(module: .yybms, redacted: false).count, 2)
    }

    // MARK: - 6. ZIP Bundle Three-Piece Verification & Readable Text

    func testZipBundleContainsThreeValidEntriesAndReadableText() throws {
        let store = CustomDiagnosticLogStore(directoryURL: tempDir, userDefaults: nil, bootId: "cafe0001")
        store.info(.rideHub, "session_started", "骑行会话启动 trigger=powered_on", sessionId: "sess-001", kv: ["trigger": "powered_on"])
        store.warn(.tripIO, "corrupt_tail_truncated", "截断损坏尾行 /Users/secretuser/trip.jsonl", kv: ["lines": "2"])
        XCTAssertTrue(store.flushSync(timeoutMs: 2000))

        let upstream = DiagnosticLogStore()
        upstream.append("BLE connected SN=N2GXA2412C0001", category: "BLE")

        let ctx = CustomDiagnosticManifestContext(
            appVersion: "1.7.2-custom.4",
            buildNumber: "42",
            deviceModel: "iPhone16,2",
            activeDraftCount: 1,
            pendingRetryCount: 2,
            tombstoneCount: 3,
            featureFlags: ["autoStop": "true", "cloudPath": "/Users/secretuser/iCloud"]
        )

        let zipURL = try CustomDiagnosticBundleExporter.exportZipBundle(
            store: store,
            context: ctx,
            upstreamLogStore: upstream,
            upstreamMetadata: [("App", "NinebotDash")],
            redacted: true
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: zipURL.path))
        let zipData = try Data(contentsOf: zipURL)
        let entries = try parseZipEntries(zipData)

        XCTAssertEqual(Set(entries.keys), Set(["manifest.json", "custom-diag.jsonl", "upstream-recent.txt"]))

        let manifestJSON = try JSONSerialization.jsonObject(with: try XCTUnwrap(entries["manifest.json"])) as? [String: Any]
        XCTAssertEqual(manifestJSON?["appVersion"] as? String, "1.7.2-custom.4")
        XCTAssertEqual(manifestJSON?["redacted"] as? Bool, true)
        let tdc = manifestJSON?["tripDraftCoordinator"] as? [String: Int]
        XCTAssertEqual(tdc?["activeDraftCount"], 1)
        XCTAssertEqual(tdc?["pendingRetryCount"], 2)
        XCTAssertEqual(tdc?["tombstoneCount"], 3)

        let jsonlText = String(data: try XCTUnwrap(entries["custom-diag.jsonl"]), encoding: .utf8) ?? ""
        XCTAssertTrue(jsonlText.contains("\"evt\":\"session_started\""))
        XCTAssertFalse(jsonlText.contains("secretuser"), "Exported JSONL must redact username")

        let upstreamText = String(data: try XCTUnwrap(entries["upstream-recent.txt"]), encoding: .utf8) ?? ""
        XCTAssertTrue(upstreamText.contains("NinebotDash 诊断日志"))
        XCTAssertFalse(upstreamText.contains("N2GXA2412C0001"))

        // Readable text export
        let txtURL = try CustomDiagnosticBundleExporter.exportReadableTextFile(
            store: store,
            context: ctx,
            redacted: true
        )
        let txtContent = try String(contentsOf: txtURL, encoding: .utf8)
        XCTAssertTrue(txtContent.contains("NinebotDash 定制模块诊断日志"))
        XCTAssertTrue(txtContent.contains("[RIDE_HUB] session_started"))
        XCTAssertFalse(txtContent.contains("secretuser"))
    }

    // MARK: - 7. Concurrent Write Stress Test

    func testConcurrentWritesThreadSafety() {
        let store = CustomDiagnosticLogStore(
            directoryURL: tempDir,
            userDefaults: nil,
            memoryRingCapacity: 500,
            pendingQueueCapacity: 512,
            bootId: "77778888"
        )
        let group = DispatchGroup()
        let queues = (0..<6).map { DispatchQueue(label: "diag.stress.\($0)", attributes: .concurrent) }

        for qIdx in 0..<6 {
            group.enter()
            queues[qIdx].async {
                for i in 0..<60 {
                    store.info(.sched, "concurrent_evt", "q=\(qIdx) i=\(i)", kv: ["q": "\(qIdx)"])
                }
                group.leave()
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 10.0), .success)
        XCTAssertTrue(store.flushSync(timeoutMs: 3000))

        let events = store.recentEvents(limit: 500, redacted: false)
        XCTAssertEqual(events.count, 360)
        let seqs = Set(events.map(\.seq))
        XCTAssertEqual(seqs.count, 360, "All sequence numbers must be unique under concurrency")
    }

    // MARK: - 8. QA P0/P1 Regression Tests (Deadlock, Residual Rotation, Key-Aware Redaction)

    func testActiveSessionIdPushAndExternalProviderNeverDeadlockUnderBusinessLock() {
        let store = CustomDiagnosticLogStore(
            directoryURL: tempDir,
            userDefaults: nil,
            bootId: "dead10c0"
        )
        let businessLock = NSLock()
        var currentSid: String? = "sess-qa-01"

        // Push-based activeSessionId (used in production)
        store.setActiveSessionId(currentSid)
        let pushedEv = store.log(level: .info, module: .rideHub, event: "push_sid", message: "ok", sessionId: nil)
        XCTAssertEqual(pushedEv?.sid, "sess-qa-01")

        // Even with an external provider that acquires businessLock, stateLock must remain a leaf lock
        // so concurrent callers holding businessLock + calling log() never AB-BA deadlock.
        store.setCurrentSessionIdProvider {
            businessLock.withLock { currentSid }
        }

        let group = DispatchGroup()
        let q1 = DispatchQueue(label: "qa.deadlock.q1")
        let q2 = DispatchQueue(label: "qa.deadlock.q2")

        group.enter()
        q1.async {
            for i in 0..<80 {
                businessLock.lock()
                currentSid = "sess-\(i)"
                store.setActiveSessionId(currentSid)
                // Pass explicit sid (as Hub does inside lock) so provider isn't re-entered on same thread
                store.log(level: .info, module: .rideHub, event: "locked_emit", message: "i=\(i)", sessionId: currentSid)
                businessLock.unlock()
            }
            group.leave()
        }

        group.enter()
        q2.async {
            for i in 0..<80 {
                // Calls external provider outside stateLock, then acquires stateLock
                store.log(level: .info, module: .sched, event: "provider_emit", message: "i=\(i)", sessionId: nil)
            }
            group.leave()
        }

        XCTAssertEqual(group.wait(timeout: .now() + 5.0), .success, "Must never AB-BA deadlock")
        XCTAssertTrue(store.flushSync(timeoutMs: 2000))
    }

    func testDiskRotationSucceedsWithResidualDestinationSegment() throws {
        // Pre-create a stale diag-1.jsonl to simulate an abnormal residual segment
        let staleSegment = tempDir.appendingPathComponent("diag-1.jsonl")
        try Data("{\"stale\":true}\n".utf8).write(to: staleSegment)

        let store = CustomDiagnosticLogStore(
            directoryURL: tempDir,
            userDefaults: nil,
            segmentMaxBytes: 1024,
            maxSegmentCount: 3,
            batchFlushCount: 4,
            bootId: "r0ta7e01"
        )
        let pad = String(repeating: "x", count: 160)
        for i in 0..<40 {
            store.info(.tripIO, "rot_evt_\(i)", pad)
        }
        XCTAssertTrue(store.flushSync(timeoutMs: 3000))

        // Must have rotated past diag-current without exceeding maxSegmentCount * segmentMaxBytes (+ small tolerance)
        let usage = store.diskUsageBytes()
        XCTAssertGreaterThan(usage, 0)
        XCTAssertLessThanOrEqual(usage, Int64(3 * 1024 + 512))
        let currentSize = (try? FileManager.default.attributesOfItem(
            atPath: tempDir.appendingPathComponent(CustomDiagnosticConstants.currentSegmentFilename).path
        )[.size] as? NSNumber)?.int64Value ?? 0
        XCTAssertLessThanOrEqual(currentSize, 1024 + 256, "diag-current.jsonl must not grow unbounded on residual diag-1")
    }

    func testKeyAwareRedactionAcrossEventJSONLManifestAndUpstreamExport() throws {
        let store = CustomDiagnosticLogStore(directoryURL: tempDir, userDefaults: nil, bootId: "reda0001")
        store.info(
            .cloudSync,
            "sensitive_kv_test",
            "sync state",
            kv: [
                "bookmark": "opaque-bookmark-token-123",
                "folder_path": "MyPrivateTripFolder",
                "saf_uri": "content://com.android.externalstorage.documents/tree/primary%3ATrips",
                "sn": "N2GXA2412C9999",
                "lat": "31.230416",
                "api_key": "amap_secret_987654",
                "safe_count": "42",
            ]
        )
        XCTAssertTrue(store.flushSync(timeoutMs: 3000))

        // 1. In-memory redacted event
        let ev = try XCTUnwrap(store.recentEvents(limit: 10, redacted: true).last)
        XCTAssertEqual(ev.kv?["bookmark"], "<redacted_path>")
        XCTAssertEqual(ev.kv?["folder_path"], "<redacted_path>")
        XCTAssertEqual(ev.kv?["saf_uri"], "<redacted_path>")
        XCTAssertEqual(ev.kv?["sn"], "<redacted>")
        XCTAssertEqual(ev.kv?["lat"], "<redacted>")
        XCTAssertEqual(ev.kv?["api_key"], "<redacted>")
        XCTAssertEqual(ev.kv?["safe_count"], "42")

        // 2. Disk JSONL collection
        let jsonLines = store.collectAllJSONLines(redacted: true)
        let joined = jsonLines.joined(separator: "\n")
        XCTAssertFalse(joined.contains("opaque-bookmark-token-123"))
        XCTAssertFalse(joined.contains("MyPrivateTripFolder"))
        XCTAssertFalse(joined.contains("N2GXA2412C9999"))
        XCTAssertFalse(joined.contains("31.230416"))
        XCTAssertFalse(joined.contains("amap_secret_987654"))
        XCTAssertTrue(joined.contains("\"safe_count\":\"42\""))

        // 3. ZIP bundle: manifest featureFlags + upstream-recent.txt second-layer path/SAF redaction
        let upstream = DiagnosticLogStore()
        upstream.append("Backup path /Users/alice/Library/Containers/app and content://com.example/tree/123", category: "IO")
        let ctx = CustomDiagnosticManifestContext(
            appVersion: "1.7.2",
            buildNumber: "42",
            featureFlags: [
                "api_key": "flag_secret_key",
                "folder_path": "MyCloudFolder",
                "normal_flag": "enabled",
            ]
        )
        let zipURL = try CustomDiagnosticBundleExporter.exportZipBundle(
            store: store,
            context: ctx,
            upstreamLogStore: upstream,
            redacted: true
        )
        let entries = try parseZipEntries(try Data(contentsOf: zipURL))
        let manifestStr = String(data: try XCTUnwrap(entries["manifest.json"]), encoding: .utf8) ?? ""
        XCTAssertFalse(manifestStr.contains("flag_secret_key"))
        XCTAssertFalse(manifestStr.contains("MyCloudFolder"))
        XCTAssertTrue(manifestStr.contains("enabled"))

        let upstreamStr = String(data: try XCTUnwrap(entries["upstream-recent.txt"]), encoding: .utf8) ?? ""
        XCTAssertFalse(upstreamStr.contains("alice"))
        XCTAssertFalse(upstreamStr.contains("com.example/tree/123"))
        XCTAssertTrue(upstreamStr.contains("/Users/<redacted>"))
        XCTAssertTrue(upstreamStr.contains("content://<redacted_uri>"))
    }

    // MARK: - Minimal ZIP Reader for Test Verification

    private func parseZipEntries(_ data: Data) throws -> [String: Data] {
        var result: [String: Data] = [:]
        var offset = 0
        let bytes = [UInt8](data)

        while offset + 30 <= bytes.count {
            let sig = readUInt32LE(bytes, offset)
            guard sig == 0x04034b50 else { break }
            let method = readUInt16LE(bytes, offset + 8)
            let compSize = Int(readUInt32LE(bytes, offset + 18))
            let uncompSize = Int(readUInt32LE(bytes, offset + 22))
            let nameLen = Int(readUInt16LE(bytes, offset + 26))
            let extraLen = Int(readUInt16LE(bytes, offset + 28))
            let nameStart = offset + 30
            let payloadStart = nameStart + nameLen + extraLen
            let payloadEnd = payloadStart + compSize
            guard payloadEnd <= bytes.count else { break }

            let name = String(bytes: bytes[nameStart..<(nameStart + nameLen)], encoding: .utf8) ?? ""
            let payload = Data(bytes[payloadStart..<payloadEnd])
            if method == 0 {
                result[name] = payload
            } else if method == 8 {
                result[name] = try rawInflate(payload, expectedSize: uncompSize)
            }
            offset = payloadEnd
        }
        return result
    }

    private func rawInflate(_ data: Data, expectedSize: Int) throws -> Data {
        var stream = z_stream()
        let status = inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        XCTAssertEqual(status, Z_OK)
        defer { inflateEnd(&stream) }

        var out = Data(count: max(expectedSize, 64))
        var outCount = 0
        let ret: Int32 = data.withUnsafeBytes { srcBuf in
            out.withUnsafeMutableBytes { dstBuf in
                stream.next_in = UnsafeMutablePointer(mutating: srcBuf.bindMemory(to: Bytef.self).baseAddress)
                stream.avail_in = uInt(data.count)
                stream.next_out = dstBuf.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(dstBuf.count)
                let r = inflate(&stream, Z_FINISH)
                outCount = Int(stream.total_out)
                return r
            }
        }
        XCTAssertEqual(ret, Z_STREAM_END)
        return out.prefix(outCount)
    }

    private func readUInt16LE(_ b: [UInt8], _ o: Int) -> UInt16 {
        UInt16(b[o]) | (UInt16(b[o + 1]) << 8)
    }

    private func readUInt32LE(_ b: [UInt8], _ o: Int) -> UInt32 {
        UInt32(b[o]) | (UInt32(b[o + 1]) << 8) | (UInt32(b[o + 2]) << 16) | (UInt32(b[o + 3]) << 24)
    }
}

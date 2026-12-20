// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import XCTest
@testable import NinebotDashCore

final class RideV3FullAnalyticsTests: XCTestCase {

    private func makeTrip(
        id: String,
        startedAt: TimeInterval,
        durationSec: TimeInterval = 300,
        distanceKm: Double = 3.0,
        consumedWh: Double = 90.0,
        regenWh: Double = 10.0,
        maxSpeedKmh: Double = 45.0,
        points: [TripTrackPoint]
    ) -> RecordedTrip {
        let summary = CustomTripArchiveSummary(
            id: id,
            startedAt: startedAt,
            endedAt: startedAt + durationSec,
            distanceKm: distanceKm,
            durationSec: durationSec,
            maxSpeedKmh: maxSpeedKmh,
            avgSpeedKmh: durationSec > 0 ? distanceKm / (durationSec / 3600.0) : 0,
            peakPowerWatts: 1800,
            peakRegenWatts: 400,
            consumedWh: consumedWh,
            regenWh: regenWh,
            avgWhPerKm: distanceKm >= 0.1 ? (consumedWh - regenWh) / distanceKm : nil,
            maxCellDeltaMv: 35,
            maxCellTempC: 36,
            maxMosTempC: 42,
            archiveReason: "manual",
            startSocPercent: 80,
            endSocPercent: 72
        )
        return RecordedTrip(summary: summary, trackPoints: points)
    }

    func testHistoryStatsPeriodSummaryAndCommonRouteMatching() {
        let baseTs: TimeInterval = 1_760_000_000
        let routeA: [TripTrackPoint] = (0..<12).map { i in
            TripTrackPoint(
                timestamp: baseTs + Double(i) * 10.0,
                latitude: 31.2300 + Double(i) * 0.001,
                longitude: 121.4700 + Double(i) * 0.001,
                altitudeMeters: 10.0,
                speedKmh: 36.0,
                powerWatts: 900.0
            )
        }
        let routeAReverse: [TripTrackPoint] = (0..<12).map { i in
            let rev = 11 - i
            return TripTrackPoint(
                timestamp: baseTs + 86400.0 + Double(i) * 10.0,
                latitude: 31.2300 + Double(rev) * 0.001,
                longitude: 121.4700 + Double(rev) * 0.001,
                altitudeMeters: 10.0,
                speedKmh: 32.0,
                powerWatts: 820.0
            )
        }

        let t1 = makeTrip(id: "t1", startedAt: baseTs, durationSec: 120, distanceKm: 1.5, consumedWh: 45, regenWh: 5, points: routeA)
        let t2 = makeTrip(id: "t2", startedAt: baseTs + 86400.0, durationSec: 130, distanceKm: 1.5, consumedWh: 42, regenWh: 6, points: routeAReverse)

        let report = RideHistoryAnalyzer.analyze(trips: [t1, t2], period: .all)
        XCTAssertEqual(report.current.tripCount, 2)
        XCTAssertEqual(report.current.totalDistanceKm, 3.0, accuracy: 1e-6)
        XCTAssertEqual(report.current.avgWhPerKm ?? 0, 76.0 / 3.0, accuracy: 1e-4)
        XCTAssertFalse(report.personalRecords.isEmpty)

        let clusters = RideHistoryAnalyzer.matchCommonRoutes(trips: [t1, t2])
        XCTAssertEqual(clusters.count, 1)
        XCTAssertEqual(clusters[0].rideCount, 2)
        XCTAssertTrue(clusters[0].entries.contains { $0.direction == .reverse })
    }

    func testProAnalyzerAccelerationAndInternalResistance() {
        let base: TimeInterval = 1_760_100_000
        let speeds: [Double] = [0, 8, 18, 28, 36, 44, 52, 55, 50, 30, 10, 0]
        let currents: [Double] = [0, -20, -45, -50, -35, -25, -48, -20, 15, 20, 5, 0]
        let voltages: [Double] = [72.0, 71.0, 69.75, 69.5, 70.25, 70.75, 69.6, 71.0, 72.75, 73.0, 72.25, 72.0]

        let pts: [TripTrackPoint] = speeds.indices.map { i in
            TripTrackPoint(
                timestamp: base + Double(i),
                latitude: 31.23 + Double(i) * 0.0001,
                longitude: 121.47,
                altitudeMeters: 10.0,
                speedKmh: speeds[i],
                powerWatts: -currents[i] * voltages[i],
                cellDeltaMv: 25,
                voltageV: voltages[i],
                currentA: currents[i]
            )
        }
        let trip = makeTrip(id: "pro1", startedAt: base, durationSec: 11, distanceKm: 0.12, points: pts)
        let pro = RideProAnalyzer.analyze(trip: trip, nominalPackWh: 2000)

        let split030 = pro.accelerationSplits.first { $0.id == "0-30" }
        XCTAssertNotNil(split030?.bestTimeSec)
        XCTAssertGreaterThan(split030?.bestTimeSec ?? 0, 1.5)
        XCTAssertLessThan(split030?.bestTimeSec ?? 99, 4.5)

        XCTAssertNotNil(pro.internalResistance.estimatedResistanceMilliOhm)
        XCTAssertEqual(pro.internalResistance.estimatedResistanceMilliOhm ?? 0, 50.0, accuracy: 2.0)
        XCTAssertFalse(pro.harshEvents.isEmpty)
    }

    func testPlaybackEngineReadOnlyAndGapSnap() {
        let base: TimeInterval = 1_760_200_000
        let pts = [
            TripTrackPoint(timestamp: base, latitude: 31.230, longitude: 121.470, altitudeMeters: 10, speedKmh: 20, powerWatts: 500, voltageV: 72, currentA: -7, socPercent: 80),
            TripTrackPoint(timestamp: base + 2, latitude: 31.232, longitude: 121.472, altitudeMeters: 10, speedKmh: 40, powerWatts: 1000, voltageV: 70, currentA: -14, socPercent: 79),
            TripTrackPoint(timestamp: base + 22, latitude: 31.240, longitude: 121.480, altitudeMeters: 10, speedKmh: 10, powerWatts: 200, voltageV: 71, currentA: -3, socPercent: 78)
        ]
        let trip = makeTrip(id: "pb1", startedAt: base, durationSec: 22, distanceKm: 0.3, points: pts)
        let engine = RidePlaybackEngine(trip: trip)
        XCTAssertTrue(engine.isPlayable)

        let mid = engine.frame(atElapsed: 1.0)
        XCTAssertEqual(mid.speedKmh, 30.0, accuracy: 1e-6)
        let snap = engine.makeTelemetrySnapshot(for: mid)
        XCTAssertTrue(snap.isSimulated)
        XCTAssertFalse(snap.bleConnected)
        XCTAssertFalse(snap.dashboardConnected)

        let inGap = engine.frame(atElapsed: 10.0)
        XCTAssertTrue(inGap.isTelemetryGap)
        XCTAssertEqual(inGap.gapDurationSec ?? 0, 20.0, accuracy: 1e-6)
        XCTAssertEqual(inGap.speedKmh, 0.0, accuracy: 1e-6)
        XCTAssertNil(inGap.powerWatts)
        XCTAssertFalse(inGap.hasValidCoordinate)
        XCTAssertNotNil(inGap.lastKnownLatitude)
        XCTAssertNotNil(inGap.lastKnownLongitude)
        let gapSnap = engine.makeTelemetrySnapshot(for: inGap)
        XCTAssertEqual(gapSnap.speedKmh, 0.0, accuracy: 1e-6)
        XCTAssertNil(gapSnap.vehiclePowerWatts)
        XCTAssertFalse(gapSnap.hasGPSFix)
    }

    func testDataQualityTimelineAndMaintenance() {
        let base: TimeInterval = 1_760_300_000
        let pts: [TripTrackPoint] = (0..<20).map { i in
            let spd: Double = i < 8 ? 0.5 : 30.0
            let pw: Double = i < 8 ? 0.0 : 800.0
            let cur: Double = i < 8 ? 0.0 : -11.2
            return TripTrackPoint(
                timestamp: base + Double(i),
                latitude: 31.23 + Double(i) * 0.0001,
                longitude: 121.47,
                altitudeMeters: 10.0,
                speedKmh: spd,
                powerWatts: pw,
                cellDeltaMv: 18,
                voltageV: 71.0,
                currentA: cur
            )
        }
        let trip = makeTrip(id: "dq1", startedAt: base, durationSec: 19, distanceKm: 0.15, points: pts)
        let dq = RideDataQualityAnalyzer.analyze(trip: trip)
        XCTAssertEqual(dq.grade, .a)
        XCTAssertEqual(dq.telemetryGapCount, 0)

        let beh = RideBehaviorAnalyzer.analyze(trip: trip)
        let pwr = RidePowerEnergyAnalyzer.analyze(trip: trip)
        let bat = RideBatteryAnalyzer.analyze(trip: trip)
        let pro = RideProAnalyzer.analyze(trip: trip)
        let timeline = RideEventTimelineBuilder.build(trip: trip, behavior: beh, power: pwr, battery: bat, pro: pro)
        XCTAssertTrue(timeline.contains { $0.category == .start })
        XCTAssertTrue(timeline.contains { $0.category == .end })
        XCTAssertTrue(timeline.contains { $0.category == .stop })

        let maint = RideMaintenanceReminder(title: "轮胎检查", intervalKm: 500, lastServiceOdometerKm: 100)
        XCTAssertEqual(maint.remainingKm(currentCumulativeKm: 350), 250, accuracy: 1e-6)
        XCTAssertEqual(maint.progressRatio(currentCumulativeKm: 350), 0.5, accuracy: 1e-6)
    }

    // MARK: - QA Regression Tests (V3-01 .. V3-05)

    func testV3_01_EmptyAndSinglePointTrackNoCrash() {
        let base: TimeInterval = 1_760_400_000
        let emptyTrip = makeTrip(id: "empty1", startedAt: base, durationSec: 60, distanceKm: 0.5, points: [])
        let singlePointTrip = makeTrip(
            id: "single1",
            startedAt: base + 100,
            durationSec: 60,
            distanceKm: 0.5,
            points: [
                TripTrackPoint(timestamp: base + 100, latitude: 31.23, longitude: 121.47, altitudeMeters: 10, speedKmh: 20, powerWatts: 500)
            ]
        )

        let proEmpty = RideProAnalyzer.analyze(trip: emptyTrip, nominalPackWh: 2000)
        XCTAssertTrue(proEmpty.powerSpeedCurve.isEmpty)
        XCTAssertNil(proEmpty.cruiseRange.stableCruiseWhPerKm)
        XCTAssertNil(proEmpty.internalResistance.estimatedResistanceMilliOhm)

        let proSingle = RideProAnalyzer.analyze(trip: singlePointTrip, nominalPackWh: 2000)
        XCTAssertTrue(proSingle.powerSpeedCurve.isEmpty)
        XCTAssertNil(proSingle.cruiseRange.stableCruiseWhPerKm)
        XCTAssertNil(proSingle.internalResistance.estimatedResistanceMilliOhm)

        let health = RideProAnalyzer.analyzeBatteryLongTermHealth(trips: [emptyTrip, singlePointTrip], nominalPackWh: 2000)
        XCTAssertEqual(health.tripCount, 2)
    }

    func testV3_02_ShortTripPrivacyMaskReturnsEmpty() {
        let base: TimeInterval = 1_760_410_000
        // ~200m route (3 points spaced ~100m apart along latitude)
        let shortPts: [TripTrackPoint] = [
            TripTrackPoint(timestamp: base, latitude: 31.2300, longitude: 121.4700, altitudeMeters: 10, speedKmh: 20),
            TripTrackPoint(timestamp: base + 15, latitude: 31.2309, longitude: 121.4700, altitudeMeters: 10, speedKmh: 25),
            TripTrackPoint(timestamp: base + 30, latitude: 31.2318, longitude: 121.4700, altitudeMeters: 10, speedKmh: 15)
        ]

        let masked = RideSharePrivacyHelper.maskedCoordinates(from: shortPts, maskStartEndRegion: true, maskRadiusMeters: 300.0)
        XCTAssertTrue(masked.isEmpty, "Short route < 600m must NOT fall back to unmasked coordinates")

        let unmasked = RideSharePrivacyHelper.maskedCoordinates(from: shortPts, maskStartEndRegion: false, maskRadiusMeters: 300.0)
        XCTAssertEqual(unmasked.count, 3)
    }

    func testV3_03_BatteryLongTermHealthIsolatesBatteries() {
        let base: TimeInterval = 1_760_420_000
        let tripA = makeTrip(id: "batA", startedAt: base, durationSec: 1800, distanceKm: 20.0, consumedWh: 1000.0, regenWh: 0.0, points: [])
        let tripB = makeTrip(id: "batB", startedAt: base + 86400, durationSec: 3600, distanceKm: 40.0, consumedWh: 2000.0, regenWh: 0.0, points: [])

        let meta: [String: RideTripSidecarMetadata] = [
            "batA": RideTripSidecarMetadata(batterySnapshotLabel: "电池A-1000Wh", batteryNominalWh: 1000.0),
            "batB": RideTripSidecarMetadata(batterySnapshotLabel: "电池B-2000Wh", batteryNominalWh: 2000.0)
        ]

        // Unfiltered mixed batteries must refuse to compute mixed equivalent cycles
        let mixed = RideProAnalyzer.analyzeBatteryLongTermHealth(
            trips: [tripA, tripB],
            nominalPackWh: 2000.0,
            metadataByTripId: meta,
            selectedBatteryLabel: nil
        )
        XCTAssertNil(mixed.equivalentFullCycles)

        // Filtered to Battery A -> exactly 1.0 cycle (1000 / 1000)
        let onlyA = RideProAnalyzer.analyzeBatteryLongTermHealth(
            trips: [tripA, tripB],
            nominalPackWh: 2000.0,
            metadataByTripId: meta,
            selectedBatteryLabel: "电池A-1000Wh"
        )
        XCTAssertEqual(onlyA.tripCount, 1)
        XCTAssertEqual(onlyA.equivalentFullCycles ?? -1, 1.0, accuracy: 1e-6)

        // Filtered to Battery B -> exactly 1.0 cycle (2000 / 2000)
        let onlyB = RideProAnalyzer.analyzeBatteryLongTermHealth(
            trips: [tripA, tripB],
            nominalPackWh: 1000.0,
            metadataByTripId: meta,
            selectedBatteryLabel: "电池B-2000Wh"
        )
        XCTAssertEqual(onlyB.tripCount, 1)
        XCTAssertEqual(onlyB.equivalentFullCycles ?? -1, 1.0, accuracy: 1e-6)
    }

    func testV3_04_HistoryAggregateNetEnergyPreservesDownhillRegen() {
        let base: TimeInterval = 1_760_430_000
        let tripA = makeTrip(id: "eA", startedAt: base, durationSec: 120, distanceKm: 1.0, consumedWh: 100.0, regenWh: 0.0, points: [])
        let tripB = makeTrip(id: "eB", startedAt: base + 3600, durationSec: 120, distanceKm: 1.0, consumedWh: 10.0, regenWh: 30.0, points: [])

        let report = RideHistoryAnalyzer.analyze(trips: [tripA, tripB], period: .all)
        // Total net Wh = (100 - 0) + (10 - 30) = 80 Wh over 2.0 km = 40.0 Wh/km (not 50.0)
        XCTAssertEqual(report.current.avgWhPerKm ?? -1, 40.0, accuracy: 1e-6)
    }

    func testV3_05_PlaybackGapMarksTelemetryMissingPreservesLastKnownLocation() {
        let base: TimeInterval = 1_760_440_000
        let pts = [
            TripTrackPoint(timestamp: base, latitude: 31.230, longitude: 121.470, altitudeMeters: 10, speedKmh: 45, powerWatts: 3000, voltageV: 72, currentA: -41.6, socPercent: 80),
            TripTrackPoint(timestamp: base + 60, latitude: 31.240, longitude: 121.480, altitudeMeters: 10, speedKmh: 0, powerWatts: 0, voltageV: 71, currentA: 0, socPercent: 79)
        ]
        let trip = makeTrip(id: "gap60", startedAt: base, durationSec: 60, distanceKm: 1.2, points: pts)
        let engine = RidePlaybackEngine(trip: trip)
        let midGap = engine.frame(atElapsed: 30.0)

        XCTAssertTrue(midGap.isTelemetryGap)
        XCTAssertEqual(midGap.gapDurationSec ?? 0, 60.0, accuracy: 1e-6)
        XCTAssertEqual(midGap.speedKmh, 0.0, accuracy: 1e-6)
        XCTAssertNil(midGap.powerWatts)
        XCTAssertNil(midGap.voltageV)
        XCTAssertNil(midGap.currentA)
        XCTAssertFalse(midGap.hasValidCoordinate)
        XCTAssertEqual(midGap.lastKnownLatitude ?? 0, 31.230, accuracy: 1e-6)
        XCTAssertEqual(midGap.lastKnownLongitude ?? 0, 121.470, accuracy: 1e-6)

        let snap = engine.makeTelemetrySnapshot(for: midGap)
        XCTAssertEqual(snap.speedKmh, 0.0, accuracy: 1e-6)
        XCTAssertNil(snap.vehiclePowerWatts)
        XCTAssertFalse(snap.hasGPSFix)
    }

    // MARK: - QA Rev 2 Regression Tests (V3-03 Rev 2, V3-05 Rev 2, V3-06)

    func testV3_03_Rev2_RealSidecarWriteReloadSwitchAndConflict() {
        let suiteName = "ninebotdash.test.v303.rev2.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let base: TimeInterval = 1_760_500_000
        let uuidA = "11111111-1111-1111-1111-111111111111"
        let uuidB = "22222222-2222-2222-2222-222222222222"
        let profileA = CustomBatteryPackProfile(
            nominalVoltageV: 50.0,
            capacityAh: 20.0,
            isUserConfirmed: true
        ) // 1000 Wh
        let profileB = CustomBatteryPackProfile(
            nominalVoltageV: 50.0,
            capacityAh: 40.0,
            isUserConfirmed: true
        ) // 2000 Wh
        let unconfirmed = CustomBatteryPackProfile(
            nominalVoltageV: 50.0,
            capacityAh: 20.0,
            isUserConfirmed: false
        )

        // 1. Real Sidecar write
        let store1 = RideTripSidecarStore(userDefaults: defaults)
        XCTAssertTrue(store1.bindConfirmedBatterySnapshotIfAbsent(forTripId: "tripA", deviceUUID: uuidA, profile: profileA, customLabel: "电池A"))
        XCTAssertTrue(store1.bindConfirmedBatterySnapshotIfAbsent(forTripId: "tripB", deviceUUID: uuidB, profile: profileB, customLabel: "电池B"))
        // Unconfirmed profile must NOT bind
        XCTAssertFalse(store1.bindConfirmedBatterySnapshotIfAbsent(forTripId: "tripUnconfirmed", deviceUUID: uuidA, profile: unconfirmed, customLabel: "未确认电池"))
        // Already-bound tripA must be immutable even if battery switches to B
        XCTAssertFalse(store1.bindConfirmedBatterySnapshotIfAbsent(forTripId: "tripA", deviceUUID: uuidB, profile: profileB, customLabel: "电池B"))

        // 2. Reload from persistence
        let store2 = RideTripSidecarStore(userDefaults: defaults)
        let reloadedA = store2.metadata(for: "tripA")
        let reloadedB = store2.metadata(for: "tripB")
        XCTAssertEqual(reloadedA.batteryDeviceUUID, uuidA)
        XCTAssertEqual(reloadedA.batterySnapshotLabel, "电池A")
        XCTAssertEqual(reloadedA.batteryCapacityAh ?? 0, 20.0, accuracy: 1e-6)
        XCTAssertEqual(reloadedA.batteryNominalVoltageV ?? 0, 50.0, accuracy: 1e-6)
        XCTAssertEqual(reloadedA.batteryNominalWh ?? 0, 1000.0, accuracy: 1e-6)
        XCTAssertEqual(reloadedB.batteryNominalWh ?? 0, 2000.0, accuracy: 1e-6)

        // 3. Codex repro: label-only trip with NO capacity snapshot must NEVER fall back to current config
        let tripNoCap = makeTrip(id: "tripNoCap", startedAt: base, durationSec: 600, distanceKm: 5.0, consumedWh: 100.0, regenWh: 0.0, points: [])
        let metaNoCap: [String: RideTripSidecarMetadata] = [
            "tripNoCap": RideTripSidecarMetadata(batterySnapshotLabel: "电池A")
        ]
        let noCap1000 = RideProAnalyzer.analyzeBatteryLongTermHealth(
            trips: [tripNoCap], nominalPackWh: 1000.0, metadataByTripId: metaNoCap, selectedBatteryLabel: "电池A"
        )
        let noCap2000 = RideProAnalyzer.analyzeBatteryLongTermHealth(
            trips: [tripNoCap], nominalPackWh: 2000.0, metadataByTripId: metaNoCap, selectedBatteryLabel: "电池A"
        )
        XCTAssertNil(noCap1000.equivalentFullCycles)
        XCTAssertNil(noCap2000.equivalentFullCycles)

        // 4. Switching current battery config never alters bound historical trip cycles
        let tripA = makeTrip(id: "tripA", startedAt: base + 1000, durationSec: 1200, distanceKm: 10.0, consumedWh: 500.0, regenWh: 0.0, points: [])
        let tripB = makeTrip(id: "tripB", startedAt: base + 2000, durationSec: 1200, distanceKm: 20.0, consumedWh: 1000.0, regenWh: 0.0, points: [])
        let allMeta = store2.allMetadata()
        let aWith1000 = RideProAnalyzer.analyzeBatteryLongTermHealth(trips: [tripA, tripB], nominalPackWh: 1000.0, metadataByTripId: allMeta, selectedBatteryLabel: "电池A")
        let aWith2000 = RideProAnalyzer.analyzeBatteryLongTermHealth(trips: [tripA, tripB], nominalPackWh: 2000.0, metadataByTripId: allMeta, selectedBatteryLabel: "电池A")
        XCTAssertEqual(aWith1000.equivalentFullCycles ?? -1, 0.5, accuracy: 1e-6)
        XCTAssertEqual(aWith2000.equivalentFullCycles ?? -1, 0.5, accuracy: 1e-6)

        // 5. Partial missing + unbound mixing must NOT mix with known battery
        let tripUnbound = makeTrip(id: "tripUnbound", startedAt: base + 3000, durationSec: 600, distanceKm: 5.0, consumedWh: 200.0, regenWh: 0.0, points: [])
        let mixedWithUnbound = RideProAnalyzer.analyzeBatteryLongTermHealth(trips: [tripA, tripUnbound], nominalPackWh: 1000.0, metadataByTripId: allMeta, selectedBatteryLabel: nil)
        XCTAssertNil(mixedWithUnbound.equivalentFullCycles)

        // 6. Same-name but conflicting capacity must NOT be treated as the same battery
        let conflict1 = makeTrip(id: "c1", startedAt: base + 4000, durationSec: 600, distanceKm: 5.0, consumedWh: 500.0, regenWh: 0.0, points: [])
        let conflict2 = makeTrip(id: "c2", startedAt: base + 5000, durationSec: 600, distanceKm: 5.0, consumedWh: 500.0, regenWh: 0.0, points: [])
        let conflictMeta: [String: RideTripSidecarMetadata] = [
            "c1": RideTripSidecarMetadata(batterySnapshotLabel: "主力电池", batteryCapacityAh: 20.0, batteryNominalVoltageV: 50.0, batteryNominalWh: 1000.0),
            "c2": RideTripSidecarMetadata(batterySnapshotLabel: "主力电池", batteryCapacityAh: 40.0, batteryNominalVoltageV: 50.0, batteryNominalWh: 2000.0)
        ]
        let conflictResult = RideProAnalyzer.analyzeBatteryLongTermHealth(
            trips: [conflict1, conflict2], nominalPackWh: 1000.0, metadataByTripId: conflictMeta, selectedBatteryLabel: "主力电池"
        )
        XCTAssertNil(conflictResult.equivalentFullCycles)

        // 7. Legacy sidecar (only batteryNominalWh) compatibility & consistent Ah/V/Wh single-trip resolution
        let legacyMeta = RideTripSidecarMetadata(batterySnapshotLabel: "旧版电池", batteryNominalWh: 1500.0)
        let resolvedLegacy = RideBatterySnapshotResolver.resolvedHistoricalCapacity(for: legacyMeta)
        XCTAssertEqual(resolvedLegacy?.nominalWh ?? 0, 1500.0, accuracy: 1e-6)
        XCTAssertNil(resolvedLegacy?.capacityAh)

        let resolvedA = RideBatterySnapshotResolver.resolvedHistoricalCapacity(for: reloadedA)
        XCTAssertEqual(resolvedA?.capacityAh ?? 0, 20.0, accuracy: 1e-6)
        XCTAssertEqual(resolvedA?.nominalVoltageV ?? 0, 50.0, accuracy: 1e-6)
        XCTAssertEqual(resolvedA?.nominalWh ?? 0, 1000.0, accuracy: 1e-6)
    }

    func testV3_05_Rev2_PlaybackBoundariesLeadingTrailingAndSegments() {
        let base: TimeInterval = 1_760_600_000
        // 1. Exact Codex 120s repro: valid telemetry only at 0s, 1s, 61s
        let pts120 = [
            TripTrackPoint(timestamp: base, latitude: 31.230, longitude: 121.470, altitudeMeters: 10, speedKmh: 45, powerWatts: 3000, voltageV: 72, currentA: -41.6, socPercent: 80),
            TripTrackPoint(timestamp: base + 1, latitude: 31.2302, longitude: 121.4702, altitudeMeters: 10, speedKmh: 45, powerWatts: 3000, voltageV: 72, currentA: -41.6, socPercent: 80),
            TripTrackPoint(timestamp: base + 61, latitude: 31.2350, longitude: 121.4750, altitudeMeters: 10, speedKmh: 45, powerWatts: 3000, voltageV: 71, currentA: -42.2, socPercent: 78)
        ]
        let trip120 = makeTrip(id: "pb120", startedAt: base, durationSec: 120, distanceKm: 1.5, points: pts120)
        let engine = RidePlaybackEngine(trip: trip120)
        XCTAssertEqual(engine.totalDurationSec, 120.0, accuracy: 1e-6)

        let f0 = engine.frame(atElapsed: 0)
        XCTAssertFalse(f0.isTelemetryGap)
        XCTAssertEqual(f0.speedKmh, 45.0, accuracy: 1e-6)
        XCTAssertEqual(f0.powerWatts ?? -1, 3000.0, accuracy: 1e-6)
        XCTAssertEqual(f0.sampleTimestamp ?? -1, base, accuracy: 1e-6)

        let f1 = engine.frame(atElapsed: 1)
        XCTAssertFalse(f1.isTelemetryGap, "Exact hit at left gap boundary t=1s must be valid")
        XCTAssertEqual(f1.speedKmh, 45.0, accuracy: 1e-6)
        XCTAssertEqual(f1.powerWatts ?? -1, 3000.0, accuracy: 1e-6)
        XCTAssertEqual(f1.sampleTimestamp ?? -1, base + 1, accuracy: 1e-6)

        let f30 = engine.frame(atElapsed: 30)
        XCTAssertTrue(f30.isTelemetryGap)
        XCTAssertNil(f30.powerWatts)
        XCTAssertNil(f30.sampleTimestamp)
        XCTAssertFalse(f30.hasValidCoordinate)
        XCTAssertEqual(f30.lastKnownLatitude ?? 0, 31.2302, accuracy: 1e-6)

        let f61 = engine.frame(atElapsed: 61)
        XCTAssertFalse(f61.isTelemetryGap, "Exact hit at right gap boundary t=61s must be valid")
        XCTAssertEqual(f61.speedKmh, 45.0, accuracy: 1e-6)
        XCTAssertEqual(f61.powerWatts ?? -1, 3000.0, accuracy: 1e-6)
        XCTAssertEqual(f61.sampleTimestamp ?? -1, base + 61, accuracy: 1e-6)

        let f100 = engine.frame(atElapsed: 100)
        XCTAssertTrue(f100.isTelemetryGap, "Trailing missing region t=100s must be telemetry gap")
        XCTAssertEqual(f100.speedKmh, 0.0, accuracy: 1e-6)
        XCTAssertNil(f100.powerWatts)
        XCTAssertNil(f100.sampleTimestamp)
        XCTAssertEqual(f100.timestamp, base + 100, accuracy: 1e-6)
        XCTAssertFalse(f100.hasValidCoordinate)
        XCTAssertEqual(f100.lastKnownLatitude ?? 0, 31.2350, accuracy: 1e-6)
        let snap100 = engine.makeTelemetrySnapshot(for: f100)
        XCTAssertFalse(snap100.hasGPSFix)
        XCTAssertNil(snap100.vehiclePowerWatts)
        XCTAssertEqual(snap100.speedKmh, 0.0, accuracy: 1e-6)

        // 2. Leading missing region (summary starts at base, first sample at base + 20)
        let leadPts = [
            TripTrackPoint(timestamp: base + 20, latitude: 31.230, longitude: 121.470, altitudeMeters: 10, speedKmh: 25, powerWatts: 600),
            TripTrackPoint(timestamp: base + 22, latitude: 31.231, longitude: 121.471, altitudeMeters: 10, speedKmh: 30, powerWatts: 700)
        ]
        let leadTrip = makeTrip(id: "pbLead", startedAt: base, durationSec: 40, distanceKm: 0.2, points: leadPts)
        let leadEngine = RidePlaybackEngine(trip: leadTrip)
        let fLead10 = leadEngine.frame(atElapsed: 10)
        XCTAssertTrue(fLead10.isTelemetryGap)
        XCTAssertFalse(fLead10.hasValidCoordinate)
        XCTAssertNil(fLead10.lastKnownLatitude)
        let fLead20 = leadEngine.frame(atElapsed: 20)
        XCTAssertFalse(fLead20.isTelemetryGap)
        XCTAssertEqual(fLead20.speedKmh, 25.0, accuracy: 1e-6)

        // 3. Multiple consecutive gaps & segmented map coordinates (no cross-gap bridging)
        let segPts = [
            TripTrackPoint(timestamp: base + 0, latitude: 31.230, longitude: 121.470, altitudeMeters: 10, speedKmh: 20),
            TripTrackPoint(timestamp: base + 1, latitude: 31.231, longitude: 121.471, altitudeMeters: 10, speedKmh: 22),
            TripTrackPoint(timestamp: base + 20, latitude: 31.240, longitude: 121.480, altitudeMeters: 10, speedKmh: 25),
            TripTrackPoint(timestamp: base + 21, latitude: 31.241, longitude: 121.481, altitudeMeters: 10, speedKmh: 26),
            TripTrackPoint(timestamp: base + 50, latitude: 31.250, longitude: 121.490, altitudeMeters: 10, speedKmh: 18),
            TripTrackPoint(timestamp: base + 51, latitude: 31.251, longitude: 121.491, altitudeMeters: 10, speedKmh: 15)
        ]
        let segTrip = makeTrip(id: "pbSeg", startedAt: base, durationSec: 51, distanceKm: 1.0, points: segPts)
        let segEngine = RidePlaybackEngine(trip: segTrip)
        XCTAssertEqual(segEngine.routeCoordinateSegments.count, 3)
        XCTAssertEqual(segEngine.routeCoordinateSegments[0].count, 2)
        XCTAssertEqual(segEngine.routeCoordinateSegments[1].count, 2)
        XCTAssertEqual(segEngine.routeCoordinateSegments[2].count, 2)

        // 4. Single-point track + abnormal timestamps (NaN & non-monotonic)
        let singlePts = [
            TripTrackPoint(timestamp: .nan, latitude: 31.230, longitude: 121.470, altitudeMeters: 10, speedKmh: 10),
            TripTrackPoint(timestamp: base + 10, latitude: 31.230, longitude: 121.470, altitudeMeters: 10, speedKmh: 28, powerWatts: 900),
            TripTrackPoint(timestamp: base + 5, latitude: 31.231, longitude: 121.471, altitudeMeters: 10, speedKmh: 99, powerWatts: 9999)
        ]
        let singleTrip = makeTrip(id: "pbSingle", startedAt: base, durationSec: 30, distanceKm: 0.1, points: singlePts)
        let singleEngine = RidePlaybackEngine(trip: singleTrip)
        XCTAssertTrue(singleEngine.isPlayable)
        XCTAssertTrue(singleEngine.frame(atElapsed: 0).isTelemetryGap)
        XCTAssertFalse(singleEngine.frame(atElapsed: 10).isTelemetryGap)
        XCTAssertEqual(singleEngine.frame(atElapsed: 10).speedKmh, 28.0, accuracy: 1e-6)
        XCTAssertTrue(singleEngine.frame(atElapsed: 25).isTelemetryGap)
    }

    func testV3_06_DownsamplerPreservesSecondaryPeakAndGapBreak() {
        let base: TimeInterval = 1_760_700_000
        var pts: [TripTrackPoint] = []
        pts.reserveCapacity(520)
        var t = base
        for i in 0..<520 {
            if i == 301 {
                t += 15.0 // > 5s telemetry gap
            } else if i > 0 {
                t += 1.0
            }
            let power = (i == 213) ? 3000.0 : 500.0
            pts.append(TripTrackPoint(
                timestamp: t,
                latitude: 31.23 + Double(i) * 0.00005,
                longitude: 121.47,
                altitudeMeters: 10.0,
                speedKmh: 30.0, // constant primary metric
                powerWatts: power
            ))
        }

        let rows = RideChartDownsampler.buildRows(from: pts)
        XCTAssertEqual(rows.count, 520)
        XCTAssertTrue(rows[301].isGapBreakBefore)

        let downsampledPower = RideChartDownsampler.downsamplePreservingExtrema(rows, metric: .power, maxPoints: 260)
        XCTAssertLessThanOrEqual(downsampledPower.count, 260)
        let maxPower = downsampledPower.compactMap { $0.values[.power] }.max() ?? 0.0
        XCTAssertEqual(maxPower, 3000.0, accuracy: 1e-6, "Secondary-axis 3000W spike must survive 520->260 downsampling")
        XCTAssertTrue(downsampledPower.contains { $0.isGapBreakBefore }, "Telemetry gap break must survive 520->260 downsampling")
    }

    // MARK: - QA Rev 3 Regression Tests (V3-03a & V3-03b)

    func testV3_03a_SessionScopedAsyncArchiveSnapshotIsolation() {
        let suiteName = "ninebotdash.test.v303a.rev3.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let uuidB = "22222222-2222-2222-2222-222222222222"
        let profiles: [String: CustomBatteryPackProfile] = [
            uuidA: CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true), // 1000Wh
            uuidB: CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 40.0, isUserConfirmed: true)  // 2000Wh
        ]
        let store = RideTripSidecarStore(userDefaults: defaults)
        let coord = RideSessionBatterySnapshotCoordinator()

        // 1. A 骑行冻结，切换 B 后归档成功 -> 仍绑定 A
        coord.recordObservedTarget(sessionId: "sessA1", target: .onlineBMS(uuidA), confirmedProfile: profiles[uuidA], customLabel: "电池A")
        coord.freezeSession(sessionId: "sessA1")
        // Simulate switching to battery B before async save completes
        coord.recordObservedTarget(sessionId: "sessA1", target: .onlineBMS(uuidB), confirmedProfile: profiles[uuidB], customLabel: "电池B")
        XCTAssertTrue(coord.consumeAndBindIfEligible(sessionId: "sessA1", into: store))
        XCTAssertEqual(store.metadata(for: "sessA1").batteryDeviceUUID, uuidA)
        XCTAssertEqual(store.metadata(for: "sessA1").batteryNominalWh ?? 0, 1000.0, accuracy: 1e-6)

        // 2. A 保存失败，切换 B 后重试成功 -> 仍绑定 A
        coord.recordObservedTarget(sessionId: "sessA_retry", target: .onlineBMS(uuidA), confirmedProfile: profiles[uuidA], customLabel: "电池A")
        coord.freezeSession(sessionId: "sessA_retry")
        // Save fails -> consume NOT called. Rider switches to B and completes another session.
        coord.recordObservedTarget(sessionId: "sessB_mid", target: .onlineBMS(uuidB), confirmedProfile: profiles[uuidB], customLabel: "电池B")
        coord.freezeSession(sessionId: "sessB_mid")
        XCTAssertTrue(coord.consumeAndBindIfEligible(sessionId: "sessB_mid", into: store))
        // Now A retries and succeeds
        XCTAssertTrue(coord.consumeAndBindIfEligible(sessionId: "sessA_retry", into: store))
        XCTAssertEqual(store.metadata(for: "sessA_retry").batteryDeviceUUID, uuidA)
        XCTAssertEqual(store.metadata(for: "sessA_retry").batteryNominalWh ?? 0, 1000.0, accuracy: 1e-6)
        XCTAssertEqual(store.metadata(for: "sessB_mid").batteryDeviceUUID, uuidB)
        XCTAssertEqual(store.metadata(for: "sessB_mid").batteryNominalWh ?? 0, 2000.0, accuracy: 1e-6)

        // 3. A 草稿在 B 连接期间恢复 -> 若同进程有快照绑定 A，不串 B
        coord.recordObservedTarget(sessionId: "sessA_draft", target: .onlineBMS(uuidA), confirmedProfile: profiles[uuidA], customLabel: "电池A")
        coord.freezeSession(sessionId: "sessA_draft")
        // B is now connected in a new session
        coord.recordObservedTarget(sessionId: "sessB_live", target: .onlineBMS(uuidB), confirmedProfile: profiles[uuidB], customLabel: "电池B")
        XCTAssertTrue(coord.consumeAndBindIfEligible(sessionId: "sessA_draft", into: store))
        XCTAssertEqual(store.metadata(for: "sessA_draft").batteryDeviceUUID, uuidA)
        XCTAssertEqual(store.metadata(for: "sessA_draft").batteryNominalWh ?? 0, 1000.0, accuracy: 1e-6)

        // 4. 无历史快照时恢复（如进程重启后新协调器，当前连着 B）-> 禁止猜测绑定，保持未绑定
        let restartedCoord = RideSessionBatterySnapshotCoordinator()
        restartedCoord.recordObservedTarget(sessionId: "sessB_afterRestart", target: .onlineBMS(uuidB), confirmedProfile: profiles[uuidB], customLabel: "电池B")
        XCTAssertFalse(restartedCoord.consumeAndBindIfEligible(sessionId: "sessUnknownDraft", into: store))
        XCTAssertNil(store.metadata(for: "sessUnknownDraft").batteryDeviceUUID)
        XCTAssertNil(store.metadata(for: "sessUnknownDraft").batteryNominalWh)

        // 5. 多次归档回调幂等
        XCTAssertFalse(coord.consumeAndBindIfEligible(sessionId: "sessA1", into: store))
        XCTAssertEqual(store.metadata(for: "sessA1").batteryDeviceUUID, uuidA)

        // 6. 两个 session 交错完成（1 先冻结，2 后冻结但先落盘，1 后落盘）
        coord.recordObservedTarget(sessionId: "interleave1", target: .onlineBMS(uuidA), confirmedProfile: profiles[uuidA], customLabel: "电池A")
        coord.freezeSession(sessionId: "interleave1")
        coord.recordObservedTarget(sessionId: "interleave2", target: .onlineBMS(uuidB), confirmedProfile: profiles[uuidB], customLabel: "电池B")
        coord.freezeSession(sessionId: "interleave2")
        XCTAssertTrue(coord.consumeAndBindIfEligible(sessionId: "interleave2", into: store))
        XCTAssertTrue(coord.consumeAndBindIfEligible(sessionId: "interleave1", into: store))
        XCTAssertEqual(store.metadata(for: "interleave1").batteryDeviceUUID, uuidA)
        XCTAssertEqual(store.metadata(for: "interleave1").batteryNominalWh ?? 0, 1000.0, accuracy: 1e-6)
        XCTAssertEqual(store.metadata(for: "interleave2").batteryDeviceUUID, uuidB)
        XCTAssertEqual(store.metadata(for: "interleave2").batteryNominalWh ?? 0, 2000.0, accuracy: 1e-6)
    }

    func testV3_03b_DistinguishRealBMSFromVehicleAndOfflineTargets() {
        let suiteName = "ninebotdash.test.v303b.rev3.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Failed to create isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let vehicleUUID = "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"
        let bmsAUUID = "11111111-1111-1111-1111-111111111111"
        let bmsBUUID = "22222222-2222-2222-2222-222222222222"
        let profiles: [String: CustomBatteryPackProfile] = [
            vehicleUUID: CustomBatteryPackProfile(nominalVoltageV: 72.0, capacityAh: 30.0, isUserConfirmed: true),
            bmsAUUID: CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true), // 1000Wh
            bmsBUUID: CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 40.0, isUserConfirmed: true)  // 2000Wh
        ]
        let store = RideTripSidecarStore(userDefaults: defaults)
        let coord = RideSessionBatterySnapshotCoordinator()

        // 1. 仅车辆在线：resolveBatteryProfileTarget 保留配置表单回退逻辑，但历史绑定严格拒绝车辆 BLE UUID
        let vehicleOnlyTarget = CustomRideSessionHub.resolveBatteryProfileTarget(
            onlineBMSDeviceUUID: nil, onlineVehicleBLEDeviceUUID: vehicleUUID, preferredBMSDeviceUUID: nil
        )
        XCTAssertEqual(vehicleOnlyTarget, .onlineVehicleBLE(vehicleUUID))
        XCTAssertFalse(RideBatterySnapshotResolver.isCredibleHistoricalBatteryTarget(vehicleOnlyTarget))
        XCTAssertNil(RideBatterySnapshotResolver.makeConfirmedHistoricalSnapshot(from: vehicleOnlyTarget, profile: profiles[vehicleUUID]))
        coord.recordObservedTarget(sessionId: "vehOnly", target: vehicleOnlyTarget, confirmedProfile: profiles[vehicleUUID])
        coord.freezeSession(sessionId: "vehOnly", liveTarget: vehicleOnlyTarget, confirmedProfile: profiles[vehicleUUID])
        XCTAssertFalse(coord.consumeAndBindIfEligible(sessionId: "vehOnly", into: store))
        XCTAssertNil(store.metadata(for: "vehOnly").batteryDeviceUUID)
        XCTAssertNil(store.metadata(for: "vehOnly").batteryNominalWh)

        // 2. 仅离线首选 BMS：拒绝自动绑定历史行程
        let offlineTarget = CustomRideSessionHub.resolveBatteryProfileTarget(
            onlineBMSDeviceUUID: nil, onlineVehicleBLEDeviceUUID: nil, preferredBMSDeviceUUID: bmsAUUID
        )
        XCTAssertEqual(offlineTarget, .offlinePreferredBMS(bmsAUUID))
        XCTAssertFalse(RideBatterySnapshotResolver.isCredibleHistoricalBatteryTarget(offlineTarget))
        XCTAssertNil(RideBatterySnapshotResolver.makeConfirmedHistoricalSnapshot(from: offlineTarget, profile: profiles[bmsAUUID]))
        coord.recordObservedTarget(sessionId: "offlineOnly", target: offlineTarget, confirmedProfile: profiles[bmsAUUID])
        coord.freezeSession(sessionId: "offlineOnly", liveTarget: offlineTarget, confirmedProfile: profiles[bmsAUUID])
        XCTAssertFalse(coord.consumeAndBindIfEligible(sessionId: "offlineOnly", into: store))
        XCTAssertNil(store.metadata(for: "offlineOnly").batteryDeviceUUID)

        // 3. 在线真实 BMS：正确绑定并持久化
        let onlineATarget = CustomRideSessionHub.resolveBatteryProfileTarget(
            onlineBMSDeviceUUID: bmsAUUID, onlineVehicleBLEDeviceUUID: vehicleUUID, preferredBMSDeviceUUID: bmsBUUID
        )
        XCTAssertEqual(onlineATarget, .onlineBMS(bmsAUUID))
        XCTAssertTrue(RideBatterySnapshotResolver.isCredibleHistoricalBatteryTarget(onlineATarget))
        coord.recordObservedTarget(sessionId: "realA", target: onlineATarget, confirmedProfile: profiles[bmsAUUID], customLabel: "电池A")
        coord.freezeSession(sessionId: "realA")
        XCTAssertTrue(coord.consumeAndBindIfEligible(sessionId: "realA", into: store))
        let reloadedStore = RideTripSidecarStore(userDefaults: defaults)
        XCTAssertEqual(reloadedStore.metadata(for: "realA").batteryDeviceUUID, bmsAUUID)
        XCTAssertEqual(reloadedStore.metadata(for: "realA").batteryNominalWh ?? 0, 1000.0, accuracy: 1e-6)

        // 4. 同车更换电池：同一车辆 UUID 下分别挂载 BMS A 与 BMS B，历史记录严格隔离
        let onlineBTarget = CustomRideSessionHub.resolveBatteryProfileTarget(
            onlineBMSDeviceUUID: bmsBUUID, onlineVehicleBLEDeviceUUID: vehicleUUID, preferredBMSDeviceUUID: bmsAUUID
        )
        coord.recordObservedTarget(sessionId: "realB", target: onlineBTarget, confirmedProfile: profiles[bmsBUUID], customLabel: "电池B")
        coord.freezeSession(sessionId: "realB")
        XCTAssertTrue(coord.consumeAndBindIfEligible(sessionId: "realB", into: store))
        XCTAssertEqual(store.metadata(for: "realB").batteryDeviceUUID, bmsBUUID)
        XCTAssertEqual(store.metadata(for: "realB").batteryNominalWh ?? 0, 2000.0, accuracy: 1e-6)

        let base: TimeInterval = 1_760_800_000
        let tA = makeTrip(id: "realA", startedAt: base, durationSec: 600, distanceKm: 10, consumedWh: 500, regenWh: 0, points: [])
        let tB = makeTrip(id: "realB", startedAt: base + 3600, durationSec: 600, distanceKm: 20, consumedWh: 1000, regenWh: 0, points: [])
        let mixed = RideProAnalyzer.analyzeBatteryLongTermHealth(trips: [tA, tB], nominalPackWh: nil, metadataByTripId: store.allMetadata(), selectedBatteryLabel: nil)
        XCTAssertNil(mixed.equivalentFullCycles)

        // 5. 骑行中途 BMS 切换：同一 session 观察到两个不同 BMS UUID -> 冲突不绑定
        coord.recordObservedTarget(sessionId: "midSwitch", target: .onlineBMS(bmsAUUID), confirmedProfile: profiles[bmsAUUID])
        coord.recordObservedTarget(sessionId: "midSwitch", target: .onlineBMS(bmsBUUID), confirmedProfile: profiles[bmsBUUID])
        coord.freezeSession(sessionId: "midSwitch")
        XCTAssertFalse(coord.consumeAndBindIfEligible(sessionId: "midSwitch", into: store))
        XCTAssertNil(store.metadata(for: "midSwitch").batteryDeviceUUID)
        XCTAssertNil(store.metadata(for: "midSwitch").batteryNominalWh)

        // 6. 无 BMS 的普通骑行（globalDefault）-> 保持未绑定
        coord.recordObservedTarget(sessionId: "noBMS", target: .globalDefault, confirmedProfile: nil)
        coord.freezeSession(sessionId: "noBMS", liveTarget: .globalDefault, confirmedProfile: nil)
        XCTAssertFalse(coord.consumeAndBindIfEligible(sessionId: "noBMS", into: store))
        XCTAssertNil(store.metadata(for: "noBMS").batteryDeviceUUID)

        // 7. 已有可信历史快照不可覆盖
        let snapB = RideBatterySnapshotResolver.makeConfirmedHistoricalSnapshot(from: .onlineBMS(bmsBUUID), profile: profiles[bmsBUUID], customLabel: "电池B")!
        XCTAssertFalse(store.bindSnapshotIfAbsent(forTripId: "realA", snapshot: snapB))
        XCTAssertEqual(store.metadata(for: "realA").batteryDeviceUUID, bmsAUUID)
        XCTAssertEqual(store.metadata(for: "realA").batteryNominalWh ?? 0, 1000.0, accuracy: 1e-6)
    }

    // MARK: - Rev 4 Regressions (V3-03c + Freeze Guard + Lock Order + Stale BMS UUID Guard)

    private func makeLiveSchedulerFixture() -> (
        hub: CustomRideSessionHub,
        scheduler: LiveTelemetryScheduler,
        store: RideTripSidecarStore,
        suiteName: String,
        defaults: UserDefaults
    ) {
        var cfg = CustomRideSessionConfig()
        cfg.minimumArchiveDistanceKm = 0.01
        let hub = CustomRideSessionHub(config: cfg)
        let scheduler = LiveTelemetryScheduler(sessionHub: hub)
        let suiteName = "ninebotdash.test.v303c.rev4.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let store = RideTripSidecarStore(userDefaults: defaults)
        return (hub, scheduler, store, suiteName, defaults)
    }

    private func feedSchedulerTick(
        scheduler: LiveTelemetryScheduler,
        hub: CustomRideSessionHub,
        uptime: TimeInterval,
        wallTs: TimeInterval,
        speedKmh: Double = 36.0,
        bmsConnected: Bool = true,
        bmsUUID: String? = nil,
        stableUUID: String? = nil,
        updateHubBMS: Bool = false,
        cellTempC: Double? = nil
    ) -> LiveTelemetryScheduler.SampleResult {
        var bms = BMSTelemetry()
        bms.packVoltageVolts = 52.0
        bms.currentAmps = 10.0
        bms.socPercent = 80
        if let cellTempC {
            bms.temperaturesC = [cellTempC]
            bms.mosfetTempC = cellTempC
        }
        bms.lastUpdatedUptime = uptime
        bms.powerUpdatedUptime = uptime
        if updateHubBMS {
            hub.updateBMSTelemetry(bms, connected: bmsConnected, at: wallTs, monotonicUptime: uptime, deviceId: bmsUUID)
        }
        var veh = VehicleBLETelemetry()
        veh.speedKmh = speedKmh
        veh.batteryPercent = 80
        veh.powerWatts = 520.0
        veh.lastUpdatedAt = Date(timeIntervalSince1970: wallTs)
        var baseSnap = TelemetrySnapshot(
            speedKmh: speedKmh,
            hasGPSFix: true
        )
        baseSnap.bleConnected = true
        baseSnap.dashboardConnected = true
        baseSnap.timestamp = Date(timeIntervalSince1970: wallTs)
        let raw = LiveTelemetryScheduler.RawSampleInput(
            baseGpsSnapshot: baseSnap,
            monotonicUptimeSec: uptime,
            wallTimestampSec: wallTs,
            isDemoMode: false,
            isStreaming: true,
            preferNinebotBLE: true,
            ninebotConnected: true,
            ninebotTelemetry: veh,
            bmsEnabled: true,
            bmsUsePowerFallback: true,
            bmsConnected: bmsConnected,
            bmsTelemetry: bms,
            gpsSpeedValid: true,
            gpsAgeSeconds: 0.1,
            stableDeviceUUID: stableUUID ?? bmsUUID,
            onlineBMSDeviceUUID: bmsConnected ? bmsUUID : nil
        )
        return scheduler.sampleAndIngest(raw)
    }

    // Rev 4 Test 1 & 2: 真实调度器在 A 已在线时创建会话并捕获首帧，且无需后续重复连接状态通知
    func testV3_03c_RealSchedulerCapturesFirstFrameBMSWithoutDuplicateNotification() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        _ = f.hub.setUserConfirmedBatteryProfile(
            CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true),
            forDeviceUUID: uuidA
        )
        // A is already online BEFORE session starts (no duplicate notification during ride)
        var bmsA = BMSTelemetry()
        bmsA.packVoltageVolts = 52.0
        bmsA.currentAmps = 10.0
        bmsA.lastUpdatedUptime = 100.0
        f.hub.updateBMSTelemetry(bmsA, connected: true, at: 1_760_900_000, monotonicUptime: 100.0, deviceId: uuidA)
        XCTAssertNil(f.hub.currentSessionId)

        // First real scheduler tick creates the session with A already online
        let r0 = feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 101.0, wallTs: 1_760_900_001, bmsConnected: true, bmsUUID: uuidA)
        XCTAssertTrue(r0.didIngest)
        guard let sid = f.hub.currentSessionId else {
            XCTFail("Expected active sessionId on first frame")
            return
        }
        XCTAssertEqual(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid)?.deviceUUID, uuidA)

        // Additional ticks with no duplicate BMS connection notification
        for sec in 2...5 {
            let r = feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 100.0 + Double(sec), wallTs: 1_760_900_000 + Double(sec), bmsConnected: true, bmsUUID: uuidA)
            XCTAssertTrue(r.didIngest)
        }
        guard let packet = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_760_900_006, reason: "manual") else {
            XCTFail("Expected frozen packet")
            return
        }
        XCTAssertEqual(packet.sessionId, sid)
        XCTAssertTrue(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: packet.sessionId, into: f.store))
        XCTAssertEqual(f.store.metadata(for: packet.sessionId).batteryDeviceUUID, uuidA)
        XCTAssertEqual(f.store.metadata(for: packet.sessionId).batteryNominalWh ?? 0, 1000.0, accuracy: 1e-6)
    }

    // Rev 4 Test 3: Codex 0–10 秒独立复现场景（0–4s A 已在线无重复通知，5–10s 切 B -> 冲突禁止绑定）
    func testV3_03c_CodexRepro_0to4s_A_5to10s_B_RefusesBinding() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let uuidB = "22222222-2222-2222-2222-222222222222"
        _ = f.hub.setUserConfirmedBatteryProfile(
            CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true), // 1000Wh
            forDeviceUUID: uuidA
        )
        _ = f.hub.setUserConfirmedBatteryProfile(
            CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 40.0, isUserConfirmed: true), // 2000Wh
            forDeviceUUID: uuidB
        )

        // Before ride: A is already online, sessionId does not exist yet
        var preBms = BMSTelemetry()
        preBms.packVoltageVolts = 52.0
        preBms.lastUpdatedUptime = 10.0
        f.hub.updateBMSTelemetry(preBms, connected: true, at: 1_760_910_000, monotonicUptime: 10.0, deviceId: uuidA)
        XCTAssertNil(f.hub.currentSessionId)

        var ingestedCount = 0
        var firstSid: String?
        // 0–4s: riding with A, no duplicate connection notification
        for sec in 0...4 {
            let r = feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 20.0 + Double(sec), wallTs: 1_760_910_010 + Double(sec), bmsConnected: true, bmsUUID: uuidA)
            if r.didIngest { ingestedCount += 1 }
            if firstSid == nil { firstSid = f.hub.currentSessionId }
            XCTAssertEqual(f.hub.currentSessionId, firstSid)
        }
        // 5–10s: switch to B with status notification
        for sec in 5...10 {
            let r = feedSchedulerTick(
                scheduler: f.scheduler,
                hub: f.hub,
                uptime: 20.0 + Double(sec),
                wallTs: 1_760_910_010 + Double(sec),
                bmsConnected: true,
                bmsUUID: uuidB,
                updateHubBMS: (sec == 5)
            )
            if r.didIngest { ingestedCount += 1 }
            XCTAssertEqual(f.hub.currentSessionId, firstSid)
        }
        XCTAssertEqual(ingestedCount, 11)

        guard let packet = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_760_910_025, reason: "manual") else {
            XCTFail("Expected frozen packet")
            return
        }
        XCTAssertEqual(packet.sessionId, firstSid)
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: packet.sessionId, into: f.store))
        XCTAssertNil(f.store.metadata(for: packet.sessionId).batteryDeviceUUID)
        XCTAssertNil(f.store.metadata(for: packet.sessionId).batteryNominalWh)
    }

    // Rev 4 Test 4: A 断开 -> 空窗期 -> B 接入 -> 冲突禁止绑定
    func testV3_03c_ADisconnectsGapThenBConnects_RefusesBinding() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let uuidB = "22222222-2222-2222-2222-222222222222"
        _ = f.hub.setUserConfirmedBatteryProfile(CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true), forDeviceUUID: uuidA)
        _ = f.hub.setUserConfirmedBatteryProfile(CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 40.0, isUserConfirmed: true), forDeviceUUID: uuidB)

        _ = feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 10.0, wallTs: 1_760_920_000, bmsConnected: true, bmsUUID: uuidA, updateHubBMS: true)
        _ = feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 11.0, wallTs: 1_760_920_001, bmsConnected: true, bmsUUID: uuidA)
        // Gap: BMS disconnected
        _ = feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 12.0, wallTs: 1_760_920_002, bmsConnected: false, bmsUUID: nil, updateHubBMS: true)
        _ = feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 13.0, wallTs: 1_760_920_003, bmsConnected: false, bmsUUID: nil)
        // B connects
        _ = feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 14.0, wallTs: 1_760_920_004, bmsConnected: true, bmsUUID: uuidB, updateHubBMS: true)
        _ = feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 15.0, wallTs: 1_760_920_005, bmsConnected: true, bmsUUID: uuidB)

        guard let packet = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_760_920_010, reason: "manual") else {
            XCTFail("Expected frozen packet")
            return
        }
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: packet.sessionId, into: f.store))
        XCTAssertNil(f.store.metadata(for: packet.sessionId).batteryDeviceUUID)
    }

    // Rev 4 Test 5 & 6: 单独 A 正常绑定；仅车辆 BLE 在线保持未绑定
    func testV3_03c_SingleABindsAndVehicleBLEOnlyStaysUnbound() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let vehUUID = "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"
        _ = f.hub.setUserConfirmedBatteryProfile(CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true), forDeviceUUID: uuidA)
        _ = f.hub.setUserConfirmedBatteryProfile(CustomBatteryPackProfile(nominalVoltageV: 72.0, capacityAh: 30.0, isUserConfirmed: true), forDeviceUUID: vehUUID)

        // Session 1: A alone
        for sec in 0...3 {
            _ = feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 10.0 + Double(sec), wallTs: 1_760_930_000 + Double(sec), bmsConnected: true, bmsUUID: uuidA)
        }
        let pktA = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_760_930_010, reason: "manual")!
        XCTAssertTrue(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pktA.sessionId, into: f.store))
        XCTAssertEqual(f.store.metadata(for: pktA.sessionId).batteryDeviceUUID, uuidA)
        XCTAssertEqual(f.store.metadata(for: pktA.sessionId).batteryNominalWh ?? 0, 1000.0, accuracy: 1e-6)

        // Session 2: Vehicle BLE only (stableDeviceUUID non-nil, onlineBMSDeviceUUID == nil)
        for sec in 0...3 {
            _ = feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 30.0 + Double(sec), wallTs: 1_760_930_100 + Double(sec), bmsConnected: false, bmsUUID: nil, stableUUID: vehUUID)
        }
        let pktVeh = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_760_930_110, reason: "manual")!
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pktVeh.sessionId, into: f.store))
        XCTAssertNil(f.store.metadata(for: pktVeh.sessionId).batteryDeviceUUID)
        XCTAssertNil(f.store.metadata(for: pktVeh.sessionId).batteryNominalWh)
    }

    // Rev 4 Test 7: 两个会话交错采样与归档不串设备
    func testV3_03c_InterleavedSessionsFromRealSchedulerStayIsolated() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let uuidB = "22222222-2222-2222-2222-222222222222"
        _ = f.hub.setUserConfirmedBatteryProfile(CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true), forDeviceUUID: uuidA)
        _ = f.hub.setUserConfirmedBatteryProfile(CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 40.0, isUserConfirmed: true), forDeviceUUID: uuidB)

        // Session 1 with A -> freeze (do not consume yet)
        for sec in 0...3 {
            _ = feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 10.0 + Double(sec), wallTs: 1_760_940_000 + Double(sec), bmsConnected: true, bmsUUID: uuidA)
        }
        let pkt1 = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_760_940_010, reason: "manual")!

        // Session 2 with B -> freeze and consume FIRST
        for sec in 0...3 {
            _ = feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 20.0 + Double(sec), wallTs: 1_760_940_050 + Double(sec), bmsConnected: true, bmsUUID: uuidB)
        }
        let pkt2 = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_760_940_060, reason: "manual")!

        XCTAssertTrue(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt2.sessionId, into: f.store))
        XCTAssertTrue(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt1.sessionId, into: f.store))

        XCTAssertEqual(f.store.metadata(for: pkt1.sessionId).batteryDeviceUUID, uuidA)
        XCTAssertEqual(f.store.metadata(for: pkt1.sessionId).batteryNominalWh ?? 0, 1000.0, accuracy: 1e-6)
        XCTAssertEqual(f.store.metadata(for: pkt2.sessionId).batteryDeviceUUID, uuidB)
        XCTAssertEqual(f.store.metadata(for: pkt2.sessionId).batteryNominalWh ?? 0, 2000.0, accuracy: 1e-6)
    }

    // Rev 4 Test 8 & 9: 未冻结前消费返回 false 且不删状态；冻结后消费成功；冻结后重复消费幂等
    func testV3_03c_ConsumeBeforeFreezePreservesStateAndRepeatConsumeIsIdempotent() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        _ = f.hub.setUserConfirmedBatteryProfile(CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true), forDeviceUUID: uuidA)

        for sec in 0...3 {
            _ = feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 10.0 + Double(sec), wallTs: 1_760_950_000 + Double(sec), bmsConnected: true, bmsUUID: uuidA)
        }
        guard let sid = f.hub.currentSessionId else {
            XCTFail("Expected active sessionId")
            return
        }

        // Before freeze: consume must fail and preserve pending state
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
        XCTAssertNil(f.store.metadata(for: sid).batteryDeviceUUID)
        XCTAssertEqual(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid)?.deviceUUID, uuidA)

        // Freeze -> consume succeeds
        let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_760_950_010, reason: "manual")!
        XCTAssertEqual(pkt.sessionId, sid)
        XCTAssertTrue(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
        XCTAssertEqual(f.store.metadata(for: sid).batteryDeviceUUID, uuidA)

        // Repeat consume after freeze -> idempotent false, does not overwrite
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
        XCTAssertEqual(f.store.metadata(for: sid).batteryDeviceUUID, uuidA)
    }

    // Rev 4 Test 10 & 11: 断连残留与 connected=true 但 UUID 缺失/非法不误补录
    func testV3_03c_StaleBMSUUIDAndInvalidUUIDNeverBackfill() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        var bms = BMSTelemetry()
        bms.packVoltageVolts = 52.0
        bms.lastUpdatedUptime = 10.0

        // Case 10: BMS A connected before ride, then disconnects; session runs without BMS.
        // Confirming A mid-ride must NOT backfill the no-BMS session.
        f.hub.updateBMSTelemetry(bms, connected: true, at: 1_760_960_000, monotonicUptime: 10.0, deviceId: uuidA)
        f.hub.updateBMSTelemetry(bms, connected: false, at: 1_760_960_001, monotonicUptime: 11.0, deviceId: nil)
        for sec in 0...3 {
            _ = feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 12.0 + Double(sec), wallTs: 1_760_960_002 + Double(sec), bmsConnected: false, bmsUUID: nil)
        }
        _ = f.hub.setUserConfirmedBatteryProfile(CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true), forDeviceUUID: uuidA)
        let pkt1 = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_760_960_020, reason: "manual")!
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt1.sessionId, into: f.store))
        XCTAssertNil(f.store.metadata(for: pkt1.sessionId).batteryDeviceUUID)

        // Case 11: BMS A was connected, then connected=true arrives with nil / invalid UUID -> clears stale _bmsDeviceId
        _ = f.hub.setUserConfirmedBatteryProfile(nil, forDeviceUUID: uuidA)
        f.hub.updateBMSTelemetry(bms, connected: true, at: 1_760_960_030, monotonicUptime: 30.0, deviceId: uuidA)
        f.hub.updateBMSTelemetry(bms, connected: true, at: 1_760_960_031, monotonicUptime: 31.0, deviceId: "not-a-valid-uuid")
        for sec in 0...3 {
            _ = feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 32.0 + Double(sec), wallTs: 1_760_960_032 + Double(sec), bmsConnected: true, bmsUUID: "not-a-valid-uuid")
        }
        _ = f.hub.setUserConfirmedBatteryProfile(CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true), forDeviceUUID: uuidA)
        let pkt2 = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_760_960_050, reason: "manual")!
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt2.sessionId, into: f.store))
        XCTAssertNil(f.store.metadata(for: pkt2.sessionId).batteryDeviceUUID)
    }

    // Rev 4 Test 12: 未确认容量的 A 切换至已确认容量的 B -> 仍判冲突禁止绑定
    func testV3_03c_UnconfirmedAToConfirmedB_MarksConflictAndRefusesBinding() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111" // No confirmed profile
        let uuidB = "22222222-2222-2222-2222-222222222222" // Confirmed 2000Wh
        _ = f.hub.setUserConfirmedBatteryProfile(
            CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 40.0, isUserConfirmed: true),
            forDeviceUUID: uuidB
        )

        // Ride starts with unconfirmed A
        _ = feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 10.0, wallTs: 1_760_970_000, bmsConnected: true, bmsUUID: uuidA, updateHubBMS: true)
        _ = feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 11.0, wallTs: 1_760_970_001, bmsConnected: true, bmsUUID: uuidA)
        // Mid-ride switch to confirmed B
        _ = feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 12.0, wallTs: 1_760_970_002, bmsConnected: true, bmsUUID: uuidB, updateHubBMS: true)
        _ = feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 13.0, wallTs: 1_760_970_003, bmsConnected: true, bmsUUID: uuidB)

        let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_760_970_010, reason: "manual")!
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt.sessionId, into: f.store))
        XCTAssertNil(f.store.metadata(for: pkt.sessionId).batteryDeviceUUID)
        XCTAssertNil(f.store.metadata(for: pkt.sessionId).batteryNominalWh)
    }

    // Rev 4 Test 13: 并发观察、更新配置、冻结与消费的超时防死锁回归
    func testV3_03c_ConcurrentSamplingFreezeConsume_NoDeadlock() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let profileA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)
        _ = f.hub.setUserConfirmedBatteryProfile(profileA, forDeviceUUID: uuidA)

        let group = DispatchGroup()
        let q1 = DispatchQueue(label: "test.rev4.sample", attributes: .concurrent)
        let q2 = DispatchQueue(label: "test.rev4.profile", attributes: .concurrent)
        let q3 = DispatchQueue(label: "test.rev4.freeze", attributes: .concurrent)

        group.enter()
        q1.async {
            for i in 0..<80 {
                _ = self.feedSchedulerTick(
                    scheduler: f.scheduler,
                    hub: f.hub,
                    uptime: 100.0 + Double(i) * 0.2,
                    wallTs: 1_760_980_000 + Double(i) * 0.2,
                    bmsConnected: true,
                    bmsUUID: uuidA
                )
            }
            group.leave()
        }

        group.enter()
        q2.async {
            for _ in 0..<80 {
                _ = f.hub.setUserConfirmedBatteryProfile(profileA, forDeviceUUID: uuidA)
                _ = f.hub.batteryProfile(forDeviceUUID: uuidA)
            }
            group.leave()
        }

        group.enter()
        q3.async {
            for i in 0..<40 {
                if let sid = f.hub.currentSessionId {
                    _ = f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store)
                }
                if let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_760_980_100 + Double(i), reason: "manual", bypassMinimumDistance: true) {
                    _ = f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt.sessionId, into: f.store)
                }
            }
            group.leave()
        }

        let waitResult = group.wait(timeout: .now() + 5.0)
        XCTAssertEqual(waitResult, .success, "Concurrent sampling/profile/freeze/consume deadlocked or timed out")
    }

    // Rev 4 Test 14: resetSession 后，此前已冻结但尚未消费的行程仍能成功消费
    func testV3_03c_ResetSessionPreservesPreviouslyFrozenSnapshot() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let uuidB = "22222222-2222-2222-2222-222222222222"
        _ = f.hub.setUserConfirmedBatteryProfile(CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true), forDeviceUUID: uuidA)
        _ = f.hub.setUserConfirmedBatteryProfile(CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 40.0, isUserConfirmed: true), forDeviceUUID: uuidB)

        // Trip 1 with A -> freeze (awaiting async save/retry)
        for sec in 0...3 {
            _ = feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 10.0 + Double(sec), wallTs: 1_760_990_000 + Double(sec), bmsConnected: true, bmsUUID: uuidA)
        }
        let frozenPkt1 = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_760_990_010, reason: "manual")!

        // Trip 2 starts with B, then user taps manual resetSession()
        _ = feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 20.0, wallTs: 1_760_990_020, bmsConnected: true, bmsUUID: uuidB)
        let unfrozenSid2 = f.hub.currentSessionId!
        f.hub.resetSession()

        // Unfrozen Trip 2 state was discarded, while previously frozen Trip 1 is preserved and consumes cleanly
        XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: unfrozenSid2))
        XCTAssertTrue(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: frozenPkt1.sessionId, into: f.store))
        XCTAssertEqual(f.store.metadata(for: frozenPkt1.sessionId).batteryDeviceUUID, uuidA)
        XCTAssertEqual(f.store.metadata(for: frozenPkt1.sessionId).batteryNominalWh ?? 0, 1000.0, accuracy: 1e-6)
    }

    // MARK: - Rev 5 Regressions (V3-03d + V3-03e + Concurrency/Lifecycle: A01-A07, B01-B09, C01-C02)

    private func assertUnboundMetadata(_ meta: RideTripSidecarMetadata, file: StaticString = #file, line: UInt = #line) {
        XCTAssertNil(meta.batteryDeviceUUID, "Expected batteryDeviceUUID == nil", file: file, line: line)
        XCTAssertNil(meta.batteryNominalWh, "Expected batteryNominalWh == nil", file: file, line: line)
        XCTAssertNil(meta.batteryCapacityAh, "Expected batteryCapacityAh == nil", file: file, line: line)
        XCTAssertNil(meta.batteryNominalVoltageV, "Expected batteryNominalVoltageV == nil", file: file, line: line)
        XCTAssertNil(meta.batterySnapshotLabel, "Expected batterySnapshotLabel == nil", file: file, line: line)
    }

    private func assertBoundMetadata(
        _ meta: RideTripSidecarMetadata,
        uuid: String,
        voltageV: Double,
        capacityAh: Double,
        nominalWh: Double,
        file: StaticString = #file,
        line: UInt = #line
    ) {
        XCTAssertEqual(meta.batteryDeviceUUID, uuid, file: file, line: line)
        XCTAssertEqual(meta.batteryNominalVoltageV ?? -1, voltageV, accuracy: 1e-6, file: file, line: line)
        XCTAssertEqual(meta.batteryCapacityAh ?? -1, capacityAh, accuracy: 1e-6, file: file, line: line)
        XCTAssertEqual(meta.batteryNominalWh ?? -1, nominalWh, accuracy: 1e-6, file: file, line: line)
    }

    // A01: 原样复现 Codex 的 A 25°C -> B 61°C -> 下一帧前冻结（保留 61°C 摘要，拒绝容量绑定）
    func testRev5_A01_V3_03d_CodexRepro_A25CToB61C_FreezeBeforeNextSample_PreservesTempAndRefusesBind() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let uuidB = "22222222-2222-2222-2222-222222222222"
        _ = f.hub.setUserConfirmedBatteryProfile(CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true), forDeviceUUID: uuidA)
        _ = f.hub.setUserConfirmedBatteryProfile(CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 40.0, isUserConfirmed: true), forDeviceUUID: uuidB)

        var preA = BMSTelemetry()
        preA.temperaturesC = [25.0]; preA.lastUpdatedUptime = 100.0
        f.hub.updateBMSTelemetry(preA, connected: true, at: 1_762_000_000, monotonicUptime: 100.0, deviceId: uuidA)
        XCTAssertNil(f.hub.currentSessionId)

        var activeSid: String?
        for sec in 0...10 {
            let r = feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 101.0 + Double(sec), wallTs: 1_762_000_001 + Double(sec), bmsConnected: true, bmsUUID: uuidA, cellTempC: 25.0)
            XCTAssertTrue(r.didIngest)
            if activeSid == nil { activeSid = f.hub.currentSessionId }
            XCTAssertEqual(f.hub.currentSessionId, activeSid)
        }
        // 10.01s A disconnects
        f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: 1_762_000_011.01, monotonicUptime: 111.01, deviceId: nil)
        // 45.04s B online telemetry arrives (61°C), NO next scheduler sample
        var bmsB = BMSTelemetry()
        bmsB.temperaturesC = [61.0]; bmsB.lastUpdatedUptime = 146.04
        f.hub.updateBMSTelemetry(bmsB, connected: true, at: 1_762_000_046.04, monotonicUptime: 146.04, deviceId: uuidB)

        // 45.05s manual freeze
        guard let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_762_000_046.05, reason: "manual") else {
            XCTFail("Expected frozen packet"); return
        }
        XCTAssertEqual(pkt.sessionId, activeSid)
        XCTAssertEqual(pkt.summary.maxCellTempC ?? -1, 61.0, accuracy: 1e-6)
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt.sessionId, into: f.store))
        let reloaded = RideTripSidecarStore(userDefaults: f.defaults).metadata(for: pkt.sessionId)
        assertUnboundMetadata(reloaded)
    }

    // A02: 已确认 A -> 未确认 B 遥测通知 -> 立即冻结 -> 拒绝绑定
    func testRev5_A02_V3_03d_ConfirmedAToUnconfirmedBNotification_RefusesBind() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let uuidB = "22222222-2222-2222-2222-222222222222" // unconfirmed
        _ = f.hub.setUserConfirmedBatteryProfile(CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true), forDeviceUUID: uuidA)

        for sec in 0...3 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 10.0 + Double(sec), wallTs: 1_762_010_000 + Double(sec), bmsConnected: true, bmsUUID: uuidA, cellTempC: 25.0).didIngest)
        }
        let sid = f.hub.currentSessionId!
        var bmsB = BMSTelemetry(); bmsB.temperaturesC = [55.0]; bmsB.lastUpdatedUptime = 15.0
        f.hub.updateBMSTelemetry(bmsB, connected: true, at: 1_762_010_005, monotonicUptime: 15.0, deviceId: uuidB)

        let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_762_010_006, reason: "manual")!
        XCTAssertEqual(pkt.sessionId, sid)
        XCTAssertEqual(pkt.summary.maxCellTempC ?? -1, 55.0, accuracy: 1e-6)
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt.sessionId, into: f.store))
        assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: pkt.sessionId))
    }

    // A03: 未确认 A -> 已确认 B 遥测通知 -> 立即冻结 -> 拒绝绑定
    func testRev5_A03_V3_03d_UnconfirmedAToConfirmedBNotification_RefusesBind() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111" // unconfirmed
        let uuidB = "22222222-2222-2222-2222-222222222222"
        _ = f.hub.setUserConfirmedBatteryProfile(CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 40.0, isUserConfirmed: true), forDeviceUUID: uuidB)

        for sec in 0...3 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 10.0 + Double(sec), wallTs: 1_762_020_000 + Double(sec), bmsConnected: true, bmsUUID: uuidA).didIngest)
        }
        var bmsB = BMSTelemetry(); bmsB.temperaturesC = [48.0]; bmsB.lastUpdatedUptime = 15.0
        f.hub.updateBMSTelemetry(bmsB, connected: true, at: 1_762_020_005, monotonicUptime: 15.0, deviceId: uuidB)

        let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_762_020_006, reason: "manual")!
        XCTAssertEqual(pkt.summary.maxCellTempC ?? -1, 48.0, accuracy: 1e-6)
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt.sessionId, into: f.store))
        assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: pkt.sessionId))
    }

    // A04: A -> B(仅通知采纳) -> A -> 永久保留冲突，不因切回 A 恢复绑定
    func testRev5_A04_V3_03d_AToBNotificationBackToA_PermanentConflict() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let uuidB = "22222222-2222-2222-2222-222222222222"
        _ = f.hub.setUserConfirmedBatteryProfile(CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true), forDeviceUUID: uuidA)
        _ = f.hub.setUserConfirmedBatteryProfile(CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 40.0, isUserConfirmed: true), forDeviceUUID: uuidB)

        for sec in 0...2 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 10.0 + Double(sec), wallTs: 1_762_030_000 + Double(sec), bmsConnected: true, bmsUUID: uuidA, cellTempC: 25.0).didIngest)
        }
        var bmsB = BMSTelemetry(); bmsB.temperaturesC = [60.0]; bmsB.lastUpdatedUptime = 13.5
        f.hub.updateBMSTelemetry(bmsB, connected: true, at: 1_762_030_003.5, monotonicUptime: 13.5, deviceId: uuidB)
        // Switch back to A
        for sec in 4...6 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 10.0 + Double(sec), wallTs: 1_762_030_000 + Double(sec), bmsConnected: true, bmsUUID: uuidA, updateHubBMS: (sec == 4), cellTempC: 28.0).didIngest)
        }

        let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_762_030_010, reason: "manual")!
        XCTAssertEqual(pkt.summary.maxCellTempC ?? -1, 60.0, accuracy: 1e-6)
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt.sessionId, into: f.store))
        assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: pkt.sessionId))
    }

    // A05: 同一 A 多次重复连接通知及重复遥测 -> 无误冲突，正常绑定一次
    func testRev5_A05_V3_03d_RepeatedSameBatteryANotifications_BindsCleanlyOnce() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        _ = f.hub.setUserConfirmedBatteryProfile(CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true), forDeviceUUID: uuidA)

        for sec in 0...5 {
            let r = feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 10.0 + Double(sec), wallTs: 1_762_040_000 + Double(sec), bmsConnected: true, bmsUUID: uuidA, updateHubBMS: true, cellTempC: 30.0)
            XCTAssertTrue(r.didIngest)
            var dup = BMSTelemetry(); dup.temperaturesC = [31.0]; dup.lastUpdatedUptime = 10.0 + Double(sec) + 0.1
            f.hub.updateBMSTelemetry(dup, connected: true, at: 1_762_040_000 + Double(sec) + 0.1, monotonicUptime: 10.0 + Double(sec) + 0.1, deviceId: uuidA.lowercased())
        }

        let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_762_040_010, reason: "manual")!
        XCTAssertTrue(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt.sessionId, into: f.store))
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt.sessionId, into: f.store))
        let reloaded = RideTripSidecarStore(userDefaults: f.defaults).metadata(for: pkt.sessionId)
        assertBoundMetadata(reloaded, uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
    }

    // A06: 会话创建时采纳新鲜 A 缓存，但首个正式在线身份已经是 B -> 拒绝归属单一电池
    func testRev5_A06_V3_03d_SessionCreationAdoptsFreshACacheWhileFirstSampleIsB_RefusesBind() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let uuidB = "22222222-2222-2222-2222-222222222222"
        _ = f.hub.setUserConfirmedBatteryProfile(CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true), forDeviceUUID: uuidA)
        _ = f.hub.setUserConfirmedBatteryProfile(CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 40.0, isUserConfirmed: true), forDeviceUUID: uuidB)

        // Fresh A cache in Hub right before session starts
        var cacheA = BMSTelemetry(); cacheA.temperaturesC = [58.0]; cacheA.lastUpdatedUptime = 100.0
        f.hub.updateBMSTelemetry(cacheA, connected: true, at: 1_762_050_000, monotonicUptime: 100.0, deviceId: uuidA)
        XCTAssertNil(f.hub.currentSessionId)

        // Session starts at uptime 101.0 (A cache is fresh -> adopted into extremes), while live tick already reports B
        for sec in 0...3 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 101.0 + Double(sec), wallTs: 1_762_050_001 + Double(sec), bmsConnected: true, bmsUUID: uuidB, cellTempC: 26.0).didIngest)
        }

        let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_762_050_010, reason: "manual")!
        XCTAssertEqual(pkt.summary.maxCellTempC ?? -1, 58.0, accuracy: 1e-6)
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt.sessionId, into: f.store))
        assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: pkt.sessionId))
    }

    // A07: 第一趟 A 冻结，第二趟 B 创建，随后到达明确属于上一趟的延迟 A 事件 -> 两趟隔离，旧事件不污染第二趟
    func testRev5_A07_V3_03d_DelayedEventFromPreviousSessionDoesNotPolluteNextSession() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let uuidB = "22222222-2222-2222-2222-222222222222"
        _ = f.hub.setUserConfirmedBatteryProfile(CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true), forDeviceUUID: uuidA)
        _ = f.hub.setUserConfirmedBatteryProfile(CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 40.0, isUserConfirmed: true), forDeviceUUID: uuidB)

        // Trip 1 with A (uptime 10..13)
        for sec in 0...3 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 10.0 + Double(sec), wallTs: 1_762_060_000 + Double(sec), bmsConnected: true, bmsUUID: uuidA, updateHubBMS: (sec == 0), cellTempC: 25.0).didIngest)
        }
        let pkt1 = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_762_060_005, reason: "manual")!
        f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: 1_762_060_006, monotonicUptime: 15.0, deviceId: nil)

        // Trip 2 starts at uptime 30.0 with B
        for sec in 0...3 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 30.0 + Double(sec), wallTs: 1_762_060_030 + Double(sec), bmsConnected: true, bmsUUID: uuidB, updateHubBMS: (sec == 0), cellTempC: 30.0).didIngest)
        }
        let sid2 = f.hub.currentSessionId!
        XCTAssertNotEqual(sid2, pkt1.sessionId)

        // Delayed A event strictly from Trip 1 (monotonicUptime 12.5 < Trip 2 start 30.0)
        var delayedA = BMSTelemetry(); delayedA.temperaturesC = [77.0]; delayedA.lastUpdatedUptime = 12.5
        f.hub.updateBMSTelemetry(delayedA, connected: true, at: 1_762_060_002.5, monotonicUptime: 12.5, deviceId: uuidA)

        let pkt2 = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_762_060_040, reason: "manual")!
        XCTAssertEqual(pkt2.sessionId, sid2)
        // Trip 2 summary must NOT adopt Trip 1's 77°C delayed telemetry
        XCTAssertEqual(pkt2.summary.maxCellTempC ?? -1, 30.0, accuracy: 1e-6)

        XCTAssertTrue(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt1.sessionId, into: f.store))
        XCTAssertTrue(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt2.sessionId, into: f.store))
        let reloadedStore = RideTripSidecarStore(userDefaults: f.defaults)
        assertBoundMetadata(reloadedStore.metadata(for: pkt1.sessionId), uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
        assertBoundMetadata(reloadedStore.metadata(for: pkt2.sessionId), uuid: uuidB, voltageV: 50.0, capacityAh: 40.0, nominalWh: 2000.0)
    }

    // B01: 原样复现 Codex 的 A 已被观察 -> 正式采样断连 -> 通知延迟 -> 确认 A -> 立即冻结 -> 拒绝绑定
    func testRev5_B01_V3_03e_CodexRepro_SampleDisconnectedBeforeNotification_RefusesBackfill() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let vehUUID = "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"
        var preA = BMSTelemetry(); preA.temperaturesC = [25.0]; preA.lastUpdatedUptime = 100.0
        f.hub.updateBMSTelemetry(preA, connected: true, at: 1_762_070_000, monotonicUptime: 100.0, deviceId: uuidA)

        var activeSid: String?
        for sec in 0...9 {
            let r = feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 101.0 + Double(sec), wallTs: 1_762_070_001 + Double(sec), bmsConnected: true, bmsUUID: uuidA)
            XCTAssertTrue(r.didIngest)
            if activeSid == nil { activeSid = f.hub.currentSessionId }
            XCTAssertEqual(f.hub.currentSessionId, activeSid)
        }
        // Sec 10: vehicle BLE online, BMS disconnected on live sample; intentionally DO NOT send disconnect notification
        let r10 = feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 111.0, wallTs: 1_762_070_011, bmsConnected: false, bmsUUID: nil, stableUUID: vehUUID)
        XCTAssertTrue(r10.didIngest)

        // User confirms A while disconnect notification is still delayed
        XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true), forDeviceUUID: uuidA))
        let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_762_070_012, reason: "manual")!
        XCTAssertEqual(pkt.sessionId, activeSid)
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt.sessionId, into: f.store))
        assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: pkt.sessionId))
    }

    // B02 & B03: 已观察 A，随后正式采样 connected=true 但 UUID=nil 或 UUID 非法 -> 再确认 A 拒绝绑定
    func testRev5_B02_B03_V3_03e_SampleConnectedWithNilOrInvalidUUID_RevokesBackfill() {
        let uuidA = "11111111-1111-1111-1111-111111111111"
        for (tag, badUUID): (String, String?) in [("B02_nil", nil), ("B03_invalid", "not-a-valid-uuid")] {
            let f = makeLiveSchedulerFixture()
            defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

            var preA = BMSTelemetry(); preA.lastUpdatedUptime = 10.0
            f.hub.updateBMSTelemetry(preA, connected: true, at: 1_762_080_000, monotonicUptime: 10.0, deviceId: uuidA)
            for sec in 0...3 {
                XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 11.0 + Double(sec), wallTs: 1_762_080_001 + Double(sec), bmsConnected: true, bmsUUID: uuidA).didIngest)
            }
            // Live sample reports bmsConnected=true with nil or invalid UUID (no notification sent)
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 15.0, wallTs: 1_762_080_005, bmsConnected: true, bmsUUID: badUUID, stableUUID: nil).didIngest)

            XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true), forDeviceUUID: uuidA))
            let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_762_080_006, reason: "manual")!
            XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt.sessionId, into: f.store), "Failed case \(tag)")
            assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: pkt.sessionId))
        }
    }

    // B04 & B09: 离线偏好 / 车辆 BLE 保存配置允许持久化，但禁止给当前行程补录（即使 UUID 与已观察 A 相同）
    func testRev5_B04_B09_V3_03e_OfflineOrVehicleTargetSavePersistsConfigWithoutBackfillingSession() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let vehUUID = "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"
        let profileA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)

        // B04: Observe A -> BMS disconnects (only vehicle BLE online) -> save A as offline preferred
        for sec in 0...2 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 10.0 + Double(sec), wallTs: 1_762_090_000 + Double(sec), bmsConnected: true, bmsUUID: uuidA).didIngest)
        }
        XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 13.0, wallTs: 1_762_090_003, bmsConnected: false, bmsUUID: nil, stableUUID: vehUUID).didIngest)
        let offlineTarget = CustomRideSessionHub.resolveBatteryProfileTarget(onlineBMSDeviceUUID: nil, onlineVehicleBLEDeviceUUID: nil, preferredBMSDeviceUUID: uuidA)
        XCTAssertEqual(offlineTarget, .offlinePreferredBMS(uuidA))
        // Production UI passes allowActiveSessionBackfill: false for non-.onlineBMS targets
        XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profileA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))
        // Profile IS persisted for future rides
        XCTAssertEqual(f.hub.batteryProfile(forDeviceUUID: uuidA), profileA)
        let pktB04 = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_762_090_010, reason: "manual")!
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pktB04.sessionId, into: f.store))
        assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: pktB04.sessionId))

        // B09: Even while A is STILL online & observed, saving with a non-.onlineBMS target (same UUID!) must NOT backfill
        _ = f.hub.setUserConfirmedBatteryProfile(nil, forDeviceUUID: uuidA)
        for sec in 0...2 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 30.0 + Double(sec), wallTs: 1_762_090_030 + Double(sec), bmsConnected: true, bmsUUID: uuidA).didIngest)
        }
        let nonOnlineTarget = CustomBatteryProfileTarget.onlineVehicleBLE(uuidA)
        let isOnlineBMSTarget: Bool = { if case .onlineBMS = nonOnlineTarget { return true }; return false }()
        XCTAssertFalse(isOnlineBMSTarget)
        XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profileA, forDeviceUUID: uuidA, allowActiveSessionBackfill: isOnlineBMSTarget))
        let pktB09 = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_762_090_040, reason: "manual")!
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pktB09.sessionId, into: f.store))
        assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: pktB09.sessionId))
    }

    // B05: 已观察 A，新断连事实之后收到明确更旧的 A 在线事件 -> 不得恢复补录资格
    func testRev5_B05_V3_03e_OlderOnlineEventAfterNewerDisconnect_DoesNotRestoreBackfill() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        for sec in 0...3 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 10.0 + Double(sec), wallTs: 1_762_100_000 + Double(sec), bmsConnected: true, bmsUUID: uuidA).didIngest)
        }
        // Newer disconnect at uptime 20.0
        XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 20.0, wallTs: 1_762_100_010, bmsConnected: false, bmsUUID: nil).didIngest)
        // Older delayed online notification for A at uptime 12.5 (< 20.0)
        var staleA = BMSTelemetry(); staleA.lastUpdatedUptime = 12.5
        f.hub.updateBMSTelemetry(staleA, connected: true, at: 1_762_100_002.5, monotonicUptime: 12.5, deviceId: uuidA)

        XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true), forDeviceUUID: uuidA))
        let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_762_100_015, reason: "manual")!
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt.sessionId, into: f.store))
        assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: pkt.sessionId))
    }

    // B06: A 断连后真实重新连接 A 并再次获得有效在线证据 -> 允许正常补录并绑定
    func testRev5_B06_V3_03e_SameBatteryAReconnectsWithFreshEvidence_AllowsBackfill() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        for sec in 0...2 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 10.0 + Double(sec), wallTs: 1_762_110_000 + Double(sec), bmsConnected: true, bmsUUID: uuidA).didIngest)
        }
        // Disconnect at 15.0
        XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 15.0, wallTs: 1_762_110_005, bmsConnected: false, bmsUUID: nil, updateHubBMS: true).didIngest)
        // Genuine reconnect of same A at 20.0
        XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 20.0, wallTs: 1_762_110_010, bmsConnected: true, bmsUUID: uuidA, updateHubBMS: true).didIngest)
        // Now confirm A -> should backfill cleanly
        XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true), forDeviceUUID: uuidA))

        let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_762_110_012, reason: "manual")!
        XCTAssertTrue(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt.sessionId, into: f.store))
        let reloaded = RideTripSidecarStore(userDefaults: f.defaults).metadata(for: pkt.sessionId)
        assertBoundMetadata(reloaded, uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
    }

    // B07: A 已合法捕获 1000 Wh，随后断连，再修改设备配置为 2000 Wh -> 仍绑定原始 1000 Wh
    func testRev5_B07_V3_03e_CapturedSnapshotImmutableAcrossDisconnectAndConfigEdit() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        _ = f.hub.setUserConfirmedBatteryProfile(CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true), forDeviceUUID: uuidA)
        for sec in 0...3 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 10.0 + Double(sec), wallTs: 1_762_120_000 + Double(sec), bmsConnected: true, bmsUUID: uuidA).didIngest)
        }
        // Disconnect, then edit A's profile to 2000 Wh
        XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 15.0, wallTs: 1_762_120_005, bmsConnected: false, bmsUUID: nil, updateHubBMS: true).didIngest)
        _ = f.hub.setUserConfirmedBatteryProfile(CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 40.0, isUserConfirmed: true), forDeviceUUID: uuidA)

        let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_762_120_010, reason: "manual")!
        XCTAssertTrue(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt.sessionId, into: f.store))
        let reloaded = RideTripSidecarStore(userDefaults: f.defaults).metadata(for: pkt.sessionId)
        assertBoundMetadata(reloaded, uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
    }

    // B08: A 已被观察，切换 B 后又切回 A，再确认 A -> 已有多电池冲突不可被补录覆盖
    func testRev5_B08_V3_03e_ConflictCannotBeOverwrittenByConfirmingA() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let uuidB = "22222222-2222-2222-2222-222222222222"
        for sec in 0...1 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 10.0 + Double(sec), wallTs: 1_762_130_000 + Double(sec), bmsConnected: true, bmsUUID: uuidA).didIngest)
        }
        XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 12.0, wallTs: 1_762_130_002, bmsConnected: true, bmsUUID: uuidB, updateHubBMS: true).didIngest)
        XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 13.0, wallTs: 1_762_130_003, bmsConnected: true, bmsUUID: uuidA, updateHubBMS: true).didIngest)
        // Confirm A after A -> B -> A conflict
        XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true), forDeviceUUID: uuidA))

        let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_762_130_010, reason: "manual")!
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt.sessionId, into: f.store))
        assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: pkt.sessionId))
    }

    // C01: 正式采样、连接状态更新、用户确认配置、冻结、消费并发执行（验证无死锁、无未冻结消费、无跨 sessionId 绑定及确定性最终状态）
    func testRev5_C01_ConcurrentSamplingNotificationsProfileFreezeConsume_InvariantsHold() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let profileA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)
        _ = f.hub.setUserConfirmedBatteryProfile(profileA, forDeviceUUID: uuidA)

        // Phase 1: Deterministic single-session verification before concurrent storm
        for sec in 0...3 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 10.0 + Double(sec), wallTs: 1_762_140_000 + Double(sec), bmsConnected: true, bmsUUID: uuidA).didIngest)
        }
        let detSid = f.hub.currentSessionId!
        // Unfrozen consume MUST fail
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: detSid, into: f.store))
        let detPkt = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_762_140_010, reason: "manual")!
        XCTAssertEqual(detPkt.sessionId, detSid)

        // Phase 2: Concurrent storm across 4 queues (sampling, BMS notifications, profile updates, freeze+consume)
        let resultLock = NSLock()
        var frozenIds: Set<String> = [detPkt.sessionId]
        var consumedIds: [String] = []
        var unfrozenConsumeSucceeded = false

        let group = DispatchGroup()
        let qSample = DispatchQueue(label: "rev5.c01.sample", attributes: .concurrent)
        let qNotify = DispatchQueue(label: "rev5.c01.notify", attributes: .concurrent)
        let qProfile = DispatchQueue(label: "rev5.c01.profile", attributes: .concurrent)
        let qFreeze = DispatchQueue(label: "rev5.c01.freeze", attributes: .concurrent)

        group.enter()
        qSample.async {
            for i in 0..<80 {
                _ = self.feedSchedulerTick(
                    scheduler: f.scheduler,
                    hub: f.hub,
                    uptime: 100.0 + Double(i) * 0.2,
                    wallTs: 1_762_140_100 + Double(i) * 0.2,
                    bmsConnected: true,
                    bmsUUID: uuidA
                )
            }
            group.leave()
        }

        group.enter()
        qNotify.async {
            for i in 0..<60 {
                var tel = BMSTelemetry(); tel.temperaturesC = [30.0]; tel.lastUpdatedUptime = 100.0 + Double(i) * 0.25
                f.hub.updateBMSTelemetry(tel, connected: true, at: 1_762_140_100 + Double(i) * 0.25, monotonicUptime: 100.0 + Double(i) * 0.25, deviceId: uuidA)
            }
            group.leave()
        }

        group.enter()
        qProfile.async {
            for _ in 0..<60 {
                _ = f.hub.setUserConfirmedBatteryProfile(profileA, forDeviceUUID: uuidA, allowActiveSessionBackfill: true)
                _ = f.hub.batteryProfile(forDeviceUUID: uuidA)
            }
            group.leave()
        }

        group.enter()
        qFreeze.async {
            for i in 0..<30 {
                if let liveSid = f.hub.currentSessionId {
                    let wasFrozen = resultLock.withLock { frozenIds.contains(liveSid) }
                    if !wasFrozen {
                        if f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: liveSid, into: f.store) {
                            // Verify it wasn't concurrently frozen before flagging unfrozen success
                            let nowFrozen = resultLock.withLock { frozenIds.contains(liveSid) }
                            if !nowFrozen {
                                resultLock.withLock { unfrozenConsumeSucceeded = true }
                            }
                        }
                    }
                }
                if let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_762_140_200 + Double(i), reason: "manual", bypassMinimumDistance: true) {
                    resultLock.withLock { _ = frozenIds.insert(pkt.sessionId) }
                    if f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt.sessionId, into: f.store) {
                        resultLock.withLock { consumedIds.append(pkt.sessionId) }
                    }
                }
            }
            group.leave()
        }

        XCTAssertEqual(group.wait(timeout: .now() + 8.0), .success, "C01 deadlocked or timed out")
        XCTAssertFalse(unfrozenConsumeSucceeded, "Unfrozen session must never be consumed")

        // Consume the deterministic Trip 1 after concurrent storm -> must still bind A (1000Wh) exactly once
        XCTAssertTrue(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: detPkt.sessionId, into: f.store))
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: detPkt.sessionId, into: f.store))

        let reloaded = RideTripSidecarStore(userDefaults: f.defaults)
        assertBoundMetadata(reloaded.metadata(for: detPkt.sessionId), uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
        // Every consumed session must be a known frozen sessionId and strictly bound to uuidA (1000Wh)
        XCTAssertEqual(Set(consumedIds).count, consumedIds.count, "No duplicate consume allowed")
        for cid in consumedIds {
            XCTAssertTrue(frozenIds.contains(cid))
            assertBoundMetadata(reloaded.metadata(for: cid), uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
        }
    }

    // C02: 交错会话、已冻结待消费、短行程丢弃、resetSession、延迟通知与重复消费组合
    func testRev5_C02_InterleavedLifecycleShortDiscardResetDelayedNotifyAndRepeatConsume() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let uuidB = "22222222-2222-2222-2222-222222222222"
        _ = f.hub.setUserConfirmedBatteryProfile(CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true), forDeviceUUID: uuidA)
        _ = f.hub.setUserConfirmedBatteryProfile(CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 40.0, isUserConfirmed: true), forDeviceUUID: uuidB)

        // 1. Trip A frozen, awaiting async save
        for sec in 0...3 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 10.0 + Double(sec), wallTs: 1_762_150_000 + Double(sec), bmsConnected: true, bmsUUID: uuidA).didIngest)
        }
        let pktA = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_762_150_010, reason: "manual")!

        // 2. Short trip (< minimumArchiveDistanceKm) discarded -> must not disturb pktA
        XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 20.0, wallTs: 1_762_150_020, speedKmh: 0.0, bmsConnected: true, bmsUUID: uuidB).didIngest)
        let shortSid = f.hub.currentSessionId!
        XCTAssertNil(f.hub.freezeAndDetachActiveSessionForArchive(at: 1_762_150_021, reason: "manual", bypassMinimumDistance: false))
        XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: shortSid))

        // 3. Another active session reset via resetSession() -> must not disturb pktA
        XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 25.0, wallTs: 1_762_150_025, bmsConnected: true, bmsUUID: uuidB).didIngest)
        let resetSid = f.hub.currentSessionId!
        f.hub.resetSession()
        XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: resetSid))

        // 4. Trip B runs cleanly; delayed A notification from Trip A (uptime 11.0 < 30.0) arrives -> ignored
        for sec in 0...3 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 30.0 + Double(sec), wallTs: 1_762_150_030 + Double(sec), bmsConnected: true, bmsUUID: uuidB).didIngest)
        }
        var delayedA = BMSTelemetry(); delayedA.lastUpdatedUptime = 11.0
        f.hub.updateBMSTelemetry(delayedA, connected: true, at: 1_762_150_001, monotonicUptime: 11.0, deviceId: uuidA)
        let pktB = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_762_150_040, reason: "manual")!

        // 5. Consume out-of-order (B first, then A), plus repeat consume idempotency
        XCTAssertTrue(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pktB.sessionId, into: f.store))
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pktB.sessionId, into: f.store))
        XCTAssertTrue(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pktA.sessionId, into: f.store))
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pktA.sessionId, into: f.store))

        let reloaded = RideTripSidecarStore(userDefaults: f.defaults)
        assertBoundMetadata(reloaded.metadata(for: pktA.sessionId), uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
        assertBoundMetadata(reloaded.metadata(for: pktB.sessionId), uuid: uuidB, voltageV: 50.0, capacityAh: 40.0, nominalWh: 2000.0)
        assertUnboundMetadata(reloaded.metadata(for: shortSid))
        assertUnboundMetadata(reloaded.metadata(for: resetSid))
    }

    // MARK: - Rev 6 Regressions (V3-03f + V3-03g + Core Clock-Source Boundary: F01-F03, G01-G04, H01)

    // F01: Codex 原样复现 V3-03f（Trip 1 A 1000Wh 冻结 -> Trip 2 14–26s 仅车辆 BLE bmsConnected=false，14.01s 断连通知 -> 禁止继承 A）
    func testRev6_F01_V3_03f_CodexRepro_NewTripDisconnectedFirstFrame_DoesNotInheritPreviousBattery() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let vehUUID = "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"
        _ = f.hub.setUserConfirmedBatteryProfile(
            CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true),
            forDeviceUUID: uuidA
        )

        // Trip 1 (1..13s): confirmed A online
        for s in 1...13 {
            XCTAssertTrue(feedSchedulerTick(
                scheduler: f.scheduler,
                hub: f.hub,
                uptime: Double(s),
                wallTs: 1_763_000_000.0 + Double(s),
                speedKmh: 36.0,
                bmsConnected: true,
                bmsUUID: uuidA,
                stableUUID: vehUUID,
                updateHubBMS: true,
                cellTempC: 25.0
            ).didIngest)
        }
        guard let pkt1 = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_763_000_013.05, reason: "manual") else {
            XCTFail("Expected Trip 1 frozen packet"); return
        }
        XCTAssertTrue(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt1.sessionId, into: f.store))

        // Trip 2 (14..26s): 13 frames vehicle BLE only (bmsConnected=false, onlineBMSDeviceUUID=nil);
        // disconnect notification arrives right after frame 1 at 14.01s.
        for s in 14...26 {
            XCTAssertTrue(feedSchedulerTick(
                scheduler: f.scheduler,
                hub: f.hub,
                uptime: Double(s),
                wallTs: 1_763_000_000.0 + Double(s),
                speedKmh: 36.0,
                bmsConnected: false,
                bmsUUID: nil,
                stableUUID: vehUUID,
                updateHubBMS: false
            ).didIngest)
            if s == 14 {
                f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: 1_763_000_014.01, monotonicUptime: 14.01, deviceId: nil)
            }
        }
        guard let pkt2 = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_763_000_026.05, reason: "manual") else {
            XCTFail("Expected Trip 2 frozen packet"); return
        }
        XCTAssertGreaterThanOrEqual(pkt2.summary.distanceKm, 0.11)
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt2.sessionId, into: f.store))

        let reloaded = RideTripSidecarStore(userDefaults: f.defaults)
        assertBoundMetadata(reloaded.metadata(for: pkt1.sessionId), uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
        assertUnboundMetadata(reloaded.metadata(for: pkt2.sessionId))
    }

    // F02: V3-03f 变体（Trip 2 首帧 bmsConnected=true 但 UUID 非法或缺失 -> 禁止继承上一趟 A）
    func testRev6_F02_V3_03f_NewTripInvalidOrNilUUIDFirstFrame_DoesNotInheritPreviousBattery() {
        let uuidA = "11111111-1111-1111-1111-111111111111"
        let vehUUID = "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"
        for (label, badUUID): (String, String?) in [("invalid", "not-a-uuid"), ("nil", nil)] {
            let f = makeLiveSchedulerFixture()
            defer { f.defaults.removePersistentDomain(forName: f.suiteName) }
            _ = f.hub.setUserConfirmedBatteryProfile(
                CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true),
                forDeviceUUID: uuidA
            )
            for s in 1...13 {
                XCTAssertTrue(feedSchedulerTick(
                    scheduler: f.scheduler, hub: f.hub,
                    uptime: Double(s), wallTs: 1_763_010_000.0 + Double(s),
                    bmsConnected: true, bmsUUID: uuidA, stableUUID: vehUUID, updateHubBMS: true
                ).didIngest)
            }
            let pkt1 = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_763_010_013.05, reason: "manual")!
            XCTAssertTrue(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt1.sessionId, into: f.store))

            for s in 14...18 {
                XCTAssertTrue(feedSchedulerTick(
                    scheduler: f.scheduler, hub: f.hub,
                    uptime: Double(s), wallTs: 1_763_010_000.0 + Double(s),
                    bmsConnected: true, bmsUUID: badUUID, stableUUID: vehUUID, updateHubBMS: false
                ).didIngest)
            }
            let pkt2 = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_763_010_019.0, reason: "manual")!
            XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt2.sessionId, into: f.store), "Case \(label) must not bind")
            assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: pkt2.sessionId))
        }
    }

    // F03: V3-03f 正反向对照（13.99s 断连通知 / 缓存超 5s 过期 -> 未绑定；Trip 2 持续在线 A -> 正常绑定 1000Wh）
    func testRev6_F03_V3_03f_Controls_EarlyDisconnectExpiredCacheAndContinuousOnlineA() {
        let uuidA = "11111111-1111-1111-1111-111111111111"
        let vehUUID = "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)

        // Subcase 1: Disconnect notification arrives at 13.99s before Trip 2 starts
        do {
            let f = makeLiveSchedulerFixture()
            defer { f.defaults.removePersistentDomain(forName: f.suiteName) }
            _ = f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA)
            for s in 1...5 {
                _ = feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: 1_763_020_000.0 + Double(s), bmsConnected: true, bmsUUID: uuidA, stableUUID: vehUUID, updateHubBMS: true)
            }
            _ = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_763_020_005.05, reason: "manual")
            f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: 1_763_020_005.99, monotonicUptime: 5.99, deviceId: nil)
            for s in 6...10 {
                _ = feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: 1_763_020_000.0 + Double(s), bmsConnected: false, bmsUUID: nil, stableUUID: vehUUID)
            }
            let pkt2 = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_763_020_011.0, reason: "manual")!
            XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt2.sessionId, into: f.store))
            assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: pkt2.sessionId))
        }

        // Subcase 2: Cache expired (> 5s gap) before Trip 2 starts
        do {
            let f = makeLiveSchedulerFixture()
            defer { f.defaults.removePersistentDomain(forName: f.suiteName) }
            _ = f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA)
            for s in 1...5 {
                _ = feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: 1_763_021_000.0 + Double(s), bmsConnected: true, bmsUUID: uuidA, stableUUID: vehUUID, updateHubBMS: true)
            }
            _ = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_763_021_005.05, reason: "manual")
            for s in 15...19 {
                _ = feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: 1_763_021_000.0 + Double(s), bmsConnected: false, bmsUUID: nil, stableUUID: vehUUID)
            }
            let pkt2 = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_763_021_020.0, reason: "manual")!
            XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt2.sessionId, into: f.store))
            assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: pkt2.sessionId))
        }

        // Subcase 3: Positive control — Trip 2 continuously online with A binds 1000Wh cleanly
        do {
            let f = makeLiveSchedulerFixture()
            defer { f.defaults.removePersistentDomain(forName: f.suiteName) }
            _ = f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA)
            for s in 1...5 {
                _ = feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: 1_763_022_000.0 + Double(s), bmsConnected: true, bmsUUID: uuidA, stableUUID: vehUUID, updateHubBMS: true)
            }
            let pkt1 = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_763_022_005.05, reason: "manual")!
            XCTAssertTrue(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt1.sessionId, into: f.store))

            for s in 6...10 {
                _ = feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: 1_763_022_000.0 + Double(s), bmsConnected: true, bmsUUID: uuidA, stableUUID: vehUUID, updateHubBMS: false)
            }
            let pkt2 = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_763_022_011.0, reason: "manual")!
            XCTAssertTrue(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt2.sessionId, into: f.store))
            let reloaded = RideTripSidecarStore(userDefaults: f.defaults)
            assertBoundMetadata(reloaded.metadata(for: pkt1.sessionId), uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
            assertBoundMetadata(reloaded.metadata(for: pkt2.sessionId), uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
        }
    }

    // G01: Codex 原样复现 V3-03g（1–13s 未确认 A -> 14s 断连 -> 离线保存 A -> 14.10s 到达旧事件 mono=13.95 -> 禁止补录）
    func testRev6_G01_V3_03g_CodexRepro_DelayedOlderOnlineEventAfterDisconnectAndOfflineSave_RefusesBind() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let vehUUID = "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)

        var preA = BMSTelemetry(); preA.temperaturesC = [25.0]; preA.lastUpdatedUptime = 1.0
        f.hub.updateBMSTelemetry(preA, connected: true, at: 1_763_030_001.0, monotonicUptime: 1.0, deviceId: uuidA)

        // 1..13s: unconfirmed A online
        for s in 1...13 {
            XCTAssertTrue(feedSchedulerTick(
                scheduler: f.scheduler, hub: f.hub,
                uptime: Double(s), wallTs: 1_763_030_000.0 + Double(s),
                speedKmh: 36.0, bmsConnected: true, bmsUUID: uuidA, stableUUID: vehUUID, cellTempC: 25.0
            ).didIngest)
        }
        // 14s: live sample disconnects
        XCTAssertTrue(feedSchedulerTick(
            scheduler: f.scheduler, hub: f.hub,
            uptime: 14.0, wallTs: 1_763_030_014.0,
            speedKmh: 36.0, bmsConnected: false, bmsUUID: nil, stableUUID: vehUUID
        ).didIngest)
        // Offline save A (allowActiveSessionBackfill: false)
        XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))
        // 14.10s: delayed older A notification from 13.95s arrives
        var delayedA = BMSTelemetry(); delayedA.temperaturesC = [26.0]; delayedA.lastUpdatedUptime = 13.95
        f.hub.updateBMSTelemetry(delayedA, connected: true, at: 1_763_030_014.10, monotonicUptime: 13.95, deviceId: uuidA)

        guard let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_763_030_014.20, reason: "manual") else {
            XCTFail("Expected frozen packet"); return
        }
        XCTAssertGreaterThanOrEqual(pkt.summary.distanceKm, 0.12)
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt.sessionId, into: f.store))
        assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: pkt.sessionId))
    }

    // G02: V3-03g 顺序互换（14s 断连 -> 延迟旧事件 13.95s 到达 -> 再保存 A -> 仍禁止补录）
    func testRev6_G02_V3_03g_SwappedOrder_DelayedOlderEventBeforeSave_StillRefusesBind() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)

        for s in 1...5 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: 1_763_040_000.0 + Double(s), bmsConnected: true, bmsUUID: uuidA).didIngest)
        }
        // Disconnect at 10.0
        XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 10.0, wallTs: 1_763_040_010.0, bmsConnected: false, bmsUUID: nil).didIngest)
        // Delayed older event at 9.5 arrives BEFORE save
        var delayedA = BMSTelemetry(); delayedA.temperaturesC = [27.0]; delayedA.lastUpdatedUptime = 9.5
        f.hub.updateBMSTelemetry(delayedA, connected: true, at: 1_763_040_010.10, monotonicUptime: 9.5, deviceId: uuidA)
        // Save A (even with allowActiveSessionBackfill: true, eligibility was revoked at 10.0 and must not be restored by 9.5)
        XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: true))

        let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_763_040_011.0, reason: "manual")!
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt.sessionId, into: f.store))
        assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: pkt.sessionId))
    }

    // G03: V3-03g 真实重连正向对照（14s 断连 -> 离线保存 A -> 15s 真实重连 A -> 允许捕获并绑定 1000Wh）
    func testRev6_G03_V3_03g_GenuineReconnectAfterOfflineSave_BindsCleanly() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)

        for s in 1...5 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: 1_763_050_000.0 + Double(s), bmsConnected: true, bmsUUID: uuidA).didIngest)
        }
        // Disconnect at 10.0
        XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 10.0, wallTs: 1_763_050_010.0, bmsConnected: false, bmsUUID: nil).didIngest)
        // Offline save A
        XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))
        // Genuine fresh reconnect of A at 15.0 (> 10.0)
        var freshA = BMSTelemetry(); freshA.temperaturesC = [29.0]; freshA.lastUpdatedUptime = 15.0
        f.hub.updateBMSTelemetry(freshA, connected: true, at: 1_763_050_015.0, monotonicUptime: 15.0, deviceId: uuidA)

        let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_763_050_016.0, reason: "manual")!
        XCTAssertTrue(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt.sessionId, into: f.store))
        let reloaded = RideTripSidecarStore(userDefaults: f.defaults)
        assertBoundMetadata(reloaded.metadata(for: pkt.sessionId), uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
    }

    // G04: V3-03g 断连后到达另一块电池 B 的迟到同会话事件（13.95s）-> 仍触发多电池冲突并清除已捕获的 A 快照
    func testRev6_G04_V3_03g_DelayedDifferentBatteryBEventAfterDisconnect_TriggersConflictAndClearsA() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let uuidB = "22222222-2222-2222-2222-222222222222"
        _ = f.hub.setUserConfirmedBatteryProfile(CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true), forDeviceUUID: uuidA)

        var preA = BMSTelemetry(); preA.temperaturesC = [25.0]; preA.lastUpdatedUptime = 1.0
        f.hub.updateBMSTelemetry(preA, connected: true, at: 1_763_060_001.0, monotonicUptime: 1.0, deviceId: uuidA)
        for s in 1...13 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: 1_763_060_000.0 + Double(s), bmsConnected: true, bmsUUID: uuidA).didIngest)
        }
        // Disconnect at 14.0
        XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 14.0, wallTs: 1_763_060_014.0, bmsConnected: false, bmsUUID: nil).didIngest)
        // Delayed in-session event from DIFFERENT battery B at 13.95 (< 14.0, >= session start 1.0)
        var delayedB = BMSTelemetry(); delayedB.temperaturesC = [59.0]; delayedB.lastUpdatedUptime = 13.95
        f.hub.updateBMSTelemetry(delayedB, connected: true, at: 1_763_060_014.10, monotonicUptime: 13.95, deviceId: uuidB)

        let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: 1_763_060_014.20, reason: "manual")!
        XCTAssertEqual(pkt.summary.maxCellTempC ?? -1, 59.0, accuracy: 1e-6)
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt.sessionId, into: f.store))
        assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: pkt.sessionId))
    }

    // H01: Core 公共 API 时钟源混用边界（先传仅墙钟 A，再传显式单调时钟 B 61°C -> B 不得被墙钟兜底误丢弃，且触发冲突）
    func testRev6_H01_MixedWallOnlyThenMonotonicUpdate_DoesNotDropNewerMonotonicEvent() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let uuidB = "22222222-2222-2222-2222-222222222222"
        _ = f.hub.setUserConfirmedBatteryProfile(CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true), forDeviceUUID: uuidA)

        for s in 1...13 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: 3000.0 + Double(s), bmsConnected: true, bmsUUID: uuidA, cellTempC: 25.0).didIngest)
        }
        // Wall-clock-only update for A (monotonicUptime == nil, lastUpdatedUptime == nil)
        var wallOnlyA = BMSTelemetry(); wallOnlyA.temperaturesC = [26.0]; wallOnlyA.lastUpdatedUptime = nil
        f.hub.updateBMSTelemetry(wallOnlyA, connected: true, at: 3013.5, monotonicUptime: nil, deviceId: uuidA)

        // Subsequent explicit monotonic update for B (15.0 < 3013.5) MUST be accepted
        var monoB = BMSTelemetry(); monoB.temperaturesC = [61.0]; monoB.lastUpdatedUptime = 15.0
        f.hub.updateBMSTelemetry(monoB, connected: true, at: 3015.0, monotonicUptime: 15.0, deviceId: uuidB)

        let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: 3016.0, reason: "manual")!
        XCTAssertEqual(pkt.summary.maxCellTempC ?? -1, 61.0, accuracy: 1e-6)
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt.sessionId, into: f.store))
        assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: pkt.sessionId))
    }

    // MARK: - Rev 7 Regressions (V3-03g Full Closure: R7-A01..A07, R7-B01..B05, R7-C01..C06, R7-D01..D04)

    // R7-A01: 无 BMS 开跑 -> 14s 断连 -> 离线保存 A -> 14.10s 到达旧事件 mono=13.95 -> 拒绝绑定，配置保留
    func testRev7_A01_FirstLateAfterDisconnectedRide_RefusesBind() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let vehUUID = "33333333-3333-3333-3333-333333333333"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)
        let wall = 1_764_000_000.0

        for s in 1...13 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: wall + Double(s), bmsConnected: false, bmsUUID: nil, stableUUID: vehUUID).didIngest)
        }
        let sid = f.hub.currentSessionId!
        XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 14.0, wallTs: wall + 14.0, bmsConnected: false, bmsUUID: nil, stableUUID: vehUUID).didIngest)
        XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))
        XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid))

        var lateA = BMSTelemetry(); lateA.temperaturesC = [25.0]; lateA.lastUpdatedUptime = 13.95
        f.hub.updateBMSTelemetry(lateA, connected: true, at: wall + 14.10, monotonicUptime: 13.95, deviceId: uuidA)

        let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 16.0, reason: "manual")!
        XCTAssertEqual(pkt.sessionId, sid)
        XCTAssertEqual(f.hub.batteryProfile(forDeviceUUID: uuidA), profA)
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
        assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid))
    }

    // R7-A02: 无 BMS 开跑 -> 14s bmsConnected=true 但 UUID 非法 -> 离线保存 A -> 迟到旧事件 13.95 -> 拒绝绑定
    func testRev7_A02_DelayedOlderEventAfterInvalidUUID_RefusesBind() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let vehUUID = "33333333-3333-3333-3333-333333333333"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)
        let wall = 1_764_010_000.0

        for s in 1...13 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: wall + Double(s), bmsConnected: false, bmsUUID: nil, stableUUID: vehUUID).didIngest)
        }
        let sid = f.hub.currentSessionId!
        XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 14.0, wallTs: wall + 14.0, bmsConnected: true, bmsUUID: "bad", stableUUID: vehUUID).didIngest)
        XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))

        var lateA = BMSTelemetry(); lateA.temperaturesC = [25.0]; lateA.lastUpdatedUptime = 13.95
        f.hub.updateBMSTelemetry(lateA, connected: true, at: wall + 14.10, monotonicUptime: 13.95, deviceId: uuidA)

        let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 16.0, reason: "manual")!
        XCTAssertEqual(pkt.sessionId, sid)
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
        assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid))
    }

    // R7-A03: 无 BMS 开跑 -> 14s 采样断连 + 14.01s 显式断连通知 -> 离线保存 A -> 迟到旧事件 13.95 -> 拒绝绑定
    func testRev7_A03_FirstLateWithExplicitDisconnectNotification_RefusesBind() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let vehUUID = "33333333-3333-3333-3333-333333333333"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)
        let wall = 1_764_020_000.0

        for s in 1...14 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: wall + Double(s), bmsConnected: false, bmsUUID: nil, stableUUID: vehUUID).didIngest)
        }
        let sid = f.hub.currentSessionId!
        f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 14.01, monotonicUptime: 14.01, deviceId: nil)
        XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))

        var lateA = BMSTelemetry(); lateA.temperaturesC = [25.0]; lateA.lastUpdatedUptime = 13.95
        f.hub.updateBMSTelemetry(lateA, connected: true, at: wall + 14.10, monotonicUptime: 13.95, deviceId: uuidA)

        let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 16.0, reason: "manual")!
        XCTAssertEqual(pkt.sessionId, sid)
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
        assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid))
    }

    // R7-A04: 无 BMS 开跑 -> 14s 断连 -> 14.02s 先到旧事件 13.95 -> 再保存 A（含 allowActiveSessionBackfill=true）-> 拒绝绑定
    func testRev7_A04_FirstLateBeforeOfflineSave_RefusesBind() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let vehUUID = "33333333-3333-3333-3333-333333333333"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)
        let wall = 1_764_030_000.0

        for s in 1...14 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: wall + Double(s), bmsConnected: false, bmsUUID: nil, stableUUID: vehUUID).didIngest)
        }
        let sid = f.hub.currentSessionId!
        var lateA = BMSTelemetry(); lateA.temperaturesC = [25.0]; lateA.lastUpdatedUptime = 13.95
        f.hub.updateBMSTelemetry(lateA, connected: true, at: wall + 14.02, monotonicUptime: 13.95, deviceId: uuidA)
        XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: true))
        XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid))

        let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 16.0, reason: "manual")!
        XCTAssertEqual(pkt.sessionId, sid)
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
        assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid))
    }

    // R7-A05: 正向对照：无 BMS 开跑 -> 14s 断连 -> 离线保存 A -> 14.10s 真实新重连 A -> 允许捕获并绑定 1000Wh
    func testRev7_A05_GenuineFreshReconnectAfterDisconnectedRide_BindsCleanly() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let vehUUID = "33333333-3333-3333-3333-333333333333"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)
        let wall = 1_764_040_000.0

        for s in 1...14 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: wall + Double(s), bmsConnected: false, bmsUUID: nil, stableUUID: vehUUID).didIngest)
        }
        let sid = f.hub.currentSessionId!
        XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))

        var freshA = BMSTelemetry(); freshA.temperaturesC = [28.0]; freshA.lastUpdatedUptime = 14.10
        f.hub.updateBMSTelemetry(freshA, connected: true, at: wall + 14.10, monotonicUptime: 14.10, deviceId: uuidA)

        let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 16.0, reason: "manual")!
        XCTAssertEqual(pkt.sessionId, sid)
        XCTAssertTrue(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
        let reloaded = RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid)
        assertBoundMetadata(reloaded, uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
    }

    // R7-A06: 无 BMS 开跑 -> 14.01s 首次上线 A -> 14.02s 断连 -> 离线保存 A -> 14.03s 迟到旧事件 14.015 -> 拒绝绑定
    func testRev7_A06_FirstSeenAThenDisconnectThenOlderA_RefusesBind() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let vehUUID = "33333333-3333-3333-3333-333333333333"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)
        let wall = 1_764_050_000.0

        for s in 1...13 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: wall + Double(s), bmsConnected: false, bmsUUID: nil, stableUUID: vehUUID).didIngest)
        }
        let sid = f.hub.currentSessionId!
        var firstA = BMSTelemetry(); firstA.temperaturesC = [25.0]; firstA.lastUpdatedUptime = 14.01
        f.hub.updateBMSTelemetry(firstA, connected: true, at: wall + 14.01, monotonicUptime: 14.01, deviceId: uuidA)
        f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 14.02, monotonicUptime: 14.02, deviceId: nil)
        XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))

        var olderA = BMSTelemetry(); olderA.temperaturesC = [26.0]; olderA.lastUpdatedUptime = 14.015
        f.hub.updateBMSTelemetry(olderA, connected: true, at: wall + 14.03, monotonicUptime: 14.015, deviceId: uuidA)

        let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 16.0, reason: "manual")!
        XCTAssertEqual(pkt.sessionId, sid)
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
        assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid))
    }

    // R7-A07: 会话开始采纳上一趟新鲜 A 缓存（allowSnapshotCapture=false）且本趟断连 -> 迟到旧 A 拒绝绑定，新 B 触发冲突拒绝绑定
    func testRev7_A07_PreSessionCacheAdoptDoesNotBypassRevocationOrBind() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let uuidB = "22222222-2222-2222-2222-222222222222"
        let vehUUID = "33333333-3333-3333-3333-333333333333"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)
        let profB = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 40.0, isUserConfirmed: true)
        let wall = 1_764_060_000.0

        _ = f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA)
        _ = f.hub.setUserConfirmedBatteryProfile(profB, forDeviceUUID: uuidB)

        // Fresh pre-session A cache at uptime 10.0
        var preA = BMSTelemetry(); preA.temperaturesC = [44.0]; preA.lastUpdatedUptime = 10.0
        f.hub.updateBMSTelemetry(preA, connected: true, at: wall + 10.0, monotonicUptime: 10.0, deviceId: uuidA)
        XCTAssertNil(f.hub.currentSessionId)

        // New session starts at 11.0 with bmsConnected=false -> adopts A for conflict only, and immediately revokes at 11.0
        for s in 11...14 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: wall + Double(s), bmsConnected: false, bmsUUID: nil, stableUUID: vehUUID).didIngest)
        }
        let sid = f.hub.currentSessionId!
        XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid))

        // Delayed older A (13.95 < 14.0) cannot restore or bind
        var lateA = BMSTelemetry(); lateA.temperaturesC = [45.0]; lateA.lastUpdatedUptime = 13.95
        f.hub.updateBMSTelemetry(lateA, connected: true, at: wall + 14.05, monotonicUptime: 13.95, deviceId: uuidA)
        XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid))

        // Even if fresh B arrives at 15.0, pre-session adopted A + B triggers multi-BMS conflict
        var freshB = BMSTelemetry(); freshB.temperaturesC = [52.0]; freshB.lastUpdatedUptime = 15.0
        f.hub.updateBMSTelemetry(freshB, connected: true, at: wall + 15.0, monotonicUptime: 15.0, deviceId: uuidB)

        let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 16.0, reason: "manual")!
        XCTAssertEqual(pkt.sessionId, sid)
        XCTAssertEqual(pkt.summary.maxCellTempC ?? -1, 52.0, accuracy: 1e-6)
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
        assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid))
    }

    // R7-B01: 同时戳断连优先（14.0 断连 -> 离线保存 A -> 14.0 同时间戳在线 A -> 断连优先，拒绝绑定）
    func testRev7_B01_EqualTimestampDisconnectThenOnlineA_RevocationWins() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let vehUUID = "33333333-3333-3333-3333-333333333333"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)
        let wall = 1_764_070_000.0

        for s in 1...13 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: wall + Double(s), bmsConnected: true, bmsUUID: uuidA, stableUUID: vehUUID).didIngest)
        }
        let sid = f.hub.currentSessionId!
        XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 14.0, wallTs: wall + 14.0, bmsConnected: false, bmsUUID: nil, stableUUID: vehUUID).didIngest)
        XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))

        var eqA = BMSTelemetry(); eqA.temperaturesC = [25.0]; eqA.lastUpdatedUptime = 14.0
        f.hub.updateBMSTelemetry(eqA, connected: true, at: wall + 14.10, monotonicUptime: 14.0, deviceId: uuidA)

        let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 16.0, reason: "manual")!
        XCTAssertEqual(pkt.sessionId, sid)
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
        assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid))
    }

    // R7-B02: 同时戳先在线后断连（14.0 在线 A -> 14.0 同时间戳断连 -> 再确认 A -> 断连优先，拒绝补录）
    func testRev7_B02_EqualTimestampOnlineAThenDisconnect_RevocationWins() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)
        let wall = 1_764_080_000.0

        for s in 1...14 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: wall + Double(s), bmsConnected: true, bmsUUID: uuidA).didIngest)
        }
        let sid = f.hub.currentSessionId!
        // Same timestamp 14.0 disconnect notification
        f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 14.0, monotonicUptime: 14.0, deviceId: nil)
        XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: true))

        let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 16.0, reason: "manual")!
        XCTAssertEqual(pkt.sessionId, sid)
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
        assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid))
    }

    // R7-B03: 同时戳重复在线 A（14.0 在线 A -> 14.0 再次在线 A）-> 不误拒、不误冲突、正常绑定
    func testRev7_B03_EqualTimestampRepeatedOnlineA_NoFalseConflictAndBinds() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)
        let wall = 1_764_090_000.0

        for s in 1...14 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: wall + Double(s), bmsConnected: true, bmsUUID: uuidA).didIngest)
        }
        let sid = f.hub.currentSessionId!
        XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))
        // Repeated online A at same monotonic timestamp 14.0 (not revoked!)
        var repeatA = BMSTelemetry(); repeatA.temperaturesC = [27.0]; repeatA.lastUpdatedUptime = 14.0
        f.hub.updateBMSTelemetry(repeatA, connected: true, at: wall + 14.0, monotonicUptime: 14.0, deviceId: uuidA)

        let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 16.0, reason: "manual")!
        XCTAssertEqual(pkt.sessionId, sid)
        XCTAssertTrue(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
        let reloaded = RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid)
        assertBoundMetadata(reloaded, uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
    }

    // R7-B04: 同时戳不同电池 B（已确认 A 在线 -> 14.0 断连 -> 14.0 同时间戳 B 61°C -> 保留 61°C 摘要，触发多电池冲突）
    func testRev7_B04_EqualTimestampDifferentBatteryB_StillTriggersMultiBMSConflict() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let uuidB = "22222222-2222-2222-2222-222222222222"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)
        let wall = 1_764_100_000.0

        _ = f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA)
        for s in 1...13 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: wall + Double(s), bmsConnected: true, bmsUUID: uuidA, cellTempC: 25.0).didIngest)
        }
        let sid = f.hub.currentSessionId!
        XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 14.0, wallTs: wall + 14.0, bmsConnected: false, bmsUUID: nil).didIngest)

        var eqB = BMSTelemetry(); eqB.temperaturesC = [61.0]; eqB.lastUpdatedUptime = 14.0
        f.hub.updateBMSTelemetry(eqB, connected: true, at: wall + 14.05, monotonicUptime: 14.0, deviceId: uuidB)

        let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 16.0, reason: "manual")!
        XCTAssertEqual(pkt.sessionId, sid)
        XCTAssertEqual(pkt.summary.maxCellTempC ?? -1, 61.0, accuracy: 1e-6)
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
        assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid))
    }

    // R7-B05: 严格更新正对照（14.0 断连 -> 离线保存 A -> 14.001 严格更新在线 A -> 恢复资格并绑定 1000Wh）
    func testRev7_B05_StrictlyNewerOnlineAAfterDisconnect_RestoresAndBinds() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)
        let wall = 1_764_110_000.0

        for s in 1...13 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: wall + Double(s), bmsConnected: true, bmsUUID: uuidA).didIngest)
        }
        let sid = f.hub.currentSessionId!
        XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 14.0, wallTs: wall + 14.0, bmsConnected: false, bmsUUID: nil).didIngest)
        XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))

        var newerA = BMSTelemetry(); newerA.temperaturesC = [26.0]; newerA.lastUpdatedUptime = 14.001
        f.hub.updateBMSTelemetry(newerA, connected: true, at: wall + 14.001, monotonicUptime: 14.001, deviceId: uuidA)

        let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 16.0, reason: "manual")!
        XCTAssertEqual(pkt.sessionId, sid)
        XCTAssertTrue(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
        let reloaded = RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid)
        assertBoundMetadata(reloaded, uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
    }

    // R7-C01: 单调时钟断连后收到仅墙钟旧事件（monotonicUptime=nil, at=W+13.95）-> 拒绝恢复与绑定
    func testRev7_C01_WallOnlyOlderOnlineAfterMonotonicDisconnect_RefusesBind() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)
        let wall = 1_764_120_000.0

        for s in 1...13 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: wall + Double(s), bmsConnected: true, bmsUUID: uuidA).didIngest)
        }
        let sid = f.hub.currentSessionId!
        XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 14.0, wallTs: wall + 14.0, bmsConnected: false, bmsUUID: nil).didIngest)
        XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))

        var wallOnlyA = BMSTelemetry(); wallOnlyA.temperaturesC = [25.0]; wallOnlyA.lastUpdatedUptime = nil
        f.hub.updateBMSTelemetry(wallOnlyA, connected: true, at: wall + 13.95, monotonicUptime: nil, deviceId: uuidA)

        let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 16.0, reason: "manual")!
        XCTAssertEqual(pkt.sessionId, sid)
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
        assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid))
    }

    // R7-C02: 单调时钟断连后收到仅墙钟“看似更新”事件（monotonicUptime=nil, at=W+14.50）-> 时钟源不可比，拒绝恢复与绑定
    func testRev7_C02_WallOnlyNewerLookingOnlineAfterMonotonicDisconnect_RefusesBind() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)
        let wall = 1_764_130_000.0

        for s in 1...13 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: wall + Double(s), bmsConnected: true, bmsUUID: uuidA).didIngest)
        }
        let sid = f.hub.currentSessionId!
        XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 14.0, wallTs: wall + 14.0, bmsConnected: false, bmsUUID: nil).didIngest)
        XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))

        var wallOnlyNewer = BMSTelemetry(); wallOnlyNewer.temperaturesC = [25.0]; wallOnlyNewer.lastUpdatedUptime = nil
        f.hub.updateBMSTelemetry(wallOnlyNewer, connected: true, at: wall + 14.50, monotonicUptime: nil, deviceId: uuidA)

        let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 16.0, reason: "manual")!
        XCTAssertEqual(pkt.sessionId, sid)
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
        assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid))
    }

    // R7-C03: 仅墙钟断连后的同源排序与跨源隔离（<= revWall 拒绝、无墙钟仅单调拒绝、> revWall 恢复并绑定）
    func testRev7_C03_WallOnlyDisconnectOrderingAndClockIsolation() {
        let suiteName = "ninebotdash.test.rev7.c03.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)
        let store = RideTripSidecarStore(userDefaults: defaults)
        let coord = RideSessionBatterySnapshotCoordinator()
        let wall = 1_764_140_000.0

        // Wall-only revocation at W+14.0
        coord.revokeBackfillEligibility(sessionId: "wallSess", eventUptime: nil, wallTimestamp: wall + 14.0)
        // Older wall-only -> refused
        coord.recordObservedTarget(sessionId: "wallSess", target: .onlineBMS(uuidA), confirmedProfile: profA, eventUptime: nil, wallTimestamp: wall + 13.95)
        XCTAssertNil(coord.pendingSnapshot(forSessionId: "wallSess"))
        // Equal wall-only -> refused (revocation wins)
        coord.recordObservedTarget(sessionId: "wallSess", target: .onlineBMS(uuidA), confirmedProfile: profA, eventUptime: nil, wallTimestamp: wall + 14.0)
        XCTAssertNil(coord.pendingSnapshot(forSessionId: "wallSess"))
        // Monotonic-only without wall -> incomparable, refused
        coord.recordObservedTarget(sessionId: "wallSess", target: .onlineBMS(uuidA), confirmedProfile: profA, eventUptime: 15.0, wallTimestamp: nil)
        XCTAssertNil(coord.pendingSnapshot(forSessionId: "wallSess"))
        // Strictly newer wall-only -> restores and captures
        coord.recordObservedTarget(sessionId: "wallSess", target: .onlineBMS(uuidA), confirmedProfile: profA, eventUptime: nil, wallTimestamp: wall + 14.5)
        XCTAssertNotNil(coord.pendingSnapshot(forSessionId: "wallSess"))

        coord.freezeSession(sessionId: "wallSess")
        XCTAssertTrue(coord.consumeAndBindIfEligible(sessionId: "wallSess", into: store))
        assertBoundMetadata(RideTripSidecarStore(userDefaults: defaults).metadata(for: "wallSess"), uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
    }

    // R7-C04: H01 对照保持（仅墙钟 A 后收到显式单调 B 61°C -> B 不被丢弃、保留 61°C、触发多电池冲突）
    func testRev7_C04_WallOnlyThenMonotonicDifferentBattery_H01ControlPreserved() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let uuidB = "22222222-2222-2222-2222-222222222222"
        _ = f.hub.setUserConfirmedBatteryProfile(CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true), forDeviceUUID: uuidA)

        for s in 1...13 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: 3000.0 + Double(s), bmsConnected: true, bmsUUID: uuidA, cellTempC: 25.0).didIngest)
        }
        var wallOnlyA = BMSTelemetry(); wallOnlyA.temperaturesC = [26.0]; wallOnlyA.lastUpdatedUptime = nil
        f.hub.updateBMSTelemetry(wallOnlyA, connected: true, at: 3013.5, monotonicUptime: nil, deviceId: uuidA)

        var monoB = BMSTelemetry(); monoB.temperaturesC = [61.0]; monoB.lastUpdatedUptime = 15.0
        f.hub.updateBMSTelemetry(monoB, connected: true, at: 3015.0, monotonicUptime: 15.0, deviceId: uuidB)

        let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: 3016.0, reason: "manual")!
        XCTAssertEqual(pkt.summary.maxCellTempC ?? -1, 61.0, accuracy: 1e-6)
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt.sessionId, into: f.store))
        assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: pkt.sessionId))
    }

    // R7-C05: 非法非有限时间戳（NaN / +Inf / -Inf）禁止绕过断连撤销、禁止污染水位，且不掩盖跨电池冲突
    func testRev7_C05_NonFiniteTimestampsNeverBypassRevocationOrPolluteWatermarks() {
        let uuidA = "11111111-1111-1111-1111-111111111111"
        let uuidB = "22222222-2222-2222-2222-222222222222"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)
        let wall = 1_764_150_000.0

        // Subcase 1: NaN / +Inf / -Inf on same battery A after disconnect must NOT bind
        do {
            let f = makeLiveSchedulerFixture()
            defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

            for s in 1...13 {
                XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: wall + Double(s), bmsConnected: false, bmsUUID: nil).didIngest)
            }
            let sid = f.hub.currentSessionId!
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 14.0, wallTs: wall + 14.0, bmsConnected: false, bmsUUID: nil).didIngest)
            XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))

            for badClock: Double in [.nan, .infinity, -.infinity] {
                var badTel = BMSTelemetry(); badTel.temperaturesC = [25.0]; badTel.lastUpdatedUptime = badClock
                f.hub.updateBMSTelemetry(badTel, connected: true, at: wall + 14.5, monotonicUptime: badClock, deviceId: uuidA)
                f.hub.updateBMSTelemetry(badTel, connected: true, at: badClock, monotonicUptime: 15.0, deviceId: uuidA)
            }
            XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid))

            let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 16.0, reason: "manual")!
            XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
            assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid))
        }

        // Subcase 2: Non-finite timestamp carrying different battery B still marks multi-BMS conflict
        do {
            let f = makeLiveSchedulerFixture()
            defer { f.defaults.removePersistentDomain(forName: f.suiteName) }
            _ = f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA)
            for s in 1...5 {
                XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: wall + Double(s), bmsConnected: true, bmsUUID: uuidA).didIngest)
            }
            let sid = f.hub.currentSessionId!
            var nanB = BMSTelemetry(); nanB.lastUpdatedUptime = .nan
            f.hub.updateBMSTelemetry(nanB, connected: true, at: wall + 6.0, monotonicUptime: .nan, deviceId: uuidB)

            let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 10.0, reason: "manual")!
            XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
            assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid))
        }
    }

    // R7-C06: 非法时间戳被拒后，后续有效更新单调事件（14.1 > 14.0）仍可正常恢复并绑定 1000Wh
    func testRev7_C06_ValidFreshOnlineAfterRejectedNonFinite_RestoresAndBinds() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)
        let wall = 1_764_160_000.0

        for s in 1...14 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: wall + Double(s), bmsConnected: false, bmsUUID: nil).didIngest)
        }
        let sid = f.hub.currentSessionId!
        XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))

        // Invalid NaN / +Inf attempts rejected without corrupting watermarks
        for badClock: Double in [.nan, .infinity, -.infinity] {
            var badTel = BMSTelemetry(); badTel.lastUpdatedUptime = badClock
            f.hub.updateBMSTelemetry(badTel, connected: true, at: wall + 14.05, monotonicUptime: badClock, deviceId: uuidA)
        }
        XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid))

        // Valid fresh monotonic online A at 14.10 (> 14.0) restores and binds cleanly
        var freshA = BMSTelemetry(); freshA.temperaturesC = [27.0]; freshA.lastUpdatedUptime = 14.10
        f.hub.updateBMSTelemetry(freshA, connected: true, at: wall + 14.10, monotonicUptime: 14.10, deviceId: uuidA)

        let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 16.0, reason: "manual")!
        XCTAssertTrue(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
        let reloaded = RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid)
        assertBoundMetadata(reloaded, uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
    }

    // R7-D01: 并发撤销、延迟旧通知、新鲜重连、配置保存、冻结与消费压测（无死锁、无未冻结消费、无重复消费）
    func testRev7_D01_ConcurrentRevokeLateOnlineProfileFreezeConsume_NoDeadlockOrLeak() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)
        let wall = 1_764_170_000.0

        let resultLock = NSLock()
        var frozenIds: Set<String> = []
        var consumedIds: [String] = []
        var unfrozenConsumeHit = false

        let group = DispatchGroup()
        let qSample = DispatchQueue(label: "rev7.d01.sample", attributes: .concurrent)
        let qNotify = DispatchQueue(label: "rev7.d01.notify", attributes: .concurrent)
        let qProfile = DispatchQueue(label: "rev7.d01.profile", attributes: .concurrent)
        let qFreeze = DispatchQueue(label: "rev7.d01.freeze", attributes: .concurrent)

        group.enter()
        qSample.async {
            for i in 0..<80 {
                let connected = (i % 3 != 0)
                _ = self.feedSchedulerTick(
                    scheduler: f.scheduler, hub: f.hub,
                    uptime: 100.0 + Double(i) * 0.2, wallTs: wall + Double(i) * 0.2,
                    bmsConnected: connected, bmsUUID: connected ? uuidA : nil
                )
            }
            group.leave()
        }

        group.enter()
        qNotify.async {
            for i in 0..<60 {
                let isLate = (i % 2 == 0)
                let mono: Double? = (i % 5 == 0) ? nil : (isLate ? 99.5 : 100.0 + Double(i) * 0.25)
                var tel = BMSTelemetry(); tel.lastUpdatedUptime = mono; tel.temperaturesC = [28.0]
                f.hub.updateBMSTelemetry(tel, connected: (i % 4 != 0), at: wall + Double(i) * 0.25, monotonicUptime: mono, deviceId: (i % 4 != 0) ? uuidA : nil)
            }
            group.leave()
        }

        group.enter()
        qProfile.async {
            for i in 0..<60 {
                _ = f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: (i % 2 == 0))
                _ = f.hub.batteryProfile(forDeviceUUID: uuidA)
            }
            group.leave()
        }

        group.enter()
        qFreeze.async {
            for i in 0..<30 {
                if let liveSid = f.hub.currentSessionId {
                    let wasFrozen = resultLock.withLock { frozenIds.contains(liveSid) }
                    if !wasFrozen, f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: liveSid, into: f.store) {
                        let nowFrozen = resultLock.withLock { frozenIds.contains(liveSid) }
                        if !nowFrozen { resultLock.withLock { unfrozenConsumeHit = true } }
                    }
                }
                if let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 200.0 + Double(i), reason: "manual", bypassMinimumDistance: true) {
                    resultLock.withLock { _ = frozenIds.insert(pkt.sessionId) }
                    if f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt.sessionId, into: f.store) {
                        resultLock.withLock { consumedIds.append(pkt.sessionId) }
                    }
                }
            }
            group.leave()
        }

        XCTAssertEqual(group.wait(timeout: .now() + 8.0), .success, "R7-D01 deadlocked or timed out")
        XCTAssertFalse(unfrozenConsumeHit, "Unfrozen session must never be consumed")
        XCTAssertEqual(Set(consumedIds).count, consumedIds.count, "No duplicate consume allowed")

        let reloaded = RideTripSidecarStore(userDefaults: f.defaults)
        for cid in consumedIds {
            XCTAssertTrue(frozenIds.contains(cid))
            assertBoundMetadata(reloaded.metadata(for: cid), uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
        }
    }

    // R7-D02: 仅撤销空状态会话的 resetSession / 短行程丢弃 / 正常冻结生命周期隔离（不干扰先前已冻结待消费行程）
    func testRev7_D02_RevokedEmptySessionResetShortDiscardAndFrozenIsolation() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)
        let wall = 1_764_180_000.0

        _ = f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA)
        // Session 1: confirmed A, frozen awaiting async save
        for s in 1...4 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: wall + Double(s), bmsConnected: true, bmsUUID: uuidA).didIngest)
        }
        let pkt1 = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 5.0, reason: "manual")!

        // Session 2: revoked-only empty state -> resetSession()
        XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 10.0, wallTs: wall + 10.0, bmsConnected: false, bmsUUID: nil).didIngest)
        let resetSid = f.hub.currentSessionId!
        f.hub.resetSession()

        // Session 3: revoked-only short trip -> discarded
        XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 20.0, wallTs: wall + 20.0, speedKmh: 0.0, bmsConnected: false, bmsUUID: nil).didIngest)
        let shortSid = f.hub.currentSessionId!
        XCTAssertNil(f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 21.0, reason: "manual", bypassMinimumDistance: false))

        // Session 4: revoked-only normal distance -> frozen -> unbound
        for s in 30...34 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: wall + Double(s), bmsConnected: false, bmsUUID: nil).didIngest)
        }
        let pkt4 = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 35.0, reason: "manual")!

        XCTAssertTrue(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt1.sessionId, into: f.store))
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt1.sessionId, into: f.store))
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: resetSid, into: f.store))
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: shortSid, into: f.store))
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt4.sessionId, into: f.store))

        let reloaded = RideTripSidecarStore(userDefaults: f.defaults)
        assertBoundMetadata(reloaded.metadata(for: pkt1.sessionId), uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
        assertUnboundMetadata(reloaded.metadata(for: resetSid))
        assertUnboundMetadata(reloaded.metadata(for: shortSid))
        assertUnboundMetadata(reloaded.metadata(for: pkt4.sessionId))
    }

    // R7-D03: maxTrackedSessions 淘汰边界：大量仅撤销未冻结会话优先于已冻结待消费会话被淘汰，且重复撤销不重复入队
    func testRev7_D03_RevokedEmptySessionsEvictBeforeFrozenSessionsUnderMaxTracked() {
        let suiteName = "ninebotdash.test.rev7.d03.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)
        let store = RideTripSidecarStore(userDefaults: defaults)
        let coord = RideSessionBatterySnapshotCoordinator(maxTrackedSessions: 8)

        // 1 frozen session awaiting async save
        coord.recordObservedTarget(sessionId: "frozenA", target: .onlineBMS(uuidA), confirmedProfile: profA, eventUptime: 1.0)
        coord.freezeSession(sessionId: "frozenA")

        // 12 revoked-only unfrozen sessions (each revoked multiple times to ensure no duplicate sessionOrder entries)
        for i in 1...12 {
            let sid = "revoked-\(i)"
            coord.revokeBackfillEligibility(sessionId: sid, eventUptime: Double(i))
            coord.revokeBackfillEligibility(sessionId: sid, eventUptime: Double(i) + 0.5)
        }

        // Frozen session MUST survive eviction and bind cleanly
        XCTAssertTrue(coord.consumeAndBindIfEligible(sessionId: "frozenA", into: store))
        XCTAssertFalse(coord.consumeAndBindIfEligible(sessionId: "frozenA", into: store))
        assertBoundMetadata(RideTripSidecarStore(userDefaults: defaults).metadata(for: "frozenA"), uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
    }

    // R7-D04: Codex staleDifferent 回归（1..13s A -> 14s 断连 -> 离线保存 A -> 14.1s 迟到不同电池 B 13.95/61°C -> 15s 新鲜 A -> 仍保留 61°C 与多电池冲突）
    func testRev7_D04_StaleDifferentBatteryThenFreshOnlineA_RemainsConflicted() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let uuidB = "22222222-2222-2222-2222-222222222222"
        let vehUUID = "33333333-3333-3333-3333-333333333333"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)
        let wall = 1_764_190_000.0

        for s in 1...13 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: wall + Double(s), bmsConnected: true, bmsUUID: uuidA, stableUUID: vehUUID, cellTempC: 25.0).didIngest)
        }
        let sid = f.hub.currentSessionId!
        XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 14.0, wallTs: wall + 14.0, bmsConnected: false, bmsUUID: nil, stableUUID: vehUUID).didIngest)
        XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))

        var lateB = BMSTelemetry(); lateB.temperaturesC = [61.0]; lateB.lastUpdatedUptime = 13.95
        f.hub.updateBMSTelemetry(lateB, connected: true, at: wall + 14.10, monotonicUptime: 13.95, deviceId: uuidB)

        // Fresh A resumes at 15.0 -> multi-BMS conflict must remain permanent
        XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 15.0, wallTs: wall + 15.0, bmsConnected: true, bmsUUID: uuidA, stableUUID: vehUUID, cellTempC: 26.0).didIngest)

        let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 16.0, reason: "manual")!
        XCTAssertEqual(pkt.sessionId, sid)
        XCTAssertEqual(pkt.summary.maxCellTempC ?? -1, 61.0, accuracy: 1e-6)
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
        assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid))
    }

    // MARK: - Rev 7 P1 回归：双时钟断连 + 仅墙钟二次断连后，迟到双时钟/缺失可比时钟/墙钟跳变/冲突与冻结幂等

    func testRev7P1_DualClockDisconnectThenWallOnlyDisconnect_Late15sAnd16sRefuseBind_16_1sBinds() {
        let uuidA = "11111111-1111-1111-1111-111111111111"
        let vehUUID = "33333333-3333-3333-3333-333333333333"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)
        let wall = 1_764_200_000.0

        func runScenario(onlineMono: TimeInterval, onlineWall: TimeInterval, expectBind: Bool) {
            let f = makeLiveSchedulerFixture()
            defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

            for s in 1...14 {
                XCTAssertTrue(feedSchedulerTick(
                    scheduler: f.scheduler,
                    hub: f.hub,
                    uptime: Double(s),
                    wallTs: wall + Double(s),
                    bmsConnected: false,
                    bmsUUID: nil,
                    stableUUID: vehUUID
                ).didIngest)
            }
            let sid = f.hub.currentSessionId!

            // Second disconnect at t=16s carrying wall clock only (monotonicUptime = nil)
            f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 16.0, monotonicUptime: nil, deviceId: nil)
            XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))
            XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid))

            // Deliver dual-clock online A frame
            var telA = BMSTelemetry()
            telA.temperaturesC = [26.0]
            telA.lastUpdatedUptime = onlineMono
            f.hub.updateBMSTelemetry(telA, connected: true, at: onlineWall, monotonicUptime: onlineMono, captureWallTimestamp: onlineWall, deviceId: uuidA)
            if expectBind {
                XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid))
                XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: onlineMono, wallTs: onlineWall, bmsConnected: true, bmsUUID: uuidA, stableUUID: vehUUID).didIngest)
            }

            let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 17.0, reason: "manual")!
            XCTAssertEqual(pkt.sessionId, sid)
            XCTAssertGreaterThanOrEqual(pkt.summary.distanceKm, 0.10)

            let bound = f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store)
            XCTAssertEqual(bound, expectBind)
            // Idempotency: second consume always returns false
            XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))

            let reloaded = RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid)
            if expectBind {
                assertBoundMetadata(reloaded, uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
            } else {
                assertUnboundMetadata(reloaded)
                XCTAssertEqual(f.hub.batteryProfile(forDeviceUUID: uuidA)?.effectivePackWh, 1000.0)
            }
        }

        // Exact Codex Rev 7 P1 counterexamples: t=15s and t=16s MUST NOT bind
        runScenario(onlineMono: 15.0, onlineWall: wall + 15.0, expectBind: false)
        runScenario(onlineMono: 16.0, onlineWall: wall + 16.0, expectBind: false)
        // Genuine reconnect strictly after both revocations: t=16.1s MUST bind 1000 Wh
        runScenario(onlineMono: 16.1, onlineWall: wall + 16.1, expectBind: true)
    }

    func testRev7P1_MissingComparableClockPreservesActiveRevocation() {
        let uuidA = "11111111-1111-1111-1111-111111111111"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)
        let wall = 1_764_210_000.0

        // Case 1: Dual-clock revocation at 14s + wall-only revocation at 16s -> mono-only 16.1s (wall=nil) lacks wall proof
        do {
            let defaults = UserDefaults(suiteName: "rev7p1.missingWall.\(UUID().uuidString)")!
            let store = RideTripSidecarStore(userDefaults: defaults)
            let coord = RideSessionBatterySnapshotCoordinator()
            let sid = "s-missing-wall"

            coord.revokeBackfillEligibility(sessionId: sid, eventUptime: 14.0, wallTimestamp: wall + 14.0)
            coord.revokeBackfillEligibility(sessionId: sid, eventUptime: nil, wallTimestamp: wall + 16.0)
            coord.recordObservedTarget(sessionId: sid, target: .onlineBMS(uuidA), confirmedProfile: profA, eventUptime: 16.1, wallTimestamp: nil)
            coord.freezeSession(sessionId: sid)

            XCTAssertFalse(coord.consumeAndBindIfEligible(sessionId: sid, into: store))
            assertUnboundMetadata(RideTripSidecarStore(userDefaults: defaults).metadata(for: sid))
        }

        // Case 2: Dual-clock revocation at 14s + wall-only revocation at 16s -> wall-only 16.1s (mono=nil) lacks mono proof
        do {
            let defaults = UserDefaults(suiteName: "rev7p1.missingMono.\(UUID().uuidString)")!
            let store = RideTripSidecarStore(userDefaults: defaults)
            let coord = RideSessionBatterySnapshotCoordinator()
            let sid = "s-missing-mono"

            coord.revokeBackfillEligibility(sessionId: sid, eventUptime: 14.0, wallTimestamp: wall + 14.0)
            coord.revokeBackfillEligibility(sessionId: sid, eventUptime: nil, wallTimestamp: wall + 16.0)
            coord.recordObservedTarget(sessionId: sid, target: .onlineBMS(uuidA), confirmedProfile: profA, eventUptime: nil, wallTimestamp: wall + 16.1)
            coord.freezeSession(sessionId: sid)

            XCTAssertFalse(coord.consumeAndBindIfEligible(sessionId: sid, into: store))
            assertUnboundMetadata(RideTripSidecarStore(userDefaults: defaults).metadata(for: sid))
        }
    }

    func testRev7P1_WallClockJumpAroundWallOnlyDisconnect_ConservesSafety() {
        let uuidA = "11111111-1111-1111-1111-111111111111"
        let vehUUID = "33333333-3333-3333-3333-333333333333"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)
        let wall = 1_764_220_000.0

        // Subcase 1: Wall clock jumps forward (+60s) at wall-only disconnect, then NTP corrects back -> conservative refuse
        do {
            let f = makeLiveSchedulerFixture()
            defer { f.defaults.removePersistentDomain(forName: f.suiteName) }
            for s in 1...14 {
                XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: wall + Double(s), bmsConnected: false, bmsUUID: nil, stableUUID: vehUUID).didIngest)
            }
            let sid = f.hub.currentSessionId!
            f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 76.0, monotonicUptime: nil, deviceId: nil)
            XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))

            var telA = BMSTelemetry(); telA.lastUpdatedUptime = 16.5
            f.hub.updateBMSTelemetry(telA, connected: true, at: wall + 16.5, monotonicUptime: 16.5, captureWallTimestamp: wall + 16.5, deviceId: uuidA)

            let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 17.0, reason: "manual")!
            XCTAssertEqual(pkt.sessionId, sid)
            XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
            assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid))
        }

        // Subcase 2: Wall clock jumps backward (-60s: wall + 16.0 -> wall - 44.0) -> independent freeze/reload proves lateA refused and freshA binds
        do {
            // 2a: Independent freeze/reload right after lateA (mono=15.0, captureWall=wall - 44.0) -> MUST stay unbound
            let fLate = makeLiveSchedulerFixture()
            defer { fLate.defaults.removePersistentDomain(forName: fLate.suiteName) }
            for s in 1...14 {
                XCTAssertTrue(feedSchedulerTick(scheduler: fLate.scheduler, hub: fLate.hub, uptime: Double(s), wallTs: wall + Double(s), bmsConnected: false, bmsUUID: nil, stableUUID: vehUUID).didIngest)
            }
            let sidLate = fLate.hub.currentSessionId!
            fLate.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall - 44.0, monotonicUptime: nil, deviceId: nil)
            XCTAssertTrue(fLate.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))

            var lateA = BMSTelemetry(); lateA.lastUpdatedUptime = 15.0
            fLate.hub.updateBMSTelemetry(lateA, connected: true, at: wall - 44.0, monotonicUptime: 15.0, captureWallTimestamp: wall - 44.0, deviceId: uuidA)
            XCTAssertNil(fLate.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sidLate))

            let pktLate = fLate.hub.freezeAndDetachActiveSessionForArchive(at: wall + 17.0, reason: "manual")!
            XCTAssertEqual(pktLate.sessionId, sidLate)
            XCTAssertFalse(fLate.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sidLate, into: fLate.store))
            assertUnboundMetadata(RideTripSidecarStore(userDefaults: fLate.defaults).metadata(for: sidLate))

            // 2b: Strictly newer on both clocks (mono=16.1 > 14.0, captureWall=wall - 43.9 > wall - 44.0) -> binds 1000 Wh
            let fFresh = makeLiveSchedulerFixture()
            defer { fFresh.defaults.removePersistentDomain(forName: fFresh.suiteName) }
            for s in 1...14 {
                XCTAssertTrue(feedSchedulerTick(scheduler: fFresh.scheduler, hub: fFresh.hub, uptime: Double(s), wallTs: wall + Double(s), bmsConnected: false, bmsUUID: nil, stableUUID: vehUUID).didIngest)
            }
            let sidFresh = fFresh.hub.currentSessionId!
            fFresh.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall - 44.0, monotonicUptime: nil, deviceId: nil)
            XCTAssertTrue(fFresh.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))

            var freshA = BMSTelemetry(); freshA.lastUpdatedUptime = 16.1
            fFresh.hub.updateBMSTelemetry(freshA, connected: true, at: wall - 43.9, monotonicUptime: 16.1, captureWallTimestamp: wall - 43.9, deviceId: uuidA)
            XCTAssertNil(fFresh.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sidFresh))
            XCTAssertTrue(feedSchedulerTick(scheduler: fFresh.scheduler, hub: fFresh.hub, uptime: 16.1, wallTs: wall - 43.9, bmsConnected: true, bmsUUID: uuidA, stableUUID: vehUUID).didIngest)

            let pktFresh = fFresh.hub.freezeAndDetachActiveSessionForArchive(at: wall + 17.0, reason: "manual")!
            XCTAssertEqual(pktFresh.sessionId, sidFresh)
            XCTAssertTrue(fFresh.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sidFresh, into: fFresh.store))
            assertBoundMetadata(RideTripSidecarStore(userDefaults: fFresh.defaults).metadata(for: sidFresh), uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
        }
    }

    func testRev7P1_MixedClockRevocationPreservesMultiBMSConflictAndFrozenIdempotency() {
        let f = makeLiveSchedulerFixture()
        defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

        let uuidA = "11111111-1111-1111-1111-111111111111"
        let uuidB = "22222222-2222-2222-2222-222222222222"
        let vehUUID = "33333333-3333-3333-3333-333333333333"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)
        let wall = 1_764_230_000.0

        for s in 1...14 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: wall + Double(s), bmsConnected: false, bmsUUID: nil, stableUUID: vehUUID).didIngest)
        }
        let sid = f.hub.currentSessionId!

        // Second disconnect (wall-only at 16s), then offline save A
        f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 16.0, monotonicUptime: nil, deviceId: nil)
        XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))

        // Late dual-clock B (15s, 61°C) arrives -> rejected for eligibility, but MUST record B for conflict
        var lateB = BMSTelemetry(); lateB.temperaturesC = [61.0]; lateB.lastUpdatedUptime = 15.0
        f.hub.updateBMSTelemetry(lateB, connected: true, at: wall + 15.0, monotonicUptime: 15.0, deviceId: uuidB)

        // Genuine fresh A (16.1s) arrives -> triggers permanent multi-BMS conflict with B
        var freshA = BMSTelemetry(); freshA.temperaturesC = [27.0]; freshA.lastUpdatedUptime = 16.1
        f.hub.updateBMSTelemetry(freshA, connected: true, at: wall + 16.1, monotonicUptime: 16.1, deviceId: uuidA)

        let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 17.0, reason: "manual")!
        XCTAssertEqual(pkt.sessionId, sid)
        XCTAssertEqual(pkt.summary.maxCellTempC ?? -1, 61.0, accuracy: 1e-6)

        // Post-freeze late event cannot alter frozen session
        f.hub.batterySnapshotCoordinator.recordObservedTarget(sessionId: sid, target: .onlineBMS(uuidA), confirmedProfile: profA, eventUptime: 18.0, wallTimestamp: wall + 18.0)

        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
        XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
        assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid))
    }

    func testRev7P1_DisconnectReconnectWallOnlyDisconnect_LateOldAndReplayRefuseBind_FreshReconnectBinds() {
        let uuidA = "11111111-1111-1111-1111-111111111111"
        let vehUUID = "33333333-3333-3333-3333-333333333333"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)
        let wall = 1_764_240_000.0

        func runCycleScenario(lateMono: TimeInterval?, lateWall: TimeInterval, captureWall: TimeInterval? = nil, expectBind: Bool, tag: String) {
            let f = makeLiveSchedulerFixture()
            defer { f.defaults.removePersistentDomain(forName: f.suiteName) }
            for s in 1...14 {
                XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: wall + Double(s), bmsConnected: false, bmsUUID: nil, stableUUID: vehUUID).didIngest)
            }
            let sid = f.hub.currentSessionId!

            // t=15s: Battery A reconnects normally (unconfigured)
            var t15A = BMSTelemetry(); t15A.temperaturesC = [25.0]; t15A.lastUpdatedUptime = 15.0
            f.hub.updateBMSTelemetry(t15A, connected: true, at: wall + 15.0, monotonicUptime: 15.0, deviceId: uuidA)

            // t=16s: Second disconnect carrying wall clock only (monotonicUptime = nil)
            f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 16.0, monotonicUptime: nil, deviceId: nil)

            // User offline-saves A's 50V x 20Ah = 1000Wh profile
            XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))

            // Late / fresh A online event arrives
            var evA = BMSTelemetry(); evA.temperaturesC = [26.0]
            if let m = lateMono { evA.lastUpdatedUptime = m }
            f.hub.updateBMSTelemetry(evA, connected: true, at: lateWall, monotonicUptime: lateMono, captureWallTimestamp: captureWall, deviceId: uuidA)
            if expectBind, let m = lateMono {
                XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid))
                XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: m, wallTs: lateWall, bmsConnected: true, bmsUUID: uuidA, stableUUID: vehUUID).didIngest)
            }

            let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 18.0, reason: "manual")!
            XCTAssertEqual(pkt.sessionId, sid)
            let bound = f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store)
            XCTAssertEqual(bound, expectBind, "Scenario \(tag) expected bind=\(expectBind)")
            // Idempotent repeat consume must always return false
            XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))

            let reloaded = RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid)
            if expectBind {
                assertBoundMetadata(reloaded, uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
            } else {
                assertUnboundMetadata(reloaded)
            }
        }

        // Exact Codex counterexample: t=17s delivery of stale frame captured at mono=13.95s -> MUST refuse
        runCycleScenario(lateMono: 13.95, lateWall: wall + 17.0, expectBind: false, tag: "stale-13.95")
        // Replayed t=15.0s monotonic frame delivered at t=17.0s -> MUST refuse
        runCycleScenario(lateMono: 15.0, lateWall: wall + 17.0, expectBind: false, tag: "replay-15.0")
        // Wall-only online frame without monotonic clock after monotonic session history -> MUST refuse
        runCycleScenario(lateMono: nil, lateWall: wall + 17.0, expectBind: false, tag: "wall-only-17.0")
        // Genuine fresh reconnect at 16.1s with explicit capture wall clock (strictly > 15.0 mono AND > W+16.0 wall) -> MUST bind 1000Wh
        runCycleScenario(lateMono: 16.1, lateWall: wall + 16.1, captureWall: wall + 16.1, expectBind: true, tag: "fresh-16.1")
    }

    func testRev7P1_DisconnectReconnectWallOnlyDisconnect_PreservesMultiBMSConflictAndWallOnlySession() {
        let uuidA = "11111111-1111-1111-1111-111111111111"
        let uuidB = "22222222-2222-2222-2222-222222222222"
        let vehUUID = "33333333-3333-3333-3333-333333333333"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)
        let wall = 1_764_250_000.0

        // Part 1: Multi-BMS conflict priority preserved even when late B has stale mono=13.95s
        let f1 = makeLiveSchedulerFixture()
        defer { f1.defaults.removePersistentDomain(forName: f1.suiteName) }
        for s in 1...14 {
            XCTAssertTrue(feedSchedulerTick(scheduler: f1.scheduler, hub: f1.hub, uptime: Double(s), wallTs: wall + Double(s), bmsConnected: false, bmsUUID: nil, stableUUID: vehUUID).didIngest)
        }
        let sid1 = f1.hub.currentSessionId!
        var t15A = BMSTelemetry(); t15A.temperaturesC = [25.0]; t15A.lastUpdatedUptime = 15.0
        f1.hub.updateBMSTelemetry(t15A, connected: true, at: wall + 15.0, monotonicUptime: 15.0, deviceId: uuidA)
        f1.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 16.0, monotonicUptime: nil, deviceId: nil)
        XCTAssertTrue(f1.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))

        var lateB = BMSTelemetry(); lateB.temperaturesC = [61.0]; lateB.lastUpdatedUptime = 13.95
        f1.hub.updateBMSTelemetry(lateB, connected: true, at: wall + 17.0, monotonicUptime: 13.95, deviceId: uuidB)

        var freshA = BMSTelemetry(); freshA.temperaturesC = [27.0]; freshA.lastUpdatedUptime = 16.1
        f1.hub.updateBMSTelemetry(freshA, connected: true, at: wall + 16.1, monotonicUptime: 16.1, deviceId: uuidA)

        let pkt1 = f1.hub.freezeAndDetachActiveSessionForArchive(at: wall + 18.0, reason: "manual")!
        XCTAssertEqual(pkt1.sessionId, sid1)
        XCTAssertEqual(pkt1.summary.maxCellTempC ?? -1, 61.0, accuracy: 1e-6)
        XCTAssertFalse(f1.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid1, into: f1.store))
        assertUnboundMetadata(RideTripSidecarStore(userDefaults: f1.defaults).metadata(for: sid1))

        // Part 2: Pure wall-clock session (no monotonic timestamps) still rejects <= revWall and accepts > revWall
        let suite2 = "ninebotdash.test.rev7p1.wallonly.\(UUID().uuidString)"
        let defaults2 = UserDefaults(suiteName: suite2)!
        defer { defaults2.removePersistentDomain(forName: suite2) }
        let coord = RideSessionBatterySnapshotCoordinator()
        let store2 = RideTripSidecarStore(userDefaults: defaults2)
        let sid2 = "wall-only-session-1"
        coord.recordObservedTarget(sessionId: sid2, target: .onlineBMS(uuidA), confirmedProfile: nil, eventUptime: nil, wallTimestamp: wall + 15.0)
        coord.revokeBackfillEligibility(sessionId: sid2, eventUptime: nil, wallTimestamp: wall + 16.0)
        // Stale or equal wall timestamp rejected
        coord.recordObservedTarget(sessionId: sid2, target: .onlineBMS(uuidA), confirmedProfile: profA, eventUptime: nil, wallTimestamp: wall + 15.0)
        coord.recordObservedTarget(sessionId: sid2, target: .onlineBMS(uuidA), confirmedProfile: profA, eventUptime: nil, wallTimestamp: wall + 16.0)
        XCTAssertNil(coord.pendingSnapshot(forSessionId: sid2))
        // Strictly newer wall timestamp recovers and captures snapshot
        coord.recordObservedTarget(sessionId: sid2, target: .onlineBMS(uuidA), confirmedProfile: profA, eventUptime: nil, wallTimestamp: wall + 16.1)
        coord.freezeSession(sessionId: sid2)
        XCTAssertTrue(coord.consumeAndBindIfEligible(sessionId: sid2, into: store2))
        XCTAssertFalse(coord.consumeAndBindIfEligible(sessionId: sid2, into: store2))
        assertBoundMetadata(RideTripSidecarStore(userDefaults: defaults2).metadata(for: sid2), uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
    }

    // Rev 7 P1 (Path 1): 通知送达墙钟 at: 禁止冒充采样采集墙钟绕过仅墙钟断连撤销
    func testRev7P1_DeliveryWallClockCannotMasqueradeAsCaptureWallAfterWallOnlyDisconnect() {
        let uuidA = "11111111-1111-1111-1111-111111111111"
        let vehUUID = "33333333-3333-3333-3333-333333333333"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)
        let wall = 1_764_260_000.0

        func runDeliveryScenario(
            disconnectMono: TimeInterval?,
            lateMono: TimeInterval,
            deliveryWall: TimeInterval,
            captureWall: TimeInterval?,
            expectBind: Bool,
            tag: String
        ) {
            let f = makeLiveSchedulerFixture()
            defer { f.defaults.removePersistentDomain(forName: f.suiteName) }
            for s in 1...14 {
                XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: wall + Double(s), bmsConnected: false, bmsUUID: nil, stableUUID: vehUUID).didIngest)
            }
            let sid = f.hub.currentSessionId!

            // t=15s: unconfigured A online
            var t15A = BMSTelemetry(); t15A.temperaturesC = [25.0]; t15A.lastUpdatedUptime = 15.0
            f.hub.updateBMSTelemetry(t15A, connected: true, at: wall + 15.0, monotonicUptime: 15.0, deviceId: uuidA)

            // t=16s: disconnect (wall-only when disconnectMono == nil, dual-clock otherwise)
            f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 16.0, monotonicUptime: disconnectMono, deviceId: nil)

            // Offline save A (50V x 20Ah = 1000Wh)
            XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))

            // t=17s: late/fresh notification arrives
            var evA = BMSTelemetry(); evA.temperaturesC = [26.0]; evA.lastUpdatedUptime = lateMono
            f.hub.updateBMSTelemetry(evA, connected: true, at: deliveryWall, monotonicUptime: lateMono, captureWallTimestamp: captureWall, deviceId: uuidA)
            if disconnectMono == nil && expectBind {
                XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid))
                XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: lateMono, wallTs: deliveryWall, bmsConnected: true, bmsUUID: uuidA, stableUUID: vehUUID).didIngest)
            }

            let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 18.0, reason: "manual")!
            XCTAssertEqual(pkt.sessionId, sid)
            let bound = f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store)
            XCTAssertEqual(bound, expectBind, "Scenario \(tag) expected bind=\(expectBind)")
            XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))

            let reloaded = RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid)
            if expectBind {
                assertBoundMetadata(reloaded, uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
            } else {
                assertUnboundMetadata(reloaded)
            }
        }

        // Exact Codex table: wall-only disconnect at 16s, delivered at W+17.0 without captureWallTimestamp
        runDeliveryScenario(disconnectMono: nil, lateMono: 13.95, deliveryWall: wall + 17.0, captureWall: nil, expectBind: false, tag: "wallOnlyDisc-13.95-noCaptureWall")
        runDeliveryScenario(disconnectMono: nil, lateMono: 15.0, deliveryWall: wall + 17.0, captureWall: nil, expectBind: false, tag: "wallOnlyDisc-15.0-noCaptureWall")
        runDeliveryScenario(disconnectMono: nil, lateMono: 15.5, deliveryWall: wall + 17.0, captureWall: nil, expectBind: false, tag: "wallOnlyDisc-15.5-noCaptureWall")
        runDeliveryScenario(disconnectMono: nil, lateMono: 16.0, deliveryWall: wall + 17.0, captureWall: nil, expectBind: false, tag: "wallOnlyDisc-16.0-noCaptureWall")
        // Conservative safety: even 16.1 without captureWallTimestamp cannot prove wall-time > W+16.0
        runDeliveryScenario(disconnectMono: nil, lateMono: 16.1, deliveryWall: wall + 17.0, captureWall: nil, expectBind: false, tag: "wallOnlyDisc-16.1-noCaptureWall")

        // Explicit captureWallTimestamp with wall-only disconnect: <= W+16.0 refused, > W+16.0 binds 1000Wh
        runDeliveryScenario(disconnectMono: nil, lateMono: 15.5, deliveryWall: wall + 17.0, captureWall: wall + 15.5, expectBind: false, tag: "wallOnlyDisc-15.5-captureWall15.5")
        runDeliveryScenario(disconnectMono: nil, lateMono: 16.0, deliveryWall: wall + 17.0, captureWall: wall + 16.0, expectBind: false, tag: "wallOnlyDisc-16.0-captureWall16.0")
        runDeliveryScenario(disconnectMono: nil, lateMono: 16.1, deliveryWall: wall + 17.0, captureWall: wall + 16.1, expectBind: true, tag: "wallOnlyDisc-16.1-captureWall16.1")

        // Dual-clock disconnect at 16.0s (unified monotonic source): 15.5/16.0 refused, 16.1 binds cleanly without captureWallTimestamp
        runDeliveryScenario(disconnectMono: 16.0, lateMono: 15.5, deliveryWall: wall + 17.0, captureWall: nil, expectBind: false, tag: "dualDisc-15.5")
        runDeliveryScenario(disconnectMono: 16.0, lateMono: 16.0, deliveryWall: wall + 17.0, captureWall: nil, expectBind: false, tag: "dualDisc-16.0")
        runDeliveryScenario(disconnectMono: 16.0, lateMono: 16.1, deliveryWall: wall + 17.0, captureWall: nil, expectBind: true, tag: "dualDisc-16.1")

        // Non-finite captureWallTimestamp rejected without polluting watermarks, then valid 16.1 binds
        do {
            let f = makeLiveSchedulerFixture()
            defer { f.defaults.removePersistentDomain(forName: f.suiteName) }
            for s in 1...14 {
                XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: wall + Double(s), bmsConnected: false, bmsUUID: nil, stableUUID: vehUUID).didIngest)
            }
            let sid = f.hub.currentSessionId!
            var t15A = BMSTelemetry(); t15A.lastUpdatedUptime = 15.0
            f.hub.updateBMSTelemetry(t15A, connected: true, at: wall + 15.0, monotonicUptime: 15.0, deviceId: uuidA)
            f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 16.0, monotonicUptime: nil, deviceId: nil)
            XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))

            for badWall: Double in [.nan, .infinity, -.infinity] {
                var badEv = BMSTelemetry(); badEv.lastUpdatedUptime = 16.1
                f.hub.updateBMSTelemetry(badEv, connected: true, at: wall + 17.0, monotonicUptime: 16.1, captureWallTimestamp: badWall, deviceId: uuidA)
            }
            XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid))

            var goodEv = BMSTelemetry(); goodEv.lastUpdatedUptime = 16.1
            f.hub.updateBMSTelemetry(goodEv, connected: true, at: wall + 17.0, monotonicUptime: 16.1, captureWallTimestamp: wall + 16.1, deviceId: uuidA)
            XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid))
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 16.1, wallTs: wall + 17.0, bmsConnected: true, bmsUUID: uuidA, stableUUID: vehUUID).didIngest)
            let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 18.0, reason: "manual")!
            XCTAssertEqual(pkt.sessionId, sid)
            XCTAssertTrue(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
            assertBoundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid), uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
        }
    }

    // Rev 7 P1 (Path 2): 过期双时钟断连不得清除更新的仅墙钟撤销水位
    func testRev7P1_StaleDualClockDisconnectCannotClearNewerWallOnlyRevocation() {
        let uuidA = "11111111-1111-1111-1111-111111111111"
        let uuidB = "22222222-2222-2222-2222-222222222222"
        let vehUUID = "33333333-3333-3333-3333-333333333333"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)
        let wall = 1_764_270_000.0

        // Subcase 1 & 2: Stale dual-clock disconnects (mono=13.0 and mono=15.0) after t=16s wall-only disconnect must NOT clear wall-only revocation
        for staleMono in [13.0, 15.0] {
            let f = makeLiveSchedulerFixture()
            defer { f.defaults.removePersistentDomain(forName: f.suiteName) }
            for s in 1...14 {
                XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: wall + Double(s), bmsConnected: false, bmsUUID: nil, stableUUID: vehUUID).didIngest)
            }
            let sid = f.hub.currentSessionId!

            // t=15s: A online
            var t15A = BMSTelemetry(); t15A.temperaturesC = [25.0]; t15A.lastUpdatedUptime = 15.0
            f.hub.updateBMSTelemetry(t15A, connected: true, at: wall + 15.0, monotonicUptime: 15.0, deviceId: uuidA)

            // t=16s: wall-only disconnect
            f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 16.0, monotonicUptime: nil, deviceId: nil)

            // Stale dual-clock disconnect with wall=W+16.01 but stale mono (13.0 or 15.0 <= 15.0)
            f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 16.01, monotonicUptime: staleMono, deviceId: nil)

            // Offline save A
            XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))

            // Late A frame captured at 15.5s (mono=15.5, captureWall=W+15.5) -> MUST refuse
            var lateA = BMSTelemetry(); lateA.temperaturesC = [26.0]; lateA.lastUpdatedUptime = 15.5
            f.hub.updateBMSTelemetry(lateA, connected: true, at: wall + 17.0, monotonicUptime: 15.5, captureWallTimestamp: wall + 15.5, deviceId: uuidA)

            let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 18.0, reason: "manual")!
            XCTAssertEqual(pkt.sessionId, sid)
            XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store), "Stale mono=\(staleMono) disconnect must not clear wall-only revocation")
            assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid))
        }

        // Subcase 3: Newer dual-clock disconnect (mono=16.01, wall=W+16.01) keeps BOTH constraints active; 16.2 with captureWall=W+16.2 binds cleanly
        do {
            let f = makeLiveSchedulerFixture()
            defer { f.defaults.removePersistentDomain(forName: f.suiteName) }
            for s in 1...14 {
                XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: wall + Double(s), bmsConnected: false, bmsUUID: nil, stableUUID: vehUUID).didIngest)
            }
            let sid = f.hub.currentSessionId!
            var t15A = BMSTelemetry(); t15A.lastUpdatedUptime = 15.0
            f.hub.updateBMSTelemetry(t15A, connected: true, at: wall + 15.0, monotonicUptime: 15.0, deviceId: uuidA)
            f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 16.0, monotonicUptime: nil, deviceId: nil)
            f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 16.01, monotonicUptime: 16.01, deviceId: nil)
            XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))

            // 15.5 refused
            var lateA = BMSTelemetry(); lateA.lastUpdatedUptime = 15.5
            f.hub.updateBMSTelemetry(lateA, connected: true, at: wall + 17.0, monotonicUptime: 15.5, captureWallTimestamp: wall + 15.5, deviceId: uuidA)
            XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid))

            // Equal to mono revocation (16.01) even with newer captureWall (W+16.2) -> refused
            var eqMonoA = BMSTelemetry(); eqMonoA.lastUpdatedUptime = 16.01
            f.hub.updateBMSTelemetry(eqMonoA, connected: true, at: wall + 17.0, monotonicUptime: 16.01, captureWallTimestamp: wall + 16.2, deviceId: uuidA)
            XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid))

            // Strictly newer on BOTH clocks (16.2 > 16.01 AND W+16.2 > W+16.0) -> binds 1000Wh
            var freshA = BMSTelemetry(); freshA.lastUpdatedUptime = 16.2
            f.hub.updateBMSTelemetry(freshA, connected: true, at: wall + 17.0, monotonicUptime: 16.2, captureWallTimestamp: wall + 16.2, deviceId: uuidA)
            XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid))
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 16.2, wallTs: wall + 17.0, bmsConnected: true, bmsUUID: uuidA, stableUUID: vehUUID).didIngest)
            let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 18.0, reason: "manual")!
            XCTAssertEqual(pkt.sessionId, sid)
            XCTAssertTrue(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
            assertBoundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid), uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
        }

        // Subcase 4: Multi-BMS conflict priority preserved during stale dual-clock disconnect sequence
        do {
            let f = makeLiveSchedulerFixture()
            defer { f.defaults.removePersistentDomain(forName: f.suiteName) }
            for s in 1...14 {
                XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: wall + Double(s), bmsConnected: false, bmsUUID: nil, stableUUID: vehUUID).didIngest)
            }
            let sid = f.hub.currentSessionId!
            var t15A = BMSTelemetry(); t15A.lastUpdatedUptime = 15.0
            f.hub.updateBMSTelemetry(t15A, connected: true, at: wall + 15.0, monotonicUptime: 15.0, deviceId: uuidA)
            f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 16.0, monotonicUptime: nil, deviceId: nil)
            f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 16.01, monotonicUptime: 13.0, deviceId: nil)
            XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))

            var lateB = BMSTelemetry(); lateB.temperaturesC = [62.0]; lateB.lastUpdatedUptime = 15.5
            f.hub.updateBMSTelemetry(lateB, connected: true, at: wall + 17.0, monotonicUptime: 15.5, captureWallTimestamp: wall + 15.5, deviceId: uuidB)
            var freshA = BMSTelemetry(); freshA.lastUpdatedUptime = 16.2
            f.hub.updateBMSTelemetry(freshA, connected: true, at: wall + 17.0, monotonicUptime: 16.2, captureWallTimestamp: wall + 16.2, deviceId: uuidA)

            let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 18.0, reason: "manual")!
            XCTAssertEqual(pkt.sessionId, sid)
            XCTAssertEqual(pkt.summary.maxCellTempC ?? -1, 62.0, accuracy: 1e-6)
            XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
            assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid))
        }
    }

    // Rev 7 P1 (Cross-Trip Isolation): 跨行程仅携带采集墙钟（无单调时间）的旧通知不得污染下一趟温度或容量
    func testRev7P1_CrossTripCaptureWallOnlyDelayedNotificationDoesNotPolluteNextTrip() {
        let uuidA = "11111111-1111-1111-1111-111111111111"
        let uuidB = "22222222-2222-2222-2222-222222222222"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true) // 1000 Wh
        let profB = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 40.0, isUserConfirmed: true) // 2000 Wh
        let wall = 1_764_280_000.0

        func runCrossTripScenario(
            sendLateA: Bool,
            lateDeliveryWall: TimeInterval = 0,
            lateMono: TimeInterval? = nil,
            lateCaptureWall: TimeInterval? = nil,
            expectTrip2MaxTemp: Double,
            expectTrip2BindB: Bool,
            tag: String
        ) {
            let f = makeLiveSchedulerFixture()
            defer { f.defaults.removePersistentDomain(forName: f.suiteName) }
            _ = f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA)
            _ = f.hub.setUserConfirmedBatteryProfile(profB, forDeviceUUID: uuidB)

            // Trip 1 (1..14s): Battery A, 25°C, 1000 Wh
            for s in 1...14 {
                XCTAssertTrue(feedSchedulerTick(
                    scheduler: f.scheduler,
                    hub: f.hub,
                    uptime: Double(s),
                    wallTs: wall + Double(s),
                    speedKmh: 36.0,
                    bmsConnected: true,
                    bmsUUID: uuidA,
                    updateHubBMS: true,
                    cellTempC: 25.0
                ).didIngest)
            }
            let pkt1 = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 15.0, reason: "manual")!
            XCTAssertGreaterThanOrEqual(pkt1.summary.distanceKm, 0.12)
            // t=16s: disconnect A
            f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 16.0, monotonicUptime: 16.0, deviceId: nil)

            // Trip 2 (30..43s): Battery B, 30°C, 2000 Wh
            for s in 30...43 {
                XCTAssertTrue(feedSchedulerTick(
                    scheduler: f.scheduler,
                    hub: f.hub,
                    uptime: Double(s),
                    wallTs: wall + Double(s),
                    speedKmh: 36.0,
                    bmsConnected: true,
                    bmsUUID: uuidB,
                    updateHubBMS: true,
                    cellTempC: 30.0
                ).didIngest)
            }
            let sid2 = f.hub.currentSessionId!
            XCTAssertNotEqual(sid2, pkt1.sessionId)

            if sendLateA {
                var delayedA = BMSTelemetry()
                delayedA.temperaturesC = [77.0]
                if let m = lateMono { delayedA.lastUpdatedUptime = m }
                f.hub.updateBMSTelemetry(
                    delayedA,
                    connected: true,
                    at: lateDeliveryWall,
                    monotonicUptime: lateMono,
                    captureWallTimestamp: lateCaptureWall,
                    deviceId: uuidA
                )
            }

            let pkt2 = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 45.0, reason: "manual")!
            XCTAssertEqual(pkt2.sessionId, sid2)
            XCTAssertGreaterThanOrEqual(pkt2.summary.distanceKm, 0.12)
            XCTAssertEqual(pkt2.summary.maxCellTempC ?? -1, expectTrip2MaxTemp, accuracy: 1e-6, "Scenario \(tag) maxCellTempC")

            XCTAssertTrue(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt1.sessionId, into: f.store))
            let bound2 = f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt2.sessionId, into: f.store)
            XCTAssertEqual(bound2, expectTrip2BindB, "Scenario \(tag) Trip 2 bind")
            // Idempotency
            XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt2.sessionId, into: f.store))

            let reloaded = RideTripSidecarStore(userDefaults: f.defaults)
            assertBoundMetadata(reloaded.metadata(for: pkt1.sessionId), uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
            if expectTrip2BindB {
                assertBoundMetadata(reloaded.metadata(for: pkt2.sessionId), uuid: uuidB, voltageV: 50.0, capacityAh: 40.0, nominalWh: 2000.0)
            } else {
                assertUnboundMetadata(reloaded.metadata(for: pkt2.sessionId))
            }
        }

        // Exact Codex 5-row table:
        // Row 1: No notification -> Trip 2 30°C, B 2000 Wh
        runCrossTripScenario(sendLateA: false, expectTrip2MaxTemp: 30.0, expectTrip2BindB: true, tag: "row1-none")
        // Row 2: Capture W+12.5, delivery W+44, mono=nil -> MUST NOT pollute Trip 2
        runCrossTripScenario(sendLateA: true, lateDeliveryWall: wall + 44.0, lateMono: nil, lateCaptureWall: wall + 12.5, expectTrip2MaxTemp: 30.0, expectTrip2BindB: true, tag: "row2-capture12.5-delivery44-noMono")
        // Row 3: Capture W+12.5, delivery W+44, mono=12.5 -> MUST NOT pollute Trip 2
        runCrossTripScenario(sendLateA: true, lateDeliveryWall: wall + 44.0, lateMono: 12.5, lateCaptureWall: wall + 12.5, expectTrip2MaxTemp: 30.0, expectTrip2BindB: true, tag: "row3-capture12.5-delivery44-mono12.5")
        // Row 4: Capture W+12.5, delivery W+12.5, mono=nil -> MUST NOT pollute Trip 2
        runCrossTripScenario(sendLateA: true, lateDeliveryWall: wall + 12.5, lateMono: nil, lateCaptureWall: wall + 12.5, expectTrip2MaxTemp: 30.0, expectTrip2BindB: true, tag: "row4-capture12.5-delivery12.5-noMono")
        // Row 5: Capture W+42, delivery W+44, mono=nil (belongs to Trip 2) -> 77°C + multi-BMS conflict
        runCrossTripScenario(sendLateA: true, lateDeliveryWall: wall + 44.0, lateMono: nil, lateCaptureWall: wall + 42.0, expectTrip2MaxTemp: 77.0, expectTrip2BindB: false, tag: "row5-inSession-capture42-delivery44-noMono")

        // Extra: Invalid timestamp branch with finite prior-session proof must NOT pollute Trip 2
        runCrossTripScenario(sendLateA: true, lateDeliveryWall: wall + 44.0, lateMono: .nan, lateCaptureWall: wall + 12.5, expectTrip2MaxTemp: 30.0, expectTrip2BindB: true, tag: "invalidMono-priorCaptureWall")
        runCrossTripScenario(sendLateA: true, lateDeliveryWall: wall + 44.0, lateMono: 12.5, lateCaptureWall: .nan, expectTrip2MaxTemp: 30.0, expectTrip2BindB: true, tag: "priorMono-invalidCaptureWall")

        // Extra: Same-session capture wall clock ordering (capture W+41 < B's capture W+43 despite delivery W+44 > W+43)
        // must not overwrite live B telemetry while still triggering multi-BMS conflict.
        do {
            let f = makeLiveSchedulerFixture()
            defer { f.defaults.removePersistentDomain(forName: f.suiteName) }
            _ = f.hub.setUserConfirmedBatteryProfile(profB, forDeviceUUID: uuidB)
            for s in 30...42 {
                XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: wall + Double(s), speedKmh: 36.0, bmsConnected: true, bmsUUID: uuidB, cellTempC: 30.0).didIngest)
            }
            let sid = f.hub.currentSessionId!
            var telB = BMSTelemetry(); telB.temperaturesC = [31.0]
            f.hub.updateBMSTelemetry(telB, connected: true, at: wall + 43.0, monotonicUptime: nil, captureWallTimestamp: wall + 43.0, deviceId: uuidB)

            // Out-of-order same-session A (capture W+41 < W+43, delivery W+44 > W+43)
            var lateInSessionA = BMSTelemetry(); lateInSessionA.temperaturesC = [77.0]
            f.hub.updateBMSTelemetry(lateInSessionA, connected: true, at: wall + 44.0, monotonicUptime: nil, captureWallTimestamp: wall + 41.0, deviceId: uuidA)

            // Live BMS cache must remain B (31°C), NOT overwritten by older A (77°C)
            XCTAssertEqual(f.hub.currentBMSState().telemetry?.temperaturesC.first ?? -1, 31.0, accuracy: 1e-6)

            let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 45.0, reason: "manual")!
            XCTAssertEqual(pkt.sessionId, sid)
            XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
            assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid))
        }
    }

    // Rev 7 P1 (Cross-Trip Delayed Disconnect): 上一趟延迟断连通知不得清空当前实时 BMS 缓存或撤销本趟补录资格
    func testRev7P1_CrossTripDelayedDisconnectDoesNotPolluteNextTripOrClearLiveCache() {
        let uuidA = "11111111-1111-1111-1111-111111111111"
        let uuidB = "22222222-2222-2222-2222-222222222222"
        let vehUUID = "33333333-3333-3333-3333-333333333333"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true) // 1000 Wh
        let profB = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 40.0, isUserConfirmed: true) // 2000 Wh
        let wall = 1_764_290_000.0

        enum DelayedEventKind {
            case none
            case priorOnlineA
            case priorDisconnectCaptureWallOnly
            case priorDisconnectCaptureWallThenFreshB
            case priorDisconnectMonoOnly
            case priorDisconnectMonoAndCaptureWall
            case realDisconnectDual
            case realDisconnectWallOnly
            case sameSessionOlderDisconnectMono
            case priorDisconnectInvalidMonoWithCaptureWall
        }

        func runScenario(
            _ kind: DelayedEventKind,
            expectLiveBConnected: Bool,
            expectPendingB: Bool,
            expectTrip2BindB: Bool,
            tag: String
        ) {
            let f = makeLiveSchedulerFixture()
            defer { f.defaults.removePersistentDomain(forName: f.suiteName) }
            _ = f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA)

            // Trip 1 (1..14s): Battery A (1000 Wh), frozen at 15s, disconnected at 16s
            for s in 1...14 {
                XCTAssertTrue(feedSchedulerTick(
                    scheduler: f.scheduler,
                    hub: f.hub,
                    uptime: Double(s),
                    wallTs: wall + Double(s),
                    speedKmh: 36.0,
                    bmsConnected: true,
                    bmsUUID: uuidA,
                    stableUUID: vehUUID,
                    updateHubBMS: true,
                    cellTempC: 25.0
                ).didIngest)
            }
            let pkt1 = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 15.0, reason: "manual")!
            f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 16.0, monotonicUptime: 16.0, deviceId: nil)

            // Trip 2 (30..43s): 36 km/h, vehicle BLE only (no BMS yet)
            for s in 30...43 {
                XCTAssertTrue(feedSchedulerTick(
                    scheduler: f.scheduler,
                    hub: f.hub,
                    uptime: Double(s),
                    wallTs: wall + Double(s),
                    speedKmh: 36.0,
                    bmsConnected: false,
                    bmsUUID: nil,
                    stableUUID: vehUUID
                ).didIngest)
            }
            let sid2 = f.hub.currentSessionId!
            XCTAssertNotEqual(sid2, pkt1.sessionId)

            // t=43.1s: unconfigured Battery B comes online
            var telB = BMSTelemetry()
            telB.temperaturesC = [30.0]
            telB.lastUpdatedUptime = 43.1
            f.hub.updateBMSTelemetry(telB, connected: true, at: wall + 43.1, monotonicUptime: 43.1, deviceId: uuidB)

            // Verify B is live at 43.15s before delayed event arrives
            let beforeState = f.hub.currentBMSState(atMonotonicUptime: 43.15)
            XCTAssertTrue(beforeState.connected, "Scenario \(tag): expected B online at 43.15s")
            XCTAssertEqual(beforeState.telemetry?.temperaturesC.first ?? -1, 30.0, accuracy: 1e-6)

            // t=43.2s: inject delayed or genuine event
            switch kind {
            case .none:
                break
            case .priorOnlineA:
                var lateA = BMSTelemetry(); lateA.temperaturesC = [77.0]
                f.hub.updateBMSTelemetry(lateA, connected: true, at: wall + 43.2, monotonicUptime: nil, captureWallTimestamp: wall + 12.5, deviceId: uuidA)
            case .priorDisconnectCaptureWallOnly:
                f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 43.2, monotonicUptime: nil, captureWallTimestamp: wall + 16.0, deviceId: nil)
            case .priorDisconnectCaptureWallThenFreshB:
                f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 43.2, monotonicUptime: nil, captureWallTimestamp: wall + 16.0, deviceId: nil)
                var freshB = BMSTelemetry(); freshB.temperaturesC = [31.0]; freshB.lastUpdatedUptime = 43.25
                f.hub.updateBMSTelemetry(freshB, connected: true, at: wall + 43.25, monotonicUptime: 43.25, deviceId: uuidB)
            case .priorDisconnectMonoOnly:
                f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 43.2, monotonicUptime: 16.0, captureWallTimestamp: nil, deviceId: nil)
            case .priorDisconnectMonoAndCaptureWall:
                f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 43.2, monotonicUptime: 16.0, captureWallTimestamp: wall + 16.0, deviceId: nil)
            case .realDisconnectDual:
                f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 43.2, monotonicUptime: 43.2, deviceId: nil)
            case .realDisconnectWallOnly:
                f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 43.2, monotonicUptime: nil, captureWallTimestamp: wall + 43.2, deviceId: nil)
            case .sameSessionOlderDisconnectMono:
                // Belongs to Trip 2 (35.0 >= 30.0) but strictly older than latest B (35.0 < 43.1)
                f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 43.2, monotonicUptime: 35.0, deviceId: nil)
            case .priorDisconnectInvalidMonoWithCaptureWall:
                f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 43.2, monotonicUptime: .nan, captureWallTimestamp: wall + 16.0, deviceId: nil)
            }

            // Check live BMS cache at 43.3s
            let liveAfter = f.hub.currentBMSState(atMonotonicUptime: 43.3)
            XCTAssertEqual(liveAfter.connected, expectLiveBConnected, "Scenario \(tag): live BMS connected at 43.3s")
            if expectLiveBConnected {
                let expectedTemp: Double = (kind == .priorDisconnectCaptureWallThenFreshB) ? 31.0 : 30.0
                XCTAssertEqual(liveAfter.telemetry?.temperaturesC.first ?? -1, expectedTemp, accuracy: 1e-6, "Scenario \(tag): live BMS temp")
            } else {
                XCTAssertNil(liveAfter.telemetry, "Scenario \(tag): expected nil telemetry after real disconnect")
            }

            // User confirms B's 2000 Wh profile while online (allowActiveSessionBackfill: true)
            XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profB, forDeviceUUID: uuidB, allowActiveSessionBackfill: true))

            // Check pre-freeze pendingSnapshot
            let pending = f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid2)
            if expectPendingB {
                XCTAssertEqual(pending?.deviceUUID, uuidB, "Scenario \(tag): pendingSnapshot UUID")
                XCTAssertEqual(pending?.nominalWh ?? -1, 2000.0, accuracy: 1e-6, "Scenario \(tag): pendingSnapshot Wh")
            } else {
                XCTAssertNil(pending, "Scenario \(tag): expected nil pendingSnapshot")
            }

            // Freeze Trip 2 and verify Sidecar reload for both trips
            let pkt2 = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 45.0, reason: "manual")!
            XCTAssertEqual(pkt2.sessionId, sid2)
            XCTAssertTrue(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: pkt1.sessionId, into: f.store))
            let bound2 = f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid2, into: f.store)
            XCTAssertEqual(bound2, expectTrip2BindB, "Scenario \(tag): Trip 2 consumeAndBindIfEligible")
            XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid2, into: f.store))

            let reloaded = RideTripSidecarStore(userDefaults: f.defaults)
            assertBoundMetadata(reloaded.metadata(for: pkt1.sessionId), uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
            if expectTrip2BindB {
                assertBoundMetadata(reloaded.metadata(for: sid2), uuid: uuidB, voltageV: 50.0, capacityAh: 40.0, nominalWh: 2000.0)
            } else {
                assertUnboundMetadata(reloaded.metadata(for: sid2))
            }
        }

        // Exact Codex 5-row table + subcases:
        runScenario(.none, expectLiveBConnected: true, expectPendingB: true, expectTrip2BindB: true, tag: "row1a-none")
        runScenario(.priorOnlineA, expectLiveBConnected: true, expectPendingB: true, expectTrip2BindB: true, tag: "row1b-prior-online-A")
        runScenario(.priorDisconnectCaptureWallOnly, expectLiveBConnected: true, expectPendingB: true, expectTrip2BindB: true, tag: "row2-prior-disconnect-captureWall16-only")
        runScenario(.priorDisconnectCaptureWallThenFreshB, expectLiveBConnected: true, expectPendingB: true, expectTrip2BindB: true, tag: "row3-prior-disconnect-captureWall16-then-freshB")
        runScenario(.priorDisconnectMonoOnly, expectLiveBConnected: true, expectPendingB: true, expectTrip2BindB: true, tag: "row4a-prior-disconnect-mono16-only")
        runScenario(.priorDisconnectMonoAndCaptureWall, expectLiveBConnected: true, expectPendingB: true, expectTrip2BindB: true, tag: "row4b-prior-disconnect-mono16-and-captureWall16")
        runScenario(.realDisconnectDual, expectLiveBConnected: false, expectPendingB: false, expectTrip2BindB: false, tag: "row5a-real-disconnect-dual")
        runScenario(.realDisconnectWallOnly, expectLiveBConnected: false, expectPendingB: false, expectTrip2BindB: false, tag: "row5b-real-disconnect-wallOnly")
        // Extra boundary checks:
        runScenario(.sameSessionOlderDisconnectMono, expectLiveBConnected: true, expectPendingB: true, expectTrip2BindB: true, tag: "extra6-sameSession-olderDisconnect-mono35")
        runScenario(.priorDisconnectInvalidMonoWithCaptureWall, expectLiveBConnected: true, expectPendingB: true, expectTrip2BindB: true, tag: "extra7-prior-disconnect-nanMono-captureWall16")
    }

    // Rev 7 P1 (Wall-Clock Rollback Disconnect): 行程内已在线后发生墙钟回跳，仅送达墙钟断连不得被误丢弃
    func testRev7P1_DeliveryWallOnlyDisconnectAfterWallClockRollbackRevokesEvenAfterPriorOnlineA() {
        let uuidA = "11111111-1111-1111-1111-111111111111"
        let vehUUID = "33333333-3333-3333-3333-333333333333"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true) // 1000 Wh
        let wall = 1_764_300_000.0

        func runInSessionRollbackScenario(
            disconnectWall: TimeInterval,
            disconnectMono: TimeInterval?,
            disconnectCaptureWall: TimeInterval?,
            onlineMono: TimeInterval,
            onlineCaptureWall: TimeInterval,
            onlineDeliveryWall: TimeInterval,
            expectBind: Bool,
            tag: String
        ) {
            let f = makeLiveSchedulerFixture()
            defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

            for s in 1...14 {
                XCTAssertTrue(feedSchedulerTick(
                    scheduler: f.scheduler,
                    hub: f.hub,
                    uptime: Double(s),
                    wallTs: wall + Double(s),
                    speedKmh: 36.0,
                    bmsConnected: false,
                    bmsUUID: nil,
                    stableUUID: vehUUID
                ).didIngest)
            }
            let sid = f.hub.currentSessionId!

            // t=15s: unconfigured Battery A comes online with dual clock (mono=15.0, at=W+15.0)
            var t15A = BMSTelemetry()
            t15A.temperaturesC = [25.0]
            t15A.lastUpdatedUptime = 15.0
            f.hub.updateBMSTelemetry(t15A, connected: true, at: wall + 15.0, monotonicUptime: 15.0, deviceId: uuidA)
            XCTAssertTrue(f.hub.currentBMSState(atMonotonicUptime: 15.1).connected, "Scenario \(tag): expected A online at 15.1s")

            // t=16s: wall clock rolled back; genuine disconnect arrives
            f.hub.updateBMSTelemetry(
                BMSTelemetry(),
                connected: false,
                at: disconnectWall,
                monotonicUptime: disconnectMono,
                captureWallTimestamp: disconnectCaptureWall,
                deviceId: nil
            )
            // Live BMS cache MUST be cleared immediately
            let stateAfterDisconnect = f.hub.currentBMSState(atMonotonicUptime: 16.05)
            XCTAssertFalse(stateAfterDisconnect.connected, "Scenario \(tag): genuine disconnect must clear live BMS cache")
            XCTAssertNil(stateAfterDisconnect.telemetry, "Scenario \(tag): genuine disconnect must clear live BMS telemetry")

            // Offline save A (1000 Wh)
            XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))
            XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid))

            // Candidate online A frame arrives
            var evA = BMSTelemetry()
            evA.temperaturesC = [26.0]
            evA.lastUpdatedUptime = onlineMono
            f.hub.updateBMSTelemetry(
                evA,
                connected: true,
                at: onlineDeliveryWall,
                monotonicUptime: onlineMono,
                captureWallTimestamp: onlineCaptureWall,
                deviceId: uuidA
            )
            if disconnectMono == nil && expectBind {
                XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid))
                XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: onlineMono, wallTs: onlineDeliveryWall, bmsConnected: true, bmsUUID: uuidA, stableUUID: vehUUID).didIngest)
            }

            // Independent freeze + consume + Sidecar reload verification
            let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 18.0, reason: "manual")!
            XCTAssertEqual(pkt.sessionId, sid)
            let bound = f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store)
            XCTAssertEqual(bound, expectBind, "Scenario \(tag): expected bind=\(expectBind)")
            XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))

            let reloaded = RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid)
            if expectBind {
                assertBoundMetadata(reloaded, uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
            } else {
                assertUnboundMetadata(reloaded)
            }
        }

        // Exact Codex in-session rollback after online A (delivery-wall-only disconnect at W+6.0 < _bmsUpdatedAt W+15.0)
        runInSessionRollbackScenario(
            disconnectWall: wall + 6.0, disconnectMono: nil, disconnectCaptureWall: nil,
            onlineMono: 15.5, onlineCaptureWall: wall + 5.5, onlineDeliveryWall: wall + 6.2,
            expectBind: false, tag: "inSessionRollback-deliveryOnly-late15.5"
        )
        runInSessionRollbackScenario(
            disconnectWall: wall + 6.0, disconnectMono: nil, disconnectCaptureWall: nil,
            onlineMono: 16.0, onlineCaptureWall: wall + 6.0, onlineDeliveryWall: wall + 6.2,
            expectBind: false, tag: "inSessionRollback-deliveryOnly-equal16.0"
        )
        runInSessionRollbackScenario(
            disconnectWall: wall + 6.0, disconnectMono: nil, disconnectCaptureWall: nil,
            onlineMono: 16.1, onlineCaptureWall: wall + 6.1, onlineDeliveryWall: wall + 6.2,
            expectBind: true, tag: "inSessionRollback-deliveryOnly-fresh16.1"
        )

        // Large 60s rollback after online A (delivery-wall-only disconnect at W-44.0 < sessionStartedAt W+1.0)
        runInSessionRollbackScenario(
            disconnectWall: wall - 44.0, disconnectMono: nil, disconnectCaptureWall: nil,
            onlineMono: 15.5, onlineCaptureWall: wall - 44.5, onlineDeliveryWall: wall - 43.8,
            expectBind: false, tag: "60sRollback-afterOnlineA-late15.5"
        )
        runInSessionRollbackScenario(
            disconnectWall: wall - 44.0, disconnectMono: nil, disconnectCaptureWall: nil,
            onlineMono: 16.0, onlineCaptureWall: wall - 44.0, onlineDeliveryWall: wall - 43.8,
            expectBind: false, tag: "60sRollback-afterOnlineA-equal16.0"
        )
        runInSessionRollbackScenario(
            disconnectWall: wall - 44.0, disconnectMono: nil, disconnectCaptureWall: nil,
            onlineMono: 16.1, onlineCaptureWall: wall - 43.9, onlineDeliveryWall: wall - 43.8,
            expectBind: true, tag: "60sRollback-afterOnlineA-fresh16.1"
        )

        // Controls with explicit monotonicUptime=16.0 and explicit captureWallTimestamp=W+6.0
        runInSessionRollbackScenario(
            disconnectWall: wall + 6.0, disconnectMono: 16.0, disconnectCaptureWall: nil,
            onlineMono: 15.5, onlineCaptureWall: wall + 5.5, onlineDeliveryWall: wall + 6.2,
            expectBind: false, tag: "control-explicitMono16-late15.5"
        )
        runInSessionRollbackScenario(
            disconnectWall: wall + 6.0, disconnectMono: 16.0, disconnectCaptureWall: nil,
            onlineMono: 16.0, onlineCaptureWall: wall + 6.0, onlineDeliveryWall: wall + 6.2,
            expectBind: false, tag: "control-explicitMono16-equal16.0"
        )
        runInSessionRollbackScenario(
            disconnectWall: wall + 6.0, disconnectMono: 16.0, disconnectCaptureWall: nil,
            onlineMono: 16.1, onlineCaptureWall: wall + 6.1, onlineDeliveryWall: wall + 6.2,
            expectBind: true, tag: "control-explicitMono16-fresh16.1"
        )
        runInSessionRollbackScenario(
            disconnectWall: wall + 6.0, disconnectMono: nil, disconnectCaptureWall: wall + 6.0,
            onlineMono: 15.5, onlineCaptureWall: wall + 5.5, onlineDeliveryWall: wall + 6.2,
            expectBind: false, tag: "control-explicitCaptureWall6-late15.5"
        )
        runInSessionRollbackScenario(
            disconnectWall: wall + 6.0, disconnectMono: nil, disconnectCaptureWall: wall + 6.0,
            onlineMono: 16.1, onlineCaptureWall: wall + 6.1, onlineDeliveryWall: wall + 6.2,
            expectBind: true, tag: "control-explicitCaptureWall6-fresh16.1"
        )
    }

    // Rev 7 P1 (Coordinator Rollback Sync): 正式调度器在线采样或显式采集墙钟在线后发生墙钟回跳，
    // Hub 与协调器必须同步撤销补录资格（15.5s / 16.0s 拒绝，16.1s 真实重连绑定 1000 Wh）
    func testRev7P1_DeliveryWallOnlyRollbackDisconnectRevokesAfterSchedulerSampleAndCaptureWallOnlineA() {
        let uuidA = "11111111-1111-1111-1111-111111111111"
        let vehUUID = "33333333-3333-3333-3333-333333333333"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true) // 1000 Wh
        let wall = 1_764_310_000.0

        enum OnlineSetupKind {
            case notifyPlusSchedulerTick
            case notifyWithExplicitCaptureWall
        }

        func runScenario(
            setup: OnlineSetupKind,
            disconnectWall: TimeInterval,
            disconnectMono: TimeInterval?,
            onlineMono: TimeInterval,
            onlineCaptureWall: TimeInterval,
            onlineDeliveryWall: TimeInterval,
            expectBind: Bool,
            tag: String
        ) {
            let f = makeLiveSchedulerFixture()
            defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

            for s in 1...14 {
                XCTAssertTrue(feedSchedulerTick(
                    scheduler: f.scheduler,
                    hub: f.hub,
                    uptime: Double(s),
                    wallTs: wall + Double(s),
                    speedKmh: 36.0,
                    bmsConnected: false,
                    bmsUUID: nil,
                    stableUUID: vehUUID
                ).didIngest)
            }
            let sid = f.hub.currentSessionId!

            // t=15s: unconfigured Battery A online, populating coordinator lastEligibilityWallTimestamp = W+15.0
            var t15A = BMSTelemetry()
            t15A.temperaturesC = [25.0]
            t15A.lastUpdatedUptime = 15.0
            switch setup {
            case .notifyPlusSchedulerTick:
                f.hub.updateBMSTelemetry(t15A, connected: true, at: wall + 15.0, monotonicUptime: 15.0, deviceId: uuidA)
                XCTAssertTrue(feedSchedulerTick(
                    scheduler: f.scheduler,
                    hub: f.hub,
                    uptime: 15.0,
                    wallTs: wall + 15.0,
                    speedKmh: 36.0,
                    bmsConnected: true,
                    bmsUUID: uuidA,
                    stableUUID: vehUUID
                ).didIngest)
            case .notifyWithExplicitCaptureWall:
                f.hub.updateBMSTelemetry(
                    t15A,
                    connected: true,
                    at: wall + 15.0,
                    monotonicUptime: 15.0,
                    captureWallTimestamp: wall + 15.0,
                    deviceId: uuidA
                )
            }
            XCTAssertTrue(f.hub.currentBMSState(atMonotonicUptime: 15.1).connected, "Scenario \(tag): expected A online at 15.1s")

            // t=16s: wall clock rolled back; genuine disconnect arrives
            f.hub.updateBMSTelemetry(
                BMSTelemetry(),
                connected: false,
                at: disconnectWall,
                monotonicUptime: disconnectMono,
                captureWallTimestamp: nil,
                deviceId: nil
            )
            // Hub live BMS cache MUST be cleared
            let stateAfterDisconnect = f.hub.currentBMSState(atMonotonicUptime: 16.05)
            XCTAssertFalse(stateAfterDisconnect.connected, "Scenario \(tag): Hub must clear live BMS cache")
            XCTAssertNil(stateAfterDisconnect.telemetry, "Scenario \(tag): Hub must clear live BMS telemetry")

            // Offline save A (1000 Wh)
            XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))
            XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid))

            // Candidate online A frame arrives
            var evA = BMSTelemetry()
            evA.temperaturesC = [26.0]
            evA.lastUpdatedUptime = onlineMono
            f.hub.updateBMSTelemetry(
                evA,
                connected: true,
                at: onlineDeliveryWall,
                monotonicUptime: onlineMono,
                captureWallTimestamp: onlineCaptureWall,
                deviceId: uuidA
            )
            if disconnectMono == nil && expectBind {
                XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid))
                XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: onlineMono, wallTs: onlineDeliveryWall, bmsConnected: true, bmsUUID: uuidA, stableUUID: vehUUID).didIngest)
            }
            if expectBind {
                XCTAssertEqual(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid)?.nominalWh ?? -1, 1000.0, accuracy: 1e-6, "Scenario \(tag): expected pending 1000 Wh")
            } else {
                XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid), "Scenario \(tag): coordinator must refuse late/equal frame")
            }

            // Independent freeze + consume + Sidecar reload verification
            let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 18.0, reason: "manual")!
            XCTAssertEqual(pkt.sessionId, sid)
            let bound = f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store)
            XCTAssertEqual(bound, expectBind, "Scenario \(tag): expected bind=\(expectBind)")
            XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))

            let reloaded = RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid)
            if expectBind {
                assertBoundMetadata(reloaded, uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
            } else {
                assertUnboundMetadata(reloaded)
            }
        }

        // Exact Codex repro: t=15s online notification + scheduler online sample -> delivery-wall-only rollback W+6.0
        runScenario(setup: .notifyPlusSchedulerTick, disconnectWall: wall + 6.0, disconnectMono: nil, onlineMono: 15.5, onlineCaptureWall: wall + 5.5, onlineDeliveryWall: wall + 6.2, expectBind: false, tag: "schedTick-W+6-late15.5")
        runScenario(setup: .notifyPlusSchedulerTick, disconnectWall: wall + 6.0, disconnectMono: nil, onlineMono: 16.0, onlineCaptureWall: wall + 6.0, onlineDeliveryWall: wall + 6.2, expectBind: false, tag: "schedTick-W+6-equal16.0")
        runScenario(setup: .notifyPlusSchedulerTick, disconnectWall: wall + 6.0, disconnectMono: nil, onlineMono: 16.1, onlineCaptureWall: wall + 6.1, onlineDeliveryWall: wall + 6.2, expectBind: true, tag: "schedTick-W+6-fresh16.1")

        // Large 60s rollback (W-44.0) after scheduler online sample
        runScenario(setup: .notifyPlusSchedulerTick, disconnectWall: wall - 44.0, disconnectMono: nil, onlineMono: 15.5, onlineCaptureWall: wall - 44.5, onlineDeliveryWall: wall - 43.8, expectBind: false, tag: "schedTick-W-44-late15.5")
        runScenario(setup: .notifyPlusSchedulerTick, disconnectWall: wall - 44.0, disconnectMono: nil, onlineMono: 16.0, onlineCaptureWall: wall - 44.0, onlineDeliveryWall: wall - 43.8, expectBind: false, tag: "schedTick-W-44-equal16.0")
        runScenario(setup: .notifyPlusSchedulerTick, disconnectWall: wall - 44.0, disconnectMono: nil, onlineMono: 16.1, onlineCaptureWall: wall - 43.9, onlineDeliveryWall: wall - 43.8, expectBind: true, tag: "schedTick-W-44-fresh16.1")

        // Equivalent trigger: t=15s online notification with explicit captureWallTimestamp=W+15.0 -> delivery-wall-only rollback W+6.0
        runScenario(setup: .notifyWithExplicitCaptureWall, disconnectWall: wall + 6.0, disconnectMono: nil, onlineMono: 15.5, onlineCaptureWall: wall + 5.5, onlineDeliveryWall: wall + 6.2, expectBind: false, tag: "captureWall15-W+6-late15.5")
        runScenario(setup: .notifyWithExplicitCaptureWall, disconnectWall: wall + 6.0, disconnectMono: nil, onlineMono: 16.0, onlineCaptureWall: wall + 6.0, onlineDeliveryWall: wall + 6.2, expectBind: false, tag: "captureWall15-W+6-equal16.0")
        runScenario(setup: .notifyWithExplicitCaptureWall, disconnectWall: wall + 6.0, disconnectMono: nil, onlineMono: 16.1, onlineCaptureWall: wall + 6.1, onlineDeliveryWall: wall + 6.2, expectBind: true, tag: "captureWall15-W+6-fresh16.1")

        // Control: explicit monotonicUptime=16.0 after scheduler sample
        runScenario(setup: .notifyPlusSchedulerTick, disconnectWall: wall + 6.0, disconnectMono: 16.0, onlineMono: 15.5, onlineCaptureWall: wall + 5.5, onlineDeliveryWall: wall + 6.2, expectBind: false, tag: "schedTick-mono16-late15.5")
        runScenario(setup: .notifyPlusSchedulerTick, disconnectWall: wall + 6.0, disconnectMono: 16.0, onlineMono: 16.0, onlineCaptureWall: wall + 6.0, onlineDeliveryWall: wall + 6.2, expectBind: false, tag: "schedTick-mono16-equal16.0")
        runScenario(setup: .notifyPlusSchedulerTick, disconnectWall: wall + 6.0, disconnectMono: 16.0, onlineMono: 16.1, onlineCaptureWall: wall + 6.1, onlineDeliveryWall: wall + 6.2, expectBind: true, tag: "schedTick-mono16-fresh16.1")
    }

    // Rev 7 P1 (Unified Rollback Revocation): 墙钟回跳后，在线缺失 UUID、在线非法 UUID、以及显式采集墙钟回跳断连
    // 均须在 Hub 与协调器中统一撤销补录资格（15.5s / 16.0s 拒绝，16.1s 真实重连绑定 1000 Wh），同时保留跨行程隔离与异电池冲突优先
    func testRev7P1_WallClockRollbackUnifiedRevocation_MissingInvalidUUIDAndCaptureWallDisconnect() {
        let uuidA = "11111111-1111-1111-1111-111111111111"
        let uuidB = "22222222-2222-2222-2222-222222222222"
        let vehUUID = "33333333-3333-3333-3333-333333333333"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true) // 1000 Wh
        let wall = 1_764_320_000.0

        enum OnlineSetupKind {
            case notifyPlusSchedulerTick
            case notifyWithExplicitCaptureWall
        }

        enum RevocationKind {
            case missingUUID(wall: TimeInterval, mono: TimeInterval?, captureWall: TimeInterval?)
            case invalidUUID(wall: TimeInterval, mono: TimeInterval?, captureWall: TimeInterval?)
            case explicitCaptureWallDisconnect(wall: TimeInterval, mono: TimeInterval?)
        }

        func runScenario(
            setup: OnlineSetupKind,
            revocation: RevocationKind,
            onlineMono: TimeInterval,
            onlineCaptureWall: TimeInterval,
            onlineDeliveryWall: TimeInterval,
            expectBind: Bool,
            tag: String
        ) {
            let f = makeLiveSchedulerFixture()
            defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

            for s in 1...14 {
                XCTAssertTrue(feedSchedulerTick(
                    scheduler: f.scheduler,
                    hub: f.hub,
                    uptime: Double(s),
                    wallTs: wall + Double(s),
                    speedKmh: 36.0,
                    bmsConnected: false,
                    bmsUUID: nil,
                    stableUUID: vehUUID
                ).didIngest)
            }
            let sid = f.hub.currentSessionId!

            // t=15s: unconfigured Battery A online (populates coordinator lastEligibilityWallTimestamp = W+15.0)
            var t15A = BMSTelemetry()
            t15A.temperaturesC = [25.0]
            t15A.lastUpdatedUptime = 15.0
            switch setup {
            case .notifyPlusSchedulerTick:
                f.hub.updateBMSTelemetry(t15A, connected: true, at: wall + 15.0, monotonicUptime: 15.0, deviceId: uuidA)
                XCTAssertTrue(feedSchedulerTick(
                    scheduler: f.scheduler,
                    hub: f.hub,
                    uptime: 15.0,
                    wallTs: wall + 15.0,
                    speedKmh: 36.0,
                    bmsConnected: true,
                    bmsUUID: uuidA,
                    stableUUID: vehUUID
                ).didIngest)
            case .notifyWithExplicitCaptureWall:
                f.hub.updateBMSTelemetry(
                    t15A,
                    connected: true,
                    at: wall + 15.0,
                    monotonicUptime: 15.0,
                    captureWallTimestamp: wall + 15.0,
                    deviceId: uuidA
                )
            }
            XCTAssertTrue(f.hub.currentBMSState(atMonotonicUptime: 15.1).connected, "Scenario \(tag): expected A online at 15.1s")

            // t=16s: wall-clock-rolled-back revocation event
            switch revocation {
            case let .missingUUID(revWall, revMono, revCaptureWall):
                var tel = BMSTelemetry(); tel.temperaturesC = [25.0]; tel.lastUpdatedUptime = revMono
                f.hub.updateBMSTelemetry(
                    tel,
                    connected: true,
                    at: revWall,
                    monotonicUptime: revMono,
                    captureWallTimestamp: revCaptureWall,
                    deviceId: nil
                )
            case let .invalidUUID(revWall, revMono, revCaptureWall):
                var tel = BMSTelemetry(); tel.temperaturesC = [25.0]; tel.lastUpdatedUptime = revMono
                f.hub.updateBMSTelemetry(
                    tel,
                    connected: true,
                    at: revWall,
                    monotonicUptime: revMono,
                    captureWallTimestamp: revCaptureWall,
                    deviceId: "bad"
                )
            case let .explicitCaptureWallDisconnect(revWall, revMono):
                f.hub.updateBMSTelemetry(
                    BMSTelemetry(),
                    connected: false,
                    at: revWall,
                    monotonicUptime: revMono,
                    captureWallTimestamp: revWall,
                    deviceId: nil
                )
                let stateAfterDisconnect = f.hub.currentBMSState(atMonotonicUptime: 16.05)
                XCTAssertFalse(stateAfterDisconnect.connected, "Scenario \(tag): Hub must clear live BMS cache on disconnect")
                XCTAssertNil(stateAfterDisconnect.telemetry, "Scenario \(tag): Hub must clear live BMS telemetry on disconnect")
            }

            // Offline save A (50V x 20Ah = 1000 Wh, allowActiveSessionBackfill: false)
            XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))
            XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid), "Scenario \(tag): offline save must not backfill")

            // Candidate online A frame arrives
            var evA = BMSTelemetry()
            evA.temperaturesC = [26.0]
            evA.lastUpdatedUptime = onlineMono
            f.hub.updateBMSTelemetry(
                evA,
                connected: true,
                at: onlineDeliveryWall,
                monotonicUptime: onlineMono,
                captureWallTimestamp: onlineCaptureWall,
                deviceId: uuidA
            )
            let isWallOnlyRevocation: Bool
            switch revocation {
            case let .missingUUID(_, revMono, _), let .invalidUUID(_, revMono, _), let .explicitCaptureWallDisconnect(_, revMono):
                isWallOnlyRevocation = (revMono == nil)
            }
            if isWallOnlyRevocation && expectBind {
                XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid))
                XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: onlineMono, wallTs: onlineDeliveryWall, bmsConnected: true, bmsUUID: uuidA, stableUUID: vehUUID).didIngest)
            }
            if expectBind {
                XCTAssertEqual(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid)?.nominalWh ?? -1, 1000.0, accuracy: 1e-6, "Scenario \(tag): expected pending 1000 Wh")
            } else {
                XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid), "Scenario \(tag): late/equal frame must be refused")
            }

            // Independent freeze + consume idempotency + Sidecar reload verification
            let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 18.0, reason: "manual")!
            XCTAssertEqual(pkt.sessionId, sid)
            let bound = f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store)
            XCTAssertEqual(bound, expectBind, "Scenario \(tag): expected bind=\(expectBind)")
            XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))

            let reloaded = RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid)
            if expectBind {
                assertBoundMetadata(reloaded, uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
            } else {
                assertUnboundMetadata(reloaded)
            }
        }

        // 1. Online with missing UUID (deviceId: nil) across both setups, W+6.0 and W-44.0
        for (setupName, setup): (String, OnlineSetupKind) in [
            ("schedTick", .notifyPlusSchedulerTick),
            ("captureWall15", .notifyWithExplicitCaptureWall)
        ] {
            runScenario(setup: setup, revocation: .missingUUID(wall: wall + 6.0, mono: nil, captureWall: nil), onlineMono: 15.5, onlineCaptureWall: wall + 5.5, onlineDeliveryWall: wall + 6.2, expectBind: false, tag: "\(setupName)-missingUUID-W+6-late15.5")
            runScenario(setup: setup, revocation: .missingUUID(wall: wall + 6.0, mono: nil, captureWall: nil), onlineMono: 16.0, onlineCaptureWall: wall + 6.0, onlineDeliveryWall: wall + 6.2, expectBind: false, tag: "\(setupName)-missingUUID-W+6-equal16.0")
            runScenario(setup: setup, revocation: .missingUUID(wall: wall + 6.0, mono: nil, captureWall: nil), onlineMono: 16.1, onlineCaptureWall: wall + 6.1, onlineDeliveryWall: wall + 6.2, expectBind: true, tag: "\(setupName)-missingUUID-W+6-fresh16.1")

            runScenario(setup: setup, revocation: .missingUUID(wall: wall - 44.0, mono: nil, captureWall: nil), onlineMono: 15.5, onlineCaptureWall: wall - 44.5, onlineDeliveryWall: wall - 43.8, expectBind: false, tag: "\(setupName)-missingUUID-W-44-late15.5")
            runScenario(setup: setup, revocation: .missingUUID(wall: wall - 44.0, mono: nil, captureWall: nil), onlineMono: 16.0, onlineCaptureWall: wall - 44.0, onlineDeliveryWall: wall - 43.8, expectBind: false, tag: "\(setupName)-missingUUID-W-44-equal16.0")
            runScenario(setup: setup, revocation: .missingUUID(wall: wall - 44.0, mono: nil, captureWall: nil), onlineMono: 16.1, onlineCaptureWall: wall - 43.9, onlineDeliveryWall: wall - 43.8, expectBind: true, tag: "\(setupName)-missingUUID-W-44-fresh16.1")

            // 2. Online with invalid UUID (deviceId: "bad") across both setups, W+6.0 and W-44.0
            runScenario(setup: setup, revocation: .invalidUUID(wall: wall + 6.0, mono: nil, captureWall: nil), onlineMono: 15.5, onlineCaptureWall: wall + 5.5, onlineDeliveryWall: wall + 6.2, expectBind: false, tag: "\(setupName)-invalidUUID-W+6-late15.5")
            runScenario(setup: setup, revocation: .invalidUUID(wall: wall + 6.0, mono: nil, captureWall: nil), onlineMono: 16.0, onlineCaptureWall: wall + 6.0, onlineDeliveryWall: wall + 6.2, expectBind: false, tag: "\(setupName)-invalidUUID-W+6-equal16.0")
            runScenario(setup: setup, revocation: .invalidUUID(wall: wall + 6.0, mono: nil, captureWall: nil), onlineMono: 16.1, onlineCaptureWall: wall + 6.1, onlineDeliveryWall: wall + 6.2, expectBind: true, tag: "\(setupName)-invalidUUID-W+6-fresh16.1")

            runScenario(setup: setup, revocation: .invalidUUID(wall: wall - 44.0, mono: nil, captureWall: nil), onlineMono: 15.5, onlineCaptureWall: wall - 44.5, onlineDeliveryWall: wall - 43.8, expectBind: false, tag: "\(setupName)-invalidUUID-W-44-late15.5")
            runScenario(setup: setup, revocation: .invalidUUID(wall: wall - 44.0, mono: nil, captureWall: nil), onlineMono: 16.0, onlineCaptureWall: wall - 44.0, onlineDeliveryWall: wall - 43.8, expectBind: false, tag: "\(setupName)-invalidUUID-W-44-equal16.0")
            runScenario(setup: setup, revocation: .invalidUUID(wall: wall - 44.0, mono: nil, captureWall: nil), onlineMono: 16.1, onlineCaptureWall: wall - 43.9, onlineDeliveryWall: wall - 43.8, expectBind: true, tag: "\(setupName)-invalidUUID-W-44-fresh16.1")

            // 3. Disconnect with explicit rolled-back captureWallTimestamp (W+6.0) across both setups
            runScenario(setup: setup, revocation: .explicitCaptureWallDisconnect(wall: wall + 6.0, mono: nil), onlineMono: 15.5, onlineCaptureWall: wall + 5.5, onlineDeliveryWall: wall + 6.2, expectBind: false, tag: "\(setupName)-captureWallDisc-W+6-late15.5")
            runScenario(setup: setup, revocation: .explicitCaptureWallDisconnect(wall: wall + 6.0, mono: nil), onlineMono: 16.0, onlineCaptureWall: wall + 6.0, onlineDeliveryWall: wall + 6.2, expectBind: false, tag: "\(setupName)-captureWallDisc-W+6-equal16.0")
            runScenario(setup: setup, revocation: .explicitCaptureWallDisconnect(wall: wall + 6.0, mono: nil), onlineMono: 16.1, onlineCaptureWall: wall + 6.1, onlineDeliveryWall: wall + 6.2, expectBind: true, tag: "\(setupName)-captureWallDisc-W+6-fresh16.1")
        }

        // 4. Controls with explicit monotonicUptime=16.0
        runScenario(setup: .notifyPlusSchedulerTick, revocation: .missingUUID(wall: wall + 6.0, mono: 16.0, captureWall: nil), onlineMono: 15.5, onlineCaptureWall: wall + 5.5, onlineDeliveryWall: wall + 6.2, expectBind: false, tag: "control-missingUUID-mono16-late15.5")
        runScenario(setup: .notifyPlusSchedulerTick, revocation: .missingUUID(wall: wall + 6.0, mono: 16.0, captureWall: nil), onlineMono: 16.1, onlineCaptureWall: wall + 6.1, onlineDeliveryWall: wall + 6.2, expectBind: true, tag: "control-missingUUID-mono16-fresh16.1")
        runScenario(setup: .notifyPlusSchedulerTick, revocation: .invalidUUID(wall: wall + 6.0, mono: 16.0, captureWall: nil), onlineMono: 16.0, onlineCaptureWall: wall + 6.0, onlineDeliveryWall: wall + 6.2, expectBind: false, tag: "control-invalidUUID-mono16-equal16.0")
        runScenario(setup: .notifyPlusSchedulerTick, revocation: .invalidUUID(wall: wall + 6.0, mono: 16.0, captureWall: nil), onlineMono: 16.1, onlineCaptureWall: wall + 6.1, onlineDeliveryWall: wall + 6.2, expectBind: true, tag: "control-invalidUUID-mono16-fresh16.1")

        // 5. Multi-BMS conflict priority preserved after rollback invalid-UUID revocation
        do {
            let f = makeLiveSchedulerFixture()
            defer { f.defaults.removePersistentDomain(forName: f.suiteName) }
            for s in 1...14 {
                XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: wall + Double(s), speedKmh: 36.0, bmsConnected: false, bmsUUID: nil, stableUUID: vehUUID).didIngest)
            }
            let sid = f.hub.currentSessionId!
            var t15A = BMSTelemetry(); t15A.temperaturesC = [25.0]; t15A.lastUpdatedUptime = 15.0
            f.hub.updateBMSTelemetry(t15A, connected: true, at: wall + 15.0, monotonicUptime: 15.0, deviceId: uuidA)
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 15.0, wallTs: wall + 15.0, speedKmh: 36.0, bmsConnected: true, bmsUUID: uuidA, stableUUID: vehUUID).didIngest)

            // Rolled-back invalid UUID revocation
            var badTel = BMSTelemetry(); badTel.temperaturesC = [25.0]
            f.hub.updateBMSTelemetry(badTel, connected: true, at: wall + 6.0, monotonicUptime: nil, deviceId: "bad")
            XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))

            // Late B at 15.5s (62°C) + fresh A at 16.1s -> permanent multi-BMS conflict
            var lateB = BMSTelemetry(); lateB.temperaturesC = [62.0]; lateB.lastUpdatedUptime = 15.5
            f.hub.updateBMSTelemetry(lateB, connected: true, at: wall + 6.2, monotonicUptime: 15.5, captureWallTimestamp: wall + 5.5, deviceId: uuidB)
            var freshA = BMSTelemetry(); freshA.temperaturesC = [26.0]; freshA.lastUpdatedUptime = 16.1
            f.hub.updateBMSTelemetry(freshA, connected: true, at: wall + 6.2, monotonicUptime: 16.1, captureWallTimestamp: wall + 6.1, deviceId: uuidA)

            let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 18.0, reason: "manual")!
            XCTAssertEqual(pkt.sessionId, sid)
            XCTAssertEqual(pkt.summary.maxCellTempC ?? -1, 62.0, accuracy: 1e-6)
            XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
            assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid))
        }
    }

    // Rev 7 P1 (Sample Spanning Wall-Clock Rollback): 15.5s 在墙钟回跳前采集，16s 墙钟回退 10s 并撤销，
    // 16.2s 旧帧携回跳前 captureWall=W+15.5 > delivery=W+6.2 送达 -> 必须拒绝绑定；后续真实重连 16.1s 正常绑定 1000 Wh
    func testRev7P1_SampleSpanningWallClockRollback_PreJumpCapturePostJumpDeliveryRefusesBind() {
        let uuidA = "11111111-1111-1111-1111-111111111111"
        let uuidB = "22222222-2222-2222-2222-222222222222"
        let vehUUID = "33333333-3333-3333-3333-333333333333"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true) // 1000 Wh
        let wall = 1_764_330_000.0

        enum RevocationPath: CaseIterable {
            case deliveryWallOnlyDisconnect
            case missingUUID
            case invalidUUID
            case explicitCaptureWallDisconnect
            case monotonicDisconnectControl

            var label: String {
                switch self {
                case .deliveryWallOnlyDisconnect: return "deliveryWallOnlyDisconnect"
                case .missingUUID: return "missingUUID"
                case .invalidUUID: return "invalidUUID"
                case .explicitCaptureWallDisconnect: return "explicitCaptureWallDisconnect"
                case .monotonicDisconnectControl: return "monotonicDisconnectControl"
                }
            }
        }

        func setupSessionAndRevoke(_ path: RevocationPath) -> (
            f: (hub: CustomRideSessionHub, scheduler: LiveTelemetryScheduler, store: RideTripSidecarStore, suiteName: String, defaults: UserDefaults),
            sid: String
        ) {
            let f = makeLiveSchedulerFixture()
            for s in 1...14 {
                XCTAssertTrue(feedSchedulerTick(
                    scheduler: f.scheduler,
                    hub: f.hub,
                    uptime: Double(s),
                    wallTs: wall + Double(s),
                    speedKmh: 36.0,
                    bmsConnected: false,
                    bmsUUID: nil,
                    stableUUID: vehUUID
                ).didIngest)
            }
            let sid = f.hub.currentSessionId!

            // t=15s: unconfigured Battery A online notification + scheduler online sample
            var t15A = BMSTelemetry(); t15A.temperaturesC = [25.0]; t15A.lastUpdatedUptime = 15.0
            f.hub.updateBMSTelemetry(t15A, connected: true, at: wall + 15.0, monotonicUptime: 15.0, deviceId: uuidA)
            XCTAssertTrue(feedSchedulerTick(
                scheduler: f.scheduler,
                hub: f.hub,
                uptime: 15.0,
                wallTs: wall + 15.0,
                speedKmh: 36.0,
                bmsConnected: true,
                bmsUUID: uuidA,
                stableUUID: vehUUID
            ).didIngest)

            // t=16s: system wall clock rolls back 10s (W+16 -> W+6) and revocation occurs
            switch path {
            case .deliveryWallOnlyDisconnect:
                f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 6.0, monotonicUptime: nil, captureWallTimestamp: nil, deviceId: nil)
            case .missingUUID:
                var tel = BMSTelemetry(); tel.temperaturesC = [25.0]
                f.hub.updateBMSTelemetry(tel, connected: true, at: wall + 6.0, monotonicUptime: nil, captureWallTimestamp: nil, deviceId: nil)
            case .invalidUUID:
                var tel = BMSTelemetry(); tel.temperaturesC = [25.0]
                f.hub.updateBMSTelemetry(tel, connected: true, at: wall + 6.0, monotonicUptime: nil, captureWallTimestamp: nil, deviceId: "bad")
            case .explicitCaptureWallDisconnect:
                f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 6.0, monotonicUptime: nil, captureWallTimestamp: wall + 6.0, deviceId: nil)
            case .monotonicDisconnectControl:
                f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 6.0, monotonicUptime: 16.0, captureWallTimestamp: nil, deviceId: nil)
            }

            // Offline save A (50V x 20Ah = 1000 Wh)
            XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))
            XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid))
            return (f, sid)
        }

        // 1. Standalone freeze/consume/Sidecar reload across all 4 wall-only revocation paths + monotonic control
        for path in RevocationPath.allCases {
            let cases: [(mono: TimeInterval?, captureWall: TimeInterval, deliveryWall: TimeInterval, expectBind: Bool, name: String)] = [
                (15.5, wall + 5.5, wall + 6.2, false, "postJumpOld-15.5"),
                (15.5, wall + 15.5, wall + 6.2, false, "preJumpCapture-postJumpDelivery-15.5"),
                (nil, wall + 15.5, wall + 6.2, false, "preJumpCapture-noMono-postJumpDelivery"),
                (16.0, wall + 6.0, wall + 6.2, false, "equal-16.0"),
                (16.1, wall + 6.1, wall + 6.2, true, "genuineReconnect-16.1")
            ]
            for c in cases {
                let (f, sid) = setupSessionAndRevoke(path)
                defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

                var evA = BMSTelemetry(); evA.temperaturesC = [26.0]
                if let m = c.mono { evA.lastUpdatedUptime = m }
                f.hub.updateBMSTelemetry(
                    evA,
                    connected: true,
                    at: c.deliveryWall,
                    monotonicUptime: c.mono,
                    captureWallTimestamp: c.captureWall,
                    deviceId: uuidA
                )
                if path != .monotonicDisconnectControl && c.expectBind, let m = c.mono {
                    XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid), "\(path.label)/\(c.name): wall-only notification alone must not bind without authoritative confirmation")
                    XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: m, wallTs: c.deliveryWall, speedKmh: 36.0, bmsConnected: true, bmsUUID: uuidA, stableUUID: vehUUID).didIngest)
                }
                if c.expectBind {
                    XCTAssertEqual(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid)?.nominalWh ?? -1, 1000.0, accuracy: 1e-6, "\(path.label)/\(c.name)")
                } else {
                    XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid), "\(path.label)/\(c.name) must refuse binding")
                }

                let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 18.0, reason: "manual")!
                XCTAssertEqual(pkt.sessionId, sid)
                let bound = f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store)
                XCTAssertEqual(bound, c.expectBind, "\(path.label)/\(c.name) bind mismatch")
                XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))

                let reloaded = RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid)
                if c.expectBind {
                    assertBoundMetadata(reloaded, uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
                } else {
                    assertUnboundMetadata(reloaded)
                }
            }
        }

        // 2. Two-step sequence across all 4 wall-only revocation paths:
        //    pre-jump old frame (15.5 / W+15.5 / at W+6.2) -> assert pendingSnapshot == nil ->
        //    subsequent genuine reconnect (16.1 / W+6.1 / at W+6.2) -> binds 1000 Wh cleanly on Sidecar reload
        for path in [RevocationPath.deliveryWallOnlyDisconnect, .missingUUID, .invalidUUID, .explicitCaptureWallDisconnect] {
            let (f, sid) = setupSessionAndRevoke(path)
            defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

            var preJumpA = BMSTelemetry(); preJumpA.temperaturesC = [26.0]; preJumpA.lastUpdatedUptime = 15.5
            f.hub.updateBMSTelemetry(preJumpA, connected: true, at: wall + 6.2, monotonicUptime: 15.5, captureWallTimestamp: wall + 15.5, deviceId: uuidA)
            XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid), "\(path.label): pre-jump frame must NOT bind before reconnect")

            var genuineA = BMSTelemetry(); genuineA.temperaturesC = [27.0]; genuineA.lastUpdatedUptime = 16.1
            f.hub.updateBMSTelemetry(genuineA, connected: true, at: wall + 6.2, monotonicUptime: 16.1, captureWallTimestamp: wall + 6.1, deviceId: uuidA)
            XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid), "\(path.label): notification alone without authoritative confirmation must not bind")
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 16.1, wallTs: wall + 6.2, speedKmh: 36.0, bmsConnected: true, bmsUUID: uuidA, stableUUID: vehUUID).didIngest)
            XCTAssertEqual(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid)?.nominalWh ?? -1, 1000.0, accuracy: 1e-6, "\(path.label): genuine reconnect must bind 1000 Wh")

            let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 18.0, reason: "manual")!
            XCTAssertEqual(pkt.sessionId, sid)
            XCTAssertTrue(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
            XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
            assertBoundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid), uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
        }

        // 3. Multi-BMS conflict priority preserved when pre-jump late Battery B (15.5 / W+15.5 / at W+6.2, 62°C)
        //    arrives before genuine reconnect A (16.1 / W+6.1 / at W+6.2)
        do {
            let (f, sid) = setupSessionAndRevoke(.deliveryWallOnlyDisconnect)
            defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

            var preJumpB = BMSTelemetry(); preJumpB.temperaturesC = [62.0]; preJumpB.lastUpdatedUptime = 15.5
            f.hub.updateBMSTelemetry(preJumpB, connected: true, at: wall + 6.2, monotonicUptime: 15.5, captureWallTimestamp: wall + 15.5, deviceId: uuidB)
            var genuineA = BMSTelemetry(); genuineA.temperaturesC = [27.0]; genuineA.lastUpdatedUptime = 16.1
            f.hub.updateBMSTelemetry(genuineA, connected: true, at: wall + 6.2, monotonicUptime: 16.1, captureWallTimestamp: wall + 6.1, deviceId: uuidA)

            let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 18.0, reason: "manual")!
            XCTAssertEqual(pkt.sessionId, sid)
            XCTAssertEqual(pkt.summary.maxCellTempC ?? -1, 62.0, accuracy: 1e-6)
            XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
            assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid))
        }
    }

    /// Rev 7 P1 (qareport.md:949): Wall-clock catch-up after rollback (-0.6s and -10s).
    /// Across all 4 wall-only revocation paths, once wall clock catches up to or exceeds the old sample's
    /// capture wall time (W+15.45 / W+15.50 / W+15.60), delayed pre-disconnect frames MUST still be refused
    /// until an authoritative live scheduler sample or strictly newer capture-time connectionGeneration confirms.
    func testRev7P1_WallClockCatchUpAfterRollback_RefusesOldFrameUntilSchedulerOrGenerationConfirms() {
        let uuidA = "11111111-1111-1111-1111-111111111111"
        let vehUUID = "33333333-3333-3333-3333-333333333333"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)
        let wall = 1_764_360_000.0

        enum RevocationPath: CaseIterable {
            case deliveryWallOnlyDisconnect
            case missingUUID
            case invalidUUID
            case explicitCaptureWallDisconnect
            case monotonicDisconnectControl

            var label: String {
                switch self {
                case .deliveryWallOnlyDisconnect: return "deliveryWallOnlyDisconnect"
                case .missingUUID: return "missingUUID"
                case .invalidUUID: return "invalidUUID"
                case .explicitCaptureWallDisconnect: return "explicitCaptureWallDisconnect"
                case .monotonicDisconnectControl: return "monotonicDisconnectControl"
                }
            }
        }

        func setupSessionAndRevoke(_ path: RevocationPath, revokeWall: TimeInterval) -> (
            f: (hub: CustomRideSessionHub, scheduler: LiveTelemetryScheduler, store: RideTripSidecarStore, suiteName: String, defaults: UserDefaults),
            sid: String
        ) {
            let f = makeLiveSchedulerFixture()
            for s in 1...14 {
                XCTAssertTrue(feedSchedulerTick(
                    scheduler: f.scheduler,
                    hub: f.hub,
                    uptime: Double(s),
                    wallTs: wall + Double(s),
                    speedKmh: 36.0,
                    bmsConnected: false,
                    bmsUUID: nil,
                    stableUUID: vehUUID
                ).didIngest)
            }
            let sid = f.hub.currentSessionId!

            var t15A = BMSTelemetry(); t15A.temperaturesC = [25.0]; t15A.lastUpdatedUptime = 15.0
            f.hub.updateBMSTelemetry(t15A, connected: true, at: wall + 15.0, monotonicUptime: 15.0, deviceId: uuidA)
            XCTAssertTrue(feedSchedulerTick(
                scheduler: f.scheduler,
                hub: f.hub,
                uptime: 15.0,
                wallTs: wall + 15.0,
                speedKmh: 36.0,
                bmsConnected: true,
                bmsUUID: uuidA,
                stableUUID: vehUUID
            ).didIngest)

            switch path {
            case .deliveryWallOnlyDisconnect:
                f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: revokeWall, monotonicUptime: nil, captureWallTimestamp: nil, deviceId: nil)
            case .missingUUID:
                var tel = BMSTelemetry(); tel.temperaturesC = [25.0]
                f.hub.updateBMSTelemetry(tel, connected: true, at: revokeWall, monotonicUptime: nil, captureWallTimestamp: nil, deviceId: nil)
            case .invalidUUID:
                var tel = BMSTelemetry(); tel.temperaturesC = [25.0]
                f.hub.updateBMSTelemetry(tel, connected: true, at: revokeWall, monotonicUptime: nil, captureWallTimestamp: nil, deviceId: "bad")
            case .explicitCaptureWallDisconnect:
                f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: revokeWall, monotonicUptime: nil, captureWallTimestamp: revokeWall, deviceId: nil)
            case .monotonicDisconnectControl:
                f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: revokeWall, monotonicUptime: 16.0, captureWallTimestamp: nil, deviceId: nil)
            }

            XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))
            XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid))
            return (f, sid)
        }

        // 1. Exact qareport.md:949 matrix: -0.6s rollback (W+16.0 -> W+15.4) across all 4 wall-only paths + mono control,
        //    testing before catch-up (W+15.45), exact catch-up (W+15.50), and past catch-up (W+15.60), plus -10s rollback delayed to W+15.60.
        let catchUpMatrix: [(revokeWall: TimeInterval, deliveryWall: TimeInterval, name: String)] = [
            (wall + 15.4, wall + 15.45, "rollback0.6s-beforeCatchUp-15.45"),
            (wall + 15.4, wall + 15.50, "rollback0.6s-exactCatchUp-15.50"),
            (wall + 15.4, wall + 15.60, "rollback0.6s-pastCatchUp-15.60"),
            (wall + 6.0, wall + 15.60, "rollback10s-pastCatchUp-15.60")
        ]
        for path in RevocationPath.allCases {
            for m in catchUpMatrix {
                let (f, sid) = setupSessionAndRevoke(path, revokeWall: m.revokeWall)
                defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

                var oldA = BMSTelemetry(); oldA.temperaturesC = [26.0]; oldA.lastUpdatedUptime = 15.5
                f.hub.updateBMSTelemetry(
                    oldA,
                    connected: true,
                    at: m.deliveryWall,
                    monotonicUptime: 15.5,
                    captureWallTimestamp: wall + 15.5,
                    deviceId: uuidA
                )
                XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid), "\(path.label)/\(m.name): delayed pre-disconnect frame must NOT bind")

                let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 20.0, reason: "manual")!
                XCTAssertEqual(pkt.sessionId, sid)
                XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store), "\(path.label)/\(m.name): must refuse bind")
                XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
                assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid))
            }
        }

        // 2. Two-step verification: after refusing delayed old frame at W+15.60, genuine reconnect confirmed by
        //    live scheduler tick binds 1000 Wh cleanly and reloads from Sidecar.
        for path in [RevocationPath.deliveryWallOnlyDisconnect, .missingUUID, .invalidUUID, .explicitCaptureWallDisconnect] {
            let (f, sid) = setupSessionAndRevoke(path, revokeWall: wall + 15.4)
            defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

            var oldA = BMSTelemetry(); oldA.temperaturesC = [26.0]; oldA.lastUpdatedUptime = 15.5
            f.hub.updateBMSTelemetry(oldA, connected: true, at: wall + 15.60, monotonicUptime: 15.5, captureWallTimestamp: wall + 15.5, deviceId: uuidA)
            XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid), "\(path.label): old frame must remain refused")

            // Authoritative live scheduler tick at t=16.5s confirms real reconnection
            XCTAssertTrue(feedSchedulerTick(
                scheduler: f.scheduler,
                hub: f.hub,
                uptime: 16.5,
                wallTs: wall + 15.9,
                speedKmh: 36.0,
                bmsConnected: true,
                bmsUUID: uuidA,
                stableUUID: vehUUID
            ).didIngest)
            XCTAssertEqual(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid)?.nominalWh ?? -1, 1000.0, accuracy: 1e-6, "\(path.label): authoritative scheduler tick must bind 1000 Wh")

            let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 20.0, reason: "manual")!
            XCTAssertEqual(pkt.sessionId, sid)
            XCTAssertTrue(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
            XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
            assertBoundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid), uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
        }

        // 3. Cross-session isolation preserved: prior-session explicit capture-wall disconnect (W-44) cannot disconnect session 2.
        do {
            let f = makeLiveSchedulerFixture()
            defer { f.defaults.removePersistentDomain(forName: f.suiteName) }
            for s in 1...14 {
                XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: wall + Double(s), speedKmh: 36.0, bmsConnected: false, bmsUUID: nil, stableUUID: vehUUID).didIngest)
            }
            let sid = f.hub.currentSessionId!
            XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: true))
            var liveA = BMSTelemetry(); liveA.temperaturesC = [30.0]; liveA.lastUpdatedUptime = 15.0
            f.hub.updateBMSTelemetry(liveA, connected: true, at: wall + 15.0, monotonicUptime: 15.0, deviceId: uuidA)
            // Prior-session stale explicit capture-wall disconnect (W-44 < sessionStartWall W+1)
            f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 16.0, monotonicUptime: nil, captureWallTimestamp: wall - 44.0, deviceId: nil)
            XCTAssertTrue(f.hub.currentBMSState(atMonotonicUptime: 16.1).connected, "Prior-session explicit capture-wall disconnect must be ignored")
            let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 18.0, reason: "manual")!
            XCTAssertEqual(pkt.sessionId, sid)
            XCTAssertTrue(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
            assertBoundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid), uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
        }
    }

    /// Rev 7 P1 (qareport.md:949): Capture-time connectionGeneration interleaving.
    /// Verifies that capture-time connectionGeneration cleanly orders events across wall-clock catch-up:
    /// old gen (1), equal gen (2), and nil gen are refused after gen-2 revocation; strictly newer gen (3)
    /// recovers and binds 1000 Wh without needing a scheduler tick; stale gen-1 Battery B still triggers
    /// permanent multi-BMS conflict priority and preserves 62°C maxCellTempC.
    func testRev7P1_ConnectionGenerationInterleaving_OldGenRefusedNewGenBindsAndConflictPreserved() {
        let uuidA = "11111111-1111-1111-1111-111111111111"
        let uuidB = "22222222-2222-2222-2222-222222222222"
        let vehUUID = "33333333-3333-3333-3333-333333333333"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)
        let wall = 1_764_370_000.0

        enum WallOnlyRevocation: CaseIterable {
            case deliveryWallOnlyDisconnect
            case missingUUID
            case invalidUUID
            case explicitCaptureWallDisconnect
        }

        func setupGen2Revoked(_ path: WallOnlyRevocation) -> (
            f: (hub: CustomRideSessionHub, scheduler: LiveTelemetryScheduler, store: RideTripSidecarStore, suiteName: String, defaults: UserDefaults),
            sid: String
        ) {
            let f = makeLiveSchedulerFixture()
            for s in 1...14 {
                XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: wall + Double(s), speedKmh: 36.0, bmsConnected: false, bmsUUID: nil, stableUUID: vehUUID).didIngest)
            }
            let sid = f.hub.currentSessionId!

            // t=15s: unconfigured Battery A online in connectionGeneration=1
            var t15A = BMSTelemetry(); t15A.temperaturesC = [25.0]; t15A.lastUpdatedUptime = 15.0
            f.hub.updateBMSTelemetry(t15A, connected: true, at: wall + 15.0, monotonicUptime: 15.0, captureWallTimestamp: wall + 15.0, connectionGeneration: 1, deviceId: uuidA)
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 15.0, wallTs: wall + 15.0, speedKmh: 36.0, bmsConnected: true, bmsUUID: uuidA, stableUUID: vehUUID).didIngest)

            // t=16s: -0.6s wall rollback (W+15.4) + wall-only revocation at connectionGeneration=2
            switch path {
            case .deliveryWallOnlyDisconnect:
                f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 15.4, monotonicUptime: nil, captureWallTimestamp: nil, connectionGeneration: 2, deviceId: nil)
            case .missingUUID:
                var tel = BMSTelemetry(); tel.temperaturesC = [25.0]
                f.hub.updateBMSTelemetry(tel, connected: true, at: wall + 15.4, monotonicUptime: nil, captureWallTimestamp: nil, connectionGeneration: 2, deviceId: nil)
            case .invalidUUID:
                var tel = BMSTelemetry(); tel.temperaturesC = [25.0]
                f.hub.updateBMSTelemetry(tel, connected: true, at: wall + 15.4, monotonicUptime: nil, captureWallTimestamp: nil, connectionGeneration: 2, deviceId: "bad")
            case .explicitCaptureWallDisconnect:
                f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 15.4, monotonicUptime: nil, captureWallTimestamp: wall + 15.4, connectionGeneration: 2, deviceId: nil)
            }

            XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))
            XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid))
            return (f, sid)
        }

        // 1. Across all 4 wall-only revocation paths: gen 1, gen 2, and nil gen are refused after wall catch-up (W+15.60);
        //    gen 3 recovers and binds 1000 Wh without requiring a scheduler tick.
        for path in WallOnlyRevocation.allCases {
            let cases: [(gen: UInt64?, mono: TimeInterval, captureWall: TimeInterval, expectBind: Bool, tag: String)] = [
                (1, 15.5, wall + 15.5, false, "oldGen1-caughtUp"),
                (2, 16.0, wall + 15.5, false, "equalGen2-caughtUp"),
                (nil, 16.1, wall + 15.5, false, "nilGen-caughtUp"),
                (3, 16.1, wall + 15.5, true, "newGen3-binds")
            ]
            for c in cases {
                let (f, sid) = setupGen2Revoked(path)
                defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

                var evA = BMSTelemetry(); evA.temperaturesC = [26.0]; evA.lastUpdatedUptime = c.mono
                f.hub.updateBMSTelemetry(evA, connected: true, at: wall + 15.60, monotonicUptime: c.mono, captureWallTimestamp: c.captureWall, connectionGeneration: c.gen, deviceId: uuidA)
                if c.expectBind {
                    XCTAssertEqual(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid)?.nominalWh ?? -1, 1000.0, accuracy: 1e-6, "\(path)/\(c.tag)")
                } else {
                    XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid), "\(path)/\(c.tag)")
                }

                let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 20.0, reason: "manual")!
                XCTAssertEqual(pkt.sessionId, sid)
                XCTAssertEqual(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store), c.expectBind, "\(path)/\(c.tag)")
                XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
                let reloaded = RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid)
                if c.expectBind {
                    assertBoundMetadata(reloaded, uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
                } else {
                    assertUnboundMetadata(reloaded)
                }
            }
        }

        // 2. Multi-BMS conflict priority + out-of-order telemetry isolation + frozen/consume idempotency:
        //    Stale gen-1 Battery B (62°C) arrives after gen-2 revocation: it must NOT resurrect live BMS cache
        //    or pollute telemetry extremes, yet MUST still trigger permanent multi-BMS conflict so subsequent
        //    gen-3 Battery A AND live scheduler confirmation remain blocked from binding 1000 Wh.
        do {
            let (f, sid) = setupGen2Revoked(.deliveryWallOnlyDisconnect)
            defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

            var lateB = BMSTelemetry(); lateB.temperaturesC = [62.0]; lateB.lastUpdatedUptime = 15.5
            f.hub.updateBMSTelemetry(lateB, connected: true, at: wall + 15.60, monotonicUptime: 15.5, captureWallTimestamp: wall + 15.5, connectionGeneration: 1, deviceId: uuidB)
            XCTAssertFalse(f.hub.currentBMSState(atMonotonicUptime: 16.05).connected, "Stale gen-1 Battery B must not resurrect live BMS cache")

            var freshA = BMSTelemetry(); freshA.temperaturesC = [27.0]; freshA.lastUpdatedUptime = 16.5
            f.hub.updateBMSTelemetry(freshA, connected: true, at: wall + 15.9, monotonicUptime: 16.5, captureWallTimestamp: wall + 15.9, connectionGeneration: 3, deviceId: uuidA)
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 16.6, wallTs: wall + 16.0, speedKmh: 36.0, bmsConnected: true, bmsUUID: uuidA, stableUUID: vehUUID).didIngest)

            let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 20.0, reason: "manual")!
            XCTAssertEqual(pkt.sessionId, sid)
            XCTAssertEqual(pkt.summary.maxCellTempC ?? -1, 27.0, accuracy: 1e-6)
            XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
            XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
            assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid))
        }
    }

    /// Rev 7 P1 (qareport.md:975, P1 #1): Same-generation rollback revocation must NOT be discarded via wall-clock comparison.
    /// A online (mono=15, captureWall=W+15, gen=1) -> wall rollback to W+6 with same-gen (gen=1, mono=nil) revocation
    /// across all 4 paths -> offline save 1000 Wh -> delayed gen=1 frame (mono=15.5, W+15.5, at W+16.6) MUST refuse bind.
    /// Also verifies strictly older gen=0 revocation IS ignored, and genuine reconnect (gen=2 or scheduler) binds 1000 Wh.
    func testRev7P1_SameGenerationRollbackRevocation_TakesEffectAcrossAllFourPaths() {
        let uuidA = "11111111-1111-1111-1111-111111111111"
        let vehUUID = "33333333-3333-3333-3333-333333333333"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)
        let wall = 1_764_380_000.0

        enum WallOnlyRevocation: CaseIterable {
            case deliveryWallOnlyDisconnect
            case missingUUID
            case invalidUUID
            case explicitCaptureWallDisconnect
        }

        func setupOnlineGen1() -> (
            f: (hub: CustomRideSessionHub, scheduler: LiveTelemetryScheduler, store: RideTripSidecarStore, suiteName: String, defaults: UserDefaults),
            sid: String
        ) {
            let f = makeLiveSchedulerFixture()
            for s in 1...14 {
                XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: wall + Double(s), speedKmh: 36.0, bmsConnected: false, bmsUUID: nil, stableUUID: vehUUID).didIngest)
            }
            let sid = f.hub.currentSessionId!
            var t15A = BMSTelemetry(); t15A.temperaturesC = [25.0]; t15A.lastUpdatedUptime = 15.0
            f.hub.updateBMSTelemetry(t15A, connected: true, at: wall + 15.0, monotonicUptime: 15.0, captureWallTimestamp: wall + 15.0, connectionGeneration: 1, deviceId: uuidA)
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 15.0, wallTs: wall + 15.0, speedKmh: 36.0, bmsConnected: true, bmsUUID: uuidA, stableUUID: vehUUID).didIngest)
            return (f, sid)
        }

        func sendRollbackRevocation(_ path: WallOnlyRevocation, hub: CustomRideSessionHub, gen: UInt64?) {
            switch path {
            case .deliveryWallOnlyDisconnect:
                hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 6.0, monotonicUptime: nil, captureWallTimestamp: nil, connectionGeneration: gen, deviceId: nil)
            case .missingUUID:
                var tel = BMSTelemetry(); tel.temperaturesC = [25.0]
                hub.updateBMSTelemetry(tel, connected: true, at: wall + 6.0, monotonicUptime: nil, captureWallTimestamp: nil, connectionGeneration: gen, deviceId: nil)
            case .invalidUUID:
                var tel = BMSTelemetry(); tel.temperaturesC = [25.0]
                hub.updateBMSTelemetry(tel, connected: true, at: wall + 6.0, monotonicUptime: nil, captureWallTimestamp: nil, connectionGeneration: gen, deviceId: "bad")
            case .explicitCaptureWallDisconnect:
                hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 6.0, monotonicUptime: nil, captureWallTimestamp: wall + 6.0, connectionGeneration: gen, deviceId: nil)
            }
        }

        // 1. All 4 paths: same-gen (gen=1, mono=nil) rollback revocation at W+6 MUST take effect and refuse delayed gen=1 frame.
        for path in WallOnlyRevocation.allCases {
            let (f, sid) = setupOnlineGen1()
            defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

            sendRollbackRevocation(path, hub: f.hub, gen: 1)
            XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))
            XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid), "\(path): offline save must not backfill")

            var oldGen1 = BMSTelemetry(); oldGen1.temperaturesC = [26.0]; oldGen1.lastUpdatedUptime = 15.5
            f.hub.updateBMSTelemetry(oldGen1, connected: true, at: wall + 16.6, monotonicUptime: 15.5, captureWallTimestamp: wall + 15.5, connectionGeneration: 1, deviceId: uuidA)
            XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid), "\(path): delayed gen=1 frame must be refused")

            let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 20.0, reason: "manual")!
            XCTAssertEqual(pkt.sessionId, sid)
            XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store), "\(path): must refuse bind")
            XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
            assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid))
        }

        // 2. Two-step control: after gen=1 rollback revocation refuses old gen=1 frame, genuine gen=2 reconnect binds 1000 Wh.
        for path in WallOnlyRevocation.allCases {
            let (f, sid) = setupOnlineGen1()
            defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

            sendRollbackRevocation(path, hub: f.hub, gen: 1)
            XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))

            var oldGen1 = BMSTelemetry(); oldGen1.temperaturesC = [26.0]; oldGen1.lastUpdatedUptime = 15.5
            f.hub.updateBMSTelemetry(oldGen1, connected: true, at: wall + 16.6, monotonicUptime: 15.5, captureWallTimestamp: wall + 15.5, connectionGeneration: 1, deviceId: uuidA)
            XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid))

            var freshGen2 = BMSTelemetry(); freshGen2.temperaturesC = [27.0]
            f.hub.updateBMSTelemetry(freshGen2, connected: true, at: wall + 16.7, monotonicUptime: nil, captureWallTimestamp: wall + 16.7, connectionGeneration: 2, deviceId: uuidA)
            XCTAssertEqual(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid)?.nominalWh ?? -1, 1000.0, accuracy: 1e-6, "\(path): gen=2 reconnect must bind")

            let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 20.0, reason: "manual")!
            XCTAssertEqual(pkt.sessionId, sid)
            XCTAssertTrue(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
            XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
            assertBoundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid), uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
        }

        // 3. Strictly older gen=0 disconnect after gen=1 online MUST still be rejected as stale (live BMS stays connected).
        do {
            let (f, sid) = setupOnlineGen1()
            defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

            sendRollbackRevocation(.deliveryWallOnlyDisconnect, hub: f.hub, gen: 0)
            XCTAssertTrue(f.hub.currentBMSState(atMonotonicUptime: 15.2).connected, "Strictly older gen=0 disconnect must be ignored")
            XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: true))
            let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 20.0, reason: "manual")!
            XCTAssertEqual(pkt.sessionId, sid)
            XCTAssertTrue(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
            assertBoundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid), uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
        }
    }

    /// Rev 7 P1 (qareport.md:975, P1 #2): Earlier revocation's connectionGeneration MUST NOT prove recovery past a later
    /// generationless wall-only revocation. First revocation at W+15.4 (gen=2) across all 4 paths -> second disconnect
    /// at W+16.4 (gen=nil, mono=nil) -> offline save 1000 Wh -> delayed gen=3 frame (mono=16.1, W+15.5, at W+16.6) MUST
    /// refuse bind until an authoritative live scheduler sample confirms reconnection.
    func testRev7P1_SequentialRevocation_OldGenerationCannotBypassNewerGenerationlessRevocation() {
        let uuidA = "11111111-1111-1111-1111-111111111111"
        let vehUUID = "33333333-3333-3333-3333-333333333333"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)
        let wall = 1_764_390_000.0

        enum FirstRevocationPath: CaseIterable {
            case deliveryWallOnlyDisconnect
            case missingUUID
            case invalidUUID
            case explicitCaptureWallDisconnect
        }

        func setupSequentialRevocation(_ firstPath: FirstRevocationPath) -> (
            f: (hub: CustomRideSessionHub, scheduler: LiveTelemetryScheduler, store: RideTripSidecarStore, suiteName: String, defaults: UserDefaults),
            sid: String
        ) {
            let f = makeLiveSchedulerFixture()
            for s in 1...14 {
                XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: wall + Double(s), speedKmh: 36.0, bmsConnected: false, bmsUUID: nil, stableUUID: vehUUID).didIngest)
            }
            let sid = f.hub.currentSessionId!
            var t15A = BMSTelemetry(); t15A.temperaturesC = [25.0]; t15A.lastUpdatedUptime = 15.0
            f.hub.updateBMSTelemetry(t15A, connected: true, at: wall + 15.0, monotonicUptime: 15.0, captureWallTimestamp: wall + 15.0, connectionGeneration: 1, deviceId: uuidA)
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 15.0, wallTs: wall + 15.0, speedKmh: 36.0, bmsConnected: true, bmsUUID: uuidA, stableUUID: vehUUID).didIngest)

            // First revocation at W+15.4 with gen=2, mono=nil
            switch firstPath {
            case .deliveryWallOnlyDisconnect:
                f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 15.4, monotonicUptime: nil, captureWallTimestamp: nil, connectionGeneration: 2, deviceId: nil)
            case .missingUUID:
                var tel = BMSTelemetry(); tel.temperaturesC = [25.0]
                f.hub.updateBMSTelemetry(tel, connected: true, at: wall + 15.4, monotonicUptime: nil, captureWallTimestamp: nil, connectionGeneration: 2, deviceId: nil)
            case .invalidUUID:
                var tel = BMSTelemetry(); tel.temperaturesC = [25.0]
                f.hub.updateBMSTelemetry(tel, connected: true, at: wall + 15.4, monotonicUptime: nil, captureWallTimestamp: nil, connectionGeneration: 2, deviceId: "bad")
            case .explicitCaptureWallDisconnect:
                f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 15.4, monotonicUptime: nil, captureWallTimestamp: wall + 15.4, connectionGeneration: 2, deviceId: nil)
            }

            // Second disconnect at W+16.4 carrying neither connectionGeneration nor monotonicUptime
            f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 16.4, monotonicUptime: nil, captureWallTimestamp: nil, connectionGeneration: nil, deviceId: nil)

            XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))
            XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid))
            return (f, sid)
        }

        // 1. All 4 first-revocation paths: delayed gen=3 frame (mono=16.1, W+15.5, at W+16.6) MUST NOT bypass second revocation.
        for path in FirstRevocationPath.allCases {
            let (f, sid) = setupSequentialRevocation(path)
            defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

            var delayedGen3 = BMSTelemetry(); delayedGen3.temperaturesC = [26.0]; delayedGen3.lastUpdatedUptime = 16.1
            f.hub.updateBMSTelemetry(delayedGen3, connected: true, at: wall + 16.6, monotonicUptime: 16.1, captureWallTimestamp: wall + 15.5, connectionGeneration: 3, deviceId: uuidA)
            XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid), "\(path): gen=3 must not bypass later generationless revocation")

            let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 20.0, reason: "manual")!
            XCTAssertEqual(pkt.sessionId, sid)
            XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store), "\(path): must refuse bind")
            XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
            assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid))
        }

        // 2. Two-step recovery: after gen=3 is refused, live scheduler confirmation binds 1000 Wh cleanly.
        for path in FirstRevocationPath.allCases {
            let (f, sid) = setupSequentialRevocation(path)
            defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

            var delayedGen3 = BMSTelemetry(); delayedGen3.temperaturesC = [26.0]; delayedGen3.lastUpdatedUptime = 16.1
            f.hub.updateBMSTelemetry(delayedGen3, connected: true, at: wall + 16.6, monotonicUptime: 16.1, captureWallTimestamp: wall + 15.5, connectionGeneration: 3, deviceId: uuidA)
            XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid))

            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 16.7, wallTs: wall + 16.7, speedKmh: 36.0, bmsConnected: true, bmsUUID: uuidA, stableUUID: vehUUID).didIngest)
            XCTAssertEqual(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid)?.nominalWh ?? -1, 1000.0, accuracy: 1e-6, "\(path): live scheduler must confirm reconnect")

            let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 20.0, reason: "manual")!
            XCTAssertEqual(pkt.sessionId, sid)
            XCTAssertTrue(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
            XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
            assertBoundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid), uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
        }
    }

    /// Rev 7 P2 (qareport.md:975, P2): Pure strictly-newer connectionGeneration (without monotonicUptime)
    /// MUST recover past a wall-only generationed revocation (even when historical online monotonic uptime exists),
    /// while NEVER bypassing an active monotonic revocation or a replayed older monotonic timestamp.
    func testRev7P1_PureNewGenerationRecovery_BindsAfterWallOnlyRevocationButNeverBypassesMonotonicRevocation() {
        let uuidA = "11111111-1111-1111-1111-111111111111"
        let vehUUID = "33333333-3333-3333-3333-333333333333"
        let profA = CustomBatteryPackProfile(nominalVoltageV: 50.0, capacityAh: 20.0, isUserConfirmed: true)
        let wall = 1_764_400_000.0

        enum WallOnlyRevocation: CaseIterable {
            case deliveryWallOnlyDisconnect
            case missingUUID
            case invalidUUID
            case explicitCaptureWallDisconnect
        }

        func setupGen2Revoked(_ path: WallOnlyRevocation, mono: TimeInterval? = nil) -> (
            f: (hub: CustomRideSessionHub, scheduler: LiveTelemetryScheduler, store: RideTripSidecarStore, suiteName: String, defaults: UserDefaults),
            sid: String
        ) {
            let f = makeLiveSchedulerFixture()
            for s in 1...14 {
                XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: Double(s), wallTs: wall + Double(s), speedKmh: 36.0, bmsConnected: false, bmsUUID: nil, stableUUID: vehUUID).didIngest)
            }
            let sid = f.hub.currentSessionId!
            var t15A = BMSTelemetry(); t15A.temperaturesC = [25.0]; t15A.lastUpdatedUptime = 15.0
            f.hub.updateBMSTelemetry(t15A, connected: true, at: wall + 15.0, monotonicUptime: 15.0, captureWallTimestamp: wall + 15.0, connectionGeneration: 1, deviceId: uuidA)
            XCTAssertTrue(feedSchedulerTick(scheduler: f.scheduler, hub: f.hub, uptime: 15.0, wallTs: wall + 15.0, speedKmh: 36.0, bmsConnected: true, bmsUUID: uuidA, stableUUID: vehUUID).didIngest)

            switch path {
            case .deliveryWallOnlyDisconnect:
                f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 15.4, monotonicUptime: mono, captureWallTimestamp: nil, connectionGeneration: 2, deviceId: nil)
            case .missingUUID:
                var tel = BMSTelemetry(); tel.temperaturesC = [25.0]; tel.lastUpdatedUptime = mono
                f.hub.updateBMSTelemetry(tel, connected: true, at: wall + 15.4, monotonicUptime: mono, captureWallTimestamp: nil, connectionGeneration: 2, deviceId: nil)
            case .invalidUUID:
                var tel = BMSTelemetry(); tel.temperaturesC = [25.0]; tel.lastUpdatedUptime = mono
                f.hub.updateBMSTelemetry(tel, connected: true, at: wall + 15.4, monotonicUptime: mono, captureWallTimestamp: nil, connectionGeneration: 2, deviceId: "bad")
            case .explicitCaptureWallDisconnect:
                f.hub.updateBMSTelemetry(BMSTelemetry(), connected: false, at: wall + 15.4, monotonicUptime: mono, captureWallTimestamp: wall + 15.4, connectionGeneration: 2, deviceId: nil)
            }

            XCTAssertTrue(f.hub.setUserConfirmedBatteryProfile(profA, forDeviceUUID: uuidA, allowActiveSessionBackfill: false))
            XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid))
            return (f, sid)
        }

        // 1. All 4 wall-only gen=2 revocation paths: pure gen=3 (mono=nil, captureWall=W+15.5) recovers and binds 1000 Wh.
        for path in WallOnlyRevocation.allCases {
            let (f, sid) = setupGen2Revoked(path, mono: nil)
            defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

            var pureGen3 = BMSTelemetry(); pureGen3.temperaturesC = [26.0]
            f.hub.updateBMSTelemetry(pureGen3, connected: true, at: wall + 15.6, monotonicUptime: nil, captureWallTimestamp: wall + 15.5, connectionGeneration: 3, deviceId: uuidA)
            XCTAssertEqual(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid)?.nominalWh ?? -1, 1000.0, accuracy: 1e-6, "\(path): pure gen=3 must bind 1000 Wh")

            let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 20.0, reason: "manual")!
            XCTAssertEqual(pkt.sessionId, sid)
            XCTAssertTrue(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
            XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
            assertBoundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid), uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
        }

        // 2. Active monotonic revocation guard: when revocation carries mono=16.0 + gen=2,
        //    pure gen=3 (mono=nil) MUST BE REFUSED, whereas gen=3 + mono=16.1 binds 1000 Wh.
        do {
            let (f, sid) = setupGen2Revoked(.deliveryWallOnlyDisconnect, mono: 16.0)
            defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

            var pureGen3 = BMSTelemetry(); pureGen3.temperaturesC = [26.0]
            f.hub.updateBMSTelemetry(pureGen3, connected: true, at: wall + 15.6, monotonicUptime: nil, captureWallTimestamp: wall + 15.5, connectionGeneration: 3, deviceId: uuidA)
            XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid), "Pure gen=3 must not bypass active monotonic revocation")

            var dualGen3 = BMSTelemetry(); dualGen3.temperaturesC = [27.0]; dualGen3.lastUpdatedUptime = 16.1
            f.hub.updateBMSTelemetry(dualGen3, connected: true, at: wall + 16.2, monotonicUptime: 16.1, captureWallTimestamp: wall + 16.1, connectionGeneration: 3, deviceId: uuidA)
            XCTAssertEqual(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid)?.nominalWh ?? -1, 1000.0, accuracy: 1e-6)

            let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 20.0, reason: "manual")!
            XCTAssertEqual(pkt.sessionId, sid)
            XCTAssertTrue(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
            assertBoundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid), uuid: uuidA, voltageV: 50.0, capacityAh: 20.0, nominalWh: 1000.0)
        }

        // 3. Replay monotonic guard: gen=3 carrying stale mono=15.0 (<= historical lastEligibilityEventUptime) MUST BE REFUSED.
        do {
            let (f, sid) = setupGen2Revoked(.deliveryWallOnlyDisconnect, mono: nil)
            defer { f.defaults.removePersistentDomain(forName: f.suiteName) }

            var staleMonoGen3 = BMSTelemetry(); staleMonoGen3.temperaturesC = [26.0]; staleMonoGen3.lastUpdatedUptime = 15.0
            f.hub.updateBMSTelemetry(staleMonoGen3, connected: true, at: wall + 15.6, monotonicUptime: 15.0, captureWallTimestamp: wall + 15.5, connectionGeneration: 3, deviceId: uuidA)
            XCTAssertNil(f.hub.batterySnapshotCoordinator.pendingSnapshot(forSessionId: sid), "gen=3 with stale mono=15.0 must be refused")

            let pkt = f.hub.freezeAndDetachActiveSessionForArchive(at: wall + 20.0, reason: "manual")!
            XCTAssertEqual(pkt.sessionId, sid)
            XCTAssertFalse(f.hub.batterySnapshotCoordinator.consumeAndBindIfEligible(sessionId: sid, into: f.store))
            assertUnboundMetadata(RideTripSidecarStore(userDefaults: f.defaults).metadata(for: sid))
        }
    }
}

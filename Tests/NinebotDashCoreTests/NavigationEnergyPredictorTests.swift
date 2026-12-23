// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

import Foundation
import XCTest
@testable import NinebotDashCore

final class NavigationEnergyPredictorTests: XCTestCase {

    private struct VectorFile: Decodable {
        let schemaVersion: Int
        let feature: String
        let tolerance: Double
        let scenarios: [Scenario]
    }

    private struct ExpectedOutput: Decodable {
        let isAvailable: Bool
        let isArrived: Bool
        let unavailableReason: String?
        let confidence: String?
        let batterySource: String?
        let liveBlendWeight: Double
        let routeAdjustmentFactor: Double
        let effectiveWhPerKm: Double?
        let estimatedConsumptionWh: Double?
        let arrivalSocPercent: Double?
        let canReachDestination: Bool
        let roundTripDistanceKm: Double
        let roundTripArrivalSocPercent: Double?
        let canCompleteRoundTrip: Bool
    }

    private struct Scenario: Decodable {
        let name: String
        let battery: LiveBatteryEnergyInput
        let liveEnergy: LiveEnergyConsumptionInput
        let baseline: HistoricalEnergyBaseline
        let target: NavigationRouteEnergyTarget
        let expected: ExpectedOutput
    }

    private func loadVectors() throws -> VectorFile {
        let testFileURL = URL(fileURLWithPath: #filePath)
        let repoRoot = testFileURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let url = repoRoot
            .appendingPathComponent("Custom")
            .appendingPathComponent("test_vectors")
            .appendingPathComponent("navigation_energy_prediction_vectors.json")
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(VectorFile.self, from: data)
    }

    func testGoldenVectors() throws {
        let vf = try loadVectors()
        let tol = vf.tolerance
        XCTAssertEqual(vf.scenarios.count, 4)

        for sc in vf.scenarios {
            let actual = NavigationEnergyPredictor.predict(
                battery: sc.battery,
                liveEnergy: sc.liveEnergy,
                baseline: sc.baseline,
                target: sc.target
            )
            let exp = sc.expected
            XCTAssertEqual(actual.isAvailable, exp.isAvailable, sc.name)
            XCTAssertEqual(actual.isArrived, exp.isArrived, sc.name)
            XCTAssertEqual(actual.unavailableReason?.rawValue, exp.unavailableReason, sc.name)
            XCTAssertEqual(actual.confidence?.rawValue, exp.confidence, sc.name)
            XCTAssertEqual(actual.batterySource?.rawValue, exp.batterySource, sc.name)
            XCTAssertEqual(actual.liveBlendWeight, exp.liveBlendWeight, accuracy: tol, sc.name)
            XCTAssertEqual(actual.routeAdjustmentFactor, exp.routeAdjustmentFactor, accuracy: tol, sc.name)
            XCTAssertEqual(actual.canReachDestination, exp.canReachDestination, sc.name)
            XCTAssertEqual(actual.roundTripDistanceKm, exp.roundTripDistanceKm, accuracy: tol, sc.name)
            XCTAssertEqual(actual.canCompleteRoundTrip, exp.canCompleteRoundTrip, sc.name)

            if let eWh = exp.effectiveWhPerKm {
                XCTAssertNotNil(actual.effectiveWhPerKm, sc.name)
                XCTAssertEqual(actual.effectiveWhPerKm ?? -1, eWh, accuracy: tol, sc.name)
            } else {
                XCTAssertNil(actual.effectiveWhPerKm, sc.name)
            }

            if let eCons = exp.estimatedConsumptionWh {
                XCTAssertNotNil(actual.estimatedConsumptionWh, sc.name)
                XCTAssertEqual(actual.estimatedConsumptionWh ?? -1, eCons, accuracy: tol, sc.name)
            } else {
                XCTAssertNil(actual.estimatedConsumptionWh, sc.name)
            }

            if let eArr = exp.arrivalSocPercent {
                XCTAssertNotNil(actual.arrivalSocPercent, sc.name)
                XCTAssertEqual(actual.arrivalSocPercent ?? -999, eArr, accuracy: tol, sc.name)
            } else {
                XCTAssertNil(actual.arrivalSocPercent, sc.name)
            }

            if let eRt = exp.roundTripArrivalSocPercent {
                XCTAssertNotNil(actual.roundTripArrivalSocPercent, sc.name)
                XCTAssertEqual(actual.roundTripArrivalSocPercent ?? -999, eRt, accuracy: tol, sc.name)
            } else {
                XCTAssertNil(actual.roundTripArrivalSocPercent, sc.name)
            }
        }
    }

    func testHistoricalBaselineBatteryIsolationAndCrossFallback() {
        let now: TimeInterval = 1_800_000_000
        let uuidA = "11111111-2222-3333-4444-555555555555"
        let uuidB = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"

        func makeTrip(id: String, distKm: Double, netWh: Double, offsetDays: Double) -> RecordedTrip {
            let start = now - offsetDays * 86400
            let summary = CustomTripArchiveSummary(
                id: id, startedAt: start, endedAt: start + 1200,
                distanceKm: distKm, durationSec: 1200,
                maxSpeedKmh: 45, avgSpeedKmh: 30,
                peakPowerWatts: 2000, peakRegenWatts: 300,
                consumedWh: netWh + 20, regenWh: 20,
                avgWhPerKm: netWh / distKm,
                maxCellDeltaMv: 20, maxCellTempC: 30, maxMosTempC: 38,
                archiveReason: "manual"
            )
            return RecordedTrip(summary: summary, trackPoints: [])
        }

        let trips = [
            makeTrip(id: "a1", distKm: 10.0, netWh: 300.0, offsetDays: 2),
            makeTrip(id: "a2", distKm: 10.0, netWh: 340.0, offsetDays: 5),
            makeTrip(id: "b1", distKm: 10.0, netWh: 500.0, offsetDays: 1),
            makeTrip(id: "old", distKm: 20.0, netWh: 2000.0, offsetDays: 120) // > 90 days ignored
        ]
        let meta: [String: RideTripSidecarMetadata] = [
            "a1": RideTripSidecarMetadata(batteryDeviceUUID: uuidA, batterySnapshotLabel: "72V 50Ah"),
            "a2": RideTripSidecarMetadata(batteryDeviceUUID: uuidA, batterySnapshotLabel: "72V 50Ah"),
            "b1": RideTripSidecarMetadata(batteryDeviceUUID: uuidB, batterySnapshotLabel: "60V 30Ah")
        ]

        let baselineA = NavigationEnergyPredictor.buildHistoricalBaseline(
            trips: trips, metadataByTripId: meta, activeDeviceUUID: uuidA, referenceTimestamp: now
        )
        XCTAssertEqual(baselineA.scope, .exactUUID)
        XCTAssertTrue(baselineA.isReliable)
        XCTAssertEqual(baselineA.weightedWhPerKm ?? -1, 32.0, accuracy: 1e-4)
        XCTAssertEqual(baselineA.sampleTripCount, 2)

        // Unknown battery falls back to all recent trips when allowed, with explicit fallback scope
        let unknownUUID = "99999999-8888-7777-6666-555555555555"
        let fallback = NavigationEnergyPredictor.buildHistoricalBaseline(
            trips: trips, metadataByTripId: meta, activeDeviceUUID: unknownUUID, referenceTimestamp: now,
            allowCrossBatteryFallback: true
        )
        XCTAssertEqual(fallback.scope, .allTripsFallback)
        XCTAssertFalse(fallback.isReliable)
        XCTAssertEqual(fallback.sampleTripCount, 3)

        // When cross-battery fallback is disabled, returns empty baseline
        let strict = NavigationEnergyPredictor.buildHistoricalBaseline(
            trips: trips, metadataByTripId: meta, activeDeviceUUID: unknownUUID, referenceTimestamp: now,
            allowCrossBatteryFallback: false
        )
        XCTAssertEqual(strict.scope, .none)
        XCTAssertNil(strict.weightedWhPerKm)
    }

    func testDownhillRegenSegmentDoesNotPredictOverCurrentSoc() {
        let bat = LiveBatteryEnergyInput(
            bmsConnected: true, bmsIsFresh: true, bmsSocPercent: 60,
            bmsRemainingAh: 30, bmsDesignAh: 50, bmsNominalVoltageV: 72
        )
        let live = LiveEnergyConsumptionInput(
            rollingWhPerKm: nil, rollingWindowKm: 1.5, sessionDistanceKm: 2.0,
            sessionConsumedWh: 10, sessionRegenWh: 40
        )
        let base = HistoricalEnergyBaseline(
            scope: .exactUUID, weightedWhPerKm: 30.0, p25WhPerKm: 27, p75WhPerKm: 33,
            sampleTripCount: 3, sampleDistanceKm: 20.0
        )
        let target = NavigationRouteEnergyTarget(
            isNavigating: true, remainingDistanceMeters: 10_000, routeTotalDistanceMeters: 12_000
        )
        let pred = NavigationEnergyPredictor.predict(battery: bat, liveEnergy: live, baseline: base, target: target)
        XCTAssertTrue(pred.isAvailable)
        XCTAssertEqual(pred.liveBlendWeight, 0.0, accuracy: 1e-6)
        XCTAssertLessThan(pred.arrivalSocPercent ?? 100, 60.0)
        XCTAssertTrue(pred.notices.contains(where: { $0.contains("下坡回充") }))
    }

    func testDemoAndArrivedAndSmootherRerouteReset() {
        let bat = LiveBatteryEnergyInput(
            bmsConnected: true, bmsIsFresh: true, bmsSocPercent: 70,
            bmsRemainingAh: 35, bmsDesignAh: 50, bmsNominalVoltageV: 72
        )
        let live = LiveEnergyConsumptionInput(rollingWhPerKm: 35, rollingWindowKm: 2.0)
        let base = HistoricalEnergyBaseline(
            scope: .exactUUID, weightedWhPerKm: 35, p25WhPerKm: 32, p75WhPerKm: 38,
            sampleTripCount: 4, sampleDistanceKm: 30
        )

        // Demo route strictly unavailable
        let demoPred = NavigationEnergyPredictor.predict(
            battery: bat, liveEnergy: live, baseline: base,
            target: NavigationRouteEnergyTarget(isNavigating: true, isDemoRoute: true, remainingDistanceMeters: 5000)
        )
        XCTAssertFalse(demoPred.isAvailable)
        XCTAssertEqual(demoPred.unavailableReason, .demoMode)

        // Arrived returns current SOC directly
        let arrivedPred = NavigationEnergyPredictor.predict(
            battery: bat, liveEnergy: live, baseline: base,
            target: NavigationRouteEnergyTarget(isNavigating: true, isArrived: true, remainingDistanceMeters: 10)
        )
        XCTAssertTrue(arrivedPred.isAvailable)
        XCTAssertTrue(arrivedPred.isArrived)
        XCTAssertEqual(arrivedPred.arrivalSocPercent ?? -1, 70.0, accuracy: 1e-4)

        // Smoother throttles within 2s/<100m and resets immediately on reroute
        var smoother = NavigationEnergyPredictionSmoother()
        let p1 = smoother.update(
            routeKey: "route-1", uptimeSec: 100.0, battery: bat, liveEnergy: live, baseline: base,
            target: NavigationRouteEnergyTarget(isNavigating: true, remainingDistanceMeters: 10_000, routeTotalDistanceMeters: 10_000)
        )
        let p2Throttled = smoother.update(
            routeKey: "route-1", uptimeSec: 100.5, battery: bat, liveEnergy: live, baseline: base,
            target: NavigationRouteEnergyTarget(isNavigating: true, remainingDistanceMeters: 9_960, routeTotalDistanceMeters: 10_000)
        )
        XCTAssertEqual(p1, p2Throttled)

        let p3Rerouted = smoother.update(
            routeKey: "route-1", uptimeSec: 100.8, battery: bat, liveEnergy: live, baseline: base,
            target: NavigationRouteEnergyTarget(isNavigating: true, isRerouting: true, remainingDistanceMeters: 15_000, routeTotalDistanceMeters: 15_000)
        )
        XCTAssertNotEqual(p3Rerouted.remainingDistanceKm, p1.remainingDistanceKm)
        XCTAssertEqual(p3Rerouted.remainingDistanceKm, 15.0, accuracy: 1e-4)
    }

    func testSessionHubReadOnlyBatteryEnergyInput() {
        let hub = CustomRideSessionHub()
        let uuid = "11111111-2222-3333-4444-555555555555"
        hub.setUserConfirmedBatteryProfile(
            CustomBatteryPackProfile(nominalVoltageV: 72, chemistry: nil, cellCount: 20, capacityAh: 50, isUserConfirmed: true),
            forDeviceUUID: uuid
        )
        hub.updateVehicleBLEBatteryState(connected: true, deviceId: uuid, rawSocPercent: 88, socUpdatedUptime: 95.0)

        let snapshot = TelemetrySnapshot(
            speedKmh: 0,
            telemetrySource: .vehicleBLE,
            vehicleBatteryPercent: 88,
            batteryNominalVoltage: 72,
            bleConnected: true,
            isSimulated: false
        )
        let input = hub.currentBatteryEnergyInput(snapshot: snapshot, atMonotonicUptime: 100.0)
        XCTAssertFalse(input.isDemoOrPreview)
        XCTAssertTrue(input.vehicleBleConnected)
        XCTAssertEqual(input.vehicleSocPercent, 88)
        XCTAssertEqual(input.vehicleConfirmedProfilePackWh ?? -1, 3600.0, accuracy: 1e-4)

        let demoInput = hub.currentBatteryEnergyInput(
            snapshot: TelemetrySnapshot(isSimulated: true),
            atMonotonicUptime: 100.0
        )
        XCTAssertTrue(demoInput.isDemoOrPreview)
    }

    func testNavigationEnergyOverlayCompactLabelAndToggle() {
        let bat = LiveBatteryEnergyInput(
            bmsConnected: true, bmsIsFresh: true, bmsSocPercent: 80,
            bmsRemainingAh: 40, bmsDesignAh: 50, bmsNominalVoltageV: 72
        )
        let live = LiveEnergyConsumptionInput(rollingWhPerKm: 35, rollingWindowKm: 2.0)
        let base = HistoricalEnergyBaseline(
            scope: .exactUUID, weightedWhPerKm: 35, p25WhPerKm: 32, p75WhPerKm: 38,
            sampleTripCount: 4, sampleDistanceKm: 30
        )
        let pred = NavigationEnergyPredictor.predict(
            battery: bat, liveEnergy: live, baseline: base,
            target: NavigationRouteEnergyTarget(isNavigating: true, remainingDistanceMeters: 20_000, routeTotalDistanceMeters: 25_000)
        )
        let (text, tone) = NavigationEnergyOverlayState.compactPillText(for: pred)
        XCTAssertTrue(text.contains("到"))
        XCTAssertTrue(text.contains("往返"))
        XCTAssertEqual(tone, .safe)

        let unavail = NavigationEnergyPredictor.predict(
            battery: LiveBatteryEnergyInput(), liveEnergy: live, baseline: base,
            target: NavigationRouteEnergyTarget(isNavigating: true, remainingDistanceMeters: 10_000)
        )
        let (uText, uTone) = NavigationEnergyOverlayState.compactPillText(for: unavail)
        XCTAssertTrue(uText.contains("--%"))
        XCTAssertEqual(uTone, .muted)
    }

    // MARK: - NAV-02 / NAV-03 / NAV-04 Regression Tests

    func testNAV02_StaleBMSDoesNotLeakIntoVehicleBLEChannel() {
        let hub = CustomRideSessionHub()
        let bmsUUID = "11111111-2222-3333-4444-555555555555"
        let vehUUID = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"

        hub.setUserConfirmedBatteryProfile(
            CustomBatteryPackProfile(nominalVoltageV: 72, chemistry: nil, cellCount: 20, capacityAh: 50, isUserConfirmed: true),
            forDeviceUUID: bmsUUID
        )
        hub.setUserConfirmedBatteryProfile(
            CustomBatteryPackProfile(nominalVoltageV: 60, chemistry: nil, cellCount: 16, capacityAh: 30, isUserConfirmed: true),
            forDeviceUUID: vehUUID
        )

        var bms = BMSTelemetry()
        bms.socPercent = 85
        bms.remainingCapacityAh = 42.5
        bms.designCapacityAh = 50.0
        bms.lastUpdatedUptime = 10.0
        hub.updateBMSTelemetry(bms, connected: true, at: 1000.0, monotonicUptime: 10.0, deviceId: bmsUUID)
        hub.updateVehicleBLEConnection(connected: true, deviceId: vehUUID)

        // At uptime = 100.0 (90s later), BMS is stale (> max age), while Vehicle BLE has NO SOC reading (nil).
        let snapNoVehicleSoc = TelemetrySnapshot(
            speedKmh: 0,
            telemetrySource: .vehicleBLE,
            vehicleBatteryPercent: nil,
            bleConnected: true,
            isSimulated: false
        )
        let input = hub.currentBatteryEnergyInput(snapshot: snapNoVehicleSoc, atMonotonicUptime: 100.0)
        XCTAssertFalse(input.bmsIsFresh)
        XCTAssertNil(input.bmsSocPercent)
        XCTAssertNil(input.vehicleSocPercent) // Stale BMS 85% must NEVER leak here
        XCTAssertNil(input.bmsConfirmedProfilePackWh) // Stale BMS profile must NOT be exposed
        XCTAssertEqual(input.vehicleConfirmedProfilePackWh ?? -1, 1800.0, accuracy: 1e-4)

        let base = HistoricalEnergyBaseline(scope: .exactUUID, weightedWhPerKm: 30, p25WhPerKm: 28, p75WhPerKm: 32, sampleTripCount: 3, sampleDistanceKm: 20)
        let pred = NavigationEnergyPredictor.predict(
            battery: input,
            liveEnergy: LiveEnergyConsumptionInput(),
            baseline: base,
            target: NavigationRouteEnergyTarget(isNavigating: true, remainingDistanceMeters: 5000, initialRouteTotalDistanceMeters: 5000)
        )
        XCTAssertFalse(pred.isAvailable)
        XCTAssertEqual(pred.unavailableReason, .noBatteryTelemetry)
    }

    func testNAV03_UnifiedPhoneAndOverlayCapacityConsistencyAcrossFiveConnectionModes() {
        let hub = CustomRideSessionHub()
        let bmsUUID = "11111111-2222-3333-4444-555555555555"
        let vehUUID = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
        let newBmsUUID = "99999999-8888-7777-6666-555555555555"

        hub.setUserConfirmedBatteryProfile(
            CustomBatteryPackProfile(nominalVoltageV: 72, chemistry: nil, cellCount: 20, capacityAh: 50, isUserConfirmed: true),
            forDeviceUUID: bmsUUID
        )
        hub.setUserConfirmedBatteryProfile(
            CustomBatteryPackProfile(nominalVoltageV: 60, chemistry: nil, cellCount: 16, capacityAh: 30, isUserConfirmed: true),
            forDeviceUUID: vehUUID
        )

        // 1. Vehicle BLE only -> uses vehUUID 1800 Wh (identical for phone & overlay without passing deviceId)
        hub.updateVehicleBLEBatteryState(connected: true, deviceId: vehUUID, rawSocPercent: 70, socUpdatedUptime: 48.0)
        let vehOnlySnap = TelemetrySnapshot(speedKmh: 0, telemetrySource: .vehicleBLE, vehicleBatteryPercent: 70, bleConnected: true, isSimulated: false)
        let vehOnlyInput = hub.currentBatteryEnergyInput(snapshot: vehOnlySnap, atMonotonicUptime: 50.0)
        XCTAssertEqual(vehOnlyInput.vehicleConfirmedProfilePackWh ?? -1, 1800.0, accuracy: 1e-4)
        XCTAssertNil(vehOnlyInput.bmsConfirmedProfilePackWh)

        // 2. Dual connected -> BMS uses bmsUUID (3600 Wh), Vehicle uses vehUUID (1800 Wh), never cross-inherited
        var bmsA = BMSTelemetry()
        bmsA.socPercent = 80
        bmsA.lastUpdatedUptime = 50.0
        hub.updateBMSTelemetry(bmsA, connected: true, at: 1050.0, monotonicUptime: 50.0, deviceId: bmsUUID)
        let dualInput = hub.currentBatteryEnergyInput(snapshot: vehOnlySnap, atMonotonicUptime: 51.0)
        XCTAssertEqual(dualInput.bmsConfirmedProfilePackWh ?? -1, 3600.0, accuracy: 1e-4)
        XCTAssertEqual(dualInput.vehicleConfirmedProfilePackWh ?? -1, 1800.0, accuracy: 1e-4)

        // 3. Swap to unconfigured new BMS (newBmsUUID) and disconnect Vehicle BLE -> must NOT inherit old bmsUUID or vehUUID capacity
        hub.updateVehicleBLEConnection(connected: false, deviceId: nil)
        var bmsNew = BMSTelemetry()
        bmsNew.socPercent = 90
        bmsNew.lastUpdatedUptime = 60.0
        hub.updateBMSTelemetry(bmsNew, connected: true, at: 1060.0, monotonicUptime: 60.0, deviceId: newBmsUUID)
        let swappedInput = hub.currentBatteryEnergyInput(snapshot: TelemetrySnapshot(speedKmh: 0, telemetrySource: .gpsIMU, bleConnected: false, isSimulated: false), atMonotonicUptime: 61.0)
        XCTAssertNil(swappedInput.bmsConfirmedProfilePackWh)
        XCTAssertNil(swappedInput.vehicleConfirmedProfilePackWh)

        // 4. Disconnected -> both channels cleared
        hub.updateBMSTelemetry(bmsNew, connected: false, at: 1070.0, monotonicUptime: 70.0, deviceId: nil)
        hub.updateVehicleBLEConnection(connected: false, deviceId: nil)
        let offInput = hub.currentBatteryEnergyInput(snapshot: TelemetrySnapshot(speedKmh: 0, telemetrySource: .gpsIMU, bleConnected: false, isSimulated: false), atMonotonicUptime: 71.0)
        XCTAssertNil(offInput.activeDeviceUUID)
        XCTAssertNil(offInput.bmsConfirmedProfilePackWh)
        XCTAssertNil(offInput.vehicleConfirmedProfilePackWh)
    }

    func testNAV04_ReroutedRoundTripUsesOriginalBaselineOrDegradesCleanly() {
        let bat = LiveBatteryEnergyInput(
            bmsConnected: true, bmsIsFresh: true, bmsSocPercent: 80,
            bmsRemainingAh: 40, bmsDesignAh: 50, bmsNominalVoltageV: 72
        )
        let base = HistoricalEnergyBaseline(
            scope: .exactUUID, weightedWhPerKm: 30, p25WhPerKm: 28, p75WhPerKm: 32,
            sampleTripCount: 5, sampleDistanceKm: 50
        )

        // Case A: Rerouted WITH locked initial departure route (20 km) and new remaining 18 km -> roundTrip = 18 + 20 = 38 km (NOT 2*18 or 18+newTotal)
        let reroutedWithOrig = NavigationEnergyPredictor.predict(
            battery: bat,
            liveEnergy: LiveEnergyConsumptionInput(),
            baseline: base,
            target: NavigationRouteEnergyTarget(
                isNavigating: true,
                isRerouting: false,
                remainingDistanceMeters: 18_000,
                routeTotalDistanceMeters: 26_000, // rerouted segment length
                initialRouteTotalDistanceMeters: 20_000, // locked original departure -> destination
                hasRerouted: true
            )
        )
        XCTAssertEqual(reroutedWithOrig.roundTripMode, .reroutedOriginalBaselineEstimate)
        XCTAssertEqual(reroutedWithOrig.roundTripDistanceKm, 38.0, accuracy: 1e-4)
        XCTAssertNotNil(reroutedWithOrig.roundTripNotice)

        // Case B: Rerouted WITHOUT locked original baseline -> degrades cleanly (nil roundTrip SOC, never fabricates 2x remaining)
        let reroutedNoOrig = NavigationEnergyPredictor.predict(
            battery: bat,
            liveEnergy: LiveEnergyConsumptionInput(),
            baseline: base,
            target: NavigationRouteEnergyTarget(
                isNavigating: true,
                isRerouting: false,
                remainingDistanceMeters: 18_000,
                routeTotalDistanceMeters: 26_000,
                initialRouteTotalDistanceMeters: nil,
                hasRerouted: true
            )
        )
        XCTAssertEqual(reroutedNoOrig.roundTripMode, .unavailableAfterReroute)
        XCTAssertNil(reroutedNoOrig.roundTripArrivalSocPercent)
        XCTAssertNotNil(reroutedNoOrig.roundTripNotice)
    }

    // MARK: - Mandatory End-to-End Scenarios 6, 7, 8, 9, 12 (NAV-05 / NAV-06 / NAV-07)

    /// Scenario 6: BMS SOC 85% stale for 16s (> 15s Hub SOC limit, < 20s BatteryTelemetryResolver limit) while Vehicle BLE is online with nil SOC.
    /// Executes REAL `BatteryTelemetryResolver.resolve` (producing synthesized display 85%) + `LiveTelemetryScheduler.sampleAndIngest` -> `CustomRideSessionHub.currentBatteryEnergyInput`.
    func testScenario6_StaleBMSEightSecSynthesizedDisplayNeverLeaksAsVehicleSoc() {
        let hub = CustomRideSessionHub()
        let scheduler = LiveTelemetryScheduler(sessionHub: hub)
        let resolver = BatteryTelemetryResolver(bmsStaleTimeoutSec: 20.0)
        let bmsUUID = "11111111-2222-3333-4444-555555555555"
        let vehUUID = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"

        hub.setUserConfirmedBatteryProfile(
            CustomBatteryPackProfile(nominalVoltageV: 72, chemistry: nil, cellCount: 20, capacityAh: 50, isUserConfirmed: true),
            forDeviceUUID: vehUUID
        )

        var bms = BMSTelemetry()
        bms.socPercent = 85
        bms.packVoltageVolts = 76.0
        bms.lastUpdatedUptime = 100.0
        hub.updateBMSTelemetry(bms, connected: true, at: 1100.0, monotonicUptime: 100.0, deviceId: bmsUUID)

        // At t = 116.0 (16 seconds later): BatteryTelemetryResolver (20s timeout) STILL synthesizes display SOC = 85%!
        let resolvedDisplay = resolver.resolve(
            isDemoMode: false, demoPercent: nil, demoVoltage: nil,
            bleConnected: true, bleBatteryPercent: nil, bleVoltageVolts: nil, blePowerWatts: nil,
            xiaohaReading: nil, config: BatterySettingsConfig(), uptime: 116.0,
            bmsEnabled: true, bmsConnected: true, bmsTelemetry: bms, bmsDeviceName: "YYBMS"
        )
        XCTAssertEqual(resolvedDisplay.percent, 85) // Proves display snapshot carries synthesized 85%

        // Feed real scheduler with Vehicle BLE online (nil SOC) + cast snapshot containing synthesized display 85%
        var bleTel = VehicleBLETelemetry()
        bleTel.batteryPercent = nil
        scheduler.sampleAndIngest(LiveTelemetryScheduler.RawSampleInput(
            baseGpsSnapshot: TelemetrySnapshot(speedKmh: 0, telemetrySource: .gpsIMU, isSimulated: false),
            monotonicUptimeSec: 116.0, wallTimestampSec: 1116.0,
            isStreaming: true, ninebotConnected: true, ninebotTelemetry: bleTel,
            bmsEnabled: true, bmsConnected: true, bmsTelemetry: bms,
            onlineBMSDeviceUUID: bmsUUID, onlineNinebotDeviceUUID: vehUUID
        ))

        let castSnapshot = TelemetrySnapshot(
            speedKmh: 0,
            telemetrySource: .vehicleBLE,
            vehicleBatteryPercent: resolvedDisplay.percent, // Synthesized 85% from resolver!
            batteryNominalVoltage: resolvedDisplay.nominalVoltage,
            bleConnected: true,
            isSimulated: false
        )
        let input = hub.currentBatteryEnergyInput(snapshot: castSnapshot, atMonotonicUptime: 116.0)
        XCTAssertFalse(input.bmsIsFresh)
        XCTAssertNil(input.bmsSocPercent)
        XCTAssertNil(input.vehicleSocPercent) // Synthesized 85% MUST NOT leak as Vehicle BLE SOC!

        let pred = NavigationEnergyPredictor.predict(
            battery: input,
            liveEnergy: LiveEnergyConsumptionInput(),
            baseline: HistoricalEnergyBaseline(scope: .exactUUID, weightedWhPerKm: 30, sampleTripCount: 3, sampleDistanceKm: 20),
            target: NavigationRouteEnergyTarget(isNavigating: true, remainingDistanceMeters: 5000, initialRouteTotalDistanceMeters: 5000)
        )
        XCTAssertFalse(pred.isAvailable)
        XCTAssertEqual(pred.unavailableReason, .noBatteryTelemetry)
    }

    /// Scenario 7: Raw Ninebot Vehicle BLE SOC older than 45s must be rejected on both phone and cast overlay.
    func testScenario7_VehicleSocOver45SecondsStaleIsRejected() {
        let hub = CustomRideSessionHub()
        let vehUUID = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
        hub.setUserConfirmedBatteryProfile(
            CustomBatteryPackProfile(nominalVoltageV: 72, chemistry: nil, cellCount: 20, capacityAh: 50, isUserConfirmed: true),
            forDeviceUUID: vehUUID
        )
        hub.updateVehicleBLEBatteryState(connected: true, deviceId: vehUUID, rawSocPercent: 80, socUpdatedUptime: 10.0)

        // At t = 54.0 (44s age): still valid
        let freshInput = hub.currentBatteryEnergyInput(atMonotonicUptime: 54.0)
        XCTAssertEqual(freshInput.vehicleSocPercent, 80)

        // At t = 56.0 (46s age > 45s): strictly rejected
        let staleInput = hub.currentBatteryEnergyInput(atMonotonicUptime: 56.0)
        XCTAssertNil(staleInput.vehicleSocPercent)
    }

    /// Scenario 8: Stationary battery swap on the exact same route within < 2s throttle interval immediately invalidates cached overlay prediction.
    func testScenario8_StationaryBatterySwapWithinTwoSecondsImmediatelyInvalidatesCache() {
        GlobalNavigationEnergyOverlay.resetNavigationSessionBaseline()
        GlobalNavigationEnergyOverlay.isEnabled = true
        GlobalNavigationEnergyOverlay.cachedBaseline = HistoricalEnergyBaseline(
            scope: .exactUUID, weightedWhPerKm: 30, p25WhPerKm: 28, p75WhPerKm: 32,
            sampleTripCount: 5, sampleDistanceKm: 40
        )
        GlobalNavigationEnergyOverlay.beginNavigationSession(sessionID: 42, destinationName: "公司", initialTotalDistanceMeters: 10_000)

        let hub = CustomRideSessionHub()
        let overlay = NavigationEnergyOverlayState()
        let uuidA = "11111111-2222-3333-4444-555555555555"
        let uuidB = "99999999-8888-7777-6666-555555555555"

        var bmsA = BMSTelemetry()
        bmsA.socPercent = 90
        bmsA.remainingCapacityAh = 45
        bmsA.designCapacityAh = 50
        bmsA.cellCount = 20
        bmsA.lastUpdatedUptime = 100.0
        hub.setUserConfirmedBatteryProfile(
            CustomBatteryPackProfile(nominalVoltageV: 72, chemistry: nil, cellCount: 20, capacityAh: 50, isUserConfirmed: true),
            forDeviceUUID: uuidA
        )
        hub.updateBMSTelemetry(bmsA, connected: true, at: 1100.0, monotonicUptime: 100.0, deviceId: uuidA)

        let nav = NavigationHUDState(status: .navigating, destinationName: "公司", remainingDistanceMeters: 10_000)
        let snap = TelemetrySnapshot(speedKmh: 0, telemetrySource: .vehicleBLE, bleConnected: true, isSimulated: false, navigation: nav)

        let inputA = hub.currentBatteryEnergyInput(snapshot: snap, atMonotonicUptime: 100.5)
        let predA = NavigationEnergyPredictor.predict(
            battery: inputA, liveEnergy: LiveEnergyConsumptionInput(),
            baseline: GlobalNavigationEnergyOverlay.cachedBaseline,
            target: NavigationRouteEnergyTarget(isNavigating: true, remainingDistanceMeters: 10_000, initialRouteTotalDistanceMeters: 10_000)
        )
        let revBeforeSwap = GlobalNavigationEnergyOverlay.contextRevision

        // Swap to Battery B (30% SOC) only 0.5s later while stationary on the SAME route!
        var bmsB = BMSTelemetry()
        bmsB.socPercent = 30
        bmsB.remainingCapacityAh = 15
        bmsB.designCapacityAh = 50
        bmsB.cellCount = 20
        bmsB.lastUpdatedUptime = 101.0
        hub.setUserConfirmedBatteryProfile(
            CustomBatteryPackProfile(nominalVoltageV: 72, chemistry: nil, cellCount: 20, capacityAh: 50, isUserConfirmed: true),
            forDeviceUUID: uuidB
        )
        hub.updateBMSTelemetry(bmsB, connected: true, at: 1101.0, monotonicUptime: 101.0, deviceId: uuidB)

        XCTAssertNotEqual(GlobalNavigationEnergyOverlay.contextRevision, revBeforeSwap)
        let inputB = hub.currentBatteryEnergyInput(snapshot: snap, atMonotonicUptime: 101.0)
        // Verify smoother with composite key resets immediately (< 2s) and never returns Battery A's ~81%
        var smoother = NavigationEnergyPredictionSmoother()
        let keyA = "42|公司|10000|\(uuidA)|bms:90|\(revBeforeSwap)"
        let keyB = "42|公司|10000|\(uuidB)|bms:30|\(GlobalNavigationEnergyOverlay.contextRevision)"
        let s1 = smoother.update(
            routeKey: keyA, uptimeSec: 100.5, battery: inputA, liveEnergy: LiveEnergyConsumptionInput(),
            baseline: GlobalNavigationEnergyOverlay.cachedBaseline,
            target: NavigationRouteEnergyTarget(isNavigating: true, remainingDistanceMeters: 10_000, initialRouteTotalDistanceMeters: 10_000)
        )
        let s2 = smoother.update(
            routeKey: keyB, uptimeSec: 101.0, battery: inputB, liveEnergy: LiveEnergyConsumptionInput(),
            baseline: GlobalNavigationEnergyOverlay.cachedBaseline,
            target: NavigationRouteEnergyTarget(isNavigating: true, remainingDistanceMeters: 10_000, initialRouteTotalDistanceMeters: 10_000)
        )
        XCTAssertEqual(s1.arrivalSocPercent ?? -1, predA.arrivalSocPercent ?? -2, accuracy: 1e-3)
        XCTAssertLessThan(s2.arrivalSocPercent ?? 100, 25.0) // Must reflect Battery B (~21.7%), NOT Battery A (~81.7%)
        _ = overlay
        GlobalNavigationEnergyOverlay.resetNavigationSessionBaseline()
    }

    /// Scenario 9: Original 20 km route locked deterministically before delayed first HUD (routeProgress = 10%),
    /// then rerouted with 18 km remaining -> retains 20 km original baseline (38 km round trip) and marks rerouted estimate even on shortfall.
    func testScenario9_DeterministicInitialRouteLockSurvivesDelayedHudAndReroute() {
        GlobalNavigationEnergyOverlay.resetNavigationSessionBaseline()
        GlobalNavigationEnergyOverlay.beginNavigationSession(sessionID: 77, destinationName: "机场", initialTotalDistanceMeters: 20_000)
        // Delayed first HUD already at 10% progress, followed by reroute to 26 km with 18 km remaining
        GlobalNavigationEnergyOverlay.markRerouted(sessionID: 77, newRouteTotalDistanceMeters: 26_000)

        XCTAssertEqual(GlobalNavigationEnergyOverlay.initialRouteTotalDistanceMeters ?? -1, 20_000.0, accuracy: 1e-4)
        XCTAssertTrue(GlobalNavigationEnergyOverlay.hasRerouted)

        let bat = LiveBatteryEnergyInput(
            bmsConnected: true, bmsIsFresh: true, bmsSocPercent: 30,
            bmsRemainingAh: 15, bmsDesignAh: 50, bmsNominalVoltageV: 72 // 1080 Wh remaining
        )
        let base = HistoricalEnergyBaseline(scope: .exactUUID, weightedWhPerKm: 35, p25WhPerKm: 33, p75WhPerKm: 37, sampleTripCount: 5, sampleDistanceKm: 50)
        let pred = NavigationEnergyPredictor.predict(
            battery: bat, liveEnergy: LiveEnergyConsumptionInput(), baseline: base,
            target: NavigationRouteEnergyTarget(
                isNavigating: true,
                remainingDistanceMeters: 18_000,
                routeTotalDistanceMeters: GlobalNavigationEnergyOverlay.activeRouteTotalDistanceMeters,
                initialRouteTotalDistanceMeters: GlobalNavigationEnergyOverlay.initialRouteTotalDistanceMeters,
                hasRerouted: GlobalNavigationEnergyOverlay.hasRerouted
            )
        )
        XCTAssertEqual(pred.roundTripMode, .reroutedOriginalBaselineEstimate)
        XCTAssertEqual(pred.roundTripDistanceKm, 38.0, accuracy: 1e-4)
        XCTAssertTrue(pred.canReachDestination)
        XCTAssertFalse(pred.canCompleteRoundTrip) // 38 * 35 = 1330 Wh > 1080 Wh
        let (pillText, _) = NavigationEnergyOverlayState.compactPillText(for: pred)
        XCTAssertTrue(pillText.contains("返程不足(估)"), "Expected rerouted estimate label in pill, got: \(pillText)")
        GlobalNavigationEnergyOverlay.resetNavigationSessionBaseline()
    }

    /// Scenario 12: Importing & overwriting trips into TripRecorderStore immediately updates historical energy baseline without app restart.
    func testScenario12_ImportOverwriteUpdatesHistoricalEnergyBaselineImmediately() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("nav_baseline_import_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = TripRecorderStore(storageDirectory: tmpDir)
        let now: TimeInterval = 1_800_000_000
        let t1 = RecordedTrip(
            summary: CustomTripArchiveSummary(
                id: "imp-1", startedAt: now - 86400, endedAt: now - 85200,
                distanceKm: 10.0, durationSec: 1200, maxSpeedKmh: 40, avgSpeedKmh: 30,
                peakPowerWatts: 2000, peakRegenWatts: 100, consumedWh: 320, regenWh: 20,
                avgWhPerKm: 30.0, maxCellDeltaMv: 20, maxCellTempC: 30, maxMosTempC: 36, archiveReason: "manual"
            ),
            trackPoints: []
        )
        try store.save(t1)
        let beforeBaseline = NavigationEnergyPredictor.buildHistoricalBaseline(trips: store.loadAll(), referenceTimestamp: now)
        XCTAssertEqual(beforeBaseline.weightedWhPerKm ?? -1, 30.0, accuracy: 1e-4)

        // Overwrite same trip ID via TripArchiveTransfer.importData with updated 45 Wh/km consumption
        let overwritten = RecordedTrip(
            summary: CustomTripArchiveSummary(
                id: "imp-1", startedAt: now - 86400, endedAt: now - 85200,
                distanceKm: 10.0, durationSec: 1200, maxSpeedKmh: 40, avgSpeedKmh: 30,
                peakPowerWatts: 2000, peakRegenWatts: 100, consumedWh: 470, regenWh: 20,
                avgWhPerKm: 45.0, maxCellDeltaMv: 20, maxCellTempC: 30, maxMosTempC: 36, archiveReason: "manual",
                updatedAt: now
            ),
            trackPoints: []
        )
        let encoded = try JSONEncoder().encode(overwritten)
        let report = TripArchiveTransfer.importData(encoded, fileName: "overwrite.json", into: store, allowOverwrite: true)
        XCTAssertEqual(report.updatedCount, 1)

        let afterBaseline = NavigationEnergyPredictor.buildHistoricalBaseline(trips: store.loadAll(), referenceTimestamp: now)
        XCTAssertEqual(afterBaseline.weightedWhPerKm ?? -1, 45.0, accuracy: 1e-4)
    }

    // MARK: - Round 4 Mandatory Regression Scenarios 6 ~ 10 (NAV-08 / NAV-09 / NAV-10)

    private static func makeYanyangModbusReply(payload: [UInt8]) -> Data {
        var frame: [UInt8] = [0x01, 0x03, UInt8(payload.count)]
        frame.append(contentsOf: payload)
        let crc = BMSChecksum.crc16Modbus(frame[...])
        frame.append(UInt8(crc & 0xFF))
        frame.append(UInt8((crc >> 8) & 0xFF))
        return Data(frame)
    }

    private static func makeYanyangPackFrame(cells: UInt8 = 20, voltageMv: UInt32 = 72_000, dischargeCentiA: Int32 = 1000) -> Data {
        var payload = [UInt8](repeating: 0, count: 12)
        payload[0] = cells
        payload[1] = 1 // ternary lithium
        payload[2] = UInt8(voltageMv & 0xFF)
        payload[3] = UInt8((voltageMv >> 8) & 0xFF)
        payload[4] = UInt8((voltageMv >> 16) & 0xFF)
        payload[5] = UInt8((voltageMv >> 24) & 0xFF)
        let cur = UInt32(bitPattern: dischargeCentiA)
        payload[6] = UInt8(cur & 0xFF)
        payload[7] = UInt8((cur >> 8) & 0xFF)
        payload[8] = UInt8((cur >> 16) & 0xFF)
        payload[9] = UInt8((cur >> 24) & 0xFF)
        return makeYanyangModbusReply(payload: payload)
    }

    private static func makeYanyangSocTempCapFrame(designDeciAh: UInt16 = 500, actualDeciAh: UInt16 = 425, soc: UInt8 = 85, soh: UInt8 = 98) -> Data {
        var payload = [UInt8](repeating: 0, count: 18)
        payload[0] = 65; payload[1] = 66 // ~25C/26C (+40 offset)
        payload[12] = UInt8(designDeciAh & 0xFF)
        payload[13] = UInt8((designDeciAh >> 8) & 0xFF)
        payload[14] = UInt8(actualDeciAh & 0xFF)
        payload[15] = UInt8((actualDeciAh >> 8) & 0xFF)
        payload[16] = soc
        payload[17] = soh
        return makeYanyangModbusReply(payload: payload)
    }

    private static func makeYanyangCapSocOnlyFrame(designDeciAh: UInt16 = 500, actualDeciAh: UInt16 = 425, soc: UInt8 = 85, soh: UInt8 = 98) -> Data {
        var payload = [UInt8](repeating: 0, count: 6)
        payload[0] = UInt8(designDeciAh & 0xFF)
        payload[1] = UInt8((designDeciAh >> 8) & 0xFF)
        payload[2] = UInt8(actualDeciAh & 0xFF)
        payload[3] = UInt8((actualDeciAh >> 8) & 0xFF)
        payload[4] = soc
        payload[5] = soh
        return makeYanyangModbusReply(payload: payload)
    }

    /// Round 4 Scenario 6 (NAV-08 exact acceptance):
    /// Real Yanyang Modbus RTU `socTempCap` frame at t=100s (85% SOC, 42.5Ah / 50Ah), followed by
    /// continuous real `pack` frames (voltage/current) until t=116s.
    /// Ongoing pack frames keep SOC/remainingAh fresh up to 15s (bmsSocMaxAgeSec), but MUST NOT extend validity beyond 15s!
    func testRound4_Scenario6_YanyangRealFramesPackOnlyUpdatesExpireSocAndRemainingAh() {
        let driver = YanyangBMSDriver()
        var bmsTel = BMSTelemetry()
        let hub = CustomRideSessionHub()
        let bmsUUID = "11111111-2222-3333-4444-555555555501"
        hub.setUserConfirmedBatteryProfile(
            CustomBatteryPackProfile(nominalVoltageV: 72, chemistry: nil, cellCount: 20, capacityAh: 50, isUserConfirmed: true),
            forDeviceUUID: bmsUUID
        )
        let wall0 = Date(timeIntervalSince1970: 1_800_000_000)

        // t=100s: receive real pack + real socTempCap (85%, 42.5Ah)
        let rPack0 = driver.ingestNotification(Self.makeYanyangPackFrame(), into: &bmsTel, now: wall0, uptime: 100.0)
        let rSoc0 = driver.ingestNotification(Self.makeYanyangSocTempCapFrame(designDeciAh: 500, actualDeciAh: 425, soc: 85), into: &bmsTel, now: wall0, uptime: 100.0)
        XCTAssertEqual(rPack0.validFrames, 1)
        XCTAssertEqual(rSoc0.validFrames, 1)
        XCTAssertEqual(bmsTel.socPercent, 85)
        XCTAssertEqual(bmsTel.remainingCapacityAh ?? -1, 42.5, accuracy: 1e-3)
        XCTAssertEqual(bmsTel.socUpdatedUptime, 100.0)
        XCTAssertEqual(bmsTel.remainingCapacityUpdatedUptime, 100.0)

        hub.updateBMSTelemetry(bmsTel, connected: true, at: 1100.0, monotonicUptime: 100.0, deviceId: bmsUUID)
        let snap = TelemetrySnapshot(speedKmh: 30, telemetrySource: .gpsIMU, bleConnected: false, isSimulated: false)
        let base = HistoricalEnergyBaseline(scope: .exactUUID, weightedWhPerKm: 30, p25WhPerKm: 28, p75WhPerKm: 32, sampleTripCount: 5, sampleDistanceKm: 50)
        let target = NavigationRouteEnergyTarget(isNavigating: true, remainingDistanceMeters: 10_000, initialRouteTotalDistanceMeters: 10_000)

        let input100 = hub.currentBatteryEnergyInput(snapshot: snap, atMonotonicUptime: 100.0)
        let pred100 = NavigationEnergyPredictor.predict(battery: input100, liveEnergy: LiveEnergyConsumptionInput(), baseline: base, target: target)
        XCTAssertTrue(pred100.isAvailable)
        XCTAssertEqual(pred100.batterySource, .yanyangBMSAh)

        // t=101..108s: ONLY pack voltage/current frames arrive every second (age 8s <= 15s -> SOC/Ah still fresh)
        for sec in 1...8 {
            let t = 100.0 + Double(sec)
            let r = driver.ingestNotification(Self.makeYanyangPackFrame(voltageMv: 71_800, dischargeCentiA: 1200), into: &bmsTel, now: wall0.addingTimeInterval(Double(sec)), uptime: t)
            XCTAssertEqual(r.validFrames, 1)
            hub.updateBMSTelemetry(bmsTel, connected: true, at: 1100.0 + Double(sec), monotonicUptime: t, deviceId: bmsUUID)
        }
        let input108 = hub.currentBatteryEnergyInput(snapshot: snap, atMonotonicUptime: 108.0)
        XCTAssertTrue(input108.bmsIsFresh)
        XCTAssertEqual(input108.bmsSocPercent, 85)
        XCTAssertEqual(input108.bmsRemainingAh ?? -1, 42.5, accuracy: 1e-3)

        // t=109..116s: ONLY pack voltage/current frames continue arriving (SOC/Ah age reaches 16s > 15s -> MUST expire!)
        for sec in 9...16 {
            let t = 100.0 + Double(sec)
            let r = driver.ingestNotification(Self.makeYanyangPackFrame(voltageMv: 71_800, dischargeCentiA: 1200), into: &bmsTel, now: wall0.addingTimeInterval(Double(sec)), uptime: t)
            XCTAssertEqual(r.validFrames, 1)
            hub.updateBMSTelemetry(bmsTel, connected: true, at: 1100.0 + Double(sec), monotonicUptime: t, deviceId: bmsUUID)
        }

        // lastUpdatedUptime moved to 116.0, but SOC & remainingAh timestamps stayed at 100.0 (age 16s > 15s)
        XCTAssertEqual(bmsTel.lastUpdatedUptime, 116.0)
        XCTAssertEqual(bmsTel.socUpdatedUptime, 100.0)
        XCTAssertEqual(bmsTel.remainingCapacityUpdatedUptime, 100.0)

        let input116 = hub.currentBatteryEnergyInput(snapshot: snap, atMonotonicUptime: 116.0)
        XCTAssertFalse(input116.bmsIsFresh)
        XCTAssertNil(input116.bmsSocPercent)
        XCTAssertNil(input116.bmsRemainingAh)

        let pred116 = NavigationEnergyPredictor.predict(battery: input116, liveEnergy: LiveEnergyConsumptionInput(), baseline: base, target: target)
        XCTAssertFalse(pred116.isAvailable)
        XCTAssertEqual(pred116.unavailableReason, .noBatteryTelemetry)
    }

    /// Round 4 Scenario 7 (NAV-08):
    /// Independent SOC expiry vs remainingAh expiry, real same-value `capSocOnly` refresh,
    /// recovery on new valid frame, and battery swap / disconnect state cleanup.
    func testRound4_Scenario7_IndependentSocVsRemainingAhExpirySameValueRefreshAndSwap() {
        let driver = YanyangBMSDriver()
        var bmsTel = BMSTelemetry()
        let hub = CustomRideSessionHub()
        let uuidA = "11111111-2222-3333-4444-55555555550A"
        let uuidB = "11111111-2222-3333-4444-55555555550B"
        hub.setUserConfirmedBatteryProfile(
            CustomBatteryPackProfile(nominalVoltageV: 72, chemistry: nil, cellCount: 20, capacityAh: 50, isUserConfirmed: true),
            forDeviceUUID: uuidA
        )
        let wall0 = Date(timeIntervalSince1970: 1_800_000_000)
        let snap = TelemetrySnapshot(speedKmh: 25, telemetrySource: .gpsIMU, bleConnected: false, isSimulated: false)
        let base = HistoricalEnergyBaseline(scope: .exactUUID, weightedWhPerKm: 30, p25WhPerKm: 28, p75WhPerKm: 32, sampleTripCount: 5, sampleDistanceKm: 50)
        let target = NavigationRouteEnergyTarget(isNavigating: true, remainingDistanceMeters: 5_000, initialRouteTotalDistanceMeters: 5_000)

        // 1. Initial frame at t=100s
        _ = driver.ingestNotification(Self.makeYanyangPackFrame(), into: &bmsTel, now: wall0, uptime: 100.0)
        _ = driver.ingestNotification(Self.makeYanyangSocTempCapFrame(designDeciAh: 500, actualDeciAh: 425, soc: 85), into: &bmsTel, now: wall0, uptime: 100.0)
        hub.updateBMSTelemetry(bmsTel, connected: true, at: 1100.0, monotonicUptime: 100.0, deviceId: uuidA)

        // 2. Real same-value capSocOnly frame at t=104s (still 85% / 42.5Ah) -> MUST refresh timestamps to 104s!
        let rSame = driver.ingestNotification(Self.makeYanyangCapSocOnlyFrame(designDeciAh: 500, actualDeciAh: 425, soc: 85), into: &bmsTel, now: wall0.addingTimeInterval(4), uptime: 104.0)
        XCTAssertEqual(rSame.validFrames, 1)
        XCTAssertEqual(bmsTel.socUpdatedUptime, 104.0)
        XCTAssertEqual(bmsTel.remainingCapacityUpdatedUptime, 104.0)
        hub.updateBMSTelemetry(bmsTel, connected: true, at: 1104.0, monotonicUptime: 104.0, deviceId: uuidA)

        // At t=118s (14s after same-value refresh <= 15s), still fresh & valid!
        let in118 = hub.currentBatteryEnergyInput(snapshot: snap, atMonotonicUptime: 118.0)
        XCTAssertTrue(in118.bmsIsFresh)
        XCTAssertEqual(in118.bmsRemainingAh ?? -1, 42.5, accuracy: 1e-3)

        // 3. Independent expiry: SOC fresh at t=122s, remainingAh still stale at t=104s (19s > 15s at t=123s) -> falls back to .yanyangBMSSoc
        bmsTel.socUpdatedUptime = 122.0
        bmsTel.remainingCapacityUpdatedUptime = 104.0
        hub.updateBMSTelemetry(bmsTel, connected: true, at: 1122.0, monotonicUptime: 122.0, deviceId: uuidA)
        let inSocOnly = hub.currentBatteryEnergyInput(snapshot: snap, atMonotonicUptime: 123.0)
        XCTAssertTrue(inSocOnly.bmsIsFresh)
        XCTAssertEqual(inSocOnly.bmsSocPercent, 85)
        XCTAssertNil(inSocOnly.bmsRemainingAh)
        let predSocOnly = NavigationEnergyPredictor.predict(battery: inSocOnly, liveEnergy: LiveEnergyConsumptionInput(), baseline: base, target: target)
        XCTAssertEqual(predSocOnly.batterySource, .yanyangBMSSoc)

        // 4. Independent expiry reversed: remainingAh fresh at t=142s, SOC stale at t=122s (21s > 15s at t=143s) -> uses .yanyangBMSAh
        bmsTel.remainingCapacityUpdatedUptime = 142.0
        hub.updateBMSTelemetry(bmsTel, connected: true, at: 1142.0, monotonicUptime: 142.0, deviceId: uuidA)
        let inAhOnly = hub.currentBatteryEnergyInput(snapshot: snap, atMonotonicUptime: 143.0)
        XCTAssertTrue(inAhOnly.bmsIsFresh)
        XCTAssertNil(inAhOnly.bmsSocPercent)
        XCTAssertEqual(inAhOnly.bmsRemainingAh ?? -1, 42.5, accuracy: 1e-3)
        let predAhOnly = NavigationEnergyPredictor.predict(battery: inAhOnly, liveEnergy: LiveEnergyConsumptionInput(), baseline: base, target: target)
        XCTAssertEqual(predAhOnly.batterySource, .yanyangBMSAh)

        // 5. Battery swap (UUID changes to uuidB) -> clears stale timestamps immediately
        var swappedTel = BMSTelemetry()
        swappedTel.packVoltageVolts = 72.0
        swappedTel.lastUpdatedUptime = 150.0
        hub.updateBMSTelemetry(swappedTel, connected: true, at: 1150.0, monotonicUptime: 150.0, deviceId: uuidB)
        let inSwapped = hub.currentBatteryEnergyInput(snapshot: snap, atMonotonicUptime: 150.0)
        XCTAssertFalse(inSwapped.bmsIsFresh)
        XCTAssertNil(inSwapped.bmsSocPercent)
        XCTAssertNil(inSwapped.bmsRemainingAh)
    }

    /// Round 4 Scenario 8 (NAV-09 exact acceptance + Round-3 evidence correction #2):
    /// Production `NavigationEnergyOverlayState.evaluatePrediction(...)` entry.
    /// Stationary on same route: BMS has fresh power ONLY (SOC/Ah nil), prediction relies on Vehicle BLE SOC.
    /// When Vehicle BLE SOC crosses 44.5s -> 45.5s (1.0s < 2s smoother window), overlay MUST invalidate immediately!
    func testRound4_Scenario8_ProductionOverlayCacheInvalidatesImmediatelyOnVehicleBleSocExpiry() {
        GlobalNavigationEnergyOverlay.resetNavigationSessionBaseline()
        GlobalNavigationEnergyOverlay.cachedBaseline = HistoricalEnergyBaseline(
            scope: .exactUUID, weightedWhPerKm: 30, p25WhPerKm: 28, p75WhPerKm: 32,
            sampleTripCount: 5, sampleDistanceKm: 50
        )
        GlobalNavigationEnergyOverlay.beginNavigationSession(sessionID: 88, destinationName: "科技园", initialTotalDistanceMeters: 10_000)

        let hub = CustomRideSessionHub()
        let overlay = NavigationEnergyOverlayState()
        let scheduler = LiveTelemetryScheduler(sessionHub: hub)
        let wall0: TimeInterval = 1_800_000_000.0
        let bleUUID = "BBBBBBBB-1111-2222-3333-CCCCCCCCCCCC"

        // Configure vehicle BLE battery profile (72V 50Ah) so Vehicle BLE SOC is usable
        hub.setUserConfirmedBatteryProfile(
            CustomBatteryPackProfile(nominalVoltageV: 72.0, chemistry: nil, cellCount: 20, capacityAh: 50.0, isUserConfirmed: true),
            forDeviceUUID: bleUUID
        )

        // BMS connected with fresh voltage/current ONLY (no SOC, no remainingAh)
        var bmsPackOnly = BMSTelemetry()
        bmsPackOnly.packVoltageVolts = 72.0
        bmsPackOnly.currentAmps = -5.0
        bmsPackOnly.powerUpdatedUptime = 144.5
        bmsPackOnly.lastUpdatedUptime = 144.5
        hub.updateBMSTelemetry(bmsPackOnly, connected: true, at: 1144.5, monotonicUptime: 144.5, deviceId: "YY-POWER-ONLY")

        // Vehicle BLE SOC sampled at t=100.0s
        var bleTel = VehicleBLETelemetry()
        bleTel.batteryPercent = 80
        bleTel.lastBatteryUpdatedUptime = 100.0

        let navHUD = NavigationHUDState(
            status: .navigating, destinationName: "科技园", maneuver: .straight,
            instructionText: "直行", remainingDistanceMeters: 10_000,
            remainingDurationSeconds: 1200, routeProgress: 0.0
        )

        func runAt(t: TimeInterval) -> NavigationEnergyPrediction? {
            bmsPackOnly.powerUpdatedUptime = t
            bmsPackOnly.lastUpdatedUptime = t
            hub.updateBMSTelemetry(bmsPackOnly, connected: true, at: 1000.0 + t, monotonicUptime: t, deviceId: "YY-POWER-ONLY")
            let sampleRes = scheduler.sampleAndIngest(LiveTelemetryScheduler.RawSampleInput(
                baseGpsSnapshot: TelemetrySnapshot(speedKmh: 0, hasGPSFix: true, telemetrySource: .gpsIMU, isSimulated: false),
                monotonicUptimeSec: t, wallTimestampSec: wall0 + t,
                isDemoMode: false, isStreaming: true, preferNinebotBLE: true,
                ninebotConnected: true, ninebotTelemetry: bleTel,
                gpsSpeedValid: true, gpsAgeSeconds: 0.5, coordinateSample: nil,
                onlineNinebotDeviceUUID: bleUUID
            ))
            let s = sampleRes.arbitrated.snapshot
            let navSnap = TelemetrySnapshot(
                speedKmh: s.speedKmh,
                telemetrySource: s.telemetrySource,
                vehicleBatteryPercent: s.vehicleBatteryPercent,
                bleConnected: s.bleConnected,
                isSimulated: false,
                navigation: navHUD
            )
            let batInput = hub.currentBatteryEnergyInput(snapshot: navSnap, atMonotonicUptime: t)
            return overlay.evaluatePrediction(
                snapshot: navSnap,
                batteryInput: batInput,
                energyMetrics: sampleRes.metrics,
                monotonicUptime: t
            )
        }

        // t=144.5s (vehicle BLE SOC age = 44.5s <= 45s): available via .vehicleBleSoc
        let predFresh = runAt(t: 144.5)
        XCTAssertNotNil(predFresh)
        XCTAssertTrue(predFresh!.isAvailable)
        XCTAssertEqual(predFresh!.batterySource, .vehicleBleSoc)

        // t=145.5s (only 1.0s later < 2.0s smoother window, vehicle BLE SOC age = 45.5s > 45s): MUST immediately invalidate!
        let predExpired = runAt(t: 145.5)
        XCTAssertNotNil(predExpired)
        XCTAssertFalse(predExpired!.isAvailable, "Cast overlay cache must immediately invalidate when resolved Vehicle BLE SOC expires")
        XCTAssertEqual(predExpired!.unavailableReason, .noBatteryTelemetry)
        GlobalNavigationEnergyOverlay.resetNavigationSessionBaseline()
    }

    /// Round 4 Scenario 9 (NAV-10 exact acceptance):
    /// Rerouting in-flight WITH HUD rendering vs WITHOUT HUD rendering, followed by reroute failure ->
    /// both paths MUST remain in identical non-rerouted `.exactInitialRoute` state.
    func testRound4_Scenario9_ReroutingFailureWithAndWithoutHudRenderProducesIdenticalState() {
        let base = HistoricalEnergyBaseline(scope: .exactUUID, weightedWhPerKm: 30, p25WhPerKm: 28, p75WhPerKm: 32, sampleTripCount: 5, sampleDistanceKm: 50)
        let bat = LiveBatteryEnergyInput(
            bmsConnected: true, bmsIsFresh: true, bmsSocPercent: 80,
            bmsRemainingAh: 40, bmsDesignAh: 50, bmsNominalVoltageV: 72
        )

        func runPath(renderDuringRerouting: Bool) -> (hasRerouted: Bool, pred: NavigationEnergyPrediction?) {
            GlobalNavigationEnergyOverlay.resetNavigationSessionBaseline()
            GlobalNavigationEnergyOverlay.cachedBaseline = base
            GlobalNavigationEnergyOverlay.beginNavigationSession(sessionID: 99, destinationName: "火车站", initialTotalDistanceMeters: 20_000)
            let overlay = NavigationEnergyOverlayState()

            if renderDuringRerouting {
                let reroutingSnap = TelemetrySnapshot(
                    speedKmh: 30, telemetrySource: .gpsIMU, isSimulated: false,
                    navigation: NavigationHUDState(
                        status: .rerouting, destinationName: "火车站", maneuver: .straight,
                        instructionText: "正在重新规划", remainingDistanceMeters: 18_000,
                        remainingDurationSeconds: 2000, routeProgress: 0.10
                    )
                )
                _ = overlay.evaluatePrediction(snapshot: reroutingSnap, batteryInput: bat, energyMetrics: CustomEnergyMetrics(), monotonicUptime: 200.0)
            }

            // Reroute fails -> returns to `.navigating` on original route without calling `markRerouted`
            let recoveredSnap = TelemetrySnapshot(
                speedKmh: 30, telemetrySource: .gpsIMU, isSimulated: false,
                navigation: NavigationHUDState(
                    status: .navigating, destinationName: "火车站", maneuver: .straight,
                    instructionText: "直行", remainingDistanceMeters: 18_000,
                    remainingDurationSeconds: 2000, routeProgress: 0.10
                )
            )
            let pred = overlay.evaluatePrediction(snapshot: recoveredSnap, batteryInput: bat, energyMetrics: CustomEnergyMetrics(), monotonicUptime: 203.0)
            return (GlobalNavigationEnergyOverlay.hasRerouted, pred)
        }

        let withRender = runPath(renderDuringRerouting: true)
        let withoutRender = runPath(renderDuringRerouting: false)

        XCTAssertFalse(withRender.hasRerouted, "Rendering .rerouting HUD must NEVER permanently mutate hasRerouted")
        XCTAssertFalse(withoutRender.hasRerouted)
        XCTAssertEqual(withRender.pred?.roundTripMode, .exactInitialRoute)
        XCTAssertEqual(withoutRender.pred?.roundTripMode, .exactInitialRoute)
        XCTAssertEqual(withRender.pred?.roundTripDistanceKm ?? -1, 38.0, accuracy: 1e-4) // 18 remaining + 20 initial
        XCTAssertEqual(withoutRender.pred?.roundTripDistanceKm ?? -1, 38.0, accuracy: 1e-4)
        GlobalNavigationEnergyOverlay.resetNavigationSessionBaseline()
    }

    /// Round 4 Scenario 10 (NAV-10 + Round-3 evidence correction #3):
    /// Delayed first HUD at routeProgress=10% -> reroute succeeds (38 km estimate) -> subsequent reroute fails (retains rerouted state) ->
    /// stop navigation & restart same destination name creates independent session.
    func testRound4_Scenario10_RerouteSuccessThenFailRestartSameDestinationAndDelayedHud() {
        GlobalNavigationEnergyOverlay.resetNavigationSessionBaseline()
        GlobalNavigationEnergyOverlay.cachedBaseline = HistoricalEnergyBaseline(
            scope: .exactUUID, weightedWhPerKm: 35, p25WhPerKm: 33, p75WhPerKm: 37,
            sampleTripCount: 5, sampleDistanceKm: 50
        )
        let bat = LiveBatteryEnergyInput(
            bmsConnected: true, bmsIsFresh: true, bmsSocPercent: 30,
            bmsRemainingAh: 15, bmsDesignAh: 50, bmsNominalVoltageV: 72
        )
        let overlay = NavigationEnergyOverlayState()

        // 1. Deterministic lock at nav start (20 km) before delayed first HUD (already 10% progressed, 18 km remaining)
        GlobalNavigationEnergyOverlay.beginNavigationSession(sessionID: 101, destinationName: "机场", initialTotalDistanceMeters: 20_000)
        let delayedHudSnap = TelemetrySnapshot(
            speedKmh: 36, telemetrySource: .gpsIMU, isSimulated: false,
            navigation: NavigationHUDState(
                status: .navigating, destinationName: "机场", maneuver: .straight,
                instructionText: "直行", remainingDistanceMeters: 18_000,
                remainingDurationSeconds: 1800, routeProgress: 0.10
            )
        )
        let predDelayed = overlay.evaluatePrediction(snapshot: delayedHudSnap, batteryInput: bat, energyMetrics: CustomEnergyMetrics(), monotonicUptime: 300.0)
        XCTAssertEqual(predDelayed?.roundTripMode, .exactInitialRoute)
        XCTAssertEqual(predDelayed?.roundTripDistanceKm ?? -1, 38.0, accuracy: 1e-4)

        // 2. First reroute succeeds (new route 26 km, 18 km remaining -> 18 + 20 = 38 km rerouted estimate)
        GlobalNavigationEnergyOverlay.markRerouted(sessionID: 101, newRouteTotalDistanceMeters: 26_000)
        let predAfterReroute = overlay.evaluatePrediction(snapshot: delayedHudSnap, batteryInput: bat, energyMetrics: CustomEnergyMetrics(), monotonicUptime: 305.0)
        XCTAssertEqual(predAfterReroute?.roundTripMode, .reroutedOriginalBaselineEstimate)
        XCTAssertEqual(predAfterReroute?.roundTripDistanceKm ?? -1, 38.0, accuracy: 1e-4)

        // 3. Second reroute starts (.rerouting) and fails (returns to .navigating without markRerouted) -> retains first reroute state!
        let reroutingAgain = TelemetrySnapshot(
            speedKmh: 36, telemetrySource: .gpsIMU, isSimulated: false,
            navigation: NavigationHUDState(
                status: .rerouting, destinationName: "机场", maneuver: .straight,
                instructionText: "重新规划", remainingDistanceMeters: 18_000,
                remainingDurationSeconds: 1800, routeProgress: 0.30
            )
        )
        _ = overlay.evaluatePrediction(snapshot: reroutingAgain, batteryInput: bat, energyMetrics: CustomEnergyMetrics(), monotonicUptime: 308.0)
        let predAfterSecondFail = overlay.evaluatePrediction(snapshot: delayedHudSnap, batteryInput: bat, energyMetrics: CustomEnergyMetrics(), monotonicUptime: 311.0)
        XCTAssertTrue(GlobalNavigationEnergyOverlay.hasRerouted)
        XCTAssertEqual(predAfterSecondFail?.roundTripMode, .reroutedOriginalBaselineEstimate)

        // 4. End navigation & restart SAME destination name "机场" -> fresh independent session
        GlobalNavigationEnergyOverlay.endNavigationSession()
        XCTAssertEqual(GlobalNavigationEnergyOverlay.navSessionID, 0)
        XCTAssertFalse(GlobalNavigationEnergyOverlay.hasRerouted)
        GlobalNavigationEnergyOverlay.beginNavigationSession(sessionID: 102, destinationName: "机场", initialTotalDistanceMeters: 15_000)
        XCTAssertEqual(GlobalNavigationEnergyOverlay.navSessionID, 102)
        XCTAssertFalse(GlobalNavigationEnergyOverlay.hasRerouted)
        XCTAssertEqual(GlobalNavigationEnergyOverlay.initialRouteTotalDistanceMeters ?? -1, 15_000.0, accuracy: 1e-4)
        GlobalNavigationEnergyOverlay.resetNavigationSessionBaseline()
    }

    // MARK: - Round 5 Mandatory Regression Scenarios (#6 - #10)

    // MARK: - Round 5 Mandatory Regression Scenarios (6–10)

    /// Round 5 Scenario 6 (NAV-11A):
    /// `BMSTelemetry.clearLiveReadings()` clears SOC, remainingAh, power, AND all field-level timestamps
    /// (`socUpdatedUptime`, `remainingCapacityUpdatedUptime`, `powerUpdatedUptime`, derived flag, identity).
    /// Subsequent reconnect or protocol switch (non-field-timestamp protocol) never inherits old timestamps.
    func testRound5_Scenario06_ClearLiveReadingsClearsAllFieldTimestampsAndIsolatesProtocolSwitch() {
        let driver = YanyangBMSDriver()
        var tel = BMSTelemetry()
        let wall0 = Date(timeIntervalSince1970: 1_800_000_000)

        // 1. Populate Yanyang telemetry with all field-level timestamps & capture identity
        _ = driver.ingestNotification(Self.makeYanyangPackFrame(), into: &tel, now: wall0, uptime: 100.0)
        _ = driver.ingestNotification(Self.makeYanyangSocTempCapFrame(designDeciAh: 500, actualDeciAh: 425, soc: 85), into: &tel, now: wall0, uptime: 100.0)
        tel.sourceDeviceUUID = "11111111-2222-3333-4444-5555555555A1"
        tel.connectionGeneration = 3
        XCTAssertEqual(tel.socUpdatedUptime, 100.0)
        XCTAssertEqual(tel.remainingCapacityUpdatedUptime, 100.0)
        XCTAssertEqual(tel.powerUpdatedUptime, 100.0)

        // 2. Clear live readings (disconnect / device switch / protocol switch)
        tel.clearLiveReadings()
        XCTAssertNil(tel.socPercent)
        XCTAssertNil(tel.remainingCapacityAh)
        XCTAssertNil(tel.designCapacityAh)
        XCTAssertNil(tel.dischargePowerWatts)
        XCTAssertNil(tel.lastUpdatedAt)
        XCTAssertNil(tel.lastUpdatedUptime)
        XCTAssertNil(tel.powerUpdatedUptime)
        XCTAssertNil(tel.socUpdatedUptime)
        XCTAssertNil(tel.remainingCapacityUpdatedUptime)
        XCTAssertFalse(tel.isRemainingCapacityDerivedFromSoc)
        XCTAssertNil(tel.sourceDeviceUUID)
        XCTAssertNil(tel.connectionGeneration)
        XCTAssertNil(tel.effectivePowerUpdatedUptime)
        XCTAssertNil(tel.effectiveSocUpdatedUptime)
        XCTAssertNil(tel.effectiveRemainingCapacityUpdatedUptime)

        // 3. Switch to another BMS protocol that does NOT stamp field-level uptimes (only lastUpdatedUptime)
        tel.detectedKind = .jikong
        tel.socPercent = 60
        tel.packVoltageVolts = 72.0
        tel.currentAmps = -10.0
        tel.refreshDerivedMetrics()
        tel.lastUpdatedUptime = 200.0
        // Must use new 200.0 fallback cleanly without inheriting stale 100.0 from prior Yanyang session!
        XCTAssertEqual(tel.effectiveSocUpdatedUptime, 200.0)
        XCTAssertEqual(tel.effectivePowerUpdatedUptime, 200.0)
        XCTAssertNil(tel.effectiveRemainingCapacityUpdatedUptime)
    }

    /// Round 5 Scenario 7 (NAV-11B):
    /// Real Yanyang protocol frame 85% / design=50Ah / actual=42.5Ah at t=100s ->
    /// valid protocol frame 0% / design=0 / actual=0 at t=103s (72V).
    /// Must NOT retain stale 42.5Ah (3060Wh) or judge destination reachable; 0% SOC must yield unreachable.
    /// Also verifies SOC-derived Ah never masquerades as independently measured Ah and contradictory SOC/Ah degrades conservatively.
    func testRound5_Scenario07_YanyangZeroCapacityFrameNeverRetainsStaleAhOrOptimisticReachability() {
        let driver = YanyangBMSDriver()
        var bmsTel = BMSTelemetry()
        let hub = CustomRideSessionHub()
        let bmsUUID = "11111111-2222-3333-4444-5555555555B7"
        hub.setUserConfirmedBatteryProfile(
            CustomBatteryPackProfile(nominalVoltageV: 72, chemistry: nil, cellCount: 20, capacityAh: 50, isUserConfirmed: true),
            forDeviceUUID: bmsUUID
        )
        let wall0 = Date(timeIntervalSince1970: 1_800_000_000)
        let snap = TelemetrySnapshot(speedKmh: 30, telemetrySource: .gpsIMU, bleConnected: false, isSimulated: false)
        let base = HistoricalEnergyBaseline(scope: .exactUUID, weightedWhPerKm: 30, p25WhPerKm: 28, p75WhPerKm: 32, sampleTripCount: 5, sampleDistanceKm: 50)
        let target = NavigationRouteEnergyTarget(isNavigating: true, remainingDistanceMeters: 15_000, initialRouteTotalDistanceMeters: 15_000)

        // t=100s: valid 85%, design=50Ah, actual=42.5Ah
        _ = driver.ingestNotification(Self.makeYanyangPackFrame(voltageMv: 72_000, dischargeCentiA: 1000), into: &bmsTel, now: wall0, uptime: 100.0)
        _ = driver.ingestNotification(Self.makeYanyangSocTempCapFrame(designDeciAh: 500, actualDeciAh: 425, soc: 85), into: &bmsTel, now: wall0, uptime: 100.0)
        hub.updateBMSTelemetry(bmsTel, connected: true, at: 1100.0, monotonicUptime: 100.0, connectionGeneration: 1, deviceId: bmsUUID)
        let pred100 = NavigationEnergyPredictor.predict(
            battery: hub.currentBatteryEnergyInput(snapshot: snap, atMonotonicUptime: 100.0),
            liveEnergy: LiveEnergyConsumptionInput(), baseline: base, target: target
        )
        XCTAssertTrue(pred100.isAvailable)
        XCTAssertEqual(pred100.batterySource, .yanyangBMSAh)
        XCTAssertTrue(pred100.canReachDestination)

        // t=103s: valid protocol frame with SOC=0%, design=0, actual=0
        let rZero = driver.ingestNotification(Self.makeYanyangSocTempCapFrame(designDeciAh: 0, actualDeciAh: 0, soc: 0), into: &bmsTel, now: wall0.addingTimeInterval(3), uptime: 103.0)
        XCTAssertEqual(rZero.validFrames, 1)
        XCTAssertEqual(bmsTel.socPercent, 0)
        XCTAssertNil(bmsTel.designCapacityAh)
        XCTAssertEqual(bmsTel.remainingCapacityAh ?? -1, 0.0, accuracy: 1e-6)
        XCTAssertEqual(bmsTel.remainingCapacityUpdatedUptime, 103.0)
        XCTAssertFalse(bmsTel.isRemainingCapacityDerivedFromSoc)

        hub.updateBMSTelemetry(bmsTel, connected: true, at: 1103.0, monotonicUptime: 103.0, connectionGeneration: 1, deviceId: bmsUUID)
        let input103 = hub.currentBatteryEnergyInput(snapshot: snap, atMonotonicUptime: 103.0)
        XCTAssertEqual(input103.bmsSocPercent, 0)
        XCTAssertEqual(input103.bmsRemainingAh ?? -1, 0.0, accuracy: 1e-6)
        XCTAssertNil(input103.bmsDesignAh)

        let pred103 = NavigationEnergyPredictor.predict(
            battery: input103, liveEnergy: LiveEnergyConsumptionInput(), baseline: base, target: target
        )
        XCTAssertTrue(pred103.isAvailable)
        XCTAssertEqual(pred103.batterySource, .yanyangBMSSoc)
        XCTAssertEqual(pred103.currentSocPercent ?? -1, 0.0, accuracy: 1e-4)
        XCTAssertFalse(pred103.canReachDestination, "0% SOC with 0Ah must NEVER judge destination reachable")
        XCTAssertLessThan(pred103.arrivalSocPercent ?? 1.0, 0.0, "0% SOC on 15km route must report negative arrival SOC deficit")

        // Bonus check: actualAh=0 with positive SOC=50% & designAh=50 -> SOC-derived, NOT measured Ah
        _ = driver.ingestNotification(Self.makeYanyangSocTempCapFrame(designDeciAh: 500, actualDeciAh: 0, soc: 50), into: &bmsTel, now: wall0.addingTimeInterval(5), uptime: 105.0)
        XCTAssertTrue(bmsTel.isRemainingCapacityDerivedFromSoc)
        XCTAssertNil(bmsTel.effectiveRemainingCapacityUpdatedUptime)
        hub.updateBMSTelemetry(bmsTel, connected: true, at: 1105.0, monotonicUptime: 105.0, connectionGeneration: 1, deviceId: bmsUUID)
        let input105 = hub.currentBatteryEnergyInput(snapshot: snap, atMonotonicUptime: 105.0)
        XCTAssertNil(input105.bmsRemainingAh, "SOC-derived Ah must never masquerade as independently measured Ah")
        let pred105 = NavigationEnergyPredictor.predict(battery: input105, liveEnergy: LiveEnergyConsumptionInput(), baseline: base, target: target)
        XCTAssertEqual(pred105.batterySource, .yanyangBMSSoc)

        // Bonus check: direct contradictory input (0% SOC + 42.5Ah) -> conservative unavailable, never reachable
        let contradictory = LiveBatteryEnergyInput(
            bmsConnected: true, bmsIsFresh: true, bmsSocPercent: 0,
            bmsRemainingAh: 42.5, bmsDesignAh: 50.0, bmsNominalVoltageV: 72.0,
            vehicleBleConnected: true, vehicleSocPercent: 85, vehicleConfirmedProfilePackWh: 3600
        )
        let predContra = NavigationEnergyPredictor.predict(battery: contradictory, liveEnergy: LiveEnergyConsumptionInput(), baseline: base, target: target)
        XCTAssertFalse(predContra.isAvailable, "Contradictory 0% SOC + 42.5Ah must degrade conservatively")
        XCTAssertEqual(predContra.unavailableReason, .noBatteryTelemetry)
    }

    /// Round 5 Scenario 8 (NAV-11C):
    /// Battery A (85%, gen=1) -> swap to Battery B (20%, gen=3).
    /// Late delivery of A's old telemetry, mismatched sourceDeviceUUID re-tagging, fast reconnect,
    /// same-UUID older generation, AND SmartBMSBLEClient atomic envelope generation.
    func testRound5_Scenario08_BatterySwapAtomicIdentityRejectsLateOldGenerationAndRetaggedTelemetry() {
        let hub = CustomRideSessionHub()
        let uuidA = "11111111-2222-3333-4444-5555555555AA"
        let uuidB = "11111111-2222-3333-4444-5555555555BB"
        hub.setUserConfirmedBatteryProfile(
            CustomBatteryPackProfile(nominalVoltageV: 72, chemistry: nil, cellCount: 20, capacityAh: 50, isUserConfirmed: true),
            forDeviceUUID: uuidA
        )
        hub.setUserConfirmedBatteryProfile(
            CustomBatteryPackProfile(nominalVoltageV: 72, chemistry: nil, cellCount: 20, capacityAh: 30, isUserConfirmed: true),
            forDeviceUUID: uuidB
        )
        let snap = TelemetrySnapshot(speedKmh: 30, telemetrySource: .gpsIMU, bleConnected: false, isSimulated: false)
        let base = HistoricalEnergyBaseline(scope: .exactUUID, weightedWhPerKm: 30, p25WhPerKm: 28, p75WhPerKm: 32, sampleTripCount: 5, sampleDistanceKm: 50)
        let target = NavigationRouteEnergyTarget(isNavigating: true, remainingDistanceMeters: 30_000, initialRouteTotalDistanceMeters: 30_000)

        // 1. Battery A connected (gen=1): 85% / 42.5Ah / 50Ah
        var telA = BMSTelemetry()
        telA.socPercent = 85
        telA.designCapacityAh = 50.0
        telA.remainingCapacityAh = 42.5
        telA.packVoltageVolts = 72.0
        telA.lastUpdatedUptime = 100.0
        telA.socUpdatedUptime = 100.0
        telA.remainingCapacityUpdatedUptime = 100.0
        telA.sourceDeviceUUID = uuidA
        telA.connectionGeneration = 1

        hub.updateBMSTelemetry(telA, connected: true, at: 1100.0, monotonicUptime: 100.0, connectionGeneration: 1, deviceId: uuidA)
        let predA = NavigationEnergyPredictor.predict(
            battery: hub.currentBatteryEnergyInput(snapshot: snap, atMonotonicUptime: 100.0),
            liveEnergy: LiveEnergyConsumptionInput(), baseline: base, target: target
        )
        XCTAssertTrue(predA.canReachDestination)

        // 2. Fast disconnect (gen=2) and swap to Battery B (gen=3): 20% / 6.0Ah / 30Ah
        var emptyTel = BMSTelemetry()
        emptyTel.connectionGeneration = 2
        hub.updateBMSTelemetry(emptyTel, connected: false, at: 1101.0, monotonicUptime: 101.0, connectionGeneration: 2, deviceId: nil)

        var telB = BMSTelemetry()
        telB.socPercent = 20
        telB.designCapacityAh = 30.0
        telB.remainingCapacityAh = 6.0
        telB.packVoltageVolts = 72.0
        telB.lastUpdatedUptime = 102.0
        telB.socUpdatedUptime = 102.0
        telB.remainingCapacityUpdatedUptime = 102.0
        telB.sourceDeviceUUID = uuidB
        telB.connectionGeneration = 3
        hub.updateBMSTelemetry(telB, connected: true, at: 1102.0, monotonicUptime: 102.0, connectionGeneration: 3, deviceId: uuidB)

        // 3a. Late arrival of Battery A's old gen=1 telemetry (with A's UUID) -> REJECTED
        hub.updateBMSTelemetry(telA, connected: true, at: 1103.0, monotonicUptime: 100.5, connectionGeneration: 1, deviceId: uuidA)
        // 3b. Attempt to re-tag Battery A's telemetry with Battery B's UUID at gen=3 -> REJECTED by sourceDeviceUUID mismatch!
        hub.updateBMSTelemetry(telA, connected: true, at: 1103.5, monotonicUptime: 103.0, connectionGeneration: 3, deviceId: uuidB)

        // 4. Verify Battery B is completely unpolluted (still 20% / 6.0Ah / 30Ah, cannot reach 30km)
        let inputB = hub.currentBatteryEnergyInput(snapshot: snap, atMonotonicUptime: 103.5)
        XCTAssertEqual(inputB.activeDeviceUUID, uuidB)
        XCTAssertEqual(inputB.bmsSocPercent, 20)
        XCTAssertEqual(inputB.bmsRemainingAh ?? -1, 6.0, accuracy: 1e-4)
        XCTAssertEqual(inputB.bmsDesignAh ?? -1, 30.0, accuracy: 1e-4)
        let predB = NavigationEnergyPredictor.predict(
            battery: inputB, liveEnergy: LiveEnergyConsumptionInput(), baseline: base, target: target
        )
        XCTAssertTrue(predB.isAvailable)
        XCTAssertFalse(predB.canReachDestination, "Battery B (20% / 432Wh) must not be polluted by late Battery A telemetry")

        // 5. Same UUID B rapid disconnect/reconnect (gen=4 disconnect -> gen=5 reconnect at 18%), then stale gen=3 arrives -> REJECTED
        var disc4 = BMSTelemetry(); disc4.connectionGeneration = 4
        hub.updateBMSTelemetry(disc4, connected: false, at: 1104.0, monotonicUptime: 104.0, connectionGeneration: 4, deviceId: nil)
        var telB5 = telB
        telB5.socPercent = 18
        telB5.remainingCapacityAh = 5.4
        telB5.lastUpdatedUptime = 105.0
        telB5.socUpdatedUptime = 105.0
        telB5.remainingCapacityUpdatedUptime = 105.0
        telB5.connectionGeneration = 5
        hub.updateBMSTelemetry(telB5, connected: true, at: 1105.0, monotonicUptime: 105.0, connectionGeneration: 5, deviceId: uuidB)
        // Late gen=3 packet for same UUID B arrives -> REJECTED
        hub.updateBMSTelemetry(telB, connected: true, at: 1105.5, monotonicUptime: 105.5, connectionGeneration: 3, deviceId: uuidB)
        let inputB5 = hub.currentBatteryEnergyInput(snapshot: snap, atMonotonicUptime: 105.5)
        XCTAssertEqual(inputB5.bmsSocPercent, 18)
        XCTAssertEqual(inputB5.bmsRemainingAh ?? -1, 5.4, accuracy: 1e-4)
    }

    /// Round 5 Scenario 9 (NAV-12):
    /// Production `NavigationRouteSessionCoordinator` + `GlobalNavigationEnergyOverlay`:
    /// Normal nav (session N, 20km) -> mode switch replan fails (session N preserved!) ->
    /// automatic reroute succeeds (18km remaining) -> enters `.reroutedOriginalBaselineEstimate` with 38km round-trip ("返程不足(估)").
    func testRound5_Scenario09_FailedModeSwitchPreservesSessionAndSubsequentRerouteSucceeds() {
        GlobalNavigationEnergyOverlay.resetNavigationSessionBaseline()
        GlobalNavigationEnergyOverlay.cachedBaseline = HistoricalEnergyBaseline(
            scope: .exactUUID, weightedWhPerKm: 35, p25WhPerKm: 33, p75WhPerKm: 37,
            sampleTripCount: 5, sampleDistanceKm: 50
        )
        let bat = LiveBatteryEnergyInput(
            bmsConnected: true, bmsIsFresh: true, bmsSocPercent: 30,
            bmsRemainingAh: 15, bmsDesignAh: 50, bmsNominalVoltageV: 72
        )
        let overlay = NavigationEnergyOverlayState()
        var coordinator = NavigationRouteSessionCoordinator()

        // 1. Start initial navigation (20 km) -> commits session N = 1
        let (req1, _) = coordinator.beginRouteRequest()
        let sessionN = coordinator.commitNewSession(requestID: req1)
        XCTAssertEqual(sessionN, 1)
        GlobalNavigationEnergyOverlay.beginNavigationSession(
            sessionID: sessionN!, destinationName: "机场", initialTotalDistanceMeters: 20_000
        )

        // 2. User switches travel mode -> begins async replan req2 WITHOUT changing activeSessionID
        let (req2, baseSession) = coordinator.beginRouteRequest()
        XCTAssertEqual(baseSession, 1)
        XCTAssertEqual(coordinator.activeSessionID, 1, "In-flight mode switch must NOT mutate activeSessionID")

        // 3. Mode switch replan FAILS -> coordinator keeps activeSessionID == 1, overlay keeps session 1
        XCTAssertTrue(coordinator.isCurrentRequest(req2))
        XCTAssertEqual(coordinator.activeSessionID, 1)
        XCTAssertEqual(GlobalNavigationEnergyOverlay.navSessionID, 1)
        XCTAssertFalse(GlobalNavigationEnergyOverlay.hasRerouted)

        // 4. Subsequent genuine automatic reroute triggers on preserved route and SUCCEEDS (18 km remaining)
        guard let rerouteToken = coordinator.beginRerouteRequest() else {
            return XCTFail("Expected valid reroute token for preserved session N")
        }
        XCTAssertEqual(rerouteToken.sessionID, 1)
        XCTAssertTrue(coordinator.canApplyReroute(requestID: rerouteToken.requestID, sessionID: rerouteToken.sessionID))
        GlobalNavigationEnergyOverlay.markRerouted(
            sessionID: rerouteToken.sessionID, newRouteTotalDistanceMeters: 24_000
        )
        XCTAssertTrue(GlobalNavigationEnergyOverlay.hasRerouted, "Subsequent reroute after failed mode switch MUST mark hasRerouted")

        let reroutedSnap = TelemetrySnapshot(
            speedKmh: 36, telemetrySource: .gpsIMU, isSimulated: false,
            navigation: NavigationHUDState(
                status: .navigating, destinationName: "机场", maneuver: .straight,
                instructionText: "直行", remainingDistanceMeters: 18_000,
                remainingDurationSeconds: 1800, routeProgress: 0.25
            )
        )
        let pred = overlay.evaluatePrediction(snapshot: reroutedSnap, batteryInput: bat, energyMetrics: CustomEnergyMetrics(), monotonicUptime: 400.0)
        XCTAssertEqual(pred?.roundTripMode, .reroutedOriginalBaselineEstimate)
        XCTAssertEqual(pred?.roundTripDistanceKm ?? -1, 38.0, accuracy: 1e-4)
        XCTAssertLessThan(pred?.roundTripArrivalSocPercent ?? 1.0, 0.0)
        if let pred {
            let pill = NavigationEnergyOverlayState.compactPillText(for: pred)
            XCTAssertTrue(pill.text.contains("返程不足(估)"), "Expected 返程不足(估), got \(pill.text)")
        } else {
            XCTFail("Expected non-nil prediction")
        }
        GlobalNavigationEnergyOverlay.resetNavigationSessionBaseline()
    }

    /// Round 5 Scenario 10 (NAV-12):
    /// Mode switch success, cancellation, rapid consecutive switches, late old request callback rejection,
    /// stop navigation, and same-destination restart via `NavigationRouteSessionCoordinator`.
    func testRound5_Scenario10_ModeSwitchSuccessCancelConsecutiveLateCallbackStopAndSameDestRestart() {
        GlobalNavigationEnergyOverlay.resetNavigationSessionBaseline()
        var coordinator = NavigationRouteSessionCoordinator()

        // 1. Initial session 1
        let (req1, _) = coordinator.beginRouteRequest()
        let s1 = coordinator.commitNewSession(requestID: req1)
        XCTAssertEqual(s1, 1)
        GlobalNavigationEnergyOverlay.beginNavigationSession(sessionID: s1!, destinationName: "人民广场", initialTotalDistanceMeters: 12_000)

        // 2. Rapid consecutive mode switches: req2 (cancelled/superseded) -> req3 (succeeds -> session 2)
        let (req2, _) = coordinator.beginRouteRequest()
        let (req3, _) = coordinator.beginRouteRequest()
        XCTAssertFalse(coordinator.isCurrentRequest(req2))
        XCTAssertNil(coordinator.commitNewSession(requestID: req2), "Stale req2 callback MUST be rejected")
        let s2 = coordinator.commitNewSession(requestID: req3)
        XCTAssertEqual(s2, 2)
        GlobalNavigationEnergyOverlay.beginNavigationSession(sessionID: s2!, destinationName: "人民广场", initialTotalDistanceMeters: 14_000)
        XCTAssertEqual(GlobalNavigationEnergyOverlay.navSessionID, 2)
        XCTAssertFalse(GlobalNavigationEnergyOverlay.hasRerouted)

        // 3. Old reroute bound to session 1 arrives late -> rejected by both coordinator and overlay
        XCTAssertFalse(coordinator.canApplyReroute(requestID: req2, sessionID: 1))
        GlobalNavigationEnergyOverlay.markRerouted(sessionID: 1, newRouteTotalDistanceMeters: 16_000)
        XCTAssertFalse(GlobalNavigationEnergyOverlay.hasRerouted)

        // 4. Reroute starts for session 2, then user stops navigation -> late reroute callback rejected
        let rr = coordinator.beginRerouteRequest()
        XCTAssertEqual(rr?.sessionID, 2)
        coordinator.endSession()
        GlobalNavigationEnergyOverlay.endNavigationSession()
        XCTAssertEqual(coordinator.activeSessionID, 0)
        XCTAssertFalse(coordinator.canApplyReroute(requestID: rr!.requestID, sessionID: rr!.sessionID))
        XCTAssertNil(coordinator.beginRerouteRequest())

        // 5. Restart SAME destination "人民广场" -> fresh session 3
        let (reqRestart, _) = coordinator.beginRouteRequest()
        let s3 = coordinator.commitNewSession(requestID: reqRestart)
        XCTAssertEqual(s3, 3)
        GlobalNavigationEnergyOverlay.beginNavigationSession(sessionID: s3!, destinationName: "人民广场", initialTotalDistanceMeters: 11_000)
        XCTAssertEqual(GlobalNavigationEnergyOverlay.navSessionID, 3)
        XCTAssertEqual(GlobalNavigationEnergyOverlay.initialRouteTotalDistanceMeters ?? -1, 11_000.0, accuracy: 1e-4)
        XCTAssertFalse(GlobalNavigationEnergyOverlay.hasRerouted)
        GlobalNavigationEnergyOverlay.resetNavigationSessionBaseline()
    }

    // MARK: - Round 6 Mandatory Regression Scenarios 1–2 (NAV-13) & 9–10 (NAV-15)

    /// Round 6 Scenario 1 (NAV-13 Counterexample A):
    /// Fresh Yanyang BMS online with SOC=0%, designAh=0, actualAh=0, NO nominalV (no profile, no persisted nominalV,
    /// no cell count), while Vehicle BLE is online at 85% SOC with user-confirmed 3600Wh pack.
    /// MUST NOT fall back to Vehicle BLE (3060Wh) — MUST degrade conservatively to unavailable (nil remainingWh).
    func testRound6_Scenario01_FreshZeroBmsSocWithoutNominalVoltageNeverFallsBackToVehicleBleHighSoc() {
        let hub = CustomRideSessionHub()
        let bmsUUID = "11111111-1111-1111-1111-111111111101"
        let vehUUID = "22222222-2222-2222-2222-222222222202"

        // Confirm 3600Wh pack ONLY for Vehicle BLE UUID; BMS UUID has NO profile and NO nominalV
        hub.setUserConfirmedBatteryProfile(
            CustomBatteryPackProfile(
                nominalVoltageV: 72.0,
                chemistry: nil,
                cellCount: 20,
                capacityAh: 50.0,
                isUserConfirmed: true
            ),
            forDeviceUUID: vehUUID
        )

        var bmsTel = BMSTelemetry()
        bmsTel.socPercent = 0
        bmsTel.designCapacityAh = 0.0
        bmsTel.remainingCapacityAh = 0.0
        bmsTel.lastUpdatedUptime = 100.0
        bmsTel.socUpdatedUptime = 100.0
        bmsTel.remainingCapacityUpdatedUptime = 100.0
        bmsTel.sourceDeviceUUID = bmsUUID
        bmsTel.connectionGeneration = 1
        hub.updateBMSTelemetry(bmsTel, connected: true, at: 1100.0, monotonicUptime: 100.0, connectionGeneration: 1, deviceId: bmsUUID)

        hub.updateVehicleBLEBatteryState(
            connected: true,
            deviceId: vehUUID,
            rawSocPercent: 85,
            socUpdatedUptime: 100.0
        )

        let snap = TelemetrySnapshot(speedKmh: 30, telemetrySource: .vehicleBLE, isSimulated: false)
        let input = hub.currentBatteryEnergyInput(snapshot: snap, atMonotonicUptime: 101.0)
        XCTAssertTrue(input.bmsConnected)
        XCTAssertTrue(input.bmsIsFresh)
        XCTAssertEqual(input.bmsSocPercent, 0)
        XCTAssertNil(input.bmsNominalVoltageV, "Counterexample A requires no BMS nominalV")
        XCTAssertTrue(input.vehicleBleConnected)
        XCTAssertEqual(input.vehicleSocPercent, 85)
        XCTAssertEqual(input.vehicleConfirmedProfilePackWh ?? -1, 3600.0, accuracy: 1e-4)

        let baseline = HistoricalEnergyBaseline(
            scope: .exactUUID, weightedWhPerKm: 30, p25WhPerKm: 28, p75WhPerKm: 32,
            sampleTripCount: 5, sampleDistanceKm: 50
        )
        let target = NavigationRouteEnergyTarget(
            isNavigating: true, isArrived: false, isRerouting: false, isDemoRoute: false,
            remainingDistanceMeters: 10_000, remainingDurationSeconds: 1200,
            routeTotalDistanceMeters: 10_000, initialRouteTotalDistanceMeters: 10_000,
            hasRerouted: false, trafficLightsCount: nil, travelMode: .electrobike, usedLongDistanceFallback: false
        )

        let pred = NavigationEnergyPredictor.predict(
            battery: input, liveEnergy: LiveEnergyConsumptionInput(), baseline: baseline, target: target
        )
        XCTAssertFalse(pred.isAvailable, "0% BMS SOC without determinable capacity MUST be unavailable, NEVER fall back to 3060Wh vehicle BLE")
        XCTAssertFalse(pred.canReachDestination)
        XCTAssertNil(pred.currentRemainingWh)
        XCTAssertEqual(NavigationEnergyPredictor.resolvedBatterySourceCacheKey(input), "unavailable|\(bmsUUID)")

        // Verify legitimate Vehicle BLE fallback STILL works once BMS genuinely expires (>bmsMaxAgeSec)
        let expiredInput = hub.currentBatteryEnergyInput(snapshot: snap, atMonotonicUptime: 140.0)
        XCTAssertFalse(expiredInput.bmsIsFresh)
        let expiredPred = NavigationEnergyPredictor.predict(
            battery: expiredInput, liveEnergy: LiveEnergyConsumptionInput(), baseline: baseline, target: target
        )
        XCTAssertTrue(expiredPred.isAvailable, "Expired BMS must legally fall back to fresh Vehicle BLE")
        XCTAssertEqual(expiredPred.batterySource, .vehicleBleSoc)
        XCTAssertEqual(expiredPred.currentRemainingWh ?? -1, 3060.0, accuracy: 1.0)
    }

    /// Round 6 Scenario 2 (NAV-13 Counterexample B):
    /// BMS SOC=0% + designAh=50 + remainingAh=2 + nominalV=72V MUST NOT enter Ah-priority branch
    /// to emit 144Wh and judge a short 2km trip reachable.
    /// Also verifies normal non-zero BMS (80% / 40Ah) and BMS disconnect fallback to Vehicle BLE.
    func testRound6_Scenario02_ZeroBmsSocWithSmallPositiveRemainingAhNeverEmitsOptimistic144Wh() {
        let baseline = HistoricalEnergyBaseline(
            scope: .exactUUID, weightedWhPerKm: 30, p25WhPerKm: 28, p75WhPerKm: 32,
            sampleTripCount: 5, sampleDistanceKm: 50
        )
        let shortTarget = NavigationRouteEnergyTarget(
            isNavigating: true, isArrived: false, isRerouting: false, isDemoRoute: false,
            remainingDistanceMeters: 2_000, remainingDurationSeconds: 240,
            routeTotalDistanceMeters: 2_000, initialRouteTotalDistanceMeters: 2_000,
            hasRerouted: false, trafficLightsCount: nil, travelMode: .electrobike, usedLongDistanceFallback: false
        )

        // Counterexample B: SOC=0%, designAh=50, remainingAh=2, nominalV=72V (with Vehicle BLE 85% also present)
        let contradictory = LiveBatteryEnergyInput(
            isDemoOrPreview: false,
            bmsConnected: true,
            bmsIsFresh: true,
            bmsSocPercent: 0,
            bmsRemainingAh: 2.0,
            bmsDesignAh: 50.0,
            bmsNominalVoltageV: 72.0,
            vehicleBleConnected: true,
            vehicleSocPercent: 85,
            vehicleConfirmedProfilePackWh: 3600.0
        )
        let predB = NavigationEnergyPredictor.predict(
            battery: contradictory, liveEnergy: LiveEnergyConsumptionInput(), baseline: baseline, target: shortTarget
        )
        XCTAssertFalse(predB.isAvailable, "0% SOC + 2Ah positive remainingAh must NOT output 144Wh or fall back to Vehicle BLE")
        XCTAssertFalse(predB.canReachDestination)
        XCTAssertNil(predB.currentRemainingWh)

        // True zero (SOC=0%, designAh=50, remainingAh=0, nominalV=72V): determinable capacity -> 0Wh, unreachable
        let trueZero = LiveBatteryEnergyInput(
            isDemoOrPreview: false,
            bmsConnected: true,
            bmsIsFresh: true,
            bmsSocPercent: 0,
            bmsRemainingAh: 0.0,
            bmsDesignAh: 50.0,
            bmsNominalVoltageV: 72.0,
            vehicleBleConnected: true,
            vehicleSocPercent: 85,
            vehicleConfirmedProfilePackWh: 3600.0
        )
        let predZero = NavigationEnergyPredictor.predict(
            battery: trueZero, liveEnergy: LiveEnergyConsumptionInput(), baseline: baseline, target: shortTarget
        )
        XCTAssertTrue(predZero.isAvailable)
        XCTAssertEqual(predZero.currentRemainingWh ?? -1, 0.0, accuracy: 1e-6)
        XCTAssertFalse(predZero.canReachDestination)

        // Normal non-zero BMS (80% / 40Ah / 50Ah / 72V = 2880Wh) works normally
        let normalBms = LiveBatteryEnergyInput(
            isDemoOrPreview: false,
            bmsConnected: true,
            bmsIsFresh: true,
            bmsSocPercent: 80,
            bmsRemainingAh: 40.0,
            bmsDesignAh: 50.0,
            bmsNominalVoltageV: 72.0
        )
        let predNormal = NavigationEnergyPredictor.predict(
            battery: normalBms, liveEnergy: LiveEnergyConsumptionInput(), baseline: baseline, target: shortTarget
        )
        XCTAssertTrue(predNormal.isAvailable)
        XCTAssertEqual(predNormal.batterySource, .yanyangBMSAh)
        XCTAssertEqual(predNormal.currentRemainingWh ?? -1, 2880.0, accuracy: 1.0)
        XCTAssertTrue(predNormal.canReachDestination)

        // BMS disconnected -> legitimate fallback to Vehicle BLE 85% / 3600Wh
        let bmsDisconnected = LiveBatteryEnergyInput(
            isDemoOrPreview: false,
            bmsConnected: false,
            bmsIsFresh: false,
            bmsSocPercent: nil,
            bmsRemainingAh: nil,
            bmsDesignAh: nil,
            bmsNominalVoltageV: nil,
            vehicleBleConnected: true,
            vehicleSocPercent: 85,
            vehicleConfirmedProfilePackWh: 3600.0
        )
        let predFallback = NavigationEnergyPredictor.predict(
            battery: bmsDisconnected, liveEnergy: LiveEnergyConsumptionInput(), baseline: baseline, target: shortTarget
        )
        XCTAssertTrue(predFallback.isAvailable)
        XCTAssertEqual(predFallback.batterySource, .vehicleBleSoc)
        XCTAssertEqual(predFallback.currentRemainingWh ?? -1, 3060.0, accuracy: 1.0)
    }

    /// Round 6 Scenario 9 (NAV-15):
    /// Navigating to A -> request B (in-flight) -> request C (cancels B) -> C fails ->
    /// `activeDestination` MUST remain A (NEVER B!), so a subsequent mode switch replans to A,
    /// and a subsequent automatic reroute still works on session A with 20km + 18km = 38km ("返程不足(估)").
    func testRound6_Scenario09_ConsecutiveFailedDestinationSwitchesPreserveCommittedDestinationA() {
        GlobalNavigationEnergyOverlay.resetNavigationSessionBaseline()
        let poiA = NavigationPOI(id: "poi-A", name: "目的地A", address: "A路", district: "静安", coordinate: NavigationGeoPoint(latitude: 31.23, longitude: 121.45), distanceMeters: nil)
        let poiB = NavigationPOI(id: "poi-B", name: "目的地B", address: "B路", district: "徐汇", coordinate: NavigationGeoPoint(latitude: 31.19, longitude: 121.43), distanceMeters: nil)
        let poiC = NavigationPOI(id: "poi-C", name: "目的地C", address: "C路", district: "浦东", coordinate: NavigationGeoPoint(latitude: 31.22, longitude: 121.54), distanceMeters: nil)

        var coordinator = NavigationRouteSessionCoordinator()

        // 1. Commit active navigation to A (session 1, 20 km)
        let (reqA, _) = coordinator.beginRouteRequest(destination: poiA)
        let sA = coordinator.commitNewSession(requestID: reqA)
        XCTAssertEqual(sA, 1)
        XCTAssertEqual(coordinator.activeDestination?.id, "poi-A")
        XCTAssertNil(coordinator.planningDestination)
        GlobalNavigationEnergyOverlay.beginNavigationSession(sessionID: sA!, destinationName: poiA.name, initialTotalDistanceMeters: 20_000)

        // 2. User requests B (does NOT complete) -> activeDestination MUST remain A!
        let (reqB, baseB) = coordinator.beginRouteRequest(destination: poiB)
        XCTAssertEqual(baseB, 1)
        XCTAssertEqual(coordinator.activeDestination?.id, "poi-A", "In-flight B must NOT mutate activeDestination")
        XCTAssertEqual(coordinator.planningDestination?.id, "poi-B")

        // 3. User requests C (supersedes/cancels B) -> activeDestination MUST STILL remain A!
        let (reqC, baseC) = coordinator.beginRouteRequest(destination: poiC)
        XCTAssertEqual(baseC, 1)
        XCTAssertEqual(coordinator.activeDestination?.id, "poi-A")
        XCTAssertEqual(coordinator.planningDestination?.id, "poi-C")

        // 3a. Cancelled B callback arrives -> ignored because reqB is no longer current
        let outB = coordinator.failOrCancelRouteRequest(requestID: reqB)
        XCTAssertFalse(outB.isCurrentRequest)
        XCTAssertEqual(outB.activeDestination?.id, "poi-A")

        // 4. C fails -> current request fails, planning cleared, activeDestination MUST stay A (NOT B!)
        let outC = coordinator.failOrCancelRouteRequest(requestID: reqC)
        XCTAssertTrue(outC.isCurrentRequest)
        XCTAssertTrue(outC.hasActiveSession)
        XCTAssertEqual(outC.activeDestination?.id, "poi-A", "Failed C MUST preserve committed destination A, never uncommitted B")
        XCTAssertEqual(coordinator.activeDestination?.id, "poi-A")
        XCTAssertNil(coordinator.planningDestination)
        XCTAssertEqual(coordinator.activeSessionID, 1)

        // 5. User switches travel mode -> controller reads coordinator.activeDestination -> replans to A!
        let modeSwitchTarget = coordinator.activeDestination
        XCTAssertEqual(modeSwitchTarget?.id, "poi-A")

        // 6. Subsequent automatic reroute on A succeeds (18 km remaining) -> 38 km round-trip estimate ("返程不足(估)")
        let rr = coordinator.beginRerouteRequest()
        XCTAssertEqual(rr?.sessionID, 1)
        XCTAssertTrue(coordinator.canApplyReroute(requestID: rr!.requestID, sessionID: rr!.sessionID))
        GlobalNavigationEnergyOverlay.markRerouted(sessionID: rr!.sessionID, newRouteTotalDistanceMeters: 22_000)
        XCTAssertTrue(GlobalNavigationEnergyOverlay.hasRerouted)
        XCTAssertEqual(GlobalNavigationEnergyOverlay.initialRouteTotalDistanceMeters ?? -1, 20_000, accuracy: 1e-4)

        GlobalNavigationEnergyOverlay.cachedBaseline = HistoricalEnergyBaseline(
            scope: .exactUUID, weightedWhPerKm: 35, p25WhPerKm: 33, p75WhPerKm: 37,
            sampleTripCount: 5, sampleDistanceKm: 50
        )
        let bat = LiveBatteryEnergyInput(
            bmsConnected: true, bmsIsFresh: true, bmsSocPercent: 30,
            bmsRemainingAh: 15, bmsDesignAh: 50, bmsNominalVoltageV: 72
        )
        let overlay = NavigationEnergyOverlayState()
        let reroutedSnap = TelemetrySnapshot(
            speedKmh: 36, telemetrySource: .gpsIMU, isSimulated: false,
            navigation: NavigationHUDState(
                status: .navigating, destinationName: poiA.name, maneuver: .straight,
                instructionText: "直行", remainingDistanceMeters: 18_000,
                remainingDurationSeconds: 1800, routeProgress: 0.2
            )
        )
        let pred = overlay.evaluatePrediction(snapshot: reroutedSnap, batteryInput: bat, energyMetrics: CustomEnergyMetrics(), monotonicUptime: 500.0)
        XCTAssertEqual(pred?.roundTripMode, .reroutedOriginalBaselineEstimate)
        XCTAssertEqual(pred?.roundTripDistanceKm ?? -1, 38.0, accuracy: 1e-4)
        XCTAssertTrue(NavigationEnergyOverlayState.compactPillText(for: pred!).text.contains("返程不足(估)"))
        GlobalNavigationEnergyOverlay.resetNavigationSessionBaseline()
    }

    /// Round 6 Scenario 10 (NAV-15):
    /// Consecutive A -> B -> C requests covering success, cancellation, late old callback rejection,
    /// engine status recovery from `.planning` back to `.navigating`, stop navigation, and restart.
    func testRound6_Scenario10_ConsecutiveRequestsSuccessCancelLateCallbackStopAndEngineHudRecovery() {
        let poiA = NavigationPOI(id: "pA", name: "A站", address: "", district: "", coordinate: NavigationGeoPoint(latitude: 31.20, longitude: 121.40), distanceMeters: nil)
        let poiB = NavigationPOI(id: "pB", name: "B站", address: "", district: "", coordinate: NavigationGeoPoint(latitude: 31.21, longitude: 121.41), distanceMeters: nil)
        let poiC = NavigationPOI(id: "pC", name: "C站", address: "", district: "", coordinate: NavigationGeoPoint(latitude: 31.22, longitude: 121.42), distanceMeters: nil)

        var coordinator = NavigationRouteSessionCoordinator()
        let engine = CyclingNavigationEngine()
        let routeA = NavigationRoute(
            travelMode: .electrobike,
            origin: NavigationGeoPoint(latitude: 31.19, longitude: 121.39),
            destination: poiA.coordinate,
            destinationName: poiA.name,
            totalDistanceMeters: 5_000,
            totalDurationSeconds: 600,
            steps: [
                NavigationRouteStep(
                    instruction: "沿主路直行",
                    roadName: "主路",
                    orientation: "北",
                    distanceMeters: 5_000,
                    durationSeconds: 600,
                    maneuver: .straight,
                    rawAction: "直行",
                    polyline: [
                        NavigationGeoPoint(latitude: 31.19, longitude: 121.39),
                        poiA.coordinate
                    ]
                )
            ]
        )

        // 1. Commit A (session 1) & start engine on route A
        let sA = coordinator.commitImmediateSession(destination: poiA)
        XCTAssertEqual(sA, 1)
        engine.startRoute(routeA, at: 10.0, isReroute: false)
        XCTAssertEqual(engine.currentStatus, .navigating)

        // 2. Request B -> engine enters .planning -> cancel B -> engine MUST recover to .navigating (NOT stuck in .planning!)
        let (reqB, _) = coordinator.beginRouteRequest(destination: poiB)
        engine.markPlanning(destinationName: poiB.name, mode: .electrobike)
        XCTAssertEqual(engine.currentStatus, .planning)
        let cancelB = coordinator.failOrCancelRouteRequest(requestID: reqB)
        XCTAssertTrue(cancelB.isCurrentRequest)
        XCTAssertTrue(cancelB.hasActiveSession)
        XCTAssertEqual(cancelB.activeDestination?.id, "pA")
        engine.markPlanningFailed()
        XCTAssertEqual(engine.currentStatus, .navigating, "Cancelling B while A is active must recover engine from .planning back to .navigating")

        // 3. Request B2, then supersede with C; B2 arrives late -> rejected; C succeeds -> commits session 2 with destination C
        let (reqB2, _) = coordinator.beginRouteRequest(destination: poiB)
        let (reqC, _) = coordinator.beginRouteRequest(destination: poiC)
        XCTAssertNil(coordinator.commitNewSession(requestID: reqB2), "Late superseded B2 must be rejected")
        XCTAssertEqual(coordinator.activeDestination?.id, "pA")

        let sC = coordinator.commitNewSession(requestID: reqC)
        XCTAssertEqual(sC, 2)
        XCTAssertEqual(coordinator.activeDestination?.id, "pC")
        XCTAssertNil(coordinator.planningDestination)

        // 4. Stop navigation -> clears session, activeDestination, planningDestination
        coordinator.endSession()
        engine.stopNavigation()
        XCTAssertEqual(coordinator.activeSessionID, 0)
        XCTAssertNil(coordinator.activeDestination)
        XCTAssertNil(coordinator.planningDestination)
        XCTAssertEqual(engine.currentStatus, .idle)

        // 5. Restart same destination C -> fresh session 3
        let (reqRestart, _) = coordinator.beginRouteRequest(destination: poiC)
        let sRestart = coordinator.commitNewSession(requestID: reqRestart)
        XCTAssertEqual(sRestart, 3)
        XCTAssertEqual(coordinator.activeDestination?.id, "pC")
    }

    // MARK: - Round 7 Mandatory Regressions (NAV-18)

    /// Round 7 Scenario 7 (NAV-18):
    /// Active 20 km route to A; rider has traveled 15 km (remaining = 5 km, progress = 75%).
    /// New route switch fails OR is cancelled -> restored production HUD MUST show ~5 km remaining,
    /// ~75% progress, and ~25% remaining duration (NEVER reset to 20 km totalDistanceMeters!).
    func testRound7_Scenario07_FailedOrCancelledRouteSwitchRestoresReal5km75PctHUDNot20kmTotal() {
        let baseLat = 31.2300
        let baseLon = 121.4700
        let mPerDegLat = 111_195.0
        // Straight 20 km north route: generate WGS-84 points and convert to GCJ-02 for the route polyline
        let wgsPts: [NavigationGeoPoint] = (0...200).map { i in
            NavigationGeoPoint(latitude: baseLat + Double(i) * 100.0 / mPerDegLat, longitude: baseLon)
        }
        let gcjPts: [NavigationGeoPoint] = wgsPts.map { GeoCoordMath.wgs84ToGcj02($0) }
        let routeA = NavigationRoute(
            travelMode: .electrobike,
            origin: gcjPts.first!,
            destination: gcjPts.last!,
            destinationName: "目的地A",
            totalDistanceMeters: 20_000.0,
            totalDurationSeconds: 2_000.0,
            steps: [
                NavigationRouteStep(
                    instruction: "沿主干道向北直行",
                    roadName: "世纪大道",
                    orientation: "北",
                    distanceMeters: 20_000.0,
                    durationSeconds: 2_000.0,
                    maneuver: .straight,
                    rawAction: "直行",
                    polyline: gcjPts
                )
            ]
        )
        let poiA = NavigationPOI(id: "pA", name: "目的地A", address: "", district: "", coordinate: gcjPts.last!, distanceMeters: nil)
        let poiB = NavigationPOI(id: "pB", name: "目的地B", address: "", district: "", coordinate: NavigationGeoPoint(latitude: 31.35, longitude: 121.55), distanceMeters: nil)

        var coordinator = NavigationRouteSessionCoordinator()
        let engine = CyclingNavigationEngine()

        // 1. Start active navigation to A
        let (reqA, _) = coordinator.beginRouteRequest(destination: poiA)
        let sessionA = coordinator.commitNewSession(requestID: reqA)
        XCTAssertEqual(sessionA, 1)
        engine.startRoute(routeA, at: 10.0, isReroute: false)

        // 2. Advance rider 15 km along route A
        let liveOut = engine.update(
            wgs84Point: wgsPts[150],
            gpsAccuracyMeters: 5.0,
            headingDegrees: 0.0,
            speedKmh: 36.0,
            uptime: 20.0,
            fixUptime: 20.0
        )
        XCTAssertEqual(liveOut.hudState.status, .navigating)
        XCTAssertEqual(liveOut.hudState.remainingDistanceMeters, 5_000.0, accuracy: 120.0)
        XCTAssertEqual(liveOut.hudState.routeProgress, 0.75, accuracy: 0.02)

        // 3. Switch to B -> enters planning -> planning fails
        let (reqB, _) = coordinator.beginRouteRequest(destination: poiB)
        engine.markPlanning(destinationName: poiB.name, mode: .motorcycle)
        let failOutcome = coordinator.failOrCancelRouteRequest(requestID: reqB)
        engine.markPlanningFailed()
        let restoredOnFail = NavigationRouteSessionCoordinator.resolveHUDStateAfterPlanningEnded(
            outcome: failOutcome,
            engineRestoredHUD: engine.currentActiveNavigationHUDState(),
            fallbackMode: .motorcycle,
            isCancellation: false
        )
        let hudFail = try! XCTUnwrap(restoredOnFail)
        XCTAssertEqual(hudFail.status, .navigating)
        XCTAssertEqual(hudFail.destinationName, "目的地A")
        XCTAssertEqual(hudFail.travelMode, .electrobike)
        XCTAssertEqual(hudFail.remainingDistanceMeters, 5_000.0, accuracy: 120.0, "MUST restore ~5km remaining, NEVER 20km total")
        XCTAssertEqual(hudFail.routeProgress, 0.75, accuracy: 0.02, "MUST restore ~75% progress")
        XCTAssertEqual(hudFail.remainingDurationSeconds, 500.0, accuracy: 25.0, "MUST restore ~500s remaining duration")

        // 4. Switch to B again -> cancelled -> restored HUD must ALSO show ~5 km / 75%
        let (reqCancel, _) = coordinator.beginRouteRequest(destination: poiB)
        engine.markPlanning(destinationName: poiB.name, mode: .electrobike)
        let cancelOutcome = coordinator.failOrCancelRouteRequest(requestID: reqCancel)
        engine.markPlanningFailed()
        let hudCancel = try! XCTUnwrap(NavigationRouteSessionCoordinator.resolveHUDStateAfterPlanningEnded(
            outcome: cancelOutcome,
            engineRestoredHUD: engine.currentActiveNavigationHUDState(),
            fallbackMode: .electrobike,
            isCancellation: true
        ))
        XCTAssertEqual(hudCancel.status, .navigating)
        XCTAssertEqual(hudCancel.remainingDistanceMeters, 5_000.0, accuracy: 120.0)
        XCTAssertEqual(hudCancel.routeProgress, 0.75, accuracy: 0.02)
    }

    /// Round 7 Scenario 8 (NAV-18):
    /// Consecutive A -> B -> C requests, forward progress on A while C is planning (must NOT regress progress),
    /// late callback rejection, stopNavigation preventing stale restore, and same-name restart.
    func testRound7_Scenario08_ConsecutiveRequestsForwardProgressDuringPlanningStopAndSameNameRestart() {
        let baseLat = 31.2300
        let baseLon = 121.4700
        let mPerDegLat = 111_195.0
        let wgsPts: [NavigationGeoPoint] = (0...200).map { i in
            NavigationGeoPoint(latitude: baseLat + Double(i) * 100.0 / mPerDegLat, longitude: baseLon)
        }
        let gcjPts: [NavigationGeoPoint] = wgsPts.map { GeoCoordMath.wgs84ToGcj02($0) }
        let routeA = NavigationRoute(
            travelMode: .electrobike,
            origin: gcjPts.first!,
            destination: gcjPts.last!,
            destinationName: "目的地A",
            totalDistanceMeters: 20_000.0,
            totalDurationSeconds: 2_000.0,
            steps: [
                NavigationRouteStep(
                    instruction: "直行", roadName: "主路", orientation: "北",
                    distanceMeters: 20_000.0, durationSeconds: 2_000.0, maneuver: .straight, rawAction: "直行", polyline: gcjPts
                )
            ]
        )
        let poiA = NavigationPOI(id: "pA", name: "目的地A", address: "", district: "", coordinate: gcjPts.last!, distanceMeters: nil)
        let poiB = NavigationPOI(id: "pB", name: "目的地B", address: "", district: "", coordinate: NavigationGeoPoint(latitude: 31.35, longitude: 121.55), distanceMeters: nil)
        let poiC = NavigationPOI(id: "pC", name: "目的地C", address: "", district: "", coordinate: NavigationGeoPoint(latitude: 31.40, longitude: 121.60), distanceMeters: nil)

        var coordinator = NavigationRouteSessionCoordinator()
        let engine = CyclingNavigationEngine()

        let (reqA, _) = coordinator.beginRouteRequest(destination: poiA)
        _ = coordinator.commitNewSession(requestID: reqA)
        engine.startRoute(routeA, at: 10.0, isReroute: false)

        // Advance to 15 km (5 km left)
        _ = engine.update(
            wgs84Point: wgsPts[150],
            gpsAccuracyMeters: 5.0, headingDegrees: 0.0, speedKmh: 36.0, uptime: 20.0, fixUptime: 20.0
        )

        // Consecutive B then C (B is superseded before finishing)
        let (reqB, _) = coordinator.beginRouteRequest(destination: poiB)
        engine.markPlanning(destinationName: poiB.name, mode: .electrobike)
        let (reqC, _) = coordinator.beginRouteRequest(destination: poiC)
        engine.markPlanning(destinationName: poiC.name, mode: .electrobike)

        // While C is planning, rider advances further on route A to 16 km (4 km left, 80% progress)
        _ = engine.update(
            wgs84Point: wgsPts[160],
            gpsAccuracyMeters: 5.0, headingDegrees: 0.0, speedKmh: 36.0, uptime: 30.0, fixUptime: 30.0
        )

        // Late B cancellation is ignored
        let lateB = coordinator.failOrCancelRouteRequest(requestID: reqB)
        XCTAssertFalse(lateB.isCurrentRequest)
        XCTAssertNil(NavigationRouteSessionCoordinator.resolveHUDStateAfterPlanningEnded(
            outcome: lateB, engineRestoredHUD: engine.currentActiveNavigationHUDState(), fallbackMode: .electrobike, isCancellation: true
        ))

        // C fails -> restores A at LATEST 4 km remaining / 80% progress (no regression to 5 km, no B planning state!)
        let failC = coordinator.failOrCancelRouteRequest(requestID: reqC)
        engine.markPlanningFailed()
        let restored = try! XCTUnwrap(NavigationRouteSessionCoordinator.resolveHUDStateAfterPlanningEnded(
            outcome: failC, engineRestoredHUD: engine.currentActiveNavigationHUDState(), fallbackMode: .electrobike, isCancellation: false
        ))
        XCTAssertEqual(restored.destinationName, "目的地A")
        XCTAssertEqual(restored.remainingDistanceMeters, 4_000.0, accuracy: 120.0, "Must preserve forward progress made during planning")
        XCTAssertEqual(restored.routeProgress, 0.80, accuracy: 0.02)

        // Start D then stopNavigation -> late D failure MUST NOT restore HUD
        let (reqD, _) = coordinator.beginRouteRequest(destination: poiB)
        coordinator.endSession()
        engine.stopNavigation()
        let lateD = coordinator.failOrCancelRouteRequest(requestID: reqD)
        XCTAssertFalse(lateD.isCurrentRequest)
        XCTAssertNil(NavigationRouteSessionCoordinator.resolveHUDStateAfterPlanningEnded(
            outcome: lateD, engineRestoredHUD: engine.currentActiveNavigationHUDState(), fallbackMode: .electrobike, isCancellation: false
        ))

        // Same-name restart to A gets a brand-new sessionID
        let (reqRestart, _) = coordinator.beginRouteRequest(destination: poiA)
        let restartedID = coordinator.commitNewSession(requestID: reqRestart)
        XCTAssertEqual(restartedID, 2)
        XCTAssertEqual(coordinator.activeDestination?.name, "目的地A")
    }

    // MARK: - Real-Device Fixes Regression Tests (15S Yanyang BMS / 15s SOC Window / NAV Diag Log)

    func testYanyang15SCellSpecResolvesNominalVoltageFromBatteryTypeAndProfileOverrides() {
        let driver = YanyangBMSDriver()
        let hub = CustomRideSessionHub()
        let uuidLfp = "15151515-0000-4000-8000-000000000001"
        let uuidNcm = "15151515-0000-4000-8000-000000000002"
        let wall0 = Date(timeIntervalSince1970: 1_800_000_000)
        let snap = TelemetrySnapshot(speedKmh: 25, telemetrySource: .gpsIMU, bleConnected: false, isSimulated: false)
        let base = HistoricalEnergyBaseline(scope: .exactUUID, weightedWhPerKm: 30, p25WhPerKm: 28, p75WhPerKm: 32, sampleTripCount: 5, sampleDistanceKm: 50)
        let target = NavigationRouteEnergyTarget(isNavigating: true, remainingDistanceMeters: 10_000, initialRouteTotalDistanceMeters: 10_000)

        // Helper to build a 15S Yanyang pack frame with explicit batteryType (per heltecmodbus.py: 0 = Ternary Lithium, 1 = LFP)
        func makePack15S(batteryType: UInt8, voltageMv: UInt32) -> Data {
            var payload = [UInt8](repeating: 0, count: 12)
            payload[0] = 15 // 15S
            payload[1] = batteryType
            payload[2] = UInt8(voltageMv & 0xFF)
            payload[3] = UInt8((voltageMv >> 8) & 0xFF)
            payload[4] = UInt8((voltageMv >> 16) & 0xFF)
            payload[5] = UInt8((voltageMv >> 24) & 0xFF)
            let cur = UInt32(bitPattern: Int32(1000))
            payload[6] = UInt8(cur & 0xFF)
            payload[7] = UInt8((cur >> 8) & 0xFF)
            payload[8] = UInt8((cur >> 16) & 0xFF)
            payload[9] = UInt8((cur >> 24) & 0xFF)
            return Self.makeYanyangModbusReply(payload: payload)
        }

        // 1. 15S LFP (batteryType=1) without any per-UUID user profile -> 15 * 3.2V = 48V
        var telLfp = BMSTelemetry()
        _ = driver.ingestNotification(makePack15S(batteryType: 1, voltageMv: 49_500), into: &telLfp, now: wall0, uptime: 100.0)
        _ = driver.ingestNotification(Self.makeYanyangSocTempCapFrame(designDeciAh: 500, actualDeciAh: 400, soc: 80), into: &telLfp, now: wall0, uptime: 100.0)
        XCTAssertEqual(telLfp.cellCount, 15)
        XCTAssertEqual(telLfp.batteryChemistry, .lfp)
        hub.updateBMSTelemetry(telLfp, connected: true, at: 1100.0, monotonicUptime: 100.0, deviceId: uuidLfp)

        let inLfp = hub.currentBatteryEnergyInput(snapshot: snap, atMonotonicUptime: 101.0)
        XCTAssertEqual(inLfp.bmsNominalVoltageV ?? -1, 48.0, accuracy: 1e-4)
        let predLfp = NavigationEnergyPredictor.predict(battery: inLfp, liveEnergy: LiveEnergyConsumptionInput(), baseline: base, target: target)
        XCTAssertTrue(predLfp.isAvailable)
        XCTAssertEqual(predLfp.batterySource, .yanyangBMSAh)

        // 2. 15S Ternary Lithium (batteryType=0) without any per-UUID user profile -> exact 15 * 3.65V = 54.75V (no snapping to 60V)
        var telNcm = BMSTelemetry()
        _ = driver.ingestNotification(makePack15S(batteryType: 0, voltageMv: 56_000), into: &telNcm, now: wall0, uptime: 110.0)
        _ = driver.ingestNotification(Self.makeYanyangSocTempCapFrame(designDeciAh: 500, actualDeciAh: 400, soc: 80), into: &telNcm, now: wall0, uptime: 110.0)
        XCTAssertEqual(telNcm.batteryChemistry, .ternaryLithium)
        hub.updateBMSTelemetry(telNcm, connected: true, at: 1110.0, monotonicUptime: 110.0, deviceId: uuidNcm)

        let inNcm = hub.currentBatteryEnergyInput(snapshot: snap, atMonotonicUptime: 111.0)
        XCTAssertEqual(inNcm.bmsNominalVoltageV ?? -1, 54.75, accuracy: 1e-4)
        let predNcm = NavigationEnergyPredictor.predict(battery: inNcm, liveEnergy: LiveEnergyConsumptionInput(), baseline: base, target: target)
        XCTAssertTrue(predNcm.isAvailable)
        XCTAssertEqual(predNcm.batterySource, .yanyangBMSAh)
        XCTAssertEqual(predNcm.packTotalWh ?? -1, 50.0 * 54.75, accuracy: 1e-3)
        XCTAssertEqual(predNcm.currentRemainingWh ?? -1, 40.0 * 54.75, accuracy: 1e-3)

        // 2b. General statistics tier-snapping helper remains untouched (15S NCM -> 60V)
        XCTAssertEqual(CustomRideSessionHub.nominalVoltageForSpec(cellCount: 15, chemistry: .ternaryLithium) ?? -1, 60.0, accuracy: 1e-4)

        // 2c. User-confirmed (cellCount=15, chemistry=.ternaryLithium) without explicit nominalVoltageV still uses exact 54.75V for nav energy
        hub.setUserConfirmedBatteryProfile(
            CustomBatteryPackProfile(nominalVoltageV: nil, chemistry: .ternaryLithium, cellCount: 15, capacityAh: 50.0, isUserConfirmed: true),
            forDeviceUUID: uuidNcm
        )
        let inSpecProfile = hub.currentBatteryEnergyInput(snapshot: snap, atMonotonicUptime: 111.5)
        XCTAssertEqual(inSpecProfile.bmsNominalVoltageV ?? -1, 54.75, accuracy: 1e-4)
        XCTAssertEqual(inSpecProfile.bmsConfirmedProfilePackWh ?? -1, 50.0 * 54.75, accuracy: 1e-3)

        // 3. Explicit user-confirmed nominalVoltageV overrides exact cell-spec voltage
        hub.setUserConfirmedBatteryProfile(
            CustomBatteryPackProfile(nominalVoltageV: 52.0, chemistry: .ternaryLithium, cellCount: 15, capacityAh: 50.0, isUserConfirmed: true),
            forDeviceUUID: uuidNcm
        )
        let inOverride = hub.currentBatteryEnergyInput(snapshot: snap, atMonotonicUptime: 112.0)
        XCTAssertEqual(inOverride.bmsNominalVoltageV ?? -1, 52.0, accuracy: 1e-4)

        // 4. clearLiveReadings clears batteryChemistry
        telLfp.clearLiveReadings()
        XCTAssertNil(telLfp.batteryChemistry)
    }

    func testBmsSoc15sFreshnessWindowDoesNotRelax5sPowerIntegrationGate() {
        let driver = YanyangBMSDriver()
        var bmsTel = BMSTelemetry()
        let hub = CustomRideSessionHub()
        let bmsUUID = "15151515-0000-4000-8000-000000000009"
        let wall0 = Date(timeIntervalSince1970: 1_800_000_000)

        hub.setUserConfirmedBatteryProfile(
            CustomBatteryPackProfile(nominalVoltageV: 72.0, chemistry: .ternaryLithium, cellCount: 20, capacityAh: 50.0, isUserConfirmed: true),
            forDeviceUUID: bmsUUID
        )

        // Receive pack (power) + socTempCap at t=100s
        _ = driver.ingestNotification(Self.makeYanyangPackFrame(cells: 20, voltageMv: 72_000, dischargeCentiA: 1500), into: &bmsTel, now: wall0, uptime: 100.0)
        _ = driver.ingestNotification(Self.makeYanyangSocTempCapFrame(designDeciAh: 500, actualDeciAh: 400, soc: 80), into: &bmsTel, now: wall0, uptime: 100.0)
        hub.updateBMSTelemetry(bmsTel, connected: true, at: 1100.0, monotonicUptime: 100.0, deviceId: bmsUUID)

        // Start session at t=100s, ingest sample at t=101s (fresh BMS power 1080W)
        let snapMoving = TelemetrySnapshot(speedKmh: 30, hasGPSFix: true, telemetrySource: .gpsIMU, bleConnected: false, isSimulated: false)
        _ = hub.ingestTelemetry(LiveRideTelemetryInput(
            snapshot: snapMoving, monotonicUptimeSec: 100.0, wallTimestampSec: 1100.0,
            isStreaming: true, isLiveSession: true, gpsSpeedValid: true, gpsAgeSeconds: 0.2,
            deviceId: bmsUUID, bmsConnected: true, onlineBMSDeviceUUID: bmsUUID
        ))
        let m101 = hub.ingestTelemetry(LiveRideTelemetryInput(
            snapshot: snapMoving, monotonicUptimeSec: 101.0, wallTimestampSec: 1101.0,
            isStreaming: true, isLiveSession: true, gpsSpeedValid: true, gpsAgeSeconds: 0.2,
            deviceId: bmsUUID, bmsConnected: true, onlineBMSDeviceUUID: bmsUUID
        ))
        XCTAssertGreaterThan(m101.consumedWh, 0.2)

        // At t=108s (8s since last BMS frame: > 5s power gate, <= 15s SOC/Ah gate):
        // 1. Power/general BMS freshness (`currentBMSState`) MUST be false (5s gate preserved)
        XCTAssertFalse(hub.currentBMSState(atMonotonicUptime: 108.0).connected)
        // 2. Energy integration at t=108s..109s MUST NOT integrate stale 1080W BMS power
        _ = hub.ingestTelemetry(LiveRideTelemetryInput(
            snapshot: snapMoving, monotonicUptimeSec: 108.0, wallTimestampSec: 1108.0,
            isStreaming: true, isLiveSession: true, gpsSpeedValid: true, gpsAgeSeconds: 0.2,
            deviceId: bmsUUID, bmsConnected: true, onlineBMSDeviceUUID: bmsUUID
        ))
        let m109 = hub.ingestTelemetry(LiveRideTelemetryInput(
            snapshot: snapMoving, monotonicUptimeSec: 109.0, wallTimestampSec: 1109.0,
            isStreaming: true, isLiveSession: true, gpsSpeedValid: true, gpsAgeSeconds: 0.2,
            deviceId: bmsUUID, bmsConnected: true, onlineBMSDeviceUUID: bmsUUID
        ))
        XCTAssertEqual(m109.consumedWh, m101.consumedWh, accuracy: 1e-6, "Stale >5s BMS power must NEVER be integrated")

        // 3. Arrival SOC input at t=108s MUST still be fresh (8s <= 15s)
        let input108 = hub.currentBatteryEnergyInput(snapshot: snapMoving, atMonotonicUptime: 108.0)
        XCTAssertTrue(input108.bmsIsFresh)
        XCTAssertEqual(input108.bmsSocPercent, 80)
        XCTAssertEqual(input108.bmsRemainingAh ?? -1, 40.0, accuracy: 1e-3)

        // 4. At t=116s (16s > 15s): Arrival SOC input MUST expire
        let input116 = hub.currentBatteryEnergyInput(snapshot: snapMoving, atMonotonicUptime: 116.0)
        XCTAssertFalse(input116.bmsIsFresh)
        XCTAssertNil(input116.bmsSocPercent)
        XCTAssertNil(input116.bmsRemainingAh)
    }

    func testNavigationEnergyOverlayDiagnosticLogRateLimitingAndReasonChange() {
        GlobalNavigationEnergyOverlay.resetNavigationSessionBaseline()
        defer {
            GlobalNavigationEnergyOverlay.onDiagnosticLog = nil
            GlobalNavigationEnergyOverlay.resetNavigationSessionBaseline()
        }

        final class LogCollector: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [String] = []
            func append(_ msg: String) { lock.withLock { items.append(msg) } }
            var snapshot: [String] { lock.withLock { items } }
        }
        let collector = LogCollector()
        GlobalNavigationEnergyOverlay.onDiagnosticLog = { msg in
            collector.append(msg)
        }
        GlobalNavigationEnergyOverlay.cachedBaseline = HistoricalEnergyBaseline(
            scope: .exactUUID, weightedWhPerKm: 30, p25WhPerKm: 28, p75WhPerKm: 32,
            sampleTripCount: 5, sampleDistanceKm: 50
        )
        GlobalNavigationEnergyOverlay.beginNavigationSession(sessionID: 501, destinationName: "虹桥站", initialTotalDistanceMeters: 10_000)

        let overlay = NavigationEnergyOverlayState()
        let navSnap = TelemetrySnapshot(
            speedKmh: 20, telemetrySource: .gpsIMU, isSimulated: false,
            navigation: NavigationHUDState(
                status: .navigating, destinationName: "虹桥站", maneuver: .straight,
                instructionText: "直行", remainingDistanceMeters: 10_000,
                remainingDurationSeconds: 1200, routeProgress: 0.0
            )
        )
        let metrics = CustomEnergyMetrics(windowDistanceKm: 1.25)

        // 1. First unavailable (.noBatteryTelemetry) at t=100s -> emits diagnostic log immediately
        let noBat = LiveBatteryEnergyInput(bmsConnected: true, bmsIsFresh: false)
        _ = overlay.evaluatePrediction(snapshot: navSnap, batteryInput: noBat, energyMetrics: metrics, monotonicUptime: 100.0)
        XCTAssertEqual(collector.snapshot.count, 1)
        XCTAssertTrue(collector.snapshot[0].contains("unavailableReason=no_battery_telemetry"))
        XCTAssertTrue(collector.snapshot[0].contains("bmsConnected=true"))
        XCTAssertTrue(collector.snapshot[0].contains("bmsIsFresh=false"))
        XCTAssertTrue(collector.snapshot[0].contains("baselineScope=exact_uuid"))
        XCTAssertTrue(collector.snapshot[0].contains("rollingWindowKm=1.25"))

        // 2. Same reason at t=105s (5s < 15s) -> rate-limited, no new log
        _ = overlay.evaluatePrediction(snapshot: navSnap, batteryInput: noBat, energyMetrics: metrics, monotonicUptime: 105.0)
        XCTAssertEqual(collector.snapshot.count, 1)

        // 3. Same reason at t=116s (16s >= 15s) -> emits again
        _ = overlay.evaluatePrediction(snapshot: navSnap, batteryInput: noBat, energyMetrics: metrics, monotonicUptime: 116.0)
        XCTAssertEqual(collector.snapshot.count, 2)

        // 4. Reason changes at t=119s (3s after 116s: past 2s smoother throttle, still inside 15s diag rate-limit) -> emits immediately
        let missingCap = LiveBatteryEnergyInput(bmsConnected: true, bmsIsFresh: true, bmsSocPercent: 80, bmsRemainingAh: nil, bmsDesignAh: nil, bmsNominalVoltageV: nil)
        let pred4 = overlay.evaluatePrediction(snapshot: navSnap, batteryInput: missingCap, energyMetrics: metrics, monotonicUptime: 119.0)
        XCTAssertEqual(pred4?.unavailableReason, .missingBatteryCapacity)
        XCTAssertEqual(collector.snapshot.count, 3, "pred4=\(String(describing: pred4?.unavailableReason)) logs=\(collector.snapshot)")
        XCTAssertTrue(collector.snapshot.last?.contains("unavailableReason=missing_battery_capacity") == true)
        XCTAssertTrue(collector.snapshot.last?.contains("bmsSoc=80") == true)

        // 5. Prediction becomes available at t=122s -> no error log, resets lastDiagReason; subsequent unavailable at t=125s logs immediately
        let fullBat = LiveBatteryEnergyInput(bmsConnected: true, bmsIsFresh: true, bmsSocPercent: 80, bmsRemainingAh: 40, bmsDesignAh: 50, bmsNominalVoltageV: 48)
        let okPred = overlay.evaluatePrediction(snapshot: navSnap, batteryInput: fullBat, energyMetrics: metrics, monotonicUptime: 122.0)
        XCTAssertEqual(okPred?.isAvailable, true)
        XCTAssertEqual(collector.snapshot.count, 3)

        _ = overlay.evaluatePrediction(snapshot: navSnap, batteryInput: missingCap, energyMetrics: metrics, monotonicUptime: 125.0)
        XCTAssertEqual(collector.snapshot.count, 4)
    }

    func testBackgroundGPSWatchdogDetectsDegradedAndStaleFixesWithoutStationaryRestart() {
        var wd = BackgroundGPSWatchdogState()
        wd.reset(at: 100.0)

        // 1. Continuous 50m fixes (valid <=65m, NOT nav-usable >35m) while stationary -> never restarts
        for step in stride(from: 105.0, through: 135.0, by: 5.0) {
            wd.recordLocationCallback(receivedAt: step, accuracyMeters: 50.0, fixAgeSeconds: 0.4)
            let d = wd.evaluate(
                at: step,
                backgroundLocationEnabled: true,
                isLocationUpdating: true,
                isNavigationActive: true,
                isVehicleMoving: false
            )
            XCTAssertFalse(d.shouldRestartLocation)
            XCTAssertNil(d.diagnosticLog)
        }
        XCTAssertEqual(wd.lastSystemCallbackUptime, 135.0, accuracy: 1e-4)
        XCTAssertEqual(wd.lastValidFixUptime, 135.0, accuracy: 1e-4)
        XCTAssertEqual(wd.lastNavUsableFixUptime, 100.0, accuracy: 1e-4)

        // 2. Vehicle starts moving continuously while still only receiving 50m fixes -> restarts after 10s moving sustain
        wd.recordLocationCallback(receivedAt: 140.0, accuracyMeters: 50.0, fixAgeSeconds: 0.4)
        let dStartMove = wd.evaluate(at: 140.0, backgroundLocationEnabled: true, isLocationUpdating: true, isNavigationActive: true, isVehicleMoving: true)
        XCTAssertFalse(dStartMove.shouldRestartLocation)

        wd.recordLocationCallback(receivedAt: 145.0, accuracyMeters: 50.0, fixAgeSeconds: 0.4)
        let dMidMove = wd.evaluate(at: 145.0, backgroundLocationEnabled: true, isLocationUpdating: true, isNavigationActive: true, isVehicleMoving: true)
        XCTAssertFalse(dMidMove.shouldRestartLocation)

        wd.recordLocationCallback(receivedAt: 150.0, accuracyMeters: 50.0, fixAgeSeconds: 0.4)
        let dTrigger50m = wd.evaluate(at: 150.0, backgroundLocationEnabled: true, isLocationUpdating: true, isNavigationActive: true, isVehicleMoving: true)
        XCTAssertTrue(dTrigger50m.shouldRestartLocation)
        XCTAssertEqual(dTrigger50m.stallReason, .degradedAccuracyForNav)
        XCTAssertTrue(dTrigger50m.diagnosticLog?.contains("精度不足导航门槛") == true)

        // 3. Within 30s restart cooldown: does not restart again, but logs rate-limited after 15s
        wd.recordLocationCallback(receivedAt: 166.0, accuracyMeters: 50.0, fixAgeSeconds: 0.4)
        _ = wd.evaluate(at: 160.0, backgroundLocationEnabled: true, isLocationUpdating: true, isNavigationActive: true, isVehicleMoving: true)
        let dCooldown = wd.evaluate(at: 166.0, backgroundLocationEnabled: true, isLocationUpdating: true, isNavigationActive: true, isVehicleMoving: true)
        XCTAssertFalse(dCooldown.shouldRestartLocation)
        XCTAssertEqual(dCooldown.stallReason, .degradedAccuracyForNav)
        XCTAssertTrue(dCooldown.diagnosticLog?.contains("冷却中暂不重启") == true)

        // 4. Fresh nav-usable fix (acc=12m, age=0.3s) clears stall state completely
        wd.recordLocationCallback(receivedAt: 170.0, accuracyMeters: 12.0, fixAgeSeconds: 0.3)
        XCTAssertEqual(wd.lastNavUsableFixUptime, 170.0, accuracy: 1e-4)
        let dRecovered = wd.evaluate(at: 170.0, backgroundLocationEnabled: true, isLocationUpdating: true, isNavigationActive: true, isVehicleMoving: true)
        XCTAssertFalse(dRecovered.shouldRestartLocation)
        XCTAssertNil(dRecovered.stallReason)

        // 5. Continuous stale fixes (acc=10m, fixAge=8.0s > 5s) while moving -> classifies .staleFixAgeForNav & restarts after cooldown
        for t in stride(from: 186.0, through: 196.0, by: 5.0) {
            wd.recordLocationCallback(receivedAt: t, accuracyMeters: 10.0, fixAgeSeconds: 8.0)
            let d = wd.evaluate(at: t, backgroundLocationEnabled: true, isLocationUpdating: true, isNavigationActive: true, isVehicleMoving: true)
            if t < 196.0 {
                XCTAssertFalse(d.shouldRestartLocation)
            } else {
                XCTAssertTrue(d.shouldRestartLocation)
                XCTAssertEqual(d.stallReason, .staleFixAgeForNav)
                XCTAssertTrue(d.diagnosticLog?.contains("持续过期定位") == true)
            }
        }
    }

    // MARK: - P1 Decoupled Background Navigation & Watchdog Speed Regression Tests

    private static func makeStraightTestRoute() -> NavigationRoute {
        // ~1.0 km straight eastbound route in GCJ-02 near Shanghai
        let p0 = NavigationGeoPoint(latitude: 31.2300, longitude: 121.4700)
        let p1 = NavigationGeoPoint(latitude: 31.2300, longitude: 121.4750)
        let p2 = NavigationGeoPoint(latitude: 31.2300, longitude: 121.4805)
        let step1 = NavigationRouteStep(
            instruction: "沿测试路向东骑行 475 米后左转",
            roadName: "测试路",
            orientation: "东",
            distanceMeters: 475,
            durationSeconds: 110,
            maneuver: .left,
            rawAction: "左转",
            polyline: [p0, p1]
        )
        let step2 = NavigationRouteStep(
            instruction: "继续骑行 525 米到达目的地",
            roadName: "终点路",
            orientation: "东",
            distanceMeters: 525,
            durationSeconds: 120,
            maneuver: .arrive,
            rawAction: "到达目的地",
            polyline: [p1, p2]
        )
        return NavigationRoute(
            travelMode: .electrobike,
            origin: p0,
            destination: p2,
            destinationName: "测试终点",
            totalDistanceMeters: 1000,
            totalDurationSeconds: 230,
            steps: [step1, step2]
        )
    }

    private static func gcjToApproxWgs(_ gcj: NavigationGeoPoint) -> NavigationGeoPoint {
        // Invert wgs84ToGcj02 with 2 fixed-point iterations (< 0.1m error)
        var wgs = gcj
        for _ in 0..<3 {
            let mapped = GeoCoordMath.wgs84ToGcj02(wgs)
            wgs = NavigationGeoPoint(
                latitude: wgs.latitude - (mapped.latitude - gcj.latitude),
                longitude: wgs.longitude - (mapped.longitude - gcj.longitude)
            )
        }
        return wgs
    }

    /// Regression 1: Confirm navigation -> lock screen for 40s (render paused, 1Hz background compute,
    /// zero tile requests) -> vehicle unlock auto-cast resumes render without double-consuming fix
    /// or re-emitting voice/reroute/arrival.
    func testDecoupledNav_ConfirmThenLockScreen40sThenAutoCastResumeNoDoubleConsume() {
        let engine = CyclingNavigationEngine()
        let route = Self.makeStraightTestRoute()
        engine.startRoute(route, at: 100.0, isReroute: false)

        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            var tileCalls = 0
            var logs: [String] = []
            func incTile() { lock.withLock { tileCalls += 1 } }
            func addLog(_ m: String) { lock.withLock { logs.append(m) } }
        }
        let counter = Counter()
        let driver = DecoupledNavigationDriver(navEngine: engine) { msg in counter.addLog(msg) }
        var voicePlanner = VoiceAnnouncementPlanner()
        voicePlanner.beginRoute()

        var lastFixPt = Self.gcjToApproxWgs(route.origin)
        var lastFixUptime = 100.0
        var voiceCueCount = 0

        // 40 seconds of locked-screen 1 Hz background navigation (t = 101...140)
        for sec in 1...40 {
            let t = 100.0 + Double(sec)
            let lng = 121.4700 + Double(sec) * 0.00008 // ~305m along step 1
            lastFixPt = Self.gcjToApproxWgs(NavigationGeoPoint(latitude: 31.2300, longitude: lng))
            lastFixUptime = t
            let res = driver.step(
                input: DecoupledNavigationDriver.StepInput(
                    mode: .backgroundLowFreq,
                    wgs84Point: lastFixPt,
                    gpsAccuracyMeters: 8.0,
                    headingDegrees: 90.0,
                    speedKmh: 25.0,
                    uptimeSec: t,
                    fixUptimeSec: lastFixUptime,
                    hasValidCourse: true
                )
            ) { _ in
                counter.incTile()
                return nil
            }
            XCTAssertTrue(res.consumedFreshFix)
            XCTAssertFalse(res.duplicateFixSkipped)
            XCTAssertFalse(res.arrived)
            XCTAssertNil(res.rerouteOriginGcj)
            if voicePlanner.plan(hud: res.updateOutput.hudState, now: t) != nil {
                voiceCueCount += 1
            }
        }

        // Zero tile requests during 40s background compute, and route genuinely progressed
        XCTAssertEqual(counter.tileCalls, 0)
        XCTAssertEqual(driver.diagnostics().backgroundComputeTicks, 40)
        XCTAssertGreaterThan(voiceCueCount, 0)

        // Vehicle unlocks & auto-cast resumes rendering at t=140.1 with the SAME GPS fix timestamp
        let resumeSameFix = driver.step(
            input: DecoupledNavigationDriver.StepInput(
                mode: .renderAttached,
                wgs84Point: lastFixPt,
                gpsAccuracyMeters: 8.0,
                headingDegrees: 90.0,
                speedKmh: 25.0,
                uptimeSec: 140.1,
                fixUptimeSec: lastFixUptime,
                hasValidCourse: true
            )
        ) { _ in
            counter.incTile()
            return nil
        }
        XCTAssertFalse(resumeSameFix.consumedFreshFix)
        XCTAssertTrue(resumeSameFix.duplicateFixSkipped)
        XCTAssertFalse(resumeSameFix.shouldPublishHud)
        XCTAssertNil(resumeSameFix.rerouteOriginGcj)
        XCTAssertNil(voicePlanner.plan(hud: resumeSameFix.updateOutput.hudState, now: 140.1))
        XCTAssertEqual(counter.tileCalls, 1)
    }

    /// Regression 2: Mid-ride stream disconnect -> continuous movement & off-route reroute in 1Hz
    /// background compute -> resume cast without duplicate reroute or voice announcement.
    func testDecoupledNav_MidRideDisconnectOffRouteRerouteThenResumeCastNoDuplicates() {
        let engine = CyclingNavigationEngine()
        let route = Self.makeStraightTestRoute()
        engine.startRoute(route, at: 200.0, isReroute: false)

        final class TileCounter: @unchecked Sendable {
            private let lock = NSLock()
            var count = 0
            func inc() { lock.withLock { count += 1 } }
        }
        let tiles = TileCounter()
        let driver = DecoupledNavigationDriver(navEngine: engine)
        var voicePlanner = VoiceAnnouncementPlanner()
        voicePlanner.beginRoute()

        // 1. On-route while rendering is attached (t=201..203)
        for sec in 1...3 {
            let t = 200.0 + Double(sec)
            let pt = Self.gcjToApproxWgs(NavigationGeoPoint(latitude: 31.2300, longitude: 121.4700 + Double(sec) * 0.0001))
            let res = driver.step(
                input: DecoupledNavigationDriver.StepInput(
                    mode: .renderAttached,
                    wgs84Point: pt,
                    gpsAccuracyMeters: 6.0,
                    headingDegrees: 90.0,
                    speedKmh: 22.0,
                    uptimeSec: t,
                    fixUptimeSec: t,
                    hasValidCourse: true
                )
            ) { _ in
                tiles.inc()
                return nil
            }
            XCTAssertNil(res.rerouteOriginGcj)
        }
        let tilesBeforeDisconnect = tiles.count
        XCTAssertEqual(tilesBeforeDisconnect, 3)

        // 2. Stream disconnects -> switches to 1Hz background compute; rider veers ~110m north (off-route > 45m)
        var rerouteTriggers = 0
        var rerouteVoiceAnnouncements = 0
        var lastOffRoutePt = Self.gcjToApproxWgs(NavigationGeoPoint(latitude: 31.2310, longitude: 121.4705))
        var lastOffRouteUptime = 204.0

        for sec in 4...10 {
            let t = 200.0 + Double(sec)
            lastOffRoutePt = Self.gcjToApproxWgs(NavigationGeoPoint(latitude: 31.2310, longitude: 121.4703 + Double(sec) * 0.0001))
            lastOffRouteUptime = t
            let res = driver.step(
                input: DecoupledNavigationDriver.StepInput(
                    mode: .backgroundLowFreq,
                    wgs84Point: lastOffRoutePt,
                    gpsAccuracyMeters: 8.0,
                    headingDegrees: 0.0,
                    speedKmh: 24.0,
                    uptimeSec: t,
                    fixUptimeSec: t,
                    hasValidCourse: true
                )
            ) { _ in
                tiles.inc()
                return nil
            }
            if res.rerouteOriginGcj != nil {
                rerouteTriggers += 1
            }
            if let cue = voicePlanner.plan(hud: res.updateOutput.hudState, now: t),
               cue.text.contains("偏航") {
                rerouteVoiceAnnouncements += 1
            }
        }
        XCTAssertEqual(tiles.count, tilesBeforeDisconnect, "Background compute must never request map tiles")
        XCTAssertEqual(rerouteTriggers, 1, "Off-route must trigger reroute exactly once in background")
        XCTAssertEqual(rerouteVoiceAnnouncements, 1, "Reroute voice cue must announce once in background")

        // 3. Cast resumes immediately with same GPS fix -> must NOT duplicate reroute or voice
        let resumeRes = driver.step(
            input: DecoupledNavigationDriver.StepInput(
                mode: .renderAttached,
                wgs84Point: lastOffRoutePt,
                gpsAccuracyMeters: 8.0,
                headingDegrees: 0.0,
                speedKmh: 24.0,
                uptimeSec: 210.2,
                fixUptimeSec: lastOffRouteUptime,
                hasValidCourse: true
            )
        ) { _ in
            tiles.inc()
            return nil
        }
        XCTAssertTrue(resumeRes.duplicateFixSkipped)
        XCTAssertNil(resumeRes.rerouteOriginGcj)
        XCTAssertNil(voicePlanner.plan(hud: resumeRes.updateOutput.hudState, now: 210.2))
    }

    /// Regression 3 & 4: Independent telemetry arbitration feeds GPS watchdog without rendering:
    /// - Continuous fresh BLE 30 km/h + GPS stall > 25s -> triggers self-heal restart.
    /// - Stationary, stale BLE, stopped navigation, and resumed fresh fix -> never false-triggers.
    func testIndependentTelemetrySpeedArbitrationDrivesGPSWatchdogWithoutFalseTriggers() {
        var wd = BackgroundGPSWatchdogState()
        wd.reset(at: 100.0)
        var speedHist: [Double] = []
        var lastHistAt: TimeInterval = 0

        func resolveWatchdogMoving(
            now: TimeInterval,
            bleConnected: Bool,
            bleSpeedKmh: Double?,
            bleSpeedUpdatedAt: TimeInterval?,
            gpsValid: Bool,
            gpsSpeedKmh: Double,
            gpsAgeSec: TimeInterval?
        ) -> Bool {
            var bleTel = VehicleBLETelemetry()
            bleTel.speedKmh = bleSpeedKmh
            bleTel.lastSpeedUpdatedUptime = bleSpeedUpdatedAt
            let baseSnap = TelemetrySnapshot(
                speedKmh: gpsSpeedKmh,
                gpsAccuracyMeters: gpsValid ? 10.0 : -1.0,
                hasGPSFix: gpsValid,
                telemetrySource: .gpsIMU
            )
            let arb = TelemetrySourceArbiter.merge(
                baseGpsSnapshot: baseSnap,
                nowUptime: now,
                preferNinebotBLE: true,
                ninebotConnected: bleConnected,
                ninebotTelemetry: bleTel,
                ninebotSpeedHz: 5.0,
                controllerEnabled: false,
                useControllerSpeed: false,
                controllerConnected: false,
                controllerTelemetry: ExternalControllerTelemetry(),
                controllerSpeedHz: 0,
                speedHistory: &speedHist,
                lastHistoryUptime: &lastHistAt
            )
            let snap = arb.snapshot
            let speed: Double?
            switch snap.telemetrySource {
            case .vehicleBLE, .externalController:
                speed = snap.speedKmh.isFinite ? max(0.0, snap.speedKmh) : nil
            case .gpsIMU:
                if gpsValid, let age = gpsAgeSec, age <= 3.0 {
                    speed = max(0.0, snap.speedKmh)
                } else {
                    speed = nil
                }
            case .demo:
                speed = nil
            }
            return (speed ?? 0.0) >= 3.0
        }

        // Case A: Render paused, fresh BLE 30 km/h continuously, GPS stalled > 25s -> triggers self-heal
        var triggeredAt: TimeInterval? = nil
        for sec in stride(from: 5.0, through: 30.0, by: 5.0) {
            let t = 100.0 + sec
            let moving = resolveWatchdogMoving(
                now: t,
                bleConnected: true,
                bleSpeedKmh: 30.0,
                bleSpeedUpdatedAt: t - 0.2,
                gpsValid: false,
                gpsSpeedKmh: 0.0,
                gpsAgeSec: sec
            )
            XCTAssertTrue(moving)
            let d = wd.evaluate(
                at: t,
                backgroundLocationEnabled: true,
                isLocationUpdating: true,
                isNavigationActive: true,
                isVehicleMoving: moving
            )
            if d.shouldRestartLocation {
                triggeredAt = t
                XCTAssertEqual(d.stallReason, .noSystemCallback)
                break
            }
        }
        XCTAssertNotNil(triggeredAt, "BLE 30 km/h with >25s GPS stall must trigger watchdog self-heal")

        // Case B: Stationary (BLE 0 km/h) -> never triggers
        var wdStationary = BackgroundGPSWatchdogState()
        wdStationary.reset(at: 200.0)
        for sec in stride(from: 5.0, through: 40.0, by: 5.0) {
            let t = 200.0 + sec
            let moving = resolveWatchdogMoving(
                now: t, bleConnected: true, bleSpeedKmh: 0.0, bleSpeedUpdatedAt: t - 0.1,
                gpsValid: false, gpsSpeedKmh: 0.0, gpsAgeSec: sec
            )
            XCTAssertFalse(moving)
            let d = wdStationary.evaluate(at: t, backgroundLocationEnabled: true, isLocationUpdating: true, isNavigationActive: true, isVehicleMoving: moving)
            XCTAssertFalse(d.shouldRestartLocation)
        }

        // Case C: Stale BLE (last update 10s ago > BLE freshness gate) + stale GPS -> arbiter falls back and watchdog does NOT false-trigger
        var wdStaleBLE = BackgroundGPSWatchdogState()
        wdStaleBLE.reset(at: 300.0)
        for sec in stride(from: 10.0, through: 45.0, by: 5.0) {
            let t = 300.0 + sec
            let moving = resolveWatchdogMoving(
                now: t, bleConnected: true, bleSpeedKmh: 30.0, bleSpeedUpdatedAt: 295.0,
                gpsValid: false, gpsSpeedKmh: 18.0, gpsAgeSec: sec
            )
            XCTAssertFalse(moving, "Stale BLE + stale GPS must never be treated as moving")
            let d = wdStaleBLE.evaluate(at: t, backgroundLocationEnabled: true, isLocationUpdating: true, isNavigationActive: true, isVehicleMoving: moving)
            XCTAssertFalse(d.shouldRestartLocation)
        }

        // Case D: Stopped navigation (non-background) + fresh cast resume -> never false-triggers
        var wdStopped = BackgroundGPSWatchdogState()
        wdStopped.reset(at: 400.0)
        let dStopped = wdStopped.evaluate(at: 440.0, backgroundLocationEnabled: false, isLocationUpdating: true, isNavigationActive: false, isVehicleMoving: true)
        XCTAssertFalse(dStopped.shouldRestartLocation)

        wdStopped.recordLocationCallback(receivedAt: 441.0, accuracyMeters: 10.0, fixAgeSeconds: 0.2)
        let dResumed = wdStopped.evaluate(at: 441.0, backgroundLocationEnabled: true, isLocationUpdating: true, isNavigationActive: true, isVehicleMoving: true)
        XCTAssertFalse(dResumed.shouldRestartLocation)
        XCTAssertNil(dResumed.stallReason)
    }
}

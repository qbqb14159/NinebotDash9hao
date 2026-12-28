import Foundation
import XCTest
@testable import NinebotDashCore

final class EnergyCredibilityTests: XCTestCase {

    func testYanyangPollSchedulerTieredCadenceAndFallbackRecovery() {
        var scheduler = YanyangPollScheduler()

        // Initially pack is due immediately
        let p0 = scheduler.nextPollPlan(now: 100.0, isMoving: true)
        XCTAssertEqual(p0.group, .pack)
        XCTAssertEqual(p0.delaySec, 0.0, accuracy: 0.001)
        XCTAssertFalse(p0.isFallbackDegraded)

        // Seed all groups at t=100
        for group in YanyangPollGroup.allCases {
            scheduler.recordSuccess(group: group, now: 100.0)
        }

        // Moving: pack interval is 0.6s
        let pWait = scheduler.nextPollPlan(now: 100.2, isMoving: true)
        XCTAssertEqual(pWait.group, .pack)
        XCTAssertEqual(pWait.delaySec, 0.4, accuracy: 0.001)

        let pMovingDue = scheduler.nextPollPlan(now: 100.6, isMoving: true)
        XCTAssertEqual(pMovingDue.group, .pack)
        XCTAssertEqual(pMovingDue.delaySec, 0.0, accuracy: 0.001)

        // Idle: pack interval relaxes to 1.5s
        let pIdleWait = scheduler.nextPollPlan(now: 100.8, isMoving: false)
        XCTAssertEqual(pIdleWait.group, .pack)
        XCTAssertEqual(pIdleWait.delaySec, 0.7, accuracy: 0.001)

        let pIdleDue = scheduler.nextPollPlan(now: 101.5, isMoving: false)
        XCTAssertEqual(pIdleDue.group, .pack)
        XCTAssertEqual(pIdleDue.delaySec, 0.0, accuracy: 0.001)

        // Medium frame (`socTempCap` every 4.0s) interleaves when pack was just updated
        scheduler.recordSuccess(group: .pack, now: 104.0)
        let pSoc = scheduler.nextPollPlan(now: 104.1, isMoving: true)
        XCTAssertEqual(pSoc.group, .socTempCap)
        XCTAssertEqual(pSoc.delaySec, 0.0, accuracy: 0.001)
        scheduler.recordSuccess(group: .socTempCap, now: 104.1)

        // Slow metadata (`cells` / `statusFault` / `balancing` every 10.0s)
        scheduler.recordSuccess(group: .pack, now: 110.0)
        scheduler.recordSuccess(group: .socTempCap, now: 109.0)
        let pCells = scheduler.nextPollPlan(now: 110.1, isMoving: true)
        XCTAssertEqual(pCells.group, .cells)
        XCTAssertEqual(pCells.delaySec, 0.0, accuracy: 0.001)
        scheduler.recordSuccess(group: .cells, now: 110.1)

        let pStatus = scheduler.nextPollPlan(now: 110.2, isMoving: true)
        XCTAssertEqual(pStatus.group, .statusFault)
        scheduler.recordSuccess(group: .statusFault, now: 110.2)

        let pBal = scheduler.nextPollPlan(now: 110.3, isMoving: true)
        XCTAssertEqual(pBal.group, .balancing)
        scheduler.recordSuccess(group: .balancing, now: 110.3)

        // Consecutive 3 timeouts trigger fallback degradation (2.0s pack interval)
        scheduler.recordTimeout(now: 111.0)
        scheduler.recordTimeout(now: 112.5)
        XCTAssertFalse(scheduler.isFallbackDegraded)
        scheduler.recordTimeout(now: 114.0)
        XCTAssertTrue(scheduler.isFallbackDegraded)
        XCTAssertEqual(scheduler.effectivePackIntervalSec(isMoving: true), 2.0, accuracy: 0.001)

        // Consecutive 2 successes recover from degraded fallback back to 0.6s moving cadence
        scheduler.recordSuccess(group: .pack, now: 116.0)
        XCTAssertTrue(scheduler.isFallbackDegraded)
        scheduler.recordSuccess(group: .pack, now: 118.0)
        XCTAssertFalse(scheduler.isFallbackDegraded)
        XCTAssertEqual(scheduler.effectivePackIntervalSec(isMoving: true), 0.6, accuracy: 0.001)
    }

    func testYanyangIdleCellSlotsRespectPackAndDueMetadata() {
        var scheduler = YanyangPollScheduler()
        for group in YanyangPollGroup.allCases { scheduler.recordSuccess(group: group, now: 0) }
        scheduler.recordSuccess(group: .pack, now: 1.75)
        XCTAssertGreaterThan(scheduler.nextPollPlan(now: 1.99, isMoving: true).delaySec, 0)
        XCTAssertEqual(scheduler.nextPollPlan(now: 2, isMoving: true).group, .cells)
        XCTAssertGreaterThan(scheduler.nextPollPlan(now: 2, isMoving: false).delaySec, 0)
        XCTAssertEqual(scheduler.nextPollPlan(now: 2.21, isMoving: true).group, .pack)
        scheduler.recordSuccess(group: .pack, now: 3.8)
        XCTAssertEqual(scheduler.nextPollPlan(now: 4, isMoving: true).group, .socTempCap)
        scheduler.recordSuccess(group: .pack, now: 10)
        scheduler.recordSuccess(group: .socTempCap, now: 10)
        scheduler.recordSuccess(group: .cells, now: 7)
        XCTAssertEqual(scheduler.nextPollPlan(now: 10.1, isMoving: true).group, .statusFault)
        scheduler.recordSuccess(group: .statusFault, now: 10.1)
        XCTAssertEqual(scheduler.nextPollPlan(now: 10.2, isMoving: true).group, .balancing)
    }

    func testYanyangCellBackoffCountsFailedRequestsAndRecoversOnlyOnCells() {
        var scheduler = YanyangPollScheduler()
        func canPollCells(at time: TimeInterval) -> Bool {
            for group in YanyangPollGroup.allCases where group != .cells {
                scheduler.recordSuccess(group: group, now: time)
            }
            let plan = scheduler.nextPollPlan(now: time, isMoving: true)
            return plan.group == .cells && plan.delaySec == 0
        }
        scheduler.recordAttempt(group: .cells, now: 0)
        scheduler.recordProtocolError()
        scheduler.recordTimeout(now: 1.5)
        XCTAssertFalse(canPollCells(at: 3))
        XCTAssertTrue(canPollCells(at: 5))
        scheduler.recordAttempt(group: .cells, now: 5)
        scheduler.recordTimeout(now: 6.5)
        XCTAssertFalse(canPollCells(at: 11))
        XCTAssertTrue(canPollCells(at: 15))
        scheduler.recordSuccess(group: .cells, now: 15)
        XCTAssertFalse(canPollCells(at: 21))
        scheduler.recordSuccess(group: .cells, now: 25)
        XCTAssertFalse(canPollCells(at: 28))
        XCTAssertTrue(canPollCells(at: 30))
        scheduler.recordSuccess(group: .cells, now: 30)
        XCTAssertFalse(canPollCells(at: 33))
        scheduler.recordSuccess(group: .cells, now: 35)
        XCTAssertTrue(canPollCells(at: 37))

        scheduler.recordTimeout(now: 38)
        scheduler.reset()
        scheduler.recordSuccess(group: .cells, now: 40)
        XCTAssertTrue(canPollCells(at: 42))
    }

    func testCellDeltaCachedTrackSamplesAndLegacyJSON() throws {
        let hub = CustomRideSessionHub(config: CustomRideSessionConfig(bmsMaxAgeSec: 5))
        var snapshot = TelemetrySnapshot()
        snapshot.telemetrySource = .vehicleBLE
        snapshot.bleConnected = true
        snapshot.speedKmh = 30
        var telemetry = BMSTelemetry()
        telemetry.packVoltageVolts = 72
        telemetry.deltaCellMillivolts = 60
        let base = 1_800_000_000.25
        for tick in 0...3 {
            let uptime = 100 + Double(tick)
            let wall = base + Double(tick)
            telemetry.lastUpdatedUptime = uptime
            telemetry.powerUpdatedUptime = uptime
            if tick == 0 || tick == 2 { telemetry.cellDeltaSampleTimestamp = wall }
            if tick == 3 { telemetry.cellDeltaSampleTimestamp = nil }
            hub.updateBMSTelemetry(telemetry, connected: true, at: wall, monotonicUptime: uptime)
            _ = hub.ingestTelemetry(LiveRideTelemetryInput(
                snapshot: snapshot, monotonicUptimeSec: uptime, wallTimestampSec: wall, isStreaming: true
            ))
        }
        let points = try XCTUnwrap(hub.captureActiveDraftSnapshot()).unflushedTrackPoints.map(\.point)
        let data = try JSONEncoder().encode(points)
        let restored = try JSONDecoder().decode([TripTrackPoint].self, from: data)
        XCTAssertEqual(restored.map(\.cellDeltaMv), [60, 60, 60, 60])
        XCTAssertEqual(restored.map(\.cellDeltaSampleTimestamp), [base, base, base + 2, nil])
        let legacy = Data(#"{"timestamp":1,"latitude":0,"longitude":0,"altitudeMeters":0,"speedKmh":10,"cellDeltaMv":60}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(TripTrackPoint.self, from: legacy).cellDeltaSampleTimestamp)
    }

    func testTrapezoidalEnergyIntegrationCases() {
        // 1. Constant discharge: 1800W for 2s -> 1.0 Wh
        let steady = EnergyCredibilityPolicy.trapezoidalEnergyWh(prevPowerW: 1800.0, currentPowerW: 1800.0, dtSec: 2.0)
        XCTAssertEqual(steady.dischargeWh, 1.0, accuracy: 1e-9)
        XCTAssertEqual(steady.regenWh, 0.0, accuracy: 1e-9)

        // 2. Linear acceleration ramp: 0W -> 3600W over 2s -> avg 1800W * 2s / 3600 = 1.0 Wh
        let ramp = EnergyCredibilityPolicy.trapezoidalEnergyWh(prevPowerW: 0.0, currentPowerW: 3600.0, dtSec: 2.0)
        XCTAssertEqual(ramp.dischargeWh, 1.0, accuracy: 1e-9)
        XCTAssertEqual(ramp.regenWh, 0.0, accuracy: 1e-9)

        // 3. Zero-crossing discharge -> regen: +3600W -> -1800W over 3s
        //    zero crossing at dt1 = 2.0s (discharge = 0.5 * 3600 * 2 / 3600 = 1.0 Wh)
        //    remaining dt2 = 1.0s (regen = 0.5 * 1800 * 1 / 3600 = 0.25 Wh)
        let cross = EnergyCredibilityPolicy.trapezoidalEnergyWh(prevPowerW: 3600.0, currentPowerW: -1800.0, dtSec: 3.0)
        XCTAssertEqual(cross.dischargeWh, 1.0, accuracy: 1e-9)
        XCTAssertEqual(cross.regenWh, 0.25, accuracy: 1e-9)

        // 4. Pure regen: -900W -> -2700W over 2s -> avg 1800W * 2 / 3600 = 1.0 Wh regen
        let regen = EnergyCredibilityPolicy.trapezoidalEnergyWh(prevPowerW: -900.0, currentPowerW: -2700.0, dtSec: 2.0)
        XCTAssertEqual(regen.dischargeWh, 0.0, accuracy: 1e-9)
        XCTAssertEqual(regen.regenWh, 1.0, accuracy: 1e-9)

        // 5. dt clamp at maxIntegrationDtSec (3.0s)
        let clamped = EnergyCredibilityPolicy.trapezoidalEnergyWh(prevPowerW: 3600.0, currentPowerW: 3600.0, dtSec: 10.0)
        XCTAssertEqual(clamped.dischargeWh, 3.0, accuracy: 1e-9)

        // 6. Invalid inputs return (0, 0)
        let nanStep = EnergyCredibilityPolicy.trapezoidalEnergyWh(prevPowerW: .nan, currentPowerW: 1000.0, dtSec: 1.0)
        XCTAssertEqual(nanStep.dischargeWh, 0.0, accuracy: 1e-9)
        XCTAssertEqual(nanStep.regenWh, 0.0, accuracy: 1e-9)

        let zeroDt = EnergyCredibilityPolicy.trapezoidalEnergyWh(prevPowerW: 1000.0, currentPowerW: 1000.0, dtSec: 0.0)
        XCTAssertEqual(zeroDt.dischargeWh, 0.0, accuracy: 1e-9)
    }

    func testCoulombCounterCrossCheck() {
        // Normal consumption: 40.0 Ah -> 38.0 Ah at 72V = 144 Wh; integrated 151.2 Wh (+5%)
        let normal = EnergyCredibilityPolicy.coulombCounterCrossCheck(
            startRemainingAh: 40.0,
            endRemainingAh: 38.0,
            avgVoltageV: 72.0,
            integratedNetWh: 151.2
        )
        XCTAssertNotNil(normal)
        XCTAssertEqual(normal?.consumedAhDelta ?? 0, 2.0, accuracy: 1e-9)
        XCTAssertEqual(normal?.estimatedWh ?? 0, 144.0, accuracy: 1e-9)
        XCTAssertEqual(normal?.deviationPercent ?? 0, 5.0, accuracy: 1e-6)

        // Net regen (remaining Ah increased): 38.0 Ah -> 39.0 Ah at 72V = -72 Wh
        let netRegen = EnergyCredibilityPolicy.coulombCounterCrossCheck(
            startRemainingAh: 38.0,
            endRemainingAh: 39.0,
            avgVoltageV: 72.0,
            integratedNetWh: -72.0
        )
        XCTAssertNotNil(netRegen)
        XCTAssertEqual(netRegen?.consumedAhDelta ?? 0, -1.0, accuracy: 1e-9)
        XCTAssertEqual(netRegen?.estimatedWh ?? 0, -72.0, accuracy: 1e-9)
        XCTAssertEqual(netRegen?.deviationPercent ?? 99, 0.0, accuracy: 1e-6)

        // Missing Ah or invalid voltage returns nil
        XCTAssertNil(EnergyCredibilityPolicy.coulombCounterCrossCheck(
            startRemainingAh: nil,
            endRemainingAh: 38.0,
            avgVoltageV: 72.0,
            integratedNetWh: 100.0
        ))
        XCTAssertNil(EnergyCredibilityPolicy.coulombCounterCrossCheck(
            startRemainingAh: 40.0,
            endRemainingAh: 38.0,
            avgVoltageV: 5.0,
            integratedNetWh: 100.0
        ))
    }

    func testCustomRideSessionHubTrapezoidalFreshnessAndCoulombTracking() {
        let hub = CustomRideSessionHub(
            config: CustomRideSessionConfig(bmsMaxAgeSec: 5.0)
        )

        // Start session at t=100 with 0W, BMS 40.0 Ah @ 72V
        var bms = BMSTelemetry()
        bms.packVoltageVolts = 72.0
        bms.remainingCapacityAh = 40.0
        bms.dischargePowerWatts = 0.0
        bms.lastUpdatedUptime = 100.0
        bms.powerUpdatedUptime = 100.0
        hub.updateBMSTelemetry(bms, connected: true, at: 100.0, monotonicUptime: 100.0)

        var snap = TelemetrySnapshot()
        snap.telemetrySource = .vehicleBLE
        snap.bleConnected = true
        snap.speedKmh = 36.0
        snap.vehiclePowerWatts = 0.0
        _ = hub.ingestTelemetry(LiveRideTelemetryInput(snapshot: snap, monotonicUptimeSec: 100.0, isStreaming: true))

        // Linear ramp to 3600W at t=102 (dt=2s) -> trapezoidal = 0.5 * (0 + 3600) * 2 / 3600 = 1.0 Wh
        bms.dischargePowerWatts = 3600.0
        bms.remainingCapacityAh = 39.5
        bms.lastUpdatedUptime = 102.0
        bms.powerUpdatedUptime = 102.0
        hub.updateBMSTelemetry(bms, connected: true, at: 102.0, monotonicUptime: 102.0)
        _ = hub.ingestTelemetry(LiveRideTelemetryInput(snapshot: snap, monotonicUptimeSec: 102.0, isStreaming: true))
        XCTAssertEqual(hub.latestEnergyMetrics.consumedWh, 1.0, accuracy: 1e-4)

        // Coulomb counter tracking: 40.0 - 39.5 = 0.5 Ah -> 36.0 Wh cross-check
        XCTAssertEqual(hub.bmsConsumedAhDelta ?? -1, 0.5, accuracy: 1e-6)
        XCTAssertEqual(hub.bmsCrossCheckWh ?? -1, 36.0, accuracy: 1e-4)

        // Power sample freshness gate (> 2.5s): no BMS power update at t=105 (age=3.0s > 2.5s),
        // with no vehicle power (bleConnected=false) -> consumedWh must remain 1.0 Wh!
        var staleSnap = TelemetrySnapshot()
        staleSnap.telemetrySource = .gpsIMU
        staleSnap.bleConnected = false
        staleSnap.hasGPSFix = true
        staleSnap.speedKmh = 36.0
        staleSnap.vehiclePowerWatts = nil
        _ = hub.ingestTelemetry(
            LiveRideTelemetryInput(
                snapshot: staleSnap,
                monotonicUptimeSec: 105.0,
                isStreaming: true,
                gpsSpeedValid: true,
                gpsAgeSeconds: 0.2
            )
        )
        XCTAssertEqual(hub.latestEnergyMetrics.consumedWh, 1.0, accuracy: 1e-4)
    }
}

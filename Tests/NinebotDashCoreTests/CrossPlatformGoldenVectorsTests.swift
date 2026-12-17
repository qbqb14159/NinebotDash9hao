import Foundation
import XCTest
@testable import NinebotDashCore

final class CrossPlatformGoldenVectorsTests: XCTestCase {

    private func vectorsDirectory() throws -> URL {
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<8 {
            let candidate = dir.appendingPathComponent("Custom/test_vectors", isDirectory: true)
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
            let parent = dir.deletingLastPathComponent()
            if parent.path == dir.path { break }
            dir = parent
        }
        throw NSError(
            domain: "CrossPlatformGoldenVectorsTests",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Could not locate Custom/test_vectors from \(#filePath)"]
        )
    }

    private func loadJSON<T: Decodable>(_ filename: String, as type: T.Type) throws -> T {
        let url = try vectorsDirectory().appendingPathComponent(filename)
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(T.self, from: data)
    }

    // MARK: - 1. FirstConnectRecoveryPolicy

    private struct FirstConnectVectors: Decodable {
        struct Constants: Decodable {
            let ninebotGattSetupTimeoutSec: Double
            let wifiFirstHeartbeatInitialWaitSec: Double
            let wifiFirstConnectCooldownLadderSec: [Double]
        }
        struct CooldownCase: Decodable {
            let afterAttemptCount: Int
            let expectedCooldownSec: Double
        }
        struct Step: Decodable {
            let now: Double
            let hasReceivedHeartbeat: Bool
            let hasPortConflict: Bool
            let reset: Bool
            let expectedTrigger: Bool
            let recordOnTrigger: Bool
            let expectedAttemptCountAfter: Int
        }
        struct Scenario: Decodable {
            let name: String
            let startedAt: Double
            let steps: [Step]
        }
        let constants: Constants
        let cooldownCases: [CooldownCase]
        let timelineScenarios: [Scenario]
    }

    func testFirstConnectRecoveryGoldenVectors() throws {
        let v = try loadJSON("first_connect_recovery_vectors.json", as: FirstConnectVectors.self)

        XCTAssertEqual(FirstConnectRecoveryPolicy.ninebotGattSetupTimeoutSec, v.constants.ninebotGattSetupTimeoutSec, accuracy: 1e-9)
        XCTAssertEqual(FirstConnectRecoveryPolicy.wifiFirstHeartbeatInitialWaitSec, v.constants.wifiFirstHeartbeatInitialWaitSec, accuracy: 1e-9)
        XCTAssertEqual(FirstConnectRecoveryPolicy.wifiFirstConnectCooldownLadderSec, v.constants.wifiFirstConnectCooldownLadderSec)

        for c in v.cooldownCases {
            XCTAssertEqual(
                FirstConnectRecoveryPolicy.cooldownSec(afterAttemptCount: c.afterAttemptCount),
                c.expectedCooldownSec,
                accuracy: 1e-9,
                "cooldown mismatch for afterAttemptCount=\(c.afterAttemptCount)"
            )
        }

        for scenario in v.timelineScenarios {
            var state = FirstConnectWiFiRecoveryState()
            for (idx, step) in scenario.steps.enumerated() {
                if step.reset {
                    state.reset()
                }
                let triggered = state.shouldTriggerRecovery(
                    startedAt: scenario.startedAt,
                    now: step.now,
                    hasReceivedHeartbeat: step.hasReceivedHeartbeat,
                    hasPortConflict: step.hasPortConflict
                )
                XCTAssertEqual(triggered, step.expectedTrigger, "\(scenario.name) step[\(idx)] trigger mismatch")
                if triggered && step.recordOnTrigger {
                    state.recordRecoveryTriggered(at: step.now)
                }
                XCTAssertEqual(state.attemptCount, step.expectedAttemptCountAfter, "\(scenario.name) step[\(idx)] attemptCount mismatch")
            }
        }
    }

    // MARK: - 2. ReconnectBackoffPolicy

    private struct ReconnectBackoffVectors: Decodable {
        struct Constants: Decodable {
            let shortWindowSec: Double
            let mediumWindowSec: Double
            let shortDelaysSec: [Double]
            let mediumDelaysSec: [Double]
            let longForegroundDelaySec: Double
            let longBackgroundDelaySec: Double
            let fallbackScanWindowSec: Double
            let connectedReprobeFastIntervalSec: Double
            let connectedReprobeSlowIntervalSec: Double
            let connectedReprobeSlowdownAfterSec: Double
            let wakeLockReleaseNoHeartbeatSec: Double
        }
        struct BackoffStep: Decodable {
            let reset: Bool
            let nowSec: Double
            let isBackground: Bool
            let expectedStage: String
            let expectedDelaySec: Double
            let expectedAttemptInStage: Int
            let expectedTotalAttempt: Int
        }
        struct ReprobeCase: Decodable {
            let elapsedSec: Double
            let expectedIntervalSec: Double
        }
        struct WakeLockCase: Decodable {
            let noHeartbeatSec: Double
            let expectedRelease: Bool
        }
        let constants: Constants
        let backoffTimeline: [BackoffStep]
        let connectedReprobeCases: [ReprobeCase]
        let wakeLockCases: [WakeLockCase]
    }

    func testReconnectBackoffGoldenVectors() throws {
        let v = try loadJSON("reconnect_backoff_vectors.json", as: ReconnectBackoffVectors.self)

        XCTAssertEqual(ReconnectBackoffPolicy.shortWindowSec, v.constants.shortWindowSec, accuracy: 1e-9)
        XCTAssertEqual(ReconnectBackoffPolicy.mediumWindowSec, v.constants.mediumWindowSec, accuracy: 1e-9)
        XCTAssertEqual(ReconnectBackoffPolicy.shortDelaysSec, v.constants.shortDelaysSec)
        XCTAssertEqual(ReconnectBackoffPolicy.mediumDelaysSec, v.constants.mediumDelaysSec)
        XCTAssertEqual(ReconnectBackoffPolicy.longForegroundDelaySec, v.constants.longForegroundDelaySec, accuracy: 1e-9)
        XCTAssertEqual(ReconnectBackoffPolicy.longBackgroundDelaySec, v.constants.longBackgroundDelaySec, accuracy: 1e-9)
        XCTAssertEqual(ReconnectBackoffPolicy.fallbackScanWindowSec, v.constants.fallbackScanWindowSec, accuracy: 1e-9)
        XCTAssertEqual(ReconnectBackoffPolicy.connectedReprobeFastIntervalSec, v.constants.connectedReprobeFastIntervalSec, accuracy: 1e-9)
        XCTAssertEqual(ReconnectBackoffPolicy.connectedReprobeSlowIntervalSec, v.constants.connectedReprobeSlowIntervalSec, accuracy: 1e-9)
        XCTAssertEqual(ReconnectBackoffPolicy.connectedReprobeSlowdownAfterSec, v.constants.connectedReprobeSlowdownAfterSec, accuracy: 1e-9)
        XCTAssertEqual(ReconnectBackoffPolicy.wakeLockReleaseNoHeartbeatSec, v.constants.wakeLockReleaseNoHeartbeatSec, accuracy: 1e-9)

        var tracker = ReconnectBackoffTracker()
        for (idx, step) in v.backoffTimeline.enumerated() {
            if step.reset {
                tracker.reset()
            }
            let d = tracker.nextDelay(now: step.nowSec, isBackground: step.isBackground)
            XCTAssertEqual(d.stage.rawValue, step.expectedStage, "backoff step[\(idx)] stage mismatch")
            XCTAssertEqual(d.delaySec, step.expectedDelaySec, accuracy: 1e-9, "backoff step[\(idx)] delay mismatch")
            XCTAssertEqual(d.attemptInStage, step.expectedAttemptInStage, "backoff step[\(idx)] attemptInStage mismatch")
            XCTAssertEqual(d.totalAttempt, step.expectedTotalAttempt, "backoff step[\(idx)] totalAttempt mismatch")
        }

        for c in v.connectedReprobeCases {
            XCTAssertEqual(
                ReconnectBackoffPolicy.connectedReprobeInterval(elapsedWithoutMatchSec: c.elapsedSec),
                c.expectedIntervalSec,
                accuracy: 1e-9
            )
        }

        for c in v.wakeLockCases {
            let shouldRelease = c.noHeartbeatSec >= ReconnectBackoffPolicy.wakeLockReleaseNoHeartbeatSec
            XCTAssertEqual(shouldRelease, c.expectedRelease)
        }
    }

    // MARK: - 3. EnergyCredibilityPolicy

    private struct EnergyCredibilityVectors: Decodable {
        struct Constants: Decodable {
            let yanyangFastPackIntervalSec: Double
            let yanyangIdlePackIntervalSec: Double
            let yanyangFallbackPackIntervalSec: Double
            let yanyangConsecutiveTimeoutFallbackThreshold: Int
            let yanyangRecoverySuccessThreshold: Int
            let yanyangSocTempCapIntervalSec: Double
            let yanyangSlowMetaIntervalSec: Double
            let maxPowerSampleAgeSec: Double
            let maxIntegrationDtSec: Double
        }
        struct TrapezoidalCase: Decodable {
            let name: String
            let prevPowerW: Double
            let currentPowerW: Double
            let dtSec: Double
            let expectedDischargeWh: Double
            let expectedRegenWh: Double
        }
        struct CoulombCase: Decodable {
            let name: String
            let startRemainingAh: Double?
            let endRemainingAh: Double?
            let avgVoltageV: Double?
            let integratedNetWh: Double
            let expectedValid: Bool
            let expectedConsumedAhDelta: Double?
            let expectedEstimatedWh: Double?
            let expectedDeviationPercent: Double?
        }
        struct PollStep: Decodable {
            let action: String
            let group: String?
            let nowSec: Double
            let isMoving: Bool?
            let expectedGroup: String?
            let expectedDelaySec: Double?
            let expectedDegraded: Bool?
        }
        let constants: Constants
        let trapezoidalCases: [TrapezoidalCase]
        let coulombCrossCheckCases: [CoulombCase]
        let pollSchedulerTimeline: [PollStep]
    }

    func testEnergyCredibilityGoldenVectors() throws {
        let v = try loadJSON("energy_credibility_vectors.json", as: EnergyCredibilityVectors.self)

        XCTAssertEqual(EnergyCredibilityPolicy.yanyangFastPackIntervalSec, v.constants.yanyangFastPackIntervalSec, accuracy: 1e-9)
        XCTAssertEqual(EnergyCredibilityPolicy.yanyangIdlePackIntervalSec, v.constants.yanyangIdlePackIntervalSec, accuracy: 1e-9)
        XCTAssertEqual(EnergyCredibilityPolicy.yanyangFallbackPackIntervalSec, v.constants.yanyangFallbackPackIntervalSec, accuracy: 1e-9)
        XCTAssertEqual(EnergyCredibilityPolicy.yanyangConsecutiveTimeoutFallbackThreshold, v.constants.yanyangConsecutiveTimeoutFallbackThreshold)
        XCTAssertEqual(EnergyCredibilityPolicy.yanyangRecoverySuccessThreshold, v.constants.yanyangRecoverySuccessThreshold)
        XCTAssertEqual(EnergyCredibilityPolicy.yanyangSocTempCapIntervalSec, v.constants.yanyangSocTempCapIntervalSec, accuracy: 1e-9)
        XCTAssertEqual(EnergyCredibilityPolicy.yanyangSlowMetaIntervalSec, v.constants.yanyangSlowMetaIntervalSec, accuracy: 1e-9)
        XCTAssertEqual(EnergyCredibilityPolicy.maxPowerSampleAgeSec, v.constants.maxPowerSampleAgeSec, accuracy: 1e-9)
        XCTAssertEqual(EnergyCredibilityPolicy.maxIntegrationDtSec, v.constants.maxIntegrationDtSec, accuracy: 1e-9)

        for c in v.trapezoidalCases {
            let res = EnergyCredibilityPolicy.trapezoidalEnergyWh(
                prevPowerW: c.prevPowerW,
                currentPowerW: c.currentPowerW,
                dtSec: c.dtSec
            )
            XCTAssertEqual(res.dischargeWh, c.expectedDischargeWh, accuracy: 1e-9, "\(c.name) dischargeWh mismatch")
            XCTAssertEqual(res.regenWh, c.expectedRegenWh, accuracy: 1e-9, "\(c.name) regenWh mismatch")
        }

        for c in v.coulombCrossCheckCases {
            let res = EnergyCredibilityPolicy.coulombCounterCrossCheck(
                startRemainingAh: c.startRemainingAh,
                endRemainingAh: c.endRemainingAh,
                avgVoltageV: c.avgVoltageV,
                integratedNetWh: c.integratedNetWh
            )
            if !c.expectedValid {
                XCTAssertNil(res, "\(c.name) expected nil")
            } else {
                let unwrapped = try XCTUnwrap(res, "\(c.name) expected non-nil")
                XCTAssertEqual(unwrapped.consumedAhDelta, c.expectedConsumedAhDelta ?? -1, accuracy: 1e-9, "\(c.name) delta mismatch")
                XCTAssertEqual(unwrapped.estimatedWh, c.expectedEstimatedWh ?? -1, accuracy: 1e-9, "\(c.name) estimatedWh mismatch")
                if let expDev = c.expectedDeviationPercent {
                    XCTAssertEqual(unwrapped.deviationPercent ?? -999, expDev, accuracy: 1e-6, "\(c.name) deviation mismatch")
                } else {
                    XCTAssertNil(unwrapped.deviationPercent, "\(c.name) expected nil deviation")
                }
            }
        }

        var scheduler = YanyangPollScheduler()
        for (idx, step) in v.pollSchedulerTimeline.enumerated() {
            switch step.action {
            case "plan":
                let plan = scheduler.nextPollPlan(now: step.nowSec, isMoving: step.isMoving ?? false)
                XCTAssertEqual(plan.group.rawValue, step.expectedGroup, "poll step[\(idx)] group mismatch")
                XCTAssertEqual(plan.delaySec, step.expectedDelaySec ?? -1, accuracy: 1e-6, "poll step[\(idx)] delay mismatch")
                XCTAssertEqual(plan.isFallbackDegraded, step.expectedDegraded ?? false, "poll step[\(idx)] degraded mismatch")
            case "success":
                let grp = try XCTUnwrap(step.group.flatMap(YanyangPollGroup.init(rawValue:)), "poll step[\(idx)] invalid group")
                scheduler.recordSuccess(group: grp, now: step.nowSec)
            case "timeout":
                scheduler.recordTimeout(now: step.nowSec)
            default:
                XCTFail("Unknown poll action: \(step.action)")
            }
        }
    }
}

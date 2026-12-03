import Foundation
import XCTest
@testable import NavHUDCore

final class TelemetryFusionTests: XCTestCase {
    func testStationaryBiasLearningSuppressesZeroDrift() {
        let engine = TelemetryFusionEngine()
        // 模拟手机支架安装倾角带来的 0.08G 常量偏置，在静止时逐步归零
        let coord = GeoCoordinate(latitude: 39.9985, longitude: 116.4720)
        engine.ingestGPS(GPSSample(coordinateWGS84: coord, speedMetersPerSecond: 0, courseDegrees: 0, horizontalAccuracy: 5, timestamp: 0))
        for i in 1...180 {
            engine.ingestIMU(IMUSample(eastG: 0, northG: 0.08, deviceForwardG: 0.08, timestamp: Double(i) * 0.02))
        }
        XCTAssertLessThan(abs(engine.snapshot.longitudinalG), 0.025)
        XCTAssertEqual(engine.snapshot.speedKmh, 0, accuracy: 0.5)
    }

    func testGPSAndIMUFusionTracksSpeedAccelerationAndTrip() {
        let engine = TelemetryFusionEngine()
        let p0 = GeoCoordinate(latitude: 39.9985, longitude: 116.4720)
        let p1 = GeoCoordinate(latitude: 39.9995, longitude: 116.4720) // ~111m 北向

        // 模拟正常从静止起步锁定前进方向，再进入 10 m/s 巡航后继续加速
        engine.ingestGPS(GPSSample(coordinateWGS84: p0, speedMetersPerSecond: 0.0, courseDegrees: 0, horizontalAccuracy: 6, timestamp: 0.0))
        for i in 1...25 {
            engine.ingestIMU(IMUSample(eastG: 0, northG: 0.30, deviceForwardG: 0.30, timestamp: Double(i) * 0.02))
        }
        engine.ingestGPS(GPSSample(coordinateWGS84: p0, speedMetersPerSecond: 10.0, courseDegrees: 0, horizontalAccuracy: 6, timestamp: 1.0))
        for i in 1...25 {
            engine.ingestIMU(IMUSample(eastG: 0, northG: 0.30, deviceForwardG: 0.30, timestamp: 1.0 + Double(i) * 0.02))
        }
        XCTAssertGreaterThan(engine.snapshot.longitudinalG, 0.15)
        XCTAssertGreaterThan(engine.snapshot.speedKmh, 36.0)

        engine.ingestGPS(GPSSample(coordinateWGS84: p1, speedMetersPerSecond: 14.0, courseDegrees: 0, horizontalAccuracy: 6, timestamp: 10.0))
        XCTAssertGreaterThan(engine.snapshot.tripDistanceKm, 0.10)
        XCTAssertGreaterThanOrEqual(engine.snapshot.maxSpeedKmh, 45.0)

        engine.resetTrip()
        XCTAssertEqual(engine.snapshot.tripDistanceKm, 0)
        XCTAssertEqual(engine.snapshot.maxSpeedKmh, 0)
    }

    func testLagCompensationZUPTAndVibrationRejection() {
        let engine = TelemetryFusionEngine()
        let coord = GeoCoordinate(latitude: 39.9985, longitude: 116.4720)

        // 先完成正常起步方向锁定，再测 10 m/s 巡航下的高频震动抑制与加速延迟补偿
        engine.ingestGPS(GPSSample(coordinateWGS84: coord, speedMetersPerSecond: 0.0, speedAccuracy: 0.4, courseDegrees: 0, horizontalAccuracy: 5, timestamp: 0))
        for i in 1...25 {
            engine.ingestIMU(IMUSample(eastG: 0, northG: 0.30, upG: 0, timestamp: Double(i) * 0.02))
        }
        engine.ingestGPS(GPSSample(coordinateWGS84: coord, speedMetersPerSecond: 10.0, speedAccuracy: 0.4, courseDegrees: 0, horizontalAccuracy: 5, timestamp: 1.0))
        for i in 1...40 {
            let buzz = (i % 2 == 0) ? 0.40 : -0.40
            engine.ingestIMU(IMUSample(eastG: 0, northG: buzz, upG: buzz, timestamp: 1.0 + Double(i) * 0.02))
        }
        XCTAssertLessThan(abs(engine.snapshot.longitudinalG), 0.08)

        // 2. 过完颠簸进入平路后，急加速 0.35G 期间 GPS 延迟补偿：融合车速明显领先滞后 GPS（10.8 m/s = 38.9 km/h）
        for i in 1...30 {
            engine.ingestIMU(IMUSample(eastG: 0, northG: 0, upG: 0, timestamp: 2.0 + Double(i) * 0.02))
        }
        let tBase = 3.0
        for i in 1...25 {
            engine.ingestIMU(IMUSample(eastG: 0, northG: 0.35, upG: 0, timestamp: tBase + Double(i) * 0.02))
        }
        // 此时 GPS 仍报滞后的 10.8 m/s，经 Smith Predictor 历史积分对齐 + 50Hz 平滑追赶后融合车速应明显高于 10.8 m/s（~39 km/h）
        engine.ingestGPS(GPSSample(coordinateWGS84: coord, speedMetersPerSecond: 10.8, speedAccuracy: 0.5, courseDegrees: 0, horizontalAccuracy: 5, timestamp: tBase + 0.50))
        for i in 1...10 {
            engine.ingestIMU(IMUSample(eastG: 0, northG: 0.35, upG: 0, timestamp: tBase + 0.50 + Double(i) * 0.02))
        }
        XCTAssertGreaterThan(engine.snapshot.speedKmh, 41.0)

        // 3. ZUPT 等红灯零速锁定：停稳超过 0.5s 后车速稳稳归零
        let tStop = 6.0
        engine.ingestGPS(GPSSample(coordinateWGS84: coord, speedMetersPerSecond: 0.1, speedAccuracy: 0.5, courseDegrees: 0, horizontalAccuracy: 5, timestamp: tStop))
        for i in 1...40 {
            engine.ingestIMU(IMUSample(eastG: 0, northG: 0.01, upG: 0.01, timestamp: tStop + Double(i) * 0.02))
        }
        XCTAssertTrue(engine.snapshot.isStationaryZUPT)
        XCTAssertEqual(engine.snapshot.displaySpeedKmh, 0)
    }

    func testMockSimulatorGeneratesRealisticPowerAndRegenCycle() {
        let sim = MockRideSimulator()
        var sawPositivePower = false
        var sawRegen = false
        var sawPositiveG = false
        var sawBrakingG = false

        for _ in 0..<240 {
            let out = sim.step(dt: 0.1, maxSpeedScale: .kmh80, includeDemoNavigation: true)
            if (out.bmsReading.power ?? 0) > 1000 { sawPositivePower = true }
            if (out.bmsReading.power ?? 0) < -100 { sawRegen = true }
            if out.longitudinalG > 0.12 { sawPositiveG = true }
            if out.longitudinalG < -0.12 { sawBrakingG = true }
        }
        XCTAssertTrue(sawPositivePower)
        XCTAssertTrue(sawRegen)
        XCTAssertTrue(sawPositiveG)
        XCTAssertTrue(sawBrakingG)
    }

    /// 专项守卫 1：验证等红灯 ZUPT 锁零后，拧电门 0.35G 起步即使 GPS 滞后 0.6s 为 0，车速也能瞬间起飞
    func testFastLaunchFromStandstillWithoutGPSLagDeadlock() {
        let engine = TelemetryFusionEngine()
        let coord = GeoCoordinate(latitude: 39.9985, longitude: 116.4720)
        // 先静止停稳 1.2 秒进入 ZUPT 锁零
        engine.ingestGPS(GPSSample(coordinateWGS84: coord, speedMetersPerSecond: 0, speedAccuracy: 0.5, courseDegrees: -1, horizontalAccuracy: 5, timestamp: 0))
        for i in 1...60 {
            engine.ingestIMU(IMUSample(eastG: 0, northG: 0, upG: 0, rotationRateMag: 0.02, timestamp: Double(i) * 0.02))
        }
        XCTAssertTrue(engine.snapshot.isStationaryZUPT)
        XCTAssertEqual(engine.snapshot.speedKmh, 0)

        // 拧电门 0.35G（任意水平方向，无需 GPS course！）加速 0.6s，期间 GPS 仍滞后未变
        let tLaunch = 1.2
        for i in 1...30 {
            engine.ingestIMU(IMUSample(eastG: 0.25, northG: 0.25, upG: 0.01, rotationRateMag: 0.15, timestamp: tLaunch + Double(i) * 0.02))
        }
        XCTAssertFalse(engine.snapshot.isStationaryZUPT)
        // 理论 0.35G * 0.6s ≈ 7.4 km/h，扣除滤波延迟与起步死区应明显 > 4.5 km/h（彻底消除起步死锁）
        XCTAssertGreaterThan(engine.snapshot.speedKmh, 4.5)
    }

    /// 专项守卫 2：验证 36 km/h 匀速过连续颠簸/减速带时，车速不会随路面抖动剧烈上下跳变
    func testBumpyRoadSuppressionKeepsCruiseSpeedStable() {
        let engine = TelemetryFusionEngine()
        engine.bumpFilterLevel = .strong
        let coord = GeoCoordinate(latitude: 39.9985, longitude: 116.4720)
        engine.ingestGPS(GPSSample(coordinateWGS84: coord, speedMetersPerSecond: 10.0, speedAccuracy: 0.5, courseDegrees: 0, horizontalAccuracy: 5, timestamp: 0))

        // 模拟 1.5 秒连续砖石颠簸路：强垂直冲击 ±0.35G + 车把角速度 2.2 rad/s + 水平假毛刺 ±0.22G
        var minSeen = 999.0
        var maxSeen = 0.0
        for i in 1...75 {
            let t = Double(i) * 0.02
            let wave = sin(Double(i) * 0.9)
            engine.ingestIMU(IMUSample(
                eastG: wave * 0.12,
                northG: wave * 0.22,
                upG: wave * 0.35,
                rotationRateMag: 2.2,
                timestamp: t
            ))
            if i == 50 {
                engine.ingestGPS(GPSSample(coordinateWGS84: coord, speedMetersPerSecond: 10.0, speedAccuracy: 0.5, courseDegrees: 0, horizontalAccuracy: 5, timestamp: t))
            }
            minSeen = min(minSeen, engine.snapshot.speedKmh)
            maxSeen = max(maxSeen, engine.snapshot.speedKmh)
        }
        XCTAssertGreaterThan(engine.snapshot.bumpIntensity, 0.45)
        // 强颠簸下车速波动幅度应被严格压制在 ±2.5 km/h 以内
        XCTAssertLessThan(maxSeen - minSeen, 2.5, "颠簸路面车速波动过大：min=\(minSeen), max=\(maxSeen)")
    }

    /// 专项守卫 3：验证显示层动画器零过冲/功率快起慢落，以及 5 寸拥塞控制器高 RTT 降级与恢复
    func testDisplayAnimatorAndCongestionGovernor() {
        let animator = DisplayTelemetryAnimator()
        _ = animator.step(targetSpeedKmh: 0, targetLongitudinalG: 0, targetPowerWatts: 0, dt: 1.0 / 15.0)
        let attack = animator.step(targetSpeedKmh: 30, targetLongitudinalG: 0.3, targetPowerWatts: 3000, dt: 1.0 / 15.0)
        // 功率上升 35ms 快起：单帧 66ms 应冲过 80%（> 2400W）
        XCTAssertGreaterThan(attack.powerWatts ?? 0, 2400)
        // 速度临界阻尼平滑爬升，不会单帧瞬移到 30
        XCTAssertGreaterThan(attack.speedKmh, 1.0)
        XCTAssertLessThan(attack.speedKmh, 15.0)

        let release = animator.step(targetSpeedKmh: 30, targetLongitudinalG: 0, targetPowerWatts: 0, dt: 1.0 / 15.0)
        // 功率回落 160ms 慢落：单帧 66ms 仍应优雅保留一半以上余量
        XCTAssertGreaterThan(release.powerWatts ?? 0, 1400)

        let gov = NinebotCongestionGovernor(baseBitrate: 1_500_000)
        let adj1 = gov.recordRtt(210, at: 5.0)
        XCTAssertEqual(adj1?.level, 1)
        XCTAssertLessThan(gov.effectiveBitrate, 1_500_000)
        let adj2 = gov.recordRtt(290, at: 8.0)
        XCTAssertEqual(adj2?.level, 2)
        XCTAssertTrue(gov.isDrainingQueue)
        // 关键帧必放行并重置状态，非关键帧交替节流（须在编码前判定）
        XCTAssertFalse(gov.shouldSkipFrameForDrain(isKeyframe: true))
        XCTAssertTrue(gov.shouldSkipFrameForDrain(isKeyframe: false))
        XCTAssertFalse(gov.shouldSkipFrameForDrain(isKeyframe: false))
        // RTT 恢复稳定后自动退出排空并回升码率
        _ = gov.recordRtt(25, at: 9.0)
        let recover = gov.recordRtt(25, at: 13.0)
        XCTAssertEqual(recover?.level, 1)
        XCTAssertFalse(gov.shouldSkipFrameForDrain(isKeyframe: false))
    }

    /// 专项守卫 4：行驶中途打开 App 且 IMU 任意水平面与地理正北差 180° 时，加速绝不反降，且收到下一次 GPS 后立刻锁定正确方向
    func testMidRideLaunchWithRotatedIMUFrameDoesNotInvertSpeed() {
        let engine = TelemetryFusionEngine()
        let coord = GeoCoordinate(latitude: 39.9985, longitude: 116.4720)
        // 36 km/h 向北行驶中途打开 App，但手机 `.xArbitraryZVertical` 坐标系恰好反向（前进加速落在 northG = -0.35）
        engine.ingestGPS(GPSSample(coordinateWGS84: coord, speedMetersPerSecond: 10.0, speedAccuracy: 0.5, courseDegrees: 0, horizontalAccuracy: 5, timestamp: 1.0))
        for i in 1...25 {
            engine.ingestIMU(IMUSample(eastG: 0, northG: -0.35, upG: 0, timestamp: 1.0 + Double(i) * 0.02))
        }
        // 未标定前绝不可盲目反向相减导致车速掉到 36 km/h 以下
        XCTAssertGreaterThanOrEqual(engine.snapshot.speedKmh, 35.8)

        // 下一次 GPS 报出 11.2 m/s（确认正在加速），引擎自动将 IMU 平面前进方向锁定到 -Y，随后继续加速车速立刻攀升
        engine.ingestGPS(GPSSample(coordinateWGS84: coord, speedMetersPerSecond: 11.2, speedAccuracy: 0.5, courseDegrees: 0, horizontalAccuracy: 5, timestamp: 1.50))
        for i in 1...20 {
            engine.ingestIMU(IMUSample(eastG: 0, northG: -0.35, upG: 0, timestamp: 1.50 + Double(i) * 0.02))
        }
        XCTAssertGreaterThan(engine.snapshot.longitudinalG, 0.15)
        XCTAssertGreaterThan(engine.snapshot.speedKmh, 42.0)
    }

    /// 专项守卫 5：4 km/h 平顺慢速滑行不被 ZUPT 误锁归零
    func testSmoothLowSpeedCoastingIsNotClampedToZeroByZUPT() {
        let engine = TelemetryFusionEngine()
        let coord = GeoCoordinate(latitude: 39.9985, longitude: 116.4720)
        engine.ingestGPS(GPSSample(coordinateWGS84: coord, speedMetersPerSecond: 1.2, speedAccuracy: 0.4, courseDegrees: 0, horizontalAccuracy: 5, timestamp: 0))
        for i in 1...40 {
            engine.ingestIMU(IMUSample(eastG: 0, northG: 0.005, upG: 0.005, rotationRateMag: 0.02, timestamp: Double(i) * 0.02))
        }
        XCTAssertFalse(engine.snapshot.isStationaryZUPT)
        XCTAssertGreaterThan(engine.snapshot.speedKmh, 3.5)
    }
}

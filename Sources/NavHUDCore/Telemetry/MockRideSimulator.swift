import Foundation

/// 无车调试模拟骑行与彦阳保护板模拟功率生成器：
/// - 平滑生成真实感城市通勤 + 加速爆发 + 动能回收制动曲线
/// - 同步输出模拟的 `YYBMSReading`（总压压降、实时电流/功率、SOC、MOS/电池温度、20 串单体电压）
/// - 同步输出模拟的纵向加速度（G 值）与高德模拟路段（支持暗黑街景与简易导航无车调试）
public final class MockRideSimulator {
    public struct TickOutput: Sendable {
        public let speedKmh: Double
        public let longitudinalG: Double
        public let headingDegrees: Double
        public let tripDistanceKm: Double
        public let maxSpeedKmh: Double
        public let avgSpeedKmh: Double
        public let rideDurationSeconds: TimeInterval
        public let bmsReading: YYBMSReading
        public let navState: NavHUDState
    }

    private var elapsed: TimeInterval = 0
    private var previousSpeedMps: Double = 0
    private var tripDistanceKm: Double = 6.8
    private var maxSpeedKmh: Double = 62.4
    private var heading: Double = 311.0
    private var socFloat: Double = 84.0
    private let demoRoute: NavRoute

    public init() {
        // 构造一段贴近实景的模拟电动自行车路线（阜荣街辅路左转场景）
        let origin = GeoCoordinate(latitude: 39.9985, longitude: 116.4720)
        let turnPoint = GeoCoordinate(latitude: 40.0012, longitude: 116.4720)
        let afterTurn = GeoCoordinate(latitude: 40.0012, longitude: 116.4675)
        let dest = GeoCoordinate(latitude: 40.0048, longitude: 116.4675)

        let step1 = NavStep(
            instruction: "沿望京街向北骑行 300 米",
            roadName: "望京街",
            action: "直行",
            maneuver: .straight,
            distanceMeters: 300,
            durationSeconds: 45,
            polyline: [origin, GeoCoordinate(latitude: 39.9998, longitude: 116.4720), turnPoint]
        )
        let step2 = NavStep(
            instruction: "左转进入阜荣街辅路",
            roadName: "阜荣街辅路",
            action: "左转",
            maneuver: .turnLeft,
            distanceMeters: 420,
            durationSeconds: 65,
            polyline: [turnPoint, GeoCoordinate(latitude: 40.0012, longitude: 116.4695), afterTurn]
        )
        let step3 = NavStep(
            instruction: "右转进入广顺北大街到达目的地",
            roadName: "广顺北大街",
            action: "右转",
            maneuver: .turnRight,
            distanceMeters: 6800,
            durationSeconds: 1270,
            polyline: [afterTurn, dest]
        )
        self.demoRoute = NavRoute(
            destinationName: "望京 SOHO 充电站",
            destination: dest,
            mode: .electrobike,
            totalDistanceMeters: 7520,
            totalDurationSeconds: 1380,
            steps: [step1, step2, step3]
        )
    }

    public func resetTrip() {
        tripDistanceKm = 0
        maxSpeedKmh = 0
        elapsed = 0
    }

    public func step(dt: TimeInterval, maxSpeedScale: MaxSpeedScale, includeDemoNavigation: Bool) -> TickOutput {
        let clampedDt = min(max(dt, 0.01), 0.25)
        elapsed += clampedDt

        // 24 秒一个完整骑行节奏：巡航 -> 全油门推背红线 -> 回收重刹 -> 缓行再加速
        let cycle = elapsed.truncatingRemainder(dividingBy: 24.0)
        let topSpeed = Double(maxSpeedScale.rawValue) * 0.94
        let cruiseSpeed = Double(maxSpeedScale.rawValue) * 0.54

        let targetSpeedKmh: Double
        if cycle < 6.0 {
            // 稳态巡航（约 43 km/h @ 80刻度）
            targetSpeedKmh = cruiseSpeed + sin(cycle * 1.1) * 3.5
        } else if cycle < 11.5 {
            // 推背爆发冲入红线（最高 ~75 km/h @ 80刻度）
            let p = (cycle - 6.0) / 5.5
            let eased = p * p * (3.0 - 2.0 * p)
            targetSpeedKmh = cruiseSpeed + (topSpeed - cruiseSpeed) * eased
        } else if cycle < 15.5 {
            // 刹车动能回收减速至 12 km/h
            let p = (cycle - 11.5) / 4.0
            let eased = p * p * (3.0 - 2.0 * p)
            targetSpeedKmh = topSpeed - (topSpeed - 12.0) * eased
        } else if cycle < 18.0 {
            // 红灯前低速滑行停稳（可用于观察低速状态）
            targetSpeedKmh = max(0, 12.0 * (1.0 - (cycle - 15.5) / 2.5))
        } else {
            // 绿灯起步加速回巡航
            let p = (cycle - 18.0) / 6.0
            let eased = p * p * (3.0 - 2.0 * p)
            targetSpeedKmh = cruiseSpeed * eased
        }

        let speedMps = targetSpeedKmh / 3.6
        let accelMps2 = (speedMps - previousSpeedMps) / clampedDt
        previousSpeedMps = speedMps

        let longitudinalG = min(1.2, max(-1.2, accelMps2 / 9.80665))
        tripDistanceKm += (speedMps * clampedDt) / 1000.0
        if targetSpeedKmh > maxSpeedKmh {
            maxSpeedKmh = targetSpeedKmh
        }

        // 模拟真实电机功率：基础风阻功耗 + 加速推力功耗；刹车时切换负值动能回收
        let aeroPower = 0.045 * pow(targetSpeedKmh, 2.15) + 4.5 * targetSpeedKmh
        let accelPower = longitudinalG * 4600.0
        var powerWatts = Int((aeroPower + accelPower).rounded())
        if targetSpeedKmh < 1.0 && abs(longitudinalG) < 0.03 {
            powerWatts = 18
        }
        powerWatts = min(3800, max(-1100, powerWatts))

        // 模拟 20 串 72V 锂电包压降与电流
        let openCircuitVoltage = 72.0 + (socFloat / 100.0) * 10.5
        let internalResistance = 0.075
        let currentAmps = Double(powerWatts) / max(60.0, openCircuitVoltage)
        let packVoltage = max(62.0, openCircuitVoltage - currentAmps * internalResistance)

        socFloat = max(12.0, min(99.0, socFloat - (Double(powerWatts) * clampedDt / 3600.0) / (72.0 * 30.0) * 100.0))

        let avgCell = packVoltage / 20.0
        let cells: [Double?] = (0..<20).map { i in
            let offset = Double((i % 5) - 2) * 0.0025
            return avgCell + offset
        }

        let opState: YYBMSOperatingState = powerWatts < -25 ? .charging : (powerWatts > 25 ? .discharging : .idle)
        let reading = YYBMSReading(
            variant: .yybmsB,
            address: 1,
            voltage: packVoltage,
            current: currentAmps,
            power: powerWatts,
            soc: Int(socFloat.rounded()),
            soh: 98,
            capacityAh: 30.0,
            remainingAh: 30.0 * (socFloat / 100.0),
            cells: cells,
            temperatures: [29.0, 30.5],
            mosTemperature: 36.0 + min(22.0, abs(Double(powerWatts)) / 240.0),
            protectionBits: 0,
            warningBits: 0,
            operatingState: opState,
            details: [
                "协议": "YYBMS B（模拟）",
                "型号": "YY-BCU14-MOS-20S120A",
                "产品": "彦阳智能保护板",
                "串数": "20",
                "循环次数": "46"
            ]
        )

        heading = (311.0 + sin(elapsed * 0.18) * 28.0 + 360.0).truncatingRemainder(dividingBy: 360.0)
        let avgSpeed = max(18.0, min(maxSpeedKmh, 34.8 + sin(elapsed * 0.1) * 4.0))

        let navState: NavHUDState
        if includeDemoNavigation {
            let progress = (elapsed.truncatingRemainder(dividingBy: 20.0)) / 20.0
            let turnDist = max(15.0, 140.0 * (1.0 - progress))
            let curCoord = GeoCoordinate(
                latitude: 39.9985 + (40.0012 - 39.9985) * progress,
                longitude: 116.4720
            )
            navState = NavHUDState(
                isNavigating: true,
                maneuver: .turnLeft,
                distanceToTurnMeters: turnDist,
                roadName: "阜荣街辅路",
                actionText: "左转",
                remainingDistanceMeters: max(500, 7500 - tripDistanceKm * 120),
                remainingDurationSeconds: max(180, 1380 - elapsed * 2),
                isOffRoute: false,
                isWeakNetwork: false,
                currentLocationGCJ02: curCoord,
                upcomingPolylineGCJ02: demoRoute.fullPolyline,
                mapSnapshotImage: nil,
                mapCenterGCJ02: curCoord,
                mapMetersPerPixel: 1.1
            )
        } else {
            navState = .freeCruise()
        }

        return TickOutput(
            speedKmh: targetSpeedKmh,
            longitudinalG: longitudinalG,
            headingDegrees: heading,
            tripDistanceKm: tripDistanceKm,
            maxSpeedKmh: maxSpeedKmh,
            avgSpeedKmh: avgSpeed,
            rideDurationSeconds: elapsed,
            bmsReading: reading,
            navState: navState
        )
    }
}

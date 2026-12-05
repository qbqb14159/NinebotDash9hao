import Foundation

/// GPS 样本输入（来自 CLLocation，含 iOS speedAccuracy、fixAge 与 courseAccuracy）
public struct GPSSample: Equatable, Sendable {
    public let coordinateWGS84: GeoCoordinate
    public let speedMetersPerSecond: Double // < 0 表示无效
    public let speedAccuracy: Double        // < 0 表示未知，越小越可信
    public let courseDegrees: Double        // < 0 表示无效
    public let courseAccuracyDegrees: Double // < 0 表示未知
    public let horizontalAccuracy: Double
    public let fixAgeSeconds: TimeInterval  // Date().timeIntervalSince(loc.timestamp)
    public let timestamp: TimeInterval

    public init(
        coordinateWGS84: GeoCoordinate,
        speedMetersPerSecond: Double,
        speedAccuracy: Double = -1,
        courseDegrees: Double,
        courseAccuracyDegrees: Double = -1,
        horizontalAccuracy: Double,
        fixAgeSeconds: TimeInterval = 0,
        timestamp: TimeInterval
    ) {
        self.coordinateWGS84 = coordinateWGS84
        self.speedMetersPerSecond = speedMetersPerSecond
        self.speedAccuracy = speedAccuracy
        self.courseDegrees = courseDegrees
        self.courseAccuracyDegrees = courseAccuracyDegrees
        self.horizontalAccuracy = horizontalAccuracy
        self.fixAgeSeconds = max(0, fixAgeSeconds)
        self.timestamp = timestamp
    }
}

/// 50Hz 六轴 IMU 样本输入（来自 CMDeviceMotion `.xArbitraryZVertical` 无磁力计水平面，单位 G）
public struct IMUSample: Equatable, Sendable {
    /// 陀螺稳定水平面 X/Y 物理加速度（单位：G，已剥离重力，免电机磁干扰）
    public let eastG: Double
    public let northG: Double
    /// 垂直轴加速度（单位：G，用于路面颠簸 RMS 强度感知与 ZUPT）
    public let upG: Double
    /// 设备前向兜底加速度（单位：G）
    public let deviceForwardG: Double
    /// 三轴陀螺仪合成角速度幅值（rad/s，用于手抖门控与剧烈颠簸抑制）
    public let rotationRateMag: Double
    public let timestamp: TimeInterval

    public init(
        eastG: Double,
        northG: Double,
        upG: Double = 0,
        deviceForwardG: Double = 0,
        rotationRateMag: Double = 0,
        timestamp: TimeInterval
    ) {
        self.eastG = eastG
        self.northG = northG
        self.upG = upG
        self.deviceForwardG = deviceForwardG
        self.rotationRateMag = max(0, rotationRateMag)
        self.timestamp = timestamp
    }
}

/// 速度融合诊断指标（供诊断中心直观排查起步延迟与颠簸干扰）
public struct FusionDiagnostics: Equatable, Sendable {
    public var preFusionKmh: Double = 0
    public var targetKmh: Double = 0
    public var imuDeltaKmhOverTau: Double = 0
    public var effectiveLagSec: Double = 1.4
    public var bumpIntensity: Double = 0 // 0 = 平坦柏油路，1 = 强颠簸搓衣板/减速带
    public var isStationaryLocked: Bool = true
    public var imuSampleCount: UInt64 = 0

    public init() {}
}

/// 融合遥测输出快照
public struct TelemetrySnapshot: Equatable, Sendable {
    public var speedKmh: Double = 0
    /// 经过平滑与抗跳字处理的显示车速
    public var displaySpeedKmh: Double = 0
    /// 纵向加速度（G，正值加速推背，负值重刹减速）
    public var longitudinalG: Double = 0
    public var headingDegrees: Double = 0
    public var gpsLocked: Bool = false
    public var isStationaryZUPT: Bool = true
    public var bumpIntensity: Double = 0
    public var tripDistanceKm: Double = 0
    public var maxSpeedKmh: Double = 0
    public var avgSpeedKmh: Double = 0
    public var rideDurationSeconds: TimeInterval = 0
    public var lastCoordinateWGS84: GeoCoordinate?

    public init() {}
}

/// 新一代两轮车 2D 水平矢量 + Smith Predictor + 颠簸感知自适应速度融合引擎：
/// 1. **无磁力计 2D 水平速度矢量 `(vx, vy)` 积分**：直接从 0 km/h 响应任意方向电门起步，
///    彻底消除低速等待 GPS 航向造成的“起步发肉”与电机强磁场干扰；
/// 2. **无过冲 Smith Predictor 延迟补偿**：`v_target = max(0, v_gps + ∫_{t-τ}^{t} a_fwd dt)`，
///    精准补偿 iOS CoreLocation 内部 0.8–2.0s 多普勒滤波滞后，同时杜绝急加速过冲；
/// 3. **50Hz 平滑残差追赶**：1Hz GPS 校正不再单帧跳字，而是在 50Hz 下以 0.14s 时间常数丝滑追赶；
/// 4. **颠簸路面动态降敏（垂直轴 `upG` RMS + 陀螺角速度门控）**：平路起步极敏（低死区 `0.18 m/s²`），
///    一遇减速带/砖石颠簸路自动动态抬高死区并衰减假水平毛刺，车速稳如原厂霍尔测速；
/// 5. **起步瞬解 ZUPT + 急刹过零钳位 + 在线零偏学习**：拧电门瞬间解除静止锁，急刹干脆停在 0 不反弹。
public final class TelemetryFusionEngine {
    private static let gToMps2 = 9.80665

    public private(set) var snapshot = TelemetrySnapshot()
    public private(set) var diagnostics = FusionDiagnostics()

    /// GPS 内部滤波延迟补偿时间（秒）：0.8s 轻柔 / 1.4s 推荐 / 2.0s 激进
    public var gpsInternalLagSeconds: TimeInterval = 1.4

    /// 路面抗颠簸滤波档位：standard / strong
    public var bumpFilterLevel: BumpFilterLevel = .standard

    /// 当前静态零偏模长（G，供诊断中心展示）
    public var currentAccelBiasG: Double {
        hypot(biasX, biasY) / Self.gToMps2
    }

    // 2D 水平速度矢量（m/s，位于陀螺稳定水平面）
    private var vx: Double = 0
    private var vy: Double = 0
    private var directionLocked: Bool = false
    /// 行驶中途打开 App 收到非零 GPS 初速时置 true：在尚未由 IMU+GPS 联合标定 IMU 平面前进方向前，暂停未知方向矢量盲加
    private var velocityDirectionUnknown: Bool = false

    // 1Hz GPS 残差待泄放队列（m/s），在 50Hz 下平滑吸收
    private var pendingCorrectionMps: Double = 0

    // 滤波后的水平加速度与静止零偏（m/s²）
    private var filtAx: Double = 0
    private var filtAy: Double = 0
    private var biasX: Double = 0
    private var biasY: Double = 0
    private var lastFwdMps2: Double = 0
    private var smoothedForwardG: Double = 0

    // 颠簸强度追踪（垂直轴 upG 高频分量 + 陀螺角速度）
    private var upGWindow: [Double] = []
    private var bumpIntensity: Double = 0

    // 静止 & 匀速状态计时
    private var lowMotionSince: TimeInterval?
    private var calmCruiseSince: TimeInterval?
    private var launchUnconfirmedSince: TimeInterval?

    // 短窗加速度矢量积分（用于中途打开 App 或弯道后自动对齐 2D 航向）
    private var recentDeltaVx: Double = 0
    private var recentDeltaVy: Double = 0
    private var worldNorthOffsetRad: Double?
    private var lastGPSCourseDeg: Double?
    private var lastGPSCourseUptime: TimeInterval = 0
    private var recentTurnRad: Double = 0

    // 4.5 秒纵向加速度环形轨迹（供 Smith Predictor 无过冲积分）
    private var fwdAccelTrace: [(t: TimeInterval, a: Double)] = []

    // 航向圆周平滑（防 359° ↔ 0° 跳变）
    private var headingSin: Double = 0
    private var headingCos: Double = 1
    private var hasHeadingInit = false

    // 时间戳与里程统计
    private var lastIMUTimestamp: TimeInterval?
    private var lastGPSTimestamp: TimeInterval?
    private var lastGPSSpeedMps: Double = 0
    private var prevGPSSpeedMps: Double = 0
    private var hasValidGPS: Bool = false
    private var lastValidGPSCoord: GeoCoordinate?
    private var pendingJumpAnchorCoord: GeoCoordinate?
    private var pendingJumpConfirmCount: Int = 0
    private var activeMovingSeconds: TimeInterval = 0
    private var lastTickTimestamp: TimeInterval?

    public init() {
        fwdAccelTrace.reserveCapacity(260)
        upGWindow.reserveCapacity(24)
    }

    public func resetTrip() {
        snapshot.tripDistanceKm = 0
        snapshot.maxSpeedKmh = 0
        snapshot.avgSpeedKmh = 0
        snapshot.rideDurationSeconds = 0
        activeMovingSeconds = 0
        lastValidGPSCoord = snapshot.lastCoordinateWGS84
        pendingJumpAnchorCoord = nil
        pendingJumpConfirmCount = 0
    }

    public func resetAll() {
        snapshot = TelemetrySnapshot()
        diagnostics = FusionDiagnostics()
        vx = 0; vy = 0
        directionLocked = false
        velocityDirectionUnknown = false
        pendingCorrectionMps = 0
        filtAx = 0; filtAy = 0
        biasX = 0; biasY = 0
        lastFwdMps2 = 0
        smoothedForwardG = 0
        upGWindow.removeAll(keepingCapacity: true)
        bumpIntensity = 0
        lowMotionSince = nil
        calmCruiseSince = nil
        launchUnconfirmedSince = nil
        recentDeltaVx = 0; recentDeltaVy = 0
        worldNorthOffsetRad = nil
        lastGPSCourseDeg = nil
        lastGPSCourseUptime = 0
        recentTurnRad = 0
        fwdAccelTrace.removeAll(keepingCapacity: true)
        headingSin = 0; headingCos = 1
        hasHeadingInit = false
        lastIMUTimestamp = nil
        lastGPSTimestamp = nil
        lastGPSSpeedMps = 0
        prevGPSSpeedMps = 0
        hasValidGPS = false
        lastValidGPSCoord = nil
        activeMovingSeconds = 0
        lastTickTimestamp = nil
        pendingJumpAnchorCoord = nil
        pendingJumpConfirmCount = 0
    }

    // MARK: - 50Hz IMU Prediction Step

    @discardableResult
    public func ingestIMU(_ sample: IMUSample) -> TelemetrySnapshot {
        diagnostics.imuSampleCount &+= 1
        let dt: TimeInterval
        if let last = lastIMUTimestamp, sample.timestamp > last {
            dt = min(0.12, sample.timestamp - last)
        } else {
            dt = 0.02
        }
        lastIMUTimestamp = sample.timestamp
        let uptime = sample.timestamp

        // 1. 提取水平面加速度（m/s²）
        let hasHorizontalWorld = abs(sample.eastG) > 1e-6 || abs(sample.northG) > 1e-6
        let rawAxMps2: Double
        let rawAyMps2: Double
        if hasHorizontalWorld {
            rawAxMps2 = sample.eastG * Self.gToMps2
            rawAyMps2 = sample.northG * Self.gToMps2
        } else {
            // 仅提供设备前向兜底时沿当前航向角构造水平分量
            let rad = snapshot.headingDegrees * .pi / 180.0
            let fwd = sample.deviceForwardG * Self.gToMps2
            rawAxMps2 = fwd * sin(rad)
            rawAyMps2 = fwd * cos(rad)
        }

        // 2. 垂直轴 upG 颠簸 RMS 强度评估（0 = 平路，1 = 强颠簸/减速带）
        upGWindow.append(sample.upG)
        if upGWindow.count > 20 { upGWindow.removeFirst() }
        let upMean = upGWindow.reduce(0, +) / Double(max(1, upGWindow.count))
        let upVar = upGWindow.reduce(0.0) { $0 + ($1 - upMean) * ($1 - upMean) } / Double(max(1, upGWindow.count))
        let upRMS = sqrt(upVar) // 平路 < 0.07G，砖石颠簸 0.12~0.35G，减速带冲击 > 0.35G
        let rawBumpFromVertical = min(1.0, max(0.0, (upRMS - 0.080) / 0.22))
        let rawBumpFromGyro = min(1.0, max(0.0, (sample.rotationRateMag - 1.05) / 2.2))
        let instantBump = max(rawBumpFromVertical, rawBumpFromGyro)
        // 快升慢落：撞到减速带瞬间立刻降敏，过完后 0.45s 平滑恢复灵敏
        let bumpTau = instantBump > bumpIntensity ? 0.05 : 0.45
        bumpIntensity += (instantBump - bumpIntensity) * (dt / (bumpTau + dt))
        snapshot.bumpIntensity = bumpIntensity
        diagnostics.bumpIntensity = bumpIntensity

        // 3. 自适应低通滤波：平路 tau = 0.065s（<70ms 极速起步响应），颠簸路自动拉长至 0.16~0.22s 吃掉高频毛刺
        let strong = (bumpFilterLevel == .strong)
        let baseTau = strong ? 0.085 : 0.065
        let bumpExtraTau = (strong ? 0.16 : 0.11) * bumpIntensity
        let lpTau = baseTau + bumpExtraTau
        let lpAlpha = dt / (lpTau + dt)
        filtAx += (rawAxMps2 - filtAx) * lpAlpha
        filtAy += (rawAyMps2 - filtAy) * lpAlpha

        // 扣除静止零偏
        let corrAx = filtAx - biasX
        let corrAy = filtAy - biasY
        let corrMag = hypot(corrAx, corrAy)

        // 4. 静止与平稳巡航检测
        let isStillSample = corrMag < 0.32 && sample.rotationRateMag < 0.22 && upRMS < 0.08
        if isStillSample {
            if lowMotionSince == nil { lowMotionSince = uptime }
        } else {
            lowMotionSince = nil
        }

        if corrMag < 0.42 && sample.rotationRateMag < 0.65 && bumpIntensity < 0.35 {
            if calmCruiseSince == nil { calmCruiseSince = uptime }
        } else {
            calmCruiseSince = nil
        }

        let stillDuration = lowMotionSince.map { uptime - $0 } ?? 0
        let calmDuration = calmCruiseSince.map { uptime - $0 } ?? 0
        let curSpeed = hypot(vx, vy)

        // 仅在真正停稳（>0.6s 且车速近零）时自适应学习静态零偏
        if stillDuration > 0.60 && curSpeed < 0.6 && (!hasValidGPS || lastGPSSpeedMps < 1.2) {
            let biasRate = min(0.06, dt * 0.6)
            biasX += (filtAx - biasX) * biasRate
            biasY += (filtAy - biasY) * biasRate
            biasX = min(max(biasX, -1.2), 1.2)
            biasY = min(max(biasY, -1.2), 1.2)
        }

        // 5. 骑行感知陀螺仪门控：
        //    - 停车/极低速 (<6.5 km/h)：过滤拿放手机晃动 (>1.2–2.2 rad/s)
        //    - 骑行中 (>=6.5 km/h)：对大角度颠簸/砸坑压制假水平加速度
        let gyroGate: Double
        if curSpeed < 1.8 {
            if sample.rotationRateMag > 2.2 {
                gyroGate = 0.0
            } else if sample.rotationRateMag > 1.2 {
                gyroGate = (2.2 - sample.rotationRateMag) / 1.0
            } else {
                gyroGate = 1.0
            }
        } else {
            let softStart = strong ? 2.2 : 2.8
            let hardStop = strong ? 4.0 : 4.8
            if sample.rotationRateMag > hardStop {
                gyroGate = 0.0
            } else if sample.rotationRateMag > softStart {
                gyroGate = (hardStop - sample.rotationRateMag) / (hardStop - softStart)
            } else {
                gyroGate = 1.0
            }
        }

        // 6. 颠簸自适应死区 + 颠簸增益压制：
        //    平路起步：死区仅 0.28 m/s²（约 0.028G），轻拧电门立刻起飞！
        //    颠簸路段：死区随 bumpIntensity 动态抬高，并压制路面假水平分量
        let baseDeadband = curSpeed < 0.8 ? (strong ? 0.34 : 0.28) : (strong ? 0.22 : 0.18)
        let dynamicDeadband = baseDeadband + (strong ? 0.62 : 0.45) * bumpIntensity
        let rawBumpAttenuation = 1.0 - (strong ? 0.72 : 0.56) * bumpIntensity
        // 明确大加减速（>1.2 m/s²）时保留更高跟手度，避免路面微振把真实拧电门/刹车削弱导致慢半拍
        let bumpAttenuation = corrMag > 1.2 ? max(rawBumpAttenuation, strong ? 0.48 : 0.60) : rawBumpAttenuation

        var cleanAx = 0.0
        var cleanAy = 0.0
        if corrMag > dynamicDeadband && gyroGate > 0 {
            let scale = ((corrMag - dynamicDeadband) / corrMag) * gyroGate * bumpAttenuation
            cleanAx = min(max(corrAx * scale, -10.5), 10.5)
            cleanAy = min(max(corrAy * scale, -10.5), 10.5)
        }

        // 平稳匀速巡航超过 0.8s 时淡出微小支架倾角残余，防止车速缓漂
        if calmDuration > 0.80 && curSpeed > 1.5 {
            let calmFade = max(0.0, 1.0 - (calmDuration - 0.80) / 0.60)
            cleanAx *= calmFade
            cleanAy *= calmFade
        }

        // 7. 计算带符号纵向加速度（供 G 值条与 Smith Predictor 积分）
        let waitingMidRideDirection = velocityDirectionUnknown && !directionLocked && curSpeed > 0.35
        let signedFwd: Double
        if curSpeed > 0.35 && directionLocked {
            signedFwd = (cleanAx * vx + cleanAy * vy) / curSpeed
        } else if !waitingMidRideDirection && hypot(cleanAx, cleanAy) > 0.05 {
            signedFwd = hypot(cleanAx, cleanAy)
        } else {
            signedFwd = 0
        }
        lastFwdMps2 = signedFwd
        smoothedForwardG = smoothedForwardG * 0.65 + (signedFwd / Self.gToMps2) * 0.35
        recordForwardAccel(uptime: uptime, accelMps2: signedFwd)

        // 短窗加速度向量（供中途打开或过弯后航向重对齐）
        let decay = max(0, 1.0 - dt * 0.8)
        recentDeltaVx = recentDeltaVx * decay + cleanAx * dt
        recentDeltaVy = recentDeltaVy * decay + cleanAy * dt

        let turnDecay = max(0.0, 1.0 - dt * 0.14)
        let activeGyro = max(0.0, sample.rotationRateMag - 0.18)
        recentTurnRad = min(6.28, recentTurnRad * turnDecay + activeGyro * dt)

        // 8. 直接 2D 水平速度积分（从 0 km/h 起步零航向死锁；行驶中途打开且尚未锁定 IMU 平面朝向时不盲加，防反相掉速）
        let prevVx = vx
        let prevVy = vy
        var nextVx = waitingMidRideDirection ? prevVx : (prevVx + cleanAx * dt)
        var nextVy = waitingMidRideDirection ? prevVy : (prevVy + cleanAy * dt)

        // 急刹过零钳位：重刹停稳时直接归 0 不反向反弹
        if curSpeed > 0.25 && (prevVx * nextVx + prevVy * nextVy) < 0 {
            nextVx = 0
            nextVy = 0
            pendingCorrectionMps = 0
        }

        var nextSpeed = hypot(nextVx, nextVy)

        // 从静止加速起步自动锁定前进方向（支持轻拧电门缓慢加速）
        if !directionLocked && nextSpeed >= 0.42 {
            directionLocked = true
            launchUnconfirmedSince = uptime
        }

        // 防止原地空晃手机或静态零偏误触发起飞（1.8 秒内 GPS 仍为 0 且低角速度则吸收零偏并回落归零）
        if let unconfirmedAt = launchUnconfirmedSince {
            if hasValidGPS && lastGPSSpeedMps > 0.8 {
                launchUnconfirmedSince = nil
            } else if uptime - unconfirmedAt > 1.8 && hasValidGPS && lastGPSSpeedMps < 0.25 && sample.rotationRateMag < 0.25 {
                let biasRate = min(0.18, dt * 3.5)
                biasX += (filtAx - biasX) * biasRate
                biasY += (filtAy - biasY) * biasRate
                biasX = min(max(biasX, -1.2), 1.2)
                biasY = min(max(biasY, -1.2), 1.2)
                nextVx *= 0.72
                nextVy *= 0.72
                nextSpeed = hypot(nextVx, nextVy)
                if nextSpeed < 0.25 {
                    nextVx = 0; nextVy = 0; nextSpeed = 0
                    launchUnconfirmedSince = nil
                    directionLocked = false
                }
            } else if uptime - unconfirmedAt > 3.0 && stillDuration > 0.35 {
                nextVx *= 0.82
                nextVy *= 0.82
                nextSpeed = hypot(nextVx, nextVy)
                if nextSpeed < 0.25 {
                    nextVx = 0; nextVy = 0; nextSpeed = 0
                    launchUnconfirmedSince = nil
                }
            }
        }

        // 9. ZUPT 零速锁定：仅在确实静止时锁 0，拧电门起步瞬间（stillDuration == 0）立刻放行，且不误锁 3~5 km/h 平顺慢溜
        let gpsDeceleratingOrSlow = !hasValidGPS || lastGPSSpeedMps < 1.2 || (lastGPSSpeedMps < 4.5 && lastGPSSpeedMps <= prevGPSSpeedMps + 0.15)
        let zuptActive = (stillDuration > 0.42 && nextSpeed < 1.6 && (!hasValidGPS || lastGPSSpeedMps < 0.85))
            || (stillDuration > 0.78 && gpsDeceleratingOrSlow && nextSpeed < 3.5 && (!hasValidGPS || lastGPSSpeedMps < 1.0))

        snapshot.isStationaryZUPT = zuptActive
        diagnostics.isStationaryLocked = zuptActive

        if zuptActive {
            pendingCorrectionMps = 0
            let bleed = max(0, 1.0 - dt * 8.0)
            nextVx *= bleed
            nextVy *= bleed
            nextSpeed = hypot(nextVx, nextVy)
            if nextSpeed < 0.22 {
                nextVx = 0; nextVy = 0; nextSpeed = 0
                directionLocked = false
                velocityDirectionUnknown = false
            }
        }

        // 隧道/失星超过 4s 且静止时安全衰减
        if let lastGPS = lastGPSTimestamp, (uptime - lastGPS) > 4.0 && stillDuration > 0.8 {
            nextVx *= 0.90
            nextVy *= 0.90
        }

        vx = nextVx
        vy = nextVy

        // 10. 50Hz 平滑泄放 GPS 残差修正
        if !zuptActive {
            applyPendingCorrection(dt: dt)
        }

        updateDerivedStats(now: uptime)
        return snapshot
    }

    // MARK: - 1Hz GPS Smith Predictor Correction Step

    @discardableResult
    public func ingestGPS(_ sample: GPSSample) -> TelemetrySnapshot {
        guard sample.horizontalAccuracy >= 0 && sample.horizontalAccuracy <= 65.0 else {
            snapshot.gpsLocked = false
            return snapshot
        }

        let uptime = sample.timestamp
        let clampedGPS = max(0, sample.speedMetersPerSecond)
        let curSpeed = hypot(vx, vy)
        diagnostics.preFusionKmh = curSpeed * 3.6

        let validCourseDeg: Double?
        if sample.courseDegrees >= 0 && sample.courseDegrees <= 360
            && (sample.courseAccuracyDegrees < 0 || sample.courseAccuracyDegrees <= 25.0) {
            validCourseDeg = sample.courseDegrees
        } else {
            validCourseDeg = nil
        }

        let courseStepDeg: Double
        if let c = validCourseDeg, let prevC = lastGPSCourseDeg, (uptime - lastGPSCourseUptime) <= 3.0 {
            var d = abs(c - prevC).truncatingRemainder(dividingBy: 360.0)
            if d > 180.0 { d = 360.0 - d }
            courseStepDeg = d
        } else {
            courseStepDeg = 999.0
        }

        let hasRecentIMU = lastIMUTimestamp.map { abs(uptime - $0) < 0.35 } ?? false

        if !hasValidGPS {
            let initSpeed = clampedGPS < 0.28 ? 0.0 : clampedGPS
            if curSpeed < 0.35 && initSpeed > 0 {
                // 注意：IMU 使用无磁力计 `.xArbitraryZVertical`（任意水平朝向），不可直接将地理 courseDegrees
                // 写入 IMU 平面 (vx, vy)；仅初始化标量速度，置 velocityDirectionUnknown 等待 IMU+GPS 自动对齐
                setVelocityMagnitude(initSpeed)
                velocityDirectionUnknown = true
            }
            diagnostics.targetKmh = initSpeed * 3.6
            diagnostics.imuDeltaKmhOverTau = 0
            diagnostics.effectiveLagSec = effectiveLag(fixAge: sample.fixAgeSeconds)
            prevGPSSpeedMps = clampedGPS
            lastGPSSpeedMps = clampedGPS
            lastGPSTimestamp = uptime
            recordGPSCourse(validCourseDeg, uptime: uptime)
            hasValidGPS = true
            updateHeadingAndTrip(sample: sample, measuredSpeed: clampedGPS, dtGPS: 1.0)
            updateDerivedStats(now: uptime)
            return snapshot
        }

        let dtGPS = lastGPSTimestamp.map { max(0.1, uptime - $0) } ?? 1.0
        let gpsDelta = clampedGPS - lastGPSSpeedMps
        let deltaMag = hypot(recentDeltaVx, recentDeltaVy)
        var headingRealigned = false

        // 中途打开 App 时利用短窗加速度向量快速锁定 IMU 平面前进方向（仅需轻微加减速即可对齐）
        if !directionLocked && clampedGPS >= 1.2 && deltaMag >= 0.40 && abs(gpsDelta) >= 0.40 {
            let sign: Double = gpsDelta >= 0 ? 1.0 : -1.0
            let ux = sign * recentDeltaVx / deltaMag
            let uy = sign * recentDeltaVy / deltaMag
            let mag = max(curSpeed, clampedGPS)
            vx = ux * mag
            vy = uy * mag
            directionLocked = true
            velocityDirectionUnknown = false
            if let c = validCourseDeg {
                let travelAngle = atan2(uy, ux)
                updateWorldNorthOffset(travelAngleRad: travelAngle, courseRad: c * .pi / 180.0)
            }
        }

        // 直线加减速段自动标定无磁力计水平面正北偏置角
        if let c = validCourseDeg, clampedGPS >= 3.0, courseStepDeg < 18.0,
           deltaMag >= 0.75, abs(gpsDelta) >= 0.70 {
            let sign: Double = gpsDelta >= 0 ? 1.0 : -1.0
            let travelAngle = atan2(sign * recentDeltaVy, sign * recentDeltaVx)
            updateWorldNorthOffset(travelAngleRad: travelAngle, courseRad: c * .pi / 180.0)
        }

        // 压弯过弯后将 2D 速度矢量平滑对齐到实时道路航向
        if let northOffset = worldNorthOffsetRad, let c = validCourseDeg, clampedGPS >= 2.5 {
            let targetTheta = wrapAngle(northOffset - c * .pi / 180.0)
            let speedNow = hypot(vx, vy)
            if speedNow > 0.25 {
                let curTheta = atan2(vy, vx)
                let angleErr = abs(wrapAngle(targetTheta - curTheta))
                if angleErr > 0.61 {
                    rotateVelocity(toAngle: targetTheta, weight: angleErr > 0.85 ? 1.0 : 0.75)
                    directionLocked = true
                    headingRealigned = true
                } else if angleErr > 0.14 {
                    rotateVelocity(toAngle: targetTheta, weight: 0.35)
                    directionLocked = true
                }
            }
        }

        // 无航向时的急掉头兜底校正（不误伤直线急刹）
        if !headingRealigned && directionLocked && clampedGPS >= 2.0 && deltaMag >= 0.75 && abs(gpsDelta) >= 1.0 {
            let speedNow = hypot(vx, vy)
            if speedNow > 0.35 {
                let sign: Double = gpsDelta >= 0 ? 1.0 : -1.0
                let ex = sign * recentDeltaVx / deltaMag
                let ey = sign * recentDeltaVy / deltaMag
                let cosAlign = (vx * ex + vy * ey) / speedNow
                let isPerp = abs(cosAlign) < 0.45
                let isUTurn = cosAlign <= -0.45 && recentTurnRad >= 1.4 && gpsDelta >= 1.0
                    && clampedGPS > speedNow + 1.0 && (lastGPSSpeedMps >= prevGPSSpeedMps - 0.1 || gpsDelta >= 1.8)
                if isPerp || isUTurn {
                    vx = ex * speedNow
                    vy = ey * speedNow
                    headingRealigned = true
                }
            }
        }

        if headingRealigned {
            fwdAccelTrace.removeAll(keepingCapacity: true)
            recentTurnRad = 0
            if lastFwdMps2 < 0 && gpsDelta > 0 { lastFwdMps2 = 0 }
        }

        let tau = effectiveLag(fixAge: sample.fixAgeSeconds)
        let stillDuration = lowMotionSince.map { uptime - $0 } ?? 0

        // ZUPT 已证实彻底停稳时忽略滞后的滑行 GPS
        if hasRecentIMU && stillDuration > 0.65 && curSpeed < 0.35 && clampedGPS < 6.0 && clampedGPS <= lastGPSSpeedMps + 0.35 {
            pendingCorrectionMps = 0
            diagnostics.targetKmh = 0
            diagnostics.imuDeltaKmhOverTau = 0
            diagnostics.effectiveLagSec = tau
            prevGPSSpeedMps = lastGPSSpeedMps
            lastGPSSpeedMps = clampedGPS
            lastGPSTimestamp = uptime
            recordGPSCourse(validCourseDeg, uptime: uptime)
            updateHeadingAndTrip(sample: sample, measuredSpeed: clampedGPS, dtGPS: dtGPS)
            updateDerivedStats(now: uptime)
            return snapshot
        }

        if hasRecentIMU {
            // 无过冲 Smith Predictor：v_target = max(0, v_gps + ∫_{t-τ}^{t} a_fwd du)
            let calmDuration = calmCruiseSince.map { uptime - $0 } ?? 0
            let rawDeltaV = integrateForwardAccel(from: uptime - tau, to: uptime)
            let maxAccelDelta = min(7.5, 4.6 * tau)
            let maxBrakeDelta = min(9.5, 6.2 * tau)
            var clampedDeltaV = calmDuration > 1.6
                ? 0.0
                : min(max(rawDeltaV, -maxBrakeDelta), maxAccelDelta)

            // 颠簸路段自动收敛 IMU 预测增量，防止路面抖动把目标车速拉高/拉低
            if bumpIntensity > 0.35 {
                let bumpTrust = max(0.25, 1.0 - bumpIntensity * 0.65)
                clampedDeltaV *= bumpTrust
            }

            // 趋势冲突守卫：GPS 明确加速时禁止反向残余拉低目标
            if gpsDelta >= 1.0 && clampedDeltaV < 0 && lastFwdMps2 > -1.5 {
                clampedDeltaV = 0.0
            }

            let targetSpeed: Double
            if clampedGPS < 0.30 && stillDuration > 0.40 && abs(lastFwdMps2) < 0.45 {
                targetSpeed = 0.0
            } else {
                targetSpeed = max(0.0, clampedGPS + clampedDeltaV)
            }

            let alignedSpeed = hypot(vx, vy)
            var gain: Double
            if abs(targetSpeed - alignedSpeed) >= 2.2 {
                gain = 0.88
            } else if calmDuration > 1.5 || bumpIntensity > 0.45 {
                // 匀速巡航或颠簸烂路时更信任稳定 GPS 多普勒，牢牢锚住真实车速
                gain = 0.86
            } else if abs(lastFwdMps2) > 0.65 {
                gain = 0.68
            } else {
                gain = 0.76
            }
            if sample.speedAccuracy > 2.5 {
                gain *= 0.78
            }

            pendingCorrectionMps = (targetSpeed - alignedSpeed) * gain
            diagnostics.targetKmh = targetSpeed * 3.6
            diagnostics.imuDeltaKmhOverTau = clampedDeltaV * 3.6
            diagnostics.effectiveLagSec = tau
        } else {
            // 纯 GPS 兜底（无 IMU）
            if dtGPS >= 0.2 && dtGPS <= 3.0 {
                let gpsAccelG = min(1.5, max(-1.5, (clampedGPS - lastGPSSpeedMps) / (dtGPS * Self.gToMps2)))
                smoothedForwardG = smoothedForwardG * 0.5 + gpsAccelG * 0.5
            }
            setVelocityMagnitude(clampedGPS < 0.28 ? 0 : clampedGPS)
            pendingCorrectionMps = 0
            diagnostics.targetKmh = clampedGPS * 3.6
            diagnostics.imuDeltaKmhOverTau = 0
            diagnostics.effectiveLagSec = sample.fixAgeSeconds
        }

        prevGPSSpeedMps = lastGPSSpeedMps
        lastGPSSpeedMps = clampedGPS
        lastGPSTimestamp = uptime
        recordGPSCourse(validCourseDeg, uptime: uptime)
        updateHeadingAndTrip(sample: sample, measuredSpeed: clampedGPS, dtGPS: dtGPS)
        updateDerivedStats(now: uptime)
        return snapshot
    }

    // MARK: - Private Helpers

    private func applyPendingCorrection(dt: TimeInterval) {
        var cur = hypot(vx, vy)
        guard abs(pendingCorrectionMps) > 0.005 else { return }
        let alpha = 1.0 - exp(-dt / 0.08)
        let desired = pendingCorrectionMps * alpha
        let maxStep = 16.0 * dt
        let applied = min(max(desired, -maxStep), maxStep)
        pendingCorrectionMps -= applied
        cur = max(0.0, cur + applied)
        if cur < 0.22 && lastGPSSpeedMps < 0.40 && abs(pendingCorrectionMps) < 0.2 {
            cur = 0
            pendingCorrectionMps = 0
            directionLocked = false
        }
        setVelocityMagnitude(cur)
    }

    private func updateHeadingAndTrip(sample: GPSSample, measuredSpeed: Double, dtGPS: TimeInterval) {
        if sample.courseDegrees >= 0 && measuredSpeed >= 1.2 {
            let rad = sample.courseDegrees * .pi / 180.0
            if !hasHeadingInit {
                headingSin = sin(rad)
                headingCos = cos(rad)
                hasHeadingInit = true
            } else {
                let alpha = measuredSpeed >= 4.0 ? 0.55 : 0.30
                headingSin = headingSin * (1 - alpha) + sin(rad) * alpha
                headingCos = headingCos * (1 - alpha) + cos(rad) * alpha
            }
            let smoothed = atan2(headingSin, headingCos) * 180.0 / .pi
            snapshot.headingDegrees = (smoothed + 360.0).truncatingRemainder(dividingBy: 360.0)
        }

        if let prevCoord = lastValidGPSCoord, sample.horizontalAccuracy <= 35.0 {
            let stepMeters = CoordinateTransform.distanceMeters(from: prevCoord, to: sample.coordinateWGS84)
            let maxPlausibleMeters = max(15.0, (max(measuredSpeed, lastGPSSpeedMps) + 15.0) * max(1.0, dtGPS))
            if stepMeters >= 1.5 && stepMeters <= maxPlausibleMeters && (measuredSpeed >= 0.6 || stepMeters >= 6.0) {
                snapshot.tripDistanceKm += stepMeters / 1000.0
                lastValidGPSCoord = sample.coordinateWGS84
                pendingJumpAnchorCoord = nil
                pendingJumpConfirmCount = 0
            } else if stepMeters > maxPlausibleMeters {
                if let candidate = pendingJumpAnchorCoord {
                    let deltaFromCandidate = CoordinateTransform.distanceMeters(from: candidate, to: sample.coordinateWGS84)
                    if deltaFromCandidate <= maxPlausibleMeters {
                        pendingJumpConfirmCount += 1
                        pendingJumpAnchorCoord = sample.coordinateWGS84
                        if pendingJumpConfirmCount >= 2 {
                            lastValidGPSCoord = sample.coordinateWGS84
                            pendingJumpAnchorCoord = nil
                            pendingJumpConfirmCount = 0
                        }
                    } else {
                        pendingJumpAnchorCoord = sample.coordinateWGS84
                        pendingJumpConfirmCount = 1
                    }
                } else {
                    pendingJumpAnchorCoord = sample.coordinateWGS84
                    pendingJumpConfirmCount = 1
                }
            }
        } else if sample.horizontalAccuracy <= 35.0 {
            lastValidGPSCoord = sample.coordinateWGS84
            pendingJumpAnchorCoord = nil
            pendingJumpConfirmCount = 0
        }

        snapshot.gpsLocked = true
        snapshot.lastCoordinateWGS84 = sample.coordinateWGS84
    }

    private func updateDerivedStats(now: TimeInterval) {
        if let lastGPS = lastGPSTimestamp, (now - lastGPS) > 8.0 {
            snapshot.gpsLocked = false
        }
        let rawKmh = max(0, hypot(vx, vy) * 3.6)
        snapshot.speedKmh = rawKmh < 0.65 ? 0 : rawKmh
        snapshot.displaySpeedKmh = snapshot.speedKmh
        snapshot.longitudinalG = abs(smoothedForwardG) < 0.01 ? 0 : smoothedForwardG

        if let prevTick = lastTickTimestamp, now > prevTick {
            let dt = min(2.0, now - prevTick)
            if snapshot.speedKmh >= 1.5 {
                activeMovingSeconds += dt
                snapshot.rideDurationSeconds += dt
            }
        }
        lastTickTimestamp = now

        if snapshot.speedKmh > snapshot.maxSpeedKmh {
            snapshot.maxSpeedKmh = snapshot.speedKmh
        }
        if activeMovingSeconds >= 3.0 {
            snapshot.avgSpeedKmh = snapshot.tripDistanceKm / (activeMovingSeconds / 3600.0)
        }
    }

    private func effectiveLag(fixAge: TimeInterval) -> TimeInterval {
        min(max(fixAge, 0), 1.5) + min(max(gpsInternalLagSeconds, 0), 2.5)
    }

    private func wrapAngle(_ rad: Double) -> Double {
        atan2(sin(rad), cos(rad))
    }

    private func recordGPSCourse(_ courseDeg: Double?, uptime: TimeInterval) {
        if let courseDeg {
            lastGPSCourseDeg = courseDeg
            lastGPSCourseUptime = uptime
        }
    }

    private func updateWorldNorthOffset(travelAngleRad: Double, courseRad: Double) {
        let measuredNorth = wrapAngle(travelAngleRad + courseRad)
        if let existing = worldNorthOffsetRad {
            let diff = wrapAngle(measuredNorth - existing)
            let alpha = abs(diff) > 0.9 ? 0.65 : 0.35
            worldNorthOffsetRad = wrapAngle(existing + diff * alpha)
        } else {
            worldNorthOffsetRad = measuredNorth
        }
    }

    private func rotateVelocity(toAngle targetAngle: Double, weight: Double) {
        let cur = hypot(vx, vy)
        guard cur > 0.12 else { return }
        let curAngle = atan2(vy, vx)
        let err = wrapAngle(targetAngle - curAngle)
        let newAngle = curAngle + err * min(max(weight, 0.0), 1.0)
        vx = cos(newAngle) * cur
        vy = sin(newAngle) * cur
    }

    private func setVelocityMagnitude(_ targetMag: Double) {
        let mag = max(0, targetMag)
        if mag <= 0.001 {
            vx = 0; vy = 0
            return
        }
        let cur = hypot(vx, vy)
        if cur > 0.12 {
            let ratio = mag / cur
            vx *= ratio
            vy *= ratio
        } else {
            let rMag = hypot(recentDeltaVx, recentDeltaVy)
            if rMag > 0.2 {
                vx = (recentDeltaVx / rMag) * mag
                vy = (recentDeltaVy / rMag) * mag
            } else {
                vx = mag
                vy = 0
            }
        }
    }

    private func recordForwardAccel(uptime: TimeInterval, accelMps2: Double) {
        fwdAccelTrace.append((t: uptime, a: accelMps2))
        let cutoff = uptime - 4.5
        if fwdAccelTrace.count > 260, let idx = fwdAccelTrace.firstIndex(where: { $0.t >= cutoff }), idx > 0 {
            fwdAccelTrace.removeFirst(idx)
        }
    }

    private func integrateForwardAccel(from startTime: TimeInterval, to endTime: TimeInterval) -> Double {
        guard endTime > startTime, !fwdAccelTrace.isEmpty else { return 0 }
        var total = 0.0
        var prevT = startTime
        for sample in fwdAccelTrace where sample.t >= startTime && sample.t <= endTime {
            let step = min(max(sample.t - prevT, 0), 0.10)
            total += sample.a * step
            prevT = sample.t
        }
        return total
    }
}

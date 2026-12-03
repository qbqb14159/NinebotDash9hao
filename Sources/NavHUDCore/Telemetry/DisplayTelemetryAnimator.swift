import Foundation

/// 仪表显示层临界阻尼动画器（物理估计层与画面呈现层解耦）：
/// - 车速：精确解析式临界阻尼弹簧（无过冲）+ 物理摆率上限，真实加速 ~70ms 紧跟，
///   偶发大跳变（如出隧道重锁）在多帧内丝滑滑行过渡，且停稳时干脆归 0；
/// - 彦阳电机功率：快起慢落（上升 35ms 秒冲、回落 160ms 优雅回弹），掠翼光刃观感凌厉跟手；
/// - 纵向加速度 G 值：70ms 指数平滑，滤除残余视觉抖动。
public final class DisplayTelemetryAnimator {
    public struct Output: Equatable, Sendable {
        public var speedKmh: Double
        public var longitudinalG: Double
        public var powerWatts: Int?

        public init(speedKmh: Double, longitudinalG: Double, powerWatts: Int?) {
            self.speedKmh = speedKmh
            self.longitudinalG = longitudinalG
            self.powerWatts = powerWatts
        }
    }

    /// 临界阻尼弹簧自然频率（rad/s，zeta = 1.0 -> 零过冲，26.0 约 150ms 追完 90%，紧跟加减速）
    public var speedSpringOmega: Double = 26.0
    /// 视觉最大爬升/下降速率上限（km/h per second）
    public var maxSpeedSlewUpKmhPerSec: Double = 75.0
    public var maxSpeedSlewDownKmhPerSec: Double = 95.0

    /// 功率快起慢落时间常数（秒）
    public var powerAttackTau: Double = 0.035
    public var powerReleaseTau: Double = 0.160

    private var initialized = false
    private var displayedSpeedKmh: Double = 0
    private var speedVelocityKmhPerSec: Double = 0
    private var displayedG: Double = 0
    private var displayedPowerWatts: Double?

    public init() {}

    public func reset() {
        initialized = false
        displayedSpeedKmh = 0
        speedVelocityKmhPerSec = 0
        displayedG = 0
        displayedPowerWatts = nil
    }

    public func step(
        targetSpeedKmh: Double,
        targetLongitudinalG: Double,
        targetPowerWatts: Int?,
        dt rawDt: TimeInterval,
        speedSpringOmegaOverride: Double? = nil
    ) -> Output {
        let safeRawDt = rawDt.isFinite ? rawDt : (1.0 / 30.0)
        let dt = min(max(safeRawDt, 0.004), 0.15)
        let safeTargetSpeed = targetSpeedKmh.isFinite ? max(0, targetSpeedKmh) : max(0, displayedSpeedKmh)
        let safeTargetG = targetLongitudinalG.isFinite ? min(max(targetLongitudinalG, -4.0), 4.0) : displayedG
        let targetSpeed = safeTargetSpeed

        if !initialized {
            initialized = true
            displayedSpeedKmh = targetSpeed
            speedVelocityKmhPerSec = 0
            displayedG = safeTargetG
            displayedPowerWatts = targetPowerWatts.map(Double.init)
            return Output(speedKmh: displayedSpeedKmh, longitudinalG: displayedG, powerWatts: targetPowerWatts)
        }

        if !displayedSpeedKmh.isFinite { displayedSpeedKmh = targetSpeed }
        if !speedVelocityKmhPerSec.isFinite { speedVelocityKmhPerSec = 0 }
        if !displayedG.isFinite { displayedG = safeTargetG }

        // 1. 速度临界阻尼弹簧解析步进（任意 dt 无条件稳定、零过冲）
        //    原车蓝牙霍尔车速可传入更高自然频率（如 60.0）消除二次平滑拖尾，GPS 模式维持 26.0 防跳字
        let error = targetSpeed - displayedSpeedKmh
        let rawW = speedSpringOmegaOverride ?? speedSpringOmega
        let w = (rawW.isFinite && rawW > 0.1) ? rawW : speedSpringOmega
        let expFactor = exp(-w * dt)
        let c1 = -error
        let c2 = speedVelocityKmhPerSec - w * error
        let newError = -(c1 + c2 * dt) * expFactor
        var proposedSpeed = targetSpeed - newError
        var proposedVel = (c2 - w * (c1 + c2 * dt)) * expFactor

        let delta = proposedSpeed - displayedSpeedKmh
        let maxUp = maxSpeedSlewUpKmhPerSec * dt
        let maxDown = maxSpeedSlewDownKmhPerSec * dt
        if delta > maxUp {
            proposedSpeed = displayedSpeedKmh + maxUp
            proposedVel = maxSpeedSlewUpKmhPerSec
        } else if delta < -maxDown {
            proposedSpeed = displayedSpeedKmh - maxDown
            proposedVel = -maxSpeedSlewDownKmhPerSec
        }

        displayedSpeedKmh = proposedSpeed.isFinite ? max(0, proposedSpeed) : targetSpeed
        speedVelocityKmhPerSec = proposedVel.isFinite ? proposedVel : 0

        if targetSpeed < 0.6 && displayedSpeedKmh < 0.9 {
            displayedSpeedKmh = 0
            speedVelocityKmhPerSec = 0
        }

        // 2. 纵向 G 值 70ms 平滑
        let gAlpha = 1.0 - exp(-dt / 0.07)
        let nextG = displayedG + (safeTargetG - displayedG) * gAlpha
        displayedG = nextG.isFinite ? nextG : safeTargetG

        // 3. 彦阳电机功率快起慢落（负载上升 35ms 秒冲，松油回落 160ms 优雅回弹）
        let smoothedPowerInt: Int?
        if let targetPower = targetPowerWatts.map(Double.init) {
            if let current = displayedPowerWatts, current.isFinite {
                let isMagnitudeRising = abs(targetPower) > abs(current)
                let tau = isMagnitudeRising ? powerAttackTau : powerReleaseTau
                let pAlpha = 1.0 - exp(-dt / tau)
                let next = current + (targetPower - current) * pAlpha
                displayedPowerWatts = next.isFinite ? next : targetPower
                smoothedPowerInt = (displayedPowerWatts ?? targetPower).safeRoundedInt(fallback: targetPowerWatts ?? 0)
            } else {
                displayedPowerWatts = targetPower
                smoothedPowerInt = targetPowerWatts
            }
        } else {
            displayedPowerWatts = nil
            smoothedPowerInt = nil
        }

        return Output(
            speedKmh: displayedSpeedKmh,
            longitudinalG: displayedG,
            powerWatts: smoothedPowerInt
        )
    }
}

import Foundation

/// 氮气加速触发模式
public enum NitroTriggerMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case auto = "auto"
    case powerOnly = "powerOnly"
    case gForceOnly = "gForceOnly"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .auto: return "智能综合（功率优先 / G值兜底）"
        case .powerOnly: return "仅彦阳功率触发"
        case .gForceOnly: return "仅加速 G 值触发"
        }
    }

    public var shortTitle: String {
        switch self {
        case .auto: return "智能"
        case .powerOnly: return "功率"
        case .gForceOnly: return "G值"
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? "auto"
        self = NitroTriggerMode(rawValue: raw) ?? .auto
    }
}

/// 算法触发灵敏度
public enum NitroSensitivity: String, CaseIterable, Codable, Sendable, Identifiable {
    case conservative = "conservative"
    case standard = "standard"
    case aggressive = "aggressive"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .conservative: return "轻度（满把触发）"
        case .standard: return "标准"
        case .aggressive: return "激进（灵敏）"
        }
    }

    public var shortTitle: String {
        switch self {
        case .conservative: return "轻度"
        case .standard: return "标准"
        case .aggressive: return "激进"
        }
    }
}

/// 氮气特效 8 套配色预设
public enum NitroColorPreset: String, CaseIterable, Codable, Sendable, Identifiable {
    case purple = "purple"
    case cyan = "cyan"
    case crimson = "crimson"
    case gold = "gold"
    case emerald = "emerald"
    case pink = "pink"
    case ice = "ice"
    case prism = "prism"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .purple: return "幻影紫"
        case .cyan: return "液氮蓝"
        case .crimson: return "赤焰红"
        case .gold: return "流金焰"
        case .emerald: return "量子绿"
        case .pink: return "霓虹粉"
        case .ice: return "极光银"
        case .prism: return "幻彩光"
        }
    }

    public var primaryHex: UInt32 {
        switch self {
        case .purple: return 0xB054FF
        case .cyan: return 0x22D3FF
        case .crimson: return 0xFF3B5C
        case .gold: return 0xFFBE24
        case .emerald: return 0x2EF284
        case .pink: return 0xFF4CBC
        case .ice: return 0xD8EEFF
        case .prism: return 0xE879F9
        }
    }

    public var secondaryHex: UInt32 {
        switch self {
        case .purple: return 0xEC4899
        case .cyan: return 0x3B82F6
        case .crimson: return 0xFF7A1A
        case .gold: return 0xFF6B00
        case .emerald: return 0x06B6D4
        case .pink: return 0x22D3EE
        case .ice: return 0x7DD3FC
        case .prism: return 0x22D3EE
        }
    }

    public var swatchRGB: (Double, Double, Double) {
        let hex = primaryHex
        return (
            Double((hex >> 16) & 0xFF) / 255.0,
            Double((hex >> 8) & 0xFF) / 255.0,
            Double(hex & 0xFF) / 255.0
        )
    }
}

/// 持久化氮气配置
public struct NitroBoostConfig: Codable, Equatable, Sendable {
    public var enabled: Bool = false
    public var mode: NitroTriggerMode = .auto
    public var sensitivity: NitroSensitivity = .standard
    public var algorithmCooldownEnabled: Bool = true
    public var colorPreset: NitroColorPreset = .purple

    public init(
        enabled: Bool = false,
        mode: NitroTriggerMode = .auto,
        sensitivity: NitroSensitivity = .standard,
        algorithmCooldownEnabled: Bool = true,
        colorPreset: NitroColorPreset = .purple
    ) {
        self.enabled = enabled
        self.mode = mode
        self.sensitivity = sensitivity
        self.algorithmCooldownEnabled = algorithmCooldownEnabled
        self.colorPreset = colorPreset
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        mode = try c.decodeIfPresent(NitroTriggerMode.self, forKey: .mode) ?? .auto
        sensitivity = try c.decodeIfPresent(NitroSensitivity.self, forKey: .sensitivity) ?? .standard
        algorithmCooldownEnabled = try c.decodeIfPresent(Bool.self, forKey: .algorithmCooldownEnabled) ?? true
        colorPreset = try c.decodeIfPresent(NitroColorPreset.self, forKey: .colorPreset) ?? .purple
    }
}

/// 氮气视觉阶段
public enum NitroStage: String, Sendable {
    case inactive
    case strobe
    case warp
    case pureNitro
}

/// 单帧渲染所需的氮气特效状态
public struct NitroRenderState: Sendable, Equatable {
    public var isActive: Bool
    public var stage: NitroStage
    public var elapsedSec: Double
    public var strobeMix: Double
    public var edgeSteadyMix: Double
    public var shuttleMix: Double
    public var takeoverMix: Double
    public var tankPercent: Double
    public var colorPreset: NitroColorPreset
    public var cooldownLocked: Bool
    public var isDemoPreview: Bool

    public init(
        isActive: Bool = false,
        stage: NitroStage = .inactive,
        elapsedSec: Double = 0,
        strobeMix: Double = 0,
        edgeSteadyMix: Double = 0,
        shuttleMix: Double = 0,
        takeoverMix: Double = 0,
        tankPercent: Double = 100,
        colorPreset: NitroColorPreset = .purple,
        cooldownLocked: Bool = false,
        isDemoPreview: Bool = false
    ) {
        self.isActive = isActive
        self.stage = stage
        self.elapsedSec = elapsedSec
        self.strobeMix = strobeMix
        self.edgeSteadyMix = edgeSteadyMix
        self.shuttleMix = shuttleMix
        self.takeoverMix = takeoverMix
        self.tankPercent = tankPercent
        self.colorPreset = colorPreset
        self.cooldownLocked = cooldownLocked
        self.isDemoPreview = isDemoPreview
    }
}

/// 双路径氮气加速检测与三阶段视觉编排状态机（iOS & Android 1:1 算法对齐）
public final class NitroBoostEngine {
    public static let unlockThresholdPercent: Double = 60.0
    public static let drainPercentPerSec: Double = 7.8
    public static let holdDropGraceLimitSec: Double = 1.60
    public static let rechargeDelaySec: Double = 3.0
    public static let postBurstCooldownSec: Double = 10.0
    public static let cruiseRechargePercentPerSec: Double = 3.2
    public static let regenRechargePercentPerSec: Double = 8.5

    private var lastUptime: TimeInterval = -1
    private var virtualTankPercent: Double = 100.0
    private var cooldownLocked: Bool = false
    private var algoActive: Bool = false
    private var rechargeDelayRemainingSec: Double = 0
    private var reigniteCooldownRemainingSec: Double = 0
    private var triggerHoldSec: Double = 0
    private var holdDropGraceSec: Double = 0
    private var learnedPeakWatts: Double = 0
    private var entryElapsed: Double = 0
    private var strobeMix: Double = 0
    private var edgeSteadyMix: Double = 0
    private var shuttleMix: Double = 0
    private var takeoverMix: Double = 0
    private var factorySmoothed: Double = -1
    private var factoryActive: Bool = false

    public init() {}

    public func reset() {
        lastUptime = -1
        virtualTankPercent = 100.0
        cooldownLocked = false
        algoActive = false
        rechargeDelayRemainingSec = 0
        reigniteCooldownRemainingSec = 0
        triggerHoldSec = 0
        holdDropGraceSec = 0
        entryElapsed = 0
        strobeMix = 0
        edgeSteadyMix = 0
        shuttleMix = 0
        takeoverMix = 0
        factorySmoothed = -1
        factoryActive = false
    }

    public func step(
        uptime: TimeInterval,
        config: NitroBoostConfig,
        speedKmh: Double,
        powerWatts: Int?,
        voltageVolts: Double?,
        longitudinalG: Double,
        factoryNosPercent: Int? = nil,
        demoForceActive: Bool = false
    ) -> NitroRenderState {
        let dt: Double
        if lastUptime < 0 || !uptime.isFinite {
            dt = 0.05
        } else {
            dt = min(0.25, max(0.0, uptime - lastUptime))
        }
        lastUptime = uptime

        let enabled = config.enabled || demoForceActive
        guard enabled else {
            decayVisuals(dt: dt)
            return currentState(active: false, config: config, demo: false)
        }

        // 1. 演示预览模式：直接保持满罐激活，完整走完 0~2s 爆闪 -> 2~2.72s 穿梭 -> 纯氮气三阶段
        if demoForceActive {
            virtualTankPercent = max(25.0, virtualTankPercent - dt * 4.5)
            if virtualTankPercent <= 26.0 { virtualTankPercent = 100.0 }
            advanceVisuals(active: true, dt: dt)
            return currentState(active: true, config: config, demo: true)
        }

        // 2. 原厂直读路径（DIS 0x01:0x5E）
        if let rawPct = factoryNosPercent, rawPct >= 0, rawPct <= 100 {
            if factorySmoothed < 0 {
                factorySmoothed = Double(rawPct)
            } else {
                let next = 0.2 * Double(rawPct) + 0.8 * factorySmoothed
                let isDischarging = next < factorySmoothed - 0.05 && rawPct > 0 && speedKmh > 6.0 && (powerWatts ?? 100) >= -20
                factoryActive = isDischarging
                factorySmoothed = next
            }
            virtualTankPercent = Double(rawPct)
        } else {
            factoryActive = false
        }

        // 3. 跨功率 / G 值算法路径（原厂直读若未来接入则自动优先）
        if factoryNosPercent == nil {
            updateAlgorithmicTank(
                dt: dt,
                config: config,
                speedKmh: speedKmh.finiteOr(0),
                powerWatts: powerWatts,
                voltageVolts: voltageVolts,
                longitudinalG: longitudinalG.finiteOr(0)
            )
        } else {
            algoActive = false
        }

        let isActive = factoryActive || algoActive
        advanceVisuals(active: isActive, dt: dt)
        return currentState(active: isActive, config: config, demo: false)
    }

    private func updateAlgorithmicTank(
        dt: Double,
        config: NitroBoostConfig,
        speedKmh: Double,
        powerWatts: Int?,
        voltageVolts: Double?,
        longitudinalG: Double
    ) {
        let isRegen = (powerWatts ?? 0) < -40 || longitudinalG < -0.14
        let v = voltageVolts ?? 60.0
        let floorWatts: Double = v >= 68.0 ? 1800.0 : (v >= 56.0 ? 1200.0 : 650.0)

        let sensitivityRatio: Double
        let gThreshold: Double
        let holdRequired: Double
        switch config.sensitivity {
        case .conservative:
            sensitivityRatio = 0.84; gThreshold = 0.28; holdRequired = 0.55
        case .standard:
            sensitivityRatio = 0.72; gThreshold = 0.20; holdRequired = 0.35
        case .aggressive:
            sensitivityRatio = 0.58; gThreshold = 0.14; holdRequired = 0.20
        }

        let powerDemand: Bool
        if let p = powerWatts {
            let pw = Double(p)
            if pw > learnedPeakWatts && pw >= floorWatts {
                learnedPeakWatts = pw
            }
            let target = max(floorWatts, learnedPeakWatts * sensitivityRatio)
            powerDemand = pw >= target && speedKmh >= 10.0 && !isRegen
        } else {
            powerDemand = false
        }
        let gDemand = longitudinalG >= gThreshold && speedKmh >= 12.0 && !isRegen

        let highDemand: Bool
        switch config.mode {
        case .powerOnly:
            highDemand = powerDemand
        case .gForceOnly:
            highDemand = gDemand
        case .auto:
            highDemand = (powerWatts != nil) ? powerDemand : gDemand
        }

        if reigniteCooldownRemainingSec > 0 {
            reigniteCooldownRemainingSec = max(0, reigniteCooldownRemainingSec - dt)
        }
        if rechargeDelayRemainingSec > 0 {
            rechargeDelayRemainingSec = max(0, rechargeDelayRemainingSec - dt)
        }

        if algoActive {
            if highDemand {
                holdDropGraceSec = 0
            } else {
                holdDropGraceSec += dt
            }
            if config.algorithmCooldownEnabled {
                virtualTankPercent = max(0, virtualTankPercent - Self.drainPercentPerSec * dt)
            }
            let exhausted = config.algorithmCooldownEnabled && virtualTankPercent <= 0.5
            let liftedTooLong = holdDropGraceSec >= Self.holdDropGraceLimitSec || speedKmh < 5.0 || isRegen
            if exhausted || liftedTooLong {
                algoActive = false
                triggerHoldSec = 0
                holdDropGraceSec = 0
                rechargeDelayRemainingSec = Self.rechargeDelaySec
                if exhausted {
                    cooldownLocked = true
                    reigniteCooldownRemainingSec = Self.postBurstCooldownSec
                } else {
                    reigniteCooldownRemainingSec = 2.5
                }
            }
        } else {
            if rechargeDelayRemainingSec <= 0 && virtualTankPercent < 100.0 {
                let rate = isRegen ? Self.regenRechargePercentPerSec : Self.cruiseRechargePercentPerSec
                virtualTankPercent = min(100.0, virtualTankPercent + rate * dt)
            }
            if cooldownLocked && virtualTankPercent >= Self.unlockThresholdPercent && reigniteCooldownRemainingSec <= 0 {
                cooldownLocked = false
            }
            let canIgnite = !cooldownLocked && reigniteCooldownRemainingSec <= 0 && (!config.algorithmCooldownEnabled || virtualTankPercent >= 25.0)
            if canIgnite && highDemand {
                triggerHoldSec += dt
                if triggerHoldSec >= holdRequired {
                    algoActive = true
                    holdDropGraceSec = 0
                }
            } else {
                triggerHoldSec = max(0, triggerHoldSec - dt * 2.0)
            }
        }
    }

    private func advanceVisuals(active: Bool, dt: Double) {
        if active {
            entryElapsed += dt
            if entryElapsed < 2.0 {
                strobeMix = min(1.0, strobeMix + dt * 5.0)
                edgeSteadyMix = max(0.0, edgeSteadyMix - dt * 3.0)
                shuttleMix = 0.0
                takeoverMix = 0.0
            } else if entryElapsed < 2.72 {
                let u = (entryElapsed - 2.0) / 0.72
                strobeMix = max(0.0, 1.0 - u)
                edgeSteadyMix = min(1.0, u * 1.25)
                shuttleMix = min(1.0, u)
                takeoverMix = min(1.0, u * u)
            } else {
                strobeMix = 0.0
                edgeSteadyMix = 1.0
                shuttleMix = 1.0
                takeoverMix = 1.0
            }
        } else {
            decayVisuals(dt: dt)
        }
    }

    private func decayVisuals(dt: Double) {
        entryElapsed = 0
        strobeMix = max(0.0, strobeMix - dt * 3.2)
        edgeSteadyMix = max(0.0, edgeSteadyMix - dt * 2.6)
        shuttleMix = max(0.0, shuttleMix - dt * 2.4)
        takeoverMix = max(0.0, takeoverMix - dt * 2.8)
    }

    private func currentState(active: Bool, config: NitroBoostConfig, demo: Bool) -> NitroRenderState {
        let stage: NitroStage
        if takeoverMix >= 0.98 {
            stage = .pureNitro
        } else if shuttleMix > 0.02 || edgeSteadyMix > 0.02 {
            stage = .warp
        } else if strobeMix > 0.02 {
            stage = .strobe
        } else {
            stage = .inactive
        }
        return NitroRenderState(
            isActive: active || stage != .inactive,
            stage: stage,
            elapsedSec: entryElapsed,
            strobeMix: strobeMix,
            edgeSteadyMix: edgeSteadyMix,
            shuttleMix: shuttleMix,
            takeoverMix: takeoverMix,
            tankPercent: virtualTankPercent,
            colorPreset: config.colorPreset,
            cooldownLocked: cooldownLocked,
            isDemoPreview: demo
        )
    }
}

import Foundation

/// 氮气加速触发模式（与 NinebotDash 1:1 对齐）
public enum NitroTriggerMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case auto = "auto"
    case factoryOnly = "factoryOnly"
    case algorithmOnly = "algorithmOnly"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .auto: return "自动（原厂优先 / 算法兜底）"
        case .factoryOnly: return "仅原厂直读（0x5E）"
        case .algorithmOnly: return "算法模拟（全车型通用）"
        }
    }

    public var shortTitle: String {
        switch self {
        case .auto: return "自动"
        case .factoryOnly: return "原厂"
        case .algorithmOnly: return "算法"
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = ((try? decoder.singleValueContainer().decode(String.self)) ?? "auto")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        switch raw {
        case "auto":
            self = .auto
        case "factoryOnly", "factory":
            self = .factoryOnly
        case "algorithmOnly", "algorithm", "powerOnly", "gForceOnly":
            self = .algorithmOnly
        default:
            self = .auto
        }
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
    public var isFactorySource: Bool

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
        isDemoPreview: Bool = false,
        isFactorySource: Bool = false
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
        self.isFactorySource = isFactorySource
    }
}

/// 双路径氮气加速检测与三阶段视觉编排状态机（与 NinebotDash 1:1 阈值与状态机对齐）
public final class NitroBoostEngine {
    public static let unlockThresholdPercent: Double = 60.0
    public static let drainPercentPerSec: Double = 7.8
    public static let holdDropGraceLimitSec: Double = 1.60
    public static let rechargeDelaySec: Double = 3.0
    public static let postBurstCooldownSec: Double = 10.0
    public static let unlimitedRefractorySec: Double = 3.0
    public static let cruiseRechargePercentPerSec: Double = 3.2
    public static let regenRechargePercentPerSec: Double = 8.5

    private var lastUptime: TimeInterval = -1

    // 路径 1：九号原厂 DIS 0x01:0x5E 状态
    private var sessionFactorySupported: Bool = false
    private var factorySmoothed: Double = -1.0
    private var lastRawFactoryPct: Int = -1
    private var lastProcessedFactoryUptime: TimeInterval = -1.0
    private var factoryFlatPollCount: Int = 0
    private var factoryActive: Bool = false
    private var factoryTankPercent: Double = 0.0

    // 路径 2：跨功率自适应算法状态
    private var virtualTankPercent: Double = 100.0
    private var cooldownLocked: Bool = false
    private var algoActive: Bool = false
    private var rechargeDelayRemainingSec: Double = 0
    private var reigniteCooldownRemainingSec: Double = 0
    private var triggerHoldSec: Double = 0
    private var holdDropGraceSec: Double = 0
    private var learnedPeakWatts: Double = 0
    private var fastPowerWatts: Double = 0
    private var hasPowerHistory: Bool = false
    private var smoothedSpeedKmh: Double = 0
    private var hasSpeedHistory: Bool = false
    private var smoothedAccelKmhPerSec: Double = 0

    // 连接/模式切换追踪
    private var wasBleConnected: Bool = false
    private var wasSimulated: Bool = false

    // 三阶段视觉状态
    private var entryElapsed: Double = 0
    private var strobeMix: Double = 0
    private var edgeSteadyMix: Double = 0
    private var shuttleMix: Double = 0
    private var takeoverMix: Double = 0

    public init() {}

    public func reset() {
        lastUptime = -1
        resetFactoryState()
        virtualTankPercent = 100.0
        cooldownLocked = false
        algoActive = false
        rechargeDelayRemainingSec = 0
        reigniteCooldownRemainingSec = 0
        triggerHoldSec = 0
        holdDropGraceSec = 0
        learnedPeakWatts = 0
        fastPowerWatts = 0
        hasPowerHistory = false
        smoothedSpeedKmh = 0
        hasSpeedHistory = false
        smoothedAccelKmhPerSec = 0
        wasBleConnected = false
        wasSimulated = false
        entryElapsed = 0
        strobeMix = 0
        edgeSteadyMix = 0
        shuttleMix = 0
        takeoverMix = 0
    }

    public func step(
        uptime: TimeInterval,
        config: NitroBoostConfig,
        speedKmh: Double,
        powerWatts: Int?,
        voltageVolts: Double?,
        nominalVoltage: Int? = nil,
        longitudinalG: Double,
        bleConnected: Bool = false,
        factoryNosPercent: Int? = nil,
        factoryNosOpen: Bool? = nil,
        factoryNosUpdatedUptime: TimeInterval? = nil,
        isSimulated: Bool = false,
        demoForceActive: Bool = false
    ) -> NitroRenderState {
        let dt: Double
        if lastUptime < 0 || !uptime.isFinite {
            dt = 0.05
        } else {
            dt = min(0.25, max(0.001, uptime - lastUptime))
        }
        lastUptime = uptime

        let simChanged = wasSimulated != isSimulated
        if wasBleConnected != bleConnected || simChanged {
            wasBleConnected = bleConnected
            wasSimulated = isSimulated
            resetFactoryState()
            if simChanged {
                hasSpeedHistory = false
                hasPowerHistory = false
            }
        }

        let enabled = config.enabled || demoForceActive
        guard enabled else {
            factoryActive = false
            algoActive = false
            triggerHoldSec = 0
            holdDropGraceSec = 0
            decayVisuals(dt: dt)
            return currentState(active: false, tankPercent: virtualTankPercent, config: config, demo: false, isFactorySource: false)
        }

        // 1. 演示预览模式：直接保持满罐激活，完整走完 0~2s 爆闪 -> 2~2.72s 穿梭 -> 纯氮气三阶段
        if demoForceActive {
            virtualTankPercent = max(25.0, virtualTankPercent - dt * 4.5)
            if virtualTankPercent <= 26.0 { virtualTankPercent = 100.0 }
            advanceVisuals(active: true, dt: dt)
            return currentState(active: true, tankPercent: virtualTankPercent, config: config, demo: true, isFactorySource: false)
        }

        let speed = max(0.0, speedKmh.finiteOr(0))
        let g = longitudinalG.finiteOr(0)
        let watts = powerWatts.map(Double.init)

        // 两级平滑速度爬升率（km/h/s），防止 1 km/h 整数阶梯量化引起误判刹车
        if hasSpeedHistory {
            let prevSmoothed = smoothedSpeedKmh
            let sAlpha = 1.0 - exp(-dt / 0.20)
            smoothedSpeedKmh += (speed - smoothedSpeedKmh) * sAlpha
            let rawAccel = min(max((smoothedSpeedKmh - prevSmoothed) / dt, -45.0), 45.0)
            let aAlpha = 1.0 - exp(-dt / 0.20)
            smoothedAccelKmhPerSec += (rawAccel - smoothedAccelKmhPerSec) * aAlpha
        } else {
            hasSpeedHistory = true
            smoothedSpeedKmh = speed
            smoothedAccelKmhPerSec = 0.0
        }

        // 检测已连接九号车辆是否真正支持原厂 DIS 0x01:0x5E（无氮气车型常返 [0x00, 0x00]）
        if !isSimulated && bleConnected,
           let pct = factoryNosPercent,
           let open = factoryNosOpen,
           (open || pct > 0) {
            sessionFactorySupported = true
        }

        let useFactory = !isSimulated && bleConnected && (
            config.mode == .factoryOnly || (config.mode == .auto && sessionFactorySupported)
        )

        if config.mode == .factoryOnly && !useFactory {
            resetFactoryState()
            algoActive = false
            triggerHoldSec = 0
            holdDropGraceSec = 0
            decayVisuals(dt: dt)
            return currentState(active: false, tankPercent: 0, config: config, demo: false, isFactorySource: true)
        }

        if useFactory {
            // 后台温和回充算法气罐，防止骑行中切回算法模式时气罐空置
            algoActive = false
            triggerHoldSec = 0
            holdDropGraceSec = 0
            reigniteCooldownRemainingSec = max(0, reigniteCooldownRemainingSec - dt)
            if config.algorithmCooldownEnabled {
                if rechargeDelayRemainingSec > 0 {
                    rechargeDelayRemainingSec = max(0, rechargeDelayRemainingSec - dt)
                } else {
                    virtualTankPercent = min(100.0, virtualTankPercent + Self.cruiseRechargePercentPerSec * dt)
                    if virtualTankPercent >= Self.unlockThresholdPercent {
                        cooldownLocked = false
                    }
                }
            } else {
                virtualTankPercent = 100.0
                cooldownLocked = false
                rechargeDelayRemainingSec = 0
            }
            stepFactory(
                speed: speed,
                powerWatts: watts,
                nosPercent: factoryNosPercent,
                nosOpen: factoryNosOpen,
                nosUpdatedUptime: factoryNosUpdatedUptime
            )
            advanceVisuals(active: factoryActive, dt: dt)
            return currentState(active: factoryActive, tankPercent: factoryTankPercent, config: config, demo: false, isFactorySource: true)
        }

        // 路径 2：算法兜底路径
        factoryActive = false
        updateAlgorithmicTank(
            dt: dt,
            config: config,
            speed: speed,
            powerWatts: watts,
            longitudinalG: g,
            nominalVoltage: nominalVoltage,
            voltageVolts: voltageVolts
        )
        advanceVisuals(active: algoActive, dt: dt)
        return currentState(active: algoActive, tankPercent: virtualTankPercent, config: config, demo: false, isFactorySource: false)
    }

    private func resetFactoryState() {
        sessionFactorySupported = false
        factorySmoothed = -1.0
        lastRawFactoryPct = -1
        lastProcessedFactoryUptime = -1.0
        factoryFlatPollCount = 0
        factoryActive = false
        factoryTankPercent = 0.0
    }

    // MARK: - 路径 1：九号原厂 DIS 0x01:0x5E（0.2 * newVal + 0.8 * old）

    private func stepFactory(
        speed: Double,
        powerWatts: Double?,
        nosPercent: Int?,
        nosOpen: Bool?,
        nosUpdatedUptime: TimeInterval?
    ) {
        guard let pct = nosPercent, let open = nosOpen else {
            factoryActive = false
            factoryTankPercent = 0.0
            return
        }

        let clampedPct = min(max(pct, 0), 100)
        let level = Double(clampedPct)
        factoryTankPercent = level

        // 帧级安全切断：原厂开关关闭 / 气罐耗尽 / 驻车低速 / 动能回收刹车
        if !open || clampedPct <= 0 || speed < 2.0 || (powerWatts ?? 0.0) < -35.0 {
            factoryActive = false
            if clampedPct <= 0 {
                factorySmoothed = -1.0
                lastRawFactoryPct = 0
            } else if factorySmoothed > level {
                factorySmoothed = level
            }
            factoryFlatPollCount = 0
            if let up = nosUpdatedUptime {
                lastProcessedFactoryUptime = up
            }
            return
        }

        // 严格按每帧新鲜 BLE 0x5E 应答推进官方 0.2/0.8 EMA
        let isNewPacket: Bool
        if let up = nosUpdatedUptime {
            isNewPacket = abs(up - lastProcessedFactoryUptime) > 1e-6
            if isNewPacket {
                lastProcessedFactoryUptime = up
            }
        } else {
            isNewPacket = (clampedPct != lastRawFactoryPct)
        }

        if isNewPacket {
            if factorySmoothed < 0.0 {
                factorySmoothed = level
                factoryActive = false
                factoryFlatPollCount = 0
            } else if clampedPct > lastRawFactoryPct && lastRawFactoryPct >= 0 {
                // 气罐回充中 -> 立即退出氮气并同步 EMA
                factorySmoothed = 0.2 * level + 0.8 * factorySmoothed
                factoryActive = false
                factoryFlatPollCount = 0
            } else {
                if clampedPct == lastRawFactoryPct {
                    factoryFlatPollCount += 1
                } else {
                    factoryFlatPollCount = 0
                }
                let old = factorySmoothed
                let smoothed = 0.2 * level + 0.8 * old
                factorySmoothed = smoothed

                if factoryFlatPollCount >= 2 {
                    // 连续 2 次轮询（~0.85s）不再消耗 -> 消除 EMA 渐近拖尾
                    factoryActive = false
                    factorySmoothed = level
                } else {
                    factoryActive = (old - smoothed) >= 0.05 && open
                }
            }
            lastRawFactoryPct = clampedPct
        }
    }

    // MARK: - 路径 2：跨功率自适应算法路径（与 NinebotDash 阈值 1:1 对齐）

    private func exitAlgoBurst(depleted: Bool, cooldownEnabled: Bool) {
        algoActive = false
        triggerHoldSec = 0.0
        holdDropGraceSec = 0.0
        if cooldownEnabled {
            let locked = depleted || virtualTankPercent < Self.unlockThresholdPercent
            rechargeDelayRemainingSec = Self.rechargeDelaySec
            reigniteCooldownRemainingSec = Self.postBurstCooldownSec
            if locked {
                cooldownLocked = true
            }
        } else {
            rechargeDelayRemainingSec = 0.0
            reigniteCooldownRemainingSec = Self.unlimitedRefractorySec
            cooldownLocked = false
        }
    }

    private func updateAlgorithmicTank(
        dt: Double,
        config: NitroBoostConfig,
        speed: Double,
        powerWatts: Double?,
        longitudinalG: Double,
        nominalVoltage: Int?,
        voltageVolts: Double?
    ) {
        let voltageFloor = Self.inferReferencePowerFloor(
            nominalVoltage: nominalVoltage,
            voltageVolts: voltageVolts
        )

        var dPowerDt = 0.0
        if let w = powerWatts {
            if hasPowerHistory {
                let prevFast = fastPowerWatts
                let pAlpha = 1.0 - exp(-dt / 0.10)
                fastPowerWatts += (w - fastPowerWatts) * pAlpha
                dPowerDt = (fastPowerWatts - prevFast) / dt
            } else {
                hasPowerHistory = true
                fastPowerWatts = w
            }

            let basePeak = max(learnedPeakWatts, voltageFloor)
            if fastPowerWatts > basePeak {
                let upAlpha = 1.0 - exp(-dt / 0.22)
                learnedPeakWatts = basePeak + (fastPowerWatts - basePeak) * upAlpha
            } else {
                // 极慢衰减（~1.5%/min），等红灯不侵蚀已学到的峰值功率包络
                learnedPeakWatts = max(voltageFloor, basePeak * (1.0 - 0.00025 * dt))
            }
        } else {
            hasPowerHistory = false
        }

        let effectiveRefPower = max(voltageFloor, learnedPeakWatts)

        let entryPowerRatio: Double
        let holdPowerRatio: Double
        let entryMinAccelForPower: Double
        let entryG: Double
        let entryAccel: Double
        let debounceSec: Double
        switch config.sensitivity {
        case .aggressive:
            entryPowerRatio = 0.74
            holdPowerRatio = 0.45
            entryMinAccelForPower = 2.4
            entryG = 0.16
            entryAccel = 4.5
            debounceSec = 0.50
        case .standard:
            entryPowerRatio = 0.82
            holdPowerRatio = 0.50
            entryMinAccelForPower = 3.2
            entryG = 0.20
            entryAccel = 5.5
            debounceSec = 0.70
        case .conservative:
            entryPowerRatio = 0.88
            holdPowerRatio = 0.56
            entryMinAccelForPower = 4.2
            entryG = 0.25
            entryAccel = 6.8
            debounceSec = 0.90
        }

        let minActiveSpeed = 6.0
        let brakingOrStopped: Bool
        let isRegen: Bool
        if let watts = powerWatts {
            isRegen = watts < -40.0
            brakingOrStopped = speed < minActiveSpeed
                || watts < -35.0
                || (watts < 120.0 && longitudinalG < -0.18)
                || (watts < 120.0 && smoothedAccelKmhPerSec < -4.5)
                || smoothedAccelKmhPerSec < -7.0
        } else {
            isRegen = longitudinalG < -0.12
            brakingOrStopped = speed < minActiveSpeed
                || smoothedAccelKmhPerSec < -4.2
                || longitudinalG < -0.18
        }

        let rawTrigger: Bool
        let rawHold: Bool
        if let watts = powerWatts {
            let ratio = watts / max(300.0, effectiveRefPower)
            let highOutputTrigger = speed >= 12.0
                && ratio >= entryPowerRatio
                && smoothedAccelKmhPerSec >= entryMinAccelForPower
            let punchTrigger = speed >= 10.0
                && ratio >= max(0.88, entryPowerRatio)
                && dPowerDt >= 0.65 * effectiveRefPower
                && smoothedAccelKmhPerSec >= max(4.8, entryMinAccelForPower + 1.6)
            rawTrigger = !brakingOrStopped && watts > 100.0 && (highOutputTrigger || punchTrigger)

            let holdMinWatts = config.algorithmCooldownEnabled
                ? min(180.0, max(100.0, effectiveRefPower * 0.15))
                : max(100.0, effectiveRefPower * holdPowerRatio)
            rawHold = !brakingOrStopped
                && speed >= 10.0
                && watts >= holdMinWatts
                && smoothedAccelKmhPerSec >= -1.5
        } else {
            rawTrigger = !brakingOrStopped
                && speed >= 14.0
                && (smoothedAccelKmhPerSec >= entryAccel
                    || (longitudinalG >= entryG && smoothedAccelKmhPerSec >= entryAccel * 0.60))
            if config.algorithmCooldownEnabled {
                rawHold = !brakingOrStopped
                    && speed >= 12.0
                    && smoothedAccelKmhPerSec >= -1.2
            } else {
                rawHold = !brakingOrStopped
                    && speed >= 9.0
                    && (smoothedAccelKmhPerSec >= max(1.2, entryAccel * 0.25)
                        || (longitudinalG >= max(0.07, entryG * 0.40) && smoothedAccelKmhPerSec >= 0.4))
            }
        }

        if config.algorithmCooldownEnabled {
            if !algoActive {
                reigniteCooldownRemainingSec = max(0.0, reigniteCooldownRemainingSec - dt)
                if cooldownLocked && virtualTankPercent >= Self.unlockThresholdPercent {
                    cooldownLocked = false
                }
                let canIgnite = !cooldownLocked
                    && virtualTankPercent >= Self.unlockThresholdPercent
                    && reigniteCooldownRemainingSec <= 0.0

                if canIgnite && rawTrigger {
                    triggerHoldSec += dt
                    if triggerHoldSec >= debounceSec {
                        algoActive = true
                        holdDropGraceSec = 0.0
                        rechargeDelayRemainingSec = 0.0
                    }
                } else {
                    triggerHoldSec = max(0.0, triggerHoldSec - dt * 1.8)
                }

                if !algoActive {
                    if rechargeDelayRemainingSec > 0.0 {
                        rechargeDelayRemainingSec = max(0.0, rechargeDelayRemainingSec - dt)
                    } else {
                        let rate = isRegen ? Self.regenRechargePercentPerSec : Self.cruiseRechargePercentPerSec
                        virtualTankPercent = min(100.0, virtualTankPercent + rate * dt)
                        if cooldownLocked && virtualTankPercent >= Self.unlockThresholdPercent {
                            cooldownLocked = false
                        }
                    }
                }
            } else {
                virtualTankPercent = max(0.0, virtualTankPercent - Self.drainPercentPerSec * dt)
                if virtualTankPercent <= 0.01 {
                    virtualTankPercent = 0.0
                    exitAlgoBurst(depleted: true, cooldownEnabled: true)
                } else if brakingOrStopped {
                    exitAlgoBurst(depleted: false, cooldownEnabled: true)
                } else if !rawHold {
                    holdDropGraceSec += dt
                    if holdDropGraceSec >= Self.holdDropGraceLimitSec {
                        exitAlgoBurst(depleted: false, cooldownEnabled: true)
                    }
                } else {
                    holdDropGraceSec = max(0.0, holdDropGraceSec - dt * 3.0)
                }
            }
        } else {
            cooldownLocked = false
            rechargeDelayRemainingSec = 0.0
            virtualTankPercent = 100.0

            if !algoActive {
                reigniteCooldownRemainingSec = max(0.0, reigniteCooldownRemainingSec - dt)
                if reigniteCooldownRemainingSec <= 0.0 && rawTrigger {
                    triggerHoldSec += dt
                    if triggerHoldSec >= debounceSec {
                        algoActive = true
                        holdDropGraceSec = 0.0
                    }
                } else {
                    triggerHoldSec = max(0.0, triggerHoldSec - dt * 1.8)
                }
            } else if brakingOrStopped {
                exitAlgoBurst(depleted: false, cooldownEnabled: false)
            } else if !rawHold {
                holdDropGraceSec += dt
                if holdDropGraceSec >= Self.holdDropGraceLimitSec {
                    exitAlgoBurst(depleted: false, cooldownEnabled: false)
                }
            } else {
                holdDropGraceSec = max(0.0, holdDropGraceSec - dt * 3.0)
            }
        }
    }

    public static func inferReferencePowerFloor(nominalVoltage: Int?, voltageVolts: Double?) -> Double {
        if let nom = nominalVoltage, nom > 0 {
            if nom <= 48 { return 650.0 }
            if nom <= 64 { return 1200.0 }
            return 1800.0
        }
        if let v = voltageVolts, v >= 20.0 {
            if v <= 57.5 { return 650.0 }
            if v <= 69.5 { return 1200.0 }
            return 1800.0
        }
        return 800.0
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

    private func currentState(
        active: Bool,
        tankPercent: Double,
        config: NitroBoostConfig,
        demo: Bool,
        isFactorySource: Bool
    ) -> NitroRenderState {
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
            tankPercent: tankPercent,
            colorPreset: config.colorPreset,
            cooldownLocked: isFactorySource ? false : cooldownLocked,
            isDemoPreview: demo,
            isFactorySource: isFactorySource
        )
    }
}

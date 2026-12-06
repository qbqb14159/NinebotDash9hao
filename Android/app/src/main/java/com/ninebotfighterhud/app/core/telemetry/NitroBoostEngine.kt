package com.ninebotfighterhud.app.core.telemetry

import com.ninebotfighterhud.app.core.models.finiteOr
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min

/** 氮气加速触发模式（与 NinebotDash & iOS NitroTriggerMode 1:1 对齐） */
enum class NitroTriggerMode(val rawValue: String, val title: String, val shortTitle: String) {
    AUTO("auto", "自动（原厂优先 / 算法兜底）", "自动"),
    FACTORY_ONLY("factoryOnly", "仅原厂直读（0x5E）", "原厂"),
    ALGORITHM_ONLY("algorithmOnly", "算法模拟（全车型通用）", "算法");

    companion object {
        fun fromRaw(raw: String?): NitroTriggerMode = when (raw?.trim()) {
            "auto" -> AUTO
            "factoryOnly", "factory" -> FACTORY_ONLY
            "algorithmOnly", "algorithm", "powerOnly", "gForceOnly" -> ALGORITHM_ONLY
            else -> AUTO
        }
    }
}

/** 算法触发灵敏度 */
enum class NitroSensitivity(val rawValue: String, val title: String, val shortTitle: String) {
    CONSERVATIVE("conservative", "轻度（满把触发）", "轻度"),
    STANDARD("standard", "标准", "标准"),
    AGGRESSIVE("aggressive", "激进（灵敏）", "激进");

    companion object {
        fun fromRaw(raw: String?): NitroSensitivity =
            entries.firstOrNull { it.rawValue == raw } ?: STANDARD
    }
}

/** 氮气特效 8 套配色预设 */
enum class NitroColorPreset(
    val rawValue: String,
    val title: String,
    val primaryHex: Int,
    val secondaryHex: Int
) {
    PURPLE("purple", "幻影紫", 0xB054FF, 0xEC4899),
    CYAN("cyan", "液氮蓝", 0x22D3FF, 0x3B82F6),
    CRIMSON("crimson", "赤焰红", 0xFF3B5C, 0xFF7A1A),
    GOLD("gold", "流金焰", 0xFFBE24, 0xFF6B00),
    EMERALD("emerald", "量子绿", 0x2EF284, 0x06B6D4),
    PINK("pink", "霓虹粉", 0xFF4CBC, 0x22D3EE),
    ICE("ice", "极光银", 0xD8EEFF, 0x7DD3FC),
    PRISM("prism", "幻彩光", 0xE879F9, 0x22D3EE);

    companion object {
        fun fromRaw(raw: String?): NitroColorPreset =
            entries.firstOrNull { it.rawValue == raw } ?: PURPLE
    }
}

/** 持久化氮气配置 */
data class NitroBoostConfig(
    val enabled: Boolean = false,
    val mode: NitroTriggerMode = NitroTriggerMode.AUTO,
    val sensitivity: NitroSensitivity = NitroSensitivity.STANDARD,
    val algorithmCooldownEnabled: Boolean = true,
    val colorPreset: NitroColorPreset = NitroColorPreset.PURPLE
)

/** 氮气视觉阶段 */
enum class NitroStage {
    INACTIVE,
    STROBE,
    WARP,
    PURE_NITRO
}

/** 单帧渲染所需的氮气特效状态 */
data class NitroRenderState(
    val isActive: Boolean = false,
    val stage: NitroStage = NitroStage.INACTIVE,
    val elapsedSec: Double = 0.0,
    val strobeMix: Double = 0.0,
    val edgeSteadyMix: Double = 0.0,
    val shuttleMix: Double = 0.0,
    val takeoverMix: Double = 0.0,
    val tankPercent: Double = 100.0,
    val colorPreset: NitroColorPreset = NitroColorPreset.PURPLE,
    val cooldownLocked: Boolean = false,
    val isDemoPreview: Boolean = false,
    val isFactorySource: Boolean = false
)

/** 双路径氮气加速检测与三阶段视觉编排状态机（与 NinebotDash & iOS NitroBoostEngine 1:1 阈值与状态机对齐） */
class NitroBoostEngine {
    companion object {
        const val UNLOCK_THRESHOLD_PERCENT = 60.0
        const val DRAIN_PERCENT_PER_SEC = 7.8
        const val HOLD_DROP_GRACE_LIMIT_SEC = 1.60
        const val RECHARGE_DELAY_SEC = 3.0
        const val POST_BURST_COOLDOWN_SEC = 10.0
        const val UNLIMITED_REFRACTORY_SEC = 3.0
        const val CRUISE_RECHARGE_PERCENT_PER_SEC = 3.2
        const val REGEN_RECHARGE_PERCENT_PER_SEC = 8.5

        fun inferReferencePowerFloor(nominalVoltage: Int?, voltageVolts: Double?): Double {
            if (nominalVoltage != null && nominalVoltage > 0) {
                if (nominalVoltage <= 48) return 650.0
                if (nominalVoltage <= 64) return 1200.0
                return 1800.0
            }
            if (voltageVolts != null && voltageVolts >= 20.0) {
                if (voltageVolts <= 57.5) return 650.0
                if (voltageVolts <= 69.5) return 1200.0
                return 1800.0
            }
            return 800.0
        }
    }

    private var lastUptime = -1.0

    // 路径 1：九号原厂 DIS 0x01:0x5E 状态
    private var sessionFactorySupported = false
    private var factorySmoothed = -1.0
    private var lastRawFactoryPct = -1
    private var lastProcessedFactoryUptime = -1.0
    private var factoryFlatPollCount = 0
    private var factoryActive = false
    private var factoryTankPercent = 0.0

    // 路径 2：跨功率自适应算法状态
    private var virtualTankPercent = 100.0
    private var cooldownLocked = false
    private var algoActive = false
    private var rechargeDelayRemainingSec = 0.0
    private var reigniteCooldownRemainingSec = 0.0
    private var triggerHoldSec = 0.0
    private var holdDropGraceSec = 0.0
    private var learnedPeakWatts = 0.0
    private var fastPowerWatts = 0.0
    private var hasPowerHistory = false
    private var smoothedSpeedKmh = 0.0
    private var hasSpeedHistory = false
    private var smoothedAccelKmhPerSec = 0.0

    // 连接/模式切换追踪
    private var wasBleConnected = false
    private var wasSimulated = false

    // 三阶段视觉状态
    private var entryElapsed = 0.0
    private var strobeMix = 0.0
    private var edgeSteadyMix = 0.0
    private var shuttleMix = 0.0
    private var takeoverMix = 0.0

    fun reset() {
        lastUptime = -1.0
        resetFactoryState()
        virtualTankPercent = 100.0
        cooldownLocked = false
        algoActive = false
        rechargeDelayRemainingSec = 0.0
        reigniteCooldownRemainingSec = 0.0
        triggerHoldSec = 0.0
        holdDropGraceSec = 0.0
        learnedPeakWatts = 0.0
        fastPowerWatts = 0.0
        hasPowerHistory = false
        smoothedSpeedKmh = 0.0
        hasSpeedHistory = false
        smoothedAccelKmhPerSec = 0.0
        wasBleConnected = false
        wasSimulated = false
        entryElapsed = 0.0
        strobeMix = 0.0
        edgeSteadyMix = 0.0
        shuttleMix = 0.0
        takeoverMix = 0.0
    }

    fun step(
        uptime: Double,
        config: NitroBoostConfig,
        speedKmh: Double,
        powerWatts: Int?,
        voltageVolts: Double?,
        nominalVoltage: Int? = null,
        longitudinalG: Double,
        bleConnected: Boolean = false,
        factoryNosPercent: Int? = null,
        factoryNosOpen: Boolean? = null,
        factoryNosUpdatedUptime: Double? = null,
        isSimulated: Boolean = false,
        demoForceActive: Boolean = false
    ): NitroRenderState {
        val dt = if (lastUptime < 0.0 || !uptime.isFinite()) {
            0.05
        } else {
            min(0.25, max(0.001, uptime - lastUptime))
        }
        lastUptime = uptime

        val simChanged = wasSimulated != isSimulated
        if (wasBleConnected != bleConnected || simChanged) {
            wasBleConnected = bleConnected
            wasSimulated = isSimulated
            resetFactoryState()
            if (simChanged) {
                hasSpeedHistory = false
                hasPowerHistory = false
            }
        }

        val enabled = config.enabled || demoForceActive
        if (!enabled) {
            factoryActive = false
            algoActive = false
            triggerHoldSec = 0.0
            holdDropGraceSec = 0.0
            decayVisuals(dt)
            return currentState(
                active = false,
                tankPercent = virtualTankPercent,
                config = config,
                demo = false,
                isFactorySource = false
            )
        }

        // 1. 演示预览模式：直接保持满罐激活，完整走完 0~2s 爆闪 -> 2~2.72s 穿梭 -> 纯氮气三阶段
        if (demoForceActive) {
            virtualTankPercent = max(25.0, virtualTankPercent - dt * 4.5)
            if (virtualTankPercent <= 26.0) virtualTankPercent = 100.0
            advanceVisuals(active = true, dt = dt)
            return currentState(
                active = true,
                tankPercent = virtualTankPercent,
                config = config,
                demo = true,
                isFactorySource = false
            )
        }

        val speed = max(0.0, speedKmh.finiteOr(0.0))
        val g = longitudinalG.finiteOr(0.0)
        val watts = powerWatts?.toDouble()

        // 两级平滑速度爬升率（km/h/s），防止 1 km/h 整数阶梯量化引起误判刹车
        if (hasSpeedHistory) {
            val prevSmoothed = smoothedSpeedKmh
            val sAlpha = 1.0 - exp(-dt / 0.20)
            smoothedSpeedKmh += (speed - smoothedSpeedKmh) * sAlpha
            val rawAccel = min(max((smoothedSpeedKmh - prevSmoothed) / dt, -45.0), 45.0)
            val aAlpha = 1.0 - exp(-dt / 0.20)
            smoothedAccelKmhPerSec += (rawAccel - smoothedAccelKmhPerSec) * aAlpha
        } else {
            hasSpeedHistory = true
            smoothedSpeedKmh = speed
            smoothedAccelKmhPerSec = 0.0
        }

        // 检测已连接九号车辆是否真正支持原厂 DIS 0x01:0x5E（无氮气车型常返 [0x00, 0x00]）
        if (!isSimulated && bleConnected &&
            factoryNosPercent != null && factoryNosOpen != null &&
            (factoryNosOpen || factoryNosPercent > 0)
        ) {
            sessionFactorySupported = true
        }

        val useFactory = !isSimulated && bleConnected && (
            config.mode == NitroTriggerMode.FACTORY_ONLY ||
                (config.mode == NitroTriggerMode.AUTO && sessionFactorySupported)
            )

        if (config.mode == NitroTriggerMode.FACTORY_ONLY && !useFactory) {
            resetFactoryState()
            algoActive = false
            triggerHoldSec = 0.0
            holdDropGraceSec = 0.0
            decayVisuals(dt)
            return currentState(
                active = false,
                tankPercent = 0.0,
                config = config,
                demo = false,
                isFactorySource = true
            )
        }

        if (useFactory) {
            // 后台温和回充算法气罐，防止骑行中切回算法模式时气罐空置
            algoActive = false
            triggerHoldSec = 0.0
            holdDropGraceSec = 0.0
            reigniteCooldownRemainingSec = max(0.0, reigniteCooldownRemainingSec - dt)
            if (config.algorithmCooldownEnabled) {
                if (rechargeDelayRemainingSec > 0.0) {
                    rechargeDelayRemainingSec = max(0.0, rechargeDelayRemainingSec - dt)
                } else {
                    virtualTankPercent = min(100.0, virtualTankPercent + CRUISE_RECHARGE_PERCENT_PER_SEC * dt)
                    if (virtualTankPercent >= UNLOCK_THRESHOLD_PERCENT) {
                        cooldownLocked = false
                    }
                }
            } else {
                virtualTankPercent = 100.0
                cooldownLocked = false
                rechargeDelayRemainingSec = 0.0
            }
            stepFactory(
                speed = speed,
                powerWatts = watts,
                nosPercent = factoryNosPercent,
                nosOpen = factoryNosOpen,
                nosUpdatedUptime = factoryNosUpdatedUptime
            )
            advanceVisuals(active = factoryActive, dt = dt)
            return currentState(
                active = factoryActive,
                tankPercent = factoryTankPercent,
                config = config,
                demo = false,
                isFactorySource = true
            )
        }

        // 路径 2：算法兜底路径
        factoryActive = false
        updateAlgorithmicTank(
            dt = dt,
            config = config,
            speed = speed,
            powerWatts = watts,
            longitudinalG = g,
            nominalVoltage = nominalVoltage,
            voltageVolts = voltageVolts
        )
        advanceVisuals(active = algoActive, dt = dt)
        return currentState(
            active = algoActive,
            tankPercent = virtualTankPercent,
            config = config,
            demo = false,
            isFactorySource = false
        )
    }

    private fun resetFactoryState() {
        sessionFactorySupported = false
        factorySmoothed = -1.0
        lastRawFactoryPct = -1
        lastProcessedFactoryUptime = -1.0
        factoryFlatPollCount = 0
        factoryActive = false
        factoryTankPercent = 0.0
    }

    // 路径 1：九号原厂 DIS 0x01:0x5E（0.2 * newVal + 0.8 * old）
    private fun stepFactory(
        speed: Double,
        powerWatts: Double?,
        nosPercent: Int?,
        nosOpen: Boolean?,
        nosUpdatedUptime: Double?
    ) {
        if (nosPercent == null || nosOpen == null) {
            factoryActive = false
            factoryTankPercent = 0.0
            return
        }

        val clampedPct = min(max(nosPercent, 0), 100)
        val level = clampedPct.toDouble()
        factoryTankPercent = level

        // 帧级安全切断：原厂开关关闭 / 气罐耗尽 / 驻车低速 / 动能回收刹车
        if (!nosOpen || clampedPct <= 0 || speed < 2.0 || (powerWatts ?: 0.0) < -35.0) {
            factoryActive = false
            if (clampedPct <= 0) {
                factorySmoothed = -1.0
                lastRawFactoryPct = 0
            } else if (factorySmoothed > level) {
                factorySmoothed = level
            }
            factoryFlatPollCount = 0
            if (nosUpdatedUptime != null) {
                lastProcessedFactoryUptime = nosUpdatedUptime
            }
            return
        }

        // 严格按每帧新鲜 BLE 0x5E 应答推进官方 0.2/0.8 EMA
        val isNewPacket = if (nosUpdatedUptime != null) {
            val fresh = abs(nosUpdatedUptime - lastProcessedFactoryUptime) > 1e-6
            if (fresh) {
                lastProcessedFactoryUptime = nosUpdatedUptime
            }
            fresh
        } else {
            clampedPct != lastRawFactoryPct
        }

        if (isNewPacket) {
            if (factorySmoothed < 0.0) {
                factorySmoothed = level
                factoryActive = false
                factoryFlatPollCount = 0
            } else if (clampedPct > lastRawFactoryPct && lastRawFactoryPct >= 0) {
                // 气罐回充中 -> 立即退出氮气并同步 EMA
                factorySmoothed = 0.2 * level + 0.8 * factorySmoothed
                factoryActive = false
                factoryFlatPollCount = 0
            } else {
                if (clampedPct == lastRawFactoryPct) {
                    factoryFlatPollCount += 1
                } else {
                    factoryFlatPollCount = 0
                }
                val old = factorySmoothed
                val smoothed = 0.2 * level + 0.8 * old
                factorySmoothed = smoothed

                if (factoryFlatPollCount >= 2) {
                    // 连续 2 次轮询（~0.85s）不再消耗 -> 消除 EMA 渐近拖尾
                    factoryActive = false
                    factorySmoothed = level
                } else {
                    factoryActive = (old - smoothed) >= 0.05 && nosOpen
                }
            }
            lastRawFactoryPct = clampedPct
        }
    }

    // 路径 2：跨功率自适应算法路径（与 NinebotDash 阈值 1:1 对齐）
    private fun exitAlgoBurst(depleted: Boolean, cooldownEnabled: Boolean) {
        algoActive = false
        triggerHoldSec = 0.0
        holdDropGraceSec = 0.0
        if (cooldownEnabled) {
            val locked = depleted || virtualTankPercent < UNLOCK_THRESHOLD_PERCENT
            rechargeDelayRemainingSec = RECHARGE_DELAY_SEC
            reigniteCooldownRemainingSec = POST_BURST_COOLDOWN_SEC
            if (locked) {
                cooldownLocked = true
            }
        } else {
            rechargeDelayRemainingSec = 0.0
            reigniteCooldownRemainingSec = UNLIMITED_REFRACTORY_SEC
            cooldownLocked = false
        }
    }

    private fun updateAlgorithmicTank(
        dt: Double,
        config: NitroBoostConfig,
        speed: Double,
        powerWatts: Double?,
        longitudinalG: Double,
        nominalVoltage: Int?,
        voltageVolts: Double?
    ) {
        val voltageFloor = inferReferencePowerFloor(
            nominalVoltage = nominalVoltage,
            voltageVolts = voltageVolts
        )

        var dPowerDt = 0.0
        if (powerWatts != null) {
            if (hasPowerHistory) {
                val prevFast = fastPowerWatts
                val pAlpha = 1.0 - exp(-dt / 0.10)
                fastPowerWatts += (powerWatts - fastPowerWatts) * pAlpha
                dPowerDt = (fastPowerWatts - prevFast) / dt
            } else {
                hasPowerHistory = true
                fastPowerWatts = powerWatts
            }

            val basePeak = max(learnedPeakWatts, voltageFloor)
            if (fastPowerWatts > basePeak) {
                val upAlpha = 1.0 - exp(-dt / 0.22)
                learnedPeakWatts = basePeak + (fastPowerWatts - basePeak) * upAlpha
            } else {
                // 极慢衰减（~1.5%/min），等红灯不侵蚀已学到的峰值功率包络
                learnedPeakWatts = max(voltageFloor, basePeak * (1.0 - 0.00025 * dt))
            }
        } else {
            hasPowerHistory = false
        }

        val effectiveRefPower = max(voltageFloor, learnedPeakWatts)

        val entryPowerRatio: Double
        val holdPowerRatio: Double
        val entryMinAccelForPower: Double
        val entryG: Double
        val entryAccel: Double
        val debounceSec: Double
        when (config.sensitivity) {
            NitroSensitivity.AGGRESSIVE -> {
                entryPowerRatio = 0.74
                holdPowerRatio = 0.45
                entryMinAccelForPower = 2.4
                entryG = 0.16
                entryAccel = 4.5
                debounceSec = 0.50
            }
            NitroSensitivity.STANDARD -> {
                entryPowerRatio = 0.82
                holdPowerRatio = 0.50
                entryMinAccelForPower = 3.2
                entryG = 0.20
                entryAccel = 5.5
                debounceSec = 0.70
            }
            NitroSensitivity.CONSERVATIVE -> {
                entryPowerRatio = 0.88
                holdPowerRatio = 0.56
                entryMinAccelForPower = 4.2
                entryG = 0.25
                entryAccel = 6.8
                debounceSec = 0.90
            }
        }

        val minActiveSpeed = 6.0
        val brakingOrStopped: Boolean
        val isRegen: Boolean
        if (powerWatts != null) {
            isRegen = powerWatts < -40.0
            brakingOrStopped = speed < minActiveSpeed ||
                powerWatts < -35.0 ||
                (powerWatts < 120.0 && longitudinalG < -0.18) ||
                (powerWatts < 120.0 && smoothedAccelKmhPerSec < -4.5) ||
                smoothedAccelKmhPerSec < -7.0
        } else {
            isRegen = longitudinalG < -0.12
            brakingOrStopped = speed < minActiveSpeed ||
                smoothedAccelKmhPerSec < -4.2 ||
                longitudinalG < -0.18
        }

        val rawTrigger: Boolean
        val rawHold: Boolean
        if (powerWatts != null) {
            val ratio = powerWatts / max(300.0, effectiveRefPower)
            val highOutputTrigger = speed >= 12.0 &&
                ratio >= entryPowerRatio &&
                smoothedAccelKmhPerSec >= entryMinAccelForPower
            val punchTrigger = speed >= 10.0 &&
                ratio >= max(0.88, entryPowerRatio) &&
                dPowerDt >= 0.65 * effectiveRefPower &&
                smoothedAccelKmhPerSec >= max(4.8, entryMinAccelForPower + 1.6)
            rawTrigger = !brakingOrStopped && powerWatts > 100.0 && (highOutputTrigger || punchTrigger)

            val holdMinWatts = if (config.algorithmCooldownEnabled) {
                min(180.0, max(100.0, effectiveRefPower * 0.15))
            } else {
                max(100.0, effectiveRefPower * holdPowerRatio)
            }
            rawHold = !brakingOrStopped &&
                speed >= 10.0 &&
                powerWatts >= holdMinWatts &&
                smoothedAccelKmhPerSec >= -1.5
        } else {
            rawTrigger = !brakingOrStopped &&
                speed >= 14.0 &&
                (smoothedAccelKmhPerSec >= entryAccel ||
                    (longitudinalG >= entryG && smoothedAccelKmhPerSec >= entryAccel * 0.60))
            rawHold = if (config.algorithmCooldownEnabled) {
                !brakingOrStopped &&
                    speed >= 12.0 &&
                    smoothedAccelKmhPerSec >= -1.2
            } else {
                !brakingOrStopped &&
                    speed >= 9.0 &&
                    (smoothedAccelKmhPerSec >= max(1.2, entryAccel * 0.25) ||
                        (longitudinalG >= max(0.07, entryG * 0.40) && smoothedAccelKmhPerSec >= 0.4))
            }
        }

        if (config.algorithmCooldownEnabled) {
            if (!algoActive) {
                reigniteCooldownRemainingSec = max(0.0, reigniteCooldownRemainingSec - dt)
                if (cooldownLocked && virtualTankPercent >= UNLOCK_THRESHOLD_PERCENT) {
                    cooldownLocked = false
                }
                val canIgnite = !cooldownLocked &&
                    virtualTankPercent >= UNLOCK_THRESHOLD_PERCENT &&
                    reigniteCooldownRemainingSec <= 0.0

                if (canIgnite && rawTrigger) {
                    triggerHoldSec += dt
                    if (triggerHoldSec >= debounceSec) {
                        algoActive = true
                        holdDropGraceSec = 0.0
                        rechargeDelayRemainingSec = 0.0
                    }
                } else {
                    triggerHoldSec = max(0.0, triggerHoldSec - dt * 1.8)
                }

                if (!algoActive) {
                    if (rechargeDelayRemainingSec > 0.0) {
                        rechargeDelayRemainingSec = max(0.0, rechargeDelayRemainingSec - dt)
                    } else {
                        val rate = if (isRegen) REGEN_RECHARGE_PERCENT_PER_SEC else CRUISE_RECHARGE_PERCENT_PER_SEC
                        virtualTankPercent = min(100.0, virtualTankPercent + rate * dt)
                        if (cooldownLocked && virtualTankPercent >= UNLOCK_THRESHOLD_PERCENT) {
                            cooldownLocked = false
                        }
                    }
                }
            } else {
                virtualTankPercent = max(0.0, virtualTankPercent - DRAIN_PERCENT_PER_SEC * dt)
                if (virtualTankPercent <= 0.01) {
                    virtualTankPercent = 0.0
                    exitAlgoBurst(depleted = true, cooldownEnabled = true)
                } else if (brakingOrStopped) {
                    exitAlgoBurst(depleted = false, cooldownEnabled = true)
                } else if (!rawHold) {
                    holdDropGraceSec += dt
                    if (holdDropGraceSec >= HOLD_DROP_GRACE_LIMIT_SEC) {
                        exitAlgoBurst(depleted = false, cooldownEnabled = true)
                    }
                } else {
                    holdDropGraceSec = max(0.0, holdDropGraceSec - dt * 3.0)
                }
            }
        } else {
            cooldownLocked = false
            rechargeDelayRemainingSec = 0.0
            virtualTankPercent = 100.0

            if (!algoActive) {
                reigniteCooldownRemainingSec = max(0.0, reigniteCooldownRemainingSec - dt)
                if (reigniteCooldownRemainingSec <= 0.0 && rawTrigger) {
                    triggerHoldSec += dt
                    if (triggerHoldSec >= debounceSec) {
                        algoActive = true
                        holdDropGraceSec = 0.0
                    }
                } else {
                    triggerHoldSec = max(0.0, triggerHoldSec - dt * 1.8)
                }
            } else if (brakingOrStopped) {
                exitAlgoBurst(depleted = false, cooldownEnabled = false)
            } else if (!rawHold) {
                holdDropGraceSec += dt
                if (holdDropGraceSec >= HOLD_DROP_GRACE_LIMIT_SEC) {
                    exitAlgoBurst(depleted = false, cooldownEnabled = false)
                }
            } else {
                holdDropGraceSec = max(0.0, holdDropGraceSec - dt * 3.0)
            }
        }
    }

    private fun advanceVisuals(active: Boolean, dt: Double) {
        if (active) {
            entryElapsed += dt
            when {
                entryElapsed < 2.0 -> {
                    strobeMix = min(1.0, strobeMix + dt * 5.0)
                    edgeSteadyMix = max(0.0, edgeSteadyMix - dt * 3.0)
                    shuttleMix = 0.0
                    takeoverMix = 0.0
                }
                entryElapsed < 2.72 -> {
                    val u = (entryElapsed - 2.0) / 0.72
                    strobeMix = max(0.0, 1.0 - u)
                    edgeSteadyMix = min(1.0, u * 1.25)
                    shuttleMix = min(1.0, u)
                    takeoverMix = min(1.0, u * u)
                }
                else -> {
                    strobeMix = 0.0
                    edgeSteadyMix = 1.0
                    shuttleMix = 1.0
                    takeoverMix = 1.0
                }
            }
        } else {
            decayVisuals(dt)
        }
    }

    private fun decayVisuals(dt: Double) {
        entryElapsed = 0.0
        strobeMix = max(0.0, strobeMix - dt * 3.2)
        edgeSteadyMix = max(0.0, edgeSteadyMix - dt * 2.6)
        shuttleMix = max(0.0, shuttleMix - dt * 2.4)
        takeoverMix = max(0.0, takeoverMix - dt * 2.8)
    }

    private fun currentState(
        active: Boolean,
        tankPercent: Double,
        config: NitroBoostConfig,
        demo: Boolean,
        isFactorySource: Boolean
    ): NitroRenderState {
        val stage = when {
            takeoverMix >= 0.98 -> NitroStage.PURE_NITRO
            shuttleMix > 0.02 || edgeSteadyMix > 0.02 -> NitroStage.WARP
            strobeMix > 0.02 -> NitroStage.STROBE
            else -> NitroStage.INACTIVE
        }
        return NitroRenderState(
            isActive = active || stage != NitroStage.INACTIVE,
            stage = stage,
            elapsedSec = entryElapsed,
            strobeMix = strobeMix,
            edgeSteadyMix = edgeSteadyMix,
            shuttleMix = shuttleMix,
            takeoverMix = takeoverMix,
            tankPercent = tankPercent,
            colorPreset = config.colorPreset,
            cooldownLocked = if (isFactorySource) false else cooldownLocked,
            isDemoPreview = demo,
            isFactorySource = isFactorySource
        )
    }
}

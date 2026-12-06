package com.ninebotfighterhud.app.core.telemetry

import com.ninebotfighterhud.app.core.models.finiteOr
import kotlin.math.max
import kotlin.math.min

/** 氮气加速触发模式（与 iOS NitroTriggerMode 1:1 对齐） */
enum class NitroTriggerMode(val rawValue: String, val title: String, val shortTitle: String) {
    AUTO("auto", "智能综合（功率优先 / G值兜底）", "智能"),
    POWER_ONLY("powerOnly", "仅彦阳功率触发", "功率"),
    G_FORCE_ONLY("gForceOnly", "仅加速 G 值触发", "G值");

    companion object {
        fun fromRaw(raw: String?): NitroTriggerMode =
            entries.firstOrNull { it.rawValue == raw } ?: AUTO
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
    val isDemoPreview: Boolean = false
)

/** 双路径氮气加速检测与三阶段视觉编排状态机（与 iOS NitroBoostEngine 1:1 对齐） */
class NitroBoostEngine {
    companion object {
        const val UNLOCK_THRESHOLD_PERCENT = 60.0
        const val DRAIN_PERCENT_PER_SEC = 7.8
        const val HOLD_DROP_GRACE_LIMIT_SEC = 1.60
        const val RECHARGE_DELAY_SEC = 3.0
        const val POST_BURST_COOLDOWN_SEC = 10.0
        const val CRUISE_RECHARGE_PERCENT_PER_SEC = 3.2
        const val REGEN_RECHARGE_PERCENT_PER_SEC = 8.5
    }

    private var lastUptime = -1.0
    private var virtualTankPercent = 100.0
    private var cooldownLocked = false
    private var algoActive = false
    private var rechargeDelayRemainingSec = 0.0
    private var reigniteCooldownRemainingSec = 0.0
    private var triggerHoldSec = 0.0
    private var holdDropGraceSec = 0.0
    private var learnedPeakWatts = 0.0
    private var entryElapsed = 0.0
    private var strobeMix = 0.0
    private var edgeSteadyMix = 0.0
    private var shuttleMix = 0.0
    private var takeoverMix = 0.0
    private var factorySmoothed = -1.0
    private var factoryActive = false

    fun reset() {
        lastUptime = -1.0
        virtualTankPercent = 100.0
        cooldownLocked = false
        algoActive = false
        rechargeDelayRemainingSec = 0.0
        reigniteCooldownRemainingSec = 0.0
        triggerHoldSec = 0.0
        holdDropGraceSec = 0.0
        entryElapsed = 0.0
        strobeMix = 0.0
        edgeSteadyMix = 0.0
        shuttleMix = 0.0
        takeoverMix = 0.0
        factorySmoothed = -1.0
        factoryActive = false
    }

    fun step(
        uptime: Double,
        config: NitroBoostConfig,
        speedKmh: Double,
        powerWatts: Int?,
        voltageVolts: Double?,
        longitudinalG: Double,
        factoryNosPercent: Int? = null,
        demoForceActive: Boolean = false
    ): NitroRenderState {
        val dt = if (lastUptime < 0.0 || !uptime.isFinite()) 0.05 else min(0.25, max(0.0, uptime - lastUptime))
        lastUptime = uptime

        val enabled = config.enabled || demoForceActive
        if (!enabled) {
            decayVisuals(dt)
            return currentState(active = false, config = config, demo = false)
        }

        if (demoForceActive) {
            virtualTankPercent = max(25.0, virtualTankPercent - dt * 4.5)
            if (virtualTankPercent <= 26.0) virtualTankPercent = 100.0
            advanceVisuals(active = true, dt = dt)
            return currentState(active = true, config = config, demo = true)
        }

        if (factoryNosPercent != null && factoryNosPercent in 0..100) {
            if (factorySmoothed < 0.0) {
                factorySmoothed = factoryNosPercent.toDouble()
            } else {
                val next = 0.2 * factoryNosPercent.toDouble() + 0.8 * factorySmoothed
                factoryActive = next < factorySmoothed - 0.05 && factoryNosPercent > 0 && speedKmh > 6.0 && (powerWatts ?: 100) >= -20
                factorySmoothed = next
            }
            virtualTankPercent = factoryNosPercent.toDouble()
        } else {
            factoryActive = false
        }

        if (factoryNosPercent == null) {
            updateAlgorithmicTank(dt, config, speedKmh.finiteOr(0.0), powerWatts, voltageVolts, longitudinalG.finiteOr(0.0))
        } else {
            algoActive = false
        }

        val isActive = factoryActive || algoActive
        advanceVisuals(active = isActive, dt = dt)
        return currentState(active = isActive, config = config, demo = false)
    }

    private fun updateAlgorithmicTank(
        dt: Double,
        config: NitroBoostConfig,
        speedKmh: Double,
        powerWatts: Int?,
        voltageVolts: Double?,
        longitudinalG: Double
    ) {
        val isRegen = (powerWatts ?: 0) < -40 || longitudinalG < -0.14
        val v = voltageVolts ?: 60.0
        val floorWatts = when {
            v >= 68.0 -> 1800.0
            v >= 56.0 -> 1200.0
            else -> 650.0
        }
        val sensitivityRatio: Double
        val gThreshold: Double
        val holdRequired: Double
        when (config.sensitivity) {
            NitroSensitivity.CONSERVATIVE -> { sensitivityRatio = 0.84; gThreshold = 0.28; holdRequired = 0.55 }
            NitroSensitivity.STANDARD -> { sensitivityRatio = 0.72; gThreshold = 0.20; holdRequired = 0.35 }
            NitroSensitivity.AGGRESSIVE -> { sensitivityRatio = 0.58; gThreshold = 0.14; holdRequired = 0.20 }
        }

        val powerDemand = if (powerWatts != null) {
            val pw = powerWatts.toDouble()
            if (pw > learnedPeakWatts && pw >= floorWatts) learnedPeakWatts = pw
            pw >= max(floorWatts, learnedPeakWatts * sensitivityRatio) && speedKmh >= 10.0 && !isRegen
        } else false
        val gDemand = longitudinalG >= gThreshold && speedKmh >= 12.0 && !isRegen

        val highDemand = when (config.mode) {
            NitroTriggerMode.POWER_ONLY -> powerDemand
            NitroTriggerMode.G_FORCE_ONLY -> gDemand
            NitroTriggerMode.AUTO -> if (powerWatts != null) powerDemand else gDemand
        }

        if (reigniteCooldownRemainingSec > 0.0) reigniteCooldownRemainingSec = max(0.0, reigniteCooldownRemainingSec - dt)
        if (rechargeDelayRemainingSec > 0.0) rechargeDelayRemainingSec = max(0.0, rechargeDelayRemainingSec - dt)

        if (algoActive) {
            if (highDemand) holdDropGraceSec = 0.0 else holdDropGraceSec += dt
            if (config.algorithmCooldownEnabled) {
                virtualTankPercent = max(0.0, virtualTankPercent - DRAIN_PERCENT_PER_SEC * dt)
            }
            val exhausted = config.algorithmCooldownEnabled && virtualTankPercent <= 0.5
            val liftedTooLong = holdDropGraceSec >= HOLD_DROP_GRACE_LIMIT_SEC || speedKmh < 5.0 || isRegen
            if (exhausted || liftedTooLong) {
                algoActive = false
                triggerHoldSec = 0.0
                holdDropGraceSec = 0.0
                rechargeDelayRemainingSec = RECHARGE_DELAY_SEC
                if (exhausted) {
                    cooldownLocked = true
                    reigniteCooldownRemainingSec = POST_BURST_COOLDOWN_SEC
                } else {
                    reigniteCooldownRemainingSec = 2.5
                }
            }
        } else {
            if (rechargeDelayRemainingSec <= 0.0 && virtualTankPercent < 100.0) {
                val rate = if (isRegen) REGEN_RECHARGE_PERCENT_PER_SEC else CRUISE_RECHARGE_PERCENT_PER_SEC
                virtualTankPercent = min(100.0, virtualTankPercent + rate * dt)
            }
            if (cooldownLocked && virtualTankPercent >= UNLOCK_THRESHOLD_PERCENT && reigniteCooldownRemainingSec <= 0.0) {
                cooldownLocked = false
            }
            val canIgnite = !cooldownLocked && reigniteCooldownRemainingSec <= 0.0 && (!config.algorithmCooldownEnabled || virtualTankPercent >= 25.0)
            if (canIgnite && highDemand) {
                triggerHoldSec += dt
                if (triggerHoldSec >= holdRequired) {
                    algoActive = true
                    holdDropGraceSec = 0.0
                }
            } else {
                triggerHoldSec = max(0.0, triggerHoldSec - dt * 2.0)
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

    private fun currentState(active: Boolean, config: NitroBoostConfig, demo: Boolean): NitroRenderState {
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
            tankPercent = virtualTankPercent,
            colorPreset = config.colorPreset,
            cooldownLocked = cooldownLocked,
            isDemoPreview = demo
        )
    }
}

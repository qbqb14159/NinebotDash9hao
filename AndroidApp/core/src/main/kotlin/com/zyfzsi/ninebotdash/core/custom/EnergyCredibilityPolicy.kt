package com.zyfzsi.ninebotdash.core.custom

import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/**
 * 彦阳 BMS 分层轮询、梯形能耗积分、功率新鲜度门控与库仑计交叉校验常量与纯算法。
 * 与 iOS 端 `Sources/NinebotDashCore/Custom/EnergyCredibilityPolicy.swift` 保持 1:1 语义一致。
 */
object EnergyCredibilityPolicy {
    /** 行进中高频 `pack` 帧轮询间隔（秒，~1.67 Hz，兼容 9600bps 单在途串口）。 */
    const val YANYANG_FAST_PACK_INTERVAL_SEC: Double = 0.6

    /** 静止时低频 `pack` 帧轮询间隔（秒）。 */
    const val YANYANG_IDLE_PACK_INTERVAL_SEC: Double = 1.5

    /** 连续超时触发降级后的兜底 `pack` 帧轮询间隔（秒）。 */
    const val YANYANG_FALLBACK_PACK_INTERVAL_SEC: Double = 2.0

    /** 触发降级所需连续超时次数阈值。 */
    const val YANYANG_CONSECUTIVE_TIMEOUT_FALLBACK_THRESHOLD: Int = 3

    /** 从降级恢复所需连续成功回包次数阈值。 */
    const val YANYANG_RECOVERY_SUCCESS_THRESHOLD: Int = 2

    /** 中频 `socTempCap` 帧轮询间隔（秒）。 */
    const val YANYANG_SOC_TEMP_CAP_INTERVAL_SEC: Double = 4.0

    /** 低频元数据（`cells`、`statusFault`、`balancing`）轮询间隔（秒）。 */
    const val YANYANG_SLOW_META_INTERVAL_SEC: Double = 10.0

    /** 功率样本允许参与积分的最大新鲜度窗口（秒）。 */
    const val MAX_POWER_SAMPLE_AGE_SEC: Double = 2.5

    /** 单步积分 `dt` 上限钳位（秒）。 */
    const val MAX_INTEGRATION_DT_SEC: Double = 3.0

    const val MAX_POWER_SAMPLE_AGE_MS: Long = 2_500L
    const val MAX_INTEGRATION_DT_MS: Long = 3_000L

    /**
     * 计算 `[prevPowerW, currentPowerW]` 在 `dtSec`（上限钳位至 `MAX_INTEGRATION_DT_SEC`）上的梯形积分，
     * 跨越正负零点时按线性比例精确拆分为放电与回充两个三角形面积。
     */
    fun trapezoidalEnergyWh(
        prevPowerW: Double,
        currentPowerW: Double,
        dtSec: Double
    ): TrapezoidalEnergyDelta {
        if (!prevPowerW.isFinite() ||
            !currentPowerW.isFinite() ||
            !dtSec.isFinite() ||
            dtSec <= 0.0
        ) {
            return TrapezoidalEnergyDelta(0.0, 0.0)
        }

        val dt = min(dtSec, MAX_INTEGRATION_DT_SEC)

        if (prevPowerW >= 0.0 && currentPowerW >= 0.0) {
            val discharge = 0.5 * (prevPowerW + currentPowerW) * dt / 3600.0
            return TrapezoidalEnergyDelta(discharge, 0.0)
        }

        if (prevPowerW <= 0.0 && currentPowerW <= 0.0) {
            val regen = 0.5 * (abs(prevPowerW) + abs(currentPowerW)) * dt / 3600.0
            return TrapezoidalEnergyDelta(0.0, regen)
        }

        // 线性过零插值：拆分为两个精确三角形
        val p0Abs = abs(prevPowerW)
        val p1Abs = abs(currentPowerW)
        val totalSpan = p0Abs + p1Abs
        if (totalSpan <= 0.0) return TrapezoidalEnergyDelta(0.0, 0.0)

        val frac = p0Abs / totalSpan
        val dt1 = dt * frac
        val dt2 = dt * (1.0 - frac)

        return if (prevPowerW > 0.0) {
            val discharge = 0.5 * prevPowerW * dt1 / 3600.0
            val regen = 0.5 * p1Abs * dt2 / 3600.0
            TrapezoidalEnergyDelta(discharge, regen)
        } else {
            val regen = 0.5 * p0Abs * dt1 / 3600.0
            val discharge = 0.5 * currentPowerW * dt2 / 3600.0
            TrapezoidalEnergyDelta(discharge, regen)
        }
    }

    /**
     * 只读库仑计交叉校验：用 BMS 剩余容量变化量 (Ah) × 平均母线电压 (V)
     * 与功率积分净能耗 (Wh) 进行比对，绝不反向修改主积分结果。
     */
    fun coulombCounterCrossCheck(
        startRemainingAh: Double?,
        endRemainingAh: Double?,
        avgVoltageV: Double?,
        integratedNetWh: Double
    ): CoulombCrossCheckResult? {
        if (startRemainingAh == null ||
            endRemainingAh == null ||
            avgVoltageV == null ||
            !startRemainingAh.isFinite() ||
            !endRemainingAh.isFinite() ||
            !avgVoltageV.isFinite() ||
            !integratedNetWh.isFinite() ||
            startRemainingAh < 0.0 ||
            endRemainingAh < 0.0 ||
            avgVoltageV <= 10.0
        ) {
            return null
        }

        val deltaAh = startRemainingAh - endRemainingAh
        val estimatedWh = deltaAh * avgVoltageV
        val deviationPercent = if (abs(estimatedWh) > 1e-6) {
            ((integratedNetWh - estimatedWh) / abs(estimatedWh)) * 100.0
        } else {
            null
        }
        return CoulombCrossCheckResult(
            consumedAhDelta = deltaAh,
            estimatedWh = estimatedWh,
            deviationPercent = deviationPercent
        )
    }
}

data class TrapezoidalEnergyDelta(
    val dischargeWh: Double,
    val regenWh: Double
)

data class CoulombCrossCheckResult(
    val consumedAhDelta: Double,
    val estimatedWh: Double,
    val deviationPercent: Double?
)

enum class YanyangPollGroup {
    PACK,
    SOC_TEMP_CAP,
    CELLS,
    STATUS_FAULT,
    BALANCING
}

data class YanyangPollPlan(
    val group: YanyangPollGroup,
    val delaySec: Double,
    val isFallbackDegraded: Boolean
)

/**
 * 纯时间注入的彦阳 BMS 分层轮询调度器（适配 9600bps 单在途串口）。
 */
class YanyangPollScheduler {
    private val lastSuccessAt = HashMap<YanyangPollGroup, Double>()
    private val lastAttemptAt = HashMap<YanyangPollGroup, Double>()
    private var cellBackoffLevel = 0
    private var cellRecoverySuccesses = 0

    var consecutiveTimeouts: Int = 0
        private set

    var consecutiveSuccessesSinceFallback: Int = 0
        private set

    var isFallbackDegraded: Boolean = false
        private set

    var consecutivePackPollsSinceSecondary: Int = 0
        private set

    fun effectivePackIntervalSec(isMoving: Boolean): Double {
        if (isFallbackDegraded) {
            return EnergyCredibilityPolicy.YANYANG_FALLBACK_PACK_INTERVAL_SEC
        }
        return if (isMoving) {
            EnergyCredibilityPolicy.YANYANG_FAST_PACK_INTERVAL_SEC
        } else {
            EnergyCredibilityPolicy.YANYANG_IDLE_PACK_INTERVAL_SEC
        }
    }

    fun intervalSec(group: YanyangPollGroup, isMoving: Boolean): Double = when (group) {
        YanyangPollGroup.PACK -> effectivePackIntervalSec(isMoving)
        YanyangPollGroup.SOC_TEMP_CAP -> EnergyCredibilityPolicy.YANYANG_SOC_TEMP_CAP_INTERVAL_SEC
        YanyangPollGroup.CELLS,
        YanyangPollGroup.STATUS_FAULT,
        YanyangPollGroup.BALANCING -> EnergyCredibilityPolicy.YANYANG_SLOW_META_INTERVAL_SEC
    }

    private fun lastGateTime(group: YanyangPollGroup): Double? {
        val s = lastSuccessAt[group]
        val a = lastAttemptAt[group]
        return when {
            s != null && a != null -> max(s, a)
            s != null -> s
            else -> a
        }
    }

    private fun dueInSec(group: YanyangPollGroup, nowSec: Double, isMoving: Boolean): Double {
        val last = lastGateTime(group) ?: return 0.0
        val targetInterval = intervalSec(group, isMoving)
        return max(0.0, targetInterval - max(0.0, nowSec - last))
    }

    fun nextPollPlan(nowSec: Double, isMoving: Boolean): YanyangPollPlan {
        val secondaryOrder = listOf(
            YanyangPollGroup.SOC_TEMP_CAP,
            YanyangPollGroup.CELLS,
            YanyangPollGroup.STATUS_FAULT,
            YanyangPollGroup.BALANCING
        )

        // 公平性保护：非降级模式下连续发送 >= 2 次 PACK 后，若已有次要帧到期则优先插队一次，避免慢帧饿死
        if (!isFallbackDegraded && consecutivePackPollsSinceSecondary >= 2) {
            for (group in secondaryOrder) {
                if (dueInSec(group, nowSec, isMoving) <= 0.0) {
                    return YanyangPollPlan(
                        group = group,
                        delaySec = 0.0,
                        isFallbackDegraded = isFallbackDegraded
                    )
                }
            }
        }

        val packDueIn = dueInSec(YanyangPollGroup.PACK, nowSec, isMoving)

        // `PACK` 到期时优先
        if (packDueIn <= 0.0) {
            return YanyangPollPlan(
                group = YanyangPollGroup.PACK,
                delaySec = 0.0,
                isFallbackDegraded = isFallbackDegraded
            )
        }

        // `PACK` 未到期前穿插已到期的中/低频帧
        var earliestGroup = YanyangPollGroup.PACK
        var earliestDelay = packDueIn

        for (group in secondaryOrder) {
            val dueIn = dueInSec(group, nowSec, isMoving)
            if (dueIn <= 0.0) {
                return YanyangPollPlan(
                    group = group,
                    delaySec = 0.0,
                    isFallbackDegraded = isFallbackDegraded
                )
            }
            if (dueIn < earliestDelay) {
                earliestDelay = dueIn
                earliestGroup = group
            }
        }

        // Only borrow an idle slot. Regular deadlines and the PACK fairness guard above win.
        if (isMoving && !isFallbackDegraded && consecutiveTimeouts == 0 &&
            cellBackoffLevel < 2 && packDueIn >= 0.15 && lastSuccessAt.containsKey(YanyangPollGroup.PACK)
        ) {
            val lastCells = lastGateTime(YanyangPollGroup.CELLS)
            val interval = if (cellBackoffLevel == 0) 2.0 else 5.0
            if (lastCells != null && nowSec - lastCells >= interval) {
                return YanyangPollPlan(YanyangPollGroup.CELLS, 0.0, false)
            }
        }

        return YanyangPollPlan(
            group = earliestGroup,
            delaySec = earliestDelay,
            isFallbackDegraded = isFallbackDegraded
        )
    }

    fun recordAttempt(group: YanyangPollGroup, nowSec: Double) {
        lastAttemptAt[group] = nowSec
        if (group == YanyangPollGroup.PACK) {
            consecutivePackPollsSinceSecondary += 1
        } else {
            consecutivePackPollsSinceSecondary = 0
        }
    }

    fun recordSuccess(group: YanyangPollGroup, nowSec: Double) {
        lastSuccessAt[group] = nowSec
        consecutiveTimeouts = 0
        if (group == YanyangPollGroup.CELLS && cellBackoffLevel > 0) {
            cellRecoverySuccesses += 1
            if (cellRecoverySuccesses >= EnergyCredibilityPolicy.YANYANG_RECOVERY_SUCCESS_THRESHOLD) {
                cellBackoffLevel -= 1
                cellRecoverySuccesses = 0
            }
        }
        if (isFallbackDegraded) {
            consecutiveSuccessesSinceFallback += 1
            if (consecutiveSuccessesSinceFallback >= EnergyCredibilityPolicy.YANYANG_RECOVERY_SUCCESS_THRESHOLD) {
                isFallbackDegraded = false
                consecutiveSuccessesSinceFallback = 0
                CustomDiagnosticLogStore.shared.info(
                    module = CustomDiagModule.YYBMS,
                    event = "yanyang_poll_recovered",
                    message = "彦阳 BMS 轮询已从降级恢复",
                    kv = mapOf("group" to group.name)
                )
            }
        }
    }

    internal fun backOffCellPolling() {
        cellBackoffLevel = (cellBackoffLevel + 1).coerceAtMost(2)
        cellRecoverySuccesses = 0
    }

    fun recordTimeout(nowSec: Double) {
        @Suppress("UNUSED_VARIABLE")
        val ignored = nowSec
        backOffCellPolling()
        consecutiveTimeouts += 1
        consecutiveSuccessesSinceFallback = 0
        val wasDegraded = isFallbackDegraded
        if (consecutiveTimeouts >= EnergyCredibilityPolicy.YANYANG_CONSECUTIVE_TIMEOUT_FALLBACK_THRESHOLD) {
            isFallbackDegraded = true
            if (!wasDegraded) {
                CustomDiagnosticLogStore.shared.warn(
                    module = CustomDiagModule.YYBMS,
                    event = "yanyang_poll_degraded",
                    message = "彦阳 BMS 连续超时触发轮询降级",
                    kv = mapOf(
                        "timeouts" to consecutiveTimeouts.toString(),
                        "fallbackSec" to EnergyCredibilityPolicy.YANYANG_FALLBACK_PACK_INTERVAL_SEC.toString()
                    )
                )
            }
        }
    }

    fun reset() {
        lastSuccessAt.clear()
        lastAttemptAt.clear()
        cellBackoffLevel = 0
        cellRecoverySuccesses = 0
        consecutiveTimeouts = 0
        consecutiveSuccessesSinceFallback = 0
        isFallbackDegraded = false
        consecutivePackPollsSinceSecondary = 0
    }
}

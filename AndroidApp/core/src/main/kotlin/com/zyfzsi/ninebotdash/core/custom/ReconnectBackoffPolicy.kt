package com.zyfzsi.ninebotdash.core.custom

import kotlin.math.max
import kotlin.math.min

/**
 * 长期失联重试退避与 BLE 扫描/重探/电源锁功耗控制常量与纯状态机。
 * 与 iOS 端 `Sources/NinebotDashCore/Custom/ReconnectBackoffPolicy.swift` 保持 1:1 语义一致。
 */
object ReconnectBackoffPolicy {
    /** 短失联窗口（0 ..< 60s）：快速恢复阶梯。 */
    const val SHORT_WINDOW_MS: Long = 60_000L

    /** 中失联窗口（60 ..< 600s）：中速退避阶梯。 */
    const val MEDIUM_WINDOW_MS: Long = 600_000L

    /** 短失联阶段重连间隔阶梯（毫秒）：2s -> 4s -> 8s -> 15s。 */
    val SHORT_DELAYS_MS: LongArray = longArrayOf(2_000L, 4_000L, 8_000L, 15_000L)

    /** 中失联阶段重连间隔阶梯（毫秒）：30s -> 60s。 */
    val MEDIUM_DELAYS_MS: LongArray = longArrayOf(30_000L, 60_000L)

    /** 长失联阶段（>= 600s）前台重连间隔（毫秒）：180s。 */
    const val LONG_FOREGROUND_DELAY_MS: Long = 180_000L

    /** 长失联阶段（>= 600s）后台重连间隔（毫秒）：300s。 */
    const val LONG_BACKGROUND_DELAY_MS: Long = 300_000L

    /** `fallbackScanWhileConnecting` 兜底补充扫描有界窗口（毫秒）：12s。 */
    const val FALLBACK_SCAN_WINDOW_MS: Long = 12_000L

    /** 系统已连设备重探快速间隔（毫秒）：3s。 */
    const val CONNECTED_REPROBE_FAST_INTERVAL_MS: Long = 3_000L

    /** 系统已连设备重探降频后间隔（毫秒）：15s。 */
    const val CONNECTED_REPROBE_SLOW_INTERVAL_MS: Long = 15_000L

    /** 系统已连设备重探连续未命中多久后降频（毫秒）：60s。 */
    const val CONNECTED_REPROBE_SLOWDOWN_AFTER_MS: Long = 60_000L

    /** 推流服务连续无 5013 心跳多久后释放 WakeLock / WifiLock（毫秒）：60s。 */
    const val WAKE_LOCK_RELEASE_NO_HEARTBEAT_MS: Long = 60_000L

    /** 计算给定连续未命中时长下的 `connectedReprobe` 轮询间隔（毫秒）。 */
    fun connectedReprobeIntervalMs(elapsedWithoutMatchMs: Long): Long {
        return if (elapsedWithoutMatchMs >= CONNECTED_REPROBE_SLOWDOWN_AFTER_MS) {
            CONNECTED_REPROBE_SLOW_INTERVAL_MS
        } else {
            CONNECTED_REPROBE_FAST_INTERVAL_MS
        }
    }

    /** 判断连续无 5013 心跳时长是否达到释放 WakeLock / WifiLock 的阈值。 */
    fun shouldReleasePowerLocks(noHeartbeatElapsedMs: Long): Boolean {
        return noHeartbeatElapsedMs >= WAKE_LOCK_RELEASE_NO_HEARTBEAT_MS
    }
}

enum class ReconnectBackoffStage(val tag: String) {
    SHORT("short"),
    MEDIUM("medium"),
    LONG("long")
}

data class ReconnectBackoffDecision(
    val stage: ReconnectBackoffStage,
    val delayMs: Long,
    val attemptInStage: Int,
    val totalAttempt: Int,
    val elapsedSinceDisconnectMs: Long
) {
    val delaySec: Double get() = delayMs / 1000.0
}

data class ReconnectBackoffSnapshot(
    val disconnectStartedAtMs: Long?,
    val currentStage: ReconnectBackoffStage,
    val totalAttempts: Int,
    val stageAttempts: Int
)

/**
 * 纯时间注入的三阶段重连退避状态机。
 *
 * - 0 ..< 60s: 2s -> 4s -> 8s -> 15s（短阶段封顶 15s）
 * - 60 ..< 600s: 30s -> 60s（中阶段封顶 60s）
 * - >= 600s: 前台 180s / 后台 300s
 */
class ReconnectBackoffTracker {
    private var disconnectStartedAtMs: Long? = null
    private var totalAttempts: Int = 0
    private var shortAttempts: Int = 0
    private var mediumAttempts: Int = 0
    private var longAttempts: Int = 0
    private var currentStage: ReconnectBackoffStage = ReconnectBackoffStage.SHORT

    fun nextDelay(nowMs: Long, isBackground: Boolean): ReconnectBackoffDecision {
        val start = disconnectStartedAtMs ?: nowMs.also { disconnectStartedAtMs = it }
        val elapsed = max(0L, nowMs - start)
        totalAttempts += 1

        if (elapsed < ReconnectBackoffPolicy.SHORT_WINDOW_MS) {
            val idx = min(shortAttempts, ReconnectBackoffPolicy.SHORT_DELAYS_MS.lastIndex)
            val delay = ReconnectBackoffPolicy.SHORT_DELAYS_MS[idx]
            shortAttempts += 1
            currentStage = ReconnectBackoffStage.SHORT
            return ReconnectBackoffDecision(
                stage = ReconnectBackoffStage.SHORT,
                delayMs = delay,
                attemptInStage = shortAttempts,
                totalAttempt = totalAttempts,
                elapsedSinceDisconnectMs = elapsed
            )
        }

        if (elapsed < ReconnectBackoffPolicy.MEDIUM_WINDOW_MS) {
            val idx = min(mediumAttempts, ReconnectBackoffPolicy.MEDIUM_DELAYS_MS.lastIndex)
            val delay = ReconnectBackoffPolicy.MEDIUM_DELAYS_MS[idx]
            mediumAttempts += 1
            currentStage = ReconnectBackoffStage.MEDIUM
            return ReconnectBackoffDecision(
                stage = ReconnectBackoffStage.MEDIUM,
                delayMs = delay,
                attemptInStage = mediumAttempts,
                totalAttempt = totalAttempts,
                elapsedSinceDisconnectMs = elapsed
            )
        }

        val delay = if (isBackground) {
            ReconnectBackoffPolicy.LONG_BACKGROUND_DELAY_MS
        } else {
            ReconnectBackoffPolicy.LONG_FOREGROUND_DELAY_MS
        }
        longAttempts += 1
        currentStage = ReconnectBackoffStage.LONG
        return ReconnectBackoffDecision(
            stage = ReconnectBackoffStage.LONG,
            delayMs = delay,
            attemptInStage = longAttempts,
            totalAttempt = totalAttempts,
            elapsedSinceDisconnectMs = elapsed
        )
    }

    fun reset() {
        disconnectStartedAtMs = null
        totalAttempts = 0
        shortAttempts = 0
        mediumAttempts = 0
        longAttempts = 0
        currentStage = ReconnectBackoffStage.SHORT
    }

    val snapshot: ReconnectBackoffSnapshot
        get() {
            val stageCount = when (currentStage) {
                ReconnectBackoffStage.SHORT -> shortAttempts
                ReconnectBackoffStage.MEDIUM -> mediumAttempts
                ReconnectBackoffStage.LONG -> longAttempts
            }
            return ReconnectBackoffSnapshot(
                disconnectStartedAtMs = disconnectStartedAtMs,
                currentStage = currentStage,
                totalAttempts = totalAttempts,
                stageAttempts = stageCount
            )
        }
}

/**
 * 纯时间注入的系统已连设备重探降频状态机（连续 60s 未命中后由 3s 降频为 15s）。
 */
class ConnectedReprobeTracker {
    var startedAtMs: Long? = null
        private set

    var isSlowedDown: Boolean = false
        private set

    fun start(nowMs: Long) {
        startedAtMs = nowMs
        isSlowedDown = false
    }

    fun reset() {
        startedAtMs = null
        isSlowedDown = false
    }

    fun nextIntervalMs(nowMs: Long): Long {
        val start = startedAtMs ?: nowMs.also { startedAtMs = it }
        val elapsed = max(0L, nowMs - start)
        val interval = ReconnectBackoffPolicy.connectedReprobeIntervalMs(elapsed)
        isSlowedDown = interval >= ReconnectBackoffPolicy.CONNECTED_REPROBE_SLOW_INTERVAL_MS
        return interval
    }
}

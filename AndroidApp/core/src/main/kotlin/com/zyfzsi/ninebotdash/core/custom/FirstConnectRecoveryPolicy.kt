package com.zyfzsi.ninebotdash.core.custom

import kotlin.math.min

/**
 * 首次连接无心跳恢复策略常量与冷却计算。
 * 与 iOS 端 `Sources/NinebotDashCore/Custom/FirstConnectRecoveryPolicy.swift` 保持 1:1 语义一致。
 */
object FirstConnectRecoveryPolicy {
    /** BLE 连接成功后（发现服务 -> 查找 NUS 特征 -> 写 CCCD -> 就绪回调）的总初始化超时（毫秒）。 */
    const val NINEBOT_GATT_SETUP_TIMEOUT_MS: Long = 8_000L

    /** 已保存 MAC 直连尝试的总连接超时（毫秒），超时后释放卡住的 GATT 句柄并继续扫描兜底。 */
    const val SAVED_MAC_GATT_CONNECT_TIMEOUT_MS: Long = 15_000L

    /** 首次连接尚未收到任何仪表心跳前的初始宽限时长（秒）。 */
    const val WIFI_FIRST_HEARTBEAT_INITIAL_WAIT_SEC: Double = 8.0

    /** 首次连接无心跳时的阶梯冷却间隔（秒）：8s 首次触发后依次等待 2s -> 6s -> 15s -> 30s（上限 30s）。 */
    val WIFI_FIRST_CONNECT_COOLDOWN_LADDER_SEC: DoubleArray = doubleArrayOf(2.0, 6.0, 15.0, 30.0)

    /**
     * 计算第 `afterAttemptCount` 次首次连接恢复触发之后，下一次允许触发所需的冷却时长（秒）。
     */
    fun cooldownSec(afterAttemptCount: Int): Double {
        if (afterAttemptCount <= 0) return 0.0
        val idx = min(afterAttemptCount - 1, WIFI_FIRST_CONNECT_COOLDOWN_LADDER_SEC.lastIndex)
        return WIFI_FIRST_CONNECT_COOLDOWN_LADDER_SEC[idx]
    }
}

/**
 * 首次连接阶段（尚无任何有效心跳回包）的 WiFi Socket 阶梯自愈状态机。
 */
class FirstConnectWiFiRecoveryState {
    var attemptCount: Int = 0
        private set

    var lastRecoveryAt: Double? = null
        private set

    /**
     * 判断当前时刻是否应当触发首次连接无心跳自愈。
     */
    fun shouldTriggerRecovery(
        startedAt: Double,
        now: Double,
        hasReceivedHeartbeat: Boolean,
        hasPortConflict: Boolean = false
    ): Boolean {
        if (hasReceivedHeartbeat || hasPortConflict) return false
        if ((now - startedAt) < FirstConnectRecoveryPolicy.WIFI_FIRST_HEARTBEAT_INITIAL_WAIT_SEC) {
            return false
        }
        val lastAt = lastRecoveryAt ?: return true
        val requiredCooldown = FirstConnectRecoveryPolicy.cooldownSec(attemptCount)
        return (now - lastAt) >= requiredCooldown
    }

    /**
     * 计算下一次首次连接无心跳自愈的尝试序号（从 1 开始）；若当前不满足触发条件则返回 null。
     */
    fun nextAttemptNumber(
        startedAt: Double,
        lastHeartbeatReply: Double?,
        now: Double,
        hasPortConflict: Boolean = false
    ): Int? {
        if (!shouldTriggerRecovery(
                startedAt = startedAt,
                now = now,
                hasReceivedHeartbeat = lastHeartbeatReply != null,
                hasPortConflict = hasPortConflict
            )
        ) {
            return null
        }
        return attemptCount + 1
    }

    /**
     * 仅在 Socket 重建实际执行成功时调用，递增尝试次数并记录触发时间戳。
     */
    fun recordRecoveryTriggered(at: Double) {
        attemptCount += 1
        lastRecoveryAt = at
        CustomDiagnosticLogStore.shared.log(
            CustomDiagLevel.WARN,
            CustomDiagModule.CAST_BOOT,
            "first_connect_recovery_triggered",
            kv = mapOf(
                "attempt" to attemptCount.toString(),
                "nextCooldownSec" to String.format(java.util.Locale.US, "%.1f", FirstConnectRecoveryPolicy.cooldownSec(attemptCount))
            )
        )
    }

    /**
     * 重置首次连接无心跳自愈状态（在启动、停止、路由变更、IP 变更、等待 P2P 或收到首个心跳时调用）。
     */
    fun reset() {
        attemptCount = 0
        lastRecoveryAt = null
    }
}

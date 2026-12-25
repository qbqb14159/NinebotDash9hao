// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import java.util.Locale
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * 投屏启动阶段聚合诊断追踪器（只记录时间里程碑与稀疏非白像素占比，不保存图像，不改变送帧时序）。
 * 1:1 对齐 iOS `CastStartupDiagnostics.swift`。
 */
class CastStartupDiagnostics {
    data class Snapshot(
        val modelBadge: String,
        val sessionStartedUptime: Double,
        val firstRenderUptime: Double?,
        val firstRenderMs: Double?,
        val firstFrameSpriteCacheEntries: Int?,
        val firstFrameNonWhitePixelRatio: Double?,
        val firstHeartbeatReplyUptime: Double?,
        val firstWakeAckUptime: Double?,
        val firstIDRSentUptime: Double?,
        val postHeartbeatIDRSentUptime: Double?,
        val postWakeIDRSentUptime: Double?
    )

    private val lock = Any()
    private var modelBadge: String = ""
    private var sessionStartedUptime: Double = 0.0
    private var firstRenderUptime: Double? = null
    private var firstRenderMs: Double? = null
    private var firstFrameSpriteCacheEntries: Int? = null
    private var firstFrameNonWhitePixelRatio: Double? = null
    private var firstHeartbeatReplyUptime: Double? = null
    private var firstWakeAckUptime: Double? = null
    private var firstIDRSentUptime: Double? = null
    private var postHeartbeatIDRSentUptime: Double? = null
    private var postWakeIDRSentUptime: Double? = null

    fun beginSession(modelBadge: String, uptime: Double) {
        synchronized(lock) {
            this.modelBadge = modelBadge
            this.sessionStartedUptime = uptime
            this.firstRenderUptime = null
            this.firstRenderMs = null
            this.firstFrameSpriteCacheEntries = null
            this.firstFrameNonWhitePixelRatio = null
            this.firstHeartbeatReplyUptime = null
            this.firstWakeAckUptime = null
            this.firstIDRSentUptime = null
            this.postHeartbeatIDRSentUptime = null
            this.postWakeIDRSentUptime = null
        }
    }

    val needsFirstFrameProbe: Boolean
        get() = synchronized(lock) {
            sessionStartedUptime > 0.0 && firstFrameNonWhitePixelRatio == null
        }

    fun recordRender(uptime: Double, renderMs: Double, spriteCacheEntries: Int) {
        synchronized(lock) {
            if (sessionStartedUptime <= 0.0 || firstRenderUptime != null) return
            firstRenderUptime = uptime
            firstRenderMs = if (renderMs.isFinite()) max(0.0, renderMs) else null
            firstFrameSpriteCacheEntries = max(0, spriteCacheEntries)
        }
    }

    fun recordFirstFrameNonWhiteRatio(ratio: Double) {
        if (!ratio.isFinite()) return
        val clamped = min(max(ratio, 0.0), 1.0)
        val badge: String?
        synchronized(lock) {
            if (sessionStartedUptime <= 0.0 || firstFrameNonWhitePixelRatio != null) return
            firstFrameNonWhitePixelRatio = clamped
            badge = modelBadge
        }
        CustomDiagnosticLogStore.shared.log(
            CustomDiagLevel.INFO,
            CustomDiagModule.CAST_BOOT,
            "first_frame_nonwhite_ratio",
            kv = mapOf(
                "model" to (badge ?: ""),
                "ratioPct" to String.format(Locale.US, "%.1f", clamped * 100.0)
            )
        )
    }

    fun recordHeartbeatReply(uptime: Double): String? {
        val line: String?
        val dtMs: Int
        val badge: String
        synchronized(lock) {
            if (sessionStartedUptime <= 0.0 || firstHeartbeatReplyUptime != null) return null
            firstHeartbeatReplyUptime = uptime
            dtMs = max(0, ((uptime - sessionStartedUptime) * 1000.0).roundToInt())
            badge = modelBadge
            line = formatMilestoneLocked(event = "heartbeat_5013", uptime = uptime)
        }
        CustomDiagnosticLogStore.shared.log(
            CustomDiagLevel.INFO,
            CustomDiagModule.CAST_BOOT,
            "cast_milestone_heartbeat",
            kv = mapOf("model" to badge, "dtMs" to dtMs.toString())
        )
        return line
    }

    fun recordWakeAck(uptime: Double): String? {
        val line: String?
        val dtMs: Int
        val badge: String
        synchronized(lock) {
            if (sessionStartedUptime <= 0.0 || firstWakeAckUptime != null) return null
            firstWakeAckUptime = uptime
            dtMs = max(0, ((uptime - sessionStartedUptime) * 1000.0).roundToInt())
            badge = modelBadge
            line = formatMilestoneLocked(event = "ble_wake_0x71", uptime = uptime)
        }
        CustomDiagnosticLogStore.shared.log(
            CustomDiagLevel.INFO,
            CustomDiagModule.CAST_BOOT,
            "cast_milestone_wake_ack",
            kv = mapOf("model" to badge, "dtMs" to dtMs.toString())
        )
        return line
    }

    fun recordFrameSent(isKeyframe: Boolean, uptime: Double): String? {
        if (!isKeyframe) return null
        var event: String? = null
        val line: String?
        val dtMs: Int
        val badge: String
        synchronized(lock) {
            if (sessionStartedUptime <= 0.0) return null
            if (firstIDRSentUptime == null) {
                firstIDRSentUptime = uptime
                event = "first_idr"
            }
            if (firstHeartbeatReplyUptime != null && postHeartbeatIDRSentUptime == null) {
                postHeartbeatIDRSentUptime = uptime
                event = event ?: "post_heartbeat_idr"
            }
            if (firstWakeAckUptime != null && postWakeIDRSentUptime == null) {
                postWakeIDRSentUptime = uptime
                event = event ?: "post_wake_idr"
            }
            val ev = event ?: return null
            dtMs = max(0, ((uptime - sessionStartedUptime) * 1000.0).roundToInt())
            badge = modelBadge
            line = formatMilestoneLocked(event = ev, uptime = uptime)
        }
        event?.let { ev ->
            CustomDiagnosticLogStore.shared.log(
                CustomDiagLevel.INFO,
                CustomDiagModule.CAST_BOOT,
                "cast_milestone_$ev",
                kv = mapOf("model" to badge, "dtMs" to dtMs.toString())
            )
        }
        return line
    }

    fun snapshot(): Snapshot = synchronized(lock) {
        Snapshot(
            modelBadge = modelBadge,
            sessionStartedUptime = sessionStartedUptime,
            firstRenderUptime = firstRenderUptime,
            firstRenderMs = firstRenderMs,
            firstFrameSpriteCacheEntries = firstFrameSpriteCacheEntries,
            firstFrameNonWhitePixelRatio = firstFrameNonWhitePixelRatio,
            firstHeartbeatReplyUptime = firstHeartbeatReplyUptime,
            firstWakeAckUptime = firstWakeAckUptime,
            firstIDRSentUptime = firstIDRSentUptime,
            postHeartbeatIDRSentUptime = postHeartbeatIDRSentUptime,
            postWakeIDRSentUptime = postWakeIDRSentUptime
        )
    }

    private fun formatMilestoneLocked(event: String, uptime: Double): String {
        val dtMs = max(0, ((uptime - sessionStartedUptime) * 1000.0).roundToInt())
        val renderPart = if (firstRenderUptime != null) {
            val rDt = max(0, (((firstRenderUptime ?: uptime) - sessionStartedUptime) * 1000.0).roundToInt())
            val rMs = firstRenderMs?.let { String.format(Locale.US, "%.1f", it) } ?: "-"
            val cache = firstFrameSpriteCacheEntries?.toString() ?: "-"
            "render=+${rDt}ms(${rMs}ms,cache=$cache)"
        } else {
            "render=-"
        }
        val ratioPart = firstFrameNonWhitePixelRatio?.let {
            String.format(Locale.US, "nonWhite=%.0f%%", it * 100.0)
        } ?: "nonWhite=-"
        val hbPart = deltaStringLocked(firstHeartbeatReplyUptime, "hb")
        val wakePart = deltaStringLocked(firstWakeAckUptime, "wake")
        val idrPart = deltaStringLocked(firstIDRSentUptime, "idr")
        val postHbPart = deltaStringLocked(postHeartbeatIDRSentUptime, "postHbIdr")
        val postWakePart = deltaStringLocked(postWakeIDRSentUptime, "postWakeIdr")
        return "[CAST-DIAG] $modelBadge $event +${dtMs}ms | $renderPart $ratioPart $hbPart $wakePart $idrPart $postHbPart $postWakePart"
    }

    private fun deltaStringLocked(timestamp: Double?, label: String): String {
        if (timestamp == null) return "$label=-"
        val ms = max(0, ((timestamp - sessionStartedUptime) * 1000.0).roundToInt())
        return "$label=+${ms}ms"
    }

    companion object {
        const val PROBE_COLS = 16
        const val PROBE_ROWS = 10

        /**
         * 稀疏采样 16x10 像素格计算非纯白像素比例（按白底合成透明/预乘通道，仅返回标量占比，不保留像素内容）。
         * @param premultiplied `true` 表示像素为预乘 BGRA/ARGB 通道（如 iOS 32BGRA），
         *                      `false` 表示非预乘 ARGB（如 Android `Bitmap.getPixel` 返回值）。
         */
        fun computeNonWhitePixelRatio(
            width: Int,
            height: Int,
            premultiplied: Boolean = false,
            pixelArgbAt: (x: Int, y: Int) -> Int
        ): Double? {
            if (width <= 0 || height <= 0) return null
            var nonWhite = 0
            var total = 0
            for (r in 0 until PROBE_ROWS) {
                val py = min(height - 1, max(0, ((r * 2 + 1) * height) / (PROBE_ROWS * 2)))
                for (c in 0 until PROBE_COLS) {
                    val px = min(width - 1, max(0, ((c * 2 + 1) * width) / (PROBE_COLS * 2)))
                    val argb = pixelArgbAt(px, py)
                    val a = (argb ushr 24) and 0xFF
                    val rCh = (argb ushr 16) and 0xFF
                    val gCh = (argb ushr 8) and 0xFF
                    val bCh = argb and 0xFF
                    val invA = 255 - a
                    val red: Int
                    val green: Int
                    val blue: Int
                    if (premultiplied) {
                        red = min(255, rCh + invA)
                        green = min(255, gCh + invA)
                        blue = min(255, bCh + invA)
                    } else {
                        red = min(255, (rCh * a + 255 * invA) / 255)
                        green = min(255, (gCh * a + 255 * invA) / 255)
                        blue = min(255, (bCh * a + 255 * invA) / 255)
                    }
                    if (min(red, min(green, blue)) < 245) {
                        nonWhite += 1
                    }
                    total += 1
                }
            }
            if (total <= 0) return null
            return nonWhite.toDouble() / total.toDouble()
        }
    }
}

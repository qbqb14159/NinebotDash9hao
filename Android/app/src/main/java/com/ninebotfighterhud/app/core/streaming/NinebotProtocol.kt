package com.ninebotfighterhud.app.core.streaming

import java.util.Locale
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** 九号 5 寸 / 7 寸 H.264 私有 RTP 封包与 5013 心跳协议（1:1 对齐 iOS） */
class NinebotH264Packetizer(initialSequence: Int = 0) {
    private val seqLock = Any()
    private var nextSequence: Int = initialSequence and 0xFFFF

    private fun takeSequence(): Int = synchronized(seqLock) {
        val value = nextSequence
        nextSequence = (nextSequence + 1) and 0xFFFF
        value
    }

    fun packets(
        annexB: ByteArray,
        timestampMilliseconds: Long,
        isKeyframe: Boolean,
        repeatKeyframe: Boolean = false
    ): List<ByteArray> {
        if (annexB.isEmpty()) return emptyList()
        val result = mutableListOf<ByteArray>()
        val copies = if (isKeyframe && repeatKeyframe) 2 else 1
        repeat(copies) {
            var offset = 0
            while (offset < annexB.size) {
                val count = min(CHUNK_SIZE, annexB.size - offset)
                val first = offset == 0
                val last = offset + count == annexB.size
                val packet = ByteArray(HEADER_SIZE + count)
                packet[0] = 0x90.toByte()
                packet[1] = (0x20 or (if (last) 0x80 else 0)).toByte()
                val seq = takeSequence()
                writeBE16(packet, 2, seq)
                writeBE32(packet, 4, timestampMilliseconds)
                packet[15] = 1
                packet[17] = ((if (isKeyframe) 1 else 2) or (if (first) 0x10 else 0) or (if (last) 0x08 else 0)).toByte()
                val tsExt = ((timestampMilliseconds and 0x03FFL).toInt()) or 0x0400
                writeLE16(packet, 18, tsExt)
                System.arraycopy(annexB, offset, packet, HEADER_SIZE, count)
                result.add(packet)
                offset += count
            }
        }
        return result
    }

    data class SevenInchHeartbeatReply(val counter: Long, val conversation: Long)

    companion object {
        const val VIDEO_PORT = 5012
        const val CONTROL_PORT = 5013
        const val HEADER_SIZE = 20
        const val CHUNK_SIZE = 1_380

        val BYE: ByteArray = byteArrayOf(0x80.toByte(), 0xCB.toByte(), 0x00, 0x00)

        fun heartbeat(counter: Long): ByteArray {
            val bytes = ByteArray(20)
            bytes[0] = 0x85.toByte()
            bytes[1] = 0xCC.toByte()
            bytes[3] = 4
            writeLE32(bytes, 12, counter)
            bytes[16] = 2
            return bytes
        }

        fun sevenInchHeartbeatReply(data: ByteArray): SevenInchHeartbeatReply? {
            if (data.size != 24) return null
            if ((data[0].toInt() and 0xFF) != 0x85 ||
                (data[1].toInt() and 0xFF) != 0xCC ||
                (data[2].toInt() and 0xFF) != 0 ||
                (data[3].toInt() and 0xFF) != 5
            ) return null
            val expectedMid = byteArrayOf(0, 0, 0, 1, 0, 0, 0, 0)
            for (i in 0 until 8) {
                if (data[4 + i] != expectedMid[i]) return null
            }
            if (readLE32(data, 16) != 2L) return null
            return SevenInchHeartbeatReply(readLE32(data, 12), readLE32(data, 20))
        }

        fun heartbeatReplyCounter(data: ByteArray): Long? {
            if (data.size != 20) return null
            if ((data[0].toInt() and 0xFF) != 0x85 ||
                (data[1].toInt() and 0xFF) != 0xCC ||
                (data[2].toInt() and 0xFF) != 0 ||
                (data[3].toInt() and 0xFF) != 4 ||
                (data[4].toInt() and 0xFF) != 0 ||
                (data[5].toInt() and 0xFF) != 0 ||
                (data[6].toInt() and 0xFF) != 0 ||
                (data[7].toInt() and 0xFF) != 1 ||
                (data[8].toInt() and 0xFF) != 0 ||
                (data[9].toInt() and 0xFF) != 0 ||
                (data[10].toInt() and 0xFF) != 0 ||
                (data[11].toInt() and 0xFF) != 0 ||
                (data[16].toInt() and 0xFF) != 2 ||
                (data[17].toInt() and 0xFF) != 0 ||
                (data[18].toInt() and 0xFF) != 0 ||
                (data[19].toInt() and 0xFF) != 0
            ) return null
            return readLE32(data, 12)
        }

        private fun writeBE16(dst: ByteArray, idx: Int, v: Int) {
            dst[idx] = ((v ushr 8) and 0xFF).toByte()
            dst[idx + 1] = (v and 0xFF).toByte()
        }

        private fun writeBE32(dst: ByteArray, idx: Int, v: Long) {
            dst[idx] = ((v ushr 24) and 0xFF).toByte()
            dst[idx + 1] = ((v ushr 16) and 0xFF).toByte()
            dst[idx + 2] = ((v ushr 8) and 0xFF).toByte()
            dst[idx + 3] = (v and 0xFF).toByte()
        }

        private fun writeLE16(dst: ByteArray, idx: Int, v: Int) {
            dst[idx] = (v and 0xFF).toByte()
            dst[idx + 1] = ((v ushr 8) and 0xFF).toByte()
        }

        private fun writeLE32(dst: ByteArray, idx: Int, v: Long) {
            dst[idx] = (v and 0xFF).toByte()
            dst[idx + 1] = ((v ushr 8) and 0xFF).toByte()
            dst[idx + 2] = ((v ushr 16) and 0xFF).toByte()
            dst[idx + 3] = ((v ushr 24) and 0xFF).toByte()
        }

        private fun readLE32(src: ByteArray, idx: Int): Long =
            (src[idx].toLong() and 0xFFL) or
                ((src[idx + 1].toLong() and 0xFFL) shl 8) or
                ((src[idx + 2].toLong() and 0xFFL) shl 16) or
                ((src[idx + 3].toLong() and 0xFFL) shl 24)
    }
}

object H264AnnexB {
    fun containsNAL(type: Int, data: ByteArray): Boolean {
        if (data.size < 4) return false
        for (i in 0 until data.size - 3) {
            val len = startCodeLength(data, i)
            if (len > 0 && i + len < data.size && ((data[i + len].toInt() and 0x1F) == type)) {
                return true
            }
        }
        return false
    }

    private fun startCodeLength(bytes: ByteArray, idx: Int): Int {
        if (idx + 2 >= bytes.size || bytes[idx].toInt() != 0 || bytes[idx + 1].toInt() != 0) return 0
        if (bytes[idx + 2].toInt() == 1) return 3
        if (idx + 3 < bytes.size && bytes[idx + 2].toInt() == 0 && bytes[idx + 3].toInt() == 1) return 4
        return 0
    }
}

/** 九号 5 寸屏 UDP 链路 4 级自适应 RTT 拥塞控制器 */
class NinebotCongestionGovernor(baseBitrate: Int) {
    data class Adjustment(
        val level: Int,
        val targetBitrate: Int,
        val drainingQueue: Boolean,
        val reason: String
    )

    var baseBitrate: Int = max(MIN_BITRATE_BPS, baseBitrate)
        private set
    var level: Int = 0
        private set

    private var consecutiveHighRttCount: Int = 0
    private var lastChangeUptime: Double = Double.NEGATIVE_INFINITY
    private var stableCleanSince: Double = 0.0
    private var skipToggle: Boolean = false

    val effectiveBitrate: Int
        get() {
            val ratio = BITRATE_RATIOS[min(level, BITRATE_RATIOS.lastIndex)]
            return max(MIN_BITRATE_BPS, (baseBitrate * ratio).roundToInt())
        }

    val isDrainingQueue: Boolean
        get() = level >= 2

    fun reset(newBase: Int? = null) {
        if (newBase != null) baseBitrate = max(MIN_BITRATE_BPS, newBase)
        level = 0
        consecutiveHighRttCount = 0
        lastChangeUptime = Double.NEGATIVE_INFINITY
        stableCleanSince = 0.0
        skipToggle = false
    }

    fun recordRtt(rttMs: Double, atUptime: Double): Adjustment? {
        if (!rttMs.isFinite() || rttMs < 0.0) return null
        val severeSpike = if (level == 0) 180.0 else 260.0
        val mildHigh = if (level == 0) 90.0 else 120.0

        when {
            rttMs >= severeSpike -> consecutiveHighRttCount += 2
            rttMs >= mildHigh -> consecutiveHighRttCount += 1
            else -> consecutiveHighRttCount = 0
        }

        if (consecutiveHighRttCount >= 2) {
            stableCleanSince = atUptime
            if (level < BITRATE_RATIOS.lastIndex && (atUptime - lastChangeUptime) >= 2.5) {
                level += 1
                lastChangeUptime = atUptime
                consecutiveHighRttCount = 0
                return Adjustment(
                    level = level,
                    targetBitrate = effectiveBitrate,
                    drainingQueue = isDrainingQueue,
                    reason = String.format(Locale.US, "RTT %.0fms 偏高，降码率至 %d kbps", rttMs, effectiveBitrate / 1000)
                )
            }
            return null
        }

        if (rttMs < 70.0) {
            if (stableCleanSince == 0.0) stableCleanSince = atUptime
            val requiredStable = if (level >= 2) 3.5 else 6.0
            val requiredCooldown = if (level >= 2) 3.0 else 4.0
            if (level > 0 && (atUptime - stableCleanSince) >= requiredStable && (atUptime - lastChangeUptime) >= requiredCooldown) {
                level -= 1
                lastChangeUptime = atUptime
                stableCleanSince = atUptime
                return Adjustment(
                    level = level,
                    targetBitrate = effectiveBitrate,
                    drainingQueue = isDrainingQueue,
                    reason = String.format(Locale.US, "RTT %.0fms 稳定，回升码率至 %d kbps", rttMs, effectiveBitrate / 1000)
                )
            }
        } else {
            stableCleanSince = atUptime
        }
        return null
    }

    /**
     * 拥塞 >= 2 级时在**渲染与 H.264 编码之前**隔帧节流，帮助车机解码器排空 FIFO；
     * 绝不可在编码输出之后再丢弃 P 帧（否则会破坏参考帧链导致画面撕裂与花屏）。
     */
    fun shouldSkipFrameForDrain(isKeyframe: Boolean): Boolean {
        if (isKeyframe || level < 2) {
            if (isKeyframe) skipToggle = false
            return false
        }
        skipToggle = !skipToggle
        return skipToggle
    }

    companion object {
        private val BITRATE_RATIOS = doubleArrayOf(1.0, 0.82, 0.65, 0.50)
        private const val MIN_BITRATE_BPS = 450_000
    }
}

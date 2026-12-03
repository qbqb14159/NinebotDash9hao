package com.ninebotfighterhud.app.core.streaming

import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/**
 * 纯 Kotlin 实现的 KCP（ARQ）低延迟可靠传输协议，100% 兼容 skywind3000/kcp 24 字节线缆头格式，
 * 专为九号 7 寸全彩仪表（1024×600 H.264/KCP）调优（nodelay=1, interval=10ms, resend=2, nc=1, mtu=1400）。
 */
class NinebotKCPTransport(
    private val conv: Long,
    private val sendDatagram: (ByteArray) -> Boolean,
    private val receiveDatagram: () -> ByteArray?
) {
    private class Segment(
        val conv: Long,
        var cmd: Int,
        var frg: Int,
        var wnd: Int,
        var ts: Long,
        var sn: Long,
        var una: Long,
        val data: ByteArray
    ) {
        var resendTs: Long = 0
        var rto: Long = 30
        var fastAck: Int = 0
        var xmit: Int = 0
    }

    private val lock = Any()
    private val sndQueue = ArrayDeque<Segment>()
    private val sndBuf = ArrayDeque<Segment>()
    private val ackList = ArrayList<Pair<Long, Long>>()

    private var sndUna: Long = 0L
    private var sndNxt: Long = 0L
    private var rcvNxt: Long = 0L
    private var rmtWnd: Int = WND_SIZE
    private var rxRttval: Long = 0L
    private var rxSrtt: Long = 0L
    private var rxRto: Long = 30L
    private var currentMs: Long = 0L
    private var tsFlush: Long = 0L
    private var updated: Boolean = false
    private var waitingSinceUptime: Double? = null
    private var needReplyWindowSize: Boolean = false

    val canAcceptFrame: Boolean
        get() = synchronized(lock) { waitSnd() < THROTTLE_SEGMENTS }

    private fun waitSnd(): Int = sndQueue.size + sndBuf.size

    fun enqueueFrame(packets: List<ByteArray>): Boolean = synchronized(lock) {
        val segmentsNeeded = packets.sumOf { (it.size + MSS - 1) / MSS }
        if (waitSnd() + segmentsNeeded > MAX_PENDING_SEGMENTS) return@synchronized false

        for (packet in packets) {
            val count = max(1, (packet.size + MSS - 1) / MSS)
            var offset = 0
            for (i in 0 until count) {
                val size = min(MSS, packet.size - offset)
                val chunk = packet.copyOfRange(offset, offset + size)
                val frg = count - i - 1
                sndQueue.addLast(Segment(conv, IKCP_CMD_PUSH, frg, WND_SIZE, 0L, 0L, 0L, chunk))
                offset += size
            }
        }
        true
    }

    /** 返回本拍是否收到了对端 ACK 确认；8 秒内持续有未确认包则抛出超时异常 */
    fun poll(atUptime: Double): Boolean = synchronized(lock) {
        val before = waitSnd()
        repeat(64) {
            val dgram = receiveDatagram() ?: return@repeat
            if (dgram.size in OVERHEAD..MTU) {
                input(dgram)
            }
        }
        val pending = waitSnd()
        val acknowledged = pending < before
        if (pending == 0) {
            waitingSinceUptime = null
        } else {
            if (acknowledged || waitingSinceUptime == null) {
                waitingSinceUptime = atUptime
            }
            val since = waitingSinceUptime
            if (since != null && (atUptime - since) >= RESPONSE_TIMEOUT_SEC) {
                throw IllegalStateException("七寸仪表 8 秒内未确认 KCP 视频数据，请检查仪表热点与投屏页")
            }
        }

        // 内部保持单调 64 位毫秒时间戳，避免 49.7 天 32 位回绕导致重传卡死；仅线缆头序列化截断为低 32 位
        val ms = (atUptime * 1000.0).toLong()
        update(ms)
        acknowledged
    }

    /** 新帧入队后立即触发一次 KCP flush，消除额外 10ms 发送延迟 */
    fun flushImmediate(atUptime: Double) = synchronized(lock) {
        currentMs = (atUptime * 1000.0).toLong()
        if (!updated) {
            updated = true
            tsFlush = currentMs + INTERVAL_MS
        }
        flush()
    }

    private fun input(data: ByteArray) {
        var offset = 0
        var maxAck = 0L
        var hasAck = false
        while (data.size - offset >= OVERHEAD) {
            val segConv = readLE32(data, offset)
            if (segConv != conv) return
            val cmd = data[offset + 4].toInt() and 0xFF
            val wnd = readLE16(data, offset + 6)
            val ts = readLE32(data, offset + 8)
            val sn = readLE32(data, offset + 12)
            val una = readLE32(data, offset + 16)
            val len = readLE32(data, offset + 20).toInt()
            offset += OVERHEAD
            if (len < 0 || data.size - offset < len) return
            offset += len

            rmtWnd = wnd
            parseUna(una)
            shrinkBuf()

            when (cmd) {
                IKCP_CMD_ACK -> {
                    val rtt = (currentMs.toInt() - ts.toInt()).toLong()
                    if (rtt >= 0 && rtt < 10_000) updateAck(rtt)
                    parseAck(sn)
                    shrinkBuf()
                    if (!hasAck || sn > maxAck) {
                        hasAck = true
                        maxAck = sn
                    }
                }
                IKCP_CMD_PUSH -> {
                    ackList.add(sn to ts)
                    if (sn >= rcvNxt) rcvNxt = sn + 1
                }
                IKCP_CMD_WASK -> {
                    needReplyWindowSize = true
                }
            }
        }
        if (hasAck) {
            for (seg in sndBuf) {
                if (seg.sn < maxAck) seg.fastAck += 1
            }
        }
    }

    private fun update(nowMs: Long) {
        currentMs = nowMs
        if (!updated) {
            updated = true
            tsFlush = currentMs
        }
        var slap = currentMs - tsFlush
        if (slap >= 10_000L || slap < -10_000L) {
            tsFlush = currentMs
            slap = 0L
        }
        if (slap >= 0L) {
            tsFlush += INTERVAL_MS
            if (currentMs >= tsFlush) tsFlush = currentMs + INTERVAL_MS
            flush()
        }
    }

    private fun flush() {
        val outBuf = ByteArray(MTU)
        var outPos = 0

        fun flushOut() {
            if (outPos > 0) {
                sendDatagram(outBuf.copyOfRange(0, outPos))
                outPos = 0
            }
        }

        fun emitHeader(cmd: Int, frg: Int, wnd: Int, ts: Long, sn: Long, una: Long, payload: ByteArray?) {
            val need = OVERHEAD + (payload?.size ?: 0)
            if (outPos + need > MTU) flushOut()
            writeLE32(outBuf, outPos, conv)
            outBuf[outPos + 4] = cmd.toByte()
            outBuf[outPos + 5] = frg.toByte()
            writeLE16(outBuf, outPos + 6, wnd)
            writeLE32(outBuf, outPos + 8, ts)
            writeLE32(outBuf, outPos + 12, sn)
            writeLE32(outBuf, outPos + 16, una)
            writeLE32(outBuf, outPos + 20, (payload?.size ?: 0).toLong())
            outPos += OVERHEAD
            if (payload != null && payload.isNotEmpty()) {
                System.arraycopy(payload, 0, outBuf, outPos, payload.size)
                outPos += payload.size
            }
        }

        for ((sn, ts) in ackList) {
            emitHeader(IKCP_CMD_ACK, 0, WND_SIZE, ts, sn, rcvNxt, null)
        }
        ackList.clear()

        if (needReplyWindowSize) {
            emitHeader(IKCP_CMD_WINS, 0, WND_SIZE, currentMs, 0L, rcvNxt, null)
            needReplyWindowSize = false
        }

        val cwnd = min(WND_SIZE, max(1, rmtWnd))
        while (sndNxt < sndUna + cwnd && sndQueue.isNotEmpty()) {
            val seg = sndQueue.removeFirst()
            seg.sn = sndNxt++
            seg.ts = currentMs
            seg.rto = rxRto
            seg.resendTs = currentMs
            seg.xmit = 0
            seg.fastAck = 0
            sndBuf.addLast(seg)
        }

        for (seg in sndBuf) {
            var needSend = false
            if (seg.xmit == 0) {
                needSend = true
                seg.xmit += 1
                seg.rto = rxRto
                seg.resendTs = currentMs + seg.rto
            } else if (currentMs >= seg.resendTs) {
                needSend = true
                seg.xmit += 1
                seg.rto += max(seg.rto / 2, rxRto)
                seg.resendTs = currentMs + seg.rto
            } else if (seg.fastAck >= FAST_RESEND) {
                needSend = true
                seg.xmit += 1
                seg.fastAck = 0
                seg.resendTs = currentMs + seg.rto
            }
            if (needSend) {
                seg.ts = currentMs
                seg.wnd = WND_SIZE
                seg.una = rcvNxt
                emitHeader(IKCP_CMD_PUSH, seg.frg, seg.wnd, seg.ts, seg.sn, seg.una, seg.data)
            }
        }
        flushOut()
    }

    private fun parseUna(una: Long) {
        while (sndBuf.isNotEmpty() && sndBuf.first().sn < una) {
            sndBuf.removeFirst()
        }
    }

    private fun parseAck(sn: Long) {
        if (sn < sndUna || sn >= sndNxt) return
        val iter = sndBuf.iterator()
        while (iter.hasNext()) {
            val seg = iter.next()
            if (seg.sn == sn) {
                iter.remove()
                break
            } else if (sn < seg.sn) break
        }
    }

    private fun shrinkBuf() {
        sndUna = if (sndBuf.isNotEmpty()) sndBuf.first().sn else sndNxt
    }

    private fun updateAck(rtt: Long) {
        if (rxSrtt == 0L) {
            rxSrtt = rtt
            rxRttval = rtt / 2
        } else {
            val delta = abs(rtt - rxSrtt)
            rxRttval = (3 * rxRttval + delta) / 4
            rxSrtt = (7 * rxSrtt + rtt) / 8
            if (rxSrtt < 1L) rxSrtt = 1L
        }
        val rto = rxSrtt + max(INTERVAL_MS, 4 * rxRttval)
        rxRto = rto.coerceIn(MIN_RTO_MS, MAX_RTO_MS)
    }

    companion object {
        private const val MTU = 1_400
        private const val OVERHEAD = 24
        private const val MSS = MTU - OVERHEAD
        private const val WND_SIZE = 256
        private const val MAX_PENDING_SEGMENTS = 256
        private const val THROTTLE_SEGMENTS = 64
        private const val RESPONSE_TIMEOUT_SEC = 8.0
        private const val INTERVAL_MS = 10L
        private const val FAST_RESEND = 2
        private const val MIN_RTO_MS = 30L
        private const val MAX_RTO_MS = 5_000L

        private const val IKCP_CMD_PUSH = 81
        private const val IKCP_CMD_ACK = 82
        private const val IKCP_CMD_WASK = 83
        private const val IKCP_CMD_WINS = 84

        private fun readLE16(b: ByteArray, o: Int): Int =
            (b[o].toInt() and 0xFF) or ((b[o + 1].toInt() and 0xFF) shl 8)

        private fun readLE32(b: ByteArray, o: Int): Long =
            (b[o].toLong() and 0xFFL) or
                ((b[o + 1].toLong() and 0xFFL) shl 8) or
                ((b[o + 2].toLong() and 0xFFL) shl 16) or
                ((b[o + 3].toLong() and 0xFFL) shl 24)

        private fun writeLE16(b: ByteArray, o: Int, v: Int) {
            b[o] = (v and 0xFF).toByte()
            b[o + 1] = ((v ushr 8) and 0xFF).toByte()
        }

        private fun writeLE32(b: ByteArray, o: Int, v: Long) {
            b[o] = (v and 0xFF).toByte()
            b[o + 1] = ((v ushr 8) and 0xFF).toByte()
            b[o + 2] = ((v ushr 16) and 0xFF).toByte()
            b[o + 3] = ((v ushr 24) and 0xFF).toByte()
        }
    }
}

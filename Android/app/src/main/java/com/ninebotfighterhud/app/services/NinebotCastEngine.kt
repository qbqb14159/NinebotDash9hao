package com.ninebotfighterhud.app.services

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import com.ninebotfighterhud.app.core.models.AppSettings
import com.ninebotfighterhud.app.core.models.DashboardScreenSize
import com.ninebotfighterhud.app.core.models.HUDRenderState
import com.ninebotfighterhud.app.core.rendering.FighterHUDRenderer
import com.ninebotfighterhud.app.core.streaming.NinebotCongestionGovernor
import com.ninebotfighterhud.app.core.streaming.NinebotH264Packetizer
import com.ninebotfighterhud.app.core.streaming.NinebotKCPTransport
import com.ninebotfighterhud.app.core.streaming.StreamCadenceController
import java.net.BindException
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.Inet4Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.SocketTimeoutException
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit
import kotlin.math.max
import kotlin.math.roundToInt

object NetworkInterfaceDiscovery {
    private fun isWifiInterfaceName(name: String): Boolean {
        val lower = name.lowercase()
        return lower.startsWith("wlan") ||
            lower.startsWith("swlan") ||
            lower.startsWith("ap") ||
            lower.startsWith("wifi") ||
            lower.startsWith("p2p") ||
            lower == "en0"
    }

    /** 仅返回真实 Wi-Fi / 热点网卡的 IPv4，不再回退到蜂窝 rmnet 网卡，避免未连车机 Wi-Fi 时误报本地 IP */
    fun wifiIPv4Address(): String? {
        runCatching {
            val ifaces = NetworkInterface.getNetworkInterfaces() ?: return null
            while (ifaces.hasMoreElements()) {
                val nif = ifaces.nextElement()
                if (!nif.isUp || nif.isLoopback) continue
                if (!isWifiInterfaceName(nif.name)) continue
                val addrs = nif.inetAddresses
                while (addrs.hasMoreElements()) {
                    val addr = addrs.nextElement()
                    if (addr is Inet4Address && !addr.isLoopbackAddress) {
                        val ip = addr.hostAddress ?: continue
                        if (ip.startsWith("169.254.") || ip.startsWith("0.")) continue
                        return ip
                    }
                }
            }
        }
        return null
    }

    fun inferredGatewayIP(wifiIP: String): String? {
        val parts = wifiIP.split(".")
        if (parts.size != 4) return null
        return "${parts[0]}.${parts[1]}.${parts[2]}.1"
    }

    fun isSameSubnet(ipA: String?, ipB: String?): Boolean {
        if (ipA.isNullOrBlank() || ipB.isNullOrBlank()) return false
        val a = ipA.split(".")
        val b = ipB.split(".")
        if (a.size != 4 || b.size != 4) return false
        return a[0] == b[0] && a[1] == b[1] && a[2] == b[2]
    }

    fun findActiveWifiNetwork(context: Context): Network? {
        val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return null
        return cm.allNetworks.firstOrNull { net ->
            val caps = cm.getNetworkCapabilities(net)
            caps != null && caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)
        }
    }
}

/**
 * 九号 5 寸（H.264/UDP 5012/5013）与 7 寸（H.264/KCP）后台低延迟无线投屏引擎（1:1 对齐 iOS v1.1.0）：
 * - 自动绑定 Wi-Fi Network 网卡发送 UDP，保留蜂窝流量给高德导航与天气；
 * - 10ms 高精定时调度、RTT 4 级自适应码率、等红灯低帧排空瞬时唤醒、切主题立刻插 I 帧；
 * - 支持锁屏前台服务保活与 MediaCodec 异常自动重建。
 */
class NinebotCastEngine(private val context: Context) {
    data class CastTelemetry(
        val isCasting: Boolean = false,
        val statusText: String = "未开始投屏",
        val instrumentConnected: Boolean = false,
        val rttMilliseconds: Int? = null,
        val sentFrames: Int = 0,
        val localWiFiIP: String? = null,
        val portOccupiedWarning: Boolean = false,
        val isIdleDraining: Boolean = false,
        val congestionLevel: Int = 0,
        val effectiveBitrateKbps: Int = 1500,
        val encoderErrorCount: Int = 0,
        val actualFPS: Double = 0.0,
        val framePipelineMs: Double = 0.0
    )

    var onTelemetryUpdate: ((CastTelemetry) -> Unit)? = null
    var onLog: ((String) -> Unit)? = null
    var onRenderAnomaly: ((String, String) -> Unit)? = null

    private val mainHandler = Handler(Looper.getMainLooper())
    private val stateLock = Any()
    private var latestState = HUDRenderState()
    private val renderer = FighterHUDRenderer().apply {
        onRenderAnomaly = { tag, raw -> this@NinebotCastEngine.onRenderAnomaly?.invoke(tag, raw) }
    }
    private val executor = Executors.newSingleThreadScheduledExecutor { r ->
        Thread(r, "NinebotHUD-Cast").apply {
            priority = Thread.MAX_PRIORITY
            isDaemon = true
        }
    }

    private val sessionLock = Any()
    private var sessionGeneration = 0L
    @Volatile
    private var activeSession: Session? = null

    fun updateHUDState(state: HUDRenderState) {
        synchronized(stateLock) {
            latestState = state
        }
    }

    private fun snapshotHUDState(): HUDRenderState = synchronized(stateLock) { latestState }

    fun start(settings: AppSettings) {
        stopInternal(emitStoppedState = false)
        val localIP = NetworkInterfaceDiscovery.wifiIPv4Address() ?: "0.0.0.0"
        val wifiNet = NetworkInterfaceDiscovery.findActiveWifiNetwork(context)
        if (settings.lockScreenKeepAlive) {
            CastForegroundService.start(context, "正在推流至 ${settings.targetIP} (${settings.effectiveFPS} FPS)")
        }
        val gen = synchronized(sessionLock) {
            sessionGeneration += 1L
            sessionGeneration
        }
        val session = Session(
            settings = settings,
            localIP = localIP,
            wifiNetwork = wifiNet,
            renderer = renderer,
            stateProvider = ::snapshotHUDState,
            onUpdate = { tel ->
                mainHandler.post {
                    val isCurrent = synchronized(sessionLock) { sessionGeneration == gen }
                    if (isCurrent) {
                        onTelemetryUpdate?.invoke(tel)
                    }
                }
            },
            onLog = { msg ->
                mainHandler.post {
                    val isCurrent = synchronized(sessionLock) { sessionGeneration == gen }
                    if (isCurrent) {
                        onLog?.invoke(msg)
                    }
                }
            }
        )
        synchronized(sessionLock) {
            activeSession = session
        }
        val initialStatus = when {
            wifiNet == null && localIP == "0.0.0.0" -> "未连接车机 Wi-Fi，请先连接九号热点"
            localIP != "0.0.0.0" && !NetworkInterfaceDiscovery.isSameSubnet(localIP, settings.targetIP) ->
                "当前 Wi-Fi（$localIP）与仪表 ${settings.targetIP} 不在同网段"
            else -> "正在启动九号投屏…"
        }
        val initialTelemetry = CastTelemetry(
            isCasting = true,
            statusText = initialStatus,
            localWiFiIP = localIP.takeIf { it != "0.0.0.0" },
            effectiveBitrateKbps = settings.screenSize.bitrateForFPS(settings.effectiveFPS) / 1000
        )
        if (Looper.myLooper() == Looper.getMainLooper()) {
            onTelemetryUpdate?.invoke(initialTelemetry)
        } else {
            mainHandler.post {
                val isCurrent = synchronized(sessionLock) { sessionGeneration == gen }
                if (isCurrent) onTelemetryUpdate?.invoke(initialTelemetry)
            }
        }
        executor.execute { session.start() }
    }

    fun requestImmediateFrame(forceKeyframe: Boolean = false) {
        val session = activeSession ?: return
        session.requestImmediateFrame(forceKeyframe)
    }

    fun stop() {
        stopInternal(emitStoppedState = true)
    }

    private fun stopInternal(emitStoppedState: Boolean) {
        CastForegroundService.stop(context)
        val previous: Session?
        val stopGen: Long
        synchronized(sessionLock) {
            previous = activeSession
            activeSession = null
            sessionGeneration += 1L
            stopGen = sessionGeneration
        }
        previous?.cancel()
        if (previous != null) {
            executor.execute { previous.close() }
        }
        if (emitStoppedState) {
            val stopped = CastTelemetry(isCasting = false, statusText = "投屏已停止")
            if (Looper.myLooper() == Looper.getMainLooper()) {
                onTelemetryUpdate?.invoke(stopped)
            } else {
                mainHandler.post {
                    val stillStopped = synchronized(sessionLock) { sessionGeneration == stopGen }
                    if (stillStopped) onTelemetryUpdate?.invoke(stopped)
                }
            }
        }
    }

    fun shutdown() {
        stop()
        executor.shutdownNow()
    }

    private class ReceivedDatagram(val data: ByteArray, val receivedAt: Double)

    private inner class Session(
        private val settings: AppSettings,
        private val localIP: String,
        private val wifiNetwork: Network?,
        private val renderer: FighterHUDRenderer,
        private val stateProvider: () -> HUDRenderState,
        private val onUpdate: (CastTelemetry) -> Unit,
        private val onLog: (String) -> Unit
    ) {
        private val lock = Any()
        private var cancelled = false
        private var pendingImmediateFrame = false
        private var pendingForceKeyframe = false

        private var future: ScheduledFuture<*>? = null
        private var videoSocket: DatagramSocket? = null
        private var controlSocket: DatagramSocket? = null
        private var controlReaderThread: Thread? = null
        private var videoReaderThread: Thread? = null
        private val controlInbox = ConcurrentLinkedQueue<ReceivedDatagram>()
        private val videoInbox = ConcurrentLinkedQueue<ReceivedDatagram>()
        private var remoteAddr: InetAddress? = null
        private var kcp: NinebotKCPTransport? = null
        private var encoder: NinebotH264Encoder? = null

        private val packetizer = NinebotH264Packetizer()
        private val baseBitrate = settings.screenSize.bitrateForFPS(settings.effectiveFPS)
        private val congestion = NinebotCongestionGovernor(baseBitrate)
        private val cadence = StreamCadenceController(
            activeFPS = settings.effectiveFPS,
            idleFPS = 2,
            idleDrainEnabled = settings.idleLowFPSDrainEnabled
        )

        private val startUptime = uptimeSec()
        private var heartbeatCounter = 0L
        private val heartbeatSentAt = LinkedHashMap<Long, Double>()
        private var nextHeartbeatAt = 0.0
        private var lastReplyAt: Double? = null
        private var lastKeyframeAt = Double.NEGATIVE_INFINITY
        private var lastCodecFailureAt = Double.NEGATIVE_INFINITY
        private var lastStatusEmittedAt = Double.NEGATIVE_INFINITY
        private var sentFrames = 0
        private val sentFrameTimestamps = ArrayDeque<Double>()
        private var emaPipelineMs = 0.0
        private var acknowledgedKCP = false
        private var telemetry = CastTelemetry(effectiveBitrateKbps = baseBitrate / 1000)

        private val isSevenInch: Boolean = settings.screenSize == DashboardScreenSize.SEVEN_INCH

        private val isActive: Boolean
            get() = synchronized(lock) { !cancelled }

        fun cancel() {
            synchronized(lock) { cancelled = true }
            future?.cancel(false)
        }

        fun requestImmediateFrame(forceKeyframe: Boolean) {
            val active = synchronized(lock) {
                pendingImmediateFrame = true
                if (forceKeyframe) pendingForceKeyframe = true
                !cancelled
            }
            if (active) executor.execute { tick() }
        }

        private fun consumeImmediateFlags(): Pair<Boolean, Boolean> = synchronized(lock) {
            val res = pendingImmediateFrame to pendingForceKeyframe
            pendingImmediateFrame = false
            pendingForceKeyframe = false
            res
        }

        fun start() {
            if (!isActive) return
            telemetry = telemetry.copy(
                isCasting = true,
                localWiFiIP = localIP.takeIf { it != "0.0.0.0" },
                portOccupiedWarning = false
            )
            try {
                val target = InetAddress.getByName(settings.targetIP)
                remoteAddr = target
                val vSock = openUdpSocket(NinebotH264Packetizer.VIDEO_PORT, soTimeoutMs = 200)
                val cSock = openUdpSocket(NinebotH264Packetizer.CONTROL_PORT, soTimeoutMs = 200)
                videoSocket = vSock
                controlSocket = cSock

                // 独立收包线程监听 5013 心跳（与 7 寸 5012 KCP ACK）：
                // 彻底消除 tick() 中 16 次 soTimeout 阻塞，同时在收包瞬间打时间戳测量真实 Wi-Fi RTT
                controlReaderThread = startReceiverThread("NinebotHUD-CtrlRx", cSock, controlInbox)
                if (isSevenInch) {
                    videoReaderThread = startReceiverThread("NinebotHUD-KcpRx", vSock, videoInbox)
                }

                if (wifiNetwork == null && localIP == "0.0.0.0") {
                    onLog("未检测到车机 Wi-Fi 网卡（当前无 Wi-Fi 连接），投屏已进入等待状态，可随时停止")
                    emitStatus("未连接车机 Wi-Fi，请先连接九号热点")
                } else {
                    onLog("投屏已启动：${settings.screenSize.title} · 本地 $localIP -> 仪表 ${settings.targetIP} · ${settings.effectiveFPS} FPS · ${telemetry.effectiveBitrateKbps} kbps")
                    emitStatus("等待九号仪表回应…")
                }

                // 按目标帧率自适应调度周期：45/60 FPS 用 4ms，25-40 FPS 用 5ms，其余 8ms，消除 10ms 量化抖动
                val fps = settings.effectiveFPS
                val tickMs = when {
                    fps >= 40 -> 4L
                    fps >= 25 -> 5L
                    else -> 8L
                }
                future = executor.scheduleAtFixedRate({ tick() }, 0L, tickMs, TimeUnit.MILLISECONDS)
            } catch (e: BindException) {
                telemetry = telemetry.copy(portOccupiedWarning = true)
                fail(IllegalStateException("端口 5012/5013 已被占用，请关闭后台其他投屏应用后重试", e))
            } catch (e: Exception) {
                fail(e)
            }
        }

        private fun openUdpSocket(localPort: Int, soTimeoutMs: Int): DatagramSocket {
            val sock = DatagramSocket(null).apply {
                reuseAddress = true
                sendBufferSize = 256 * 1024
                receiveBufferSize = 64 * 1024
                soTimeout = soTimeoutMs
                bind(InetSocketAddress(localPort))
            }
            wifiNetwork?.let { net ->
                runCatching { net.bindSocket(sock) }
            }
            return sock
        }

        private fun startReceiverThread(
            name: String,
            socket: DatagramSocket,
            inbox: ConcurrentLinkedQueue<ReceivedDatagram>
        ): Thread = Thread({
            val buf = ByteArray(2048)
            val pkt = DatagramPacket(buf, buf.size)
            while (isActive && !socket.isClosed) {
                try {
                    pkt.length = buf.size
                    socket.receive(pkt)
                    val arrival = uptimeSec()
                    if (pkt.length > 0) {
                        while (inbox.size >= 32) inbox.poll()
                        inbox.offer(ReceivedDatagram(buf.copyOfRange(0, pkt.length), arrival))
                    }
                } catch (_: SocketTimeoutException) {
                    // 定期唤醒检查 isActive / socket.isClosed
                } catch (_: Exception) {
                    if (!isActive || socket.isClosed) break
                }
            }
        }, name).apply {
            isDaemon = true
            priority = Thread.NORM_PRIORITY + 1
            start()
        }

        private fun sendUdp(socket: DatagramSocket, port: Int, data: ByteArray) {
            val addr = remoteAddr ?: return
            socket.send(DatagramPacket(data, data.size, addr, port))
        }

        private fun tick() {
            if (!isActive) return
            val vSock = videoSocket ?: return
            val cSock = controlSocket ?: return
            val now = uptimeSec()

            try {
                // 1. 每秒发送一次 5013 心跳
                if (now >= nextHeartbeatAt) {
                    nextHeartbeatAt = now + 1.0
                    heartbeatCounter = (heartbeatCounter + 1L) and 0xFFFF_FFFFL
                    heartbeatSentAt[heartbeatCounter] = now
                    if (heartbeatSentAt.size > 16) {
                        val oldest = heartbeatSentAt.keys.firstOrNull()
                        if (oldest != null) heartbeatSentAt.remove(oldest)
                    }
                    runCatching {
                        sendUdp(cSock, NinebotH264Packetizer.CONTROL_PORT, NinebotH264Packetizer.heartbeat(heartbeatCounter))
                    }
                }

                // 2. 零阻塞排空 5013 心跳应答队列，并用收包瞬时时间戳精确计算 RTT
                for (i in 0 until 16) {
                    if (!isActive) return
                    val item = controlInbox.poll() ?: break
                    val replyData = item.data
                    val replyTime = item.receivedAt
                    if (isSevenInch) {
                        val reply = NinebotH264Packetizer.sevenInchHeartbeatReply(replyData)
                        if (reply != null && ((heartbeatCounter - reply.counter) and 0xFFFF_FFFFL) < 8L) {
                            lastReplyAt = replyTime
                            updateRTT(reply.counter, replyTime)
                            if (kcp == null) {
                                kcp = NinebotKCPTransport(
                                    conv = reply.conversation,
                                    sendDatagram = { dg ->
                                        runCatching {
                                            sendUdp(vSock, NinebotH264Packetizer.VIDEO_PORT, dg)
                                            true
                                        }.getOrDefault(false)
                                    },
                                    receiveDatagram = { videoInbox.poll()?.data }
                                )
                                onLog("七寸 KCP 会话协商成功：conv=${reply.conversation}")
                            }
                        }
                    } else {
                        val counter = NinebotH264Packetizer.heartbeatReplyCounter(replyData)
                        if (counter != null && ((heartbeatCounter - counter) and 0xFFFF_FFFFL) < 8L) {
                            lastReplyAt = replyTime
                            updateRTT(counter, replyTime)
                        }
                    }
                }

                if (!isActive) return

                // 更新连接状态提示
                val replied = lastReplyAt
                if (replied != null && (now - replied) < 4.0) {
                    telemetry = telemetry.copy(instrumentConnected = true)
                    when {
                        isSevenInch && !acknowledgedKCP -> emitStatus("仪表已回应，等待 KCP 画面确认…", now)
                        cadence.isIdleDraining -> emitStatus("仪表已连接 · 等红灯低帧排空中", now)
                        telemetry.actualFPS >= 1.0 -> emitStatus(String.format(java.util.Locale.US, "仪表已回应 · 实测 %.1f / %d FPS", telemetry.actualFPS, settings.effectiveFPS), now)
                        else -> emitStatus("仪表已回应 · 正在推流（${settings.effectiveFPS} FPS）", now)
                    }
                } else if (now - startUptime > 4.0) {
                    telemetry = telemetry.copy(instrumentConnected = false)
                    val waitHint = if (wifiNetwork == null && localIP == "0.0.0.0") {
                        "未连接车机 Wi-Fi，请先连接九号热点后重试"
                    } else {
                        "等待仪表回应（请确认已连九号热点且无占链应用）"
                    }
                    emitStatus(waitHint, now)
                }

                // 未连任何 Wi-Fi 且未收到车机回应时，不空跑 GPU 渲染与 H.264 编码，省电且保证停止瞬间响应
                if (wifiNetwork == null && localIP == "0.0.0.0" && lastReplyAt == null) return

                // 3. 7 寸 KCP 协议轮询
                if (isSevenInch) {
                    val activeKcp = kcp ?: return
                    if (activeKcp.poll(now) && !acknowledgedKCP) {
                        acknowledgedKCP = true
                        onLog("七寸仪表已确认接收 KCP 视频流")
                    }
                    if (!activeKcp.canAcceptFrame) return
                }

                // 4. 帧率节奏、静止唤醒与切主题瞬时出帧控制
                val state = stateProvider()
                val (immediate, reqKey) = consumeImmediateFlags()
                val decision = cadence.evaluateFrame(now, state, forceImmediate = immediate)
                if (!decision.shouldEmit) return
                telemetry = telemetry.copy(isIdleDraining = cadence.isIdleDraining)

                // 5. 离屏 Surface 直绘并硬编发包
                renderAndSendH264(state, vSock, now, forceKeyframe = reqKey || decision.shouldForceKeyframe)
            } catch (e: Exception) {
                fail(e)
            }
        }

        private fun renderAndSendH264(state: HUDRenderState, vSock: DatagramSocket, now: Double, forceKeyframe: Boolean) {
            val needKeyframe = forceKeyframe || encoder == null || (now - lastKeyframeAt) >= 1.0
            // 拥塞 >= 2 级时必须在渲染与编码「之前」跳过 P 帧，绝不可丢弃已编码的 P 帧（否则破坏 H.264 参考链引发撕裂）
            if (!isSevenInch && congestion.shouldSkipFrameForDrain(isKeyframe = needKeyframe)) {
                return
            }

            val pipeStart = SystemClock.elapsedRealtimeNanos()
            val size = settings.screenSize
            val encodedFrames = encodeH264(state, size.pixelWidth, size.pixelHeight, now, needKeyframe)
            if (encodedFrames.isEmpty()) return

            try {
                val baseTsMs = (now * 1000.0).toLong()
                for ((frameIdx, encoded) in encodedFrames.withIndex()) {
                    if (!isActive) return
                    val tsMs = (baseTsMs + frameIdx) and 0xFFFF_FFFFL
                    val packets = packetizer.packets(encoded.data, tsMs, encoded.isKeyframe, repeatKeyframe = false)
                    if (isSevenInch) {
                        val activeKcp = kcp ?: return
                        if (!activeKcp.enqueueFrame(packets)) {
                            lastKeyframeAt = Double.NEGATIVE_INFINITY
                            return
                        }
                    } else {
                        for (idx in packets.indices) {
                            if (!isActive) return
                            sendUdp(vSock, NinebotH264Packetizer.VIDEO_PORT, packets[idx])
                            if (packets.size > 22 && idx + 1 < packets.size && (idx + 1) % 10 == 0) {
                                Thread.sleep(0, 400_000)
                            }
                        }
                    }
                    sentFrames += 1
                    sentFrameTimestamps.addLast(now)
                    while (sentFrameTimestamps.isNotEmpty() && now - sentFrameTimestamps.first() > 1.0) {
                        sentFrameTimestamps.removeFirst()
                    }
                    if (encoded.isKeyframe) lastKeyframeAt = now
                }
                val pipeMs = (SystemClock.elapsedRealtimeNanos() - pipeStart) / 1_000_000.0
                emaPipelineMs = if (emaPipelineMs == 0.0) pipeMs else (emaPipelineMs * 0.8 + pipeMs * 0.2)
                val measuredFPS = if (sentFrameTimestamps.size >= 2) {
                    val span = max(0.25, now - sentFrameTimestamps.first())
                    (sentFrameTimestamps.size - 1) / span
                } else {
                    sentFrameTimestamps.size.toDouble()
                }
                telemetry = telemetry.copy(
                    sentFrames = sentFrames,
                    actualFPS = (measuredFPS * 10.0).roundToInt() / 10.0,
                    framePipelineMs = (emaPipelineMs * 10.0).roundToInt() / 10.0
                )
            } catch (_: Exception) {
                lastKeyframeAt = Double.NEGATIVE_INFINITY
            }
        }

        private fun encodeH264(
            state: HUDRenderState,
            width: Int,
            height: Int,
            now: Double,
            needKeyframe: Boolean
        ): List<H264EncodedFrame> {
            return try {
                if (encoder == null) {
                    if (now - lastCodecFailureAt < 0.5) return emptyList()
                    val created = NinebotH264Encoder(
                        width = width,
                        height = height,
                        fps = settings.effectiveFPS,
                        initialBitrate = congestion.effectiveBitrate,
                        isSevenInch = isSevenInch
                    )
                    encoder = created
                    lastKeyframeAt = Double.NEGATIVE_INFINITY
                    onLog("H.264 硬件编码器就绪：${created.activeConfigSummary}")
                }
                val enc = encoder ?: return emptyList()
                enc.encodeFrame(needKeyframe) { canvas ->
                    renderer.draw(state, canvas, width.toFloat(), height.toFloat())
                }
            } catch (e: Exception) {
                encoder?.release()
                encoder = null
                telemetry = telemetry.copy(encoderErrorCount = telemetry.encoderErrorCount + 1)
                if (now - lastCodecFailureAt > 4.0) {
                    onLog("H.264 硬编自愈重建（累计 ${telemetry.encoderErrorCount} 次）：${e.localizedMessage}")
                }
                lastCodecFailureAt = now
                emptyList()
            }
        }

        private fun updateRTT(counter: Long, now: Double) {
            val sent = heartbeatSentAt[counter] ?: return
            val ms = max(1, ((now - sent) * 1000.0).roundToInt())
            telemetry = telemetry.copy(rttMilliseconds = ms)
            if (!isSevenInch) {
                val adj = congestion.recordRtt(ms.toDouble(), now)
                if (adj != null) {
                    encoder?.updateBitrate(adj.targetBitrate)
                    telemetry = telemetry.copy(
                        congestionLevel = adj.level,
                        effectiveBitrateKbps = adj.targetBitrate / 1000
                    )
                    onLog("自适应拥塞控制 L${adj.level}：${adj.reason}")
                }
            }
        }

        private fun emitStatus(text: String, now: Double = uptimeSec()) {
            if (!isActive) return
            if (text != telemetry.statusText || (now - lastStatusEmittedAt) >= 0.5) {
                lastStatusEmittedAt = now
                telemetry = telemetry.copy(statusText = text)
                onUpdate(telemetry)
            }
        }

        private fun fail(e: Throwable) {
            val msg = "推流异常：${e.localizedMessage ?: e.javaClass.simpleName}"
            telemetry = telemetry.copy(isCasting = false, instrumentConnected = false, statusText = msg)
            onLog(msg)
            onUpdate(telemetry)
            cancel()
            close()
        }

        fun close() {
            future?.cancel(false)
            future = null
            runCatching {
                controlSocket?.let { sendUdp(it, NinebotH264Packetizer.CONTROL_PORT, NinebotH264Packetizer.BYE) }
            }
            // 先关 Socket 立即唤醒阻塞中的收包线程
            runCatching { videoSocket?.close() }
            runCatching { controlSocket?.close() }
            videoSocket = null
            controlSocket = null
            controlReaderThread?.interrupt()
            videoReaderThread?.interrupt()
            controlReaderThread = null
            videoReaderThread = null
            controlInbox.clear()
            videoInbox.clear()
            encoder?.release()
            encoder = null
            kcp = null
        }

        private fun uptimeSec(): Double = SystemClock.elapsedRealtime() / 1000.0
    }
}

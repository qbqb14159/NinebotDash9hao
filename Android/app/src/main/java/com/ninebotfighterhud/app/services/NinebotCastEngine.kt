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
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit
import kotlin.math.max
import kotlin.math.roundToInt

object NetworkInterfaceDiscovery {
    fun wifiIPv4Address(): String? {
        var fallback: String? = null
        runCatching {
            val ifaces = NetworkInterface.getNetworkInterfaces() ?: return null
            while (ifaces.hasMoreElements()) {
                val nif = ifaces.nextElement()
                if (!nif.isUp || nif.isLoopback) continue
                val addrs = nif.inetAddresses
                while (addrs.hasMoreElements()) {
                    val addr = addrs.nextElement()
                    if (addr is Inet4Address && !addr.isLoopbackAddress) {
                        val ip = addr.hostAddress ?: continue
                        if (ip.startsWith("169.254.") || ip.startsWith("0.")) continue
                        if (nif.name.startsWith("wlan") || nif.name.startsWith("ap") || nif.name == "en0") {
                            return ip
                        }
                        if (fallback == null) fallback = ip
                    }
                }
            }
        }
        return fallback
    }

    fun inferredGatewayIP(wifiIP: String): String? {
        val parts = wifiIP.split(".")
        if (parts.size != 4) return null
        return "${parts[0]}.${parts[1]}.${parts[2]}.1"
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
        val encoderErrorCount: Int = 0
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

    private var activeSession: Session? = null

    fun updateHUDState(state: HUDRenderState) {
        synchronized(stateLock) {
            latestState = state
        }
    }

    private fun snapshotHUDState(): HUDRenderState = synchronized(stateLock) { latestState }

    fun start(settings: AppSettings) {
        stop()
        val localIP = NetworkInterfaceDiscovery.wifiIPv4Address() ?: "0.0.0.0"
        val wifiNet = NetworkInterfaceDiscovery.findActiveWifiNetwork(context)
        if (settings.lockScreenKeepAlive) {
            CastForegroundService.start(context, "正在推流至 ${settings.targetIP} (${settings.effectiveFPS} FPS)")
        }
        val session = Session(
            settings = settings,
            localIP = localIP,
            wifiNetwork = wifiNet,
            renderer = renderer,
            stateProvider = ::snapshotHUDState,
            onUpdate = { tel -> mainHandler.post { onTelemetryUpdate?.invoke(tel) } },
            onLog = { msg -> mainHandler.post { onLog?.invoke(msg) } }
        )
        activeSession = session
        executor.execute { session.start() }
    }

    fun requestImmediateFrame(forceKeyframe: Boolean = false) {
        val session = activeSession ?: return
        session.requestImmediateFrame(forceKeyframe)
    }

    fun stop() {
        CastForegroundService.stop(context)
        val previous = activeSession ?: return
        activeSession = null
        previous.cancel()
        executor.execute { previous.close() }
        mainHandler.post {
            onTelemetryUpdate?.invoke(CastTelemetry(isCasting = false, statusText = "投屏已停止"))
        }
    }

    fun shutdown() {
        stop()
        executor.shutdownNow()
    }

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
        private var remoteAddr: InetAddress? = null
        private var kcp: NinebotKCPTransport? = null
        private var encoder: NinebotH264Encoder? = null

        private val packetizer = NinebotH264Packetizer()
        private val congestion = NinebotCongestionGovernor(settings.screenSize.bitrate)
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
        private var sentFrames = 0
        private var acknowledgedKCP = false
        private var telemetry = CastTelemetry(effectiveBitrateKbps = settings.screenSize.bitrate / 1000)

        private val isSevenInch: Boolean = settings.screenSize == DashboardScreenSize.SEVEN_INCH

        private val isActive: Boolean
            get() = synchronized(lock) { !cancelled }

        fun cancel() {
            synchronized(lock) { cancelled = true }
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
                val vSock = openUdpSocket(NinebotH264Packetizer.VIDEO_PORT)
                val cSock = openUdpSocket(NinebotH264Packetizer.CONTROL_PORT)
                videoSocket = vSock
                controlSocket = cSock

                onLog("投屏已启动：${settings.screenSize.title} · 本地 $localIP -> 仪表 ${settings.targetIP} · ${settings.effectiveFPS} FPS")
                emitStatus("等待九号仪表回应…")

                future = executor.scheduleAtFixedRate({ tick() }, 0L, 10L, TimeUnit.MILLISECONDS)
            } catch (e: BindException) {
                telemetry = telemetry.copy(portOccupiedWarning = true)
                fail(IllegalStateException("端口 5012/5013 已被占用，请关闭后台其他投屏应用后重试", e))
            } catch (e: Exception) {
                fail(e)
            }
        }

        private fun openUdpSocket(localPort: Int): DatagramSocket {
            val sock = DatagramSocket(null).apply {
                reuseAddress = true
                sendBufferSize = 256 * 1024
                soTimeout = 1
                bind(InetSocketAddress(localPort))
            }
            wifiNetwork?.let { net ->
                runCatching { net.bindSocket(sock) }
            }
            return sock
        }

        private fun sendUdp(socket: DatagramSocket, port: Int, data: ByteArray) {
            val addr = remoteAddr ?: return
            socket.send(DatagramPacket(data, data.size, addr, port))
        }

        private fun receiveNonBlocking(socket: DatagramSocket): ByteArray? {
            val buf = ByteArray(2048)
            val pkt = DatagramPacket(buf, buf.size)
            return try {
                socket.receive(pkt)
                if (pkt.length > 0) buf.copyOfRange(0, pkt.length) else null
            } catch (_: SocketTimeoutException) {
                null
            } catch (_: Exception) {
                null
            }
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

                // 2. 排空 5013 心跳应答并计算 RTT
                repeat(16) {
                    val replyData = receiveNonBlocking(cSock) ?: return@repeat
                    if (isSevenInch) {
                        val reply = NinebotH264Packetizer.sevenInchHeartbeatReply(replyData)
                        if (reply != null && ((heartbeatCounter - reply.counter) and 0xFFFF_FFFFL) < 8L) {
                            lastReplyAt = now
                            updateRTT(reply.counter, now)
                            if (kcp == null) {
                                kcp = NinebotKCPTransport(
                                    conv = reply.conversation,
                                    sendDatagram = { dg ->
                                        runCatching {
                                            sendUdp(vSock, NinebotH264Packetizer.VIDEO_PORT, dg)
                                            true
                                        }.getOrDefault(false)
                                    },
                                    receiveDatagram = { receiveNonBlocking(vSock) }
                                )
                                onLog("七寸 KCP 会话协商成功：conv=${reply.conversation}")
                            }
                        }
                    } else {
                        val counter = NinebotH264Packetizer.heartbeatReplyCounter(replyData)
                        if (counter != null && ((heartbeatCounter - counter) and 0xFFFF_FFFFL) < 8L) {
                            lastReplyAt = now
                            updateRTT(counter, now)
                        }
                    }
                }

                // 更新连接状态提示
                val replied = lastReplyAt
                if (replied != null && (now - replied) < 4.0) {
                    telemetry = telemetry.copy(instrumentConnected = true)
                    when {
                        isSevenInch && !acknowledgedKCP -> emitStatus("仪表已回应，等待 KCP 画面确认…")
                        cadence.isIdleDraining -> emitStatus("仪表已连接 · 等红灯低帧排空中")
                        else -> emitStatus("仪表已回应 · 正在推流（${settings.effectiveFPS} FPS）")
                    }
                } else if (now - startUptime > 4.0) {
                    telemetry = telemetry.copy(instrumentConnected = false)
                    emitStatus("等待仪表回应（请确认已连九号热点且无占链应用）")
                }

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
            val size = settings.screenSize
            val encoded = encodeH264(state, size.pixelWidth, size.pixelHeight, now, forceKeyframe) ?: return

            if (!isSevenInch && congestion.shouldSkipFrameForDrain(encoded.isKeyframe)) return

            val tsMs = (now * 1000.0).toLong() and 0xFFFF_FFFFL
            val packets = packetizer.packets(encoded.data, tsMs, encoded.isKeyframe, repeatKeyframe = false)

            try {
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
                telemetry = telemetry.copy(sentFrames = sentFrames)
                if (encoded.isKeyframe) lastKeyframeAt = now
            } catch (_: Exception) {
                lastKeyframeAt = Double.NEGATIVE_INFINITY
            }
        }

        private fun encodeH264(
            state: HUDRenderState,
            width: Int,
            height: Int,
            now: Double,
            forceKeyframeNow: Boolean
        ): H264EncodedFrame? {
            return try {
                if (encoder == null) {
                    if (now - lastCodecFailureAt < 0.5) return null
                    encoder = NinebotH264Encoder(
                        width = width,
                        height = height,
                        fps = settings.effectiveFPS,
                        initialBitrate = congestion.effectiveBitrate,
                        isSevenInch = isSevenInch
                    )
                    lastKeyframeAt = Double.NEGATIVE_INFINITY
                }
                val enc = encoder ?: return null
                val needKey = forceKeyframeNow || (now - lastKeyframeAt) >= 1.0
                enc.encodeFrame(needKey) { canvas ->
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
                null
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

        private fun emitStatus(text: String) {
            if (text != telemetry.statusText || sentFrames % 15 == 0) {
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
            encoder?.release()
            encoder = null
            kcp = null
            runCatching { videoSocket?.close() }
            runCatching { controlSocket?.close() }
            videoSocket = null
            controlSocket = null
        }

        private fun uptimeSec(): Double = SystemClock.elapsedRealtime() / 1000.0
    }
}

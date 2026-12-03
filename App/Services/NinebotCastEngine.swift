import CoreMedia
import Foundation
import NavHUDCore
import VideoToolbox

/// 九号仪表无线投屏引擎：
/// - 统一调度 `FighterHUDRenderer` 离屏渲染 -> 5寸 H.264/UDP (`5012/5013`) 与 7寸 H.264/KCP
/// - 绑定 Wi-Fi (`en0`) IPv4 网卡发包，让蜂窝移动数据继续跑高德导航互不干扰
/// - 默认 15 FPS 超低延迟、5013 心跳队列排空 + RTT 监测、等红灯低帧排空、锁屏静音保活
final class NinebotCastEngine: @unchecked Sendable {
    struct CastTelemetry: Equatable, Sendable {
        var isCasting: Bool = false
        var statusText: String = "未投屏"
        var instrumentConnected: Bool = false
        var rttMilliseconds: Int? = nil
        var sentFrames: Int = 0
        var encoderErrorCount: Int = 0
        var congestionLevel: Int = 0
        var effectiveBitrateKbps: Int = 1500
        var isIdleDraining: Bool = false
        var localWiFiIP: String? = nil
        var portOccupiedWarning: Bool = false
        var actualFPS: Double = 0
        var framePipelineMs: Double = 0
    }

    private let queue = DispatchQueue(label: "com.ninebotfighterhud.cast", qos: .userInitiated)
    private let renderer = FighterHUDRenderer()
    private let keepAlive = BackgroundKeepAlive()

    private let stateLock = NSLock()
    private var latestHUDState = HUDRenderState()
    private let sessionLock = NSLock()
    private var sessionGeneration: UInt64 = 0
    private var activeSession: Session?

    var onTelemetryUpdate: ((CastTelemetry) -> Void)?
    var onLog: ((String) -> Void)?
    var onRenderAnomaly: ((String, String) -> Void)? {
        didSet { renderer.onRenderAnomaly = onRenderAnomaly }
    }

    func updateHUDState(_ state: HUDRenderState) {
        stateLock.lock()
        latestHUDState = state
        stateLock.unlock()
    }

    private func snapshotHUDState() -> HUDRenderState {
        stateLock.lock()
        defer { stateLock.unlock() }
        return latestHUDState
    }

    private func isCurrentGeneration(_ gen: UInt64) -> Bool {
        sessionLock.lock()
        defer { sessionLock.unlock() }
        return sessionGeneration == gen
    }

    func start(settings: AppSettings) {
        stopInternal(emitStoppedState: false)

        let localIP = NetworkInterfaceDiscovery.wifiIPv4Address() ?? "0.0.0.0"
        if settings.lockScreenKeepAlive {
            keepAlive.onLog = onLog
            keepAlive.start()
        }

        sessionLock.lock()
        sessionGeneration &+= 1
        let gen = sessionGeneration
        sessionLock.unlock()

        let session = Session(
            queue: queue,
            renderer: renderer,
            settings: settings,
            localIP: localIP,
            stateProvider: { [weak self] in self?.snapshotHUDState() ?? HUDRenderState() },
            onUpdate: { [weak self] telemetry in
                DispatchQueue.main.async {
                    guard let self, self.isCurrentGeneration(gen) else { return }
                    self.onTelemetryUpdate?(telemetry)
                }
            },
            onLog: { [weak self] msg in
                DispatchQueue.main.async {
                    guard let self, self.isCurrentGeneration(gen) else { return }
                    self.onLog?(msg)
                }
            }
        )
        sessionLock.lock()
        activeSession = session
        sessionLock.unlock()
        queue.async {
            session.start()
        }
    }

    func requestImmediateFrame(forceKeyframe: Bool = false) {
        sessionLock.lock()
        let session = activeSession
        sessionLock.unlock()
        guard let session else { return }
        session.requestImmediateFrame(forceKeyframe: forceKeyframe)
    }

    func stop() {
        stopInternal(emitStoppedState: true)
    }

    private func stopInternal(emitStoppedState: Bool) {
        keepAlive.stop()
        sessionLock.lock()
        let previous = activeSession
        activeSession = nil
        sessionGeneration &+= 1
        let stopGen = sessionGeneration
        sessionLock.unlock()

        previous?.cancel()
        if let previous {
            queue.async {
                previous.close()
            }
        }
        if emitStoppedState {
            let stopped = CastTelemetry(isCasting: false, statusText: "投屏已停止")
            if Thread.isMainThread {
                onTelemetryUpdate?(stopped)
            } else {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.isCurrentGeneration(stopGen) else { return }
                    self.onTelemetryUpdate?(stopped)
                }
            }
        }
    }

    deinit {
        stop()
    }

    // MARK: - Cast Session Worker

    private final class Session: @unchecked Sendable {
        let queue: DispatchQueue
        let renderer: FighterHUDRenderer
        let settings: AppSettings
        let localIP: String
        let stateProvider: () -> HUDRenderState
        let onUpdate: (CastTelemetry) -> Void
        let onLog: (String) -> Void

        private let lock = NSLock()
        private var cancelled = false
        private var pendingImmediateFrame = false
        private var pendingForceKeyframe = false
        private var encodedResult: Result<H264EncodedFrame, Error>?

        private var timer: DispatchSourceTimer?
        private var videoSocket: NinebotUDPSocket?
        private var controlSocket: NinebotUDPSocket?
        private var kcp: NinebotKCPTransport?
        private var encoder: NinebotH264Encoder?

        private let h264Packetizer = NinebotH264Packetizer()
        private let congestion: NinebotCongestionGovernor
        private var cadence: StreamCadenceController

        private let startUptime = ProcessInfo.processInfo.systemUptime
        private var heartbeatCounter: UInt32 = 0
        private var heartbeatSentAt: [UInt32: TimeInterval] = [:]
        private var nextHeartbeatAt: TimeInterval = 0
        private var lastReplyAt: TimeInterval?
        private var lastKeyframeAt: TimeInterval = -.infinity
        private var lastCodecFailureAt: TimeInterval = -.infinity
        private var lastStatusEmittedAt: TimeInterval = -.infinity
        private var sentFrames: Int = 0
        private var sentFrameTimestamps: [TimeInterval] = []
        private var emaPipelineMs: Double = 0
        private var acknowledgedKCP = false
        private var telemetry = CastTelemetry()

        var isSevenInch: Bool { settings.screenSize == .sevenInch }

        init(
            queue: DispatchQueue,
            renderer: FighterHUDRenderer,
            settings: AppSettings,
            localIP: String,
            stateProvider: @escaping () -> HUDRenderState,
            onUpdate: @escaping (CastTelemetry) -> Void,
            onLog: @escaping (String) -> Void
        ) {
            self.queue = queue
            self.renderer = renderer
            self.settings = settings
            self.localIP = localIP
            self.stateProvider = stateProvider
            self.onUpdate = onUpdate
            self.onLog = onLog
            let baseBitrate = settings.screenSize.bitrate(forFPS: settings.effectiveFPS)
            self.congestion = NinebotCongestionGovernor(baseBitrate: baseBitrate)
            self.telemetry.effectiveBitrateKbps = baseBitrate / 1000
            self.cadence = StreamCadenceController(
                activeFPS: settings.effectiveFPS,
                idleFPS: 2,
                idleDrainEnabled: settings.idleLowFPSDrainEnabled
            )
        }

        private var isActive: Bool {
            lock.lock()
            defer { lock.unlock() }
            return !cancelled
        }

        func cancel() {
            lock.lock()
            cancelled = true
            lock.unlock()
        }

        func requestImmediateFrame(forceKeyframe: Bool) {
            lock.lock()
            pendingImmediateFrame = true
            if forceKeyframe { pendingForceKeyframe = true }
            let stillActive = !cancelled
            lock.unlock()
            guard stillActive else { return }
            queue.async { [weak self] in
                self?.tick()
            }
        }

        private func consumeImmediateFlags() -> (immediate: Bool, forceKeyframe: Bool) {
            lock.lock()
            let immediate = pendingImmediateFrame
            let keyframe = pendingForceKeyframe
            pendingImmediateFrame = false
            pendingForceKeyframe = false
            lock.unlock()
            return (immediate, keyframe)
        }

        func start() {
            guard isActive else { return }
            telemetry.isCasting = true
            telemetry.localWiFiIP = localIP == "0.0.0.0" ? nil : localIP
            telemetry.portOccupiedWarning = false

            do {
                let vPort = NinebotH264Packetizer.videoPort
                let cPort = NinebotH264Packetizer.controlPort
                videoSocket = try NinebotUDPSocket(localIP: localIP, localPort: vPort, remoteIP: settings.targetIP, remotePort: vPort)
                controlSocket = try NinebotUDPSocket(localIP: localIP, localPort: cPort, remoteIP: settings.targetIP, remotePort: cPort)

                onLog("投屏已启动：\(settings.screenSize.title) · 本地 \(localIP) -> 仪表 \(settings.targetIP) · \(settings.effectiveFPS) FPS · \(telemetry.effectiveBitrateKbps) kbps")
                emitStatus("等待九号仪表回应…")

                // 按目标帧率自适应调度周期：45/60 FPS 用 4ms，25-40 FPS 用 5ms，其余 8ms，消除 10ms 量化抖动
                let fps = settings.effectiveFPS
                let tickMs = fps >= 40 ? 4 : (fps >= 25 ? 5 : 8)
                let src = DispatchSource.makeTimerSource(queue: queue)
                src.schedule(deadline: .now(), repeating: .milliseconds(tickMs), leeway: .milliseconds(1))
                src.setEventHandler { [weak self] in
                    self?.tick()
                }
                timer = src
                src.resume()
            } catch let sockErr as NinebotSocketError {
                telemetry.portOccupiedWarning = sockErr.isAddressInUse
                fail(sockErr)
            } catch {
                fail(error)
            }
        }

        private func tick() {
            guard isActive, let videoSocket, let controlSocket else { return }
            let now = ProcessInfo.processInfo.systemUptime

            do {
                // 1. 每秒发送一次 5013 心跳
                if now >= nextHeartbeatAt {
                    nextHeartbeatAt = now + 1.0
                    heartbeatCounter &+= 1
                    heartbeatSentAt[heartbeatCounter] = now
                    if heartbeatSentAt.count > 16 {
                        let oldest = heartbeatSentAt.keys.min()
                        if let oldest { heartbeatSentAt.removeValue(forKey: oldest) }
                    }
                    let hb = NinebotH264Packetizer.heartbeat(counter: heartbeatCounter)
                    do { try controlSocket.send(hb) }
                    catch let err as NinebotSocketError where err.isTransient {}
                }

                // 2. 排空 5013 心跳应答队列，消除积压并计算 RTT
                for _ in 0..<16 {
                    guard let replyData = try controlSocket.receive() else { break }
                    if isSevenInch, let reply = NinebotH264Packetizer.sevenInchHeartbeatReply(replyData),
                       heartbeatCounter &- reply.counter < 8 {
                        lastReplyAt = now
                        updateRTT(counter: reply.counter, now: now)
                        if kcp == nil {
                            kcp = try NinebotKCPTransport(socket: videoSocket, conversation: reply.conversation)
                            onLog("七寸 KCP 会话协商成功：conv=\(reply.conversation)")
                        }
                    } else if !isSevenInch, let counter = NinebotH264Packetizer.heartbeatReplyCounter(replyData),
                              heartbeatCounter &- counter < 8 {
                        lastReplyAt = now
                        updateRTT(counter: counter, now: now)
                    }
                }

                // 更新连接状态提示
                if let lastReplyAt, now - lastReplyAt < 4.0 {
                    telemetry.instrumentConnected = true
                    if isSevenInch && !acknowledgedKCP {
                        emitStatus("仪表已回应，等待 KCP 画面确认…")
                    } else if cadence.isIdleDraining {
                        emitStatus("仪表已连接 · 等红灯低帧排空中")
                    } else if telemetry.actualFPS >= 1.0 {
                        emitStatus(String(format: "仪表已回应 · 实测 %.1f / %d FPS", telemetry.actualFPS, settings.effectiveFPS))
                    } else {
                        emitStatus("仪表已回应 · 正在推流（\(settings.effectiveFPS) FPS）")
                    }
                } else if now - startUptime > 4.0 {
                    telemetry.instrumentConnected = false
                    emitStatus("等待仪表回应（请确认已连九号热点且官方 App 已划掉）")
                }

                // 3. 7 寸 KCP 协议轮询
                if isSevenInch {
                    guard let kcp else { return }
                    if try kcp.poll(at: now), !acknowledgedKCP {
                        acknowledgedKCP = true
                        onLog("七寸仪表已确认接收 KCP 视频流")
                    }
                    guard kcp.canAcceptFrame else { return }
                }

                // 4. 帧率节奏、静止唤醒与切主题瞬时出帧控制
                let state = stateProvider()
                let flags = consumeImmediateFlags()
                let decision = cadence.evaluateFrame(now: now, state: state, forceImmediate: flags.immediate)
                guard decision.shouldEmit else { return }
                telemetry.isIdleDraining = cadence.isIdleDraining

                // 5. 渲染离屏画面并硬编发包
                try renderAndSendH264(
                    state: state,
                    socket: videoSocket,
                    now: now,
                    forceKeyframe: flags.forceKeyframe || decision.shouldForceKeyframe
                )
            } catch {
                fail(error)
            }
        }

        private func renderAndSendH264(
            state: HUDRenderState,
            socket: NinebotUDPSocket,
            now: TimeInterval,
            forceKeyframe: Bool = false
        ) throws {
            let needKeyframe = forceKeyframe || encoder == nil || (now - lastKeyframeAt) >= 1.0
            // 拥塞 >= 2 级时必须在渲染与硬编「之前」隔帧节流，绝不丢弃已编码输出的 P 帧（否则破坏参考链导致画面撕裂）
            if !isSevenInch && congestion.shouldSkipFrameForDrain(isKeyframe: needKeyframe) {
                return
            }

            let pipeStart = ProcessInfo.processInfo.systemUptime
            let size = settings.screenSize
            guard let pixelBuffer = renderer.renderPixelBuffer(state: state, width: size.pixelWidth, height: size.pixelHeight) else {
                return
            }
            guard let encoded = encodeH264(pixelBuffer, at: now, forceKeyframeNow: needKeyframe) else { return }

            let tsMs = UInt32(truncatingIfNeeded: Int64(now * 1_000))
            let packets = h264Packetizer.packets(
                for: encoded.data,
                timestampMilliseconds: tsMs,
                isKeyframe: encoded.isKeyframe,
                repeatKeyframe: false
            )

            do {
                if isSevenInch {
                    guard let kcp, try kcp.enqueueFrame(packets) else {
                        lastKeyframeAt = -.infinity
                        return
                    }
                } else {
                    for (idx, packet) in packets.enumerated() {
                        guard isActive else { return }
                        try socket.send(packet)
                        // 仅对大体积关键帧（>22 片）做轻微间隔，常规 P 帧零休眠直发降低端到端延迟
                        if packets.count > 22, idx + 1 < packets.count, (idx + 1).isMultiple(of: 10) {
                            usleep(400)
                        }
                    }
                }
                let pipeMs = (ProcessInfo.processInfo.systemUptime - pipeStart) * 1000.0
                emaPipelineMs = emaPipelineMs == 0 ? pipeMs : (emaPipelineMs * 0.8 + pipeMs * 0.2)
                sentFrames += 1
                sentFrameTimestamps.append(now)
                while let first = sentFrameTimestamps.first, now - first > 1.0 {
                    sentFrameTimestamps.removeFirst()
                }
                let measuredFPS: Double
                if sentFrameTimestamps.count >= 2, let first = sentFrameTimestamps.first {
                    let span = max(0.25, now - first)
                    measuredFPS = Double(sentFrameTimestamps.count - 1) / span
                } else {
                    measuredFPS = Double(sentFrameTimestamps.count)
                }
                telemetry.sentFrames = sentFrames
                telemetry.actualFPS = (measuredFPS * 10.0).rounded() / 10.0
                telemetry.framePipelineMs = (emaPipelineMs * 10.0).rounded() / 10.0
                if encoded.isKeyframe { lastKeyframeAt = now }
            } catch let err as NinebotSocketError where err.isTransient {
                lastKeyframeAt = -.infinity
            }
        }

        private func encodeH264(
            _ pixelBuffer: CVPixelBuffer,
            at now: TimeInterval,
            forceKeyframeNow: Bool = false,
            allowRetry: Bool = true
        ) -> H264EncodedFrame? {
            do {
                if encoder == nil {
                    guard now - lastCodecFailureAt >= 0.5 else { return nil }
                    let size = settings.screenSize
                    let profile = (isSevenInch && settings.effectiveFPS <= 35) ? kVTProfileLevel_H264_Baseline_3_1 : kVTProfileLevel_H264_Baseline_AutoLevel
                    encoder = try NinebotH264Encoder(
                        width: size.pixelWidth,
                        height: size.pixelHeight,
                        fps: settings.effectiveFPS,
                        bitrate: congestion.effectiveBitrate,
                        profileLevel: profile
                    ) { [weak self] result in
                        guard let self else { return }
                        self.lock.lock()
                        self.encodedResult = result
                        self.lock.unlock()
                    }
                    lastKeyframeAt = -.infinity
                }
                guard let encoder else { return nil }
                try encoder.encode(
                    pixelBuffer,
                    presentationTime: CMTime(seconds: now, preferredTimescale: 1_000_000),
                    forceKeyframe: forceKeyframeNow || (now - lastKeyframeAt) >= 1.0
                )
                encoder.complete()

                lock.lock()
                let result = encodedResult
                encodedResult = nil
                lock.unlock()
                return try result?.get()
            } catch NinebotH264EncoderError.frameDropped {
                return nil
            } catch let encErr as NinebotH264EncoderError where allowRetry && encErr.isInvalidSession {
                // iOS 锁屏/切后台/回前台时会系统性回收 VideoToolbox 会话（-12903 kVTInvalidSessionErr）：
                // 零等待当场静默重建并重编当前帧，不丢帧、不刷屏告警
                encoder?.invalidate()
                encoder = nil
                lastKeyframeAt = -.infinity
                return encodeH264(pixelBuffer, at: now, forceKeyframeNow: true, allowRetry: false)
            } catch {
                encoder?.invalidate()
                encoder = nil
                telemetry.encoderErrorCount += 1
                if now - lastCodecFailureAt > 4.0 {
                    onLog("H.264 硬编自愈重建（累计 \(telemetry.encoderErrorCount) 次）：\(error.localizedDescription)")
                }
                lastCodecFailureAt = now
                return nil
            }
        }

        private func updateRTT(counter: UInt32, now: TimeInterval) {
            if let sent = heartbeatSentAt[counter] {
                let ms = max(1, Int(((now - sent) * 1000.0).rounded()))
                telemetry.rttMilliseconds = ms
                if !isSevenInch, let adj = congestion.recordRtt(Double(ms), at: now) {
                    encoder?.updateBitrate(adj.targetBitrate)
                    telemetry.congestionLevel = adj.level
                    telemetry.effectiveBitrateKbps = adj.targetBitrate / 1000
                    onLog("自适应拥塞控制 L\(adj.level)：\(adj.reason)")
                }
            }
        }

        private func emitStatus(_ text: String) {
            guard isActive else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if text != telemetry.statusText || (now - lastStatusEmittedAt) >= 0.5 {
                lastStatusEmittedAt = now
                telemetry.statusText = text
                onUpdate(telemetry)
            }
        }

        private func fail(_ error: Error) {
            let msg = "推流异常：\(error.localizedDescription)"
            onLog(msg)
            telemetry.isCasting = false
            telemetry.instrumentConnected = false
            telemetry.statusText = msg
            onUpdate(telemetry)
            close()
        }

        func close() {
            timer?.cancel()
            timer = nil
            try? controlSocket?.send(NinebotH264Packetizer.bye)
            controlSocket?.close()
            controlSocket = nil
            kcp = nil
            videoSocket?.close()
            videoSocket = nil
            encoder?.invalidate()
            encoder = nil
        }
    }
}

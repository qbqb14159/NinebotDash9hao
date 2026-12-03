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
    /// 周期性/停播性能诊断上报：(code, message, metadata)
    var onPerfDiagnostic: ((String, String, [String: String]) -> Void)?
    var onRenderAnomaly: ((String, String) -> Void)? {
        didSet {
            queue.async { [weak self] in
                guard let self else { return }
                self.renderer.onRenderAnomaly = self.onRenderAnomaly
            }
        }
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
        stopInternal(emitStoppedState: false, keepAudioAlive: settings.lockScreenKeepAlive)

        let localIP = NetworkInterfaceDiscovery.wifiIPv4Address() ?? "0.0.0.0"
        if settings.lockScreenKeepAlive {
            keepAlive.onLog = onLog
            keepAlive.start()
        } else {
            keepAlive.stop()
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
            },
            onPerfDiagnostic: { [weak self] code, msg, meta in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.onPerfDiagnostic?(code, msg, meta)
                }
            },
            onFailure: { [weak self] in
                guard let self else { return }
                self.sessionLock.lock()
                if self.sessionGeneration == gen {
                    self.activeSession = nil
                }
                self.sessionLock.unlock()
                self.keepAlive.stop()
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
        stopInternal(emitStoppedState: true, keepAudioAlive: false)
    }

    private func stopInternal(emitStoppedState: Bool, keepAudioAlive: Bool) {
        if !keepAudioAlive {
            keepAlive.stop()
        }
        sessionLock.lock()
        let previous = activeSession
        activeSession = nil
        sessionGeneration &+= 1
        let stopGen = sessionGeneration
        sessionLock.unlock()

        let lastSummary = previous?.latestTelemetrySnapshot()
        if let previous {
            previous.emitFinalPerfSummary(reason: emitStoppedState ? "stop" : "restart")
            previous.cancel()
            queue.async {
                previous.close()
            }
        }
        if emitStoppedState {
            var stopped = lastSummary ?? CastTelemetry()
            stopped.isCasting = false
            stopped.instrumentConnected = false
            stopped.isIdleDraining = false
            stopped.statusText = "投屏已停止"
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
        stopInternal(emitStoppedState: false, keepAudioAlive: false)
    }

    // MARK: - Cast Session Worker

    private final class Session: @unchecked Sendable {
        let queue: DispatchQueue
        let renderer: FighterHUDRenderer
        let settings: AppSettings
        var localIP: String
        let stateProvider: () -> HUDRenderState
        let onUpdate: (CastTelemetry) -> Void
        let onLog: (String) -> Void
        let onPerfDiagnostic: (String, String, [String: String]) -> Void
        let onFailure: () -> Void

        private let lock = NSLock()
        private var cancelled = false
        private var pendingImmediateFrame = false
        private var pendingForceKeyframe = false
        private var encodedResult: Result<H264EncodedFrame, Error>?
        private var telemetrySnapshotStorage = CastTelemetry()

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
        private var lastPerfLogAt: TimeInterval = 0
        private var lastWiFiRebindCheckAt: TimeInterval = 0
        private var wasInstrumentConnected = false
        private var lastDiscreteStatusKey: (Bool, Bool, Int, Bool) = (false, false, 0, false)
        private var lastThemeID: String = ""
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
            onLog: @escaping (String) -> Void,
            onPerfDiagnostic: @escaping (String, String, [String: String]) -> Void,
            onFailure: @escaping () -> Void
        ) {
            self.queue = queue
            self.renderer = renderer
            self.settings = settings
            self.localIP = localIP
            self.stateProvider = stateProvider
            self.onUpdate = onUpdate
            self.onLog = onLog
            self.onPerfDiagnostic = onPerfDiagnostic
            self.onFailure = onFailure
            let baseBitrate = settings.screenSize.bitrate(forFPS: settings.effectiveFPS)
            self.congestion = NinebotCongestionGovernor(baseBitrate: baseBitrate)
            self.telemetry.effectiveBitrateKbps = baseBitrate / 1000
            self.telemetry.localWiFiIP = localIP == "0.0.0.0" ? nil : localIP
            self.telemetrySnapshotStorage = self.telemetry
            self.lastPerfLogAt = self.startUptime
            self.lastWiFiRebindCheckAt = self.startUptime
            self.lastThemeID = settings.themeStyle.rawValue
            self.cadence = StreamCadenceController(
                activeFPS: settings.effectiveFPS,
                idleFPS: 2,
                idleDrainEnabled: settings.idleLowFPSDrainEnabled
            )
        }

        func latestTelemetrySnapshot() -> CastTelemetry {
            lock.lock()
            defer { lock.unlock() }
            return telemetrySnapshotStorage
        }

        private func syncSnapshot() {
            lock.lock()
            telemetrySnapshotStorage = telemetry
            lock.unlock()
        }

        func emitFinalPerfSummary(reason: String) {
            let snap = latestTelemetrySnapshot()
            guard snap.sentFrames > 0 else { return }
            let durationSec = max(0.0, ProcessInfo.processInfo.systemUptime - startUptime)
            let rttStr = snap.rttMilliseconds.map { "\($0)ms" } ?? "--"
            let msg = String(
                format: "投屏性能汇总(%@)：实测 %.1f/%d FPS · 耗时 %.1fms · 码率 %dkbps(L%d) · RTT %@ · 总帧 %d · 时长 %.0fs",
                reason, snap.actualFPS, settings.effectiveFPS, snap.framePipelineMs,
                snap.effectiveBitrateKbps, snap.congestionLevel, rttStr, snap.sentFrames, durationSec
            )
            onPerfDiagnostic("CAST_PERF_SUMMARY", msg, [
                "reason": reason,
                "targetFPS": "\(settings.effectiveFPS)",
                "actualFPS": String(format: "%.1f", snap.actualFPS),
                "pipelineMs": String(format: "%.1f", snap.framePipelineMs),
                "bitrateKbps": "\(snap.effectiveBitrateKbps)",
                "congestionLevel": "\(snap.congestionLevel)",
                "rttMs": snap.rttMilliseconds.map(String.init) ?? "",
                "sentFrames": "\(snap.sentFrames)",
                "encoderErrors": "\(snap.encoderErrorCount)",
                "theme": lastThemeID
            ])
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

                // 按目标帧率自适应调度周期：25-30 FPS 用 5ms，其余用 8ms，消除 10ms 量化抖动
                let fps = settings.effectiveFPS
                let tickMs = fps >= 25 ? 5 : 8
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
            guard isActive, var videoSocket = self.videoSocket, var controlSocket = self.controlSocket else { return }
            let now = ProcessInfo.processInfo.systemUptime

            do {
                // 0. 尚未连通仪表时，每 2.5 秒检测 Wi-Fi (en0) IP 是否出现/变更，自动热重建 socket（避免先点投屏再连热点失联）
                if !telemetry.instrumentConnected, (now - lastWiFiRebindCheckAt) >= 2.5 {
                    lastWiFiRebindCheckAt = now
                    if let currentWiFi = NetworkInterfaceDiscovery.wifiIPv4Address(), currentWiFi != localIP {
                        let vPort = NinebotH264Packetizer.videoPort
                        let cPort = NinebotH264Packetizer.controlPort
                        controlSocket.close()
                        videoSocket.close()
                        self.kcp = nil
                        self.acknowledgedKCP = false
                        self.localIP = currentWiFi
                        self.telemetry.localWiFiIP = currentWiFi
                        let newV = try NinebotUDPSocket(localIP: currentWiFi, localPort: vPort, remoteIP: settings.targetIP, remotePort: vPort)
                        let newC = try NinebotUDPSocket(localIP: currentWiFi, localPort: cPort, remoteIP: settings.targetIP, remotePort: cPort)
                        self.videoSocket = newV
                        self.controlSocket = newC
                        videoSocket = newV
                        controlSocket = newC
                        self.lastKeyframeAt = -.infinity
                        onLog("检测到 Wi-Fi 网卡变更，已自动重绑至 \(currentWiFi) -> \(settings.targetIP)")
                    }
                }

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

                // 2. 排空 5013 心跳应答队列，消除积压并计算 RTT（吞掉瞬态网络抖动错误防止锁屏断流）
                for _ in 0..<16 {
                    let replyData: Data?
                    do {
                        replyData = try controlSocket.receive()
                    } catch let err as NinebotSocketError where err.isTransient {
                        break
                    }
                    guard let replyData else { break }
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

                // 衰减停滞帧率：长时间无新帧发送时清理陈旧时间戳
                if let lastSent = sentFrameTimestamps.last, (now - lastSent) > 1.5 {
                    sentFrameTimestamps.removeAll(keepingCapacity: true)
                    telemetry.actualFPS = 0
                }

                // 更新连接状态提示（断线重连后自动复位拥塞控制器避免卡在 L3）
                let nowConnected = (lastReplyAt != nil && (now - (lastReplyAt ?? 0)) < 4.0)
                if nowConnected && !wasInstrumentConnected && congestion.level > 0 {
                    congestion.reset()
                    encoder?.updateBitrate(congestion.effectiveBitrate)
                    telemetry.congestionLevel = 0
                    telemetry.effectiveBitrateKbps = congestion.effectiveBitrate / 1000
                }
                wasInstrumentConnected = nowConnected
                telemetry.instrumentConnected = nowConnected

                if nowConnected {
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
                    emitStatus("等待仪表回应（请确认已连九号热点且官方 App 已划掉）")
                } else {
                    emitStatus("等待九号仪表回应…")
                }

                // 每 30 秒落盘一次运行期性能诊断（让离线导出的日志也能还原帧率与管线耗时）
                if sentFrames > 0, (now - lastPerfLogAt) >= 30.0 {
                    lastPerfLogAt = now
                    let rttStr = telemetry.rttMilliseconds.map { "\($0)ms" } ?? "--"
                    let msg = String(
                        format: "投屏性能采样：实测 %.1f/%d FPS · 耗时 %.1fms · 码率 %dkbps(L%d) · RTT %@ · 累计 %d 帧",
                        telemetry.actualFPS, settings.effectiveFPS, telemetry.framePipelineMs,
                        telemetry.effectiveBitrateKbps, telemetry.congestionLevel, rttStr, sentFrames
                    )
                    onPerfDiagnostic("CAST_PERF", msg, [
                        "targetFPS": "\(settings.effectiveFPS)",
                        "actualFPS": String(format: "%.1f", telemetry.actualFPS),
                        "pipelineMs": String(format: "%.1f", telemetry.framePipelineMs),
                        "bitrateKbps": "\(telemetry.effectiveBitrateKbps)",
                        "congestionLevel": "\(telemetry.congestionLevel)",
                        "rttMs": telemetry.rttMilliseconds.map(String.init) ?? "",
                        "sentFrames": "\(sentFrames)",
                        "theme": lastThemeID
                    ])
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
                lastThemeID = state.themeStyle.rawValue
                let flags = consumeImmediateFlags()
                let decision = cadence.evaluateFrame(now: now, state: state, forceImmediate: flags.immediate)
                guard decision.shouldEmit else { return }
                telemetry.isIdleDraining = cadence.isIdleDraining

                // 5. 渲染离屏画面并硬编发包
                try renderAndSendH264(
                    state: state,
                    socket: videoSocket,
                    now: now,
                    forceKeyframe: flags.forceKeyframe || decision.shouldForceKeyframe,
                    isImmediate: flags.immediate
                )
            } catch {
                fail(error)
            }
        }

        private func renderAndSendH264(
            state: HUDRenderState,
            socket: NinebotUDPSocket,
            now: TimeInterval,
            forceKeyframe: Bool = false,
            isImmediate: Bool = false
        ) throws {
            let needKeyframe = forceKeyframe || encoder == nil || (now - lastKeyframeAt) >= 1.0
            // 拥塞 >= 2 级时必须在渲染与硬编「之前」隔帧节流（等红灯低帧排空或瞬时切主题帧除外）
            if !isSevenInch && !cadence.isIdleDraining && !isImmediate && congestion.shouldSkipFrameForDrain(isKeyframe: needKeyframe) {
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
                syncSnapshot()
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
            let discreteKey = (
                telemetry.instrumentConnected,
                telemetry.isIdleDraining,
                telemetry.congestionLevel,
                telemetry.portOccupiedWarning
            )
            let stateChanged = discreteKey != lastDiscreteStatusKey || lastStatusEmittedAt == -.infinity
            if stateChanged || (now - lastStatusEmittedAt) >= 0.5 {
                lastStatusEmittedAt = now
                lastDiscreteStatusKey = discreteKey
                telemetry.statusText = text
                syncSnapshot()
                onUpdate(telemetry)
            }
        }

        private func fail(_ error: Error) {
            cancel()
            emitFinalPerfSummary(reason: "error")
            let msg = "推流异常：\(error.localizedDescription)"
            onLog(msg)
            telemetry.isCasting = false
            telemetry.instrumentConnected = false
            telemetry.isIdleDraining = false
            telemetry.statusText = msg
            syncSnapshot()
            onUpdate(telemetry)
            close()
            onFailure()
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

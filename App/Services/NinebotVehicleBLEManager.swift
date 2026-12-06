import CoreBluetooth
import Foundation
import NavHUDCore

/// 九号车辆离线蓝牙 V2（`0x5B -> 0x5D`）只读遥测 + 闭合白名单 `0x23:0x71` 免九号出行开屏管理器：
/// - 独立 `CBCentralManager`，与彦阳保护板蓝牙并行运行、互不干扰；
/// - 绝不发送 `0x5C SET_PWD` 或任何改车/控车指令，不影响官方「九号出行」无感解锁与配对；
/// - 认证通过后自动按 5Hz 只读 `DIS 0x01:0x26` 原车霍尔实时车速，并按需下发 `0x23:0x71` 开屏 / 探活应答 / 优雅退屏。
@MainActor
final class NinebotVehicleBLEManager: NSObject, ObservableObject {
    struct DiscoveredVehicle: Identifiable, Equatable {
        let id: UUID
        var name: String
        var rssi: Int
        var hasNUSService: Bool
    }

    enum ConnectionState: Equatable {
        case unconfigured
        case idle
        case scanning
        case connecting(String)
        case authenticating(String)
        case authenticated(sn: String)
        case error(String)

        var summaryText: String {
            switch self {
            case .unconfigured: return "未配置离线凭证"
            case .idle: return "未连接"
            case .scanning: return "正在扫描九号车辆…"
            case .connecting(let name): return "正在连接 \(name)…"
            case .authenticating(let name): return "正在 V2 认证 \(name)…"
            case .authenticated(let sn): return "已认证（\(sn)）"
            case .error(let msg): return msg
            }
        }

        var isAuthenticated: Bool {
            if case .authenticated = self { return true }
            return false
        }
    }

    @Published private(set) var credentials: NinebotBLECredentials?
    @Published private(set) var connectionState: ConnectionState = .unconfigured
    @Published private(set) var projectionState: NinebotTFTProjectionState = .idle
    @Published private(set) var discoveredVehicles: [DiscoveredVehicle] = []
    @Published private(set) var isScanning: Bool = false
    @Published private(set) var liveVehicleSpeedKmh: Double?
    @Published private(set) var liveVehicleTripDistanceKm: Double?
    @Published private(set) var liveTirePressure: TirePressureReading?
    @Published private(set) var liveFactoryNos: FactoryNosReading?
    @Published private(set) var pairingNotice: String?
    @Published private(set) var isWaitingForPButton: Bool = false
    @Published private(set) var authTimeoutHalted: Bool = false

    /// 是否开启原厂胎压/胎温低频轮询（BLE `0x04:0x8A`），关闭时不发查询帧且隐藏显示
    var tirePressureEnabled: Bool = true {
        didSet {
            if !tirePressureEnabled {
                liveTirePressure = nil
                lastTirePressureUptime = 0
            }
        }
    }

    /// 是否开启原厂氮气状态轮询（DIS `0x01:0x5E`），关闭时不发查询帧、零蓝牙带宽开销
    var nitroPollingEnabled: Bool = false {
        didSet {
            guard nitroPollingEnabled != oldValue else { return }
            lastNosQuerySentUptime = 0
            consecutiveZeroNosReads = 0
            if !nitroPollingEnabled {
                liveFactoryNos = nil
                lastFactoryNosUptime = 0
                loggedFactoryNosDetected = false
            }
        }
    }

    var onLog: ((String) -> Void)?
    /// 收到原车霍尔车速应答时实时回调（原始未缩放 km/h，供投屏零等待刷新）
    var onSpeedUpdate: ((Double, TimeInterval) -> Void)?
    /// 收到仪表主动退屏 `0x71/0xFF` 时回调（用于联动立即停止 UDP 推流与后台保活）
    var onDashboardRequestedStop: (() -> Void)?

    private var central: CBCentralManager!
    private var peripheralsByID: [UUID: CBPeripheral] = [:]
    private var activePeripheral: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var notifyChar: CBCharacteristic?

    private var session: NinebotV2ReadOnlySession?
    private let accumulator = NinebotFrameAccumulator()

    private enum HandshakePhase {
        case none
        case waitingPreComm
        case waitingSetPassword
        case waitingAuth
        case ready
    }

    private var handshakePhase: HandshakePhase = .none
    // 显式按 P 键配对暂存（仅在用户二次确认触发后非空，常规连接/重连永远为 nil）
    private var explicitPairingNewKeyData: Data?
    private var explicitPairingNewKeyHex: String?
    private var explicitPairingSN: String?
    private var shouldStayConnected: Bool = false
    private var isManualScanOnly: Bool = false
    private var reconnectAttempt: Int = 0
    private var consecutiveAuthTimeouts: Int = 0
    private let maxConsecutiveAuthTimeouts: Int = 3
    private var reconnectWorkItem: DispatchWorkItem?
    private var handshakeTimeoutWorkItem: DispatchWorkItem?
    private var pollTimer: DispatchSourceTimer?
    private var nextSpeedQueryWorkItem: DispatchWorkItem?
    private var pendingWriteChunks: [Data] = []

    // 单在途闭环车速轮询状态（目标 15–18Hz / 55ms 节流，永不塞爆车机串口）
    private var isSpeedQueryInFlight: Bool = false
    private var lastSpeedQuerySentUptime: TimeInterval = 0
    private var lastTripQuerySentUptime: TimeInterval = 0
    private var lastTireQuerySentUptime: TimeInterval = 0
    private var lastNosQuerySentUptime: TimeInterval = 0
    private var consecutiveZeroNosReads: Int = 0
    private var loggedFactoryNosDetected: Bool = false
    private let minSpeedPollIntervalSeconds: TimeInterval = 0.055
    private let speedQueryWatchdogTimeoutSeconds: TimeInterval = 0.180

    // 0x23:0x71 开屏与保活状态
    private var pendingWakeMode: NinebotTFTProjectionMode?
    private var activeProjectionMode: NinebotTFTProjectionMode?
    private var projectionRetryWorkItem: DispatchWorkItem?
    private var projectionAttempt: Int = 0
    private let maxProjectionAttempts: Int = 3
    private var keepaliveReplyCount: Int = 0
    private var dashboardExitedThisSession: Bool = false

    // 新鲜车速、单次里程与胎压时间戳（原始 18Hz 车速不直接触发 @Published，防止设置页 Form 每秒 18 次重建与外观闪烁）
    private var rawLiveVehicleSpeedKmh: Double?
    private var lastSpeedUptime: TimeInterval = 0
    private var lastPublishedSpeedUptime: TimeInterval = 0
    private var lastTripDistanceUptime: TimeInterval = 0
    private var lastTirePressureUptime: TimeInterval = 0
    private var lastFactoryNosUptime: TimeInterval = 0
    private var lastDashExitLogUptime: TimeInterval = 0

    private nonisolated static let nusServiceCBUUID = CBUUID(string: NinebotVehicleBLEConstants.nusServiceUUID)
    private nonisolated static let nusWriteCBUUID = CBUUID(string: NinebotVehicleBLEConstants.nusWriteCharUUID)
    private nonisolated static let nusNotifyCBUUID = CBUUID(string: NinebotVehicleBLEConstants.nusNotifyCharUUID)

    override init() {
        super.init()
        let saved = KeychainStore.loadNinebotCredentials()
        self.credentials = saved
        self.connectionState = (saved?.isConfigured == true) ? .idle : .unconfigured
        self.central = CBCentralManager(delegate: self, queue: .main)
    }

    /// 3 秒内新鲜的原车霍尔实时车速（原始未校准 km/h，蓝牙断开或超时自动返回 nil，无缝回退 GPS+IMU）
    var freshVehicleSpeedKmh: Double? {
        guard connectionState.isAuthenticated, let speed = rawLiveVehicleSpeedKmh else { return nil }
        let age = ProcessInfo.processInfo.systemUptime - lastSpeedUptime
        return age <= 3.0 ? speed : nil
    }

    /// 原车霍尔车速新鲜度（秒），供霍尔/GPS 自动校准器校验同步窗口
    var freshVehicleSpeedAgeSeconds: TimeInterval? {
        guard connectionState.isAuthenticated, rawLiveVehicleSpeedKmh != nil, lastSpeedUptime > 0 else { return nil }
        let age = max(0, ProcessInfo.processInfo.systemUptime - lastSpeedUptime)
        return age <= 3.0 ? age : nil
    }

    /// 15 秒内新鲜的原车单次里程（DIS 0x01:0xB9，断开或超时自动回退 GPS 里程）
    var freshVehicleTripDistanceKm: Double? {
        guard connectionState.isAuthenticated, let trip = liveVehicleTripDistanceKm else { return nil }
        let age = ProcessInfo.processInfo.systemUptime - lastTripDistanceUptime
        return age <= 15.0 ? trip : nil
    }

    /// 75 秒内新鲜的原厂胎压/胎温读数（关闭开关、无传感器或超时自动返回 nil，零占位隐藏）
    var freshTirePressure: TirePressureReading? {
        guard tirePressureEnabled, connectionState.isAuthenticated,
              let tp = liveTirePressure, tp.hasSamples else { return nil }
        let age = ProcessInfo.processInfo.systemUptime - lastTirePressureUptime
        return age <= 75.0 ? tp : nil
    }

    /// 6 秒内新鲜的原厂氮气寄存器读数（DIS 0x01:0x5E）
    var freshFactoryNos: (reading: FactoryNosReading, updatedUptime: TimeInterval)? {
        guard nitroPollingEnabled, connectionState.isAuthenticated,
              let nos = liveFactoryNos, lastFactoryNosUptime > 0 else { return nil }
        let age = ProcessInfo.processInfo.systemUptime - lastFactoryNosUptime
        return age <= 6.0 ? (nos, lastFactoryNosUptime) : nil
    }

    // MARK: - Credentials & Binding

    func saveCredentials(sn: String, keyHex: String, preferredPeripheralID: String? = nil, preferredDeviceName: String? = nil) throws {
        let validSN = try NinebotBLECredentialParser.validateSN(sn)
        let validHex = try NinebotBLECredentialParser.normalizeHexKey(keyHex)
        let mergedPeripheralID = preferredPeripheralID ?? credentials?.preferredPeripheralID
        let mergedDeviceName = preferredDeviceName ?? credentials?.preferredDeviceName
        let next = NinebotBLECredentials(
            sn: validSN,
            bleKeyHex: validHex,
            preferredPeripheralID: mergedPeripheralID,
            preferredDeviceName: mergedDeviceName
        )
        try KeychainStore.saveNinebotCredentials(next)
        credentials = next
        consecutiveAuthTimeouts = 0
        authTimeoutHalted = false
        connectionState = .idle
        onLog?("已加密保存九号离线蓝牙凭证：SN=\(validSN) · 密钥=\(next.maskedBLEKey)")
    }

    func bindDiscoveredVehicle(_ device: DiscoveredVehicle) {
        if var existing = credentials {
            existing.preferredPeripheralID = device.id.uuidString
            existing.preferredDeviceName = device.name
            if existing.sn.isEmpty {
                existing.sn = device.name.uppercased()
            }
            try? KeychainStore.saveNinebotCredentials(existing)
            credentials = existing
            onLog?("已绑定九号车辆蓝牙：\(device.name)")
        }
    }

    func clearCredentials() {
        disconnect()
        KeychainStore.clearNinebotCredentials()
        credentials = nil
        connectionState = .unconfigured
        projectionState = .idle
        liveVehicleSpeedKmh = nil
        onLog?("已清除本地保存的九号离线蓝牙凭证")
    }

    // MARK: - Scanning & Connecting

    func startScanForBinding() {
        isManualScanOnly = true
        discoveredVehicles.removeAll()
        guard central.state == .poweredOn else {
            onLog?("蓝牙尚未开启，无法扫描九号车辆")
            return
        }
        isScanning = true
        central.scanForPeripherals(withServices: [Self.nusServiceCBUUID], options: [
            CBCentralManagerScanOptionAllowDuplicatesKey: false
        ])
        onLog?("开始扫描附近支持 NUS 服务的九号车辆…")
        DispatchQueue.main.asyncAfter(deadline: .now() + 10.0) { [weak self] in
            guard let self, self.isManualScanOnly, self.isScanning else { return }
            self.stopScan()
        }
    }

    func stopScan() {
        isManualScanOnly = false
        isScanning = false
        if central.state == .poweredOn {
            central.stopScan()
        }
    }

    func connectIfConfigured() {
        explicitPairingNewKeyData = nil
        explicitPairingNewKeyHex = nil
        explicitPairingSN = nil
        isWaitingForPButton = false
        guard let creds = credentials, creds.isConfigured else {
            connectionState = .unconfigured
            return
        }
        shouldStayConnected = true
        isManualScanOnly = false
        reconnectAttempt = 0
        consecutiveAuthTimeouts = 0
        authTimeoutHalted = false
        reconnectWorkItem?.cancel()
        attemptConnect(credentials: creds)
    }

    /// 回到前台时的温和连接检查：不打断已建链或正在挂起连接的会话，仅在断开且未熔断时立刻唤醒重连
    func ensureConnectedOnForeground() {
        guard let creds = credentials, creds.isConfigured,
              shouldStayConnected,
              !authTimeoutHalted,
              activePeripheral == nil,
              !isScanning else { return }
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        reconnectAttempt = 0
        attemptConnect(credentials: creds)
    }

    /// 显式按 P 键配对（`0x5B -> 0x5C SET_PWD -> 0x5D AUTH`）：仅由用户二次弹窗确认后调用
    func startExplicitPButtonPairing(sn: String, newKeyHex: String) throws {
        let validSN = try NinebotBLECredentialParser.validateSN(sn)
        let validHex = try NinebotBLECredentialParser.normalizeHexKey(newKeyHex)
        guard let keyData = Data(ninebotHexString: validHex), keyData.count == 16 else {
            throw NinebotBLECredentialError.invalidHexKey
        }
        // 先保留已有扫描绑定的 peripheralID 与广播名，暂不覆盖 Keychain（等车端确认后再落盘）
        let tempCreds = NinebotBLECredentials(
            sn: validSN,
            bleKeyHex: validHex,
            preferredPeripheralID: credentials?.preferredPeripheralID,
            preferredDeviceName: credentials?.preferredDeviceName ?? validSN
        )
        explicitPairingNewKeyData = keyData
        explicitPairingNewKeyHex = validHex
        explicitPairingSN = validSN
        isWaitingForPButton = false
        pairingNotice = "正在连接车辆并发起 0x5C 配对，请稍候…"
        shouldStayConnected = true
        isManualScanOnly = false
        reconnectAttempt = 0
        reconnectWorkItem?.cancel()
        onLog?("用户已确认发起显式 0x5C 按 P 键配对：SN=\(validSN)")

        if let p = activePeripheral, p.state == .connected, writeChar != nil, notifyChar != nil {
            beginV2Handshake(peripheral: p)
        } else {
            if let p = activePeripheral {
                central.cancelPeripheralConnection(p)
                cleanupActiveLink()
            }
            attemptConnect(credentials: tempCreds)
        }
    }

    func disconnect() {
        shouldStayConnected = false
        pendingWakeMode = nil
        reconnectWorkItem?.cancel()
        handshakeTimeoutWorkItem?.cancel()
        projectionRetryWorkItem?.cancel()
        stopPollTimer()
        stopScan()
        if let p = activePeripheral {
            central.cancelPeripheralConnection(p)
        }
        cleanupActiveLink()
        connectionState = (credentials?.isConfigured == true) ? .idle : .unconfigured
        projectionState = .idle
    }

    // MARK: - Whitelisted TFT Projection (`0x23:0x71`)

    /// 请求免九号出行开屏：若已认证立刻发送 `0x23:0x71`，若未连接则自动建链并在认证通过瞬间自动补发
    func requestProjectionStart(mode: NinebotTFTProjectionMode, allowAfterDashboardExit: Bool = true) {
        guard let creds = credentials, creds.isConfigured else {
            projectionState = .fallback(message: "未配置离线蓝牙凭证，将保持纯 UDP 推流")
            return
        }
        if allowAfterDashboardExit {
            dashboardExitedThisSession = false
        }
        guard !dashboardExitedThisSession else {
            onLog?("本轮车机端已手动退屏，不再重复发送 0x23:0x71 开屏")
            return
        }
        pendingWakeMode = mode
        activeProjectionMode = mode
        projectionAttempt = 0
        keepaliveReplyCount = 0

        if handshakePhase == .ready {
            sendProjectionStartAttempt(mode: mode)
        } else {
            onLog?("请求免九号出行开屏（\(mode.shortName)）：正在连接并认证车辆蓝牙…")
            shouldStayConnected = true
            if activePeripheral == nil {
                attemptConnect(credentials: creds)
            }
        }
    }

    /// 停止投屏时发送优雅退屏指令 `0x23:0x71 idx=0x00 data=[0x00]`
    func requestProjectionStop() {
        pendingWakeMode = nil
        projectionRetryWorkItem?.cancel()
        guard handshakePhase == .ready, let session else {
            projectionState = .idle
            return
        }
        do {
            let (wire, _) = try session.makeTFTProjectionFrame(command: .stop)
            writeFrame(wire)
            projectionState = .stopping
            onLog?("TX TFT 0x23:0x71 优雅退屏 (idx=0x00 data=00)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                if self?.projectionState == .stopping {
                    self?.projectionState = .idle
                }
            }
        } catch {
            onLog?("发送优雅退屏失败：\(error.localizedDescription)")
            projectionState = .idle
        }
    }

    // MARK: - Internal Connection & Handshake

    private func attemptConnect(credentials creds: NinebotBLECredentials) {
        guard central.state == .poweredOn else {
            connectionState = .error("请先在系统设置开启蓝牙")
            return
        }
        if activePeripheral != nil { return }

        // 1. 优先用已绑定的 peripheral UUID 秒连
        if let idStr = creds.preferredPeripheralID,
           let uuid = UUID(uuidString: idStr),
           let known = central.retrievePeripherals(withIdentifiers: [uuid]).first {
            connectPeripheral(known, displayName: creds.effectiveBLEName)
            return
        }

        // 2. 否则扫描 NUS 服务并按 SN / 蓝牙名自动匹配
        connectionState = .scanning
        isScanning = true
        central.scanForPeripherals(withServices: [Self.nusServiceCBUUID], options: [
            CBCentralManagerScanOptionAllowDuplicatesKey: false
        ])
        onLog?("正在扫描九号车辆蓝牙（目标 SN/名称：\(creds.effectiveBLEName)）…")
    }

    private func connectPeripheral(_ peripheral: CBPeripheral, displayName: String) {
        stopScan()
        activePeripheral = peripheral
        peripheral.delegate = self
        peripheralsByID[peripheral.identifier] = peripheral
        connectionState = .connecting(displayName)
        central.connect(peripheral, options: nil)
        onLog?("正在连接九号蓝牙：\(displayName)")
    }

    private func beginV2Handshake(peripheral: CBPeripheral) {
        let isExplicitPairing = (explicitPairingNewKeyData != nil)
        let effectiveSN: String
        let effectiveKeyData: Data
        let fallbackName: String
        if isExplicitPairing, let pairKey = explicitPairingNewKeyData, let pairSN = explicitPairingSN {
            effectiveSN = pairSN
            effectiveKeyData = pairKey
            fallbackName = credentials?.effectiveBLEName ?? pairSN
        } else if let creds = credentials, let keyData = creds.bleKeyData {
            effectiveSN = creds.sn
            effectiveKeyData = keyData
            fallbackName = creds.effectiveBLEName
        } else {
            connectionState = .unconfigured
            return
        }

        let bleName: String
        if let rawName = peripheral.name?.trimmingCharacters(in: .whitespacesAndNewlines), !rawName.isEmpty {
            bleName = rawName
        } else {
            bleName = fallbackName
        }

        do {
            let newSession = try NinebotV2ReadOnlySession(bleName: bleName, sn: effectiveSN, bleKey: effectiveKeyData)
            session = newSession
            accumulator.reset()
            handshakePhase = .waitingPreComm
            connectionState = .authenticating(bleName)
            let preCommWire = try newSession.makePreCommChallenge()
            writeFrame(preCommWire)
            onLog?("已发送 V2 0x5B 预通信握手帧（BLE名=\(bleName)\(isExplicitPairing ? " · 显式配对模式" : "")）")
            scheduleHandshakeTimeout(seconds: 4.5)
        } catch {
            connectionState = .error("握手初始化失败：\(error.localizedDescription)")
            onLog?("V2 握手初始化失败：\(error.localizedDescription)")
        }
    }

    private func scheduleHandshakeTimeout(seconds: TimeInterval = 3.5) {
        handshakeTimeoutWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self,
                  self.handshakePhase == .waitingPreComm
                    || self.handshakePhase == .waitingSetPassword
                    || self.handshakePhase == .waitingAuth else { return }
            let wasPairing = (self.handshakePhase == .waitingSetPassword)
            let wasWaitingAuth = (self.handshakePhase == .waitingAuth)
            self.isWaitingForPButton = false
            self.explicitPairingNewKeyData = nil
            if wasPairing {
                self.pairingNotice = "等待按车把 P 键超时，请重试配对"
                self.onLog?("0x5C 按 P 键配对等待超时")
            } else if wasWaitingAuth {
                self.consecutiveAuthTimeouts += 1
                if self.consecutiveAuthTimeouts >= self.maxConsecutiveAuthTimeouts {
                    self.shouldStayConnected = false
                    self.authTimeoutHalted = true
                    self.connectionState = .error("车端连续无应答，密钥可能已失效，已暂停自动重连")
                    self.onLog?("⚠️ 0x5D 认证连续 \(self.consecutiveAuthTimeouts) 次无应答，疑似密钥不匹配或已被官方 App 重配，已暂停自动重连")
                } else {
                    self.onLog?("V2 0x5D 认证超时（\(self.consecutiveAuthTimeouts)/\(self.maxConsecutiveAuthTimeouts)），准备断开重连")
                }
            } else {
                self.onLog?("V2 蓝牙握手超时，准备断开重连")
            }
            if let p = self.activePeripheral {
                self.central.cancelPeripheralConnection(p)
            }
        }
        handshakeTimeoutWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    private func handleIncomingFrame(_ frame: Data) {
        guard let session else { return }

        switch handshakePhase {
        case .waitingPreComm:
            if let newKeyData = explicitPairingNewKeyData {
                do {
                    let (setWire, discoveredSN) = try session.handlePreCommResponseForExplicitPairing(frame, newPassword16: newKeyData)
                    explicitPairingSN = discoveredSN
                    handshakePhase = .waitingSetPassword
                    writeFrame(setWire)
                    pairingNotice = "已下发新密钥（0x5C），等待车机进入配对状态…"
                    onLog?("收到 0x5B 应答（SN=\(discoveredSN)），已发送 0x5C SET_PWD，等待车机就绪…")
                    scheduleHandshakeTimeout(seconds: 60.0)
                } catch {
                    handshakeTimeoutWorkItem?.cancel()
                    explicitPairingNewKeyData = nil
                    isWaitingForPButton = false
                    pairingNotice = "0x5B 预通信失败：\(error.localizedDescription)"
                    connectionState = .error(error.localizedDescription)
                    onLog?("配对 0x5B 预通信失败：\(error.localizedDescription)")
                    if let p = activePeripheral { central.cancelPeripheralConnection(p) }
                }
                return
            }

            do {
                let authWire = try session.handlePreCommResponse(frame)
                handshakePhase = .waitingAuth
                writeFrame(authWire)
                onLog?("收到 0x5B 应答，已发送 0x5D 认证帧（\(session.lastAuthDiagnosticSummary ?? "")）")
                scheduleHandshakeTimeout(seconds: 4.0)
            } catch {
                handshakeTimeoutWorkItem?.cancel()
                connectionState = .error(error.localizedDescription)
                onLog?("0x5B 预通信失败：\(error.localizedDescription)")
                if let p = activePeripheral {
                    central.cancelPeripheralConnection(p)
                }
            }

        case .waitingSetPassword:
            guard let newKeyData = explicitPairingNewKeyData,
                  let newKeyHex = explicitPairingNewKeyHex else {
                handshakePhase = .none
                return
            }
            do {
                let step = try session.handleSetPasswordResponse(frame, newPassword16: newKeyData)
                switch step {
                case .waitingButtonPress:
                    isWaitingForPButton = true
                    pairingNotice = "车机已就绪！请现在短按车把上的 P 键确认配对"
                    onLog?("收到 0x5C idx=0，车机已进入配对状态，请短按车上 P 键！")
                case .confirmed(let authWire):
                    isWaitingForPButton = false
                    let finalSN = explicitPairingSN ?? credentials?.sn ?? "NINEBOT"
                    let saved = NinebotBLECredentials(
                        sn: finalSN,
                        bleKeyHex: newKeyHex,
                        preferredPeripheralID: activePeripheral?.identifier.uuidString ?? credentials?.preferredPeripheralID,
                        preferredDeviceName: activePeripheral?.name ?? credentials?.preferredDeviceName ?? finalSN
                    )
                    try? KeychainStore.saveNinebotCredentials(saved)
                    credentials = saved
                    explicitPairingNewKeyData = nil
                    explicitPairingNewKeyHex = nil
                    handshakePhase = .waitingAuth
                    writeFrame(authWire)
                    pairingNotice = "车端已确认配对，正在完成 0x5D 认证…"
                    onLog?("✅ 车端确认 0x5C 配对成功！新凭证已加密保存，正在发送 0x5D 认证…")
                    scheduleHandshakeTimeout(seconds: 5.0)
                }
            } catch {
                handshakeTimeoutWorkItem?.cancel()
                explicitPairingNewKeyData = nil
                isWaitingForPButton = false
                pairingNotice = "0x5C 配对失败：\(error.localizedDescription)"
                connectionState = .error(error.localizedDescription)
                onLog?("0x5C 配对失败：\(error.localizedDescription)")
                if let p = activePeripheral { central.cancelPeripheralConnection(p) }
            }

        case .waitingAuth:
            do {
                let info = try session.handleAuthResponse(frame)
                handshakeTimeoutWorkItem?.cancel()
                handshakePhase = .ready
                reconnectAttempt = 0
                consecutiveAuthTimeouts = 0
                authTimeoutHalted = false
                isWaitingForPButton = false
                connectionState = .authenticated(sn: info.sn)
                if pairingNotice != nil {
                    pairingNotice = "✅ 认证成功（SN=\(info.sn)），已可免九号出行直接开屏"
                }
                onLog?("✅ 九号蓝牙 V2 认证通过！SN=\(info.sn)（\(info.diagnosticSummary)）")
                startPollTimer()
                if let mode = pendingWakeMode, !dashboardExitedThisSession {
                    sendProjectionStartAttempt(mode: mode)
                }
            } catch {
                handshakeTimeoutWorkItem?.cancel()
                connectionState = .error(error.localizedDescription)
                pairingNotice = "❌ 认证被拒：\(error.localizedDescription)"
                onLog?("0x5D 认证失败：\(error.localizedDescription)")
                shouldStayConnected = false // 密钥错误时不无限循环重试，避免打扰车机
                if let p = activePeripheral {
                    central.cancelPeripheralConnection(p)
                }
            }

        case .ready:
            do {
                let resp = try session.parseEncryptedResponse(frame)
                // 优先拦截 TFT 0x23:0x71 帧（开屏 ACK / 探活询问 / 车机主动退屏）
                if resp.sourceBoard == NinebotVehicleBLEConstants.tftBoard && resp.command == 0x71 {
                    handleTFTResponse(resp)
                    return
                }
                // 只读车速应答：DIS 0x01:0x26（单在途闭环：底层 18Hz 零延迟直推投屏；UI 仅在变化且 ≤4Hz 时刷新，消除表单高频重绘）
                if resp.sourceBoard == NinebotVehicleBLEConstants.disBoard
                    && resp.command == 0x04
                    && resp.register == NinebotVehicleBLEConstants.speedRegister,
                   let kmh = NinebotRegisterResponse.decodeSpeedKmh(from: resp.payload) {
                    let now = ProcessInfo.processInfo.systemUptime
                    rawLiveVehicleSpeedKmh = kmh
                    lastSpeedUptime = now
                    isSpeedQueryInFlight = false
                    let shouldPublishUI: Bool
                    if let prev = liveVehicleSpeedKmh {
                        shouldPublishUI = abs(prev - kmh) >= 0.05 && (now - lastPublishedSpeedUptime) >= 0.25
                    } else {
                        shouldPublishUI = true
                    }
                    if shouldPublishUI {
                        liveVehicleSpeedKmh = kmh
                        lastPublishedSpeedUptime = now
                    }
                    onSpeedUpdate?(kmh, now)
                    scheduleNextSpeedQuery(now: now)
                }
                // 只读单次里程应答：DIS 0x01:0xB9（u16 LE * 0.01 km）
                if resp.sourceBoard == NinebotVehicleBLEConstants.disBoard
                    && resp.command == 0x04
                    && resp.register == NinebotVehicleBLEConstants.tripDistanceRegister,
                   let tripKm = NinebotRegisterResponse.decodeTripDistanceKm(from: resp.payload) {
                    if liveVehicleTripDistanceKm != tripKm {
                        liveVehicleTripDistanceKm = tripKm
                    }
                    lastTripDistanceUptime = ProcessInfo.processInfo.systemUptime
                }
                // 只读原厂胎压/胎温应答：BLE 0x04:0x8A（10 字节）
                if resp.sourceBoard == NinebotVehicleBLEConstants.bleBoard
                    && resp.command == 0x04
                    && resp.register == NinebotVehicleBLEConstants.tirePressureRegister,
                   let tp = TirePressureReading.decode(resp.payload), tp.hasSamples {
                    if liveTirePressure != tp {
                        liveTirePressure = tp
                    }
                    lastTirePressureUptime = ProcessInfo.processInfo.systemUptime
                }
                // 只读原厂氮气状态应答：DIS 0x01:0x5E（2 字节：low=nos_value 0..100, high=nos_open 0/1）
                if resp.sourceBoard == NinebotVehicleBLEConstants.disBoard
                    && resp.command == 0x04
                    && resp.register == NinebotVehicleBLEConstants.nosRegister,
                   let nos = NinebotRegisterResponse.decodeFactoryNos(from: resp.payload) {
                    let now = ProcessInfo.processInfo.systemUptime
                    if liveFactoryNos != nos {
                        liveFactoryNos = nos
                    }
                    lastFactoryNosUptime = now
                    if nos.isOpen || nos.percent > 0 {
                        consecutiveZeroNosReads = 0
                        if !loggedFactoryNosDetected {
                            loggedFactoryNosDetected = true
                            onLog?("检测到九号原厂氮气（0x01:0x5E）：余量 \(nos.percent)% / \(nos.isOpen ? "已就绪" : "关闭")")
                        }
                    } else {
                        consecutiveZeroNosReads = min(consecutiveZeroNosReads + 1, 100)
                    }
                }
            } catch {
                // 忽略单帧解析异常，保持会话
            }

        case .none:
            break
        }
    }

    private func sendProjectionStartAttempt(mode: NinebotTFTProjectionMode) {
        guard handshakePhase == .ready, let session else { return }
        projectionRetryWorkItem?.cancel()
        projectionAttempt += 1
        projectionState = .starting(mode: mode, attempt: projectionAttempt, maxAttempts: maxProjectionAttempts)
        do {
            let (wire, _) = try session.makeTFTProjectionFrame(command: .start(mode))
            writeFrame(wire)
            onLog?("TX TFT 0x23:0x71 \(NinebotTFTProjectionCommand.start(mode).logDescription)（第 \(projectionAttempt)/\(maxProjectionAttempts) 次）")
            let retryItem = DispatchWorkItem { [weak self] in
                guard let self else { return }
                guard case .starting(let currentMode, _, _) = self.projectionState else { return }
                if self.projectionAttempt < self.maxProjectionAttempts && !self.dashboardExitedThisSession {
                    self.sendProjectionStartAttempt(mode: currentMode)
                } else {
                    self.projectionState = .fallback(message: "开屏无应答，已保持纯 UDP 推流（可试切兼容 0x02 模式）")
                    self.onLog?("⚠️ TFT 0x23:0x71 开屏 \(self.maxProjectionAttempts) 次无应答，已回退纯 UDP")
                }
            }
            projectionRetryWorkItem = retryItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: retryItem)
        } catch {
            projectionState = .fallback(message: "开屏指令发送失败：\(error.localizedDescription)")
            onLog?("发送 TFT 开屏指令失败：\(error.localizedDescription)")
        }
    }

    private func handleTFTResponse(_ resp: NinebotRegisterResponse) {
        guard let session else { return }
        switch resp.register {
        case 0x00:
            projectionRetryWorkItem?.cancel()
            if case .stopping = projectionState {
                projectionState = .idle
                onLog?("✅ 收到 0x23:0x71 优雅退屏确认")
            } else {
                let mode = activeProjectionMode ?? .simpleNavi
                pendingWakeMode = nil
                projectionState = .active(mode: mode, keepaliveReplies: keepaliveReplyCount)
                onLog?("✅ 收到 0x23:0x71 开屏成功应答！仪表已切入投屏画面")
            }
        case 0x30:
            // 车机主动探活询问 -> 立刻回 [0x01] 保活，防止仪表退出投屏
            guard !dashboardExitedThisSession else { return }
            do {
                let (wire, _) = try session.makeTFTProjectionFrame(command: .keepaliveReply)
                writeFrame(wire)
                keepaliveReplyCount += 1
                let mode = activeProjectionMode ?? .simpleNavi
                projectionState = .active(mode: mode, keepaliveReplies: keepaliveReplyCount)
            } catch {}
        case 0xFF:
            // 车机端主动退出投屏 -> 立刻回空载荷 ACK，不再自动重发开屏，并联动停止 UDP 推流（2s 内重复重传静默回 ACK 不刷屏）
            let alreadyExited = dashboardExitedThisSession
            projectionRetryWorkItem?.cancel()
            dashboardExitedThisSession = true
            pendingWakeMode = nil
            projectionState = .dashboardExited
            if let (wire, _) = try? session.makeTFTProjectionFrame(command: .exitAck) {
                writeFrame(wire)
            }
            let now = ProcessInfo.processInfo.systemUptime
            if !alreadyExited || (now - lastDashExitLogUptime) >= 2.0 {
                lastDashExitLogUptime = now
                onLog?("收到仪表端主动退屏通知 (0x71/0xFF)，已回复确认 ACK")
            }
            if !alreadyExited {
                onDashboardRequestedStop?()
            }
        default:
            break
        }
    }

    /// 单在途闭环车速轮询 + 低频辅助查询（55ms 看门狗节拍，实跑 ~15–18Hz，且永不阻塞车速采样）
    private func startPollTimer() {
        stopPollTimer()
        let now = ProcessInfo.processInfo.systemUptime
        isSpeedQueryInFlight = false
        lastSpeedQuerySentUptime = 0
        lastTripQuerySentUptime = now - 4.0 // 建链 1 秒后首查里程
        lastTireQuerySentUptime = now - 9.2 // 建链 0.8 秒后首查胎压
        lastNosQuerySentUptime = 0
        consecutiveZeroNosReads = 0
        loggedFactoryNosDetected = false

        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 0.12, repeating: .milliseconds(55), leeway: .milliseconds(5))
        timer.setEventHandler { [weak self] in
            self?.pollWatchdogTick()
        }
        timer.resume()
        pollTimer = timer
    }

    private func stopPollTimer() {
        pollTimer?.cancel()
        pollTimer = nil
        nextSpeedQueryWorkItem?.cancel()
        nextSpeedQueryWorkItem = nil
        isSpeedQueryInFlight = false
    }

    private func scheduleNextSpeedQuery(now: TimeInterval) {
        guard handshakePhase == .ready else { return }
        nextSpeedQueryWorkItem?.cancel()
        let elapsed = now - lastSpeedQuerySentUptime
        let delay = max(0.0, minSpeedPollIntervalSeconds - elapsed)
        if delay <= 0.004 {
            sendSpeedQueryIfReady(now: now)
            return
        }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.sendSpeedQueryIfReady(now: ProcessInfo.processInfo.systemUptime)
        }
        nextSpeedQueryWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func pollWatchdogTick() {
        guard handshakePhase == .ready, let session else { return }
        // 正在等待开屏 ACK 时让道给开屏指令
        if case .starting = projectionState { return }
        let now = ProcessInfo.processInfo.systemUptime

        // 1. 若上一帧车速查询超过 180ms 未收到应答，解除在途锁并自动兜底续发
        if isSpeedQueryInFlight && (now - lastSpeedQuerySentUptime) >= speedQueryWatchdogTimeoutSeconds {
            isSpeedQueryInFlight = false
        }

        // 2. 辅助查询（原厂氮气 0.42s / 胎压 10s / 单次里程 5s）仅在发完车速后错峰附带，绝不跳过车速拍
        sendSpeedQueryIfReady(now: now)

        // 原厂氮气（DIS 0x01:0x5E）：支持车型 0.42s（~2.4Hz）轮询，无氮气车型连续 6 次读到 0x0000 自动降频至 5.0s
        let nosInterval: TimeInterval = (!loggedFactoryNosDetected && consecutiveZeroNosReads >= 6) ? 5.0 : 0.42
        if nitroPollingEnabled && (lastNosQuerySentUptime == 0 || (now - lastNosQuerySentUptime) >= nosInterval) {
            lastNosQuerySentUptime = now
            if let (wire, _) = try? session.makeReadRegisterFrame(
                board: NinebotVehicleBLEConstants.disBoard,
                register: NinebotVehicleBLEConstants.nosRegister,
                readLength: 2
            ) {
                writeFrame(wire)
            }
        } else if tirePressureEnabled && (now - lastTireQuerySentUptime) >= 10.0 {
            lastTireQuerySentUptime = now
            if let (wire, _) = try? session.makeReadRegisterFrame(
                board: NinebotVehicleBLEConstants.bleBoard,
                register: NinebotVehicleBLEConstants.tirePressureRegister,
                readLength: UInt8(TirePressureReading.payloadLength)
            ) {
                writeFrame(wire)
            }
        } else if (now - lastTripQuerySentUptime) >= 5.0 {
            lastTripQuerySentUptime = now
            if let (wire, _) = try? session.makeReadRegisterFrame(
                board: NinebotVehicleBLEConstants.disBoard,
                register: NinebotVehicleBLEConstants.tripDistanceRegister,
                readLength: 2
            ) {
                writeFrame(wire)
            }
        }
    }

    private func sendSpeedQueryIfReady(now: TimeInterval) {
        guard handshakePhase == .ready, let session else { return }
        if case .starting = projectionState { return }
        guard !isSpeedQueryInFlight else { return }
        guard (now - lastSpeedQuerySentUptime) >= minSpeedPollIntervalSeconds - 0.004 else { return }
        if let (wire, _) = try? session.makeReadRegisterFrame(
            board: NinebotVehicleBLEConstants.disBoard,
            register: NinebotVehicleBLEConstants.speedRegister,
            readLength: 2
        ) {
            isSpeedQueryInFlight = true
            lastSpeedQuerySentUptime = now
            writeFrame(wire)
        }
    }

    private func writeFrame(_ data: Data) {
        guard let peripheral = activePeripheral, let char = writeChar else { return }
        let writeType: CBCharacteristicWriteType = char.properties.contains(.writeWithoutResponse)
            ? .withoutResponse
            : .withResponse
        let maxLen = max(20, peripheral.maximumWriteValueLength(for: writeType))
        if data.count <= maxLen {
            if writeType == .withoutResponse {
                enqueueWriteChunk(data)
            } else {
                peripheral.writeValue(data, for: char, type: writeType)
            }
        } else {
            var offset = 0
            while offset < data.count {
                let end = min(offset + maxLen, data.count)
                let chunk = data.subdata(in: offset..<end)
                if writeType == .withoutResponse {
                    enqueueWriteChunk(chunk)
                } else {
                    peripheral.writeValue(chunk, for: char, type: writeType)
                }
                offset = end
            }
        }
        if writeType == .withoutResponse {
            pumpWriteQueue()
        }
    }

    private func enqueueWriteChunk(_ chunk: Data) {
        if pendingWriteChunks.count >= 24 {
            pendingWriteChunks.removeFirst(pendingWriteChunks.count - 23)
        }
        pendingWriteChunks.append(chunk)
    }

    private func pumpWriteQueue() {
        guard let peripheral = activePeripheral, let char = writeChar else {
            pendingWriteChunks.removeAll()
            return
        }
        while !pendingWriteChunks.isEmpty && peripheral.canSendWriteWithoutResponse {
            let chunk = pendingWriteChunks.removeFirst()
            peripheral.writeValue(chunk, for: char, type: .withoutResponse)
        }
    }

    private func cleanupActiveLink() {
        activePeripheral = nil
        writeChar = nil
        notifyChar = nil
        pendingWriteChunks.removeAll()
        session = nil
        handshakePhase = .none
        accumulator.reset()
        rawLiveVehicleSpeedKmh = nil
        liveVehicleSpeedKmh = nil
        liveVehicleTripDistanceKm = nil
        liveTirePressure = nil
        liveFactoryNos = nil
        lastSpeedUptime = 0
        lastPublishedSpeedUptime = 0
        lastTripDistanceUptime = 0
        lastTirePressureUptime = 0
        lastFactoryNosUptime = 0
        lastSpeedQuerySentUptime = 0
        lastTripQuerySentUptime = 0
        lastTireQuerySentUptime = 0
        lastNosQuerySentUptime = 0
        consecutiveZeroNosReads = 0
        loggedFactoryNosDetected = false
        stopPollTimer()
    }

    deinit {
        reconnectWorkItem?.cancel()
        handshakeTimeoutWorkItem?.cancel()
        projectionRetryWorkItem?.cancel()
        nextSpeedQueryWorkItem?.cancel()
        pollTimer?.cancel()
    }

    private func scheduleReconnect() {
        guard shouldStayConnected, let creds = credentials, creds.isConfigured else { return }
        reconnectWorkItem?.cancel()
        let delay = min(15.0, pow(2.0, Double(min(reconnectAttempt, 4))))
        reconnectAttempt += 1
        let item = DispatchWorkItem { [weak self] in
            self?.attemptConnect(credentials: creds)
        }
        reconnectWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }
}

// MARK: - CBCentralManagerDelegate & CBPeripheralDelegate

extension NinebotVehicleBLEManager: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor in
            if central.state == .poweredOn, self.shouldStayConnected, let creds = self.credentials, creds.isConfigured {
                self.attemptConnect(credentials: creds)
            } else if central.state != .poweredOn {
                self.cleanupActiveLink()
            }
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let advName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? ""
        let services = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        let hasNUS = services.contains(Self.nusServiceCBUUID)
        Task { @MainActor in
            let displayName = advName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "未命名设备(\(peripheral.identifier.uuidString.prefix(4)))"
                : advName
            self.peripheralsByID[peripheral.identifier] = peripheral
            let item = DiscoveredVehicle(id: peripheral.identifier, name: displayName, rssi: RSSI.intValue, hasNUSService: hasNUS)
            if let idx = self.discoveredVehicles.firstIndex(where: { $0.id == item.id }) {
                self.discoveredVehicles[idx] = item
            } else {
                self.discoveredVehicles.append(item)
                self.discoveredVehicles.sort { $0.rssi > $1.rssi }
            }

            if !self.isManualScanOnly,
               self.shouldStayConnected,
               self.activePeripheral == nil,
               let creds = self.credentials,
               creds.isConfigured {
                let target = creds.effectiveBLEName.uppercased()
                let candidate = displayName.uppercased()
                let snTarget = creds.sn.uppercased()
                if candidate == target || candidate.contains(snTarget) || snTarget.contains(candidate) {
                    var updated = creds
                    updated.preferredPeripheralID = peripheral.identifier.uuidString
                    updated.preferredDeviceName = displayName
                    try? KeychainStore.saveNinebotCredentials(updated)
                    self.credentials = updated
                    self.connectPeripheral(peripheral, displayName: displayName)
                }
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            guard peripheral === self.activePeripheral else { return }
            self.onLog?("九号蓝牙物理建链成功，正在发现 NUS 服务…")
            peripheral.discoverServices([Self.nusServiceCBUUID])
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            guard peripheral === self.activePeripheral else { return }
            self.onLog?("九号蓝牙连接失败：\(error?.localizedDescription ?? "未知错误")")
            self.cleanupActiveLink()
            self.connectionState = .idle
            self.scheduleReconnect()
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            guard peripheral === self.activePeripheral else { return }
            self.onLog?("九号蓝牙已断开\(error.map { "（\($0.localizedDescription)）" } ?? "")")
            self.cleanupActiveLink()
            if case .error = self.connectionState {
                // 保留明确认证错误提示
            } else {
                self.connectionState = (self.credentials?.isConfigured == true) ? .idle : .unconfigured
            }
            if self.projectionState != .dashboardExited {
                self.projectionState = .idle
            }
            self.scheduleReconnect()
        }
    }
}

extension NinebotVehicleBLEManager: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            guard peripheral === self.activePeripheral else { return }
            guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == Self.nusServiceCBUUID }) else {
                self.onLog?("未发现九号 NUS 服务，已断开")
                self.central.cancelPeripheralConnection(peripheral)
                return
            }
            peripheral.discoverCharacteristics([Self.nusWriteCBUUID, Self.nusNotifyCBUUID], for: service)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            guard peripheral === self.activePeripheral else { return }
            guard error == nil, let chars = service.characteristics else { return }
            for c in chars {
                if c.uuid == Self.nusWriteCBUUID { self.writeChar = c }
                if c.uuid == Self.nusNotifyCBUUID { self.notifyChar = c }
            }
            if let notify = self.notifyChar, self.writeChar != nil {
                peripheral.setNotifyValue(true, for: notify)
            } else {
                self.onLog?("九号 NUS 读写特征不完整，已断开")
                self.central.cancelPeripheralConnection(peripheral)
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard peripheral === self.activePeripheral else { return }
            guard error == nil, characteristic.uuid == Self.nusNotifyCBUUID, characteristic.isNotifying else { return }
            self.beginV2Handshake(peripheral: peripheral)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let data = characteristic.value, !data.isEmpty else { return }
        // CBCentralManager 绑定在 .main 队列，同步进入 MainActor 确保多包 BLE 分片严格 FIFO 顺序
        MainActor.assumeIsolated {
            guard peripheral === self.activePeripheral else { return }
            let frames = self.accumulator.feed(data)
            for f in frames {
                self.handleIncomingFrame(f)
            }
        }
    }

    nonisolated func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            guard peripheral === self.activePeripheral else { return }
            self.pumpWriteQueue()
        }
    }
}

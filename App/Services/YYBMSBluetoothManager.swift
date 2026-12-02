import CoreBluetooth
import Foundation
import NavHUDCore
import UIKit

/// 彦阳保护板（YYBMS）CoreBluetooth 只读接入管理器（复用 CarWithin 的通道回退与生命周期设计）：
/// - 主队列独占状态机，严格单请求在途，写入边界再次过 `YYBMSProtocol.permitsOutbound` 白名单
/// - 支持指定设备 UUID 持久化绑定、候选通道回退（FFE0/FFE2/FFE1 -> FFE0/FFE1/FFE1 -> FEE9 两类模块）
/// - 支持 2s~30s 指数退避自动重连、30s 首次握手/12s 断流切通道、5s 过期数据保护
@MainActor
final class YYBMSBluetoothManager: NSObject, ObservableObject {
    @Published private(set) var phase: YYBMSConnectionPhase = .idle
    @Published private(set) var statusText: String = "未连接彦阳保护板"
    @Published private(set) var isScanning: Bool = false
    @Published private(set) var discoveredDevices: [DiscoveredYYBMSDevice] = []
    @Published private(set) var latestSample: YYBMSSample?
    @Published private(set) var boundDeviceID: UUID?
    @Published private(set) var boundDeviceName: String = "未绑定"

    var onReading: ((YYBMSReading) -> Void)?
    var onLog: ((String) -> Void)?

    private struct CandidateLink {
        let writer: CBCharacteristic
        let reader: CBCharacteristic
    }

    private let defaults: UserDefaults
    private let idKey = "yybms.boundPeripheralID"
    private let nameKey = "yybms.boundPeripheralName"

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var peripheralsByID: [UUID: CBPeripheral] = [:]
    private var foundMap: [UUID: DiscoveredYYBMSDevice] = [:]

    private var links: [CandidateLink] = []
    private var linkIndex: Int = -1
    private var remainingServices: Int = 0
    private var writer: CBCharacteristic?
    private var reader: CBCharacteristic?

    private var parser = YYBMSProtocol()
    private var pollTimer: Timer?
    private var reconnectWork: DispatchWorkItem?
    private var scanTimeoutWork: DispatchWorkItem?

    private var isEnabled = false
    private var autoReconnect = true
    private var scanRequested = false
    private var writePending = false
    private var sendQueue: [Data] = []
    private var queuedAt: TimeInterval = 0
    private var connectedAt: TimeInterval?
    private var channelAt: TimeInterval?
    private var lastValidAt: TimeInterval?
    private var retryDelay: TimeInterval = 1.5
    private var consecutiveDirectTimeouts: Int = 0
    private var disconnecting = Set<UUID>()
    private var lastScanListRefreshUptime: TimeInterval = 0

    func setCurrentPolarity(_ polarity: YYBMSCurrentPolarity) {
        parser.currentPolarity = polarity
    }

    // 诊断抓包与计数器（非 @Published，避免高频触发 SwiftUI 整页重绘）
    private(set) var packetsReceivedCount: Int = 0
    private(set) var recentRawHexFrames: [String] = []
    private(set) var activeChannelDescription: String?
    private(set) var activeProtocolName: String?

    var crcErrorCount: Int { parser.crcMismatchCount }

    var lastValidAgeSeconds: Double? {
        guard let lastValidAt else { return nil }
        return max(0, ProcessInfo.processInfo.systemUptime - lastValidAt)
    }

    var freshReading: YYBMSReading? {
        guard let sample = latestSample, sample.isFresh(at: ProcessInfo.processInfo.systemUptime) else {
            return nil
        }
        return sample.reading
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init()
        if let raw = defaults.string(forKey: idKey), let id = UUID(uuidString: raw) {
            boundDeviceID = id
            boundDeviceName = defaults.string(forKey: nameKey) ?? "彦阳保护板"
        }
    }

    deinit {
        pollTimer?.invalidate()
        reconnectWork?.cancel()
        scanTimeoutWork?.cancel()
    }

    // MARK: - Public Controls

    func start() {
        guard !isEnabled else { return }
        isEnabled = true
        autoReconnect = true
        if central == nil {
            central = CBCentralManager(delegate: self, queue: .main)
        } else if central?.state == .poweredOn {
            connectBoundOrScan()
        } else {
            updateStatus("等待蓝牙开启…", phase: .bluetoothUnavailable)
        }
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    func stop() {
        isEnabled = false
        scanRequested = false
        isScanning = false
        pollTimer?.invalidate()
        pollTimer = nil
        reconnectWork?.cancel()
        reconnectWork = nil
        scanTimeoutWork?.cancel()
        scanTimeoutWork = nil
        central?.stopScan()
        clearConnection()
        updateStatus("已断开彦阳保护板", phase: .idle)
    }

    func startScan() {
        if !isEnabled { start() }
        scanRequested = true
        foundMap.removeAll()
        peripheralsByID.removeAll()
        refreshSortedDevices()
        beginScan()
    }

    func bindAndConnect(deviceID: UUID) {
        guard let device = foundMap[deviceID] else { return }
        if !isEnabled { start() }
        boundDeviceID = device.id
        boundDeviceName = device.name
        defaults.set(device.id.uuidString, forKey: idKey)
        defaults.set(device.name, forKey: nameKey)

        autoReconnect = true
        retryDelay = 2.0
        latestSample = nil
        reconnectWork?.cancel()
        reconnectWork = nil
        scanTimeoutWork?.cancel()
        scanTimeoutWork = nil
        central?.stopScan()
        isScanning = false
        scanRequested = false
        clearConnection()
        connectBoundOrScan()
    }

    func retryConnect() {
        if !isEnabled { start(); return }
        autoReconnect = true
        retryDelay = 2.0
        reconnectWork?.cancel()
        reconnectWork = nil
        scanTimeoutWork?.cancel()
        scanTimeoutWork = nil
        central?.stopScan()
        isScanning = false
        clearConnection()
        connectBoundOrScan()
    }

    func unbindDevice() {
        boundDeviceID = nil
        boundDeviceName = "未绑定"
        defaults.removeObject(forKey: idKey)
        defaults.removeObject(forKey: nameKey)
        reconnectWork?.cancel()
        reconnectWork = nil
        clearConnection()
        updateStatus("已解绑保护板，请重新扫描选择", phase: .idle)
    }

    // MARK: - Connection Lifecycle

    private func connectBoundOrScan() {
        guard isEnabled, autoReconnect, let central, central.state == .poweredOn, peripheral == nil else { return }
        guard let targetID = boundDeviceID else {
            beginScan()
            return
        }
        guard !disconnecting.contains(targetID) else {
            scheduleReconnect()
            return
        }
        if consecutiveDirectTimeouts < 2,
           let target = peripheralsByID[targetID] ?? central.retrievePeripherals(withIdentifiers: [targetID]).first {
            central.stopScan()
            isScanning = false
            scanTimeoutWork?.cancel()
            peripheral = target
            target.delegate = self
            parser.reset()
            connectedAt = ProcessInfo.processInfo.systemUptime
            updateStatus("正在连接 \(boundDeviceName)…", phase: .connecting)
            central.connect(target, options: nil)
        } else {
            // 直连旧句柄连续超时时主动扫描一次，刷新系统蓝牙外设句柄
            consecutiveDirectTimeouts = 0
            peripheralsByID.removeValue(forKey: targetID)
            scanRequested = true
            beginScan()
        }
    }

    private func beginScan() {
        guard isEnabled, let central, central.state == .poweredOn else { return }
        scanTimeoutWork?.cancel()
        let serviceUUIDs = Array(Set(YYBMSChannel.allChannels.map(\.serviceUUID))).map(CBUUID.init(string:))
        let filterServices: [CBUUID]? = UIApplication.shared.applicationState == .active ? nil : serviceUUIDs
        central.scanForPeripherals(
            withServices: filterServices,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
        )
        isScanning = true
        updateStatus("正在扫描附近彦阳保护板…", phase: .scanning)

        let timeout = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isEnabled else { return }
                self.central?.stopScan()
                self.isScanning = false
                self.scanRequested = false
                if self.peripheral == nil {
                    let msg = self.foundMap.isEmpty ? "未发现保护板，请确认蓝牙模块已上电" : "请选择要绑定的彦阳保护板"
                    self.updateStatus(msg, phase: self.boundDeviceID == nil ? .idle : .reconnecting)
                    if self.boundDeviceID != nil {
                        self.scheduleReconnect()
                    }
                }
            }
        }
        scanTimeoutWork = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: timeout)
    }

    private func nextChannel() {
        guard let item = peripheral, item.state == .connected else { return }
        if let reader, reader.isNotifying {
            item.setNotifyValue(false, for: reader)
        }
        linkIndex += 1
        guard links.indices.contains(linkIndex) else {
            failConnection("所有候选通道均未收到有效彦阳帧，请确认型号或关闭官方 YYBMS App 占链", phase: .reconnecting)
            return
        }
        writer = links[linkIndex].writer
        reader = links[linkIndex].reader
        sendQueue.removeAll()
        writePending = false
        latestSample = nil
        lastValidAt = nil
        parser.reset()
        channelAt = ProcessInfo.processInfo.systemUptime
        updateStatus("正在订阅候选通道 \(linkIndex + 1)/\(links.count)…", phase: .subscribing)
        item.setNotifyValue(true, for: links[linkIndex].reader)
    }

    private func tick() {
        guard isEnabled else { return }
        let now = ProcessInfo.processInfo.systemUptime

        if parser.halted {
            let reason = parser.lastError ?? "彦阳协议块校验不匹配，已停止解析"
            autoReconnect = false
            clearConnection()
            updateStatus(reason, phase: .protocolError)
            return
        }

        if latestSample != nil, freshReading == nil, phase == .receiving {
            updateStatus("彦阳数据已过期（>5秒无刷新），等待恢复…", phase: .stale)
        }

        if !sendQueue.isEmpty || writePending {
            if now - queuedAt > 8.0 {
                failConnection("保护板 BLE 发送超时")
                return
            }
        }

        if let channelAt {
            let timeout: TimeInterval = (lastValidAt == nil) ? 30.0 : 12.0
            if now - (lastValidAt ?? channelAt) > timeout {
                if let err = parser.lastError { onLog?("YYBMS: \(err)") }
                nextChannel()
                return
            }
        } else if let connectedAt, now - connectedAt > 15.0 {
            failConnection("保护板服务发现超时")
            return
        }

        poll()
    }

    private func poll() {
        guard isEnabled,
              let item = peripheral,
              item.state == .connected,
              reader?.isNotifying == true,
              let writer,
              sendQueue.isEmpty,
              !writePending else { return }

        let now = ProcessInfo.processInfo.systemUptime
        guard let frame = parser.nextRequest(now: now) else { return }
        // BLE 边界二次白名单验证（严格只读）
        guard YYBMSProtocol.permitsOutbound(frame) else {
            failConnection("已拦截非只读指令")
            return
        }
        let writeType: CBCharacteristicWriteType = writer.properties.contains(.write) ? .withResponse : .withoutResponse
        let maxLen = item.maximumWriteValueLength(for: writeType)
        guard maxLen > 0 else {
            failConnection("BLE 特征写入长度不可用")
            return
        }
        sendQueue = stride(from: 0, to: frame.count, by: maxLen).map {
            frame.subdata(in: $0..<min($0 + maxLen, frame.count))
        }
        queuedAt = now
        pumpWrites()
    }

    private func pumpWrites() {
        guard isEnabled,
              let item = peripheral,
              item.state == .connected,
              let writer,
              !writePending else { return }

        let writeType: CBCharacteristicWriteType = writer.properties.contains(.write) ? .withResponse : .withoutResponse
        while !sendQueue.isEmpty {
            if writeType == .withoutResponse && !item.canSendWriteWithoutResponse { return }
            let chunk = sendQueue.removeFirst()
            writePending = (writeType == .withResponse)
            item.writeValue(chunk, for: writer, type: writeType)
            if writePending { return }
        }
    }

    private func failConnection(_ message: String, phase: YYBMSConnectionPhase = .reconnecting) {
        if message.contains("超时") {
            consecutiveDirectTimeouts += 1
        }
        clearConnection()
        updateStatus(message, phase: phase)
        scheduleReconnect()
    }

    private func clearConnection() {
        let previous = peripheral
        peripheral = nil
        writer = nil
        reader = nil
        latestSample = nil
        connectedAt = nil
        channelAt = nil
        lastValidAt = nil
        links.removeAll()
        linkIndex = -1
        remainingServices = 0
        writePending = false
        sendQueue.removeAll()
        parser.reset()
        previous?.delegate = nil
        if let previous, previous.state != .disconnected {
            disconnecting.insert(previous.identifier)
            central?.cancelPeripheralConnection(previous)
        }
    }

    private func scheduleReconnect() {
        guard isEnabled, autoReconnect, boundDeviceID != nil, reconnectWork == nil, central?.state == .poweredOn else { return }
        let delay = retryDelay
        retryDelay = min(15.0, retryDelay * 2.0)
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.reconnectWork = nil
                self.connectBoundOrScan()
            }
        }
        reconnectWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func refreshSortedDevices() {
        discoveredDevices = foundMap.values.sorted { lhs, rhs in
            if lhs.id == boundDeviceID { return true }
            if rhs.id == boundDeviceID { return false }
            let lhsUnnamed = lhs.name == "未命名 BLE 设备"
            let rhsUnnamed = rhs.name == "未命名 BLE 设备"
            if lhsUnnamed != rhsUnnamed { return !lhsUnnamed }
            if lhs.isLikelyYanyang != rhs.isLikelyYanyang { return lhs.isLikelyYanyang }
            if lhs.rssi != rhs.rssi { return lhs.rssi > rhs.rssi }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    private func updateStatus(_ message: String, phase: YYBMSConnectionPhase) {
        self.phase = phase
        if message != statusText {
            statusText = message
            onLog?("YYBMS: \(message)")
        }
    }
}

// MARK: - CBCentralManagerDelegate & CBPeripheralDelegate

extension YYBMSBluetoothManager: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor [weak self] in
            guard let self, self.isEnabled else { return }
            switch central.state {
            case .poweredOn:
                if self.scanRequested { self.beginScan() } else { self.connectBoundOrScan() }
            case .unauthorized:
                self.clearConnection()
                self.updateStatus("蓝牙权限未授权，请在系统设置中开启", phase: .bluetoothUnavailable)
            case .poweredOff:
                self.clearConnection()
                self.updateStatus("蓝牙已关闭，请开启手机蓝牙", phase: .bluetoothUnavailable)
            case .unsupported:
                self.clearConnection()
                self.updateStatus("当前设备不支持 BLE 蓝牙", phase: .bluetoothUnavailable)
            default:
                self.updateStatus("等待蓝牙准备就绪…", phase: .bluetoothUnavailable)
            }
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDiscover item: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        Task { @MainActor [weak self] in
            guard let self, self.isEnabled else { return }
            let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? item.name ?? "未命名 BLE 设备"
            let advServices = (
                (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []) +
                (advertisementData[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID] ?? [])
            ).map(\.uuidString)

            let likely = YYBMSProtocol.isLikelyYanyang(name: name, serviceUUIDs: advServices)
            let hasGenericService = advServices.contains { ["FFE0", "FEE9"].contains($0.uppercased()) }
            guard likely || hasGenericService || item.identifier == self.boundDeviceID else { return }
            guard self.foundMap[item.identifier] != nil || self.foundMap.count < 80 else { return }

            self.peripheralsByID[item.identifier] = item
            let isNewDevice = (self.foundMap[item.identifier] == nil)
            let prevRSSI = self.foundMap[item.identifier]?.rssi
            self.foundMap[item.identifier] = DiscoveredYYBMSDevice(
                id: item.identifier,
                name: name,
                rssi: RSSI.intValue,
                isLikelyYanyang: likely,
                advertisedServices: advServices
            )
            let now = ProcessInfo.processInfo.systemUptime
            let significantRSSIChange = prevRSSI.map { abs($0 - RSSI.intValue) >= 6 } ?? true
            if isNewDevice || (significantRSSIChange && (now - self.lastScanListRefreshUptime) >= 0.4) {
                self.lastScanListRefreshUptime = now
                self.refreshSortedDevices()
            }

            if self.autoReconnect, self.boundDeviceID == item.identifier, self.peripheral == nil {
                self.connectBoundOrScan()
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect item: CBPeripheral) {
        Task { @MainActor [weak self] in
            guard let self, self.isEnabled, item === self.peripheral else { return }
            self.connectedAt = ProcessInfo.processInfo.systemUptime
            self.updateStatus("蓝牙已连上，正在发现彦阳服务通道…", phase: .discovering)
            let services = Array(Set(YYBMSChannel.allChannels.map(\.serviceUUID))).map(CBUUID.init(string:))
            item.discoverServices(services)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect item: CBPeripheral, error: Error?) {
        Task { @MainActor [weak self] in
            self?.handleDisconnect(item, reason: "彦阳保护板连接失败")
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral item: CBPeripheral, error: Error?) {
        Task { @MainActor [weak self] in
            self?.handleDisconnect(item, reason: "彦阳保护板已断开")
        }
    }

    private func handleDisconnect(_ item: CBPeripheral, reason: String) {
        if disconnecting.remove(item.identifier) != nil {
            if isEnabled, peripheral == nil { scheduleReconnect() }
            return
        }
        guard item === peripheral else { return }
        clearConnection()
        guard isEnabled else { return }
        updateStatus("\(reason)，等待自动重连…", phase: .reconnecting)
        scheduleReconnect()
    }

    nonisolated func peripheral(_ item: CBPeripheral, didDiscoverServices error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, self.isEnabled, item === self.peripheral else { return }
            let wanted = Set(YYBMSChannel.allChannels.map { CBUUID(string: $0.serviceUUID) })
            let matched = (item.services ?? []).filter { wanted.contains($0.uuid) }
            guard error == nil, !matched.isEmpty else {
                self.failConnection("未找到 FFE0 / FEE9 服务，请确认所选设备为彦阳保护板")
                return
            }
            self.links.removeAll()
            self.remainingServices = matched.count
            for service in matched {
                item.discoverCharacteristics(nil, for: service)
            }
        }
    }

    nonisolated func peripheral(_ item: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, self.isEnabled, item === self.peripheral else { return }
            if error == nil {
                let chars = service.characteristics ?? []
                for channel in YYBMSChannel.allChannels where CBUUID(string: channel.serviceUUID) == service.uuid {
                    let writers = chars.filter {
                        $0.uuid == CBUUID(string: channel.writeUUID) &&
                        ($0.properties.contains(.write) || $0.properties.contains(.writeWithoutResponse))
                    }
                    let readers = chars.filter {
                        $0.uuid == CBUUID(string: channel.notifyUUID) &&
                        ($0.properties.contains(.notify) || $0.properties.contains(.indicate))
                    }
                    for w in writers {
                        for r in readers where self.links.count < 16 {
                            if !self.links.contains(where: { $0.writer === w && $0.reader === r }) {
                                self.links.append(CandidateLink(writer: w, reader: r))
                            }
                        }
                    }
                }
            }
            self.remainingServices -= 1
            if self.remainingServices == 0 {
                self.nextChannel()
            }
        }
    }

    nonisolated func peripheral(_ item: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, self.isEnabled, item === self.peripheral, characteristic === self.reader else { return }
            guard error == nil, characteristic.isNotifying else {
                self.nextChannel()
                return
            }
            self.updateStatus("等待校验彦阳实时数据…", phase: .waitingForData)
            self.poll()
        }
    }

    nonisolated func peripheral(_ item: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        let payload = characteristic.value
        Task { @MainActor [weak self] in
            guard let self, self.isEnabled, item === self.peripheral, characteristic === self.reader, error == nil, let payload else { return }
            let now = ProcessInfo.processInfo.systemUptime
            self.packetsReceivedCount += 1
            let hexPreview = payload.prefix(48).map { String(format: "%02X", $0) }.joined(separator: " ")
            let suffix = payload.count > 48 ? " …(\(payload.count)B)" : " (\(payload.count)B)"
            let line = "\(characteristic.uuid.uuidString) RX: \(hexPreview)\(suffix)"
            self.recentRawHexFrames.append(line)
            if self.recentRawHexFrames.count > 10 {
                self.recentRawHexFrames.removeFirst(self.recentRawHexFrames.count - 10)
            }
            if self.activeChannelDescription == nil, let w = self.writer, let r = self.reader {
                self.activeChannelDescription = "W:\(w.uuid.uuidString) / N:\(r.uuid.uuidString)"
            }
            for reading in self.parser.append(payload, now: now) {
                self.latestSample = YYBMSSample(reading: reading, uptime: now)
                self.lastValidAt = now
                self.retryDelay = 1.5
                self.consecutiveDirectTimeouts = 0
                self.activeProtocolName = reading.variant.rawValue
                self.updateStatus("已连接（\(reading.variant.rawValue)）", phase: .receiving)
                self.onReading?(reading)
            }
            self.poll()
        }
    }

    nonisolated func peripheral(_ item: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, item === self.peripheral, characteristic === self.writer else { return }
            self.writePending = false
            if error != nil {
                self.failConnection("保护板查询帧写入失败")
            } else {
                self.pumpWrites()
            }
        }
    }

    nonisolated func peripheralIsReady(toSendWriteWithoutResponse item: CBPeripheral) {
        Task { @MainActor [weak self] in
            guard let self, item === self.peripheral else { return }
            self.pumpWrites()
        }
    }
}

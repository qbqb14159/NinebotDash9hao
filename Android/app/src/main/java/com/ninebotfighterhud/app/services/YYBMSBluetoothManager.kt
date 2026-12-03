package com.ninebotfighterhud.app.services

import android.Manifest
import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import androidx.core.content.ContextCompat
import com.ninebotfighterhud.app.core.ble.NinebotVehicleBLEConstants
import com.ninebotfighterhud.app.core.bms.YYBMSProtocol
import com.ninebotfighterhud.app.core.models.DiscoveredYYBMSDevice
import com.ninebotfighterhud.app.core.models.YYBMSChannel
import com.ninebotfighterhud.app.core.models.YYBMSConnectionPhase
import com.ninebotfighterhud.app.core.models.YYBMSCurrentPolarity
import com.ninebotfighterhud.app.core.models.YYBMSReading
import com.ninebotfighterhud.app.core.models.YYBMSSample
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import java.util.Locale
import java.util.UUID
import kotlin.math.abs
import kotlin.math.min

/**
 * 彦阳保护板（YYBMS）Android BluetoothGatt 严格只读管理器（1:1 对齐 iOS v1.1.0）：
 * - 单请求在途、写入边界二次 `YYBMSProtocol.permitsOutbound` 校验
 * - 候选通道自动回退（FFE0/FFE2/FFE1 -> FFE0/FFE1/FFE1 -> FEE9）
 * - 扫描列表 0.4s 节流刷新，2s~15s 指数退避自动重连
 */
class YYBMSBluetoothManager(
    context: Context,
    private val storage: SecureStorage
) {
    data class UiState(
        val phase: YYBMSConnectionPhase = YYBMSConnectionPhase.IDLE,
        val statusText: String = "未连接彦阳保护板",
        val isScanning: Boolean = false,
        val discoveredDevices: List<DiscoveredYYBMSDevice> = emptyList(),
        val latestSample: YYBMSSample? = null,
        val boundDeviceAddress: String? = null,
        val boundDeviceName: String = "未绑定"
    )

    private data class CandidateLink(
        val writer: BluetoothGattCharacteristic,
        val reader: BluetoothGattCharacteristic
    )

    private val appContext = context.applicationContext
    private val btManager = appContext.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
    private val adapter: BluetoothAdapter? get() = btManager?.adapter
    private val mainHandler = Handler(Looper.getMainLooper())

    private val _state = MutableStateFlow(UiState())
    val state: StateFlow<UiState> = _state.asStateFlow()

    var onReading: ((YYBMSReading) -> Unit)? = null
    var onLog: ((String) -> Unit)? = null
    var onUnbound: (() -> Unit)? = null

    private val parser = YYBMSProtocol()
    private val foundMap = LinkedHashMap<String, DiscoveredYYBMSDevice>()
    private val links = mutableListOf<CandidateLink>()
    private var linkIndex = -1
    private var gatt: BluetoothGatt? = null
    private var writer: BluetoothGattCharacteristic? = null
    private var reader: BluetoothGattCharacteristic? = null

    private var isEnabled = false
    private var autoReconnect = true
    private var isUserScanning = false
    private var writePending = false
    private val sendQueue = ArrayDeque<ByteArray>()
    private var queuedAt = 0.0
    /** 仅在 onConnectionStateChange(STATE_CONNECTED) 后开始计时，防止离车等待被误判服务发现超时 */
    private var connectedAt: Double? = null
    private var channelAt: Double? = null
    private var lastValidAt: Double? = null
    private var retryDelay = 1.5
    private var directConnectFailures = 0
    private var servicesDiscoveryStarted = false
    private var lastScanListRefreshUptime = 0.0
    private var currentMtuPayload = 20

    var packetsReceivedCount: Int = 0
        private set
    val recentRawHexFrames: MutableList<String> = mutableListOf()
    var activeChannelDescription: String? = null
        private set
    var activeProtocolName: String? = null
        private set
    val crcErrorCount: Int get() = parser.crcMismatchCount
    val lastValidAgeSeconds: Double?
        get() = lastValidAt?.let { maxOf(0.0, uptimeSec() - it) }

    val freshReading: YYBMSReading?
        get() {
            val sample = _state.value.latestSample ?: return null
            return if (sample.isFresh(uptimeSec())) sample.reading else null
        }

    private var reconnectRunnable: Runnable? = null
    private var scanTimeoutRunnable: Runnable? = null
    private var tickRunning = false
    private val tickRunnable = object : Runnable {
        override fun run() {
            if (!tickRunning) return
            tick()
            mainHandler.postDelayed(this, 250L)
        }
    }

    init {
        val addr = storage.loadYYBMSBoundAddress()
        val name = storage.loadYYBMSBoundName()
        _state.value = _state.value.copy(boundDeviceAddress = addr, boundDeviceName = name)
    }

    fun setCurrentPolarity(polarity: YYBMSCurrentPolarity) {
        parser.currentPolarity = polarity
    }

    private fun hasBlePermissions(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            ContextCompat.checkSelfPermission(appContext, Manifest.permission.BLUETOOTH_SCAN) == PackageManager.PERMISSION_GRANTED &&
                ContextCompat.checkSelfPermission(appContext, Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED
        } else {
            ContextCompat.checkSelfPermission(appContext, Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
        }
    }

    fun start() {
        if (isEnabled) return
        isEnabled = true
        autoReconnect = true
        if (!hasBlePermissions()) {
            updateStatus("蓝牙权限未授权，请在系统设置中开启", YYBMSConnectionPhase.BLUETOOTH_UNAVAILABLE)
        } else if (adapter?.isEnabled == true) {
            connectBoundOrScan()
        } else {
            updateStatus("等待蓝牙开启…", YYBMSConnectionPhase.BLUETOOTH_UNAVAILABLE)
        }
        tickRunning = true
        mainHandler.postDelayed(tickRunnable, 250L)
    }

    @SuppressLint("MissingPermission")
    fun stop() {
        isEnabled = false
        tickRunning = false
        mainHandler.removeCallbacks(tickRunnable)
        reconnectRunnable?.let { mainHandler.removeCallbacks(it) }
        scanTimeoutRunnable?.let { mainHandler.removeCallbacks(it) }
        stopScanInternal()
        clearConnection()
        updateStatus("已断开彦阳保护板", YYBMSConnectionPhase.IDLE)
    }

    fun startScan() {
        if (_state.value.isScanning) {
            stopScan()
            return
        }
        if (!isEnabled) start()
        isUserScanning = true
        foundMap.clear()
        refreshSortedDevices()
        beginScan()
    }

    fun stopScan() {
        val wasScanning = _state.value.isScanning
        isUserScanning = false
        stopScanInternal()
        if (wasScanning && gatt == null) {
            if (_state.value.boundDeviceAddress != null) {
                updateStatus("已停止扫描，恢复自动等待连接…", YYBMSConnectionPhase.RECONNECTING)
                connectBoundOrScan()
            } else {
                val msg = if (foundMap.isEmpty()) "已停止扫描，未发现保护板" else "请选择要绑定的彦阳保护板"
                updateStatus(msg, YYBMSConnectionPhase.IDLE)
            }
        }
    }

    fun ensureConnectedOnForeground() {
        if (_state.value.boundDeviceAddress == null || _state.value.phase == YYBMSConnectionPhase.PROTOCOL_ERROR) return
        if (!isEnabled) {
            start()
            return
        }
        autoReconnect = true
        if (hasBlePermissions() && adapter?.isEnabled == true && gatt == null && !_state.value.isScanning) {
            retryDelay = 1.5
            directConnectFailures = 0
            reconnectRunnable?.let { mainHandler.removeCallbacks(it) }
            reconnectRunnable = null
            connectBoundOrScan()
        }
    }

    fun bindAndConnect(address: String) {
        val device = foundMap[address] ?: return
        if (!isEnabled) start()
        storage.saveYYBMSBoundDevice(device.address, device.name)
        _state.value = _state.value.copy(
            boundDeviceAddress = device.address,
            boundDeviceName = device.name,
            latestSample = null
        )
        autoReconnect = true
        isUserScanning = false
        retryDelay = 1.5
        directConnectFailures = 0
        activeChannelDescription = null
        activeProtocolName = null
        reconnectRunnable?.let { mainHandler.removeCallbacks(it) }
        reconnectRunnable = null
        stopScanInternal()
        clearConnection()
        refreshSortedDevices()
        connectBoundOrScan()
    }

    fun retryConnect() {
        if (!isEnabled) {
            start()
            return
        }
        autoReconnect = true
        isUserScanning = false
        retryDelay = 1.5
        directConnectFailures = 0
        reconnectRunnable?.let { mainHandler.removeCallbacks(it) }
        reconnectRunnable = null
        stopScanInternal()
        clearConnection()
        connectBoundOrScan()
    }

    fun unbindDevice() {
        storage.clearYYBMSBoundDevice()
        _state.value = _state.value.copy(boundDeviceAddress = null, boundDeviceName = "未绑定", latestSample = null)
        isUserScanning = false
        retryDelay = 1.5
        directConnectFailures = 0
        activeChannelDescription = null
        activeProtocolName = null
        reconnectRunnable?.let { mainHandler.removeCallbacks(it) }
        reconnectRunnable = null
        stopScanInternal()
        clearConnection()
        refreshSortedDevices()
        onUnbound?.invoke()
        updateStatus("已解绑保护板，请重新扫描选择", YYBMSConnectionPhase.IDLE)
    }

    @SuppressLint("MissingPermission")
    private fun connectBoundOrScan() {
        if (!isEnabled || !autoReconnect || !hasBlePermissions() || adapter?.isEnabled != true || gatt != null) return
        val targetAddr = _state.value.boundDeviceAddress
        if (targetAddr.isNullOrEmpty() || !BluetoothAdapter.checkBluetoothAddress(targetAddr)) {
            beginScan()
            return
        }
        stopScanInternal()
        parser.reset()
        // connectedAt 仅在 STATE_CONNECTED 物理建链后才开始计时，离车挂起等待绝不误判服务发现超时
        connectedAt = null
        servicesDiscoveryStarted = false
        val usePassiveAutoConnect = directConnectFailures >= 1
        updateStatus(
            if (usePassiveAutoConnect) "等待保护板靠近（${_state.value.boundDeviceName}）…" else "正在连接 ${_state.value.boundDeviceName}…",
            YYBMSConnectionPhase.CONNECTING
        )
        val bt = adapter ?: return
        val device = bt.getRemoteDevice(targetAddr)
        gatt = device.connectGatt(appContext, usePassiveAutoConnect, gattCallback, BluetoothDevice.TRANSPORT_LE)
    }

    @SuppressLint("MissingPermission")
    private fun beginScan() {
        if (!isEnabled || !hasBlePermissions() || adapter?.isEnabled != true) return
        scanTimeoutRunnable?.let { mainHandler.removeCallbacks(it) }
        val settings = ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY).build()
        runCatching { adapter?.bluetoothLeScanner?.startScan(null, settings, scanCallback) }
        _state.value = _state.value.copy(isScanning = true)
        updateStatus("正在扫描附近彦阳保护板…", YYBMSConnectionPhase.SCANNING)

        val r = Runnable {
            isUserScanning = false
            stopScanInternal()
            if (isEnabled && gatt == null) {
                val msg = if (foundMap.isEmpty()) "未发现保护板，请确认蓝牙模块已上电" else "请选择要绑定的彦阳保护板"
                val nextPhase = if (_state.value.boundDeviceAddress == null) YYBMSConnectionPhase.IDLE else YYBMSConnectionPhase.RECONNECTING
                updateStatus(msg, nextPhase)
                if (_state.value.boundDeviceAddress != null) scheduleReconnect()
            }
        }
        scanTimeoutRunnable = r
        mainHandler.postDelayed(r, 15_000L)
    }

    @SuppressLint("MissingPermission")
    private fun stopScanInternal() {
        scanTimeoutRunnable?.let { mainHandler.removeCallbacks(it) }
        scanTimeoutRunnable = null
        if (_state.value.isScanning) {
            _state.value = _state.value.copy(isScanning = false)
            if (hasBlePermissions()) {
                runCatching { adapter?.bluetoothLeScanner?.stopScan(scanCallback) }
            }
        }
    }

    @SuppressLint("MissingPermission")
    private fun nextChannel() {
        val activeGatt = gatt ?: return
        reader?.let { activeGatt.setCharacteristicNotification(it, false) }
        linkIndex += 1
        if (linkIndex !in links.indices) {
            failConnection("所有候选通道均未收到有效彦阳帧，请确认型号或关闭官方 YYBMS App 占链")
            return
        }
        writer = links[linkIndex].writer
        reader = links[linkIndex].reader
        sendQueue.clear()
        writePending = false
        lastValidAt = null
        parser.reset()
        channelAt = uptimeSec()
        _state.value = _state.value.copy(latestSample = null)
        updateStatus("正在订阅候选通道 ${linkIndex + 1}/${links.size}…", YYBMSConnectionPhase.SUBSCRIBING)
        val rChar = links[linkIndex].reader
        activeGatt.setCharacteristicNotification(rChar, true)
        val cccd = rChar.getDescriptor(CCCD_UUID)
        if (cccd != null) {
            val enableVal = if ((rChar.properties and BluetoothGattCharacteristic.PROPERTY_INDICATE) != 0 &&
                (rChar.properties and BluetoothGattCharacteristic.PROPERTY_NOTIFY) == 0
            ) BluetoothGattDescriptor.ENABLE_INDICATION_VALUE else BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                activeGatt.writeDescriptor(cccd, enableVal)
            } else {
                @Suppress("DEPRECATION")
                cccd.value = enableVal
                @Suppress("DEPRECATION")
                activeGatt.writeDescriptor(cccd)
            }
        } else {
            updateStatus("等待校验彦阳实时数据…", YYBMSConnectionPhase.WAITING_FOR_DATA)
            poll()
        }
    }

    private fun tick() {
        if (!isEnabled) return
        val now = uptimeSec()

        if (parser.halted) {
            val reason = parser.lastError ?: "彦阳协议块校验不匹配，已停止解析"
            autoReconnect = false
            clearConnection()
            updateStatus(reason, YYBMSConnectionPhase.PROTOCOL_ERROR)
            return
        }

        if (_state.value.latestSample != null && freshReading == null && _state.value.phase == YYBMSConnectionPhase.RECEIVING) {
            updateStatus("彦阳数据已过期（>5秒无刷新），等待恢复…", YYBMSConnectionPhase.STALE)
        }

        if ((sendQueue.isNotEmpty() || writePending) && (now - queuedAt) > 8.0) {
            failConnection("保护板 BLE 发送超时")
            return
        }

        val chAt = channelAt
        val connAt = connectedAt
        if (chAt != null) {
            val timeout = if (lastValidAt == null) 30.0 else 12.0
            if (now - (lastValidAt ?: chAt) > timeout) {
                parser.lastError?.let { onLog?.invoke("YYBMS: $it") }
                nextChannel()
                return
            }
        } else if (connAt != null && now - connAt > 15.0) {
            failConnection("保护板服务发现超时")
            return
        }

        poll()
    }

    private fun poll() {
        if (!isEnabled || gatt == null || writer == null || reader == null || sendQueue.isNotEmpty() || writePending) return
        val now = uptimeSec()
        val frame = parser.nextRequest(now) ?: return
        if (!YYBMSProtocol.permitsOutbound(frame)) {
            failConnection("已拦截非只读指令")
            return
        }
        val maxLen = maxOf(20, currentMtuPayload)
        var off = 0
        while (off < frame.size) {
            val end = min(off + maxLen, frame.size)
            sendQueue.addLast(frame.copyOfRange(off, end))
            off = end
        }
        queuedAt = now
        pumpWrites()
    }

    @SuppressLint("MissingPermission")
    private fun pumpWrites() {
        val activeGatt = gatt ?: return
        val w = writer ?: return
        if (!isEnabled || writePending || sendQueue.isEmpty()) return
        val chunk = sendQueue.first()
        val writeType = if ((w.properties and BluetoothGattCharacteristic.PROPERTY_WRITE) != 0) {
            BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
        } else {
            BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE
        }
        writePending = true
        val ok = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            activeGatt.writeCharacteristic(w, chunk, writeType) == BluetoothGatt.GATT_SUCCESS
        } else {
            @Suppress("DEPRECATION")
            w.writeType = writeType
            @Suppress("DEPRECATION")
            w.value = chunk
            @Suppress("DEPRECATION")
            activeGatt.writeCharacteristic(w)
        }
        if (ok) {
            sendQueue.removeFirst()
        } else {
            writePending = false
            mainHandler.postDelayed({ pumpWrites() }, 30L)
        }
    }

    private fun failConnection(msg: String) {
        clearConnection()
        updateStatus(msg, YYBMSConnectionPhase.RECONNECTING)
        scheduleReconnect()
    }

    @SuppressLint("MissingPermission")
    private fun clearConnection() {
        runCatching {
            gatt?.disconnect()
            gatt?.close()
        }
        gatt = null
        writer = null
        reader = null
        connectedAt = null
        channelAt = null
        lastValidAt = null
        links.clear()
        linkIndex = -1
        writePending = false
        sendQueue.clear()
        parser.reset()
        _state.value = _state.value.copy(latestSample = null)
    }

    private fun scheduleReconnect() {
        if (!isEnabled || !autoReconnect || _state.value.boundDeviceAddress == null || adapter?.isEnabled != true) return
        reconnectRunnable?.let { mainHandler.removeCallbacks(it) }
        val delay = retryDelay
        retryDelay = min(15.0, retryDelay * 2.0)
        val r = Runnable { connectBoundOrScan() }
        reconnectRunnable = r
        mainHandler.postDelayed(r, (delay * 1000.0).toLong())
    }

    private fun refreshSortedDevices() {
        val boundAddr = _state.value.boundDeviceAddress
        val sorted = foundMap.values.sortedWith(
            compareByDescending<DiscoveredYYBMSDevice> { it.address == boundAddr }
                .thenByDescending { it.name != "未命名 BLE 设备" }
                .thenByDescending { it.isLikelyYanyang }
                .thenByDescending { it.rssi }
                .thenBy { it.address }
        )
        _state.value = _state.value.copy(discoveredDevices = sorted)
    }

    private fun updateStatus(message: String, phase: YYBMSConnectionPhase) {
        val changed = message != _state.value.statusText
        _state.value = _state.value.copy(phase = phase, statusText = message)
        if (changed) onLog?.invoke("YYBMS: $message")
    }

    private val scanCallback = object : ScanCallback() {
        @SuppressLint("MissingPermission")
        override fun onScanResult(callbackType: Int, result: ScanResult) {
            val device = result.device ?: return
            val name = result.scanRecord?.deviceName ?: device.name ?: "未命名 BLE 设备"
            val advServices = result.scanRecord?.serviceUuids?.map { it.uuid.toString().uppercase(Locale.US) }.orEmpty()
            val likely = YYBMSProtocol.isLikelyYanyang(name, advServices)
            val hasGeneric = advServices.any { it.contains("FFE0") || it.contains("FEE9") }
            val boundAddr = _state.value.boundDeviceAddress
            if (!likely && !hasGeneric && device.address != boundAddr) return

            mainHandler.post {
                if (!isEnabled) return@post
                if (foundMap[device.address] == null && foundMap.size >= 80) return@post
                val isNew = foundMap[device.address] == null
                val prevRssi = foundMap[device.address]?.rssi
                foundMap[device.address] = DiscoveredYYBMSDevice(device.address, name, result.rssi, likely, advServices)
                val now = uptimeSec()
                val sigChange = prevRssi == null || abs(prevRssi - result.rssi) >= 6
                if (isNew || (sigChange && (now - lastScanListRefreshUptime) >= 0.4)) {
                    lastScanListRefreshUptime = now
                    refreshSortedDevices()
                }
                if (boundAddr == device.address && name != "未命名 BLE 设备" && _state.value.boundDeviceName != name) {
                    storage.saveYYBMSBoundDevice(device.address, name)
                    _state.value = _state.value.copy(boundDeviceName = name)
                }
                if (!isUserScanning && autoReconnect && boundAddr == device.address && gatt == null) {
                    connectBoundOrScan()
                }
            }
        }
    }

    private val gattCallback = object : BluetoothGattCallback() {
        @SuppressLint("MissingPermission")
        override fun onConnectionStateChange(g: BluetoothGatt, status: Int, newState: Int) {
            mainHandler.post {
                if (g !== gatt) return@post
                if (newState == BluetoothProfile.STATE_CONNECTED && status == BluetoothGatt.GATT_SUCCESS) {
                    directConnectFailures = 0
                    val realName = runCatching { g.device?.name?.trim() }.getOrNull()
                    if (!realName.isNullOrEmpty() &&
                        _state.value.boundDeviceAddress == g.device?.address &&
                        _state.value.boundDeviceName != realName
                    ) {
                        storage.saveYYBMSBoundDevice(g.device.address, realName)
                        _state.value = _state.value.copy(boundDeviceName = realName)
                    }
                    connectedAt = uptimeSec()
                    servicesDiscoveryStarted = false
                    updateStatus("蓝牙已连上，正在发现彦阳服务通道…", YYBMSConnectionPhase.DISCOVERING)
                    val mtuOk = runCatching { g.requestMtu(247) }.getOrDefault(false)
                    if (!mtuOk) {
                        servicesDiscoveryStarted = true
                        g.discoverServices()
                    } else {
                        // 兼容部分机型不回调 onMtuChanged，600ms 兜底发起 discoverServices
                        mainHandler.postDelayed({
                            if (g === gatt && !servicesDiscoveryStarted && isEnabled) {
                                servicesDiscoveryStarted = true
                                runCatching { g.discoverServices() }
                            }
                        }, 600L)
                    }
                } else {
                    if (connectedAt == null) {
                        directConnectFailures += 1
                    }
                    clearConnection()
                    if (isEnabled) {
                        updateStatus("彦阳保护板已断开，等待自动重连…", YYBMSConnectionPhase.RECONNECTING)
                        scheduleReconnect()
                    }
                }
            }
        }

        @SuppressLint("MissingPermission")
        override fun onMtuChanged(g: BluetoothGatt, mtu: Int, status: Int) {
            mainHandler.post {
                if (g !== gatt || !isEnabled) return@post
                if (status == BluetoothGatt.GATT_SUCCESS && mtu >= 23) {
                    currentMtuPayload = maxOf(20, mtu - 3)
                }
                if (!servicesDiscoveryStarted) {
                    servicesDiscoveryStarted = true
                    runCatching { g.discoverServices() }
                }
            }
        }

        override fun onServicesDiscovered(g: BluetoothGatt, status: Int) {
            mainHandler.post {
                if (g !== gatt || !isEnabled) return@post
                if (status != BluetoothGatt.GATT_SUCCESS) {
                    failConnection("未找到 FFE0 / FEE9 服务，请确认所选设备为彦阳保护板")
                    return@post
                }
                links.clear()
                for (ch in YYBMSChannel.ALL_CHANNELS) {
                    val svc = g.getService(UUID.fromString(ch.serviceUUID)) ?: continue
                    val w = svc.getCharacteristic(UUID.fromString(ch.writeUUID)) ?: continue
                    val r = svc.getCharacteristic(UUID.fromString(ch.notifyUUID)) ?: continue
                    val canWrite = (w.properties and (BluetoothGattCharacteristic.PROPERTY_WRITE or BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE)) != 0
                    val canNotify = (r.properties and (BluetoothGattCharacteristic.PROPERTY_NOTIFY or BluetoothGattCharacteristic.PROPERTY_INDICATE)) != 0
                    if (canWrite && canNotify && links.none { it.writer === w && it.reader === r }) {
                        links.add(CandidateLink(w, r))
                    }
                }
                if (links.isEmpty()) {
                    failConnection("未找到 FFE0 / FEE9 服务，请确认所选设备为彦阳保护板")
                } else {
                    linkIndex = -1
                    nextChannel()
                }
            }
        }

        override fun onDescriptorWrite(g: BluetoothGatt, descriptor: BluetoothGattDescriptor, status: Int) {
            mainHandler.post {
                if (g !== gatt || !isEnabled) return@post
                if (status == BluetoothGatt.GATT_SUCCESS) {
                    updateStatus("等待校验彦阳实时数据…", YYBMSConnectionPhase.WAITING_FOR_DATA)
                    poll()
                } else {
                    nextChannel()
                }
            }
        }

        override fun onCharacteristicWrite(g: BluetoothGatt, characteristic: BluetoothGattCharacteristic, status: Int) {
            mainHandler.post {
                if (g !== gatt) return@post
                writePending = false
                if (status != BluetoothGatt.GATT_SUCCESS) {
                    failConnection("保护板查询帧写入失败")
                } else {
                    pumpWrites()
                }
            }
        }

        override fun onCharacteristicChanged(g: BluetoothGatt, characteristic: BluetoothGattCharacteristic, value: ByteArray) {
            onNotifyBytes(g, characteristic, value)
        }

        @Deprecated("Legacy API < 33")
        override fun onCharacteristicChanged(g: BluetoothGatt, characteristic: BluetoothGattCharacteristic) {
            @Suppress("DEPRECATION")
            val v = characteristic.value?.copyOf() ?: return
            onNotifyBytes(g, characteristic, v)
        }

        private fun onNotifyBytes(g: BluetoothGatt, ch: BluetoothGattCharacteristic, payload: ByteArray) {
            mainHandler.post {
                if (g !== gatt || !isEnabled || ch !== reader) return@post
                val now = uptimeSec()
                packetsReceivedCount += 1
                val hexPreview = payload.take(48).joinToString(" ") { String.format(Locale.US, "%02X", it.toInt() and 0xFF) }
                val suffix = if (payload.size > 48) " …(${payload.size}B)" else " (${payload.size}B)"
                val shortUuid = ch.uuid.toString().substring(4, 8).uppercase(Locale.US)
                recentRawHexFrames.add("$shortUuid RX: $hexPreview$suffix")
                if (recentRawHexFrames.size > 10) recentRawHexFrames.removeAt(0)
                if (activeChannelDescription == null && writer != null && reader != null) {
                    activeChannelDescription = "W:${writer!!.uuid.toString().substring(4, 8).uppercase(Locale.US)} / N:$shortUuid"
                }
                for (reading in parser.append(payload, now)) {
                    lastValidAt = now
                    retryDelay = 1.5
                    activeProtocolName = reading.variant.displayName
                    _state.value = _state.value.copy(latestSample = YYBMSSample(reading, now))
                    updateStatus("已连接（${reading.variant.displayName}）", YYBMSConnectionPhase.RECEIVING)
                    onReading?.invoke(reading)
                }
                poll()
            }
        }
    }

    private fun uptimeSec(): Double = SystemClock.elapsedRealtime() / 1000.0

    companion object {
        private val CCCD_UUID = UUID.fromString(NinebotVehicleBLEConstants.CCCD_UUID)
    }
}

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
import android.bluetooth.le.ScanFilter
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelUuid
import android.os.SystemClock
import androidx.core.content.ContextCompat
import com.ninebotfighterhud.app.core.ble.FactoryNosReading
import com.ninebotfighterhud.app.core.ble.NinebotBLECredentialParser
import com.ninebotfighterhud.app.core.ble.NinebotBLECredentials
import com.ninebotfighterhud.app.core.ble.NinebotFrameAccumulator
import com.ninebotfighterhud.app.core.ble.NinebotHexUtils
import com.ninebotfighterhud.app.core.ble.NinebotRegisterResponse
import com.ninebotfighterhud.app.core.ble.NinebotTFTProjectionCommand
import com.ninebotfighterhud.app.core.ble.NinebotTFTProjectionMode
import com.ninebotfighterhud.app.core.ble.NinebotTFTProjectionState
import com.ninebotfighterhud.app.core.ble.NinebotV2ReadOnlySession
import com.ninebotfighterhud.app.core.ble.NinebotVehicleBLEConstants
import com.ninebotfighterhud.app.core.ble.TirePressureReading
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import java.util.Locale
import java.util.UUID
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow

/**
 * 九号车辆离线蓝牙 V2（`0x5B -> 0x5D`）只读遥测 + 白名单 `0x23:0x71` 自动开屏管理器（Android BluetoothGatt）：
 * - 15–18Hz 单在途闭环车速轮询（`55ms` 最小间隔 + `180ms` 看门狗兜底 + `CONNECTION_PRIORITY_HIGH`）
 * - 收到 `0x71/0xFF` 车机主动退屏立即回调联动停止 UDP 推流
 * - `0x5D` 连续 3 次超时自动熔断暂停后台重试
 */
class NinebotVehicleBLEManager(
    context: Context,
    private val storage: SecureStorage
) {
    data class DiscoveredVehicle(
        val address: String,
        val name: String,
        val rssi: Int,
        val hasNUSService: Boolean
    )

    sealed class ConnectionState {
        data object Unconfigured : ConnectionState()
        data object Idle : ConnectionState()
        data object Scanning : ConnectionState()
        data class Connecting(val name: String) : ConnectionState()
        data class Authenticating(val name: String) : ConnectionState()
        data class Authenticated(val sn: String) : ConnectionState()
        data class Error(val message: String) : ConnectionState()

        val summaryText: String
            get() = when (this) {
                Unconfigured -> "未配置离线凭证"
                Idle -> "未连接"
                Scanning -> "正在扫描九号车辆…"
                is Connecting -> "正在连接 $name…"
                is Authenticating -> "正在 V2 认证 $name…"
                is Authenticated -> "已认证（$sn）"
                is Error -> message
            }

        val isAuthenticated: Boolean get() = this is Authenticated
    }

    data class UiState(
        val credentials: NinebotBLECredentials? = null,
        val connectionState: ConnectionState = ConnectionState.Unconfigured,
        val projectionState: NinebotTFTProjectionState = NinebotTFTProjectionState.Idle,
        val discoveredVehicles: List<DiscoveredVehicle> = emptyList(),
        val isScanning: Boolean = false,
        val liveVehicleSpeedKmh: Double? = null,
        val liveVehicleTripDistanceKm: Double? = null,
        val liveTirePressure: TirePressureReading? = null,
        val liveFactoryNos: FactoryNosReading? = null,
        val pairingNotice: String? = null,
        val isWaitingForPButton: Boolean = false,
        val authTimeoutHalted: Boolean = false
    )

    private val appContext = context.applicationContext
    private val btManager = appContext.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
    private val adapter: BluetoothAdapter? get() = btManager?.adapter
    private val mainHandler = Handler(Looper.getMainLooper())

    private val _state = MutableStateFlow(UiState())
    val state: StateFlow<UiState> = _state.asStateFlow()

    var tirePressureEnabled: Boolean = true
        set(value) {
            field = value
            if (!value) {
                lastTirePressureUptime = 0.0
                _state.value = _state.value.copy(liveTirePressure = null)
            }
        }

    /** 是否开启原厂氮气状态轮询（DIS 0x01:0x5E），关闭时不发查询帧、零蓝牙带宽开销 */
    var nitroPollingEnabled: Boolean = false
        set(value) {
            if (field == value) return
            field = value
            lastNosQuerySentUptime = 0.0
            consecutiveZeroNosReads = 0
            if (!value) {
                lastFactoryNosUptime = 0.0
                loggedFactoryNosDetected = false
                _state.value = _state.value.copy(liveFactoryNos = null)
            }
        }

    var onLog: ((String) -> Unit)? = null
    var onSpeedUpdate: ((Double, Double) -> Unit)? = null
    var onDashboardRequestedStop: (() -> Unit)? = null

    private enum class HandshakePhase { NONE, WAITING_PRE_COMM, WAITING_SET_PASSWORD, WAITING_AUTH, READY }

    private var gatt: BluetoothGatt? = null
    private var writeChar: BluetoothGattCharacteristic? = null
    private var notifyChar: BluetoothGattCharacteristic? = null
    private var session: NinebotV2ReadOnlySession? = null
    private val accumulator = NinebotFrameAccumulator()
    private val writeQueue = ArrayDeque<ByteArray>()
    private var isWriting = false

    private var handshakePhase = HandshakePhase.NONE
    private var explicitPairingNewKeyData: ByteArray? = null
    private var explicitPairingNewKeyHex: String? = null
    private var explicitPairingSN: String? = null
    private var shouldStayConnected = false
    private var isManualScanOnly = false
    private var reconnectAttempt = 0
    private var consecutiveAuthTimeouts = 0
    private val maxConsecutiveAuthTimeouts = 3

    private var pendingWakeMode: NinebotTFTProjectionMode? = null
    private var activeProjectionMode: NinebotTFTProjectionMode? = null
    private var projectionAttempt = 0
    private val maxProjectionAttempts = 3
    private var keepaliveReplyCount = 0
    private var dashboardExitedThisSession = false

    private var isSpeedQueryInFlight = false
    private var lastSpeedQuerySentUptime = 0.0
    private var lastTripQuerySentUptime = 0.0
    private var lastTireQuerySentUptime = 0.0
    private var lastNosQuerySentUptime = 0.0
    private var consecutiveZeroNosReads = 0
    private var loggedFactoryNosDetected = false
    private var rawLiveVehicleSpeedKmh: Double? = null
    private var lastSpeedUptime = 0.0
    private var lastPublishedSpeedUptime = 0.0
    private var lastTripDistanceUptime = 0.0
    private var lastTirePressureUptime = 0.0
    private var lastFactoryNosUptime = 0.0
    private var lastDashExitLogUptime = 0.0
    private var currentMtuPayload = 20

    private var reconnectRunnable: Runnable? = null
    private var handshakeTimeoutRunnable: Runnable? = null
    private var projectionRetryRunnable: Runnable? = null
    private var nextSpeedQueryRunnable: Runnable? = null
    private var scanStopRunnable: Runnable? = null
    private var mtuDiscoveryFallbackRunnable: Runnable? = null
    private var connectWatchdogRunnable: Runnable? = null
    private var writeWatchdogRunnable: Runnable? = null
    private var serviceDiscoveryStarted = false
    private var writeRetryCount = 0
    private var pollWatchdogRunning = false
    private val pollWatchdogRunnable = object : Runnable {
        override fun run() {
            if (!pollWatchdogRunning) return
            pollWatchdogTick()
            mainHandler.postDelayed(this, 55L)
        }
    }

    init {
        val saved = storage.loadNinebotCredentials()
        _state.value = _state.value.copy(
            credentials = saved,
            connectionState = if (saved?.isConfigured == true) ConnectionState.Idle else ConnectionState.Unconfigured
        )
    }

    val freshVehicleSpeedKmh: Double?
        get() {
            val s = _state.value
            val spd = rawLiveVehicleSpeedKmh ?: return null
            if (!s.connectionState.isAuthenticated) return null
            return if ((uptimeSec() - lastSpeedUptime) <= 3.0) spd else null
        }

    val freshVehicleSpeedAgeSeconds: Double?
        get() {
            val s = _state.value
            if (!s.connectionState.isAuthenticated || rawLiveVehicleSpeedKmh == null || lastSpeedUptime <= 0.0) return null
            val age = max(0.0, uptimeSec() - lastSpeedUptime)
            return if (age <= 3.0) age else null
        }

    val freshVehicleTripDistanceKm: Double?
        get() {
            val s = _state.value
            val trip = s.liveVehicleTripDistanceKm ?: return null
            if (!s.connectionState.isAuthenticated) return null
            return if ((uptimeSec() - lastTripDistanceUptime) <= 15.0) trip else null
        }

    val freshTirePressure: TirePressureReading?
        get() {
            val s = _state.value
            val tp = s.liveTirePressure ?: return null
            if (!tirePressureEnabled || !s.connectionState.isAuthenticated || !tp.hasSamples) return null
            return if ((uptimeSec() - lastTirePressureUptime) <= 75.0) tp else null
        }

    /** 6 秒内新鲜的原厂氮气寄存器读数（DIS 0x01:0x5E） */
    val freshFactoryNos: Pair<FactoryNosReading, Double>?
        get() {
            val s = _state.value
            val nos = s.liveFactoryNos ?: return null
            if (!nitroPollingEnabled || !s.connectionState.isAuthenticated || lastFactoryNosUptime <= 0.0) return null
            return if ((uptimeSec() - lastFactoryNosUptime) <= 6.0) Pair(nos, lastFactoryNosUptime) else null
        }

    fun hasBlePermissions(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            ContextCompat.checkSelfPermission(appContext, Manifest.permission.BLUETOOTH_SCAN) == PackageManager.PERMISSION_GRANTED &&
                ContextCompat.checkSelfPermission(appContext, Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED
        } else {
            ContextCompat.checkSelfPermission(appContext, Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
        }
    }

    fun saveCredentials(sn: String, keyHex: String, preferredAddress: String? = null, preferredName: String? = null) {
        val validSN = NinebotBLECredentialParser.validateSN(sn)
        val validHex = NinebotBLECredentialParser.normalizeHexKey(keyHex)
        val cur = _state.value.credentials
        val next = NinebotBLECredentials(
            sn = validSN,
            bleKeyHex = validHex,
            preferredDeviceAddress = preferredAddress ?: cur?.preferredDeviceAddress,
            preferredDeviceName = preferredName ?: cur?.preferredDeviceName
        )
        storage.saveNinebotCredentials(next)
        consecutiveAuthTimeouts = 0
        _state.value = _state.value.copy(
            credentials = next,
            authTimeoutHalted = false,
            connectionState = ConnectionState.Idle
        )
        onLog?.invoke("已加密保存九号离线蓝牙凭证：SN=$validSN · 密钥=${next.maskedBLEKey}")
    }

    fun bindDiscoveredVehicle(device: DiscoveredVehicle) {
        val cur = _state.value.credentials ?: NinebotBLECredentials(device.name.uppercase(Locale.US), "")
        val updated = cur.copy(
            sn = cur.sn.ifEmpty { device.name.uppercase(Locale.US) },
            preferredDeviceAddress = device.address,
            preferredDeviceName = device.name
        )
        if (updated.isConfigured) storage.saveNinebotCredentials(updated)
        _state.value = _state.value.copy(credentials = updated)
        onLog?.invoke("已绑定九号车辆蓝牙：${device.name}")
    }

    fun clearCredentials() {
        disconnect()
        storage.clearNinebotCredentials()
        _state.value = _state.value.copy(
            credentials = null,
            connectionState = ConnectionState.Unconfigured,
            projectionState = NinebotTFTProjectionState.Idle,
            liveVehicleSpeedKmh = null,
            authTimeoutHalted = false
        )
        onLog?.invoke("已清除本地保存的九号离线蓝牙凭证")
    }

    @SuppressLint("MissingPermission")
    fun startScanForBinding() {
        if (!hasBlePermissions()) {
            onLog?.invoke("缺少蓝牙权限，请在系统设置授予附近设备权限")
            return
        }
        val bt = adapter
        if (bt == null || !bt.isEnabled) {
            onLog?.invoke("蓝牙尚未开启，无法扫描九号车辆")
            return
        }
        isManualScanOnly = true
        _state.value = _state.value.copy(discoveredVehicles = emptyList(), isScanning = true)
        val filter = ScanFilter.Builder().setServiceUuid(ParcelUuid(NUS_SERVICE_UUID)).build()
        val settings = ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY).build()
        runCatching { bt.bluetoothLeScanner?.startScan(listOf(filter), settings, scanCallback) }
        onLog?.invoke("开始扫描附近支持 NUS 服务的九号车辆…")
        scanStopRunnable?.let { mainHandler.removeCallbacks(it) }
        val r = Runnable { if (isManualScanOnly && _state.value.isScanning) stopScan() }
        scanStopRunnable = r
        mainHandler.postDelayed(r, 10_000L)
    }

    @SuppressLint("MissingPermission")
    fun stopScan() {
        isManualScanOnly = false
        scanStopRunnable?.let { mainHandler.removeCallbacks(it) }
        scanStopRunnable = null
        if (_state.value.isScanning) {
            _state.value = _state.value.copy(isScanning = false)
            if (hasBlePermissions()) {
                runCatching { adapter?.bluetoothLeScanner?.stopScan(scanCallback) }
            }
        }
    }

    fun connectIfConfigured() {
        explicitPairingNewKeyData = null
        explicitPairingNewKeyHex = null
        explicitPairingSN = null
        val creds = _state.value.credentials
        if (creds == null || !creds.isConfigured) {
            _state.value = _state.value.copy(connectionState = ConnectionState.Unconfigured, isWaitingForPButton = false)
            return
        }
        shouldStayConnected = true
        isManualScanOnly = false
        reconnectAttempt = 0
        consecutiveAuthTimeouts = 0
        _state.value = _state.value.copy(isWaitingForPButton = false, authTimeoutHalted = false)
        reconnectRunnable?.let { mainHandler.removeCallbacks(it) }
        attemptConnect(creds)
    }

    /** 回到前台时的温和连接检查：不打断已建链或正在连接的会话，仅在断开且未熔断时立即唤醒 */
    fun ensureConnectedOnForeground() {
        val creds = _state.value.credentials
        if (creds == null || !creds.isConfigured || !shouldStayConnected || _state.value.authTimeoutHalted) return
        if (gatt != null || _state.value.isScanning) return
        reconnectRunnable?.let { mainHandler.removeCallbacks(it) }
        reconnectRunnable = null
        reconnectAttempt = 0
        attemptConnect(creds)
    }

    fun startExplicitPButtonPairing(sn: String, newKeyHex: String) {
        val validSN = NinebotBLECredentialParser.validateSN(sn)
        val validHex = NinebotBLECredentialParser.normalizeHexKey(newKeyHex)
        val keyData = NinebotHexUtils.decodeHex(validHex)
            ?: throw IllegalArgumentException("离线蓝牙密钥格式无效")
        if (keyData.size != 16) throw IllegalArgumentException("0x5C 配对需要 16 字节（32 位 Hex）密钥")
        val cur = _state.value.credentials
        val tempCreds = NinebotBLECredentials(
            sn = validSN,
            bleKeyHex = validHex,
            preferredDeviceAddress = cur?.preferredDeviceAddress,
            preferredDeviceName = cur?.preferredDeviceName ?: validSN
        )
        explicitPairingNewKeyData = keyData
        explicitPairingNewKeyHex = validHex
        explicitPairingSN = validSN
        shouldStayConnected = true
        isManualScanOnly = false
        reconnectAttempt = 0
        reconnectRunnable?.let { mainHandler.removeCallbacks(it) }
        _state.value = _state.value.copy(
            isWaitingForPButton = false,
            pairingNotice = "正在连接车辆并发起 0x5C 配对，请稍候…"
        )
        onLog?.invoke("用户已确认发起显式 0x5C 按 P 键配对：SN=$validSN")

        if (gatt != null && writeChar != null && notifyChar != null) {
            beginV2Handshake(gatt!!)
        } else {
            cleanupActiveLink()
            attemptConnect(tempCreds)
        }
    }

    @SuppressLint("MissingPermission")
    fun disconnect() {
        shouldStayConnected = false
        pendingWakeMode = null
        reconnectRunnable?.let { mainHandler.removeCallbacks(it) }
        handshakeTimeoutRunnable?.let { mainHandler.removeCallbacks(it) }
        projectionRetryRunnable?.let { mainHandler.removeCallbacks(it) }
        stopPollTimer()
        stopScan()
        cleanupActiveLink()
        val hasCreds = _state.value.credentials?.isConfigured == true
        _state.value = _state.value.copy(
            connectionState = if (hasCreds) ConnectionState.Idle else ConnectionState.Unconfigured,
            projectionState = NinebotTFTProjectionState.Idle
        )
    }

    fun requestProjectionStart(mode: NinebotTFTProjectionMode, allowAfterDashboardExit: Boolean = true) {
        val creds = _state.value.credentials
        if (creds == null || !creds.isConfigured) {
            _state.value = _state.value.copy(
                projectionState = NinebotTFTProjectionState.Fallback("未配置离线蓝牙凭证，将保持纯 UDP 推流")
            )
            return
        }
        if (allowAfterDashboardExit) dashboardExitedThisSession = false
        if (dashboardExitedThisSession) {
            onLog?.invoke("本轮车机端已手动退屏，不再重复发送 0x23:0x71 开屏")
            return
        }
        pendingWakeMode = mode
        activeProjectionMode = mode
        projectionAttempt = 0
        keepaliveReplyCount = 0

        if (handshakePhase == HandshakePhase.READY) {
            sendProjectionStartAttempt(mode)
        } else {
            onLog?.invoke("请求自动蓝牙开屏（${mode.shortName}）：正在连接并认证车辆蓝牙…")
            shouldStayConnected = true
            if (gatt == null) attemptConnect(creds)
        }
    }

    fun requestProjectionStop() {
        pendingWakeMode = null
        projectionRetryRunnable?.let { mainHandler.removeCallbacks(it) }
        val activeSession = session
        if (handshakePhase != HandshakePhase.READY || activeSession == null) {
            _state.value = _state.value.copy(projectionState = NinebotTFTProjectionState.Idle)
            return
        }
        runCatching {
            val wire = activeSession.makeTFTProjectionFrame(command = NinebotTFTProjectionCommand.Stop).wire
            enqueueWrite(wire)
            _state.value = _state.value.copy(projectionState = NinebotTFTProjectionState.Stopping)
            onLog?.invoke("TX TFT 0x23:0x71 优雅退屏 (idx=0x00 data=00)")
            mainHandler.postDelayed({
                if (_state.value.projectionState == NinebotTFTProjectionState.Stopping) {
                    _state.value = _state.value.copy(projectionState = NinebotTFTProjectionState.Idle)
                }
            }, 1200L)
        }.onFailure { e ->
            onLog?.invoke("发送优雅退屏失败：${e.localizedMessage}")
            _state.value = _state.value.copy(projectionState = NinebotTFTProjectionState.Idle)
        }
    }

    @SuppressLint("MissingPermission")
    private fun attemptConnect(creds: NinebotBLECredentials) {
        if (!hasBlePermissions()) {
            _state.value = _state.value.copy(connectionState = ConnectionState.Error("请授予蓝牙权限"))
            return
        }
        val bt = adapter
        if (bt == null || !bt.isEnabled) {
            _state.value = _state.value.copy(connectionState = ConnectionState.Error("请先在系统设置开启蓝牙"))
            return
        }
        if (gatt != null) return

        val addr = creds.preferredDeviceAddress
        if (!addr.isNullOrEmpty() && BluetoothAdapter.checkBluetoothAddress(addr)) {
            val device = bt.getRemoteDevice(addr)
            connectDevice(device, creds.effectiveBLEName)
            return
        }

        _state.value = _state.value.copy(connectionState = ConnectionState.Scanning, isScanning = true)
        val filter = ScanFilter.Builder().setServiceUuid(ParcelUuid(NUS_SERVICE_UUID)).build()
        val settings = ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY).build()
        runCatching { bt.bluetoothLeScanner?.startScan(listOf(filter), settings, scanCallback) }
        onLog?.invoke("正在扫描九号车辆蓝牙（目标 SN/名称：${creds.effectiveBLEName}）…")
        scanStopRunnable?.let { mainHandler.removeCallbacks(it) }
        val stopR = Runnable {
            stopScan()
            if (shouldStayConnected && gatt == null) {
                _state.value = _state.value.copy(connectionState = ConnectionState.Idle)
                scheduleReconnect()
            }
        }
        scanStopRunnable = stopR
        mainHandler.postDelayed(stopR, 15_000L)
    }

    @SuppressLint("MissingPermission")
    private fun connectDevice(device: BluetoothDevice, displayName: String) {
        stopScan()
        serviceDiscoveryStarted = false
        _state.value = _state.value.copy(connectionState = ConnectionState.Connecting(displayName))
        onLog?.invoke("正在连接九号蓝牙：$displayName")
        val newGatt = device.connectGatt(appContext, false, gattCallback, BluetoothDevice.TRANSPORT_LE)
        gatt = newGatt
        armConnectWatchdog(newGatt)
    }

    private fun armConnectWatchdog(targetGatt: BluetoothGatt) {
        connectWatchdogRunnable?.let { mainHandler.removeCallbacks(it) }
        val r = Runnable {
            if (gatt === targetGatt && handshakePhase == HandshakePhase.NONE) {
                onLog?.invoke("九号蓝牙建链/服务发现超时，准备断开重连")
                cleanupActiveLink()
                if (shouldStayConnected) {
                    _state.value = _state.value.copy(connectionState = ConnectionState.Idle)
                    scheduleReconnect()
                }
            }
        }
        connectWatchdogRunnable = r
        mainHandler.postDelayed(r, 12_000L)
    }

    @SuppressLint("MissingPermission")
    private fun startServiceDiscoveryIfNeeded(targetGatt: BluetoothGatt) {
        if (targetGatt !== gatt || serviceDiscoveryStarted) return
        serviceDiscoveryStarted = true
        mtuDiscoveryFallbackRunnable?.let { mainHandler.removeCallbacks(it) }
        mtuDiscoveryFallbackRunnable = null
        if (!targetGatt.discoverServices()) {
            onLog?.invoke("九号蓝牙发起服务发现失败，准备重试")
            cleanupActiveLink()
            if (shouldStayConnected) {
                _state.value = _state.value.copy(connectionState = ConnectionState.Idle)
                scheduleReconnect()
            }
        }
    }

    @SuppressLint("MissingPermission")
    private fun beginV2Handshake(activeGatt: BluetoothGatt) {
        val isExplicit = explicitPairingNewKeyData != null
        val creds = _state.value.credentials
        val effectiveSN: String
        val effectiveKey: ByteArray
        val fallbackName: String
        if (isExplicit && explicitPairingNewKeyData != null && explicitPairingSN != null) {
            effectiveSN = explicitPairingSN!!
            effectiveKey = explicitPairingNewKeyData!!
            fallbackName = creds?.effectiveBLEName ?: effectiveSN
        } else if (creds != null && creds.bleKeyData != null) {
            effectiveSN = creds.sn
            effectiveKey = creds.bleKeyData!!
            fallbackName = creds.effectiveBLEName
        } else {
            _state.value = _state.value.copy(connectionState = ConnectionState.Unconfigured)
            return
        }

        val bleName = activeGatt.device.name?.trim()?.takeIf { it.isNotEmpty() } ?: fallbackName
        runCatching {
            val s = NinebotV2ReadOnlySession(bleName, effectiveSN, effectiveKey)
            session = s
            accumulator.reset()
            handshakePhase = HandshakePhase.WAITING_PRE_COMM
            _state.value = _state.value.copy(connectionState = ConnectionState.Authenticating(bleName))
            val preCommWire = s.makePreCommChallenge()
            enqueueWrite(preCommWire)
            onLog?.invoke("已发送 V2 0x5B 预通信握手帧（BLE名=$bleName${if (isExplicit) " · 显式配对模式" else ""}）")
            scheduleHandshakeTimeout(4500L)
        }.onFailure { e ->
            _state.value = _state.value.copy(connectionState = ConnectionState.Error("握手初始化失败：${e.localizedMessage}"))
            onLog?.invoke("V2 握手初始化失败：${e.localizedMessage}")
        }
    }

    private fun scheduleHandshakeTimeout(ms: Long) {
        handshakeTimeoutRunnable?.let { mainHandler.removeCallbacks(it) }
        val r = Runnable {
            if (handshakePhase !in listOf(HandshakePhase.WAITING_PRE_COMM, HandshakePhase.WAITING_SET_PASSWORD, HandshakePhase.WAITING_AUTH)) {
                return@Runnable
            }
            val wasPairing = handshakePhase == HandshakePhase.WAITING_SET_PASSWORD
            val wasWaitingAuth = handshakePhase == HandshakePhase.WAITING_AUTH
            explicitPairingNewKeyData = null
            _state.value = _state.value.copy(isWaitingForPButton = false)
            when {
                wasPairing -> {
                    _state.value = _state.value.copy(pairingNotice = "等待按车把 P 键超时，请重试配对")
                    onLog?.invoke("0x5C 按 P 键配对等待超时")
                }
                wasWaitingAuth -> {
                    consecutiveAuthTimeouts += 1
                    if (consecutiveAuthTimeouts >= maxConsecutiveAuthTimeouts) {
                        shouldStayConnected = false
                        _state.value = _state.value.copy(
                            authTimeoutHalted = true,
                            connectionState = ConnectionState.Error("车端连续无应答，密钥可能已失效，已暂停自动重连")
                        )
                        onLog?.invoke("⚠️ 0x5D 认证连续 $consecutiveAuthTimeouts 次无应答，已暂停自动重连")
                    } else {
                        onLog?.invoke("V2 0x5D 认证超时（$consecutiveAuthTimeouts/$maxConsecutiveAuthTimeouts），准备断开重连")
                    }
                }
                else -> onLog?.invoke("V2 蓝牙握手超时，准备断开重连")
            }
            cleanupActiveLink()
            if (shouldStayConnected) scheduleReconnect()
        }
        handshakeTimeoutRunnable = r
        mainHandler.postDelayed(r, ms)
    }

    @SuppressLint("MissingPermission")
    private fun handleIncomingFrame(frame: ByteArray) {
        val activeSession = session ?: return
        when (handshakePhase) {
            HandshakePhase.WAITING_PRE_COMM -> {
                val newKey = explicitPairingNewKeyData
                if (newKey != null) {
                    runCatching {
                        val (setWire, discoveredSN) = activeSession.handlePreCommResponseForExplicitPairing(frame, newKey)
                        explicitPairingSN = discoveredSN
                        handshakePhase = HandshakePhase.WAITING_SET_PASSWORD
                        enqueueWrite(setWire)
                        _state.value = _state.value.copy(pairingNotice = "已下发新密钥（0x5C），等待车机进入配对状态…")
                        onLog?.invoke("收到 0x5B 应答（SN=$discoveredSN），已发送 0x5C SET_PWD，等待车机就绪…")
                        scheduleHandshakeTimeout(60_000L)
                    }.onFailure { e ->
                        handshakeTimeoutRunnable?.let { mainHandler.removeCallbacks(it) }
                        explicitPairingNewKeyData = null
                        _state.value = _state.value.copy(
                            isWaitingForPButton = false,
                            pairingNotice = "0x5B 预通信失败：${e.localizedMessage}",
                            connectionState = ConnectionState.Error(e.localizedMessage ?: "0x5B 失败")
                        )
                        cleanupActiveLink()
                    }
                    return
                }

                runCatching {
                    val authWire = activeSession.handlePreCommResponse(frame)
                    handshakePhase = HandshakePhase.WAITING_AUTH
                    enqueueWrite(authWire)
                    onLog?.invoke("收到 0x5B 应答，已发送 0x5D 认证帧（${activeSession.lastAuthDiagnosticSummary.orEmpty()}）")
                    scheduleHandshakeTimeout(4000L)
                }.onFailure { e ->
                    handshakeTimeoutRunnable?.let { mainHandler.removeCallbacks(it) }
                    _state.value = _state.value.copy(connectionState = ConnectionState.Error(e.localizedMessage ?: "0x5B 失败"))
                    onLog?.invoke("0x5B 预通信失败：${e.localizedMessage}")
                    cleanupActiveLink()
                }
            }

            HandshakePhase.WAITING_SET_PASSWORD -> {
                val newKey = explicitPairingNewKeyData
                val newHex = explicitPairingNewKeyHex
                if (newKey == null || newHex == null) {
                    handshakePhase = HandshakePhase.NONE
                    return
                }
                runCatching {
                    when (val step = activeSession.handleSetPasswordResponse(frame, newKey)) {
                        NinebotV2ReadOnlySession.SetPasswordStepResult.WaitingButtonPress -> {
                            _state.value = _state.value.copy(
                                isWaitingForPButton = true,
                                pairingNotice = "车机已就绪！请现在短按车把上的 P 键确认配对"
                            )
                            onLog?.invoke("收到 0x5C idx=0，车机已进入配对状态，请短按车上 P 键！")
                        }
                        is NinebotV2ReadOnlySession.SetPasswordStepResult.Confirmed -> {
                            val finalSN = explicitPairingSN ?: _state.value.credentials?.sn ?: "NINEBOT"
                            val saved = NinebotBLECredentials(
                                sn = finalSN,
                                bleKeyHex = newHex,
                                preferredDeviceAddress = gatt?.device?.address ?: _state.value.credentials?.preferredDeviceAddress,
                                preferredDeviceName = gatt?.device?.name ?: _state.value.credentials?.preferredDeviceName ?: finalSN
                            )
                            storage.saveNinebotCredentials(saved)
                            explicitPairingNewKeyData = null
                            explicitPairingNewKeyHex = null
                            handshakePhase = HandshakePhase.WAITING_AUTH
                            enqueueWrite(step.authWire)
                            _state.value = _state.value.copy(
                                credentials = saved,
                                isWaitingForPButton = false,
                                pairingNotice = "车端已确认配对，正在完成 0x5D 认证…"
                            )
                            onLog?.invoke("✅ 车端确认 0x5C 配对成功！新凭证已加密保存，正在发送 0x5D 认证…")
                            scheduleHandshakeTimeout(5000L)
                        }
                    }
                }.onFailure { e ->
                    handshakeTimeoutRunnable?.let { mainHandler.removeCallbacks(it) }
                    explicitPairingNewKeyData = null
                    _state.value = _state.value.copy(
                        isWaitingForPButton = false,
                        pairingNotice = "0x5C 配对失败：${e.localizedMessage}",
                        connectionState = ConnectionState.Error(e.localizedMessage ?: "0x5C 失败")
                    )
                    cleanupActiveLink()
                }
            }

            HandshakePhase.WAITING_AUTH -> {
                runCatching {
                    val info = activeSession.handleAuthResponse(frame)
                    handshakeTimeoutRunnable?.let { mainHandler.removeCallbacks(it) }
                    handshakePhase = HandshakePhase.READY
                    reconnectAttempt = 0
                    consecutiveAuthTimeouts = 0
                    val notice = if (_state.value.pairingNotice != null) "✅ 认证成功（SN=${info.sn}），已可自动蓝牙开屏" else null
                    _state.value = _state.value.copy(
                        authTimeoutHalted = false,
                        isWaitingForPButton = false,
                        connectionState = ConnectionState.Authenticated(info.sn),
                        pairingNotice = notice
                    )
                    onLog?.invoke("✅ 九号蓝牙 V2 认证通过！SN=${info.sn}（${info.diagnosticSummary}）")
                    startPollTimer()
                    val wakeMode = pendingWakeMode
                    if (wakeMode != null && !dashboardExitedThisSession) {
                        sendProjectionStartAttempt(wakeMode)
                    }
                }.onFailure { e ->
                    handshakeTimeoutRunnable?.let { mainHandler.removeCallbacks(it) }
                    shouldStayConnected = false
                    _state.value = _state.value.copy(
                        connectionState = ConnectionState.Error(e.localizedMessage ?: "0x5D 认证被拒"),
                        pairingNotice = "❌ 认证被拒：${e.localizedMessage}"
                    )
                    onLog?.invoke("0x5D 认证失败：${e.localizedMessage}")
                    cleanupActiveLink()
                }
            }

            HandshakePhase.READY -> {
                val resp = runCatching { activeSession.parseEncryptedResponse(frame) }.getOrNull() ?: return
                if (resp.sourceBoard == NinebotVehicleBLEConstants.TFT_BOARD && resp.command == 0x71) {
                    handleTFTResponse(resp)
                    return
                }
                if (resp.sourceBoard == NinebotVehicleBLEConstants.DIS_BOARD &&
                    resp.command == 0x04 &&
                    resp.register == NinebotVehicleBLEConstants.SPEED_REGISTER
                ) {
                    val kmh = NinebotRegisterResponse.decodeSpeedKmh(resp.payload)
                    if (kmh != null) {
                        val now = uptimeSec()
                        rawLiveVehicleSpeedKmh = kmh
                        lastSpeedUptime = now
                        isSpeedQueryInFlight = false
                        val prevUi = _state.value.liveVehicleSpeedKmh
                        val shouldPublishUi = prevUi == null || (kotlin.math.abs(prevUi - kmh) >= 0.05 && (now - lastPublishedSpeedUptime) >= 0.25)
                        if (shouldPublishUi) {
                            lastPublishedSpeedUptime = now
                            _state.value = _state.value.copy(liveVehicleSpeedKmh = kmh)
                        }
                        onSpeedUpdate?.invoke(kmh, now)
                        scheduleNextSpeedQuery(now)
                    }
                }
                if (resp.sourceBoard == NinebotVehicleBLEConstants.DIS_BOARD &&
                    resp.command == 0x04 &&
                    resp.register == NinebotVehicleBLEConstants.TRIP_DISTANCE_REGISTER
                ) {
                    val tripKm = NinebotRegisterResponse.decodeTripDistanceKm(resp.payload)
                    if (tripKm != null) {
                        lastTripDistanceUptime = uptimeSec()
                        if (_state.value.liveVehicleTripDistanceKm != tripKm) {
                            _state.value = _state.value.copy(liveVehicleTripDistanceKm = tripKm)
                        }
                    }
                }
                if (resp.sourceBoard == NinebotVehicleBLEConstants.BLE_BOARD &&
                    resp.command == 0x04 &&
                    resp.register == NinebotVehicleBLEConstants.TIRE_PRESSURE_REGISTER
                ) {
                    val tp = TirePressureReading.decode(resp.payload)
                    if (tp != null && tp.hasSamples) {
                        lastTirePressureUptime = uptimeSec()
                        if (_state.value.liveTirePressure != tp) {
                            _state.value = _state.value.copy(liveTirePressure = tp)
                        }
                    }
                }
                // 只读原厂氮气状态应答：DIS 0x01:0x5E（2 字节：low=nos_value 0..100, high=nos_open 0/1）
                if (resp.sourceBoard == NinebotVehicleBLEConstants.DIS_BOARD &&
                    resp.command == 0x04 &&
                    resp.register == NinebotVehicleBLEConstants.NOS_REGISTER
                ) {
                    val nos = NinebotRegisterResponse.decodeFactoryNos(resp.payload)
                    if (nos != null) {
                        val now = uptimeSec()
                        if (_state.value.liveFactoryNos != nos) {
                            _state.value = _state.value.copy(liveFactoryNos = nos)
                        }
                        lastFactoryNosUptime = now
                        if (nos.isOpen || nos.percent > 0) {
                            consecutiveZeroNosReads = 0
                            if (!loggedFactoryNosDetected) {
                                loggedFactoryNosDetected = true
                                onLog?.invoke("检测到九号原厂氮气（0x01:0x5E）：余量 ${nos.percent}% / ${if (nos.isOpen) "已就绪" else "关闭"}")
                            }
                        } else {
                            consecutiveZeroNosReads = min(consecutiveZeroNosReads + 1, 100)
                        }
                    }
                }
            }

            HandshakePhase.NONE -> Unit
        }
    }

    private fun sendProjectionStartAttempt(mode: NinebotTFTProjectionMode) {
        val activeSession = session ?: return
        if (handshakePhase != HandshakePhase.READY) return
        projectionRetryRunnable?.let { mainHandler.removeCallbacks(it) }
        projectionAttempt += 1
        _state.value = _state.value.copy(
            projectionState = NinebotTFTProjectionState.Starting(mode, projectionAttempt, maxProjectionAttempts)
        )
        runCatching {
            val wire = activeSession.makeTFTProjectionFrame(command = NinebotTFTProjectionCommand.Start(mode)).wire
            enqueueWrite(wire)
            onLog?.invoke("TX TFT 0x23:0x71 ${NinebotTFTProjectionCommand.Start(mode).logDescription}（第 $projectionAttempt/$maxProjectionAttempts 次）")
            val r = Runnable {
                val cur = _state.value.projectionState
                if (cur is NinebotTFTProjectionState.Starting) {
                    if (projectionAttempt < maxProjectionAttempts && !dashboardExitedThisSession) {
                        sendProjectionStartAttempt(cur.mode)
                    } else {
                        _state.value = _state.value.copy(
                            projectionState = NinebotTFTProjectionState.Fallback("开屏无应答，已保持纯 UDP 推流（可试切兼容 0x02 模式）")
                        )
                        onLog?.invoke("⚠️ TFT 0x23:0x71 开屏 $maxProjectionAttempts 次无应答，已回退纯 UDP")
                    }
                }
            }
            projectionRetryRunnable = r
            mainHandler.postDelayed(r, 1800L)
        }.onFailure { e ->
            _state.value = _state.value.copy(
                projectionState = NinebotTFTProjectionState.Fallback("开屏指令发送失败：${e.localizedMessage}")
            )
        }
    }

    private fun handleTFTResponse(resp: NinebotRegisterResponse) {
        val activeSession = session ?: return
        when (resp.register) {
            0x00 -> {
                projectionRetryRunnable?.let { mainHandler.removeCallbacks(it) }
                if (_state.value.projectionState == NinebotTFTProjectionState.Stopping) {
                    _state.value = _state.value.copy(projectionState = NinebotTFTProjectionState.Idle)
                    onLog?.invoke("✅ 收到 0x23:0x71 优雅退屏确认")
                } else {
                    val mode = activeProjectionMode ?: NinebotTFTProjectionMode.SIMPLE_NAVI
                    pendingWakeMode = null
                    _state.value = _state.value.copy(projectionState = NinebotTFTProjectionState.Active(mode, keepaliveReplyCount))
                    onLog?.invoke("✅ 收到 0x23:0x71 开屏成功应答！仪表已切入投屏画面")
                }
            }
            0x30 -> {
                if (dashboardExitedThisSession) return
                runCatching {
                    val wire = activeSession.makeTFTProjectionFrame(command = NinebotTFTProjectionCommand.KeepaliveReply).wire
                    enqueueWrite(wire)
                    keepaliveReplyCount += 1
                    val mode = activeProjectionMode ?: NinebotTFTProjectionMode.SIMPLE_NAVI
                    _state.value = _state.value.copy(projectionState = NinebotTFTProjectionState.Active(mode, keepaliveReplyCount))
                }
            }
            0xFF -> {
                val alreadyExited = dashboardExitedThisSession
                projectionRetryRunnable?.let { mainHandler.removeCallbacks(it) }
                dashboardExitedThisSession = true
                pendingWakeMode = null
                _state.value = _state.value.copy(projectionState = NinebotTFTProjectionState.DashboardExited)
                runCatching {
                    val wire = activeSession.makeTFTProjectionFrame(command = NinebotTFTProjectionCommand.ExitAck).wire
                    enqueueWrite(wire)
                }
                val now = uptimeSec()
                if (!alreadyExited || (now - lastDashExitLogUptime) >= 2.0) {
                    lastDashExitLogUptime = now
                    onLog?.invoke("收到仪表端主动退屏通知 (0x71/0xFF)，已回复确认 ACK")
                }
                if (!alreadyExited) {
                    onDashboardRequestedStop?.invoke()
                }
            }
        }
    }

    private fun startPollTimer() {
        stopPollTimer()
        val now = uptimeSec()
        isSpeedQueryInFlight = false
        lastSpeedQuerySentUptime = 0.0
        lastTripQuerySentUptime = now - 4.0
        lastTireQuerySentUptime = now - 9.2
        lastNosQuerySentUptime = 0.0
        consecutiveZeroNosReads = 0
        loggedFactoryNosDetected = false
        pollWatchdogRunning = true
        mainHandler.postDelayed(pollWatchdogRunnable, 120L)
    }

    private fun stopPollTimer() {
        pollWatchdogRunning = false
        mainHandler.removeCallbacks(pollWatchdogRunnable)
        nextSpeedQueryRunnable?.let { mainHandler.removeCallbacks(it) }
        nextSpeedQueryRunnable = null
        isSpeedQueryInFlight = false
    }

    private fun scheduleNextSpeedQuery(now: Double) {
        if (handshakePhase != HandshakePhase.READY) return
        nextSpeedQueryRunnable?.let { mainHandler.removeCallbacks(it) }
        val elapsed = now - lastSpeedQuerySentUptime
        val delayMs = max(0L, ((MIN_SPEED_POLL_INTERVAL_SEC - elapsed) * 1000.0).toLong())
        if (delayMs <= 4L) {
            sendSpeedQueryIfReady(now)
            return
        }
        val r = Runnable { sendSpeedQueryIfReady(uptimeSec()) }
        nextSpeedQueryRunnable = r
        mainHandler.postDelayed(r, delayMs)
    }

    private fun pollWatchdogTick() {
        val activeSession = session ?: return
        if (handshakePhase != HandshakePhase.READY) return
        if (_state.value.projectionState is NinebotTFTProjectionState.Starting) return
        val now = uptimeSec()

        if (isSpeedQueryInFlight && (now - lastSpeedQuerySentUptime) >= SPEED_WATCHDOG_TIMEOUT_SEC) {
            isSpeedQueryInFlight = false
        }

        sendSpeedQueryIfReady(now)

        // 原厂氮气（DIS 0x01:0x5E）：支持车型 0.42s（~2.4Hz）轮询，无氮气车型连续 6 次读到 0x0000 自动降频至 5.0s
        val nosInterval = if (!loggedFactoryNosDetected && consecutiveZeroNosReads >= 6) 5.0 else 0.42
        if (nitroPollingEnabled && (lastNosQuerySentUptime == 0.0 || (now - lastNosQuerySentUptime) >= nosInterval)) {
            lastNosQuerySentUptime = now
            runCatching {
                val wire = activeSession.makeReadRegisterFrame(
                    NinebotVehicleBLEConstants.DIS_BOARD,
                    NinebotVehicleBLEConstants.NOS_REGISTER,
                    2
                ).wire
                enqueueWrite(wire)
            }
        } else if (tirePressureEnabled && (now - lastTireQuerySentUptime) >= 10.0) {
            lastTireQuerySentUptime = now
            runCatching {
                val wire = activeSession.makeReadRegisterFrame(
                    NinebotVehicleBLEConstants.BLE_BOARD,
                    NinebotVehicleBLEConstants.TIRE_PRESSURE_REGISTER,
                    TirePressureReading.PAYLOAD_LENGTH
                ).wire
                enqueueWrite(wire)
            }
        } else if ((now - lastTripQuerySentUptime) >= 5.0) {
            lastTripQuerySentUptime = now
            runCatching {
                val wire = activeSession.makeReadRegisterFrame(
                    NinebotVehicleBLEConstants.DIS_BOARD,
                    NinebotVehicleBLEConstants.TRIP_DISTANCE_REGISTER,
                    2
                ).wire
                enqueueWrite(wire)
            }
        }
    }

    private fun sendSpeedQueryIfReady(now: Double) {
        val activeSession = session ?: return
        if (handshakePhase != HandshakePhase.READY) return
        if (_state.value.projectionState is NinebotTFTProjectionState.Starting) return
        if (isSpeedQueryInFlight) return
        if ((now - lastSpeedQuerySentUptime) < MIN_SPEED_POLL_INTERVAL_SEC - 0.004) return
        runCatching {
            val wire = activeSession.makeReadRegisterFrame(
                NinebotVehicleBLEConstants.DIS_BOARD,
                NinebotVehicleBLEConstants.SPEED_REGISTER,
                2
            ).wire
            isSpeedQueryInFlight = true
            lastSpeedQuerySentUptime = now
            enqueueWrite(wire)
        }
    }

    private fun enqueueWrite(frame: ByteArray) {
        val chunkLen = max(20, currentMtuPayload)
        var offset = 0
        while (offset < frame.size) {
            val end = min(offset + chunkLen, frame.size)
            while (writeQueue.size >= 24) writeQueue.removeFirst()
            writeQueue.addLast(frame.copyOfRange(offset, end))
            offset = end
        }
        pumpWriteQueue()
    }

    @SuppressLint("MissingPermission")
    private fun pumpWriteQueue() {
        val activeGatt = gatt ?: return
        val ch = writeChar ?: return
        if (isWriting || writeQueue.isEmpty()) return
        val chunk = writeQueue.first()
        val writeType = if ((ch.properties and BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE) != 0) {
            BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE
        } else {
            BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
        }
        isWriting = true
        val ok = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            activeGatt.writeCharacteristic(ch, chunk, writeType) == BluetoothGatt.GATT_SUCCESS
        } else {
            @Suppress("DEPRECATION")
            ch.writeType = writeType
            @Suppress("DEPRECATION")
            ch.value = chunk
            @Suppress("DEPRECATION")
            activeGatt.writeCharacteristic(ch)
        }
        if (ok) {
            writeQueue.removeFirst()
            writeRetryCount = 0
            writeWatchdogRunnable?.let { mainHandler.removeCallbacks(it) }
            val wd = Runnable {
                if (isWriting && gatt === activeGatt) {
                    isWriting = false
                    pumpWriteQueue()
                }
            }
            writeWatchdogRunnable = wd
            mainHandler.postDelayed(wd, 400L)
        } else {
            isWriting = false
            writeRetryCount += 1
            if (writeRetryCount <= 3) {
                mainHandler.postDelayed({ pumpWriteQueue() }, 25L)
            } else {
                writeRetryCount = 0
                writeQueue.removeFirstOrNull()
                if (writeQueue.isNotEmpty()) {
                    mainHandler.postDelayed({ pumpWriteQueue() }, 25L)
                }
            }
        }
    }

    @SuppressLint("MissingPermission")
    private fun cleanupActiveLink() {
        stopPollTimer()
        mtuDiscoveryFallbackRunnable?.let { mainHandler.removeCallbacks(it) }
        mtuDiscoveryFallbackRunnable = null
        connectWatchdogRunnable?.let { mainHandler.removeCallbacks(it) }
        connectWatchdogRunnable = null
        writeWatchdogRunnable?.let { mainHandler.removeCallbacks(it) }
        writeWatchdogRunnable = null
        serviceDiscoveryStarted = false
        writeRetryCount = 0
        writeQueue.clear()
        isWriting = false
        runCatching {
            gatt?.disconnect()
            gatt?.close()
        }
        gatt = null
        writeChar = null
        notifyChar = null
        session = null
        handshakePhase = HandshakePhase.NONE
        accumulator.reset()
        rawLiveVehicleSpeedKmh = null
        lastSpeedUptime = 0.0
        lastPublishedSpeedUptime = 0.0
        lastTripDistanceUptime = 0.0
        lastTirePressureUptime = 0.0
        lastFactoryNosUptime = 0.0
        lastSpeedQuerySentUptime = 0.0
        lastTripQuerySentUptime = 0.0
        lastTireQuerySentUptime = 0.0
        lastNosQuerySentUptime = 0.0
        consecutiveZeroNosReads = 0
        loggedFactoryNosDetected = false
        _state.value = _state.value.copy(
            liveVehicleSpeedKmh = null,
            liveVehicleTripDistanceKm = null,
            liveTirePressure = null,
            liveFactoryNos = null
        )
    }

    private fun scheduleReconnect() {
        val creds = _state.value.credentials
        if (!shouldStayConnected || creds == null || !creds.isConfigured) return
        reconnectRunnable?.let { mainHandler.removeCallbacks(it) }
        val delaySec = min(15.0, 2.0.pow(min(reconnectAttempt, 4).toDouble()))
        reconnectAttempt += 1
        val r = Runnable { attemptConnect(creds) }
        reconnectRunnable = r
        mainHandler.postDelayed(r, (delaySec * 1000.0).toLong())
    }

    private val scanCallback = object : ScanCallback() {
        @SuppressLint("MissingPermission")
        override fun onScanResult(callbackType: Int, result: ScanResult) {
            val device = result.device ?: return
            val name = result.scanRecord?.deviceName ?: device.name ?: "未命名(${device.address.takeLast(5)})"
            val hasNUS = result.scanRecord?.serviceUuids?.any { it.uuid == NUS_SERVICE_UUID } == true
            mainHandler.post {
                val item = DiscoveredVehicle(device.address, name, result.rssi, hasNUS)
                val list = _state.value.discoveredVehicles.toMutableList()
                val idx = list.indexOfFirst { it.address == item.address }
                if (idx >= 0) list[idx] = item else list.add(item)
                list.sortByDescending { it.rssi }
                _state.value = _state.value.copy(discoveredVehicles = list)

                val creds = _state.value.credentials
                if (!isManualScanOnly && shouldStayConnected && gatt == null && creds != null) {
                    val target = creds.effectiveBLEName.uppercase(Locale.US)
                    val snTarget = creds.sn.uppercase(Locale.US)
                    val upperName = name.uppercase(Locale.US)
                    if (upperName.contains(target) || upperName.contains(snTarget)) {
                        bindDiscoveredVehicle(item)
                        connectDevice(device, name)
                    }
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
                    runCatching { g.requestConnectionPriority(BluetoothGatt.CONNECTION_PRIORITY_HIGH) }
                    serviceDiscoveryStarted = false
                    val mtuRequested = runCatching { g.requestMtu(247) }.getOrDefault(false)
                    if (mtuRequested) {
                        val fallback = Runnable { startServiceDiscoveryIfNeeded(g) }
                        mtuDiscoveryFallbackRunnable = fallback
                        mainHandler.postDelayed(fallback, 600L)
                    } else {
                        startServiceDiscoveryIfNeeded(g)
                    }
                } else {
                    handshakeTimeoutRunnable?.let { mainHandler.removeCallbacks(it) }
                    cleanupActiveLink()
                    if (shouldStayConnected) {
                        _state.value = _state.value.copy(connectionState = ConnectionState.Idle)
                        scheduleReconnect()
                    }
                }
            }
        }

        override fun onMtuChanged(g: BluetoothGatt, mtu: Int, status: Int) {
            mainHandler.post {
                if (g !== gatt) return@post
                if (status == BluetoothGatt.GATT_SUCCESS && mtu >= 23) {
                    currentMtuPayload = max(20, mtu - 3)
                }
                startServiceDiscoveryIfNeeded(g)
            }
        }

        @SuppressLint("MissingPermission")
        override fun onServicesDiscovered(g: BluetoothGatt, status: Int) {
            mainHandler.post {
                if (g !== gatt) return@post
                if (status != BluetoothGatt.GATT_SUCCESS) {
                    onLog?.invoke("九号蓝牙服务发现失败（status=$status），准备重连")
                    cleanupActiveLink()
                    if (shouldStayConnected) {
                        _state.value = _state.value.copy(connectionState = ConnectionState.Idle)
                        scheduleReconnect()
                    }
                    return@post
                }
                val nus = g.getService(NUS_SERVICE_UUID) ?: run {
                    onLog?.invoke("未发现九号 NUS 服务通道")
                    cleanupActiveLink()
                    if (shouldStayConnected) {
                        _state.value = _state.value.copy(connectionState = ConnectionState.Idle)
                        scheduleReconnect()
                    }
                    return@post
                }
                writeChar = nus.getCharacteristic(NUS_WRITE_CHAR_UUID)
                notifyChar = nus.getCharacteristic(NUS_NOTIFY_CHAR_UUID)
                val nChar = notifyChar
                if (nChar == null || writeChar == null) {
                    onLog?.invoke("九号 NUS 读写特征不完整，准备重连")
                    cleanupActiveLink()
                    if (shouldStayConnected) {
                        _state.value = _state.value.copy(connectionState = ConnectionState.Idle)
                        scheduleReconnect()
                    }
                    return@post
                }
                g.setCharacteristicNotification(nChar, true)
                val cccd = nChar.getDescriptor(CCCD_UUID)
                if (cccd != null) {
                    val cccdOk = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        g.writeDescriptor(cccd, BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE) == BluetoothGatt.GATT_SUCCESS
                    } else {
                        @Suppress("DEPRECATION")
                        cccd.value = BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
                        @Suppress("DEPRECATION")
                        g.writeDescriptor(cccd)
                    }
                    if (!cccdOk) {
                        onLog?.invoke("九号 NUS 通知订阅写入失败，准备重连")
                        cleanupActiveLink()
                        if (shouldStayConnected) {
                            _state.value = _state.value.copy(connectionState = ConnectionState.Idle)
                            scheduleReconnect()
                        }
                    }
                } else {
                    connectWatchdogRunnable?.let { mainHandler.removeCallbacks(it) }
                    connectWatchdogRunnable = null
                    beginV2Handshake(g)
                }
            }
        }

        override fun onDescriptorWrite(g: BluetoothGatt, descriptor: BluetoothGattDescriptor, status: Int) {
            mainHandler.post {
                if (g !== gatt) return@post
                connectWatchdogRunnable?.let { mainHandler.removeCallbacks(it) }
                connectWatchdogRunnable = null
                if (status == BluetoothGatt.GATT_SUCCESS) {
                    beginV2Handshake(g)
                } else {
                    onLog?.invoke("九号 NUS 通知订阅回调失败（status=$status），准备重连")
                    cleanupActiveLink()
                    if (shouldStayConnected) {
                        _state.value = _state.value.copy(connectionState = ConnectionState.Idle)
                        scheduleReconnect()
                    }
                }
            }
        }

        override fun onCharacteristicWrite(g: BluetoothGatt, characteristic: BluetoothGattCharacteristic, status: Int) {
            mainHandler.post {
                if (g !== gatt) return@post
                writeWatchdogRunnable?.let { mainHandler.removeCallbacks(it) }
                writeWatchdogRunnable = null
                isWriting = false
                pumpWriteQueue()
            }
        }

        override fun onCharacteristicChanged(g: BluetoothGatt, characteristic: BluetoothGattCharacteristic, value: ByteArray) {
            onNotifyBytes(g, value)
        }

        @Deprecated("Legacy API < 33")
        override fun onCharacteristicChanged(g: BluetoothGatt, characteristic: BluetoothGattCharacteristic) {
            @Suppress("DEPRECATION")
            val value = characteristic.value?.copyOf() ?: return
            onNotifyBytes(g, value)
        }

        private fun onNotifyBytes(g: BluetoothGatt, value: ByteArray) {
            mainHandler.post {
                if (g !== gatt) return@post
                for (frame in accumulator.feed(value)) {
                    handleIncomingFrame(frame)
                }
            }
        }
    }

    private fun uptimeSec(): Double = SystemClock.elapsedRealtime() / 1000.0

    companion object {
        private val NUS_SERVICE_UUID = UUID.fromString(NinebotVehicleBLEConstants.NUS_SERVICE_UUID)
        private val NUS_WRITE_CHAR_UUID = UUID.fromString(NinebotVehicleBLEConstants.NUS_WRITE_CHAR_UUID)
        private val NUS_NOTIFY_CHAR_UUID = UUID.fromString(NinebotVehicleBLEConstants.NUS_NOTIFY_CHAR_UUID)
        private val CCCD_UUID = UUID.fromString(NinebotVehicleBLEConstants.CCCD_UUID)

        private const val MIN_SPEED_POLL_INTERVAL_SEC = 0.055
        private const val SPEED_WATCHDOG_TIMEOUT_SEC = 0.180
    }
}

package com.ninebotfighterhud.app.services

import android.annotation.SuppressLint
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.wifi.p2p.WifiP2pConfig
import android.net.wifi.p2p.WifiP2pDevice
import android.net.wifi.p2p.WifiP2pManager
import android.os.Build
import android.os.Looper
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * Android Wi-Fi Direct (P2P) 九号仪表直连管理器：
 * - 允许在小米澎湃 OS 等安卓设备上直接发现并直连九号仪表 Wi-Fi Direct，无需手动切换系统 Wi-Fi 列表；
 * - 自动回传 Group Owner IP，便于投屏引擎无缝衔接。
 */
class NinebotP2pManager(context: Context) {
    data class P2pState(
        val isDiscovering: Boolean = false,
        val isConnected: Boolean = false,
        val statusText: String = "未启用 Wi-Fi Direct 直连",
        val groupOwnerIP: String? = null,
        val peers: List<String> = emptyList()
    )

    private val appContext = context.applicationContext
    private val manager = appContext.getSystemService(Context.WIFI_P2P_SERVICE) as? WifiP2pManager
    private var channel: WifiP2pManager.Channel? = null
    private var receiverRegistered = false
    private val _state = MutableStateFlow(P2pState())
    val state: StateFlow<P2pState> = _state.asStateFlow()

    var onGroupOwnerConnected: ((String) -> Unit)? = null

    private val receiver = object : BroadcastReceiver() {
        @SuppressLint("MissingPermission")
        override fun onReceive(context: Context?, intent: Intent?) {
            val ch = channel ?: return
            when (intent?.action) {
                WifiP2pManager.WIFI_P2P_PEERS_CHANGED_ACTION -> {
                    manager?.requestPeers(ch) { peerList ->
                        val devices = peerList?.deviceList?.toList().orEmpty()
                        val names = devices.map { "${it.deviceName.ifEmpty { "未知设备" }} (${it.deviceAddress})" }
                        _state.value = _state.value.copy(
                            peers = names,
                            statusText = if (devices.isEmpty()) "正在扫描九号仪表 P2P…" else "发现 ${devices.size} 个直连设备"
                        )
                        val match = devices.firstOrNull { isLikelyNinebotDevice(it) }
                        if (match != null && !_state.value.isConnected) {
                            connectDevice(match)
                        }
                    }
                }
                WifiP2pManager.WIFI_P2P_CONNECTION_CHANGED_ACTION -> {
                    manager?.requestConnectionInfo(ch) { info ->
                        val goIp = info?.groupOwnerAddress?.hostAddress
                        if (info != null && info.groupFormed && !goIp.isNullOrBlank()) {
                            _state.value = _state.value.copy(
                                isConnected = true,
                                isDiscovering = false,
                                groupOwnerIP = goIp,
                                statusText = "Wi-Fi Direct 已直连：$goIp"
                            )
                            onGroupOwnerConnected?.invoke(goIp)
                        } else {
                            _state.value = _state.value.copy(
                                isConnected = false,
                                groupOwnerIP = null,
                                statusText = "Wi-Fi Direct 已断开"
                            )
                        }
                    }
                }
            }
        }
    }

    private fun isLikelyNinebotDevice(device: WifiP2pDevice): Boolean {
        val n = device.deviceName.lowercase()
        return n.contains("ninebot") || n.contains("segway") || n.contains("nb_") || n.contains("nb-") || n.contains("carlife")
    }

    @SuppressLint("MissingPermission")
    fun startDiscovery() {
        val mgr = manager
        if (mgr == null) {
            _state.value = _state.value.copy(statusText = "当前设备不支持 Wi-Fi Direct")
            return
        }
        if (channel == null) {
            channel = mgr.initialize(appContext, Looper.getMainLooper(), null)
        }
        if (!receiverRegistered) {
            val filter = IntentFilter().apply {
                addAction(WifiP2pManager.WIFI_P2P_PEERS_CHANGED_ACTION)
                addAction(WifiP2pManager.WIFI_P2P_CONNECTION_CHANGED_ACTION)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                appContext.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                @Suppress("DEPRECATION")
                appContext.registerReceiver(receiver, filter)
            }
            receiverRegistered = true
        }
        val ch = channel ?: return
        _state.value = _state.value.copy(isDiscovering = true, statusText = "正在搜索九号仪表 Wi-Fi Direct…")
        runCatching {
            mgr.discoverPeers(ch, object : WifiP2pManager.ActionListener {
                override fun onSuccess() {
                    _state.value = _state.value.copy(isDiscovering = true, statusText = "已开启 P2P 扫描，等待仪表回应…")
                }
                override fun onFailure(reason: Int) {
                    _state.value = _state.value.copy(isDiscovering = false, statusText = "P2P 扫描失败（错误码 $reason，请检查附近设备权限与 Wi-Fi 开关）")
                }
            })
        }.onFailure {
            _state.value = _state.value.copy(isDiscovering = false, statusText = "缺少附近 Wi-Fi 设备权限，无法启动 P2P")
        }
    }

    @SuppressLint("MissingPermission")
    private fun connectDevice(device: WifiP2pDevice) {
        val mgr = manager ?: return
        val ch = channel ?: return
        val config = WifiP2pConfig().apply {
            deviceAddress = device.deviceAddress
            groupOwnerIntent = 0 // 车机作为 Group Owner，手机作为客户端
        }
        _state.value = _state.value.copy(statusText = "正在直连 ${device.deviceName}…")
        runCatching {
            mgr.connect(ch, config, object : WifiP2pManager.ActionListener {
                override fun onSuccess() {
                    _state.value = _state.value.copy(statusText = "已向 ${device.deviceName} 发起直连握手…")
                }
                override fun onFailure(reason: Int) {
                    _state.value = _state.value.copy(statusText = "直连失败（错误码 $reason）")
                }
            })
        }
    }

    @SuppressLint("MissingPermission")
    fun stop() {
        val mgr = manager
        val ch = channel
        if (mgr != null && ch != null) {
            runCatching { mgr.stopPeerDiscovery(ch, null) }
            runCatching { mgr.removeGroup(ch, null) }
        }
        if (receiverRegistered) {
            runCatching { appContext.unregisterReceiver(receiver) }
            receiverRegistered = false
        }
        _state.value = P2pState()
    }
}

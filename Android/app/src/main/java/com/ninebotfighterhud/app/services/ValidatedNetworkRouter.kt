package com.ninebotfighterhud.app.services

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import java.net.HttpURLConnection
import java.net.URL

/**
 * 小米澎湃 OS 4（Android 17）及主流安卓多网并发路由与后台保活助手：
 * - 当手机连接九号无互联网 Wi-Fi 热点投屏时，自动选择已验证互联网的 5G 蜂窝网络发起高德地图/导航/天气请求；
 * - 提供电池优化白名单检测与一键直达小米「省电策略无限制 / 自启动」入口，防止锁屏被杀后台。
 */
object ValidatedNetworkRouter {

    /** 优先通过已验证互联网的 Network（无网热点时自动切蜂窝 5G）打开 HTTP 连接 */
    fun openValidatedInternetConnection(context: Context?, url: URL): HttpURLConnection {
        if (context != null) {
            val cm = context.applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            if (cm != null) {
                val chosen: Network? = runCatching {
                    @Suppress("DEPRECATION")
                    val nets = cm.allNetworks
                    var validatedWifi: Network? = null
                    var validatedCellular: Network? = null
                    var fallbackCellular: Network? = null
                    for (net in nets) {
                        val caps = cm.getNetworkCapabilities(net) ?: continue
                        val hasInternet = caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                        if (!hasInternet) continue
                        val isValidated = caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
                        if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) && isValidated) {
                            validatedWifi = net
                        } else if (caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)) {
                            if (isValidated) validatedCellular = net else fallbackCellular = net
                        }
                    }
                    validatedWifi ?: validatedCellular ?: fallbackCellular ?: cm.activeNetwork
                }.getOrNull()
                if (chosen != null) {
                    val conn = runCatching { chosen.openConnection(url) as? HttpURLConnection }.getOrNull()
                    if (conn != null) return conn
                }
            }
        }
        return url.openConnection() as HttpURLConnection
    }

    fun isIgnoringBatteryOptimizations(context: Context): Boolean {
        val pm = context.getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return true
        return runCatching { pm.isIgnoringBatteryOptimizations(context.packageName) }.getOrDefault(false)
    }

    fun isXiaomiOrHyperOS(): Boolean {
        val brand = Build.BRAND.lowercase()
        val mfr = Build.MANUFACTURER.lowercase()
        return brand.contains("xiaomi") || brand.contains("redmi") || brand.contains("poco") ||
            mfr.contains("xiaomi")
    }

    /** 一键跳转到系统「忽略电池优化 / 无限制省电策略」 */
    fun openBatteryOptimizationSettings(context: Context) {
        val reqIntent = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
            data = Uri.parse("package:${context.packageName}")
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        if (runCatching { context.startActivity(reqIntent) }.isSuccess) return

        val fallback = Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        if (runCatching { context.startActivity(fallback) }.isSuccess) return

        openAppDetailsSettings(context)
    }

    /** 一键跳转到小米澎湃 OS「自启动管理」页（非小米机型回退到应用详情） */
    fun openXiaomiAutoStartSettings(context: Context) {
        val candidates = listOf(
            ComponentName("com.miui.securitycenter", "com.miui.permcenter.autostart.AutoStartManagementActivity"),
            ComponentName("com.miui.securitycenter", "com.miui.powerkeeper.ui.HiddenAppsConfigActivity")
        )
        for (cn in candidates) {
            val intent = Intent().apply {
                component = cn
                putExtra("package_name", context.packageName)
                putExtra("package_label", "九号骑行仪表g")
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            if (runCatching { context.startActivity(intent) }.isSuccess) return
        }
        openAppDetailsSettings(context)
    }

    fun openAppDetailsSettings(context: Context) {
        val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
            data = Uri.parse("package:${context.packageName}")
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        runCatching { context.startActivity(intent) }
    }
}

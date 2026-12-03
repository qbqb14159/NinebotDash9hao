package com.ninebotfighterhud.app.core.diagnostics

import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.UUID
import java.util.concurrent.Executors

enum class DiagnosticCategory(val displayName: String, val shortTag: String) {
    CAST("投屏", "CAST"),
    BMS("保护板", "BMS"),
    NAV("导航", "NAV"),
    TELEMETRY("速度惯导", "IMU/GPS"),
    SYSTEM("系统", "SYS")
}

enum class DiagnosticLevel(val rank: Int, val chineseTitle: String) {
    DEBUG(0, "调试"),
    INFO(1, "信息"),
    WARN(2, "警告"),
    ERROR(3, "错误")
}

data class DiagnosticEntry(
    val id: String = UUID.randomUUID().toString(),
    val timestampMillis: Long = System.currentTimeMillis(),
    val level: DiagnosticLevel,
    val category: DiagnosticCategory,
    val code: String,
    val message: String,
    val metadata: Map<String, String> = emptyMap()
) {
    fun formattedLine(timeFormat: SimpleDateFormat): String {
        val ts = timeFormat.format(Date(timestampMillis))
        val metaText = if (metadata.isEmpty()) "" else {
            val pairs = metadata.keys.sorted().joinToString(", ") { "$it=${metadata[it].orEmpty()}" }
            " {$pairs}"
        }
        return "[$ts] [${level.name}] [${category.shortTag}] [$code] $message$metaText"
    }
}

enum class DiagnosticSeverity(val rank: Int, val chineseLabel: String) {
    OK(0, "正常"),
    INFO(1, "提示"),
    WARNING(2, "需注意"),
    CRITICAL(3, "故障")
}

data class DiagnosticFinding(
    val id: String,
    val severity: DiagnosticSeverity,
    val category: DiagnosticCategory,
    val title: String,
    val detail: String,
    val suggestedFix: String
)

data class DiagnosticHealthSnapshot(
    var appVersion: String = "1.2.1",
    var buildNumber: String = "19",
    var osVersion: String = "",
    var deviceModel: String = "",
    var screenSizeTitle: String = "",
    var themeTitle: String = "",
    var currentThemeId: String = "",
    var mockModeEnabled: Boolean = false,
    var isCasting: Boolean = false,
    var castStatusText: String = "未投屏",
    var instrumentConnected: Boolean = false,
    var localWiFiIP: String? = null,
    var targetIP: String = "192.168.1.1",
    var targetFPS: Int = 20,
    var actualFPS: Double = 0.0,
    var framePipelineMs: Double = 0.0,
    var rttMilliseconds: Int? = null,
    var sentFrames: Int = 0,
    var encoderErrorCount: Int = 0,
    var congestionLevel: Int = 0,
    var effectiveBitrateKbps: Int = 1500,
    var portOccupiedWarning: Boolean = false,
    var avgPreviewRenderMs: Double = 0.0,
    var renderAnomalyCount: Int = 0,
    var lastRenderAnomaly: String? = null,
    var bmsPhase: String = "未连接",
    var bmsBoundName: String = "未绑定",
    var bmsActiveChannel: String? = null,
    var bmsProtocolName: String? = null,
    var bmsPacketsReceived: Int = 0,
    var bmsCRCErrorCount: Int = 0,
    var bmsHasAlarm: Boolean = false,
    var bmsAlarmSummary: String? = null,
    var bmsLastValidAgeSeconds: Double? = null,
    var bmsVoltageVolts: Double? = null,
    var bmsCurrentAmps: Double? = null,
    var bmsPowerWatts: Int? = null,
    var bmsSocPercent: Int? = null,
    var bmsDirectionMode: String = "",
    var bmsRecentHexFrames: List<String> = emptyList(),
    var amapKeyConfigured: Boolean = false,
    var amapKeyMasked: String = "未配置",
    var amapKeyStatus: String = "",
    var amapRequestSuccessCount: Int = 0,
    var amapRequestFailCount: Int = 0,
    var amapLastErrorCode: String? = null,
    var amapLastErrorMessage: String? = null,
    var isNavigating: Boolean = false,
    var vehicleBLEConfigured: Boolean = false,
    var vehicleBLEStatus: String = "未配置离线凭证",
    var vehicleBLEAuthenticated: Boolean = false,
    var vehicleBLEProjectionStatus: String = "待命",
    var vehicleBLEHallSpeedKmh: Double? = null,
    var vehicleBLEHallMultiplier: Double = 1.000,
    var vehicleBLEAuthTimeoutHalted: Boolean = false,
    var locationAuthStatus: String = "未知",
    var gpsLocked: Boolean = false,
    var gpsHorizontalAccuracy: Double? = null,
    var gpsSpeedAccuracy: Double? = null,
    var imuActive: Boolean = false,
    var imuForwardBiasG: Double = 0.0,
    var isStationaryLocked: Boolean = false,
    var bumpIntensity: Double = 0.0,
    var effectiveLagSec: Double = 1.4,
    var liveSpeedKmh: Double = 0.0,
    var liveSpeedSource: String = ""
)

object DiagnosticDoctor {
    private val HEX_KEY_REGEX = Regex("\\b[0-9a-fA-F]{32,64}\\b")
    private val MAC_REGEX = Regex("\\b([0-9A-Fa-f]{2}:[0-9A-Fa-f]{2}):[0-9A-Fa-f]{2}:[0-9A-Fa-f]{2}:([0-9A-Fa-f]{2}:[0-9A-Fa-f]{2})\\b")
    private val SN_REGEX = Regex("(SN=|BLE名=|九号蓝牙：|车辆蓝牙：|SN/名称：)([A-Za-z0-9_-]{8,24})")

    fun maskSensitiveText(raw: String): String {
        if (raw.isEmpty()) return raw
        var res = HEX_KEY_REGEX.replace(raw) { m ->
            val t = m.value
            "${t.take(4)}****${t.takeLast(4)}"
        }
        res = MAC_REGEX.replace(res) { m ->
            "${m.groupValues[1]}:**:**:${m.groupValues[2]}"
        }
        res = SN_REGEX.replace(res) { m ->
            val prefix = m.groupValues[1]
            val v = m.groupValues[2]
            "$prefix${v.take(4)}****${v.takeLast(4)}"
        }
        return res
    }

    fun maskKey(key: String): String {
        val t = key.trim()
        return if (t.length >= 8) "${t.take(4)}****${t.takeLast(4)}" else if (t.isEmpty()) "未配置" else "****"
    }

    fun explainAmapError(code: String?, info: String?): Pair<String, String> = when (code) {
        "10001" -> "高德 Key 无效或被删除" to "前往高德开放平台控制台重新复制「Web服务」Key，在导航页重新保存校验。"
        "10003" -> "高德日请求配额已用尽" to "当前个人 Key 今日免费额度已达上限，次日 0 点重置或更换新 Key。"
        "10009" -> "高德 Key 平台选错（非 Web 服务）" to "请在高德后台新建一个「Web服务」平台 Key 填入。"
        "10010" -> "高德 Key 触发 IP 白名单限制" to "蜂窝流量 IP 会动态变化，请在高德控制台将 IP 白名单留空。"
        "10016", "10017", "10019", "10020", "10021" -> "高德服务限流或并发过高（$code）" to "请稍等片刻重试，避免连续快速点击搜索。"
        else -> {
            val msg = info?.takeIf { it.isNotEmpty() } ?: "网络不可达或高德接口异常"
            "高德导航接口异常（${code ?: "NET"}）" to "$msg。若当前连着九号无网 Wi-Fi，请确认手机移动数据已开启。"
        }
    }

    fun evaluate(snapshot: DiagnosticHealthSnapshot): List<DiagnosticFinding> {
        val findings = mutableListOf<DiagnosticFinding>()

        if (snapshot.portOccupiedWarning) {
            findings.add(
                DiagnosticFinding(
                    "cast_port_busy", DiagnosticSeverity.CRITICAL, DiagnosticCategory.CAST,
                    "5012/5013 投屏端口被占用",
                    "检测到本机 UDP 端口冲突，通常是因为后台挂着其他九号投屏应用。",
                    "清理后台占链应用后再点击「开始九号投屏」。"
                )
            )
        }

        if (snapshot.isCasting) {
            val wifi = snapshot.localWiFiIP
            if (!wifi.isNullOrEmpty() && wifi != "0.0.0.0") {
                val wifiPrefix = wifi.split(".").take(3).joinToString(".")
                val targetPrefix = snapshot.targetIP.split(".").take(3).joinToString(".")
                if (wifiPrefix != targetPrefix) {
                    findings.add(
                        DiagnosticFinding(
                            "cast_subnet_mismatch", DiagnosticSeverity.CRITICAL, DiagnosticCategory.CAST,
                            "Wi-Fi 与仪表 IP 不在同一网段",
                            "手机 Wi-Fi 为 $wifi，但目标仪表 IP 设为 ${snapshot.targetIP}。",
                            "前往「设置 -> 九号仪表无线投屏」，点击推荐网关按钮自动对齐仪表 IP。"
                        )
                    )
                }
            } else {
                findings.add(
                    DiagnosticFinding(
                        "cast_no_wifi", DiagnosticSeverity.CRITICAL, DiagnosticCategory.CAST,
                        "未检测到有效仪表 Wi-Fi 地址",
                        "投屏已启动但未获取到手机 Wi-Fi 局域网 IP。",
                        "请连接九号仪表发射的 Wi-Fi 热点并保持移动数据开启。"
                    )
                )
            }

            if (snapshot.sentFrames >= 25 && !snapshot.instrumentConnected) {
                findings.add(
                    DiagnosticFinding(
                        "cast_no_heartbeat", DiagnosticSeverity.WARNING, DiagnosticCategory.CAST,
                        "已发出 ${snapshot.sentFrames} 帧但仪表 5013 心跳无应答",
                        "UDP 视频包已发出，但九号车机未返回心跳确认。",
                        "请确认车机已切入投屏页、热点未休眠且后台无其他占链应用。"
                    )
                )
            }
            val rtt = snapshot.rttMilliseconds
            if (rtt != null && rtt >= 180) {
                findings.add(
                    DiagnosticFinding(
                        "cast_high_rtt", DiagnosticSeverity.WARNING, DiagnosticCategory.CAST,
                        "仪表无线链路延迟偏高（RTT ${rtt}ms）",
                        "当前车机热点拥塞等级 L${snapshot.congestionLevel}，码率 ${snapshot.effectiveBitrateKbps} kbps。",
                        "建议将推流帧率调至 20 FPS 稳态档，并避免手机紧贴强电磁干扰源。"
                    )
                )
            }
            if (snapshot.encoderErrorCount > 0) {
                findings.add(
                    DiagnosticFinding(
                        "cast_encoder_err", DiagnosticSeverity.WARNING, DiagnosticCategory.CAST,
                        "H.264 硬编发生过 ${snapshot.encoderErrorCount} 次自愈重建",
                        "运行期间 MediaCodec 曾触发错误并已自动重建恢复。",
                        "若画面持续异常请导出诊断包核对 ActiveConfig 编码层级。"
                    )
                )
            }
        }

        if (!snapshot.mockModeEnabled && snapshot.bmsBoundName != "未绑定" &&
            (snapshot.bmsPhase.contains("蓝牙") || snapshot.bmsPhase.contains("协议"))
        ) {
            findings.add(
                DiagnosticFinding(
                    "bms_unavailable", DiagnosticSeverity.WARNING, DiagnosticCategory.BMS,
                    "彦阳保护板连接受阻（${snapshot.bmsPhase}）",
                    "已绑定保护板「${snapshot.bmsBoundName}」，当前处于异常状态。",
                    "确认手机蓝牙权限与开关已打开；若报协议校验异常，请前往「电池」页重新扫描绑定。"
                )
            )
        }

        if (snapshot.bmsHasAlarm) {
            findings.add(
                DiagnosticFinding(
                    "bms_alarm", DiagnosticSeverity.CRITICAL, DiagnosticCategory.BMS,
                    "彦阳保护板存在实时告警",
                    snapshot.bmsAlarmSummary ?: "保护/告警位非零",
                    "请立即检查电池单体压差、温度与保护板状态。"
                )
            )
        }
        if (snapshot.bmsCRCErrorCount >= 5) {
            findings.add(
                DiagnosticFinding(
                    "bms_crc_high", DiagnosticSeverity.WARNING, DiagnosticCategory.BMS,
                    "彦阳蓝牙链路存在 CRC 校验错误（${snapshot.bmsCRCErrorCount} 次）",
                    "BLE 串口分片偶发干扰或同时有其他 App 轮询保护板。",
                    "关闭后台其他 BMS App 以保持独占只读连接。"
                )
            )
        }
        val bmsAge = snapshot.bmsLastValidAgeSeconds
        if (!snapshot.mockModeEnabled && snapshot.bmsBoundName != "未绑定" && bmsAge != null && bmsAge > 5.0) {
            findings.add(
                DiagnosticFinding(
                    "bms_stale", DiagnosticSeverity.WARNING, DiagnosticCategory.BMS,
                    "彦阳保护板数据已 ${String.format(Locale.US, "%.0f", bmsAge)} 秒未更新",
                    "保护板可能超出蓝牙范围或暂时休眠。",
                    "靠近车辆后会自动静默重连。"
                )
            )
        }

        if (!snapshot.amapKeyConfigured) {
            findings.add(
                DiagnosticFinding(
                    "nav_no_key", DiagnosticSeverity.INFO, DiagnosticCategory.NAV,
                    "尚未配置高德 Web 服务 Key",
                    "自由巡航与基础测速不受影响，但目的地搜索、路线规划与下雨提醒需配置高德 Key。",
                    "在「导航」页填入高德「Web服务」类型 Key 并点击保存验证。"
                )
            )
        }

        if (snapshot.amapLastErrorCode != null && snapshot.amapRequestFailCount > 0) {
            val (t, f) = explainAmapError(snapshot.amapLastErrorCode, snapshot.amapLastErrorMessage)
            findings.add(
                DiagnosticFinding(
                    "amap_error", DiagnosticSeverity.WARNING, DiagnosticCategory.NAV,
                    t, snapshot.amapLastErrorMessage ?: "最近高德请求失败", f
                )
            )
        }

        if (!snapshot.mockModeEnabled && (snapshot.locationAuthStatus.contains("拒绝") || snapshot.locationAuthStatus.contains("未授"))) {
            findings.add(
                DiagnosticFinding(
                    "gps_auth", DiagnosticSeverity.CRITICAL, DiagnosticCategory.TELEMETRY,
                    "定位权限未授权",
                    "当前定位权限为「${snapshot.locationAuthStatus}」，无法获取车速、导航与霍尔校准。",
                    "请在系统应用权限中开启「精确位置」并建议设为「始终允许」。"
                )
            )
        } else if (!snapshot.mockModeEnabled && !snapshot.gpsLocked) {
            findings.add(
                DiagnosticFinding(
                    "gps_searching", DiagnosticSeverity.INFO, DiagnosticCategory.TELEMETRY,
                    "GPS 卫星信号尚未锁定",
                    "室内或高楼遮挡环境下暂未收到有效定位。",
                    "移至室外开阔处数秒即可自动锁定。"
                )
            )
        }

        if (!snapshot.mockModeEnabled && !snapshot.imuActive) {
            findings.add(
                DiagnosticFinding(
                    "imu_inactive", DiagnosticSeverity.WARNING, DiagnosticCategory.TELEMETRY,
                    "六轴惯导传感器未就绪",
                    "无法融合手机线性加速度，车速起步补偿将仅依赖 GPS/霍尔。",
                    "部分精简机型缺少线性加速度传感器，可优先开启九号车辆蓝牙直读原车霍尔车速。"
                )
            )
        }

        if (snapshot.avgPreviewRenderMs > 30.0) {
            findings.add(
                DiagnosticFinding(
                    "render_slow", DiagnosticSeverity.WARNING, DiagnosticCategory.SYSTEM,
                    "HUD 离屏预览耗时偏高（${String.format(Locale.US, "%.1f", snapshot.avgPreviewRenderMs)} ms）",
                    "手机当前负载偏高或处于省电降频状态。",
                    "建议关闭后台高耗电应用，并将推流帧率保持在 20 FPS。"
                )
            )
        }

        val v = snapshot.bmsVoltageVolts
        val a = snapshot.bmsCurrentAmps
        val p = snapshot.bmsPowerWatts
        if (!snapshot.mockModeEnabled && v != null && a != null && p != null && v.isFinite() && a.isFinite()) {
            val expectedW = v * a
            val tol = kotlin.math.max(120.0, kotlin.math.abs(expectedW) * 0.25)
            if (kotlin.math.abs(p.toDouble() - expectedW) > tol) {
                findings.add(
                    DiagnosticFinding(
                        "bms_power_mismatch", DiagnosticSeverity.WARNING, DiagnosticCategory.BMS,
                        "保护板功率与电压×电流偏差过大",
                        "实时功率=${p}W，但总压×电流≈${kotlin.math.round(expectedW).toInt()}W（${String.format(Locale.US, "%.1fV × %+.1fA", v, a)}）。",
                        "请导出当前诊断包中的 YYBMS 原始 HEX 帧，核对保护板固件的电流方向或功率寄存器缩放。"
                    )
                )
            }
        }

        if (snapshot.renderAnomalyCount > 0) {
            findings.add(
                DiagnosticFinding(
                    "hud_render_anomaly", DiagnosticSeverity.WARNING, DiagnosticCategory.SYSTEM,
                    "HUD 渲染拦截到 ${snapshot.renderAnomalyCount} 次异常数值",
                    "最近拦截：${snapshot.lastRenderAnomaly ?: "未知"}（皮肤：${snapshot.themeTitle}），已自动替换为 -- 防止错误上屏。",
                    "请导出精简 JSON 诊断包反馈给开发者定位对应表盘字段。"
                )
            )
        }

        if (snapshot.vehicleBLEConfigured && snapshot.vehicleBLEAuthTimeoutHalted) {
            findings.add(
                DiagnosticFinding(
                    "nb_ble_auth_timeout", DiagnosticSeverity.WARNING, DiagnosticCategory.CAST,
                    "九号车辆蓝牙 V2 认证连续无应答",
                    "车端对 0x5D 认证帧连续超时未回复，已暂停自动重连以避免空耗电。",
                    "若车端蓝牙密码近期被其他客户端重新配对覆盖，请在「免九号出行开屏」页核对凭证后重连。"
                )
            )
        }

        if (findings.isEmpty()) {
            findings.add(
                DiagnosticFinding(
                    "all_healthy", DiagnosticSeverity.OK, DiagnosticCategory.SYSTEM,
                    "全链路健康，未发现异常",
                    if (snapshot.mockModeEnabled) "当前处于无车模拟调试模式，渲染与仪表状态正常。"
                    else "投屏、保护板、车辆蓝牙、导航与速度惯导链路均运行良好。",
                    "遇到任何偶发现象，可点击下方「导出诊断包」保留现场。"
                )
            )
        }

        return findings.sortedWith(compareByDescending<DiagnosticFinding> { it.severity.rank }.thenBy { it.id })
    }
}

class DiagnosticStore(
    private val maxEntries: Int = 1500,
    private val persistenceFile: File? = null,
    private val maxDiskBytes: Int = 2 * 1024 * 1024,
    loadAsync: Boolean = false
) {
    private val lock = Any()
    private val entries = ArrayList<DiagnosticEntry>(256)
    private val sessionStartMillis = System.currentTimeMillis()
    private var _revision: Long = 0L
    var onEntriesChanged: (() -> Unit)? = null

    val entryCount: Int
        get() = synchronized(lock) { entries.size }

    val revision: Long
        get() = synchronized(lock) { _revision }

    init {
        if (loadAsync) {
            loadPersistedTailAsync()
        } else {
            loadPersistedTail()
        }
    }

    fun record(
        level: DiagnosticLevel = DiagnosticLevel.INFO,
        category: DiagnosticCategory,
        code: String,
        message: String,
        metadata: Map<String, String> = emptyMap()
    ) {
        val safeMsg = DiagnosticDoctor.maskSensitiveText(message)
        val safeMeta = metadata.mapValues { (_, v) -> DiagnosticDoctor.maskSensitiveText(v) }
        val entry = DiagnosticEntry(
            level = level,
            category = category,
            code = code,
            message = safeMsg,
            metadata = safeMeta
        )
        synchronized(lock) {
            entries.add(entry)
            if (entries.size > maxEntries) {
                entries.subList(0, entries.size - maxEntries).clear()
            }
            _revision += 1L
        }
        val file = persistenceFile
        if (file != null) {
            IO_EXECUTOR.execute { persistEntry(entry, file, maxDiskBytes) }
        }
        onEntriesChanged?.invoke()
    }

    fun allEntries(): List<DiagnosticEntry> = synchronized(lock) { entries.toList() }

    fun currentSessionEntries(limit: Int = 240): List<DiagnosticEntry> {
        val all = allEntries()
        val session = all.filter { it.timestampMillis >= sessionStartMillis - 1000L }
        return if (session.isNotEmpty()) session.takeLast(limit) else all.takeLast(minOf(limit, 120))
    }

    fun filteredEntries(
        category: DiagnosticCategory? = null,
        minLevel: DiagnosticLevel = DiagnosticLevel.DEBUG,
        searchText: String = "",
        newestFirst: Boolean = true
    ): List<DiagnosticEntry> {
        val q = searchText.trim().lowercase(Locale.US)
        val filtered = allEntries().filter { e ->
            (category == null || e.category == category) &&
                e.level.rank >= minLevel.rank &&
                (q.isEmpty() || "${e.code} ${e.message} ${e.category.displayName} ${e.metadata.values.joinToString(" ")}".lowercase(Locale.US).contains(q))
        }
        return if (newestFirst) filtered.reversed() else filtered
    }

    fun clear() {
        synchronized(lock) { entries.clear() }
        val file = persistenceFile
        if (file != null) {
            IO_EXECUTOR.execute { runCatching { file.delete() } }
        }
        onEntriesChanged?.invoke()
    }

    fun buildMarkdownSummary(
        snapshot: DiagnosticHealthSnapshot,
        maxTimelineEntries: Int = 80,
        currentSessionOnly: Boolean = true
    ): String {
        val findings = DiagnosticDoctor.evaluate(snapshot)
        val recent = if (currentSessionOnly) currentSessionEntries(maxTimelineEntries)
        else allEntries().takeLast(maxTimelineEntries)
        val fullFmt = SimpleDateFormat("yyyy-MM-dd HH:mm:ss", Locale.US)
        val lineFmt = SimpleDateFormat("HH:mm:ss.SSS", Locale.US)

        val lines = mutableListOf<String>()
        lines.add("# 九号骑行仪表g 诊断排障报告")
        lines.add("- 生成时间：${fullFmt.format(Date())}")
        lines.add("- 应用版本：v${snapshot.appVersion} (Build ${snapshot.buildNumber})")
        if (snapshot.deviceModel.isNotEmpty() || snapshot.osVersion.isNotEmpty()) {
            lines.add("- 设备环境：${snapshot.deviceModel} · ${snapshot.osVersion}")
        }
        lines.add("- 当前配置：${snapshot.screenSizeTitle} | 皮肤：${snapshot.themeTitle} | 模拟模式：${if (snapshot.mockModeEnabled) "开" else "关"}")
        lines.add("")
        lines.add("## 1. 自动体检结论（优先看这里）")
        for (f in findings) {
            lines.add("- **[${f.severity.chineseLabel}][${f.category.displayName}] ${f.title}**")
            lines.add("  - 现象：${f.detail}")
            lines.add("  - 建议：${f.suggestedFix}")
        }
        lines.add("")
        lines.add("## 2. 实时链路计数器")
        lines.add("- **九号投屏**：状态=${snapshot.castStatusText} | 已握手=${if (snapshot.instrumentConnected) "是" else "否"} | Wi-Fi=${snapshot.localWiFiIP ?: "无"} -> 目标=${snapshot.targetIP} | 帧率=${String.format(Locale.US, "%.1f", snapshot.actualFPS)}/${snapshot.targetFPS}fps | 编码耗时=${String.format(Locale.US, "%.1f", snapshot.framePipelineMs)}ms | RTT=${snapshot.rttMilliseconds?.let { "${it}ms" } ?: "--"} | 拥塞=L${snapshot.congestionLevel} (${snapshot.effectiveBitrateKbps}kbps) | 已发帧=${snapshot.sentFrames} | 编码异常=${snapshot.encoderErrorCount} | 端口冲突=${if (snapshot.portOccupiedWarning) "是" else "否"} | 预览渲染=${String.format(Locale.US, "%.1f", snapshot.avgPreviewRenderMs)}ms")
        val hallText = snapshot.vehicleBLEHallSpeedKmh?.let { String.format(Locale.US, "%.1fkm/h", it) } ?: "--"
        lines.add("- **九号车辆蓝牙**：凭证=${if (snapshot.vehicleBLEConfigured) "已配置" else "未配置"} | 会话=${snapshot.vehicleBLEStatus} | 开屏=${snapshot.vehicleBLEProjectionStatus} | 原始霍尔=$hallText | 速度倍率=${String.format(Locale.US, "%.3f", snapshot.vehicleBLEHallMultiplier)}×")
        val bmsV = snapshot.bmsVoltageVolts?.let { String.format(Locale.US, "%.1fV", it) } ?: "--V"
        val bmsA = snapshot.bmsCurrentAmps?.let { String.format(Locale.US, "%+.1fA", it) } ?: "--A"
        val bmsW = snapshot.bmsPowerWatts?.let { "${it}W" } ?: "--W"
        val bmsSoc = snapshot.bmsSocPercent?.let { "$it%" } ?: "--%"
        lines.add("- **彦阳保护板**：状态=${snapshot.bmsPhase} | 绑定=${snapshot.bmsBoundName} | 通道=${snapshot.bmsActiveChannel ?: "--"} | 协议=${snapshot.bmsProtocolName ?: "--"} | 遥测=$bmsV $bmsA $bmsW SOC=$bmsSoc 方向=${snapshot.bmsDirectionMode.ifEmpty { "--" }} | 收包=${snapshot.bmsPacketsReceived} | CRC错=${snapshot.bmsCRCErrorCount} | 告警=${snapshot.bmsAlarmSummary ?: "无"}")
        lines.add("- **高德导航**：Key=${snapshot.amapKeyMasked} | 成功=${snapshot.amapRequestSuccessCount} | 失败=${snapshot.amapRequestFailCount} | 最近错误=${snapshot.amapLastErrorCode ?: "无"} ${snapshot.amapLastErrorMessage.orEmpty()}")
        lines.add("- **速度与惯导**：车速=${String.format(Locale.US, "%.1fkm/h", snapshot.liveSpeedKmh)}(${snapshot.liveSpeedSource.ifEmpty { "--" }}) | 定位权限=${snapshot.locationAuthStatus} | GPS锁星=${if (snapshot.gpsLocked) "是" else "否"} | 精度=${snapshot.gpsHorizontalAccuracy?.let { String.format(Locale.US, "%.1fm", it) } ?: "--"} | 50Hz IMU=${if (snapshot.imuActive) "运行中" else "未运行"} | 补偿τ=${String.format(Locale.US, "%.2fs", snapshot.effectiveLagSec)} | 颠簸指数=${String.format(Locale.US, "%.0f%%", snapshot.bumpIntensity * 100)} | 零偏=${String.format(Locale.US, "%+.4fG", snapshot.imuForwardBiasG)} | ZUPT静止锁=${if (snapshot.isStationaryLocked) "是" else "否"} | 渲染拦截=${snapshot.renderAnomalyCount}")
        lines.add("")
        if (snapshot.bmsRecentHexFrames.isNotEmpty()) {
            lines.add("## 3. YYBMS 最近原始报文 HEX（供协议核对）")
            lines.add("```text")
            snapshot.bmsRecentHexFrames.takeLast(10).forEach { lines.add(it) }
            lines.add("```")
            lines.add("")
        }
        val scopeLabel = if (currentSessionOnly) "本次会话最近 ${recent.size} 条" else "最近 ${recent.size} 条"
        lines.add("## 4. 关键事件时间线（$scopeLabel，敏感信息已自动脱敏）")
        lines.add("```text")
        recent.forEach { lines.add(it.formattedLine(lineFmt)) }
        lines.add("```")
        return lines.joinToString("\n")
    }

    fun exportFullReportFile(snapshot: DiagnosticHealthSnapshot, directory: File): File {
        directory.mkdirs()
        val stamp = SimpleDateFormat("yyyyMMdd-HHmmss", Locale.US).format(Date())
        val out = File(directory, "NinebotHUD-Android-Diag-v${snapshot.appVersion}-$stamp.txt")
        out.writeText(buildMarkdownSummary(snapshot, 240, currentSessionOnly = true), Charsets.UTF_8)
        return out
    }

    fun exportJSONBundleFile(
        snapshot: DiagnosticHealthSnapshot,
        directory: File,
        maxEntries: Int = 240,
        currentSessionOnly: Boolean = true
    ): File {
        directory.mkdirs()
        val stamp = SimpleDateFormat("yyyyMMdd-HHmmss", Locale.US).format(Date())
        val out = File(directory, "NinebotHUD-Android-Diag-v${snapshot.appVersion}-$stamp.json")
        val allCount = allEntries().size
        val selected = (if (currentSessionOnly) currentSessionEntries(maxEntries) else allEntries().takeLast(maxEntries))
            .map { sanitizedEntry(it) }
        val snapObj = JSONObject().apply {
            put("screenSizeTitle", snapshot.screenSizeTitle)
            put("themeTitle", snapshot.themeTitle)
            put("currentThemeId", snapshot.currentThemeId)
            put("mockModeEnabled", snapshot.mockModeEnabled)
            put("isCasting", snapshot.isCasting)
            put("castStatusText", snapshot.castStatusText)
            put("instrumentConnected", snapshot.instrumentConnected)
            put("localWiFiIP", snapshot.localWiFiIP ?: JSONObject.NULL)
            put("targetIP", snapshot.targetIP)
            put("targetFPS", snapshot.targetFPS)
            put("actualFPS", safeJsonRounded1(snapshot.actualFPS))
            put("framePipelineMs", safeJsonRounded1(snapshot.framePipelineMs))
            put("sentFrames", snapshot.sentFrames)
            put("encoderErrorCount", snapshot.encoderErrorCount)
            put("portOccupiedWarning", snapshot.portOccupiedWarning)
            put("rttMilliseconds", snapshot.rttMilliseconds ?: JSONObject.NULL)
            put("congestionLevel", snapshot.congestionLevel)
            put("effectiveBitrateKbps", snapshot.effectiveBitrateKbps)
            put("avgPreviewRenderMs", safeJsonRounded1(snapshot.avgPreviewRenderMs))
            put("renderAnomalyCount", snapshot.renderAnomalyCount)
            put("lastRenderAnomaly", snapshot.lastRenderAnomaly?.let { DiagnosticDoctor.maskSensitiveText(it) } ?: JSONObject.NULL)
            put("liveSpeedKmh", safeJsonRounded1(snapshot.liveSpeedKmh))
            put("liveSpeedSource", snapshot.liveSpeedSource)
            put("bmsPhase", snapshot.bmsPhase)
            put("bmsBoundName", snapshot.bmsBoundName)
            put("bmsProtocolName", snapshot.bmsProtocolName ?: JSONObject.NULL)
            put("bmsVoltageVolts", safeJsonDouble(snapshot.bmsVoltageVolts))
            put("bmsCurrentAmps", safeJsonDouble(snapshot.bmsCurrentAmps))
            put("bmsPowerWatts", snapshot.bmsPowerWatts ?: JSONObject.NULL)
            put("bmsSocPercent", snapshot.bmsSocPercent ?: JSONObject.NULL)
            put("bmsDirectionMode", snapshot.bmsDirectionMode)
            put("bmsPacketsReceived", snapshot.bmsPacketsReceived)
            put("bmsCRCErrorCount", snapshot.bmsCRCErrorCount)
            put("vehicleBLEStatus", DiagnosticDoctor.maskSensitiveText(snapshot.vehicleBLEStatus))
            put("vehicleBLEHallSpeedKmh", safeJsonDouble(snapshot.vehicleBLEHallSpeedKmh))
            put("vehicleBLEHallMultiplier", safeJsonDouble(snapshot.vehicleBLEHallMultiplier))
        }
        val root = JSONObject().apply {
            put("exportedAtMillis", System.currentTimeMillis())
            put("sessionStartMillis", sessionStartMillis)
            put("appVersion", snapshot.appVersion)
            put("buildNumber", snapshot.buildNumber)
            put("deviceModel", snapshot.deviceModel)
            put("osVersion", snapshot.osVersion)
            put("totalStoredEntries", allCount)
            put("exportedEntryCount", selected.size)
            put("snapshot", snapObj)
            put("findings", JSONArray().apply {
                DiagnosticDoctor.evaluate(snapshot).forEach { f ->
                    put(JSONObject().apply {
                        put("severity", f.severity.chineseLabel)
                        put("category", f.category.displayName)
                        put("title", f.title)
                        put("detail", DiagnosticDoctor.maskSensitiveText(f.detail))
                        put("suggestedFix", f.suggestedFix)
                    })
                }
            })
            put("bmsRecentHexFrames", JSONArray(snapshot.bmsRecentHexFrames.takeLast(10)))
            put("entries", JSONArray().apply {
                selected.forEach { put(entryToJson(it)) }
            })
        }
        out.writeText(root.toString(2), Charsets.UTF_8)
        return out
    }

    private fun loadPersistedTail() {
        val file = persistenceFile ?: return
        val content = runCatching {
            IO_EXECUTOR.submit<String?> {
                if (file.exists()) file.readText(Charsets.UTF_8) else null
            }.get()
        }.getOrNull() ?: return
        val lines = content.lineSequence().filter { it.isNotBlank() }.toList().takeLast(maxEntries)
        val restored = lines.mapNotNull { jsonToEntry(it)?.let { e -> sanitizedEntry(e) } }
        if (restored.isNotEmpty()) {
            synchronized(lock) {
                entries.addAll(restored)
                _revision += 1L
            }
        }
    }

    private fun loadPersistedTailAsync() {
        val file = persistenceFile ?: return
        IO_EXECUTOR.execute {
            val content = runCatching {
                if (file.exists()) file.readText(Charsets.UTF_8) else null
            }.getOrNull() ?: return@execute
            val lines = content.lineSequence().filter { it.isNotBlank() }.toList().takeLast(maxEntries)
            val restored = lines.mapNotNull { jsonToEntry(it)?.let { e -> sanitizedEntry(e) } }
            if (restored.isEmpty()) return@execute
            synchronized(lock) {
                val merged = ArrayList<DiagnosticEntry>(restored.size + entries.size)
                merged.addAll(restored)
                merged.addAll(entries)
                entries.clear()
                if (merged.size > maxEntries) {
                    entries.addAll(merged.subList(merged.size - maxEntries, merged.size))
                } else {
                    entries.addAll(merged)
                }
                _revision += 1L
            }
            onEntriesChanged?.invoke()
        }
    }

    companion object {
        private val IO_EXECUTOR = Executors.newSingleThreadExecutor { r ->
            Thread(r, "NinebotHUD-DiagIO").apply { isDaemon = true }
        }

        private fun safeJsonDouble(v: Double?): Any =
            if (v != null && v.isFinite()) v else JSONObject.NULL

        private fun safeJsonRounded1(v: Double): Any =
            if (v.isFinite()) kotlin.math.round(v * 10.0) / 10.0 else 0.0

        private fun sanitizedEntry(e: DiagnosticEntry): DiagnosticEntry = DiagnosticEntry(
            id = e.id,
            timestampMillis = e.timestampMillis,
            level = e.level,
            category = e.category,
            code = e.code,
            message = DiagnosticDoctor.maskSensitiveText(e.message),
            metadata = e.metadata.mapValues { (_, v) -> DiagnosticDoctor.maskSensitiveText(v) }
        )

        private fun entryToJson(e: DiagnosticEntry): JSONObject = JSONObject().apply {
            put("id", e.id)
            put("ts", e.timestampMillis)
            put("level", e.level.name)
            put("category", e.category.name)
            put("code", e.code)
            put("message", e.message)
            put("meta", JSONObject(e.metadata))
        }

        private fun jsonToEntry(line: String): DiagnosticEntry? = runCatching {
            val j = runCatching { JSONObject(line) }.getOrNull()
            val levelStr = j?.let { runCatching { it.optString("level", "") }.getOrDefault("") }.orEmpty()
            val catStr = j?.let { runCatching { it.optString("category", "") }.getOrDefault("") }.orEmpty()
            if (j != null && levelStr.isNotEmpty() && catStr.isNotEmpty()) {
                val metaObj = j.optJSONObject("meta")
                val meta = mutableMapOf<String, String>()
                if (metaObj != null) {
                    val keys = metaObj.keys()
                    while (keys.hasNext()) {
                        val k = keys.next()
                        meta[k] = metaObj.optString(k)
                    }
                }
                return@runCatching DiagnosticEntry(
                    id = j.optString("id", UUID.randomUUID().toString()),
                    timestampMillis = j.optLong("ts", System.currentTimeMillis()),
                    level = DiagnosticLevel.valueOf(levelStr),
                    category = DiagnosticCategory.valueOf(catStr),
                    code = j.optString("code", "EVENT"),
                    message = j.optString("message", ""),
                    metadata = meta
                )
            }
            // 兼容本地 JVM 单测（Android stubbed org.json 返回空值时轻量解析 JSONL 字段）
            fun extractStr(key: String): String =
                Regex("\"$key\"\\s*:\\s*\"((?:\\\\.|[^\"])*)\"").find(line)?.groupValues?.get(1) ?: ""
            val lvl = extractStr("level").ifEmpty { return@runCatching null }
            val cat = extractStr("category").ifEmpty { return@runCatching null }
            val ts = Regex("\"ts\"\\s*:\\s*(\\d+)").find(line)?.groupValues?.get(1)?.toLongOrNull() ?: System.currentTimeMillis()
            DiagnosticEntry(
                id = extractStr("id").ifEmpty { UUID.randomUUID().toString() },
                timestampMillis = ts,
                level = DiagnosticLevel.valueOf(lvl),
                category = DiagnosticCategory.valueOf(cat),
                code = extractStr("code").ifEmpty { "EVENT" },
                message = extractStr("message"),
                metadata = emptyMap()
            )
        }.getOrNull()

        private fun persistEntry(entry: DiagnosticEntry, file: File, maxBytes: Int) {
            runCatching {
                file.parentFile?.mkdirs()
                if (file.exists() && file.length() > maxBytes) {
                    val bytes = file.readBytes()
                    val half = bytes.copyOfRange(bytes.size / 2, bytes.size)
                    val nl = half.indexOf('\n'.code.toByte())
                    val trimmed = if (nl >= 0 && nl + 1 < half.size) half.copyOfRange(nl + 1, half.size) else half
                    file.writeBytes(trimmed)
                }
                file.appendText(entryToJson(entry).toString() + "\n", Charsets.UTF_8)
            }
        }
    }
}

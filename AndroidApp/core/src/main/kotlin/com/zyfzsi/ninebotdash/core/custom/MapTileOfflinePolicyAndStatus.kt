// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core.custom

import com.zyfzsi.ninebotdash.core.navigation.GeoCoordMath
import com.zyfzsi.ninebotdash.core.navigation.NavigationGeoPoint
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt

// =============================================================================
// F08: Map Tile Provider Offline Capability & Network/Hotspot Reachability Policy
// =============================================================================

enum class MapTileProviderCapabilityKey(val rawValue: String) {
    AMAP_HD("amapHD"),
    AMAP_STATIC("amapStatic"),
    LOCAL_MBTILES("localMBTiles");

    companion object {
        fun fromRaw(raw: String?): MapTileProviderCapabilityKey =
            entries.firstOrNull { it.rawValue == raw } ?: AMAP_HD
    }
}

data class MapTileProviderOfflineCapability(
    val key: MapTileProviderCapabilityKey,
    val supportsPersistentOfflineCache: Boolean,
    val requiresNetwork: Boolean,
    val allowsSilentNetworkFallback: Boolean,
    val badgeText: String,
    val cacheScopeSummary: String,
    val licenseNotice: String,
    val offlineNavigationDisclaimer: String = STANDARD_OFFLINE_NAV_DISCLAIMER
) {
    companion object {
        const val STANDARD_OFFLINE_NAV_DISCLAIMER: String =
            "离线底图仅提供无网络时的地图背景，不等于完整离线导航；目的地搜索与偏航重算仍需联网。"

        fun forProvider(key: MapTileProviderCapabilityKey): MapTileProviderOfflineCapability = when (key) {
            MapTileProviderCapabilityKey.AMAP_HD -> MapTileProviderOfflineCapability(
                key = key,
                supportsPersistentOfflineCache = false,
                requiresNetwork = true,
                allowsSilentNetworkFallback = false,
                badgeText = "仅在线 · 不可持久离线缓存",
                cacheScopeSummary = "仅保留当前会话临时内存缓存（最多 24 格底图 + 64 张子瓦片 LRU 及 1 格边缘邻近预取），退出或切源后清空。",
                licenseNotice = "高清高德 2x 瓦片非官方离线缓存接口，受服务条款限制不支持沿途批量抓取或持久化离线存储。"
            )
            MapTileProviderCapabilityKey.AMAP_STATIC -> MapTileProviderOfflineCapability(
                key = key,
                supportsPersistentOfflineCache = false,
                requiresNetwork = true,
                allowsSilentNetworkFallback = false,
                badgeText = "仅在线 · 不可持久离线缓存",
                cacheScopeSummary = "仅保留当前会话临时内存缓存（最多 24 格 LRU 及 1 格边缘邻近预取），不落盘保存。",
                licenseNotice = "高德开放平台静态图 Web 服务协议禁止直接存储、持久缓存或批量抓取地图图片，仅限按需实时展示。"
            )
            MapTileProviderCapabilityKey.LOCAL_MBTILES -> MapTileProviderOfflineCapability(
                key = key,
                supportsPersistentOfflineCache = true,
                requiresNetwork = false,
                allowsSilentNetworkFallback = false,
                badgeText = "支持断网离线底图",
                cacheScopeSummary = "从您自行导入的本地合法 MBTiles 栅格包（PNG/JPEG/WebP）只读渲染，支持沿途有界滚动预热、限额与 LRU 淘汰；不修改原始导入包。",
                licenseNotice = "仅读取本地已导入包；若路线超出包覆盖范围或缺少瓦片，将明确提示并降级为矢量路线，绝不静默联网或外发位置。"
            )
        }
    }
}

/** Actual OS network transport used by a verifiable HTTP request (NEVER inferred from default path alone). */
enum class MapNetworkTransportKind {
    WIFI,
    CELLULAR,
    OTHER,
    UNKNOWN
}

/** Verifiable transport & OS network identity (`Network.networkHandle`) actually used by an HTTP connection. */
data class MapRequestNetworkAttribution(
    val transport: MapNetworkTransportKind,
    val networkId: String? = null
)

/** Passively recorded verifiable real network request receipt (NEVER from cache hit; NEVER active probe). */
data class MapOnlineRequestObservation(
    val succeeded: Boolean,
    val uptimeSec: Double,
    val errorCategory: String? = null
)

/** Network path generation fingerprint: any change (including same-IP different Network handle) clears stale receipts. */
data class MapNetworkPathFingerprint(
    val pathSatisfied: Boolean,
    val usesWifi: Boolean,
    val usesCellular: Boolean,
    val wifiIPv4: String?,
    val configuredDashboardTargetIP: String?,
    val activeNetworkId: String? = null
)

data class MapNetworkPathSnapshot(
    val pathSatisfied: Boolean,
    val usesWifi: Boolean,
    val usesCellular: Boolean,
    val isExpensive: Boolean = false,
    val isConstrained: Boolean = false,
    val wifiIPv4: String? = null,
    val configuredDashboardTargetIP: String? = null,
    val activeNetworkId: String? = null,
    val isDashboardStreamActive: Boolean = false,
    val isVehicleBLEConnected: Boolean = false,
    val nowUptimeSec: Double = 0.0,
    val recentObservation: MapOnlineRequestObservation? = null,
    val consecutiveOnlineFailures: Int = 0
) {
    val pathFingerprint: MapNetworkPathFingerprint
        get() = MapNetworkPathFingerprint(
            pathSatisfied = pathSatisfied,
            usesWifi = usesWifi,
            usesCellular = usesCellular,
            wifiIPv4 = wifiIPv4?.trim()?.takeIf { it.isNotEmpty() },
            configuredDashboardTargetIP = configuredDashboardTargetIP?.trim()?.takeIf { it.isNotEmpty() },
            activeNetworkId = activeNetworkId?.trim()?.takeIf { it.isNotEmpty() }
        )
}

sealed class MapNetworkConnectivityState {
    object Offline : MapNetworkConnectivityState()
    data class DashboardHotspotNoInternet(val subnetSummary: String) : MapNetworkConnectivityState()
    data class DashboardHotspotWithCellularFallback(val subnetSummary: String) : MapNetworkConnectivityState()
    object WifiInternetConfirmed : MapNetworkConnectivityState()
    object WifiPendingVerification : MapNetworkConnectivityState()
    data class WifiDegradedOrUnreachable(val recentErrorCategory: String) : MapNetworkConnectivityState()
    object CellularOnly : MapNetworkConnectivityState()
    data class CellularDegraded(val recentErrorCategory: String) : MapNetworkConnectivityState()

    val isConfirmedInternetWifi: Boolean get() = this is WifiInternetConfirmed
    val isDashboardHotspot: Boolean
        get() = this is DashboardHotspotNoInternet || this is DashboardHotspotWithCellularFallback
    val isOfflineOrDegraded: Boolean
        get() = this is Offline || this is DashboardHotspotNoInternet ||
            this is WifiDegradedOrUnreachable || this is CellularDegraded

    val shortLabel: String
        get() = when (this) {
            Offline -> "无网络连接"
            is DashboardHotspotNoInternet -> "仪表热点（无互联网）"
            is DashboardHotspotWithCellularFallback -> "仪表热点（蜂窝回落）"
            WifiInternetConfirmed -> "可用 Wi-Fi（已验证）"
            WifiPendingVerification -> "已连 Wi-Fi（连通待验证）"
            is WifiDegradedOrUnreachable -> "Wi-Fi 弱网/不可达"
            CellularOnly -> "蜂窝数据网络"
            is CellularDegraded -> "蜂窝弱网/受限"
        }

    val detailDescription: String
        get() = when (this) {
            Offline -> "当前设备无可用网络；在线底图与偏航重算暂不可用，若已选用本地 MBTiles 离线包可在覆盖范围内继续显示底图。"
            is DashboardHotspotNoInternet -> "当前 Wi-Fi 位于仪表投屏热点（$subnetSummary），不具备互联网访问能力，不会被误判为可联网 Wi-Fi。"
            is DashboardHotspotWithCellularFallback -> "当前 Wi-Fi 位于仪表投屏热点（$subnetSummary），非可联网 Wi-Fi；在线请求将依赖蜂窝数据回落。"
            WifiInternetConfirmed -> "当前连接非仪表 Wi-Fi，且当前路径近期真实网络请求已确认互联网可达。"
            WifiPendingVerification -> "已连接非仪表 Wi-Fi，系统报告链路就绪，但当前路径尚未有近期真实网络请求验证互联网可达（未发起额外探活）。"
            is WifiDegradedOrUnreachable -> "当前 Wi-Fi 近期在线底图/算路请求异常（$recentErrorCategory），互联网可能不可用或处于弱网；投屏渲染已非阻塞降级。"
            CellularOnly -> "当前通过蜂窝数据联网，非 Wi-Fi 连接。"
            is CellularDegraded -> "当前蜂窝网络近期请求异常（$recentErrorCategory），在线底图已自动降级以保障投屏流畅。"
        }
}

object MapNetworkReachabilityClassifier {
    const val OBSERVATION_FRESH_WINDOW_SEC: Double = 180.0

    fun classify(snapshot: MapNetworkPathSnapshot): MapNetworkConnectivityState {
        val detectedHotspot = detectConfirmedDashboardHotspot(snapshot)
        if (detectedHotspot != null) {
            return if (snapshot.pathSatisfied && snapshot.usesCellular) {
                MapNetworkConnectivityState.DashboardHotspotWithCellularFallback(detectedHotspot)
            } else {
                MapNetworkConnectivityState.DashboardHotspotNoInternet(detectedHotspot)
            }
        }

        if (!snapshot.pathSatisfied) {
            return MapNetworkConnectivityState.Offline
        }

        val freshObs = snapshot.recentObservation?.takeIf { obs ->
            val age = snapshot.nowUptimeSec - obs.uptimeSec
            age.isFinite() && age >= -1.0 && age <= OBSERVATION_FRESH_WINDOW_SEC
        }

        if (snapshot.usesWifi) {
            if (freshObs != null) {
                if (freshObs.succeeded && snapshot.consecutiveOnlineFailures == 0) {
                    return MapNetworkConnectivityState.WifiInternetConfirmed
                }
                if (!freshObs.succeeded || snapshot.consecutiveOnlineFailures > 0) {
                    return MapNetworkConnectivityState.WifiDegradedOrUnreachable(
                        freshObs.errorCategory ?: "network_degraded"
                    )
                }
            }
            return MapNetworkConnectivityState.WifiPendingVerification
        }

        if (snapshot.usesCellular) {
            if (freshObs != null && !freshObs.succeeded) {
                return MapNetworkConnectivityState.CellularDegraded(
                    freshObs.errorCategory ?: "network_degraded"
                )
            }
            if (snapshot.isConstrained) {
                return MapNetworkConnectivityState.CellularDegraded("constrained_network")
            }
            return MapNetworkConnectivityState.CellularOnly
        }

        return MapNetworkConnectivityState.Offline
    }

    private fun detectConfirmedDashboardHotspot(snapshot: MapNetworkPathSnapshot): String? {
        val wifiIP = snapshot.wifiIPv4?.trim()?.takeIf { it.isNotEmpty() } ?: return null
        val targetIP = snapshot.configuredDashboardTargetIP?.trim()?.takeIf { it.isNotEmpty() }

        // Unambiguous Ninebot / Zeeho dashboard AP subnets
        if (wifiIP.startsWith("192.168.100.") || wifiIP.startsWith("192.168.42.")) {
            val prefix = wifiIP.substringBeforeLast('.')
            return "$prefix.1"
        }
        // Configured target IP in same /24 subnet as current Wi-Fi
        if (targetIP != null && targetIP.count { it == '.' } == 3 && wifiIP.count { it == '.' } == 3) {
            val targetSubnet = targetIP.substringBeforeLast('.')
            val wifiSubnet = wifiIP.substringBeforeLast('.')
            if (targetSubnet == wifiSubnet && (snapshot.isDashboardStreamActive || snapshot.isVehicleBLEConnected)) {
                return targetIP
            }
        }
        if (snapshot.isDashboardStreamActive || snapshot.isVehicleBLEConnected) {
            if (wifiIP.startsWith("192.168.0.") && wifiIP != "192.168.0.1") {
                return "192.168.0.1"
            }
            if (wifiIP.startsWith("192.168.43.") && wifiIP != "192.168.43.1") {
                return "192.168.43.1"
            }
        }
        return null
    }
}

/**
 * Thread-safe passive network receipt tracker scoped by [MapNetworkPathFingerprint] generation.
 * - Changing network path (e.g., cellular -> no-internet Wi-Fi, or dashboard AP change) clears prior observations.
 * - Cache hits MUST NEVER call [recordRealNetworkSuccess]; only verifiable network responses may update state.
 */
class MapTileNetworkReceiptTracker {
    private val lock = Any()
    private var currentFingerprint: MapNetworkPathFingerprint? = null
    private var pathGeneration: Long = 0L
    private var recentObservation: MapOnlineRequestObservation? = null
    private var consecutiveFailures: Int = 0
    private var latestSnapshot: MapNetworkPathSnapshot = MapNetworkPathSnapshot(
        pathSatisfied = false,
        usesWifi = false,
        usesCellular = false
    )

    fun currentPathGeneration(): Long = synchronized(lock) { pathGeneration }

    fun updatePath(snapshot: MapNetworkPathSnapshot): MapNetworkConnectivityState = synchronized(lock) {
        val fp = snapshot.pathFingerprint
        if (currentFingerprint != fp) {
            currentFingerprint = fp
            pathGeneration += 1L
            recentObservation = null
            consecutiveFailures = 0
        }
        latestSnapshot = snapshot.copy(
            recentObservation = recentObservation,
            consecutiveOnlineFailures = consecutiveFailures
        )
        MapNetworkReachabilityClassifier.classify(latestSnapshot)
    }

    fun recordRealNetworkReceipt(
        succeeded: Boolean,
        uptimeSec: Double,
        forPathGeneration: Long? = null,
        errorCategory: String? = null,
        actualNetworkAttribution: MapRequestNetworkAttribution? = null
    ): MapNetworkConnectivityState = synchronized(lock) {
        if (currentFingerprint == null || pathGeneration <= 0L) {
            // Unknown / unobserved network path MUST NEVER be recorded as Wi-Fi or cellular proof.
            return@synchronized MapNetworkReachabilityClassifier.classify(latestSnapshot.copy(nowUptimeSec = uptimeSec))
        }
        if (forPathGeneration != null && (forPathGeneration <= 0L || forPathGeneration != pathGeneration)) {
            // Stale or unknown-generation receipt from an old network path -> ignore!
            return@synchronized MapNetworkReachabilityClassifier.classify(latestSnapshot.copy(nowUptimeSec = uptimeSec))
        }
        // Strict transport & network-identity attribution:
        // When active default path is Wi-Fi, a request that cannot PROVE it ran on this exact Wi-Fi Network
        // (e.g. attribution missing/unknown, ran over cellular fallback, or different Network handle)
        // MUST NEVER verify or mark the current Wi-Fi as internet-reachable!
        if (latestSnapshot.usesWifi) {
            val attr = actualNetworkAttribution
            if (attr == null || attr.transport != MapNetworkTransportKind.WIFI) {
                return@synchronized MapNetworkReachabilityClassifier.classify(latestSnapshot.copy(nowUptimeSec = uptimeSec))
            }
            val expectedNetId = latestSnapshot.activeNetworkId?.trim()?.takeIf { it.isNotEmpty() }
            if (expectedNetId != null) {
                val actualNetId = attr.networkId?.trim()?.takeIf { it.isNotEmpty() }
                if (actualNetId != expectedNetId) {
                    return@synchronized MapNetworkReachabilityClassifier.classify(latestSnapshot.copy(nowUptimeSec = uptimeSec))
                }
            }
        } else if (!latestSnapshot.usesWifi && latestSnapshot.usesCellular && actualNetworkAttribution != null) {
            if (actualNetworkAttribution.transport != MapNetworkTransportKind.CELLULAR) {
                return@synchronized MapNetworkReachabilityClassifier.classify(latestSnapshot.copy(nowUptimeSec = uptimeSec))
            }
        }
        recentObservation = MapOnlineRequestObservation(
            succeeded = succeeded,
            uptimeSec = uptimeSec,
            errorCategory = if (succeeded) null else (errorCategory ?: "network_error")
        )
        consecutiveFailures = if (succeeded) 0 else (consecutiveFailures + 1)
        latestSnapshot = latestSnapshot.copy(
            nowUptimeSec = uptimeSec,
            recentObservation = recentObservation,
            consecutiveOnlineFailures = consecutiveFailures
        )
        MapNetworkReachabilityClassifier.classify(latestSnapshot)
    }

    fun currentState(nowUptimeSec: Double): MapNetworkConnectivityState = synchronized(lock) {
        MapNetworkReachabilityClassifier.classify(latestSnapshot.copy(nowUptimeSec = nowUptimeSec))
    }
}

// =============================================================================
// F08: MBTiles Models, Header/Dimension Inspector & Bounded Corridor Planner
// =============================================================================

enum class MBTilesScheme(val rawValue: String) {
    TMS("tms"),
    XYZ("xyz");

    companion object {
        fun fromRaw(raw: String?): MBTilesScheme = when (raw?.trim()?.lowercase()) {
            "xyz" -> XYZ
            else -> TMS
        }
    }
}

enum class MBTilesRasterFormat(val rawValue: String, val displayName: String) {
    PNG("png", "PNG"),
    JPG("jpg", "JPEG"),
    JPEG("jpeg", "JPEG"),
    WEBP("webp", "WebP");

    companion object {
        fun parse(raw: String?): MBTilesRasterFormat? = when (raw?.trim()?.lowercase()) {
            "png" -> PNG
            "jpg" -> JPG
            "jpeg" -> JPEG
            "webp" -> WEBP
            else -> null
        }
    }
}

enum class MBTilesCoordinateSystem(
    val rawValue: String,
    val title: String,
    val shortTitle: String
) {
    WGS84_WEB_MERCATOR(
        "wgs84WebMercator",
        "WGS-84（标准 MBTiles，国内自动对齐 GCJ-02）",
        "WGS-84"
    ),
    GCJ02_WEB_MERCATOR(
        "gcj02WebMercator",
        "GCJ-02（国内火星坐标系，不二次转换）",
        "GCJ-02"
    );

    companion object {
        fun fromRaw(raw: String?): MBTilesCoordinateSystem = when (raw?.trim()) {
            "gcj02WebMercator", "gcj02", "GCJ02" -> GCJ02_WEB_MERCATOR
            else -> WGS84_WEB_MERCATOR
        }
    }
}

data class MBTilesBounds(
    val minLon: Double,
    val minLat: Double,
    val maxLon: Double,
    val maxLat: Double
) {
    fun contains(lat: Double, lon: Double, marginDegrees: Double = 0.0): Boolean =
        lon >= (minLon - marginDegrees) &&
            lon <= (maxLon + marginDegrees) &&
            lat >= (minLat - marginDegrees) &&
            lat <= (maxLat + marginDegrees)

    val summaryText: String
        get() = String.format(java.util.Locale.US, "%.3f°~%.3f°N, %.3f°~%.3f°E", minLat, maxLat, minLon, maxLon)

    companion object {
        fun parse(raw: String?): MBTilesBounds? {
            if (raw.isNullOrBlank()) return null
            val parts = raw.split(",").mapNotNull { it.trim().toDoubleOrNull() }
            if (parts.size != 4 || parts.any { !it.isFinite() }) return null
            val (minLon, minLat, maxLon, maxLat) = parts
            if (minLon < -180.0 || maxLon > 180.0 || minLon > maxLon) return null
            if (minLat < -85.05113 || maxLat > 85.05113 || minLat > maxLat) return null
            return MBTilesBounds(minLon, minLat, maxLon, maxLat)
        }
    }
}

data class LocalMBTilesPack(
    val id: String,
    val displayName: String,
    val managedFileName: String,
    val originalFileName: String,
    val fileSizeBytes: Long,
    val format: MBTilesRasterFormat,
    val scheme: MBTilesScheme,
    val coordinateSystem: MBTilesCoordinateSystem,
    val minZoom: Int,
    val maxZoom: Int,
    val tileCount: Int,
    val bounds: MBTilesBounds?,
    val importedAtSec: Double
) {
    val zoomRangeSummary: String get() = "z$minZoom–z$maxZoom"
}

data class LocalMBTilesInspection(
    val name: String,
    val format: MBTilesRasterFormat,
    val scheme: MBTilesScheme,
    val coordinateSystem: MBTilesCoordinateSystem,
    val minZoom: Int,
    val maxZoom: Int,
    val tileCount: Int,
    val bounds: MBTilesBounds?
)

sealed class LocalMBTilesStorageState {
    object Healthy : LocalMBTilesStorageState()
    data class Corrupted(val detail: String) : LocalMBTilesStorageState()
    data class ReadFailed(val detail: String) : LocalMBTilesStorageState()

    val isHealthy: Boolean get() = this is Healthy
}

sealed class LocalMBTilesError(message: String) : Exception(message) {
    object SourceFileNotFound : LocalMBTilesError("未找到要导入的 MBTiles 文件，请确认文件仍在本地可用。")
    class InvalidSQLiteContainer(val detail: String) :
        LocalMBTilesError("文件不是有效的 MBTiles（SQLite）地图包：$detail")
    class MissingRequiredTables(val detail: String) :
        LocalMBTilesError("MBTiles 缺少必需的数据表或列：$detail")
    class UnsupportedTileFormat(val rawFormat: String) :
        LocalMBTilesError("暂不支持该瓦片格式（$rawFormat）；仅支持 PNG / JPEG / WebP 栅格 MBTiles 包，不支持 PBF/MVT 矢量包。")
    object EmptyPack : LocalMBTilesError("该 MBTiles 包不包含任何可用瓦片，已拒绝导入。")
    class CorruptedTilePayload(val detail: String) :
        LocalMBTilesError("MBTiles 内瓦片图像数据损坏或无法解码：$detail")
    class TileExceedsSafetyLimit(val detail: String) :
        LocalMBTilesError("单张瓦片超出安全内存限制，已拒绝以防内存失控：$detail")
    class StorageQuotaExceeded(val requiredBytes: Long, val quotaBytes: Long, val currentUsedBytes: Long) :
        LocalMBTilesError(
            String.format(
                java.util.Locale.US,
                "超出离线地图容量上限：当前包需 %.1f MB，剩余配额仅 %.1f MB，请先清理旧包或残留文件。",
                requiredBytes / (1024.0 * 1024.0),
                max(0L, quotaBytes - currentUsedBytes) / (1024.0 * 1024.0)
            )
        )
    class InsufficientDiskSpace(val requiredBytes: Long, val availableBytes: Long) :
        LocalMBTilesError(
            String.format(
                java.util.Locale.US,
                "设备可用存储空间不足：导入至少需 %.1f MB（含安全余量），当前仅剩 %.1f MB。",
                requiredBytes / (1024.0 * 1024.0),
                availableBytes / (1024.0 * 1024.0)
            )
        )
    object Cancelled : LocalMBTilesError("已取消导入，临时文件已清理，原始地图包未受影响。")
    class StorageProtected(val detail: String) :
        LocalMBTilesError("离线包索引文件处于异常保护状态，为防止覆盖已有记录已中止写入：$detail")
    class PackNotFound(val packId: String) : LocalMBTilesError("未找到指定的离线地图包（$packId）。")
    class IOFailed(val detail: String) : LocalMBTilesError("本地离线包读写失败：$detail")
}

/** Pure-Kotlin raster header & dimension parser for PNG / JPEG / WebP (runs BEFORE full bitmap allocation). */
object MBTilesRasterHeaderInspector {
    const val MAX_SINGLE_TILE_BYTES: Int = 4 * 1024 * 1024
    const val MAX_SINGLE_TILE_DIMENSION_PX: Int = 2048

    data class RasterHeaderInfo(
        val format: MBTilesRasterFormat,
        val widthPx: Int,
        val heightPx: Int
    )

    fun inspectAndValidate(
        bytes: ByteArray,
        maxBytes: Int = MAX_SINGLE_TILE_BYTES,
        maxDimensionPx: Int = MAX_SINGLE_TILE_DIMENSION_PX
    ): RasterHeaderInfo {
        if (bytes.isEmpty()) {
            throw LocalMBTilesError.CorruptedTilePayload("瓦片数据为空")
        }
        if (bytes.size > maxBytes) {
            throw LocalMBTilesError.TileExceedsSafetyLimit(
                "单瓦片 ${bytes.size} 字节超过上限 $maxBytes 字节"
            )
        }
        // Reject gzipped PBF/MVT vector tiles early
        if (bytes.size >= 2 && (bytes[0].toInt() and 0xFF) == 0x1F && (bytes[1].toInt() and 0xFF) == 0x8B) {
            throw LocalMBTilesError.UnsupportedTileFormat("gzip/pbf")
        }

        val info = parsePng(bytes) ?: parseJpeg(bytes) ?: parseWebp(bytes)
            ?: throw LocalMBTilesError.CorruptedTilePayload("无法识别 PNG/JPEG/WebP 栅格图像头")

        if (info.widthPx <= 0 || info.heightPx <= 0) {
            throw LocalMBTilesError.CorruptedTilePayload("图像尺寸无效 (${info.widthPx}x${info.heightPx})")
        }
        if (info.widthPx > maxDimensionPx || info.heightPx > maxDimensionPx) {
            throw LocalMBTilesError.TileExceedsSafetyLimit(
                "单瓦片像素尺寸 ${info.widthPx}x${info.heightPx} 超过安全上限 ${maxDimensionPx}px"
            )
        }
        return info
    }

    private fun parsePng(b: ByteArray): RasterHeaderInfo? {
        if (b.size < 24) return null
        val sig = intArrayOf(0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A)
        for (i in sig.indices) {
            if ((b[i].toInt() and 0xFF) != sig[i]) return null
        }
        val w = readBE32(b, 16)
        val h = readBE32(b, 20)
        return RasterHeaderInfo(MBTilesRasterFormat.PNG, w, h)
    }

    private fun parseJpeg(b: ByteArray): RasterHeaderInfo? {
        if (b.size < 4 || (b[0].toInt() and 0xFF) != 0xFF || (b[1].toInt() and 0xFF) != 0xD8) return null
        var i = 2
        while (i + 3 < b.size) {
            while (i < b.size && (b[i].toInt() and 0xFF) != 0xFF) i++
            while (i < b.size && (b[i].toInt() and 0xFF) == 0xFF) i++
            if (i >= b.size) break
            val marker = b[i].toInt() and 0xFF
            i++
            if (marker == 0xD9 || marker == 0xDA) break
            if (marker == 0x01 || (marker in 0xD0..0xD7)) continue
            if (i + 1 >= b.size) break
            val segLen = readBE16(b, i)
            if (segLen < 2 || i + segLen > b.size) break
            val isSof = marker in listOf(0xC0, 0xC1, 0xC2, 0xC3, 0xC5, 0xC6, 0xC7, 0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF)
            if (isSof && i + 6 < b.size) {
                val h = readBE16(b, i + 3)
                val w = readBE16(b, i + 5)
                return RasterHeaderInfo(MBTilesRasterFormat.JPEG, w, h)
            }
            i += segLen
        }
        return null
    }

    private fun parseWebp(b: ByteArray): RasterHeaderInfo? {
        if (b.size < 30) return null
        if (b[0] != 'R'.code.toByte() || b[1] != 'I'.code.toByte() || b[2] != 'F'.code.toByte() || b[3] != 'F'.code.toByte()) return null
        if (b[8] != 'W'.code.toByte() || b[9] != 'E'.code.toByte() || b[10] != 'B'.code.toByte() || b[11] != 'P'.code.toByte()) return null
        val chunk = String(b, 12, 4, Charsets.US_ASCII)
        return when (chunk) {
            "VP8 " -> {
                if (b.size < 30) return null
                val w = (readLE16(b, 26) and 0x3FFF)
                val h = (readLE16(b, 28) and 0x3FFF)
                RasterHeaderInfo(MBTilesRasterFormat.WEBP, w, h)
            }
            "VP8L" -> {
                if (b.size < 25) return null
                val bits = readLE32(b, 21)
                val w = (bits and 0x3FFF) + 1
                val h = ((bits ushr 14) and 0x3FFF) + 1
                RasterHeaderInfo(MBTilesRasterFormat.WEBP, w, h)
            }
            "VP8X" -> {
                if (b.size < 30) return null
                val w = 1 + ((b[24].toInt() and 0xFF) or ((b[25].toInt() and 0xFF) shl 8) or ((b[26].toInt() and 0xFF) shl 16))
                val h = 1 + ((b[27].toInt() and 0xFF) or ((b[28].toInt() and 0xFF) shl 8) or ((b[29].toInt() and 0xFF) shl 16))
                RasterHeaderInfo(MBTilesRasterFormat.WEBP, w, h)
            }
            else -> null
        }
    }

    private fun readBE16(b: ByteArray, off: Int): Int =
        ((b[off].toInt() and 0xFF) shl 8) or (b[off + 1].toInt() and 0xFF)

    private fun readBE32(b: ByteArray, off: Int): Int =
        ((b[off].toInt() and 0xFF) shl 24) or
            ((b[off + 1].toInt() and 0xFF) shl 16) or
            ((b[off + 2].toInt() and 0xFF) shl 8) or
            (b[off + 3].toInt() and 0xFF)

    private fun readLE16(b: ByteArray, off: Int): Int =
        (b[off].toInt() and 0xFF) or ((b[off + 1].toInt() and 0xFF) shl 8)

    private fun readLE32(b: ByteArray, off: Int): Int =
        (b[off].toInt() and 0xFF) or
            ((b[off + 1].toInt() and 0xFF) shl 8) or
            ((b[off + 2].toInt() and 0xFF) shl 16) or
            ((b[off + 3].toInt() and 0xFF) shl 24)
}

// =============================================================================
// F08: Bounded Lookahead Corridor Warmup Models & Pure Planner
// =============================================================================

data class OfflineCorridorWarmupStatus(
    val phase: Phase = Phase.IDLE,
    val packId: String? = null,
    val packName: String? = null,
    val routeLabel: String = "",
    val totalCorridorCells: Int = 0,
    val processedCells: Int = 0,
    val warmedHitCells: Int = 0,
    val partialCoverageCells: Int = 0,
    val skippedAlreadyCachedCells: Int = 0,
    val missingCoverageCells: Int = 0,
    val cachedEntryCount: Int = 0,
    val estimatedCacheBytes: Long = 0L,
    val isIncrementalReroute: Boolean = false,
    val lastMissingReason: String? = null
) {
    enum class Phase(val rawValue: String) {
        IDLE("idle"),
        WARMING("warming"),
        COMPLETED("completed"),
        CANCELLED("cancelled"),
        NO_ACTIVE_PACK("noActivePack")
    }

    val progress: Double
        get() = if (totalCorridorCells <= 0) {
            if (phase == Phase.COMPLETED) 1.0 else 0.0
        } else {
            (processedCells.toDouble() / totalCorridorCells.toDouble()).coerceIn(0.0, 1.0)
        }

    val hasMissingCoverage: Boolean get() = missingCoverageCells > 0 || partialCoverageCells > 0
}

data class OfflineCorridorWarmupConfig(
    val maxCachedEntries: Int = 96,
    val maxCachedBytes: Long = 48L * 1024L * 1024L,
    val ttlSeconds: Double = 30.0 * 60.0,
    val maxLookaheadCellsPerWindow: Int = 48,
    val corridorBufferSteps: Int = 1,
    val lookaheadAdvanceTriggerMeters: Double = 350.0
)

object OfflineCorridorPlanner {
    const val DEFAULT_TILE_ZOOM: Int = 16
    const val DEFAULT_TILE_SIZE_PX: Int = 512
    const val FULL_SCREEN_TILE_SIZE_PX: Int = 1024
    const val DEFAULT_GRID_STEP_PX: Double = 256.0
    const val FULL_SCREEN_GRID_STEP_PX: Double = 512.0

    fun effectiveWindowCellLimit(
        config: OfflineCorridorWarmupConfig,
        fullScreenCoverage: Boolean
    ): Int {
        val sizePx = if (fullScreenCoverage) FULL_SCREEN_TILE_SIZE_PX else DEFAULT_TILE_SIZE_PX
        val bytesPerCell = sizePx.toLong() * sizePx.toLong() * 4L
        val byBytes = max(1, (config.maxCachedBytes / max(1L, bytesPerCell)).toInt())
        val safeByBytes = if (byBytes > 2) byBytes - 1 else byBytes
        val safeByEntries = if (config.maxCachedEntries > 2) config.maxCachedEntries - 1 else config.maxCachedEntries
        return max(1, min(config.maxLookaheadCellsPerWindow, min(safeByBytes, safeByEntries)))
    }

    /**
     * Projects [currentPositionGcj02] onto the closest segment of [polylineGcj02] (never regressing
     * to the start vertex on sparse long segments!) and extracts ordered, deduplicated corridor cells
     * from the rider's current position forward up to [maxCells].
     */
    fun computeLookaheadCorridorCells(
        polylineGcj02: List<NavigationGeoPoint>,
        currentPositionGcj02: NavigationGeoPoint? = null,
        fullScreenCoverage: Boolean,
        zoom: Int = DEFAULT_TILE_ZOOM,
        bufferSteps: Int = 1,
        maxCells: Int = 48
    ): List<GeoCoordMath.QuantizedTileCell> {
        if (polylineGcj02.isEmpty() || maxCells <= 0) return emptyList()
        val gridStepPx = if (fullScreenCoverage) FULL_SCREEN_GRID_STEP_PX else DEFAULT_GRID_STEP_PX
        val clampedBuffer = bufferSteps.coerceIn(0, 2)
        val worldPolyline = polylineGcj02.map { GeoCoordMath.latLngToWorldPx(it, zoom) }

        var startSegIndex = 0
        var startSegT = 0.0
        if (currentPositionGcj02 != null && worldPolyline.size >= 2) {
            val curW = GeoCoordMath.latLngToWorldPx(currentPositionGcj02, zoom)
            var bestDistSq = Double.MAX_VALUE
            for (idx in 0 until worldPolyline.size - 1) {
                val a = worldPolyline[idx]
                val b = worldPolyline[idx + 1]
                val abX = b.x - a.x
                val abY = b.y - a.y
                val abLenSq = abX * abX + abY * abY
                val t = if (abLenSq > 1e-9) {
                    (((curW.x - a.x) * abX + (curW.y - a.y) * abY) / abLenSq).coerceIn(0.0, 1.0)
                } else {
                    0.0
                }
                val projX = a.x + abX * t
                val projY = a.y + abY * t
                val dx = curW.x - projX
                val dy = curW.y - projY
                val distSq = dx * dx + dy * dy
                if (distSq < bestDistSq) {
                    bestDistSq = distSq
                    startSegIndex = idx
                    startSegT = t
                }
            }
        }

        val seen = HashSet<String>(min(maxCells * 2, 128))
        val ordered = ArrayList<GeoCoordMath.QuantizedTileCell>(min(maxCells, 64))

        fun appendCell(cell: GeoCoordMath.QuantizedTileCell) {
            if (ordered.size >= maxCells) return
            if (seen.add(cell.cacheKey)) {
                ordered.add(cell)
            }
        }

        if (currentPositionGcj02 != null) {
            appendCell(GeoCoordMath.quantizedTileCell(currentPositionGcj02, zoom, gridStepPx))
        }

        val worldMax = (1 shl zoom) * 256.0
        fun appendPointWithBuffer(world: GeoCoordMath.MercatorPixel, headingDir: Pair<Double, Double>?) {
            if (ordered.size >= maxCells) return
            val geo = GeoCoordMath.worldPxToLatLng(world, zoom)
            val centerCell = GeoCoordMath.quantizedTileCell(geo, zoom, gridStepPx)
            appendCell(centerCell)
            if (clampedBuffer <= 0 || ordered.size >= maxCells) return

            if (headingDir != null) {
                val perpX = -headingDir.second
                val perpY = headingDir.first
                for (step in 1..clampedBuffer) {
                    val offset = step * gridStepPx
                    for (sign in listOf(-1.0, 1.0)) {
                        val nx = world.x + perpX * offset * sign
                        val ny = world.y + perpY * offset * sign
                        if (nx > 0.0 && nx < worldMax && ny > 0.0 && ny < worldMax) {
                            val nGeo = GeoCoordMath.worldPxToLatLng(GeoCoordMath.MercatorPixel(nx, ny), zoom)
                            appendCell(GeoCoordMath.quantizedTileCell(nGeo, zoom, gridStepPx))
                        }
                    }
                }
            }
        }

        if (worldPolyline.size == 1) {
            appendPointWithBuffer(worldPolyline[0], null)
            return ordered
        }

        val sampleStepPx = max(32.0, gridStepPx * 0.5)
        for (idx in startSegIndex until worldPolyline.size - 1) {
            if (ordered.size >= maxCells) break
            val a = worldPolyline[idx]
            val b = worldPolyline[idx + 1]
            val dx = b.x - a.x
            val dy = b.y - a.y
            val segLen = sqrt(dx * dx + dy * dy)
            val dir = if (segLen > 1e-6) (dx / segLen) to (dy / segLen) else null
            val tStart = if (idx == startSegIndex) startSegT else 0.0
            val startDist = segLen * tStart
            if (segLen <= 1e-6) {
                appendPointWithBuffer(a, dir)
                continue
            }
            var dist = startDist
            while (dist < segLen && ordered.size < maxCells) {
                val t = (dist / segLen).coerceIn(0.0, 1.0)
                appendPointWithBuffer(GeoCoordMath.MercatorPixel(a.x + dx * t, a.y + dy * t), dir)
                dist += sampleStepPx
            }
            if (ordered.size < maxCells) {
                appendPointWithBuffer(b, dir)
            }
        }
        return ordered
    }
}

/** Exact iterative inverse of GeoCoordMath.wgs84ToGcj02 (converges to <0.1m within 5 iterations). */
object MBTilesCoordConverter {
    fun gcj02ToWgs84(point: NavigationGeoPoint): NavigationGeoPoint {
        if (GeoCoordMath.isOutOfChina(point.latitude, point.longitude)) {
            return point
        }
        var wgsLat = point.latitude
        var wgsLng = point.longitude
        repeat(6) {
            val gcj = GeoCoordMath.wgs84ToGcj02(NavigationGeoPoint(wgsLat, wgsLng))
            val dLat = gcj.latitude - point.latitude
            val dLng = gcj.longitude - point.longitude
            wgsLat -= dLat
            wgsLng -= dLng
            if (kotlin.math.abs(dLat) < 1e-7 && kotlin.math.abs(dLng) < 1e-7) {
                return NavigationGeoPoint(wgsLat, wgsLng)
            }
        }
        return NavigationGeoPoint(wgsLat, wgsLng)
    }
}

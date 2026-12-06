package com.ninebotfighterhud.app.core.navigation

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import com.ninebotfighterhud.app.services.ValidatedNetworkRouter
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ColorMatrix
import android.graphics.ColorMatrixColorFilter
import android.graphics.Paint
import android.graphics.RectF
import android.os.SystemClock
import android.util.LruCache
import com.ninebotfighterhud.app.core.models.CyclingRouteMode
import com.ninebotfighterhud.app.core.models.GeoCoordinate
import com.ninebotfighterhud.app.core.models.ManeuverType
import com.ninebotfighterhud.app.core.models.NavRoute
import com.ninebotfighterhud.app.core.models.NavStep
import com.ninebotfighterhud.app.core.models.POITip
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import kotlin.math.abs
import kotlin.math.floor
import kotlin.math.roundToInt

sealed class AmapException(message: String) : Exception(message) {
    class EmptyKey : AmapException("请先在高德开放平台申请「Web服务」Key 并填入")
    class HttpStatus(val code: Int) : AmapException("高德服务响应异常（HTTP $code）")
    class ApiError(val code: String, val info: String) : AmapException(
        when (code) {
            "10001" -> "高德 Key 无效，请核对是否复制完整"
            "10009" -> "高德 Key 平台不匹配：必须选择「Web服务」平台，而非 Android/iOS SDK 平台"
            else -> "高德接口错误（$code）：$info"
        }
    )
    class EmptyRoute : AmapException("未规划出可用骑行路线")
    class NetworkUnavailable(detail: String) : AmapException("网络暂不可用（已自动回退雷达视图）：$detail")
}

class AmapWebService(private val appContext: Context? = null) {
    data class MapSnapshotResult(
        val bitmap: Bitmap,
        val centerGCJ02: GeoCoordinate,
        val zoom: Int,
        val metersPerPixel: Double,
        val safePanRadiusMeters: Double
    )

    private val tileCache = LruCache<String, Bitmap>(36)
    private val snapshotCache = LruCache<String, MapSnapshotResult>(6)
    private val cooldownLock = Any()
    private val failedCooldown = HashMap<String, Double>()

    suspend fun verifyKey(apiKey: String): String {
        val key = apiKey.trim()
        if (key.isEmpty()) throw AmapException.EmptyKey()
        val tips = searchInputTips("天安门", null, key)
        return if (tips.isEmpty()) "Key 校验通过（Web服务可用）" else "Key 校验通过，已连通高德 Web 服务"
    }

    suspend fun searchInputTips(
        keywords: String,
        nearGCJ02: GeoCoordinate?,
        apiKey: String
    ): List<POITip> = withContext(Dispatchers.IO) {
        val key = apiKey.trim()
        val query = keywords.trim()
        if (key.isEmpty()) throw AmapException.EmptyKey()
        if (query.isEmpty()) return@withContext emptyList()
        val sb = StringBuilder("https://restapi.amap.com/v3/assistant/inputtips")
            .append("?key=").append(enc(key))
            .append("&keywords=").append(enc(query))
            .append("&datatype=all")
        if (nearGCJ02 != null && nearGCJ02.isValid) {
            sb.append("&location=").append(enc(nearGCJ02.amapString))
        }
        val text = fetchText(sb.toString())
        parseInputTipsJSON(text)
    }

    /** 规划最多 3 条候选路线（用于出发前选路），若接口返回 `20000` 参数错误则自动降级为单路线重试 */
    suspend fun planRouteOptions(
        originGCJ02: GeoCoordinate,
        destinationGCJ02: GeoCoordinate,
        destinationName: String,
        mode: CyclingRouteMode,
        apiKey: String,
        maxAlternatives: Int = 3
    ): List<NavRoute> = withContext(Dispatchers.IO) {
        val clampedMax = maxAlternatives.coerceIn(1, 3)
        val url = buildDirectionURL(
            originGCJ02 = originGCJ02,
            destinationGCJ02 = destinationGCJ02,
            mode = mode,
            apiKey = apiKey,
            alternativeRouteCount = clampedMax
        )
        try {
            val text = fetchText(url)
            parseRoutesV5JSON(text, destinationName, destinationGCJ02, mode, maxRoutes = clampedMax)
        } catch (e: AmapException.ApiError) {
            if (e.code == "20000" && clampedMax > 1) {
                val fallbackUrl = buildDirectionURL(
                    originGCJ02 = originGCJ02,
                    destinationGCJ02 = destinationGCJ02,
                    mode = mode,
                    apiKey = apiKey,
                    alternativeRouteCount = 1
                )
                val text = fetchText(fallbackUrl)
                parseRoutesV5JSON(text, destinationName, destinationGCJ02, mode, maxRoutes = clampedMax)
            } else {
                throw e
            }
        }
    }

    suspend fun planRoute(
        originGCJ02: GeoCoordinate,
        destinationGCJ02: GeoCoordinate,
        destinationName: String,
        mode: CyclingRouteMode,
        apiKey: String
    ): NavRoute {
        val routes = planRouteOptions(
            originGCJ02 = originGCJ02,
            destinationGCJ02 = destinationGCJ02,
            destinationName = destinationName,
            mode = mode,
            apiKey = apiKey,
            maxAlternatives = 1
        )
        return routes.firstOrNull() ?: throw AmapException.EmptyRoute()
    }

    suspend fun fetchDarkStreetSnapshot(
        centerGCJ02: GeoCoordinate,
        zoom: Int = 17,
        lightMode: Boolean = false
    ): MapSnapshotResult? = coroutineScope {
        val (txDouble, tyDouble) = CoordinateTransform.tileCoordinates(centerGCJ02, zoom)
        val qx = (txDouble * (256.0 / 96.0)).roundToInt()
        val qy = (tyDouble * (256.0 / 96.0)).roundToInt()
        val snapKey = "${if (lightMode) "L2" else "D2"}_${zoom}_${qx}_${qy}"
        val now = SystemClock.elapsedRealtime() / 1000.0

        snapshotCache.get(snapKey)?.let { return@coroutineScope it }
        synchronized(cooldownLock) {
            val until = failedCooldown[snapKey]
            if (until != null && now < until) return@coroutineScope null
        }

        // 方案 A：高德 scale=2 高清 512px 瓦片 + 1280×1280 画布（半径 640px > pureMap 最远角 579px，360° 旋转零露边）
        val canvasSize = 1280
        val tileSize = 512.0
        val (xRange, yRange) = requiredTileRange(txDouble, tyDouble, canvasSize, tileSize)
        val expectedCount = (xRange.last - xRange.first + 1) * (yRange.last - yRange.first + 1)

        val tasks = xRange.flatMap { tx ->
            yRange.map { ty ->
                async(Dispatchers.IO) {
                    val bmp = fetchSingleTile(tx, ty, zoom, lightMode)
                    Triple(tx, ty, bmp)
                }
            }
        }
        val fetched = tasks.awaitAll().filter { it.third != null }
        if (fetched.isEmpty() || fetched.size * 2 < expectedCount) {
            synchronized(cooldownLock) {
                failedCooldown[snapKey] = (SystemClock.elapsedRealtime() / 1000.0) + 8.0
                if (failedCooldown.size > 64) failedCooldown.clear()
            }
            return@coroutineScope null
        }

        val stitched = Bitmap.createBitmap(canvasSize, canvasSize, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(stitched)
        canvas.drawColor(if (lightMode) Color.rgb(240, 245, 250) else Color.rgb(10, 15, 24))

        val centerPxX = txDouble * tileSize
        val centerPxY = tyDouble * tileSize
        val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)

        for ((tx, ty, bmp) in fetched) {
            if (bmp == null) continue
            val tilePxX = tx * tileSize
            val tilePxY = ty * tileSize
            val drawX = (canvasSize * 0.5 + (tilePxX - centerPxX)).toFloat()
            val drawY = (canvasSize * 0.5 + (tilePxY - centerPxY)).toFloat()
            canvas.drawBitmap(bmp, null, RectF(drawX, drawY, drawX + tileSize.toFloat(), drawY + tileSize.toFloat()), paint)
        }

        val mpp = CoordinateTransform.metersPerPixel(centerGCJ02.latitude, zoom) * 0.5
        val safePanRadiusMeters = kotlin.math.max(40.0, canvasSize * 0.5 - 580.0) * mpp
        val result = MapSnapshotResult(
            bitmap = stitched,
            centerGCJ02 = centerGCJ02,
            zoom = zoom,
            metersPerPixel = mpp,
            safePanRadiusMeters = safePanRadiusMeters
        )
        if (fetched.size == expectedCount) {
            snapshotCache.put(snapKey, result)
        }
        synchronized(cooldownLock) { failedCooldown.remove(snapKey) }
        result
    }

    private fun fetchSingleTile(x: Int, y: Int, z: Int, lightMode: Boolean): Bitmap? {
        val key = "${if (lightMode) "L2" else "D2"}_${z}_${x}_${y}"
        tileCache.get(key)?.let { return it }
        val shard = ((abs(x) + abs(y)) % 4) + 1
        val urlStr = "https://webrd0$shard.is.autonavi.com/appmaptile?lang=zh_cn&size=1&scale=2&style=8&x=$x&y=$y&z=$z"
        return runCatching {
            val conn = ValidatedNetworkRouter.openValidatedInternetConnection(appContext, URL(urlStr))
            conn.requestMethod = "GET"
            conn.setRequestProperty("User-Agent", "Mozilla/5.0")
            conn.connectTimeout = 6_000
            conn.readTimeout = 8_000
            try {
                if (conn.responseCode != 200) return@runCatching null
                val raw = BitmapFactory.decodeStream(conn.inputStream) ?: return@runCatching null
                val styled = if (lightMode) raw else {
                    try {
                        stylizeToFighterDarkMap(raw)
                    } finally {
                        raw.recycle()
                    }
                }
                tileCache.put(key, styled)
                styled
            } finally {
                conn.disconnect()
            }
        }.getOrNull()
    }

    /** 连续平滑色调映射暗黑路网着色（保留高德 2x 瓦片道路与中文路名抗锯齿，杜绝硬切色块） */
    private fun stylizeToFighterDarkMap(src: Bitmap): Bitmap {
        val w = src.width
        val h = src.height
        if (w <= 0 || h <= 0) return src.copy(Bitmap.Config.ARGB_8888, false)
        val pixels = IntArray(w * h)
        src.getPixels(pixels, 0, w, 0, 0, w, h)

        fun smoothstep(edge0: Float, edge1: Float, x: Float): Float {
            val t = ((x - edge0) / (edge1 - edge0)).coerceIn(0f, 1f)
            return t * t * (3f - 2f * t)
        }

        fun lerp(a: Float, b: Float, t: Float): Float = a + (b - a) * t

        for (i in pixels.indices) {
            val px = pixels[i]
            val r = ((px ushr 16) and 0xFF).toFloat()
            val g = ((px ushr 8) and 0xFF).toFloat()
            val b = (px and 0xFF).toFloat()
            val maxC = kotlin.math.max(r, kotlin.math.max(g, b))
            val minC = kotlin.math.min(r, kotlin.math.min(g, b))
            val sat = maxC - minC
            val lum = (r * 77f + g * 150f + b * 29f) / 256f

            // 1. 中性底图基色：低饱和像素按连续亮度曲线映射（地块深蓝黑 -> 建筑物/小路 -> 主白路平滑提亮；深色字标平滑反相提亮）
            val neutralWeight = 1f - smoothstep(10f, 34f, sat)
            val roadBright = smoothstep(236f, 253f, lum) * neutralWeight
            val midRoad = smoothstep(206f, 236f, lum) * (1f - roadBright) * neutralWeight
            val darkInk = (1f - smoothstep(70f, 178f, lum))

            // 地块基色 (10, 16, 26) -> 辅路/建筑 (22, 34, 52) -> 白路 (42, 62, 92)
            var outR = lerp(10f, 22f, midRoad)
            var outG = lerp(16f, 34f, midRoad)
            var outB = lerp(26f, 52f, midRoad)
            outR = lerp(outR, 42f, roadBright)
            outG = lerp(outG, 62f, roadBright)
            outB = lerp(outB, 92f, roadBright)

            // 深色路名/标注字平滑反相为抗锯齿冷银蓝 (82..136, 102..156, 126..182)
            if (darkInk > 0.001f) {
                val inkBoost = smoothstep(160f, 40f, lum)
                val inkR = lerp(74f, 134f, inkBoost)
                val inkG = lerp(94f, 154f, inkBoost)
                val inkB = lerp(118f, 180f, inkBoost)
                outR = lerp(outR, inkR, darkInk)
                outG = lerp(outG, inkG, darkInk)
                outB = lerp(outB, inkB, darkInk)
            }

            // 2. 语义色平滑混入：水体深海蓝、绿地暗墨绿、暖色主干道亮钢蓝
            val waterW = smoothstep(10f, 30f, b - r) * smoothstep(155f, 200f, b) * smoothstep(10f, 28f, sat)
            if (waterW > 0.001f) {
                val shade = (lum / 255f).coerceIn(0.6f, 1.15f)
                outR = lerp(outR, 8f * shade, waterW)
                outG = lerp(outG, 26f * shade, waterW)
                outB = lerp(outB, 52f * shade, waterW)
            }

            val greenW = smoothstep(6f, 22f, g - r) * smoothstep(2f, 16f, g - b) * smoothstep(135f, 185f, lum)
            if (greenW > 0.001f) {
                val shade = (lum / 255f).coerceIn(0.65f, 1.15f)
                outR = lerp(outR, 11f * shade, greenW)
                outG = lerp(outG, 33f * shade, greenW)
                outB = lerp(outB, 27f * shade, greenW)
            }

            val warmRoadW = smoothstep(16f, 44f, r - b) * smoothstep(8f, 30f, g - b) * smoothstep(175f, 220f, r)
            if (warmRoadW > 0.001f) {
                val shade = (lum / 255f).coerceIn(0.75f, 1.15f)
                outR = lerp(outR, 62f * shade, warmRoadW)
                outG = lerp(outG, 98f * shade, warmRoadW)
                outB = lerp(outB, 138f * shade, warmRoadW)
            }

            pixels[i] = Color.argb(
                255,
                outR.roundToInt().coerceIn(0, 255),
                outG.roundToInt().coerceIn(0, 255),
                outB.roundToInt().coerceIn(0, 255)
            )
        }
        return Bitmap.createBitmap(pixels, w, h, Bitmap.Config.ARGB_8888)
    }

    private fun fetchText(urlStr: String): String {
        try {
            val conn = ValidatedNetworkRouter.openValidatedInternetConnection(appContext, URL(urlStr))
            conn.requestMethod = "GET"
            conn.connectTimeout = 8_000
            conn.readTimeout = 10_000
            try {
                val code = conn.responseCode
                if (code !in 200..299) throw AmapException.HttpStatus(code)
                return conn.inputStream.bufferedReader(Charsets.UTF_8).use { it.readText() }
            } finally {
                conn.disconnect()
            }
        } catch (e: AmapException) {
            throw e
        } catch (e: Exception) {
            throw AmapException.NetworkUnavailable(e.localizedMessage ?: "连接失败")
        }
    }

    companion object {
        private fun enc(s: String): String = URLEncoder.encode(s, "UTF-8")

        fun buildDirectionURL(
            originGCJ02: GeoCoordinate,
            destinationGCJ02: GeoCoordinate,
            mode: CyclingRouteMode,
            apiKey: String,
            alternativeRouteCount: Int = 1
        ): String {
            val key = apiKey.trim()
            if (key.isEmpty()) throw AmapException.EmptyKey()
            val endpoint = if (mode == CyclingRouteMode.ELECTROBIKE) {
                "https://restapi.amap.com/v5/direction/electrobike"
            } else {
                "https://restapi.amap.com/v5/direction/bicycling"
            }
            val sb = StringBuilder(endpoint)
                .append("?key=").append(enc(key))
                .append("&origin=").append(enc(originGCJ02.amapString))
                .append("&destination=").append(enc(destinationGCJ02.amapString))
            val clampedAlt = alternativeRouteCount.coerceIn(1, 3)
            if (clampedAlt > 1) {
                sb.append("&alternative_route=").append(clampedAlt)
            }
            sb.append("&show_fields=cost,polyline,navi")
            return sb.toString()
        }

        fun requiredTileRange(
            centerTileX: Double,
            centerTileY: Double,
            canvasSize: Int,
            tileSize: Double = 256.0
        ): Pair<IntRange, IntRange> {
            val half = canvasSize * 0.5
            val cx = centerTileX * tileSize
            val cy = centerTileY * tileSize
            val minTX = floor((cx - half) / tileSize).toInt()
            val maxTX = floor((cx + half - 1e-6) / tileSize).toInt()
            val minTY = floor((cy - half) / tileSize).toInt()
            val maxTY = floor((cy + half - 1e-6) / tileSize).toInt()
            return (minTX..maxTX) to (minTY..maxTY)
        }

        fun parseInputTipsJSON(jsonText: String): List<POITip> {
            val root = JSONObject(jsonText)
            validateStatus(root)
            val tips = root.optJSONArray("tips") ?: return emptyList()
            val result = mutableListOf<POITip>()
            for (i in 0 until tips.length()) {
                val item = tips.optJSONObject(i) ?: continue
                val name = item.optString("name")
                val locStr = item.optString("location")
                if (name.isEmpty() || locStr.isEmpty()) continue
                val coord = parseCoordinate(locStr) ?: continue
                val id = item.optString("id").ifEmpty { "tip_${i}_$name" }
                val district = item.optString("district")
                val addr = item.optString("address").takeUnless { it == "[]" }.orEmpty()
                result.add(POITip(id, name, district, addr, coord))
            }
            return result
        }

        fun parseRouteV5JSON(
            jsonText: String,
            destinationName: String,
            destination: GeoCoordinate,
            mode: CyclingRouteMode
        ): NavRoute {
            val routes = parseRoutesV5JSON(
                jsonText = jsonText,
                destinationName = destinationName,
                destination = destination,
                mode = mode,
                maxRoutes = 1
            )
            return routes.firstOrNull() ?: throw AmapException.EmptyRoute()
        }

        fun parseRoutesV5JSON(
            jsonText: String,
            destinationName: String,
            destination: GeoCoordinate,
            mode: CyclingRouteMode,
            maxRoutes: Int = 3
        ): List<NavRoute> {
            val root = JSONObject(jsonText)
            validateStatus(root)
            val paths = root.optJSONObject("route")?.optJSONArray("paths")
            if (paths == null || paths.length() == 0) throw AmapException.EmptyRoute()

            val limit = maxRoutes.coerceIn(1, 3)
            val routes = ArrayList<NavRoute>(minOf(paths.length(), limit))
            for (i in 0 until paths.length()) {
                if (routes.size >= limit) break
                val pathObj = paths.optJSONObject(i) ?: continue
                val parsed = parseSinglePathV5(pathObj, destinationName, destination, mode) ?: continue
                val isDuplicate = routes.any { existing ->
                    abs(existing.totalDistanceMeters - parsed.totalDistanceMeters) < 5.0 &&
                        abs(existing.totalDurationSeconds - parsed.totalDurationSeconds) < 5.0 &&
                        existing.viaRoads == parsed.viaRoads &&
                        existing.steps.size == parsed.steps.size
                }
                if (!isDuplicate) {
                    routes.add(parsed)
                }
            }
            if (routes.isEmpty()) throw AmapException.EmptyRoute()
            return routes
        }

        private fun parseSinglePathV5(
            pathObj: JSONObject,
            destinationName: String,
            destination: GeoCoordinate,
            mode: CyclingRouteMode
        ): NavRoute? {
            val totalDistance = parseDouble(pathObj.opt("distance")) ?: 0.0
            val pathCost = pathObj.optJSONObject("cost")
            val totalDuration = parseDouble(pathObj.opt("duration"))
                ?: parseDouble(pathCost?.opt("duration"))
            val rawStrategy = pathObj.optString("strategy").trim()
            val strategyLabel = if (rawStrategy.isNotEmpty() && !rawStrategy.all { it.isDigit() }) {
                rawStrategy
            } else {
                ""
            }
            val pathLights = parseDouble(pathCost?.opt("traffic_lights"))
                ?: parseDouble(pathObj.opt("traffic_lights"))

            val rawSteps = pathObj.optJSONArray("steps") ?: return null
            val steps = mutableListOf<NavStep>()
            var accumDuration = 0.0
            var summedStepLights = 0
            var hasStepLights = false

            for (i in 0 until rawSteps.length()) {
                val s = rawSteps.optJSONObject(i) ?: continue
                val instruction = s.optString("instruction", "继续骑行")
                val roadName = s.optString("road_name").ifEmpty { s.optString("road") }.trim()
                val action = s.optJSONObject("navi")?.optString("action").orEmpty()
                    .ifEmpty { s.optString("action") }
                val dist = parseDouble(s.opt("step_distance")) ?: parseDouble(s.opt("distance")) ?: 0.0
                val stepCost = s.optJSONObject("cost")
                val dur = parseDouble(stepCost?.opt("duration"))
                    ?: parseDouble(s.opt("duration"))
                    ?: (dist / 4.8)
                accumDuration += dur

                val stepLights = parseDouble(stepCost?.opt("traffic_lights"))
                    ?: parseDouble(s.opt("traffic_lights"))
                if (stepLights != null) {
                    summedStepLights += stepLights.roundToInt()
                    hasStepLights = true
                }

                val poly = parsePolyline(s.optString("polyline"))
                val maneuver = ManeuverType.fromAmapAction(action, instruction)
                steps.add(
                    NavStep(
                        instruction = instruction,
                        roadName = roadName.ifEmpty { extractRoadName(instruction) },
                        action = action.ifEmpty { maneuver.chineseVerb },
                        maneuver = maneuver,
                        distanceMeters = dist,
                        durationSeconds = dur,
                        polyline = poly
                    )
                )
            }
            if (steps.isEmpty()) return null

            val resolvedLights: Int? = when {
                pathLights != null -> kotlin.math.max(0, pathLights.roundToInt())
                hasStepLights -> kotlin.math.max(0, summedStepLights)
                else -> null
            }

            return NavRoute(
                destinationName = destinationName,
                destination = destination,
                mode = mode,
                totalDistanceMeters = if (totalDistance > 0) totalDistance else steps.sumOf { it.distanceMeters },
                totalDurationSeconds = totalDuration ?: accumDuration,
                steps = steps,
                strategyLabel = strategyLabel,
                trafficLightsCount = resolvedLights
            )
        }

        private fun validateStatus(json: JSONObject) {
            val status = json.optString("status")
            if (status != "1") {
                val code = json.optString("infocode", "unknown")
                val info = json.optString("info", "请求被拒绝")
                throw AmapException.ApiError(code, info)
            }
        }

        fun parseCoordinate(raw: String): GeoCoordinate? {
            val parts = raw.split(",")
            if (parts.size != 2) return null
            val lng = parts[0].trim().toDoubleOrNull() ?: return null
            val lat = parts[1].trim().toDoubleOrNull() ?: return null
            val c = GeoCoordinate(lat, lng)
            return if (c.isValid) c else null
        }

        fun parsePolyline(raw: String): List<GeoCoordinate> =
            raw.split(";").mapNotNull { parseCoordinate(it) }

        private fun parseDouble(v: Any?): Double? = when (v) {
            is Number -> v.toDouble()
            is String -> v.toDoubleOrNull()
            else -> null
        }

        private fun extractRoadName(instruction: String): String {
            for (marker in listOf("进入", "沿", "至")) {
                val idx = instruction.indexOf(marker)
                if (idx >= 0) {
                    val tail = instruction.substring(idx + marker.length)
                    val endIdx = tail.indexOfFirst { it in "，,。 向骑行" }
                    val candidate = (if (endIdx >= 0) tail.substring(0, endIdx) else tail).trim()
                    if (candidate.isNotEmpty()) return candidate
                }
            }
            return ""
        }
    }
}

package com.ninebotfighterhud.app.core.navigation

import android.graphics.Bitmap
import android.graphics.BitmapFactory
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

class AmapWebService {
    data class MapSnapshotResult(val bitmap: Bitmap, val metersPerPixel: Double)

    private val tileCache = LruCache<String, Bitmap>(64)
    private val snapshotCache = LruCache<String, MapSnapshotResult>(24)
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

    suspend fun planRoute(
        originGCJ02: GeoCoordinate,
        destinationGCJ02: GeoCoordinate,
        destinationName: String,
        mode: CyclingRouteMode,
        apiKey: String
    ): NavRoute = withContext(Dispatchers.IO) {
        val key = apiKey.trim()
        if (key.isEmpty()) throw AmapException.EmptyKey()
        val endpoint = if (mode == CyclingRouteMode.ELECTROBIKE) {
            "https://restapi.amap.com/v5/direction/electrobike"
        } else {
            "https://restapi.amap.com/v5/direction/bicycling"
        }
        val url = "$endpoint?key=${enc(key)}&origin=${enc(originGCJ02.amapString)}&destination=${enc(destinationGCJ02.amapString)}&show_fields=cost,polyline,navi"
        val text = fetchText(url)
        parseRouteV5JSON(text, destinationName, destinationGCJ02, mode)
    }

    suspend fun fetchDarkStreetSnapshot(
        centerGCJ02: GeoCoordinate,
        zoom: Int = 17,
        lightMode: Boolean = false
    ): MapSnapshotResult? = coroutineScope {
        val (txDouble, tyDouble) = CoordinateTransform.tileCoordinates(centerGCJ02, zoom)
        val qx = (txDouble * 2.0).roundToInt()
        val qy = (tyDouble * 2.0).roundToInt()
        val snapKey = "${if (lightMode) "L" else "D"}_${zoom}_${qx}_${qy}"
        val now = SystemClock.elapsedRealtime() / 1000.0

        snapshotCache.get(snapKey)?.let { return@coroutineScope it }
        synchronized(cooldownLock) {
            val until = failedCooldown[snapKey]
            if (until != null && now < until) return@coroutineScope null
        }

        val baseX = floor(txDouble).toInt()
        val baseY = floor(tyDouble).toInt()
        val fracX = txDouble - baseX
        val fracY = tyDouble - baseY
        val dxRange = if (fracX < 0.5) listOf(-1, 0) else listOf(0, 1)
        val dyRange = if (fracY < 0.5) listOf(-1, 0) else listOf(0, 1)

        val tasks = dxRange.flatMap { dx ->
            dyRange.map { dy ->
                async(Dispatchers.IO) {
                    val bmp = fetchSingleTile(baseX + dx, baseY + dy, zoom, lightMode)
                    Triple(dx, dy, bmp)
                }
            }
        }
        val fetched = tasks.awaitAll().filter { it.third != null }
        if (fetched.isEmpty()) {
            synchronized(cooldownLock) {
                failedCooldown[snapKey] = (SystemClock.elapsedRealtime() / 1000.0) + 8.0
                if (failedCooldown.size > 64) failedCooldown.clear()
            }
            return@coroutineScope null
        }

        val canvasSize = 360
        val tileSize = 256f
        val stitched = Bitmap.createBitmap(canvasSize, canvasSize, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(stitched)
        canvas.drawColor(if (lightMode) Color.rgb(240, 245, 250) else Color.rgb(5, 10, 23))

        val centerPxX = (baseX + fracX) * tileSize
        val centerPxY = (baseY + fracY) * tileSize
        val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)

        for ((dx, dy, bmp) in fetched) {
            if (bmp == null) continue
            val tilePxX = (baseX + dx) * tileSize
            val tilePxY = (baseY + dy) * tileSize
            val drawX = (canvasSize * 0.5 + (tilePxX - centerPxX)).toFloat()
            val drawY = (canvasSize * 0.5 + (tilePxY - centerPxY)).toFloat()
            canvas.drawBitmap(bmp, null, RectF(drawX, drawY, drawX + tileSize, drawY + tileSize), paint)
        }

        val mpp = CoordinateTransform.metersPerPixel(centerGCJ02.latitude, zoom)
        val result = MapSnapshotResult(stitched, mpp)
        snapshotCache.put(snapKey, result)
        synchronized(cooldownLock) { failedCooldown.remove(snapKey) }
        result
    }

    private fun fetchSingleTile(x: Int, y: Int, z: Int, lightMode: Boolean): Bitmap? {
        val key = "${if (lightMode) "L" else "D"}_${z}_${x}_${y}"
        tileCache.get(key)?.let { return it }
        val shard = ((abs(x) + abs(y)) % 4) + 1
        val urlStr = "https://webrd0$shard.is.autonavi.com/appmaptile?lang=zh_cn&size=1&scale=1&style=8&x=$x&y=$y&z=$z"
        return runCatching {
            val conn = URL(urlStr).openConnection() as HttpURLConnection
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

    /** 将浅色路网反相并染成深海蓝青色暗黑街景（对齐 iOS CoreImage CIColorInvert + CIColorMatrix） */
    private fun stylizeToFighterDarkMap(src: Bitmap): Bitmap {
        val out = Bitmap.createBitmap(src.width, src.height, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(out)
        val invert = ColorMatrix(
            floatArrayOf(
                -1f, 0f, 0f, 0f, 255f,
                0f, -1f, 0f, 0f, 255f,
                0f, 0f, -1f, 0f, 255f,
                0f, 0f, 0f, 1f, 0f
            )
        )
        val tint = ColorMatrix(
            floatArrayOf(
                0.20f, 0.04f, 0.04f, 0f, 2.55f,
                0.06f, 0.28f, 0.10f, 0f, 7.65f,
                0.10f, 0.16f, 0.44f, 0f, 17.85f,
                0f, 0f, 0f, 1f, 0f
            )
        )
        tint.preConcat(invert)
        val paint = Paint(Paint.FILTER_BITMAP_FLAG).apply {
            colorFilter = ColorMatrixColorFilter(tint)
        }
        canvas.drawBitmap(src, 0f, 0f, paint)
        return out
    }

    private fun fetchText(urlStr: String): String {
        try {
            val conn = URL(urlStr).openConnection() as HttpURLConnection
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

    private fun enc(s: String): String = URLEncoder.encode(s, "UTF-8")

    companion object {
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
            val root = JSONObject(jsonText)
            validateStatus(root)
            val paths = root.optJSONObject("route")?.optJSONArray("paths")
            if (paths == null || paths.length() == 0) throw AmapException.EmptyRoute()
            val firstPath = paths.getJSONObject(0)
            val totalDistance = parseDouble(firstPath.opt("distance")) ?: 0.0
            val totalDuration = parseDouble(firstPath.opt("duration"))
                ?: parseDouble(firstPath.optJSONObject("cost")?.opt("duration"))

            val rawSteps = firstPath.optJSONArray("steps") ?: throw AmapException.EmptyRoute()
            val steps = mutableListOf<NavStep>()
            var accumDuration = 0.0
            for (i in 0 until rawSteps.length()) {
                val s = rawSteps.getJSONObject(i)
                val instruction = s.optString("instruction", "继续骑行")
                val roadName = s.optString("road_name").ifEmpty { s.optString("road") }.trim()
                val action = s.optJSONObject("navi")?.optString("action").orEmpty()
                    .ifEmpty { s.optString("action") }
                val dist = parseDouble(s.opt("step_distance")) ?: parseDouble(s.opt("distance")) ?: 0.0
                val dur = parseDouble(s.optJSONObject("cost")?.opt("duration"))
                    ?: parseDouble(s.opt("duration"))
                    ?: (dist / 4.8)
                accumDuration += dur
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
            if (steps.isEmpty()) throw AmapException.EmptyRoute()
            return NavRoute(
                destinationName = destinationName,
                destination = destination,
                mode = mode,
                totalDistanceMeters = if (totalDistance > 0) totalDistance else steps.sumOf { it.distanceMeters },
                totalDurationSeconds = totalDuration ?: accumDuration,
                steps = steps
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

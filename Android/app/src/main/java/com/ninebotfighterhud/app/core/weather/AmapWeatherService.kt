package com.ninebotfighterhud.app.core.weather

import com.ninebotfighterhud.app.core.models.GeoCoordinate
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withContext
import org.json.JSONObject
import android.content.Context
import com.ninebotfighterhud.app.services.ValidatedNetworkRouter
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.util.Locale
import kotlin.math.max
import kotlin.math.min

data class WeatherHUDState(
    val liveWeather: String = "",
    val temperatureC: Double? = null,
    val todayForecast: String = "",
    val rainAlertActive: Boolean = false,
    val alertText: String = "",
    val alertSinceUptime: Double = 0.0
) {
    fun bannerAlpha(nowUptime: Double): Double {
        if (!rainAlertActive || alertSinceUptime <= 0.0 || alertText.isEmpty()) return 0.0
        val age = nowUptime - alertSinceUptime
        if (age < 0.0) return 0.0
        val showSec = 12.0
        val repeatSec = 600.0
        val cycle = age % repeatSec
        if (cycle >= showSec) return 0.0
        val fadeIn = min(1.0, max(0.0, cycle / 0.35))
        val fadeOut = min(1.0, max(0.0, (showSec - cycle) / 0.60))
        return min(fadeIn, fadeOut)
    }

    companion object {
        fun sampleRainPreview(sinceUptime: Double): WeatherHUDState = WeatherHUDState(
            liveWeather = "小雨",
            temperatureC = 19.0,
            todayForecast = "小雨转多云",
            rainAlertActive = true,
            alertText = "当前小雨 19°C · 路面湿滑注意减速",
            alertSinceUptime = sinceUptime
        )
    }
}

class AmapWeatherService(private val appContext: Context? = null) {
    data class LiveWeather(val weather: String, val temperatureC: Double?)
    data class TodayForecast(val date: String, val dayWeather: String, val nightWeather: String)

    suspend fun fetchAdcode(gcj02: GeoCoordinate, apiKey: String): String? = withContext(Dispatchers.IO) {
        val key = apiKey.trim()
        if (key.isEmpty()) return@withContext null
        val loc = String.format(Locale.US, "%.6f,%.6f", gcj02.longitude, gcj02.latitude)
        val urlStr = "https://restapi.amap.com/v3/geocode/regeo?key=${enc(key)}&location=${enc(loc)}&extensions=base"
        val body = httpGet(urlStr) ?: return@withContext null
        parseRegeoAdcode(body)
    }

    suspend fun fetchWeather(adcode: String, apiKey: String): Pair<LiveWeather?, TodayForecast?> = coroutineScope {
        val key = apiKey.trim()
        if (key.isEmpty() || adcode.length != 6) return@coroutineScope null to null
        val liveDef = async(Dispatchers.IO) {
            val url = "https://restapi.amap.com/v3/weather/weatherInfo?key=${enc(key)}&city=${enc(adcode)}&extensions=base"
            httpGet(url)?.let(::parseLiveWeather)
        }
        val fcDef = async(Dispatchers.IO) {
            val url = "https://restapi.amap.com/v3/weather/weatherInfo?key=${enc(key)}&city=${enc(adcode)}&extensions=all"
            httpGet(url)?.let(::parseTodayForecast)
        }
        liveDef.await() to fcDef.await()
    }

    private fun httpGet(urlStr: String): String? = runCatching {
        val conn = ValidatedNetworkRouter.openValidatedInternetConnection(appContext, URL(urlStr))
        conn.requestMethod = "GET"
        conn.connectTimeout = 6_000
        conn.readTimeout = 8_000
        try {
            if (conn.responseCode in 200..299) {
                conn.inputStream.bufferedReader(Charsets.UTF_8).use { it.readText() }
            } else null
        } finally {
            conn.disconnect()
        }
    }.getOrNull()

    private fun enc(s: String): String = URLEncoder.encode(s, "UTF-8")

    companion object {
        const val REFRESH_INTERVAL_SECONDS = 900.0
        const val FAILURE_RETRY_SECONDS = 120.0
        const val REGEO_MOVE_THRESHOLD_METERS = 3000.0

        fun isWetWeather(text: String): Boolean =
            text.contains("雨") || text.contains("雪") || text.contains("冰雹")

        fun parseRegeoAdcode(jsonText: String): String? = runCatching {
            val root = JSONObject(jsonText)
            if (root.optString("status") != "1") return null
            val adcode = root.optJSONObject("regeocode")
                ?.optJSONObject("addressComponent")
                ?.optString("adcode")
                .orEmpty()
            if (adcode.length == 6 && adcode.all { it.isDigit() }) adcode else null
        }.getOrNull()

        fun parseLiveWeather(jsonText: String): LiveWeather? = runCatching {
            val root = JSONObject(jsonText)
            if (root.optString("status") != "1") return null
            val lives = root.optJSONArray("lives") ?: return null
            if (lives.length() == 0) return null
            val first = lives.getJSONObject(0)
            val weather = first.optString("weather")
            if (weather.isEmpty()) return null
            val temp = first.optString("temperature").toDoubleOrNull()?.takeIf { it.isFinite() && it > -80 && it < 70 }
            LiveWeather(weather, temp)
        }.getOrNull()

        fun parseTodayForecast(jsonText: String): TodayForecast? = runCatching {
            val root = JSONObject(jsonText)
            if (root.optString("status") != "1") return null
            val forecasts = root.optJSONArray("forecasts") ?: return null
            if (forecasts.length() == 0) return null
            val casts = forecasts.getJSONObject(0).optJSONArray("casts") ?: return null
            if (casts.length() == 0) return null
            val today = casts.getJSONObject(0)
            val dayW = today.optString("dayweather")
            val nightW = today.optString("nightweather")
            if (dayW.isEmpty() && nightW.isEmpty()) return null
            TodayForecast(today.optString("date"), dayW, nightW)
        }.getOrNull()

        fun buildHUDState(
            live: LiveWeather?,
            forecast: TodayForecast?,
            previous: WeatherHUDState,
            nowUptime: Double
        ): WeatherHUDState {
            val liveText = live?.weather.orEmpty()
            val tempText = live?.temperatureC?.let { String.format(Locale.US, " %.0f°C", it) }.orEmpty()
            val fcSummary = when {
                forecast == null -> ""
                forecast.dayWeather == forecast.nightWeather -> forecast.dayWeather
                else -> "${forecast.dayWeather}转${forecast.nightWeather}"
            }

            var alertActive = false
            var alertText = ""
            if (isWetWeather(liveText)) {
                alertActive = true
                alertText = "当前${liveText}${tempText} · 路面湿滑注意减速"
            } else if (forecast != null && (isWetWeather(forecast.dayWeather) || isWetWeather(forecast.nightWeather))) {
                alertActive = true
                val wetDesc = if (isWetWeather(forecast.dayWeather)) forecast.dayWeather else forecast.nightWeather
                alertText = "今日预报有${wetDesc}${tempText} · 建议提前备雨具"
            }

            val since = when {
                !alertActive -> 0.0
                previous.rainAlertActive && previous.alertText == alertText && previous.alertSinceUptime > 0.0 ->
                    previous.alertSinceUptime
                else -> nowUptime
            }

            return WeatherHUDState(
                liveWeather = liveText,
                temperatureC = live?.temperatureC,
                todayForecast = fcSummary,
                rainAlertActive = alertActive,
                alertText = alertText,
                alertSinceUptime = since
            )
        }
    }
}

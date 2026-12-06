package com.ninebotfighterhud.app.services

import android.content.Context
import android.content.SharedPreferences
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey
import com.ninebotfighterhud.app.core.ble.NinebotBLECredentials
import com.ninebotfighterhud.app.core.ble.NinebotTFTProjectionMode
import com.ninebotfighterhud.app.core.models.AccelerationUnit
import com.ninebotfighterhud.app.core.models.AppColorSchemePreference
import com.ninebotfighterhud.app.core.models.AppSettings
import com.ninebotfighterhud.app.core.models.BumpFilterLevel
import com.ninebotfighterhud.app.core.models.CyclingRouteMode
import com.ninebotfighterhud.app.core.models.DashboardScreenSize
import com.ninebotfighterhud.app.core.models.GPSLagPreset
import com.ninebotfighterhud.app.core.models.GeoCoordinate
import com.ninebotfighterhud.app.core.models.HUDNavWindowMode
import com.ninebotfighterhud.app.core.models.HUDSafeAreaMode
import com.ninebotfighterhud.app.core.models.HUDThemeStyle
import com.ninebotfighterhud.app.core.models.MaxSpeedScale
import com.ninebotfighterhud.app.core.models.NavDisplayMode
import com.ninebotfighterhud.app.core.models.RecentDestination
import com.ninebotfighterhud.app.core.models.YYBMSCurrentPolarity
import org.json.JSONArray
import org.json.JSONObject

class SecureStorage(context: Context) {
    private val appContext = context.applicationContext

    private val securePrefs: SharedPreferences = runCatching {
        val masterKey = MasterKey.Builder(appContext)
            .setKeyScheme(MasterKey.KeyScheme.AES256_GCM)
            .build()
        EncryptedSharedPreferences.create(
            appContext,
            "ninebot_hud_secure_prefs",
            masterKey,
            EncryptedSharedPreferences.PrefKeyEncryptionScheme.AES256_SIV,
            EncryptedSharedPreferences.PrefValueEncryptionScheme.AES256_GCM
        )
    }.getOrElse {
        appContext.getSharedPreferences("ninebot_hud_secure_fallback", Context.MODE_PRIVATE)
    }

    private val normalPrefs: SharedPreferences =
        appContext.getSharedPreferences("ninebot_hud_prefs", Context.MODE_PRIVATE)

    // MARK: - Amap Key
    fun loadAmapKey(): String = securePrefs.getString(KEY_AMAP, "").orEmpty()
    fun saveAmapKey(key: String) {
        securePrefs.edit().putString(KEY_AMAP, key.trim()).apply()
    }

    // MARK: - Ninebot BLE Credentials
    fun loadNinebotCredentials(): NinebotBLECredentials? {
        val raw = securePrefs.getString(KEY_NB_CREDS, null) ?: return null
        return runCatching {
            val j = JSONObject(raw)
            NinebotBLECredentials(
                sn = j.optString("sn"),
                bleKeyHex = j.optString("bleKeyHex"),
                preferredDeviceAddress = j.optString("addr").takeIf { it.isNotEmpty() },
                preferredDeviceName = j.optString("name").takeIf { it.isNotEmpty() }
            )
        }.getOrNull()
    }

    fun saveNinebotCredentials(creds: NinebotBLECredentials) {
        val j = JSONObject().apply {
            put("sn", creds.sn)
            put("bleKeyHex", creds.bleKeyHex)
            put("addr", creds.preferredDeviceAddress.orEmpty())
            put("name", creds.preferredDeviceName.orEmpty())
        }
        securePrefs.edit().putString(KEY_NB_CREDS, j.toString()).apply()
    }

    fun clearNinebotCredentials() {
        securePrefs.edit().remove(KEY_NB_CREDS).apply()
    }

    // MARK: - YYBMS Bound Device
    fun loadYYBMSBoundAddress(): String? = normalPrefs.getString(KEY_YYBMS_ADDR, null)
    fun loadYYBMSBoundName(): String = normalPrefs.getString(KEY_YYBMS_NAME, null) ?: "未绑定"
    fun saveYYBMSBoundDevice(address: String, name: String) {
        normalPrefs.edit().putString(KEY_YYBMS_ADDR, address).putString(KEY_YYBMS_NAME, name).apply()
    }
    fun clearYYBMSBoundDevice() {
        normalPrefs.edit().remove(KEY_YYBMS_ADDR).remove(KEY_YYBMS_NAME).apply()
    }

    // MARK: - AppSettings
    fun loadSettings(): AppSettings {
        val raw = normalPrefs.getString(KEY_SETTINGS, null) ?: return AppSettings()
        return runCatching {
            val j = JSONObject(raw)
            AppSettings(
                appColorScheme = AppColorSchemePreference.fromRaw(j.optString("appColorScheme")),
                hudAppearanceMode = com.ninebotfighterhud.app.core.models.HUDAppearanceMode.fromRaw(j.optString("hudAppearanceMode")),
                themeStyle = HUDThemeStyle.fromRaw(j.optString("themeStyle")),
                screenSize = DashboardScreenSize.fromRaw(j.optString("screenSize")),
                targetIP = j.optString("targetIP", "192.168.1.1"),
                targetFPS = j.optInt("targetFPS", 20),
                idleLowFPSDrainEnabled = j.optBoolean("idleLowFPSDrainEnabled", true),
                maxSpeedScale = MaxSpeedScale.fromInt(j.optInt("maxSpeedScale", 80)),
                maxPowerWatts = j.optDouble("maxPowerWatts", 3600.0),
                maxRegenWatts = j.optDouble("maxRegenWatts", 1200.0),
                accelerationUnit = AccelerationUnit.fromRaw(j.optString("accelerationUnit")),
                navDisplayMode = NavDisplayMode.fromRaw(j.optString("navDisplayMode")),
                cyclingRouteMode = CyclingRouteMode.fromRaw(j.optString("cyclingRouteMode")),
                safeAreaMode = HUDSafeAreaMode.fromRaw(j.optString("safeAreaMode")),
                batteryNominalVoltage = j.optDouble("batteryNominalVoltage", 54.0),
                batteryCapacityAh = j.optDouble("batteryCapacityAh", 90.0),
                whPerKm = j.optDouble("whPerKm", 28.0),
                mockModeEnabled = j.optBoolean("mockModeEnabled", false),
                lockScreenKeepAlive = j.optBoolean("lockScreenKeepAlive", true),
                gpsLagPreset = GPSLagPreset.fromRaw(j.optString("gpsLagPreset")),
                bumpFilterLevel = BumpFilterLevel.fromRaw(j.optString("bumpFilterLevel")),
                bmsCurrentPolarity = YYBMSCurrentPolarity.fromRaw(j.optString("bmsCurrentPolarity")),
                ninebotBLEAutoWakeEnabled = j.optBoolean("ninebotBLEAutoWakeEnabled", true),
                ninebotTFTProjectionMode = NinebotTFTProjectionMode.fromRaw(j.optString("ninebotTFTProjectionMode")),
                preferNinebotBLESpeed = j.optBoolean("preferNinebotBLESpeed", true),
                hallSpeedMultiplier = j.optDouble("hallSpeedMultiplier", 1.000),
                hallAutoCalibrateEnabled = j.optBoolean("hallAutoCalibrateEnabled", true),
                hallLeadCompensationEnabled = j.optBoolean("hallLeadCompensationEnabled", true),
                hallLeadSeconds = j.optDouble("hallLeadSeconds", 0.16),
                ninebotTirePressureEnabled = j.optBoolean("ninebotTirePressureEnabled", true),
                navWindowMode = HUDNavWindowMode.fromRaw(j.optString("navWindowMode")),
                weatherAlertEnabled = j.optBoolean("weatherAlertEnabled", true),
                mockRainPreviewEnabled = j.optBoolean("mockRainPreviewEnabled", false),
                powerWaveformOverlayEnabled = j.optBoolean("powerWaveformOverlayEnabled", false),
                favoriteThemeIDs = j.optJSONArray("favoriteThemeIDs")?.let { arr ->
                    buildList { for (i in 0 until arr.length()) add(arr.optString(i)) }
                } ?: emptyList(),
                nitroConfig = j.optJSONObject("nitroConfig")?.let { nc ->
                    com.ninebotfighterhud.app.core.telemetry.NitroBoostConfig(
                        enabled = nc.optBoolean("enabled", false),
                        mode = com.ninebotfighterhud.app.core.telemetry.NitroTriggerMode.fromRaw(nc.optString("mode")),
                        sensitivity = com.ninebotfighterhud.app.core.telemetry.NitroSensitivity.fromRaw(nc.optString("sensitivity")),
                        algorithmCooldownEnabled = nc.optBoolean("algorithmCooldownEnabled", true),
                        colorPreset = com.ninebotfighterhud.app.core.telemetry.NitroColorPreset.fromRaw(nc.optString("colorPreset"))
                    )
                } ?: com.ninebotfighterhud.app.core.telemetry.NitroBoostConfig(),
                mockNitroPreviewEnabled = j.optBoolean("mockNitroPreviewEnabled", false),
                lastSeenWhatsNewVersion = j.optString("lastSeenWhatsNewVersion", "")
            ).normalized()
        }.getOrDefault(AppSettings())
    }

    fun saveSettings(s: AppSettings) {
        val j = JSONObject().apply {
            put("appColorScheme", s.appColorScheme.rawValue)
            put("hudAppearanceMode", s.hudAppearanceMode.rawValue)
            put("themeStyle", s.themeStyle.rawValue)
            put("screenSize", s.screenSize.rawValue)
            put("targetIP", s.targetIP)
            put("targetFPS", s.targetFPS)
            put("idleLowFPSDrainEnabled", s.idleLowFPSDrainEnabled)
            put("maxSpeedScale", s.maxSpeedScale.kmh)
            put("maxPowerWatts", s.maxPowerWatts)
            put("maxRegenWatts", s.maxRegenWatts)
            put("accelerationUnit", s.accelerationUnit.rawValue)
            put("navDisplayMode", s.navDisplayMode.rawValue)
            put("cyclingRouteMode", s.cyclingRouteMode.rawValue)
            put("safeAreaMode", s.safeAreaMode.rawValue)
            put("batteryNominalVoltage", s.batteryNominalVoltage)
            put("batteryCapacityAh", s.batteryCapacityAh)
            put("whPerKm", s.whPerKm)
            put("mockModeEnabled", s.mockModeEnabled)
            put("lockScreenKeepAlive", s.lockScreenKeepAlive)
            put("gpsLagPreset", s.gpsLagPreset.rawValue)
            put("bumpFilterLevel", s.bumpFilterLevel.rawValue)
            put("bmsCurrentPolarity", s.bmsCurrentPolarity.rawValue)
            put("ninebotBLEAutoWakeEnabled", s.ninebotBLEAutoWakeEnabled)
            put("ninebotTFTProjectionMode", s.ninebotTFTProjectionMode.rawValue)
            put("preferNinebotBLESpeed", s.preferNinebotBLESpeed)
            put("hallSpeedMultiplier", s.hallSpeedMultiplier)
            put("hallAutoCalibrateEnabled", s.hallAutoCalibrateEnabled)
            put("hallLeadCompensationEnabled", s.hallLeadCompensationEnabled)
            put("hallLeadSeconds", s.hallLeadSeconds)
            put("ninebotTirePressureEnabled", s.ninebotTirePressureEnabled)
            put("navWindowMode", s.navWindowMode.rawValue)
            put("weatherAlertEnabled", s.weatherAlertEnabled)
            put("mockRainPreviewEnabled", s.mockRainPreviewEnabled)
            put("powerWaveformOverlayEnabled", s.powerWaveformOverlayEnabled)
            put("favoriteThemeIDs", JSONArray(s.favoriteThemeIDs))
            put("nitroConfig", JSONObject().apply {
                put("enabled", s.nitroConfig.enabled)
                put("mode", s.nitroConfig.mode.rawValue)
                put("sensitivity", s.nitroConfig.sensitivity.rawValue)
                put("algorithmCooldownEnabled", s.nitroConfig.algorithmCooldownEnabled)
                put("colorPreset", s.nitroConfig.colorPreset.rawValue)
            })
            put("mockNitroPreviewEnabled", s.mockNitroPreviewEnabled)
            put("lastSeenWhatsNewVersion", s.lastSeenWhatsNewVersion)
        }
        normalPrefs.edit().putString(KEY_SETTINGS, j.toString()).apply()
    }

    // MARK: - Recent Destinations
    fun loadRecentDestinations(): List<RecentDestination> {
        val raw = normalPrefs.getString(KEY_RECENTS, null) ?: return emptyList()
        return runCatching {
            val arr = JSONArray(raw)
            buildList {
                for (i in 0 until arr.length()) {
                    val o = arr.getJSONObject(i)
                    add(
                        RecentDestination(
                            id = o.optString("id"),
                            name = o.optString("name"),
                            address = o.optString("address"),
                            location = GeoCoordinate(o.optDouble("lat"), o.optDouble("lng")),
                            lastUsedAtMillis = o.optLong("ts")
                        )
                    )
                }
            }
        }.getOrDefault(emptyList())
    }

    fun saveRecentDestinations(list: List<RecentDestination>) {
        val arr = JSONArray()
        list.take(10).forEach { r ->
            arr.put(JSONObject().apply {
                put("id", r.id)
                put("name", r.name)
                put("address", r.address)
                put("lat", r.location.latitude)
                put("lng", r.location.longitude)
                put("ts", r.lastUsedAtMillis)
            })
        }
        normalPrefs.edit().putString(KEY_RECENTS, arr.toString()).apply()
    }

    companion object {
        private const val KEY_AMAP = "amap_web_key"
        private const val KEY_NB_CREDS = "ninebot_ble_creds"
        private const val KEY_YYBMS_ADDR = "yybms_bound_addr"
        private const val KEY_YYBMS_NAME = "yybms_bound_name"
        private const val KEY_SETTINGS = "app_settings_v1"
        private const val KEY_RECENTS = "recent_destinations_v1"
    }
}

package com.ninebotfighterhud.app.core.diagnostics

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.util.Locale

data class AppReleaseUpdateInfo(
    val latestVersion: String,
    val tagName: String,
    val releaseTitle: String,
    val releaseNotes: String,
    val htmlUrl: String,
    val publishedAt: String? = null
)

object AppUpdateChecker {
    const val DEFAULT_REPO_OWNER = "qbqb14159"
    const val DEFAULT_REPO_NAME = "NinebotFighterHUD"
    const val LATEST_RELEASE_API_URL = "https://api.github.com/repos/$DEFAULT_REPO_OWNER/$DEFAULT_REPO_NAME/releases/latest"
    const val RELEASES_PAGE_URL = "https://github.com/$DEFAULT_REPO_OWNER/$DEFAULT_REPO_NAME/releases"

    fun parseVersionComponents(raw: String): List<Int> {
        var s = raw.trim()
        if (s.lowercase(Locale.US).startsWith("v")) s = s.drop(1)
        val dash = s.indexOf('-')
        if (dash >= 0) s = s.substring(0, dash)
        return s.split(".").map { it.toIntOrNull() ?: 0 }
    }

    fun isNewerVersion(candidate: String, current: String): Boolean {
        val a = parseVersionComponents(candidate)
        val b = parseVersionComponents(current)
        val count = maxOf(a.size, b.size)
        for (i in 0 until count) {
            val va = if (i < a.size) a[i] else 0
            val vb = if (i < b.size) b[i] else 0
            if (va != vb) return va > vb
        }
        return false
    }

    fun parseLatestReleaseJSON(jsonText: String, currentVersion: String): AppReleaseUpdateInfo? {
        val root = JSONObject(jsonText)
        if (root.optBoolean("draft", false) || root.optBoolean("prerelease", false)) return null
        val tagName = root.optString("tag_name")
        val htmlUrl = root.optString("html_url")
        if (tagName.isEmpty() || htmlUrl.isEmpty()) return null
        val normalized = tagName.trim().removePrefix("v").removePrefix("V")
        if (!isNewerVersion(normalized, currentVersion)) return null
        return AppReleaseUpdateInfo(
            latestVersion = normalized,
            tagName = tagName,
            releaseTitle = root.optString("name").ifEmpty { tagName },
            releaseNotes = root.optString("body"),
            htmlUrl = htmlUrl,
            publishedAt = root.optString("published_at").takeIf { it.isNotEmpty() }
        )
    }

    suspend fun fetchUpdateIfAvailable(currentVersion: String): AppReleaseUpdateInfo? = withContext(Dispatchers.IO) {
        val conn = URL(LATEST_RELEASE_API_URL).openConnection() as HttpURLConnection
        conn.requestMethod = "GET"
        conn.connectTimeout = 5_000
        conn.readTimeout = 5_000
        conn.setRequestProperty("Accept", "application/vnd.github+json")
        conn.setRequestProperty("User-Agent", "NinebotFighterHUD-Android/$currentVersion")
        try {
            if (conn.responseCode !in 200..299) return@withContext null
            val body = conn.inputStream.bufferedReader(Charsets.UTF_8).use { it.readText() }
            parseLatestReleaseJSON(body, currentVersion)
        } finally {
            conn.disconnect()
        }
    }
}

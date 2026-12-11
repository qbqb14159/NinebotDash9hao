package com.zyfzsi.ninebotdash.custom

import com.zyfzsi.ninebotdash.core.telemetry.TelemetrySnapshot
import com.zyfzsi.ninebotdash.renderer.DashCanvas
import com.zyfzsi.ninebotdash.renderer.DashColor
import com.zyfzsi.ninebotdash.renderer.DashFontWeight
import com.zyfzsi.ninebotdash.renderer.DashLineCap
import com.zyfzsi.ninebotdash.renderer.DashLineJoin
import com.zyfzsi.ninebotdash.renderer.DashPath
import com.zyfzsi.ninebotdash.renderer.DashRect
import com.zyfzsi.ninebotdash.renderer.DashScreenProfile
import com.zyfzsi.ninebotdash.renderer.DashTextAlign
import com.zyfzsi.ninebotdash.renderer.generated.PowerFXState
import com.zyfzsi.ninebotdash.renderer.generated.ReactiveThemeState
import com.zyfzsi.ninebotdash.renderer.hottheme.AndroidHotThemeStore
import com.zyfzsi.ninebotdash.renderer.hottheme.FluxRuntime
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files

class CustomStage3PreinstalledThemesTests {

    private class TestNoOpDashCanvas : DashCanvas {
        override val screen: DashScreenProfile = DashScreenProfile.FIVE_INCH
        override fun save() {}
        override fun restore() {}
        override fun translate(dx: Double, dy: Double) {}
        override fun scale(sx: Double, sy: Double) {}
        override fun clipRect(rect: DashRect) {}
        override fun clipPath(path: DashPath, evenOdd: Boolean) {}
        override fun clipStrokedPath(path: DashPath, lineWidth: Double, cap: DashLineCap, join: DashLineJoin) {}
        override fun clipOutKeepouts() {}
        override fun setShadow(blur: Double, color: DashColor) {}
        override fun clearShadow() {}
        override fun fillRect(rect: DashRect, color: DashColor) {}
        override fun fillPath(path: DashPath, color: DashColor) {}
        override fun strokePath(path: DashPath, color: DashColor, lineWidth: Double, cap: DashLineCap, join: DashLineJoin, dash: List<Double>?) {}
        override fun fillCircle(cx: Double, cy: Double, radius: Double, color: DashColor) {}
        override fun drawLine(x1: Double, y1: Double, x2: Double, y2: Double, color: DashColor, width: Double, cap: DashLineCap) {}
        override fun drawArc(cx: Double, cy: Double, radius: Double, startDeg: Double, endDeg: Double, color: DashColor, lineWidth: Double, cap: DashLineCap) {}
        override fun drawPill(rect: DashRect, fill: DashColor, stroke: DashColor, radius: Double) {}
        override fun drawSolidCard(rect: DashRect, fill: DashColor, stroke: DashColor, radius: Double) {}
        override fun drawGlassCard(rect: DashRect) {}
        override fun fillLinearGradient(rect: DashRect, x1: Double, y1: Double, x2: Double, y2: Double, colors: List<DashColor>, locations: List<Double>?) {}
        override fun drawRadialGlow(cx: Double, cy: Double, radius: Double, innerColor: DashColor, outerColor: DashColor) {}
        override fun drawRadialGradient(cx: Double, cy: Double, radius: Double, colors: List<DashColor>, locations: List<Double>) {}
        override fun drawText(text: String, x: Double, y: Double, size: Double, weight: DashFontWeight, color: DashColor, align: DashTextAlign, monoDigits: Boolean, glowColor: DashColor?, skew: Double, kern: Double, strokeColor: DashColor?, strokeWidthPercent: Double) {}
        override fun drawGradientText(text: String, x: Double, y: Double, size: Double, colors: List<DashColor>, glowColor: DashColor, skew: Double, align: DashTextAlign, kern: Double, horizontal: Boolean) {}
        override fun drawImage(name: String, cx: Double, cy: Double, width: Double, height: Double, anchorX: Double, anchorY: Double, rotationDeg: Double, scaleX: Double, scaleY: Double, alpha: Double, additive: Boolean) {}
    }

    private fun resolveAssetFile(assetPath: String): File {
        val candidates = listOf(
            File("src/main/assets/$assetPath"),
            File("app/src/main/assets/$assetPath")
        )
        return candidates.firstOrNull { it.isFile }
            ?: error("无法找到预装主题资产文件: $assetPath (cwd=${File(".").absolutePath})")
    }

    @Test
    fun bundledNdthemeInstallCompileAndRenderMultiScenario() {
        val tempDir = Files.createTempDirectory("ninebotdash-stage3-android-themes").toFile()
        try {
            val store = AndroidHotThemeStore(tempDir)
            val packages = CustomPreinstalledThemeInstaller.defaultSpecs.map { spec ->
                spec to resolveAssetFile(spec.assetPath).readBytes()
            }

            var persistedSeedVersion: String? = null
            val report = CustomPreinstalledThemeInstaller.installPackagesIfNeeded(
                store = store,
                packages = packages,
                getLastSeedVersion = { persistedSeedVersion },
                setLastSeedVersion = { persistedSeedVersion = it }
            )

            assertTrue("预装不应失败: ${report.failedErrors}", report.failedErrors.isEmpty())
            assertEquals(2, report.installedIds.size)
            assertTrue(store.isInstalled("hot.ninebotdash9hao.classic_twin_dial"))
            assertTrue(store.isInstalled("hot.ninebotdash9hao.scuderia_yellow"))

            val scenarios = listOf(
                TelemetrySnapshot(speedKmh = 0.0, vehiclePowerWatts = 0.0, vehicleBatteryPercent = 92, tripDistanceKm = 0.0, bleConnected = true),
                TelemetrySnapshot(speedKmh = 48.0, vehiclePowerWatts = 1800.0, vehicleBatteryPercent = 78, tripDistanceKm = 12.4, bleConnected = true),
                TelemetrySnapshot(speedKmh = 96.0, vehiclePowerWatts = 4800.0, vehicleBatteryPercent = 52, tripDistanceKm = 28.9, bleConnected = true),
                TelemetrySnapshot(speedKmh = 36.0, vehiclePowerWatts = -950.0, vehicleBatteryPercent = 65, tripDistanceKm = 19.2, bleConnected = true)
            )

            for (installId in report.installedIds) {
                val instance = store.executable(installId)
                assertNotNull("无法实例化主题 $installId: ${store.lastRuntimeError(installId)}", instance)
                val powerFX = PowerFXState()
                val reactiveFX = ReactiveThemeState()
                scenarios.forEachIndexed { idx, snap ->
                    val err = FluxRuntime.renderTheme(
                        instance = instance!!,
                        installId = installId,
                        canvas = TestNoOpDashCanvas(),
                        powerFX = powerFX,
                        reactiveFX = reactiveFX,
                        snapshot = snap
                    )
                    assertNull("主题 $installId 场景 #$idx 渲染报错: $err", err)
                }
            }

            // 幂等性验证
            val second = CustomPreinstalledThemeInstaller.installPackagesIfNeeded(
                store = store,
                packages = packages,
                getLastSeedVersion = { persistedSeedVersion },
                setLastSeedVersion = { persistedSeedVersion = it }
            )
            assertTrue(second.installedIds.isEmpty())
            assertEquals(2, second.skippedIds.size)

            // 卸载后同 seedVersion 不强制重装
            store.uninstall("hot.ninebotdash9hao.scuderia_yellow")
            assertFalse(store.isInstalled("hot.ninebotdash9hao.scuderia_yellow"))
            val afterUninstall = CustomPreinstalledThemeInstaller.installPackagesIfNeeded(
                store = store,
                packages = packages,
                getLastSeedVersion = { persistedSeedVersion },
                setLastSeedVersion = { persistedSeedVersion = it }
            )
            assertTrue(afterUninstall.installedIds.isEmpty())
            assertFalse(store.isInstalled("hot.ninebotdash9hao.scuderia_yellow"))

            // seedVersion 升级时重新播种
            val afterUpgrade = CustomPreinstalledThemeInstaller.installPackagesIfNeeded(
                store = store,
                packages = packages,
                getLastSeedVersion = { persistedSeedVersion },
                setLastSeedVersion = { persistedSeedVersion = it },
                seedVersion = "2026.12.12-v2"
            )
            assertEquals(listOf("hot.ninebotdash9hao.scuderia_yellow"), afterUpgrade.installedIds)
            assertTrue(store.isInstalled("hot.ninebotdash9hao.scuderia_yellow"))
        } finally {
            tempDir.deleteRecursively()
        }
    }
}

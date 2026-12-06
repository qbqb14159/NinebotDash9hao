package com.ninebotfighterhud.app

import com.ninebotfighterhud.app.core.ble.FactoryNosReading
import com.ninebotfighterhud.app.core.ble.NinebotFrameAccumulator
import com.ninebotfighterhud.app.core.ble.NinebotHexUtils
import com.ninebotfighterhud.app.core.ble.NinebotRegisterResponse
import com.ninebotfighterhud.app.core.ble.NinebotTFTProjectionCommand
import com.ninebotfighterhud.app.core.ble.NinebotTFTProjectionMode
import com.ninebotfighterhud.app.core.ble.NinebotV2CryptoException
import com.ninebotfighterhud.app.core.ble.NinebotV2ReadOnlySession
import com.ninebotfighterhud.app.core.ble.NinebotV2SessionCipher
import com.ninebotfighterhud.app.core.ble.TirePressureReading
import com.ninebotfighterhud.app.core.bms.YYBMSProtocol
import com.ninebotfighterhud.app.core.diagnostics.AppUpdateChecker
import com.ninebotfighterhud.app.core.diagnostics.DiagnosticCategory
import com.ninebotfighterhud.app.core.diagnostics.DiagnosticDoctor
import com.ninebotfighterhud.app.core.diagnostics.DiagnosticHealthSnapshot
import com.ninebotfighterhud.app.core.diagnostics.DiagnosticLevel
import com.ninebotfighterhud.app.core.diagnostics.DiagnosticStore
import com.ninebotfighterhud.app.core.rendering.FighterHUDRenderer
import java.io.File
import com.ninebotfighterhud.app.core.models.CyclingRouteMode
import com.ninebotfighterhud.app.core.models.GeoCoordinate
import com.ninebotfighterhud.app.core.models.HUDRenderState
import com.ninebotfighterhud.app.core.models.HUDThemeStyle
import com.ninebotfighterhud.app.core.models.ManeuverType
import com.ninebotfighterhud.app.core.models.NavRoute
import com.ninebotfighterhud.app.core.models.NavStep
import com.ninebotfighterhud.app.core.navigation.CoordinateTransform
import com.ninebotfighterhud.app.core.navigation.NavigationEngine
import com.ninebotfighterhud.app.core.streaming.NinebotCongestionGovernor
import com.ninebotfighterhud.app.core.streaming.NinebotH264Packetizer
import com.ninebotfighterhud.app.core.streaming.StreamCadenceController
import com.ninebotfighterhud.app.core.telemetry.DisplayTelemetryAnimator
import com.ninebotfighterhud.app.core.telemetry.HallGPSSpeedCalibrator
import com.ninebotfighterhud.app.core.telemetry.NitroBoostConfig
import com.ninebotfighterhud.app.core.telemetry.NitroBoostEngine
import com.ninebotfighterhud.app.core.telemetry.NitroRenderState
import com.ninebotfighterhud.app.core.telemetry.NitroSensitivity
import com.ninebotfighterhud.app.core.telemetry.NitroStage
import com.ninebotfighterhud.app.core.telemetry.NitroTriggerMode
import com.ninebotfighterhud.app.core.weather.AmapWeatherService
import com.ninebotfighterhud.app.core.weather.WeatherHUDState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class NinebotCoreAndroidTests {
    @Test
    fun hallCalibratorOverAndUnderReportingAndThreeDecimals() {
        val cal1 = HallGPSSpeedCalibrator()
        var s1: HallGPSSpeedCalibrator.CalibrationSuggestion? = null
        for (i in 0 until 8) {
            cal1.ingest(
                HallGPSSpeedCalibrator.PairedSample(
                    uptime = 100.0 + i,
                    rawHallSpeedKmh = 50.0,
                    gpsSpeedKmh = 45.0,
                    gpsLocked = true,
                    gpsHorizontalAccuracy = 4.5,
                    gpsSpeedAccuracy = 0.4
                ),
                currentMultiplier = 1.000
            )?.let { s1 = it }
        }
        assertNotNull(s1)
        assertEquals(0.900, s1!!.suggestedMultiplier, 0.0005)
        assertEquals("0.900", s1!!.formattedSuggestedMultiplier)
        assertEquals(45.0, HallGPSSpeedCalibrator.calibratedDisplaySpeed(50.0, s1!!.suggestedMultiplier), 0.05)

        val cal2 = HallGPSSpeedCalibrator()
        var s2: HallGPSSpeedCalibrator.CalibrationSuggestion? = null
        for (i in 0 until 8) {
            cal2.ingest(
                HallGPSSpeedCalibrator.PairedSample(
                    uptime = 200.0 + i,
                    rawHallSpeedKmh = 45.0,
                    gpsSpeedKmh = 50.0,
                    gpsLocked = true,
                    gpsHorizontalAccuracy = 5.0
                ),
                currentMultiplier = 1.000
            )?.let { s2 = it }
        }
        assertNotNull(s2)
        assertEquals(1.111, s2!!.suggestedMultiplier, 0.0005)

        val cal3 = HallGPSSpeedCalibrator()
        var s3: HallGPSSpeedCalibrator.CalibrationSuggestion? = null
        for (i in 0 until 8) {
            cal3.ingest(
                HallGPSSpeedCalibrator.PairedSample(
                    uptime = 300.0 + i,
                    rawHallSpeedKmh = 40.0,
                    gpsSpeedKmh = 37.0,
                    gpsLocked = true,
                    gpsHorizontalAccuracy = 5.0
                ),
                currentMultiplier = 1.000
            )?.let { s3 = it }
        }
        assertEquals(0.925, s3!!.suggestedMultiplier, 0.0005)
    }

    @Test
    fun hallLeadCompensationDeadbandAndBumpAttenuation() {
        val cruise = HallGPSSpeedCalibrator.calibratedDisplaySpeed(40.0, 0.950, longitudinalG = 0.02, bumpIntensity = 0.0, leadCompensationEnabled = true, leadSeconds = 0.16)
        assertEquals(38.0, cruise, 0.001)
        val accel = HallGPSSpeedCalibrator.calibratedDisplaySpeed(40.0, 1.000, longitudinalG = 0.30, bumpIntensity = 0.0, leadCompensationEnabled = true, leadSeconds = 0.16)
        assertTrue(accel > 41.0 && accel <= 46.0)
        val bumpy = HallGPSSpeedCalibrator.calibratedDisplaySpeed(40.0, 1.000, longitudinalG = 0.30, bumpIntensity = 0.50, leadCompensationEnabled = true, leadSeconds = 0.16)
        assertEquals(40.0, bumpy, 0.001)
    }

    @Test
    fun ninebotV2HandshakeAndWhitelistedProjectionAndSpeedDecode() {
        val key = NinebotHexUtils.decodeHex("039682829313fb618dac54c3a61f15ba")!!
        val sn = "2VDAF2535J0279"
        val authParam = ByteArray(16) { (it + 1).toByte() }

        val client = NinebotV2ReadOnlySession(bleName = sn, sn = sn, bleKey = key)
        val preCommWire = client.makePreCommChallenge()
        assertTrue(preCommWire.size >= 13)

        val vehicle = NinebotV2SessionCipher()
        vehicle.configurePreComm(sn)
        val preCommResp = vehicle.encryptMockVehiclePreCommResponse(authParam = authParam, vehicleSN = sn.toByteArray())
        val authWire = client.handlePreCommResponse(preCommResp)

        vehicle.activateAuthSession(key, authParam)
        val decAuth = vehicle.decryptFrame(authWire)
        assertEquals(0x5D, decAuth.plain[5].toInt() and 0xFF)

        val authResp = vehicle.encryptMockVehicleAuthResponse(authIndex = 1, counter = decAuth.counter + 1L)
        val info = client.handleAuthResponse(authResp)
        assertTrue(client.isAuthenticated)
        assertEquals(sn, info.sn)

        // 白名单 0x23:0x71 开屏
        val startWire = client.makeTFTProjectionFrame(command = NinebotTFTProjectionCommand.Start(NinebotTFTProjectionMode.SIMPLE_NAVI)).wire
        val decStart = vehicle.decryptFrame(startWire)
        assertEquals(0x23, decStart.plain[4].toInt() and 0xFF)
        assertEquals(0x71, decStart.plain[5].toInt() and 0xFF)

        // 禁止向非 TFT 板发送 0x71
        var blocked = false
        try {
            client.makeTFTProjectionFrame(tftBoard = 0x01, command = NinebotTFTProjectionCommand.Stop)
        } catch (_: NinebotV2CryptoException.ForbiddenTargetBoard) {
            blocked = true
        }
        assertTrue(blocked)

        // 拆包重组 + 速度/里程/胎压解析
        val acc = NinebotFrameAccumulator()
        val p1 = preCommResp.copyOfRange(0, 10)
        val p2 = preCommResp.copyOfRange(10, preCommResp.size)
        assertTrue(acc.feed(p1).isEmpty())
        assertEquals(1, acc.feed(p2).size)

        assertEquals(42.5, NinebotRegisterResponse.decodeSpeedKmh(byteArrayOf(0xA9.toByte(), 0x01))!!, 0.001)
        assertEquals(12.34, NinebotRegisterResponse.decodeTripDistanceKm(byteArrayOf(0xD2.toByte(), 0x04))!!, 0.001)
        assertNull(NinebotRegisterResponse.decodeTripDistanceKm(byteArrayOf(0xFF.toByte(), 0xFF.toByte())))
        val tp = TirePressureReading.decode(byteArrayOf(0, 0, 125, 110, 68, 66, 0, 0, 0, 0))
        assertNotNull(tp)
        assertEquals(2.2, tp!!.frontPressureBar!!, 0.01)
        assertEquals(2.5, tp.rearPressureBar!!, 0.01)
    }

    @Test
    fun yybmsReadOnlyWhitelistRejectsWriteCommands() {
        val readProfile = YYBMSProtocol.appendCRC(byteArrayOf(0x01, 0x03, 0x00, 0x3F, 0x00, 0x04))
        assertTrue(YYBMSProtocol.permitsOutbound(readProfile))

        val writeSingle = YYBMSProtocol.appendCRC(byteArrayOf(0x01, 0x06, 0x00, 0x01, 0x00, 0x01))
        assertFalse(YYBMSProtocol.permitsOutbound(writeSingle))

        val unwhitelistedRead = YYBMSProtocol.appendCRC(byteArrayOf(0x01, 0x03, 0x01, 0x00, 0x00, 0x02))
        assertFalse(YYBMSProtocol.permitsOutbound(unwhitelistedRead))
    }

    @Test
    fun streamCadenceCongestionAndPacketizer() {
        val hb = NinebotH264Packetizer.heartbeat(7L)
        assertEquals(20, hb.size)
        val packetizer = NinebotH264Packetizer()
        val pkts = packetizer.packets(ByteArray(3000) { 0x11 }, 1234L, isKeyframe = true)
        assertEquals(3, pkts.size)

        val gov = NinebotCongestionGovernor(1_500_000)
        assertEquals(1_500_000, gov.effectiveBitrate)
        val adj = gov.recordRtt(210.0, 5.0)
        assertNotNull(adj)
        assertEquals(1, gov.level)

        val cadence = StreamCadenceController(activeFPS = 20, idleFPS = 2, idleDrainEnabled = true)
        val st0 = HUDRenderState(themeStyle = HUDThemeStyle.FIGHTER_NAV, speedKmh = 0.0)
        cadence.evaluateFrame(0.0, st0)
        cadence.evaluateFrame(2.5, st0)
        assertTrue(cadence.isIdleDraining)
        val dTheme = cadence.evaluateFrame(2.55, st0.copy(themeStyle = HUDThemeStyle.WARP_TUNNEL))
        assertTrue(dTheme.shouldEmit && dTheme.shouldForceKeyframe)
    }

    @Test
    fun displayAnimatorNavAutoArriveWeatherAndDiagnostics() {
        // 校验原车蓝牙霍尔 omega=60 比 GPS 默认 omega=26 响应显著更快（在摆率上限内对比）
        val animHall = DisplayTelemetryAnimator()
        val animGps = DisplayTelemetryAnimator()
        animHall.step(20.0, 0.0, 0, 0.033)
        animGps.step(20.0, 0.0, 0, 0.033)
        val fastHall = animHall.step(23.0, 0.2, 1200, 0.033, speedSpringOmegaOverride = 60.0)
        val slowGps = animGps.step(23.0, 0.2, 1200, 0.033)
        assertTrue(fastHall.speedKmh > slowGps.speedKmh + 0.8)
        assertTrue(fastHall.speedKmh <= 23.01)

        // 校验全 25 套主题枚举齐备（含 v1.5.0 新增 3 套创意主题）
        assertEquals(25, HUDThemeStyle.entries.size)

        val dest = GeoCoordinate(40.0010, 116.4720)
        val route = NavRoute(
            "终点", dest, CyclingRouteMode.ELECTROBIKE, 100.0, 20.0,
            listOf(NavStep("到达", "测试路", "到达", ManeuverType.DESTINATION, 100.0, 20.0, listOf(GeoCoordinate(40.0005, 116.4720), dest)))
        )
        val nav = NavigationEngine()
        nav.startNavigation(route)
        nav.updateLocation(dest, 5.0, 10.0, alreadyGCJ02 = true)
        assertTrue(nav.hudState.isNavigating)
        nav.updateLocation(dest, 0.0, 13.5, alreadyGCJ02 = true)
        assertTrue(nav.didAutoArrive)
        assertFalse(nav.hudState.isNavigating)

        val w = WeatherHUDState.sampleRainPreview(100.0)
        assertTrue(w.bannerAlpha(105.0) > 0.9)
        assertEquals(0.0, w.bannerAlpha(115.0), 0.001)
        assertTrue(AmapWeatherService.isWetWeather("中雨"))

        val masked = DiagnosticDoctor.maskSensitiveText(
            "SN=2VDAF2535J0279 BLE名=2VDAF2535J0279 正在连接九号蓝牙：2VDAF2535J0279 key=039682829313fb618dac54c3a61f15ba mac=D5:A1:FB:30:E1:9E"
        )
        assertFalse(masked.contains("2VDAF2535J0279"))
        assertTrue(masked.contains("SN=2VDA****0279"))
        assertTrue(masked.contains("BLE名=2VDA****0279"))
        assertTrue(masked.contains("九号蓝牙：2VDA****0279"))
        assertTrue(masked.contains("0396****15ba"))
        assertTrue(masked.contains("D5:A1:**:**:E1:9E"))

        val snap = DiagnosticHealthSnapshot(
            vehicleBLEConfigured = true,
            vehicleBLEAuthTimeoutHalted = true,
            bmsBoundName = "YY-NBCL-44A8",
            bmsPhase = "协议异常"
        )
        val findings = DiagnosticDoctor.evaluate(snap)
        assertTrue(findings.any { it.id == "nb_ble_auth_timeout" })
        assertTrue(findings.any { it.id == "bms_unavailable" })
        assertTrue(AppUpdateChecker.isNewerVersion("v1.2.0", "1.1.1"))
        assertFalse(AppUpdateChecker.isNewerVersion("v1.1.1", "1.1.1"))

        val gcj = CoordinateTransform.wgs84ToGCJ02(GeoCoordinate(39.9087, 116.3975))
        assertTrue(CoordinateTransform.distanceMeters(GeoCoordinate(39.9087, 116.3975), gcj) > 200.0)
    }

    @Test
    fun renderTextSanitizerAndV112DiagnosticsGuard() {
        val (clean1, hit1) = FighterHUDRenderer.sanitizeDisplayText("nanW")
        assertTrue(hit1)
        assertEquals("--W", clean1)

        val (clean2, hit2) = FighterHUDRenderer.sanitizeDisplayText("G 0.24  |  -nan W")
        assertTrue(hit2)
        assertEquals("G 0.24  |  -- W", clean2)

        val (_, hit3) = FighterHUDRenderer.sanitizeDisplayText("-inf km/h")
        assertTrue(hit3)

        assertFalse(FighterHUDRenderer.sanitizeDisplayText("WINDLINE AERO").second)
        assertFalse(FighterHUDRenderer.sanitizeDisplayText("ORBITAL POST").second)
        assertFalse(FighterHUDRenderer.sanitizeDisplayText("INFO 1850W").second)

        val tmpDir = File(System.getProperty("java.io.tmpdir"), "NinebotAndroidDiag-${System.nanoTime()}")
        try {
            tmpDir.mkdirs()
            val legacyFile = File(tmpDir, "legacy.jsonl")
            legacyFile.writeText(
                """{"id":"1","ts":1700000000000,"level":"INFO","category":"CAST","code":"NB_BLE","message":"正在连接九号蓝牙：2VDAF2535J0279","meta":{"sn":"SN=2VDAF2535J0279"}}""" + "\n"
            )
            val store = DiagnosticStore(maxEntries = 50, persistenceFile = legacyFile)
            assertFalse(store.allEntries().first().message.contains("2VDAF2535J0279"))
            assertTrue(store.allEntries().first().message.contains("2VDA****0279"))

            store.record(DiagnosticLevel.INFO, DiagnosticCategory.BMS, "BMS_TELEMETRY", "彦阳遥测采样：78.5V · +20.0A · +1570W")
            val snap = DiagnosticHealthSnapshot(
                appVersion = "1.2.0",
                buildNumber = "19",
                currentThemeId = "cyberSport",
                themeTitle = "运动霓虹 (CYBER SPORT)",
                targetFPS = 45,
                actualFPS = 44.6,
                framePipelineMs = 8.4,
                bmsVoltageVolts = 78.5,
                bmsCurrentAmps = 20.0,
                bmsPowerWatts = 0,
                renderAnomalyCount = 2,
                lastRenderAnomaly = "[cyberSport] nanW"
            )
            val findings = DiagnosticDoctor.evaluate(snap)
            assertTrue(findings.any { it.id == "hud_render_anomaly" })
            assertTrue(findings.any { it.id == "bms_power_mismatch" })

            val jsonFile = store.exportJSONBundleFile(snap, tmpDir)
            val text = jsonFile.readText()
            assertFalse(text.contains("2VDAF2535J0279"))
            assertTrue(text.contains("\"currentThemeId\""))
            assertTrue(text.contains("\"actualFPS\""))
            assertTrue(text.contains("\"framePipelineMs\""))
            assertTrue(text.contains("\"exportedEntryCount\": 1"))
        } finally {
            tmpDir.deleteRecursively()
        }
    }

    @Test
    fun castSubnetDetectionAndPreEncodeCongestionDrainGuard() {
        assertTrue(com.ninebotfighterhud.app.services.NetworkInterfaceDiscovery.isSameSubnet("192.168.1.3", "192.168.1.1"))
        assertFalse(com.ninebotfighterhud.app.services.NetworkInterfaceDiscovery.isSameSubnet("10.244.32.145", "192.168.1.1"))
        assertFalse(com.ninebotfighterhud.app.services.NetworkInterfaceDiscovery.isSameSubnet(null, "192.168.1.1"))

        val gov = NinebotCongestionGovernor(1_500_000)
        // L0/L1 不跳过任何帧
        assertFalse(gov.shouldSkipFrameForDrain(isKeyframe = false))
        gov.recordRtt(220.0, 5.0) // -> L1
        assertEquals(1, gov.level)
        assertFalse(gov.shouldSkipFrameForDrain(isKeyframe = false))

        // 进入 L2：关键帧绝不跳过并重置切换器；非关键帧在编码前交替跳过
        gov.recordRtt(280.0, 8.0) // -> L2
        assertEquals(2, gov.level)
        assertFalse(gov.shouldSkipFrameForDrain(isKeyframe = true))
        assertTrue(gov.shouldSkipFrameForDrain(isKeyframe = false))
        assertFalse(gov.shouldSkipFrameForDrain(isKeyframe = false))
        assertTrue(gov.shouldSkipFrameForDrain(isKeyframe = false))
        // 再次遇到关键帧必须放行并重置
        assertFalse(gov.shouldSkipFrameForDrain(isKeyframe = true))
    }

    @Test
    fun v121StableFPSCapLegacyMigrationAndNaNImmunityGuard() {
        assertEquals(25, HUDThemeStyle.entries.size)
        assertEquals(30, com.ninebotfighterhud.app.core.models.DashboardScreenSize.FIVE_INCH.maxFPS)
        assertEquals(30, com.ninebotfighterhud.app.core.models.DashboardScreenSize.SEVEN_INCH.maxFPS)
        assertEquals(listOf(15, 20, 25, 30), com.ninebotfighterhud.app.core.models.DashboardScreenSize.FIVE_INCH.fpsPresets)
        assertEquals(listOf(15, 20, 25, 30), com.ninebotfighterhud.app.core.models.DashboardScreenSize.SEVEN_INCH.fpsPresets)
        assertEquals(1_200_000, com.ninebotfighterhud.app.core.models.DashboardScreenSize.FIVE_INCH.bitrateForFPS(15))
        assertEquals(1_500_000, com.ninebotfighterhud.app.core.models.DashboardScreenSize.FIVE_INCH.bitrateForFPS(20))
        assertEquals(1_700_000, com.ninebotfighterhud.app.core.models.DashboardScreenSize.FIVE_INCH.bitrateForFPS(25))
        assertEquals(1_800_000, com.ninebotfighterhud.app.core.models.DashboardScreenSize.FIVE_INCH.bitrateForFPS(30))
        assertEquals(2_400_000, com.ninebotfighterhud.app.core.models.DashboardScreenSize.SEVEN_INCH.bitrateForFPS(30))

        // 旧版 v1.2.0 保存了 60 FPS 时，normalized() 必须收敛到 30 FPS 并清理非有限参数
        val migrated = com.ninebotfighterhud.app.core.models.AppSettings(
            targetFPS = 60,
            maxPowerWatts = Double.NaN
        ).normalized()
        assertEquals(30, migrated.targetFPS)
        assertEquals(30, migrated.effectiveFPS)
        assertEquals(3600.0, migrated.maxPowerWatts, 0.01)

        val sweepCadence = StreamCadenceController(activeFPS = 30, idleFPS = 2, idleDrainEnabled = true)
        val sweepState = HUDRenderState(
            themeStyle = HUDThemeStyle.CLASSIC_TWIN_DIAL,
            speedKmh = 0.0,
            sweepProgress = 0.4
        )
        sweepCadence.evaluateFrame(0.0, sweepState)
        val decision = sweepCadence.evaluateFrame(2.5, sweepState)
        assertFalse(sweepCadence.isIdleDraining)
        assertTrue(decision.shouldEmit)

        // DisplayTelemetryAnimator / HUDRenderState / NavHUDState / CoordinateTransform 对 NaN/Inf 免疫
        val animator = DisplayTelemetryAnimator()
        animator.step(38.0, 0.2, 1600, 0.033)
        val out = animator.step(Double.NaN, Double.POSITIVE_INFINITY, 1400, Double.NaN)
        assertTrue(out.speedKmh.isFinite())
        assertTrue(out.longitudinalG.isFinite())

        val badNav = com.ninebotfighterhud.app.core.models.NavHUDState(
            isNavigating = true,
            distanceToTurnMeters = Double.NaN,
            remainingDistanceMeters = Double.POSITIVE_INFINITY,
            remainingDurationSeconds = Double.NaN
        )
        assertEquals("前方", badNav.formattedTurnDistance)
        assertEquals("余 0m", badNav.formattedRemainingDistance)
        assertEquals("约1分", badNav.formattedETA)

        val badState = HUDRenderState(speedKmh = Double.NaN, headingDegrees = Double.NaN)
        assertFalse(badState.isRedline)
        assertEquals(0, badState.normalizedHeadingInt)
        assertEquals("N", badState.compassCardinal)
        assertEquals(359, HUDRenderState(headingDegrees = -1.0).normalizedHeadingInt)
        assertEquals(0, HUDRenderState(headingDegrees = 360.0).normalizedHeadingInt)

        val polar = CoordinateTransform.tileCoordinates(GeoCoordinate(90.0, Double.NaN), 17)
        assertTrue(polar.first.isFinite() && polar.second.isFinite())

        // DiagnosticStore JSON 导出遇 NaN 不崩溃，并包含新字段与单调 revision
        val tmpDir = createTempDir(prefix = "nhud_v121_nan_")
        try {
            val store = DiagnosticStore(maxEntries = 10)
            val rev0 = store.revision
            store.record(DiagnosticLevel.INFO, DiagnosticCategory.CAST, "CAST_PERF", "ok")
            assertTrue(store.revision > rev0)
            val nanSnap = DiagnosticHealthSnapshot(
                appVersion = "1.2.1",
                buildNumber = "20",
                isCasting = true,
                sentFrames = 100,
                instrumentConnected = false,
                actualFPS = Double.NaN,
                framePipelineMs = Double.POSITIVE_INFINITY,
                avgPreviewRenderMs = 35.0,
                liveSpeedKmh = Double.NaN,
                bmsVoltageVolts = Double.NaN
            )
            val findings = DiagnosticDoctor.evaluate(nanSnap)
            assertTrue(findings.any { it.id == "cast_no_heartbeat" })
            assertTrue(findings.any { it.id == "render_slow" })
            val jsonFile = store.exportJSONBundleFile(nanSnap, tmpDir)
            val jsonText = jsonFile.readText()
            assertTrue(jsonText.contains("\"sentFrames\": 100"))
            assertFalse(jsonText.contains("NaN"))
        } finally {
            tmpDir.deleteRecursively()
        }
    }

    @Test
    fun factoryNosRegisterDecoding() {
        val active = NinebotRegisterResponse.decodeFactoryNos(byteArrayOf(96, 1))
        assertEquals(FactoryNosReading(percent = 96, isOpen = true), active)

        val closed = NinebotRegisterResponse.decodeFactoryNos(byteArrayOf(100, 0))
        assertEquals(FactoryNosReading(percent = 100, isOpen = false), closed)

        assertNull(NinebotRegisterResponse.decodeFactoryNos(byteArrayOf(0xFF.toByte(), 0xFF.toByte())))
        assertNull(NinebotRegisterResponse.decodeFactoryNos(byteArrayOf(101, 1)))
        assertNull(NinebotRegisterResponse.decodeFactoryNos(byteArrayOf(80, 2)))
        assertNull(NinebotRegisterResponse.decodeFactoryNos(byteArrayOf(80)))
    }

    @Test
    fun nitroEngineFactoryNosSyncAndFlatTailCutoff() {
        val engine = NitroBoostEngine()
        val config = NitroBoostConfig(enabled = true, mode = NitroTriggerMode.AUTO, sensitivity = NitroSensitivity.STANDARD)

        // 首帧种子：100% 且开启，尚未消耗，不触发
        val s0 = engine.step(
            uptime = 1.0, config = config, speedKmh = 35.0, powerWatts = 1200, voltageVolts = 62.0,
            longitudinalG = 0.1, bleConnected = true, factoryNosPercent = 100, factoryNosOpen = true,
            factoryNosUpdatedUptime = 1.0
        )
        assertTrue(s0.isFactorySource)
        assertEquals(NitroStage.INACTIVE, s0.stage)

        // 实车氮气消耗 100 -> 96：立即激活原厂路径
        val s1 = engine.step(
            uptime = 1.42, config = config, speedKmh = 40.0, powerWatts = 1800, voltageVolts = 62.0,
            longitudinalG = 0.2, bleConnected = true, factoryNosPercent = 96, factoryNosOpen = true,
            factoryNosUpdatedUptime = 1.42
        )
        assertTrue(s1.isFactorySource)
        assertTrue(s1.isActive)
        assertEquals(96.0, s1.tankPercent, 0.01)

        // 连续 2 次新包停在 96%（不再消耗）：防 EMA 平尾粘连，退出激发
        engine.step(
            uptime = 1.84, config = config, speedKmh = 40.0, powerWatts = 800, voltageVolts = 62.0,
            longitudinalG = 0.0, bleConnected = true, factoryNosPercent = 96, factoryNosOpen = true,
            factoryNosUpdatedUptime = 1.84
        )
        val s3 = engine.step(
            uptime = 2.26, config = config, speedKmh = 40.0, powerWatts = 800, voltageVolts = 62.0,
            longitudinalG = 0.0, bleConnected = true, factoryNosPercent = 96, factoryNosOpen = true,
            factoryNosUpdatedUptime = 2.26
        )
        assertTrue(s3.isFactorySource)
        assertEquals(0.0, s3.elapsedSec, 0.001)
    }

    @Test
    fun nitroEngineAlgorithmicThresholdRejectsSteadyCruiseAndTriggersOnHardPull() {
        val engine = NitroBoostEngine()
        val config = NitroBoostConfig(enabled = true, mode = NitroTriggerMode.ALGORITHM_ONLY, sensitivity = NitroSensitivity.STANDARD)

        // 1. 60V 车匀速 28 km/h + 1400W 巡航 2 秒（无加速爬升）：不应误触发
        var t = 1.0
        var last = NitroRenderState()
        repeat(40) {
            last = engine.step(
                uptime = t, config = config, speedKmh = 28.0, powerWatts = 1400, voltageVolts = 62.0,
                nominalVoltage = 60, longitudinalG = 0.02
            )
            t += 0.05
        }
        assertFalse("匀速高功率巡航不应误触发氮气", last.isActive)

        // 2. 真实全油门持续拉速（每秒 +9 km/h，1800W）：0.35s 时仍在防抖期未触发，超过 0.70s 后触发
        var speed = 16.0
        var activatedAt: Double? = null
        val pullStart = t
        repeat(30) {
            speed += 0.45
            last = engine.step(
                uptime = t, config = config, speedKmh = speed, powerWatts = 1800, voltageVolts = 62.0,
                nominalVoltage = 60, longitudinalG = 0.24
            )
            if (last.isActive && activatedAt == null) {
                activatedAt = t - pullStart
            }
            t += 0.05
        }
        assertNotNull("持续全油门加速应触发氮气", activatedAt)
        assertTrue("标准档应经过 ~0.70s 防抖才触发，实际=${activatedAt}", activatedAt!! >= 0.65)
    }

    @Test
    fun nitroTriggerModeLegacyDecodingCompatibility() {
        assertEquals(NitroTriggerMode.ALGORITHM_ONLY, NitroTriggerMode.fromRaw("powerOnly"))
        assertEquals(NitroTriggerMode.ALGORITHM_ONLY, NitroTriggerMode.fromRaw("gForceOnly"))
        assertEquals(NitroTriggerMode.ALGORITHM_ONLY, NitroTriggerMode.fromRaw("algorithm"))
        assertEquals(NitroTriggerMode.FACTORY_ONLY, NitroTriggerMode.fromRaw("factoryOnly"))
        assertEquals(NitroTriggerMode.FACTORY_ONLY, NitroTriggerMode.fromRaw("factory"))
        assertEquals(NitroTriggerMode.AUTO, NitroTriggerMode.fromRaw("auto"))
        assertEquals(NitroTriggerMode.AUTO, NitroTriggerMode.fromRaw("unknown"))
    }
}

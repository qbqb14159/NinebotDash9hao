package com.zyfzsi.ninebotdash.core.custom

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test
import java.io.File
import kotlin.math.roundToLong

class CrossPlatformGoldenVectorsTest {

    private fun vectorsDirectory(): File {
        var dir: File? = File(System.getProperty("user.dir") ?: ".").canonicalFile
        repeat(8) {
            val cur = dir ?: return@repeat
            val candidate = File(cur, "Custom/test_vectors")
            if (candidate.isDirectory) return candidate
            dir = cur.parentFile
        }
        error("Could not locate Custom/test_vectors starting from ${System.getProperty("user.dir")}")
    }

    @Suppress("UNCHECKED_CAST")
    private fun loadJsonObject(filename: String): Map<String, Any?> {
        val file = File(vectorsDirectory(), filename)
        val raw = file.readText(Charsets.UTF_8)
        return SimpleJsonParser(raw).parseValue() as Map<String, Any?>
    }

    private fun Map<String, Any?>.obj(key: String): Map<String, Any?> {
        @Suppress("UNCHECKED_CAST")
        return this[key] as Map<String, Any?>
    }

    private fun Map<String, Any?>.arr(key: String): List<Any?> {
        @Suppress("UNCHECKED_CAST")
        return this[key] as List<Any?>
    }

    private fun Map<String, Any?>.dbl(key: String): Double = (this[key] as Number).toDouble()
    private fun Map<String, Any?>.dblOrNull(key: String): Double? = (this[key] as Number?)?.toDouble()
    private fun Map<String, Any?>.int(key: String): Int = (this[key] as Number).toInt()
    private fun Map<String, Any?>.bool(key: String): Boolean = this[key] as Boolean
    private fun Map<String, Any?>.str(key: String): String = this[key] as String
    private fun Map<String, Any?>.strOrNull(key: String): String? = this[key] as String?

    private fun parsePollGroup(raw: String): YanyangPollGroup = when (raw) {
        "pack" -> YanyangPollGroup.PACK
        "socTempCap" -> YanyangPollGroup.SOC_TEMP_CAP
        "cells" -> YanyangPollGroup.CELLS
        "statusFault" -> YanyangPollGroup.STATUS_FAULT
        "balancing" -> YanyangPollGroup.BALANCING
        else -> error("Unknown poll group: $raw")
    }

    // MARK: - 1. FirstConnectRecoveryPolicy

    @Test
    fun firstConnectRecoveryGoldenVectors() {
        val root = loadJsonObject("first_connect_recovery_vectors.json")
        val c = root.obj("constants")

        assertEquals(c.dbl("ninebotGattSetupTimeoutSec"), FirstConnectRecoveryPolicy.NINEBOT_GATT_SETUP_TIMEOUT_MS / 1000.0, 1e-9)
        assertEquals(c.dbl("wifiFirstHeartbeatInitialWaitSec"), FirstConnectRecoveryPolicy.WIFI_FIRST_HEARTBEAT_INITIAL_WAIT_SEC, 1e-9)
        val expectedLadder = c.arr("wifiFirstConnectCooldownLadderSec").map { (it as Number).toDouble() }
        assertEquals(expectedLadder, FirstConnectRecoveryPolicy.WIFI_FIRST_CONNECT_COOLDOWN_LADDER_SEC.toList())

        for (item in root.arr("cooldownCases")) {
            @Suppress("UNCHECKED_CAST")
            val row = item as Map<String, Any?>
            assertEquals(
                row.dbl("expectedCooldownSec"),
                FirstConnectRecoveryPolicy.cooldownSec(row.int("afterAttemptCount")),
                1e-9
            )
        }

        for (item in root.arr("timelineScenarios")) {
            @Suppress("UNCHECKED_CAST")
            val scenario = item as Map<String, Any?>
            val name = scenario.str("name")
            val startedAt = scenario.dbl("startedAt")
            val state = FirstConnectWiFiRecoveryState()
            scenario.arr("steps").forEachIndexed { idx, stepAny ->
                @Suppress("UNCHECKED_CAST")
                val step = stepAny as Map<String, Any?>
                if (step.bool("reset")) {
                    state.reset()
                }
                val triggered = state.shouldTriggerRecovery(
                    startedAt = startedAt,
                    now = step.dbl("now"),
                    hasReceivedHeartbeat = step.bool("hasReceivedHeartbeat"),
                    hasPortConflict = step.bool("hasPortConflict")
                )
                assertEquals("$name step[$idx] trigger mismatch", step.bool("expectedTrigger"), triggered)
                if (triggered && step.bool("recordOnTrigger")) {
                    state.recordRecoveryTriggered(step.dbl("now"))
                }
                assertEquals("$name step[$idx] attemptCount mismatch", step.int("expectedAttemptCountAfter"), state.attemptCount)
            }
        }
    }

    // MARK: - 2. ReconnectBackoffPolicy

    @Test
    fun reconnectBackoffGoldenVectors() {
        val root = loadJsonObject("reconnect_backoff_vectors.json")
        val c = root.obj("constants")

        assertEquals(c.dbl("shortWindowSec"), ReconnectBackoffPolicy.SHORT_WINDOW_MS / 1000.0, 1e-9)
        assertEquals(c.dbl("mediumWindowSec"), ReconnectBackoffPolicy.MEDIUM_WINDOW_MS / 1000.0, 1e-9)
        assertEquals(
            c.arr("shortDelaysSec").map { (it as Number).toDouble() },
            ReconnectBackoffPolicy.SHORT_DELAYS_MS.map { it / 1000.0 }
        )
        assertEquals(
            c.arr("mediumDelaysSec").map { (it as Number).toDouble() },
            ReconnectBackoffPolicy.MEDIUM_DELAYS_MS.map { it / 1000.0 }
        )
        assertEquals(c.dbl("longForegroundDelaySec"), ReconnectBackoffPolicy.LONG_FOREGROUND_DELAY_MS / 1000.0, 1e-9)
        assertEquals(c.dbl("longBackgroundDelaySec"), ReconnectBackoffPolicy.LONG_BACKGROUND_DELAY_MS / 1000.0, 1e-9)
        assertEquals(c.dbl("fallbackScanWindowSec"), ReconnectBackoffPolicy.FALLBACK_SCAN_WINDOW_MS / 1000.0, 1e-9)
        assertEquals(c.dbl("connectedReprobeFastIntervalSec"), ReconnectBackoffPolicy.CONNECTED_REPROBE_FAST_INTERVAL_MS / 1000.0, 1e-9)
        assertEquals(c.dbl("connectedReprobeSlowIntervalSec"), ReconnectBackoffPolicy.CONNECTED_REPROBE_SLOW_INTERVAL_MS / 1000.0, 1e-9)
        assertEquals(c.dbl("connectedReprobeSlowdownAfterSec"), ReconnectBackoffPolicy.CONNECTED_REPROBE_SLOWDOWN_AFTER_MS / 1000.0, 1e-9)
        assertEquals(c.dbl("wakeLockReleaseNoHeartbeatSec"), ReconnectBackoffPolicy.WAKE_LOCK_RELEASE_NO_HEARTBEAT_MS / 1000.0, 1e-9)

        val tracker = ReconnectBackoffTracker()
        root.arr("backoffTimeline").forEachIndexed { idx, stepAny ->
            @Suppress("UNCHECKED_CAST")
            val step = stepAny as Map<String, Any?>
            if (step.bool("reset")) {
                tracker.reset()
            }
            val nowMs = (step.dbl("nowSec") * 1000.0).roundToLong()
            val d = tracker.nextDelay(nowMs = nowMs, isBackground = step.bool("isBackground"))
            assertEquals("backoff step[$idx] stage mismatch", step.str("expectedStage"), d.stage.tag)
            assertEquals("backoff step[$idx] delay mismatch", step.dbl("expectedDelaySec"), d.delaySec, 1e-9)
            assertEquals("backoff step[$idx] attemptInStage mismatch", step.int("expectedAttemptInStage"), d.attemptInStage)
            assertEquals("backoff step[$idx] totalAttempt mismatch", step.int("expectedTotalAttempt"), d.totalAttempt)
        }

        for (item in root.arr("connectedReprobeCases")) {
            @Suppress("UNCHECKED_CAST")
            val row = item as Map<String, Any?>
            val elapsedMs = (row.dbl("elapsedSec") * 1000.0).roundToLong()
            assertEquals(
                row.dbl("expectedIntervalSec"),
                ReconnectBackoffPolicy.connectedReprobeIntervalMs(elapsedMs) / 1000.0,
                1e-9
            )
        }

        for (item in root.arr("wakeLockCases")) {
            @Suppress("UNCHECKED_CAST")
            val row = item as Map<String, Any?>
            val noHbMs = (row.dbl("noHeartbeatSec") * 1000.0).roundToLong()
            assertEquals(row.bool("expectedRelease"), ReconnectBackoffPolicy.shouldReleasePowerLocks(noHbMs))
        }
    }

    // MARK: - 3. EnergyCredibilityPolicy

    @Test
    fun energyCredibilityGoldenVectors() {
        val root = loadJsonObject("energy_credibility_vectors.json")
        val c = root.obj("constants")

        assertEquals(c.dbl("yanyangFastPackIntervalSec"), EnergyCredibilityPolicy.YANYANG_FAST_PACK_INTERVAL_SEC, 1e-9)
        assertEquals(c.dbl("yanyangIdlePackIntervalSec"), EnergyCredibilityPolicy.YANYANG_IDLE_PACK_INTERVAL_SEC, 1e-9)
        assertEquals(c.dbl("yanyangFallbackPackIntervalSec"), EnergyCredibilityPolicy.YANYANG_FALLBACK_PACK_INTERVAL_SEC, 1e-9)
        assertEquals(c.int("yanyangConsecutiveTimeoutFallbackThreshold"), EnergyCredibilityPolicy.YANYANG_CONSECUTIVE_TIMEOUT_FALLBACK_THRESHOLD)
        assertEquals(c.int("yanyangRecoverySuccessThreshold"), EnergyCredibilityPolicy.YANYANG_RECOVERY_SUCCESS_THRESHOLD)
        assertEquals(c.dbl("yanyangSocTempCapIntervalSec"), EnergyCredibilityPolicy.YANYANG_SOC_TEMP_CAP_INTERVAL_SEC, 1e-9)
        assertEquals(c.dbl("yanyangSlowMetaIntervalSec"), EnergyCredibilityPolicy.YANYANG_SLOW_META_INTERVAL_SEC, 1e-9)
        assertEquals(c.dbl("maxPowerSampleAgeSec"), EnergyCredibilityPolicy.MAX_POWER_SAMPLE_AGE_SEC, 1e-9)
        assertEquals(c.dbl("maxIntegrationDtSec"), EnergyCredibilityPolicy.MAX_INTEGRATION_DT_SEC, 1e-9)

        for (item in root.arr("trapezoidalCases")) {
            @Suppress("UNCHECKED_CAST")
            val row = item as Map<String, Any?>
            val name = row.str("name")
            val res = EnergyCredibilityPolicy.trapezoidalEnergyWh(
                prevPowerW = row.dbl("prevPowerW"),
                currentPowerW = row.dbl("currentPowerW"),
                dtSec = row.dbl("dtSec")
            )
            assertEquals("$name dischargeWh mismatch", row.dbl("expectedDischargeWh"), res.dischargeWh, 1e-9)
            assertEquals("$name regenWh mismatch", row.dbl("expectedRegenWh"), res.regenWh, 1e-9)
        }

        for (item in root.arr("coulombCrossCheckCases")) {
            @Suppress("UNCHECKED_CAST")
            val row = item as Map<String, Any?>
            val name = row.str("name")
            val res = EnergyCredibilityPolicy.coulombCounterCrossCheck(
                startRemainingAh = row.dblOrNull("startRemainingAh"),
                endRemainingAh = row.dblOrNull("endRemainingAh"),
                avgVoltageV = row.dblOrNull("avgVoltageV"),
                integratedNetWh = row.dbl("integratedNetWh")
            )
            if (!row.bool("expectedValid")) {
                assertNull("$name expected null", res)
            } else {
                assertNotNull("$name expected non-null", res)
                assertEquals("$name delta mismatch", row.dbl("expectedConsumedAhDelta"), res!!.consumedAhDelta, 1e-9)
                assertEquals("$name estimatedWh mismatch", row.dbl("expectedEstimatedWh"), res.estimatedWh, 1e-9)
                val expDev = row.dblOrNull("expectedDeviationPercent")
                if (expDev != null) {
                    assertEquals("$name deviation mismatch", expDev, res.deviationPercent!!, 1e-6)
                } else {
                    assertNull("$name expected null deviation", res.deviationPercent)
                }
            }
        }

        val scheduler = YanyangPollScheduler()
        root.arr("pollSchedulerTimeline").forEachIndexed { idx, stepAny ->
            @Suppress("UNCHECKED_CAST")
            val step = stepAny as Map<String, Any?>
            when (val action = step.str("action")) {
                "plan" -> {
                    val plan = scheduler.nextPollPlan(
                        nowSec = step.dbl("nowSec"),
                        isMoving = step.bool("isMoving")
                    )
                    assertEquals("poll step[$idx] group mismatch", parsePollGroup(step.str("expectedGroup")), plan.group)
                    assertEquals("poll step[$idx] delay mismatch", step.dbl("expectedDelaySec"), plan.delaySec, 1e-6)
                    assertEquals("poll step[$idx] degraded mismatch", step.bool("expectedDegraded"), plan.isFallbackDegraded)
                }
                "success" -> {
                    scheduler.recordSuccess(parsePollGroup(step.str("group")), step.dbl("nowSec"))
                }
                "timeout" -> {
                    scheduler.recordTimeout(step.dbl("nowSec"))
                }
                else -> error("Unknown poll action: $action")
            }
        }
    }

    /** Zero-dependency minimal JSON parser for pure JVM `:core:test`. */
    private class SimpleJsonParser(private val src: String) {
        private var pos = 0

        fun parseValue(): Any? {
            skipWs()
            if (pos >= src.length) error("Unexpected EOF")
            return when (val ch = src[pos]) {
                '{' -> parseObject()
                '[' -> parseArray()
                '"' -> parseString()
                't' -> { expect("true"); true }
                'f' -> { expect("false"); false }
                'n' -> { expect("null"); null }
                '-', in '0'..'9' -> parseNumber()
                else -> error("Unexpected char '$ch' at $pos")
            }
        }

        private fun parseObject(): Map<String, Any?> {
            pos += 1 // '{'
            val map = LinkedHashMap<String, Any?>()
            skipWs()
            if (peek() == '}') { pos += 1; return map }
            while (true) {
                skipWs()
                val key = parseString()
                skipWs()
                require(peek() == ':') { "Expected ':' at $pos" }
                pos += 1
                map[key] = parseValue()
                skipWs()
                when (peek()) {
                    ',' -> pos += 1
                    '}' -> { pos += 1; return map }
                    else -> error("Expected ',' or '}' at $pos")
                }
            }
        }

        private fun parseArray(): List<Any?> {
            pos += 1 // '['
            val list = ArrayList<Any?>()
            skipWs()
            if (peek() == ']') { pos += 1; return list }
            while (true) {
                list.add(parseValue())
                skipWs()
                when (peek()) {
                    ',' -> pos += 1
                    ']' -> { pos += 1; return list }
                    else -> error("Expected ',' or ']' at $pos")
                }
            }
        }

        private fun parseString(): String {
            require(peek() == '"') { "Expected '\"' at $pos" }
            pos += 1
            val sb = StringBuilder()
            while (pos < src.length) {
                val ch = src[pos++]
                when (ch) {
                    '"' -> return sb.toString()
                    '\\' -> {
                        val esc = src[pos++]
                        when (esc) {
                            '"', '\\', '/' -> sb.append(esc)
                            'b' -> sb.append('\b')
                            'f' -> sb.append('\u000C')
                            'n' -> sb.append('\n')
                            'r' -> sb.append('\r')
                            't' -> sb.append('\t')
                            'u' -> {
                                val hex = src.substring(pos, pos + 4)
                                pos += 4
                                sb.append(hex.toInt(16).toChar())
                            }
                            else -> error("Unknown escape \\$esc")
                        }
                    }
                    else -> sb.append(ch)
                }
            }
            error("Unterminated string")
        }

        private fun parseNumber(): Number {
            val start = pos
            if (peek() == '-') pos += 1
            while (pos < src.length && src[pos] in '0'..'9') pos += 1
            var isFloat = false
            if (peek() == '.') {
                isFloat = true
                pos += 1
                while (pos < src.length && src[pos] in '0'..'9') pos += 1
            }
            if (peek() == 'e' || peek() == 'E') {
                isFloat = true
                pos += 1
                if (peek() == '+' || peek() == '-') pos += 1
                while (pos < src.length && src[pos] in '0'..'9') pos += 1
            }
            val token = src.substring(start, pos)
            return if (isFloat) token.toDouble() else token.toLong()
        }

        private fun expect(literal: String) {
            require(src.startsWith(literal, pos)) { "Expected '$literal' at $pos" }
            pos += literal.length
        }

        private fun skipWs() {
            while (pos < src.length && src[pos] in " \t\r\n") pos += 1
        }

        private fun peek(): Char = if (pos < src.length) src[pos] else '\u0000'
    }
}

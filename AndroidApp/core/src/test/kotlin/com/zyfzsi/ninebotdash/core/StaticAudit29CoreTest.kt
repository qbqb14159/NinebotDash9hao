// Copyright (c) 2026 NinebotDash9hao Contributors (Fork of zyfzsi/NinebotDash)
// SPDX-License-Identifier: GPL-3.0-only

package com.zyfzsi.ninebotdash.core

import com.zyfzsi.ninebotdash.core.bms.BMSChecksum
import com.zyfzsi.ninebotdash.core.bms.BMSKind
import com.zyfzsi.ninebotdash.core.bms.BMSTelemetry
import com.zyfzsi.ninebotdash.core.bms.JBDBMSDriver
import com.zyfzsi.ninebotdash.core.bms.JikongBMSDriver
import com.zyfzsi.ninebotdash.core.bms.TianPowerBMSDriver
import com.zyfzsi.ninebotdash.core.custom.RideAnalyticsTrackPoint
import com.zyfzsi.ninebotdash.core.custom.RideTrackCorrection
import com.zyfzsi.ninebotdash.core.update.AppSemanticVersion
import com.zyfzsi.ninebotdash.core.update.AppUpdateChecker
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class StaticAudit29CoreTest {

    @Test
    fun item03_displayPointsPreservesSegmentStartCoordinate() {
        val pts = listOf(
            RideAnalyticsTrackPoint(timestamp = 0.0, latitude = 30.0000, longitude = 120.0000, speedKmh = 36.0, horizontalAccuracyMeters = 5.0),
            RideAnalyticsTrackPoint(timestamp = 1.0, latitude = 30.0001, longitude = 120.0000, speedKmh = 36.0, horizontalAccuracyMeters = 5.0),
            RideAnalyticsTrackPoint(timestamp = 20.0, latitude = 30.0100, longitude = 120.0100, speedKmh = 36.0, horizontalAccuracyMeters = 5.0),
            RideAnalyticsTrackPoint(timestamp = 21.0, latitude = 30.0101, longitude = 120.0100, speedKmh = 36.0, horizontalAccuracyMeters = 5.0)
        )
        val display = RideTrackCorrection.displayPoints(pts, segmentStartIndices = setOf(2))
        assertTrue(display[2].hasValidCoordinate)
        assertEquals(30.0100, display[2].latitude, 1e-7)
        assertEquals(120.0100, display[2].longitude, 1e-7)
    }

    @Test
    fun item04_highRateFreezeDetectedAndLowSpeedNotFalselyKilled() {
        val frozen5Hz = (0 until 10).map { i ->
            RideAnalyticsTrackPoint(timestamp = i * 0.2, latitude = 30.0, longitude = 120.0, speedKmh = 36.0, horizontalAccuracyMeters = 5.0)
        }
        val correctedFrozen = RideTrackCorrection.displayPoints(frozen5Hz)
        assertTrue(correctedFrozen.drop(2).any { !it.hasValidCoordinate })

        val lowSpeed = listOf(
            RideAnalyticsTrackPoint(timestamp = 0.0, latitude = 30.0, longitude = 120.0, speedKmh = 5.0, horizontalAccuracyMeters = 8.0),
            RideAnalyticsTrackPoint(timestamp = 1.0, latitude = 30.0, longitude = 120.0, speedKmh = 5.0, horizontalAccuracyMeters = 8.0),
            RideAnalyticsTrackPoint(timestamp = 2.0, latitude = 30.0, longitude = 120.0, speedKmh = 5.0, horizontalAccuracyMeters = 8.0),
            RideAnalyticsTrackPoint(timestamp = 3.0, latitude = 30.0 + 4.2 / 111195.0, longitude = 120.0, speedKmh = 5.0, horizontalAccuracyMeters = 8.0)
        )
        val correctedLow = RideTrackCorrection.displayPoints(lowSpeed)
        assertTrue(correctedLow.all { it.hasValidCoordinate })
    }

    @Test
    fun item07_19_tianPowerFieldFreshnessAndUnknownCmdRejected() {
        val driver = TianPowerBMSDriver()
        var tel = BMSTelemetry()
        val f83 = ByteArray(20).apply {
            this[0] = 0x55; this[2] = 0x83.toByte(); this[19] = 0xAA.toByte()
            this[4] = 80; this[5] = 0x1C; this[6] = 0x20; this[13] = 0xFC.toByte(); this[14] = 0x18
        }
        val (t1, r1) = driver.ingestNotification(f83, tel, 100_000L, 10.0)
        tel = t1
        assertEquals(1, r1.validFrames)
        assertEquals(10.0, tel.effectivePowerUpdatedUptimeSec!!, 1e-6)
        assertEquals(10.0, tel.effectiveSocUpdatedUptimeSec!!, 1e-6)
        assertNull(tel.effectiveRemainingCapacityUpdatedUptimeSec)

        val f84 = ByteArray(20).apply {
            this[0] = 0x55; this[2] = 0x84.toByte(); this[19] = 0xAA.toByte()
            this[3] = 20; this[5] = 0x0B; this[6] = 0xB8.toByte(); this[7] = 0x09; this[8] = 0xC4.toByte()
        }
        val (t2, r2) = driver.ingestNotification(f84, tel, 115_000L, 25.0)
        tel = t2
        assertEquals(1, r2.validFrames)
        assertEquals(10.0, tel.effectivePowerUpdatedUptimeSec!!, 1e-6)
        assertEquals(10.0, tel.effectiveSocUpdatedUptimeSec!!, 1e-6)
        assertEquals(25.0, tel.effectiveRemainingCapacityUpdatedUptimeSec!!, 1e-6)

        val (t3, _) = driver.ingestNotification(f83, tel, 130_000L, 40.0)
        tel = t3
        assertEquals(40.0, tel.effectivePowerUpdatedUptimeSec!!, 1e-6)
        assertEquals(40.0, tel.effectiveSocUpdatedUptimeSec!!, 1e-6)
        assertEquals(25.0, tel.effectiveRemainingCapacityUpdatedUptimeSec!!, 1e-6)

        val unk = ByteArray(20).apply { this[0] = 0x55; this[2] = 0x99.toByte(); this[19] = 0xAA.toByte() }
        val (_, rUnk) = driver.ingestNotification(unk, tel, 140_000L, 50.0)
        assertEquals(0, rUnk.validFrames)
        assertEquals(20, rUnk.droppedBytes)
    }

    @Test
    fun item08_jbd04DoesNotRefreshStale03Group() {
        val driver = JBDBMSDriver()
        fun makeFrame(cmd: Int, payload: ByteArray): ByteArray {
            val body = byteArrayOf(0x00, payload.size.toByte()) + payload
            val crc = BMSChecksum.jbdChecksum(body, 0, body.size)
            return byteArrayOf(0xDD.toByte(), cmd.toByte()) + body +
                byteArrayOf(((crc ushr 8) and 0xFF).toByte(), (crc and 0xFF).toByte(), 0x77)
        }
        val basic = ByteArray(23).apply {
            this[0] = 0x1C; this[1] = 0x20
            this[2] = 0xFC.toByte(); this[3] = 0x18
            this[4] = 0x09; this[5] = 0xC4.toByte()
            this[6] = 0x0B; this[7] = 0xB8.toByte()
            this[19] = 85; this[21] = 20
        }
        val (t1, r1) = driver.ingestNotification(makeFrame(0x03, basic), BMSTelemetry(), 100_000L, 10.0)
        assertEquals(1, r1.validFrames)
        assertEquals(10.0, t1.effectivePowerUpdatedUptimeSec!!, 1e-6)
        assertEquals(10.0, t1.effectiveSocUpdatedUptimeSec!!, 1e-6)
        assertEquals(10.0, t1.effectiveRemainingCapacityUpdatedUptimeSec!!, 1e-6)

        val cells = byteArrayOf(0x0E, 0x10, 0x0E, 0x24)
        val (t2, r2) = driver.ingestNotification(makeFrame(0x04, cells), t1, 120_000L, 30.0)
        assertEquals(1, r2.validFrames)
        assertEquals(120.0, t2.cellDeltaSampleTimestamp!!, 1e-6)
        assertEquals(10.0, t2.effectivePowerUpdatedUptimeSec!!, 1e-6)
        assertEquals(10.0, t2.effectiveSocUpdatedUptimeSec!!, 1e-6)
        assertEquals(10.0, t2.effectiveRemainingCapacityUpdatedUptimeSec!!, 1e-6)
    }

    @Test
    fun item18_jk02HeaderSplitAcrossNotifications1To3Bytes() {
        val frame = ByteArray(300)
        frame[0] = 0x55; frame[1] = 0xAA.toByte(); frame[2] = 0xEB.toByte(); frame[3] = 0x90.toByte()
        frame[4] = 0x03
        "JK-B2A24S".toByteArray().copyInto(frame, 6)
        "11.28".toByteArray().copyInto(frame, 30)
        frame[299] = BMSChecksum.sum8(frame, 0, 299).toByte()

        for (splitAt in 1..3) {
            val driver = JikongBMSDriver()
            val (t1, r1) = driver.ingestNotification(frame.copyOfRange(0, splitAt), BMSTelemetry(), 1000L, 1.0)
            assertEquals(0, r1.validFrames)
            val (t2, r2) = driver.ingestNotification(frame.copyOfRange(splitAt, 300), t1, 1100L, 1.1)
            assertEquals("Failed split at $splitAt", 1, r2.validFrames)
            assertEquals(BMSKind.JIKONG, t2.detectedKind)
        }
    }

    @Test
    fun item25_appUpdateCheckerCustomRevisionOrderingAndChannelGuard() {
        val c3 = AppSemanticVersion.parse("v1.7.3-custom.3")!!
        val c4 = AppSemanticVersion.parse("v1.7.3-custom.4")!!
        val c10 = AppSemanticVersion.parse("v1.7.3-custom.10")!!
        val base = AppSemanticVersion.parse("v1.7.3")!!
        val next = AppSemanticVersion.parse("v1.7.4")!!
        val beta = AppSemanticVersion.parse("v1.7.3-beta.5")!!

        assertFalse(c3.isPrerelease)
        assertTrue(c3.isCustomRelease)
        assertEquals("v1.7.3-custom.3", c3.normalizedTag)

        assertTrue(AppUpdateChecker.isNewer(c4, "1.7.3-custom.3"))
        assertTrue(AppUpdateChecker.isNewer(c10, "1.7.3-custom.4"))
        assertFalse(AppUpdateChecker.isNewer(c3, "1.7.3-custom.4"))
        assertFalse(AppUpdateChecker.isNewer(base, "1.7.3-custom.3"))
        assertFalse(AppUpdateChecker.isNewer(beta, "1.7.3-custom.3"))
        assertTrue(AppUpdateChecker.isNewer(next, "1.7.3-custom.3"))
        assertFalse(AppUpdateChecker.isNewer(c4, "1.7.3"))
        assertNotNull(AppUpdateChecker.parseGitHubLatestReleaseJson("""{"tag_name":"v1.7.3-custom.4","draft":false,"prerelease":false}""", allowPrerelease = false))

        // Entry-point selection: BuildConfig.CUSTOM_RELEASE_TAG preferred when valid, fallback to VERSION_NAME otherwise
        val selectedCustom = AppUpdateChecker.resolveEffectiveCurrentVersion(
            customReleaseTag = " v1.7.3-custom.3 ",
            fallbackVersion = "1.7.3"
        )
        assertEquals("v1.7.3-custom.3", selectedCustom)
        assertTrue(AppUpdateChecker.isNewer(c4, selectedCustom))
        assertFalse(AppUpdateChecker.isNewer(base, selectedCustom))

        val fallbackBlank = AppUpdateChecker.resolveEffectiveCurrentVersion(
            customReleaseTag = "   ",
            fallbackVersion = "1.7.3"
        )
        assertEquals("1.7.3", fallbackBlank)
        assertFalse(AppUpdateChecker.isNewer(c4, fallbackBlank))
        assertTrue(AppUpdateChecker.isNewer(next, fallbackBlank))

        val fallbackInvalid = AppUpdateChecker.resolveEffectiveCurrentVersion(
            customReleaseTag = "not-a-tag",
            fallbackVersion = "1.7.3"
        )
        assertEquals("1.7.3", fallbackInvalid)
    }
}

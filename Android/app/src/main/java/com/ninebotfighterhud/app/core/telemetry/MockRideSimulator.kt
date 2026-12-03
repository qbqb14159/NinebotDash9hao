package com.ninebotfighterhud.app.core.telemetry

import com.ninebotfighterhud.app.core.models.CyclingRouteMode
import com.ninebotfighterhud.app.core.models.GeoCoordinate
import com.ninebotfighterhud.app.core.models.ManeuverType
import com.ninebotfighterhud.app.core.models.MaxSpeedScale
import com.ninebotfighterhud.app.core.models.NavHUDState
import com.ninebotfighterhud.app.core.models.NavRoute
import com.ninebotfighterhud.app.core.models.NavStep
import com.ninebotfighterhud.app.core.models.YYBMSOperatingState
import com.ninebotfighterhud.app.core.models.YYBMSProtocolVariant
import com.ninebotfighterhud.app.core.models.YYBMSReading
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sin

class MockRideSimulator {
    data class TickOutput(
        val speedKmh: Double,
        val longitudinalG: Double,
        val headingDegrees: Double,
        val tripDistanceKm: Double,
        val maxSpeedKmh: Double,
        val avgSpeedKmh: Double,
        val rideDurationSeconds: Double,
        val bmsReading: YYBMSReading,
        val navState: NavHUDState
    )

    private var elapsed: Double = 0.0
    private var previousSpeedMps: Double = 0.0
    private var tripDistanceKm: Double = 6.8
    private var maxSpeedKmh: Double = 62.4
    private var heading: Double = 311.0
    private var socFloat: Double = 84.0

    private val demoRoute: NavRoute = run {
        val origin = GeoCoordinate(39.9985, 116.4720)
        val turnPoint = GeoCoordinate(40.0012, 116.4720)
        val afterTurn = GeoCoordinate(40.0012, 116.4675)
        val dest = GeoCoordinate(40.0048, 116.4675)
        NavRoute(
            destinationName = "望京 SOHO 充电站",
            destination = dest,
            mode = CyclingRouteMode.ELECTROBIKE,
            totalDistanceMeters = 7520.0,
            totalDurationSeconds = 1380.0,
            steps = listOf(
                NavStep("沿望京街向北骑行 300 米", "望京街", "直行", ManeuverType.STRAIGHT, 300.0, 45.0, listOf(origin, GeoCoordinate(39.9998, 116.4720), turnPoint)),
                NavStep("左转进入阜荣街辅路", "阜荣街辅路", "左转", ManeuverType.TURN_LEFT, 420.0, 65.0, listOf(turnPoint, GeoCoordinate(40.0012, 116.4695), afterTurn)),
                NavStep("右转进入广顺北大街到达目的地", "广顺北大街", "右转", ManeuverType.TURN_RIGHT, 6800.0, 1270.0, listOf(afterTurn, dest))
            )
        )
    }

    fun resetTrip() {
        tripDistanceKm = 0.0
        maxSpeedKmh = 0.0
        elapsed = 0.0
    }

    fun step(dt: Double, maxSpeedScale: MaxSpeedScale, includeDemoNavigation: Boolean): TickOutput {
        val clampedDt = dt.coerceIn(0.01, 0.25)
        elapsed += clampedDt

        val cycle = elapsed % 24.0
        val topSpeed = maxSpeedScale.kmh * 0.94
        val cruiseSpeed = maxSpeedScale.kmh * 0.54

        val targetSpeedKmh = when {
            cycle < 6.0 -> cruiseSpeed + sin(cycle * 1.1) * 3.5
            cycle < 11.5 -> {
                val p = (cycle - 6.0) / 5.5
                val eased = p * p * (3.0 - 2.0 * p)
                cruiseSpeed + (topSpeed - cruiseSpeed) * eased
            }
            cycle < 15.5 -> {
                val p = (cycle - 11.5) / 4.0
                val eased = p * p * (3.0 - 2.0 * p)
                topSpeed - (topSpeed - 12.0) * eased
            }
            cycle < 18.0 -> max(0.0, 12.0 * (1.0 - (cycle - 15.5) / 2.5))
            else -> {
                val p = (cycle - 18.0) / 6.0
                val eased = p * p * (3.0 - 2.0 * p)
                cruiseSpeed * eased
            }
        }

        val speedMps = targetSpeedKmh / 3.6
        val accelMps2 = (speedMps - previousSpeedMps) / clampedDt
        previousSpeedMps = speedMps

        val longitudinalG = (accelMps2 / 9.80665).coerceIn(-1.2, 1.2)
        tripDistanceKm += (speedMps * clampedDt) / 1000.0
        if (targetSpeedKmh > maxSpeedKmh) maxSpeedKmh = targetSpeedKmh

        val aeroPower = 0.045 * targetSpeedKmh.pow(2.15) + 4.5 * targetSpeedKmh
        val accelPower = longitudinalG * 4600.0
        var powerWatts = (aeroPower + accelPower).roundToInt()
        if (targetSpeedKmh < 1.0 && abs(longitudinalG) < 0.03) powerWatts = 18
        powerWatts = powerWatts.coerceIn(-1100, 3800)

        val openCircuitVoltage = 54.0 + (socFloat / 100.0) * 6.5
        val currentAmps = powerWatts / max(45.0, openCircuitVoltage)
        val packVoltage = max(44.0, openCircuitVoltage - currentAmps * 0.055)
        socFloat = (socFloat - (powerWatts * clampedDt / 3600.0) / (54.0 * 90.0) * 100.0).coerceIn(12.0, 99.0)

        val avgCell = packVoltage / 16.0
        val cells = List(16) { i -> avgCell + ((i % 5) - 2) * 0.0025 }
        val opState = when {
            powerWatts < -25 -> YYBMSOperatingState.CHARGING
            powerWatts > 25 -> YYBMSOperatingState.DISCHARGING
            else -> YYBMSOperatingState.IDLE
        }

        val reading = YYBMSReading(
            variant = YYBMSProtocolVariant.YYBMS_B,
            address = 1,
            voltage = packVoltage,
            current = currentAmps,
            power = powerWatts,
            soc = socFloat.roundToInt(),
            soh = 98,
            capacityAh = 90.0,
            remainingAh = 90.0 * (socFloat / 100.0),
            cells = cells,
            temperatures = listOf(29.0, 30.5),
            mosTemperature = 36.0 + min(22.0, abs(powerWatts.toDouble()) / 240.0),
            operatingState = opState,
            details = mapOf(
                "协议" to "YYBMS B（模拟）",
                "型号" to "YY-BCU14-MOS-16S150A",
                "产品" to "彦阳智能保护板",
                "串数" to "16",
                "循环次数" to "46"
            )
        )

        heading = (311.0 + sin(elapsed * 0.18) * 28.0 + 360.0) % 360.0
        val avgSpeed = max(18.0, min(maxSpeedKmh, 34.8 + sin(elapsed * 0.1) * 4.0))

        val navState = if (includeDemoNavigation) {
            val progress = (elapsed % 20.0) / 20.0
            val turnDist = max(15.0, 140.0 * (1.0 - progress))
            val curCoord = GeoCoordinate(39.9985 + (40.0012 - 39.9985) * progress, 116.4720)
            NavHUDState(
                isNavigating = true,
                maneuver = ManeuverType.TURN_LEFT,
                distanceToTurnMeters = turnDist,
                roadName = "阜荣街辅路",
                actionText = "左转",
                remainingDistanceMeters = max(500.0, 7500.0 - tripDistanceKm * 120.0),
                remainingDurationSeconds = max(180.0, 1380.0 - elapsed * 2.0),
                currentLocationGCJ02 = curCoord,
                upcomingPolylineGCJ02 = demoRoute.fullPolyline,
                mapCenterGCJ02 = curCoord,
                mapMetersPerPixel = 1.1
            )
        } else NavHUDState.freeCruise()

        return TickOutput(
            speedKmh = targetSpeedKmh,
            longitudinalG = longitudinalG,
            headingDegrees = heading,
            tripDistanceKm = tripDistanceKm,
            maxSpeedKmh = maxSpeedKmh,
            avgSpeedKmh = avgSpeed,
            rideDurationSeconds = elapsed,
            bmsReading = reading,
            navState = navState
        )
    }
}

package com.ninebotfighterhud.app

import com.ninebotfighterhud.app.core.models.CyclingRouteMode
import com.ninebotfighterhud.app.core.models.GeoCoordinate
import com.ninebotfighterhud.app.core.models.ManeuverType
import com.ninebotfighterhud.app.core.models.NavRoute
import com.ninebotfighterhud.app.core.models.NavStep
import com.ninebotfighterhud.app.core.navigation.AmapException
import com.ninebotfighterhud.app.core.navigation.AmapWebService
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class RouteCandidatesAndroidTest {

    private val origin = GeoCoordinate(39.9985, 116.4720)
    private val dest = GeoCoordinate(39.9042, 116.4074)

    @Test
    fun buildDirectionURLClampsAlternativeRoute() {
        val single = AmapWebService.buildDirectionURL(origin, dest, CyclingRouteMode.ELECTROBIKE, "test_key", 1)
        assertTrue(single.startsWith("https://restapi.amap.com/v5/direction/electrobike?"))
        assertFalse(single.contains("alternative_route="))

        val below = AmapWebService.buildDirectionURL(origin, dest, CyclingRouteMode.BICYCLING, "test_key", 0)
        assertTrue(below.startsWith("https://restapi.amap.com/v5/direction/bicycling?"))
        assertFalse(below.contains("alternative_route="))

        val three = AmapWebService.buildDirectionURL(origin, dest, CyclingRouteMode.ELECTROBIKE, "test_key", 3)
        assertTrue(three.contains("alternative_route=3"))

        val clamped = AmapWebService.buildDirectionURL(origin, dest, CyclingRouteMode.ELECTROBIKE, "test_key", 9)
        assertTrue(clamped.contains("alternative_route=3"))

        try {
            AmapWebService.buildDirectionURL(origin, dest, CyclingRouteMode.ELECTROBIKE, "   ", 3)
            fail("Expected EmptyKey exception")
        } catch (_: AmapException.EmptyKey) {
            // expected
        }
    }

    @Test
    fun parseRoutesV5JSONDeduplicatesAndExtractsMetadata() {
        val json = """
            {
              "status": "1",
              "route": {
                "paths": [
                  {
                    "distance": "5200",
                    "strategy": "10",
                    "cost": { "duration": "900", "traffic_lights": "8" },
                    "steps": [
                      { "instruction": "沿无名道路骑行", "road_name": "无名道路", "step_distance": "900", "polyline": "116.4720,39.9985;116.4680,39.9900" },
                      { "instruction": "进入望京街", "road_name": "望京街", "step_distance": "1200", "polyline": "116.4680,39.9900;116.4600,39.9800" },
                      { "instruction": "进入太阳宫大街", "road_name": "太阳宫大街", "step_distance": "2000", "polyline": "116.4600,39.9800;116.4400,39.9600" },
                      { "instruction": "进入内部道路", "road_name": "内部道路", "step_distance": "500", "polyline": "116.4400,39.9600;116.4300,39.9500" },
                      { "instruction": "进入东直门大街", "road_name": "东直门大街", "step_distance": "600", "polyline": "116.4300,39.9500;116.4074,39.9042" }
                    ]
                  },
                  {
                    "distance": "5202",
                    "strategy": "10",
                    "cost": { "duration": "902", "traffic_lights": "8" },
                    "steps": [
                      { "instruction": "沿无名道路骑行", "road_name": "无名道路", "step_distance": "900", "polyline": "116.4720,39.9985;116.4680,39.9900" },
                      { "instruction": "进入望京街", "road_name": "望京街", "step_distance": "1200", "polyline": "116.4680,39.9900;116.4600,39.9800" },
                      { "instruction": "进入太阳宫大街", "road_name": "太阳宫大街", "step_distance": "2000", "polyline": "116.4600,39.9800;116.4400,39.9600" },
                      { "instruction": "进入内部道路", "road_name": "内部道路", "step_distance": "500", "polyline": "116.4400,39.9600;116.4300,39.9500" },
                      { "instruction": "进入东直门大街", "road_name": "东直门大街", "step_distance": "600", "polyline": "116.4300,39.9500;116.4074,39.9042" }
                    ]
                  },
                  {
                    "distance": "4800",
                    "strategy": "少红绿灯",
                    "duration": "960",
                    "steps": [
                      { "instruction": "进入京密路", "road_name": "京密路", "step_distance": "2500", "cost": { "traffic_lights": "2" }, "polyline": "116.4720,39.9985;116.4300,39.9400" },
                      { "instruction": "进入东二环辅路", "road_name": "东二环辅路", "step_distance": "2300", "cost": { "traffic_lights": "3" }, "polyline": "116.4300,39.9400;116.4074,39.9042" }
                    ]
                  },
                  {
                    "distance": "5500",
                    "duration": "840",
                    "steps": [
                      { "instruction": "进入北四环辅路", "road_name": "北四环辅路", "step_distance": "5500", "polyline": "116.4720,39.9985;116.4074,39.9042" }
                    ]
                  }
                ]
              }
            }
        """.trimIndent()

        val routes = AmapWebService.parseRoutesV5JSON(json, "天安门", dest, CyclingRouteMode.ELECTROBIKE, maxRoutes = 3)
        assertEquals(3, routes.size)

        // 第一条：纯数字 strategy 过滤为空，path/cost traffic_lights = 8，viaRoads 过滤无名/内部道路并保留首现序
        assertEquals("", routes[0].strategyLabel)
        assertEquals(8, routes[0].trafficLightsCount)
        assertEquals(listOf("望京街", "太阳宫大街", "东直门大街"), routes[0].viaRoads)
        assertEquals("望京街 → 太阳宫大街 → 东直门大街", routes[0].viaRoadsSummary)

        // 第二条与第一条重复，应被去重；第 3 个原始 path 成为 routes[1]，step 红绿灯累加 = 5
        assertEquals("少红绿灯", routes[1].strategyLabel)
        assertEquals(5, routes[1].trafficLightsCount)

        // 第 4 个原始 path 成为 routes[2]，无红绿灯字段为 null
        assertNull(routes[2].trafficLightsCount)

        // 单条接口只取首条
        val single = AmapWebService.parseRouteV5JSON(json, "天安门", dest, CyclingRouteMode.ELECTROBIKE)
        assertEquals(routes[0].totalDistanceMeters, single.totalDistanceMeters, 0.01)
    }

    @Test
    fun assignCandidateLabelsProducesDistinctSemanticTags() {
        val step = NavStep("直行", "测试路", "直行", ManeuverType.STRAIGHT, 1000.0, 200.0, listOf(origin, dest))
        val r1 = NavRoute("终点", dest, CyclingRouteMode.ELECTROBIKE, 5200.0, 900.0, listOf(step), strategyLabel = "", trafficLightsCount = 8)
        val r2 = NavRoute("终点", dest, CyclingRouteMode.ELECTROBIKE, 4900.0, 950.0, listOf(step), strategyLabel = "", trafficLightsCount = 6)
        val r3 = NavRoute("终点", dest, CyclingRouteMode.ELECTROBIKE, 5400.0, 820.0, listOf(step), strategyLabel = "", trafficLightsCount = 4)

        val labels = NavRoute.assignCandidateLabels(listOf(r1, r2, r3))
        assertEquals(listOf("推荐路线", "距离最短", "红绿灯最少"), labels)

        // 耗时最短场景（无红绿灯差异时）
        val r3Fast = r3.copy(trafficLightsCount = null)
        val labelsFast = NavRoute.assignCandidateLabels(listOf(r1.copy(trafficLightsCount = null), r2.copy(trafficLightsCount = null), r3Fast))
        assertEquals(listOf("推荐路线", "距离最短", "耗时最短"), labelsFast)
    }

    @Test
    fun sampledOverviewPointsPreservesEndpointsAndCapsCount() {
        val pts = (0 until 300).map { i -> GeoCoordinate(39.90 + i * 0.0001, 116.40 + i * 0.0001) }
        val step = NavStep("直行", "长路", "直行", ManeuverType.STRAIGHT, 3000.0, 600.0, pts)
        val route = NavRoute("终点", dest, CyclingRouteMode.ELECTROBIKE, 3000.0, 600.0, listOf(step))

        val sampled = route.sampledOverviewPoints(140)
        assertEquals(140, sampled.size)
        assertEquals(pts.first(), sampled.first())
        assertEquals(pts.last(), sampled.last())
    }
}

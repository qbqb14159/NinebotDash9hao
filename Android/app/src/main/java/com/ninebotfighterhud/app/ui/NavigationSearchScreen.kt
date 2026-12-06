package com.ninebotfighterhud.app.ui

import android.graphics.Paint
import android.graphics.Typeface
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.History
import androidx.compose.material.icons.rounded.Key
import androidx.compose.material.icons.rounded.Navigation
import androidx.compose.material.icons.rounded.Place
import androidx.compose.material.icons.rounded.RadioButtonUnchecked
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.StopCircle
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.ListItem
import androidx.compose.material3.ListItemDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.ninebotfighterhud.app.core.diagnostics.DiagnosticDoctor
import com.ninebotfighterhud.app.core.models.CyclingRouteMode
import com.ninebotfighterhud.app.core.models.HUDNavWindowMode
import com.ninebotfighterhud.app.core.models.NavDisplayMode
import com.ninebotfighterhud.app.core.models.NavRoute
import com.ninebotfighterhud.app.core.models.RecentDestination
import com.ninebotfighterhud.app.services.*
import java.util.Locale
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun NavigationSearchScreen(coordinator: AppCoordinator) {
    val ui by coordinator.uiState.collectAsState()
    val metrics by coordinator.metrics.collectAsState()
    var query by remember { mutableStateOf("") }
    var editingKey by remember { mutableStateOf(coordinator.currentAmapKey().isEmpty()) }
    var keyDraft by remember { mutableStateOf(coordinator.currentAmapKey()) }

    Scaffold(
        topBar = {
            TopAppBar(title = { Text("导航", fontWeight = FontWeight.Bold) })
        }
    ) { innerPadding ->
        LazyColumn(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding),
            contentPadding = PaddingValues(horizontal = 16.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            if (ui.isNavigating) {
                item("active_nav") {
                    Card(
                        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.primaryContainer),
                        shape = RoundedCornerShape(24.dp)
                    ) {
                        Column(
                            modifier = Modifier.padding(16.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                Icon(Icons.Rounded.Navigation, null, tint = MaterialTheme.colorScheme.onPrimaryContainer)
                                Text(
                                    "正在导航：${ui.activeRouteDestinationName.orEmpty()}",
                                    style = MaterialTheme.typography.titleMedium,
                                    fontWeight = FontWeight.Bold
                                )
                            }
                            if (metrics.navTurnSummary.isNotEmpty()) {
                                Text(metrics.navTurnSummary, style = MaterialTheme.typography.bodyMedium)
                            }
                            Text(
                                "${metrics.navRemainingSummary}  ·  ${metrics.navETASummary}",
                                style = MaterialTheme.typography.labelLarge,
                                fontFamily = FontFamily.Monospace
                            )
                            Button(
                                onClick = { coordinator.stopNavigation() },
                                colors = ButtonDefaults.buttonColors(containerColor = MaterialTheme.colorScheme.error)
                            ) {
                                Icon(Icons.Rounded.StopCircle, null, modifier = Modifier.size(18.dp))
                                Spacer(Modifier.width(6.dp))
                                Text("结束导航")
                            }
                        }
                    }
                }
            }

            // 出发前备选路线预览与挑选区（最多 3 条 + 零 API 成本矢量对比图）
            if (ui.pendingDestination != null && (ui.isLoadingCandidateRoutes || ui.candidateRoutes.isNotEmpty())) {
                item("route_candidates") {
                    RouteCandidatesSection(
                        destination = ui.pendingDestination!!,
                        modeTitle = ui.settings.cyclingRouteMode.title,
                        isLoading = ui.isLoadingCandidateRoutes,
                        routes = ui.candidateRoutes,
                        selectedIndex = ui.selectedCandidateRouteIndex,
                        onSelect = { coordinator.selectCandidateRoute(it) },
                        onConfirm = { coordinator.confirmCandidateRouteSelection() },
                        onReset = { coordinator.clearNavigationCandidates() }
                    )
                }
            }

            // 目的地搜索卡
            item("search_card") {
                Card(
                    colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                    shape = RoundedCornerShape(24.dp)
                ) {
                    Column(
                        modifier = Modifier.padding(16.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Text("目的地搜索（高德 Web 骑行导航）", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp)
                        ) {
                            OutlinedTextField(
                                value = query,
                                onValueChange = { query = it },
                                placeholder = { Text("输入小区、商场或充电站") },
                                singleLine = true,
                                leadingIcon = { Icon(Icons.Rounded.Search, null) },
                                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                                keyboardActions = KeyboardActions(onSearch = { coordinator.performPOISearch(query) }),
                                shape = RoundedCornerShape(16.dp),
                                modifier = Modifier.weight(1f)
                            )
                            Button(
                                onClick = { coordinator.performPOISearch(query) },
                                enabled = !ui.isSearchingPOI
                            ) {
                                if (ui.isSearchingPOI) {
                                    CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp)
                                } else {
                                    Text("搜索")
                                }
                            }
                        }
                        if (!ui.navStatusBanner.isNullOrEmpty()) {
                            Text(
                                ui.navStatusBanner!!,
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.primary
                            )
                        }
                    }
                }
            }

            // 搜索结果
            if (ui.searchResults.isNotEmpty()) {
                item("results_header") {
                    Text("搜索结果（点击预览备选路线）", style = MaterialTheme.typography.labelLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                items(ui.searchResults, key = { it.id }) { tip ->
                    Card(
                        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                        shape = RoundedCornerShape(18.dp)
                    ) {
                        ListItem(
                            modifier = Modifier.clickable { coordinator.previewNavigationRoutes(tip) },
                            colors = ListItemDefaults.colors(containerColor = Color.Transparent),
                            leadingContent = { Icon(Icons.Rounded.Place, null, tint = MaterialTheme.colorScheme.primary) },
                            headlineContent = { Text(tip.name, fontWeight = FontWeight.Medium) },
                            supportingContent = { Text(tip.address.ifEmpty { tip.district }) }
                        )
                    }
                }
            }

            // 导航视图与偏好设置
            item("nav_prefs") {
                Card(
                    colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                    shape = RoundedCornerShape(24.dp)
                ) {
                    Column(
                        modifier = Modifier.padding(16.dp),
                        verticalArrangement = Arrangement.spacedBy(12.dp)
                    ) {
                        Text("仪表导航显示偏好", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)

                        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            Text("全系左上角导航窗开关", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            SingleChoiceSegmentedButtonRow(modifier = Modifier.fillMaxWidth()) {
                                HUDNavWindowMode.entries.forEachIndexed { idx, mode ->
                                    SegmentedButton(
                                        selected = ui.settings.navWindowMode == mode,
                                        onClick = { coordinator.updateSettings { it.copy(navWindowMode = mode) } },
                                        shape = SegmentedButtonDefaults.itemShape(idx, HUDNavWindowMode.entries.size)
                                    ) { Text(mode.shortTitle) }
                                }
                            }
                        }

                        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            Text("导航视口样式", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            SingleChoiceSegmentedButtonRow(modifier = Modifier.fillMaxWidth()) {
                                NavDisplayMode.entries.forEachIndexed { idx, mode ->
                                    SegmentedButton(
                                        selected = ui.settings.navDisplayMode == mode,
                                        onClick = { coordinator.updateSettings { it.copy(navDisplayMode = mode) } },
                                        shape = SegmentedButtonDefaults.itemShape(idx, NavDisplayMode.entries.size)
                                    ) { Text(mode.shortTitle) }
                                }
                            }
                        }

                        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            Text("骑行路线偏好", style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                            SingleChoiceSegmentedButtonRow(modifier = Modifier.fillMaxWidth()) {
                                CyclingRouteMode.entries.forEachIndexed { idx, mode ->
                                    SegmentedButton(
                                        selected = ui.settings.cyclingRouteMode == mode,
                                        onClick = { coordinator.updateSettings { it.copy(cyclingRouteMode = mode) } },
                                        shape = SegmentedButtonDefaults.itemShape(idx, CyclingRouteMode.entries.size)
                                    ) { Text(mode.title) }
                                }
                            }
                        }
                    }
                }
            }

            // 最近目的地
            if (ui.recentDestinations.isNotEmpty()) {
                item("recents_card") {
                    Card(
                        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                        shape = RoundedCornerShape(24.dp)
                    ) {
                        Column(modifier = Modifier.padding(vertical = 8.dp)) {
                            Text(
                                "最近目的地",
                                style = MaterialTheme.typography.titleSmall,
                                fontWeight = FontWeight.SemiBold,
                                modifier = Modifier.padding(horizontal = 16.dp, vertical = 6.dp)
                            )
                            ui.recentDestinations.forEachIndexed { index, rec ->
                                ListItem(
                                    modifier = Modifier.clickable { coordinator.previewNavigationRoutes(rec) },
                                    colors = ListItemDefaults.colors(containerColor = Color.Transparent),
                                    leadingContent = { Icon(Icons.Rounded.History, null) },
                                    headlineContent = { Text(rec.name) },
                                    supportingContent = { if (rec.address.isNotEmpty()) Text(rec.address) }
                                )
                                if (index < ui.recentDestinations.lastIndex) {
                                    HorizontalDivider(modifier = Modifier.padding(horizontal = 16.dp))
                                }
                            }
                        }
                    }
                }
            }

            // 高德 Web 服务 Key 配置
            item("amap_key_card") {
                Card(
                    colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                    shape = RoundedCornerShape(24.dp)
                ) {
                    Column(
                        modifier = Modifier.padding(16.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Icon(Icons.Rounded.Key, null, tint = MaterialTheme.colorScheme.primary)
                            Text("高德「Web服务」Key", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                        }
                        if (!editingKey && coordinator.currentAmapKey().isNotEmpty()) {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.SpaceBetween
                            ) {
                                Text(
                                    DiagnosticDoctor.maskKey(coordinator.currentAmapKey()),
                                    fontFamily = FontFamily.Monospace,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                                TextButton(onClick = {
                                    keyDraft = ""
                                    editingKey = true
                                }) { Text("修改") }
                            }
                        } else {
                            OutlinedTextField(
                                value = keyDraft,
                                onValueChange = { keyDraft = it },
                                label = { Text("粘贴 32 位高德 Web 服务 Key") },
                                singleLine = true,
                                shape = RoundedCornerShape(16.dp),
                                modifier = Modifier.fillMaxWidth()
                            )
                            FilledTonalButton(
                                onClick = {
                                    coordinator.saveAndVerifyAmapKey(keyDraft)
                                    if (keyDraft.isNotBlank()) editingKey = false
                                },
                                enabled = !ui.isVerifyingKey
                            ) {
                                Text(if (ui.isVerifyingKey) "正在校验…" else "加密保存并校验")
                            }
                        }
                        Text(ui.amapKeyStatus, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
            }
        }
    }
}

/** 出发前备选路线对比与确认区（支持最多 3 条路线 + 零 API 成本矢量对比图） */
@Composable
private fun RouteCandidatesSection(
    destination: RecentDestination,
    modeTitle: String,
    isLoading: Boolean,
    routes: List<NavRoute>,
    selectedIndex: Int,
    onSelect: (Int) -> Unit,
    onConfirm: () -> Unit,
    onReset: () -> Unit
) {
    Card(
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
        shape = RoundedCornerShape(24.dp)
    ) {
        Column(
            modifier = Modifier.padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Text(
                    if (routes.size > 1) "选择路线方案（共 ${routes.size} 条）" else "路线方案确认",
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.SemiBold
                )
                TextButton(onClick = onReset, contentPadding = PaddingValues(horizontal = 8.dp, vertical = 0.dp)) {
                    Text("重新选点", style = MaterialTheme.typography.labelMedium)
                }
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                Icon(Icons.Rounded.Place, null, tint = MaterialTheme.colorScheme.primary)
                Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(
                        destination.name,
                        style = MaterialTheme.typography.bodyMedium,
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                    if (destination.address.isNotEmpty()) {
                        Text(
                            destination.address,
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                }
                Text(
                    modeTitle,
                    style = MaterialTheme.typography.labelSmall,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.primary,
                    modifier = Modifier
                        .clip(RoundedCornerShape(50))
                        .background(MaterialTheme.colorScheme.primary.copy(alpha = 0.14f))
                        .padding(horizontal = 8.dp, vertical = 3.dp)
                )
            }

            if (isLoading) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                    modifier = Modifier.padding(vertical = 8.dp)
                ) {
                    CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp)
                    Text(
                        "正在规划${modeTitle}路线（最多 3 条方案）…",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant
                    )
                }
            } else if (routes.isNotEmpty()) {
                val safeIdx = selectedIndex.coerceIn(0, routes.lastIndex)
                val labels = remember(routes) { NavRoute.assignCandidateLabels(routes) }

                RouteOptionsOverviewMap(
                    routes = routes,
                    selectedIndex = safeIdx,
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(152.dp)
                )

                routes.forEachIndexed { idx, route ->
                    val isSelected = idx == safeIdx
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(14.dp))
                            .background(
                                if (isSelected) MaterialTheme.colorScheme.primary.copy(alpha = 0.10f)
                                else Color.Transparent
                            )
                            .clickable { onSelect(idx) }
                            .padding(horizontal = 8.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.Top,
                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Box(
                            modifier = Modifier
                                .padding(top = 2.dp)
                                .size(22.dp)
                                .clip(CircleShape)
                                .background(
                                    if (isSelected) MaterialTheme.colorScheme.primary
                                    else MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.22f)
                                ),
                            contentAlignment = Alignment.Center
                        ) {
                            Text(
                                "${idx + 1}",
                                style = MaterialTheme.typography.labelSmall,
                                fontWeight = FontWeight.Bold,
                                fontFamily = FontFamily.Monospace,
                                color = if (isSelected) MaterialTheme.colorScheme.onPrimary else MaterialTheme.colorScheme.onSurface
                            )
                        }

                        Column(
                            modifier = Modifier.weight(1f),
                            verticalArrangement = Arrangement.spacedBy(4.dp)
                        ) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(6.dp)
                            ) {
                                Text(
                                    labels.getOrElse(idx) { "备选方案 ${idx + 1}" },
                                    style = MaterialTheme.typography.labelSmall,
                                    fontWeight = FontWeight.SemiBold,
                                    color = if (isSelected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
                                    modifier = Modifier
                                        .clip(RoundedCornerShape(5.dp))
                                        .background(
                                            (if (isSelected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant)
                                                .copy(alpha = 0.16f)
                                        )
                                        .padding(horizontal = 6.dp, vertical = 2.dp)
                                )
                                Text(
                                    formatRouteDuration(route.totalDurationSeconds),
                                    style = MaterialTheme.typography.bodyMedium,
                                    fontWeight = FontWeight.Bold,
                                    fontFamily = FontFamily.Monospace
                                )
                                Text(
                                    "· ${formatRouteDistance(route.totalDistanceMeters)}",
                                    style = MaterialTheme.typography.labelMedium,
                                    fontFamily = FontFamily.Monospace,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant
                                )
                            }
                            val meta = buildRouteMetaLine(route)
                            if (meta.isNotEmpty()) {
                                Text(
                                    meta,
                                    style = MaterialTheme.typography.labelSmall,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    maxLines = 2,
                                    overflow = TextOverflow.Ellipsis
                                )
                            }
                        }

                        Icon(
                            imageVector = if (isSelected) Icons.Rounded.CheckCircle else Icons.Rounded.RadioButtonUnchecked,
                            contentDescription = null,
                            tint = if (isSelected) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = 0.45f),
                            modifier = Modifier.padding(top = 2.dp).size(20.dp)
                        )
                    }
                    if (idx < routes.lastIndex) {
                        HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant.copy(alpha = 0.4f))
                    }
                }

                Button(
                    onClick = onConfirm,
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Icon(Icons.Rounded.Navigation, null, modifier = Modifier.size(18.dp))
                    Spacer(Modifier.width(6.dp))
                    Text(
                        if (routes.size > 1) "开始导航（方案 ${safeIdx + 1}）" else "开始导航",
                        fontWeight = FontWeight.Bold
                    )
                }
            }
        }
    }
}

private fun formatRouteDuration(seconds: Double): String {
    val mins = max(1, (seconds / 60.0).roundToInt())
    if (mins >= 60) {
        val h = mins / 60
        val m = mins % 60
        return if (m == 0) "$h 小时" else "$h 小时 $m 分钟"
    }
    return "$mins 分钟"
}

private fun formatRouteDistance(meters: Double): String {
    return if (meters >= 1000.0) {
        String.format(Locale.US, "%.1f km", meters / 1000.0)
    } else {
        "${max(1, meters.roundToInt())} m"
    }
}

private fun buildRouteMetaLine(route: NavRoute): String {
    val parts = ArrayList<String>(2)
    route.trafficLightsCount?.let { parts.add("红绿灯 $it 个") }
    val roads = route.viaRoadsSummary
    if (roads.isNotEmpty()) parts.add("途经 $roads")
    return parts.joinToString(" · ")
}

/** 零 API 成本矢量对比预览图：将 1~3 条候选路线等比投影到战术网格画布并标注分离序号 */
@Composable
private fun RouteOptionsOverviewMap(
    routes: List<NavRoute>,
    selectedIndex: Int,
    modifier: Modifier = Modifier
) {
    val sampledRoutes = remember(routes) { routes.map { it.sampledOverviewPoints(140) } }
    val selTextPaint = remember {
        Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = android.graphics.Color.BLACK
            textAlign = Paint.Align.CENTER
            typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
        }
    }
    val unselTextPaint = remember {
        Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = android.graphics.Color.argb(217, 255, 255, 255)
            textAlign = Paint.Align.CENTER
            typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
        }
    }

    Canvas(modifier = modifier) {
        val cornerPx = 12.dp.toPx()
        drawRoundRect(
            color = Color(0xFF0D1421),
            cornerRadius = CornerRadius(cornerPx, cornerPx)
        )

        // 战术网格
        val gridColor = Color.White.copy(alpha = 0.06f)
        val cols = 6
        val rows = 4
        for (i in 1 until cols) {
            val x = size.width * i / cols.toFloat()
            drawLine(gridColor, Offset(x, 0f), Offset(x, size.height), strokeWidth = 1f)
        }
        for (j in 1 until rows) {
            val y = size.height * j / rows.toFloat()
            drawLine(gridColor, Offset(0f, y), Offset(size.width, y), strokeWidth = 1f)
        }

        val allPoints = sampledRoutes.flatten()
        if (allPoints.isEmpty()) return@Canvas

        var minLat = allPoints[0].latitude
        var maxLat = allPoints[0].latitude
        var minLng = allPoints[0].longitude
        var maxLng = allPoints[0].longitude
        for (p in allPoints) {
            if (p.latitude < minLat) minLat = p.latitude
            if (p.latitude > maxLat) maxLat = p.latitude
            if (p.longitude < minLng) minLng = p.longitude
            if (p.longitude > maxLng) maxLng = p.longitude
        }
        val midLat = (minLat + maxLat) * 0.5
        val cosLat = max(0.15, cos(midLat * PI / 180.0))
        val spanX = max(1e-5, (maxLng - minLng) * cosLat)
        val spanY = max(1e-5, maxLat - minLat)
        val pad = 22.dp.toPx()
        val availW = max(10f, size.width - pad * 2f)
        val availH = max(10f, size.height - pad * 2f)
        val scale = min(availW / spanX.toFloat(), availH / spanY.toFloat())
        val offsetX = (size.width - spanX.toFloat() * scale) * 0.5f
        val offsetY = (size.height - spanY.toFloat() * scale) * 0.5f

        val projected = sampledRoutes.map { pts ->
            pts.map { pt ->
                val x = offsetX + ((pt.longitude - minLng) * cosLat).toFloat() * scale
                val y = offsetY + (maxLat - pt.latitude).toFloat() * scale
                Offset(x, y)
            }
        }
        if (projected.isEmpty()) return@Canvas
        val safeSel = selectedIndex.coerceIn(0, projected.lastIndex)
        val accent = Color(0xFF38B8FF)

        fun buildLinePath(pts: List<Offset>): Path = Path().apply {
            moveTo(pts[0].x, pts[0].y)
            for (k in 1 until pts.size) {
                lineTo(pts[k].x, pts[k].y)
            }
        }

        // 先绘制未选中路线
        projected.forEachIndexed { idx, pts ->
            if (idx != safeSel && pts.size >= 2) {
                drawPath(
                    path = buildLinePath(pts),
                    color = Color(0xFF8FABCC).copy(alpha = 0.45f),
                    style = Stroke(width = 2.8.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round)
                )
            }
        }

        // 再绘制选中路线（外发光 + 主线）
        val selPts = projected[safeSel]
        if (selPts.size >= 2) {
            val selPath = buildLinePath(selPts)
            drawPath(
                path = selPath,
                color = accent.copy(alpha = 0.28f),
                style = Stroke(width = 8.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round)
            )
            drawPath(
                path = selPath,
                color = accent,
                style = Stroke(width = 3.4.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round)
            )
        }

        // 起终点标记
        selPts.firstOrNull()?.let { startPt ->
            val r = 5.dp.toPx()
            drawCircle(Color(0xFF22C55E), radius = r, center = startPt)
            drawCircle(Color.White, radius = r, center = startPt, style = Stroke(width = 1.5.dp.toPx()))
        }
        selPts.lastOrNull()?.let { endPt ->
            val r = 5.dp.toPx()
            drawCircle(Color(0xFFEF4444), radius = r, center = endPt)
            drawCircle(Color.White, radius = r, center = endPt, style = Stroke(width = 1.5.dp.toPx()))
        }

        // 多条路线时绘制 1/2/3 分离锚点编号
        if (projected.size > 1) {
            val order = projected.indices.filter { it != safeSel } + safeSel
            for (idx in order) {
                val pts = projected[idx]
                if (pts.size < 2) continue
                val anchor = bestSeparatedPoint(idx, projected)
                val isSel = idx == safeSel
                val r = (if (isSel) 9.5f else 8.0f).dp.toPx()
                drawCircle(
                    color = if (isSel) accent else Color(0xFF29384D),
                    radius = r,
                    center = anchor
                )
                drawCircle(
                    color = Color.White.copy(alpha = if (isSel) 0.95f else 0.45f),
                    radius = r,
                    center = anchor,
                    style = Stroke(width = 1.2.dp.toPx())
                )
                val paint = if (isSel) selTextPaint else unselTextPaint
                paint.textSize = (if (isSel) 10f else 9f).dp.toPx()
                val fm = paint.fontMetrics
                val baselineY = anchor.y - (fm.ascent + fm.descent) * 0.5f
                drawContext.canvas.nativeCanvas.drawText("${idx + 1}", anchor.x, baselineY, paint)
            }
        }
    }
}

private fun bestSeparatedPoint(routeIndex: Int, projected: List<List<Offset>>): Offset {
    val pts = projected[routeIndex]
    if (pts.size < 3) return pts[pts.size / 2]
    val startIdx = max(1, pts.size / 5)
    val endIdx = min(pts.size - 2, pts.size * 4 / 5)
    var bestPt = pts[pts.size / 2]
    var bestMinDistSq = -1f
    for (i in startIdx..endIdx) {
        val p = pts[i]
        var minDistSq = Float.MAX_VALUE
        for (otherIdx in projected.indices) {
            if (otherIdx == routeIndex) continue
            for (q in projected[otherIdx]) {
                val dx = p.x - q.x
                val dy = p.y - q.y
                val d2 = dx * dx + dy * dy
                if (d2 < minDistSq) minDistSq = d2
            }
        }
        if (minDistSq > bestMinDistSq) {
            bestMinDistSq = minDistSq
            bestPt = p
        }
    }
    return bestPt
}
